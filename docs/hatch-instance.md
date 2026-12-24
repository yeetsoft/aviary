# The standalone Hatch instance

This page covers an instance of the Hatch **product**, built from the
upstream `hatch` repository's own images, running on your k3s cluster at
`${HATCH_HOST}`, with its own database, its own certificate and its own name.

This page is the architecture and the reasons for it, written for somebody who
was not there when it was decided.

## Summary

| | |
|---|---|
| Host | `${HATCH_HOST}` — not under `${DOMAIN}`, which is what makes three platform assumptions false for it |
| Namespace | `hatch` |
| Flux layers | `hatch-database`, `hatch-migrate`, `hatch` — three, in that order |
| Source | the upstream Hatch repository, followed at its `main` through image automation |
| Images | `ghcr.io/yeetsoft/hatch-api`, public, pulled with no credential |
| Database | `hatch-pg`, a CloudNativePG `Cluster` of three instances, holding `hatch` and `quartz` |
| Access | the wall is up: Google sign-in in a browser, a `hatch_ak_` key for a runner. Reached from your network, the hosts' tailnet, and the operator's tailnet's shared machine |
| Manifests | [`deploy/cluster/hatch/`](../deploy/cluster/hatch/), listed by [`hatch.yaml`](../deploy/cluster/hatch.yaml) |

## The three layers

[`deploy/cluster/hatch.yaml`](../deploy/cluster/hatch.yaml) is a **top-level
layer** of its own, deliberately not nested inside another. Two reasons:

- **Containment.** A Hatch that will not converge — a migration that fails, an
  image tag upstream has not published yet — must not be able to hold another
  layer `NotReady`.
- **The source is another repository.** This silo tracks upstream's `main` and
  follows upstream's image tags, so its failure modes are not in this
  repository's hands at all.

Inside that file, three `Kustomization`s chained by `dependsOn` + `wait: true`:
the data half, a one-shot migration, and the application half.

### 1. `hatch-database` — the data half

[`deploy/cluster/hatch/database/`](../deploy/cluster/hatch/database/). The
CloudNativePG [`Cluster`](../deploy/cluster/hatch/database/cluster.yaml)
(`hatch-pg`, three instances, synchronous replication at `dataDurability:
required`, required pod anti-affinity, `local-path` storage), its WAL
[`ObjectStore`](../deploy/cluster/hatch/database/objectstore.yaml), the two
`Database` objects
([`hatch`](../deploy/cluster/hatch/database/database.yaml) and
[`quartz`](../deploy/cluster/hatch/database/quartz-database.yaml)), the
[Quartz DDL Job](../deploy/cluster/hatch/database/quartz-ddl-job.yaml) that
fills the second of them, and the nightly
[`ScheduledBackup`](../deploy/cluster/hatch/database/scheduledbackup.yaml).

`wait: true` here is load-bearing rather than tidy: without it the layer is
Ready as soon as the `Cluster` object is *applied*, and the migration below
would spend its `backoffLimit` failing to reach a primary that does not exist
yet.

The upstream `hatch-db` image is **not** deployed anywhere. It is a stock
Postgres plus an init script, and a single-container Postgres cannot be highly
available; the same result on CNPG is a `Database` object per database and a
Job applying the DDL — see
[`database.yaml`](../deploy/cluster/hatch/database/database.yaml),
[`quartz-database.yaml`](../deploy/cluster/hatch/database/quartz-database.yaml)
and
[`quartz-ddl-job.yaml`](../deploy/cluster/hatch/database/quartz-ddl-job.yaml).

### 2. `hatch-migrate` — the schema, once

[`deploy/cluster/hatch/migrate/`](../deploy/cluster/hatch/migrate/). One
[`Job`](../deploy/cluster/hatch/migrate/job.yaml), and nothing else: the same
api image the replicas run, with `HATCH_MIGRATE=1`, which is the migration mode
upstream's `Program.cs` already carries.

**A layer rather than an init container, and the reason is replica count.**
A migration in an init container is correct for a single-replica Deployment
and wrong for this one: every replica runs the init container, so a
migration there is either serialised behind a one-at-a-time rollout or run
concurrently by three pods against one database. Hoisted into a layer of its
own, it runs exactly once, and `wait: true` on it is what the application
half's `dependsOn` actually means.

The layer carries `force: true` because a `Job`'s spec is immutable once
created: without it the Job could not be replaced when the image tag moves, and
the layer would sit `NotReady` with a stale migration while the tag it is meant
to precede rolled past it.

### 3. `hatch` — the application half

[`deploy/cluster/hatch/app/`](../deploy/cluster/hatch/app/). The
[`Deployment`](../deploy/cluster/hatch/app/deployment.yaml) (three replicas,
spread across nodes by a `ScheduleAnyway` topology constraint, non-root and
read-only-rootfs, startup and liveness on `/health/live` and readiness on
`/health/ready`),
its [`Service`](../deploy/cluster/hatch/app/service.yaml), a
[`PodDisruptionBudget`](../deploy/cluster/hatch/app/pdb.yaml), the
[`Ingress`](../deploy/cluster/hatch/app/ingress.yaml), the
[`Certificate`](../deploy/cluster/hatch/app/certificate.yaml) and the
[image automation](../deploy/cluster/hatch/app/image-automation.yaml).

**One `Ingress` and no middleware.** Every path goes straight to the pod.
Upstream serves the board at the origin's root and permanently redirects
`/apps/hatch/*` there, so the path-rewrite `Middleware` and the second
`Ingress` that once kept `/apps` and `/api` off the rewrite are gone; with both
in place every page answered a 301 to itself. There is also **no auth
middleware**: the wall is Hatch's own, enforced in process (see
[Who may reach it](#who-may-reach-it-and-with-what)), and a forward-auth would
be a second wall whose cookie Hatch cannot read and whose challenge a runner
carrying only a key cannot answer.

The `Ingress` names three entrypoints,
`traefik.ingress.kubernetes.io/router.entrypoints: web,websecure,hatch-tailnet`.
The third is how the operator's tailnet's shared machine reaches it, and it is
the only `Ingress` in the cluster that names one — that entrypoint terminates
TLS itself
([`traefik-helmchartconfig.yaml`](../deploy/cluster/infrastructure/config/traefik-helmchartconfig.yaml));
see [the host, and the three things that are different about
it](#the-host-and-the-three-things-that-are-different-about-it) for the
certificate.

### Following upstream

There is no build of this instance anywhere in this repository. An
`ImageRepository` + `ImagePolicy` pair in `flux-system`
([`image-automation.yaml`](../deploy/cluster/hatch/app/image-automation.yaml))
watches `ghcr.io/yeetsoft/hatch-api` for upstream's
`<14-digit timestamp>-<40-hex sha>` tags, and the one `ImageUpdateAutomation`
in the tree writes the newest beside a `hatch:` marker in the *site*
repository's `image-tags.yaml`, where `${HATCH_IMAGE_TAG}` reads it back. The
registry is written literally because it is the **product's** registry rather
than this operator's — the same way the CloudNativePG operand image's own
registry is, in
[`cluster.yaml`](../deploy/cluster/hatch/database/cluster.yaml).
`${IMAGE_REGISTRY}` is the platform's own and is the wrong key for it.

So this instance updates itself when upstream publishes, with no commit here.
Which means the only thing that says *which* build is live is the
`aerie_revision` field on its own log lines — see [Where it shows
up](#where-it-shows-up) below.

Adding the marker line to the site repository is an **operator step**: the
automation can move a value beside an existing marker, never add one. The
marker, in the site repository's `image-tags.yaml`:

```yaml
HATCH_IMAGE_TAG: "<tag>" # {"$imagepolicy": "flux-system:hatch:tag"}
```

## The host, and the three things that are different about it

Everything else the cluster serves is `<name>.${DOMAIN}`, and three things in the
platform assume that. `${HATCH_HOST}` is not, so each one gains a narrow second
case with the `${DOMAIN}` path untouched. This is the shape.

**A certificate of its own.** The one wildcard `Certificate` in `kube-system`
covers `*.${DOMAIN}` and is served by the Traefik default `TLSStore` to every
host in the cluster. RFC 6125 is unambiguous that it cannot cover a name in
another domain, so this host carries
[its own `Certificate`](../deploy/cluster/hatch/app/certificate.yaml) — one
`dnsName`, `${HATCH_HOST}`, writing the `hatch-tls` Secret that the
`Ingress` names in a `tls:` block. That block is the only one in the
repository, and its absence is the interim state rather than a fault: until the
Certificate issues, Traefik answers from the wildcard and a browser warns.

The Certificate lives in the `hatch` namespace rather than `kube-system`
because cert-manager writes the Secret into the Certificate's own namespace and
Traefik resolves an `Ingress`'s `tls.secretName` in the *Ingress's*. The
wildcard sits in `kube-system` for the opposite reason, which is a `TLSStore`
constraint and does not apply here.

**A second DNS-01 solver, with a credential of its own.** Both `ClusterIssuer`s
carry a second `dns01` solver, selected by
`selector.dnsZones: ["${HATCH_HOST}"]` and naming
`hostedZoneID: ${HATCH_ROUTE53_HOSTED_ZONE_ID}` — its own cluster-config key,
because the zone holding this host is not the zone holding `${DOMAIN}`. An
installation may keep that zone in a different **AWS account**, and an IAM
policy grants access to resources in its own account: there is nothing to
widen, so the solver names `hatch-route53-credentials`, synced from a parameter
pair of its own, while the first solver keeps `route53-credentials`. Then
neither account's key can touch the other's zone. An installation whose hatch
host sits in the same account as its domain seeds the same key into both pairs and is
correct — which is why this is a second credential rather than a cross-account
`role:` on the solver ([`ethos.md`](ethos.md)).

Still a second solver rather than a third issuer: an issuer is an ACME account
and both names are issued from the same one, so a second AWS account changes
the credential and not the ACME identity. The first solver keeps no selector
and stays the fallback everything else takes.

The selector names the **host**, not the domain above it. A zone match is a
suffix match rooted at the value, and an installation may own just the one name
in that domain.

**Two resolver entries, for the host alone.** On your network, your network's
resolver answers `${HATCH_HOST}` alone, beside the answer for `${DOMAIN}` and
everything under it, with the same ingress VIP. Over Tailscale, a second
split-DNS nameserver entry scoped to `${HATCH_HOST}`, pointing at that same
resolver ([`tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md)).
Both are scoped to the host and **not** to the domain above it: a resolver zone
that redirects a whole domain permits one answer at its apex, so a zone for the
parent would answer the VIP for that apex and hide every other name under it
from inside your network. An installation may not own those names, and they are
not its to shadow.

**One public record, which is the one exception.** The host has a public `A`
record whose value is a tailnet address, not your network's, and there is no
forwarded port. The address is the shared `hatch` machine's tailnet address,
which the public internet does not route. A hosts file would need editing on
every device, and a `ts.net` name would not match the Ingress host,
certificate or OAuth redirect URI.

## The two configuration keys, and the credential beside them

`HATCH_HOST` — the fully qualified host, no scheme and no port
([`cluster-config.json`](../scripts/k3s/cluster-config.json)). A host rather
than a subdomain of `DOMAIN`, because the instance *is* its subdomain: a second
instance is a second host, and an installation may put it in a zone — and in an
AWS account — that it uses for nothing else.

It is **required**, and that is deliberate. An unset optional key would fail
the layer's strict substitution permanently, somewhere downstream, instead of
failing Provision 4's preflight with a message naming the variable. An
installation that wants no standalone Hatch still sets it; the silo is in the
tree for everybody.

It reaches the cluster the way every other cluster-config value does: a
repository variable, then a dispatch of **Provision 4**
([`provision-4-cluster-config.yml`](../.github/workflows/provision-4-cluster-config.yml)),
which renders the `aerie-cluster-config` `ConfigMap` that Flux's `postBuild`
substitutes from. `HATCH_ROUTE53_HOSTED_ZONE_ID` — the hosted zone holding the
host, read from the console of the account that owns it — rides along beside it.

Neither is a secret, so neither is a parameter. The solver's **credential** is:
`HATCH_ROUTE53_AWS_ACCESS_KEY_ID` and `HATCH_ROUTE53_AWS_SECRET_ACCESS_KEY` go
on the repository's variables and secrets tabs, and **Provision 2** seeds them
to `/aerie/cert-manager/hatch-route53-*`
([`secrets-architecture.md`](secrets-architecture.md)). That seed happens
*before* the `ExternalSecret` reading them reaches the cluster, for the same
reason the variables are set before the substitution that reads them: an
`ExternalSecret` whose parameters are not there sits in `SecretSyncError` and
holds `infra-config` NotReady.

> **Set both variables and dispatch Provision 4 *before* the commits that read
> them reach the cluster.** `cluster-issuers.yaml` is in the `infra-config`
> layer, which kustomize-controller substitutes in **strict** mode: a missing
> key does not fail this host's certificate, it fails the whole layer — and
> that layer holds cert-manager's own configuration and Traefik's default
> `TLSStore`. Everything downstream of `infra-config` stops reconciling with
> it.

## Who may reach it, and with what

**The wall is up.** Hatch enforces it itself, in process, with its own Google
sign-in and its own API keys; no Traefik middleware is involved
([the `Ingress`](../deploy/cluster/hatch/app/ingress.yaml) says why). Both the
[Deployment](../deploy/cluster/hatch/app/deployment.yaml) and the
[migration Job](../deploy/cluster/hatch/migrate/job.yaml) write
`Auth__Enabled: "true"` explicitly, so the posture is something an operator reads
in the manifest and not a default that can move upstream under them. Lowering it
is both back to `"false"`, and nothing is lost.

Two kinds of caller, and they present different things:

- **A browser** is sent, when it has no cookie, to sign in at `/apps/auth/` with
  Google. The OAuth client is the Secret `hatch-google-oauth` in the `hatch`
  namespace, seeded from `hatch/google-client-id` and `hatch/google-client-secret`
  ([`secrets-architecture.md`](secrets-architecture.md)), and its authorized
  redirect URI is `https://${HATCH_HOST}/api/auth/google/callback`. Every
  caller is the person they signed in as, or the key they carry; there is no
  password kept here.
- **A runner** carries a **`hatch_ak_` API key**, sent as
  `Authorization: Bearer`. An API call with neither a cookie nor a key is a
  `401`. A runner's name on the board is its key's, so each runner needs a key of
  its own.
- **`X-Hatch-Runner` is ignored.** That header named a caller on a Hatch with its
  wall off and nothing else; with the wall up it is not read, so a runner that
  sends only the header is anonymous and is refused.

There are three ways to reach the page that asks for either:

1. **From your network**, where the name resolves through your network's
   resolver to `${INGRESS_VIP}`.
2. **From the hosts' tailnet**, through its subnet routers, where split DNS
   sends the name to the same resolver and so to the same address.
3. **From the operator's tailnet's shared machine**, which is how somebody
   outside your network reaches it: Tailscale shares one machine, `hatch`, into
   their own tailnet, and the one public DNS record points the name at it. They
   are neither on the hosts' tailnet nor on your network, and see nothing of
   either. See
   [`tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md#sharing-hatch-one-machine-many-tailnets).

Reaching the page is not an account. The tailnet decides who can open it; the
wall decides who can do anything once it is open. A person who has been shared
`hatch` and has not signed in sees a sign-in page and nothing else. And the host is **not** published to the public internet: there is
no forwarded port, and the one public record holds a tailnet address that routes
nowhere for anybody not on the share
(see [the host, and the three things that are different about it](#the-host-and-the-three-things-that-are-different-about-it)).

**No `Auth__LocalPerson__Name`, deliberately.** Hatch's shipped compose stack
sets it because that stack has one person in it. Here it would name every
browser the same, and with the wall up it is moot anyway. It stays unset so that lowering the
wall lands back where it was.

**No runner runs in the cluster.** The `hatch-runner` image is not deployed.
A runner works a checkout on the operator's own machine, which is where the
checkout is.

## Pointing your own `hatch` at it

The `hatch` binary is one program with layers of configuration: environment
(`HATCH_BASE`, `HATCH_KEY`) over the per-user file, which is the lowest, and
`config --origin` is what writes it. Nothing below needs a checkout of this
repository.

```sh
# Point this machine at the instance. Writes the origin alone, asks nothing.
hatch config --origin https://${HATCH_HOST}

# Write the key alone, asking nothing.
hatch config --key <hatch_ak_...>

# Say what is set, and which layer each value came from.
hatch config --show

# Read the board back.
hatch board
```

**A key is required here**, because the wall is up. It is a `hatch_ak_` string
issued by the instance itself; this repository neither mints nor stores one. It
is what a runner names itself by: the runner's name on the board is its
key's, so a machine that runs a loop needs a key of its own. Run with no
arguments, `hatch config` asks for the origin and the key together. `config`
writes them to the per-user file, mode 600, under the platform's
application-data directory and outside every repository — which is where a key
belongs. It is never a tracked file, never a value in a commit, and never pasted
into an issue or a plan ([`ethos.md`](ethos.md)). `config --show` reports the
key as set, and which layer set it. With no key, or a refused one, a call is a
`401`: the wall is doing its job, and `X-Hatch-Runner` is not a way round it.

The person's machine must also be able to reach the host. From outside your network
that means Tailscale connected, with `hatch` shared in
([`tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md#sharing-hatch-one-machine-many-tailnets)).

From there every other subcommand works unchanged — `next`, `queue`, `show`,
`start`, `move`, `comment`, `api`. A single run against the instance without
changing the stored origin is an exported `HATCH_BASE`, which is the layer above
the file, and `HATCH_KEY` is the same for the key:

```sh
HATCH_BASE=https://${HATCH_HOST} hatch board
```

## Where the data is

| | |
|---|---|
| Cluster | `hatch-pg`, namespace `hatch` — a CloudNativePG `Cluster` of three instances, one per node |
| Databases | `hatch` (the tracker) and `quartz` (scheduler state), on that one cluster |
| Credential | `hatch-pg-app`, generated by CNPG. It never reaches SSM and never reaches this repository |
| Storage | `local-path`, 10Gi data + 5Gi WAL per instance. Not Longhorn: CNPG already replicates itself |
| WAL + base backups | `s3://${WAL_BUCKET}/`, under barman-cloud's own `hatch-pg` prefix |
| Base backup | nightly at 02:30 UTC, [`scheduledbackup.yaml`](../deploy/cluster/hatch/database/scheduledbackup.yaml) |

The platform ships two CNPG clusters, and both share that bucket.
barman-cloud namespaces everything it writes under the *server name*, which is the cluster's own name, so they land
in disjoint prefixes and cannot collide — and one credential already reaches
both, so a second bucket would buy no isolation that matters.

**Both databases come back together.** They share one instance, so a physical
restore is not per-database and cannot be: what comes back is the whole
instance at the chosen instant. The `quartz` half is scheduler state, so a
recovered instance may fire triggers it has already fired — a thing to expect
rather than a thing to fix.

The restore procedure is not repeated here.
[`disaster-recovery.md`](disaster-recovery.md#the-same-recipe-for-any-cnpg-cluster)
carries the inventory row, the point-in-time recipe and the four values that
change for `hatch-pg`.

## Where it shows up

Hatch has a dashboard of its own, and it sits beside the views the
installation already has.

- **Metrics.** The CNPG
  [`PodMonitor`](../deploy/cluster/observability/config/scrape/cloudnative-pg.yaml)
  selects pods in every namespace by the `cnpg.io/cluster` label, so Grafana's
  existing CloudNativePG dashboard offers `hatch` in its namespace picker and
  draws hatch-pg's three instances. The 25 statements with the most total
  execution time are also exported, as `cnpg_pg_stat_statements_top_*`
  ([`monitoring-queries.yaml`](../deploy/cluster/hatch/database/monitoring-queries.yaml)
  names each metric and label). The
  [Hatch dashboard](../deploy/cluster/hatch/database/hatch.json) adds those
  costliest statements, connections against the api's caps, and CPU against the
  limit. The api itself pushes its own metrics to Prometheus over OTLP
  (`OTEL_EXPORTER_OTLP_ENDPOINT` in the
  [api Deployment](../deploy/cluster/hatch/app/deployment.yaml)), and only
  from inside the cluster: the receiver takes writes without authentication,
  and no Ingress routes to Prometheus. The dashboard's api row draws request
  time by route, each connection pool against its cap, and the heap against
  the memory limit. The api Deployment's
  replicas and restarts are already in the Kubernetes views, through
  kube-state-metrics, with nothing to add.
- **Logs.** fluent-bit tails every container on every node, so api pod lines
  reach the existing `aerie-logs-*` index with no wiring at all. They carry
  `service: api` — the container name — and, because upstream's tag shape
  matches what
  [`service_tag.lua`](../deploy/cluster/observability/controllers/fluent-bit/service_tag.lua)
  reads, an `aerie_revision` naming the *upstream* commit that built them. On
  an instance that follows upstream automatically, that field is the only
  thing that says which build is live. Another application may
  name its container `api` too, so filter on namespace `hatch`:
  `kubernetes.namespace_name: hatch` is the query, and it needs no new index,
  template or saved search.
  A database statement slower than 500 ms is in the `hatch-pg` instance logs
  with its duration and no parameter values: search `kubernetes.namespace_name:
  hatch` for the text `duration:`.
- **Uptime.** A monitor in
  [`static-monitors-configmap.yaml`](../deploy/cluster/observability/controllers/static-monitors-configmap.yaml),
  synced into Uptime Kuma by AutoKuma, probing the api Service's readiness
  endpoint in-cluster. In-cluster rather than through the host on purpose: a
  monitor that also traverses Traefik and a certificate reports red for three
  different reasons with one colour.
- **A gate.** [`Test-HatchInstance.ps1`](../scripts/k3s/Test-HatchInstance.ps1),
  dispatched by [`verify-hatch.yml`](../.github/workflows/verify-hatch.yml),
  asserts that `hatch-pg` is three ready instances on three distinct nodes,
  that a `Backup` completed within the last 36 hours, and that continuous WAL
  archiving is healthy. It is read-only and safe to run at any time.

## What a second instance would copy

Only one is built. **Instance identity is the subdomain**, and it runs through
six places:

1. `deploy/cluster/<name>.yaml` — the three Kustomizations, renamed.
2. `deploy/cluster/<name>/` — `database/`, `migrate/`, `app/`.
3. A namespace in
   [`namespaces.yaml`](../deploy/cluster/infrastructure/config/namespaces.yaml).
4. A host key in [`cluster-config.json`](../scripts/k3s/cluster-config.json),
   and its hosted-zone-id key if the zone is a third one.
5. A marker line in the site repository's `image-tags.yaml`, if the second
   instance follows its own tag.
6. A row on the resolver and a Tailscale entry, scoped to the new host.

Whether that copy becomes a shared base with per-instance
`postBuild.substitute` values is **the second instance's decision**, made when
there is a second instance to measure it against. Generalising a single case is
how a base ends up shaped like the one thing that was in it.

## What is deliberately not here

- **No runner in the cluster.**
- **No second bucket, no second S3 credential, no second Route53 IAM user.**
  Each of those is a thing to create, scope and pay for, and none of them buys
  isolation that this arrangement does not already have.
