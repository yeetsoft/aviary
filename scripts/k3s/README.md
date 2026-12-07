# k3s

The cluster's own provisioning scripts, in the order they run:

| Script | Workflow | Scope |
|---|---|---|
| [`Install-K3sNode.ps1`](Install-K3sNode.ps1) | *Provision 1: Install k3s* | **once per node** |
| [`Set-ClusterConfig.ps1`](Set-ClusterConfig.ps1) | *Provision 4: Cluster configuration* | **once per cluster** |
| [`Initialize-NodeStorage.ps1`](Initialize-NodeStorage.ps1) | *Provision 5: Node storage* | **once per node** |
| [`Add-BulkDisk.ps1`](Add-BulkDisk.ps1) | *Provision 7: Bulk disk* | **once, on one node** |
| [`Test-ClusterPlatform.ps1`](Test-ClusterPlatform.ps1) | *Verify: Cluster platform* | **read-only, any time** |
| [`Invoke-DrainRehearsal.ps1`](Invoke-DrainRehearsal.ps1) | *Node drain rehearsal* | **disturbs one node, deliberately** |
| [`Remove-K3sNode.ps1`](Remove-K3sNode.ps1) | *Remove: node from the cluster* | **disturbs one node, deliberately** |

Between them sit [`scripts/secrets/`](../secrets/) (Provision 2) and
[`scripts/flux/`](../flux/) (Provision 3), which are also once per cluster.
Getting that column wrong is the usual confusion: anything that writes to
etcd — a Secret, a ConfigMap, Flux itself — is shared by every server the
moment one node accepts it, so running it again against a second node is a
no-op rather than a requirement. Only work on a node's own filesystem or
systemd is per node.

`Invoke-DrainRehearsal.ps1` is the odd one in that table and is marked so on
purpose: it is the only script here that deliberately disturbs a healthy
cluster. It makes exactly three changes — one cordon, one drain, one uncordon —
deletes nothing, scales nothing, and never passes `--force`, and it uncordons
the node from two separate exit paths so an interrupted run cannot leave one
cordoned. What it buys is the answer to a question no read-only check can ask:
does the house stay up when a node leaves. It is the dress rehearsal for
every future planned maintenance drain.

## Run these from the Actions tab, not by hand

**Actions → *Provision N* → Run workflow** is how each of these runs. Same
reasoning as [`scripts/hyperv/README.md`](../hyperv/README.md#the-github-actions-workflow-is-the-way-to-run-this):
this repo's goal is infrastructure-as-code, so a dispatched, auditable run —
not a hand-typed SSH session — is what "installing a node" means here.
Running the `.ps1` directly is a fallback for when the runner isn't
reachable, not an equally-valid alternative; each workflow is a thin wrapper
that checks out this repo and calls the same script with the same parameters,
so the two can't drift.

The runner dispatching a workflow doesn't need to be the node being worked on
— it only needs outbound SSH to that node (and, when joining, to the target
server's `:6443`, plus its `:22` for an agent). These reuse the same runners
[`scripts/hyperv/`](../hyperv/) already requires, so there's no new
prerequisite: whichever one you pick, it already has the OpenSSH client
Phase 1 needed for its own post-boot verification.

## Calling these from your installation

An installation runs every provisioning, verify and rehearsal workflow from
its own repository, on its own runners, with its own variables and secrets.
The steps still run from Aviary, at the tag the caller names. Each workflow
declares `workflow_call` beside `workflow_dispatch`, with the same inputs. A
caller of Provision 4, in your repository:

```yaml
name: Provision 4
on:
  workflow_dispatch:
    inputs:
      host: { description: 'Runner label', required: true, type: string }
      ip_address: { description: 'A k3s server address', required: true, type: string }
jobs:
  run:
    uses: <owner>/<repo>/.github/workflows/provision-4-cluster-config.yml@v<x.y.z>
    with:
      host: '${{ inputs.host }}'
      ip_address: '${{ inputs.ip_address }}'
      values_from_caller: true
    secrets: inherit
```

`<owner>/<repo>` is where Aviary lives and `v<x.y.z>` is a release tag of it.

- **The tag is literal.** A `uses:` reference takes no expression, so the tag
  is written into the caller. Keep it equal to your Flux pin, with a check of
  your own so the two cannot drift.
- **Your runners, your values.** The called job runs on the runner its `host`
  input names, with the *caller's* repository variables, and with the secrets
  the caller passes. Aviary's own variables and secrets are never read.
- **`secrets: inherit` is for one organisation or enterprise.** GitHub passes
  every secret through it only when the calling and the called repository are
  in the same organisation or enterprise. A caller in another account passes
  each secret by name, as below. Dispatching a workflow from the Actions tab
  needs neither: the run is in your repository and reads its secrets directly.
- **Your value files are read from your repository.** With
  `values_from_caller: true` the job also checks out your repository (at
  `github.sha`, the commit that called it) into `.installation`, and hands the
  scripts `-HouseDirectory .installation/scripts/k3s`. Keep
  `cluster-config.house.json` and `parameters.house.json` together in
  `scripts/k3s/` of your repository: one directory serves both maps (see
  [Pointing the scripts at value files in another checkout](#pointing-the-scripts-at-value-files-in-another-checkout)).
  The input is on Provision 2, Provision 4, Verify cluster platform, Verify
  data tier and Verify backup, and defaults to false, which passes nothing and
  leaves the scripts reading the files beside Aviary's maps.
- **Aviary is checked out for you.** Each job checks out Aviary at the called
  commit (`job.workflow_repository` at `job.workflow_sha`) at the workspace
  root, which is where its local actions and scripts resolve from. Aviary has
  to be public for your job's token to read it, and the two `job` properties
  exist on github.com only, not on GitHub Enterprise Server.
- **Choices are free text.** `workflow_call` does not allow `type: choice`, so
  the seven choice inputs (Provision 0's `distro` and
  `automatic_start_action`, Provision 1's `role`, Provision 2's and 6's
  `stage`, Provision 8's `mode`, Verify node VM's `automatic_start_action`)
  are strings when called. The allowed values are in each description.
- **DR rehearsal needs its own schedule.** `schedule` is not a callable
  trigger. Call *DR rehearsal* from a workflow in your repository that has the
  `schedule:` you want; it takes one input, `force`, and uses the caller's
  `GITHUB_TOKEN` to open the issue in your repository.
- **Provision 3 follows the caller.** It points Flux at the repository it runs
  in, which for a called workflow is yours.

**A caller in another GitHub account**, Provision 2, passes the platform's
secrets by name and its own in one object. Provision 2 declares only the
secrets the platform reads (`make seed-secrets` checks that), so any name it
does not declare is refused before the job starts:

```yaml
jobs:
  seed:
    uses: <owner>/<repo>/.github/workflows/provision-2-seed-secrets.yml@v<x.y.z>
    with:
      host: '${{ inputs.host }}'
      ip_address: '${{ inputs.ip_address }}'
      values_from_caller: true
    secrets:
      SSM_AWS_SECRET_ACCESS_KEY: ${{ secrets.SSM_AWS_SECRET_ACCESS_KEY }}
      NODE_SSH_PRIVATE_KEY: ${{ secrets.NODE_SSH_PRIVATE_KEY }}
      # ...one line for each platform secret your installation sets.
      INSTALLATION_SECRETS_JSON: ${{ toJSON(secrets) }}
```

The names to pass, and which are optional, are in
[`docs/values.md`](../../docs/values.md). `INSTALLATION_SECRETS_JSON` is one
JSON object of name to value, for the secrets that only your installation has,
the ones your `parameters.house.json` names. `${{ toJSON(secrets) }}` fills it
from every secret your repository holds, or you can write the object out
(`{"<NAME>": "<value>"}`). A secret passed by name wins over the same name in
it, a blank value counts as unset, and a member that is an object or an array
is refused. Every value in it is masked in the run log before anything else is
printed. If you move your tag pin to a release that no longer declares a name
you pass, the caller breaks until you drop that line: the platform's list
changes with the release, so read the new tag's `docs/values.md` when you move.

`make workflows-callable` (part of `make check`) refuses a workflow that
drops `workflow_call`, drifts from its dispatch inputs, or checks out Aviary
any other way.

## Provision 1 — install k3s

[The cluster plan](../../docs/plans/swarm/phase-2-k3s-flux-secrets.md) Phase 2's first item: installs k3s on one node that
Phase 1 already built — as a **server** that forms the cluster's embedded etcd
or joins an existing one, or as an **agent** (worker) that joins without ever
becoming an etcd member.

### Order of operations

1. Node 1 first, `role: cluster-init`. This forms the single-node embedded
   etcd cluster.
2. Node 2 next, `role: join`, `join_server` = node 1's LAN address.
3. Any number of workers after that, `role: agent`, `join_server` = the LAN
   address of any server that is up. Order among them doesn't matter, and an
   agent joining or leaving is a scheduling event rather than a raft one.

Running node 2 before node 1 exists fails preflight: the workflow checks
`join_server:6443` answers before it ever touches the node being installed.

> Two-node embedded etcd has *worse* availability than one node (tolerates
> zero losses, not one). [The cluster plan](../../docs/plans/swarm/phase-2-k3s-flux-secrets.md) calls this build window explicitly
> non-production — the third server doesn't rejoin until Phase 7, when the
> current prod box is rebuilt as a node.

### Servers and agents

Quorum is a property of the etcd members, not of the machine count: three
servers give this cluster a quorum of two, which survives losing one. A fourth
*server* changes that arithmetic — four members still need three, so it buys
no extra tolerance and adds a machine that can fail. A fourth *agent* changes
nothing about it. Everything past the third node should be an agent unless
there is a reason for it to vote.

An agent is a **normal, schedulable node** — not tainted, nothing has to opt
into it. It just runs no control plane: no apiserver, no etcd, `<none>` under
`ROLES`.

Four things differ from a server install, and every one of them is a way to
get an install that looks clean and is wrong:

| | Server | Agent |
|---|---|---|
| systemd unit | `k3s.service`, `k3s-uninstall.sh` | `k3s-agent.service`, `k3s-agent-uninstall.sh` |
| `/etc/rancher/k3s/config.yaml` | written | **removed**, never written — see below |
| Cluster checks in Verify | asked of the node itself | asked of `join_server` over SSH |
| etcd `:2381` probe | asserted | skipped — there is no etcd |

The config.yaml row is the sharp one. `k3s agent` *does* read that file, but
k3s only filters the keys it finds there against the **server** command's
flags — [`pkg/configfilearg`](https://github.com/k3s-io/k3s/blob/master/pkg/configfilearg/defaultparser.go)'s
`ValidFlags` has no `agent` entry, and `stripInvalidFlags` returns the list
untouched for any command that has none. So `etcd-expose-metrics` is handed to
the agent CLI verbatim, and the unit dies at start on `flag provided but not
defined`. An agent therefore gets **no** config.yaml, and one left behind by
an earlier server install on the same node is removed rather than inherited.

A node is one role or the other. Both units claim `/var/lib/rancher/k3s` and
the same kubelet, so a dispatch that would install the second over the first
is refused with the uninstall command to run if the role change is deliberate.

### Removing a node

**Actions → *Remove: node from the cluster* → Run workflow** does the whole
job: cordons and drains the node, uninstalls k3s on the guest if it still
answers SSH, stops its VM and clears its `Aerie-VMConsoleLog` scheduled task
on the Hyper-V host that owns it, deletes its `node` and `nodes.longhorn.io`
objects, and verifies both are gone.
[`Remove-K3sNode.ps1`](Remove-K3sNode.ps1) is idempotent at every stage and
the workflow's `preflight_only` defaults to `true`, so a dispatch against the
wrong node name costs nothing. A node whose `Ready` condition is still `True`
is refused unless `even_if_ready` is set — removing one that still answers
skips the chance to drain it cleanly.

By hand, for when the runner can't reach the cluster — a fallback, the same
way [`provision-1-install-k3s.yml:12`](../../.github/workflows/provision-1-install-k3s.yml)
describes its own manual path, not an equally-valid alternative:

1. Cordon and drain the node, then stop its VM:
   ```sh
   sudo k3s kubectl cordon <node-name>
   sudo k3s kubectl drain <node-name> --ignore-daemonsets --delete-emptydir-data
   ```
   then, from the Hyper-V host:
   ```powershell
   Stop-VM -Name <vm-name>
   ```
2. Only if the guest boots once more, inside it:
   ```sh
   sudo /usr/local/bin/k3s-agent-uninstall.sh
   ```
   That is the *agent's* uninstaller, not `k3s-uninstall.sh` — the path and
   name an agent's install writes, confirmed at
   [`Install-K3sNode.ps1:259`](Install-K3sNode.ps1). Running the server's
   uninstaller against an agent, or the reverse, is exactly the mistake the
   "Servers and agents" table above exists to prevent.
3. From a server, in order:
   ```sh
   sudo k3s kubectl delete node <node-name>
   sudo k3s kubectl -n longhorn-system delete nodes.longhorn.io <node-name>
   ```
   The second command's object is the one
   [`Add-BulkDisk.ps1:340`](Add-BulkDisk.ps1) reads
   (`sudo k3s kubectl -n longhorn-system get nodes.longhorn.io $hostname -o
   json`) to find the node's Longhorn disk state in the first place.

Two `kubectl delete`s against a cluster about to have one fewer node once sat
below the bar [`scripts/hyperv/README.md`](../hyperv/README.md)'s own "Still
manual" section sets for scripting something — that bar hasn't moved, but a
node that is never coming back pages until somebody types those commands into
a server, and across three asks nobody did.
[`Remove-K3sNode.ps1`](Remove-K3sNode.ps1) is that script, carrying the
quorum and readiness guards a hand-typed session has none of.

**Done:** three nodes, all `Ready`, and no fourth in either `kubectl get
nodes` or `kubectl get nodes.longhorn.io -n longhorn-system`.

### Node labels

`node_labels` takes a comma-separated list of `key=value`, e.g.
`aerie.family/gpu=none,aerie.family/storage=none`. **Placement
rules should key off these rather than off a node name** — a name says which
machine it is, a label says what it can do, and only the second survives the
machine being replaced. A GPU node later needs no redesign, just
`aerie.family/gpu=<model>` and a `nodeSelector` that was already asking for a
capability.

Labels are passed to the install as `--node-label` *and* reconciled against
the live Node object afterwards, because `--node-label` alone lands only at
registration: kubelet writes those labels when it first creates the Node and
never revisits them, so re-dispatching to change one would otherwise report
success having changed nothing. Labels named here are added or overwritten;
nothing is removed, since kubelet, k3s and Longhorn all write their own onto
the same object.

Use a prefix of your own. Most `kubernetes.io/` and `k8s.io/` keys are refused
to a self-registering kubelet by the NodeRestriction admission plugin, which
fails the node's *registration* — an install that ends at "timed out waiting
for Ready" with the reason only in the node's journal.

### One-time setup

| Name | Kind | What |
|---|---|---|
| `K3S_CLUSTER_TOKEN` | repository secret | Generate once with `openssl rand -hex 32` *before* installing node 1. Identical across every node in the cluster, agents included — store it like the SSH keys, never in git. Rotating it means reinstalling every node. |
| `NODE_SSH_PRIVATE_KEY` | repository secret | Already set for [`provision-0-new-node.yml`](../../.github/workflows/provision-0-new-node.yml) — the same keypair Phase 1 baked into the node's `authorized_keys`. |

Nothing else to set: the k3s version is **not** a variable. It's pinned in
[`scripts/versions.json`](../versions.json) and read from the checkout the run
was dispatched from, so the version is a property of the commit rather than of
the repository's settings — a node rebuilt from an old tag gets that tag's k3s.
Bump it in a commit; **never** point it at the latest/stable channel, for the
reason [the cluster plan](../../docs/plans/swarm/phase-2-k3s-flux-secrets.md) Phase 2 gives. To try a bump before merging, dispatch the
workflow from its branch.

### What a run actually does

1. **Preflight.** Resolves the SSH key, confirms the OpenSSH client is on the
   runner, confirms the node answers port 22, and — for `role: join` and
   `role: agent` — that `join_server` answers. Cheap failures before an
   install that downloads a binary and starts etcd.
1a. **Join preflight.** Checks that `join_server` answers 6443 (apiserver)
   and 10250 (kubelet) from the runner, plus 2379-2380 (etcd client/peer)
   for `role: join` — an agent never speaks etcd, so requiring those ports
   of it would fail an install for a reason that couldn't affect it — plus
   22 for `role: agent`, which Verify uses to ask the server about the
   agent. Only proves those ports answer from the runner, not from the
   joining node itself — but a miss here is almost always a typo'd
   `join_server` or a firewalled node 1, worth catching before the remote
   install starts. UDP 8472 (flannel VXLAN) isn't checked; see "Still
   manual" below.
2. **Inspect.** Checks whether this node's unit is already active. If so, the
   install is skipped (safe to rerun this workflow) unless `reinstall` is
   checked, which runs the node's own uninstall script first. Both units are
   probed either way: finding the *other* role running stops the run rather
   than installing over it.
2a. **Node configuration.** Reconciles the four settings below (three on an
   agent — config.yaml is server-only), before k3s ever starts on a fresh
   node. Idempotent — a re-run against a node that already has them reports
   nothing changed, and k3s is restarted only
   when one of the two files k3s reads *at start* actually changed.
3. **Install.** Downloads the pinned install script to `/tmp/k3s-install.sh`
   on the node and runs it via `sudo env INSTALL_K3S_VERSION=... sh
   /tmp/k3s-install.sh server [--cluster-init | --server https://<node1>:6443]
   --disable servicelb --token ...` — `sudo env`, not a bare `sudo VAR=val`
   prefix, because most sudoers policies reset the environment before exec
   and would otherwise silently drop the version pin. `role: agent` runs
   `agent --server https://<server>:6443 --token ...` instead, with no
   `--disable servicelb`: that is a server flag, and an agent handed one
   fails the same way an inherited config.yaml does. Any `node_labels` are
   appended as `--node-label`.
4. **Verify.** Polls until the unit is active and the node's own name shows
   `Ready` in `k3s kubectl get nodes` — asked of the node itself for a
   server, of `join_server` for an agent, which has no kubeconfig of its own.
   Checks `vm.max_map_count`, etcd's `:2381` (servers only) and the image-GC
   thresholds the *running kubelet* resolved (asked of kubelet's own
   `/configz` through the apiserver, not of the file it was handed — a
   drop-in that is present and ignored is the failure this catches). For an
   agent it also asserts `ROLES` reads `<none>`, which is the one thing that
   tells a worker from a server at a glance. Reconciles `node_labels`,
   reports journald's size against its cap, then prints the full node list to
   the job summary.

### The four node settings it reconciles

Each is structural rather than an operator's preference, so none of them is a
workflow input — the value lives in
[`Install-K3sNode.ps1`](Install-K3sNode.ps1) beside the reasoning for it. An
agent reconciles three of the four; the second row is server-only.

| Setting | File on the node | Why | Restart |
|---|---|---|---|
| `vm.max_map_count=262144` | `/etc/sysctl.d/60-aerie-opensearch.conf` | OpenSearch refuses to start below it ([the cluster plan](../../docs/plans/swarm/phase-6-observability.md) 6b.1) | applied live, none needed |
| `etcd-expose-metrics: true` | `/etc/rancher/k3s/config.yaml` | without it the quorum alert has nothing to evaluate (6b.1). **Servers only** — see "Servers and agents" above | k3s, if it changed |
| image GC at `70`/`55` | `/var/lib/rancher/k3s/agent/etc/kubelet.conf.d/50-aerie-image-gc.conf` | kubelet's own 85/80 makes the first image GC of a node's life happen under pressure — see below | k3s, if it changed |
| `SystemMaxUse=512M` | `/etc/systemd/journald.conf.d/60-aerie-journal-cap.conf` | journald's default ceiling scales with the disk (10% capped at 4G), so a bigger OS disk raises it rather than bounding it — see below | journald only, restarted and vacuumed in place |

**Why these two exist at all.** A node's root filesystem was found filling at
4-5 percentage points a day, and of 25 GB used, containerd was 20-21 GB (15 GB
of overlayfs snapshots, 5.6 GB of content) against under 2 GB for the OS, k3s
and etcd combined. 124 images on a node, and the mechanism visible in them: one
first-party image carried **five tags of the same 174 MB layer set, one per CI
build, none ever removed**. Journald was a further 1.3-1.9 GB, uncapped.

So a bigger disk fixes neither leak — it buys about three weeks. The disk needs
a ceiling that is not "85% of whatever the disk happens to be", and the cheapest
correct ceiling is kubelet's own, moved down: at 70/55 on a 100 GB disk a node
trims itself at 70 GB against a ~32 GB projected steady state, routinely and
with no eviction risk, instead of emergency-trimming at 85% of 32 GB. **What
70/55 buys is that GC stops being the same event as pressure.** Measured while
building it: kubelet's defaults really are 85/80, but k3s's hard eviction
threshold is `imagefs.available: 5%` / `nodefs.available: 5%` rather than the
10% assumed — the node has more room before eviction than that, and the case is
unchanged either way.

The image-tag leak itself is *bounded* by this, not fixed. If image
accumulation ever becomes the binding constraint again, the thing to change is
the retention of per-build tags, not these thresholds.

Two things worth knowing about that third row. It is a **kubelet config
drop-in**, not the `kubelet-arg: image-gc-high-threshold=…` the plan sketched:
those flags have been deprecated since Kubernetes 1.15, and k3s already runs
kubelet with `--config-dir` pointed at that directory, so the drop-in is the
supported spelling of the same setting on a mechanism these nodes already use.
And the directory is k3s's — it rewrites `00-k3s-defaults.conf` there on every
start and leaves everything else alone, k3s's own documentation calling a
drop-in placed there the recommended way to change a kubelet default. Kubelet
merges them in lexical order, and `50-` lands after every prefix k3s reserves
for itself (`00-` for the defaults, `10-`/`20-` for copies of a kubelet config
passed on the command line).

The journald file is written **byte-identically** by
[`cloud-init/user-data.tmpl.yaml`](../hyperv/cloud-init/user-data.tmpl.yaml) on
nodes built after that plan, so a new node is capped from its first boot and its
first Provision 1 run finds the file already matching. Change one, change the
other.

The journald file also needs more than writing on a node that already exists,
which is why the script writes, then `systemctl restart systemd-journald`, then
`journalctl --vacuum-size=512M`. journald reads its configuration at start and
only enforces `SystemMaxUse` when it next rotates — without the vacuum the
existing journals sit there until something else triggers rotation, which is the
difference between a node that matches the file today and one that matches it
eventually. A node built from cloud-init needs none of that: the `power_state`
reboot at the end of first boot means journald reads the drop-in on the way back
up, before there is anything to trim.

> **Rolling these out to nodes that already exist:** dispatch this workflow once
> per node with the node's existing `role`/`join_server`, one node at a time,
> waiting for every node to show `Ready` in between. The image-GC change
> restarts k3s, which takes that node's etcd member down for the length of the
> restart; three members survive one. Nothing here needs a maintenance window.

### Still manual

- **UDP 8472 (flannel VXLAN)** isn't checked by the join preflight — a TCP
  connect can't meaningfully probe a connectionless port. The TCP ports
  (6443, 2379-2380, 10250) are checked; see "Order of operations" above.
  Debian/Ubuntu cloud images ship with no firewall active, so this has stayed
  a non-issue in practice — [the cluster plan](../../docs/plans/swarm/phase-2-k3s-flux-secrets.md) flags it as worth revisiting only
  if that default ever changes.
- **Generating `K3S_CLUSTER_TOKEN`** — a one-time secret-bootstrap action,
  same tier as `NODE_SSH_PRIVATE_KEY` and Phase 0's `RESTIC_PASSWORD`.

### What comes after

Both remaining Phase 2 steps are scripted, in the same dispatch-a-workflow
shape as this one:

- [`scripts/secrets/`](../secrets/) — **Provision 2: Seed secrets**. Pushes this
  installation's secrets into the parameter store and plants the ESO bootstrap
  Secret. (Replaces the `age-keygen` / SOPS step the plan originally called for
  — no secret bytes in git, encrypted or otherwise. See
  [`docs/ethos.md`](../../docs/ethos.md).)
- [`scripts/flux/`](../flux/) — **Provision 3: Bootstrap Flux**. After it, the
  cluster changes by commit rather than by command.

## Provision 4 — cluster configuration

[The cluster plan](../../docs/plans/swarm/phase-3-platform-services.md) Phase 3b's first step: plants this installation's operator
values in the cluster as the `aerie-cluster-config` ConfigMap in
`flux-system`, which every Kustomization under [`deploy/`](../../deploy/) then
reads through `postBuild.substituteFrom`.

### Why this exists

Flux reconciles from git, and [`docs/ethos.md`](../../docs/ethos.md) keeps
per-installation values out of git. Phases 0–2 passed `${DOMAIN}` and friends
as `vars.*` at deploy time, which a Flux-reconciled manifest has no
equivalent of — nothing in the original plan bridged that. This is the
bridge: the values arrive out of band, once, and the committed manifests stay
identical for every installation.

> **Run it before the first commit under `deploy/`.** A Kustomization whose
> substitution source is missing fails to reconcile rather than degrading
> gracefully, so planting the ConfigMap afterwards means watching the whole
> tree fail on a variable that was never going to be there yet.

### The seven variables

Seven repository **variables** — Settings → Secrets and variables → Actions →
*Variables*. Not secrets: an operator value isn't credential material, so it
stays unmasked and legible in run logs, and the job summary becomes a
readable record of what the cluster was configured with. (Reading a variable
through the secrets table doesn't error — it resolves to nothing — which is
why the script names the expected tab when a value comes back empty, and the
other tab when it finds the value there.)

| Variable | From | New in Phase 3? |
|---|---|---|
| `DOMAIN` | base domain | existing |
| `ACME_EMAIL` | Let's Encrypt account address | existing |
| `AWS_REGION` | region holding the `/aerie` SSM tree | existing |
| `INGRESS_VIP` | Phase 3a.2 — free address on the node subnet, outside the DHCP pool | **new** |
| `NODE_INTERFACE` | Phase 3a.3 — `ip -o -4 addr show scope global` on a node | **new** |
| `ROUTE53_HOSTED_ZONE_ID` | Phase 3a.4 — the `Z...` id alone, not `/hostedzone/Z...` | **new** |
| `LONGHORN_REPLICA_COUNT` | `2` during the two-node build window; Phase 7 raises it | **new** |

What each one is, what shape a valid value has, and which step first
substitutes it all live in [`cluster-config.json`](cluster-config.json) —
the same pointer-half-in-git split as
[`scripts/secrets/parameters.json`](../secrets/parameters.json). Add a key
there and nothing else: the workflow names no key. It hands the caller's
repository variables to the script as one JSON document, and the script looks
each key up by the `githubSource` the map gives it.

`cluster-config.json` carries only the platform's keys. Among them are the
webhook every alert goes to (`ALERT_WEBHOOK_URL`), the registry the platform's
own images are pulled from (`PLATFORM_IMAGE_REGISTRY`) and the SMB share the
backup mounts (`SHARE_HOST`, `SHARE_NAME`); every installation sets all four.
This installation's own keys — `IMMICH_POSTGRES_INSTANCES`, the media subpath
and the auth and admin flags — sit in the sibling `cluster-config.house.json`,
same shape. `Set-ClusterConfig.ps1` and every other reader go through
`scripts/lib/AerieOperatorMaps.ps1`, which merges the two; a stranger's
checkout, with no house file, reads the platform keys unchanged.

### Pointing the scripts at value files in another checkout

An installation whose value files live in a repository of their own does not
copy them beside the platform's. Every script that reads a map takes
`-HouseDirectory`: a directory holding `cluster-config.house.json` and/or
`parameters.house.json`. One name serves all of them, because three of them
read both maps.

```powershell
.\Set-ClusterConfig.ps1 -IPAddress <node> -SshPrivateKeyPath <key> -HouseDirectory ..\my-values
```

`Set-ClusterConfig.ps1`, `Sync-AerieSecrets.ps1`, `Test-ClusterPlatform.ps1`,
`Test-DataTier.ps1`, `Test-Backup.ps1`, `Invoke-DrRehearsal.ps1` and
`New-ExternalSecrets.ps1` all take it. A directory that does not exist is an
error, so a typo cannot quietly drop house keys; a directory without one of the
two files means that map has no house half; an explicit `-HousePath` that names
a missing file is an error too. With no `-HouseDirectory` the house file is the
sibling of the platform map, as it always was, and a checkout with neither reads
the platform map unchanged. (`New-ExternalSecrets.ps1` also keeps
`-HouseMapPath`, a single file; give it that or `-HouseDirectory`, not both.)

**The values document.** Provision 2 and 4 do not list keys in the workflow, so
a workflow called from an installation works for keys it has never heard of.
Each hands the caller's repository variables (Provision 2 also the secrets) to
the script as one JSON document, `-ValuesJson`:

```json
{"variables": {"NAME": "value"}, "secrets": {"NAME": "value"}}
```

built in the workflow as
``format('{{"variables":{0},"secrets":{1}}}', toJSON(vars), toJSON(secrets))``
(Provision 4: variables only — nothing in it is a secret). In a called
workflow `secrets` holds only what the caller passed. A caller in the same
organisation or enterprise passes `secrets: inherit`; one in another account
passes the platform's secrets by name and its own in `INSTALLATION_SECRETS_JSON`
(see "Calling these from your installation" above). The call is
in-process, so no value reaches a process list. A key is found by its
`githubSource` (else its `env`), in the table its `githubKind` names, ignoring
case; blank counts as unset; a key found in the other table is named in the
failure, which is what tells "not set" from "set on the wrong tab". Given a
document the environment is not read at all.

Running a script by hand is unchanged: pass no `-ValuesJson`, set each value as
the environment variable its map entry names, as the example above does.
`Set-ClusterConfig.ps1 -PreflightOnly -ValuesJson <document> -HouseDirectory
<directory>` is the way to check a house key resolves from a document without
touching the cluster.

**Check 3b.3 reads each layer's own source.** `Test-ClusterPlatform.ps1`
compares every layer to the GitRepository its own `spec.sourceRef` names — the
Kustomization's namespace if the reference gives none — not to one called
`flux-system`. Two sources at different revisions, every layer at its own,
passes; a layer behind its source fails and names both. A source that is not a
GitRepository, is not in the cluster, or has fetched nothing is a failure that
names the layer.

### What a run actually does (Provision 4)

1. **Preflight.** Parses the map, resolves the SSH key, confirms the node
   answers 22, and checks every required value is set *and* syntactically
   valid — case-sensitively, which PowerShell's `-match` is not. Rejecting a
   value here is the entire point of the `pattern` field: a hosted zone id
   with `/hostedzone/` still on the front is otherwise diagnosed at step
   3b.10 as what looks like an AWS permissions failure. Either the whole
   ConfigMap is written or none of it is.
2. **Inspect.** Confirms the apiserver answers, then checks the two values
   the node itself can settle: that `NODE_INTERFACE` exists (listing the
   node's real interfaces if it doesn't), and that `INGRESS_VIP` sits on that
   interface's subnet and isn't the node's own address. kube-vip's ARP mode
   answers for the VIP on that interface's layer 2, so an address outside it
   installs cleanly and simply never answers. Then it diffs the live
   ConfigMap and prints what would change.
3. **Apply.** One `kubectl apply` of the rendered ConfigMap, over the SSH
   channel's standard input.
4. **Verify.** Reads it back and asserts every key arrived with the value
   that was sent.

`preflight_only` runs 1 and 2 and stops — the useful thing to dispatch before
changing a value on a cluster that's already serving, since the diff is
printed without anything being applied.

### Changing a value later

Set the repository variable, dispatch again. That's the whole procedure —
**no commit**, which is the entire reason these live in a ConfigMap rather
than in the manifests, and what Phase 7 relies on to raise
`LONGHORN_REPLICA_COUNT` to `3`. The next reconciliation picks it up on its
own interval; to not wait:

```sh
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml \
  flux reconcile kustomization flux-system --with-source
```

Because every run applies the full key set, a key deleted from
`cluster-config.json` is also pruned from the cluster — the map stays the
whole truth rather than an append-only log. The run reports any such key
before it does it.

## Provision 5 — node storage

[The cluster plan](../../docs/plans/swarm/phase-3-platform-services.md) Phase 3b's second step, and the last one that runs **once per
node**: it prepares the Longhorn data disk Phase 1 attached and deliberately
left unformatted.

> **Run it before step 3b.11 installs Longhorn.** Longhorn's default data path
> is `/var/lib/longhorn` *on the root filesystem*, so a cluster that gets
> Longhorn first quietly fills every node's OS disk with replica data while the
> 200GB disk attached for exactly this purpose sits idle. The first symptom is a
> node under disk pressure, not a storage error.

Dispatch it once per node. Nothing it does is shared through etcd — a mounted
disk lives on one node's own filesystem — which is what puts it in the "once per
node" column with Provision 1 rather than with 2, 3 and 4.

### Finding the disk without naming it

The one thing this script will not do is take a device name. `/dev/sdb` is not
stable across reboots under Hyper-V, and a script that hardcodes it is one
disk-controller reorder away from formatting the wrong thing — which is also
why the `fstab` entry it writes is keyed by **UUID**. It identifies the disk
three ways instead, in descending order of certainty:

1. whatever is already mounted at `/var/lib/longhorn`;
2. otherwise, the device carrying the `longhorn` filesystem label — which
   survives a wiped fstab, a reordered controller, and a rebuilt OS disk;
3. otherwise, **the unpartitioned, empty disk of about `data_disk_gb`**.

Ambiguity is refused rather than resolved: two disks that could equally be it,
or two carrying the label, fails the run and names both. Two rules hold no
matter what, and `force` does **not** relax either — a disk with anything
mounted from it anywhere in its tree is never a candidate, and neither is the
one holding the root filesystem. `force` only allows wiping a disk that has a
partition table or a filesystem but is otherwise idle.

Before any of that, the node has to agree it is the node you named: the run
compares `vm_name` against the node's own hostname and stops on a mismatch,
since a wrong `ip_address` here means formatting a disk on the wrong machine.

### What a run actually does (Provision 5)

1. **Preflight.** Resolves the SSH key, confirms the OpenSSH client is on the
   runner, confirms the node answers port 22.
2. **Inspect.** One read-only probe collects the node's identity, its whole
   block-device tree, the current mount, `/etc/fstab`, and the package state.
   Everything below is decided from that one snapshot — eight round trips
   would be eight moments at which the node could change under a decision
   whose next action is `mkfs`. Prints the disk it picked and the plan.
3. **Packages.** `open-iscsi`, `nfs-common`, `cryptsetup`, then `systemctl
   enable --now iscsid`. These are *node* packages: Longhorn attaches volumes
   over iSCSI to the host, not into a container. `multipath-tools` is expected
   to be absent on a Debian cloud image; if it isn't, Longhorn's devices are
   blacklisted from `multipathd` rather than fought with — multipathd claiming
   them is the classic "volume stuck in Attaching" failure.
4. **Disk.** `mkfs.ext4 -m 0` (whole disk, no partition table), labelled
   `longhorn`, then an fstab entry keyed by UUID and the mount. Skipped
   entirely with `data_disk_gb: 0`.
5. **Verify.** `iscsid` and `iscsiadm` always; the mount, the generated systemd
   mount unit, the fstab entry, `findmnt --verify` and the capacity when there
   is a disk to have them — the state Longhorn will actually find at 3b.11 —
   checking that capacity is the disk that was asked for rather than the root
   filesystem.

`preflight_only` runs 1 and 2 and stops, printing which disk it would use and
what it would change. Re-running against a prepared node reports *nothing
needed changing* and means it: nothing is reformatted, remounted or rewritten.

### A node with no data disk (`data_disk_gb: 0`)

Run this against those too, and the reason is that steps 3 and 4 belong to
opposite sides of a Longhorn volume.

The **packages** are the *initiator*. They are how a volume attaches to
whatever node its pod happens to run on, so every node that may ever schedule
a stateful pod needs them — whether or not it stores a byte. The **disk** is
the *replica*, and only nodes that hold data need one.

`data_disk_gb: 0` asks for the first without the second: stages 1, 2, 3 and a
Verify that asserts `iscsid` is active and `iscsiadm` is on PATH, and nothing
on the node is formatted, mounted or written to `/etc/fstab`. `force` is
refused alongside it rather than ignored, since there is no disk for it to
widen.

Skipping it does not produce a node without Longhorn — it produces a node with
a **broken** one. `longhorn-manager` is a DaemonSet with no node selector, so
it lands there regardless and exits at startup with `failed to check
environment, please make sure you have iscsiadm/open-iscsi installed on the
host`. There is then no `nodes.longhorn.io` object for that node at all, which
also means no way to set `allowScheduling: false` on it.

One thing to do straight after such a run, in the same change window: set
`allowScheduling: false` on the node's `nodes.longhorn.io` object. It is
created the moment `longhorn-manager` registers, and it is created with
`allowScheduling` at its **default of `true`** — so a diskless node is briefly
a scheduling candidate before anyone tells it not to be.

### `nofail`, and the immutable mount point

The fstab entry is `defaults,nofail,x-systemd.device-timeout=30s`. Without
`nofail`, a missing or unreadable data disk stops the boot in emergency mode —
on a headless VM that is a node which is simply gone until someone opens
`vmconnect`. With it, the node boots, and the *empty directory underneath* the
mount is left `chattr +i` so nothing can quietly write Longhorn data to the OS
disk in the mount's absence. Longhorn fails loudly with `EPERM` instead, which
is the outcome worth engineering for. Mounting over an immutable directory is
unaffected — the flag governs writes through the inode, not the mount
namespace. One consequence: while something *is* mounted there, `lsattr` reads
the mounted filesystem's root rather than the directory underneath, so the
guard can't be inspected without unmounting.

The original `/etc/fstab` is copied to `/etc/fstab.aerie-orig` on the first run.

### Next

Everything after this is a commit under [`deploy/`](../../deploy/) — from here
the cluster changes by commit rather than by command.

## Provision 7 — the bulk disk

[The photos plan](../../docs/plans/immich.md) Phase 1, steps 1.2 and 1.3.
[`Add-BulkDisk.ps1`](Add-BulkDisk.ps1) is Provision 5's sibling and shares its
shape almost exactly — same SSH mechanics, same probe-once-then-decide
structure, same identify-the-disk-by-shape trick, same two hard rules. Three
things make it a separate script rather than a flag on that one, and each is
the reverse of something Provision 5 depends on:

| | Provision 5 | Provision 7 |
|---|---|---|
| When | **before** Longhorn exists | **after** the cluster is up, because its last stage patches a `node.longhorn.io` CR |
| Where | every node | **one** node — the node the operator attached the disk to |
| Filesystem | ext4 on the bare disk | ext4 on an **LVM** logical volume |

### Why LVM, when its sibling does without

Provision 5's disk is a fixed 200 GB VHDX that will never change size. This one
is sized against whatever free space the chosen host actually had — no host in
this cluster had a contiguous 2 TB — so growing it later must not mean
rebuilding it.

With `vg_bulk` holding one physical volume today, adding a second disk later is
`-ExtendVolumeGroup`: `pvcreate`, `vgextend`, `lvextend -l +100%FREE`,
`resize2fs`, all online, with the volume never detaching and Longhorn never
seeing the disk go away. Without LVM the same operation is: create a bigger
disk, copy a terabyte of replica data, re-register. One indirection buys a
growth path that never takes the library offline.

### The tag is the entire safety mechanism

The last stage patches the node's `node.longhorn.io` CR to add the disk with
`tags: ["bulk"]`, `allowScheduling: true` and `storageReserved: 0`. That tag is
not a label for humans. Longhorn schedules a replica onto any disk with
capacity, and a StorageClass naming no `diskSelector` matches every *untagged*
disk — so without the tag, a large empty disk is simply general capacity and
Prometheus and OpenSearch replicas land on it. Tagging takes it out of the
general pool, and only `longhorn-bulk`'s `diskSelector: "bulk"` can reach it.

The literal has to match
[`longhorn-storageclasses.yaml`](../../deploy/cluster/infrastructure/config/longhorn-storageclasses.yaml)'s.
Those two agreeing is the whole scheduling contract, and it is why the script
fixes the tag as a constant rather than taking it as a parameter.

The patch is a **JSON merge patch**, sent over standard input rather than in
the SSH command — `Invoke-NodeSsh` refuses a command containing a double quote,
because Windows PowerShell 5.1 does not escape one when it builds `ssh.exe`'s
command line and `ssh.exe`'s parser then strips it. A strategic merge patch is
not an option either: custom resources have no patch strategy, and a replace
would drop the chart's own `default-disk-<hex>` entry and every replica on the
node with it.

### No node name reaches the repo

Which node holds the disk is an input to the workflow and a fact about where
someone physically attached hardware. It is deliberately *not* a `PHOTOS_NODE`
variable, a `nodeSelector`, or a line in any manifest.
`longhorn-bulk`'s `dataLocality: strict-local` ties the volume to the node
holding its one replica and forces the consumer pod there *through the volume*,
so Kubernetes derives the placement from the tag rather than being told it.
[`docs/ethos.md`](../../docs/ethos.md) is why that distinction earns a storage
class parameter.

### The one manual step

Creating and attaching the VHDX, on the Hyper-V host that holds the node:

```powershell
New-VHD -Path D:\Aerie\aerie-node-N-bulk.vhdx -SizeBytes 1288490188800 -Dynamic
Add-VMHardDiskDrive -VMName aerie-node-N -Path D:\Aerie\aerie-node-N-bulk.vhdx -ControllerType SCSI
```

**Dynamic**, unlike the fixed 200 GB data disks, and sized *under* the drive's
free space rather than at it: a dynamic VHDX that grows to its maximum must not
be able to fill the volume it shares with that node's Longhorn data disk.
1288490188800 bytes is 1200 GiB, which is `-BulkDiskSizeGB`'s default.

Which host that is belongs in the operator's own runbook, not here.

### Re-running it

Idempotent, like every other script in this directory. A re-run finds the
volume group, reconciles the fstab entry, leaves the Longhorn CR alone if it
already matches, and verifies. An existing physical volume is never a
candidate disk even under `-Force` — it is either this script's own disk on a
re-run or someone else's data, and both answers mean "not this one".

`-PreflightOnly` inspects and prints the plan without touching anything, which
is the right first run.


## Verify — the Phase 3 gate

[The cluster plan](../../docs/plans/swarm/phase-3-platform-services.md) Phase 3b's last step. Steps 3b.1–3b.12 each carry an *Exit* line;
[`Test-ClusterPlatform.ps1`](Test-ClusterPlatform.ps1) asserts all of them in
one run and exits 0 or non-zero. "Phase 3 is done" should be something that
exits 0, not something remembered — and the same run is the smoke test after a
node rebuild, a restore, or before starting Phase 4.

**Read-only.** It writes nothing, to the cluster or to a node, so it is safe to
dispatch at any time and safe to re-run. That is also why its workflow is
*Verify: Cluster platform* rather than "Provision 6": every Provision workflow
changes something, and numbering a verification step into that sequence would
misdescribe it.

### It takes no repository variables

Everything it compares against comes from the cluster's own
`aerie-cluster-config` ConfigMap and from the two committed maps —
[`cluster-config.json`](cluster-config.json) and
[`parameters.json`](../secrets/parameters.json), each merged with its house
sibling if one exists. Add a key to the first, or a `kubernetes` block to the
second (platform or house), and this gate requires it without being edited.
The one input is `data_disk_gb`, which describes what Phase 1 attached and
must match what Provision 5 was given.

### Three properties that make it a gate

- **It does not stop at the first failure.** Every other script here throws
  immediately, correctly — their next action writes to a disk or to etcd. This
  one changes nothing, so it evaluates everything and prints one table. A gate
  that stops at the first failure costs one dispatch per problem.
- **A check it cannot evaluate is a failure, not a skip.** An absent object and
  an unreachable node both mean *not proven*, and an exit code that treats
  those as anything else can be satisfied by a cluster that is switched off.
- **Where a check is made from is part of the check.** The VIP answering,
  Traefik answering and the certificate being the production wildcard are all
  evaluated **from the runner, over the LAN** — a raw TLS handshake against
  `${INGRESS_VIP}:443` with `home.${DOMAIN}` as SNI, which is what
  `openssl s_client -servername` does and what no DNS record yet resolves. A
  node asked the same question can answer yes about its own loopback while
  every client on the LAN sees nothing, which is exactly the kube-vip failure
  3b.9 documents. Everything else is cluster state, read through
  `sudo k3s kubectl` on whichever server was named.

`3b.2`'s mount is checked on **every node the cluster reports**, not on the one
dispatched against — a mounted disk is not shared through etcd, so asking one
node has proven one third of the property.

### A roll-out in flight looks like a failure, so it is named as one

The gate takes one instantaneous sample. Push a commit and dispatch it a minute
later and `infra-config` reports
`DependencyNotReady: dependency 'flux-system/infra-controllers' revision is not
up to date` — which reads like a broken `dependsOn` and is nothing of the kind.
`Ready` is reported against whatever revision a layer last *applied*, while
`dependsOn` is enforced against the revision the *source* currently holds, so
the two disagree for as long as `infra-controllers` takes to roll the new
commit forward — up to its `timeout: 10m`, because `wait: true` holds it until
every HelmRelease under it is healthy.

The **Layers are at the committed revision** check exists to say which case it
is: it prints the GitRepository's revision and each layer's applied one, so a
lag is visible as a lag. It is still a failure — three Ready Kustomizations
pinned to last week's commit satisfy every other assertion in this file, and
"the cluster matches the tree" is what 3b.3 actually claims — but it is a
failure that clears by re-running once the roll-out lands, rather than one to
debug.

### The portability half

3b.13 also asks for the [portability
check](../../docs/plans/swarm/design.md#verification) over `deploy/`: the base domain, any
LAN address and the VIP should appear as `${...}` substitutions and nowhere
else. That splits in two, because the two halves need different things:

| Check | Where | Why there |
|---|---|---|
| No address literal anywhere under `deploy/` | [`ci.yml`](../../.github/workflows/ci.yml) | Needs no per-installation value, so it runs on every PR |
| Every `${TOKEN}` in the built output is a declared key | [`ci.yml`](../../.github/workflows/ci.yml) | Flux expands an undefined token to the empty string, so `${DOMIAN}` is not a failed reconciliation — it is an Ingress with no host |
| The base domain and VIP appear in no file under `deploy/cluster/` | this script | Needs the actual values, which [`docs/ethos.md`](../../docs/ethos.md) keeps out of the repository — the cluster's ConfigMap is the only place both halves exist at once. `deploy/cluster/` is the subtree Flux reconciles; `deploy/local/` is out because its `oci://` reference and image names are the product's publishing address, the same for every operator |

## Verify — the camera bring-up gate

[`Test-Cameras.ps1`](Test-Cameras.ps1), dispatched as *Verify: Cameras*. Not a
cluster-plan phase gate at all — camera bring-up
([`docs/camera-devices-architecture.md`](../../docs/camera-devices-architecture.md))
is a checklist, and this is the half of it a machine can answer.

That split is the point. Half of it needs a person: walking in front of a
camera, watching a modal open on a wall tablet, judging whether the feed feels
live. The other half is a set of yes/no facts about a cluster, and those get
re-asked whenever the chart changes. A green run also prints the things it did
*not* prove, because a green table is otherwise an invitation to believe
cameras are done.

**It takes no camera name.** A camera's address and credential
live in Aerie's database, set from the devices admin UI, and Aerie registers
each stream with go2rtc just before someone watches it. So this asks go2rtc
what it currently holds rather than reading a configuration file that no
longer exists.

**The check worth the whole script** is the one about argument order. go2rtc
persists a runtime `PUT /api/streams` to its *first* `-config` path and answers
**400** when that path is read-only — *while still registering the stream*. A
chart that mounts every config read-only therefore produces working video and a
steady stream of registration errors in Aerie's log, which is not a combination
anyone diagnoses quickly. The deployment puts a writable `emptyDir` first and
the ConfigMap second, which reads backwards, so this asserts it rather than
trusting it to survive the next edit — and asserts the volume is an `emptyDir`
besides, since a durable one would keep a stale copy of every camera password
on a node.

**The live-frame check is conditional, and that follows from the design.**
Registration is lazy, so an idle go2rtc holds no streams and "none registered"
means "nobody has watched a camera since this pod started" rather than "nothing
is configured". The gate cannot manufacture the missing viewer either:
registering a stream from here would put a camera password on a command line,
where any other user's `ps` can read it — the one thing `Invoke-NodeSsh` exists
to refuse. So it reports what it can see, and says plainly that the
pod-to-camera hop went unexercised. Open a camera in the admin UI and re-run to
get that proof, which is also the proof that pod egress to the LAN works at all.

### No stream source is ever printed

A go2rtc stream source is an RTSP URL with the camera's password in it, and
`GET /api/streams` returns those URLs verbatim. This script's output is a CI
run log, so that body is never rendered: it goes through a `python3` one-liner
on the node that prints the response's top-level keys and nothing else, so what
crosses the wire is stream *names*. Everything else is a byte count.
