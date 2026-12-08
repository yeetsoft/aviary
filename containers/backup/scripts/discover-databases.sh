#!/bin/sh
# What a backup of $PGUSER's own databases should cover - the one place this
# rule is written, so ./cluster-backup.sh and the two k3s gate scripts
# (Test-Backup.ps1, Invoke-DrRehearsal.ps1) ask the cluster rather than
# restating a list. Prints one database name per line on stdout and nothing
# else; every log line below goes to stderr so a caller can safely capture
# stdout as the list.
set -eu

# What to dump is asked of the server, never typed here: `pg_database` is a
# shared, publicly-readable catalog, so a role connected only to its own
# database can already see every database on that server it owns, not only
# the one it is connected to. Confirmed against a throwaway Postgres: a
# non-superuser role, connected only to its own database, running this exact
# query correctly listed a sibling database it owned and excluded one owned
# by another role. That is why an installation's own database needs no entry
# anywhere in this file - created on aerie-pg and owned by this role, it
# answers the same query the platform's two already do.
#
# `-d aerie` connects to the bootstrap database rather than the server's
# `postgres` maintenance database, which this role has no guarantee of being
# able to reach. `datallowconn` and `NOT datistemplate` keep template0/1 and
# any database an operator has deliberately frozen out of the list; neither
# ever legitimately belongs in a logical dump.
echo "[discover] discovering databases owned by $PGUSER on $PGHOST" >&2
if ! DISCOVERED=$(psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d aerie -tAc "
  SELECT datname FROM pg_database
  WHERE datdba = (SELECT oid FROM pg_roles WHERE rolname = current_user)
    AND datallowconn
    AND NOT datistemplate
  ORDER BY datname
"); then
  echo "[discover] FATAL: could not query pg_database on $PGHOST to discover which databases $PGUSER owns." >&2
  exit 1
fi

echo "[discover] databases found: $(printf '%s' "$DISCOVERED" | tr '\n' ' ')" >&2

# Three ways the list above can be unsafe to act on, each checked before a
# single caller acts on it - a report of the wrong databases is worse than no
# report, because it reads as success.
if [ -z "$DISCOVERED" ]; then
  echo "[discover] FATAL: $PGUSER on $PGHOST owns no database that accepts connections and is not a template - refusing to report an empty list." >&2
  exit 1
fi

# Newline only, for the loop below: psql's rows are newline-separated, and the
# default IFS also splits on a space, which would turn one database
# legitimately named with a space into two words the allowlist check below
# would not see as one name.
IFS='
'

FOUND_AERIE=0
for DB in $DISCOVERED; do
  case "$DB" in
    aerie) FOUND_AERIE=1 ;;
  esac
  # The allowlist a database name has to clear before a caller can safely turn
  # it into a file name or a restic/pg_restore argument: a name holding a `/`
  # or starting with `-` is a path or a flag, not a database. No name
  # pg_database has ever actually handed this script has tripped this; it
  # exists for the one that would.
  case "$DB" in
    *[!A-Za-z0-9_-]*|'')
      echo "[discover] FATAL: database name '$DB' cannot be used as a file name - refusing to report it." >&2
      exit 1
      ;;
  esac
done
if [ "$FOUND_AERIE" -eq 0 ]; then
  echo "[discover] FATAL: the discovered list ($DISCOVERED) does not include the bootstrap database 'aerie'." >&2
  exit 1
fi

printf '%s\n' "$DISCOVERED"
