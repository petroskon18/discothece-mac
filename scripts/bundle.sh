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
  for arch in arm64 x86_64; do
    build_quietly -c release --arch $arch
  done
  bin_arm=$(swift build -c release --arch arm64 --show-bin-path "${SWIFT_EXTRA[@]}")
  bin_x86=$(swift build -c release --arch x86_64 --show-bin-path "${SWIFT_EXTRA[@]}")
  binary=build/Discothece-universal
  mkdir -p build
  lipo -create "$bin_arm/Discothece" "$bin_x86/Discothece" -output $binary
else
  build_quietly
  binary="$(swift build --show-bin-path "${SWIFT_EXTRA[@]}")/Discothece"
fi
[[ -x $binary ]] || { echo "Build failed" >&2; exit 1; }

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts"
cp "$binary" "$app/Contents/MacOS/Discothece"
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build_number/" Resources/Info.plist > "$app/Contents/Info.plist"
# Discogs app key and secret for "Sign in with Discogs", from the git-ignored Config/discogs-app.env.
# Without it the build still works, with personal-token sign-in only.
consumer_key="" consumer_secret=""
if [[ -f Config/discogs-app.env ]]; then
  consumer_key=$(sed -n 's/^DISCOGS_CONSUMER_KEY=//p' Config/discogs-app.env | tr -d '[:space:]')
  consumer_secret=$(sed -n 's/^DISCOGS_CONSUMER_SECRET=//p' Config/discogs-app.env | tr -d '[:space:]')
fi
/usr/libexec/PlistBuddy -c "Set :DiscogsConsumerKey $consumer_key" -c "Set :DiscogsConsumerSecret $consumer_secret" "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp Resources/Fonts/*.ttf "$app/Contents/Resources/Fonts/"
printf 'APPL????' > "$app/Contents/PkgInfo"

identity=${SIGN_IDENTITY:-}
if [[ -z $identity ]] && security find-certificate -c "Discothece Development" >/dev/null 2>&1; then
  identity="Discothece Development"
fi
codesign --force --options runtime --timestamp=none \
  --entitlements Resources/Discothece.entitlements \
  --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app ($config, $version, signed: ${identity:-ad hoc}, Discogs sign-in: $([[ -n $consumer_key ]] && echo yes || echo token only))"
