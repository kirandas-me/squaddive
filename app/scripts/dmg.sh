#!/bin/zsh
# Builds the download: app/build/dist/SquadDive.dmg and its SHA256SUMS.
# `dmg.sh --draft` also puts both on a draft GitHub release. Nobody sees a draft until you publish it on GitHub.
# .github/workflows/release.yml runs this on GitHub for a pushed tag or a manual run.
set -euo pipefail
ROOT="${0:A:h}/.."
OUT="$ROOT/build/dist"
STAGE="$(mktemp -d -t squaddive-dmg)"
trap '/bin/rm -rf "${STAGE:?}"' EXIT
mkdir -p "$OUT"

SQUADDIVE_DIST=1 SQUADDIVE_APP_OUT="$STAGE/SquadDive.app" "$ROOT/scripts/build-app.sh" release
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$STAGE/SquadDive.app/Contents/Info.plist")"

# Nothing from the Mac it was built on may travel with it: not this checkout's path, not the user's home folder.
# On GitHub the home folder is /Users/runner, which prebuilt third-party libraries already contain, so CI checks the checkout only.
LEAKS=("${ROOT:A:h}")
[[ -z "${CI:-}" ]] && LEAKS+=("$HOME")
for p in "${LEAKS[@]}"; do
  if grep -rqaF "$p" "$STAGE/SquadDive.app"; then echo "error: the app contains a path from this Mac ($p)"; grep -rlaF "$p" "$STAGE/SquadDive.app"; exit 1; fi
done
if grep -rqaE 'sk-ant-api[0-9]{2}-[A-Za-z0-9_-]{20}|sk-proj-[A-Za-z0-9_-]{20}' "$STAGE/SquadDive.app"; then echo "error: the app contains something that looks like an API key"; exit 1; fi
codesign --verify --deep --strict "$STAGE/SquadDive.app"

ln -s /Applications "$STAGE/Applications"
# hdiutil sometimes reports "Resource busy" on build machines; a second try works.
for try in 1 2 3; do
  hdiutil create -quiet -ov -volname "SquadDive" -srcfolder "$STAGE" -format UDZO "$OUT/SquadDive.dmg" && break
  [[ $try -lt 3 ]] || exit 1
  sleep 5
done
(cd "$OUT" && shasum -a 256 SquadDive.dmg > SHA256SUMS)
echo "SquadDive $VERSION: $OUT/SquadDive.dmg ($(du -h "$OUT/SquadDive.dmg" | cut -f1 | tr -d ' '))"

if [[ "${1:-}" == "--draft" ]]; then
  NOTES="$ROOT/../docs/releases/v$VERSION.md"
  [[ -f "$NOTES" ]] || { echo "error: write the release notes first: docs/releases/v$VERSION.md"; exit 1; }
  if gh release view "v$VERSION" >/dev/null 2>&1; then
    [[ "$(gh release view "v$VERSION" --json isDraft -q .isDraft)" == true ]] || { echo "error: v$VERSION is already published. Raise VERSION in scripts/build-app.sh."; exit 1; }
    gh release upload "v$VERSION" "$OUT/SquadDive.dmg" "$OUT/SHA256SUMS" --clobber
    gh release edit "v$VERSION" --notes-file "$NOTES"
  else
    gh release create "v$VERSION" "$OUT/SquadDive.dmg" "$OUT/SHA256SUMS" --draft --target "${GITHUB_SHA:-main}" --title "SquadDive $VERSION" --notes-file "$NOTES"
  fi
fi
