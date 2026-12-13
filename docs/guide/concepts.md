# Concepts

This page explains the few ideas the rest of the guide leans on. It uses plain
words and defines each one the first time it matters.

## What is an Aviary node?

An Aviary node is one computer-inside-a-computer: a Linux virtual machine that
runs a small copy of Kubernetes called k3s. Kubernetes is the software that
starts your applications, restarts them when they fail and keeps them
running. A node has a system disk for its operating system and a second,
separate data disk for what the applications store.

On its own, a node does little. Its job is to be one of the machines that
together run your applications.

## How is a YeetBox different from a node?

A YeetBox is the physical computer. It runs Windows with Hyper-V, the
Microsoft feature that lets one computer host several virtual machines. It
supplies the disks, the memory and the electricity. Each YeetBox holds one
node.

The two are easy to confuse, so keep this in mind: a YeetBox is hardware you
can touch, and a node is software that lives on it. A YeetBox is not part of
the cluster. If you switch a YeetBox off, its node goes off with it, and the
cluster carries on without that node.

A YeetBox also runs a GitHub Actions runner, which is the program that takes
jobs from GitHub and carries them out on your own hardware, and it reports its
own health so your `metrics.<domain>` page can chart it.

## How do nodes fit into a cluster?

A cluster is a group of nodes that work as one. You do not decide which node
runs which application; the cluster does, and it moves them if a node
disappears.

Nodes come in two kinds. A server helps run the cluster and keeps its own copy
of the cluster's records. A worker only runs applications.

Three servers is the number to aim for. The servers agree on every change by
majority vote. With three, any two make a majority, so the cluster keeps
working when one server is lost, and it heals when that server returns.

Two servers is worse than one. A majority of two is both of them, so if either
fails, the cluster stops taking changes. You have doubled the machines that
can fail and gained no protection. A fourth server does not help either: it
adds one more machine that can fail and the cluster still tolerates the loss
of only one. When you want more capacity after three servers, add workers.

## A cluster across sites

Aviary does not support a cluster across sites yet. Three servers, and a
majority of them staying up, works the same no matter how many sites you
spread them across. Three things change once you add a second site: the
floating address only answers on its own local network, so you need another
way to reach a working address when a site is down; surviving the loss of an
entire site takes servers at three sites, not just three servers in one
place; and storage needs its own copy at each site, not one copy shared
between all of them. The design for this is still open.

## The picture

```
  names: metrics.<domain>  logs.<domain>  status.<domain>
                         |
                 floating address
                         |
      +------------------+------------------+
  YeetBox A          YeetBox B          YeetBox C
  [ node 1 ]         [ node 2 ]         [ node 3 ]
      +---------- one cluster -------------+
```

The floating address is one network address that belongs to the cluster
rather than to any one node. Whichever node is up answers for it, so when one
node goes down, the address moves to another and your names keep working. The
names under your domain all lead to that one address.

## Words used here

- **YeetBox**: the physical computer, running Windows and Hyper-V, that hosts
  a node. It is not a member of the cluster. If it is off, its node is off.
- **Node**: a Linux virtual machine on a YeetBox that runs k3s and belongs to
  a cluster. It is either a server or a worker.
- **Server**: a node that helps run the cluster and keeps a copy of its
  records. Aim for three.
- **Worker**: a node that runs applications and nothing else. Add as many as
  you need once you have three servers.
- **Cluster**: a group of nodes that run your applications as one system,
  reached through one floating address.
- **Installation**: one operator's whole setup: their cluster, their values
  and their copy of the repository. Nothing in Aviary is true of exactly one
  installation.
- **Runner**: the program on a YeetBox that takes GitHub Actions jobs, which is
  GitHub's service for running automated tasks, and carries them out there.
- **Workflow**: a named file of steps that GitHub Actions can run. `Provision
  0` is one; it builds a node.
- **Dispatch**: to start a workflow by hand. You open it on GitHub and press
  Run workflow.

## Older names

Older pages and some files call a YeetBox a "Hyper-V host" and a worker an
"agent"; they mean the same things.

Names inside the platform still read `aerie`, which is the platform's own
older name, and you change none of them.

## What about a second site?

A second cluster is a second installation repository today. Run two clusters,
one per site, and give each its own copy of this repository. Each copy keeps
its own Actions variables and secrets, because no workflow under
`.github/workflows/` uses `environment:`, so one repository holds only one
value for each name. The reasons are in
[docs/multi-site-architecture.md](../multi-site-architecture.md), which
recommends one cluster per site.

These values must differ between the two clusters (`docs/values.md` says what
each one is):

- `INGRESS_VIP`, `NODE_INTERFACE` and `TAILSCALE_ADVERTISE_ROUTES`: each site
  has its own subnet, its own golden image and its own LAN range.
- `RESTIC_S3_REPOSITORY`, `RESTIC_LOCAL_SUBPATH`, `SHARE_HOST` and
  `SHARE_NAME`: each cluster backs up to its own repository and its own share.
  Sharing one would mix the retention of two clusters.
- `WAL_BUCKET` and `LONGHORN_BACKUP_BUCKET`: each bucket has exactly one
  writer.
- `K3S_SERVER_ADDRESSES`, `K3S_CLUSTER_TOKEN`, `NODE_SSH_PUBLIC_KEY` and
  `NODE_SSH_PRIVATE_KEY`: they belong to each cluster's own nodes.

These values may be shared:

- `DOMAIN` and `ROUTE53_HOSTED_ZONE_ID`: the names are the same, and each
  site's own resolver answers them with its own address. The zone is the one
  for `DOMAIN`, so it follows it.
- `AWS_REGION`: both clusters read one parameter-store tree in one region.

The `HATCH_*` and `TAILSCALE_OPERATOR_*` values are a smaller case. They belong
to whichever one site runs the standalone Hatch and the Tailscale operator.
The other site's repository leaves them unset. `docs/seam.md` lists the layers
a cluster runs.

Provision 2 (`.github/workflows/provision-2-seed-secrets.yml`) has a `stage`
input, and its `bootstrap-only` choice is described there as "re-plant the
Secret without touching the tree". That suggests it can be run for the second
cluster. This has not been run, and whether `bootstrap-only` suits a second
installation is still open in
[docs/multi-site-architecture.md](../multi-site-architecture.md).
