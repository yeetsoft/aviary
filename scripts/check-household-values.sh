#!/usr/bin/env bash
#
# Refuses a platform path that carries a value belonging to one installation:
# an address literal, a domain literal, this repository's own image under a
# literal registry namespace, a secret-shaped string, or a word on the
# operator's denylist. Bash plus `git grep`, not pwsh, because this has to run
# unchanged on a macOS developer's machine as well as the Linux and Windows
# CI runners - all three carry bash and git.
#
# Usage:
#   check-household-values.sh [--history] [--] <path>...
#
# Plain mode scans the working tree and asserts the given paths resolve to at
# least one tracked file, same as the trading-boundary CI guard. `--history`
# instead walks every commit `git rev-list HEAD` reaches and re-runs the same
# checks against each one's tree with `git grep <rev> --`, skipping that
# assertion - an old commit legitimately predates a path that only exists on
# the trunk today.
#
# The domain check's TLD list deliberately excludes .sh: it is Saint Helena's
# ccTLD as well as every shell script's own extension, and a blanket
# word.word match flagged every *.sh filename and PowerShell member chain
# (Exception.Message) in this tree before it was narrowed to a short list of
# real TLDs. No vendor host this script allows needs .sh.
#
# The denylist is read from the file $HOUSEHOLD_VALUES_DENYLIST_FILE names,
# or, failing that, from the untracked scripts/.household-values-denylist
# (gitignored - see .gitignore). One word per non-blank, non-"#" line,
# matched case-insensitively on a word boundary so a substring of an
# identifier cannot match. With no denylist file, the shape checks above
# still run and this says so on stdout. A denylist file that holds no word
# is refused: it would check nothing while reading as if it had.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

history_mode=0
if [ "${1:-}" = "--history" ]; then
  history_mode=1
  shift
fi
if [ "${1:-}" = "--" ]; then
  shift
fi

if [ "$#" -eq 0 ]; then
  echo "Usage: $0 [--history] [--] <path>..." >&2
  exit 2
fi

paths=("$@")

# --- shapes -------------------------------------------------------------

address_regex='\b([0-9]{1,3}\.){3}[0-9]{1,3}\b'
# The documentation ranges, loopback and the two public resolvers, plus three
# more shapes a scripted pass over the platform tree turned up, every one of
# them structural rather than this installation's:
#   - 100.64.0.0/10 (RFC 6598 Shared Address Space) and 100.100.100.100,
#     Tailscale's fixed MagicDNS resolver - the same for every tailnet.
#   - 2.5.29.17, the X.509 Subject Alternative Name extension's IANA OID,
#     which a four-group dotted number matches by coincidence.
#   - 0.0.1.0, the trailing version on the Windows capability name
#     OpenSSH.Client~~~~0.0.1.0, the same on every Windows host.
address_exclude='\b(127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|0\.0\.0\.0|192\.0\.2\.[0-9]{1,3}|198\.51\.100\.[0-9]{1,3}|203\.0\.113\.[0-9]{1,3}|1\.1\.1\.1|8\.8\.8\.8|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}|2\.5\.29\.17|0\.0\.1\.0)\b'

domain_regex='\b([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+(com|net|org|edu|io|biz)\b'

# Seeded by auditing every platform-half path in docs/seam-manifest.json: the
# vendor hosts the platform actually pulls images, charts or packages from.
# Anything the live scan still flags needs a structural reason added here (or
# to the ranges above) - never a one-off path exclusion.
vendor_hosts=(
  amazonaws.com cattle.io cert-manager.io cloudnative-pg.io cnpg.io
  coreos.com debian.org docker.io external-secrets.io fluentbit.io
  fluxcd.io gcr.io ghcr.io git-scm.com github.com github.io
  githubusercontent.com google.com grafana.com helm.sh jetstack.io
  k3s.io k8s.io kube-vip.io kubernetes.io letsencrypt.org longhorn.io
  schwab.com socket.io tailscale.com traefik.io ts.net ubuntu.com
)
vendor_pattern=""
for host in "${vendor_hosts[@]}"; do
  escaped="${host//./\\.}"
  if [ -z "$vendor_pattern" ]; then
    vendor_pattern="$escaped"
  else
    vendor_pattern="$vendor_pattern|$escaped"
  fi
done
# RFC 2606/6761 placeholders: example.com et al, and any domain whose label
# just ahead of the TLD is one of the other reserved names.
domain_exclude="\\b(example|test|invalid|localhost)\\.(com|net|org|edu|io)\\b|\\b($vendor_pattern)\\b"

# publish.yml's own image list.
image_regex='ghcr\.io/[^/[:space:]]+/(aerie-api|aerie-db|aerie-backup|aerie-kuma-provision|aerie-trading|aerie-kiosk-files|hatch-runner|hatch-local)\b'
# ${IMAGE_REGISTRY} and the repository owner are the two real substitutions;
# <owner> is the documented placeholder this tree already writes in comments
# and hints (scripts/k3s/cluster-config.json, deploy/cluster/data/backup/
# backup-cronjob.yaml) and in the fluent-bit service_tag test fixture, where
# a real registry owner would otherwise have to appear in a Lua literal.
image_exclude='ghcr\.io/(\$\{IMAGE_REGISTRY\}|\$\{\{[[:space:]]*github\.repository_owner[[:space:]]*\}\}|<owner>)/'

secret_regex='\b(AKIA|ASIA)[0-9A-Z]{16}\b|\b(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36}\b|\bgithub_pat_[A-Za-z0-9_]{22,}\b|-----BEGIN [A-Z ]*PRIVATE KEY-----|\baerie_ak_[A-Za-z0-9]{32}\b|\bhatch_ak_[A-Za-z0-9]+\b'

# --- denylist -------------------------------------------------------------

denylist_file="${HOUSEHOLD_VALUES_DENYLIST_FILE:-}"
denylist_required=1
if [ -z "$denylist_file" ]; then
  denylist_file="scripts/.household-values-denylist"
  denylist_required=0
fi

denylist_tmp=""
denylist_word_count=0
if [ -f "$denylist_file" ]; then
  denylist_tmp="$(mktemp)"
  trap 'rm -f "$denylist_tmp"' EXIT
  grep -vE '^[[:space:]]*(#|$)' "$denylist_file" > "$denylist_tmp" || true
  denylist_word_count=$(grep -c . "$denylist_tmp" || true)
  if [ "$denylist_word_count" -eq 0 ]; then
    echo "The denylist $denylist_file holds no word, so nothing would be checked against it. Put one value per line in it, or remove it to run the shape checks alone." >&2
    exit 1
  fi
elif [ "$denylist_required" -eq 1 ]; then
  echo "HOUSEHOLD_VALUES_DENYLIST_FILE names $denylist_file, which does not exist." >&2
  exit 1
else
  echo "No denylist file at $denylist_file and HOUSEHOLD_VALUES_DENYLIST_FILE is unset - the shape checks below still ran, but nothing was checked against a denylist."
fi

# --- search helpers ---------------------------------------------------

search() {
  local pattern="$1" rev="$2" hits status
  set +e
  if [ -n "$rev" ]; then
    hits=$(git grep -nIE "$pattern" "$rev" -- "${paths[@]}")
  else
    hits=$(git grep -nIE "$pattern" -- "${paths[@]}")
  fi
  status=$?
  set -e
  if [ "$status" -gt 1 ]; then
    echo "git grep failed with status $status searching for $pattern" >&2
    exit 1
  fi
  printf '%s' "$hits"
}

# Runs every shape check against one tree (the working tree when $1 is
# empty, or the commit $1 names) and reports any hit. Returns 1 if anything
# was refused.
run_shapes() {
  local rev="$1" ok=0 hits

  hits=$(search "$address_regex" "$rev")
  hits=$(printf '%s\n' "$hits" | grep -vE "$address_exclude" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "Address literal(s) outside the documentation ranges (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24), loopback, 0.0.0.0, and the two allowed public resolvers:" >&2
    echo "$hits" >&2
    ok=1
  fi

  hits=$(search "$domain_regex" "$rev")
  hits=$(printf '%s\n' "$hits" | grep -viE "$domain_exclude" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "Domain literal(s) that are neither a placeholder nor on the vendor allowlist:" >&2
    echo "$hits" >&2
    ok=1
  fi

  hits=$(search "$image_regex" "$rev")
  hits=$(printf '%s\n' "$hits" | grep -vE "$image_exclude" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "An image this repository publishes, written under a literal namespace rather than \${IMAGE_REGISTRY} or the repository owner:" >&2
    echo "$hits" >&2
    ok=1
  fi

  hits=$(search "$secret_regex" "$rev")
  hits=$(printf '%s\n' "$hits" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "Secret-shaped string(s):" >&2
    echo "$hits" >&2
    ok=1
  fi

  if [ "$denylist_word_count" -gt 0 ]; then
    local status
    set +e
    if [ -n "$rev" ]; then
      hits=$(git grep -nwiF -f "$denylist_tmp" "$rev" -- "${paths[@]}")
    else
      hits=$(git grep -nwiF -f "$denylist_tmp" -- "${paths[@]}")
    fi
    status=$?
    set -e
    if [ "$status" -gt 1 ]; then
      echo "git grep failed with status $status searching the denylist" >&2
      exit 1
    fi
    if [ -n "$hits" ]; then
      echo "Denylisted value(s):" >&2
      echo "$hits" >&2
      ok=1
    fi
  fi

  return "$ok"
}

# --- run ----------------------------------------------------------------

if [ "$history_mode" -eq 0 ]; then
  count=$(git ls-files -- "${paths[@]}" | wc -l)
  if [ "$count" -eq 0 ]; then
    echo "No tracked file resolves to any of: ${paths[*]} - this guard is looking at nothing." >&2
    exit 1
  fi

  if ! run_shapes ""; then
    exit 1
  fi
  echo "Checked $count file(s) at HEAD: no household value found."
else
  revs=$(git rev-list HEAD)
  rev_count=$(printf '%s\n' "$revs" | grep -c . || true)
  if [ "$rev_count" -eq 0 ]; then
    echo "git rev-list HEAD returned nothing - this guard is looking at nothing." >&2
    exit 1
  fi

  failed=0
  while IFS= read -r rev; do
    [ -n "$rev" ] || continue
    if ! run_shapes "$rev"; then
      failed=1
    fi
  done <<< "$revs"

  if [ "$failed" -ne 0 ]; then
    exit 1
  fi
  echo "Checked $rev_count commit(s) reachable from HEAD: no household value found at any of them."
fi
