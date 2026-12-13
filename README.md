# Aviary

Aviary is the platform template that bootstraps an enterprise-grade home cloud
on your own hardware, under your own domain, with your own data. It is the
public half of a split: everything a stranger's installation can run
unchanged lives here; everything one specific household needs stays private.
See [`docs/ethos.md`](docs/ethos.md) for the rule that keeps it that way.

## A guide for newcomers

New here? [`docs/guide/`](docs/guide/) walks you from nothing to a working
home cloud in plain words, starting with what a YeetBox, a node and a cluster
are.

## Provisioning, in order

Before the first step, set the repository variables and secrets your
installation needs. [`docs/values.md`](docs/values.md) lists every one, with
what reads it and what it is for.

Run these in sequence, on a fresh cluster. The number in a workflow's name is
its name, not its place. [`docs/guide/new-cluster.md`](docs/guide/new-cluster.md)
walks the whole order step by step, and [`docs/guide/`](docs/guide/) is the
walk-through from nothing.

1. **Provision 0** — create the Hyper-V node VMs
   ([`scripts/hyperv/`](scripts/hyperv/)).
2. **`Verify: Node VM shape`** — check each node.
3. **Provision 5** — prepare each node's Longhorn disk
   ([`scripts/k3s/`](scripts/k3s/)).
4. **Provision 6** — make the backup buckets and keys
   ([`scripts/secrets/`](scripts/secrets/)). It needs no node.
5. **Provision 1** — install k3s on each node
   ([`scripts/k3s/`](scripts/k3s/)).
6. **Provision 6 again**, with `stage: verify-only`, once the keys exist.
7. **Provision 2** — seed the AWS SSM parameter tree and the bootstrap secret
   the cluster reads it back with ([`scripts/secrets/`](scripts/secrets/)).
8. **Provision 3** — bootstrap Flux and point it at this repository
   ([`scripts/flux/`](scripts/flux/)). Every change to `deploy/` from here on
   reaches the cluster by being committed.
9. **Provision 4** — plant the cluster configuration
   ([`scripts/k3s/`](scripts/k3s/)).
10. Wait for the layers to come up, then run `Verify: Name resolution`,
    **Provision 2 again** once the Grafana token is real,
    `Verify: Cluster platform` and `Verify: Observability`.

Provision 7 (a bulk disk) and Provision 8 (moving a node's OS disk) are
optional and outside this order.

[`scripts/runner/`](scripts/runner/) is not a numbered step — it installs the
tooling the provisioning workflows themselves run on, so it needs to be in
place before the first one, not after. It is listed last here only as a
reference for what the runner needs.

## Everything else

[`docs/`](docs/) holds the architecture documents each provisioning step
links back to. [`deploy/cluster/`](deploy/cluster/) is what Flux reconciles.
