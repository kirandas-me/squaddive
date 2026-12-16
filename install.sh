#!/bin/sh
# Installs Friday on a Mac:
#
#   curl -fsSL https://raw.githubusercontent.com/kiran-firedrill/friday/main/install.sh | sh
#
# It downloads the latest release from GitHub, checks it against that release's SHA256SUMS, and copies Friday.app into
# Applications. No sudo. Run it again to update; your settings and agents' memory (~/.friday) are left alone.
set -eu

BASE="${FRIDAY_INSTALL_FROM:-https://github.com/kiran-firedrill/friday/releases/latest/download}"
DIR="${FRIDAY_INSTALL_DIR:-/Applications}"

fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

main() {
  [ "$(uname -s)" = Darwin ] || fail "Friday runs on macOS only."
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || fail "Friday needs a Mac with Apple silicon (M1 or newer)."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "Friday needs macOS 14 or newer. This Mac has $(sw_vers -productVersion)."
  if [ ! -w "$DIR" ]; then DIR="$HOME/Applications"; mkdir -p "$DIR"; fi

  TMP="$(mktemp -d)"
  MNT="$TMP/mount"
  trap 'hdiutil detach "$MNT" -quiet 2>/dev/null || true; rm -rf "${TMP:?}"' EXIT
  mkdir "$MNT"

  echo "Downloading Friday…"
  curl -fSL --progress-bar "$BASE/Friday.dmg" -o "$TMP/Friday.dmg" || fail "the download failed."
  curl -fsSL "$BASE/SHA256SUMS" -o "$TMP/SHA256SUMS" || fail "the checksum file didn't download."
  (cd "$TMP" && grep ' Friday.dmg$' SHA256SUMS | shasum -a 256 -c - >/dev/null 2>&1) || fail "the download doesn't match its checksum, so nothing was installed. Try again."
  echo "Checksum matches."

  hdiutil attach "$TMP/Friday.dmg" -nobrowse -readonly -quiet -mountpoint "$MNT"
  ditto "$MNT/Friday.app" "$DIR/.Friday.new.app"
  codesign --verify --deep --strict "$DIR/.Friday.new.app" || { rm -rf "${DIR:?}/.Friday.new.app"; fail "the app's signature is broken."; }

  # Quit a running copy from this folder, then swap the new one in.
  pkill -f "^$DIR/Friday.app/Contents/MacOS/Friday" 2>/dev/null && sleep 2 || true
  rm -rf "${DIR:?}/Friday.app"
  mv "$DIR/.Friday.new.app" "$DIR/Friday.app"

  echo "Installed in $DIR. Opening Friday: it asks for an Anthropic or OpenAI key, then for the Mac permissions it needs."
  [ -n "${FRIDAY_INSTALL_QUIET:-}" ] || open "$DIR/Friday.app"
}

main "$@"
