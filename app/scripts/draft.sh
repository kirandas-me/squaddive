#!/bin/sh
# Puts the files in app/build/dist (or the folder given) on a draft GitHub release for the current VERSION, with its notes.
# Nobody sees a draft until you publish it on GitHub. A published release is never changed.
# Run scripts/smoke.sh first: `make release-draft` and .github/workflows/release.yml do.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIST="${1:-$ROOT/app/build/dist}"
fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/app/scripts/build-app.sh")"
TAG="v$VERSION"
NOTES="$ROOT/docs/releases/$TAG.md"
# The tag is made here when the draft is published, so it must be the commit the files were built from.
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
[ -f "$NOTES" ] || fail "write the release notes first: docs/releases/$TAG.md"
for f in SquadDive.dmg SquadDive.spdx.json SHA256SUMS; do [ -f "$DIST/$f" ] || fail "$DIST/$f is missing"; done

if state="$(gh release view "$TAG" --json isDraft --jq .isDraft 2>/dev/null)"; then
  [ "$state" = true ] || fail "$TAG is already published. Raise VERSION in app/scripts/build-app.sh."
  gh release upload "$TAG" "$DIST/SquadDive.dmg" "$DIST/SquadDive.spdx.json" "$DIST/SHA256SUMS" --clobber
  gh release edit "$TAG" --draft --target "$COMMIT" --title "SquadDive $VERSION" --notes-file "$NOTES"
else
  gh release create "$TAG" "$DIST/SquadDive.dmg" "$DIST/SquadDive.spdx.json" "$DIST/SHA256SUMS" \
    --draft --target "$COMMIT" --title "SquadDive $VERSION" --notes-file "$NOTES"
fi
