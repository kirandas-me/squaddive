#!/bin/zsh
# Runs the unit tests (Swift Testing). No permissions, network or model calls needed.
# With only the Command Line Tools installed (no Xcode), SwiftPM doesn't find the Testing framework on its own,
# so point it there.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/sdk.sh
EXTRA=()
DEV="$(xcode-select -p 2>/dev/null || true)"
if [[ "$DEV" == *CommandLineTools* ]]; then
  F="$DEV/Library/Developer/Frameworks"
  L="$DEV/Library/Developer/usr/lib"
  EXTRA=(-Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L")
fi
# Tests don't look into the real home folder's credentials: the sandbox guards a made-up one.
export SQUADDIVE_TEST_HOME="$(mktemp -d "${${TMPDIR:-/tmp}%/}/squaddive-test-home.XXXXXX")"
exec swift test "${EXTRA[@]}" "$@"
