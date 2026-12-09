#!/bin/bash
set -euo pipefail
REPO="AustinBoath/OneTake"
APP="${1:-/Applications/OneTake.app}"
PLIST="$APP/Contents/Info.plist"
log(){ /usr/bin/osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"OneTake Updater\"" >/dev/null 2>&1 || true; }
fail(){ log "Update failed. Your existing app has been preserved. See: $1"; exit 1; }
[ -f "$PLIST" ] || fail "OneTake.app is not installed."
CUR=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST" 2>/dev/null || echo 0.0.0)
TMP=$(/usr/bin/mktemp -d "/tmp/onetake-update.XXXXXXXX")
trap '/bin/rm -rf "$TMP"' EXIT
HTTP=$(/usr/bin/curl -sSL --retry 2 --connect-timeout 10 --max-time 20 -w '%{http_code}' "https://api.github.com/repos/$REPO/releases/latest" -o "$TMP/release.json") || fail "Cannot reach GitHub. Check internet connection."
if [ "$HTTP" = "404" ]; then
  log "No OneTake releases have been published yet. Your installed v$CUR is unchanged."
  exit 0
fi
[ "$HTTP" = "200" ] || fail "GitHub returned HTTP $HTTP."

/usr/bin/python3 - "$TMP/release.json" "$CUR" > "$TMP/meta" <<'PY'
import sys,json
d=json.load(open(sys.argv[1]))
v=d.get("tag_name","").removeprefix("v")
def semver(s):
    try: return tuple(int(x) for x in s.split(".")[:3])
    except: return (0,0,0)
assets={a["name"]:a["browser_download_url"] for a in d.get("assets",[])}
if not v or semver(v) <= semver(sys.argv[2]):
    print("CURRENT")
else:
    for n in ("OneTake-macOS.zip","SHA256SUMS.txt"):
        if n not in assets or not assets[n].startswith("https://github.com/AustinBoath/OneTake/releases/download/"):
            raise SystemExit("Release is missing a verified download asset")
    print(v)
    print(assets["OneTake-macOS.zip"])
    print(assets["SHA256SUMS.txt"])
PY
STATUS=$(/usr/bin/head -n 1 "$TMP/meta")
if [ "$STATUS" = "CURRENT" ]; then log "You're up to date (OneTake v$CUR)."; exit 0; fi
VERSION="$STATUS"
if ! /usr/bin/osascript -e "display dialog \"OneTake v$VERSION is available (installed: v$CUR). Download and install now? Your recordings won't be touched.\" buttons {\"Cancel\",\"Install\"} default button \"Install\" with title \"OneTake Updater\"" >/dev/null 2>&1; then exit 0; fi
ZIPURL=$(/usr/bin/sed -n '2p' "$TMP/meta")
SHAURL=$(/usr/bin/sed -n '3p' "$TMP/meta")
/usr/bin/curl -fL --retry 2 "$ZIPURL" -o "$TMP/OneTake-macOS.zip" || fail "App download failed."
/usr/bin/curl -fL --retry 2 "$SHAURL" -o "$TMP/SHA256SUMS.txt" || fail "Checksum download failed."
(cd "$TMP" && /usr/bin/shasum -a 256 -c SHA256SUMS.txt) >/dev/null 2>&1 || fail "Checksum mismatch."
mkdir "$TMP/unpacked"
/usr/bin/ditto -x -k "$TMP/OneTake-macOS.zip" "$TMP/unpacked" || fail "Invalid archive."
NEW="$TMP/unpacked/OneTake.app"
[ -d "$NEW" ] || fail "Release does not contain OneTake.app."
NEWVERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$NEW/Contents/Info.plist" 2>/dev/null || echo "")
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$NEW/Contents/Info.plist" 2>/dev/null || echo "")
[ "$NEWVERSION" = "$VERSION" ] && [ "$BUNDLE" = "io.github.austinboath.onetake" ] || fail "Release metadata validation failed."
/usr/bin/codesign --verify "$NEW" >/dev/null 2>&1 || fail "Release code signature invalid."
# Close app before replacing its bundle.
for i in {1..60}; do
  if ! /usr/bin/pgrep -f '/OneTake.app/Contents/MacOS/VibeStudio' >/dev/null 2>&1; then break; fi
  /usr/bin/osascript -e 'tell application id "io.github.austinboath.onetake" to quit' >/dev/null 2>&1 || true
  /bin/sleep 1
done
if /usr/bin/pgrep -f '/OneTake.app/Contents/MacOS/VibeStudio' >/dev/null 2>&1; then fail "Quit OneTake and try again."; fi
BACKUP="$APP.backup"
[ -e "$BACKUP" ] && /bin/rm -rf "$BACKUP"
if ! /bin/mv "$APP" "$BACKUP"; then fail "Could not move existing app. Check folder permissions."; fi
if ! /usr/bin/ditto "$NEW" "$APP"; then
  /bin/rm -rf "$APP"
  /bin/mv "$BACKUP" "$APP"
  fail "Installation failed; original app restored."
fi
/bin/rm -rf "$BACKUP"
/usr/bin/open "$APP"
log "OneTake updated to v$VERSION."
