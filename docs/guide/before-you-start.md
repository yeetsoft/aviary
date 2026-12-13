# Before you start

This page lists everything the install will ask you for: a computer, some
settings on your network, a handful of accounts and a few names to choose. Get
them ready first. Then no later page stops to wait for you.

You do not need to touch a computer to read it. The last section is a
worksheet; print it or copy it somewhere and fill it in as you go.

Words such as YeetBox, node and cluster are explained in
[Concepts](concepts.md).

## What computer do I need?

You need at least one YeetBox. It must be:

- Running Windows 10 or Windows 11, in the Pro or Enterprise edition, or
  running Windows Server. It must be the 64-bit kind. The Home edition cannot
  run Hyper-V, so it cannot be a YeetBox. Microsoft's own list is on its
  [Install Hyper-V page](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/install-hyper-v).
- Switched on for virtualization in the firmware. Firmware is the software
  built into the computer that runs before Windows does; you reach its settings
  screen as the computer starts. The setting is often called "virtualization",
  "Intel VT-x" or "AMD-V".
- Connected to your network by one wired adapter. A wireless connection is not
  enough.
- Roomy enough for one node. Each YeetBox holds one node.

When you build a node, the Provision 0 workflow asks for its size. These are
the defaults it offers:

| What | Default |
|---|---|
| Memory | 16 GB |
| System disk | 100 GB |
| Data disk | 200 GB |
| Processors | 4 |

They are form fields, not rules. You can type other numbers when you dispatch
the workflow. The disk space the YeetBox needs is each disk you ask for, plus
2 GB to spare, plus 4 GB for the first golden image on that volume. A golden
image is the ready-made Linux disk that every node is copied from.

How many YeetBoxes? One is enough to start. Three give you a cluster that
survives losing one of them.

The next page after this one, [Prepare a YeetBox](prepare-a-yeetbox.md), turns Hyper-V on and runs
`scripts/runner/Test-HostReadiness.ps1`, a check that tells you whether the
computer is ready. You do not need to do either yet.

## What do I need on my network?

Your network is the one your router runs. You need:

- A router that can reserve an address for a network card. This is often
  called a DHCP reservation. DHCP is how a router hands out addresses
  automatically; a reservation tells it to always give the same address to one
  particular card.
- A fixed address for each YeetBox. A YeetBox's health is charted by its
  address, so the address must not change.
- One more address for the cluster's floating address, which Concepts
  describes. It must be on the same network as your nodes, outside the range
  your router hands out automatically, and not used by anything else.
- A way to add name records. A name record is a line that says "this name
  leads to that address". You will add three that all point at the floating
  address: `metrics.<domain>`, `logs.<domain>` and `status.<domain>`.
- The address of a time server. A node keeps its clock right by asking one. Your
  router is often a time server, and its address is the usual answer.

Every node gets its own network card address. This is the number printed on a
network card, and a virtual machine has to be given one. This guide uses a
simple rule, written as `[host]-[vm]-[nic]`: the number of the YeetBox, then the
number of the virtual machine on it, then the number of the card in it,
all after the prefix `00-15-5D`. As an example, the first card of the first
virtual machine on the second YeetBox is:

| Prefix | YeetBox | Virtual machine | Card | Result |
|---|---|---|---|---|
| `00-15-5D` | `02` | `01` | `01` | `00-15-5D-02-01-01` |

You give each of these addresses to your router as a reservation, before you
build the node.

## What accounts do I need?

Some of the platform's features use an outside service, and each service needs
an account you own. The table says what each is for, whether the install works
without it today, and which guide page sets it up.

| Account | What the platform uses it for | Works without it today? | Guide page |
|---|---|---|---|
| GitHub | Holds your copy of the repository, runs the workflows and stores the settings and secrets the install reads. | No | Your repository |
| Amazon Web Services, with a domain whose DNS is hosted in Route53 | Stores backups. Route53, the DNS service, proves you own your domain so the cluster can get its certificates. The standalone Hatch has a second Route53 zone of its own, and that zone may sit in a different AWS account. | No | Accounts and values |
| A Google sign-in client | Lets people sign in to the standalone Hatch with a Google account. | No | Accounts and values |
| A Windows file share | Holds the local copy of your backups. Every node must be able to reach it. | No | Accounts and values |
| A webhook that receives alerts | Receives a message when something needs your attention. A webhook is an address that accepts messages from other programs. If yours asks for no password or token, you need none. | No | Accounts and values |
| Tailscale | Lets you reach your home network from elsewhere. | Yes, it is optional | Accounts and values |

Three notes on the table:

- DNS is the system that turns a name into an address. A domain is the name
  you own, such as `example.com`. You must be able to manage its records in
  Route53.
- A Windows file share is a folder that other computers on your network can
  use, such as one on a network storage box. It is called an SMB share.
- Tailscale is the only row you can leave out. If you use it, you set two
  things together: an auth key and the range of addresses to share,
  `TAILSCALE_ADVERTISE_ROUTES`. A key without the range fails the step. With
  neither, the step is skipped.

The Google client and the second Route53 zone come with the standalone Hatch.
"No" in that row does not mean the Hatch is optional. An install that wants no
standalone Hatch still sets its values.

## What does the install cover?

The guide installs the whole platform: the monitoring pages, the database and
its backups, and the standalone Hatch. A smaller install does not exist yet. So
the accounts above are the accounts you need, not the ones you might.

## What costs money?

Some of these accounts cost money, and prices change. This guide states none.
Read each provider's own page before you sign up:

- GitHub: [github.com/pricing](https://github.com/pricing). This repository
  cannot say whether a free plan is enough.
- Amazon Web Services bills by use, mostly for stored backups and the DNS
  zone. See [Route53 pricing](https://aws.amazon.com/route53/pricing). The
  domain itself costs money to register, and the registrar sets that price.
- Google: [cloud.google.com](https://cloud.google.com). This repository cannot
  say whether a free plan is enough for a sign-in client.
- Tailscale: [tailscale.com/pricing](https://tailscale.com/pricing). This
  repository cannot say whether a free plan is enough.

The computer costs money too, and so does the electricity it uses.

## What should I decide first?

Decide these now and write them down. Later pages ask for each one, and several
must match across pages. The examples use `example.com` and `192.0.2.x`, which
are reserved for examples and belong to no one.

| Decide | What it is | Example |
|---|---|---|
| Node names | One name for each node | `node-a` |
| A network card address per node | Follows the `[host]-[vm]-[nic]` rule above | `00-15-5D-01-01-01` |
| A reserved address per node | The address your router always gives that card | `192.0.2.21` |
| A fixed address per YeetBox | The address of the Windows computer itself, which must not change | `192.0.2.11` |
| The floating address | `INGRESS_VIP`: free, on the nodes' network, outside the automatic range | `192.0.2.30` |
| The domain | `DOMAIN`: the name you own, with its records in Route53 | `example.com` |
| The three host names | `metrics.<domain>`, `logs.<domain>` and `status.<domain>`, all pointing at the floating address | `metrics.example.com` |
| The Hatch host | `HATCH_HOST`: the host name of the standalone Hatch. It is its own name and need not sit under your domain. | `hatch.example.com` |
| Three bucket names | `WAL_BUCKET`, `LONGHORN_BACKUP_BUCKET` and the bucket named in `RESTIC_S3_REPOSITORY`. They must be three different buckets. A bucket is a named store for files in Amazon's storage service. | `example-wal` |
| The region | `AWS_REGION`: the AWS region that holds your buckets | `us-east-1` |
| The time zone | `TZ`: an IANA zone id, the standard list of zone names | `America/New_York` |
| The time server | `NTP_SERVER`: the address of the time server on your network | `192.0.2.1` |

The names in capitals are the settings the later pages ask you to fill in.
"Accounts and values" lists every one.
