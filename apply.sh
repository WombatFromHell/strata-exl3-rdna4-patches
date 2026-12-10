#!/usr/bin/env bash
# goal: apply the exported exl3-port patch series onto a checkout of upstream base 3c18849d1
set -euo pipefail

if [ $# -ne 1 ]; then
	echo "usage: apply.sh <target-repo-dir>" >&2
	exit 2
fi
target=$1
here=$(cd "$(dirname "$0")" && pwd)

git -C "$target" rev-parse --git-dir >/dev/null 2>&1 || {
	echo "error: $target is not a git work tree" >&2
	exit 1
}

# Top-level NNNN-*.patch only, on purpose: subdirs like quarantines/ stay out of the series.
# Do not make this recursive.
# positional params, not an array: shfmt misparses [...] inside array literals.
shopt -s nullglob
set -- "$here"/[0-9][0-9][0-9][0-9]-*.patch
shopt -u nullglob
[ $# -gt 0 ] || {
	echo "error: no patches in $here" >&2
	exit 1
}

echo "applying $# patches onto $target (HEAD $(git -C "$target" log --oneline -1 2>/dev/null || echo '<none>'))"
if ! git -C "$target" am -3 "$@"; then
	echo "FAILED mid-series. Inspect: git -C $target am --show-current-patch" >&2
	echo "Undo all:       git -C $target am --abort" >&2
	exit 1
fi
echo "done: $(git -C "$target" log --oneline -1)"
