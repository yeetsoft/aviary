# What stays manual

This page lists, in one place, every step the automation leaves to you and
every account it needs from outside. Each row says why, and links to the guide
page that walks it. It states facts about the tree. It has no steps of its own.

Two things hold for the whole platform:

- **It installs whole or not at all.** There is no smaller install. Every
  account below is one you need, not one you might. The exceptions are marked
  in the third list.
- **A YeetBox runs Windows with Hyper-V.** Every node is a virtual machine on
  one. A computer that cannot run Hyper-V cannot be a YeetBox.
  [Before you start](before-you-start.md#what-computer-do-i-need) says what it
  must be.

## Has the whole order been run?

No. Nobody has yet run the fresh-install order from a bare computer to the
three pages open. Its parts have been run. The order as a whole has not. Many
guide pages say the same on their own "Written from" lines: read, not run.
This statement is true on the day the page is written. When someone runs the
order end to end, this section is the one to change.

## By hand on purpose

These stay manual because they cannot be anything else. The reason is given
with each.

| What | Why a person does it | Where it is walked |
|---|---|---|
| Enabling Hyper-V | It installs the hypervisor, rewrites the boot configuration and needs a restart. Scripted carelessly, it can leave the computer off the network. | [Prepare a YeetBox, step 4](prepare-a-yeetbox.md#4-enable-hyper-v) |
| Creating the external virtual switch | It binds to a physical network card, and the computer loses its network for a moment while it is made. Run from a remote session, a script would cut off its own session. So a person at the keyboard does it. | [Prepare a YeetBox, step 5](prepare-a-yeetbox.md#5-create-the-external-virtual-switch) |
| Installing Git for Windows | It must be there before a job starts, because the first step of every job needs it. No step inside a job can install it. | [Prepare a YeetBox, step 7](prepare-a-yeetbox.md#7-install-git-for-windows) |
| Registering the runner | GitHub's registration token can only be made by a signed-in person, and it must exist before a job can start. | [Prepare a YeetBox, step 8](prepare-a-yeetbox.md#8-register-the-github-actions-runner) |
| Minting a secret or an access key | It can only be printed once, by a person, at the moment it is made. This covers every one-time credential: the AWS access keys, the GitHub tokens, the Tailscale auth key, `K3S_CLUSTER_TOKEN`, `HATCH_SECRET_KEY` and `RESTIC_PASSWORD`. | [Accounts and values, step 3](accounts-and-values.md#3-secrets-you-mint), [step 4.8](accounts-and-values.md#48-make-the-remaining-access-keys), [step 5](accounts-and-values.md#5-github-tokens) and [step 9](accounts-and-values.md#9-tailscale-if-you-use-it) |

## By hand for now

These are gaps, not walls. A script could do each one, and none does yet. The
platform already does the same kind of work elsewhere, and the first row says
where.

| What | Why it is manual today | Where it is walked |
|---|---|---|
| Creating the IAM users, and the two buckets and the hosted zones no script makes | A script makes the Longhorn bucket and its user, the same way, so the rest is a gap. The policies are scripted. The users, buckets and zones are not. | [Accounts and values, step 4](accounts-and-values.md#4-amazon-web-services), [step 4.2](accounts-and-values.md#42-create-the-users) and [step 4.6](accounts-and-values.md#46-create-the-two-buckets-no-script-creates) |
| Repointing at a surviving server | `kubectl`, Flux and the provisioning workflows aim at one node's address. No floating address fronts the apiserver. If that node is lost, you aim at another by hand. Nothing is lost by it, because every server holds the cluster's state. | No guide step walks it yet. [The secrets design](../secrets-architecture.md#known-gap-no-vip-in-front-of-the-apiserver) states the gap. The workflows' `ip_address` field, in [New cluster, step 3](new-cluster.md#3-dispatch-provision-2), is the value you change. |
| The Grafana token and the second `Provision 2` pass | The token is made inside Grafana, and Grafana does not exist until the cluster runs. So you set a placeholder first, then replace it and run `Provision 2` again. | [Accounts and values, step 10](accounts-and-values.md#10-the-grafana-token-a-placeholder-now) and [New cluster, step 9](new-cluster.md#9-the-second-pass-the-grafana-token) |
| Deciding when to rotate a credential | Rotating is scripted: change the value and run the workflow again. Deciding that it is time is not. | [Accounts and values, step 4.8](accounts-and-values.md#48-make-the-remaining-access-keys) |

## Required from outside

These are accounts and equipment the platform does not provide. For each,
[Before you start](before-you-start.md#what-accounts-do-i-need) says what the
platform uses it for and whether the install works without it. This page does
not repeat that table.

| What | Why there is no alternative today | Where it is walked |
|---|---|---|
| GitHub | It holds your repository, runs the workflows and stores the settings and secrets. | [Your repository](your-repository.md) |
| Amazon Web Services, with a domain hosted in Route53 | No self-hosted secret store exists yet to stand in for it, and the certificates need the domain's DNS in Route53. | [Accounts and values, step 4](accounts-and-values.md#4-amazon-web-services) |
| A Google sign-in client | The standalone Hatch signs people in with a Google account. | [Accounts and values, step 6](accounts-and-values.md#6-the-google-sign-in-client) |
| A Windows file share (SMB) | It holds the local copy of your backups. | [Accounts and values, step 7](accounts-and-values.md#7-the-file-share) |
| A webhook that receives alerts | You bring your own. No particular product is required. | [Accounts and values, step 8](accounts-and-values.md#8-the-alert-webhook) |
| A service outside your home that listens for a call | It is optional. Only a service that runs elsewhere can notice that the whole cluster went quiet, so the cluster cannot do this for itself. No particular product is required. | [The outside address and the drill](outside-heartbeat.md) |
| Tailscale | This is a row you can leave out. | [Accounts and values, step 9](accounts-and-values.md#9-tailscale-if-you-use-it) |
| A router that can add a DHCP reservation and a name record | Every router has its own screens, and the platform has no way into them. You do it in your router's own interface. | [Prepare a YeetBox, step 2](prepare-a-yeetbox.md#2-reserve-an-address-for-the-computer-on-your-router) and [New cluster, step 7](new-cluster.md#7-make-the-name-records-on-your-home-network) |

## Where the scripts say the same

Each script folder keeps its own list of what it leaves to you. They are the
sources for the rows above, and they hold more detail than this page does.
This page does not copy them.

- [Hyper-V scripts: Still manual](../../scripts/hyperv/README.md#still-manual)
- [Runner scripts: What stays manual](../../scripts/runner/README.md#what-stays-manual)
- [Secrets scripts: Still manual](../../scripts/secrets/README.md#still-manual)
- [Flux scripts: Still manual](../../scripts/flux/README.md#still-manual)

## What next?

- If you have not started, read [Concepts](concepts.md), then
  [Before you start](before-you-start.md).
- Go back to the [guide's list of pages](README.md#the-pages-in-reading-order).

Written from: this page was written by reading the files its rows link to. No
workflow or script was run.
