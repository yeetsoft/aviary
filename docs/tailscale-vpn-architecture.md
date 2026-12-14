# Tailscale VPN Architecture

## Summary

Remote access to the home LAN — and therefore every `*.${DOMAIN}` host Traefik
routes to — is provided by [Tailscale](https://tailscale.com), running **natively on each
of the three Hyper-V hosts** as a subnet router. It is installed and brought up
idempotently by [`Connect-AerieTailscale.ps1`](../scripts/runner/Connect-AerieTailscale.ps1),
which [`provision-0-new-node.yml`](../.github/workflows/provision-0-new-node.yml)
calls on every dispatch and an operator can run by hand. The MSI is the
`Tailscale` dependency of
[`Install-RunnerDependencies.ps1`](../scripts/runner/Install-RunnerDependencies.ps1),
pinned and hash-checked in `scripts/versions.json`. It is the same "converge on
every run" pattern used for `windows_exporter`. DNS for `${DOMAIN}` is handled by a tailnet-wide split-DNS nameserver
entry that forwards to pfSense's existing Unbound resolver — no changes to
Traefik, Route53, or pfSense were needed.

Three subnet routers, not one, and that is the point: each host advertises the
same LAN CIDR under its own Tailscale hostname (`aerie-<host>`), and Tailscale
supports more than one router for a given CIDR with automatic failover. Losing
one host no longer costs remote access.

**There are two tailnets, and they do not meet.**

| | The house's tailnet | The business's tailnet |
|---|---|---|
| Plan | Free | Standard, one seat |
| Holds | The family's devices and the three `aerie-<host>` subnet routers | The seat's own devices, the cluster's Tailscale Kubernetes operator, and the one machine it creates, `hatch` |
| Who is a user | The family, and nobody else, ever | The person who runs the house: the one seat |
| What it reaches | The house LAN, through the routers: web apps on `${INGRESS_VIP}` and the house resolver, and nothing else for a family member | Hatch, and whatever the operator's own devices reach |
| Policy | [The house's policy](#the-houses-policy) | [The business's policy](#the-businesss-policy) |

The house's tailnet is the whole of this page up to the policies: three subnet
routers, split DNS, the LAN behind them. The business's tailnet exists for one
reason: to put the standalone Hatch ([`docs/hatch-instance.md`](hatch-instance.md))
in front of people who are not family without making any of them a user of the
house's. It holds a Tailscale Kubernetes operator that runs in the cluster, and
the one machine that operator creates, `hatch`. That machine is **shared** out to
each person's own tailnet — see [Sharing Hatch](#sharing-hatch-one-machine-many-tailnets).
Nobody outside the family is ever invited to the house's tailnet, and the
house's policy is written so that even a family member reaches the web apps and
the resolver and nothing more.

## Why on the hosts, and not in the cluster

The obvious instinct — run Tailscale as a workload alongside everything else —
is wrong here, and for a reason that survived the cutover unchanged: **a subnet
router belongs on a machine that owns the LAN interface.**

A pod's network namespace is the cluster's, not the LAN's. Subnet routing needs
the real host's routing table and physical NIC; from inside the cluster the best
a router could advertise is a cluster-internal CIDR that no remote client has any
use for. It would also make remote access depend on the cluster being up, which
inverts the thing remote access is for — the first reason to reach the house from
outside is usually that something in the cluster is unwell.

The three Hyper-V hosts are the machines that own LAN interfaces, and they are
the machines that outlive any cluster rebuild. That is the whole argument, and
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
machine named `hatch`, tagged `tag:hatch`, in the **business's** tailnet. It
advertises no route and reaches no LAN. It may depend on the cluster being up
because what it serves is in the cluster: when the cluster is unwell, a
proxy to Hatch has nothing to proxy to, and nothing about reaching the *house*
has been made to depend on it. The house's tailnet, and remote access to the
LAN, stay on the three hosts.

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
  own `host` input, so the three devices are distinguishable in the admin
  console and one of them can be identified when a route needs approving.
- **`--accept-routes=false`** — these hosts advertise routes; they do not consume
  anyone else's. A subnet router that accepts routes can end up preferring a
  tailnet path to a LAN it is physically on.
- **Split DNS** — configured once in the [Tailscale admin console](https://login.tailscale.com/admin/dns)
  → DNS → Nameservers: a custom nameserver scoped to `${DOMAIN}`, pointing at
  pfSense's LAN IP (its Unbound resolver). This reuses the redirect the LAN
  already relies on: an Unbound `local-zone` that answers every name under the
  domain with the ingress VIP. Tailscale just forwards the one domain to it
  instead of the public resolver. Required because these subdomains have **no
  public DNS records at all**, deliberately; a tailnet client with no split DNS
  gets NXDOMAIN for `metrics.${DOMAIN}`.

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
  for another — so it needs an entry of its own, pointing at the same pfSense
  resolver. Scoped to the host and **not** to the domain above it: forwarding the
  whole domain would send every name under it, public ones included, through the
  house resolver, which has an answer for exactly one of them. Same shape on the
  pfSense side, for the same reason — see [the host, and the three things that
  are different about
  it](hatch-instance.md#the-host-and-the-three-things-that-are-different-about-it).
- **Remote clients** — laptops/phones running the Tailscale app, logged into the
  same tailnet, with subnet-route acceptance on (default on most platforms;
  explicit `--accept-routes` needed on Linux).

```
[remote laptop/phone] --tailnet mesh--> [3x Hyper-V host: tailscaled, subnet router]
                                              |
                                     advertises LAN CIDR
                                              |
                                        [home LAN] -- pfSense (Unbound resolver,
                                              |         redirects *.${DOMAIN} -> ${INGRESS_VIP})
                                     kube-vip VIP -> Traefik -> api / files / etc.
```

## The two policies

A tailnet's policy file is account state, like the split-DNS entries, so neither
policy can be applied from this repository. Both are written out here because
the page is where somebody looks in two years, and a policy nobody can read the
reasons for is one nobody dares edit. Values in `<angle brackets>` are this
installation's own: fill them in from the admin console, pfSense and the
repository's Actions variables, and keep them out of anything committed.

### The house's policy

**Belongs to the house's tailnet** (the free plan). It does three jobs: it says
who is family, it approves each router's route the moment the router joins, and
it limits what a family member can reach to the house's web apps and its
resolver.

```json
{
  "hosts": {
    "ingress-vip": "<INGRESS_VIP>/32",
    "house-dns":   "<pfSense LAN IP>/32",
  },
  "groups": {
    "group:family": ["<each family member's login>"],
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
    // Admins reach everything, the house network included.
    {"src": ["autogroup:admin"], "dst": ["*"], "ip": ["*"]},
    // Family reach the house's web apps and its resolver, and nothing else.
    {"src": ["group:family"], "dst": ["ingress-vip"], "ip": ["tcp:443", "tcp:80"]},
    {"src": ["group:family"], "dst": ["house-dns"],   "ip": ["udp:53", "tcp:53"]},
  ],
  "tests": [
    {"src": "<one family member's login>", "accept": ["ingress-vip:443"], "deny": ["house-dns:443"]},
  ],
}
```

The placeholders, and where each comes from:

- **`<router tag>`** — the tag on the `aerie-<host>` machines, which is the tag
  of the reusable auth key in `TAILSCALE_AUTH_KEY`. Read it off any router in the
  admin console's Machines page. Keep an existing `tagOwners` entry for it.
- **`<INGRESS_VIP>`** — the `INGRESS_VIP` Actions variable.
- **`<pfSense LAN IP>`** — the address the split-DNS nameservers already point at.
- **`<first site's LAN CIDR>`, `<second site's LAN CIDR>`** — each site's
  `TAILSCALE_ADVERTISE_ROUTES` Actions variable. A house with one site keeps one
  line.
- **`<each family member's login>`** — the family, and only the family.

What each piece is for:

- **`autoApprovers`** is what replaces the manual route approval in the
  [one-time setup](#one-time-manual-setup-not-expressible-in-a-workflow). A route
  advertised by a machine carrying `<router tag>` is approved on join, so a
  rebuilt host is a Provision 0 run and not a Provision 0 run followed by a
  click. It is also why the ACL is written against the tag and not against
  devices: a host rebuild is not a policy edit. A second site is a second line in
  the `routes` map, not an edit to the first's.
- **The admin grant** keeps the operator able to reach every device and the
  whole LAN, so a lockdown for the family cannot lock out the person who has to
  repair it.
- **The two family grants** are the whole of what a family member's phone may
  do over the tailnet: HTTPS and the HTTP-to-HTTPS redirect to the VIP, which is
  every `*.${DOMAIN}` app, and DNS to pfSense, which is what makes those names
  resolve. pfSense's own web interface, the hosts, and every other LAN address
  are not in the list, so they are not reachable. A grant is an allow-list;
  nothing here denies, because nothing needs to.
- **The `tests`** run on every save, and the editor refuses a policy that fails
  them. The one test asserts both halves of the family rule, that the VIP's 443
  is reachable and that the resolver's 443 is not.

### The business's policy

**Belongs to the business's tailnet** (Standard, one seat). It declares the
three tags the operator needs and lets exactly one kind of outsider reach
exactly one thing.

```json
{
  "tagOwners": {
    "tag:k8s-operator": ["autogroup:admin"],
    "tag:k8s":          ["tag:k8s-operator"],
    "tag:hatch":        ["tag:k8s-operator"],
  },
  "grants": [
    // This tailnet's own members (the one seat) reach everything in it.
    {"src": ["autogroup:member"], "dst": ["*"], "ip": ["*"]},
    // People Hatch is shared with reach Hatch on 443, and nothing else.
    {"src": ["autogroup:shared"], "dst": ["tag:hatch"], "ip": ["tcp:443"]},
  ],
}
```

This policy has no placeholders, because nothing in it is one installation's
own. It also names no person: the one seat is `autogroup:member`, whoever that
is.

- **`tag:k8s-operator`** is the tag the operator's OAuth client carries, and the
  tag of the operator's own machine. Only an admin may own it.
- **`tag:k8s`** is the default tag for anything the operator creates, owned by
  the operator.
- **`tag:hatch`** is the tag the machine `hatch` carries, set by the
  `tailscale.com/tags` annotation on the Service. The operator owns it, which is
  what lets the operator put it on a machine it creates.
- **The member grant** gives the one seat everything in its own tailnet.
- **The shared grant** is the whole point of the tailnet. `autogroup:shared` is
  every user a machine in this tailnet has been *shared with*. They may reach
  machines tagged `tag:hatch` on TCP 443, and the grant names nothing else, so
  there is nothing else for a recipient to reach even if a second machine were
  ever added.

## Sharing Hatch: one machine, many tailnets

Tailscale can **share a machine** from one tailnet into another user's own. The
business's tailnet shares `hatch`, and only `hatch`, to each person who needs the
standalone Hatch. They install Tailscale, sign in to a tailnet of their own, and
accept the invite; the machine then appears in their list beside their own
devices.

```
[recipient's device] --their own tailnet--> [hatch, shared in from the business's tailnet]
                                                  │  tcp/443
                                                  ▼
                       Service hatch-tailnet (kube-system)  ──►  Traefik, entrypoint hatch-tailnet (:8444, TLS)
                                                                        │  one router: ${HATCH_HOST}
                                                                        ▼
                                                                    Hatch's Service ──► pod
```

What this buys, and what a recipient sees:

- **One machine, and nothing else of the house's.** The recipient's Tailscale
  lists `hatch`. They are not on the house's tailnet and see none of its
  routers, routes or devices. The business's policy lets `autogroup:shared`
  reach `tag:hatch` on 443 and nothing more.
- **A recipient is not a seat.** A person a machine is shared with uses their
  own tailnet and their own plan, so the business's tailnet stays at the one seat
  it pays for. This is what the design leans on to keep the cost flat as people
  are added, and the [setup's last step](#one-time-manual-setup-not-expressible-in-a-workflow)
  checks that the billing page still says one.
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
machine's menu in the business tailnet's admin console. A person leaves by the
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
business's policy would all change.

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

Both are read by Provision 0 for every host, so the three routers are configured
from one pair of values rather than three. They belong to the **house's**
tailnet. The two go together: set both to build a subnet router, or neither to
leave Tailscale out of the node build.

The in-cluster operator belongs to the **business's** tailnet and reads a
different pair, which [Provision 2](../.github/workflows/provision-2-seed-secrets.yml)
seeds into the parameter store as `/aerie/tailscale-operator/*`
([`docs/secrets-architecture.md`](secrets-architecture.md)).
They are `TAILSCALE_OPERATOR_CLIENT_ID` (a variable) and
`TAILSCALE_OPERATOR_CLIENT_SECRET` (a secret), also in
[the values document](values.md). The ID belongs to an OAuth client made in the
business's tailnet. The secret is that client's, shown once when it is created.

The client carries the scopes the operator needs (Devices → Core, Keys → Auth
Keys and Services, each read and write) and is tagged `tag:k8s-operator`. It is
made by hand, *after* the operator's manifests have merged, which is why its
`ExternalSecret` renders into the operator's own layer rather than into
`infra-config`: an unseeded parameter there stalls only that layer. See "From
parameter to Secret" in the secrets page.

## One-time manual setup (not expressible in a workflow)

These live in Tailscale account state, not host state, so they aren't part of the
provisioning job. The first four steps are the house's tailnet and have been
here since the subnet routers; the rest add the business's tailnet and Hatch.
The order matters, and each step says what it depends on.

**Part 0 first: check that a tagged machine can be shared.** In a new business
tailnet with the policy above pasted, add `autogroup:admin` to `tag:hatch`'s
owners for the duration of the check (it is not in the policy above, and comes
back out afterwards), mint an ephemeral, non-reusable auth key tagged
`tag:hatch`, run a throwaway container with it, and look for **Share…** on
the machine's menu in the console. Then remove the container; the ephemeral
machine leaves the console on its own. If **Share…** is not there, stop: see
[Sharing Hatch](#sharing-hatch-one-machine-many-tailnets).

**The house's tailnet**

1. Create the reusable tagged auth key and the `TAILSCALE_ADVERTISE_ROUTES`
   variable above, then run Provision 0 once.
2. **Paste [the house's policy](#the-houses-policy)**, with the router tag, the
   VIP, the resolver and the CIDR filled in. Its `autoApprovers` entry replaces
   what used to be a per-host click on the advertised route in the Machines page:
   a router is approved on join. Save, let the editor run the tests, then use
   the Preview tab with a family member's login and confirm the only
   destinations are the VIP and the resolver. From a family member's phone off
   Wi-Fi, an application behind the ingress must load and pfSense's web
   interface must not.
3. **Check the Users page**: everyone listed is family. Remove anyone else, and
   do not invite anyone else.
4. **Add the split-DNS nameservers**: admin console → DNS → Nameservers → add a
   nameserver scoped to `${DOMAIN}`, pointing at pfSense's LAN IP, and a second
   one scoped to `${HATCH_HOST}` — the host itself, not the domain above it —
   pointing at the same address. Confirm MagicDNS is on. Tailnet-wide and set
   once — neither cares which host answers.
5. **Remove stale devices** after a host rebuild. A rebuilt host joins under its
   `aerie-<host>` name; a device left over from a previous identity is a name in
   the console that answers for nothing.

**The business's tailnet**

6. **Sign up with the business's own identity**, not a personal account, and
   choose the Standard plan with one seat before any trial ends.
7. **Paste [the business's policy](#the-businesss-policy).**
8. **DNS**: MagicDNS on, and *no nameservers*. This tailnet resolves nothing of
   the house's.
9. **Create an OAuth client** under Settings → Trust credentials, with the scopes
   above and tagged `tag:k8s-operator`. Copy the ID and the secret now; the
   secret is shown once.

**Handing it to the cluster, then publishing**

10. **Set `TAILSCALE_OPERATOR_CLIENT_ID` and `TAILSCALE_OPERATOR_CLIENT_SECRET`**
    in the repository's Actions settings, then run **Provision 2**. Its summary
    lists both `tailscale-operator/*` parameters as written. Flux then brings the
    operator's layer Ready, and the business tailnet's Machines page shows the
    operator and a machine named `hatch`, tagged `tag:hatch`. Note `hatch`'s
    tailnet IPv4 address.
11. **Add the public record**: one `A` record in the hosted zone that holds
    `${HATCH_HOST}`, with that address as its value. Check it with
    `dig +short @<public-resolver> ${HATCH_HOST}`. Change nothing in pfSense or
    in the house's split DNS. See [the host, and the three things that are
    different about
    it](hatch-instance.md#the-host-and-the-three-things-that-are-different-about-it).
12. **Share `hatch`**: the machine's menu in the business tailnet → Share… →
    invite each person, one invitation each. Each person installs Tailscale,
    signs in with a **personal** account (an employer's tailnet usually will not
    let them accept), accepts, and opens `https://${HATCH_HOST}`.

**Check it, from a recipient's device**

13. `https://${HATCH_HOST}` loads with a valid certificate. The recipient's
    machine list shows `hatch` and nothing else of the house's. A request for a
    house hostname sent to `hatch`'s address,
    `curl --resolve metrics.${DOMAIN}:443:<hatch's address> https://metrics.${DOMAIN}/`,
    answers `404` or fails: it must not answer what that host would. And the
    business tailnet's Billing page still shows one seat.

## Connecting a client

This section is for the **house's** tailnet, which is the family's. A person who
is not family is not connected here: they are given Hatch by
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
  per-LAN-segment, not per-server: the three hosts share one CIDR and one
  approval each. A machine on a *different* network needs its own
  `--advertise-routes` for its own CIDR, approved separately: by hand, or by
  another `autoApprovers` entry in [the house's policy](#the-houses-policy).
- **A second site needs its own nameserver and its own route range.** What to
  set is under Split DNS in [Components](#components) and in
  [the house's policy](#the-houses-policy); the two gaps, an unrun fallthrough
  and a dead address from a site whose cluster is down, are under Split DNS.
- **Nothing here is monitored.** No alert fires if a host's route is
  un-approved, if `tailscaled` stops, or if the tailnet loses its last router —
  which would present as "remote access is broken" and nothing else. That is a
  gap, named rather than closed. It now covers one more machine: nothing alerts
  if `hatch`, the operator's proxy, drops out of the business's tailnet, or if
  its OAuth client's secret is revoked, and either presents to a recipient as
  "Hatch will not load" and to the cluster as nothing at all.
