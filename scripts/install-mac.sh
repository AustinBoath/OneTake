#!/bin/bash
set -euo pipefail
REPO="AustinBoath/OneTake"
APP="$HOME/Applications/OneTake.app"
TMP="$(mktemp -d /tmp/onetake-install.XXXXXXXX)"
trap 'rm -rf "$TMP"' EXIT
echo "OneTake installer — checking GitHub Releases..."
HTTP=$(curl -sSL -w '%{http_code}' --connect-timeout 10 --max-time 25 "https://api.github.com/repos/$REPO/releases/latest" -o "$TMP/release.json") || { echo "Cannot reach GitHub."; exit 1; }
if [ "$HTTP" = "404" ]; then
  echo "A downloadable macOS release has not been published yet."
  echo "View release builds: https://github.com/$REPO/actions"
  exit 1
fi
[ "$HTTP" = "200" ] || { echo "GitHub returned HTTP $HTTP"; exit 1; }
python3 - "$TMP/release.json" > "$TMP/urls" <<'PY'
import sys, json
d=json.load(open(sys.argv[1]))
assets={a["name"]:a["browser_download_url"] for a in d.get("assets",[])}
for key in ("OneTake-macOS.zip","SHA256SUMS.txt"):
    url=assets.get(key)
    if not url or not url.startswith("https://github.com/AustinBoath/OneTake/releases/download/"):
        raise SystemExit("Incomplete release: "+key)
    print(url)
PY
ZIPURL="$(sed -n '1p' "$TMP/urls")"
SHAURL="$(sed -n '2p' "$TMP/urls")"
echo "Downloading signed app bundle..."
curl -fL --retry 2 "$ZIPURL" -o "$TMP/OneTake-macOS.zip"
curl -fL --retry 2 "$SHAURL" -o "$TMP/SHA256SUMS.txt"
(cd "$TMP" && shasum -a 256 -c SHA256SUMS.txt)
mkdir "$TMP/extract"
ditto -x -k "$TMP/OneTake-macOS.zip" "$TMP/extract"
NEW="$TMP/extract/OneTake.app"
[ -d "$NEW" ] || { echo "Invalid release: OneTake.app missing"; exit 1; }
BUNDLE=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$NEW/Contents/Info.plist")
[ "$BUNDLE" = "io.github.austinboath.onetake" ] || { echo "Unexpected app bundle identifier"; exit 1; }
codesign --verify "$NEW" || { echo "App code signature check failed"; exit 1; }
mkdir -p "$HOME/Applications"
if pgrep -f "/OneTake.app/Contents/MacOS/OneTake" >/dev/null; then
  echo "Quit OneTake before reinstalling, then run this command again."
  exit 1
fi
if [ -d "$APP" ]; then
  mv "$APP" "$APP.previous"
fi
if ! ditto "$NEW" "$APP"; then
  rm -rf "$APP"
  if [ -d "$APP.previous" ]; then mv "$APP.previous" "$APP"; fi
  echo "Install unsuccessful. Previous app restored."
  exit 1
fi
rm -rf "$APP.previous"
echo "Installed $APP"
open "$APP"
