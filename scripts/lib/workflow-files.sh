# shellcheck shell=bash
#
# The one reading of Aviary's platform workflows, shared by the scripts that
# need to know which workflows an installation calls and what each declares:
# scripts/check-workflows-callable.sh, scripts/new-starter.sh and
# scripts/check-starter.sh.
#
#   . scripts/lib/workflow-files.sh
#   require_yq check-starter || exit 1
#   for f in $(platform_workflows .github/workflows); do workflow_json "$f"; done
#
# A platform workflow is every file under the workflow directory except this
# repository's own build (ci), its image publishing (publish) and its release
# (release): those are not entry points an installation calls.
#
# Sourced, never run. It sets no shell options of its own.

# The files that are not platform workflows.
workflow_exempt_re='^(ci|publish|release)\.ya?ml$'

# require_yq [name]
#   name: what the caller calls itself in its own messages.
# Returns non-zero, having said why on stderr, unless mikefarah's yq is on
# PATH. The Python yq of the same name is a different tool.
require_yq() {
  local who="${1:-workflow-files}"
  if ! command -v yq >/dev/null 2>&1 || ! yq --version 2>&1 | grep -qi 'mikefarah'; then
    echo "$who: mikefarah's yq is not on PATH (it is preinstalled on GitHub's hosted runners; https://github.com/mikefarah/yq). The Python yq of the same name is not the one." >&2
    return 1
  fi
}

# platform_workflows <directory>
# Prints the path of each platform workflow in the directory, one per line,
# in name order. Prints nothing for a directory with none.
platform_workflows() {
  local dir="$1" f base
  for f in "$dir"/*.yml "$dir"/*.yaml; do
    [ -e "$f" ] || continue
    base="$(basename "$f")"
    if [[ "$base" =~ $workflow_exempt_re ]]; then
      continue
    fi
    printf '%s\n' "$f"
  done | LC_ALL=C sort
}

# workflow_json <file>
# Prints the workflow as JSON, or fails with yq's own message.
workflow_json() {
  yq -o=json '.' "$1" 2>&1
}
