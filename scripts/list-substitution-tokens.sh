#!/usr/bin/env bash
#
# Lists every ${NAME} substitution token Flux would expand in the manifests
# under deploy/, one per line as `NAME<TAB>directory`, sorted and unique.
# Flux applies postBuild substitution to what `kubectl kustomize` builds, so
# the tokens are read from the built output, not from the files: a YAML
# comment is dropped by the build and a ConfigMap script body is not.
#
# A token is `${NAME}` or `${NAME<op>default}` where <op> is one of `-`, `:-`,
# `=`, `:=`, `+`, `:+`, `?`, `:?`. All of them are substituted, and strict mode
# fails the Kustomization on a name no variable supplies, so a defaulted
# token counts. `$${NAME}` is the escape Flux turns into a literal `${NAME}`,
# and a bare `$NAME` is not a token; neither is listed.
#
# Needs only ERE: no `\b`, no `grep -P`, no lookbehind - BSD and GNU tools give
# the same answer. The self-test below proves it: it runs
# scripts/fixtures/substitution-tokens/sample.yaml through the same function
# and exits 1 on any difference, so a grep that cannot do this fails loudly
# instead of listing nothing.
#
# Usage:
#   list-substitution-tokens.sh [<directory>]
#
# The directory defaults to deploy. Every directory at or under it that holds a
# kustomization.yaml is built. Exits 1 when none holds one, when a build
# fails, or when no token is found.
set -euo pipefail

export LC_ALL=C

cd "$(git rev-parse --show-toplevel)"

# tokens: reads built YAML on stdin, prints the token names, one per line,
# unsorted. `$$` pairs go first so `$${X}` is left as the literal it becomes.
tokens() {
  sed 's/\$\$//g' \
    | { grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*(:?[-=+?][^}]*)?\}' || true; } \
    | sed -E 's/^\$\{([A-Za-z_][A-Za-z0-9_]*).*$/\1/'
}

self_test() {
  local sample=scripts/fixtures/substitution-tokens/sample.yaml
  local want got
  want=$(printf '%s\n' SAMPLE_ASSIGN SAMPLE_DASH SAMPLE_PLAIN SAMPLE_PLUS SAMPLE_QUESTION _sample_lower_1)
  if [ ! -f "$sample" ]; then
    echo "list-substitution-tokens: $sample does not exist - the self-test has nothing to run." >&2
    exit 1
  fi
  got=$(tokens < "$sample" | sort -u)
  if [ "$got" != "$want" ]; then
    echo "list-substitution-tokens: the self-test found different tokens in $sample than it was built to find." >&2
    echo "wanted:" >&2
    printf '%s\n' "$want" >&2
    echo "got:" >&2
    printf '%s\n' "$got" >&2
    echo "This sed or grep cannot read a token the way Flux does, so a listing made with it would be wrong. grep: $(grep --version 2>&1 | head -1)" >&2
    exit 1
  fi
}

self_test

root="${1:-deploy}"
if [ ! -d "$root" ]; then
  echo "list-substitution-tokens: $root is not a directory." >&2
  exit 1
fi

dirs=$(find "$root" -name kustomization.yaml -exec dirname {} \; | sort)
if [ -z "$dirs" ]; then
  echo "list-substitution-tokens: no kustomization.yaml under $root - the Flux root is missing." >&2
  exit 1
fi

found=""
while IFS= read -r dir; do
  [ -z "$dir" ] && continue
  built=$(kubectl kustomize "$dir") || {
    echo "list-substitution-tokens: kubectl kustomize $dir failed." >&2
    exit 1
  }
  names=$(printf '%s\n' "$built" | tokens)
  if [ -n "$names" ]; then
    found="$found$(printf '%s\n' "$names" | while IFS= read -r name; do printf '%s\t%s\n' "$name" "$dir"; done)
"
  fi
done <<< "$dirs"

found=$(printf '%s' "$found" | sed '/^$/d' | sort -u)
if [ -z "$found" ]; then
  echo "list-substitution-tokens: no token was found under $root." >&2
  exit 1
fi
printf '%s\n' "$found"
