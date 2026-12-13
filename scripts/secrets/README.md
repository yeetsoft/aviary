# Secret seeding

Provision 2 of the provisioning pipeline: pushes this installation's secrets
into the AWS SSM Parameter Store tree, then plants the one bootstrap Secret the
cluster needs to read that tree back. The number is the workflow's name, not
its place; the root [`README.md`](../../README.md#provisioning-in-order) gives
the order.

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
| `parameters.house.json` (optional, not shipped) | This installation's own secrets, and the house targets of a secret it shares with the platform, same shape. `Sync-AerieSecrets.ps1` and `New-ExternalSecrets.ps1` both read it through `scripts/lib/AerieOperatorMaps.ps1`, which merges the two; a stranger's checkout, with no house file, reads the platform map unchanged. An installation that keeps it in a repository of its own points the scripts at it with `-HouseDirectory` — see [below](#pointing-the-scripts-at-your-value-files). |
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

Provision 2 reads the seed writer's pair (`SSM_AWS_ACCESS_KEY_ID`,
`SSM_AWS_SECRET_ACCESS_KEY`), the `aerie-eso` pair (`ESO_AWS_ACCESS_KEY_ID`,
`ESO_AWS_SECRET_ACCESS_KEY`), `AWS_REGION`, `NODE_SSH_PRIVATE_KEY`, the SMB
pair (`SMB_USERNAME`, `SMB_PASSWORD`), the `aerie-longhorn` pair
(`LONGHORN_AWS_ACCESS_KEY_ID`, `LONGHORN_AWS_SECRET_ACCESS_KEY`) and the hatch
host's Route53 pair (`HATCH_ROUTE53_AWS_ACCESS_KEY_ID`,
`HATCH_ROUTE53_AWS_SECRET_ACCESS_KEY`), plus the optional
`ALERT_WEBHOOK_TOKEN`. [The values document](../../docs/values.md) says what
each one is and which tab it goes on. What the seed writer and `aerie-eso` may
do is in [the policies](#the-iam-policies-are-committed-not-retyped).

The rest of what the workflow passes is listed in the same document. Optional
entries with no matching value are skipped with a note, not an error — but
`required: true` entries in [`parameters.json`](parameters.json) fail
preflight, before anything is written.

### Secrets with no issuer

Almost every secret comes from somewhere: `GH_READ_TOKEN` from
GitHub, the AWS pairs from IAM, `NODE_SSH_PRIVATE_KEY` from `ssh-keygen`.
`VM_LOG_SHIPPER_TOKEN` has no issuer at all — it's a shared secret two sides
compare, so you mint it:

```bash
./scripts/secrets/new-shared-secret.sh          # print a 256-bit hex token
./scripts/secrets/new-shared-secret.sh --set    # or write it straight to the repo (needs gh)
```

Hex, not base64, because the value ends up as an HTTP header, a Windows
Scheduled Task argument, and an environment variable, and hex is the
one encoding none of the three quote or wrap.

**Two holders must have the same value:**

| Holder | Gets it from | After a change |
|---|---|---|
| The per-VM console-log Scheduled Task on each Hyper-V host | `provision-0-new-node.yml` | applied on that VM's next build / `recreate_vm` |
| The receiver you run, at `VM_LOG_SHIPPER_URL` | you | whatever your receiver needs to reload it |

`--set` never shows the value, so it cannot reach your receiver that way. For
this token, mint without `--set` and enter the value in both places.

A receiver that checks the token refuses a shipper whose value does not match,
and the shipper's copy on the host keeps the lines.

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
(`aerie-eso`, the seed writer), CNPG's WAL user from Phase 4, Phase 8's
pair, the certificate solver's, and the backup user's own bucket — with
`<AWS_REGION>`, `<AWS_ACCOUNT_ID>`, `<PARAMETER_PREFIX>`, `<WAL_BUCKET>`,
`<LONGHORN_BUCKET>`, `<HOSTED_ZONE_ID>` and `<RESTIC_BUCKET>` left as
placeholders, so nothing installation-specific is committed.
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
| [`iam/aerie-route53.policy.json`](iam/aerie-route53.policy.json) | the user cert-manager answers DNS challenges as — once per zone | `aerie-acme-dns01-route53` | change TXT records named `_acme-challenge.*` on one hosted zone, list that zone's records, and poll a change |
| [`iam/aerie-restic-bucket.policy.json`](iam/aerie-restic-bucket.policy.json) | the backup user | `aerie-restic-repository-s3` | list one bucket, and read, write and delete its objects — what restic needs |

The `aerie-parameter-export-read` row is an **addition**, not a replacement: it
attaches a second inline policy beside the bucket policy Phase 0 gave that
user. Inline policies union and `put-user-policy` overwrites by name, so it
never touches the bucket policy. The reason `aerie-restic` gets the tree at all
is that the repository that identity writes to *contains* the tree, so a
credential that can read the tree and one that can read the repo holding it
have the same blast radius, and one fewer IAM user is one fewer thing to
rotate.

The last two rows are **asked for by name**: a default run attaches neither.

- **The Route53 document** is for a newcomer who has no solver user yet.
  `-Route53UserName` with `-Route53HostedZoneId` fills it in for the zone the
  first issuer solver names. `-HatchRoute53UserName` with
  `-HatchRoute53HostedZoneId` fills in the *same file* for the second solver's
  zone, which may be in another account — a Route53 ARN carries no account.
  The permissions are the three cert-manager's solver needs, and the comment in
  [`cluster-issuers.yaml`](../../deploy/cluster/infrastructure/config/cluster-issuers.yaml)
  says why each is there.
- **The restic bucket document** is for a newcomer who has no bucket policy on
  the backup user yet. `-ResticBucketUserName` with `-ResticBucket` fills it
  in. It unions with whatever Phase 0 gave that user, so **an installation
  whose backups already work should not attach it**. The bucket is neither the
  WAL bucket nor the Longhorn one, and the script refuses either.
- **Both are guarded.** Before it writes either, the script reads the user's
  inline policy of that name. The same document is reported unchanged and not
  written. A different one stops the run, naming the user and the policy, and
  nothing is replaced. A read that fails for any other reason stops it too.
  The older rows are not guarded: repairing `aerie-eso` by overwriting it is
  what this script is for.

### Phase 8's backup bucket, and the one credential that outranks the others

[`Set-AerieBackupAws.ps1`](Set-AerieBackupAws.ps1) does the backup-bucket
setup end to end — the dedicated bucket Longhorn backs up into, the
`aerie-longhorn` user scoped to it, the two
policies above (delegated to `Set-AerieSecretsIam.ps1`, so the rendering engine
has one implementation), and then the step's own exit criteria asserted rather
than assumed. Dispatch it from **Actions → *Provision 6: Backup AWS resources***.

Its place in the order: after Provision 5 and **before Provision 1**, because
Provision 2 seeds the Longhorn and restic keys it makes, and it needs no node.
Run it again as `verify-only` once Provision 1 has run and those keys exist,
and before Provision 2.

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

- **Creating the IAM users themselves, their access keys, and the buckets and
  hosted zones.** One-time AWS console work, same tier as generating
  `K3S_CLUSTER_TOKEN`. Their *policies*, including the certificate solver's
  and the backup user's bucket policy, are no longer manual — [`Set-AerieSecretsIam.ps1`](Set-AerieSecretsIam.ps1)
  applies the committed documents, for the reason
  [above](#the-iam-policies-are-committed-not-retyped). Phase 8's
  `aerie-longhorn` is the one user that *is* created for you, because it is new
  in that phase and creating a user is not what this rule protects; its access
  key is not, because minting one means printing one.
- **Rotating the underlying credentials.** Rotation is "change the value, re-run
  this" — the re-run is scripted; deciding to rotate isn't.
