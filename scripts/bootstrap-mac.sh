#!/bin/bash
set -euo pipefail
ROOT="$HOME/Downloads"
SOURCE="$ROOT/VibeStudio"
DEST="$ROOT/OneTake"
REPO="https://github.com/AustinBoath/OneTake.git"
if [ ! -f "$SOURCE/Sources/VibeStudio/VibeStudio.swift" ]; then
 echo "Missing $SOURCE/Sources/VibeStudio/VibeStudio.swift" >&2
 exit 1
fi
for cmd in git swift python3; do command -v "$cmd" >/dev/null || { echo "Missing $cmd"; exit 1; }; done
if [ -d "$DEST/.git" ]; then
 cd "$DEST"
 git pull --ff-only
else
 git clone "$REPO" "$DEST"
 cd "$DEST"
fi
mkdir -p Sources/VibeStudio scripts
cp "$SOURCE/Package.swift" Package.swift
cp "$SOURCE/Sources/VibeStudio/VibeStudio.swift" Sources/VibeStudio/VibeStudio.swift
/usr/bin/curl -fsSL https://raw.githubusercontent.com/AustinBoath/OneTake/main/scripts/update.command -o scripts/update.command
/usr/bin/curl -fsSL https://raw.githubusercontent.com/AustinBoath/OneTake/main/build.command -o build.command
chmod +x build.command scripts/update.command
/usr/bin/curl -fsSL https://raw.githubusercontent.com/AustinBoath/OneTake/main/scripts/patch-features.py -o scripts/patch-features.py
/usr/bin/python3 - <<'PY'
from pathlib import Path
p=Path("Sources/VibeStudio/VibeStudio.swift")
s=p.read_text()
# Keep local diagnostic modifications and recording session data intact.
s=s.replace('Text("VibeStudio").font(', 'Text("OneTake").font(')
s=s.replace('"VibeStudio/\\(UUID().uuidString)"','"OneTake/\\(UUID().uuidString)"')
# If source is pre-v0.2, apply concurrency and expression patches where needed.
old='let target = (Int(note.rounded())-6...Int(note.rounded())+6).filter { scale.contains((($0-root)%12+12)%12) }.min { abs(Double($0)-note) < abs(Double($1)-note) } ?? Int(note.rounded())'
new='''let roundedNote = Int(note.rounded())
        var target = roundedNote
        var bestDistance = Double.infinity
        for candidate in (roundedNote - 6)...(roundedNote + 6) {
            let pitchClass = ((candidate-root)%12+12)%12
            let delta = abs(Double(candidate)-note)
            if scale.contains(pitchClass) && delta < bestDistance {
                target = candidate
                bestDistance = delta
            }
        }'''
s=s.replace(old,new)
s=s.replace('Task { @MainActor in self?.tick() }','Task { @MainActor [weak self] in self?.tick() }')
# Add explicit version display and an update button. The updater is run
# outside the app bundle, allowing the running app to be replaced.
method='''    func checkForUpdates() {
        guard let resource = Bundle.main.resourceURL?.appendingPathComponent("update.command"),
              FileManager.default.fileExists(atPath: resource.path) else { return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("OneTake-updater-\\(UUID().uuidString).command")
        do {
            try FileManager.default.copyItem(at: resource, to: temp)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [temp.path, Bundle.main.bundleURL.path]
            try process.run()
        } catch {
            NSAlert(error: error).runModal()
        }
    }
'''
if 'func checkForUpdates()' not in s:
    anchor='    func importBeat()'
    if anchor not in s:
        raise SystemExit("Could not locate Studio.importBeat(). Check source version.")
    s=s.replace(anchor,method+anchor,1)
if 'Button("Check updates"' not in s:
    original='Button("Import beat",action:s.importBeat)'
    modified='Button("Check updates",action:s.checkForUpdates); Button("Import beat",action:s.importBeat)'
    if original not in s:
        raise SystemExit("Cannot find Import beat button, update UI manually.")
    s=s.replace(original,modified,1)
s=s.replace('Text("CREATE NOW. PRODUCE LATER.")','Text("v0.3.0 • CREATE NOW. PRODUCE LATER.")')
p.write_text(s)
PY
# Repair the malformed literal backslash-n left by the original patch generator.
python3 - <<'PY'
from pathlib import Path
p = Path("scripts/patch-features.py")
s = p.read_text()
s = s.replace(chr(92) + "n" + "p.write_text(s)", "p.write_text(s)")
p.write_text(s)
PY
python3 -m py_compile scripts/patch-features.py
python3 scripts/patch-features.py
/usr/bin/curl -fsSL https://raw.githubusercontent.com/AustinBoath/OneTake/main/scripts/hotfix-audio.py -o scripts/hotfix-audio.py
python3 -m py_compile scripts/hotfix-audio.py
python3 scripts/hotfix-audio.py
echo "Building OneTake v0.3.0..."
./build.command
mkdir -p "$HOME/Applications"
if [ -d "/Applications/OneTake.app" ] && [ -w "/Applications" ]; then
 APP="/Applications/OneTake.app"
else
 APP="$HOME/Applications/OneTake.app"
fi
if [ -e "$APP" ]; then mv "$APP" "$APP.backup-$(date +%Y%m%d%H%M%S)"; fi
/usr/bin/ditto OneTake.app "$APP"
/usr/bin/open "$APP"
echo "Installed $APP"
echo "Uploading source to GitHub..."
git add Package.swift Sources build.command scripts/update.command
git diff --cached --quiet || git -c user.name="OneTake Bootstrap" -c user.email="onetake@users.noreply.github.com" commit -m "Bootstrap OneTake v0.3.0 from existing VibeStudio source"
git push origin main
if ! git rev-parse -q --verify refs/tags/v0.3.0 >/dev/null; then
 git tag v0.3.0
 git push origin v0.3.0
fi
echo "OneTake installed. GitHub Actions will produce the v0.3.0 release."
echo "Future updates: click Check updates inside OneTake."
