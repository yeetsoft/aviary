#!/usr/bin/env bash
#
# Writes the files a new installation's repository needs, for one release of
# Aviary, into an empty directory. docs/seam.md says an installation keeps
# three kinds of file of its own: a caller under each platform workflow's name,
# a pointer under each top-level layer's name, and a root resource list. This
# is where the first two, and the first version of the third, come from.
#
# Usage:
#   new-starter.sh <owner>/<repo> <tag> <output-directory> [<aviary-root>]
#
# <owner>/<repo> is where Aviary lives and <tag> is the release the starter
# pins. Neither, nor any domain, is held here: they are arguments, and the
# starter is generated into a directory and never committed to this repository.
# The directory is created if it is missing and refused if it holds anything.
# The Aviary root defaults to the checkout this script is in.
#
# What it writes (the starter's own README.md says what each file is):
#
#   .github/workflows/<name>.yml   one caller per platform workflow
#   deploy/cluster/<name>.yaml     one pointer per layer file in Aviary's root list
#   deploy/cluster/aviary-source.yaml, kustomization.yaml
#   scripts/k3s/README.md          where the two house value files go
#   site/image-tags.yaml, kustomization.yaml   the second repository's root
#   README.md
#
# A caller is read from the called workflow, never typed here: scripts/lib/
# workflow-files.sh lists the platform workflows and reads each, the same way
# scripts/check-workflows-callable.sh does. scripts/check-starter.sh reads
# them again, separately, and fails unless the two agree - `make starter-check`.
#
# Needs bash, mikefarah's yq and jq (fetched by scripts/lib/require-jq.sh when
# it is not on PATH).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  echo "usage: new-starter.sh <owner>/<repo> <tag> <output-directory> [<aviary-root>]" >&2
  exit 2
}

[ "$#" -ge 3 ] && [ "$#" -le 4 ] || usage
repo="$1"
tag="$2"
out="$3"
root="${4:-$(git -C "$here" rev-parse --show-toplevel)}"

if ! [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "new-starter: '$repo' is not <owner>/<repo>." >&2
  exit 2
fi
if ! [[ "$tag" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "new-starter: '$tag' is not a release tag." >&2
  exit 2
fi
if [ -e "$out" ] && { [ ! -d "$out" ] || [ -n "$(ls -A "$out")" ]; }; then
  echo "new-starter: $out is not an empty directory. A starter is written into an empty one, so nothing in it is overwritten." >&2
  exit 1
fi

cd "$root"
# shellcheck source=lib/workflow-files.sh
. "$here/lib/workflow-files.sh"
require_yq new-starter || exit 1
# shellcheck source=lib/require-jq.sh
. "$here/lib/require-jq.sh"
require_jq new-starter || exit 1

workflows=".github/workflows"
rootlist="deploy/cluster/kustomization.yaml"
[ -d "$workflows" ] || { echo "new-starter: $root has no $workflows." >&2; exit 1; }
[ -f "$rootlist" ] || { echo "new-starter: $root has no $rootlist." >&2; exit 1; }

mkdir -p "$out/.github/workflows" "$out/deploy/cluster" "$out/scripts/k3s" "$out/site"

# fill <template>: the template with the owner/repo and the tag put in.
fill() {
  local owner_repo_escaped="${repo//\//\\/}"
  sed -e "s/@OWNER_REPO@/$owner_repo_escaped/g" -e "s/@TAG@/$tag/g" "$1"
}

# --- Callers ---------------------------------------------------------------

# The caller's own document, as JSON, from the called workflow's JSON on stdin.
# Its dispatch inputs are the called workflow's, less values_from_caller, which
# the caller always passes as true (the called job checks the caller out and
# reads its house value files). The job passes every called input through,
# every declared secret by name, and carries the called workflow's top-level
# permissions: a called workflow cannot hold more than its caller grants.
read -r -d '' caller_program <<'JQ' || true
. as $w
| ($w.on.workflow_dispatch.inputs // {} | del(.values_from_caller)) as $inputs
| ($w.on.workflow_call.inputs // {}) as $called
| ($w.on.workflow_call.secrets // {} | keys_unsorted) as $secrets
| {
    name: ($w | .name),
    on: { workflow_dispatch: (if ($inputs | length) > 0 then { inputs: $inputs } else null end) },
    jobs: { call: (
      (if $w.permissions != null then { permissions: $w.permissions } else {} end)
      + { uses: $uses }
      + (if ($called | length) > 0
         then { with: ($called | with_entries(.value = (if .key == "values_from_caller" then true else "${{ inputs.\(.key) }}" end))) }
         else {} end)
      + (if ($secrets | length) > 0
         then { secrets: ($secrets | map({ key: ., value: "${{ secrets.\(.) }}" }) | from_entries) }
         else {} end)
    ) }
  }
JQ

callers=0
while IFS= read -r f; do
  base="$(basename "$f")"
  json=$(workflow_json "$f") || { echo "new-starter: $f is not YAML yq can read: $json" >&2; exit 1; }
  if [ "$(printf '%s' "$json" | jq -r '(.on | type == "object") and (.on | has("workflow_call"))')" != "true" ]; then
    echo "new-starter: $f does not declare workflow_call, so an installation cannot call it. scripts/check-workflows-callable.sh names the rule." >&2
    exit 1
  fi
  scheduled=$(printf '%s' "$json" | jq -r '.on | has("schedule")')
  {
    echo "# Calls Aviary's $base at $tag. Generated by Aviary's starter"
    echo "# (scripts/new-starter.sh): replace this file from the next release's starter"
    echo "# rather than editing it."
    printf '%s' "$json" \
      | jq --arg uses "$repo/.github/workflows/$base@$tag" "$caller_program" \
      | yq -P '.' \
      | sed -e 's/^"on":/on:/' -e 's/^  workflow_dispatch: null$/  workflow_dispatch:/' \
      | if [ "$scheduled" = "true" ]; then
          # `schedule` is not a callable trigger, so the caller carries its own.
          # The placeholder is a comment: an operator who wants a schedule
          # writes it, and one who does not has nothing to delete.
          awk '
            { print }
            $0 == "on:" && !done {
              print "  # The called workflow also runs on a schedule. A schedule is not passed on"
              print "  # to a caller, so give this one your own by uncommenting and filling in:"
              print "  # schedule:"
              print "  #   - cron: '"'"'<minute> <hour> <day of month> <month> <day of week>'"'"'"
              done = 1
            }'
        else
          cat
        fi
  } > "$out/.github/workflows/$base"
  callers=$((callers + 1))
done < <(platform_workflows "$workflows")

if [ "$callers" -eq 0 ]; then
  echo "new-starter: no platform workflow under $workflows, so there is nothing to write callers for." >&2
  exit 1
fi

# --- Pointers --------------------------------------------------------------

# One pointer per .yaml file Aviary's root resource list names, with every
# object whose source is flux-system moved to the installation's own source
# for Aviary. An object on any other source (site-config's aerie-site) is left
# as it is. Aviary's own comments cite plan phases and are dropped.
pointers=()
while IFS= read -r entry; do
  case "$entry" in
    *.yaml) ;;
    *)
      echo "new-starter: $rootlist lists '$entry', which is not a .yaml layer file. A pointer is made for each .yaml file it lists; teach this script what to do with the other kind before releasing." >&2
      exit 1
      ;;
  esac
  [ -f "deploy/cluster/$entry" ] || { echo "new-starter: $rootlist lists $entry, which is not a file under deploy/cluster." >&2; exit 1; }
  {
    echo "# Points Flux at Aviary's $entry at $tag, through the aviary source in"
    echo "# aviary-source.yaml. Generated by Aviary's starter (scripts/new-starter.sh):"
    echo "# replace this file from the next release's starter rather than editing it."
    yq '(select(.spec.sourceRef.name == "flux-system") | .spec.sourceRef.name) = "aviary" | ... comments=""' "deploy/cluster/$entry"
  } > "$out/deploy/cluster/$entry"
  pointers+=("$entry")
done < <(yq ".resources[]" "$rootlist")

if [ "${#pointers[@]}" -eq 0 ]; then
  echo "new-starter: $rootlist lists no layer file, so there is nothing to write pointers for." >&2
  exit 1
fi

# --- The rest ----------------------------------------------------------------

fill "$here/starter/aviary-source.yaml" > "$out/deploy/cluster/aviary-source.yaml"
{
  fill "$here/starter/root-kustomization.head.yaml"
  echo "  - aviary-source.yaml"
  for p in "${pointers[@]}"; do
    echo "  - $p"
  done
} > "$out/deploy/cluster/kustomization.yaml"

fill "$here/starter/house-directory-README.md" > "$out/scripts/k3s/README.md"
fill "$here/starter/image-tags.yaml" > "$out/site/image-tags.yaml"
fill "$here/starter/site-kustomization.yaml" > "$out/site/kustomization.yaml"
fill "$here/starter/README.md.tmpl" > "$out/README.md"

echo "Wrote a starter for $repo at $tag to $out: $callers caller(s), ${#pointers[@]} pointer(s)."
