#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
VERSION="0.3.0"
swift build -c release
APP="$PWD/OneTake.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/VibeStudio" "$APP/Contents/MacOS/VibeStudio"
cp scripts/update.command "$APP/Contents/Resources/update.command"
chmod +x "$APP/Contents/Resources/update.command"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VibeStudio</string>
<key>CFBundleIdentifier</key><string>io.github.austinboath.onetake</string>
<key>CFBundleName</key><string>OneTake</string>
<key>CFBundleDisplayName</key><string>OneTake</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSMicrophoneUsageDescription</key><string>Capture dry vocals and monitor pitch correction.</string>
</dict></plist>
PLIST
/usr/bin/codesign --force --deep --sign - "$APP"
echo "Created $APP (v$VERSION)"
if [ "${1:-}" = "--open" ]; then /usr/bin/open "$APP"; fi
