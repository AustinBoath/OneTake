# OneTake

**Create now. Produce later.**

OneTake is a native macOS vocal sketchpad for improvising melodies over an imported instrumental. Monitor through headphones with live experimental pitch correction, capture *dry* vocals continuously, lock takes into timeline positions and export separate beat-aligned vocal WAV stems for Logic Pro.

## Versioning
Semantic versions: `MAJOR.MINOR.PATCH`. Initial updater-equipped build: `0.3.0`.

- `PATCH` (0.3.1): bug fixes
- `MINOR` (0.4.0): new features
- `MAJOR` (1.0.0): stable milestone

A tag such as `v0.3.0` triggers a macOS GitHub Actions build and a GitHub Release containing `OneTake-macOS.zip` plus `SHA256SUMS.txt`. The app checks GitHub Releases for updates, downloads a release only after user approval, validates the checksum and application metadata, backs up the installed app, then replaces/restarts it. **The updater downloads binaries, not Swift source.**

## First installation
Download or execute `scripts/install-mac.sh` on a Mac, or build locally with `./build.command`.

Native macOS SwiftUI + AVAudioEngine; macOS 13 or newer. Connect wired headphones to avoid feedback.

**Experimental:** Live pitch monitoring is not guaranteed to work with every input/output configuration. Timing/latency requires hardware testing. No production readiness claim. Unnotarized ad-hoc signed builds may trigger a first-run macOS security warning.

**Privacy:** Audio is recorded locally into the Music folder. The updater requests only public GitHub Release metadata/assets; no audio is uploaded.
