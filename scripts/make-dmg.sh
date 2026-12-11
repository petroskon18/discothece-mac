#!/bin/zsh
# Makes build/Discothece-<version>.dmg from a fresh universal release build.
#   scripts/build-ffmpeg.sh   # once, for the bundled FFmpeg
#   scripts/make-dmg.sh
# The build is signed ad hoc and not notarized (owner's decision for 1.0), so the disk image
# carries a short note on opening the app the first time.
set -euo pipefail
cd "${0:A:h}/.."

scripts/bundle.sh release
version=$(cat VERSION)
app="build/Discothēcē.app"
dmg=build/Discothece-$version.dmg
stage=build/dmg-stage

rm -rf $stage "$dmg"
mkdir -p $stage
ditto "$app" "$stage/Discothēcē.app"
ln -s /Applications $stage/Applications
cat > "$stage/Opening the first time.txt" <<'EOF'
Discothēcē isn't notarized by Apple, so macOS stops it the first time:

1. Drag Discothēcē to Applications and open it. macOS says it can't check the app; press Done.
2. Open System Settings → Privacy & Security, scroll down, and press "Open Anyway" next to
   Discothēcē. Confirm with your password or Touch ID.

You only do this once per version. On macOS 14 you can instead right-click the app,
choose Open, and press Open.

Source code and help: https://github.com/petroskon18/discothece-mac
EOF

hdiutil create -volname "Discothēcē $version" -srcfolder $stage -fs HFS+ -format UDZO -ov "$dmg" >/dev/null
rm -rf $stage
(cd "$(dirname "$dmg")" && shasum -a 256 "$(basename "$dmg")") | tee "$dmg.sha256"
ls -lh "$dmg"
