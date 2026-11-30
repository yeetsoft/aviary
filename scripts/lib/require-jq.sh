# shellcheck shell=bash
#
# Puts jq on PATH for the script that sources this, fetching it when it has to.
#
#   . scripts/lib/require-jq.sh
#   require_jq export-aviary || exit 1
#
# A jq already on PATH is used as it is. Otherwise this uses the jq pinned in
# scripts/versions.json: downloaded on first use into a per-user cache,
# checked against the release's own SHA-256 before it is trusted, and reused
# from there after that. Nothing is installed system-wide and nothing needs an
# administrator, so a machine without jq runs the script instead of stopping
# on it.
#
# The pins are read with grep, because jq is the thing that may be missing.
# Each pattern matches text only the jq entry carries, and must match once.
#
# Sourced, never run. It sets no shell options of its own, so the caller's
# `set -euo pipefail`, or the lack of it, is left as it was.

_require_jq_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# require_jq [name]
#   name: what the caller calls itself in its own messages.
# Returns non-zero, having said why on stderr, when jq can be neither found
# nor fetched.
require_jq() {
  local who="${1:-require-jq}"

  if command -v jq >/dev/null 2>&1; then
    return 0
  fi

  local root pins
  root="$(git rev-parse --show-toplevel)" || return 1
  pins="$root/scripts/versions.json"

  local os="" arch="" exe=jq
  case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    MINGW* | MSYS* | CYGWIN*) os=windows exe=jq.exe ;;
  esac
  case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    arm64 | aarch64) arch=arm64 ;;
  esac

  local asset="jq-$os-$arch"
  [ "$os" = windows ] && asset="$asset.exe"

  # The release directory, from the jq entry's own url, and the one checksum
  # line for this machine's asset, copied verbatim from the release.
  local base sha
  base=$(grep -o '"url": *"https://github\.com/jqlang/jq/releases/download/jq-[0-9][0-9.]*/' "$pins" | sed 's/^"url": *"//' || true)
  sha=$(grep -o "\"[0-9a-f]\{64\}  $asset\"" "$pins" | cut -c2-65 || true)

  if [ -z "$os" ] || [ -z "$arch" ] ||
    [ "$(printf '%s\n' "$base" | grep -c .)" -ne 1 ] ||
    [ "$(printf '%s\n' "$sha" | grep -c .)" -ne 1 ]; then
    echo "$who: jq is not on PATH, and $pins pins no jq for $(uname -s) $(uname -m). Install jq and run this again." >&2
    return 1
  fi

  local version="${base%/}"
  version="${version##*/jq-}"
  local dir="${XDG_CACHE_HOME:-$HOME/.cache}/aerie/jq/$version"

  if [ ! -x "$dir/$exe" ]; then
    if ! command -v curl >/dev/null 2>&1; then
      echo "$who: jq is not on PATH, and neither is curl to fetch it with. Install jq and run this again." >&2
      return 1
    fi

    echo "$who: jq is not on PATH - fetching the pinned jq $version into $dir." >&2
    mkdir -p "$dir" || return 1

    # Downloaded beside its final name and moved into place only once the
    # hash has passed, so an interrupted run never leaves a binary the check
    # above would trust next time.
    local part="$dir/$exe.part.$$"
    if ! curl -fsSL --retry 3 -o "$part" "$base$asset"; then
      rm -f "$part"
      echo "$who: could not download $base$asset. Install jq and run this again." >&2
      return 1
    fi

    local actual
    actual=$(_require_jq_sha256 "$part")
    if [ -z "$actual" ]; then
      rm -f "$part"
      echo "$who: neither sha256sum nor shasum is on PATH to check the jq download with. Install jq and run this again." >&2
      return 1
    fi
    if [ "$actual" != "$sha" ]; then
      rm -f "$part"
      echo "$who: $base$asset does not match the SHA-256 pinned in $pins - refusing to use it." >&2
      echo "  expected: $sha" >&2
      echo "  actual:   $actual" >&2
      return 1
    fi

    chmod 755 "$part" && mv -f "$part" "$dir/$exe" || {
      rm -f "$part"
      return 1
    }
  fi

  PATH="$dir:$PATH"
  export PATH

  if ! jq --version >/dev/null 2>&1; then
    echo "$who: $dir/$exe is there but does not run. Delete it, or install jq, and run this again." >&2
    return 1
  fi
}
