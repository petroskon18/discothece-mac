#!/bin/zsh
# Builds the debug app and opens it.
set -euo pipefail
cd "${0:A:h}/.."
scripts/bundle.sh debug
pkill -x Discothece 2>/dev/null || true
open "build/Discothēcē.app"
