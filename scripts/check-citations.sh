#!/usr/bin/env bash
#
# Refuses a tracked file that still cites the old build plan or names a
# router vendor this platform does not use.
#
# Read: every tracked file under the root, by three shapes:
#   - plan-citation: "cluster plan" or "phase" followed by a number, upper or
#     lower case, anywhere.
#   - step-id: a bare step id such as 3b.10, anywhere but *.ps1 and *.md,
#     where an id may be quoted as a label.
#   - router-vendor: pfSense, anywhere.
#
# Exception classes. There is no exclusion by rule name; an exception is an
# exact line or path, with the reason written beside it in the allow_lines/
# allow_paths tables below:
#   (a) the comment Install-K3sNode.ps1 and Initialize-NodeStorage.ps1 write
#       into a node's own files, naming the script and the plan phase it once
#       came from;
#   (b) the pattern list in scripts/tests/ValuesDocument.test.ps1 that proves
#       docs/values.md carries none of these shapes;
#   (c) this script and its fixture, which must seed every shape to prove the
#       check still refuses it.
#
# Usage:
#   check-citations.sh [--] [<root-directory>]
#
# The root defaults to the repository the caller stands in; the script never
# changes directory, so an installation can run it from its own checkout of
# Aviary. Needs only bash, git and awk. No regex intervals, LC_ALL=C and
# bash 3.2, so older awks, macOS and Linux give the same answer.
#
# Exit status: 0 clean, 1 refused or no tracked file, 2 or more a git failure.
set -euo pipefail

export LC_ALL=C

if [ "${1:-}" = "--" ]; then
  shift
fi
root="${1:-$(git rev-parse --show-toplevel)}"
root="${root%/}"

# `\b` is not a word boundary in every `git grep -E` (Apple's git ignores it),
# so a boundary is written out as a character class, which every one honours.
bound_pre='(^|[^0-9A-Za-z_])'
bound_post='([^0-9A-Za-z_]|$)'

plan_pattern="${bound_pre}(cluster[[:space:]]+plan|phase[[:space:]]+[0-9])"
step_pattern="(^|[^0-9A-Za-z_.])[0-9][a-c]\.[0-9]+${bound_post}"
vendor_pattern='pfsense'

# search <pattern> <path>...  - prints git grep's hits, "<file>:<line>:<text>".
search() {
  local pattern="$1" hits status
  shift
  set +e
  hits=$(git -C "$root" -c core.quotepath=off grep -nIiE "$pattern" -- "$@")
  status=$?
  set -e
  if [ "$status" -gt 1 ]; then
    echo "check-citations: git grep failed with status $status searching for $pattern" >&2
    exit 2
  fi
  printf '%s' "$hits"
}

count=$(git -C "$root" ls-files | wc -l)
if [ "$count" -eq 0 ]; then
  echo "check-citations: no tracked file was found under $root" >&2
  exit 1
fi

report=""
hits=$(search "$plan_pattern" .)
[ -n "$hits" ] && report="$report$(printf '%s\n' "$hits" | sed 's/^\([^:]*\):\([0-9]*\):/\1:\2: plan-citation: /')"$'\n'

hits=$(search "$step_pattern" . ':(exclude)*.ps1' ':(exclude)*.md')
[ -n "$hits" ] && report="$report$(printf '%s\n' "$hits" | sed 's/^\([^:]*\):\([0-9]*\):/\1:\2: step-id: /')"$'\n'

hits=$(search "$vendor_pattern" .)
[ -n "$hits" ] && report="$report$(printf '%s\n' "$hits" | sed 's/^\([^:]*\):\([0-9]*\):/\1:\2: router-vendor: /')"$'\n'

# Allowed by exact line text, trimmed of surrounding spaces, keyed on the
# path it was written into - one entry covers both lines Install-K3sNode.ps1
# writes (313 and 321), which are identical. The two node-file comments
# naming 6b.9 and 6b.8 (Install-K3sNode.ps1:314, :323) get no entry: they are
# step ids in a .ps1, which the step-id rule already excludes by extension,
# so an entry there would excuse nothing.
read -r -d '' allow_lines <<'TABLE' || true
scripts/k3s/Install-K3sNode.ps1	'# Managed by Aerie: scripts/k3s/Install-K3sNode.ps1 (the cluster plan Phase 6b.1).'
scripts/k3s/Initialize-NodeStorage.ps1	'# Managed by Aerie: scripts/k3s/Initialize-NodeStorage.ps1 (the cluster plan Phase 3b.2).'
scripts/tests/ValuesDocument.test.ps1	foreach ($stale in '[Pp]hase \d', '\b\d[ab]\.\d', 'cd\.yml', 'compose\.[a-z.]*yml', 'docs[/]plans', 'cluster plan', 'pfSense') {
TABLE

# Allowed by whole path, relative to the repository root - so a fixture run
# under its own root is not excused by these. A trailing slash matches
# anything under that directory.
read -r -d '' allow_paths <<'TABLE' || true
scripts/check-citations.sh
scripts/fixtures/citations/
TABLE

read -r -d '' program <<'AWK' || true
BEGIN {
  FS = "\t"
  n = split(ENVIRON["ALLOW_LINES"], lines, "\n")
  for (i = 1; i <= n; i++) {
    if (split(lines[i], parts, "\t") == 2) allow_line[parts[1], parts[2]] = 1
  }
  m = split(ENVIRON["ALLOW_PATHS"], paths, "\n")
  for (i = 1; i <= m; i++) {
    if (paths[i] != "") allow_path[paths[i]] = 1
  }
}
{
  if ($0 == "") next
  line = $0
  file = line
  sub(/:.*/, "", file)
  rest = line
  sub(/^[^:]*:[0-9]*: [a-z-]+: /, "", rest)
  text = rest
  sub(/^[ \t]+/, "", text)
  sub(/[ \t]+$/, "", text)

  if (file in allow_path) next
  for (p in allow_path) {
    if (substr(p, length(p), 1) == "/" && index(file, p) == 1) next
  }
  if ((file, text) in allow_line) next

  print line
  refused = 1
}
END {
  exit refused ? 1 : 0
}
AWK

if survivors=$(printf '%s' "$report" | ALLOW_LINES="$allow_lines" ALLOW_PATHS="$allow_paths" awk "$program"); then
  echo "check-citations: no plan citation, step id or router vendor outside the tracked allowances."
else
  printf '%s\n' "$survivors" >&2
  echo "check-citations: lines above cite the old build plan, a step id or a router vendor - by file and line." >&2
  exit 1
fi
