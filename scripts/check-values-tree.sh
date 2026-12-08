#!/usr/bin/env bash
#
# Refuses a tree whose values and whose readers of them have drifted apart, in
# either direction. Three maps declare every value an installation supplies:
#
#   scripts/k3s/cluster-config.json     the keys Flux substitutes as ${KEY}
#   scripts/secrets/parameters.json     the parameters seeded into the secret
#                                       store, and the one bootstrap Secret
#   scripts/values/other-values.json    everything else a workflow or script
#                                       reads, and the image tag the site
#                                       repository supplies
#
# and this checks the tree against them:
#
#   Read, and not declared (a reader the document would not list):
#     - a token in the built manifests (scripts/list-substitution-tokens.sh,
#       defaulted ones included) that is neither a cluster-config key nor a
#       'site-configmap' value of other-values.json, the image tag;
#     - a `vars.X` or `secrets.X` in a workflow, inside `${{ }}` or as a bare
#       `if:` value (prose in a `run:` string is not a read), that no map
#       declares; GitHub folds the case, so names are compared upper-cased;
#     - a literal `Get-AerieSourcedValue ... -Name 'X'` in a script that no
#       map declares.
#
#   Declared, and not read (a promise the platform does not keep):
#     - a cluster-config key, or the image tag, that no token reads;
#     - a parameter that no ExternalSecret names (a line `key: <prefix>/<key>`
#       in a file under deploy/);
#     - a bootstrap key that no manifest reads (a file under deploy/ that
#       names the bootstrap Secret and has a line `key: <name>`);
#     - an other-values name that no workflow, script or token reads.
#
# A guard that looked at nothing does not pass: no tokens, no workflows, or a
# map with no entries is itself a failure.
#
# THE RULE FOR A LITERAL `${` IN ANYTHING FLUX SUBSTITUTES. Flux runs envsubst
# over everything it renders, including the body of a ConfigMap script and the
# comments inside it, and `${NAME}` or `${NAME:-default}` there is a
# substitution token whatever the surrounding text means - strict mode fails a
# name no variable supplies, and a defaulted one is silently rewritten. A
# `${` that is meant to reach the cluster as written is therefore written
# `$${`, as the dashboards do. This check then sees only real tokens.
#
# Exception classes. There is no exclusion by path and none by a single name;
# an exception is a class, and its reason is written beside it below:
#   (a) names GitHub supplies to every run - GITHUB_TOKEN;
#   (b) a script with a `tests` or `fixtures` path component, relative to the
#       root: it names values on purpose, and runs nothing an installation
#       runs.
#
# Usage:
#   check-values-tree.sh [--] [<root-directory>]
#
# The root defaults to this repository. Under it the check reads the three
# maps at the paths above, .github/workflows/*.yml, scripts/**/*.ps1 and
# deploy/. It reads the maps and sources, never the rendered docs/values.md.
# Needs mikefarah's yq (on GitHub's hosted runners), jq (fetched by
# scripts/lib/require-jq.sh when it is not on PATH) and kubectl. ERE only,
# LC_ALL=C and bash 3.2, so macOS and Linux give the same answer.
set -euo pipefail

export LC_ALL=C

repo="$(git rev-parse --show-toplevel)"
cd "$repo"

if [ "${1:-}" = "--" ]; then
  shift
fi
root="${1:-$repo}"
root="${root%/}"

if ! command -v yq >/dev/null 2>&1 || ! yq --version 2>&1 | grep -qi 'mikefarah'; then
  echo "check-values-tree: mikefarah's yq is not on PATH (it is preinstalled on GitHub's hosted runners; https://github.com/mikefarah/yq). The Python yq of the same name is not the one." >&2
  exit 1
fi

# shellcheck source=lib/require-jq.sh
. scripts/lib/require-jq.sh
require_jq check-values-tree || exit 1

cluster_rel=scripts/k3s/cluster-config.json
params_rel=scripts/secrets/parameters.json
other_rel=scripts/values/other-values.json
cluster_map="$root/$cluster_rel"
params_map="$root/$params_rel"
other_map="$root/$other_rel"

for f in "$cluster_map" "$params_map" "$other_map"; do
  if [ ! -f "$f" ]; then
    echo "check-values-tree: $f does not exist - this guard is looking at nothing." >&2
    exit 1
  fi
done

status=0
problem() {
  echo "$1" >&2
  status=1
}

# lines <text>: the non-empty lines of a variable, sorted and unique.
lines() {
  printf '%s\n' "$1" | sed '/^$/d' | sort -u
}

upper() {
  printf '%s' "$1" | tr '[:lower:]' '[:upper:]'
}

# --- the maps -----------------------------------------------------------

# Cluster keys: the token is `.key`; a workflow reads the key by its
# githubSource, else env, else key.
cluster_keys=$(lines "$(jq -r '(.keys // [])[] | .key' "$cluster_map")")
cluster_sources=$(lines "$(jq -r '(.keys // [])[] | (.githubSource // .env // .key)' "$cluster_map")")

# Parameters and bootstrap keys: the name a workflow reads is githubSource,
# else env. `key` is the parameter's path under the prefix.
prefix=$(jq -r '.prefix // ""' "$params_map")
param_keys=$(lines "$(jq -r '(.parameters // [])[] | .key' "$params_map")")
param_sources=$(lines "$(jq -r '[ (.parameters // [])[], ((.bootstrap.keys // {}) | to_entries[] | .value) ] | .[] | (.githubSource // .env)' "$params_map")")
bootstrap_secret=$(jq -r '.bootstrap.secretName // ""' "$params_map")
bootstrap_names=$(lines "$(jq -r '(.bootstrap.keys // {}) | keys[]' "$params_map")")

# other-values: every name, and the 'site-configmap' ones apart - the values a
# token may name that are not operator keys.
other_names=$(lines "$(jq -r '(.values // [])[] | .name' "$other_map")")
site_names=$(lines "$(jq -r '(.values // [])[] | select(.kind == "site-configmap") | .name' "$other_map")")

if [ -z "$cluster_keys" ]; then
  problem "$cluster_rel has no entries"
fi
if [ -z "$param_keys" ] && [ -z "$bootstrap_names" ]; then
  problem "$params_rel has no entries"
fi
if [ -z "$other_names" ]; then
  problem "$other_rel has no entries"
fi

declared_upper=$(lines "$(printf '%s\n%s\n%s\n' "$cluster_sources" "$param_sources" "$other_names" | tr '[:lower:]' '[:upper:]')")

# --- tokens -------------------------------------------------------------

tokens=""
if [ -d "$root/deploy" ]; then
  if ! tokens=$(bash scripts/list-substitution-tokens.sh "$root/deploy"); then
    problem "check-values-tree: the token lister failed under $root/deploy (see above)."
    tokens=""
  fi
else
  problem "$root/deploy does not exist - no tokens were found"
fi
if [ -n "$tokens" ]; then
  token_names=$(lines "$(printf '%s\n' "$tokens" | cut -f1)")
else
  token_names=""
fi

# --- workflows ----------------------------------------------------------

workflows=$(find "$root/.github/workflows" -maxdepth 1 \( -name '*.yml' -o -name '*.yaml' \) -type f 2>/dev/null | sort || true)
if [ -z "$workflows" ]; then
  problem "no workflows were found under $root/.github/workflows"
fi

# Prints `kind<TAB>name` for each read in a workflow given as JSON on stdin: a
# `vars.X` or `secrets.X` inside a `${{ }}` anywhere in the file, or in the
# value of an `if:` that has no `${{ }}` of its own (a bare condition is an
# expression). A `run:` string that only mentions secrets.yml is prose, and has
# no `${{ }}` to read from.
read -r -d '' reads_program <<'JQ' || true
def refs:
  scan("(?:^|[^A-Za-z0-9_.])(vars|secrets)(?:\\.([A-Za-z_][A-Za-z0-9_]*)|\\[['\"]([A-Za-z_][A-Za-z0-9_]*)['\"]\\])")
  | [.[0], (.[1] // .[2])];
def exprs: scan("\\$\\{\\{[^}]*\\}\\}");
[
  (.. | strings | exprs | refs),
  (.. | objects | select(has("if")) | .["if"] | strings | select(contains("${{") | not) | refs)
]
| unique | .[] | "\(.[0])\t\(.[1])"
JQ

workflow_reads=""
while IFS= read -r wf; do
  [ -z "$wf" ] && continue
  rel="${wf#"$root"/}"
  if ! json=$(yq -o=json '.' "$wf" 2>&1); then
    problem "$rel: not YAML yq can read: $json"
    continue
  fi
  while IFS="$(printf '\t')" read -r kind name; do
    [ -z "$name" ] && continue
    workflow_reads="$workflow_reads$(printf '%s\t%s\t%s' "$kind" "$name" "$rel")
"
  done < <(printf '%s' "$json" | jq -r "$reads_program")
done <<< "$workflows"

# --- scripts ------------------------------------------------------------

# Class (b): a script with a tests or fixtures component, relative to the root,
# is not a reader.
script_files=""
if [ -d "$root/scripts" ]; then
  script_files=$(find "$root/scripts" -name '*.ps1' -type f | sort \
    | while IFS= read -r f; do printf '%s\n' "${f#"$root"/}"; done \
    | { grep -vE '(^|/)(tests|fixtures)/' || true; })
fi

script_reads=""
while IFS= read -r rel; do
  [ -z "$rel" ] && continue
  names=$({ grep -E 'Get-AerieSourcedValue' "$root/$rel" || true; } \
    | { grep -oE -- "-Name[[:space:]]+'[A-Za-z0-9_]+'" || true; } \
    | sed -E "s/^-Name[[:space:]]+'([A-Za-z0-9_]+)'\$/\1/")
  while IFS= read -r name; do
    [ -z "$name" ] && continue
    script_reads="$script_reads$(printf '%s\t%s' "$name" "$rel")
"
  done <<< "$names"
done <<< "$script_files"

# --- preconditions: stop before the comparisons on a tree with nothing -----

if [ -z "$tokens" ] && [ "$status" -eq 0 ]; then
  problem "no tokens were found under $root/deploy"
fi
if [ "$status" -ne 0 ]; then
  echo "check-values-tree: the tree gave this check nothing to compare (see the top of $0)." >&2
  exit 1
fi

# --- read, and not declared ---------------------------------------------

# token_file <name> <dir>: the file under the deepest directory the lister
# gave for it that writes the token, or the directory itself.
token_file() {
  local name="$1" dir hit
  dir=$(printf '%s\n' "$tokens" | awk -F '\t' -v n="$name" '$1 == n { if (length($2) > length(d)) d = $2 } END { print d }')
  hit=$(grep -rlE "(^|[^\$])\\$\\{$name([:}=+?-]|\\})" "$dir" 2>/dev/null | sort | head -1 || true)
  printf '%s' "${hit:-$dir}"
}

while IFS= read -r name; do
  [ -z "$name" ] && continue
  if ! printf '%s\n' "$cluster_keys" | grep -qxF -- "$name" \
    && ! printf '%s\n' "$site_names" | grep -qxF -- "$name"; then
    file=$(token_file "$name")
    problem "${file#"$root"/}: token $name is neither a declared key nor the image tag"
  fi
done <<< "$token_names"

while IFS="$(printf '\t')" read -r kind name file; do
  [ -z "$name" ] && continue
  up=$(upper "$name")
  # Class (a): GITHUB_TOKEN is supplied by GitHub to every run.
  [ "$up" = "GITHUB_TOKEN" ] && continue
  if ! printf '%s\n' "$declared_upper" | grep -qxF -- "$up"; then
    problem "$file: $kind.$name is read but no map declares it"
  fi
done <<< "$workflow_reads"

while IFS="$(printf '\t')" read -r name file; do
  [ -z "$name" ] && continue
  up=$(upper "$name")
  if ! printf '%s\n' "$declared_upper" | grep -qxF -- "$up"; then
    problem "$file: lookup $name is read but no map declares it"
  fi
done <<< "$script_reads"

# --- declared, and not read ---------------------------------------------

while IFS= read -r name; do
  [ -z "$name" ] && continue
  if ! printf '%s\n' "$token_names" | grep -qxF -- "$name"; then
    problem "$cluster_rel: key $name is declared but no token reads it"
  fi
done <<< "$cluster_keys"

# Every `key:` value under deploy/, quotes and comments stripped: what an
# ExternalSecret's remoteRef and a secretKeyRef name.
key_values() {
  grep -rhE '^[[:space:]-]*key:' "$1" 2>/dev/null \
    | sed -E "s/^[[:space:]-]*key:[[:space:]]*//; s/[[:space:]]+#.*\$//; s/^[\"']//; s/[\"'][[:space:]]*\$//; s/[[:space:]]+\$//" \
    | sort -u || true
}
deploy_keys=$(key_values "$root/deploy")

while IFS= read -r key; do
  [ -z "$key" ] && continue
  if ! printf '%s\n' "$deploy_keys" | grep -qxF -- "$prefix/$key"; then
    problem "$params_rel: parameter $key is declared but no ExternalSecret names it"
  fi
done <<< "$param_keys"

while IFS= read -r name; do
  [ -z "$name" ] && continue
  found=0
  if [ -n "$bootstrap_secret" ]; then
    while IFS= read -r file; do
      [ -z "$file" ] && continue
      if key_values "$file" | grep -qxF -- "$name"; then
        found=1
        break
      fi
    done < <(grep -rlF -- "$bootstrap_secret" "$root/deploy" 2>/dev/null | sort || true)
  fi
  if [ "$found" -eq 0 ]; then
    problem "$params_rel: bootstrap key $name is declared but no manifest reads it"
  fi
done <<< "$bootstrap_names"

# The image tag is read by a token. Every other name by a workflow, a script
# or a token, compared upper-cased.
read_upper=$(lines "$(printf '%s\n%s\n%s\n' \
  "$(printf '%s' "$workflow_reads" | cut -f2)" \
  "$(printf '%s' "$script_reads" | cut -f1)" \
  "$token_names" | tr '[:lower:]' '[:upper:]')")

while IFS= read -r name; do
  [ -z "$name" ] && continue
  if printf '%s\n' "$site_names" | grep -qxF -- "$name"; then
    if ! printf '%s\n' "$token_names" | grep -qxF -- "$name"; then
      problem "$other_rel: key $name is declared but no token reads it"
    fi
    continue
  fi
  if ! printf '%s\n' "$read_upper" | grep -qxF -- "$(upper "$name")"; then
    problem "$other_rel: $name is declared but nothing reads it"
  fi
done <<< "$other_names"

if [ "$status" -ne 0 ]; then
  echo "check-values-tree: the maps and the tree disagree (see the top of $0)." >&2
  exit 1
fi
echo "Checked the tree: $(printf '%s\n' "$token_names" | sed '/^$/d' | wc -l | tr -d ' ') token name(s), $(printf '%s\n' "$workflows" | sed '/^$/d' | wc -l | tr -d ' ') workflow(s) and $(printf '%s\n' "$other_names" | sed '/^$/d' | wc -l | tr -d ' ') other value(s) agree with the three maps."
