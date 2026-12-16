#!/bin/zsh
# Runs the built app with one command-line check and prints its report, e.g. `scripts/probe.sh --selftest`.
# Launches through `open` so macOS applies Friday's own permissions (not the terminal's).
# --scratch: use a fresh, empty data folder instead of ~/.friday (FRIDAY_DATA_DIR).
set -euo pipefail
APP="${FRIDAY_APP_OUT:-${0:A:h}/../build/Friday.app}"
[[ -d "$APP" ]] || { echo "No app at $APP. Build it first: make app"; exit 1; }
ENVARGS=()
if [[ "${1:-}" == "--scratch" ]]; then
  shift
  DATA="$(mktemp -d -t friday-data)"
  ENVARGS=(--env "FRIDAY_DATA_DIR=$DATA")
  echo "data folder: $DATA"
fi
[[ $# -ge 1 ]] || { echo "usage: $0 [--scratch] --selftest|--prompt-check|--hands-probe|--demo-ui|…"; exit 2; }
OUT="$(mktemp -t friday-probe)"
open -n -W "${ENVARGS[@]}" --stdout "$OUT" --stderr "$OUT" "$APP" --args "$@"
cat "$OUT"
