# Multi-site architecture

## Summary

An operator with YeetBoxes at more than one location can read this page to
learn how Aviary would run across them, and what has to change before it can.

**Aviary does not do this today.** The platform assumes one local network. This
page is a design. Nothing in it was run: every statement about today's platform
was read from the file named beside it, and every statement about how other
software behaves is marked as read or not checked.

There are two shapes:

- **One stretched cluster.** Servers at several sites, joined over Tailscale,
  forming one cluster.
- **One cluster per site, with data copied between them.** Each site runs a
  whole cluster. The copies travel through S3 buckets that every site can
  reach.

**Recommendation: one cluster per site, with data copied between them.** The
reasons are under [Why one cluster per site](#why-one-cluster-per-site). The
short version is that k3s says its embedded state store is not supported across
networks, that two sites cannot hold a majority through the loss of either, and
that the copy already has a path.

## What the platform assumes today

Each row is a statement about the tree as it stands, with the file it was read
from.

| Today | Read from |
|---|---|
| The floating address is answered by ARP (the way a computer asks "who has this address" on a local network). kube-vip does not front the apiserver: `cp_enable` stays off. | [`kube-vip.yaml`](../deploy/cluster/infrastructure/controllers/kube-vip.yaml) |
| `INGRESS_VIP` must sit on the nodes' own subnet, and `NODE_INTERFACE` names the interface that answers for it. Both are per-cluster values. | [`cluster-config.json`](../scripts/k3s/cluster-config.json) |
| A node joins with `--server`, `--token`, `--disable servicelb` and `--node-label`. The script passes no `--node-ip`, `--tls-san`, `--flannel-*` or `--vpn-auth` flag. Its preflight dials TCP 6443, 2379-2380 and 10250, and does not probe UDP 8472 (flannel's VXLAN port). Labels come only from `-NodeLabel`. | [`Install-K3sNode.ps1`](../scripts/k3s/Install-K3sNode.ps1) |
| Nothing sets a zone, a site or a topology label for Longhorn. | [`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml), [`longhorn-storageclasses.yaml`](../deploy/cluster/infrastructure/config/longhorn-storageclasses.yaml), [`longhorn-recurringjob.yaml`](../deploy/cluster/infrastructure/config/longhorn-recurringjob.yaml) |
| `longhorn-bulk` keeps one replica, `strict-local`. `longhorn-r3` keeps three and `longhorn-r2` two, with `dataLocality` disabled. | [`longhorn-storageclasses.yaml`](../deploy/cluster/infrastructure/config/longhorn-storageclasses.yaml) |
| Three volumes carry the group `aerie-critical`. A recurring job backs the group up daily at 02:00 UTC and keeps seven. Longhorn expects to be the only writer to its backup bucket. | [`longhorn-recurringjob.yaml`](../deploy/cluster/infrastructure/config/longhorn-recurringjob.yaml), [`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml) |
| Postgres runs `${POSTGRES_INSTANCES}` instances on `local-path`, one standby must confirm each commit (`dataDurability: required`), pods are kept on different nodes, and the write-ahead log (WAL, the log Postgres writes before it changes data) is archived to `${WAL_BUCKET}`. | [`cluster.yaml`](../deploy/cluster/data/cluster/cluster.yaml), [`objectstore.yaml`](../deploy/cluster/data/cluster/objectstore.yaml) |
| The secret store reads one AWS Systems Manager Parameter Store tree in `${AWS_REGION}`, with a bootstrap Secret planted in the cluster. | [`cluster-secret-store.yaml`](../deploy/cluster/infrastructure/config/cluster-secret-store.yaml) |
| The wildcard certificate covers `*.${DOMAIN}` and `${DOMAIN}`. | [`wildcard-certificate.yaml`](../deploy/cluster/infrastructure/config/wildcard-certificate.yaml) |
| Nothing says how a client finds a second site. The Tailscale page lists a second network as an open end. | [`tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md) |
| There is no address in front of the apiserver. `kubectl` and the workflows target one node. | [`secrets-architecture.md`](secrets-architecture.md) |
| No workflow uses `environment:`, so each Actions variable has one value per repository. A second cluster is a second installation repository today. | `.github/workflows/` |
| The backup job always writes under the restic host name `aerie`. | [`cluster-backup.sh`](../containers/backup/scripts/cluster-backup.sh) |

## The two shapes side by side

| | One stretched cluster | One cluster per site, data copied |
|---|---|---|
| What it is | One set of servers spread over sites, joined over Tailscale | Each site is a whole cluster; Tailscale carries people and runners only |
| Survives the loss of a site | Only with servers at three sites. With two sites the servers split 2 and 1, and losing the side with 2 loses the majority | Yes, for any one site. The others keep serving what they hold |
| Loses | Nothing already committed | Writes made since the last copy |
| Switching an app to another site | Automatic, if the app's storage is there | A person, or a DNS change |
| Cost of each write | Waits on the farthest copy it needs | None. The copy is made after the write |
| k3s's position | Embedded etcd not supported across networks. Tailscale support marked experimental | Each cluster is on one network, as k3s expects |
| What has to change in the platform | Install script, kube-vip, Longhorn, labels, Tailscale | Postgres replica, Longhorn restore, DNS, one installation repository per cluster |

## Why one cluster per site

1. **k3s does not support the stretched shape.** Its page "Distributed hybrid
   or multicloud cluster" on docs.k3s.io, read on 2026-12-13, says embedded
   etcd is not supported across networks and that all servers should be in one
   location. It marks its Tailscale integration experimental. Not run.
2. **Two sites cannot hold a majority.** The servers agree by majority vote
   ([`docs/guide/concepts.md`](guide/concepts.md)). Spread over two sites they
   split, say, 2 and 1, and the loss of the side with 2 stops the whole cluster
   taking changes. A stretched cluster survives losing a site only with
   servers at three sites. An operator with two sites would gain nothing over
   one site.
3. **Writes would wait on another site.** Postgres confirms each commit with a
   standby, and Longhorn writes its replicas as the write happens. Spread over
   sites, some of those standbys and replicas are a long way off. See
   [the cost of a write](#4-how-storage-keeps-a-copy-at-each-site-and-what-that-costs-each-write).
4. **The copy already has a path.** Every cluster can reach S3. The platform
   already writes Postgres's WAL and Longhorn's volume backups there
   ([`objectstore.yaml`](../deploy/cluster/data/cluster/objectstore.yaml),
   [`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml)),
   so a second site reading them needs no link between the clusters.

The price of the recommendation is stated under each heading below. The largest
is that moving an app to another site is a decision a person makes, not
something the cluster does.

## 1. How names reach a working ingress while a site is down

**One cluster per site.** Each cluster has its own floating address on its own
network, from its own `INGRESS_VIP` and `NODE_INTERFACE`, both set per cluster
([`cluster-config.json`](../scripts/k3s/cluster-config.json)). Each site's
resolver answers the shared names with that site's own address. In Tailscale's
split DNS, the domain lists one nameserver per site, and each site's subnet
routers advertise that site's range.

Public DNS with health checks is rejected. The Tailscale page keeps these names
out of public DNS on purpose
([`tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md)).

What this does not cover:

- **A site whose network is up and whose cluster is down still answers with a
  dead address.** Its resolver does not know the cluster is gone. Nothing in
  the platform probes for this.
- **Whether Tailscale falls through to a second nameserver** when the first
  site's resolver cannot be reached was not checked. Until it is, assume a
  client may need its nameserver list edited by a person.
- **A site that holds only a copy does not serve the app.** A replica database
  is read-only, and a restored volume has to be attached to something. Until a
  failover runbook exists, the site a name points at is the site that is
  primary for it.

**One stretched cluster.** There is one floating address, and kube-vip answers
ARP only on one network, so it cannot be moved to another site. Each site needs
its own pool, and today the pool is one address
([`kube-vip.yaml`](../deploy/cluster/infrastructure/controllers/kube-vip.yaml)).

## 2. Where servers sit, and what two sites can and cannot survive

**One cluster per site.** Three servers at each site that has three YeetBoxes,
one server at a site with one YeetBox, and never two
([`docs/guide/concepts.md`](guide/concepts.md)). No server votes across sites.

- **Survives:** the loss of any one site. The others keep serving.
- **Cannot:** keep writes made since the last copy. Switch an app to another
  site without a person or a DNS change. Survive two of three servers at one
  site, which stops that site's cluster but no other.

**One stretched cluster.** Servers at three sites. With only two sites, the
loss of the one holding more servers stops the cluster. The apiserver also has no address in front of
it, so `kubectl` and the workflows would still target one node
([`secrets-architecture.md`](secrets-architecture.md)).

## 3. How sites reach each other, and what round-trip time the state store tolerates

**One cluster per site.** Inside a site, as today. Between sites, **the
clusters need no link**, because the copy rides S3. Tailscale stays for people
and for runners.

**One stretched cluster.** The servers' state store, etcd, is sensitive to the
round-trip time (RTT) between its members. etcd's defaults are a 100 ms
heartbeat and a 1000 ms election timeout. Its tuning guide says to set the
heartbeat near the round-trip time between members and the election timeout to
at least ten times it. So the defaults suit a round trip of about 100 ms or
less, and a slower link needs both settings raised. Read from that guide, not
run here, and not measured on any Tailscale path. The install script passes no
etcd, node-address or flannel flag today
([`Install-K3sNode.ps1`](../scripts/k3s/Install-K3sNode.ps1)), and its
preflight does not check UDP 8472, which the cluster network needs between
nodes.

## 4. How storage keeps a copy at each site, and what that costs each write

**One cluster per site.** No site label is needed. The copy is made after the
write, so a write costs nothing extra.

- **Postgres.** A second site runs a CloudNativePG replica cluster that reads
  the first site's WAL bucket. The lag is the delay of WAL archiving. It was
  not measured, and the replica cluster was not run. The replica needs its own
  `WAL_BUCKET`, since the first site is the bucket's only writer.
- **Longhorn, `aerie-critical` volumes.** These back up daily to a bucket. A
  second site can restore them, so a restored volume is up to a day old. The
  platform expects Longhorn to be the only writer to that bucket
  ([`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml)),
  so each cluster gets its own `LONGHORN_BACKUP_BUCKET` and the second site
  points its backup target at the first's bucket only to restore. That
  procedure needs a rehearsal before anyone relies on it. A day is also longer
  than most operators will want, and the interval is a candidate change.
- **Longhorn, `longhorn-bulk`.** One replica, strict-local, with **no copy
  anywhere** ([`longhorn-storageclasses.yaml`](../deploy/cluster/infrastructure/config/longhorn-storageclasses.yaml)).
  Copying files between sites is out of scope here. This is a gap, named and
  not closed.

**One stretched cluster.** Label each node with `topology.kubernetes.io/zone`
and turn on Longhorn's zone anti-affinity, so replicas land in different
sites. **Every write then waits on the farthest replica**, because Longhorn
writes its replicas as the write happens. This was read, not measured.
Postgres is different: `dataDurability: required` makes each commit wait on
one standby, and the nearest one is enough. Whether that is a local standby
depends on where the primary sits, and nothing in
[`cluster.yaml`](../deploy/cluster/data/cluster/cluster.yaml) pins it: its
anti-affinity separates nodes and knows nothing of sites. A primary at the site
with one instance would wait on another site for every commit.

## 5. How backups, the parameter store and certificates fit

**Backups.** The restic backup job always uses the host name `aerie`
([`cluster-backup.sh`](../containers/backup/scripts/cluster-backup.sh)), so two
clusters writing into one repository would be one backup group, and retention
would mix them. Give each cluster its own repository. Any site can restore
from another's with that repository's password. Each cluster also writes to
the local share its own installation names, which is per site by nature.

**Parameter store.** One tree, in one region, read by each cluster's own
secret store ([`cluster-secret-store.yaml`](../deploy/cluster/infrastructure/config/cluster-secret-store.yaml)).
A second cluster still needs the bootstrap Secret planted once, which is
Provision 2's job. Whether its `bootstrap-only` stage is enough for a second
installation repository was not run.

**Certificates.** Each cluster issues its own wildcard certificate by DNS-01,
which proves the name through a DNS record and not through the cluster's
address ([`wildcard-certificate.yaml`](../deploy/cluster/infrastructure/config/wildcard-certificate.yaml)).
A site's location does not matter to it. Two clusters asking for the same
names is two separate issuances. Not run.

**Hatch and the Tailscale operator** run at one site. Each installation's own
root resource list says which layers its cluster runs, so a second cluster
leaves them out
([`seam.md`](seam.md)).

**One stretched cluster.** One cluster means one installation repository, one
backup repository and one wildcard, so most of the above is simpler. The
simplicity does not buy back the problems under headings 2 to 4.

## Changes the recommendation needs

Each is a candidate ticket, with the files it would touch. The first two are
filed under AV-43. The rest are listed, not filed, because each needs a
decision about the operator's own sites first.

| Candidate | Files | State |
|---|---|---|
| Tailscale page: more than one site, a nameserver and a route range per site. Docs only. | [`tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md) | Filed: AV-64 |
| Guide note: a second cluster is a second installation repository, and which values differ. | [`concepts.md`](guide/concepts.md), [`values.md`](values.md) | Filed: AV-65 |
| Replica Postgres cluster at the second site, with a source bucket key. Then `make values-document`. | [`cluster.yaml`](../deploy/cluster/data/cluster/cluster.yaml), [`objectstore.yaml`](../deploy/cluster/data/cluster/objectstore.yaml), [`cluster-config.json`](../scripts/k3s/cluster-config.json), [`values.md`](values.md) | Listed |
| Longhorn restore at a second site, with a rehearsal. | [`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml), [`disaster-recovery.md`](disaster-recovery.md) | Listed |
| A shorter backup interval for volumes that matter. | [`longhorn-recurringjob.yaml`](../deploy/cluster/infrastructure/config/longhorn-recurringjob.yaml) | Listed |
| A probe for an address that answers with no cluster behind it. | [`Test-NameResolution.ps1`](../scripts/k3s/Test-NameResolution.ps1) | Listed |
| Actions environments per site, so one repository could hold two clusters. | `.github/workflows/` | Listed |
| A failover runbook. | [`disaster-recovery.md`](disaster-recovery.md) | Listed |
| Only if the stretched shape is ever chosen: the missing install flags, a zone label and Longhorn zone settings, and a kube-vip pool per site. | [`Install-K3sNode.ps1`](../scripts/k3s/Install-K3sNode.ps1), [`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml), [`kube-vip.yaml`](../deploy/cluster/infrastructure/controllers/kube-vip.yaml) | Listed |

## What was not run

- Whether Tailscale falls through to a second split-DNS nameserver.
- A CloudNativePG replica cluster fed from the WAL bucket, and its lag.
- A Longhorn restore from another cluster's backup bucket.
- Any measurement of round-trip time or write latency between sites.
- Whether Provision 2's `bootstrap-only` stage suits a second installation.
- Everything cited from other projects' documentation was read, not run:
  k3s's multi-network page, etcd's tuning guide and Longhorn's settings.

## Related

- [`docs/ethos.md`](ethos.md): the rule that nothing here is true of exactly
  one installation.
- [`docs/guide/concepts.md`](guide/concepts.md): servers, workers and why three.
- [`docs/tailscale-vpn-architecture.md`](tailscale-vpn-architecture.md): the
  tailnet, split DNS and subnet routers.
- [`docs/disaster-recovery.md`](disaster-recovery.md): what each backup holds
  and how it is restored.
