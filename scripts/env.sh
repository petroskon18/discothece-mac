# Sourced by the other scripts. Works with Xcode or with only the Command Line Tools.
#
# Without Xcode, two things need help:
# - the Swift Testing macro plugin sits in a folder the compiler doesn't search;
# - the macOS 27 SDK turns SwiftUI's @State into a macro whose plugin ships only with Xcode,
#   so we build against the newest macOS 26 SDK instead (the app targets macOS 14 either way).
SWIFT_EXTRA=()
if [[ "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
  clt=/Library/Developer/CommandLineTools
  plugins=$clt/usr/lib/swift/host/plugins/testing
  [[ -d $plugins ]] && SWIFT_EXTRA+=(-Xswiftc -plugin-path -Xswiftc $plugins)
  sdk=$(find $clt/SDKs -maxdepth 1 -name 'MacOSX26*.sdk' | sort -V | tail -1)
  [[ -n $sdk ]] && export SDKROOT=$sdk
fi
