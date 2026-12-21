#!/usr/bin/env bash
#
# Renders the fluent-bit chart with the HelmRelease's own values and proves
# what the LOG_FORWARDS key does to the config. Run by
# `make fluent-bit-forwards-test`; exits non-zero on the first failure, the
# way the pwsh tests throw. Needs kubectl, yq (mikefarah, v4), helm and the
# network to pull the chart the HelmRelease pins.
#
# The HelmRelease carries two Flux substitution tokens - LOG_FORWARDS and
# LOG_FORWARD_SECRET - that Flux fills in on the cluster. This test fills them
# in the same way (the token's own default, or the value a case gives) and
# then renders the chart with `helm template`, which is what Helm runs on the
# cluster, so what is asserted is the file the pod would read.
#
#   bash scripts/tests/fluent-bit-forwards.test.sh --print-default
#
# prints the render with no forward set. It writes the golden file only when
# redirected there by hand, and the golden changes only when the default
# config is meant to change.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

controllers=deploy/cluster/observability/controllers
golden=scripts/fixtures/script-tests/fluent-bit/no-forward.conf
default_forwards='[]'
default_secret='fluent-bit-log-forward'

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

kubectl kustomize "$controllers" > "$work/rendered.yaml"
yq 'select(.kind == "HelmRelease" and .metadata.name == "fluent-bit")' "$work/rendered.yaml" > "$work/release.yaml"
[ -s "$work/release.yaml" ] || fail "no fluent-bit HelmRelease in the rendered $controllers"

# The chart and version the HelmRelease pins, so a chart upgrade is tested
# against the next render and never against a copy that has drifted.
chart_name=$(yq '.spec.chart.spec.chart' "$work/release.yaml")
chart_version=$(yq '.spec.chart.spec.version' "$work/release.yaml")
chart_repo=$(yq 'select(.kind == "HelmRepository" and .metadata.name == "fluent") | .spec.url' "$work/rendered.yaml")
[ -n "$chart_repo" ] || fail "no HelmRepository named fluent in the rendered $controllers"
helm pull "$chart_name" --repo "$chart_repo" --version "$chart_version" --destination "$work" > /dev/null
chart="$work/$chart_name-$chart_version.tgz"

yq '.spec.values' "$work/release.yaml" > "$work/values.template.yaml"

# render <forwards> <secret> <what>: the file `what` names, from a render with
# the two tokens filled in. what is `config` (the fluent-bit.conf key) or
# `daemonset` (the pod spec).
render() {
  local forwards="$1" secret="$2" what="$3" values
  values=$(<"$work/values.template.yaml")
  values=${values//'${LOG_FORWARDS:='"$default_forwards"'}'/$forwards}
  values=${values//'${LOG_FORWARD_SECRET:='"$default_secret"'}'/$secret}
  case "$values" in
    *'${'*) fail "a substitution token is left in the values, one this test does not fill in: $(grep -o '\${[^}]*}' <<< "$values" | head -1)" ;;
  esac
  printf '%s\n' "$values" > "$work/values.yaml"
  case "$what" in
    config)
      helm template fluent-bit "$chart" --namespace observability -f "$work/values.yaml" --show-only templates/configmap.yaml \
        | yq '.data."fluent-bit.conf"'
      ;;
    daemonset)
      helm template fluent-bit "$chart" --namespace observability -f "$work/values.yaml" --show-only templates/daemonset.yaml
      ;;
  esac
}

if [ "${1:-}" = "--print-default" ]; then
  render "$default_forwards" "$default_secret" config
  exit 0
fi

# output_blocks <file>: how many [OUTPUT] stanzas the config has.
output_blocks() {
  grep -c '^\[OUTPUT\]$' "$1" || true
}

# block <file> <n>: the n-th [OUTPUT] stanza, up to the blank line or the end.
block() {
  awk -v n="$2" '/^\[OUTPUT\]$/ { seen++ } seen == n { if ($0 == "") exit; print }' "$1"
}

one='[{"namespaces":["team-a"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"team-a-logs"}]'
two='[{"namespaces":["team-a","team-b"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"team-a-logs"},{"namespaces":["team-c"],"host":"search.example.org","region":"eu-west-1","indexPrefix":"team-c-logs"}]'

# --- (a) no forward: the config is the golden, byte for byte -------------------------
render "$default_forwards" "$default_secret" config > "$work/default.conf"
if ! diff -u "$golden" "$work/default.conf" > "$work/default.diff"; then
  cat "$work/default.diff" >&2
  fail "with no forward set the config is not the golden $golden"
fi
echo "ok   no forward: the config is the golden"

# --- (b) one forward: one output more, and only the disk-buffer lines besides --------
render "$one" "$default_secret" config > "$work/one.conf"
[ "$(output_blocks "$work/one.conf")" -eq 2 ] || fail "one forward: expected 2 [OUTPUT] stanzas, got $(output_blocks "$work/one.conf")"
[ "$(grep -c '^ *Name  *opensearch$' "$work/one.conf")" -eq 2 ] || fail "one forward: expected 2 opensearch outputs"
diff "$golden" "$work/one.conf" > "$work/one.diff" || true
if grep -q '^<' "$work/one.diff"; then
  cat "$work/one.diff" >&2
  fail "one forward: the render removes or changes a line of the golden"
fi
# Every added line is a disk-buffer line, a blank, or inside the new output.
block "$work/one.conf" 2 > "$work/one.block"
grep '^>' "$work/one.diff" | sed 's/^> //' | while IFS= read -r line; do
  [ -z "$line" ] && continue
  case "$line" in *storage.*) continue ;; esac
  grep -qxF -- "$line" "$work/one.block" || fail "one forward: an added line is neither a storage line nor in the new output: $line"
done
for line in 'storage.path' 'storage.sync' 'storage.max_chunks_up' 'storage.type' 'storage.total_limit_size'; do
  grep -q "^ *$line  *" "$work/one.conf" || fail "one forward: no $line line"
done
grep -q '^ *storage.type  *filesystem$' "$work/one.conf" || fail "one forward: the tail input does not use filesystem storage"
echo "ok   one forward: one more opensearch output, nothing else but the disk buffer"

# --- (4) the local output is untouched ---------------------------------------------
block "$golden" 1 > "$work/local-golden"
block "$work/one.conf" 1 > "$work/local-one"
[ -s "$work/local-golden" ] || fail "no local output in the golden"
diff "$work/local-golden" "$work/local-one" > /dev/null || fail "one forward: the local output changed"
grep -q '^ *Match  *kube\.\*$' "$work/local-one" || fail "the local output no longer matches kube.*"
echo "ok   one forward: the local output is unchanged"

# --- (c) the forward's Match_Regex names its namespaces and nothing else ---------------
regex=$(sed -n 's/^ *Match_Regex  *//p' "$work/one.block")
[ -n "$regex" ] || fail "the forward has no Match_Regex"
id=$(printf 'ab%.0s' $(seq 32))
tag() { printf 'kube.var.log.containers.%s_%s_%s-%s.log' "$1" "$2" "$3" "$id"; }
matches() { printf '%s\n' "$1" | grep -Eq -- "$regex"; }

matches "$(tag web-1 team-a app)" || fail "regex: refuses a pod in team-a"
matches "$(tag web-1 team-a sidecar)" || fail "regex: refuses a second container in team-a"
matches "$(tag db-0 team-a db)" || fail "regex: refuses another pod in team-a"
for refused in "$(tag web-1 team-ab app)" "$(tag web-1 team-a2 app)" "$(tag web-1 xteam-a app)" \
               "$(tag web-1 other app)" "$(tag team-a other app)" "$(tag web-1 other team-a)" \
               "$(tag web-1 kube-system app)"; do
  if matches "$refused"; then fail "regex: matches a line outside team-a: $refused"; fi
done
# A tag cut short, or with an id that is not 64 hex digits, is not a container log.
if matches "kube.var.log.containers.web-1_team-a_app-${id:0:63}.log"; then fail "regex: matches a short container id"; fi
echo "ok   one forward: Match_Regex matches team-a's pods and containers, and nothing else"

# The output's own settings.
for setting in 'Host  *logs\.example\.com' 'Port  *443' 'tls  *On' 'AWS_Auth  *On' 'AWS_Region  *us-east-1' \
               'Index  *team-a-logs' 'Logstash_Prefix  *team-a-logs' 'Logstash_Format  *On' 'Suppress_Type_Name  *On' \
               'Replace_Dots  *On' 'Retry_Limit  *200' 'storage\.total_limit_size  *2G'; do
  grep -q "^ *$setting\$" "$work/one.block" || fail "the forward's output has no line matching: $setting"
done
echo "ok   one forward: the output carries its host, region, prefix, retry and disk cap"

# --- (d) two forwards: two outputs more --------------------------------------------
render "$two" "$default_secret" config > "$work/two.conf"
[ "$(output_blocks "$work/two.conf")" -eq 3 ] || fail "two forwards: expected 3 [OUTPUT] stanzas, got $(output_blocks "$work/two.conf")"
block "$work/two.conf" 2 | grep -q 'Match_Regex .*(team-a|team-b)' || fail "two forwards: the first forward does not name both its namespaces"
block "$work/two.conf" 3 | grep -q 'Match_Regex .*(team-c)' || fail "two forwards: the second forward does not name team-c"
block "$work/two.conf" 3 | grep -q 'Host  *search\.example\.org$' || fail "two forwards: the second forward has the wrong host"
second=$(block "$work/two.conf" 2 | sed -n 's/^ *Match_Regex  *//p')
printf '%s\n' "$(tag web-1 team-b app)" | grep -Eq -- "$second" || fail "two forwards: team-b is not matched by the first forward"
if printf '%s\n' "$(tag web-1 team-c app)" | grep -Eq -- "$second"; then fail "two forwards: team-c is matched by the first forward"; fi
echo "ok   two forwards: two outputs more, each with its own namespaces"

# --- the pod reads the forwards' Secret, and a missing one does not stop it -----------
render "$default_forwards" "$default_secret" daemonset > "$work/ds.yaml"
[ "$(yq '.spec.template.spec.containers[0].envFrom[0].secretRef | .name' "$work/ds.yaml")" = "$default_secret" ] || fail "the pod does not read the default Secret"
[ "$(yq '.spec.template.spec.containers[0].envFrom[0].secretRef | .optional' "$work/ds.yaml")" = "true" ] || fail "the Secret is not optional: a missing one would stop the local copy too"
render "$default_forwards" "custom-forward-secret" daemonset > "$work/ds.yaml"
[ "$(yq '.spec.template.spec.containers[0].envFrom[0].secretRef | .name' "$work/ds.yaml")" = "custom-forward-secret" ] || fail "LOG_FORWARD_SECRET does not name the Secret"
echo "ok   the pod reads the forwards' Secret, optionally, under the name LOG_FORWARD_SECRET gives"

echo "All fluent-bit forward checks passed."
