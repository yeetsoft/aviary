# Secrets Architecture

## Summary

How a secret gets from an operator's hands into a running pod, without any
secret bytes ever entering this repository.

Git holds **pointers** — a parameter path, an `ExternalSecret` reference, a
variable name. Those are structural: identical for every installation, which is
what makes them committable under [`docs/ethos.md`](ethos.md). The bytes behind
them live in an external secret store, chosen per install.

```text
operator (printed / offline copy)
  └→ GitHub Actions repository secrets (+ variables, for access key ids)
       └→ Provision 2 ──put──→ AWS SSM Parameter Store  /aerie/*   (SecureString)
       └→ Provision 2 ──ssh──→ bootstrap Secret in-cluster (never in git)
                                    └→ ESO ClusterSecretStore
                                         └→ ExternalSecret → real k8s Secret → pod
```

Exactly **one** imperative secret injection per installation: the bootstrap
credential that lets the cluster reach its own store. Everything downstream of
it is a committed manifest.

## Why not SOPS

An earlier design called for SOPS + age with encrypted secrets
committed to the repo. That was rejected — not on cryptographic grounds, which
are sound, but because Aviary is a product that produces deployments. A committed
encrypted secret is one operator's secret sitting in a shared artifact:
meaningless to everyone downstream, and `.sops.yaml` creation rules are
architecture that only makes sense if the repo has exactly one owner. See
[`docs/ethos.md`](ethos.md#no-keys-in-the-repo).

The practical win is rotation. With ESO, rotating a secret is: change the
parameter, wait for `refreshInterval`, let reloader bounce the pods. **No
commit, no deploy.** A SOPS rotation *is* a commit.

## The store is a parameter, not a decision

ESO speaks to many backends. The *interface* — `ExternalSecret` manifests and
the paths below — is committed; the *provider* is chosen per install.

The provider the template ships is **AWS SSM Parameter Store**: the AWS account
already exists for Route53 DNS-01 and the restic S3 bucket, `SecureString` parameters
are free at this scale (Secrets Manager would be $0.40/secret/month), and it
puts the keys off-site, which is a better DR story than a key that only lives on
the nodes it protects.

**No self-hosted provider is built.** An in-cluster one, such as OpenBao,
would spare a home user from opening an AWS account to run a home server, and
nothing here provides it yet. The `ClusterSecretStore` is deliberately kept in its
own manifest —
[`deploy/cluster/infrastructure/config/cluster-secret-store.yaml`](../deploy/cluster/infrastructure/config/cluster-secret-store.yaml)
— so that swap touches one file. It is named `aerie-secrets` for the same
reason: every `ExternalSecret` names the store in its `secretStoreRef`, so a
name describing the provider would make the swap a rename across the tree.

## Naming convention

```text
/<prefix>/<component>/<key>
```

| Segment | Rule |
|---|---|
| `prefix` | `/aerie` by default. The one part that is an operator value: two installations sharing an AWS account give each its own, via `-ParameterPrefix` / the workflow's `parameter_prefix` input. The ESO IAM policy and the `ClusterSecretStore` must agree with whatever is chosen. |
| `component` | The **consumer** in the cluster — a Helm release or operator (`cert-manager`, `postgres`, `alerts`, `backup`, `smb`, `logging`). Not the producer: scoping by consumer means the blast radius of a wrong value is legible from the path alone. |
| `key` | What the credential *is* (`route53-access-key-id`, `token`, `restic-password`), not whose it is. Lowercase kebab-case, no environment segment — one cluster per prefix. |

Everything is stored as `SecureString` with the default `aws/ssm` KMS key. Even
the values that look unremarkable: a mixed tree invites a future reader to guess
which kind they're holding.

### The tree

The authoritative list is [`scripts/secrets/parameters.json`](../scripts/secrets/parameters.json)
— committed, no values in it — which both the seeding script and the
`ExternalSecret` manifests read. Change a path there and nowhere else.

That file carries the platform's own parameters: structural, identical for
every installation. An installation's own parameters — and the house targets
of a parameter the platform also uses — sit in a sibling,
`parameters.house.json`, same shape, used if present. Both scripts read the
merged map through `scripts/lib/AerieOperatorMaps.ps1`; a stranger's checkout,
with no house file, reads the platform list unchanged. An installation that
keeps the file in a repository of its own passes `-HouseDirectory` to each
script (`New-ExternalSecrets.ps1 -HouseOnly` renders just its half), and the
provisioning workflows hand the values over as one JSON document rather than
naming each one — see [`scripts/secrets/README.md`](../scripts/secrets/README.md#pointing-the-scripts-at-your-value-files)
and [`docs/seam.md`](seam.md).

| Parameter | Consumer |
|---|---|
| `/aerie/cert-manager/route53-access-key-id` | cert-manager DNS-01 |
| `/aerie/cert-manager/route53-secret-access-key` | cert-manager DNS-01 |
| `/aerie/cert-manager/hatch-route53-access-key-id` | cert-manager DNS-01, the hatch host |
| `/aerie/cert-manager/hatch-route53-secret-access-key` | cert-manager DNS-01, the hatch host |
| `/aerie/hatch/google-client-id` | the hatch host's Google sign-in |
| `/aerie/hatch/google-client-secret` | the hatch host's Google sign-in |
| `/aerie/hatch/secret-key` | the hatch host's sealed secrets (Settings credentials, chat tokens) |
| `/aerie/alerts/webhook-token` | Uptime Kuma → the alert webhook (optional) |
| `/aerie/smb/username` | SMB CSI driver, the backup's share |
| `/aerie/smb/password` | SMB CSI driver, the backup's share |
| `/aerie/postgres/wal-s3-access-key-id` | CloudNativePG WAL archiving |
| `/aerie/postgres/wal-s3-secret-access-key` | CloudNativePG WAL archiving |
| `/aerie/backup/restic-password` | restic CronJob |
| `/aerie/backup/s3-access-key-id` | restic CronJob |
| `/aerie/backup/s3-secret-access-key` | restic CronJob |
| `/aerie/longhorn/backup-s3-access-key-id` | Longhorn backup target |
| `/aerie/longhorn/backup-s3-secret-access-key` | Longhorn backup target |
| `/aerie/tailscale-operator/client-id` | Tailscale Kubernetes operator, the operator's tailnet |
| `/aerie/tailscale-operator/client-secret` | Tailscale Kubernetes operator, the operator's tailnet |

What seeding does with an entry depends on whether it is required. An
*optional* entry whose value isn't supplied is skipped, with a note. A
`required: true` one fails preflight instead, before anything is written — the
alternative is a cluster that comes up with a silently missing credential and
fails at the point of use, weeks later. An optional entry whose block carries a
`path` renders its `ExternalSecret` into its own leaf layer (see below), and
that layer reports `SecretSyncError` until the value is seeded.

Most of these values have an issuer you fetch them from: the alert webhook's
receiver mints `alerts/webhook-token`, IAM mints every key pair, `ssh-keygen`
mints the node key.
`VM_LOG_SHIPPER_TOKEN` is not in this tree: Provision 0 hands it to a node's
console-log shipper, and
[`scripts/secrets/README.md`](../scripts/secrets/README.md#secrets-with-no-issuer)
says how to mint it.

### From parameter to Secret

A parameter that nothing reads is not a credential, it is a string in AWS. The
manifests that read them back — `ExternalSecret`s under
[`deploy/cluster/infrastructure/config/external-secrets/`](../deploy/cluster/infrastructure/config/external-secrets/)
— are **generated** from the same `parameters.json`, by
[`New-ExternalSecrets.ps1`](../scripts/secrets/New-ExternalSecrets.ps1), and
`ci.yml` fails a build where the two disagree. "Both halves read one file" is
otherwise a promise that survives exactly as long as someone remembers it.

| Parameter | Kubernetes Secret | Used for |
|---|---|---|
| `cert-manager/route53-*` | `route53-credentials` in `cert-manager`, keys `access-key-id` / `secret-access-key` | cert-manager DNS-01 |
| `cert-manager/hatch-route53-*` | `hatch-route53-credentials` in `cert-manager`, same two keys | cert-manager DNS-01 for the hatch host |
| `hatch/google-client-*` | `hatch-google-oauth` in `hatch`, keys `client-id` / `client-secret` | the standalone Hatch's wall |
| `hatch/secret-key` | `hatch-secret-key` in `hatch`, key `key` | the standalone Hatch's sealed secrets |
| `smb/username`, `smb/password` | `smb-share` in `aerie`, keys `username` / `password` | the backup's share |
| `alerts/webhook-token` | `alert-webhook` in `observability`, key `token` — rendered into the `observability-alert-token` layer, not here, via `path` (below) | optional |
| `alerts/heartbeat-url` | `alert-heartbeat` in `observability`, key `url` — rendered into the `observability-alert-token` layer, not here, via `path` (below) | optional |
| `backup/*` | `restic` in `aerie`, keys `password` / `access-key-id` / `secret-access-key` | the restic backup CronJob |
| `postgres/wal-s3-*` | `cnpg-wal-s3` in `aerie` and in `hatch`, keys `access-key-id` / `secret-access-key` / `region` | CloudNativePG WAL archiving |
| `longhorn/backup-s3-*` | `longhorn-backup-target` in `longhorn-system`, keys `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` | the Longhorn backup target |
| `tailscale-operator/client-id`, `tailscale-operator/client-secret` | `operator-oauth` in `tailscale`, keys `client_id` / `client_secret` — rendered into that layer, not here, via `path` (below) | the Tailscale operator |

A credential *pair* is one Secret with two keys, not two Secrets: the two halves
of an AWS key are useless apart, and splitting them is how a rotation gets
applied to one and not the other.

The rule for whether a manifest exists at all is `required: true` — enforced,
not conventional. An `ExternalSecret` pointing at a parameter no run ever seeded
reports `SecretSyncError` indefinitely, and Flux's `wait: true` promotes that to
a NotReady Kustomization that holds back whatever depends on it. The generator
refuses the combination, and refuses the reverse too: a required parameter with
no manifest must say in writing, in a `kubernetesDeferred` note, why it has
none.

A manifest may instead render into the layer that reads it, when its credential
is meant to arrive *after* the manifest merges — an OAuth client made by hand
once the operator it belongs to is running. The block names the directory with
`path`, a repo-relative directory under `deploy/` called `external-secrets`, and
the generator renders that layer's `ExternalSecret`s there with their own
`kustomization.yaml`. The default is right everywhere else, and the reason is
the one above: every other layer depends on `infra-config`, so an unseeded
parameter stalling it stalls the whole cluster, while one stalling a leaf layer
stalls only that layer. A block with `path` may therefore sit on a
`required: false` parameter. The layer's own `kustomization.yaml` has to list
the directory by hand; nothing checks that.

Where a credential is optional for good, so that an installation may never seed
it, the `path` block renders into a layer that holds nothing else and sets
`wait: false`. `observability-alert-token` is that layer: unseeded, each
`ExternalSecret` reports `SecretSyncError`, the layer is Ready all the same, and
the platform verify warns instead of failing. A layer that waits, like
`tailscale`, stays NotReady until the value arrives.

### What deliberately stays out

- **`K3S_CLUSTER_TOKEN`, `NODE_SSH_PRIVATE_KEY`** — needed to *build* the
  cluster that would hold them. Chicken-and-egg; they stay GitHub Actions
  secrets.
- **`RESTIC_PASSWORD`'s printed offline copy** — the parameter is a
  convenience for the restic CronJob. The printed copy remains the root of
  trust: a backup password that only exists in the account you're trying to
  recover from is not a recovery plan. The backup closes the loop from the other
  direction: the CronJob exports the `/aerie/*` tree *into* the restic repos
  ([`export-parameters.sh`](../containers/backup/scripts/export-parameters.sh)).
- **An application's runtime credentials** — an OAuth refresh token minted by a
  consent screen, a device password typed into an admin page — live in that
  application's own database. A store an operator seeds by hand is the wrong
  shape for them, so nobody should go looking for a parameter path that was
  never meant to exist.
- **The ESO bootstrap credential** — it is the key to the store, so it cannot
  live in the store.

## The three IAM users

Same isolation discipline as the `aerie-restic` user: one user per job, each
scoped to exactly what it needs.

| User | Rights | Held by |
|---|---|---|
| seed writer | `ssm:PutParameter`, `ssm:GetParameter*` on `/aerie/*`, `kms:Decrypt` via SSM | the `SSM_AWS_*` pair — id as a repository variable, secret half as a repository secret — used only by Provision 2 |
| `aerie-eso` | `ssm:GetParameter*`, `ssm:GetParametersByPath` on `/aerie` **and** `/aerie/*`, `kms:Decrypt` via SSM | the in-cluster bootstrap Secret |
| Route53 / `aerie-restic` | created outside this tree, and not changed by it; for a newcomer with neither, [`iam/aerie-route53.policy.json`](../scripts/secrets/iam/aerie-route53.policy.json) and [`iam/aerie-restic-bucket.policy.json`](../scripts/secrets/iam/aerie-restic-bucket.policy.json), attached on request | seeded *as values* into the tree above |

Don't hand-write these. They are committed as
[`scripts/secrets/iam/`](../scripts/secrets/iam/) with the account, region and
prefix left as placeholders, and
[`Set-AerieSecretsIam.ps1`](../scripts/secrets/Set-AerieSecretsIam.ps1) renders
and applies them (`-Render` prints the JSON to paste instead, for when the
identity that can write IAM isn't the one at hand).

### The bare path ARN is not optional

The ESO row above names two resources where the obvious policy names one, and
the difference is the whole reason these are committed rather than described.
`GetParametersByPath` authorizes against the **path**, not against the
parameters under it — a call on `/aerie` is checked against
`arn:aws:ssm:<region>:<account>:parameter/aerie`, with no trailing slash.
`parameter/aerie/*` does not match that string, so a policy scoped to
`/aerie/*` alone — which reads as correct, and is what an earlier draft of this
table said — denies the listing outright:

```text
User: arn:aws:iam::…:user/aerie-eso is not authorized to perform:
ssm:GetParametersByPath on resource: arn:aws:ssm:…:parameter/aerie
```

Both ARNs, in one statement. The failure is caught at Provision 2's verify
stage rather than in production, which is the stage's entire purpose — but it
is cheaper still not to write the narrow policy in the first place.

`kms:Decrypt` is scoped by a `kms:ViaService` condition on
`ssm.<region>.amazonaws.com` rather than by key ARN. The default `aws/ssm` key
has no stable ARN across installations and an alias isn't valid in a `Resource`
element, so the condition is what keeps the grant from being "decrypt anything
in the account".

The split is one-directional, not disjoint: the writer reads *and* writes, the
ESO user only reads. The writer needs the read half for read-before-write below
— a `PutParameter`-only policy fails on the first parameter that already
exists.

What the split buys is the other direction. The credential the cluster holds
forever must not be able to write the tree it reads: it sits in etcd for the
life of the install, so anything that can read that Secret — the ESO pod, a
`kubectl get secret -n external-secrets`, an etcd snapshot in a backup — would
otherwise be able to overwrite every credential above it. Including the restic
password and S3 keys, which makes the worst case a silently rewritten recovery
path rather than a leak. That is why the first two are separate users, and it
costs one IAM user to close.

The writer's extra rights are bounded by its lifetime instead: it exists only
in GitHub Actions and only holds an AWS session for the length of a Provision 2
run.

## Seeding: Provision 2

**Actions → *Provision 2: Seed secrets*** runs
[`scripts/secrets/Sync-AerieSecrets.ps1`](../scripts/secrets/Sync-AerieSecrets.ps1).
Full detail in [`scripts/secrets/README.md`](../scripts/secrets/README.md). The
parts worth knowing here:

- **Read before write.** A parameter whose value hasn't changed is skipped, not
  rewritten. SSM keeps 100 versions; a workflow that wrote unconditionally
  would burn them and destroy the version history's value as an audit of when a
  secret actually rotated.
- **Values never reach a command line.** They arrive as environment variables,
  go to AWS via `--cli-input-json file://`, and reach the cluster over SSH
  standard input. Arguments are readable by any local `ps`.
- **Verification runs as the ESO identity**, not the writer's — listing *and* a
  single decrypt, because `GetParametersByPath` without decryption never
  touches KMS and would hide a missing `kms:Decrypt` until ESO failed with it
  in production.
- **Nothing prints a secret value**, including the job summary, which lists
  parameter names and statuses only.

## Rotation

1. Update the GitHub Actions repository secret — or variable, for an access
   key id (see [`scripts/secrets/README.md`](../scripts/secrets/README.md#which-tab-ids-are-variables-everything-else-is-a-secret)) — or whatever future
   source replaces it.
2. Re-run **Provision 2**. Only the changed parameter gets a new version.
3. ESO re-syncs on its `refreshInterval`; reloader restarts the affected pods.

No commit, no deploy, no cluster access needed. That is the property this whole
design exists to buy.

## Known gap: no VIP in front of the apiserver

`kubectl`, Provision 2 and Provision 3 all target **one node's IP directly**.
kube-vip fronts *ingress* traffic; it does not front the apiserver.

Consequences, stated so they're a decision and not a surprise:

- Losing that node means repointing at another server by hand — re-run the
  workflow with a different `ip_address`, and edit any local kubeconfig's
  `server:` field.
- Nothing is lost by it: the cluster state is in etcd on every server, and both
  workflows are idempotent, so pointing them at a survivor is the whole
  recovery.

Acceptable for a home cluster, and cheap to revisit: an apiserver VIP is
another kube-vip instance, or an haproxy in front of `:6443`. Revisit if the
manual repoint ever costs more than that.

## Related

- [`docs/ethos.md`](ethos.md) — why no secret bytes are committed, encrypted or
  otherwise
- [`docs/disaster-recovery.md`](disaster-recovery.md) — which of these
  parameters are recovery credentials, and what they can and cannot recover
- [`scripts/secrets/README.md`](../scripts/secrets/README.md) — running the seed
- [`scripts/flux/README.md`](../scripts/flux/README.md) — the bootstrap that
  starts consuming these
