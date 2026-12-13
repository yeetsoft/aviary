#!/usr/bin/env bash
#
# Refuses a starter that does not match the Aviary it was made from. The
# starter is written by scripts/new-starter.sh; this reads it back, from the
# Aviary's own files and not through the generator, and compares.
#
# For every platform workflow (scripts/lib/workflow-files.sh) it asserts, of
# the caller of the same file name:
#   - the workflow `name:` is the called one's;
#   - its dispatch inputs are the called workflow's, unchanged, less
#     values_from_caller, which a caller does not offer;
#   - it has one job, that `uses:` <owner>/<repo>/.github/workflows/<file>@<tag>
#     and passes (`with`) exactly the called workflow_call inputs: each as
#     ${{ inputs.<name> }}, and values_from_caller as true;
#   - it passes exactly the secrets the called workflow declares, by name, and
#     has no `secrets:` block when it declares none;
#   - its job carries the called workflow's top-level `permissions:`;
#   - where the called workflow declares `schedule`, it has a commented
#     `schedule:` for the operator's own and no live one.
# For every .yaml file in Aviary's deploy/cluster/kustomization.yaml:
#   - the starter has a file of that name with the same objects (kind and name,
#     and everything else equal), differing only in spec.sourceRef.name, which
#     is `aviary` where Aviary's was `flux-system` and unchanged elsewhere.
# And: aviary-source.yaml is the GitRepository `aviary` at the tag; the root
# list names it and every pointer; `kubectl kustomize` builds the root and the
# second repository's root. Every problem is reported, not only the first.
#
# Usage:
#   check-starter.sh --repo <owner>/<repo> --tag <tag> [--] <aviary-root> <starter-directory>
#
# Exit status: 0 matches, 1 refused, 2 usage. Needs mikefarah's yq, jq (fetched
# by scripts/lib/require-jq.sh when it is not on PATH) and kubectl.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  echo "usage: check-starter.sh --repo <owner>/<repo> --tag <tag> [--] <aviary-root> <starter-directory>" >&2
  exit 2
}

repo=""
tag=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; repo="$2"; shift 2 ;;
    --tag) [ "$#" -ge 2 ] || usage; tag="$2"; shift 2 ;;
    --) shift; break ;;
    -*) usage ;;
    *) break ;;
  esac
done
[ -n "$repo" ] && [ -n "$tag" ] && [ "$#" -eq 2 ] || usage
aviary="$(cd "$1" && pwd)"
starter="$(cd "$2" && pwd)"

cd "$aviary"
# shellcheck source=lib/workflow-files.sh
. "$here/lib/workflow-files.sh"
require_yq check-starter || exit 1
# shellcheck source=lib/require-jq.sh
. "$here/lib/require-jq.sh"
require_jq check-starter || exit 1

problems=""
problem() {
  problems+="$1"$'\n'
}

# --- Callers ---------------------------------------------------------------

# Reads the caller as JSON on stdin, with the called workflow as $w; prints one
# message per difference, each beginning with $f.
read -r -d '' caller_program <<'JQ' || true
def ws: gsub("\\s+"; "");
($w.on.workflow_dispatch.inputs // {} | del(.values_from_caller)) as $wantIn
| (.on.workflow_dispatch.inputs // {}) as $gotIn
| ($w.on.workflow_call.inputs // {}) as $called
| (($w.on.workflow_call.secrets // {}) | keys) as $declared
| ($w.permissions // null) as $wantPerm
| (.jobs // {}) as $jobs
| ($jobs | to_entries | map(.value)) as $list
| ($list[0] // {}) as $job
| [
    (if .name != ($w | .name) then "\($f): name is \(.name | tojson), expected \($w | .name | tojson)" else empty end),

    ( ($wantIn | keys[]) as $k
      | if $gotIn[$k] == null then "\($f): dispatch input \($k) is missing"
        elif $gotIn[$k] != $wantIn[$k] then "\($f): dispatch input \($k) is not the called workflow's" else empty end ),
    ( ($gotIn | keys[]) as $k | select($wantIn[$k] == null)
      | if $k == "values_from_caller" then "\($f): dispatch input values_from_caller is offered, but the caller always passes true"
        else "\($f): dispatch input \($k) is not one of the called workflow's" end ),

    (if ($jobs | length) != 1 then "\($f): has \($jobs | length) job(s), expected one" else empty end),
    (if ($job.uses // "") != $uses then "\($f): uses \($job.uses // "nothing" | tojson), expected \($uses | tojson)" else empty end),

    ( ($called | keys[]) as $k | (($job.with // {})[$k]) as $v
      | if $v == null then "\($f): input \($k) is not passed"
        elif $k == "values_from_caller" then (if $v != true then "\($f): values_from_caller is passed as \($v | tojson), expected true" else empty end)
        elif (($v | type) != "string") or (($v | ws) != "${{inputs.\($k)}}") then "\($f): input \($k) is passed as \($v | tojson), expected ${{ inputs.\($k) }}"
        else empty end ),
    ( (($job.with // {}) | keys[]) as $k | select($called[$k] == null)
      | "\($f): input \($k) is passed but the called workflow does not declare it" ),

    ( if ($job.secrets | type) == "object" then
        ( ($declared[]) as $s | ($job.secrets[$s]) as $v
          | if $v == null then "\($f): secret \($s) is declared by the called workflow but not passed"
            elif (($v | type) != "string") or (($v | ws) != "${{secrets.\($s)}}") then "\($f): secret \($s) is passed as \($v | tojson), expected ${{ secrets.\($s) }}"
            else empty end ),
        ( ($job.secrets | keys[]) as $s | select(($declared | index($s)) == null)
          | "\($f): secret \($s) is passed but the called workflow does not declare it" )
      elif $job.secrets != null then "\($f): secrets is \($job.secrets | tojson), expected each declared secret by name"
      elif ($declared | length) > 0 then ( $declared[] | "\($f): secret \(.) is declared by the called workflow but not passed" )
      else empty end ),
    (if ($job.secrets | type) == "object" and ($declared | length) == 0 then "\($f): has a secrets: block, and the called workflow declares no secret" else empty end),

    (if ($job.permissions // null) != $wantPerm then "\($f): the job's permissions are \($job.permissions // null | tojson), the called workflow's are \($wantPerm | tojson)" else empty end),

    (if (.on | type) == "object" and (.on | has("schedule")) then "\($f): has a live schedule, which is the operator's own to add" else empty end)
  ] | .[]
JQ

expected_callers=""
while IFS= read -r f; do
  base="$(basename "$f")"
  expected_callers+="$base"$'\n'
  caller="$starter/.github/workflows/$base"
  if [ ! -f "$caller" ]; then
    problem "$base: no caller in the starter"
    continue
  fi
  if ! called=$(workflow_json "$f"); then
    problem "$f: not YAML yq can read: $called"
    continue
  fi
  if ! got=$(workflow_json "$caller"); then
    problem "$base: the caller is not YAML yq can read: $got"
    continue
  fi
  msgs=$(printf '%s' "$got" | jq -r --arg f "$base" --arg uses "$repo/.github/workflows/$base@$tag" --argjson w "$called" "$caller_program")
  [ -z "$msgs" ] || problems+="$msgs"$'\n'

  scheduled=$(printf '%s' "$called" | jq -r '(.on | type == "object") and (.on | has("schedule"))')
  if [ "$scheduled" = "true" ] && ! grep -Eq '^[[:space:]]*#[[:space:]]*schedule:' "$caller"; then
    problem "$base: the called workflow has a schedule, and the caller has no commented schedule: for the operator's own"
  fi
done < <(platform_workflows ".github/workflows")

if [ -z "$expected_callers" ]; then
  echo "check-starter: $aviary has no platform workflow - this check is looking at nothing." >&2
  exit 1
fi

while IFS= read -r f; do
  [ -n "$f" ] || continue
  base="$(basename "$f")"
  if ! grep -qxF -- "$base" <<< "$expected_callers"; then
    problem "$base: a caller in the starter for a workflow that is not a platform workflow of Aviary"
  fi
done < <(platform_workflows "$starter/.github/workflows")

# --- Pointers --------------------------------------------------------------

# Two arrays of Flux objects, Aviary's as $a and the starter's as $b.
read -r -d '' pointer_program <<'JQ' || true
def strip: del(.spec.sourceRef.name);
def tag: "\(.kind) \(.metadata.name)";
( if ($a | length) != ($b | length)
  then "\($f): \($b | length) object(s), Aviary's has \($a | length)"
  else
    ( range(0; $a | length) as $i | $a[$i] as $x | $b[$i] as $y
      | if ($x | tag) != ($y | tag) then "\($f): object \($i + 1) is \($y | tag), Aviary's is \($x | tag)"
        elif ($x | strip) != ($y | strip) then "\($f): \($y | tag) differs from Aviary's beyond its sourceRef"
        else
          ($x | .spec.sourceRef.name // null) as $was | ($y | .spec.sourceRef.name // null) as $now
          | if $was == "flux-system" then
              (if $now == "flux-system" then "\($f): \($y | tag) still names the flux-system source"
               elif $now != "aviary" then "\($f): \($y | tag) names the source \($now | tojson), expected aviary"
               else empty end)
            elif $now != $was then "\($f): \($y | tag) names the source \($now | tojson), Aviary's \($was | tojson) is not flux-system and is left as it is"
            else empty end
        end )
  end )
JQ

rootlist="deploy/cluster/kustomization.yaml"
starter_root="$starter/deploy/cluster/kustomization.yaml"
entries=$(yq '.resources[]' "$rootlist")
if [ -z "$entries" ]; then
  echo "check-starter: $aviary/$rootlist lists no file - this check is looking at nothing." >&2
  exit 1
fi

# The root's resources, read once. Piping yq into grep -q would let grep exit on
# its first match and yq die of SIGPIPE, which pipefail then reads as "not named".
starter_resources=""
if [ -f "$starter_root" ]; then
  starter_resources=$(yq '.resources[]' "$starter_root")
fi

while IFS= read -r entry; do
  pointer="$starter/deploy/cluster/$entry"
  if [ ! -f "$pointer" ]; then
    problem "$entry: no pointer in the starter"
    continue
  fi
  if ! a=$(yq -o=json -I=0 '.' "deploy/cluster/$entry" | jq -s '.'); then
    problem "$entry: Aviary's file is not YAML yq can read"
    continue
  fi
  if ! b=$(yq -o=json -I=0 '.' "$pointer" | jq -s '.'); then
    problem "$entry: the pointer is not YAML yq can read"
    continue
  fi
  msgs=$(jq -n -r --arg f "$entry" --argjson a "$a" --argjson b "$b" "$pointer_program")
  [ -z "$msgs" ] || problems+="$msgs"$'\n'
  if ! grep -qxF -- "$entry" <<< "$starter_resources"; then
    problem "deploy/cluster/kustomization.yaml: does not name $entry"
  fi
done <<< "$entries"

# --- The source, the root and the second repository ------------------------

source_file="$starter/deploy/cluster/aviary-source.yaml"
if [ ! -f "$source_file" ]; then
  problem "deploy/cluster/aviary-source.yaml: missing"
else
  src=$(yq -o=json -I=0 '.' "$source_file")
  want=$(jq -n -c --arg url "https://github.com/$repo.git" --arg tag "$tag" \
    '{kind: "GitRepository", name: "aviary", namespace: "flux-system", url: $url, tag: $tag}')
  got=$(printf '%s' "$src" | jq -c '{kind: .kind, name: .metadata.name, namespace: .metadata.namespace, url: .spec.url, tag: .spec.ref.tag}')
  if [ "$got" != "$want" ]; then
    problem "deploy/cluster/aviary-source.yaml: is $got, expected $want"
  fi
fi
if [ -f "$starter_root" ] && ! grep -qxF -- "aviary-source.yaml" <<< "$starter_resources"; then
  problem "deploy/cluster/kustomization.yaml: does not name aviary-source.yaml"
fi

for file in README.md scripts/k3s/README.md site/image-tags.yaml site/kustomization.yaml; do
  [ -f "$starter/$file" ] || problem "$file: missing"
done
if [ -f "$starter/site/image-tags.yaml" ]; then
  if [ "$(yq '.kind + "/" + .metadata.name' "$starter/site/image-tags.yaml")" != "ConfigMap/aerie-image-tags" ]; then
    problem "site/image-tags.yaml: is not the ConfigMap aerie-image-tags"
  fi
  if ! grep -Eq '^[[:space:]]+HATCH_IMAGE_TAG: .* # \{"\$imagepolicy": "[^"]+"\}$' "$starter/site/image-tags.yaml"; then
    problem "site/image-tags.yaml: has no HATCH_IMAGE_TAG line with its \$imagepolicy marker"
  fi
fi

if ! command -v kubectl >/dev/null 2>&1; then
  echo "check-starter: kubectl is not on PATH, so the starter's root cannot be built." >&2
  exit 1
fi
for dir in deploy/cluster site; do
  if [ -f "$starter/$dir/kustomization.yaml" ]; then
    if ! built=$(kubectl kustomize "$starter/$dir" 2>&1 >/dev/null); then
      problem "$dir: kubectl kustomize does not build it: $(printf '%s' "$built" | head -n 3 | tr '\n' ' ')"
    fi
  else
    problem "$dir/kustomization.yaml: missing"
  fi
done

if [ -n "$problems" ]; then
  printf '%s' "$problems" >&2
  echo "check-starter: the starter in $starter does not match the Aviary in $aviary (see the top of $0)." >&2
  exit 1
fi
count=$(printf '%s' "$expected_callers" | grep -c .)
echo "Checked $count caller(s) and $(printf '%s\n' "$entries" | grep -c .) pointer(s) against Aviary, and the starter's roots build."
