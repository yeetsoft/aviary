#!/usr/bin/env bash
#
# Works out the next release tag from the tags that exist, and refuses a
# request that cannot be released. The Release workflow calls this; so does
# scripts/tests/next-version.test.sh.
#
# Usage:
#   git ls-remote --tags origin | ... | next-version.sh <major|minor|patch|[v]X.Y.Z>
#
# Tag refs arrive on standard input, one per line, as `refs/tags/v0.1.0` or a
# bare `v0.1.0`. Only `vMAJOR.MINOR.PATCH` counts: a pre-release tag, a tag
# without the `v`, and any other tag are ignored. The newest is the numeric
# maximum, so v0.10.0 is newer than v0.9.0. With no tag the base is v0.0.0.
#
# Prints two lines, ready to append to $GITHUB_OUTPUT:
#   next=vX.Y.Z
#   previous=vA.B.C        (empty when there is no earlier tag)
#
# Exits 1, printing the reason on standard error and nothing on standard
# output, when the argument is not a bump or a semantic version (leading
# zeros included), or when the tag it names already exists. Bash 3.2 safe:
# macOS has no `sort -V`, so the comparison is numeric, in awk.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "Usage: $0 <major|minor|patch|[v]X.Y.Z>" >&2
  exit 2
fi
request="$1"

# A numeric component: 0, or digits with no leading zero.
num='(0|[1-9][0-9]*)'
semver_re="^v?${num}\.${num}\.${num}\$"

case "$request" in
  major | minor | patch) ;;
  *)
    if ! [[ "$request" =~ $semver_re ]]; then
      echo "Not a release: \"$request\" is not major, minor, patch or a semantic version (X.Y.Z, no leading zeros)." >&2
      exit 1
    fi
    ;;
esac

# Every tag that counts, one per line, with the refs/tags/ prefix removed.
tags=$(sed -e 's#^refs/tags/##' -e 's/[[:space:]]*$//' \
  | grep -E "^v${num}\.${num}\.${num}\$" || true)

previous=$(printf '%s\n' "$tags" | awk -F. '
  NF == 3 {
    sub(/^v/, "", $1)
    if (!seen || $1 + 0 > best[1] || ($1 + 0 == best[1] && ($2 + 0 > best[2] || ($2 + 0 == best[2] && $3 + 0 > best[3])))) {
      seen = 1; best[1] = $1 + 0; best[2] = $2 + 0; best[3] = $3 + 0
    }
  }
  END { if (seen) printf "v%d.%d.%d\n", best[1], best[2], best[3] }
')

case "$request" in
  major | minor | patch)
    base="${previous:-v0.0.0}"
    base="${base#v}"
    IFS=. read -r maj min pat <<< "$base"
    case "$request" in
      major) next="v$((maj + 1)).0.0" ;;
      minor) next="v${maj}.$((min + 1)).0" ;;
      patch) next="v${maj}.${min}.$((pat + 1))" ;;
    esac
    ;;
  *)
    next="v${request#v}"
    ;;
esac

if printf '%s\n' "$tags" | grep -qxF -- "$next"; then
  echo "The tag $next already exists. A tag is never moved: choose a later version." >&2
  exit 1
fi

printf 'next=%s\n' "$next"
printf 'previous=%s\n' "$previous"
