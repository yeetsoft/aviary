<#
.SYNOPSIS
    Restores every database the backup role owns - discovered from the
    cluster, never named here - out of a restic snapshot into a throwaway
    Postgres, and reads the parameter tree back out of the same snapshot -
    against both repositories, in one command. The cluster plan Phase 8b.15,
    as a script rather than as a procedure someone follows.

.DESCRIPTION
    8b.15 was written expecting a person to follow docs/disaster-recovery.md
    literally and find what it left out. This is the other way to satisfy it,
    and it is the way that survives: **in a crisis nobody should be reading
    steps.** A restore path that is exercised by running a command is
    exercised the same way every quarter, by whoever is holding the pager,
    at 3am, without judgement. A restore path that is exercised by reading is
    exercised as well as the reader is rested.

    So the document keeps its four procedures - they are what you need when
    this script is itself what is missing - and this becomes the thing that
    proves the two data-recovery ones still work.

    **Scope: data recovery.** Two of the mechanisms Phase 8 built, both out of
    one snapshot:

      1. The logical database backup. `restic restore` of the newest `daily`
         snapshot, `pg_restore` of every dump it holds into a Postgres this
         script stands up inside the Job's own /tmp and tears down after, and
         a table count for each - compared against the live database of the
         same name rather than against a number written down here.
      2. The `/aerie/*` parameter export (8b.7). Every parameter name the
         snapshot carries, checked as a superset of every `required: true`
         entry in scripts/secrets/parameters.json, plus a proof that the
         `restic-password` *inside* the snapshot is the password that opened
         it - by SHA-256, so the value is never printed.

    The Longhorn volume restore (procedure 3) is deliberately not here. It
    restores infrastructure rather than data, it is the one procedure that has
    been exercised end to end (docs/disaster-recovery.md says so, on
    2026-08-24), and it wants its own script.

    **Nothing here writes to a repository or to a live database.** restic is
    run as `snapshots` and `restore`; neither takes the exclusive lock that
    `forget --prune` does, so a run at 03:10 exactly cannot collide with the
    nightly backup. The only contact with production is one `SELECT count(*)`
    against information_schema on the live `aerie` database, which is how the
    restored table count gets something to be compared to.

    **The restore-to-live path is not here either, and that is a decision.**
    Aviary ships no restore-to-live job, and replaying these dumps over a live
    database stays a manual act. A rehearsal that could restore over
    production by getting an argument wrong is a worse risk than the one it
    retires.

    Same three properties every gate in this directory states:

    **It does not stop at the first failure.** One repository answering and
    the other not is the single most useful thing this can tell you, and it
    can only tell you that by trying both.

    **A check it cannot evaluate is a failure, not a skip.** A Job that did
    not run to completion is "not proven", which is a failure.

    **Expectations come from the cluster and the repository, not from
    parameters.** The Job is built from the live aerie-backup CronJob's own
    pod template, so the image, the `restic` Secret, the repository strings
    and the SMB mount are whatever the nightly backup actually runs with. A
    rehearsal that restated any of them could pass against a repository
    nothing writes to any more, which is the exact failure it exists to catch.

    Stages:
      1. Preflight  - the SSH key resolves, the node answers 22, parameters.json parses.
      2. Probe      - one round trip for the CronJob pod template and the live table count.
      3. Rehearse   - one Job: restore, pg_restore, count, read the parameter export back.
      4. Checks     - per repository, evaluated against that output.
      5. Report     - one table, one exit code.

.PARAMETER IPAddress
    A k3s server's LAN address. Any server: everything read here is cluster
    state.

.PARAMETER Repository
    Which half of the pair to rehearse. `Both` is the point - the local copy
    on the house share is the one that survives losing the AWS account, and
    the S3 copy is the one that survives losing the house, so a rehearsal of
    either alone proves half of the design. `Local` or `S3` exist for a
    re-run against the one that just failed.

.PARAMETER KeepJob
    Leave the Job in place after the run instead of deleting it. For reading
    the full log with kubectl when a check fails in a way this script's
    summary does not explain. It carries a 1800s TTL either way.

.EXAMPLE
    .\Invoke-DrRehearsal.ps1 -IPAddress 192.0.2.21 -SshPrivateKeyPath ~/.ssh/aerie_node

.EXAMPLE
    # The quarterly run, against the copy that is not in AWS.
    .\Invoke-DrRehearsal.ps1 -IPAddress 192.0.2.21 -Repository Local -SshPrivateKeyPath ~/.ssh/aerie_node

.PARAMETER HouseDirectory
    A directory holding cluster-config.house.json and/or parameters.house.json -
    this installation's own half of the value maps, when it keeps them in a
    repository of its own. A directory that does not exist is an error, so a
    typo cannot silently drop house keys; a directory without a file means that
    map has no house half. Unset, the sibling of each map is read, as before.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^(\d{1,3}\.){3}\d{1,3}$')]
    [string]$IPAddress,

    [ValidateSet('Both', 'Local', 'S3')]
    [string]$Repository = 'Both',

    [string]$ParametersPath = (Join-Path $PSScriptRoot '..\secrets\parameters.json'),

    [string]$HouseDirectory,

    [string]$Username = 'aerie',

    [switch]$KeepJob,

    [string]$SshPrivateKeyPath,
    [string]$SshPrivateKey
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\hyperv\lib\AerieSsh.ps1')
. (Join-Path $PSScriptRoot '..\lib\AerieOperatorMaps.ps1')
. (Join-Path $PSScriptRoot '..\lib\AerieBackupExpectations.ps1')

# The parameter whose value the snapshot must contain a matching copy of. This
# is the root-of-trust claim in docs/disaster-recovery.md, stated as an
# assertion: the offline password opens the box that contains a copy of
# itself, and if that stops being true the document is wrong in the one place
# it cannot afford to be.
$SelfReferentialParameter = 'backup/restic-password'

$JobName = 'aerie-dr-rehearsal'

# The Job restores a whole snapshot twice and stands up a Postgres between the
# two, so it is minutes rather than seconds. The wait is generous on purpose:
# a rehearsal that times out while the restore is still progressing reports a
# working backup as a broken one, which is the expensive direction to be wrong
# in.
$JobTimeoutSeconds = 1500

$script:StageNumber = 0
$startedUtc = (Get-Date).ToUniversalTime()

function Write-Stage {
    param([string]$Message)
    $script:StageNumber++
    Write-Host ''
    Write-Host "=== [$script:StageNumber] $Message ===" -ForegroundColor Cyan
}

function Get-Field {
    param([Parameter(Mandatory)][AllowNull()]$Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-Path {
    param([Parameter(Mandatory)][AllowNull()]$Object, [Parameter(Mandatory)][string]$Path)
    $current = $Object
    foreach ($segment in $Path.Split('.')) {
        if ($null -eq $current) { return $null }
        $current = Get-Field $current $segment
    }
    return $current
}

$script:Checks = New-Object Collections.Generic.List[psobject]
function Add-Check {
    param(
        [Parameter(Mandatory)][string]$Scope,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('Pass', 'Fail', 'Warn')][string]$Status,
        [string]$Detail = ''
    )
    $script:Checks.Add([pscustomobject]@{ Scope = $Scope; Check = $Name; Result = $Status; Detail = $Detail })
    $colour = switch ($Status) { 'Pass' { 'DarkGray' } 'Warn' { 'Yellow' } default { 'Red' } }
    $marker = switch ($Status) { 'Pass' { 'ok  ' } 'Warn' { 'warn' } default { 'FAIL' } }
    Write-Host ("  [{0}] {1,-6} {2}{3}" -f $marker, $Scope, $Name, $(if ($Detail) { " - $Detail" })) -ForegroundColor $colour
}

function Get-RehearsalSection {
    <#
    .SYNOPSIS
        The `key=value` lines the Job emitted between one `=== repo <name>`
        banner and the next, as a hashtable, plus the `param:` lines as a
        list.

    .DESCRIPTION
        A parser rather than ConvertFrom-Json because the Job writes this
        incrementally as each step finishes: a restore that dies half way
        through still leaves everything up to that point readable, where a
        single JSON document at the end would leave nothing at all. The
        failure mode this runs in is the one where partial output is the
        whole diagnosis.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Output,
        [Parameter(Mandatory)][string]$Name
    )
    $values = @{}
    $parameters = New-Object Collections.Generic.List[string]
    $errors = New-Object Collections.Generic.List[string]
    $inSection = $false
    foreach ($line in @($Output -split "`r?`n")) {
        $trimmed = $line.TrimEnd()
        if ($trimmed -match '^=== repo (.+)$') {
            $inSection = ($Matches[1] -eq $Name)
            continue
        }
        if (-not $inSection) { continue }
        if ($trimmed -match '^param:(.+)$') { $parameters.Add($Matches[1].Trim()); continue }
        if ($trimmed -match '^error:(.+)$') { $errors.Add($Matches[1].Trim()); continue }
        if ($trimmed -match '^([a-z_]+)=(.*)$') { $values[$Matches[1]] = $Matches[2].Trim() }
    }
    return [pscustomobject]@{
        Values     = $values
        Parameters = @($parameters)
        Errors     = @($errors)
        Found      = ($values.Count -gt 0 -or $errors.Count -gt 0)
    }
}

function Get-SectionValue {
    param([Parameter(Mandatory)]$Section, [Parameter(Mandatory)][string]$Key)
    if ($Section.Values.ContainsKey($Key)) { return [string]$Section.Values[$Key] }
    return $null
}

function ConvertFrom-SchemaBreakdown {
    <#
    .SYNOPSIS
        `alpha:3,public:23` as an ordered hashtable of
        schema name to table count.

    .DESCRIPTION
        The breakdown exists because a total on its own cannot tell the two
        interesting cases apart. A restored database with fewer tables than
        the live one is usually a migration that landed after the snapshot -
        ordinary, and self-correcting by tomorrow. A restored database missing
        a whole schema is a schema whose tables the backup is not carrying,
        which is silent, permanent, and the thing a rehearsal exists to find.

        -AllowEmptyString matters here, not just -AllowNull: a database with
        no non-system schema emits its line as `_schemas=` - present, and
        empty - and a Mandatory [string] parameter refuses an empty string
        by default even where it allows $null. Without it, the exact
        zero-schemas case this check is meant to pass crashed instead.
    #>
    param([Parameter(Mandatory)][AllowNull()][AllowEmptyString()][string]$Text)
    $result = [ordered]@{}
    if ([string]::IsNullOrWhiteSpace($Text)) { return $result }
    foreach ($pair in ($Text -split ',')) {
        $parts = $pair -split ':'
        if ($parts.Count -ne 2) { continue }
        $count = 0
        if ([int]::TryParse($parts[1], [ref]$count)) { $result[$parts[0].Trim()] = $count }
    }
    return $result
}

function Get-SectionInt {
    <#
    .SYNOPSIS
        One emitted value as an integer, or $null if it is absent or is not
        one - "the Job printed something that is not a count" and "the Job
        printed nothing" are the same verdict here, and both are failures.
    #>
    param([Parameter(Mandatory)]$Section, [Parameter(Mandatory)][string]$Key)
    $raw = Get-SectionValue -Section $Section -Key $Key
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    $parsed = 0
    if ([int]::TryParse($raw, [ref]$parsed)) { return $parsed }
    return $null
}

$tempKeyFile = $null
$knownHostsFile = $null

try {
    # ---------------------------------------------------------------- #
    Write-Stage 'Preflight'
    # ---------------------------------------------------------------- #

    $failures = New-Object Collections.Generic.List[string]

    if (-not (Test-Path $ParametersPath -PathType Leaf)) {
        $failures.Add("Not found: '$ParametersPath'. Run this from a checkout of the repository the cluster reconciles from - the expected parameter names come from it.")
    }
    if (-not $SshPrivateKey -and -not $SshPrivateKeyPath) {
        $failures.Add('No SSH private key: pass -SshPrivateKeyPath or -SshPrivateKey.')
    }
    if ($SshPrivateKeyPath -and -not $SshPrivateKey -and -not (Test-Path $SshPrivateKeyPath -PathType Leaf)) {
        $failures.Add("SSH private key not found at '$SshPrivateKeyPath'.")
    }

    $opensshOk = $true
    try { Assert-OpenSshClient } catch { $opensshOk = $false; $failures.Add($_.Exception.Message) }

    $privateKeyPath = $null
    $keyFingerprint = $null
    if ($opensshOk -and ($SshPrivateKey -or ($SshPrivateKeyPath -and (Test-Path $SshPrivateKeyPath -PathType Leaf)))) {
        try {
            $resolvedKey = Resolve-SshPrivateKeyFile -SshPrivateKey $SshPrivateKey -SshPrivateKeyPath $SshPrivateKeyPath -VMName 'aerie-dr-rehearsal'
            $privateKeyPath = $resolvedKey.Path
            $tempKeyFile = $resolvedKey.TempFile
            $keyFingerprint = $resolvedKey.Fingerprint
        }
        catch { $failures.Add($_.Exception.Message) }
    }

    if (-not (Test-TcpPort -IPAddress $IPAddress -Port 22)) {
        $failures.Add("$IPAddress isn't answering on port 22. Confirm the node is up and -IPAddress is right.")
    }

    if ($failures.Count -gt 0) {
        $detail = ($failures | ForEach-Object { "  - $_" }) -join "`n"
        throw "Preflight failed with $($failures.Count) problem(s):`n$detail"
    }

    # The expected parameter names, built from the committed map rather than
    # listed here - 4b.11's rule, and the reason this script needs a checkout
    # rather than just a cluster. Only `required: true` entries: the optional
    # ones are optional precisely because an installation may never have
    # seeded them, so their absence from an export is not a finding.
    $parametersDocument = Get-AerieParameterMap -Path $ParametersPath -HouseDirectory $HouseDirectory
    $parameterPrefix = ([string](Get-Field $parametersDocument 'prefix')).TrimEnd('/')
    $requiredParameterNames = @(
        Get-Field $parametersDocument 'parameters' |
            Where-Object { (Get-Field $_ 'required') -eq $true } |
            ForEach-Object { "$parameterPrefix/$(Get-Field $_ 'key')" }
    )
    if ($requiredParameterNames.Count -eq 0) {
        throw "No 'required: true' parameters in '$ParametersPath' - that file is the source of this run's expectations and it appears empty or reshaped."
    }

    # Local first: it is the copy that is not in AWS, so it is the one whose
    # failure would be invisible to every AWS-side alarm, and the one worth
    # having the answer for even if the run is interrupted.
    $repositoriesToRehearse = switch ($Repository) {
        'Local' { @('local') }
        'S3' { @('s3') }
        default { @('local', 's3') }
    }

    Write-Host "Cluster:     $IPAddress"
    Write-Host "Repo:        $((Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path)"
    if ($keyFingerprint) { Write-Host "SSH key:     $keyFingerprint" }
    Write-Host "Rehearsing:  $($repositoriesToRehearse -join ', ')"
    Write-Host "Expecting:   $($requiredParameterNames.Count) required parameter(s) under $parameterPrefix"
    Write-Host 'Preflight OK. One Job restores each repository into its own scratch Postgres and deletes it; nothing writes to a repository or to a live database.'

    $knownHostsFile = Join-Path ([IO.Path]::GetTempPath()) "aerie-dr-rehearsal-$([Guid]::NewGuid().ToString('N')).known_hosts"
    $ssh = @{ IPAddress = $IPAddress; User = $Username; KeyPath = $privateKeyPath; KnownHostsFile = $knownHostsFile }

    # ---------------------------------------------------------------- #
    Write-Stage 'Probe'
    # ---------------------------------------------------------------- #

    $probe = Invoke-NodeSsh @ssh -ConnectTimeoutSec 60 -Command (
        'sudo k3s kubectl -n aerie get cronjob aerie-backup -o json 2>/dev/null || echo {}'
    )
    if ($probe.ExitCode -ne 0) {
        throw "Could not read the aerie-backup CronJob from $IPAddress : $($probe.StdErr.Trim())"
    }
    $backupCronJob = $null
    try { $backupCronJob = $probe.StdOut | ConvertFrom-Json } catch { }

    $template = Get-Path $backupCronJob 'spec.jobTemplate.spec.template'
    if ($null -eq $template) {
        throw 'The aerie-backup CronJob has no pod template to build a rehearsal from - it is missing or unreadable. Without it this script would have to restate the repository strings and the credential, and a rehearsal that restates them can pass against a repository nothing writes to.'
    }
    Write-Host 'Read the aerie-backup pod template: image, restic Secret, both repository strings and the SMB mount come from it.'

    # ---------------------------------------------------------------- #
    Write-Stage 'Rehearse'
    # ---------------------------------------------------------------- #

    # The rehearsal itself, as the Job's command. Written to keep going after
    # a failure rather than `set -e`: one repository answering and the other
    # not is the most useful thing this run can report, and it can only report
    # it by attempting both. Every step that can fail says so on its own
    # `error:` line and the section it belongs to is still parseable.
    #
    # Emitted as `key=value` lines rather than one JSON document at the end,
    # for the reason Get-RehearsalSection gives: a Job killed half way through
    # still leaves everything up to that point readable, and the half-finished
    # case is the one this is for.
    $rehearsalScript = @'
set -u

PREFIX="${PARAMETER_PREFIX:-/aerie}"

# The hash of the password that is about to open the repositories. Compared
# below against the hash of the copy of itself the snapshot carries - which is
# the root-of-trust claim in docs/disaster-recovery.md, and the one assertion
# here that must never print what it is asserting about. `printf %s` rather
# than `echo`, which would add the newline the exported value does not have.
WANT_HASH=$(printf '%s' "$RESTIC_PASSWORD" | sha256sum | cut -d" " -f1)

# The number to compare a restored table count against, read from the live
# database rather than written down here - the same rule the gates use, and
# the reason a schema migration does not turn into a failing rehearsal three
# months later. Read-only: one count over information_schema.
# Every non-system schema, not a list of the ones that existed when this was
# written. The check once named the schemas that existed; two more arrived and
# nothing told the rule, so a dump missing both would have passed - which is
# the finding this rehearsal produced on its first run, and the reason no
# schema is named here.
NONSYSTEM="table_schema NOT IN ('pg_catalog','information_schema')"
SCHEMA_BREAKDOWN="SELECT string_agg(s || ':' || c, ',' ORDER BY s) FROM (SELECT table_schema s, count(*) c FROM information_schema.tables WHERE $NONSYSTEM GROUP BY 1) t"

# What the backup should hold, asked of the cluster once rather than named
# here - the same rule and the same script ./cluster-backup.sh and
# Test-Backup.ps1 use (AV-33, AV-34), so a database added or dropped changes
# what this rehearsal expects without anyone editing this file. Reported in
# its own section before any repository is touched, so a failure to discover
# at all is visible rather than silently emptying every repository's loop.
echo "=== databases"
if DATABASES=$(/app/scripts/discover-databases.sh 2>/dev/null); then
  printf '%s\n' "$DATABASES"
else
  echo "error:discover-databases.sh failed"
  DATABASES=""
fi
echo "=== enddatabases"

# Newline only, for every loop below over $DATABASES: a database name
# ./discover-databases.sh already validated could still legitimately carry a
# space, which the default IFS would turn into two words.
IFS='
'

rehearse() {
  LABEL="$1"
  REPO="$2"
  echo "=== repo $LABEL"

  if [ -z "$REPO" ]; then
    echo "error:the aerie-backup pod template carries no repository string for this half of the pair"
    return
  fi
  echo "repository=$REPO"

  SCRATCH=$(mktemp -d) || { echo "error:could not create a scratch directory"; return; }
  PGDATA="$SCRATCH/pgdata"

  # 1. Which snapshot, and when. `--tag daily` because that is the tag 8b.5
  #    writes and the one docs/disaster-recovery.md names; `latest` alone
  #    would happily select the cutover-final archive.
  SNAPSHOT_JSON=$(restic -r "$REPO" snapshots latest --tag daily --json 2>&1)
  if [ $? -ne 0 ]; then
    echo "error:restic could not list snapshots: $(echo "$SNAPSHOT_JSON" | tr "\n" " " | cut -c1-300)"
    rm -rf "$SCRATCH"
    return
  fi
  echo "snapshot_id=$(echo "$SNAPSHOT_JSON" | jq -r '.[-1].short_id // empty')"
  echo "snapshot_time=$(echo "$SNAPSHOT_JSON" | jq -r '.[-1].time // empty')"

  # 2. The restore. The whole snapshot rather than one `restic dump` per file:
  #    this is the procedure the weekly verify Job runs and the one the
  #    document describes, and restoring every file together is what proves
  #    they are in fact all in the same snapshot.
  RESTORE_OUT=$(restic -r "$REPO" restore latest --tag daily --target "$SCRATCH/restored" 2>&1)
  if [ $? -ne 0 ]; then
    echo "error:restore failed: $(echo "$RESTORE_OUT" | tr "\n" " " | cut -c1-300)"
    rm -rf "$SCRATCH"
    return
  fi

  # Found by name, not by path, for the reason cluster-verify.sh gives: the
  # snapshot records the absolute staging path cluster-backup.sh wrote from,
  # and this should not have to agree with that string to work against an
  # older snapshot. Looked up by $DATABASES rather than listed with `find
  # -name '*.dump'`, because a database this role currently owns and whose
  # dump the snapshot is missing has to be named as missing - a dump found by
  # globbing would simply not appear, and nothing downstream would say why.
  PARAMS_FILE=$(find "$SCRATCH/restored" -name parameters.json | head -1)
  FOUND=""
  DUMP_FOUND_ANY=0
  for DB in $DATABASES; do
    if [ -n "$(find "$SCRATCH/restored" -name "$DB.dump" | head -1)" ]; then
      FOUND="$FOUND $DB.dump"
      DUMP_FOUND_ANY=1
    fi
  done
  [ -n "$PARAMS_FILE" ] && FOUND="$FOUND parameters.json"
  # A parameter expansion trim, not the `echo $FOUND` word-splitting trick
  # used elsewhere in this tree: IFS is narrowed to newline-only above, so an
  # unquoted expansion no longer splits on the plain spaces FOUND is built
  # with.
  echo "files=${FOUND# }"

  # 3. A Postgres that exists for the length of this function. Same image as
  #    the cluster's own major version (containers/backup/Dockerfile pins it
  #    to the CNPG tag), so a restore that works here works there.
  if [ "$DUMP_FOUND_ANY" -eq 1 ]; then
    if initdb -D "$PGDATA" -U rehearsal --auth=trust >/dev/null 2>&1 &&
       pg_ctl -D "$PGDATA" -o "-p 5433 -k $SCRATCH" -w start -l "$SCRATCH/pg.log" >/dev/null 2>&1; then

      for DB in $DATABASES; do
        DUMP=$(find "$SCRATCH/restored" -name "$DB.dump" | head -1)

        # The number to compare this database's restored table count
        # against, read from the live database of the same name rather than
        # from one hardcoded `aerie` - every discovered database gets this
        # comparison now, not only the bootstrap one.
        LIVE_TABLES=$(psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$DB" -tAc \
          "SELECT count(*) FROM information_schema.tables WHERE $NONSYSTEM" 2>/dev/null | tr -d " ")
        LIVE_SCHEMAS=$(psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$DB" -tAc \
          "$SCHEMA_BREAKDOWN" 2>/dev/null | tr -d " ")
        echo "${DB}_live_tables=${LIVE_TABLES:-}"
        echo "${DB}_live_schemas=${LIVE_SCHEMAS:-}"

        # A database this role owns with no dump in the snapshot has no
        # restore to run - its absence is what "files" above already names,
        # and leaving ${DB}_tables unset here (rather than printing a
        # misleading 0) is what tells the live/restore comparison below not
        # to treat it as a legitimately empty restore.
        [ -z "$DUMP" ] && continue

        createdb -h "$SCRATCH" -p 5433 -U rehearsal "${DB}_rehearsal" >/dev/null 2>&1

        # --no-owner --no-privileges because the roles the dump names exist in
        # the cluster and not in this five-second instance; no --clean because
        # the database was created empty a line ago. Errors are counted rather
        # than fatal: a restore that emits warnings and still lands every
        # table is a different finding from one that lands nothing.
        RESTORE_LOG="$SCRATCH/$DB-restore.log"
        pg_restore --no-owner --no-privileges -h "$SCRATCH" -p 5433 -U rehearsal \
          -d "${DB}_rehearsal" "$DUMP" > "$RESTORE_LOG" 2>&1
        echo "${DB}_restore_exit=$?"
        RESTORE_ERRORS=$(grep -c "^pg_restore: error" "$RESTORE_LOG" 2>/dev/null)
        echo "${DB}_restore_errors=${RESTORE_ERRORS:-0}"

        # Counted the same way on both sides, and broken down per schema
        # beside it. The breakdown is the assertion that matters: a total that
        # is merely smaller reads as a migration, while a schema that is
        # present live and absent from the restore is a schema whose tables
        # the backup is not carrying, and only the per-schema line can tell
        # those two apart.
        echo "${DB}_tables=$(psql -h "$SCRATCH" -p 5433 -U rehearsal -d "${DB}_rehearsal" -tAc \
          "SELECT count(*) FROM information_schema.tables WHERE $NONSYSTEM" 2>/dev/null | tr -d " ")"
        echo "${DB}_schemas=$(psql -h "$SCRATCH" -p 5433 -U rehearsal -d "${DB}_rehearsal" -tAc \
          "$SCHEMA_BREAKDOWN" 2>/dev/null | tr -d " ")"
      done

      pg_ctl -D "$PGDATA" -o "-k $SCRATCH" stop -m fast >/dev/null 2>&1
    else
      echo "error:could not stand up the scratch Postgres: $(tail -3 "$SCRATCH/pg.log" 2>/dev/null | tr "\n" " ")"
    fi
  fi

  # 4. The parameter export (8b.7). Names only - they are not secret and the
  #    values are, and this log goes wherever kubectl logs go.
  if [ -n "$PARAMS_FILE" ]; then
    echo "param_count=$(jq 'length' "$PARAMS_FILE" 2>/dev/null)"
    jq -r '.[].Name' "$PARAMS_FILE" 2>/dev/null | while read -r NAME; do
      [ -n "$NAME" ] && echo "param:$NAME"
    done

    # The self-referential proof. `jq -j` so no newline is appended to a value
    # that does not have one; nothing but the two hashes' equality leaves this
    # block.
    GOT_HASH=$(jq -j --arg n "$PREFIX/backup/restic-password" \
      '.[] | select(.Name==$n) | .Value' "$PARAMS_FILE" 2>/dev/null | sha256sum | cut -d" " -f1)
    EMPTY_HASH=$(printf '%s' "" | sha256sum | cut -d" " -f1)
    if [ "$GOT_HASH" = "$EMPTY_HASH" ]; then
      echo "password_match=absent"
    elif [ "$GOT_HASH" = "$WANT_HASH" ]; then
      echo "password_match=yes"
    else
      echo "password_match=no"
    fi

    # restic preserves the 0600 cluster-backup.sh wrote it with, and a restore
    # that widened it would be a finding about the restore rather than about
    # the export.
    echo "param_mode=$(stat -c '%a' "$PARAMS_FILE" 2>/dev/null)"
  fi

  rm -rf "$SCRATCH"
  echo "completed=yes"
}

'@ -replace "`r`n", "`n"

    foreach ($repository in $repositoriesToRehearse) {
        $variable = if ($repository -eq 'local') { 'RESTIC_REPOSITORY_LOCAL' } else { 'RESTIC_REPOSITORY_S3' }
        $rehearsalScript += ('rehearse ''{0}'' "${{{1}:-}}"' -f $repository, $variable) + "`n"
    }
    $rehearsalScript += "echo '=== rehearsalend'`n"

    $container = @(Get-Path $template 'spec.containers')[0]
    $container.command = @('sh', '-c', $rehearsalScript)
    if ($container.PSObject.Properties['args']) { $container.args = $null }

    # backoffLimit 0: a rehearsal should not retry a repository that answered
    # once. activeDeadlineSeconds so a Job wedged on an unreachable SMB mount
    # dies on its own rather than living until someone notices it.
    $jobManifest = [pscustomobject]@{
        apiVersion = 'batch/v1'
        kind       = 'Job'
        metadata   = [pscustomobject]@{ name = $JobName; namespace = 'aerie' }
        spec       = [pscustomobject]@{
            backoffLimit            = 0
            activeDeadlineSeconds   = $JobTimeoutSeconds
            ttlSecondsAfterFinished = 1800
            template                = $template
        }
    }
    $json = $jobManifest | ConvertTo-Json -Depth 40 -Compress

    # base64 over -StdIn, then `tr -dc` in front of the decode, for the reason
    # Test-Backup.ps1's note spells out at length: -StdIn has been observed
    # welding a UTF-8 BOM onto what it carries, a BOM is fatal to JSON, and it
    # lands in front of the base64 *text* where `base64 -d` answers 'invalid
    # input' and kubectl reports the downstream symptom on a different stream.
    # The filter keeps only the base64 alphabet, so a BOM, a CR, an LF and the
    # interleaved NULs of a UTF-16 conversion are all deleted without any of
    # them having to be anticipated by name.
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))

    Write-Host "Creating Job aerie/$JobName from the live aerie-backup pod template..."
    $create = Invoke-NodeSsh @ssh -ConnectTimeoutSec 60 -StdIn $encoded -Command (
        'sudo k3s kubectl -n aerie delete job ' + $JobName + ' --ignore-not-found >/dev/null 2>&1; ' +
        'AERIE_JOB_FILE=$(mktemp /tmp/aerie-dr-rehearsal.XXXXXX); ' +
        'trap ''rm -f $AERIE_JOB_FILE'' EXIT INT TERM; ' +
        'tr -dc ''A-Za-z0-9+/='' | base64 -d > $AERIE_JOB_FILE 2>/dev/null || ' +
        '{ echo ''the base64 Job manifest did not decode on this node - it was truncated or mangled in transit'' >&2; exit 1; }; ' +
        'test -s $AERIE_JOB_FILE || ' +
        '{ echo ''the Job manifest never arrived on standard input'' >&2; exit 1; }; ' +
        'sudo k3s kubectl -n aerie create -f $AERIE_JOB_FILE 2>&1'
    )
    if ($create.ExitCode -ne 0) {
        throw "Could not create the rehearsal Job: $("$($create.StdOut) $($create.StdErr)".Trim())"
    }

    $minutes = [math]::Round($JobTimeoutSeconds / 60)
    Write-Host "Waiting for it - a full restore of each repository plus two pg_restores, up to $minutes min. Nothing to do but wait."
    $wait = Invoke-NodeSsh @ssh -ConnectTimeoutSec ($JobTimeoutSeconds + 120) -Command (
        'sudo k3s kubectl -n aerie wait --for=condition=complete --timeout=' + $JobTimeoutSeconds + 's job/' + $JobName + ' >/dev/null 2>&1; ' +
        'sudo k3s kubectl -n aerie logs job/' + $JobName + ' 2>&1'
    )
    $rehearsalOutput = [string]$wait.StdOut
    $ranToCompletion = $rehearsalOutput -match '=== rehearsalend'

    if ($ranToCompletion) {
        Write-Host 'Rehearsal Job completed.' -ForegroundColor Green
    }
    else {
        # Not a throw: a Job that died half way through still restored
        # whatever it restored before it died, and those sections are the
        # diagnosis. The checks below turn every unevaluated one into a
        # failure on its own line.
        Write-Host 'The rehearsal Job did not run to completion - checks below report whatever it managed before it stopped.' -ForegroundColor Yellow
    }

    if ($KeepJob) {
        Write-Host "Leaving Job aerie/$JobName in place (-KeepJob). Read it with: kubectl -n aerie logs job/$JobName"
    }
    else {
        $cleanup = Invoke-NodeSsh @ssh -ConnectTimeoutSec 60 -Command (
            'sudo k3s kubectl -n aerie delete job ' + $JobName + ' --ignore-not-found 2>&1'
        )
        if ($cleanup.ExitCode -ne 0) {
            Write-Host "Warning: could not delete Job aerie/$JobName - it has a 1800s TTL and will go on its own." -ForegroundColor Yellow
        }
    }

    # ---------------------------------------------------------------- #
    Write-Stage 'Checks'
    # ---------------------------------------------------------------- #

    $nowUtc = (Get-Date).ToUniversalTime()

    # -- What the backup should hold, asked of the cluster once rather than
    #    named here (AV-33, AV-34) - reported in its own section before any
    #    repository's, and shared by every repository below since it is a
    #    property of the role, not of either repository.
    $databasesError = $null
    $discoveredDatabases = @()
    if ($rehearsalOutput -match '(?ms)^=== databases\r?\n(.*?)^=== enddatabases') {
        $databasesLines = @($Matches[1].Trim() -split "`r?`n" | Where-Object { $_ })
        $errorLines = @($databasesLines | Where-Object { $_ -match '^error:' })
        if ($errorLines.Count -gt 0) {
            $databasesError = ($errorLines -join '; ') -replace '^error:', ''
        }
        elseif ($databasesLines.Count -eq 0) {
            $databasesError = 'discover-databases.sh returned no database name'
        }
        else {
            $discoveredDatabases = $databasesLines
        }
    }
    else {
        $databasesError = 'the rehearsal log has no === databases section - discover-databases.sh did not run'
    }
    $expectedFiles = if ($databasesError) { $null } else { Get-AerieExpectedBackupFiles -Databases $discoveredDatabases }
    if ($databasesError) {
        Add-Check -Scope 'job' -Name 'What the backup should hold was discovered' -Status 'Fail' -Detail $databasesError
    }
    else {
        Add-Check -Scope 'job' -Name 'What the backup should hold was discovered' -Status 'Pass' -Detail "$($discoveredDatabases.Count) database(s): $($discoveredDatabases -join ', ')"
    }

    foreach ($repository in $repositoriesToRehearse) {
        $section = Get-RehearsalSection -Output $rehearsalOutput -Name $repository

        if (-not $section.Found) {
            Add-Check -Scope $repository -Name 'The rehearsal reached this repository' -Status 'Fail' -Detail 'the Job produced no output for it at all - it stopped before getting here, or the pod template has no environment variable naming it'
            continue
        }
        foreach ($sectionError in $section.Errors) {
            Add-Check -Scope $repository -Name 'The rehearsal ran without error' -Status 'Fail' -Detail $sectionError
        }
        if ((Get-SectionValue -Section $section -Key 'completed') -ne 'yes') {
            Add-Check -Scope $repository -Name 'The rehearsal finished this repository' -Status 'Fail' -Detail 'the section is incomplete - the Job was killed or timed out part way through it'
        }

        # -- The snapshot it worked from.
        $snapshotId = Get-SectionValue -Section $section -Key 'snapshot_id'
        $snapshotTime = Get-SectionValue -Section $section -Key 'snapshot_time'
        if ([string]::IsNullOrWhiteSpace($snapshotId)) {
            Add-Check -Scope $repository -Name 'A daily snapshot exists' -Status 'Fail' -Detail 'restic reported no snapshot tagged daily - there is nothing here to restore'
        }
        else {
            $ageDetail = "snapshot $snapshotId"
            $ageHours = $null
            try {
                $taken = [datetimeoffset]::Parse($snapshotTime, [globalization.CultureInfo]::InvariantCulture).UtcDateTime
                $ageHours = [math]::Round(($nowUtc - $taken).TotalHours, 1)
                $ageDetail = "snapshot $snapshotId, taken ${ageHours}h ago"
            }
            catch { $ageDetail = "snapshot $snapshotId, timestamp '$snapshotTime' did not parse" }

            # 36h is deploy/cluster/observability/config/alerts/backup.yaml's
            # own threshold for this backup path. A Warn rather than a Fail:
            # the restore under test still worked, and a stale snapshot is
            # 8b.11's alert to raise, not this script's. Reported here so a
            # rehearsal against week-old data cannot be mistaken for a
            # rehearsal against last night's.
            if ($null -ne $ageHours -and $ageHours -gt 36) {
                Add-Check -Scope $repository -Name 'The snapshot restored is recent' -Status 'Warn' -Detail "$ageDetail - older than the 36h alert threshold, so this rehearsed a stale backup"
            }
            else {
                Add-Check -Scope $repository -Name 'The snapshot restored is recent' -Status 'Pass' -Detail $ageDetail
            }
        }

        # -- Every expected dump, in one snapshot. 8b.7's whole claim,
        #    generalized off whatever databases the role currently owns.
        $restoredFiles = @(([string](Get-SectionValue -Section $section -Key 'files')) -split '\s+' | Where-Object { $_ })
        if ($databasesError) {
            Add-Check -Scope $repository -Name 'The snapshot holds every expected dump' -Status 'Fail' -Detail "not evaluated: $databasesError"
        }
        else {
            $missingFiles = Test-AerieBackupFilesComplete -Expected $expectedFiles -Actual $restoredFiles
            if ($missingFiles.Count -gt 0) {
                Add-Check -Scope $repository -Name 'The snapshot holds every expected dump' -Status 'Fail' -Detail "missing $($missingFiles -join ', ') - restored $(if ($restoredFiles) { $restoredFiles -join ', ' } else { 'nothing' })"
            }
            else {
                Add-Check -Scope $repository -Name 'The snapshot holds every expected dump' -Status 'Pass' -Detail ($expectedFiles -join ', ')
            }
        }

        # -- The restores themselves, and each against the live database of
        #    the same name - every discovered database, not only the
        #    bootstrap one.
        foreach ($database in $discoveredDatabases) {
            $exitCode = Get-SectionInt -Section $section -Key "${database}_restore_exit"
            $errorCount = Get-SectionInt -Section $section -Key "${database}_restore_errors"
            $tableCount = Get-SectionInt -Section $section -Key "${database}_tables"

            if ($null -eq $tableCount) {
                Add-Check -Scope $repository -Name "$database restores" -Status 'Fail' -Detail 'no table count came back - the dump was missing, or the scratch Postgres never started'
            }
            elseif ($tableCount -lt 1) {
                Add-Check -Scope $repository -Name "$database restores" -Status 'Fail' -Detail 'the restored database has no tables, which is a backup that exists and is worth nothing'
            }
            elseif ($exitCode -ne 0) {
                Add-Check -Scope $repository -Name "$database restores" -Status 'Fail' -Detail "$tableCount table(s) landed but pg_restore exited $exitCode with $errorCount error(s) - re-run with -KeepJob and read the log"
            }
            elseif ($errorCount -gt 0) {
                Add-Check -Scope $repository -Name "$database restores" -Status 'Warn' -Detail "$tableCount table(s), pg_restore exited 0 with $errorCount non-fatal error(s)"
            }
            else {
                Add-Check -Scope $repository -Name "$database restores" -Status 'Pass' -Detail "$tableCount table(s), pg_restore clean"
            }

            # -- The restored database against the live one, per schema. The
            #    numbers come from the cluster rather than from this file, so
            #    a migration that adds a table does not become a failing
            #    rehearsal three months later - and a schema that stops being
            #    backed up does, which is the asymmetry that matters.
            #
            #    The guard below checks the raw emitted value against $null,
            #    not the parsed schema count against zero: a live database
            #    that legitimately has no schemas still emits its (empty)
            #    line, and that is a pass against an equally-empty restore,
            #    not "nothing was compared".
            $liveTablesThis = Get-SectionInt -Section $section -Key "${database}_live_tables"
            $liveSchemasRaw = Get-SectionValue -Section $section -Key "${database}_live_schemas"
            $restoredSchemasRaw = Get-SectionValue -Section $section -Key "${database}_schemas"

            if ($null -eq $liveTablesThis -or $null -eq $tableCount -or $null -eq $liveSchemasRaw -or $null -eq $restoredSchemasRaw) {
                Add-Check -Scope $repository -Name "Every live schema of $database is in the restore" -Status 'Fail' -Detail 'one side of the comparison is missing, so nothing was compared'
            }
            else {
                $liveSchemas = ConvertFrom-SchemaBreakdown $liveSchemasRaw
                $restoredSchemas = ConvertFrom-SchemaBreakdown $restoredSchemasRaw
                $absentSchemas = @($liveSchemas.Keys | Where-Object { -not $restoredSchemas.Contains($_) })
                $newSchemas = @($restoredSchemas.Keys | Where-Object { -not $liveSchemas.Contains($_) })
                $liveSummary = (($liveSchemas.Keys | ForEach-Object { "$_ $($liveSchemas[$_])" }) -join ', ')

                if ($absentSchemas.Count -gt 0) {
                    Add-Check -Scope $repository -Name "Every live schema of $database is in the restore" -Status 'Fail' -Detail "the backup carries no tables at all for: $($absentSchemas -join ', ') - a schema's data is not being backed up, and a table count would not have shown it"
                }
                elseif ($newSchemas.Count -gt 0) {
                    Add-Check -Scope $repository -Name "Every live schema of $database is in the restore" -Status 'Warn' -Detail "restored $($newSchemas -join ', ') which the live database no longer has - a schema dropped since the snapshot"
                }
                else {
                    Add-Check -Scope $repository -Name "Every live schema of $database is in the restore" -Status 'Pass' -Detail "$($liveSchemas.Count) schema(s): $liveSummary"
                }

                if ($liveTablesThis -eq $tableCount) {
                    Add-Check -Scope $repository -Name "Restored $database matches the live table count" -Status 'Pass' -Detail "$tableCount table(s) across $($restoredSchemas.Count) schema(s), same as live"
                }
                else {
                    $deltas = @(
                        $liveSchemas.Keys | ForEach-Object {
                            $restoredCount = if ($restoredSchemas.Contains($_)) { $restoredSchemas[$_] } else { 0 }
                            if ($restoredCount -ne $liveSchemas[$_]) { "$_ $restoredCount vs $($liveSchemas[$_])" }
                        } | Where-Object { $_ }
                    )
                    Add-Check -Scope $repository -Name "Restored $database matches the live table count" -Status 'Warn' -Detail "restored $tableCount vs live $liveTablesThis ($($deltas -join '; ')) - expected after a migration since the snapshot, a finding otherwise"
                }
            }
        }

        # -- The parameter export (8b.7), by name. A superset check rather
        #    than an equality one: the export is everything under the prefix,
        #    which legitimately includes optional parameters this installation
        #    happens to have seeded.
        $exportedNames = @($section.Parameters)
        $missingParameters = @($requiredParameterNames | Where-Object { $_ -notin $exportedNames })
        if ($exportedNames.Count -eq 0) {
            Add-Check -Scope $repository -Name 'The parameter export holds every required name' -Status 'Fail' -Detail 'the export listed no parameters at all'
        }
        elseif ($missingParameters.Count -gt 0) {
            Add-Check -Scope $repository -Name 'The parameter export holds every required name' -Status 'Fail' -Detail "$($missingParameters.Count) missing: $($missingParameters -join ', ')"
        }
        else {
            $extra = $exportedNames.Count - $requiredParameterNames.Count
            Add-Check -Scope $repository -Name 'The parameter export holds every required name' -Status 'Pass' -Detail "$($exportedNames.Count) exported, covering all $($requiredParameterNames.Count) required$(if ($extra -gt 0) { " (plus $extra optional)" })"
        }

        # -- The root-of-trust claim, as an assertion. docs/disaster-recovery.md
        #    says the offline password opens the box that contains a copy of
        #    itself; this is the line that would stop being true silently.
        switch (Get-SectionValue -Section $section -Key 'password_match') {
            'yes' { Add-Check -Scope $repository -Name "The snapshot's own copy of the password matches" -Status 'Pass' -Detail "$parameterPrefix/$SelfReferentialParameter equals the credential that opened this repository (compared by SHA-256; neither was printed)" }
            'no' { Add-Check -Scope $repository -Name "The snapshot's own copy of the password matches" -Status 'Fail' -Detail "$parameterPrefix/$SelfReferentialParameter is NOT the credential that opened this repository - one of the two was rotated without the other, and the offline copy no longer opens what it claims to" }
            'absent' { Add-Check -Scope $repository -Name "The snapshot's own copy of the password matches" -Status 'Fail' -Detail "$parameterPrefix/$SelfReferentialParameter is not in the export - the parameter tree is being exported without the one value that makes the export recoverable" }
            default { Add-Check -Scope $repository -Name "The snapshot's own copy of the password matches" -Status 'Fail' -Detail 'the comparison did not run' }
        }

        # -- The permission the export is written with. A Warn: it is a
        #    property of the restore rather than of the backup, and it does
        #    not make anything unrecoverable.
        $mode = Get-SectionValue -Section $section -Key 'param_mode'
        if ($mode -eq '600') {
            Add-Check -Scope $repository -Name 'The restored export is still 0600' -Status 'Pass' -Detail 'restic preserved the umask 077 cluster-backup.sh wrote it with'
        }
        elseif ([string]::IsNullOrWhiteSpace($mode)) {
            Add-Check -Scope $repository -Name 'The restored export is still 0600' -Status 'Warn' -Detail 'could not read the mode of the restored parameters.json'
        }
        else {
            Add-Check -Scope $repository -Name 'The restored export is still 0600' -Status 'Warn' -Detail "restored as $mode - every secret in the house, wider than it was written"
        }
    }

    if (-not $ranToCompletion) {
        Add-Check -Scope 'job' -Name 'The rehearsal Job ran to completion' -Status 'Fail' -Detail "no end marker in the log - it timed out at ${JobTimeoutSeconds}s, was evicted, or the node killed it. Re-run with -KeepJob and read the pod."
    }
    else {
        Add-Check -Scope 'job' -Name 'The rehearsal Job ran to completion' -Status 'Pass' -Detail "$($repositoriesToRehearse.Count) repository(ies), one Job, torn down after"
    }
}
finally {
    if ($tempKeyFile) { Remove-Item $tempKeyFile -Force -ErrorAction SilentlyContinue }
    if ($knownHostsFile) { Remove-Item $knownHostsFile -Force -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------- #
Write-Stage 'Report'
# ---------------------------------------------------------------- #

$passed = @($script:Checks | Where-Object { $_.Result -eq 'Pass' }).Count
$warned = @($script:Checks | Where-Object { $_.Result -eq 'Warn' }).Count
$failed = @($script:Checks | Where-Object { $_.Result -eq 'Fail' }).Count
$elapsed = [math]::Round(((Get-Date).ToUniversalTime() - $startedUtc).TotalMinutes, 1)

Write-Host ''
$script:Checks |
    Select-Object Scope, Check, Result, @{ Name = 'Detail'; Expression = { if ($_.Detail.Length -gt 90) { $_.Detail.Substring(0, 89) + [char]0x2026 } else { $_.Detail } } } |
    Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { Write-Host $_.TrimEnd() }

if ($failed -gt 0) {
    Write-Host ''
    Write-Host 'Failures in full:' -ForegroundColor Red
    foreach ($check in ($script:Checks | Where-Object { $_.Result -eq 'Fail' })) {
        Write-Host "  [$($check.Scope)] $($check.Check)" -ForegroundColor Red
        Write-Host "      $($check.Detail)"
    }
}

if ($env:GITHUB_STEP_SUMMARY) {
    $tick = [char]0x60
    $lines = @(
        "## DR rehearsal - data recovery - $(if ($failed -gt 0) { 'FAILED' } else { 'passed' })"
        ''
        "$passed passed, $warned warning(s), $failed failed, against $tick$IPAddress$tick in ${elapsed} min."
        ''
        '| Repository | Check | Result | Detail |'
        '|---|---|---|---|'
    )
    foreach ($check in $script:Checks) {
        $mark = switch ($check.Result) { 'Pass' { [char]0x2705 } 'Warn' { [char]0x26A0 } default { [char]0x274C } }
        $detail = ($check.Detail -replace '\|', '\|')
        $lines += "| $($check.Scope) | $($check.Check) | $mark $($check.Result) | $detail |"
    }
    $lines += @(
        ''
        '_The cluster plan, Phase 8b.15. Both databases restored into a throwaway Postgres and the parameter tree read back, out of one snapshot per repository. Nothing was written to a repository or to a live database._'
    )
    Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value ($lines -join "`n")
}

Write-Host ''
if ($failed -gt 0) {
    Write-Host "DR rehearsal FAILED: $failed check(s) of $($script:Checks.Count) in ${elapsed} min." -ForegroundColor Red
    Write-Host 'Nothing was changed. docs/disaster-recovery.md has the by-hand form of every procedure above - which is what you want if what failed is this script rather than the backup.'
    exit 1
}

Write-Host "DR rehearsal passed: $($script:Checks.Count) check(s) in ${elapsed} min." -ForegroundColor Green
Write-Host 'Both databases came back out of every repository rehearsed, and the parameter tree with them.'
if ($warned -gt 0) {
    Write-Host "$warned advisory warning(s) above - they do not fail the run, and each says why."
}
