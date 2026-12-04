#!/usr/bin/env bash
#
# Tests scripts/release/next-version.sh against invented tag lists - never a
# repository's real tags. Run by `make release-test`; exits non-zero on the
# first failure, the way the pwsh tests throw.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
script=scripts/release/next-version.sh

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# expect_ok <label> <request> <expected next> <expected previous> <tag>...
expect_ok() {
  local label="$1" request="$2" want_next="$3" want_previous="$4"
  shift 4
  local out
  if ! out=$(printf '%s\n' "$@" | bash "$script" "$request" 2>&1); then
    fail "$label: refused: $out"
  fi
  local want
  want=$(printf 'next=%s\nprevious=%s' "$want_next" "$want_previous")
  [ "$out" = "$want" ] || fail "$label: expected [$want], got [$out]"
  echo "ok   $label"
}

# expect_refused <label> <request> <message fragment> <tag>...
expect_refused() {
  local label="$1" request="$2" fragment="$3"
  shift 3
  local out stdout
  stdout=$(mktemp)
  if printf '%s\n' "$@" | bash "$script" "$request" > "$stdout" 2> "$stdout.err"; then
    rm -f "$stdout" "$stdout.err"
    fail "$label: accepted, expected a refusal"
  fi
  out=$(cat "$stdout.err")
  [ ! -s "$stdout" ] || { rm -f "$stdout" "$stdout.err"; fail "$label: refused, but wrote to standard output"; }
  rm -f "$stdout" "$stdout.err"
  case "$out" in
    *"$fragment"*) echo "ok   $label" ;;
    *) fail "$label: refused, but not for [$fragment]: $out" ;;
  esac
}

# The first release.
expect_ok "no tags, minor"  minor v0.1.0 ""
expect_ok "no tags, patch"  patch v0.0.1 ""
expect_ok "no tags, major"  major v1.0.0 ""
expect_ok "no tags, explicit 0.1.0" 0.1.0 v0.1.0 ""

# Each bump from v0.1.0.
expect_ok "v0.1.0, patch" patch v0.1.1 v0.1.0 refs/tags/v0.1.0
expect_ok "v0.1.0, minor" minor v0.2.0 v0.1.0 refs/tags/v0.1.0
expect_ok "v0.1.0, major" major v1.0.0 v0.1.0 refs/tags/v0.1.0

# Numeric, not alphabetical, and not by input order.
expect_ok "v0.9.0 and v0.10.0" patch v0.10.1 v0.10.0 refs/tags/v0.9.0 refs/tags/v0.10.0
expect_ok "reversed input order" patch v0.10.1 v0.10.0 refs/tags/v0.10.0 refs/tags/v0.9.0
expect_ok "v1.2.10 over v1.2.9" patch v1.2.11 v1.2.10 v1.2.9 v1.2.10 v1.1.99

# Tags that do not count.
expect_ok "pre-release ignored" patch v0.1.1 v0.1.0 refs/tags/v0.1.0 refs/tags/v1.0.0-rc1
expect_ok "tag without v ignored" patch v0.1.1 v0.1.0 refs/tags/v0.1.0 refs/tags/2.0.0
expect_ok "other tags ignored" minor v0.2.0 v0.1.0 refs/tags/v0.1.0 refs/tags/nightly refs/tags/v1 refs/tags/v1.2

# An explicit version, with or without the v.
expect_ok "explicit 0.2.0"  0.2.0  v0.2.0 v0.1.0 refs/tags/v0.1.0
expect_ok "explicit v0.2.0" v0.2.0 v0.2.0 v0.1.0 refs/tags/v0.1.0

# Refusals.
expect_refused "existing explicit version" 0.1.0 "already exists" refs/tags/v0.1.0
expect_refused "existing explicit version, v form" v0.1.0 "already exists" v0.1.0
expect_refused "not semver: banana" banana "not major, minor, patch" refs/tags/v0.1.0
expect_refused "not semver: 1.2" 1.2 "not major, minor, patch" refs/tags/v0.1.0
expect_refused "not semver: leading zero" v01.2.3 "not major, minor, patch"
expect_refused "not semver: pre-release" 1.0.0-rc1 "not major, minor, patch"
expect_refused "not semver: bump in capitals" MINOR "not major, minor, patch"

echo "All next-version tests passed."
