# Add a node

This page adds a second or third server, or a worker, to the cluster the last
page brought up, and raises the cluster's settings to match.

**Nobody has run this order from the first dispatch to the last.** Every step
below comes from reading Aviary's workflows, scripts and manifests, and nobody
has seen their output on a real cluster. Treat each "you know it worked" line as
what the files say should happen, and trust your own screen over this page.
Where the page says nobody has measured something, it does not guess a figure.

Words such as node, cluster and server are explained in
[Concepts](concepts.md).

Names in angle brackets, such as `<name>`, stand in for values this guide
cannot know. Wherever you see one, put your own. Examples use `example.com`
and `192.0.2.x`, which belong to no one.

## Before you begin

- Have a cluster with one server up. [New cluster](new-cluster.md) brings it up.
  The dispatches below join the new node to a server that already answers.
- If the new node is on a new physical computer, make that computer a YeetBox
  first, with [Prepare a YeetBox](prepare-a-yeetbox.md). Its runner label is
  needed by the Windows Update step below.
- Build the new node's virtual machine and its storage with steps 4 to 11 of
  [Build a node](build-a-node.md). Steps 1 to 3 there are done once per
  installation, so you have already done them. The node's name and reserved
  address come from step 4 there. This page calls the address `<address>`.
- Know the runner label of any YeetBox. Every form below asks for it as `host`.
  Any YeetBox's runner works for the dispatches that reach a node, because they
  only need to reach it over SSH.
- If the new node is a worker with no data disk, its `Provision 0` and
  `Provision 5` runs take a `data_disk_gb` of `0`. A later step of this page
  covers it.

## How each step says what the writer did

Every step ends with a line that begins "Written from:". It says whether the
person who wrote the step ran it or only read about it. "Read, not run" means
the checks and the messages come from Aviary's own workflows, scripts and
manifests, and nobody has yet seen their output. If a step's output differs from
what the page says, trust your computer and fix the page.

Every step on this page is "read, not run". Nothing here ran a workflow, a
script or a gate.

## What am I doing?

1. Dispatch `Provision 1`, to join the node to the cluster.
2. Know that two servers are worse than one.
3. Change four variables, and dispatch `Provision 4`.
4. Stagger the Windows Update reboots.
5. A worker with no data disk.
6. Node labels.
7. Run `Verify: Cluster platform`.
8. Removing a node.

Every dispatch is safe to run again with the same inputs. Each step says what
running it twice does.

## 1. Dispatch Provision 1 to join

`Provision 1` installs k3s on the new node and joins it to the cluster. It reads
the shared cluster token from `K3S_CLUSTER_TOKEN` and the SSH key from
`NODE_SSH_PRIVATE_KEY`. Both are set already, in
[Accounts and values](accounts-and-values.md), and the same token is read here.
This page does not make a new one.

A node joins as one of two roles:

- A **server** joins with `role` set to `join`. It takes part in the cluster's
  etcd, which is where the cluster keeps its state, and it runs the control
  plane.
- A **worker** joins with `role` set to `agent`. It runs your workloads and
  takes no part in etcd. Joining or leaving is a scheduling event only.

Dispatch them in this order. The second node is a `join`. Workers follow, each
an `agent`, and the order among workers does not matter.

In your repository, choose Actions, then **Provision 1: Install k3s**, then Run
workflow. Fill in the form:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `vm_name` | The new node's name, from step 4 of [Build a node](build-a-node.md). |
| `ip_address` | The new node's reserved address. |
| `role` | `join` for a server, or `agent` for a worker. Never `cluster-init`, which forms a cluster and is for the first node only. |
| `join_server` | The LAN address of a server that is already up. It is required for both roles. |
| `node_labels` | Leave it blank. A later step covers it. |
| `reinstall` | **Do not tick it.** It uninstalls k3s from the node first, then installs again. |
| `preflight_only` | Optional. Tick it to check that the runner can reach the node over SSH, and stop. |

Before it touches the new node, the run checks that `join_server` answers on
port 6443. For a `join` it also checks ports 2379 to 2380 and 10250. So a join
dispatched before the first server exists fails at once, and changes nothing.

You know it worked when the run goes green and its log ends with the node list,
then a line like one of these in green:

```
'<name>' is running k3s <version> as a server in <N> min.
'<name>' is running k3s <version> as an agent in <N> min.
```

The first line is for a `join` and the second is for an `agent`. The node list
shows the new node with `Ready` under `STATUS`. A worker shows `<none>` under
`ROLES`, because it runs no control plane.

It is safe to run again. Where k3s already runs on the node, the install is
skipped and the run goes on to check the node. The log says what, if anything,
it changed. Leave `reinstall` unticked.

Written from: read, not run.

## 2. Two servers are worse than one

A cluster of two servers is worse off than a cluster of one. Two-node embedded
etcd tolerates zero losses, not one. Treat a cluster of two servers as
non-production, and go on to a third server.

The arithmetic is about the servers, not the machines:

- Three servers give a quorum of two, which survives losing one.
- A fourth server still needs three to agree, so it buys no extra tolerance and
  adds a machine that can fail.
- A fourth worker changes nothing about it. Everything past the third node
  should be a worker, unless it has a reason to vote.

A run of `Provision 1` with `role` set to `join` prints a warning about this
after its success line. That is the warning this step explains, and it is not a
failure.

You know it worked when you have decided how many servers the cluster has, and
it is one or three, with any others as workers.

Nothing is dispatched here, so there is nothing to run again.

Written from: read, not run. The advice comes from the "Servers and agents" part
of Aviary's k3s README.

## 3. Change four variables

Joining a node does not change the cluster's settings by itself. Four of them
name things that change with the nodes. Change the ones that apply, then plant
them with `Provision 4`.

| Variable | When it changes | What to set |
|---|---|---|
| [`K3S_SERVER_ADDRESSES`](../values.md#K3S_SERVER_ADDRESSES) | Only when a **server** joins. A worker is not an etcd member. | Add the new server's address to the list, such as `["192.0.2.11","192.0.2.12"]`. Bare addresses, no ports. |
| [`WINDOWS_EXPORTER_TARGETS`](../values.md#WINDOWS_EXPORTER_TARGETS) | Only when a **new Windows host** joins, meaning a new YeetBox. | Add `<address>:9182`, such as `["192.0.2.11:9182","192.0.2.12:9182"]`. |
| [`LONGHORN_REPLICA_COUNT`](../values.md#LONGHORN_REPLICA_COUNT) | When the node count is below three. | The number of nodes, and no more. |
| [`POSTGRES_INSTANCES`](../values.md#POSTGRES_INSTANCES) | When the node count is below three. | The number of nodes, and no more. |

The last two take `1`, `2` or `3` and nothing else. Set each to the number of
nodes, and no higher. More replicas than nodes leaves a Longhorn volume
permanently Degraded. More database instances than nodes leaves the extra pod
permanently Pending, because each instance must sit on a different node. So a
fourth node changes neither variable, and both stay at `3`.

All four are repository variables. In your repository, choose Settings, then
Secrets and variables, then Actions, then the Variables tab, and change each
one that applies.

Then choose Actions, then **Provision 4: Cluster configuration**, then Run
workflow. Nothing is committed, because the settings live in a ConfigMap and
not in the manifests:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `ip_address` | The reserved address of any server. Once is enough, whichever server it names. |
| `preflight_only` | Tick it first, to see what would change, and stop. Run it again with it unticked to apply. |
| `values_from_caller` | Leave it unticked. |

You know it worked when the run goes green and its log has these lines, the
first of them in green:

```
Cluster configuration applied in <N> min.
aerie-cluster-config in flux-system: <N> key(s) - <the key names>
```

The layers pick the new values up on their next interval. To not wait, run this
on a server, over SSH:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux reconcile kustomization flux-system --with-source
```

It is safe to run again. It shows what changed and applies it, and an unchanged
value is left alone.

Written from: read, not run. The limits and the reasons come from each
variable's hint in the cluster's configuration file.

## 4. Stagger the Windows Update reboots

Windows Update restarts each YeetBox when it likes, and a cluster survives only
a limited number of nodes being down at once. Several YeetBoxes restarting
together can freeze it. The stagger spreads the hosts' restarts evenly across
the week.

If the new node is on a new YeetBox, register that YeetBox's runner first, as in
step 8 of [Prepare a YeetBox](prepare-a-yeetbox.md). The stagger can only reach
a host that has a runner.

Choose Actions, then **Stagger Windows Update reboots**, then Run workflow. Give
it **every** YeetBox, not only the new one:

| Field | What to type |
|---|---|
| `hosts` | Every YeetBox's runner label, separated by commas, such as `yeetbox-a,yeetbox-b,yeetbox-c`. It has no default, so type it by hand each time. |
| `plan_host` | Any one label from `hosts`. This job only does arithmetic, so any one works. |
| `reboot_hour` | The local hour, 0 to 23, at which each host installs and reboots on its day. The default is `3`. |
| `reboot_grace_minutes` | How long Windows Update waits after warning, before it forces the reboot. The default is `15`. |
| `dry_run` | Optional. Tick it to print the schedule and touch no host. |

The hosts are sorted and spread across the week. The same list always gives the
same days, so a rerun assigns everyone consistently. One host that fails does
not stop the others.

You know it worked when the run goes green, and its job summary shows the day
each host was given. Tick `dry_run` first if you want to see the days before
anything is set.

It is safe to run again, and you should run it again whenever a YeetBox is
added, removed or renamed. The same list gives the same schedule.

Written from: read, not run.
