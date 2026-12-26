#!/bin/sh
# Installs SquadDive on a Mac:
#
#   curl -fsSL https://raw.githubusercontent.com/kiran-firedrill/squaddive/main/install.sh | sh
#
# It downloads the latest release from GitHub, checks it against that release's SHA256SUMS, and copies SquadDive.app into
# Applications. No sudo. Run it again to update; your settings and agents' memory (~/.squaddive) are left alone.
# SQUADDIVE_INSTALL_DIR picks another folder.
set -eu

BASE="${SQUADDIVE_INSTALL_FROM:-https://github.com/kiran-firedrill/squaddive/releases/latest/download}"
DIR="${SQUADDIVE_INSTALL_DIR:-/Applications}"

fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

main() {
  [ "$(uname -s)" = Darwin ] || fail "SquadDive runs on macOS only."
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || fail "SquadDive needs a Mac with Apple silicon (M1 or newer)."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "SquadDive needs macOS 14 or newer. This Mac has $(sw_vers -productVersion)."
  if [ -n "${SQUADDIVE_INSTALL_DIR:-}" ]; then
    mkdir -p "$DIR" || true
    [ -w "$DIR" ] || fail "can't write to $DIR."
  elif [ ! -w "$DIR" ]; then DIR="$HOME/Applications"; mkdir -p "$DIR"; fi

  TMP="$(mktemp -d)"
  MNT="$TMP/mount"
  trap 'hdiutil detach "$MNT" -quiet 2>/dev/null || true; rm -rf "${TMP:?}"' EXIT
  mkdir "$MNT"

  echo "Downloading SquadDive…"
  curl -fSL --progress-bar "$BASE/SquadDive.dmg" -o "$TMP/SquadDive.dmg" || fail "the download failed."
  curl -fsSL "$BASE/SHA256SUMS" -o "$TMP/SHA256SUMS" || fail "the checksum file didn't download."
  (cd "$TMP" && grep ' SquadDive.dmg$' SHA256SUMS | shasum -a 256 -c - >/dev/null 2>&1) || fail "the download doesn't match its checksum, so nothing was installed. Try again."
  echo "Checksum matches."

  hdiutil attach "$TMP/SquadDive.dmg" -nobrowse -readonly -quiet -mountpoint "$MNT"
  rm -rf "${DIR:?}/.SquadDive.new.app"   # left by an install that was cut off
  ditto "$MNT/SquadDive.app" "$DIR/.SquadDive.new.app"
  codesign --verify --deep --strict "$DIR/.SquadDive.new.app" || { rm -rf "${DIR:?}/.SquadDive.new.app"; fail "the app's signature is broken."; }

  # Quit a running copy from this folder, then swap the new one in.
  if pkill -f "^$DIR/SquadDive.app/Contents/MacOS/SquadDive" 2>/dev/null; then sleep 2; fi
  rm -rf "${DIR:?}/SquadDive.app"
  mv "$DIR/.SquadDive.new.app" "$DIR/SquadDive.app"

  echo "Installed in $DIR. Opening SquadDive: it asks for an Anthropic or OpenAI key, then for the Mac permissions it needs."
  [ -n "${SQUADDIVE_INSTALL_QUIET:-}" ] || open "$DIR/SquadDive.app"
}

main "$@"
