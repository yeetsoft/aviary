# Monitoring and Alerting Architecture

## Summary

Two things in the cluster notice trouble, and both tell one webhook:

- **Alertmanager** evaluates Prometheus rules. It answers "is the cluster
  healthy, and are the backups recent".
- **Uptime Kuma** probes endpoints. It answers "is it up", and it hears when
  Alertmanager itself goes quiet.

The platform commits the shape. The webhook, its credential and the
installation's own monitors are the installation's to supply.

Everything below runs in the `observability` namespace and is declared by
[`deploy/cluster/observability.yaml`](../deploy/cluster/observability.yaml).
Logs go through Fluent Bit into OpenSearch, read in OpenSearch Dashboards.
Metrics and dashboards are Prometheus and Grafana.

## The two alert paths

```text
PrometheusRules ──> Alertmanager ──POST──────────────────────┐
                         │                                    ├──> ALERT_WEBHOOK_URL
                         └─ Watchdog ──> Kuma push monitor    │
monitors ──> Uptime Kuma ──"Alert webhook" notification──POST─┘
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

## The webhook

| Setting | Declared in | Required | What it is |
|---|---|---|---|
| `ALERT_WEBHOOK_URL` | [`cluster-config.json`](../scripts/k3s/cluster-config.json) | yes | The URL both paths POST to. |
| `alerts/webhook-token` | [`parameters.json`](../scripts/secrets/parameters.json), from the `ALERT_WEBHOOK_TOKEN` repository secret | no | A bearer token Uptime Kuma sends. |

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

| Key | What it is for |
|---|---|
| `PLATFORM_IMAGE_REGISTRY` | Where the platform's own images are pulled from, including `kuma-provision`'s and the backup's. |
| `SHARE_HOST`, `SHARE_NAME` | The SMB share holding the local half of the backup repository pair, mounted with the `smb/username` and `smb/password` parameters ([`disaster-recovery.md`](disaster-recovery.md)). The backup alerts above watch what is written there. |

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
