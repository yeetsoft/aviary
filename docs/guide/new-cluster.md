# New cluster

This page brings up your cluster on the node you built, and opens its three
pages in a browser. When you finish, k3s runs on the node, Flux has applied
Aviary's layers to it, and you have `metrics.<domain>`, `logs.<domain>` and
`status.<domain>` open and signed in. You have also run the checks that say the
platform and the monitoring stack are healthy.

**Nobody has run this order from the first dispatch to the last.** Every step
below comes from reading Aviary's workflows, scripts and manifests, and nobody
has seen their output on a real cluster. Treat each "you know it worked" line as
what the files say should happen, and trust your own screen over this page.
Where the page says nobody has measured something, such as how long the layers
take, it does not guess a figure.

This page, and the guides before it, follow the order in the
[README](../../README.md#provisioning-in-order). Rebuilding after a disaster
uses the same order with one difference: `Provision 6` runs on a fresh
install, and on a recovery only when the cloud side is rebuilt. See
[Disaster recovery](../disaster-recovery.md#full-disaster-recovery).

Words such as node, cluster and layer are explained in
[Concepts](concepts.md).

Names in angle brackets, such as `<name>`, stand in for values this guide
cannot know. Wherever you see one, put your own. Examples use `example.com`
and `192.0.2.x`, which belong to no one.

## Before you begin

- Finish [Accounts and values](accounts-and-values.md), including its steps 11
  and 12. Every variable and secret the dispatches below read is set there. The
  Grafana token is still the word `placeholder`, and this page replaces it in
  step 9.
- Have your worksheet from [Before you start](before-you-start.md) to hand. It
  holds the floating address and the Hatch host.
- Have the node's name and reserved address from step 4 of
  [Build a node](build-a-node.md). This page calls the address `<address>`.
- Know the runner label from step 8 of
  [Prepare a YeetBox](prepare-a-yeetbox.md). Every form below asks for it as
  `host`. Any YeetBox's runner works for each of these dispatches, because they
  only need to reach the node over SSH.
- Have a computer on your home network. Steps 7 and 8 change the name records
  your network answers with, and step 12 opens the pages from it.

## How each step says what the writer did

Every step ends with a line that begins "Written from:". It says whether the
person who wrote the step ran it or only read about it. "Read, not run" means
the checks and the messages come from Aviary's own workflows, scripts and
manifests, and nobody has yet seen their output. If a step's output differs from
what the page says, trust your computer and fix the page.

Every step on this page is "read, not run". Nothing here ran a workflow, a
script or a gate.

## How many nodes each check needs

Three checks at the end of this page are gates. A gate runs a long list of
assertions and prints one table. Which gates a cluster can pass depends on how
many nodes it has. The counts below are read from the manifests and scripts,
and none of them was run.

| Gate | Smallest node count | What sets it |
|---|---|---|
| `Verify: Cluster platform` | 1 | `LONGHORN_REPLICA_COUNT` is `1`, which `cluster-config.json` allows from 1 to 3, and `longhorn.yaml` reads. The gate compares Longhorn's setting and its `longhorn` storage class to that value. Its checks of the `longhorn-r3` and `longhorn-r2` classes look only at the two numbers 3 and 2 written in their definitions, so they pass on any node count. It reads only the three layers `flux-system`, `infra-controllers` and `infra-config`. |
| `Verify: Observability` | 1 if it works, 3 if it does not. This page cannot say which. | OpenSearch runs as one server with no copies of its indexes, so it reports green on one node. This is `singleNode` with `number_of_replicas: 0` in `opensearch.yaml`. Grafana, Uptime Kuma and Alertmanager keep their data on `longhorn-r3` volumes, a class that always asks for three replicas: `numberOfReplicas: "3"` in `longhorn-storageclasses.yaml`. The file that defines it says a volume reads Degraded on fewer than three nodes, and calls that expected. Nothing in Aviary sets a Longhorn option for attaching a volume whose replicas cannot all be placed. Whether those three pods start on one node is unproven. |
| `Verify: Name resolution` | 3 | Its Hatch row needs Hatch's own `/health/live` to answer 200. Hatch's database is fixed at `instances: 3` in `hatch/database/cluster.yaml`, with each instance required on a different node, and `hatch.yaml` makes Hatch's other layers wait for it. On fewer than three nodes they never apply. The other three rows, `status.`, `logs.` and `metrics.`, pass on one node. |

**On one node, `Verify: Name resolution` ends with one failing row, the Hatch
one, and that is expected.** Read the three rows above it. If they pass, your
name records work. This agrees with the one-node notes in step 2 of
[Accounts and values](accounts-and-values.md#2-values-you-decide).

## What am I doing?

1. Dispatch `Provision 1`, to install k3s.
2. Check the Longhorn key pair and run `Provision 6` again, to verify it.
3. Dispatch `Provision 2`, to seed the secrets and plant the bootstrap Secret.
4. Dispatch `Provision 3`, to install Flux.
5. Dispatch `Provision 4`, to plant the cluster's configuration.
6. Wait for the layers to come up.
7. Make the name records on your home network.
8. Run `Verify: Name resolution`.
9. Make the Grafana token and run `Provision 2` again.
10. Run `Verify: Cluster platform`.
11. Run `Verify: Observability`.
12. Open the three pages and sign in.

Every dispatch is safe to run again with the same inputs. Each step says what
running it twice does.

## 1. Dispatch Provision 1

`Provision 1` installs k3s on the node and forms the cluster's first member. It
reads the shared cluster token from `K3S_CLUSTER_TOKEN` and the SSH key from
`NODE_SSH_PRIVATE_KEY`, both set in
[Accounts and values](accounts-and-values.md). It comes first because `Provision
2` and every dispatch after it talks to the cluster's apiserver, and none can
until k3s runs.

In your repository, choose Actions, then **Provision 1: Install k3s**, then Run
workflow. Fill in the form:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `vm_name` | The node's name, from step 4 of [Build a node](build-a-node.md). |
| `ip_address` | The node's reserved address. |
| `role` | `cluster-init`. This is the first node, which forms the cluster. |
| `join_server` | Leave it blank. It is for `join` and `agent` runs. |
| `node_labels` | Leave it blank. |
| `reinstall` | **Do not tick it.** It uninstalls k3s from the node first, then installs again. |
| `preflight_only` | Optional. Tick it to check that the runner can reach the node over SSH, and stop. |

You know it worked when the run goes green and its log ends with the node list,
which shows your node with `Ready` under `STATUS`, then a line like this one in
green:

```
'<name>' is running k3s <version> as a server in <N> min.
```

It is safe to run again. Where k3s already runs on the node, the install is
skipped and the run goes on to check the node. The log says what, if anything,
it changed. Leave `reinstall` unticked.

Written from: read, not run.

## 2. Check the Longhorn key pair and run Provision 6 again

[Accounts and values](accounts-and-values.md) already ran `Provision 6` and made
the Longhorn user's key, in its steps 4.7 and 4.8. That run could not check
Longhorn's and restic's own keys, because those keys did not exist yet. It
printed two lines that begin with SKIP. Now both exist, so a second run turns
the two SKIP lines into real checks. It changes nothing in AWS.

First check that the Longhorn key pair is set. These four names must be there:

| Name | Tab |
|---|---|
| [`LONGHORN_AWS_ACCESS_KEY_ID`](../values.md#LONGHORN_AWS_ACCESS_KEY_ID) | Variables |
| [`LONGHORN_AWS_SECRET_ACCESS_KEY`](../values.md#LONGHORN_AWS_SECRET_ACCESS_KEY) | Secrets |
| [`RESTIC_AWS_ACCESS_KEY_ID`](../values.md#RESTIC_AWS_ACCESS_KEY_ID) | Variables |
| [`RESTIC_AWS_SECRET_ACCESS_KEY`](../values.md#RESTIC_AWS_SECRET_ACCESS_KEY) | Secrets |

If you skipped step 4.8, make the Longhorn key now. In the console, open the
user `aerie-longhorn`, then Security credentials, then Create access key. Or run
this in one terminal you will close afterwards:

```
aws iam create-access-key --user-name aerie-longhorn --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
```

It prints the id and the secret once. Set the id and the secret under the two
`LONGHORN_` names above. The `aerie-longhorn` user exists because `Provision 6`
made it in step 4.7. If you did not run that step, go back and run it.

If you deleted the provisioner's access key after step 4.7, as that step
suggested, make a new one for `aerie-provisioner` and set it again under
[`PROVISION_AWS_ACCESS_KEY_ID`](../values.md#PROVISION_AWS_ACCESS_KEY_ID) and
[`PROVISION_AWS_SECRET_ACCESS_KEY`](../values.md#PROVISION_AWS_SECRET_ACCESS_KEY).
The workflow still reads that pair in this stage.

Then choose Actions, then **Provision 6: Backup AWS resources**, then Run
workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `longhorn_bucket` | The same Longhorn bucket name you gave in step 4.7. |
| `stage` | `verify-only`. It changes nothing and asserts the exit criteria. |
| `longhorn_user` | Keep the default, `aerie-longhorn`. |
| `restic_user` | Keep the default, `aerie-restic`. |
| `parameter_prefix` | Leave it blank. |

You know it worked when the run goes green, its log says
`Exit criteria met.`, and the two lines that began with SKIP in step
4.7 are not there. In their place are two checks that speak as `aerie-longhorn`
and as `aerie-restic`.

It is safe to run again, any number of times. `verify-only` writes nothing.

This comes before `Provision 2` on purpose. `Provision 2` seeds both keys into
the parameter tree, and a key that AWS refuses is cheaper to find here than in a
cluster that cannot read its own backup credential.

Written from: read, not run.

## 3. Dispatch Provision 2

`Provision 2` does two things. It writes every secret into AWS's parameter tree,
so the cluster can read them back. And it applies one Kubernetes Secret to the
node, the bootstrap Secret: the `aerie-eso` user's key, which is how the
cluster's secrets operator signs in to AWS the first time. The bootstrap half
needs the apiserver from step 1.

You ran this as a preflight in step 11 of
[Accounts and values](accounts-and-values.md). Now it writes.

Choose Actions, then **Provision 2: Seed secrets**, then Run workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `ip_address` | The node's reserved address. This is where the bootstrap Secret is applied. |
| `stage` | `both`. |
| `parameter_prefix` | Leave it blank. |
| `preflight_only` | Leave it unticked. |
| `values_from_caller` | Leave it unticked. |

You know it worked when the run goes green and its log has this line in green:

```
Secrets synced in <N> min.
```

The run's summary lists every parameter in a table, and ends with a line that
reads `ESO bootstrap Secret: applied`. The summary prints no secret values, by
design.

It is safe to run again. It writes each parameter's value again and applies the
same bootstrap Secret. Step 9 runs it again on purpose.

Written from: read, not run.

## 4. Dispatch Provision 3

`Provision 3` installs Flux on the node and points it at the repository this
workflow runs in. Flux is the program that reads the `deploy/cluster` folder of
that repository and makes the cluster match it. After this step, the cluster
changes when the repository does.

The repository is not typed into the form. The run takes it from the repository
you dispatch it in, so the cluster can only be pointed at your own. Your
repository is private, so the run needs the token you set as
[`FLUX_GITHUB_TOKEN`](../values.md#FLUX_GITHUB_TOKEN). With a public repository
it would clone without one.

Choose Actions, then **Provision 3: Bootstrap Flux**, then Run workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `ip_address` | The node's reserved address. |
| `path` | Keep the default, `deploy/cluster`. The folder must already exist on the branch. Nothing here makes it. |
| `branch` | Keep the default, `main`. |
| `preflight_only` | Optional. Tick it to check the node, the repository and the token, and stop. |

You know it worked when the run goes green and its log ends with these lines,
after a `flux check` and a table of every object Flux made:

```
Flux <version> is reconciling <owner>/<repository>:deploy/cluster in <N> min.

From here on, changes under deploy/cluster are applied by committing them - no more kubectl apply.
```

Nothing is committed by this run. The sync's settings live in the cluster, not
in git.

Flux starts at once and the layers begin to apply. Some will fail until step 5
plants the cluster's configuration, and Flux retries them, so do not stop here.

It is safe to run again. It points Flux at the same place and checks it. A newer
Flux version is installed only if Aviary's pinned version changed.

Written from: read, not run.

## 5. Dispatch Provision 4

`Provision 4` plants the cluster's configuration: one ConfigMap named
`aerie-cluster-config`, in the `flux-system` namespace. Your domain, your
floating address, your replica counts and the other values you set in
[Accounts and values](accounts-and-values.md) reach the layers through it. A
layer whose ConfigMap is missing fails to reconcile.

It comes after `Provision 3` because `flux-system` is the namespace `Provision 3`
creates, and the ConfigMap goes into it.

Choose Actions, then **Provision 4: Cluster configuration**, then Run workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `ip_address` | The node's reserved address. Once is enough, whichever server it names. |
| `preflight_only` | Leave it unticked this time. You ran it as a preflight in step 12 of [Accounts and values](accounts-and-values.md). |
| `values_from_caller` | Leave it unticked. |

This time the run's Inspect stage can reach a cluster, so it also checks
that `NODE_INTERFACE` exists on the node and that `INGRESS_VIP` sits on its
network. A wrong interface name or a floating address on another network stops
the run here.

You know it worked when the run goes green and its log has these lines, the
first of them in green:

```
Cluster configuration applied in <N> min.
aerie-cluster-config in flux-system: <N> key(s) - <the key names>
```

The second line is the run reading the ConfigMap back and checking every key. A
key that did not land fails the run.

It is safe to run again. It shows what changed and applies it, and an unchanged
value is left alone. If a value changed, the layers pick it up on their next
interval. To not wait, run this on the node, over SSH:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux reconcile kustomization flux-system --with-source
```

Written from: read, not run.

## 6. Wait for the layers

Flux applies the cluster in layers, one Kustomization each. A Kustomization is
one folder of the repository, with the order it applies after others. Most wait
for an earlier layer to be ready first. Nobody has timed a first bring-up, so
this page gives no figure. Look rather than guess.

**The order they come up in:**

1. `flux-system`, which is Flux itself and the folder it reads. It is there once
   step 4 is done.
2. `infra-controllers`, which installs the operators: the secrets operator,
   certificate manager, the floating-address program, Longhorn and the database
   operator, each as a HelmRelease. A HelmRelease is one installed chart. This
   layer waits for every release to be healthy, and its timeout is 15 minutes.
3. `infra-config`, which applies what those operators define: the connection to
   your secrets, the certificate issuers, the wildcard certificate and the
   storage classes. It can sit not ready while the wildcard certificate is
   issued, because Let's Encrypt checks your ownership of the domain by a record
   that the certificate manager writes into your domain's zone in Route 53.
4. In parallel, once `infra-config` is ready: `data-cluster`, `site-source`,
   `observability-controllers`, `observability-alert-token`, `hatch-database`
   and `tailscale`. Four of them have followers that wait for them in turn:
   `data-backup`, `site-config`, `observability-config`, and `hatch-migrate`
   then `hatch`.

**How to look.** Log in to the node and ask Flux:

```
ssh aerie@<address>
sudo k3s kubectl -n flux-system get kustomizations
sudo k3s kubectl get helmreleases -A
```

A layer is ready when its `READY` column says `True`. Run the commands again
every few minutes. A layer that says `False` with a message that mentions a
dependency is waiting for the one before it, which is normal. Read the earliest
layer in the order above that is not ready, and read its message.

**Layers that stay not ready, and why:**

- **`tailscale`** reports `SecretSyncError` on a Secret named `operator-oauth`.
  It waits for the Tailscale operator's client, which you make by hand, and it
  stays not ready for good if you do not use Tailscale. That is its job, and
  every other layer is unaffected. The Tailscale page says how to make the
  client: [Tailscale VPN architecture](../tailscale-vpn-architecture.md).
- **`hatch-database`, `hatch-migrate` and `hatch`**, on fewer than three nodes.
  Hatch's database needs three instances on three different nodes, and the
  other two layers wait for it. This is not on purpose, because the layers are
  not meant to wait for ever. It is expected on a small cluster, and it is the
  reason in the table near the top of this page.
- **`observability-alert-token`** is the reverse: it stays ready even when its
  ExternalSecrets report an error. It does not wait for the alert token or the
  heartbeat address, which are optional.

If `infra-config` stays not ready for a long while, look at the wildcard
certificate. The certificate is named `aerie-wildcard`, in `kube-system`:

```
sudo k3s kubectl -n kube-system describe certificate aerie-wildcard
sudo k3s kubectl get challenges -A
```

A challenge that sits `pending`, or reports `NoSuchHostedZone` or
`AccessDenied`, points at the zone id or the `aerie-cert-manager` user's policy,
which you set in step 4 of [Accounts and values](accounts-and-values.md). Fix
that and let it retry. Let's Encrypt allows only five certificates for the same
names in a week, so do not delete the certificate to force another try.

You know it worked when `infra-controllers` and `infra-config` say `True`, and
the layers in item 4 of the list say `True`, apart from the ones named above.
You do not have to wait for all of them. The two gates in steps 10 and 11 say
what they need.

Written from: read, not run. The order and the two layers that stay not ready come
from the files under `deploy/cluster/`. Nobody has watched a first bring-up.

## 7. Make the name records on your home network

The three pages have names, and your home network's own name server must send
those names to the cluster. They are LAN-only: you do not make a record in the
public zone of your domain, and the certificates do not need one.

Make four records on your router or your home name server. Each is an address
record, an "A record", that sends a name to your floating address from your
worksheet:

| Name | Points to |
|---|---|
| `status.<domain>` | The floating address, such as `192.0.2.30`. |
| `logs.<domain>` | The same address. |
| `metrics.<domain>` | The same address. |
| The Hatch host, such as `hatch.example.com` | The same address. |

The router's screens are the router's own, and this guide cannot show them.
Look for a page called "DNS", "local DNS", "host overrides" or "DNS resolver".

`Verify: Name resolution` is strict about them. Each name must resolve to exactly
the floating address. It fails if the name also has a second record, such as an
old one that points at a machine you replaced. It fails too if a hosts file on
the computer that runs the check names any of the four. A leftover hosts-file
line would make every other check pass while proving nothing about your name
server.

This page covers the home network only. Reaching the names from elsewhere, over
Tailscale, is outside it.

You know it worked when, from a computer on your home network, a lookup of each
name returns your floating address and nothing else. On Windows:

```powershell
Resolve-DnsName status.<domain>
```

On macOS or Linux, `dig +short status.<domain>` does the same. The next step
checks all four names for you.

Written from: read, not run. The strictness is read from the check's own header.

## 8. Run Verify: Name resolution

This gate checks, for each of the four names, three things: that the name
resolves to the floating address and no other, that a connection opened by name
reaches the floating address, and that the page answers. Nothing is changed.

Choose Actions, then **Verify: Name resolution**, then Run workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. The check runs on that YeetBox, so it asks that YeetBox's resolver, and the YeetBox must be on your home network. |
| `resolver` | Optional. A name server's address to ask directly, such as your router's. Blank uses the resolver the YeetBox is set up with. |

It takes its expectations from your repository variables `DOMAIN`, `INGRESS_VIP`
and `HATCH_HOST`, so it needs no node address.

You know it worked when the table at the end shows every row as a pass. On fewer
than three nodes it cannot, because of the Hatch row, as the table near the top
of this page says. On one or two nodes, you know it worked when the `status.`,
`logs.` and `metrics.` rows pass, and the only failing row is the Hatch one.

A row is only as good as the layer behind it. A failing `status.`, `logs.` or
`metrics.` row can be a name record that is wrong, or a layer from step 6 that is
not ready yet, so check both before you change a record.

It is safe to run again. It writes nothing.

Written from: read, not run.

## 9. The second pass: the Grafana token

Grafana writes notes onto its charts, and it needs a token to do that. You set
the word `placeholder` in step 10 of
[Accounts and values](accounts-and-values.md#10-the-grafana-token-a-placeholder-now),
because the token is made inside Grafana, and Grafana did not exist. It does
now.

1. Open `https://metrics.<domain>` in a browser on your home network. Sign in as
   `admin` with the password `password`. Step 12 says more about this login.
2. Open Administration, then Users and access, then Service accounts. Create a
   service account with the role **Editor**. Editor is the least role that can
   write notes onto charts.
3. Add a token to the service account. Copy it when Grafana shows it. Grafana
   shows it once.
4. On your repository's Secrets tab, replace the value of
   [`GRAFANA_ANNOTATIONS_TOKEN`](../values.md#GRAFANA_ANNOTATIONS_TOKEN) with the
   token.
5. Run `Provision 2` again, as in step 3, with one change: set `stage` to
   `parameters-only`. This writes the parameter tree and does not touch the
   bootstrap Secret, so `ip_address` can stay blank.

The cluster's copy of the token refreshes from the parameter tree every hour. Wait
for it, or force it. To force it, log in to the node and run this, which asks
the cluster's secrets operator to read the token again:

```
sudo k3s kubectl -n flux-system annotate externalsecret grafana-annotations force-sync=$(date +%s) --overwrite
```

Do this before step 11, because `Verify: Observability` checks that the Secret
exists and that the annotation path delivers.

You know it worked when the run of `Provision 2` is green and has the line
`Secrets synced in <N> min.`, and, on the node,
`sudo k3s kubectl -n flux-system get secret grafana-annotations` lists the
Secret.

It is safe to run again. Rotating the token later is the same steps: make a
second token, set it, run `Provision 2`, then delete the first token.

Written from: read, not run.

## 10. Run Verify: Cluster platform

This gate asserts the platform: Flux and its layers, the operators, the
certificates, the storage classes, the data disk mount, and that the floating
address answers on your network with the production wildcard certificate. It
reads the cluster and changes nothing.

Choose Actions, then **Verify: Cluster platform**, then Run workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. The YeetBox must have a route to your floating address. |
| `ip_address` | The node's reserved address. Any server works, because it reads cluster state. |
| `data_disk_gb` | The same number you gave `Provision 0`. Default `200`. It is how the gate tells the data disk from the system disk. |
| `values_from_caller` | Leave it unticked. |

You know it worked when the run ends with a table in which every row passes. A
**Warn** row does not fail the run. It says something is worth reading. The
platform gate passes on one node, as the table near the top of this page says.

**How to read a table that has failures in it.** Neither gate stops at the first
failure, so a table can hold many. A check the gate cannot prove counts as a
failure and not a skip, so a cluster that is switched off fails everything.
Read the `Detail` column of the failing rows, and fix the first cause. A
later failure is often the same cause seen again. Then run the gate again.

It is safe to run again. It writes nothing.

Written from: read, not run.

## 11. Run Verify: Observability

This gate asserts the monitoring stack: Prometheus, Alertmanager, OpenSearch and
its dashboards, Grafana, Uptime Kuma, the secrets each of them reads, the
scrape of every YeetBox on port 9182, and the Grafana annotation path from step
9. It reads the cluster and changes nothing.

Choose Actions, then **Verify: Observability**, then Run workflow:

| Field | What to type |
|---|---|
| `host` | The runner label. The YeetBox must have a route to your floating address. |
| `ip_address` | The node's reserved address. |

You know it worked when the table at the end shows every row as a pass.

Two things this gate checks are on the YeetBoxes and not in the cluster. Every
address in [`WINDOWS_EXPORTER_TARGETS`](../values.md#WINDOWS_EXPORTER_TARGETS)
must answer on port 9182 from inside a pod, which `Provision 0` set up on each
YeetBox, and each node needs its kernel setting `vm.max_map_count` raised, which
OpenSearch needs and `Provision 1` sets. A failing row in either case names the address or the node.

On fewer than three nodes this gate may not pass, for the reason in the table
near the top of this page. If its failing rows are the Grafana, Uptime Kuma or
Alertmanager ones, that reason is the likely cause. This page cannot prove it.

Read a table with failures as step 10 says.

It is safe to run again. It writes nothing.

Written from: read, not run.

## 12. Open the three pages

From a computer on your home network, open each page in a browser. The names
resolve only through your home network's own name server, and the certificates
are real, so the browser shows no warning.

| Page | Address | First sign-in |
|---|---|---|
| Charts | `https://metrics.<domain>` | Grafana asks for one. The user is `admin` and the password is `password`. |
| Logs | `https://logs.<domain>` | None. The page opens. |
| Uptime | `https://status.<domain>` | Uptime Kuma asks for one. The user is `admin` and the password is `changeme1`. |

You know it worked when all three pages open, and you are signed in to the two
that ask.

**These pages trust your home network.** The logins above are the same on every
Aviary cluster. They are committed on purpose and are known to anyone who reads
the repository. The logs page has no login, and it shows every pod's logs. Keep
all three on your home network. **Never make a public name record for any of
them.** Publishing one beyond the network, bridging an untrusted network onto
it, or giving VPN access to someone you do not fully trust, each means adding
real authentication first. The reasons are in
[Authentication and LAN trust](../monitoring-alerting-architecture.md#authentication-and-lan-trust).

You may want other passwords. Grafana's is changed in Grafana's own screens, and that is all it needs.
**Uptime Kuma's password lives in two places, and both must change.** Change it
in Kuma's own screens. Then change the `password` in
[`admin-secrets.yaml`](../../deploy/cluster/observability/controllers/admin-secrets.yaml)
in the same commit. The file's header says why: the cluster's own tooling signs
in to Kuma with that value on every pass, and it stops being able to if the two
disagree.

Written from: read, not run.

## What if it fails?

- **A run of `Provision 1` stops at SSH.** The runner cannot reach the node. Check
  the node's address and that it answers port 22. The key pair is the one you made
  in [Build a node](build-a-node.md).
- **`Provision 2` says `isn't answering on port 6443`.** There is no apiserver at
  that address. Run `Provision 1` first, against that node.
- **`Provision 3` fails when it clones.** The token is missing or wrong. Your
  repository is private, so set `FLUX_GITHUB_TOKEN` as in step 5 of
  [Accounts and values](accounts-and-values.md), with Contents: Read-only for
  that repository.
- **`Provision 4` stops in its Inspect stage.** Read the message. It names the
  interface it cannot find or the address that is not on the node's network, so
  correct `NODE_INTERFACE` or `INGRESS_VIP`, and run it again.
- **A layer stays not ready.** Read its message with
  `sudo k3s kubectl -n flux-system describe kustomization <name>`, and fix the
  earliest layer in step 6's order that is not ready.
- **A gate shows failures.** Read the `Detail` of each failing row, fix the first
  cause, and run the gate again, as step 10 says.

## What next?

Run the three gates this page did not, one at a time, as each of their areas
comes up:

- `Verify: Data tier`, which checks the database layer.
- `Verify: Backup`, which checks the backup path to AWS and to your file share,
  and creates one Job.
- `Verify: Hatch instance`, which checks your standalone Hatch. It needs three
  nodes, for the reason in the table near the top.

Each asks for `host` and `ip_address`, as `Verify: Observability` does.

The next page is [The outside address and the drill](outside-heartbeat.md), item 8
in the [guide's list](README.md#the-pages-in-reading-order).

Written from: this page was written by reading Aviary's workflows, scripts,
manifests and README files. No workflow, script or gate was run, so every
statement about what a run prints or does comes from reading.
