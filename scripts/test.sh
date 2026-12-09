#!/bin/zsh
# Runs the unit tests (Swift Testing).
set -euo pipefail
cd "${0:A:h}/.."
source scripts/env.sh
swift test "${SWIFT_EXTRA[@]}" "$@" 2>&1 | grep -v "ld: warning: search path"
