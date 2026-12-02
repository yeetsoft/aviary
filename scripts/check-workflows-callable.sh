#!/usr/bin/env bash
#
# Refuses a platform workflow that an installation could not call at a tag.
# Every workflow under .github/workflows/ other than ci, publish and release
# is dispatched from the Actions tab AND called from an installation's own
# repository (scripts/k3s/README.md, "Calling these from your installation").
# Two things keep that true, and this checks both:
#
#   1. It declares workflow_dispatch and workflow_call, and under both each
#      input has the same name, required, default and description. The type is
#      the same too, except that a `choice` is not allowed under workflow_call:
#      there it is a `string` whose description ends "(one of: a, b, c)". Every
#      `secrets.X` the file reads is declared under workflow_call.secrets, so a
#      caller that passes secrets by name is not surprised by one.
#   2. Every checkout of Aviary takes `repository: ${{ job.workflow_repository }}`
#      and `ref: ${{ job.workflow_sha }}` - the called workflow's own
#      repository and commit, where github.sha would be the caller's. A
#      checkout with a `path` is the caller's own repository (its value files)
#      and takes github.repository and github.sha. Nothing names a branch, an
#      owner or a repository.
#
# Usage:
#   check-workflows-callable.sh [--] [<workflow-directory>]
#
# The directory defaults to .github/workflows. Needs mikefarah's yq (on
# GitHub's hosted runners) and jq (fetched by scripts/lib/require-jq.sh when it
# is not on PATH).
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

if [ "${1:-}" = "--" ]; then
  shift
fi
dir="${1:-.github/workflows}"

if ! command -v yq >/dev/null 2>&1 || ! yq --version 2>&1 | grep -qi 'mikefarah'; then
  echo "check-workflows-callable: mikefarah's yq is not on PATH (it is preinstalled on GitHub's hosted runners; https://github.com/mikefarah/yq). The Python yq of the same name is not the one." >&2
  exit 1
fi

# shellcheck source=lib/require-jq.sh
. scripts/lib/require-jq.sh
require_jq check-workflows-callable || exit 1

# Workflows that are not platform entry points: this repository's own build,
# its image publishing, and its release.
exempt_re='^(ci|publish|release)\.ya?ml$'

# Reads one workflow as JSON on stdin; prints one message per problem, each
# beginning with the file named by --arg f.
read -r -d '' program <<'JQ' || true
def norm: gsub("\\s+"; "");
def dflt: if has("default") then .default else null end;

(.on) as $on
| ($on | type == "object") as $isobj
| [
    (if ($isobj and ($on | has("workflow_dispatch"))) then empty
     else "\($f): does not declare workflow_dispatch" end),
    (if ($isobj and ($on | has("workflow_call"))) then empty
     else "\($f): does not declare workflow_call" end),

    ( if $isobj and ($on | has("workflow_dispatch")) and ($on | has("workflow_call")) then
        ((($on.workflow_dispatch // {}).inputs) // {}) as $d
        | ((($on.workflow_call // {}).inputs) // {}) as $c
        | ( ( $d | to_entries[]
              | .key as $k | (.value // {}) as $dv | ($c[$k]) as $cv
              | if $cv == null then
                  "\($f): input \($k) is under workflow_dispatch but not workflow_call"
                else
                  ($cv // {}) as $cv
                  | ($dv.type // "string") as $dt
                  | (if $dt == "choice" then "string" else $dt end) as $wantType
                  | (if $dt == "choice"
                     then ($dv.description // "") + " (one of: " + (($dv.options // []) | join(", ")) + ")"
                     else ($dv.description // "") end) as $wantDesc
                  | ( (if (($dv.required // false) != ($cv.required // false))
                       then "\($f): input \($k): required is \($cv.required // false) under workflow_call, \($dv.required // false) under workflow_dispatch" else empty end),
                      (if (($dv | dflt) != ($cv | dflt))
                       then "\($f): input \($k): default is \($cv | dflt | tojson) under workflow_call, \($dv | dflt | tojson) under workflow_dispatch" else empty end),
                      (if (($cv.description // "") != $wantDesc)
                       then "\($f): input \($k): description under workflow_call is not the workflow_dispatch one" + (if $dt == "choice" then " followed by \" (one of: ...)\"" else "" end) else empty end),
                      (if (($cv.type // "(none)") != $wantType)
                       then "\($f): input \($k): type is \"\($cv.type // "(none)")\" under workflow_call, expected \"\($wantType)\"" else empty end)
                    )
                end ),
            ( $c | keys_unsorted[] as $k | select(($d[$k]) == null)
              | "\($f): input \($k) is under workflow_call but not workflow_dispatch" ) )
      else empty end ),

    ( if $isobj and ($on | has("workflow_call")) then
        ( [ .. | strings | scan("\\$\\{\\{[^}]*?secrets\\.([A-Za-z0-9_]+)") | .[0] ] | unique - ["GITHUB_TOKEN"] ) as $used
        | ( ((($on.workflow_call // {}).secrets) // {}) | keys ) as $declared
        | ( $used - $declared )[]
        | "\($f): secret \(.) is read but not declared under workflow_call.secrets"
      else empty end ),

    ( (.jobs // {}) | to_entries[] | .key as $j
      | ((.value.steps // [])[]? | select((.uses // "") | startswith("actions/checkout@")))
      | (.name // "(unnamed)") as $n | (.with // {}) as $w
      | (if (($w.path // "") == "")
         then { repository: "${{job.workflow_repository}}", ref: "${{job.workflow_sha}}",
                shown_repository: "${{ job.workflow_repository }}", shown_ref: "${{ job.workflow_sha }}" }
         else { repository: "${{github.repository}}", ref: "${{github.sha}}",
                shown_repository: "${{ github.repository }}", shown_ref: "${{ github.sha }}" } end) as $want
      | ( (if (($w.repository // "") | tostring | norm) != $want.repository
           then "\($f): job \($j), step \"\($n)\": a checkout" + (if ($w.path // "") == "" then " of Aviary" else " into \($w.path)" end) + " must take repository: \($want.shown_repository), found \(($w.repository // "nothing") | tostring)" else empty end),
          (if (($w.ref // "") | tostring | norm) != $want.ref
           then "\($f): job \($j), step \"\($n)\": a checkout" + (if ($w.path // "") == "" then " of Aviary" else " into \($w.path)" end) + " must take ref: \($want.shown_ref), found \(($w.ref // "nothing") | tostring)" else empty end) ) )
  ] | .[]
JQ

shopt -s nullglob
checked=0
status=0
for f in "$dir"/*.yml "$dir"/*.yaml; do
  base="$(basename "$f")"
  if [[ "$base" =~ $exempt_re ]]; then
    continue
  fi
  checked=$((checked + 1))
  if ! json=$(yq -o=json '.' "$f" 2>&1); then
    echo "$f: not YAML yq can read: $json" >&2
    status=1
    continue
  fi
  problems=$(printf '%s' "$json" | jq -r --arg f "$f" "$program")
  if [ -n "$problems" ]; then
    printf '%s\n' "$problems" >&2
    status=1
  fi
done

if [ "$checked" -eq 0 ]; then
  echo "No workflow under $dir to check - this guard is looking at nothing." >&2
  exit 1
fi
if [ "$status" -ne 0 ]; then
  echo "check-workflows-callable: a workflow is not callable from an installation (see the top of $0)." >&2
  exit 1
fi
echo "Checked $checked workflow(s) under $dir: each is dispatchable and callable, and checks out Aviary at the commit it was called at."
