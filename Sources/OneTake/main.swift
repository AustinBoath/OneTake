import SwiftUI
import AVFoundation
import AppKit
import CoreAudio
import UniformTypeIdentifiers
import AudioToolbox

struct VocalTake: Identifiable, Codable {
    var id = UUID()
    var layer: String
    var start: Double
    var end: Double
    var rawStart: Int64
    var rawEnd: Int64
    var accepted: Bool
}

struct AudioChoice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
}
enum AudioDevices {
    static func list(_ scope: AudioObjectPropertyScope) -> [AudioChoice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streamAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &streamSize) == noErr,
                streamSize > 0 else { return nil }
            var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: CFString = "" as CFString
            var nameBytes = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nameBytes, &name) == noErr else { return nil }
            return AudioChoice(id: id, name: name as String)
        }
    }
    static func current(_ input: Bool) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var bytes = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes, &id)
        return id
    }
    static func change(_ id: AudioDeviceID, input: Bool) -> OSStatus {
        var address = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &value)
    }
}

final class RawCapture: @unchecked Sendable {
    let lock = NSLock()
    var file: AVAudioFile?
    var frames: Int64 = 0
    var error: String?
    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        do {
            try file.write(from: buffer)
            frames += Int64(buffer.frameLength)
        } catch { self.error = error.localizedDescription }
    }
    func count() -> Int64 {
        lock.lock(); defer { lock.unlock() }; return frames
    }
}


final class LivePitchTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "onetake.pitch-analysis", qos: .userInitiated)
    private var latestFrequency: Double = 0
    private var sampleCounter = 0
    private var busy = false

    func frequency() -> Double {
        lock.lock(); defer { lock.unlock() }
        return latestFrequency
    }

    // Offload analysis off the real-time audio callback.
    func analyse(_ buffer: AVAudioPCMBuffer, rate: Double) {
        guard let channel = buffer.floatChannelData?.pointee else { return }
        let frames = Int(buffer.frameLength)
        guard frames >= 1024 else { return }
        lock.lock()
        sampleCounter += 1
        let shouldRun = sampleCounter % 2 == 0 && !busy
        if shouldRun { busy = true }
        lock.unlock()
        guard shouldRun else { return }
        let samples = Array(UnsafeBufferPointer(start: channel, count: frames))
        queue.async { [self] in
            let detected = Self.estimate(samples, rate: rate)
            lock.lock()
            latestFrequency = detected
            busy = false
            lock.unlock()
        }
    }

    private static func estimate(_ samples: [Float], rate: Double) -> Double {
        // Normalised autocorrelation, only for voiced signals. Does not use
        // the instrumental: input tap is pre-effects and pre-beat mixer.
        let n = samples.count
        guard n >= 1024 else { return 0 }
        let rms = sqrt(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(n))
        guard rms > 0.003 else { return 0 }
        let minLag = max(1, Int(rate / 750))
        let maxLag = min(n / 2 - 1, Int(rate / 75))
        guard minLag < maxLag else { return 0 }
        let strideSamples = 2
        var bestLag = 0
        var bestScore = 0.0
        for lag in minLag...maxLag {
            var sum = 0.0, left = 0.0, right = 0.0
            var i = 0
            while i < n - lag {
                let x = Double(samples[i])
                let y = Double(samples[i + lag])
                sum += x * y
                left += x * x
                right += y * y
                i += strideSamples
            }
            let score = sum / sqrt(max(1e-10, left * right))
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }
        guard bestScore >= 0.68, bestLag > 0 else { return 0 }
        return rate / Double(bestLag)
    }
}

@MainActor final class Studio: ObservableObject {
    @Published var status = "Connect wired headphones for live monitoring."
    @Published var title = "No instrumental loaded"
    @Published var duration: Double = 0
    @Published var position: Double = 0
    @Published var playing = false
    @Published var started = false
    @Published var ready = false
    @Published var monitoring = true
    @Published var bpm = 140.0
    @Published var root = 0
    @Published var minor = true
    @Published var correction = 0.8
    @Published var correctionOn = true
    @Published var micGainDB = 9.0
    @Published var voiceLevel = 0.85
    @Published var beatLevel = 0.75
    @Published var detectedNote = "—"
    @Published var pitchStatus = "Pitch correction: awaiting microphone"
    @Published var layers = ["Lead", "Doubles", "Ad-libs"]
    @Published var layer = "Lead"
    @Published var takes: [VocalTake] = []
    @Published var inputs: [AudioChoice] = []
    @Published var outputs: [AudioChoice] = []
    @Published var selectedInput: AudioDeviceID = 0
    @Published var selectedOutput: AudioDeviceID = 0
    var engine = AVAudioEngine()
    var monitor = AVAudioMixerNode()
    let gainEQ = AVAudioUnitEQ(numberOfBands: 0)
    let compressor = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0
    ))
    let pitchUnit = AVAudioUnitTimePitch()
    let pitchTracker = LivePitchTracker()
    private var lastPitchCents: Float = 0
    private var pitchUsable = false
    private var gainUsable = false
    var player = AVAudioPlayerNode()
    let capture = RawCapture()
    var beat: AVAudioFile?
    var folder: URL?
    var rawURL: URL?
    var origin = 0.0
    var rawOrigin: Int64 = 0
    var rate = 48000.0
    var timer: Timer?
    private var active = false

    func refreshDevices() {
        inputs = AudioDevices.list(kAudioObjectPropertyScopeInput)
        outputs = AudioDevices.list(kAudioObjectPropertyScopeOutput)
        selectedInput = AudioDevices.current(true)
        selectedOutput = AudioDevices.current(false)
    }
    func choose(_ id: AudioDeviceID, input: Bool) {
        let result = AudioDevices.change(id, input: input)
        if result == noErr {
            if input { selectedInput = id } else { selectedOutput = id }
            status = "Audio device changed. Restart OneTake if monitoring stopped."
        } else {
            status = "Cannot select device (CoreAudio code \(result))."
        }
    }
    func activate() async {
        refreshDevices()
        guard !active else { return }
        active = true
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            status = "Allow microphone access in System Settings → Privacy & Security."
            active = false
            return
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            status = "Microphone returned an unsupported format."
            active = false
            return
        }
        rate = format.sampleRate
        engine.attach(monitor)
        engine.attach(player)
        engine.attach(gainEQ)
        engine.attach(compressor)
        engine.attach(pitchUnit)
        // +dB is digital gain on the MONITOR path only. Raw WAV files remain untouched.
        gainEQ.globalGain = Float(micGainDB)
        pitchUnit.overlap = 4
        pitchUnit.rate = 1
        // Capture is tapped at the input before all monitoring effects.
        // Never print gain, limiter, or pitch correction into the raw file.
        input.installTap(onBus: 0, bufferSize: 3072, format: format) { [capture, pitchTracker] buffer, _ in
            capture.process(buffer)
            pitchTracker.analyse(buffer, rate: format.sampleRate)
        }
        // Attempt a small pitch processing graph first. If the TimePitch
        // unit rejects the hardware format, reconnect the same input through
        // gain only, never leaving the microphone silent.
        func connectMonitor(_ usePitch: Bool) {
            engine.stop()
            engine.disconnectNodeOutput(input)
            engine.disconnectNodeOutput(gainEQ)
            engine.disconnectNodeOutput(pitchUnit)
            engine.disconnectNodeOutput(monitor)
            engine.disconnectNodeOutput(player)
            engine.connect(input, to: gainEQ, format: format)
            if usePitch {
                engine.connect(gainEQ, to: pitchUnit, format: nil)
                engine.connect(pitchUnit, to: monitor, format: nil)
            } else {
                engine.connect(gainEQ, to: monitor, format: nil)
            }
            engine.connect(monitor, to: engine.mainMixerNode, format: nil)
            engine.connect(player, to: engine.mainMixerNode, format: nil)
            updateLevels()
        }
        var audioError: String? = nil
        connectMonitor(true)
        do {
            try engine.start()
            ready = true
            gainUsable = true
            pitchUsable = true
            pitchUnit.pitch = 0
            pitchStatus = "Listening for a note — pitch correction active on monitor"
            status = "Live microphone monitoring and pitch correction active; raw takes stay dry."
        } catch {
            audioError = error.localizedDescription
            connectMonitor(false)
            do {
                try engine.start()
                ready = true
                gainUsable = true
                pitchUsable = false
                pitchStatus = "Pitch correction unavailable (audio unit); gain monitoring active"
                status = "Voice monitoring active. Pitch processor error: \(audioError ?? "unknown")"
            } catch {
                let gainError = error.localizedDescription
                engine.stop()
                engine.disconnectNodeOutput(input)
                engine.disconnectNodeOutput(gainEQ)
                engine.disconnectNodeOutput(monitor)
                engine.connect(input, to: monitor, format: format)
                engine.connect(monitor, to: engine.mainMixerNode, format: nil)
                engine.connect(player, to: engine.mainMixerNode, format: nil)
                updateLevels()
                do {
                    try engine.start()
                    ready = true
                    pitchUsable = false
                    gainUsable = false
                    pitchStatus = "Processing unavailable; direct monitoring active"
                    status = "Direct monitoring active (gain processor error: \(gainError))"
                } catch {
                    ready = false
                    active = false
                    status = "Audio monitoring failed: \(error.localizedDescription)"
                    return
                }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }
    func updateLevels() {
        gainEQ.globalGain = Float(micGainDB)
        monitor.outputVolume = monitoring ? Float(voiceLevel) : 0
        player.volume = Float(beatLevel)
    }

    private func applyCorrection() {
        guard ready, pitchUsable else { return }
        let f = pitchTracker.frequency()
        guard f >= 75, f <= 750, f.isFinite else {
            detectedNote = "—"
            // Don't jerk pitch on silent or unvoiced sounds.
            return
        }
        let midi = 69 + 12 * log2(f / 440)
        let scale: Set<Int> = minor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]
        let rounded = Int(midi.rounded())
        var nearest = rounded
        var distance = Double.infinity
        for n in (rounded - 6)...(rounded + 6) {
            let pc = ((n - root) % 12 + 12) % 12
            let delta = abs(Double(n) - midi)
            if scale.contains(pc), delta < distance {
                nearest = n
                distance = delta
            }
        }
        let labels = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        detectedNote = labels[((nearest % 12) + 12) % 12]
        // Avoid abrupt shifts that create jumps on detected octave mistakes.
        let desired = correctionOn ? Float(max(-300, min(300, (Double(nearest) - midi) * 100 * correction))) : 0
        lastPitchCents += (desired - lastPitchCents) * 0.48
        pitchUnit.pitch = lastPitchCents
        pitchStatus = correctionOn ? "Basic correction active (monitor only)" : "Correction bypassed"
    }

    func importBeat() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.audio]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            beat = try AVAudioFile(forReading: url)
            if let beat {
                duration = Double(beat.length) / beat.processingFormat.sampleRate
                title = url.lastPathComponent
                position = 0
            }
        } catch { status = error.localizedDescription }
    }
    func start() {
        guard ready, !started, beat != nil else { return }
        do {
            let dir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneTake/\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            folder = dir
            let url = dir.appendingPathComponent("Raw session.caf")
            let format = engine.inputNode.outputFormat(forBus: 0)
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            capture.lock.lock()
            capture.file = file
            capture.frames = 0
            capture.lock.unlock()
            rawURL = url
            started = true
            play()
        } catch { status = error.localizedDescription }
    }
    func tick() {
        applyCorrection()
        if playing, let time = player.lastRenderTime, let p = player.playerTime(forNodeTime: time) {
            position = min(duration, origin + Double(p.sampleTime) / p.sampleRate)
            if position >= duration - 0.03 {
                seal(false)
                player.stop()
                playing = false
                position = 0
            }
        }
        capture.lock.lock()
        let err = capture.error
        capture.lock.unlock()
        if let err { status = err }
    }
    func play() {
        guard started, let beat else { return }
        if position >= duration - 0.01 { position = 0 }
        player.stop()
        origin = position
        rawOrigin = capture.count()
        let start = AVAudioFramePosition(position * beat.processingFormat.sampleRate)
        let length = min(Int64(UInt32.max), beat.length - start)
        guard length > 0 else { return }
        player.scheduleSegment(beat, startingFrame: start, frameCount: AVAudioFrameCount(length), at: nil)
        player.play()
        playing = true
    }
    func seal(_ accepted: Bool) {
        guard playing else { return }
        let end = capture.count()
        let elapsed = min(max(0, position - origin), Double(end - rawOrigin) / rate)
        guard elapsed > 0.03 else { return }
        takes.append(VocalTake(layer: layer, start: origin, end: origin + elapsed,
                               rawStart: rawOrigin, rawEnd: rawOrigin + Int64(elapsed * rate),
                               accepted: accepted))
        origin = position
        rawOrigin = end
        save()
    }
    func keep() {
        guard playing else { return }
        let p = position
        seal(true)
        player.stop()
        playing = false
        position = p
        play()
    }
    func retry() {
        guard playing else { return }
        let p = origin
        seal(false)
        player.stop()
        playing = false
        position = p
        play()
    }
    func toggle() {
        if playing {
            seal(false)
            player.stop()
            playing = false
        } else { play() }
    }
    func seek(_ p: Double) {
        if playing {
            seal(false)
            player.stop()
            playing = false
            position = min(duration, max(0, p))
            play()
        } else {
            position = min(duration, max(0, p))
        }
    }
    func switchLayer(_ name: String) {
        let wasPlaying = playing
        if wasPlaying {
            seal(false)
            player.stop()
            playing = false
        }
        layer = name
        if wasPlaying { play() }
    }
    func save() {
        guard let folder else { return }
        do {
            try JSONEncoder().encode(takes).write(to: folder.appendingPathComponent("takes.json"), options: .atomic)
        } catch { status = error.localizedDescription }
    }
    func export() {
        guard let rawURL else { return }
        if playing { toggle() }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        guard picker.runModal() == .OK, let dest = picker.url else { return }
        do {
            let source = try AVAudioFile(forReading: rawURL)
            let fmt = source.processingFormat
            let total = Int64(duration * fmt.sampleRate)
            let block = 8192
            for name in layers {
                let url = dest.appendingPathComponent("\(name)-dry.wav")
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: fmt.sampleRate,
                    AVNumberOfChannelsKey: Int(fmt.channelCount),
                    AVLinearPCMBitDepthKey: 24,
                    AVLinearPCMIsFloatKey: false
                ]
                let output = try AVAudioFile(forWriting: url, settings: settings)
                let accepted = takes.filter { $0.accepted && $0.layer == name }
                var cursor: Int64 = 0
                while cursor < total {
                    let n = Int(min(Int64(block), total - cursor))
                    guard let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { break }
                    b.frameLength = AVAudioFrameCount(n)
                    for ch in 0..<Int(fmt.channelCount) {
                        b.floatChannelData![ch].update(repeating: 0, count: n)
                    }
                    for take in accepted {
                        let start = Int64(take.start * fmt.sampleRate)
                        let lo = max(cursor, start)
                        let hi = min(cursor + Int64(n), start + take.rawEnd - take.rawStart)
                        if hi <= lo { continue }
                        source.framePosition = take.rawStart + lo - start
                        guard let tmp = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(hi - lo)) else { continue }
                        try source.read(into: tmp, frameCount: AVAudioFrameCount(hi - lo))
                        for ch in 0..<Int(fmt.channelCount) {
                            b.floatChannelData![ch].advanced(by: Int(lo - cursor))
                                .update(from: tmp.floatChannelData![ch], count: Int(tmp.frameLength))
                        }
                    }
                    try output.write(from: b)
                    cursor += Int64(n)
                }
            }
            status = "Exported separate dry WAV stems, aligned to the beat timeline."
        } catch { status = error.localizedDescription }
    }
    func checkUpdates() {
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("update.command"),
              FileManager.default.fileExists(atPath: file.path) else { return }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("onetake-\(UUID().uuidString).command")
        do {
            try FileManager.default.copyItem(at: file, to: copy)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [copy.path, Bundle.main.bundleURL.path]
            try process.run()
        } catch { status = error.localizedDescription }
    }
}

struct MainView: View {
    @StateObject private var model = Studio()
    @State private var newLayer = ""
    @State private var loading = true
    @AppStorage("onetake.key.retry.v2") private var retryKey = "left"
    @AppStorage("onetake.key.lock.v2") private var lockKey = "right"
    @State private var shortcutsExpanded = false
    @FocusState private var layerNameFocused: Bool
    @State private var keyMonitor: Any?
    private let shortcutOptions = ["left", "right"] + Array("abcdefghijklmnopqrstuvwxyz").map { String($0) }
    private func shortcutName(_ value: String) -> String {
        if value == "left" { return "←" }
        if value == "right" { return "→" }
        return value.uppercased()
    }
    private func matchesShortcut(_ event: NSEvent, binding: String) -> Bool {
        if binding == "left" { return event.keyCode == 123 }
        if binding == "right" { return event.keyCode == 124 }
        return event.charactersIgnoringModifiers?.lowercased() == binding
    }
    private func installShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard model.playing, NSApp.keyWindow != nil,
                  !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.control),
                  !event.modifierFlags.contains(.option) else { return event }
            if matchesShortcut(event, binding: retryKey) {
                layerNameFocused = false
                model.retry()
                return nil
            }
            if matchesShortcut(event, binding: lockKey) {
                layerNameFocused = false
                model.keep()
                return nil
            }
            return event
        }
    }
    private func checkRelease() async {
        defer { loading = false }
        guard let url = URL(string: "https://api.github.com/repos/AustinBoath/OneTake/releases/latest") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 7
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let latest = json["tag_name"] as? String else { return }
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0"
        let a = latest.trimmingCharacters(in: CharacterSet(charactersIn: "v")).split(separator: ".").compactMap { Int($0) }
        let b = current.split(separator: ".").compactMap { Int($0) }
        if a.count == 3 && b.count == 3 && (
            a[0] > b[0] || a[0] == b[0] && a[1] > b[1] ||
            a[0] == b[0] && a[1] == b[1] && a[2] > b[2]
        ) { model.checkUpdates() }
    }
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading) {
                    Text("OneTake").font(.largeTitle.bold())
                    Text("v0.4.3 · CREATE NOW. PRODUCE LATER.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check updates") { model.checkUpdates() }
                Button("Import beat") { model.importBeat() }
                Button("Start session") { model.start() }.buttonStyle(.borderedProminent)
                    .disabled(!model.ready || model.started || model.duration == 0)
            }
            HStack {
                Text(model.title).font(.headline)
                Spacer()
                Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 12) {
                Picker("Microphone", selection: Binding(get: { model.selectedInput },
                        set: { model.choose($0, input: true) })) {
                    ForEach(model.inputs) { d in Text(d.name).tag(d.id) }
                }
                Picker("Headphones", selection: Binding(get: { model.selectedOutput },
                        set: { model.choose($0, input: false) })) {
                    ForEach(model.outputs) { d in Text(d.name).tag(d.id) }
                }
                Toggle("Live monitor", isOn: $model.monitoring).onChange(of: model.monitoring) { value in
                    model.updateLevels()
                }
                Button("Refresh") { model.refreshDevices() }
            }
            HStack {
                Picker("Key", selection: $model.root) {
                    ForEach(0..<12) { i in
                        Text(["C","C♯","D","E♭","E","F","F♯","G","A♭","A","B♭","B"][i]).tag(i)
                    }
                }.frame(width: 110)
                Toggle("Minor", isOn: $model.minor)
                Toggle("Pitch correction", isOn: $model.correctionOn).toggleStyle(.switch)
                Text("Strength").font(.caption)
                Slider(value: $model.correction, in: 0...1).frame(maxWidth: 120)
                Text(model.detectedNote).font(.caption.monospacedDigit()).frame(width: 25)
                Spacer()
                Picker("Layer", selection: Binding(get: { model.layer }, set: { model.switchLayer($0) })) {
                    ForEach(model.layers, id: \.self) { Text($0).tag($0) }
                }.frame(width: 180)
            }
            HStack(spacing: 12) {
                Label("Mic gain", systemImage: "mic.fill").font(.caption)
                Slider(value: $model.micGainDB, in: 0...18, step: 1).frame(maxWidth: 110)
                Text("+\(Int(model.micGainDB)) dB").font(.caption.monospacedDigit()).frame(width: 50)
                Label("Voice", systemImage: "waveform").font(.caption)
                Slider(value: $model.voiceLevel, in: 0...1).frame(maxWidth: 110)
                Label("Beat", systemImage: "music.note").font(.caption)
                Slider(value: $model.beatLevel, in: 0...1).frame(maxWidth: 110)
            }
            .onChange(of: model.micGainDB) { _ in model.updateLevels() }
            .onChange(of: model.voiceLevel) { _ in model.updateLevels() }
            .onChange(of: model.beatLevel) { _ in model.updateLevels() }
            Text(model.pitchStatus).font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text("MULTITRACK").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Circle().fill(.orange).frame(width: 10, height: 10)
                Text("Recording").font(.caption)
                Circle().fill(.green).frame(width: 10, height: 10)
                Text("Locked").font(.caption)
                Circle().fill(.gray).frame(width: 10, height: 10)
                Text("Archived").font(.caption)
            }
            GeometryReader { geometry in
                let trackWidth = max(1, geometry.size.width - 132)
                VStack(spacing: 6) {
                    ForEach(model.layers, id: \.self) { name in
                        HStack(spacing: 10) {
                            Text(name).lineLimit(1).frame(width: 120, alignment: .leading)
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.06))
                                ForEach(model.takes.filter { $0.layer == name }) { take in
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(take.accepted ? .green : .gray)
                                        .frame(width: max(2, trackWidth * (take.end - take.start) / max(1, model.duration)))
                                        .offset(x: trackWidth * take.start / max(1, model.duration))
                                }
                                if model.playing && model.layer == name {
                                    RoundedRectangle(cornerRadius: 3).fill(.orange.opacity(0.7))
                                        .frame(width: max(2, trackWidth * (model.position - model.origin) / max(1, model.duration)))
                                        .offset(x: trackWidth * model.origin / max(1, model.duration))
                                }
                                Rectangle().fill(.white).frame(width: 2)
                                    .offset(x: trackWidth * model.position / max(1, model.duration))
                            }.frame(height: 56).clipped()
                        }
                    }
                }
            }
            Slider(value: Binding(get: { model.position }, set: { model.seek($0) }),
                   in: 0...max(0.01, model.duration))
            HStack {
                Text(String(format: "%.1f / %.1f s", model.position, model.duration)).monospacedDigit()
                Spacer()
                Button("−4 bars") { model.seek(model.position - 960 / max(1, model.bpm)) }
                Button(model.playing ? "Pause beat" : "Play beat") { model.toggle() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("+4 bars") { model.seek(model.position + 960 / max(1, model.bpm)) }
                TextField("BPM", value: $model.bpm, format: .number).frame(width: 60)
            }.disabled(!model.started)
            HStack(spacing: 14) {
                Button("\(shortcutName(retryKey)) · Retry / archive") {
                    layerNameFocused = false
                    model.retry()
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                Button("\(shortcutName(lockKey)) · Lock take & continue") {
                    layerNameFocused = false
                    model.keep()
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .buttonStyle(.borderedProminent).tint(.green)
            }.disabled(!model.playing)
            DisclosureGroup("Keyboard shortcuts", isExpanded: $shortcutsExpanded) {
                HStack(spacing: 18) {
                    Picker("Retry", selection: $retryKey) {
                        ForEach(shortcutOptions.filter { $0 != lockKey }, id: \.self) { key in
                            Text(shortcutName(key)).tag(key)
                        }
                    }.frame(width: 170)
                    Picker("Lock take", selection: $lockKey) {
                        ForEach(shortcutOptions.filter { $0 != retryKey }, id: \.self) { key in
                            Text(shortcutName(key)).tag(key)
                        }
                    }.frame(width: 190)
                    Button("Reset defaults") {
                        retryKey = "left"
                        lockKey = "right"
                    }
                    Spacer()
                    Text("Shortcuts work while recording, even if a text field was selected.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("New layer", text: $newLayer).frame(width: 150)
                    .focused($layerNameFocused)
                    .onSubmit { layerNameFocused = false }
                Button("Add layer") {
                    let name = newLayer.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
                    if !name.isEmpty && !model.layers.contains(name) { model.layers.append(name); newLayer = "" }
                    layerNameFocused = false
                }
                Spacer()
                Button("Open raw session") { if let folder = model.folder { NSWorkspace.shared.open(folder) } }
                Button("Export dry WAV stems") { model.export() }
                    .buttonStyle(.borderedProminent).disabled(!model.started)
            }
            DisclosureGroup("Take history (nothing deleted)") {
                ScrollView {
                    ForEach(model.takes.reversed()) { take in
                        HStack {
                            Text(take.layer)
                            Text(String(format: "%.1f–%.1f s", take.start, take.end))
                            Spacer()
                            Button(take.accepted ? "Unlock" : "Lock") {
                                if let i = model.takes.firstIndex(where: { $0.id == take.id }) {
                                    model.takes[i].accepted.toggle()
                                    model.save()
                                }
                            }
                        }
                    }
                }.frame(maxHeight: 100)
            }
        }
        .padding(20)
        .frame(minWidth: 880, minHeight: 660)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .overlay {
            if loading {
                ZStack {
                    Color(red: 0.05, green: 0.06, blue: 0.08)
                    VStack(spacing: 18) {
                        Image(systemName: "waveform").font(.system(size: 65)).foregroundStyle(.orange)
                        Text("OneTake").font(.system(size: 42, weight: .bold))
                        Text("CREATE NOW. PRODUCE LATER.").font(.caption).tracking(2)
                        ProgressView()
                        Text("Checking for updates…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { installShortcuts() }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        }
        .onChange(of: model.playing) { playing in
            if playing { layerNameFocused = false }
        }
        .task {
            await checkRelease()
            await model.activate()
        }
    }
}

@main struct OneTakeApp: App {
    var body: some Scene { WindowGroup { MainView() } }
}