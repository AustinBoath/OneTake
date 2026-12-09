#!/usr/bin/env python3
"""Idempotent UI, input/output selection and take-control patch for v0.3.0."""
from pathlib import Path
p=Path("Sources/VibeStudio/VibeStudio.swift")
s=p.read_text()
if "ONETAKE_FEATURES_V1" in s:
    print("Features already installed")
    raise SystemExit(0)
if "struct StudioView: View" not in s:
    raise SystemExit("Unrecognized source layout")
s=s.replace('import UniformTypeIdentifiers','import UniformTypeIdentifiers\nimport CoreAudio\nimport AudioToolbox')
# Audio device selection via CoreAudio HAL.
devices='''

// ONETAKE_FEATURES_V1 — use CoreAudio device IDs, never labels as identifiers.
struct OneTakeAudioDevice: Identifiable, Hashable {
    var id: AudioDeviceID
    var name: String
}
enum OneTakeDevices {
    static func list(_ scope: AudioObjectPropertyScope) -> [OneTakeAudioDevice] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                           mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var label: CFString = "" as CFString
            var nameSize = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &label) == noErr else { return nil }
            return OneTakeAudioDevice(id: id, name: label as String)
        }
    }
    static func defaultID(_ scope: AudioObjectPropertyScope) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: scope == kAudioObjectPropertyScopeInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return 0 }
        return id
    }
}
'''
s=s.replace('struct Take: Codable, Identifiable',devices+'\nstruct Take: Codable, Identifiable',1)
s=s.replace('@Published var ready = false;', '''@Published var inputDevices: [OneTakeAudioDevice] = []
    @Published var outputDevices: [OneTakeAudioDevice] = []
    @Published var selectedInput: AudioDeviceID = 0
    @Published var selectedOutput: AudioDeviceID = 0
    @Published var ready = false;''',1)
# Change selected devices by updating OS default device only after explicit user selection.
# AVAudioEngine restarts to follow the newly selected default hardware devices.
# Avoid manipulating audioUnit instance directly when engine is running.
method='''    func refreshDevices() {
        inputDevices = OneTakeDevices.list(kAudioObjectPropertyScopeInput)
        outputDevices = OneTakeDevices.list(kAudioObjectPropertyScopeOutput)
        if selectedInput == 0 { selectedInput = OneTakeDevices.defaultID(kAudioObjectPropertyScopeInput) }
        if selectedOutput == 0 { selectedOutput = OneTakeDevices.defaultID(kAudioObjectPropertyScopeOutput) }
    }
    func selectDevice(_ id: AudioDeviceID, input: Bool) {
        // AVAudioEngine uses system default devices. Updating the default enables
        // a real device switch but also changes the macOS system-wide selection.
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = id
        let result = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device)
        guard result == noErr else { status = "Could not select audio device: \\(result)"; return }
        if input { selectedInput = id } else { selectedOutput = id }
        // HAL default device may trigger automatic AVAudioEngine configuration change.
        // Explicit restart is necessary if the hardware configuration has changed.
        status = "Audio device selected. Restart OneTake if monitoring does not resume."
    }
'''
s=s.replace('    func importBeat()',method+'\n    func importBeat()',1)
s=s.replace('        guard !ready, !initializing else { return }','        refreshDevices()\n        guard !ready, !initializing else { return }',1)
start=s.index('struct StudioView: View')
s=s[:start]+'''struct StudioView: View {
    @StateObject private var s = Studio()
    @State private var newLayer = ""
    @State private var startupChecking = true
    private let orange = Color.orange
    private let green = Color.green
    private func checkOnLaunch() async {
        defer { startupChecking = false }
        guard let url = URL(string: "https://api.github.com/repos/AustinBoath/OneTake/releases/latest") else { return }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { return }
            let latest = tag.replacingOccurrences(of: "v", with: "", range: tag.startIndex..<tag.index(after: tag.startIndex))
            let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0"
            let a = latest.split(separator: ".").compactMap { Int($0) }
            let b = current.split(separator: ".").compactMap { Int($0) }
            if a.count == 3 && b.count == 3 && (a[0] > b[0] || (a[0] == b[0] && a[1] > b[1]) || (a[0] == b[0] && a[1] == b[1] && a[2] > b[2])) {
                s.checkForUpdates()
            }
        } catch {
            // Offline or no release: keep the studio available.
        }
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("OneTake").font(.system(size: 30, weight: .bold))
                    Text("v0.3.0  •  CREATE NOW. PRODUCE LATER.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check updates", action: s.checkForUpdates)
                Button("Import beat", action: s.importBeat)
                Button("Start session", action: s.start)
                    .buttonStyle(.borderedProminent).disabled(s.duration == 0 || s.started || !s.ready)
            }
            HStack {
                Text(s.title).font(.headline).lineLimit(1)
                Spacer()
                Text(s.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 10) {
                Picker("Microphone", selection: Binding(get: { s.selectedInput }, set: { s.selectDevice($0, input: true) })) {
                    ForEach(s.inputDevices) { d in Text(d.name).tag(d.id) }
                }
                Picker("Headphones / output", selection: Binding(get: { s.selectedOutput }, set: { s.selectDevice($0, input: false) })) {
                    ForEach(s.outputDevices) { d in Text(d.name).tag(d.id) }
                }
                Toggle("Hear microphone", isOn: $s.monitor).onChange(of: s.monitor) { _ in s.updateFX() }
                Button("Refresh") { s.refreshDevices() }
            }
            HStack {
                Picker("Key", selection: $s.root) {
                    ForEach(0..<12) { i in Text(["C","C♯","D","E♭","E","F","F♯","G","A♭","A","B♭","B"][i]).tag(i) }
                }.frame(width: 115)
                Toggle("Minor", isOn: $s.minor)
                Text("Pitch correction")
                Slider(value: $s.strength, in: 0...1).frame(maxWidth: 160)
                Spacer()
                Picker("Recording layer", selection: Binding(get: { s.layer }, set: { s.switchLayer($0) })) {
                    ForEach(s.layers, id: \\.self) { Text($0).tag($0) }
                }.frame(width: 180)
            }
            .onChange(of: s.root) { _ in s.updateFX() }
            .onChange(of: s.minor) { _ in s.updateFX() }
            .onChange(of: s.strength) { _ in s.updateFX() }

            HStack {
                Text("MULTITRACK").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Circle().fill(orange).frame(width: 9, height: 9)
                Text("Recording").font(.caption)
                Circle().fill(green).frame(width: 9, height: 9)
                Text("Locked take").font(.caption)
                Circle().fill(.gray).frame(width: 9, height: 9)
                Text("Archived").font(.caption)
            }
            GeometryReader { geometry in
                let width = max(1.0, geometry.size.width - 132)
                VStack(spacing: 4) {
                    ForEach(Array(s.layers.enumerated()), id: \\.element) { index, name in
                        HStack(spacing: 8) {
                            Text(name).font(.caption).lineLimit(1).frame(width: 120, alignment: .leading)
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.065))
                                ForEach(s.takes.filter { $0.layer == name }) { t in
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(t.locked ? green.opacity(0.9) : Color.gray.opacity(0.32))
                                        .frame(width: max(2, width * (t.end-t.start)/max(1,s.duration)))
                                        .offset(x: CGFloat(t.start/max(1,s.duration)) * width)
                                }
                                if s.playing && s.layer == name {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(orange.opacity(0.8))
                                        .frame(width: max(2, width * (s.position-s.origin)/max(1,s.duration)))
                                        .offset(x: CGFloat(s.origin/max(1,s.duration))*width)
                                }
                                Rectangle().fill(.white).frame(width: 2)
                                    .offset(x: CGFloat(s.position/max(1,s.duration))*width)
                            }
                            .frame(height: 58)
                            .clipped()
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(minHeight: 140)
            Slider(value: Binding(get: { s.position }, set: { s.seek($0) }), in: 0...max(0.01,s.duration))
            HStack {
                Text(String(format: "%.1f / %.1f s", s.position, s.duration)).monospacedDigit()
                Spacer()
                Button("−4 bars") { s.seek(s.position-960/s.bpm) }
                Button(s.playing ? "Pause beat" : "Play beat", action: s.toggle).keyboardShortcut(.space, modifiers: [])
                Button("+4 bars") { s.seek(s.position+960/s.bpm) }
                TextField("BPM", value: $s.bpm, format: .number).frame(width: 65)
            }.disabled(!s.started)
            HStack(spacing: 16) {
                Button(action: s.retry) {
                    Label("R · Retry / archive", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                }.keyboardShortcut("r", modifiers: [])
                Button(action: s.keep) {
                    Label("J · Lock take & continue", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.borderedProminent).tint(.green).keyboardShortcut("j", modifiers: [])
            }.disabled(!s.playing)
            HStack {
                TextField("New layer", text: $newLayer).frame(maxWidth: 160)
                Button("Add layer") {
                    let name = newLayer.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
                    if !name.isEmpty && !s.layers.contains(name) { s.layers.append(name); newLayer = "" }
                }
                Spacer()
                Button("Raw session folder") { if let f=s.folder { NSWorkspace.shared.open(f) } }
                Button("Export dry WAV stems", action: s.export).buttonStyle(.borderedProminent).disabled(!s.started)
            }
            DisclosureGroup("Take archive (nothing is deleted)") {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(s.takes.reversed()) { t in
                            HStack {
                                Text(t.layer)
                                Text(String(format:"%.2f–%.2f s",t.start,t.end)).foregroundStyle(.secondary)
                                Spacer()
                                Button(t.locked ? "Unlock" : "Lock") {
                                    if let i=s.takes.firstIndex(where:{$0.id==t.id}) {
                                        s.takes[i].locked.toggle(); s.save()
                                    }
                                }
                            }
                        }
                    }
                }.frame(maxHeight: 120)
            }
        }
        .padding(18)
        .frame(minWidth: 850, minHeight: 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .overlay {
            if startupChecking {
                ZStack {
                    Color(red: 0.055, green: 0.065, blue: 0.08).ignoresSafeArea()
                    VStack(spacing: 18) {
                        Image(systemName: "waveform").font(.system(size: 64)).foregroundStyle(.orange)
                        Text("OneTake").font(.system(size: 42, weight: .bold))
                        Text("CREATE NOW. PRODUCE LATER.").tracking(2).font(.caption).foregroundStyle(.secondary)
                        ProgressView().controlSize(.large).padding(.top, 12)
                        Text("Checking for updates…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .allowsHitTesting(!startupChecking)
        .task { await checkOnLaunch(); await s.activate() }
    }
}
@main struct VibeStudioApp: App {
    var body: some Scene { WindowGroup { StudioView() } }
}
'''
# If the pitch unit cannot start (CoreAudio -10868), retry with direct dry monitoring.
# This ensures headphones can receive microphone audio while pitch remains
# experimental on incompatible hardware.
s=s.replace('''            status = "Monitoring startup: " + error.localizedDescription
        }
    }
    func start()''','''            do {
                engine.attach(monitorMixer)
                engine.attach(player)
                engine.connect(input, to: monitorMixer, format: nil)
                engine.connect(monitorMixer, to: engine.mainMixerNode, format: nil)
                engine.connect(player, to: engine.mainMixerNode, format: nil)
                input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [capture] buffer, _ in
                    capture.lock.lock()
                    defer { capture.lock.unlock() }
                    do {
                        if let file = capture.file {
                            try file.write(from: buffer)
                            capture.frames += Int64(buffer.frameLength)
                        }
                    } catch { capture.error = error.localizedDescription }
                }
                try engine.start()
                ready = true
                status = "Dry microphone monitoring active • pitch correction unavailable with this audio format"
                timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.tick() }
                }
            } catch {
                status = "Monitoring unavailable: " + error.localizedDescription
            }
        }
    }
    func start()''')
p.write_text(s)
print("Applied OneTake multitrack UI, audio-device pickers, and J/R shortcuts")
