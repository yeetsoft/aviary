# Monitoring and Alerting Architecture

## Summary

Two things in the cluster notice trouble, and both tell one webhook. A third
reaches out to an address outside the installation while the installation is
serving, so that a monitor out there can tell when the calls stop:

- **Alertmanager** evaluates Prometheus rules. It answers "is the cluster
  healthy, and are the backups recent".
- **Uptime Kuma** probes endpoints. It answers "is it up", and it hears when
  Alertmanager itself goes quiet.
- **The heartbeat** calls one optional address every five minutes. It answers
  "is the installation still serving", from outside it.

The platform commits the shape. The webhook, its credential and the
installation's own monitors are the installation's to supply.

Everything below runs in the `observability` namespace and is declared by
[`deploy/cluster/observability.yaml`](../deploy/cluster/observability.yaml).
Logs go through Fluent Bit into OpenSearch, read in OpenSearch Dashboards.
Metrics and dashboards are Prometheus and Grafana.

## The three alert paths

```text
PrometheusRules ──> Alertmanager ──POST──────────────────────┐
                         │                                    ├──> ALERT_WEBHOOK_URL
                         └─ Watchdog ──> Kuma push monitor    │
monitors ──> Uptime Kuma ──"Alert webhook" notification──POST─┘

heartbeat CronJob ──GET, every five minutes, while serving──> ALERT_HEARTBEAT_URL
```

**Alertmanager.** The rules live in
[`config/alerts/`](../deploy/cluster/observability/config/alerts/). The
default route sends every alert to the receiver `alert-webhook`, declared in
[`kube-prometheus-stack.yaml`](../deploy/cluster/observability/controllers/kube-prometheus-stack.yaml),
with resolutions included. Two alerts go elsewhere: `Watchdog` to Kuma, and
`InfoInhibitor` to a receiver that drops it. Silence by `alertname`, never by
receiver: a silence on `alert-webhook` quiets everything.

**Uptime Kuma.** The hourly `kuma-provision` CronJob
([`kuma-provision.yaml`](../deploy/cluster/observability/config/provisioning/kuma-provision.yaml),
running [`provision.py`](../containers/kuma-provision/provision.py)) creates a
webhook notification named `Alert webhook`, keeps it in step with the
configuration, and attaches it to every monitor. A new monitor is therefore
covered within the hour.

**The dead-man's switch.** `Watchdog` always fires. Alertmanager pushes it to a
Kuma push monitor every few minutes. If Prometheus or Alertmanager dies, the
pushes stop and Kuma sends its own notification, over the path that does not
depend on either.

## The heartbeat

The third path is not an alert. It is a call, and its absence is the signal. It
is a CronJob,
[`heartbeat.yaml`](../deploy/cluster/observability/config/provisioning/heartbeat.yaml),
running [`heartbeat.sh`](../deploy/cluster/observability/config/provisioning/heartbeat.sh)
every five minutes. It needs one value, `ALERT_HEARTBEAT_URL`, an optional
repository secret seeded as `alerts/heartbeat-url`. It lands as the Secret
`alert-heartbeat`, key `url`, in the same `observability-alert-token` layer as
the webhook token. An installation that sets none sees one `ExternalSecret` in
`SecretSyncError`, every layer Ready, and a warning from the platform verify.

With no address set, nothing is asked and nothing is sent: every run logs one
line and succeeds. With one set, the address gets one GET, with no body and no
added header, when the installation is serving:

| Ingress | Hatch | Call |
|---|---|---|
| gives no HTTP answer | any | no |
| answers | installed, `/health/ready` gives 200 through the ingress, certificate valid | yes |
| answers | installed, anything else, a bad certificate included | no |
| answers | not installed | yes |

Hatch counts as not installed only when the cluster's DNS says the name of its
Service does not exist (`NXDOMAIN`). A DNS timeout or any other error holds the
call back: not knowing is not evidence that Hatch is gone. Each question is
asked up to three times within a run, so one slow answer costs no call. The
call itself is not retried, so the address sees one GET per run.

**A run that holds its call back succeeds.** It logs one line saying why and
ends as a success. Holding back is the heartbeat doing its job: the monitor
outside notices the missing call, and a failed Job here would add a second
message about the same thing.

**A refused call fails the run.** After 30 minutes with no successful run,
`HeartbeatCallFailing`
([`heartbeat.yaml`](../deploy/cluster/observability/config/alerts/heartbeat.yaml))
sends one alert on the ordinary Alertmanager path. The failed runs add no
message of their own: the CronJob keeps a finished Job for ten minutes, so the
chart's `KubeJobFailed`, which waits 15, never sees one. `HeartbeatMetricAbsent`
fires if the CronJob is deleted or renamed. A run stuck on a lost node does not
hold up the next one, and after a long outage the calls start again with
nobody's help.

**The address is the secret.** It often carries a token in its path. It is in no
log, manifest or ConfigMap, including when the call fails and `curl` has an
error to print: the script drops `curl`'s error output and never prints the
address. The verify row on `Verify: Observability` says whether an address is
set and whether the last run succeeded, and does not fail where none is set.

## The webhook

Two values configure it, both described in [the values document](values.md):
`ALERT_WEBHOOK_URL`, a repository variable, is the URL both paths POST to.
`ALERT_WEBHOOK_TOKEN`, an optional repository secret seeded as
`alerts/webhook-token`, is a bearer token Uptime Kuma sends.

**The URL is not secret to this system.** It is printed in provisioning run
logs and stored in the clear in a ConfigMap. Put a credential in the token. Some
receivers make an unguessable URL the credential; know that it is visible to
whoever can read those logs.

**The token reaches one of the two paths.** With it seeded, every Uptime Kuma
request carries `Authorization: Bearer <token>`. Without it, none does.
Alertmanager never sends it. A receiver that demands the header would refuse
every cluster alert, so the receiver has to accept a request without one.

The token lands as the Secret `alert-webhook`, key `token`. Its
`ExternalSecret` has a Flux layer to itself, `observability-alert-token`, which
does not wait. An installation that never seeds the token sees that one
`ExternalSecret` report `SecretSyncError`, every layer Ready, and a warning from
the platform verify. A token added or changed later reaches Kuma on the first
hourly run after External Secrets has synced it, which it also does hourly.
Removing the parameter from the store does not remove the Secret,
which keeps its last value
([`secrets-architecture.md`](secrets-architecture.md)). To stop sending a token,
delete the parameter and then the Secret.

### What the receiver gets

Two JSON shapes arrive at the same URL, so a receiver has to tell them apart.

Alertmanager sends its standard webhook payload (`webhook_config` in its
documentation), one request per group of alerts:

```json
{
  "status": "firing",
  "receiver": "alert-webhook",
  "commonLabels": { "alertname": "ResticBackupTooOld", "severity": "critical" },
  "alerts": [
    {
      "status": "firing",
      "labels": { "alertname": "ResticBackupTooOld", "severity": "critical" },
      "annotations": { "summary": "..." },
      "startsAt": "..."
    }
  ]
}
```

`status` is `firing` or `resolved`, and `commonLabels.severity` separates the
critical rules from the warnings. A resolution arrives on the group's next
flush, up to five minutes after the alert clears.

Uptime Kuma sends one request per monitor event:

```json
{
  "heartbeat": { "status": 0, "msg": "..." },
  "monitor": { "name": "Database" },
  "msg": "..."
}
```

Each object carries more fields than shown. `heartbeat.status` is `0` for down
and `1` for up. `msg` is a ready-made sentence. A test notification sent from
Kuma's UI has `msg` alone, with `heartbeat` and `monitor` null.

## Monitors

AutoKuma
([`autokuma.yaml`](../deploy/cluster/observability/controllers/autokuma.yaml))
creates Kuma monitors from files. It reads two ConfigMaps projected into one
directory:

| ConfigMap | Owner | Present |
|---|---|---|
| `kuma-static-monitors` | the platform ([`static-monitors-configmap.yaml`](../deploy/cluster/observability/controllers/static-monitors-configmap.yaml)): Database, Hatch, Watchdog | always |
| `kuma-installation-monitors` | the installation | optional |

To monitor something of your own, apply a ConfigMap of that name in
`observability`, from wherever your installation keeps its manifests. Each key
is one monitor, `<name>.toml`, and the file name is the monitor's stable id:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: kuma-installation-monitors
  namespace: observability
data:
  wiki.toml: |
    type = "http"
    name = "Wiki"
    url = "http://wiki.wiki.svc:8080/health"
    interval = 60
    retry_interval = 60
    max_retries = 1
```

Do not reuse the platform's keys (`db.toml`, `hatch.toml`, `watchdog.toml`).
Only one file of a name can be mounted, and the platform's wins. A monitor
created by hand in Kuma's UI also receives the notification, but only the two
ConfigMaps survive a rebuild.

## Other values this stack takes

`PLATFORM_IMAGE_REGISTRY` is where the platform's own images are pulled from,
including `kuma-provision`'s and the backup's. `SHARE_HOST` and `SHARE_NAME`
name the SMB share holding the local half of the backup repository pair,
mounted with the `smb/username` and `smb/password` parameters
([`disaster-recovery.md`](disaster-recovery.md)). The backup alerts above watch
what is written there. All three are in [the values document](values.md).

## Forwarding logs to another OpenSearch

Fluent Bit can send the logs of chosen namespaces to a remote OpenSearch as
well, signed with an AWS key. The cluster keeps its own copy in its own
OpenSearch either way: a forward adds an output and takes nothing away from
the first one. With nothing set, the Fluent Bit config is exactly what it was
before this existed.

Two repository variables turn it on, then **Provision 4**. No commit.

- `LOG_FORWARDS` is one line of compact JSON: an array with one object per
  remote. Each object has these four keys, in this order, and no others.
  `namespaces` is the list of namespaces to send. `host` is the remote's host
  name alone, with no `https://` and no port. `region` is the AWS region that
  signs the requests. `indexPrefix` is the start of the index names, in lower
  case. Leave it unset, or `[]`, to send nothing.
- `LOG_FORWARD_SECRET` is the name of the Secret that holds the key. Optional;
  it is `fluent-bit-log-forward` when unset.

```json
[{"namespaces":["team-a","team-b"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"team-a-logs"}]
```

Provision 4 refuses a value of any other shape, naming the variable, before it
applies anything. Both are in [the values document](values.md).

Every pod and every container in a listed namespace is sent, and no other
namespace is. The match is on the log's tag, which carries the namespace
between two underscores, so `team-a` does not catch `team-ab`, `team-a2`, or a
pod or container that happens to be named `team-a`. A second object sends a
second set of namespaces to a second remote.

**The Secret.** It lives in the `observability` namespace and holds two keys,
`AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`, of an AWS user that the
remote domain's access policy lets write. It is made by hand and is not in the
repository, which makes it the one secret here that does not come from the
secret store, so a rebuilt cluster does not have it back until it is made
again:

```sh
kubectl -n observability create secret generic fluent-bit-log-forward \
  --from-literal=AWS_ACCESS_KEY_ID=<access key id> \
  --from-literal=AWS_SECRET_ACCESS_KEY=<secret access key>
```

All the forwards share this one Secret. The AWS credential chain reads those
two environment variables before anything else, and a profile named on one
output is ignored while they are set, so a second Secret could not be live
beside the first. Fluent Bit starts without the Secret, because losing the
local copy over a missing credential would be worse: the forwards fail to sign
and say so in the pod's log, and the local output carries on. A pod reads its
Secret when it starts, so **after creating or changing the Secret, restart the
pods**:

```sh
kubectl -n observability rollout restart daemonset/fluent-bit
```

**What happens when the remote is down.** The tail input keeps its chunks on
the node's disk, under `/var/lib/fluent-bit/chunks`, and each forward's output
holds at most 2 GiB of them per node. A remote that comes back inside that
room gets everything it missed. Past it, Fluent Bit drops the oldest chunks of
that forward, and the local copy is not touched. A forward retries a chunk 200
times, with a backoff that is jittered and caps at 2000 seconds, which comes to
roughly two days, and then drops it: a chunk the remote rejects every time must not be
kept forever. That figure is an estimate, not a measurement.

**Memory.** `storage.max_chunks_up` is 32 when there is a forward, which holds
the chunks in memory near the 50 MB the local output already allows. The rest
wait on disk. The pod's memory limit stays 256Mi. Whether that is
enough with a forward live has not been measured; watch the pod's memory for a
day after turning one on, and raise the limit in
[`fluent-bit.yaml`](../deploy/cluster/observability/controllers/fluent-bit.yaml)
if it climbs.

The first release that carries this adds an `envFrom` to the pod spec, so the
DaemonSet rolls once when it is applied, whether or not a forward is set.

## Authentication and LAN trust

The stack's web UIs are reachable only on the local network, and their
authentication rests on that:

| UI | Host | Login |
|---|---|---|
| OpenSearch Dashboards | `logs.<domain>` | none |
| Uptime Kuma | `status.<domain>` | its own, with a known default |
| Grafana | `metrics.<domain>` | its own, with a known default |

The certificates are real, but the names resolve only through the network's own
DNS. The defaults are committed on purpose
([`admin-secrets.yaml`](../deploy/cluster/observability/controllers/admin-secrets.yaml)
says why, and why Kuma's password is changed in two places).

**Publishing any of these beyond the LAN changes the bargain.** A public DNS
record, an untrusted VLAN bridged onto the network, or VPN access for someone
not fully trusted all mean adding authentication first.

LAN trust is about people. Inside the cluster, any pod can reach any Service,
and OpenSearch runs with its security plugin disabled over every pod's logs. A
NetworkPolicy in
[`opensearch.yaml`](../deploy/cluster/observability/controllers/opensearch.yaml)
limits who can reach it.
