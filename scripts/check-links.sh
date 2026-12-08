#!/usr/bin/env bash
#
# Refuses a tree whose markdown holds a relative link that leads nowhere.
#
# Read: every inline link or image target, `](target)`, and every reference
# definition, `[label]: target`, in the tracked *.md files under the root. A
# link is matched from `](`, so one whose text wraps onto a second line is
# still found. Fenced blocks and inline code spans are not links and are
# skipped, as are targets starting `http://`, `https://`, `mailto:` or `#`.
#
# A target resolves against the linking file's directory, or against the root
# when it starts `/`, with any `#fragment` removed - whether the heading it
# names exists is not checked. It passes when it is a tracked file, a directory
# holding a tracked file, or the root itself. A path that climbs above the root
# is dead, whatever is on disk there.
#
# A guard that looked at nothing does not pass: no markdown files, or no
# relative link in any of them, is itself a failure.
#
# Exception classes. There is no exclusion by a single path or name; an
# exception is a class, and its reason is written beside it:
#   (a) a markdown file with a `fixtures` path component, relative to the
#       root: it seeds dead links on purpose. It can still be a link's target.
#
# Usage:
#   check-links.sh [--] [<root-directory>]
#
# The root defaults to the repository the caller stands in; the script never
# changes directory, so an installation can run it from its own checkout of
# Aviary. Needs only bash, git and awk. No regex intervals, LC_ALL=C and
# bash 3.2, so older awks, macOS and Linux give the same answer.
set -euo pipefail

export LC_ALL=C

if [ "${1:-}" = "--" ]; then
  shift
fi
root="${1:-$(git rev-parse --show-toplevel)}"
root="${root%/}"

# Takes the tracked paths, relative to the root, on stdin. The root reaches awk
# through the environment, since -v would read a backslash in it as an escape.
read -r -d '' program <<'AWK' || true
# The path a target names, relative to the root, with `.` and `..` collapsed.
# One that climbs above the root keeps its leading `..`.
function resolve(file, target,    path, parts, count, i, depth, stack, out) {
  if (substr(target, 1, 1) == "/") {
    path = target
  } else {
    path = file
    if (!sub(/[^\/]*$/, "", path)) path = ""
    path = path target
  }
  count = split(path, parts, "/")
  depth = 0
  for (i = 1; i <= count; i++) {
    if (parts[i] == "" || parts[i] == ".") continue
    if (parts[i] == ".." && depth > 0 && stack[depth] != "..") depth--
    else stack[++depth] = parts[i]
  }
  out = ""
  for (i = 1; i <= depth; i++) out = out (i > 1 ? "/" : "") stack[i]
  return out
}

function check(file, number, written,    target, path) {
  sub(/^[ \t]+/, "", written)
  if (substr(written, 1, 1) == "<" && index(written, ">")) {
    written = substr(written, 2, index(written, ">") - 2)
  } else {
    sub(/[ \t].*$/, "", written)   # a title
  }
  if (written == "" || written ~ /^(http:\/\/|https:\/\/|mailto:|#)/) return
  target = written
  sub(/#.*$/, "", target)
  links++
  path = resolve(file, target)
  if (path == "" || (path in tracked) || (path in directory)) return
  printf "%s:%d: %s -> %s\n", file, number, written, path
  dead++
}

# A line without its inline code spans. An odd number of backticks leaves no
# way to tell inside from outside, so nothing is dropped.
function without_code(line,    pieces, count, i, out) {
  count = split(line, pieces, "`")
  if (count % 2 == 0) return line
  out = ""
  for (i = 1; i <= count; i += 2) out = out pieces[i]
  return out
}

# The run of backticks or tildes, three or longer, that starts a line after any
# spaces: a fence's marker. Empty when the line starts with none.
function marker(line) {
  sub(/^ +/, "", line)
  if (match(line, /^```+/) || match(line, /^~~~+/)) return substr(line, 1, RLENGTH)
  return ""
}

function read_markdown(file,    path, line, number, status, run, fence, rest, end) {
  path = root "/" file
  number = 0
  fence = ""
  while ((status = (getline line < path)) > 0) {
    number++
    sub(/\r$/, "", line)
    run = marker(line)
    if (fence != "") {
      # Closed by the same character, at least as many of them.
      if (index(run, fence) == 1) fence = ""
      continue
    }
    # Backticks later on the line make it a code span, not a fence.
    if (run != "" && !(substr(run, 1, 1) == "`" && index(substr(line, index(line, run) + length(run)), "`"))) {
      fence = run
      continue
    }
    line = without_code(line)

    if (match(line, /^ ? ? ?\[/)) {
      rest = substr(line, RLENGTH + 1)
      end = index(rest, "]")
      if (end && substr(rest, end + 1, 1) == ":" && substr(rest, 1, 1) != "^") {
        check(file, number, substr(rest, end + 2))
      }
    }

    rest = line
    while ((end = index(rest, "](")) > 0) {
      rest = substr(rest, end + 2)
      end = index(rest, ")")
      if (end == 0) break
      check(file, number, substr(rest, 1, end - 1))
    }
  }
  close(path)
  if (status < 0) {
    printf "%s: tracked, but cannot be read\n", file
    dead++
  }
}

BEGIN { root = ENVIRON["LINKS_ROOT"] }

{
  tracked[$0] = 1
  parent = $0
  while (sub(/\/[^\/]*$/, "", parent)) directory[parent] = 1
  # Class (a): markdown under a fixtures directory is not read.
  if ($0 ~ /\.md$/ && $0 !~ /(^|\/)fixtures\//) markdown[++files] = $0
}

END {
  if (files == 0) {
    print "check-links: no markdown files were found under " root
    exit 1
  }
  for (i = 1; i <= files; i++) read_markdown(markdown[i])
  if (dead) {
    print "check-links: dead links, listed above as <file>:<line>: <target> -> <resolved path>."
    exit 1
  }
  if (links == 0) {
    print "check-links: no relative links were found under " root
    exit 1
  }
  printf "Checked %d relative link(s) in %d markdown file(s): every one resolves.\n", links, files
}
AWK

# awk prints everything to stdout, and a refusal is moved to stderr here: an
# awk that opens /dev/stderr itself truncates a log it was redirected to.
if report=$(git -C "$root" -c core.quotepath=off ls-files | LINKS_ROOT="$root" awk "$program"); then
  printf '%s\n' "$report"
else
  printf '%s\n' "$report" >&2
  exit 1
fi
