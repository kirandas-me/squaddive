#!/bin/sh
# Checks a finished download the way a user meets it, without needing any Mac permission, key or model call.
#
#   app/scripts/smoke.sh                 installs app/build/dist (or the folder given) with install.sh into a scratch folder,
#                                        makes sure a damaged download is refused, then checks the installed app
#   app/scripts/smoke.sh --app <path>    only checks that app
#
# On GitHub (CI is set) it also starts the whole app for a few seconds. On your own Mac it doesn't: that would put a second
# SquadDive on your screen.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
SERVER=""
PID=""
cleanup() {
  [ -z "$PID" ] || kill -9 "$PID" 2>/dev/null || true
  if [ -n "$SERVER" ]; then kill "$SERVER" 2>/dev/null || true; wait "$SERVER" 2>/dev/null || true; fi
  rm -rf "${TMP:?}"
}
trap cleanup EXIT
trap '' PIPE   # writing to an app that has died must end in our own message

ok() { printf '  ok  %s\n' "$1"; }
fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

# Waits up to $1 seconds for $PID to end by itself, and sets CODE to its exit code.
ends_within() {
  left="$1"
  while kill -0 "$PID" 2>/dev/null; do
    [ "$left" -gt 0 ] || return 1
    sleep 1
    left=$((left - 1))
  done
  CODE=0
  wait "$PID" || CODE=$?
  PID=""
}

check_app() {
  APP="$1"
  BIN="$APP/Contents/MacOS/SquadDive"
  plist() { /usr/libexec/PlistBuddy -c "Print $1" "$APP/Contents/Info.plist"; }
  want="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/app/scripts/build-app.sh")"
  min="$(sed -n 's/.*-ge \([0-9]*\) \].*needs macOS.*/\1/p' "$ROOT/install.sh")"

  echo "Checking $APP"
  codesign --verify --deep --strict "$APP" || fail "the signature is broken"
  ok "signature ($(codesign -dvv "$APP" 2>&1 | sed -n -e 's/^Signature=adhoc$/ad hoc/p' -e 's/^Authority=//p' | head -1))"
  # Without it macOS refuses every script of an agent that works in another app, because those run in a sandbox.
  codesign -d --entitlements - "$APP" 2>/dev/null | grep -q 'temporary-exception.apple-events' || fail "agents' scripts couldn't work in other apps"
  ok "scripts can work in apps"
  [ "$(plist CFBundleShortVersionString)" = "$want" ] || fail "the app says version $(plist CFBundleShortVersionString), build-app.sh says $want"
  [ "$(plist CFBundleVersion)" -gt 0 ] 2>/dev/null || fail "the build number isn't a number: $(plist CFBundleVersion)"
  ok "version $want, build $(plist CFBundleVersion)"
  # install.sh, the Info.plist and the program itself must agree on the oldest macOS.
  built="$(otool -l "$BIN" | awk '$1 == "minos" { print $2; exit }')"
  [ "$(plist LSMinimumSystemVersion) $built" = "$min.0 $min.0" ] ||
    fail "install.sh asks for macOS $min, Info.plist for $(plist LSMinimumSystemVersion), and the program was built for $built"
  [ "$(lipo -archs "$BIN")" = arm64 ] || fail "expected an arm64 program, got $(lipo -archs "$BIN")"
  ok "arm64, macOS $min or newer"
  outside="$(otool -L "$BIN" | awk 'NR > 1 { print $1 }' | grep -vE '^(/System/|/usr/lib/)' || true)"
  [ -z "$outside" ] || fail "the app needs a library that a user's Mac doesn't have: $outside"
  ok "needs only what macOS has"

  export SQUADDIVE_DATA_DIR="$TMP/data" SQUADDIVE_KEYCHAIN="com.agentos.shell.smoke"
  # The MCP server is the part of the app that runs without a window or permissions. It answers until its input closes.
  mkfifo "$TMP/in"
  "$BIN" --mcp < "$TMP/in" > "$TMP/out" 2> "$TMP/err" &
  PID=$!
  exec 3> "$TMP/in"
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' >&3 2>/dev/null || true
  sleep 5
  kill -0 "$PID" 2>/dev/null || { cat "$TMP/err" >&2; fail "the app stopped by itself"; }
  grep -q '"tools":\[{' "$TMP/out" || { cat "$TMP/out" "$TMP/err" >&2; fail "the app started but didn't answer"; }
  exec 3>&-
  ends_within 10 || fail "the app didn't quit"
  [ "$CODE" = 0 ] || fail "the app quit with code $CODE"
  ok "starts, answers, stays up and quits"

  # An agent's steps run while the model is still writing them. The optimizer once broke that in a way no test build shows.
  "$BIN" --stream-probe > "$TMP/stream.log" 2>&1 &
  PID=$!
  ends_within 60 || fail "an action that runs while it is written didn't finish"
  [ "$CODE" = 0 ] || { cat "$TMP/stream.log" >&2; fail "the app crashed on an action that runs while it is written (code $CODE)"; }
  ok "actions run while they are written"

  # A sandbox rule that this macOS doesn't know would stop every command and script of an agent.
  "$BIN" --sandbox-probe > "$TMP/sandbox.log" 2>&1 &
  PID=$!
  ends_within 90 || fail "the sandbox check didn't finish"
  grep -qx 'sandbox holds' "$TMP/sandbox.log" || { cat "$TMP/sandbox.log" >&2; fail "the sandbox doesn't hold, or stops ordinary work"; }
  ok "the sandbox holds, and ordinary work goes on"

  if grep -rq '"--doctor"' "$ROOT/app/Sources"; then
    "$BIN" --doctor --json > "$TMP/doctor.json" 2> "$TMP/err" &
    PID=$!
    ends_within 60 || fail "--doctor didn't finish"
    # 1 means it found something to set up, which is right on a Mac without a key or permissions.
    [ "$CODE" -le 1 ] || { cat "$TMP/err" >&2; fail "--doctor quit with code $CODE"; }
    python3 -m json.tool "$TMP/doctor.json" >/dev/null || fail "--doctor --json didn't print JSON"
    ok "--doctor --json"
  fi

  [ -n "${CI:-}" ] || return 0
  "$BIN" > "$TMP/app.log" 2>&1 &
  PID=$!
  sleep 15
  kill -0 "$PID" 2>/dev/null || { cat "$TMP/app.log" >&2; fail "the whole app stopped within 15 seconds"; }
  kill "$PID"
  ends_within 15 || fail "the whole app didn't quit"
  ok "the whole app runs for 15 seconds and quits"
}

if [ "${1:-}" = --app ]; then
  check_app "${2:?usage: smoke.sh --app <path>}"
  exit 0
fi

DIST="${1:-$ROOT/app/build/dist}"
(cd "$DIST" && shasum -a 256 -c SHA256SUMS >/dev/null) || fail "SHA256SUMS doesn't match the files in $DIST"
for f in "$DIST"/*; do
  name="$(basename "$f")"
  [ "$name" = SHA256SUMS ] || grep -q " $name\$" "$DIST/SHA256SUMS" || fail "$name isn't in SHA256SUMS"
done
ok "SHA256SUMS covers and matches every file"

mkdir "$TMP/web" "$TMP/web/bad" "$TMP/Applications"
cp "$DIST"/* "$TMP/web/"
# The same size with a few bytes changed: what a damaged or swapped download looks like.
cp "$DIST"/* "$TMP/web/bad/"
printf 'damaged' | dd of="$TMP/web/bad/SquadDive.dmg" bs=1 seek=100000 conv=notrunc 2>/dev/null
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$TMP/web" > "$TMP/server.log" 2>&1 &
SERVER=$!
PORT=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  PORT="$(sed -n 's/.* port \([0-9]*\) .*/\1/p' "$TMP/server.log")"
  [ -z "$PORT" ] || break
  sleep 1
done
[ -n "$PORT" ] || { cat "$TMP/server.log" >&2; fail "the local web server didn't start"; }

run_installer() { SQUADDIVE_INSTALL_FROM="http://127.0.0.1:$PORT$1" SQUADDIVE_INSTALL_DIR="$TMP/Applications" SQUADDIVE_INSTALL_QUIET=1 sh "$ROOT/install.sh" > "$TMP/install.log" 2>&1; }

if run_installer /bad; then fail "install.sh installed a damaged download"; fi
grep -q "doesn't match its checksum" "$TMP/install.log" || { cat "$TMP/install.log" >&2; fail "install.sh failed for another reason than the checksum"; }
[ -z "$(ls -A "$TMP/Applications")" ] || fail "install.sh left something behind after refusing a damaged download"
ok "install.sh refuses a damaged download"
run_installer "" || { cat "$TMP/install.log" >&2; fail "install.sh failed"; }
ok "install.sh installs it"
if run_installer /bad; then fail "install.sh updated to a damaged download"; fi
[ -x "$TMP/Applications/SquadDive.app/Contents/MacOS/SquadDive" ] || fail "a refused update removed the installed app"
run_installer "" || { cat "$TMP/install.log" >&2; fail "install.sh can't update an installed app"; }
[ "$(ls -A "$TMP/Applications")" = SquadDive.app ] || fail "install.sh left something behind: $(ls -A "$TMP/Applications")"
ok "install.sh keeps the app when an update is refused, and updates it when it isn't"
check_app "$TMP/Applications/SquadDive.app"
