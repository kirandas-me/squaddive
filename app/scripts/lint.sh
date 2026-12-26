#!/bin/sh
# Checks the shell scripts and the GitHub workflows. sh scripts go through shellcheck; it can't read zsh, so those are only
# parsed. A missing tool is skipped on your Mac (brew install shellcheck actionlint) and an error on GitHub.
set -eu
cd "$(dirname "$0")/../.."
have() {
  command -v "$1" >/dev/null && return
  [ -z "${CI:-}" ] || { echo "error: $1 isn't installed" >&2; exit 1; }
  echo "skipped: $1 isn't installed"
  return 1
}

SH=""
ZSH=""
for f in $(git ls-files '*.sh'); do
  case "$(head -1 "$f")" in "#!/bin/sh") SH="$SH $f" ;; *) ZSH="$ZSH $f" ;; esac
done
# The file names have no spaces, so splitting the lists is safe.
# shellcheck disable=SC2086
if have shellcheck; then shellcheck $SH; echo "shellcheck:$SH"; fi
if have zsh; then
  for f in $ZSH; do zsh -n "$f"; done   # one at a time: zsh -n only reads the first file it is given
  echo "zsh -n:$ZSH"
fi
if have actionlint; then actionlint; echo "actionlint: .github/workflows"; fi
