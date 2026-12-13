#!/usr/bin/env bash
#
# Refuses a platform path that carries a value belonging to one installation:
# an address literal, a domain literal, this repository's own image under a
# literal registry namespace, or a secret-shaped string.
#
# Needs bash and a `git grep` whose -E honours POSIX bracket expressions,
# alternation and {n} intervals. It does not need `\b`, `\<` or `-P`: a word
# boundary is written out as a character class (see bound_pre and bound_post),
# because Apple's git matches `\b` against nothing. That is why the script
# runs a self-test before it trusts a scan: it points every shape at
# scripts/fixtures/household-values, which seeds one value of each, and exits
# 3 if any shape finds nothing there, or if the domain shape's own fixtures
# (domain.txt, domain-allowed.txt) do not round-trip. A git or grep that
# cannot do what a shape needs fails loudly instead of reporting a clean tree.
#
# Usage:
#   check-household-values.sh [--history] [--] <path>...
#
# Exit status: 0 clean, 1 refused, 2 usage, 3 the script itself could not run
# (a git or self-test failure, never a refusal).
#
# Plain mode scans the working tree and asserts the given paths resolve to at
# least one tracked file, so a renamed path fails rather than passing on
# nothing. `--history` instead walks every commit `git rev-list HEAD` reaches
# and re-runs the same checks against each one's tree with `git grep <rev> --`,
# skipping that assertion - an old commit legitimately predates a path that
# only exists on the trunk today.
#
# The domain shape matches every token under any of IANA's ~1,435 top-level
# domains (scripts/iana-tlds.txt), not a short list of common ones, then
# drops known-allowed classes: vendor hosts, RFC 2606/6761 placeholders, one
# invented example history cannot change, file extensions this tree uses as
# a last label (.md, .sh and the rest - a blanket word.word match flagged
# every *.sh filename and PowerShell member chain before these were excluded
# by rule), GitHub Actions expression contexts and field paths, both by
# first label. See domain_hits.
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

# `\b` is not a word boundary in every `git grep -E` (Apple's git ignores it),
# so a boundary is written out as a character class, which every one honours.
bound_pre='(^|[^0-9A-Za-z_])'
bound_post='([^0-9A-Za-z_]|$)'

address_regex="$bound_pre([0-9]{1,3}\.){3}[0-9]{1,3}$bound_post"
# The documentation ranges, loopback and the two public resolvers, plus three
# more shapes a scripted pass over the platform tree turned up, every one of
# them structural rather than this installation's:
#   - 100.64.0.0/10 (RFC 6598 Shared Address Space) and 100.100.100.100,
#     Tailscale's fixed MagicDNS resolver - the same for every tailnet.
#   - 2.5.29.17, the X.509 Subject Alternative Name extension's IANA OID,
#     which a four-group dotted number matches by coincidence.
#   - 0.0.1.0, the trailing version on the Windows capability name
#     OpenSSH.Client~~~~0.0.1.0, the same on every Windows host.
address_exclude="$bound_pre(127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|0\.0\.0\.0|192\.0\.2\.[0-9]{1,3}|198\.51\.100\.[0-9]{1,3}|203\.0\.113\.[0-9]{1,3}|1\.1\.1\.1|8\.8\.8\.8|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}|2\.5\.29\.17|0\.0\.1\.0)$bound_post"

# scripts/iana-tlds.txt: IANA's registry of top-level domains, tracked so the
# scan works offline (the file's own header says where it came from and
# when). Comment lines dropped, lowercased, joined with | below.
tld_list=$(grep -v '^#' scripts/iana-tlds.txt | tr '[:upper:]' '[:lower:]' | grep -v '^$')
tlds=$(printf '%s\n' "$tld_list" | paste -sd '|' -)

# Every maximal dotted token - no boundary class, so two hosts a space apart
# on the same line both match (see domain_hits).
domain_token_regex='[A-Za-z0-9][A-Za-z0-9_-]*(\.[A-Za-z0-9_-]+)+'
domain_label='[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
# Lowercase only: a capitalised last label is a member or type name
# (Exception.Message, System.IO, ASP.NET), never a host, so this shape does
# not refuse one.
domain_suffix_regex=":($domain_label\\.)+($tlds)\$"

# Seeded by auditing every platform-half path in docs/seam-manifest.json: the
# vendor hosts the platform actually pulls images, charts or packages from,
# plus two others - qemu-img's download host and the URL the TLD list above
# comes from, and vendors whose documentation and price pages the guide links
# (amazon.com, microsoft.com, nvidia.com). Anything the live scan still flags needs a structural reason
# added here (or to the ranges above) - never a one-off path exclusion.
vendor_hosts=(
  amazon.com amazonaws.com cattle.io cert-manager.io cloudbase.it cloudnative-pg.io
  cnpg.io coreos.com debian.org docker.io external-secrets.io fluentbit.io
  fluxcd.io gcr.io ghcr.io git-scm.com github.com github.io
  githubusercontent.com google.com grafana.com helm.sh iana.org jetstack.io
  k3s.io k8s.io kube-vip.io kubernetes.io letsencrypt.org longhorn.io
  microsoft.com nvidia.com schwab.com socket.io tailscale.com traefik.io ts.net ubuntu.com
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

# RFC 2606/6761 placeholders, and one invented name history cannot change: a
# node-label prefix every public commit once wrote, an invented example that
# belongs to no installation. The tip no longer writes it.
invented_examples=(aerie.family)
invented_pattern=$(printf '%s|' "${invented_examples[@]}")
invented_pattern="${invented_pattern%|}"
invented_pattern="${invented_pattern//./\\.}"

# File extensions this tree uses, as a file name's own last label rather than
# a host's - the only top-level domains this scan excludes.
file_extensions=(md sh zip py rs pid)
ext_pattern=$(printf '%s|' "${file_extensions[@]}")
ext_pattern="${ext_pattern%|}"

# GitHub Actions expression contexts, as a dotted path's first label.
github_contexts=(github env vars job jobs steps runner secrets strategy matrix needs inputs)
github_pattern=$(printf '%s|' "${github_contexts[@]}")
github_pattern="${github_pattern%|}"

# Field paths this tree writes, as a dotted path's first label.
field_paths=(kubernetes cm safe entry stem ctx labels metadata service spec traefik valueFrom defaults capacity entryPoint entryPoints involvedObject)
field_pattern=$(printf '%s|' "${field_paths[@]}")
field_pattern="${field_pattern%|}"

# jq variable member paths that history cannot change: the tokenizer drops the
# `$`, so `$w.name` reads as a host under the "name" top-level domain. Exact
# tokens, not a first label, so a one-letter host elsewhere is still refused. The tip writes
# these as `($w | .name)`.
jq_history_paths=('w\.name' '[xy]\.spec\.sourceRef\.name')
jq_history_pattern=$(printf '%s|' "${jq_history_paths[@]}")
jq_history_pattern="${jq_history_pattern%|}"

# A vendor host, placeholder or invented example must start its own label -
# preceded by the colon that opens the token or by a dot - so a hyphenated
# name ending the same way is not read as the host itself. A file extension
# already needs a literal dot in front of it. A GitHub context or field path
# is anchored to the token's first label, right after that same colon.
domain_allowed_regex="[:.](${vendor_pattern})\$|[:.](example|test|invalid|localhost)\\.(com|net|org|edu|io)\$|[:.](${invented_pattern})\$|\\.(${ext_pattern})\$|:(${github_pattern})\\.|:(${field_pattern})\\.|:(${jq_history_pattern})\$"

# publish.yml's own image list, and the aerie-* names the images carried
# before Aviary published them as aviary-* - kept, so --history and a stray
# old literal are still refused.
image_regex="ghcr\.io/[^/[:space:]]+/(aviary-backup|aviary-kuma-provision|aerie-api|aerie-db|aerie-backup|aerie-kuma-provision|aerie-trading|aerie-kiosk-files|hatch-runner|hatch-local)$bound_post"
# ${IMAGE_REGISTRY} and the repository owner are the two real substitutions;
# <owner> is the documented placeholder this tree already writes in comments
# and hints (scripts/k3s/cluster-config.json, deploy/cluster/data/backup/
# backup-cronjob.yaml) and in the fluent-bit service_tag test fixture, where
# a real registry owner would otherwise have to appear in a Lua literal.
image_exclude='ghcr\.io/(\$\{IMAGE_REGISTRY\}|\$\{\{[[:space:]]*github\.repository_owner[[:space:]]*\}\}|<owner>)/'

secret_regex="$bound_pre(AKIA|ASIA)[0-9A-Z]{16}$bound_post|$bound_pre(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36}$bound_post|${bound_pre}github_pat_[A-Za-z0-9_]{22,}$bound_post|-----BEGIN [A-Z ]*PRIVATE KEY-----|${bound_pre}aerie_ak_[A-Za-z0-9]{32}$bound_post|${bound_pre}hatch_ak_[A-Za-z0-9]+$bound_post"

# --- search helpers ---------------------------------------------------

# search <pattern> <rev> <path>...  - $rev is empty for the working tree.
search() {
  local pattern="$1" rev="$2" hits status
  shift 2
  set +e
  if [ -n "$rev" ]; then
    hits=$(git grep -nIE "$pattern" "$rev" -- "$@")
  else
    hits=$(git grep -nIE "$pattern" -- "$@")
  fi
  status=$?
  set -e
  if [ "$status" -gt 1 ]; then
    echo "git grep failed with status $status searching for $pattern" >&2
    exit 3
  fi
  printf '%s' "$hits"
}

# domain_hits <rev> <path>...  - every maximal dotted token under a listed
# top-level domain in the given tree, minus the allowed classes above.
# $rev is empty for the working tree. Exit 3, not 1, on a git failure: that
# is not a refusal, and scan-fixture reads exit 1 alone as one.
domain_hits() {
  local rev="$1" hits status
  shift
  set +e
  if [ -n "$rev" ]; then
    hits=$(git grep -noIE "$domain_token_regex" "$rev" -- "$@")
  else
    hits=$(git grep -noIE "$domain_token_regex" -- "$@")
  fi
  status=$?
  set -e
  if [ "$status" -gt 1 ]; then
    echo "git grep failed with status $status searching for $domain_token_regex" >&2
    exit 3
  fi
  hits=$(printf '%s\n' "$hits" | grep -E "$domain_suffix_regex" | grep -viE "$domain_allowed_regex" | grep -v '^$' || true)
  printf '%s' "$hits"
}

# Names of the shapes the last run_shapes refused: address, domain, image,
# secret. The self-test reads it to see which shapes matched nothing.
refused_shapes=()

# run_shapes <rev> <path>...  - runs every shape check against one tree (the
# working tree when $rev is empty, or the commit it names) and reports any
# hit. Returns 1 if anything was refused.
run_shapes() {
  local rev="$1" ok=0 hits
  shift
  refused_shapes=()

  hits=$(search "$address_regex" "$rev" "$@")
  hits=$(printf '%s\n' "$hits" | grep -vE "$address_exclude" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "Address literal(s) outside the documentation ranges (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24), loopback, 0.0.0.0, and the two allowed public resolvers:" >&2
    echo "$hits" >&2
    ok=1
    refused_shapes+=(address)
  fi

  hits=$(domain_hits "$rev" "$@")
  if [ -n "$hits" ]; then
    echo "Domain literal(s) under a top-level domain an installation could own, that are neither a placeholder, a file name nor on the vendor allowlist:" >&2
    echo "$hits" >&2
    ok=1
    refused_shapes+=(domain)
  fi

  hits=$(search "$image_regex" "$rev" "$@")
  hits=$(printf '%s\n' "$hits" | grep -vE "$image_exclude" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "An image this repository publishes, written under a literal namespace rather than \${IMAGE_REGISTRY} or the repository owner:" >&2
    echo "$hits" >&2
    ok=1
    refused_shapes+=(image)
  fi

  hits=$(search "$secret_regex" "$rev" "$@")
  hits=$(printf '%s\n' "$hits" | grep -v '^$' || true)
  if [ -n "$hits" ]; then
    echo "Secret-shaped string(s):" >&2
    echo "$hits" >&2
    ok=1
    refused_shapes+=(secret)
  fi

  return "$ok"
}

# --- self-test ----------------------------------------------------------

# Every shape must refuse something in the fixture that seeds one of each. A
# shape that finds nothing there is a shape the git/grep in use cannot run, and
# a scan built on it would report a clean tree whatever the tree held.
fixture=scripts/fixtures/household-values

self_test() {
  local shape missing=() tld_count domain_fixture_hits line host missing_hosts=() allowed_hits
  run_shapes "" "$fixture" 2>/dev/null || true
  for shape in address domain image secret; do
    case " ${refused_shapes[*]-} " in
      *" $shape "*) ;;
      *) missing+=("$shape") ;;
    esac
  done
  if [ "${#missing[@]}" -ne 0 ]; then
    echo "The shapes matched nothing in $fixture, a fixture built to trip every one of them: $(IFS=,; echo "${missing[*]}")." >&2
    echo "This git grep cannot run the shapes, so a scan with it would pass whatever the tree holds. git --version: $(git --version)" >&2
    exit 3
  fi

  tld_count=$(printf '%s\n' "$tld_list" | grep -c . || true)
  if [ "$tld_count" -lt 1000 ]; then
    echo "scripts/iana-tlds.txt has only $tld_count entries - too few to be IANA's real list." >&2
    exit 3
  fi

  # Every seeded host in domain.txt must come back out of domain_hits, or the
  # domain shape has stopped refusing something it is meant to.
  domain_fixture_hits=$(domain_hits "" "$fixture/domain.txt")
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [ -n "$line" ] || continue
    host="${line##* }"
    if ! printf '%s\n' "$domain_fixture_hits" | grep -qF ":$host"; then
      missing_hosts+=("$host")
    fi
  done < "$fixture/domain.txt"
  if [ "${#missing_hosts[@]}" -ne 0 ]; then
    echo "The domain shape did not refuse the seeded host(s) in $fixture/domain.txt: ${missing_hosts[*]}." >&2
    exit 3
  fi

  # Nothing in domain-allowed.txt may come back out of domain_hits, or the
  # domain shape refuses a name it is meant to allow.
  allowed_hits=$(domain_hits "" "$fixture/domain-allowed.txt")
  if [ -n "$allowed_hits" ]; then
    echo "The domain shape refused a name $fixture/domain-allowed.txt seeds as allowed:" >&2
    echo "$allowed_hits" >&2
    exit 3
  fi
}

self_test

# --- run ----------------------------------------------------------------

if [ "$history_mode" -eq 0 ]; then
  count=$(git ls-files -- "${paths[@]}" | wc -l)
  if [ "$count" -eq 0 ]; then
    echo "No tracked file resolves to any of: ${paths[*]} - this guard is looking at nothing." >&2
    exit 3
  fi

  if ! run_shapes "" "${paths[@]}"; then
    exit 1
  fi
  echo "Checked $count file(s) at HEAD: no household value found."
else
  revs=$(git rev-list HEAD)
  rev_count=$(printf '%s\n' "$revs" | grep -c . || true)
  if [ "$rev_count" -eq 0 ]; then
    echo "git rev-list HEAD returned nothing - this guard is looking at nothing." >&2
    exit 3
  fi

  failed=0
  while IFS= read -r rev; do
    [ -n "$rev" ] || continue
    if ! run_shapes "$rev" "${paths[@]}"; then
      failed=1
    fi
  done <<< "$revs"

  if [ "$failed" -ne 0 ]; then
    exit 1
  fi
  echo "Checked $rev_count commit(s) reachable from HEAD: no household value found at any of them."
fi
