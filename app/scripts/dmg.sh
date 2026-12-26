#!/bin/zsh
# Builds the download into app/build/dist: SquadDive.dmg, SquadDive.spdx.json (what is inside it) and SHA256SUMS of both.
# .github/workflows/release.yml runs this on GitHub for a pushed tag or a manual run. scripts/smoke.sh then installs the result
# like a user would, and scripts/draft.sh puts it on a draft release.
#
# Signed with a Developer ID (SQUADDIVE_SIGN_ID) and with SQUADDIVE_NOTARY_KEY (path of an App Store Connect .p8 key),
# SQUADDIVE_NOTARY_KEY_ID and SQUADDIVE_NOTARY_ISSUER set, the app and the DMG are also notarized by Apple and stapled.
set -euo pipefail
ROOT="${0:A:h}/.."
OUT="$ROOT/build/dist"
STAGE="$(mktemp -d -t squaddive-dmg)"
WORK="$(mktemp -d -t squaddive-notary)"
trap '/bin/rm -rf "${STAGE:?}" "${WORK:?}"' EXIT
APP="$STAGE/SquadDive.app"

NOTARIZE=""
if [[ -n "${SQUADDIVE_NOTARY_KEY:-}" ]]; then
  [[ "${SQUADDIVE_SIGN_ID:-}" == "Developer ID Application:"* ]] || { echo "error: Apple only notarizes apps signed with a Developer ID, and SQUADDIVE_SIGN_ID isn't one"; exit 1; }
  [[ -n "${SQUADDIVE_NOTARY_KEY_ID:-}" && -n "${SQUADDIVE_NOTARY_ISSUER:-}" ]] || { echo "error: notarizing also needs SQUADDIVE_NOTARY_KEY_ID and SQUADDIVE_NOTARY_ISSUER"; exit 1; }
  NOTARIZE=1
fi
/bin/rm -rf "${OUT:?}"
mkdir -p "$OUT"

# Sends a file to Apple and waits for the verdict. `submit --wait` can exit 0 on a refusal, so the status is what counts.
notarize() {
  local auth=(--key "$SQUADDIVE_NOTARY_KEY" --key-id "$SQUADDIVE_NOTARY_KEY_ID" --issuer "$SQUADDIVE_NOTARY_ISSUER") verdict id
  echo "Notarizing ${1:t}…"
  xcrun notarytool submit "$1" "${auth[@]}" --wait --timeout 30m --output-format json > "$WORK/verdict.json" || true
  verdict="$(plutil -extract status raw -o - "$WORK/verdict.json" 2>/dev/null || true)"
  [[ "$verdict" == Accepted ]] && return
  echo "error: Apple didn't accept ${1:t} (${verdict:-no answer})"
  id="$(plutil -extract id raw -o - "$WORK/verdict.json" 2>/dev/null || true)"
  [[ -z "$id" ]] || xcrun notarytool log "$id" "${auth[@]}" || true
  exit 1
}

SQUADDIVE_DIST=1 SQUADDIVE_APP_OUT="$APP" "$ROOT/scripts/build-app.sh" release
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"

# Nothing from the Mac it was built on may travel with it: not this checkout's path, not the user's home folder.
# On GitHub the home folder is /Users/runner, which prebuilt third-party libraries already contain, so CI checks the checkout only.
LEAKS=("${ROOT:A:h}")
[[ -z "${CI:-}" ]] && LEAKS+=("$HOME")
for p in "${LEAKS[@]}"; do
  if grep -rqaF "$p" "$APP"; then echo "error: the app contains a path from this Mac ($p)"; grep -rlaF "$p" "$APP"; exit 1; fi
done
if grep -rqaE 'sk-ant-api[0-9]{2}-[A-Za-z0-9_-]{20}|sk-proj-[A-Za-z0-9_-]{20}' "$APP"; then echo "error: the app contains something that looks like an API key"; exit 1; fi
codesign --verify --deep --strict "$APP"

# The app gets its own ticket too, so a copy dragged out of the DMG opens without a connection to Apple.
if [[ -n "$NOTARIZE" ]]; then
  ditto -c -k --keepParent "$APP" "$WORK/SquadDive.zip"
  notarize "$WORK/SquadDive.zip"
  xcrun stapler staple -q "$APP"
fi

ln -s /Applications "$STAGE/Applications"
# hdiutil sometimes reports "Resource busy" on build machines; a second try works.
for try in 1 2 3; do
  hdiutil create -quiet -ov -volname "SquadDive" -srcfolder "$STAGE" -format UDZO "$OUT/SquadDive.dmg" && break
  [[ $try -lt 3 ]] || exit 1
  sleep 5
done
if [[ -n "$NOTARIZE" ]]; then
  codesign --sign "$SQUADDIVE_SIGN_ID" --timestamp "$OUT/SquadDive.dmg"
  notarize "$OUT/SquadDive.dmg"
  xcrun stapler staple -q "$OUT/SquadDive.dmg"
  spctl --assess --type open --context context:primary-signature "$OUT/SquadDive.dmg"
fi

python3 "$ROOT/scripts/sbom.py" --dmg "$OUT/SquadDive.dmg" --build /private/tmp/squaddive-dist-build > "$OUT/SquadDive.spdx.json"
(cd "$OUT" && shasum -a 256 SquadDive.dmg SquadDive.spdx.json > SHA256SUMS)
echo "SquadDive $VERSION: $OUT/SquadDive.dmg ($(du -h "$OUT/SquadDive.dmg" | cut -f1 | tr -d ' '))"
