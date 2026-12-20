# Tailscale VPN Architecture

## Summary

Aviary uses Tailscale in two parts, and both are optional. Each part has its
own tailnet, and the two do not meet.

| | The hosts' tailnet | The operator's tailnet |
|---|---|---|
| What joins | Each Hyper-V host, as a subnet router named `aerie-<host>`. It happens when `TAILSCALE_AUTH_KEY` and `TAILSCALE_ADVERTISE_ROUTES` are set | The Tailscale Kubernetes operator, which runs in the cluster. It happens when `TAILSCALE_OPERATOR_CLIENT_ID` and `TAILSCALE_OPERATOR_CLIENT_SECRET` are seeded |
| What you get | Your own network from outside: a remote device reaches `${INGRESS_VIP}`, and so every `*.${DOMAIN}` web app | Hatch as one machine you can share: the standalone Hatch ([`docs/hatch-instance.md`](hatch-instance.md)) in front of people who are not users of your network |
| Holds | The devices of the people you let reach your network, and one subnet router per host | The devices of whoever runs the installation, the operator, and the one machine it creates, `hatch` |
| Who is a user | The people you choose to give remote access to your network, and nobody else, ever | Whoever runs the installation |
| What it reaches | Your LAN, through the routers: the web apps on `${INGRESS_VIP}` and your network's resolver, and nothing else for a remote user | Hatch, and whatever the operator's own devices reach |
| Policy | [The hosts' tailnet policy](#the-hosts-tailnet-policy) | [The operator's tailnet policy](#the-operators-tailnet-policy) |

An installation may have either part, both or neither. Each absence is quiet:

- **No hosts' tailnet.** With `TAILSCALE_AUTH_KEY` and
  `TAILSCALE_ADVERTISE_ROUTES` both unset, Provision 0 skips its Tailscale step:
  it installs nothing and the job goes on. See
  [The Provision 0 step](#the-provision-0-step) for the other cases.
- **No operator's tailnet.** With the two operator values unseeded, Provision 2
  skips both `tailscale-operator/*` parameters with a note. The `tailscale`
  layer stays NotReady, with reason `SecretSyncError` on the `operator-oauth`
  secret, and holds nothing else up: every other layer is Ready. That is the
  layer doing what it is for, not a fault.

**Why two tailnets, when you share Hatch.** Tailscale shares one machine from a
tailnet into another person's own. The operator's tailnet exists so that the
machine you share, `hatch`, lives somewhere other than the tailnet that reaches
your network. Someone you share it with signs in to a tailnet of their own and
sees `hatch` beside their own devices. They are never a user of the hosts'
tailnet, so they see none of its routers, routes or devices. See
[Sharing Hatch](#sharing-hatch-one-machine-many-tailnets).

The hosts' tailnet is the whole of this page up to the policies: a subnet
router on each host, split DNS, the LAN behind them. It is installed and brought
up idempotently by
[`Connect-AerieTailscale.ps1`](../scripts/runner/Connect-AerieTailscale.ps1),
which [`provision-0-new-node.yml`](../.github/workflows/provision-0-new-node.yml)
calls on every dispatch and an operator can run by hand. The MSI is the
`Tailscale` dependency of
[`Install-RunnerDependencies.ps1`](../scripts/runner/Install-RunnerDependencies.ps1),
pinned and hash-checked in `scripts/versions.json`. It is the same "converge on
every run" pattern used for `windows_exporter`. DNS for `${DOMAIN}` is handled by
a tailnet-wide split-DNS nameserver entry that forwards to your network's
resolver, so nothing in Traefik, Route53 or your router has to change.

There is a subnet router on each host, not one for all of them: each advertises
the same LAN CIDR under its own Tailscale hostname (`aerie-<host>`), and
Tailscale supports more than one router for a given CIDR with automatic
failover. Losing one host does not cost remote access.

## Why on the hosts, and not in the cluster

The obvious instinct — run Tailscale as a workload alongside everything else —
is wrong here, for a reason that does not change: **a subnet
router belongs on a machine that owns the LAN interface.**

A pod's network namespace is the cluster's, not the LAN's. Subnet routing needs
the real host's routing table and physical NIC; from inside the cluster the best
a router could advertise is a cluster-internal CIDR that no remote client has any
use for. It would also make remote access depend on the cluster being up, which
inverts the thing remote access is for — the first reason to reach your network
from outside is usually that something in the cluster is unwell.

Each Hyper-V host is a machine that owns a LAN interface, and the hosts outlive
any cluster rebuild. That is the whole argument, and
it is written down in the workflow step itself. (The same constraint, one layer
down, is why `windows_exporter` is a native install rather than a container —
see [`docs/metrics-architecture.md`](metrics-architecture.md)'s "Windows Server
detour".)

**That rule is about subnet routers, and only about them.** There is exactly one
Tailscale client in the cluster, and it is not a router. It is the Tailscale
Kubernetes operator
([`deploy/cluster/tailscale/operator.yaml`](../deploy/cluster/tailscale/operator.yaml)),
and what it runs is a plain TCP proxy for one `Service`
([`hatch-service.yaml`](../deploy/cluster/tailscale/hatch-service.yaml)): a
machine named `hatch`, tagged `tag:hatch`, in the **operator's** tailnet. It
advertises no route and reaches no LAN. It may depend on the cluster being up
because what it serves is in the cluster: when the cluster is unwell, a
proxy to Hatch has nothing to proxy to, and nothing about reaching *your
network* has been made to depend on it. The hosts' tailnet, and remote access to
the LAN, stay on each host.

## Components

- **`tailscaled` / Tailscale Windows service** — runs natively on each Hyper-V
  host, installed via silent MSI by Provision 0. Set to Unattended Mode
  (`TS_UNATTENDEDMODE=always`) since these hosts never have an interactive
  desktop session to keep it alive.
- **Subnet routers** — each host advertises the LAN CIDR
  (`TAILSCALE_ADVERTISE_ROUTES`, e.g. `192.0.2.0/24`) via
  `tailscale up --advertise-routes=...`. Any tailnet device can then reach the
  whole LAN, including `${INGRESS_VIP}` and therefore every hostname on it.
  `TAILSCALE_ADVERTISE_ROUTES` is a per-site value: each site's own hosts
  advertise that site's own range.
- **Per-host tailnet names** — `--hostname=aerie-<host>`, from the workflow's
  own `host` input, so the devices are distinguishable in the admin
  console and one of them can be identified when a route needs approving.
- **`--accept-routes=false`** — these hosts advertise routes; they do not consume
  anyone else's. A subnet router that accepts routes can end up preferring a
  tailnet path to a LAN it is physically on.
- **Split DNS** — configured once in the [Tailscale admin console](https://login.tailscale.com/admin/dns)
  → DNS → Nameservers: a custom nameserver scoped to `${DOMAIN}`, pointing at
  your network's resolver, at its LAN address. That resolver already has a job
  on the LAN, and the tailnet reuses it: it answers `${DOMAIN}` and everything
  under it with `${INGRESS_VIP}`, and `${HATCH_HOST}` alone with the same
  address. Tailscale just forwards those names to it instead of the public
  resolver. Required because these subdomains have **no public DNS records at
  all**, deliberately; a tailnet client with no split DNS gets NXDOMAIN for
  `metrics.${DOMAIN}`.

  The entry is not limited to one. With more than one site (one cluster per
  site, as [the multi-site design](multi-site-architecture.md) recommends), the
  domain lists one nameserver per site, each pointing at that site's own
  resolver, and each resolver answers with that site's own ingress address.
  Two things are not covered. Whether Tailscale falls through to the next entry
  when one site's resolver cannot be reached was not run, so assume a client may
  need its nameserver list edited by a person. And a site whose network is up
  while its cluster is down is worse than an absent answer: its resolver still
  redirects every name under the domain to its ingress address, so the client
  gets a dead address, not no address. Nothing here detects that or routes
  around it.
- **A second, host-scoped entry for `${HATCH_HOST}`.** The standalone Hatch is
  not under `${DOMAIN}`, and a nameserver scoped to one domain forwards nothing
  for another — so it needs an entry of its own, pointing at the same
  resolver. Scoped to the host and **not** to the domain above it: forwarding the
  whole domain would send every name under it, public ones included, through your
  network's resolver, which has an answer for exactly one of them. The resolver
  answers `${HATCH_HOST}` alone, for the same reason — see
  [the host, and the three things that are different about
  it](hatch-instance.md#the-host-and-the-three-things-that-are-different-about-it).
- **Remote clients** — laptops/phones running the Tailscale app, logged into the
  same tailnet, with subnet-route acceptance on (default on most platforms;
  explicit `--accept-routes` needed on Linux).

```
[remote laptop/phone] --tailnet mesh--> [each Hyper-V host: tailscaled, subnet router]
                                              |
                                     advertises LAN CIDR
                                              |
                                        [LAN] -- your network's resolver
                                              |    (answers *.${DOMAIN} -> ${INGRESS_VIP})
                                     kube-vip VIP -> Traefik -> api / files / etc.
```

## The two policies

A tailnet's policy file is account state, like the split-DNS entries, so neither
policy can be applied from this repository. Both are written out here as worked
examples, because the page is where somebody looks in two years, and a policy
nobody can read the reasons for is one nobody dares edit. Values in
`<angle brackets>` are your installation's own: fill them in from the admin
console, your network's resolver and the repository's Actions variables, and
keep them out of anything committed.

### The hosts' tailnet policy

**Belongs to the hosts' tailnet.** It does three jobs: it says who the remote
users are, it approves each router's route the moment the router joins, and it
limits what a remote user can reach to your web apps and your network's
resolver.

```json
{
  "hosts": {
    "ingress-vip": "<INGRESS_VIP>/32",
    "network-dns": "<resolver LAN IP>/32",
  },
  "groups": {
    "group:remote-users": ["<each remote user's login>"],
  },
  "tagOwners": {
    "<router tag>": ["autogroup:admin"],
  },
  // New routers' routes are approved on join, with no click.
  "autoApprovers": {
    // One line per site. Each site's own routers advertise its own range.
    "routes": {
      "<first site's LAN CIDR>":  ["<router tag>"],
      "<second site's LAN CIDR>": ["<router tag>"],
    },
  },
  "grants": [
    // Admins reach everything, your network included.
    {"src": ["autogroup:admin"], "dst": ["*"], "ip": ["*"]},
    // Remote users reach the web apps and the resolver, and nothing else.
    {"src": ["group:remote-users"], "dst": ["ingress-vip"], "ip": ["tcp:443", "tcp:80"]},
    {"src": ["group:remote-users"], "dst": ["network-dns"], "ip": ["udp:53", "tcp:53"]},
  ],
  "tests": [
    {"src": "<one remote user's login>", "accept": ["ingress-vip:443"], "deny": ["network-dns:443"]},
  ],
}
```

The placeholders, and where each comes from:

- **`<router tag>`** — the tag on the `aerie-<host>` machines, which is the tag
  of the reusable auth key in `TAILSCALE_AUTH_KEY`. Read it off any router in the
  admin console's Machines page. Keep an existing `tagOwners` entry for it.
- **`<INGRESS_VIP>`** — the `INGRESS_VIP` Actions variable.
- **`<resolver LAN IP>`** — the address the split-DNS nameservers already point at.
- **`<first site's LAN CIDR>`, `<second site's LAN CIDR>`** — each site's
  `TAILSCALE_ADVERTISE_ROUTES` Actions variable. An installation with one site
  keeps one line.
- **`<each remote user's login>`** — the people you give remote access to your
  network, and only them.

What each piece is for:

- **`autoApprovers`** is what replaces the manual route approval in the
  [one-time setup](#one-time-manual-setup-not-expressible-in-a-workflow). A route
  advertised by a machine carrying `<router tag>` is approved on join, so a
  rebuilt host is a Provision 0 run and not a Provision 0 run followed by a
  click. It is also why the ACL is written against the tag and not against
  devices: a host rebuild is not a policy edit. A second site is a second line in
  the `routes` map, not an edit to the first's.
- **The admin grant** keeps the operator able to reach every device and the
  whole LAN, so a lockdown for remote users cannot lock out the person who has to
  repair it.
- **The two remote-user grants** are the whole of what a remote user's phone may
  do over the tailnet: HTTPS and the HTTP-to-HTTPS redirect to the VIP, which is
  every `*.${DOMAIN}` app, and DNS to your network's resolver, which is what
  makes those names resolve. Your router's web interface, the hosts, and every
  other LAN address are not in the list, so they are not reachable. A grant is an allow-list;
  nothing here denies, because nothing needs to.
- **The `tests`** run on every save, and the editor refuses a policy that fails
  them. The one test asserts both halves of the remote-user rule, that the VIP's 443
  is reachable and that the resolver's 443 is not.

### The operator's tailnet policy

**Belongs to the operator's tailnet.** It declares the three tags the operator
needs and lets exactly one kind of outsider reach exactly one thing.

```json
{
  "tagOwners": {
    "tag:k8s-operator": ["autogroup:admin"],
    "tag:k8s":          ["tag:k8s-operator"],
    "tag:hatch":        ["tag:k8s-operator"],
  },
  "grants": [
    // This tailnet's own members reach everything in it.
    {"src": ["autogroup:member"], "dst": ["*"], "ip": ["*"]},
    // People Hatch is shared with reach Hatch on 443, and nothing else.
    {"src": ["autogroup:shared"], "dst": ["tag:hatch"], "ip": ["tcp:443"]},
  ],
}
```

This policy has no placeholders, because nothing in it is one installation's
own. It also names no person: the tailnet's own members are `autogroup:member`,
whoever they are.

- **`tag:k8s-operator`** is the tag the operator's OAuth client carries, and the
  tag of the operator's own machine. Only an admin may own it.
- **`tag:k8s`** is the default tag for anything the operator creates, owned by
  the operator.
- **`tag:hatch`** is the tag the machine `hatch` carries, set by the
  `tailscale.com/tags` annotation on the Service. The operator owns it, which is
  what lets the operator put it on a machine it creates.
- **The member grant** gives the tailnet's own members everything in it.
- **The shared grant** is the whole point of the tailnet. `autogroup:shared` is
  every user a machine in this tailnet has been *shared with*. They may reach
  machines tagged `tag:hatch` on TCP 443, and the grant names nothing else, so
  there is nothing else for a recipient to reach even if a second machine were
  ever added.

## Sharing Hatch: one machine, many tailnets

Tailscale can **share a machine** from one tailnet into another user's own. The
operator's tailnet shares `hatch`, and only `hatch`, to each person who needs the
standalone Hatch. They install Tailscale, sign in to a tailnet of their own, and
accept the invite; the machine then appears in their list beside their own
devices.

```
[recipient's device] --their own tailnet--> [hatch, shared in from the operator's tailnet]
                                                  │  tcp/443
                                                  ▼
                       Service hatch-tailnet (kube-system)  ──►  Traefik, entrypoint hatch-tailnet (:8444, TLS)
                                                                        │  one router: ${HATCH_HOST}
                                                                        ▼
                                                                    Hatch's Service ──► pod
```

What this buys, and what a recipient sees:

- **One machine, and nothing else of your network's.** The recipient's Tailscale
  lists `hatch`. They are not on the hosts' tailnet and see none of its
  routers, routes or devices. The operator's tailnet policy lets
  `autogroup:shared` reach `tag:hatch` on 443 and nothing more.
- **A recipient is never a user of your tailnet.** A person a machine is shared
  with uses their own tailnet and their own plan, so the operator's tailnet gains
  no user as people are added. The [setup's last step](#one-time-manual-setup-not-expressible-in-a-workflow)
  checks that its user list is still only the people who run the installation.
- **A name that works.** They open `https://${HATCH_HOST}`. The name resolves
  through the one public record described in [the host, and the three things
  that are different about
  it](hatch-instance.md#the-host-and-the-three-things-that-are-different-about-it),
  and the browser shows the same Let's Encrypt certificate it would show on the
  LAN, with no warning.
- **Reaching Hatch is not having an account.** The tailnet decides who can open
  the page; Hatch's own sign-in decides who can do anything on it. See
  [`docs/hatch-instance.md`](hatch-instance.md#who-may-reach-it-and-with-what).
- **A runner reaches it the same way,** from a machine whose Tailscale is
  connected.

**One person at a time.** Sharing is one invitation per person, from the
machine's menu in the operator's tailnet's admin console. A person leaves by the
share being removed there.

**A known limit, named rather than closed.** A shared machine keeps its tailnet
address when it appears in a recipient's tailnet, and the public record points at
that address. If the recipient's own tailnet already uses that address for
something else, Tailscale shows them `hatch` under a different one, and the
public record then points at the wrong machine for that person alone: the name
fails to connect or reaches something that is not Hatch. Nothing in this
repository can fix that from the cluster's side. The symptom is one person
unable to open an otherwise-working Hatch; the cause is on their tailnet.

**The one thing this design assumes about Tailscale, and checks first.** That a
*tagged* machine can be shared. Tailscale's own documentation does not say either
way, so Part 0 of the setup is a throwaway tagged machine and a look for the
**Share…** menu entry, before anything else is built. If a tagged machine cannot
be shared, the proxy would have to be an untagged machine signed in as the
operator with key expiry off, and this page, the Service annotations and the
operator's tailnet policy would all change.

## The Provision 0 step

The `Ensure Tailscale is installed and running` step, which runs on every
dispatch of Provision 0 against a host, is one call into
[`Connect-AerieTailscale.ps1`](../scripts/runner/Connect-AerieTailscale.ps1).
That script installs the MSI through `Install-RunnerDependencies.ps1`'s
`Tailscale` dependency, and a host built by hand runs the same script. Tailscale
is optional, so before it installs anything the script checks that it can finish
without a person:

- With neither `TAILSCALE_AUTH_KEY` nor `TAILSCALE_ADVERTISE_ROUTES` set, the
  step is skipped: it installs nothing, prints one line naming the unset values,
  and the job goes on.
- With `TAILSCALE_ADVERTISE_ROUTES` set, no key, and Tailscale not installed, it
  is skipped the same way. A host that is installed but has not joined is
  skipped later, once `tailscale status --json` shows it, for the same reason:
  `tailscale up` on a host that has not joined waits for someone to sign in at a
  web address.
- With a key set and no routes, the step fails and names
  `TAILSCALE_ADVERTISE_ROUTES`. `tailscale up` with an empty `--advertise-routes`
  on a joined host withdraws its route.

A host that has already joined keeps its routes when the step is skipped. Past
those checks, it does this:

1. Installs the MSI silently if the `Tailscale` service doesn't exist yet
   (`TS_UNATTENDEDMODE=always`, `TS_NOLAUNCH=1` — no GUI to attach to under the
   runner's service account).
2. Ensures the service is running and set to auto-start.
3. Calls `tailscale up` with the desired flags every run, since **`tailscale up`
   flags are not cumulative** — an omitted flag resets to default, not "stays as
   it was."
4. Only passes `--authkey` when the node isn't already authenticated (checked via
   `tailscale status --json`'s `BackendState`). Re-passing `--authkey` on every
   run is tempting for idempotency, but `tailscaled` unconditionally attempts to
   register with a supplied key even when a valid authenticated state already
   exists on disk ([tailscale/tailscale#19501](https://github.com/tailscale/tailscale/issues/19501))
   — so a since-expired reusable key would break *every* run after its expiry,
   not just the one that needed it.

The subnet routers read two values, `TAILSCALE_AUTH_KEY` (a secret) and
`TAILSCALE_ADVERTISE_ROUTES` (a variable), described in
[the values document](values.md). The auth key must be **reusable and tagged**,
not ephemeral, and comes from the
[admin console](https://login.tailscale.com/admin/settings/keys). An ephemeral
key de-registers the node when the key's session ends, which is wrong for a
permanent subnet router.

Both are read by Provision 0 for every host, so the routers are configured
from one pair of values rather than one pair per host. They belong to the
**hosts'** tailnet. The two go together: set both to build a subnet router, or
neither to leave Tailscale out of the node build.

The in-cluster operator belongs to the **operator's** tailnet and reads a
different pair, which [Provision 2](../.github/workflows/provision-2-seed-secrets.yml)
seeds into the parameter store as `/aerie/tailscale-operator/*`
([`docs/secrets-architecture.md`](secrets-architecture.md)).
They are `TAILSCALE_OPERATOR_CLIENT_ID` (a variable) and
`TAILSCALE_OPERATOR_CLIENT_SECRET` (a secret), also in
[the values document](values.md). The ID belongs to an OAuth client made in the
operator's tailnet. The secret is that client's, shown once when it is created.

The client carries the scopes the operator needs (Devices → Core, Keys → Auth
Keys and Services, each read and write) and is tagged `tag:k8s-operator`. It is
made by hand, *after* the operator's manifests have merged, which is why its
`ExternalSecret` renders into the operator's own layer rather than into
`infra-config`: an unseeded parameter there stalls only that layer. See "From
parameter to Secret" in the secrets page.

## One-time manual setup (not expressible in a workflow)

These live in Tailscale account state, not host state, so they aren't part of the
provisioning job. Steps 1 to 5 are the hosts' tailnet and steps 6 to 9 are the
operator's tailnet; the rest hand the operator's credentials to the cluster and
publish Hatch. An installation that wants only one part does only that part's
steps. The order matters, and each step says what it depends on.

**Part 0 first: check that a tagged machine can be shared.** In a new operator's
tailnet with the policy above pasted, add `autogroup:admin` to `tag:hatch`'s
owners for the duration of the check (it is not in the policy above, and comes
back out afterwards), mint an ephemeral, non-reusable auth key tagged
`tag:hatch`, run a throwaway container with it, and look for **Share…** on
the machine's menu in the console. Then remove the container; the ephemeral
machine leaves the console on its own. If **Share…** is not there, stop: see
[Sharing Hatch](#sharing-hatch-one-machine-many-tailnets).

**The hosts' tailnet**

1. Create the reusable tagged auth key and the `TAILSCALE_ADVERTISE_ROUTES`
   variable above, then run Provision 0 once.
2. **Paste [the hosts' tailnet policy](#the-hosts-tailnet-policy)**, with the router tag, the
   VIP, the resolver and the CIDR filled in. Its `autoApprovers` entry replaces
   what used to be a per-host click on the advertised route in the Machines page:
   a router is approved on join. Save, let the editor run the tests, then use
   the Preview tab with a remote user's login and confirm the only
   destinations are the VIP and the resolver. From a remote user's phone off
   Wi-Fi, an application behind the ingress must load and your router's web
   interface must not.
3. **Check the Users page**: everyone listed is someone you mean to give remote
   access to your network. Remove anyone else, and do not invite anyone else.
4. **Add the split-DNS nameservers**: admin console → DNS → Nameservers → add a
   nameserver scoped to `${DOMAIN}`, pointing at your network's resolver, and a
   second one scoped to `${HATCH_HOST}` — the host itself, not the domain above it —
   pointing at the same address. Confirm MagicDNS is on. Tailnet-wide and set
   once — neither cares which host answers.
5. **Remove stale devices** after a host rebuild. A rebuilt host joins under its
   `aerie-<host>` name; a device left over from a previous identity is a name in
   the console that answers for nothing.

**The operator's tailnet**

6. **Sign up with an identity of your own** for this tailnet.
7. **Paste [the operator's tailnet policy](#the-operators-tailnet-policy).**
8. **DNS**: MagicDNS on, and *no nameservers*. This tailnet resolves nothing of
   your network's.
9. **Create an OAuth client** under Settings → Trust credentials, with the scopes
   above and tagged `tag:k8s-operator`. Copy the ID and the secret now; the
   secret is shown once.

**Handing it to the cluster, then publishing**

10. **Set `TAILSCALE_OPERATOR_CLIENT_ID` and `TAILSCALE_OPERATOR_CLIENT_SECRET`**
    in the repository's Actions settings, then run **Provision 2**. Its summary
    lists both `tailscale-operator/*` parameters as written. Flux then brings the
    operator's layer Ready, and the operator's tailnet's Machines page shows the
    operator and a machine named `hatch`, tagged `tag:hatch`. Note `hatch`'s
    tailnet IPv4 address.
11. **Add the public record**: one `A` record in the hosted zone that holds
    `${HATCH_HOST}`, with that address as its value. Check it with
    `dig +short @<public-resolver> ${HATCH_HOST}`. Change nothing in your
    network's resolver or in the hosts' tailnet's split DNS. See
    [the host, and the three things that are different about
    it](hatch-instance.md#the-host-and-the-three-things-that-are-different-about-it).
12. **Share `hatch`**: the machine's menu in the operator's tailnet → Share… →
    invite each person, one invitation each. Each person installs Tailscale,
    signs in with a **personal** account (an employer's tailnet usually will not
    let them accept), accepts, and opens `https://${HATCH_HOST}`.

**Check it, from a recipient's device**

13. `https://${HATCH_HOST}` loads with a valid certificate. The recipient's
    machine list shows `hatch` and nothing else of your network's. A request for a
    hostname under `${DOMAIN}` sent to `hatch`'s address,
    `curl --resolve metrics.${DOMAIN}:443:<hatch's address> https://metrics.${DOMAIN}/`,
    answers `404` or fails: it must not answer what that host would. And the
    operator's tailnet's Users page lists only the people who run the
    installation.

## Connecting a client

This section is for the **hosts'** tailnet. A person who
is not a user of it is not connected here: they are given Hatch by
[sharing](#sharing-hatch-one-machine-many-tailnets), into a tailnet of their own.

**Laptop** (Windows/Mac/Linux): install from
[tailscale.com/download](https://tailscale.com/download), log in with the same
tailnet account. Runs as a background service — no per-session "connect" step.

**Phone** (iOS/Android): install "Tailscale" from the app store, log in, toggle
on (accept the OS VPN-configuration prompt on first use).

**Subnet route acceptance**: most platforms accept advertised subnet routes by
default; verify in the client's device settings if `*.${DOMAIN}` resolves to the
VIP but the hostname itself doesn't load. Linux needs `--accept-routes` passed
explicitly at `tailscale up`.

Once connected with the route accepted, `https://metrics.${DOMAIN}` etc. load
exactly as they do on the LAN — the cluster's wildcard certificate is a real
Let's Encrypt certificate (DNS-01 via Route53), so it validates identically
regardless of where the client is.
[`Test-NameResolution.ps1`](../scripts/k3s/Test-NameResolution.ps1) is the check
for this: it detects whether it is running on the tailnet or on the VIP's own
subnet and reports which vantage point it just proved.

## Open ends

- **A VLAN needs its own advertisement.** Subnet routing is
  per-LAN-segment, not per-server: the hosts share one CIDR and one
  approval each. A machine on a *different* network needs its own
  `--advertise-routes` for its own CIDR, approved separately: by hand, or by
  another `autoApprovers` entry in [the hosts' tailnet policy](#the-hosts-tailnet-policy).
- **A second site needs its own nameserver and its own route range.** What to
  set is under Split DNS in [Components](#components) and in
  [the hosts' tailnet policy](#the-hosts-tailnet-policy); the two gaps, an unrun fallthrough
  and a dead address from a site whose cluster is down, are under Split DNS.
- **Nothing here is monitored.** No alert fires if a host's route is
  un-approved, if `tailscaled` stops, or if the tailnet loses its last router —
  which would present as "remote access is broken" and nothing else. That is a
  gap, named rather than closed. It now covers one more machine: nothing alerts
  if `hatch`, the operator's proxy, drops out of the operator's tailnet, or if
  its OAuth client's secret is revoked, and either presents to a recipient as
  "Hatch will not load" and to the cluster as nothing at all.
