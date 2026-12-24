#!/bin/sh
# One call to an address outside the installation, while the installation is
# serving - so a monitor out there can tell when the calls stop. Run as a
# CronJob every five minutes by ./heartbeat.yaml.
#
# What it asks, in order, and what each answer does:
#
#   no address set          log one line, exit 0
#   ingress gives no answer hold the call back
#   Hatch installed         call only if /health/ready gives 200 through the
#                           ingress with a valid certificate
#   Hatch not installed     call
#   DNS unsure              hold the call back
#
# "Not installed" means one thing: the cluster's DNS says the name of Hatch's
# Service does not exist (NXDOMAIN). A timeout or any other error is not
# evidence of absence, so it holds the call back rather than sending one.
#
# A held-back run logs one line saying why and exits 0. That is deliberate: a
# held-back call is the monitor outside doing its job, not a fault in this Job,
# so it must not fail the Job and add an alert of its own. Only a refused call
# exits 1; ../alerts/heartbeat.yaml turns 30 minutes without a success into
# one alert.
#
# Each question is asked up to three times, RETRY_SLEEP seconds apart, because
# one slow answer must not cost a call. The call itself is not retried, so the
# address sees one GET.
#
# The address is the secret. It is never printed: not on success, not on
# failure, and not through curl's own error text (stderr is dropped, and no
# --write-out names the URL). Never add `set -x` to this file.
#
# Environment:
#   HEARTBEAT_URL   the address; unset or empty means none
#   HATCH_HOST      Hatch's host name, as the ingress knows it
#   INGRESS_VIP     the ingress's address, which HATCH_HOST is pinned to
#   INGRESS_PORT    the ingress's port (443)
#   RETRY_SLEEP     seconds between tries (3)
#   RESOLV_CONF     where the cluster domain is read from (/etc/resolv.conf)
# No dollar-brace forms below: Flux expands them inside this ConfigMap, so
# defaults are written with test instead.
[ -n "$INGRESS_PORT" ] || INGRESS_PORT=443
[ -n "$RETRY_SLEEP" ] || RETRY_SLEEP=3
[ -n "$RESOLV_CONF" ] || RESOLV_CONF=/etc/resolv.conf
TRIES=3

log() {
  printf 'heartbeat: %s\n' "$*"
}

hold_back() {
  log "call held back: $*"
  exit 0
}

if [ -z "$HEARTBEAT_URL" ]; then
  log "no address set, nothing to do"
  exit 0
fi

# ingress_code [-k]: the HTTP code of /health/ready through the ingress, 000
# when nothing answered. -k is the only argument, and means "do not check the
# certificate".
ingress_code() {
  curl -s $1 --max-time 10 -o /dev/null -w '%{http_code}' \
    --resolve "$HATCH_HOST:$INGRESS_PORT:$INGRESS_VIP" \
    "https://$HATCH_HOST:$INGRESS_PORT/health/ready" 2>/dev/null
}

# 1. Does the ingress answer at all? Any HTTP code but 000 is an answer, a bad
# certificate included, which is why -k.
answered=0
try=1
while [ "$try" -le "$TRIES" ]; do
  code=$(ingress_code -k)
  if [ -n "$code" ] && [ "$code" != "000" ]; then
    answered=1
    break
  fi
  [ "$try" -lt "$TRIES" ] && sleep "$RETRY_SLEEP"
  try=$((try + 1))
done
[ "$answered" -eq 1 ] || hold_back "the ingress gives no HTTP answer"

# 2. Does the cluster's DNS know Hatch's Service? The cluster domain is read
# from the search line of the pod's own resolv.conf, since it is not ours to
# assume. The full name, with its trailing dot, so no search domain applies.
domain=$(sed -n 's/^search[[:space:]]//p' "$RESOLV_CONF" 2>/dev/null | tr -s ' 	' '

' | sed -n 's/^svc.//p' | head -n 1)
[ -n "$domain" ] || hold_back "no cluster domain on the search line of $RESOLV_CONF"

installed=unknown
try=1
while [ "$try" -le "$TRIES" ]; do
  out=$(timeout 10 nslookup "hatch-api.hatch.svc.$domain." 2>&1)
  status=$?
  case "$out" in
    *NXDOMAIN*)
      installed=no
      break
      ;;
  esac
  if [ "$status" -eq 0 ]; then
    installed=yes
    break
  fi
  [ "$try" -lt "$TRIES" ] && sleep "$RETRY_SLEEP"
  try=$((try + 1))
done
[ "$installed" != "unknown" ] || hold_back "the cluster's DNS gave no clear answer about Hatch"

# 3. Hatch is installed: it must be serving, through the ingress, with a valid
# certificate. That is what a person reaching it would see.
if [ "$installed" = "yes" ]; then
  ready=0
  try=1
  while [ "$try" -le "$TRIES" ]; do
    code=$(ingress_code "")
    if [ "$code" = "200" ]; then
      ready=1
      break
    fi
    [ "$try" -lt "$TRIES" ] && sleep "$RETRY_SLEEP"
    try=$((try + 1))
  done
  [ "$ready" -eq 1 ] || hold_back "Hatch is installed and /health/ready did not give 200 through the ingress (last HTTP $code)"
fi

# 4. The call. One GET, no body, no added header, not retried. stderr is
# dropped because curl's error text can carry the address.
code=$(curl -s --max-time 20 -o /dev/null -w '%{http_code}' "$HEARTBEAT_URL" 2>/dev/null)
case "$code" in
  2??)
    log "call made"
    exit 0
    ;;
  *)
    log "call refused (HTTP $code)"
    exit 1
    ;;
esac
