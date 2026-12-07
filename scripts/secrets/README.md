# Secret seeding

Step 2 of the provisioning pipeline ([the cluster plan](../../docs/plans/swarm/phase-2-k3s-flux-secrets.md) Phase 2): pushes this
installation's secrets into the AWS SSM Parameter Store tree, then plants the
one bootstrap Secret the cluster needs to read that tree back.

The *why* — naming convention, IAM split, rotation story, what deliberately
stays out of the store — is [`docs/secrets-architecture.md`](../../docs/secrets-architecture.md).
This file is how to run it.

## Run this from the Actions tab, not by hand

**Actions → *Provision 2: Seed secrets* → Run workflow**. Same reasoning as
[`scripts/hyperv/README.md`](../hyperv/README.md#the-github-actions-workflow-is-the-way-to-run-this)
and [`scripts/k3s/README.md`](../k3s/README.md): a dispatched, auditable run is
what "seeding secrets" means here. Running
[`Sync-AerieSecrets.ps1`](Sync-AerieSecrets.ps1) directly is the fallback for
when the runner isn't reachable; the workflow is a thin wrapper around the same
script with the same parameters, so the two can't drift.

## The three files

| File | What |
|---|---|
| [`parameters.json`](parameters.json) | The platform map: every secret a platform installation needs, its path under the prefix, which environment variable supplies it, and — from Phase 3 — which Kubernetes Secret it lands in. **No values, ever.** Committed because it's identical for every installation. |
| [`parameters.house.json`](parameters.house.json) | This installation's own secrets, and the house targets of a secret it shares with the platform, same shape. `Sync-AerieSecrets.ps1` and `New-ExternalSecrets.ps1` both read it through `scripts/lib/AerieOperatorMaps.ps1`, which merges the two; a stranger's checkout, with no house file, reads the platform map unchanged. An installation that keeps it in a repository of its own points the scripts at it with `-HouseDirectory` — see [below](#pointing-the-scripts-at-your-value-files). |
| [`Sync-AerieSecrets.ps1`](Sync-AerieSecrets.ps1) | Reads the merged map, writes the values, verifies them as the ESO identity, applies the bootstrap Secret. |
| [`New-ExternalSecrets.ps1`](New-ExternalSecrets.ps1) | Reads the same merged map and renders the `ExternalSecret` manifests that pull the values back out. `-PlatformOnly` renders the platform half alone; `-HouseOnly` renders the house half alone. |

Adding a secret is: add an entry to `parameters.json` (or, for a value this
installation alone needs, `parameters.house.json`), map the repository secret
or variable under its `githubSource` and `githubKind` (the workflow names no key; it hands over everything the repository has), re-run — then give it a
`kubernetes` block and regenerate. Every reader goes through the one loader,
so the path is written once.

## Pointing the scripts at your value files

An installation's own `parameters.house.json` need not sit beside the platform's
`parameters.json`. It can live in the installation's repository, and every
script that reads the map takes `-HouseDirectory`, a directory holding it:

```powershell
.\Sync-AerieSecrets.ps1 -IPAddress <node> -SshPrivateKeyPath <key> -HouseDirectory ..\my-values
```

A directory that does not exist is an error — a typo must not drop house
parameters — and one without the file means no house half. With no
`-HouseDirectory`, the sibling `parameters.house.json` is used if present, as
before. The full account, including the cluster-config half, is in
[`scripts/k3s/README.md`](../k3s/README.md#pointing-the-scripts-at-value-files-in-another-checkout).

**The values document.** `provision-2-seed-secrets.yml` does not name a
parameter. It hands every repository variable and secret the caller has to
`Sync-AerieSecrets.ps1` as one JSON document, `-ValuesJson`:

```json
{"variables": {"NAME": "value"}, "secrets": {"NAME": "value"}}
```

A parameter is found by its `githubSource` (else its `env`), in the table its
`githubKind` names, ignoring case; blank counts as unset, and a value found in
the other table is named in the failure. The three names the script reads
outside the map are `SSM_AWS_ACCESS_KEY_ID` and `AWS_REGION` (variables) and
`SSM_AWS_SECRET_ACCESS_KEY` (a secret). `NODE_SSH_PRIVATE_KEY` is still one
explicit `secrets.` line in the workflow.

In a called workflow `secrets` holds only what the caller passed, so a caller
chooses how its secrets reach the document:

- **Same organisation or enterprise:** `secrets: inherit`. GitHub passes
  `secrets: inherit` across repositories only inside one organisation or
  enterprise.
- **Any other account:** name each platform secret under `secrets:`, and pass
  the rest in `INSTALLATION_SECRETS_JSON`, one JSON object of name to value
  (`{"<NAME>": "<value>"}`) held in a repository secret of your own. The
  workflow declares exactly the secrets the platform reads, and
  `make seed-secrets` fails when the declaration and what the scripts read
  disagree. The script masks every
  value in the object before it prints anything, looks a secret up in it when
  the named ones lack it, and takes the named one when a name is in both.

A caller example, with placeholders, is under "Calling these from your
installation" in [`scripts/k3s/README.md`](../k3s/README.md#calling-these-from-your-installation).
The names are in [`docs/values.md`](../../docs/values.md). A caller that passes
a name Aviary no longer declares breaks when it moves its tag pin. Run by
hand, pass no `-ValuesJson` and set each value as the environment variable its entry's `env`
names, as before.

## Getting a secret into the cluster

[`New-ExternalSecrets.ps1`](New-ExternalSecrets.ps1) generates
[`deploy/cluster/infrastructure/config/external-secrets/`](../../deploy/cluster/infrastructure/config/external-secrets/)
from the map — one `ExternalSecret` per target Secret, referencing the
`aerie-secrets` `ClusterSecretStore`. Those manifests are **not hand-edited**;
`ci.yml` runs the generator with `-Check` and fails the build if the tree and
the map disagree.

```powershell
pwsh ./scripts/secrets/New-ExternalSecrets.ps1           # write
pwsh ./scripts/secrets/New-ExternalSecrets.ps1 -Check    # what CI runs
```

**Each half on its own.** `-PlatformOnly` renders the platform's parameters and
ignores any house file. `-HouseOnly` renders the house half: exactly the files
the merged rendering has and `-PlatformOnly` lacks, byte for byte, plus a
`kustomization.yaml` of its own that lists only them. `-Check` works for either,
against its own directory:

```powershell
pwsh ./scripts/secrets/New-ExternalSecrets.ps1 -HouseOnly -HouseDirectory ../my-values `
    -OutputPath ../my-repo/<its external-secrets directory> -RepositoryRoot ../my-repo
```

`-HouseOnly` needs an explicit `-OutputPath` — the default points into the
platform's tree — and an explicit `-RepositoryRoot` when a house block has a
`path`. It refuses a Secret that holds both a platform and a house target: the
two halves would each render one object of that name, so a house target needs a
Secret of its own. `-HouseOnly` and `-PlatformOnly` are exclusive.

A parameter reaches the cluster by carrying a `kubernetes` block:

```json
"kubernetes": {
  "namespace": "cert-manager",
  "secretName": "route53-credentials",
  "secretKey": "access-key-id",
  "consumedBy": "3b.10 ClusterIssuer, accessKeyIDSecretRef"
}
```

Two parameters naming the same `namespace` + `secretName` become **one**
`ExternalSecret` with two keys — which is how an access key id and its secret
half stay a single object that can't half-rotate.

A block may also carry `path`, a repo-relative directory under `deploy/` named
`external-secrets`, to render that `ExternalSecret` into the Flux layer that
reads it instead of `infra-config`, so a value seeded after the manifest merges
stalls that layer alone — the layer's own `kustomization.yaml` must list the
directory by hand.

`kubernetes` may also be an **array** of blocks, for a value that lands in
more than one namespace — a registry pull secret both the kubelet (`aerie`)
and image-reflector-controller (`flux-system`) need:

```json
"kubernetes": [
  { "namespace": "aerie",        "secretName": "ghcr-pull", "secretKey": "token", "dockerconfigjson": "ghcr.io" },
  { "namespace": "flux-system",  "secretName": "ghcr-pull", "secretKey": "token", "dockerconfigjson": "ghcr.io" }
]
```

A block's `dockerconfigjson` names a registry host and renders that Secret as
`kubernetes.io/dockerconfigjson` via ESO's `target.template` — `engineVersion:
v2`, since `b64enc` is a v2 template function and v1 renders the call as
literal text — instead of the plain data list above. Every block landing in
the same Secret must agree on the host, and the group must have exactly two
keys, one of them literally named `username`.

The generator refuses two things, and both are the failure it exists to
prevent:

- a `kubernetes` block on a `required: false` parameter. Nothing seeds an
  optional value this installation didn't supply, and an `ExternalSecret`
  pointing at an absent parameter sits in `SecretSyncError` forever — which
  `infra-config`'s `wait: true` turns into a NotReady Kustomization and a phase
  gate nobody can pass.
- a `required: true` parameter with neither a `kubernetes` block nor a
  `kubernetesDeferred` note. That's the direction that rots quietly: a value
  seeded on every run and read by nothing looks, from every angle, like a value
  that works. `longhorn/*` carries such a note today — 8b.1 seeds the pair
  first and manifests it on the next commit, because an `ExternalSecret` cannot
  point at a path no run has written yet. `backup/*` carried the same note from
  Phase 2 until 8b.1 redeemed it.

It also rejects a namespace, Secret name or key Kubernetes would reject, two
parameters claiming one key inside one Secret, and a `$` anywhere in the
rendered output (Flux's `postBuild` would expand it, and an undefined token
expands to an empty string rather than an error).

## One-time setup

| Name | Kind | What |
|---|---|---|
| `AWS_REGION` | repository variable | Already set for `cd.yml`. The parameter tree lives in exactly one region, and the Phase 3 `ClusterSecretStore` must name the same one. |
| `SSM_AWS_ACCESS_KEY_ID` | repository **variable** | The **seed writer**'s id. |
| `SSM_AWS_SECRET_ACCESS_KEY` | repository **secret** | Its secret half. The seed writer holds `ssm:PutParameter` + `ssm:GetParameter*` on `/aerie/*` and `kms:Decrypt` through SSM. The read half is what read-before-write needs; `PutParameter` alone fails on the first parameter that already exists. |
| `ESO_AWS_ACCESS_KEY_ID` | repository **variable** | The **`aerie-eso`** user's id. |
| `ESO_AWS_SECRET_ACCESS_KEY` | repository **secret** | Its secret half. `aerie-eso` holds `ssm:GetParameter*` + `ssm:GetParametersByPath` on `/aerie` **and** `/aerie/*`, and `kms:Decrypt` through SSM. Both ARNs — see [the policies](#the-iam-policies-are-committed-not-retyped). This pair becomes the in-cluster bootstrap Secret. |
| `NODE_SSH_PRIVATE_KEY` | repository secret | Already set for Provision 0/1 — the key cloud-init baked into the node. |
| `SMB_USERNAME` | repository **variable** | The account the backup mounts the share `SHARE_HOST` and `SHARE_NAME` name as. Required in [`parameters.json`](parameters.json). |
| `SMB_PASSWORD` | repository **secret** | Its password. Required with it. |
| `ALERT_WEBHOOK_TOKEN` | repository **secret** | Optional. The bearer token Uptime Kuma sends to the alert webhook at `ALERT_WEBHOOK_URL`. Leave it unset where the webhook asks for no credential. |
| `VM_LOG_SHIPPER_TOKEN` | repository secret | Required, and the one value here with **no issuer to fetch it from** — see below. |
| `LONGHORN_AWS_ACCESS_KEY_ID` | repository **variable** | The **`aerie-longhorn`** user's id (Phase 8a.1). New in Phase 8 and the one pair here that predates no other workflow, so it is genuinely one-time setup rather than a value `cd.yml` already held. |
| `LONGHORN_AWS_SECRET_ACCESS_KEY` | repository **secret** | Its secret half, minted by hand — `Set-AerieBackupAws.ps1` creates the user and its policy but will not print a key. Both halves are `required: true` in [`parameters.json`](parameters.json) from Phase 8 on, so a Provision 2 run without them fails preflight rather than seeding a partial tree. |
| `HATCH_ROUTE53_AWS_ACCESS_KEY_ID` | repository **variable** | The Route53 user for the hatch host's hosted zone. That zone may sit in a **different AWS account** from the parameter tree and from `AWS_ACCESS_KEY_ID`'s zone — an IAM policy grants access to resources in its own account, so this is a user of its own in that account rather than a wider policy on the existing one. Where the two zones share an account, this is the same key twice and is correct. |
| `HATCH_ROUTE53_AWS_SECRET_ACCESS_KEY` | repository **secret** | Its secret half, minted by hand. Both halves are `required: true` in [`parameters.json`](parameters.json), so a Provision 2 run without them fails preflight rather than leaving the generated `ExternalSecret` in `SecretSyncError` — which would hold `infra-config` NotReady and everything that `dependsOn` it with it. |

Everything else the workflow passes (`AWS_ACCESS_KEY_ID`, `RESTIC_*`, …)
already exists for `cd.yml`. Optional entries with no matching
value are skipped with a note, not an error — but `required: true` entries in
[`parameters.json`](parameters.json) fail preflight, before anything is
written.

### Secrets with no issuer

Almost everything in the tree comes from somewhere: `GH_READ_TOKEN` from
GitHub, the AWS pairs from IAM, `NODE_SSH_PRIVATE_KEY` from `ssh-keygen`.
`VM_LOG_SHIPPER_TOKEN` has no issuer at all — it's a shared secret two sides
compare, so you mint it:

```bash
./scripts/secrets/new-shared-secret.sh          # print a 256-bit hex token
./scripts/secrets/new-shared-secret.sh --set    # or write it straight to the repo (needs gh)
```

Hex, not base64, because the value ends up as an HTTP header, a Windows
Scheduled Task argument, and a compose environment variable, and hex is the
one encoding none of the three quote or wrap.

**Three consumers must hold the same value**, so rotating it is three re-runs,
not one:

| Consumer | Gets it from | After a change |
|---|---|---|
| `Aerie.Api` (`VmConsoleLogsController`) | the `vm-log-shipper` Secret in `aerie`, synced from SSM by ESO | nothing to run — ESO picks it up within its `refreshInterval` (1h) |
| The per-VM console-log Scheduled Task on each Hyper-V host | `provision-0-new-node.yml` | applied on that VM's next build / `recreate_vm` |
| `/aerie/logging/vm-log-shipper-token` in SSM, for Phase 3 | this workflow | re-run Provision 2 |

Until the API and the shippers agree, every shipper POST is a `401` and the
console lines are dropped — the shipper's local copy on the host keeps them.

### Which tab: ids are variables, everything else is a secret

An AWS access key **id** names an identity; it does not authenticate one. So
every `*_ACCESS_KEY_ID` here is a repository **variable** and every
`*_SECRET_ACCESS_KEY`, token and password is a repository **secret**. Each
credential pair therefore straddles both tabs of *Settings → Secrets and
variables → Actions*.

The payoff is diagnostic: an id kept out of the secret store stays unmasked in
run logs, so an `AccessDenied` shows *which* IAM user hit it instead of `***`.
[`parameters.json`](parameters.json) records the split per value as
`githubKind`, and the two workflows read the matching side.

Getting it wrong is silent — `${{ secrets.X }}` for a value stored as a
variable resolves to an empty string, not an error — so both workflows fail
fast on an empty credential and name the tab the value belongs on.

**Runner prerequisite: none to install by hand.** This workflow's *Ensure
runner dependencies* step installs the AWS CLI v2 (pinned in
[`scripts/versions.json`](../versions.json), SHA256-verified) and the OpenSSH
client before the seed runs — see [`scripts/runner/`](../runner/README.md).
That step is also what makes a same-run install usable: the MSI writes the
machine PATH, which the runner service can't see until it restarts, so the
step publishes the directory to `$GITHUB_PATH` and preflight resolves
`aws.exe` from its install directory as well as from PATH.

### Two users, on purpose

Both can read; only the seed writer can write. The asymmetry runs one way on
purpose — the credential that sits in the cluster forever must not be able to
rewrite the tree it reads, because that tree holds the restic password and S3
keys and a rewritten recovery path fails silently. The writer's extra rights
are bounded by its lifetime instead: it never leaves GitHub Actions, and only
holds a session for the length of a run. Splitting them costs one extra IAM
user and removes a whole class of "the cluster overwrote its own secrets"
failure.

### The IAM policies are committed, not retyped

[`iam/`](iam/) holds one document per identity — the two this workflow needs
(`aerie-eso`, the seed writer), CNPG's WAL user from Phase 4, and Phase 8's
pair — with `<AWS_REGION>`, `<AWS_ACCOUNT_ID>`, `<PARAMETER_PREFIX>`,
`<WAL_BUCKET>` and `<LONGHORN_BUCKET>` left as placeholders, so nothing
installation-specific is committed.
[`Set-AerieSecretsIam.ps1`](Set-AerieSecretsIam.ps1) fills them in from
`sts get-caller-identity` and `parameters.json`, then attaches them:

```powershell
# As an operator identity that can write IAM — not the seed writer's
.\Set-AerieSecretsIam.ps1 -SeedWriterUserName aerie-ssm-seed

# Or print the rendered JSON to paste into the console, changing nothing.
# With both values given it needs no AWS CLI and no credentials, so this
# works from a laptop that has nothing but PowerShell.
.\Set-AerieSecretsIam.ps1 -Render -AwsAccountId 123456789012 -AwsRegion us-east-1
```

It attaches policies to users that already exist; it does not create users or
access keys, because minting a key means printing one.

| Document | Attached to | As | Grants |
|---|---|---|---|
| [`iam/aerie-eso.policy.json`](iam/aerie-eso.policy.json) | `aerie-eso` | `aerie-secrets-read` | read the tree, decrypt via SSM |
| [`iam/seed-writer.policy.json`](iam/seed-writer.policy.json) | the seed writer | `aerie-secrets-seed` | read-before-write the tree |
| [`iam/aerie-cnpg.policy.json`](iam/aerie-cnpg.policy.json) | `aerie-cnpg` | `aerie-cnpg-wal-s3` | the WAL bucket, and nothing else |
| [`iam/aerie-longhorn.policy.json`](iam/aerie-longhorn.policy.json) | `aerie-longhorn` | `aerie-longhorn-backup-s3` | the Longhorn backup bucket, and nothing else |
| [`iam/aerie-restic-ssm.policy.json`](iam/aerie-restic-ssm.policy.json) | `aerie-restic` | `aerie-parameter-export-read` | read the tree, decrypt via SSM |

The last row is an **addition**, not a replacement: it attaches a second inline
policy beside the bucket policy Phase 0 gave that user. Inline policies union,
`put-user-policy` overwrites by name, and Phase 0's document is not committed
here — so rewriting it from this script would replace a policy nobody has a
copy of and break every backup at 2am. The reason `aerie-restic` gets the tree
at all is [the Phase 8 plan's finding 4](../../docs/plans/swarm/phase-8-backup-v2.md):
after that phase, the repository that identity writes to *contains* the tree,
so a credential that can read the tree and one that can read the repo holding
it have the same blast radius, and one fewer IAM user is one fewer thing to
rotate.

### Phase 8's backup bucket, and the one credential that outranks the others

[`Set-AerieBackupAws.ps1`](Set-AerieBackupAws.ps1) is [Phase
8a.1](../../docs/plans/swarm/phase-8-backup-v2.md) end to end — the dedicated
bucket Longhorn backs up into, the `aerie-longhorn` user scoped to it, the two
policies above (delegated to `Set-AerieSecretsIam.ps1`, so the rendering engine
has one implementation), and then the step's own exit criteria asserted rather
than assumed. Dispatch it from **Actions → *Provision 6: Backup AWS resources***.

```powershell
# The whole step
.\Set-AerieBackupAws.ps1 -LonghornBucket my-aerie-longhorn

# Change nothing; just prove it still holds. Safe any time.
.\Set-AerieBackupAws.ps1 -LonghornBucket my-aerie-longhorn -Stage verify-only
```

The exit checks run twice over, and the split matters. `iam
simulate-principal-policy` needs no access key for the users being tested,
which is what makes the criteria checkable *before* anyone mints one — but it
evaluates identity policies only. The literal `aws s3 ls` and
`ssm get-parameters-by-path --with-decryption` checks speak as each identity
and are the authority; they run whenever `LONGHORN_AWS_*` / `RESTIC_AWS_*` are
in the environment and are skipped, loudly, when they are not.

**`PROVISION_AWS_*` is more powerful than anything else this repository
stores**, and that is worth stating rather than discovering. It creates a
bucket and attaches inline policies, so scope it —
[`iam/aerie-provisioner.policy.json`](iam/aerie-provisioner.policy.json) is
that scope, and it is the **one document here that is pasted by hand** rather
than applied by `Set-AerieSecretsIam.ps1`, for the obvious reason: the identity
that attaches policies cannot attach its own. Fill in `<LONGHORN_BUCKET>` and
`<AWS_ACCOUNT_ID>` and put it on a dedicated `aerie-provisioner` user, not on
`AdministratorAccess`.

Note the third statement. `iam:SimulatePrincipalPolicy` is easy to leave out
because nothing *provisions* with it — it is what the exit checks use to prove
a policy landed without holding the tested user's keys, and without it a run
configures everything correctly and then fails at the assertion, which reads
like a broken policy rather than a missing one.

`PROVISION_AWS_*` is also the only credential here with no in-cluster consumer,
so the cheapest posture is to delete it between runs and mint it again when the
backup path next needs repair.

The reason this is a file and not a paragraph is one easy near-miss. The ESO
user needs `GetParametersByPath` on **both** `arn:…:parameter/aerie` and
`arn:…:parameter/aerie/*`. Listing authorizes against the *path* — the bare ARN
with no trailing slash — which `/aerie/*` does not match, so the natural
"scope it to `/aerie/*`" policy denies the verify stage with
`is not authorized to perform: ssm:GetParametersByPath`. Full reasoning in
[`docs/secrets-architecture.md`](../../docs/secrets-architecture.md#the-bare-path-arn-is-not-optional).

## What a run actually does

1. **Preflight.** Parses the map, resolves the AWS CLI, checks every *required*
   value is present, checks both credential pairs are set, and — unless
   `stage: parameters-only` — that the node answers 22 and 6443. Nothing has
   been written at this point, so a missing secret costs a fast failure rather
   than a half-seeded tree.
2. **Seed.** For each mapped parameter: read the current value, skip if
   identical, otherwise `put-parameter` as a `SecureString`. Skipping unchanged
   values is what keeps re-runs from minting a new version per secret per run.
3. **Verify** — as the **ESO** credential, not the writer's: list the tree, then
   decrypt exactly one value. Listing alone never touches KMS, so it would
   happily pass with a missing `kms:Decrypt` and fail later as an ESO sync
   error on a resource nothing else can start without.
4. **Bootstrap.** Applies `namespace/external-secrets` and
   `secret/aerie-eso-bootstrap` to the cluster over SSH.

Idempotent end to end. Re-run it after rotating one value and only that
parameter changes.

## Stages

| `stage` | Use when |
|---|---|
| `both` | The normal run. |
| `parameters-only` | No cluster yet, or only rotating values. Needs no `ip_address`. |
| `bootstrap-only` | Rebuilding a cluster whose parameter tree is already correct. |

## Secrets never touch a command line

Values arrive in one JSON document (or, run by hand, as environment variables) held in memory, go to AWS through
`--cli-input-json file://` (a temp file, deleted in a `finally`), and reach the
cluster over SSH **standard input** rather than in the remote command. sshd runs
the remote command through a login shell, so anything in it is visible to every
local `ps` for as long as it runs — which is why `Invoke-NodeSsh` grew a
`-StdIn` parameter rather than the obvious heredoc.

Nothing prints a value: the console and the job summary carry parameter names
and statuses only.

## Still manual

- **Creating the IAM users themselves, and their access keys.** One-time AWS
  console work, same tier as generating `K3S_CLUSTER_TOKEN`. Their *policies*
  are no longer manual — [`Set-AerieSecretsIam.ps1`](Set-AerieSecretsIam.ps1)
  applies the committed documents, for the reason
  [above](#the-iam-policies-are-committed-not-retyped). Phase 8's
  `aerie-longhorn` is the one user that *is* created for you, because it is new
  in that phase and creating a user is not what this rule protects; its access
  key is not, because minting one means printing one.
- **Rotating the underlying credentials.** Rotation is "change the value, re-run
  this" — the re-run is scripted; deciding to rotate isn't.
