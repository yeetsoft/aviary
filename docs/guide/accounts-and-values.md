# Accounts and values

This page creates each outside account the platform uses and sets every
variable and secret your install reads, so that you know where each value comes
from. When you finish, your repository's Variables and Secrets tabs hold every
value the cluster needs, and two preflight runs say so. The cluster itself is
not installed here. A later page does that.

Two values cannot be real yet. The Grafana token is made inside Grafana, which
does not exist until the cluster runs, so you set a placeholder now. The
Tailscale operator's client is made by hand after a layer of the cluster runs,
so you skip it now. Both are said again where they come up.

Words such as YeetBox, node and cluster are explained in
[Concepts](concepts.md).

Names in angle brackets, such as `<name>`, stand in for values this guide
cannot know. Wherever you see one, put your own. Examples use `example.com`,
`192.0.2.x` and the account number `123456789012`, which belong to no one.

## Before you begin

- Finish [Build a node](build-a-node.md), including its step 11. This page
  reuses the key pair, the time server and the domain you set there.
- Have your worksheet from [Before you start](before-you-start.md) to hand. It
  holds the floating address, the domain, the Hatch host, the region, the
  time zone and the three bucket names. This page asks for every one.
- Get a copy of Aviary's own files at the release tag you are installing, and
  open a PowerShell window in its top folder. Two commands below run scripts
  from its `scripts/secrets/` folder. The starter you pushed in
  [Your repository](your-repository.md) does not carry that folder.
- Install PowerShell 7, the program called `pwsh`. The minting commands in
  step 3 need it. Windows PowerShell 5.1, which comes with Windows, lacks one
  of the functions they call.
- Have an AWS sign-in that can create IAM users and S3 buckets. IAM is AWS's
  service for users and their permissions. S3 is its file storage.
- Do the AWS steps in step 4 in the order given. Several depend on the one
  before.

## How each step says what the writer did

Every step ends with a line that begins "Written from:". It says whether the
person who wrote the step ran it or only read about it. "Read, not run" means
the checks and the messages come from Aviary's own workflows, scripts and
README files, and nobody has yet seen their output on your computer. If a
step's output differs from what the page says, trust your computer and fix the
page. A step the writer has run says "run on" and names the computer and the
date.

Only the two minting commands in step 3 and the two `-Render` commands in
step 4.4 were run. Everything else on this page is "read, not run". That includes every
screen of GitHub, AWS, Google and Tailscale: the writer never opened one, and
those companies move their screens often. Look for the setting by name if a
button is not where the page says.

## How to set a value

Every value on this page goes in your repository: Settings, Secrets and
variables, Actions. The page has two tabs, **Variables** and **Secrets**. A
value on the wrong tab reads as empty, and the run says it is not set. Each
table below gives the tab. Choose New repository variable or New repository
secret, type the name exactly, with its capitals, and paste the value.

GitHub does not show a secret again after you save it. Keep each one where you
minted it until the page says it is safe to let go.

[The values list](../values.md) is the one place that says what each value is
for. This page links every name to its row there and does not repeat the row.
Read the row when you want the full reason.

## What am I doing?

1. Check the values you already set on the last page.
2. Decide the values only you can choose.
3. Mint three secrets.
4. Set up Amazon Web Services: region, zones, users, policies, buckets and keys.
5. Make the GitHub tokens, each with its exact scopes.
6. Make the Google sign-in client.
7. Prepare the file share.
8. Choose the alert webhook.
9. Set up Tailscale, if you use it.
10. Set the Grafana token's placeholder.
11. Run `Provision 2` as a preflight.
12. Run `Provision 4` as a preflight.

## 1. Values already set on the last page

These are the values [Build a node](build-a-node.md) set in its steps 2 and 3.
Do not set them again. Check that each is still there.

| Name | Tab | Set in |
|---|---|---|
| [`NODE_SSH_PUBLIC_KEY`](../values.md#NODE_SSH_PUBLIC_KEY) | Variables | Step 2 |
| [`NODE_SSH_PRIVATE_KEY`](../values.md#NODE_SSH_PRIVATE_KEY) | Secrets | Step 2 |
| [`NTP_SERVER`](../values.md#NTP_SERVER) | Variables | Step 2 |
| [`DOMAIN`](../values.md#DOMAIN) | Variables | Step 2 |
| [`VM_LOG_SHIPPER_URL`](../values.md#VM_LOG_SHIPPER_URL) | Variables | Step 3, only if you chose a log receiver |
| [`VM_LOG_SHIPPER_TOKEN`](../values.md#VM_LOG_SHIPPER_TOKEN) | Secrets | Step 3, only if you chose a log receiver |

The last two go together. Set both or neither.

You know it worked when the Variables tab lists the first, third and fourth
names, and the Secrets tab lists the second. If you chose a log receiver, the
last two are there as well.

Written from: read, not run.

## 2. Values you decide

None of these has an issuer. You choose them, and most are already on your
worksheet from [Before you start](before-you-start.md). All of them are
variables.

| Name | What to choose | On one node |
|---|---|---|
| [`ACME_EMAIL`](../values.md#ACME_EMAIL) | An address you read. Let's Encrypt, the service that issues your certificates, writes to it before a certificate expires. | Same |
| [`INGRESS_VIP`](../values.md#INGRESS_VIP) | The floating address from your worksheet. | Same |
| [`NODE_INTERFACE`](../values.md#NODE_INTERFACE) | The name of the network card inside the node. Log in with `ssh aerie@<address>` and run `ip -o -4 addr show scope global`. The name is the second word on the row, such as `eth0`. | Same |
| [`TZ`](../values.md#TZ) | The time zone name from your worksheet, such as `America/New_York`. | Same |
| [`HATCH_HOST`](../values.md#HATCH_HOST) | The Hatch host from your worksheet, such as `hatch.example.com`. | Same |
| [`LONGHORN_REPLICA_COUNT`](../values.md#LONGHORN_REPLICA_COUNT) | How many copies of each storage volume the cluster keeps: `1`, `2` or `3`. It must not exceed your node count. | `1` |
| [`POSTGRES_INSTANCES`](../values.md#POSTGRES_INSTANCES) | How many database servers run: `1`, `2` or `3`. It must not exceed your node count. | `1` |
| [`K3S_SERVER_ADDRESSES`](../values.md#K3S_SERVER_ADDRESSES) | The reserved address of every node, as a list in square brackets with each address in double quotes: `["192.0.2.21","192.0.2.22","192.0.2.23"]`. | One address: `["192.0.2.21"]` |
| [`WINDOWS_EXPORTER_TARGETS`](../values.md#WINDOWS_EXPORTER_TARGETS) | The fixed address of every YeetBox, each followed by `:9182`, in the same list form: `["192.0.2.11:9182","192.0.2.12:9182","192.0.2.13:9182"]`. | One address: `["192.0.2.11:9182"]` |

The two lists must be exact. Use double quotes and square brackets. A list
with single quotes, or without the brackets, fails the check in step 12.

Set each of these nine now, on the Variables tab.

**What a one-node install sets differently** is the last column: one replica,
one database server and one address in each list. Aviary's manifests are
written for three nodes, so one node is not a tested path. Two files show why:

- `deploy/cluster/hatch/database/cluster.yaml` fixes `instances: 3` as a
  literal, not from the instance count above, and requires each instance on a
  different node. On one node, two of the three Hatch database instances
  cannot be placed and stay Pending.
- Grafana, Uptime Kuma and Alertmanager keep their data on volumes of the
  `longhorn-r3` storage class. It names three replicas as a literal, whatever
  you set above. The file that defines it says a volume reads Degraded until a
  third node exists.

What the Hatch layer then reports, and whether anything else notices, is
unchecked. Nobody has run a one-node cluster for this page.

You know it worked when the Variables tab lists all nine names.

Written from: read, not run. The one-node findings come from reading the two
files named above.

## 3. Secrets you mint

Three secrets have no issuer. You make them yourself, on your own computer,
with a command that draws random bytes. Open PowerShell 7 and run one command at
a time. Each prints one line. Copy that line straight into the Secrets tab,
under the name in the table. Do not put it in a file, an email or a chat.

| Name | Tab | Command |
|---|---|---|
| [`K3S_CLUSTER_TOKEN`](../values.md#K3S_CLUSTER_TOKEN) | Secrets | the first, below |
| [`HATCH_SECRET_KEY`](../values.md#HATCH_SECRET_KEY) | Secrets | the second, below |
| [`RESTIC_PASSWORD`](../values.md#RESTIC_PASSWORD) | Secrets | the second, below, run again |

The first command makes 64 lowercase hexadecimal characters. That is 32 random
bytes written in base 16:

```powershell
[Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLower()
```

The second makes 44 characters: 32 random bytes written in base 64. Run it once
for the Hatch key and once more for the backup password. They must be two
different values:

```powershell
[Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
```

When you have saved all three, run `Clear-Host` and close the window, so the
values are not left on the screen.

**Keep the backup password on paper, off the computer.** Write it down by hand
from the screen, or print it from a document you do not save. Then keep the
paper somewhere that a fire or a theft at your home would not reach along with
the computers. The reasons are in
[the disaster-recovery page](../disaster-recovery.md#the-root-of-trust), and they
are these:

- The first backup run creates the backup repositories under this password.
  restic, the backup program, cannot open them without it. It has no recovery
  key, no escrow and no support line.
- The cluster's own copy of every secret is kept inside the backup. After a
  disaster, the paper is the only thing that opens the box that holds the other
  copy.
- GitHub's secrets can be written but never read back, so GitHub cannot give it
  to you again.

A password that is lost cannot be recovered. Hatch's secret key is the same
kind of value on a smaller scale: keep a copy outside the cluster, because
what it seals cannot be opened without it.

You know it worked when the Secrets tab lists the three names, and the paper
copy of the backup password is in your hand.

Written from: run on macOS with PowerShell 7.6.6 on 2026-12-13. The first
command printed 64 characters, all lowercase hexadecimal. The second printed 44
characters. The paper advice is from the disaster-recovery page, read, not run.

## 4. Amazon Web Services

Amazon Web Services, called AWS from here, holds your backups, your parameter
tree and the proof of domain ownership that certificates need. This is the
longest step. Do its parts in order.

Aviary uses eight IAM users, each with the least permission its job needs. An
access key has two halves: an id that names the user, and a secret that proves
it. The id goes on the Variables tab and the secret on the Secrets tab. An id
names an identity and does not authenticate one, so an id left unmasked in a
run log tells you which user was refused.

| User | What it does | Its id and secret |
|---|---|---|
| `aerie-ssm-seed` | Writes the parameter tree | [`SSM_AWS_ACCESS_KEY_ID`](../values.md#SSM_AWS_ACCESS_KEY_ID) and [`SSM_AWS_SECRET_ACCESS_KEY`](../values.md#SSM_AWS_SECRET_ACCESS_KEY) |
| `aerie-eso` | Lets the cluster read the tree back | [`ESO_AWS_ACCESS_KEY_ID`](../values.md#ESO_AWS_ACCESS_KEY_ID) and [`ESO_AWS_SECRET_ACCESS_KEY`](../values.md#ESO_AWS_SECRET_ACCESS_KEY) |
| `aerie-cert-manager` | Answers certificate challenges in your domain's zone | [`AWS_ACCESS_KEY_ID`](../values.md#AWS_ACCESS_KEY_ID) and [`AWS_SECRET_ACCESS_KEY`](../values.md#AWS_SECRET_ACCESS_KEY) |
| `aerie-hatch-cert-manager` | Answers certificate challenges in the Hatch host's zone | [`HATCH_ROUTE53_AWS_ACCESS_KEY_ID`](../values.md#HATCH_ROUTE53_AWS_ACCESS_KEY_ID) and [`HATCH_ROUTE53_AWS_SECRET_ACCESS_KEY`](../values.md#HATCH_ROUTE53_AWS_SECRET_ACCESS_KEY) |
| `aerie-cnpg` | Archives database logs to the WAL bucket | [`CNPG_AWS_ACCESS_KEY_ID`](../values.md#CNPG_AWS_ACCESS_KEY_ID) and [`CNPG_AWS_SECRET_ACCESS_KEY`](../values.md#CNPG_AWS_SECRET_ACCESS_KEY) |
| `aerie-restic` | Writes the backup repository | [`RESTIC_AWS_ACCESS_KEY_ID`](../values.md#RESTIC_AWS_ACCESS_KEY_ID) and [`RESTIC_AWS_SECRET_ACCESS_KEY`](../values.md#RESTIC_AWS_SECRET_ACCESS_KEY) |
| `aerie-provisioner` | Makes the Longhorn bucket and user, once | The provisioner pair, set in step 4.7 |
| `aerie-longhorn` | Writes volume backups to the Longhorn bucket | [`LONGHORN_AWS_ACCESS_KEY_ID`](../values.md#LONGHORN_AWS_ACCESS_KEY_ID) and [`LONGHORN_AWS_SECRET_ACCESS_KEY`](../values.md#LONGHORN_AWS_SECRET_ACCESS_KEY) |

Keep the `aerie-` prefix on every user name. The provisioner's policy reaches
only users whose names begin `aerie-`. The seed user's name, `aerie-ssm-seed`,
is a name this guide chooses and the scripts accept. You may use another, as
long as you pass it to the policy script in step 4.4.

### 4.1 Region and zones

Choose the region that holds your parameter tree and your buckets, from your
worksheet. All three buckets and the tree go in this one region.

| Name | Tab | What to put in it |
|---|---|---|
| [`AWS_REGION`](../values.md#AWS_REGION) | Variables | The region code, such as `us-east-1`. |
| [`ROUTE53_HOSTED_ZONE_ID`](../values.md#ROUTE53_HOSTED_ZONE_ID) | Variables | The id of the public hosted zone for your domain. |
| [`HATCH_ROUTE53_HOSTED_ZONE_ID`](../values.md#HATCH_ROUTE53_HOSTED_ZONE_ID) | Variables | The id of the public hosted zone that holds the Hatch host. It may be the same zone, or a zone in another AWS account. |

In the AWS console, open Route 53, then Hosted zones. Each zone's id is on its
row, and it begins with the letter Z. Give the id alone. The console sometimes shows
`/hostedzone/<id>`, and the part after the last slash is the id. A zone must be
public.

You know it worked when the three values are saved, and the two ids each begin
with the letter Z and have no slash.

Written from: read, not run.

### 4.2 Create the users

Create the users in the AWS console: IAM, Users, Create user. Give each a name
from the table above and no console access. Create these six now:

- `aerie-ssm-seed`
- `aerie-eso`
- `aerie-cert-manager`
- `aerie-cnpg`
- `aerie-restic`
- `aerie-provisioner`

Give them no permissions yet. Policies come in the next two parts.

`aerie-longhorn` is not made by hand. The `Provision 6` run in step 4.7 makes
it.

Create `aerie-hatch-cert-manager` in the account that holds the Hatch host's
zone. If both zones are in one account, create it there with the others.

If you prefer a terminal, the same command works for each user, signed in as an
administrator of that account:

```
aws iam create-user --user-name <name>
```

You know it worked when the IAM Users list shows the users, and
`aerie-hatch-cert-manager` shows in the right account.

Written from: read, not run.

### 4.3 Get the committed policy documents

A policy is the list of things a user may do. Aviary commits one policy
document for each user, so you attach the documents and write none. They sit in
`scripts/secrets/iam/` in Aviary's repository, and the table is the one in
[`scripts/secrets/README.md`](../../scripts/secrets/README.md#the-iam-policies-are-committed-not-retyped).

| User | Document to attach | Attached as |
|---|---|---|
| `aerie-eso` | [`aerie-eso.policy.json`](../../scripts/secrets/iam/aerie-eso.policy.json) | `aerie-secrets-read` |
| `aerie-ssm-seed` | [`seed-writer.policy.json`](../../scripts/secrets/iam/seed-writer.policy.json) | `aerie-secrets-seed` |
| `aerie-cnpg` | [`aerie-cnpg.policy.json`](../../scripts/secrets/iam/aerie-cnpg.policy.json) | `aerie-cnpg-wal-s3` |
| `aerie-cert-manager` | [`aerie-route53.policy.json`](../../scripts/secrets/iam/aerie-route53.policy.json) | `aerie-acme-dns01-route53` |
| `aerie-hatch-cert-manager` | the same [`aerie-route53.policy.json`](../../scripts/secrets/iam/aerie-route53.policy.json), filled in with the other zone | `aerie-acme-dns01-route53` |
| `aerie-restic` | [`aerie-restic-bucket.policy.json`](../../scripts/secrets/iam/aerie-restic-bucket.policy.json) | `aerie-restic-repository-s3` |
| `aerie-provisioner` | [`aerie-provisioner.policy.json`](../../scripts/secrets/iam/aerie-provisioner.policy.json) | pasted by hand, step 4.5 |
| `aerie-longhorn` | `aerie-longhorn.policy.json`, attached by `Provision 6` | `aerie-longhorn-backup-s3` |

`Provision 6` runs the same script. It attaches `aerie-longhorn`'s document, and
it gives `aerie-restic` a second policy, `aerie-parameter-export-read`, which
lets the backup copy the parameter tree. You attach neither yourself.

You know it worked when you have the folder open and see the documents named
in the table.

Written from: read, not run. The table is the one in the secrets README.

### 4.4 Attach the policies with Set-AerieSecretsIam.ps1

The script fills each document's placeholders in with your account number,
region and bucket names, then attaches it to its user as an inline policy. It
attaches to users that already exist, which is why step 4.2 came first. It
needs the AWS CLI, signed in as someone who can write IAM. It must not be the
seed user, and it must not be any other user in the table.

You need the names of the WAL bucket and the restic bucket here. They are the
two buckets you make in step 4.6. Choose the names now, from your worksheet, and
use them in both places. Run this from the top folder of your copy of Aviary:

```powershell
.\scripts\secrets\Set-AerieSecretsIam.ps1 `
    -AwsRegion <region> `
    -SeedWriterUserName aerie-ssm-seed `
    -CnpgUserName aerie-cnpg -WalBucket <WAL bucket name> `
    -Route53UserName aerie-cert-manager -Route53HostedZoneId <your domain's zone id> `
    -ResticBucketUserName aerie-restic -ResticBucket <restic bucket name>
```

Without an `-EsoUserName` the script attaches the read policy to `aerie-eso`,
which is what you want here. Two of the documents, the certificate solver's and
the restic bucket's, are guarded. If the user already holds a policy of the same
name with a different document, the script stops and replaces nothing.

If the Hatch host's zone is in the same account, add
`-HatchRoute53UserName aerie-hatch-cert-manager -HatchRoute53HostedZoneId
<the Hatch host's zone id>` to that command. If it is in another account, sign
the AWS CLI in to that account and run this instead. The empty `-EsoUserName`
keeps the script from attaching the read policy there:

```powershell
.\scripts\secrets\Set-AerieSecretsIam.ps1 `
    -AwsRegion <region> `
    -EsoUserName '' `
    -HatchRoute53UserName aerie-hatch-cert-manager -HatchRoute53HostedZoneId <the Hatch host's zone id>
```

**You can see exactly what the script would attach before you attach it.** Add
`-Render -AwsAccountId <your account number>` to either command. It then prints
each policy as JSON and changes nothing. It needs no AWS CLI and no sign-in. If
you cannot run the script, paste each printed document into the console, on its
user, under IAM, Users, Add permissions, Create inline policy, JSON. Use the
policy name from the table in step 4.3.

You know it worked when the script ends without an error and each user's
Permissions tab lists its inline policy under the name in the table. With
`-Render`, it worked when the JSON for each user prints and no `<placeholder>`
is left in it.

Written from: run on macOS with PowerShell 7.6.6 on 2026-12-13, for the two
`-Render` forms only. Both printed the documents for the users named above,
with the account number, region, bucket names and zone ids filled in. The
attaching form is read, not run.

### 4.5 Paste the provisioner's policy by hand

`aerie-provisioner` can create a bucket and attach policies, so it is the most
powerful user here. Its document is the one that
`Set-AerieSecretsIam.ps1` does not attach, because the identity that attaches
policies cannot attach its own.

Open [`aerie-provisioner.policy.json`](../../scripts/secrets/iam/aerie-provisioner.policy.json)
and copy its text. Replace `<LONGHORN_BUCKET>` with the name you chose for the
Longhorn bucket, and `<AWS_ACCOUNT_ID>` with your twelve-digit account number.
In the console, open the user `aerie-provisioner`, choose Add permissions,
Create inline policy, then JSON, and paste it. Name it anything. Do not use the
`AdministratorAccess` policy for this user.

You can find your account number with this command, or at the top right of the
console:

```
aws sts get-caller-identity --query Account --output text
```

You know it worked when the user's Permissions tab lists the policy, and its
text no longer holds either `<` placeholder.

Written from: read, not run.

### 4.6 Create the two buckets no script creates

Aviary makes one bucket for you, the Longhorn one, in step 4.7. You make the
other two by hand: the WAL bucket and the restic bucket. They must be three
different buckets, so use the names you chose on your worksheet. Make each with
the same settings the script gives the Longhorn bucket:

1. **Region:** the region from step 4.1.
2. **Block all public access:** on.
3. **Default encryption:** server-side encryption with Amazon S3 managed keys.
   The console calls the algorithm AES256 in places.
4. **Bucket versioning:** enabled.
5. **A lifecycle rule** that expires noncurrent versions after 30 days and
   deletes incomplete multipart uploads after 7 days. It must not expire any
   current object. A rule that did would delete the backups it protects.

In the console, open S3, then Create bucket. Set items 1 to 4 on the creation
form, then open the bucket's Management tab to add the rule in item 5.

Then set these two values:

| Name | Tab | What to put in it |
|---|---|---|
| [`WAL_BUCKET`](../values.md#WAL_BUCKET) | Variables | The WAL bucket's name alone, such as `example-wal`. |
| [`RESTIC_S3_REPOSITORY`](../values.md#RESTIC_S3_REPOSITORY) | Variables | `s3:s3.<region>.amazonaws.com/<restic bucket name>`, with your region and the restic bucket's name. |

The restic value holds the region in its address on purpose. The Longhorn
bucket's name is set in the next part, when its bucket exists.

You know it worked when both buckets appear in the S3 list in the right region,
each with versioning on, and the two values are saved.

Written from: read, not run.

### 4.7 Run Provision 6 to make the Longhorn bucket

`Provision 6` creates the Longhorn bucket and the `aerie-longhorn` user, and
attaches `aerie-longhorn`'s policy and `aerie-restic`'s parameter-read policy.
It then checks, with AWS's own policy simulator, that they landed. It needs two
things you have already made: the provisioner's key, and `aerie-restic` with its
bucket policy.

First make the provisioner's access key. In the console, open the user
`aerie-provisioner`, then Security credentials, then Create access key. Choose
the use case "Command Line Interface (CLI)". Or run, in one terminal you will
close afterwards:

```
aws iam create-access-key --user-name aerie-provisioner --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
```

It prints the id and the secret once. Set the pair now. This id and secret are
called the provisioner pair.

| Name | Tab | What to put in it |
|---|---|---|
| [`PROVISION_AWS_ACCESS_KEY_ID`](../values.md#PROVISION_AWS_ACCESS_KEY_ID) | Variables | The key's id. |
| [`PROVISION_AWS_SECRET_ACCESS_KEY`](../values.md#PROVISION_AWS_SECRET_ACCESS_KEY) | Secrets | The key's secret. |

Then, in your repository, choose Actions, then **Provision 6: Backup AWS
resources**, then Run workflow. It has six fields:

| Field | What to type |
|---|---|
| `host` | The runner label from step 8 of [Prepare a YeetBox](prepare-a-yeetbox.md). Any YeetBox's runner works. |
| `longhorn_bucket` | The Longhorn bucket's name from your worksheet. It must be the name you put in the provisioner's policy in step 4.5. |
| `stage` | `both`. |
| `longhorn_user` | Keep the default, `aerie-longhorn`. |
| `restic_user` | Keep the default, `aerie-restic`. |
| `parameter_prefix` | Leave it blank. |

When the run is green, set the Longhorn bucket's name:

| Name | Tab | What to put in it |
|---|---|---|
| [`LONGHORN_BACKUP_BUCKET`](../values.md#LONGHORN_BACKUP_BUCKET) | Variables | The same name you gave `longhorn_bucket`. |

You know it worked when the run goes green and its log says
`Exit criteria met.` The run skips two checks that speak as
`aerie-longhorn` and `aerie-restic` themselves, because their keys do not
exist yet. It says so on lines that begin with the word SKIP, and that is expected on this
first run.

The provisioner pair is the most powerful credential in the repository. Its only
job is this run. The cheapest safe habit is to delete the access key in the
console once you are done, and to make a new one the next time the backup path
needs repair.

Written from: read, not run.

### 4.8 Make the remaining access keys

Now make an access key for each of the other seven users, one at a time, the
same way as in step 4.7: `aerie-ssm-seed`, `aerie-eso`, `aerie-cert-manager`,
`aerie-hatch-cert-manager`, `aerie-cnpg`, `aerie-restic` and `aerie-longhorn`.
`aerie-hatch-cert-manager`'s key is made in whichever account holds its zone.

Set each pair as the table at the start of step 4 says: the id on the Variables
tab and the secret on the Secrets tab. Do each pair before you close the
terminal that printed it, because AWS shows the secret once.

Make a separate Hatch user even when both zones are in one account. The
script attaches one policy of that name to each user, scoped to one zone. The
values list notes that one key seeded twice is also correct, when its policy
covers both zones. This page does not walk that path.

You know it worked when the Variables tab lists seven ids, one for each user
above, and the Secrets tab lists seven matching secrets. The provisioner pair
from step 4.7 makes eight of each in all.

Written from: read, not run.

## 5. GitHub tokens

Your install uses GitHub tokens to pull private images, to let the cluster read
your repository and to let image automation commit to the second repository.
Each token below has its own exact scopes. A scope is one permission a token is
given. Give a token what the row says and nothing more.

Make every token under your own account: GitHub, your profile picture,
Settings, Developer settings, Personal access tokens. A **fine-grained** token
is limited to named repositories and the permissions you choose. A **classic**
token has coarser scopes. Choose an expiry you will remember, and write the
date on your worksheet. A token that expires is a run that fails.

| Name | Tab | What to put in it |
|---|---|---|
| [`GHCR_PULL_USERNAME`](../values.md#GHCR_PULL_USERNAME) | Variables | The GitHub username the token below belongs to. |
| [`GHCR_PULL_TOKEN`](../values.md#GHCR_PULL_TOKEN) | Secrets | A **classic** token with one scope, `read:packages`. A fine-grained token cannot pull from GitHub's container registry. The account must be able to read the packages of both registries named below. |
| [`GH_READ_TOKEN`](../values.md#GH_READ_TOKEN) | Secrets | A **fine-grained** token for your first repository alone, with Actions: Read-only and Contents: Read-only. GitHub adds Metadata: Read-only itself. |
| [`SITE_GIT_USERNAME`](../values.md#SITE_GIT_USERNAME) | Variables | The GitHub username the token below belongs to. |
| [`SITE_GIT_TOKEN`](../values.md#SITE_GIT_TOKEN) | Secrets | A **fine-grained** token for your second repository, the site repository, alone, with Contents: Read and write. |
| [`FLUX_GITHUB_TOKEN`](../values.md#FLUX_GITHUB_TOKEN) | Secrets | A **fine-grained** token for your first repository alone, with Contents: Read-only. Your first repository is private, so set it. |

The rest of this section is plain text values from your repositories and your
worksheet:

| Name | Tab | What to put in it |
|---|---|---|
| [`SITE_REPO_URL`](../values.md#SITE_REPO_URL) | Variables | The address of the site repository, such as `https://github.com/<owner>/<site repository>`, with no `.git` at the end. |
| [`AERIE_REPO_OWNER`](../values.md#AERIE_REPO_OWNER) | Variables | The owner of your first repository. Optional, but set it with the next. |
| [`AERIE_REPO_NAME`](../values.md#AERIE_REPO_NAME) | Variables | The name of your first repository. |
| [`LOG_FORWARDS`](../values.md#LOG_FORWARDS) | Variables | Optional. Namespaces whose logs are also sent to a remote OpenSearch, as one line of JSON. Leave it unset to send nothing. [How to set it](../monitoring-alerting-architecture.md#forwarding-logs-to-another-opensearch). |
| [`LOG_FORWARD_SECRET`](../values.md#LOG_FORWARD_SECRET) | Variables | Optional. The name of the Secret holding the AWS key those forwards sign with. `fluent-bit-log-forward` when unset. |
| [`IMAGE_REGISTRY`](../values.md#IMAGE_REGISTRY) | Variables | Where the images you build yourself live: `ghcr.io/<your owner>`. |
| [`PLATFORM_IMAGE_REGISTRY`](../values.md#PLATFORM_IMAGE_REGISTRY) | Variables | Where Aviary's own images live: `ghcr.io/<owner>`, using the `<owner>` of `<owner>/<repo>` from [Your repository](your-repository.md). If you build Aviary's images from a fork of your own, name yourself instead. |

Two more names appear in the values list, and you set neither:

- [`INSTALLATION_SECRETS_JSON`](../values.md#INSTALLATION_SECRETS_JSON) is for
  an installation that carries secrets of its own. The starter passes the
  platform's secrets by name, and this guide adds none of your own. Leave it
  unset.
- [`HATCH_IMAGE_TAG`](../values.md#HATCH_IMAGE_TAG) is not a repository
  variable. It comes from the site repository, and image automation keeps it
  current. There is nothing to set.

You know it worked when this step has added seven names to the Variables tab:
the two usernames and the five values in the second table. It has added four
names to the Secrets tab: the four tokens.

Written from: read, not run. The scopes come from the values list's rows and
from Aviary's workflows.

## 6. The Google sign-in client

The standalone Hatch lets people sign in with a Google account. You make that
sign-in in Google's own console, as a client that only Hatch uses.

1. Open [console.cloud.google.com](https://console.cloud.google.com). Create a
   project, or choose one you already own.
2. Open APIs and Services, then Credentials. Google asks you to set up an
   OAuth consent screen the first time. Follow its prompts. It is the page
   people see when they sign in.
3. Choose Create credentials, then OAuth client ID.
4. For Application type, choose **Web application**.
5. Under Authorized redirect URIs, add
   `https://<Hatch host>/api/auth/google/callback`. Use the Hatch host from step
   2, with no slash at the end. Google refuses a sign-in whose address does not
   match this one exactly.
6. Choose Create. Google shows a client id and a client secret.

| Name | Tab | What to put in it |
|---|---|---|
| [`HATCH_GOOGLE_CLIENT_ID`](../values.md#HATCH_GOOGLE_CLIENT_ID) | Variables | The client id. |
| [`HATCH_GOOGLE_CLIENT_SECRET`](../values.md#HATCH_GOOGLE_CLIENT_SECRET) | Secrets | The client secret. |

The two travel together. Google issues them as a pair, and they are rotated as
a pair.

You know it worked when Google lists the client under Credentials, its
redirect URI is the one above, and both values are saved.

Written from: read, not run. Google's screens were not opened.

## 7. The file share

Backups go to two places. One is AWS. The other is a folder on a share on your
own network, so that a copy survives losing the AWS account. Every node mounts
the share, so it must answer from the nodes' network.

Make the share on your network storage box or a Windows computer, and a folder
inside it for the backups. Make a user for it, with read and write access to
that folder. The platform mounts the folder, and it does not make it. The
folder must not be the root of the share. A backup subpath left empty would make
the whole share the repository.

| Name | Tab | What to put in it |
|---|---|---|
| [`SHARE_HOST`](../values.md#SHARE_HOST) | Variables | The name or address of the computer that holds the share, such as `nas.example.com`. Every node must reach it by this. |
| [`SHARE_NAME`](../values.md#SHARE_NAME) | Variables | The name of the share, such as `backups`. |
| [`RESTIC_LOCAL_SUBPATH`](../values.md#RESTIC_LOCAL_SUBPATH) | Variables | The folder inside the share, such as `restic-repo`. |
| [`SMB_USERNAME`](../values.md#SMB_USERNAME) | Variables | The share user's name. |
| [`SMB_PASSWORD`](../values.md#SMB_PASSWORD) | Secrets | That user's password. |

A share that lets guests in still takes a name and a password here.

You know it worked when you can open the share from another computer on your
network, as that user, and write a file into the folder. Delete the file after.

Written from: read, not run. The folder's need to exist first is read from the
manifest that mounts it. The mount itself is unchecked.

## 8. The alert webhook

Every alert is sent to one address, a webhook. A webhook is an address that
accepts messages from other programs. Aviary ships no receiver, and this guide
recommends no product. It is yours to choose or build.

| Name | Tab | What to put in it |
|---|---|---|
| [`ALERT_WEBHOOK_URL`](../values.md#ALERT_WEBHOOK_URL) | Variables | The whole address, such as `https://alerts.example.com/hooks/cluster`. |
| [`ALERT_WEBHOOK_TOKEN`](../values.md#ALERT_WEBHOOK_TOKEN) | Secrets | A token the receiver expects, if it asks for one. Optional. |

Check four things about your receiver before you set the address:

- It takes two kinds of message at the same address. Alertmanager sends one JSON
  shape, and Uptime Kuma sends another. The receiver tells them apart by their
  fields. [The monitoring page](../monitoring-alerting-architecture.md#what-the-receiver-gets)
  shows both.
- The address is printed in run logs. Do not put a password or a token in it.
- Uptime Kuma sends the token as a bearer header. **Alertmanager sends no token
  at all.** So the receiver must accept a request that has none, or every alert
  from Alertmanager is refused. That makes the token a weak guard, so give the
  receiver another reason to trust the request, such as an address that only your
  network can reach.
- If the receiver asks for no token, leave the secret out.

You know it worked when you can send a test request to the address from a
computer on your network, and the receiver shows it. A test from Uptime Kuma's
own screen has `msg` alone, and that is normal.

One more secret belongs beside these, and it is optional:
[`ALERT_HEARTBEAT_URL`](../values.md#ALERT_HEARTBEAT_URL), on the Secrets tab. It
is the address your cluster calls every five minutes, so that a service outside
your home can tell you when the calls stop. It needs a service you choose, so it
has [a page of its own](outside-heartbeat.md). Leave it unset for now and come
back to it after [New cluster](new-cluster.md).

Written from: read, not run.

## 9. Tailscale, if you use it

Tailscale lets you reach your home network from elsewhere. It is the only
account on this page you may leave out. If you decided in step 3 of
[Build a node](build-a-node.md) to skip it, go to step 10.

If you use it, set the first two together. A key without the range fails the
build. The range without the key does nothing. Make the key in the Tailscale
admin console, under Settings, Keys. It must be **reusable** and **tagged**,
and it must not be ephemeral, because an ephemeral key removes the machine when
its session ends, which is wrong for a router that stays.

| Name | Tab | What to put in it |
|---|---|---|
| [`TAILSCALE_AUTH_KEY`](../values.md#TAILSCALE_AUTH_KEY) | Secrets | The auth key. |
| [`TAILSCALE_ADVERTISE_ROUTES`](../values.md#TAILSCALE_ADVERTISE_ROUTES) | Variables | Your network's range in the form `192.0.2.0/24`. Every YeetBox advertises the same range. |

`Provision 0` reads both on every run, so a YeetBox joins your Tailscale network
the next time that workflow runs on it.

There are two more names, for the in-cluster operator. They are made by hand
after the operator's layer is running, so skip them now.
[The Tailscale page](../tailscale-vpn-architecture.md) says how they are made.

- [`TAILSCALE_OPERATOR_CLIENT_ID`](../values.md#TAILSCALE_OPERATOR_CLIENT_ID)
  goes on the Variables tab.
- [`TAILSCALE_OPERATOR_CLIENT_SECRET`](../values.md#TAILSCALE_OPERATOR_CLIENT_SECRET)
  goes on the Secrets tab.

The seed skips them, with a note, and nothing else is affected.

You know it worked when you have decided, and either both Tailscale values are
saved or neither is.

Written from: read, not run. The advice on the key comes from
[the Tailscale page](../tailscale-vpn-architecture.md).

## 10. The Grafana token, a placeholder now

Grafana is the charts page. It writes notes onto its charts, and it needs a
token to do that. The token is made inside Grafana, from its own screens, and
Grafana does not exist until the cluster runs. But `Provision 2` requires a
value now, so set any non-empty placeholder.

| Name | Tab | What to put in it |
|---|---|---|
| [`GRAFANA_ANNOTATIONS_TOKEN`](../values.md#GRAFANA_ANNOTATIONS_TOKEN) | Secrets | The word `placeholder`. |

A later page replaces it with a real token and runs `Provision 2` again. Until
then, nothing that reads the placeholder works, and nothing needs to.

You know it worked when the Secrets tab lists it.

Written from: read, not run.

## 11. Run Provision 2 as a preflight

This run checks every secret and id the parameter tree needs. It writes nothing
and needs no node.

Choose Actions, then **Provision 2: Seed secrets**, then Run workflow. Fill in
the form:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `ip_address` | Leave it blank. It is not needed for `parameters-only`. |
| `stage` | `parameters-only`. |
| `parameter_prefix` | Leave it blank. |
| `preflight_only` | Tick it. |
| `values_from_caller` | Leave it unticked. |

**What it proves.** The run reads every value the tree and the cluster's
bootstrap key need, and confirms each is set. It names the tab when a value is
on the wrong one. A green run means every required value is present on its
right tab.

**What it does not prove.** It never calls AWS, so it does not prove a key is
accepted, a policy is right or a bucket exists. The first real run of
`Provision 2` does that, on a later page.

The log also says how many parameters have a value this run, in a line that
begins `Seeding:`. A count below the total is normal when you left out the
optional values.

You know it worked when the run goes green and its log has these two lines,
the second in yellow:

```
Preflight OK.
-PreflightOnly: stopping here without writing anything.
```

A **red** run lists every problem it found, and begins `Preflight failed with
<N> problem(s):`. Each line names a value that is not set, and the tab it
expects. Set it on that tab and run again. A value shown as set on the other tab
is the commonest cause.

Written from: read, not run.

## 12. Run Provision 4 as a preflight

This run checks the cluster values: the ones in step 2 and the ones in steps 4
and 5 that the cluster reads. It then tries to read the cluster, and there is
none yet.

Choose Actions, then **Provision 4: Cluster configuration**, then Run workflow.
Fill in the form:

| Field | What to type |
|---|---|
| `host` | The runner label. |
| `ip_address` | The node's reserved address. |
| `preflight_only` | Tick it. |
| `values_from_caller` | Leave it unticked. |

**This run turns red, and that is expected.** Two stages of it matter here. In
the log of its job:

1. **Preflight.** Checks that the SSH key resolves, the node answers port 22,
   and every cluster value is set and has the right shape. When it passes, the
   log prints `Preflight OK.`. **That line is the pass.**
2. **Inspect.** Asks the cluster's apiserver whether it is ready. No cluster
   exists until the next page installs k3s, so this stage fails with a message
   that begins `Couldn't reach the apiserver on <address>`. The run is red
   because of it. It does not mean a value is wrong. Nothing after Inspect
   runs.

So read the log for the line `Preflight OK.` and ignore the red that follows.
What the line proves is that every cluster value is present and shaped right: a
list in brackets with double quotes, a zone id that begins with the letter Z, a bucket
name that is legal. It proves nothing about the node itself. Inspect is what
checks that the interface name exists on the node and that the floating address
sits on its network, and it cannot run until a cluster exists.

If `Preflight OK.` is missing, the run began `Preflight failed with <N>
problem(s):` and listed each value that is missing or wrong. Fix each, then run
again.

You know it worked when the log of the run holds `Preflight OK.` above a red
Inspect stage that says it couldn't reach the apiserver.

Written from: read, not run.

## What if it fails?

- **A run says a value "isn't set" and you set it.** The value is on the wrong
  tab. Ids and plain values go on Variables, and secrets go on Secrets. The
  message names the tab it expected.
- **`Provision 6` stops at an assertion.** The most common cause is a missing
  permission on the provisioner's policy. Read the line that says which check
  failed, then compare the policy with
  [`aerie-provisioner.policy.json`](../../scripts/secrets/iam/aerie-provisioner.policy.json).
  A run that configures everything and then fails at the check usually lacks
  the `iam:SimulatePrincipalPolicy` statement.
- **`Set-AerieSecretsIam.ps1` stops, naming a user and a policy.** That user
  already holds a different policy of that name, and the script will not replace
  it. Read both documents before you decide.
- **A bucket name is refused.** S3 bucket names are shared by every AWS
  account, so a common name is taken. Choose a longer one and use it everywhere
  you wrote the old one.

## What next?

The next page is [New cluster](new-cluster.md), item 7 in the
[guide's list](README.md#the-pages-in-reading-order). It builds the cluster on
the node you made.

Written from: this page was written by reading Aviary's workflows, scripts,
manifests and README files, and by running the four commands marked "run on"
above. No GitHub, AWS, Google or Tailscale screen was seen.
