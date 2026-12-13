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

Run these in sequence, on a fresh cluster:

1. [`scripts/hyperv/`](scripts/hyperv/) — create the Hyper-V node VMs.
2. [`scripts/k3s/`](scripts/k3s/) — install k3s, then plant the cluster
   configuration and node storage once Flux is bootstrapped (below).
3. [`scripts/secrets/`](scripts/secrets/) — seed the AWS SSM parameter tree
   and the bootstrap secret the cluster reads it back with.
4. [`scripts/flux/`](scripts/flux/) — bootstrap Flux and point it at this
   repository. Every change to `deploy/` from here on reaches the cluster by
   being committed.

[`scripts/runner/`](scripts/runner/) is not a numbered step — it installs the
tooling the provisioning workflows themselves run on, so it needs to be in
place before the first one, not after. It is listed last here only as a
reference for what the runner needs.

## Everything else

[`docs/`](docs/) holds the architecture documents each provisioning step
links back to. [`deploy/cluster/`](deploy/cluster/) is what Flux reconciles.
