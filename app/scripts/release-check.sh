#!/bin/sh
# `make release-check`: everything that can be known before publishing a release. Changes nothing.
set -u
cd "$(dirname "$0")/../.." || exit 1
BAD=0
ok() { printf '  ok    %s\n' "$1"; }
bad() { printf '  WRONG %s\n' "$1"; BAD=$((BAD + 1)); }
check() { what="$1"; shift; if out="$("$@" 2>&1)"; then ok "$what"; else bad "$what"; printf '%s\n' "$out" | tail -20 | sed 's/^/        /'; fi; }

VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' app/scripts/build-app.sh)"
TAG="v$VERSION"
HEAD="$(git rev-parse HEAD)"
echo "Checking $TAG at $(git log -1 --format='%h %s')"

if [ -z "$(git status --porcelain)" ]; then ok "nothing uncommitted"; else bad "uncommitted or untracked files: git status"; fi
if git fetch --quiet origin main 2>/dev/null; then
  if [ "$HEAD" = "$(git rev-parse FETCH_HEAD)" ]; then ok "this is origin/main"; else bad "this commit isn't origin/main: merge and pull first"; fi
else
  bad "couldn't reach origin"
fi

# The tag must be new, or already be this commit.
remote="$(git ls-remote --tags origin "refs/tags/$TAG" "refs/tags/$TAG^{}" 2>/dev/null | tail -1 | cut -f1)"
if [ -n "$remote" ] && [ "$remote" != "$HEAD" ]; then bad "$TAG is already on GitHub, at another commit: raise VERSION"; else ok "$TAG is free"; fi
if at="$(git rev-parse -q --verify "refs/tags/$TAG^{commit}")" && [ "$at" != "$HEAD" ]; then bad "your local $TAG is another commit: git tag -d $TAG"; fi

last="$(git ls-remote --tags --refs origin 'v*' 2>/dev/null | sed 's|.*refs/tags/v||' | grep -vxF "$VERSION" | sort -V | tail -1)"
if [ -n "$last" ]; then
  if [ "$(printf '%s\n%s\n' "$last" "$VERSION" | sort -V | tail -1)" = "$VERSION" ]; then ok "$VERSION is newer than $last"; else bad "$VERSION is older than $last"; fi
  git fetch --quiet origin "refs/tags/v$last:refs/tags/v$last" 2>/dev/null
  # Build numbers count commits, so they only rise if history isn't rewritten between releases.
  if git merge-base --is-ancestor "v$last" HEAD 2>/dev/null; then ok "the build number rises (v$last is behind this commit)"; else bad "v$last isn't in this history, so the build number may not rise"; fi
fi

if command -v gh >/dev/null; then
  case "$(gh release view "$TAG" --json isDraft --jq .isDraft 2>/dev/null)" in
    false) bad "$TAG is already published: raise VERSION" ;;
    true) ok "$TAG has a draft, which the workflow will update" ;;
    *) ok "$TAG has no release yet" ;;
  esac
fi

check "version, notes, secrets, links" python3 app/scripts/check-repo.py
check "scripts and workflows" app/scripts/lint.sh
echo "  …     unit tests"
check "unit tests" app/scripts/test.sh

echo
if [ "$BAD" -gt 0 ]; then echo "Not ready: $BAD to fix."; exit 1; fi
echo "Ready. GitHub drafts $TAG by itself after each merge to main. Read it on the Releases page and publish it."
