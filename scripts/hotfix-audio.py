#!/usr/bin/env python3
"""Repair v0.3.0 source generated from early VibeStudio versions.
Idempotent; preserves all local recordings and user session folders.
"""
from pathlib import Path
p=Path("Sources/VibeStudio/VibeStudio.swift")
s=p.read_text()
backup=p.with_name("VibeStudio.before-audio-hotfix.swift.txt")
if not backup.exists():
    backup.write_text(s)

if "struct OneTakeAudioDevice" not in s:
    raise SystemExit("OneTake feature patch has not been applied yet")

# The early model declares all properties in one long line; the feature patch
# previously looked for @Published var ready at the start of a declaration.
props="""    @Published var inputDevices: [OneTakeAudioDevice] = []
    @Published var outputDevices: [OneTakeAudioDevice] = []
    @Published var selectedInput: AudioDeviceID = 0
    @Published var selectedOutput: AudioDeviceID = 0
    @Published var ready = false
    var initializing = false
"""
if "@Published var inputDevices:" not in s:
    anchor="    func refreshDevices()"
    if anchor not in s:
        raise SystemExit("Missing refreshDevices()")
    s=s.replace(anchor,props+anchor,1)

# Ensure activation is independent from importing an instrumental. If this
# source already includes proper v0.2 activation, retain it.
if "func activate() async" not in s:
    activation="""    func activate() async {
        guard !ready, !initializing else { return }
        initializing = true
        defer { initializing = false }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            status = "Microphone permission denied."
            return
        }
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            status = "No compatible microphone format."
            return
        }
        rate = fmt.sampleRate
        do {
            engine.attach(player)
            engine.attach(monitorMixer)
            engine.connect(input, to: monitorMixer, format: nil)
            engine.connect(monitorMixer, to: engine.mainMixerNode, format: nil)
            engine.connect(player, to: engine.mainMixerNode, format: nil)
            input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [capture] buffer, _ in
                capture.lock.lock()
                defer { capture.lock.unlock() }
                if let file = capture.file {
                    do {
                        try file.write(from: buffer)
                        capture.frames += Int64(buffer.frameLength)
                    } catch {
                        capture.error = error.localizedDescription
                    }
                }
            }
            updateFX()
            try engine.start()
            ready = true
            status = "Dry microphone monitoring active. Pitch correction is temporarily disabled."
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.tick() }
            }
        } catch {
            status = "Monitoring startup failed: " + error.localizedDescription
        }
    }
"""
    anchor="    func refreshDevices()"
    s=s.replace(anchor,activation+anchor,1)

# Older start() implemented its own engine creation, conflicting with the
# separately initialised microphone. Replace only that original one-line method.
import re
start_pattern=r"(?m)^    func start\(\) \{ guard !started, let beat else \{return\}; Task \{.*?\}\s*\}\s*$"
replacement="""    func start() {
        guard ready, !started, beat != nil else { return }
        do {
            let dir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneTake/\\(UUID().uuidString)")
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
            status = "Recording continuously • all takes preserved"
        } catch {
            status = error.localizedDescription
        }
    }
"""
s,n=re.subn(start_pattern,lambda _: replacement,s,count=1,flags=re.DOTALL)
if n==0 and 'guard ready, !started, beat != nil' not in s and 'guard ready, !started, beat != nil else' not in s:
    raise SystemExit("Could not identify original start() method safely")

# The updater uses AppKit NSAlert and SwiftURLSession, already imported in this source.
# Refresh the dropdowns at startup regardless of whether activation came from
# the original VibeStudio version or from the migrated code.
s=s.replace(".task { await checkOnLaunch(); await s.activate() }",
            ".task { s.refreshDevices(); await checkOnLaunch(); await s.activate() }")

p.write_text(s)
print("OneTake hotfix applied: device state + independent microphone startup + safe capture")
