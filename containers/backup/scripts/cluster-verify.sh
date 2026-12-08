#!/bin/sh
# The weekly restore verification, as run by
# deploy/cluster/data/backup/verify-cronjob.yaml. Restores the newest snapshot
# and proves it's real: loads every dump the snapshot holds into a throwaway
# instance (initdb/pg_ctl from this image's own postgres install, torn down
# after), each into a scratch database of its own, and runs a sanity query
# against each. An unrestored backup is not a backup.
#
# ./cluster-backup.sh dumps whatever the connecting role owns, which can be
# one database or several, so this script does not know the list in advance
# either - it restores whatever `*.dump` files the snapshot has, the same way
# the backup script discovered them rather than naming them.
#
# Against the local repo, which is deliberate on two axes: it exercises the
# copy that is not in AWS, and it exercises the CIFS mount underneath it -
# the least-proven thing in this design, since restic coordinates through lock
# files and CIFS's handling of them is the corner nobody has run yet. A stale
# lock surfacing here is a finding for
# deploy/cluster/data/backup/local-repo-volume.yaml's comment, not a mystery.
set -eu

SCRATCH=$(mktemp -d)
PGDATA="$SCRATCH/pgdata"
cleanup() {
  [ -f "$PGDATA/postmaster.pid" ] && pg_ctl -D "$PGDATA" -o "-k $SCRATCH" stop -m fast >/dev/null 2>&1
  rm -rf "$SCRATCH"
}
trap cleanup EXIT

echo "[verify] restoring latest snapshot from $RESTIC_REPOSITORY_LOCAL"
restic -r "$RESTIC_REPOSITORY_LOCAL" restore latest --target "$SCRATCH/restored" --tag daily

# Found by name rather than by path: the snapshot records the absolute
# staging path ./cluster-backup.sh wrote from, and this script should not
# have to agree with that string to work against an older snapshot. Sorted so
# the log and the restore order are the same run over run, which matters for
# nothing functional but makes two logs diffable.
DUMP_FILES=$(find "$SCRATCH/restored" -name '*.dump' | sort)
if [ -z "$DUMP_FILES" ]; then
  echo "[verify] FAILED: no .dump file in the restored snapshot" >&2
  exit 1
fi

# Newline only: find's output is one path per line, and the default IFS also
# splits on a space, which would turn one path into two words wherever
# ./cluster-backup.sh's own name allowlist let one through with a space in it.
IFS='
'

# aerie.dump by name, not merely "a dump exists": it is the bootstrap
# database, so a snapshot that lost it specifically - rather than simply
# containing fewer databases than usual - is the one failure this job must
# never let a passing run hide.
FOUND_AERIE=0
for DUMP_FILE in $DUMP_FILES; do
  case "$DUMP_FILE" in
    */aerie.dump) FOUND_AERIE=1 ;;
  esac
done
if [ "$FOUND_AERIE" -eq 0 ]; then
  echo "[verify] FAILED: no aerie.dump in the restored snapshot" >&2
  exit 1
fi

echo "[verify] starting scratch postgres"
initdb -D "$PGDATA" -U verify --auth=trust > /dev/null
pg_ctl -D "$PGDATA" -o "-p 5433 -k $SCRATCH" -w start -l "$SCRATCH/pg.log"

# Each dump into a scratch database of its own, named for the dump: a
# platform-only snapshot restores one (aerie_verify), the first
# installation's restores two (aerie_verify, quartz_verify), and neither
# needs this script to know which in advance.
for DUMP_FILE in $DUMP_FILES; do
  NAME=$(basename "$DUMP_FILE" .dump)
  DB="${NAME}_verify"

  # pg_restore of the custom-format dump, not psql replaying a `pg_dumpall`:
  # ./cluster-backup.sh stopped producing postgres-dumpall.sql when CNPG took
  # the superuser role away. --no-owner --no-privileges because the roles the
  # dump names exist in the cluster and not in this five-second instance, and
  # no --clean/--if-exists because this database was created empty a line
  # ago. A restore that hits any error at all exits non-zero and `set -e`
  # above ends the run, which is the whole point of this job.
  echo "[verify] pg_restore $DB <- $DUMP_FILE"
  createdb -h "$SCRATCH" -p 5433 -U verify "$DB"
  pg_restore --no-owner --no-privileges -h "$SCRATCH" -p 5433 -U verify -d "$DB" "$DUMP_FILE"

  # Every non-system schema, and deliberately not a list of the ones that
  # existed when this was written. This check used to name the schemas that
  # existed. Two more arrived days later and nothing told this line, so for a
  # while a dump that had lost both of them entirely would have passed. The
  # 8b.15 rehearsal found that; naming schemas here is what made it possible,
  # so no schema is named here now.
  TABLE_COUNT=$(psql -h "$SCRATCH" -p 5433 -U verify -d "$DB" -tAc \
    "SELECT count(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog','information_schema')")

  # The per-schema breakdown, in the log rather than in an assertion, because
  # this Job has no live database to compare against: verify-cronjob.yaml
  # gives it RESTIC_PASSWORD and RESTIC_REPOSITORY_LOCAL and nothing else, on
  # purpose. So the weekly proof is "the dump restores", and "every schema the
  # live database has is in the dump" belongs to
  # scripts/k3s/Invoke-DrRehearsal.ps1, which does have both sides. Printed
  # anyway: a schema that stops appearing on this line week over week is
  # visible to anyone reading the log, and costs one query to make so.
  SCHEMA_BREAKDOWN=$(psql -h "$SCRATCH" -p 5433 -U verify -d "$DB" -tAc \
    "SELECT string_agg(s || ':' || c, ', ' ORDER BY s) FROM (SELECT table_schema s, count(*) c FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog','information_schema') GROUP BY 1) t")

  # Not a failure at zero: a platform-only installation's `aerie` has no
  # table in it until something other than this job and an uptime monitor
  # connects to it, and that is a healthy backup, not a failed one. Each
  # database restoring without error is the proof this job exists to make;
  # the count is a thing to read, not a thing to pass.
  echo "[verify] OK: $DB restored with $TABLE_COUNT table(s) across ${SCHEMA_BREAKDOWN:-no schemas}"
done
