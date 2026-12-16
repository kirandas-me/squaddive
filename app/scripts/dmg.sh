#!/bin/zsh
# Builds the download: app/build/dist/Friday.dmg and its SHA256SUMS.
# `dmg.sh --draft` also puts both on a draft GitHub release. Nobody sees a draft until you publish it on GitHub.
set -euo pipefail
ROOT="${0:A:h}/.."
OUT="$ROOT/build/dist"
STAGE="$(mktemp -d -t friday-dmg)"
trap '/bin/rm -rf "${STAGE:?}"' EXIT
mkdir -p "$OUT"

FRIDAY_DIST=1 FRIDAY_APP_OUT="$STAGE/Friday.app" "$ROOT/scripts/build-app.sh" release
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$STAGE/Friday.app/Contents/Info.plist")"

# Nothing from the Mac it was built on may travel with it.
if grep -rqa "$HOME" "$STAGE/Friday.app"; then echo "error: the app contains a path from this Mac ($HOME)"; exit 1; fi
if grep -rqaE 'sk-ant-api[0-9]{2}-[A-Za-z0-9_-]{20}|sk-proj-[A-Za-z0-9_-]{20}' "$STAGE/Friday.app"; then echo "error: the app contains something that looks like an API key"; exit 1; fi
codesign --verify --deep --strict "$STAGE/Friday.app"

ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname "Friday" -srcfolder "$STAGE" -format UDZO "$OUT/Friday.dmg"
(cd "$OUT" && shasum -a 256 Friday.dmg > SHA256SUMS)
echo "Friday $VERSION: $OUT/Friday.dmg ($(du -h "$OUT/Friday.dmg" | cut -f1 | tr -d ' '))"

if [[ "${1:-}" == "--draft" ]]; then
  NOTES="$ROOT/../docs/releases/v$VERSION.md"
  [[ -f "$NOTES" ]] || { echo "error: write the release notes first: docs/releases/v$VERSION.md"; exit 1; }
  if gh release view "v$VERSION" >/dev/null 2>&1; then
    [[ "$(gh release view "v$VERSION" --json isDraft -q .isDraft)" == true ]] || { echo "error: v$VERSION is already published. Raise VERSION in scripts/build-app.sh."; exit 1; }
    gh release upload "v$VERSION" "$OUT/Friday.dmg" "$OUT/SHA256SUMS" --clobber
    gh release edit "v$VERSION" --notes-file "$NOTES"
  else
    gh release create "v$VERSION" "$OUT/Friday.dmg" "$OUT/SHA256SUMS" --draft --target main --title "Friday $VERSION" --notes-file "$NOTES"
  fi
fi
