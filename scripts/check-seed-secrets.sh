#!/usr/bin/env bash
#
# Refuses a seed workflow whose declared secrets are not the secrets the
# platform reads on that path. A caller in another GitHub account cannot pass
# `secrets: inherit`, so it passes each secret by name, and a name the workflow
# does not declare is refused by GitHub before the job starts. A name declared
# and never read is a promise the platform does not keep. This checks both:
#
#   Read     = every secret source in scripts/secrets/parameters.json (each
#              entry of `parameters` and of `bootstrap.keys` whose githubKind
#              is absent or `secret`, named by githubSource, else env),
#            + every name the seed script looks up with
#              `Get-AerieSourcedValue ... -Kind 'secret'`,
#            + every `secrets.X` the seed workflow reads, less GITHUB_TOKEN.
#   Declared = the keys under the workflow's on.workflow_call.secrets.
#
# The two must be the same set. A name an installation holds that the platform
# has never heard of travels in INSTALLATION_SECRETS_JSON, which the workflow
# reads, so it is in both.
#
# Usage:
#   check-seed-secrets.sh [--] [<root-directory>]
#
# The root defaults to this repository. The three files are read at their
# paths under it: .github/workflows/provision-2-seed-secrets.yml,
# scripts/secrets/parameters.json and scripts/secrets/Sync-AerieSecrets.ps1.
# Needs mikefarah's yq (on GitHub's hosted runners) and jq (fetched by
# scripts/lib/require-jq.sh when it is not on PATH).
set -euo pipefail

repo="$(git rev-parse --show-toplevel)"
cd "$repo"

if [ "${1:-}" = "--" ]; then
  shift
fi
root="${1:-$repo}"

if ! command -v yq >/dev/null 2>&1 || ! yq --version 2>&1 | grep -qi 'mikefarah'; then
  echo "check-seed-secrets: mikefarah's yq is not on PATH (it is preinstalled on GitHub's hosted runners; https://github.com/mikefarah/yq). The Python yq of the same name is not the one." >&2
  exit 1
fi

# shellcheck source=lib/require-jq.sh
. scripts/lib/require-jq.sh
require_jq check-seed-secrets || exit 1

workflow="$root/.github/workflows/provision-2-seed-secrets.yml"
map="$root/scripts/secrets/parameters.json"
script="$root/scripts/secrets/Sync-AerieSecrets.ps1"

for f in "$workflow" "$map" "$script"; do
  if [ ! -f "$f" ]; then
    echo "check-seed-secrets: $f does not exist - this guard is looking at nothing." >&2
    exit 1
  fi
done

if ! workflow_json=$(yq -o=json '.' "$workflow" 2>&1); then
  echo "$workflow: not YAML yq can read: $workflow_json" >&2
  exit 1
fi

# The two names the map-driven reads do not cover, found where the script
# looks them up. A line carries the name and the kind together:
#   Get-AerieSourcedValue -Values $document -Name 'X' -Kind 'secret'
script_names=$(grep -E "Get-AerieSourcedValue .*-Kind 'secret'" "$script" \
  | sed -nE "s/.*-Name '([A-Za-z0-9_]+)'.*/\1/p" || true)

# From the map: both sections, secrets only.
map_names=$(jq -r '
  [ (.parameters // [])[], ((.bootstrap.keys // {}) | to_entries[] | .value) ]
  | .[]
  | select((.githubKind // "secret") == "secret")
  | (.githubSource // .env)' "$map")

# From the workflow: the declared names, and the names it reads.
declared=$(printf '%s' "$workflow_json" | jq -r '((.on.workflow_call.secrets) // {}) | keys[]' | sort -u)
workflow_names=$(printf '%s' "$workflow_json" \
  | jq -r '[ .. | strings | scan("\\$\\{\\{[^}]*?secrets\\.([A-Za-z0-9_]+)") | .[0] ] | unique | .[]' \
  | grep -vx 'GITHUB_TOKEN' || true)

read_names=$(printf '%s\n%s\n%s\n' "$map_names" "$script_names" "$workflow_names" | sed '/^$/d' | sort -u)

status=0
while IFS= read -r name; do
  [ -z "$name" ] && continue
  echo "$workflow: secret $name is declared under workflow_call.secrets but the platform does not read it" >&2
  status=1
done < <(comm -23 <(printf '%s\n' "$declared" | sed '/^$/d') <(printf '%s\n' "$read_names"))
while IFS= read -r name; do
  [ -z "$name" ] && continue
  echo "$workflow: secret $name is read on this path but not declared under workflow_call.secrets" >&2
  status=1
done < <(comm -13 <(printf '%s\n' "$declared" | sed '/^$/d') <(printf '%s\n' "$read_names"))

if [ "$status" -ne 0 ]; then
  echo "check-seed-secrets: the seed workflow's declared secrets are not the ones the platform reads (see the top of $0)." >&2
  exit 1
fi
echo "Checked the seed workflow: its $(printf '%s\n' "$declared" | sed '/^$/d' | wc -l | tr -d ' ') declared secrets are exactly the ones the platform reads."
