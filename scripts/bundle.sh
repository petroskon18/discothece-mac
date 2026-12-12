#!/bin/zsh
# Builds Discothēcē.app into build/.
#   scripts/bundle.sh            debug build for this Mac's architecture
#   scripts/bundle.sh release    universal (arm64 + x86_64) release build
# Signing (hardened runtime): $SIGN_IDENTITY if set (e.g. "Developer ID Application: …"), else the
# local "Discothece Development" certificate if you made one (scripts/make-dev-cert.sh), else ad hoc.
# With ad hoc signing macOS treats every build as a new app: audio access and the Keychain token
# have to be allowed again after each rebuild.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/env.sh

# Runs swift build; shows the log (minus harmless CLT linker noise) and stops on failure.
build_quietly() {
  mkdir -p build
  if ! swift build "$@" "${SWIFT_EXTRA[@]}" > build/swift-build.log 2>&1; then
    grep -v "ld: warning: search path" build/swift-build.log >&2
    echo "Build failed" >&2
    exit 1
  fi
  grep -E "warning:" build/swift-build.log | grep -v "ld: warning: search path" || true
}

config=${1:-debug}
version=$(cat VERSION)
build_number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
app="build/Discothēcē.app"

if [[ $config == release ]]; then
  # One scratch folder per architecture: newer SwiftPM puts both in the same Products folder.
  for arch in arm64 x86_64; do
    build_quietly -c release --arch $arch --scratch-path .build/release-$arch
  done
  bin_arm=$(swift build -c release --arch arm64 --scratch-path .build/release-arm64 --show-bin-path "${SWIFT_EXTRA[@]}")
  bin_x86=$(swift build -c release --arch x86_64 --scratch-path .build/release-x86_64 --show-bin-path "${SWIFT_EXTRA[@]}")
  binary=build/Discothece-universal
  mkdir -p build
  lipo -create "$bin_arm/Discothece" "$bin_x86/Discothece" -output $binary
  # Drop the debug map: it names every object file by its absolute build path (the builder's home folder).
  strip -S -x $binary
else
  build_quietly
  binary="$(swift build --show-bin-path "${SWIFT_EXTRA[@]}")/Discothece"
fi
[[ -x $binary ]] || { echo "Build failed" >&2; exit 1; }

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts"
cp "$binary" "$app/Contents/MacOS/Discothece"
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build_number/" Resources/Info.plist > "$app/Contents/Info.plist"
# Discogs app key and secret for "Sign in with Discogs", from a git-ignored file:
#   debug builds:   Config/discogs-app.env          (your own development app)
#   release builds: Config/discogs-app-release.env  (a separate app for published builds, which
#                   anyone can read the key out of; never falls back to the development app)
# Without the file the build still works, with personal-token sign-in only.
discogs_env=Config/discogs-app.env
[[ $config == release ]] && discogs_env=Config/discogs-app-release.env
consumer_key="" consumer_secret=""
if [[ -f $discogs_env ]]; then
  consumer_key=$(sed -n 's/^DISCOGS_CONSUMER_KEY=//p' $discogs_env | tr -d '[:space:]')
  consumer_secret=$(sed -n 's/^DISCOGS_CONSUMER_SECRET=//p' $discogs_env | tr -d '[:space:]')
elif [[ $config == release ]]; then
  echo "Note: no $discogs_env, so this release offers personal-token sign-in only" >&2
fi
/usr/libexec/PlistBuddy -c "Set :DiscogsConsumerKey $consumer_key" -c "Set :DiscogsConsumerSecret $consumer_secret" "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp Resources/Fonts/*.ttf Resources/Fonts/OFL.txt "$app/Contents/Resources/Fonts/"
printf 'APPL????' > "$app/Contents/PkgInfo"

# The LGPL FFmpeg from scripts/build-ffmpeg.sh, next to the app's own binary (FFmpegLocator looks
# there first). Required for a release; optional for debug builds, which fall back to Homebrew.
ffmpeg_dir=build/ffmpeg/universal
bundled_ffmpeg=no
if [[ -x $ffmpeg_dir/ffmpeg && -x $ffmpeg_dir/ffprobe ]]; then
  cp $ffmpeg_dir/ffmpeg $ffmpeg_dir/ffprobe "$app/Contents/MacOS/"
  mkdir -p "$app/Contents/Resources/FFmpeg"
  cp build/ffmpeg/BUILD-INFO.txt build/ffmpeg/COPYING.LGPLv2.1 "$app/Contents/Resources/FFmpeg/"
  bundled_ffmpeg=yes
elif [[ $config == release ]]; then
  echo "A release needs the bundled FFmpeg: run scripts/build-ffmpeg.sh first" >&2
  exit 1
fi
cp LICENSE THIRD_PARTY_NOTICES.md "$app/Contents/Resources/" 2>/dev/null || true

# Releases are signed ad hoc unless $SIGN_IDENTITY names a Developer ID: the local development
# certificate means nothing on other Macs.
identity=${SIGN_IDENTITY:-}
if [[ -z $identity && $config != release ]] && security find-certificate -c "Discothece Development" >/dev/null 2>&1; then
  identity="Discothece Development"
fi
timestamp=--timestamp=none
[[ $identity == "Developer ID"* ]] && timestamp=--timestamp
# Nested executables first, each with the hardened runtime, then the app.
for tool in ffmpeg ffprobe; do
  [[ -f "$app/Contents/MacOS/$tool" ]] || continue
  codesign --force --options runtime $timestamp --sign "${identity:--}" "$app/Contents/MacOS/$tool"
done
codesign --force --options runtime $timestamp \
  --entitlements Resources/Discothece.entitlements \
  --sign "${identity:--}" "$app"
codesign --verify --strict --deep "$app"
echo "Built $app ($config, $version, signed: ${identity:-ad hoc}, FFmpeg bundled: $bundled_ffmpeg, Discogs sign-in: $([[ -n $consumer_key ]] && echo yes || echo token only))"
