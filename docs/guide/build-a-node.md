# Build a node

This page builds your first node on the YeetBox you prepared, and gets its
storage ready. When you finish, the node is a running virtual machine that
answers SSH, and its data disk is formatted and mounted at `/var/lib/longhorn`.
You do not install the cluster here. A later page does that.

Words such as YeetBox, node and runner are explained in
[Concepts](concepts.md).

Names in angle brackets, such as `<name>`, stand in for values this guide
cannot know. Wherever you see one, put your own.

## Before you begin

- Finish [Prepare a YeetBox](prepare-a-yeetbox.md), including its step 11, the
  preflight run. That run proved the YeetBox is ready. This page uses its
  runner label, its switch and its folders again.
- Have your worksheet from [Before you start](before-you-start.md) to hand. This
  page asks for a node name, a card address, a reserved address, a domain and a
  time server.
- Repeat the second half of this page, "Build the node", once for each node.
  Each YeetBox holds one node. The first half, "Set up once", you do once for
  the whole installation.

## How each step says what the writer did

Every step ends with a line that begins "Written from:". It says whether the
person who wrote the step ran it or only read about it. "Read, not run" means
the checks and the messages come from Aviary's own workflows, scripts and
README files, and nobody has yet seen their output on a Windows computer. If a
step's output differs from what the page says, trust your computer and fix the
page. A step the writer has run says "run on" and names the computer and the
date.

Every step on this page is "read, not run".

## What am I doing?

Set up once:

1. Make the SSH key pair, or keep the one you made already.
2. Set the values every build reads.
3. Decide on the optional values.

Build the node:

4. Choose the node's name, card address and reserved address.
5. Reserve the address on your router.
6. Dispatch `Provision 0` with `preflight_only` ticked.
7. Dispatch `Provision 0` for real.
8. Read the run summary.
9. Run `Verify: Node VM shape`.
10. Run `Provision 5: Node storage`.
11. Check the node over SSH.

## Set up once

### 1. Make the SSH key pair, or keep the one you made already

Every node trusts one SSH key pair. The public half goes into each node when
it is built. The private half lets your workflows reach the node afterwards.

If you made a pair in step 11 of [Prepare a YeetBox](prepare-a-yeetbox.md),
**keep it. Do not make a second.** Two pairs invite a variable and a secret
that hold halves of different keys, and a node that rejects you. Go to step 2.

If you did not, make one now, on any computer. Press Enter at each question to
accept the defaults:

```
ssh-keygen -t ed25519
```

It writes two files. `id_ed25519` is the private half and `id_ed25519.pub` is
the public half. Keep the private half to yourself and never paste it anywhere
but the secret in step 2.

You know it worked when both files exist, in the `.ssh` folder of your home
folder:

```powershell
Get-ChildItem ~\.ssh\id_ed25519*
```

Written from: read, not run.

### 2. Set the values every build reads

In your repository, open Settings, Secrets and variables, Actions. The page has
two tabs, **Variables** and **Secrets**, and a value on the wrong tab reads as
empty. [The values list](../values.md) names every value with its tab. These
four are the ones a node build needs:

| Name | Tab | What to put in it |
|---|---|---|
| `NODE_SSH_PUBLIC_KEY` | Variables | The whole contents of the `.pub` file. |
| `NTP_SERVER` | Variables | The address of the time server on your network, often the router. |
| `DOMAIN` | Variables | The domain you own, such as `example.com`. |
| `NODE_SSH_PRIVATE_KEY` | Secrets | The whole contents of the private key file, including its first and last lines. |

Step 11 of the Prepare page set the first two. Check that they are still
there, and add the other two.

`DOMAIN` is the one to look at twice. The workflow does not stop without it,
and the values list marks it required. Set it now. The node's guest uses it for
its full name, and every later page needs it.

`NODE_SSH_PRIVATE_KEY` is new here. Step 11 of the Prepare page left it out by
ticking `skip_wait`, because that run built nothing to test. This run builds a
node, so the workflow tests it, and the test needs the private key. What each
one is for is in its row of [the values list](../values.md): the three
variables are in its Variables table, and the secret is in its Secrets table.

You know it worked when the Variables tab lists the three variables and the
Secrets tab lists `NODE_SSH_PRIVATE_KEY`. GitHub does not show a secret's value
again, which is normal.

If you skip a value, the run stops at once and says so. These are the two
messages you meet first:

- `Repository variable <name> is not set.` Add that variable on the
  **Variables** tab. It names `NODE_SSH_PUBLIC_KEY` or `NTP_SERVER`.
- `Secret NODE_SSH_PRIVATE_KEY is not set, so the node can't be verified after
  boot.` Add the secret on the **Secrets** tab. Ticking `skip_wait` also gets
  past it, but then nothing proves the node works.

Written from: read, not run.

### 3. Decide on the optional values

Two optional pairs exist. You can leave both out of your first node and add
them later. A pair works only when both halves are set.

| Pair | Tab | With both set | Without them |
|---|---|---|---|
| `TAILSCALE_AUTH_KEY` and `TAILSCALE_ADVERTISE_ROUTES` | Secret, then Variable | The YeetBox joins your Tailscale network and shares your home range. | The Tailscale step is skipped. A key without the range fails the run. |
| `VM_LOG_SHIPPER_URL` and `VM_LOG_SHIPPER_TOKEN` | Variable, then Secret | The node sends its console log to a receiver you run. | The node is built and ships no console log. The run prints `Console log not shipped`. |

Aviary ships no log receiver. The README for the node scripts says what a
receiver is sent, in
[`scripts/hyperv/README.md`](../../scripts/hyperv/README.md#what-a-run-actually-does).
If you leave both pairs out, you lose nothing you need to finish this page.

You know it worked when you have decided, and written the decision on your
worksheet.

Written from: read, not run.

## Build the node

### 4. Choose the node's name, card address and reserved address

You need three things for each node:

- **A name**, such as `node-a`. It is also the name of the virtual machine and
  the name the guest calls itself. Use letters, digits and hyphens.
- **A card address**, which is a MAC address. A virtual machine has to be
  given one. Follow the `[host]-[vm]-[nic]` rule in
  [Before you start](before-you-start.md#what-do-i-need-on-my-network). The
  first card of the first virtual machine on the first YeetBox is
  `00-15-5D-01-01-01`. The rule is explained again, with the hyphen format the
  form expects, in
  [MAC addresses](../../scripts/hyperv/README.md#mac-addresses).
- **A reserved address**, on your network, that your router will always give to
  that card, such as `192.0.2.21`. It must be free and outside the range your
  router hands out by itself.

Write all three on your worksheet.

You know it worked when no other node, here or on another YeetBox, has the same
name, card address or reserved address.

Written from: read, not run.

### 5. Reserve the address on your router

Do this **before** the run. The node asks the router for an address while it
first starts up, and the reservation is what makes the address the one you
chose. The run checks the address afterwards, and stops if the wrong machine
answers.

The router's screens are the router's own, and this guide cannot show them.
Look for a page called "DHCP", "static leases" or "reservations". Add a
reservation that gives your reserved address to your card address, as you did
for the YeetBox itself in step 2 of
[Prepare a YeetBox](prepare-a-yeetbox.md). Some routers want the card address
with colons, as `00:15:5D:01:01:01`. It is the same number.

You know it worked when your router's list shows the card address and the
reserved address side by side. The node does not exist yet, so nothing answers
at that address, and that is right. The run refuses to start if something
already does.

Written from: read, not run.

### 6. Dispatch Provision 0 with `preflight_only` ticked

A preflight run checks that the YeetBox is ready, then stops without building
anything. It is quick. Do it first. A problem it finds costs you a minute here, and
a problem found late in a real run costs you the run.

In your repository, choose Actions, then **Provision 0: New node VM**, then Run
workflow. Fill in the form from the table in step 7. Tick `preflight_only`.
Leave `skip_wait` unticked this time.

You know it worked when the run goes green and the log of its **Provision
node** step ends with this line:

```
-PreflightOnly: stopping here without creating anything.
```

If it fails, the three failures at the end of this page are the likely causes.

Written from: read, not run.

### 7. Dispatch Provision 0 for real

Dispatch the same form again, with `preflight_only` unticked. Every other field
stays as it was.

The form has 20 fields. The table gives each one's default, and says what to
type.

| Field | Default | What to type |
|---|---|---|
| `host` | none | The runner label from step 8 of the Prepare page. It must match exactly. |
| `vm_name` | none | The node's name, from step 4. |
| `mac_address` | none | The card address, from step 4. |
| `expected_ip` | none | The reserved address, from step 4. |
| `memory_gb` | `16` | Memory for the node, in GB. Keep the default if the YeetBox can spare it. |
| `os_disk_gb` | `100` | The system disk, in GB. Keep the default. |
| `data_disk_gb` | `200` | The data disk, in GB. Keep the default, or use your own size. |
| `cpu_count` | `4` | The number of virtual processors. Keep the default. |
| `distro` | `Debian` | The Linux the node runs, Debian or Ubuntu. Keep the default. |
| `switch_name` | `ExternalSwitch` | The switch from step 5 of the Prepare page. Keep the default unless you named it otherwise. |
| `vm_storage_path` | `D:\aerie\VMs` | The folder for the node's files, from step 6 of the Prepare page. |
| `os_disk_path` | blank | Blank puts the system disk in `vm_storage_path`. Keep it blank for a first node. |
| `data_disk_path` | blank | Blank puts the data disk in `vm_storage_path`. Keep it blank for a first node. |
| `template_path` | `D:\aerie\vm-templates` | The folder for the golden image, from step 6 of the Prepare page. |
| `automatic_start_action` | `Start` | What Hyper-V does with the node when the YeetBox starts. Keep `Start`, so the node comes back after a restart. |
| `extra_packages` | blank | Extra software for the node to install, as a list separated by commas. Keep it blank. |
| `preflight_only` | unticked | Tick it for the check in step 6. Untick it here. |
| `recreate_vm` | unticked | **Deletes the node's disks.** If a node with this name or card address already exists, it stops it, removes it and builds again from nothing. Leave it unticked unless that is what you want. |
| `skip_wait` | unticked | Skips testing the node after it starts. It does not prove the reservation works, which is the most common mistake on a first node. Leave it unticked. |
| `skip_checksum_verification` | unticked | Skips checking the downloaded image against its maker's checksum. Leave it unticked. It is for a temporary problem on the maker's side. |

[Before you start](before-you-start.md#what-computer-do-i-need) says what room
the disks need on the YeetBox. Keep each default unless you know you need
another.

**A run takes a long time, and the reason is the disks.** Both disks are
fixed, so Hyper-V writes each of them out in full before the node starts. At
the defaults that is 100 GB and then 200 GB. The first run on a YeetBox also
builds the golden image. Nobody has measured a first run, so this page does not
guess a figure. The job is cut off at 80 minutes, and 45 of those are the
longest it waits for the node to come up. A run that reaches 80 minutes means
something hung. Your own run's `Elapsed` row, in the summary, is the figure to
expect next time.

You know it worked when the run goes green. Then read its summary, in step 8.

Written from: read, not run.

### 8. Read the run summary

Open the run in your repository's Actions tab. The page for the run has a
Summary. The workflow writes a heading there, `Node <name> provisioned`, and a
table under it:

| Row | What it tells you |
|---|---|
| Hyper-V host | The YeetBox that carries the node. |
| MAC | The card address you gave. |
| Address | The reserved address, if the run verified it. Otherwise `not verified`. |
| Distro | Debian or Ubuntu. |
| Resources | Memory, processors, and the two disk sizes. |
| Disks | Where the system and data disks are. Both say fixed. |
| Elapsed | How long this run took, in minutes. |

Below the table is a collapsed section called **Node report**. Open it to read
what the run saw inside the node: its name, its addresses, its disks and its
clock sources. A run made with `skip_wait` has no report. It says so instead.

**The break-glass console password is `password`, on every node the workflow
builds.** The workflow never passes one, and the form has no field for it. The
password works only at the Hyper-V console of the YeetBox, where you log in as
the user `aerie`. It never works over SSH, because SSH logins by password are
off. Its purpose is to let you in when a node never reaches the network.

You may not want every node to have the same one. Set another once the node is
up, in step 11: log in with `ssh aerie@<address>`, then run
`sudo passwd aerie`. Or build the node by hand with the `-ConsolePassword` option, as in
Flow A of [`scripts/hyperv/README.md`](../../scripts/hyperv/README.md#flow-a--on-the-host-fallback).

You know it worked when the heading reads `Node <name> provisioned`, the
Address row shows your reserved address, and the Elapsed row has a number.

Written from: read, not run.

### 9. Run Verify: Node VM shape

This check reads the node back from Hyper-V and checks it against Aviary's
rules: fixed disks, no checkpoints, memory that never changes, and the start
action you asked for. It also checks the root filesystem the guest actually
got. Nothing is changed.

Choose Actions, then **Verify: Node VM shape**, then Run workflow. It has nine
fields:

| Field | What to type |
|---|---|
| `host` | The runner label. It must be the YeetBox that carries the node. |
| `vm_name` | The node's name. |
| `ip_address` | The node's reserved address. Blank is allowed only with `skip_guest_checks`. |
| `os_disk_gb` | The same number you gave Provision 0. Default `100`. |
| `data_disk_gb` | The same number you gave Provision 0. Default `200`. |
| `memory_gb` | The same number you gave Provision 0. Default `16`. |
| `automatic_start_action` | The same choice you gave Provision 0. Default `Start`. |
| `template_path` | The same folder you gave Provision 0. |
| `skip_guest_checks` | Leave unticked. It drops the checks inside the node, for a node that is switched off on purpose. |

The sizes must repeat what Provision 0 got, because the check compares the node
with the numbers you type here. A number that differs fails the check even when
the node is fine.

You know it worked when the run's summary heading reads `Node VM shape - <name>
- passed`. A **WARN** row about the template's provenance is not a failure. It
means the template's history could not be fully read, or that the disk was made
by resizing. The disk checks above it are the proof.

Written from: read, not run.

### 10. Run Provision 5: Node storage

This step formats the node's data disk and mounts it at `/var/lib/longhorn`.
Do it now, before the cluster. Longhorn, the storage system the cluster uses,
keeps its data in `/var/lib/longhorn` by default, and on a new node that folder
sits on the system disk. A cluster given Longhorn first fills the system disk
while the data disk you made for it sits idle. The disaster-recovery steps in
[`docs/disaster-recovery.md`](../disaster-recovery.md) run this step before
k3s for the same reason.

Choose Actions, then **Provision 5: Node storage**, then Run workflow. It has
six fields:

| Field | What to type |
|---|---|
| `host` | The runner label. Any YeetBox's runner works here, because the run only needs to reach the node over SSH. |
| `vm_name` | The node's name. The run checks it against the node's own name before it touches a disk. |
| `ip_address` | The node's reserved address. |
| `data_disk_gb` | The same number you gave Provision 0. Default `200`. The run uses it to recognise the disk, not to pick one by name. |
| `force` | **Do not tick it.** It lets the run wipe a disk that already holds data. |
| `preflight_only` | Optional. Tick it to see which disk the run would use, and stop. |

The run finds the data disk by its size and shape, never by a device name,
because device names change between restarts.

You know it worked when the run goes green and its log has this line:

```
'<name>' storage is ready in <N> min.
```

above it, a `findmnt` line for `/var/lib/longhorn`, showing the disk, its
filesystem `ext4` and its size.

Written from: read, not run.

### 11. Check the node over SSH

From a computer that holds your private key, log in to the node as `aerie`.
Add `-i <path to private key>` if the key is not in the default place:

```
ssh aerie@<address>
```

Then, on the node, ask where `/var/lib/longhorn` comes from:

```
findmnt /var/lib/longhorn
```

You know it worked when you are logged in, and `findmnt` prints one row whose
`TARGET` is `/var/lib/longhorn` and whose `FSTYPE` is `ext4`. The node is built,
and its data disk is ready.

If you want a different break-glass password, now is the time: run
`sudo passwd aerie` on the node and type the new one twice.

Written from: read, not run.

## What if it fails?

The Troubleshooting section of
[`scripts/hyperv/README.md`](../../scripts/hyperv/README.md#troubleshooting)
covers what goes wrong while a node is built. Its entries are bold sentences,
not headings, so look for the bold words. These three are the ones a first run
meets:

1. **The preflight says the switch is Internal or Private.** The switch is not
   joined to a real network card. Make it again as step 5 of
   [Prepare a YeetBox](prepare-a-yeetbox.md) says. The entry to find begins
   "Preflight says the switch is Internal/Private."
2. **The run times out waiting for port 22, or says "Something answered but
   didn't identify as ...".** The reservation on the router does not match the
   card address you gave. Compare the two and fix the router. A run again
   resumes the half-built node by default. Tick `recreate_vm` only if you want
   it deleted and built again from nothing. The entries to find begin "Timed
   out waiting for port 22, or SSH rejects the key." and "Something answered
   but didn't identify as ...".
3. **`Permission denied (publickey)`.** The message does not mean what it
   seems to, so do not rotate keys first. The entry to find begins
   "`Permission denied (publickey)`." It lists four checks to work down, and
   starts with logging in at the console as `aerie` with the break-glass
   password from step 8.

## What next?

The next page is [Accounts and values](accounts-and-values.md), item 6 in the
[guide's list](README.md#the-pages-in-reading-order). It sets every other
value the cluster needs. When you want a second node, come back to "Build the
node" on this page and repeat it for that node, on its own YeetBox.
