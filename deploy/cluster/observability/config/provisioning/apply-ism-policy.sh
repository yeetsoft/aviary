#!/bin/sh
# One-shot: applies the aerie-log-retention ISM policy so log indices
# autodelete instead of growing unbounded, and converges the replica count on
# the plugin's own indices (its config index and its managed-index history
# indices). Copied from the old compose stack's
# containers/opensearch-provision/apply-ism-policy.sh, deleted with the rest
# of that path in 7b.9 and reachable in git history -
# see ./kustomization.yaml for why this is a real file rather than a string
# embedded in ./opensearch-provision.yaml.
#
# min_index_age is still 30d, unedited from the compose original, and that is
# a placeholder rather than a decision: the cluster plan's 6b.10 asks for a
# week of `_cat/indices` growth against fluent-bit's cluster-wide tail
# (Longhorn, CNPG, k3s and Flux logs now sharing this index, not just one
# compose project) before this number is set deliberately. Revisit once that
# measurement exists and write the measured number here, replacing this
# comment with the number and the date it was taken.
#
# Safe to run on every deploy: checks whether the policy already exists
# before creating it, and the settings updates at the end assign values the
# indices usually already hold, so re-runs are no-ops either way.
set -eu

# No `$${OPENSEARCH_URL:-http://opensearch:9200}` fallback here, and this is
# the one edit that separates this copy from the compose original. That
# fallback is not shell syntax by the time this script runs: ../../../..
# /observability.yaml gives this Kustomization a postBuild.substituteFrom, and
# Flux runs envsubst over everything it renders - including the body of a
# configMapGenerator file. `$${VAR:-default}` is envsubst's *own* default-value
# syntax, so with no OPENSEARCH_URL key in aerie-cluster-config it collapsed
# the whole expression to the literal `http://opensearch:9200` before this
# ever reached the cluster. That is compose's Service name; here the Service
# is opensearch-cluster-master, so every request went to a host that does not
# resolve, the retry loop reported `HTTP 000` on every line as though
# OpenSearch were down, and ../opensearch-provision.yaml's carefully-set
# OPENSEARCH_URL env var was never consulted at all - the shell default had
# already won at build time.
#
# Bare `$OPENSEARCH_URL` below is untouched by the same pass (Flux leaves
# names it has no value for alone; only the `:-`, `:=`, `:?` and `:+` forms
# are rewritten), so reading the env var directly is both correct and the
# safest thing to write in a file that gets envsubst'd. `set -u` above turns a
# missing env var into an immediate, obvious failure instead of a silent
# wrong-host default - which is what should have happened here.
POLICY_ID="aerie-log-retention"
# The index the ISM plugin creates for itself, lazily, the first time a
# policy is written to it - so it exists as a direct consequence of the PUT
# below and of nothing else, which is why converging it belongs in this
# script rather than in ./apply-index-template.sh next door.
CONFIG_INDEX=".opendistro-ism-config"
# The plugin's audit trail of what it did to each managed index. Unlike
# $CONFIG_INDEX it is a rolling series, one index per day behind a write
# alias, and the plugin creates every one itself. It is hidden, which is the
# whole reason it needs its own call below: see the comment there.
HISTORY_INDEX_PATTERN=".opendistro-ism-managed-index-history-*"
# 30 attempts at 5s is 150s, unchanged from the compose original and ample.
# A brand-new pod does get one refused connection before
# ../../controllers/opensearch.yaml's opensearch-restrict-ingress NetworkPolicy
# starts admitting it by label - measured at under 20s on this cluster, so the
# first attempt or two can fail on a cold pod and the loop absorbs it.
MAX_ATTEMPTS=30
RETRY_DELAY_SECONDS=5

POLICY_BODY=$(cat <<'JSON'
{
  "policy": {
    "description": "Delete Aviary log indices after 30 days",
    "default_state": "hot",
    "states": [
      { "name": "hot", "transitions": [{ "state_name": "delete", "conditions": { "min_index_age": "30d" } }] },
      { "name": "delete", "actions": [{ "delete": {} }] }
    ],
    "ism_template": { "index_patterns": ["aerie-logs-*"], "priority": 100 }
  }
}
JSON
)

attempt=1
policy_ready=0
while [ "$attempt" -le "$MAX_ATTEMPTS" ]; do
  status=$(curl -s -o /dev/null -w '%{http_code}' "$OPENSEARCH_URL/_plugins/_ism/policies/$POLICY_ID" || echo 000)

  if [ "$status" = "200" ]; then
    echo "ISM policy '$POLICY_ID' already present, nothing to do"
    policy_ready=1
    break
  fi

  if [ "$status" = "404" ]; then
    create_status=$(curl -s -o /tmp/ism-response.json -w '%{http_code}' -X PUT \
      "$OPENSEARCH_URL/_plugins/_ism/policies/$POLICY_ID" \
      -H 'Content-Type: application/json' -d "$POLICY_BODY")
    if [ "$create_status" = "200" ] || [ "$create_status" = "201" ]; then
      echo "created ISM policy '$POLICY_ID'"
      policy_ready=1
      break
    fi
    echo "[$attempt/$MAX_ATTEMPTS] failed to create policy (HTTP $create_status): $(cat /tmp/ism-response.json)"
  else
    echo "[$attempt/$MAX_ATTEMPTS] OpenSearch not ready yet (HTTP $status)"
  fi

  attempt=$((attempt + 1))
  sleep "$RETRY_DELAY_SECONDS"
done

if [ "$policy_ready" -ne 1 ]; then
  echo "giving up after $MAX_ATTEMPTS attempts"
  exit 1
fi

# The `break`s above replaced two `exit 0`s so that this runs on every path,
# including the overwhelmingly common one where the policy already exists.
#
# ISM creates $CONFIG_INDEX with a hardcoded `number_of_replicas: 1` and no
# `auto_expand_replicas` to walk it back - confirmed by reading the created
# index's own settings, not assumed. ../../controllers/opensearch.yaml runs
# `singleNode: true`, so that replica can never be allocated and the index
# sits yellow forever, taking the whole cluster's health with it. 6b.15 found
# it doing exactly that, alongside the aerie-logs-* half that
# ./apply-index-template.sh answers: two unassigned shards, two different
# causes, one shared symptom.
#
# This is a plugin's own index rather than one this tree designed, and
# reaching into it deserves the justification: the plugin has no setting to
# ask for a different replica count, the index only exists because of the PUT
# above, and the alternative is a cluster that can never report green - a
# permanently-yellow signal nobody can act on, which costs more than owning
# one setting on one index does.
#
# ignore_unavailable so the very first run on a fresh installation - where
# the PUT above has only just created the policy and the plugin may not have
# materialised its index yet - is a 200 rather than a 404 that would fail the
# `&&` chain in ../opensearch-provision.yaml. Convergence then happens on the
# next hourly tick, which is the whole reason that CronJob is a CronJob.
# $1 url, $2 request body, $3 what to call it in the log. PUT this until it
# takes or the budget runs out, the same 150s window as above. Three calls
# below want exactly that, and a failure of any of them must fail the script
# so the Job retries, rather than reporting a convergence that did not happen.
put_with_retry() {
  url=$1
  body=$2
  label=$3
  attempt=1

  while [ "$attempt" -le "$MAX_ATTEMPTS" ]; do
    status=$(curl -s -o /tmp/ism-settings-response.json -w '%{http_code}' -X PUT \
      "$url" -H 'Content-Type: application/json' -d "$body" || echo 000)

    if [ "$status" = "200" ]; then
      echo "applied $label"
      return 0
    fi

    echo "[$attempt/$MAX_ATTEMPTS] failed to apply $label (HTTP $status): $(cat /tmp/ism-settings-response.json 2>/dev/null || true)"
    attempt=$((attempt + 1))
    sleep "$RETRY_DELAY_SECONDS"
  done

  echo "giving up on $label after $MAX_ATTEMPTS attempts"
  return 1
}

put_with_retry \
  "$OPENSEARCH_URL/$CONFIG_INDEX/_settings?ignore_unavailable=true&expand_wildcards=open,closed" \
  '{"index":{"number_of_replicas":0}}' \
  "number_of_replicas: 0 to $CONFIG_INDEX"

# The same fault, one level further out. The plugin also writes a history
# index of its own (daily, `...-history-<date>-<n>`), created hidden and with
# a replica count read from its own setting, which defaults to 1. A one-node
# cluster can never allocate that replica either, and because the index is
# hidden it escaped every check made so far: `_cat/indices` omits hidden
# indices unless asked for them, and the settings PUTs above and in
# ./apply-index-template.sh named only `open,closed`. `_cluster/health` counts
# hidden indices regardless, so the cluster read yellow with no index to name,
# which is what 6b.15's OpenSearch health check reported. That attribution is
# inferred from the symptom, not read off a live cluster; the check now lists
# unassigned shards by name, so if this is not the whole story, its next
# failure says which index is left.
#
# expand_wildcards names `hidden` for that reason, and allow_no_indices and
# ignore_unavailable so a fresh installation, where the plugin has not yet
# written its first history index, is a 200 and not a 404. The next hourly
# tick converges it, as for $CONFIG_INDEX.
put_with_retry \
  "$OPENSEARCH_URL/$HISTORY_INDEX_PATTERN/_settings?allow_no_indices=true&ignore_unavailable=true&expand_wildcards=open,closed,hidden" \
  '{"index":{"number_of_replicas":0}}' \
  "number_of_replicas: 0 to existing $HISTORY_INDEX_PATTERN indices"

# Existing indices are only half of it: the plugin rolls over to a fresh
# history index every day, and a PUT to existing ones converges nothing that
# has not been created yet. Left alone, each new one would sit yellow for up
# to an hour, until the next tick. This is the plugin's own setting
# (plugins.index_state_management.history.number_of_replicas, dynamic; the
# name was read from the plugin's source, not assumed) and it is what the
# plugin builds each new history index from, so a new one is born with no
# replica to allocate. Persistent, so it survives a full cluster restart.
put_with_retry \
  "$OPENSEARCH_URL/_cluster/settings" \
  '{"persistent":{"plugins.index_state_management.history.number_of_replicas":0}}' \
  "persistent setting plugins.index_state_management.history.number_of_replicas: 0"

exit 0
