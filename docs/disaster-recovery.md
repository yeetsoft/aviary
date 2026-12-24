# Disaster Recovery

> **Written to be followed, not read.** The commands are the platform's and run
> as written, with your values in place of the `${...}` ones. What this page
> cannot promise is that something has already run them against *your*
> installation. So each procedure says whether anything rehearses it for you,
> and how to tell it worked:
>
> | Procedure | What rehearses it |
> |---|---|
> | 1. One database, from restic | The weekly verify Job reads the local repository only. `Invoke-DrRehearsal.ps1` reads both, when someone runs it by hand. |
> | 2. Postgres, to a point in time | Nothing. |
> | 3. One Longhorn volume | Nothing. The quarterly `DR rehearsal` workflow reminds you: it opens an issue asking a person to do it. |
> | 4. The parameter tree | `Invoke-DrRehearsal.ps1` reads the export back, when someone runs it by hand. |
> | The full sequence | Nothing. Its parts are rehearsed as above. |
>
> Where nothing does, run the procedure once in a scratch namespace before you
> rely on it. A runbook that does not distinguish the two is a runbook that gets
> discovered to be fiction at 3am.

## What is backed up

Six rows, and the last one is a decision rather than an omission:

| What | How | Where it lands | Cadence |
|---|---|---|---|
| Postgres, physical + PITR | [`cluster.yaml`](../deploy/cluster/data/cluster/cluster.yaml)'s `plugins:` block archives WAL; [`scheduledbackup.yaml`](../deploy/cluster/data/cluster/scheduledbackup.yaml) takes the base backups | `s3://${WAL_BUCKET}/`, AWS | continuous WAL + a base backup at 02:00 |
| `hatch-pg`, physical + PITR | the same plugin against the hatch silo's own Cluster ([`cluster.yaml`](../deploy/cluster/hatch/database/cluster.yaml)'s `plugins:` block, [`scheduledbackup.yaml`](../deploy/cluster/hatch/database/scheduledbackup.yaml)) | `s3://${WAL_BUCKET}/`, AWS, under its own `hatch-pg` prefix | continuous WAL + a base backup at 02:30 |
| Postgres, logical + portable | `pg_dump -Fc` of every database `aerie-pg`'s connecting role owns - discovered from `pg_database`, not a fixed list - pushed by [`backup-cronjob.yaml`](../deploy/cluster/data/backup/backup-cronjob.yaml) | restic: **both** `${RESTIC_S3_REPOSITORY}` and the backup share | 03:10 daily |
| The `/aerie/*` parameter tree | `aws ssm get-parameters-by-path --with-decryption`, into the same restic snapshot | same two repositories | 03:10 daily, same snapshot |
| Grafana / Uptime Kuma / Alertmanager volumes | Longhorn `RecurringJob` `aerie-critical-daily` against the three `longhorn-r3` volumes | `s3://${LONGHORN_BACKUP_BUCKET}@${AWS_REGION}/`, AWS | 02:00 daily, 7 retained |
| **Prometheus TSDB, OpenSearch indices** | **nothing, deliberately** | — | — |

**The last row is the one to read twice.** Metric history and log indices are
not backed up because they are the two largest volumes in the cluster and the
least valuable to restore: a metric series that resumes with a gap is a graph
with a gap, and an alert fires on the present, not on last month. Backing them
up would dominate the S3 bill and lengthen every restore to protect data whose
absence nobody would act on. The split is deliberate; this row exists so the
decision is visible from the document someone reads during an outage, rather
than inferred from a gap in a table.

**Replication is not backup.** `synchronous.dataDurability: required` across
three instances means an acknowledged write is on at least two nodes and a
primary failure loses nothing. It does nothing about a `DROP TABLE`, which
replicates faithfully. Longhorn's three replicas of each volume are the same
kind of protection against the same narrow kind of loss.

**Adding or dropping a database starts a new retention group.** `restic
forget --group-by host,paths` in
[`cluster-backup.sh`](../containers/backup/scripts/cluster-backup.sh) groups
snapshots by host and by the exact set of files backed up, and that set is
one `.dump` per discovered database. The first night a database is added or
removed, the file list changes, so that night's snapshot lands in a group of
its own rather than extending yesterday's. The old group stops receiving new
snapshots but keeps being visited by every nightly `forget` call, so it ages
out under the same `--keep-daily 7 --keep-weekly 4 --keep-monthly 12` policy
on its own, with no operator action required. An operator who wants it gone
immediately rather than waiting it out can list the old group's snapshot IDs
with `restic snapshots --host aerie` and remove them by hand with
`restic forget <snapshot-id>...`, against each repository.

## The root of trust

**The printed `RESTIC_PASSWORD` is the whole of it**, and the parameter tree
makes that more true than it would otherwise be:

- restic encryption is not recoverable without that password. There is no
  escrow, no recovery key, and no support channel.
- The parameter tree — every secret your installation holds, including the
  copy of `RESTIC_PASSWORD` at `/aerie/backup/restic-password` — sits
  *inside* the restic snapshot (`cluster-backup.sh` exports it there). Which
  means the offline copy is the only thing that can open the box that contains
  the copy.
- **GitHub Actions secrets are write-only.** Provision 2 can seed SSM from
  them; nothing can read them back out. A rebuild that has lost both AWS and
  the offline password has lost the installation's secrets permanently, and
  every one of them has to be reissued from its source of truth (AWS, Route53,
  the registry, application passwords, and so on).

Because of this, prove the paper copy: read it off the paper and open a
repository with it, on a machine that has never held it in an environment
variable. Do that again whenever the paper moves.

## Where the copies are

Three destinations, deliberately not three copies of the same dependency:

- **`${WAL_BUCKET}`** — CNPG's WAL and base backups. AWS.
- **`${RESTIC_S3_REPOSITORY}`** — the logical dumps and the parameter export.
  AWS, **same account** as the bucket above.
- **The backup share** — `//${SHARE_HOST}/${SHARE_NAME}/${RESTIC_LOCAL_SUBPATH}`,
  a machine on your network, outside the cluster, reached over SMB by
  [`local-repo-volume.yaml`](../deploy/cluster/data/backup/local-repo-volume.yaml)'s
  statically-provisioned PV and mounted at `/mnt/restic-local` by the backup
  and verify Jobs. **This copy is not in AWS.** Beside the current dailies it
  may hold snapshots tagged `cutover-final`, which are never pruned.

The rule of three only holds because of the third one. If the AWS account is
gone, the first two are gone together, and what remains is the share: both
databases, the parameter tree, and any `cutover-final` snapshot — encrypted with
the password on the paper.

**Check where the share lives.** If it shares a building or a circuit with the
cluster, the two fail together, and AWS is your only independent copy.

## How you find out something stopped

Not by looking. [`backup.yaml`](../deploy/cluster/observability/config/alerts/backup.yaml)
carries six alerts and five `absent()` siblings — one per backup path, plus one
that fires when a *metric* disappears, because a rule whose series is missing
is silent and silence is what a working backup looks like. The Delivery
dashboard's **Backups** row is the same state as four numbers.

When you silence something for maintenance: **silence by `alertname`, never by
receiver.** A receiver-wide silence eats the backup-age alert, which is exactly
the one the maintenance window is a reason to keep armed.

**Check that the dead-man's switch is armed on your installation.** Alertmanager
pushes the always-firing `Watchdog` alert to a push monitor in Uptime Kuma every
few minutes, so that something notices if Alertmanager itself dies. Open Uptime
Kuma and find the monitor named `Watchdog`: it should be green, with a recent
heartbeat. Red or missing means Alertmanager's push is failing. Look for
`alertmanager_notifications_failed_total{integration="webhook"}` climbing, or
`AlertmanagerFailedToSendAlerts` firing. Until `Watchdog` is green, nothing
notices Alertmanager dying.

**Only a service outside the cluster hears the cluster itself go quiet.** `Watchdog`
and every alert above are sent by the cluster, so a cluster that is down, or cut
off from the internet, sends none of them. The heartbeat is one call every five
minutes to an address outside your home, and the service there sends you a
message when the calls stop. Setting it up, and proving it with a drill, is on
[The outside address and the drill](guide/outside-heartbeat.md). Until the drill
has run, do not count on it.

---

# Restore procedures

Four, in the order you are most likely to need them. Each is commands.

## Run the script before you read any of this

**Data recovery is scripted.** The two procedures below that get data back out
of restic - the databases and the parameter tree - are exercised end to end by
one command, against both repositories. Nothing schedules it: you run it by
hand, and the quarterly `DR rehearsal` workflow only opens an issue asking
you to:

```sh
pwsh scripts/k3s/Invoke-DrRehearsal.ps1 -IPAddress <a k3s server> -SshPrivateKeyPath ~/.ssh/aerie_node
```

It restores the newest `daily` snapshot from each repository, loads both dumps
into a Postgres it stands up and tears down inside its own Job, counts the
tables against the *live* database schema by schema, reads the parameter export
back, and proves that the copy of `RESTIC_PASSWORD` inside the snapshot is the
credential that opened it - by SHA-256, so nothing prints a secret. A few
minutes, one table of findings, exit 0 or 1. It writes to no repository and its
only contact with the live database is one `SELECT count(*)`.

**Why the script rather than the steps.** In an outage nobody should be reading
a runbook; a command that is known to work is worth more than a procedure that
is known to be correct. So this is the quarterly rehearsal *and* the first
thing to run in an incident. If it passes, the restic copies restore. It says
nothing about the CNPG archive (procedure 2) or the Longhorn backups
(procedure 3), so check those separately.

The hand procedures below stay, and they are what you need in the case the
script cannot cover: when the cluster that runs the Job is itself gone. Read
them then.

**It does not restore anything into production.** Restoring over live
databases is a deliberate hand act (procedure 1); the volume restore is
procedure 3, by hand.

## 1. One database, from restic

The fastest path back to a known-good `aerie` or `quartz`, and the only one
that works when the AWS account is what was lost. **Restore to a scratch
Postgres first** unless you are certain: `pg_restore` into the live database is
destructive by design (`--clean --if-exists`), and the difference between the
two is one argument.

The weekly verify Job does exactly this against the local repository only; the
S3 repository is read back only when someone runs the script above. It is the
thing that keeps this procedure honest —
[`cluster-verify.sh`](../containers/backup/scripts/cluster-verify.sh) restores
the newest snapshot, loads every `.dump` file it holds into a scratch
instance it stands up in its own `/tmp` - each into a database of its own -
and counts tables. To do it by hand:

```sh
# What is in the newest snapshot, and when it was taken. Host is always
# `aerie` and the tag is always `daily`. The paths are not fixed across
# installations - cluster-backup.sh dumps one file per database the role
# owns, discovered at run time, so `ls` below is how you find out what is
# actually there before naming a file to `restic dump`.
restic -r /mnt/restic-local snapshots latest --json \
  | jq -r '.[] | "\(.short_id) \(.time) host=\(.hostname) tags=\(.tags|join(","))"'
restic -r /mnt/restic-local ls latest --json \
  | jq -r 'select(.struct_type=="node") | .path'
#   /tmp/aerie-backup/aerie.dump
#   /tmp/aerie-backup/parameters.json
#   (and one more <database>.dump per database the role owns beyond the
#    bootstrap one, if any)

# Pull one dump out without restoring the whole snapshot.
restic -r /mnt/restic-local dump latest /tmp/aerie-backup/aerie.dump > aerie.dump

# Load it. --no-owner --no-privileges because the dump's owner role does not
# exist on a fresh cluster; CNPG generated whatever `aerie` is now.
pg_restore --no-owner --no-privileges -h <host> -p 5432 -U aerie -d aerie_scratch aerie.dump
```

`RESTIC_PASSWORD` comes from the offline copy. Inside the cluster it is also
the `restic` Secret in the `aerie` namespace, which is what every Job here
reads; a Job template that already has the credential, the repository and the
mount is
[`verify-cronjob.yaml`](../deploy/cluster/data/backup/verify-cronjob.yaml) —
copy it rather than assembling one.

**Onto the live cluster**, this repository ships no live-restore Job. Your
installation's should be created `suspend: true`, restore the newest `daily`
snapshot from `${RESTIC_S3_REPOSITORY}` with the `restic` Secret into
`aerie-pg`, and be run as a copy under a new name — patching `suspend=false`
races Flux.

## 2. Postgres, to a point in time, from CNPG

**Nothing rehearses this, for either cluster. Run it once in a scratch
namespace before you rely on it.**

**Recovery always bootstraps a new `Cluster`; it never acts in place.** That is
CNPG's model and it is a feature — the rehearsal is cheap and cannot be
performed on the live database by accident. This is the shape, in the plugin
form the cluster actually runs:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: aerie-pg-pitr          # a NEW name. Never the live one.
  namespace: aerie
spec:
  instances: 1                 # a recovery target, not a production cluster
  storage:
    storageClass: local-path
    size: 20Gi
  bootstrap:
    recovery:
      source: aerie-pg
      recoveryTarget:
        # Omit the whole recoveryTarget block to recover to the end of the
        # WAL stream. With it, any moment inside the 30d retention window.
        targetTime: "YYYY-MM-DD HH:MM:SS+00"   # UTC, quoted so it stays YAML
  externalClusters:
    - name: aerie-pg
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: aerie-pg-wal   # ../deploy/cluster/data/cluster/objectstore.yaml
          serverName: aerie-pg             # the *source* server's name in the bucket
```

```sh
kubectl apply -f pitr.yaml
kubectl -n aerie get cluster aerie-pg-pitr -w        # watch it bootstrap
kubectl -n aerie exec -it aerie-pg-pitr-1 -- psql -U postgres aerie -c '<your check>'

# Then decide: extract what you need, or repoint the application at it.
kubectl -n aerie delete cluster aerie-pg-pitr        # when you are done
```

**It worked** when the new Cluster reaches `Cluster in healthy state` and your
check query returns the rows as they were at `targetTime`.

The base backup is the floor and the WAL is the resolution: PITR can reach any
instant after the oldest surviving base backup, which is why the
`CNPGBackupTooOld` alert is a critical and not a warning.

### The same recipe, for any CNPG cluster

The platform ships two — `aerie-pg` and `hatch-pg` — and one
recipe. They write to the same bucket under prefixes barman-cloud
derives from the server name, so nothing above changes but four values:

| Value | Above | For `hatch-pg` |
|---|---|---|
| the new Cluster's name | `aerie-pg-pitr` | `hatch-pg-pitr`, and never a live name |
| `metadata.namespace` | `aerie` | `hatch` |
| `externalClusters[].plugin.parameters.barmanObjectName` | `aerie-pg-wal` | `hatch-pg-wal` ([`objectstore.yaml`](../deploy/cluster/hatch/database/objectstore.yaml)) |
| `externalClusters[].plugin.parameters.serverName` | `aerie-pg` | `hatch-pg` — the *source* server's name in the bucket |

`bootstrap.recovery.source` and the `externalClusters[].name` beside it are the
same string as `serverName`, and `storage.size` should be at least the source
cluster's (10Gi for `hatch-pg`, [`cluster.yaml`](../deploy/cluster/hatch/database/cluster.yaml)).

**Both of `hatch-pg`'s databases come back together.** `hatch` and `quartz`
share one cluster, so a physical restore is not per-database and cannot be:
what comes back is the whole instance at the chosen instant, both databases in
step with each other. The `quartz` half is scheduler state — a recovered
instance may fire triggers it has already fired, which is a thing to expect
rather than a thing to fix.

> **Not yet rehearsed against `hatch-pg`.** Nobody has run a point-in-time
> restore of this cluster. The shape above is `aerie-pg`'s with the values
> substituted. Until you have run it, treat the substitution as arithmetic that
> has not been checked against the bucket. It worked when the new Cluster is
> healthy and `\l` in `psql` lists both `hatch` and `quartz`.

## 3. One Longhorn volume, from a backup

**Nothing runs this.** The quarterly `DR rehearsal` workflow opens an issue
asking a person to; run it once before you rely on it. It worked when a
throwaway pod mounting the restored volume lists the application's files (for
Uptime Kuma: `kuma.db`, `kuma.db-wal` and `kuma.db-shm`).

```sh
# 1. Find the backup. The objects carry the PVC name in their KubernetesStatus
#    label, which is how you tell Grafana's from Kuma's.
kubectl -n longhorn-system get backups.longhorn.io -o json \
  | jq -r '.items[] | "\(.metadata.name)  \(.status.backupCreatedAt)  \(.status.labels.KubernetesStatus | fromjson | .pvcName)"'

# 2. Take that backup's restore URL verbatim - do not assemble it by hand.
kubectl -n longhorn-system get backups.longhorn.io <backup-name> -o jsonpath='{.status.url}'
#   s3://${LONGHORN_BACKUP_BUCKET}@${AWS_REGION}/?backup=<backup-name>&volume=<pv-name>
```

```yaml
# 3. A new Longhorn volume from that URL. Never the name of a live volume.
apiVersion: longhorn.io/v1beta2
kind: Volume
metadata:
  name: kuma-restore            # any new name
  namespace: longhorn-system
spec:
  fromBackup: "<the URL from step 2>"
  size: "1073741824"            # status.volumeSize of the backup, in bytes
  numberOfReplicas: 3
  frontend: blockdev
  dataEngine: v1
```

```yaml
# 4. A static PV and PVC so a pod can mount it. storageClassName: "" on both -
#    this volume already exists, so nothing should provision one.
apiVersion: v1
kind: PersistentVolume
metadata:
  name: kuma-restore
spec:
  capacity: { storage: 1Gi }
  accessModes: ["ReadWriteOnce"]
  volumeMode: Filesystem
  persistentVolumeReclaimPolicy: Retain
  storageClassName: ""
  csi:
    driver: driver.longhorn.io
    fsType: ext4
    volumeHandle: kuma-restore        # the Volume's metadata.name
    volumeAttributes:
      numberOfReplicas: "3"
      staleReplicaTimeout: "30"
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: kuma-restore
  namespace: default
spec:
  accessModes: ["ReadWriteOnce"]
  storageClassName: ""
  volumeName: kuma-restore
  resources:
    requests: { storage: 1Gi }
```

Mount it from a throwaway pod and look before you promote anything. The volume
restores lazily — it reports `state: detached` almost immediately and the data
arrives when something attaches it, so an empty-looking volume 30 seconds in is
normal.

**What you get back is a frozen filesystem snapshot, not an application-level
export.** `freeze-filesystem-for-snapshot` is on
([`longhorn.yaml`](../deploy/cluster/infrastructure/controllers/longhorn.yaml)),
so `fsfreeze` runs before the snapshot and the image is filesystem-consistent
rather than merely crash-consistent. SQLite recovers from it exactly as it
recovers from power loss — the restored Kuma volume should hold `kuma.db`,
`kuma.db-wal` and `kuma.db-shm` beside each other, which is the supported path
and not a hope. The whole argument for putting these three volumes on
Longhorn's backup target rather than into restic rests on that setting: check
it before trusting this procedure.

```sh
# 5. Clean up the rehearsal. In this order.
kubectl -n default delete pod <the pod>; kubectl -n default delete pvc kuma-restore
kubectl delete pv kuma-restore
kubectl -n longhorn-system delete volumes.longhorn.io kuma-restore
```

## 4. The parameter tree, from the export

Every secret your installation holds, readable with nothing but the offline
password and a copy of the repository. `Invoke-DrRehearsal.ps1` reads the
export back when someone runs it by hand. It worked when `jq 'length'` below
covers every `required: true` name in
[`parameters.json`](../scripts/secrets/parameters.json).

```sh
# The export is one file inside the daily snapshot, at a fixed path - which is
# the reason cluster-backup.sh stages into /tmp/aerie-backup rather than a
# mktemp directory.
restic -r <repo> dump latest /tmp/aerie-backup/parameters.json > parameters-export.json

# What is in it, without putting a single value on a terminal or in a log:
jq 'length' parameters-export.json
jq -r '.[].Name' parameters-export.json

# One value, when you actually need one. This prints a secret - do it in a
# shell whose history you control, and not inside a CI job.
jq -r '.[] | select(.Name=="/aerie/backup/restic-password") | .Value' parameters-export.json
```

The file is written with `umask 077` and restic preserves permissions, so a
restore lays it back down `0600`. Keep it that way, and delete it when you are
done: it is the one artifact in this document that is more sensitive than the
backups themselves.

To put the tree back, re-run **Provision 2** from the repository secrets rather
than replaying this file — the seeding path is the one that is tested. This
export is for reading a value back when Parameter Store is gone, and for
rebuilding the repository secrets when the offline copies of *those* are gone.

---

# Full disaster recovery

**If the cluster is gone but AWS is not**, the rebuild is the ordinary
provisioning sequence — which is the whole argument for pull-based delivery.
It is the same order as a fresh install, in `README.md`'s "Provisioning, in
order", with one difference: Provision 6 runs on a fresh install, and on a
recovery only when the cloud side is rebuilt.

1. **Provision 0** per host — the node VM.
2. **Provision 5** per node — the Longhorn data disk, *before* the join.
3. **Provision 6** — the backup bucket, the `aerie-longhorn` user, and the two
   IAM policy documents. Only if the AWS side is being rebuilt too. It sits here,
   before Provision 1, because Provision 2 seeds the keys it makes. It needs no
   node.
4. **Provision 1** per node — k3s, first node then joins.
5. **Provision 2** — seed SSM. Needs the repository secrets from wherever they
   are stored offline; GitHub Actions will not hand them back.
6. **Provision 3** — install Flux and point it at the repo.
7. **Provision 4** — plant the `aerie-cluster-config` ConfigMap.
8. **Wait.** Flux reconciles the entire tree: controllers, ingress,
   certificates, observability, the app. Nothing here is a manual apply.
9. **Recover Postgres** with procedure 2 against the surviving bucket, or
   procedure 1 if the restic repositories are what survived.
10. **Restore the three volumes** with procedure 3 — Grafana's dashboards come
    back from git either way, but its users, its alert-rule state, Kuma's
    monitor history and Alertmanager's silences do not.

Prometheus's metric history and OpenSearch's log indices come back empty. That
is the cost of the decision in the table at the top, stated here so nobody
discovers it during the rebuild.

**If the AWS account is gone**, the CNPG archive and the restic S3 repository
are gone with it — they share an account. What survives is the share copy:
every database `aerie-pg`'s role owns as of last night, the parameter tree as
of last night, and the pre-cutover archive. Procedures 1 and 4 are the two
that still work, and `RESTIC_PASSWORD` off the paper is what opens them.

## The pre-cutover archive

A restic repository may carry a snapshot tagged **`cutover-final`**: a last
complete copy of whatever an installation ran before this cluster. It is
protected from the nightly `forget` by `--keep-tag cutover-final`, and
[`cluster-backup.sh`](../containers/backup/scripts/cluster-backup.sh) asserts
before and after every prune that the tagged set did not change — deliberately
against the local repository *first*, so a retention change that would eat it
aborts the run before the S3 copy is pruned too.

## Known gaps

Named, not solved.

- **The weekly verify cannot see a schema the backup never held.** It has
  `RESTIC_PASSWORD` and the repository and no database credential, on purpose,
  so it counts every non-system schema in the dump and cannot compare to the
  live database. `Invoke-DrRehearsal.ps1` does compare, and you run it by hand.
- **Nothing has run the full sequence above end to end.** Its parts are
  rehearsed as the list at the top says.
- **The backup share and the cluster may be one blast radius.** See "Where the
  copies are": check whether yours shares a building or a circuit with the
  cluster. If it does, AWS is the second copy rather than the third.
