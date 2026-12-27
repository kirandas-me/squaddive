#!/bin/sh
# For .github/workflows/release.yml: prints "true" when the current VERSION still has to be built, "false" when it's already out.
# - A merge to main builds until the version has a tag. After that the files must stay the ones of the tagged commit.
# - A pushed tag builds until its release is published. Publishing a draft makes the tag, and that must not build it again.
# - Anything else, like a manual run or a pull request, always builds.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TAG="v$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/app/scripts/build-app.sh")"
[ "$TAG" != v ] || { echo "error: no VERSION in app/scripts/build-app.sh" >&2; exit 1; }

# Whether GitHub has this. Any answer but yes or no is an error, not a guess.
has() {
  if out="$(gh api "repos/$GITHUB_REPOSITORY/$1" --silent 2>&1)"; then return 0; fi
  case "$out" in *"HTTP 404"*) return 1 ;; *) echo "error: $out" >&2; exit 1 ;; esac
}

BUILD=true
if [ "$GITHUB_EVENT_NAME" = push ]; then
  if [ "$GITHUB_REF_TYPE" = tag ]; then
    if has "releases/tags/$GITHUB_REF_NAME"; then BUILD=false; fi    # GitHub doesn't list drafts here
  elif has "git/ref/tags/$TAG"; then
    BUILD=false
  fi
fi
[ "$BUILD" = true ] || echo "::notice::$TAG is already out or tagged, so there is nothing to build. Raise VERSION in app/scripts/build-app.sh to start the next release." >&2
echo "$BUILD"
