<#
.SYNOPSIS
    Asserts that one CloudNativePG cluster behind a silo is the size it is
    declared to be, spread across distinct nodes, backed up recently and
    archiving its WAL - in one run, against a live cluster. Defaults to the
    standalone Hatch instance's `hatch-pg`.

.DESCRIPTION
    AERIE-967. The first *per-instance* gate in this repository, and the
    parameters are the point of it.

    Two gates already exist next door and neither is this one.
    Test-DataTier.ps1 asserts "every Exit criterion of the cluster plan Phase
    4b" and takes its expected instance count from POSTGRES_INSTANCES, which
    is Aerie's own knob and moves with LONGHORN_REPLICA_COUNT - borrowing it
    for a tenant would couple two unrelated clusters' sizes to one operator
    key. Test-Backup.ps1 is Phase 8b, and most of it is restic and Longhorn.
    Neither is a database-agnostic gate, so a tenant that brings its own CNPG
    cluster has no verify-* coverage of it unless a gate like this one names
    it.

    So: -Namespace, -Cluster and -ClusterManifestPath, defaulted to the
    instance this was written for. Pointing it at a second tenant is three
    arguments rather than a second script.

    Same three properties Test-DataTier.ps1 states and relies on:

    **It does not stop at the first failure.** Nothing here writes anything,
    so continuing past a surprise costs nothing and a table of four findings
    is worth more than the first one.

    **A check it cannot evaluate is a failure, not a skip.** An absent
    object, an unparseable response, a manifest whose instance count cannot
    be read - each is "not proven", and a gate that reports that as anything
    but failure can be satisfied by a cluster that is off.

    **Expectations come from the cluster and the repository, not from
    parameters.** The expected instance count is `spec.instances` in the
    committed manifest this cluster reconciles from; the ObjectStore the
    archiving check names is that manifest's `barmanObjectName`; the prefix
    the segments land under is read off the live ObjectStore. Nothing here is
    a number to remember to pass, so a run a year from now checks the same
    things this one does even after those files change.

    Stages:
      1. Preflight - the SSH key resolves, the client is present, the node
                     answers 22, and the committed manifest parses.
      2. Probe     - one round trip collects the Cluster, its instance pods,
                     every Backup in the namespace and the ObjectStore.
      3. Checks    - the four below, against that snapshot.
      4. Report    - one table, one exit code.

    Nothing this script runs writes to the cluster. There is no exec into a
    pod here at all - unlike Test-DataTier.ps1, every question this gate asks
    is answered by the Kubernetes API.

.PARAMETER IPAddress
    A k3s server's LAN address. Any server: everything read here is cluster
    state.

.PARAMETER Namespace
    The namespace the Cluster lives in. `hatch` by default.

.PARAMETER Cluster
    The CloudNativePG Cluster's name. `hatch-pg` by default. It is also the
    server name barman-cloud namespaces the bucket prefix under, which is
    what the archiving check reports.

.PARAMETER ClusterManifestPath
    The committed manifest the live Cluster reconciles from. Its
    `spec.instances` is the expected instance count and its
    `barmanObjectName` is the ObjectStore the archiving check expects - so a
    resize committed here and a resize on the cluster are the same fact, and
    a live Cluster hand-edited away from the manifest fails rather than
    passing at whatever size it happens to be.

.PARAMETER MaxBackupAgeHours
    How old the newest completed Backup may be. 36 by default, which is the
    same threshold the CNPGBackupTooOld alert uses - a daily schedule with a
    night's worth of slack, so one missed run reports and one late run does
    not.

.EXAMPLE
    .\Test-HatchInstance.ps1 -IPAddress 192.0.2.21 -SshPrivateKeyPath ~\.ssh\id_ed25519

.EXAMPLE
    .\Test-HatchInstance.ps1 -IPAddress 192.0.2.21 -SshPrivateKeyPath ~\.ssh\id_ed25519 `
        -Namespace <tenant> -Cluster <tenant>-pg `
        -ClusterManifestPath ..\..\deploy\cluster\<tenant>\database\cluster.yaml

    Another tenant, with no edit to this file. That is what the parameters
    are for; adding it to a workflow is somebody else's ticket. Its manifest
    has to state `instances:` as a literal number: a substitution token such
    as ${POSTGRES_INSTANCES} is not a count this gate can read, so the
    instances row fails as unproven rather than guessing.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^(\d{1,3}\.){3}\d{1,3}$')]
    [string]$IPAddress,

    [ValidatePattern('^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$')]
    [string]$Namespace = 'hatch',

    [ValidatePattern('^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$')]
    [string]$Cluster = 'hatch-pg',

    [string]$ClusterManifestPath = (Join-Path $PSScriptRoot '..\..\deploy\cluster\hatch\database\cluster.yaml'),

    [ValidateRange(1, 720)]
    [int]$MaxBackupAgeHours = 36,

    [string]$Username = 'aerie',

    [string]$SshPrivateKeyPath,
    [string]$SshPrivateKey
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\hyperv\lib\AerieSsh.ps1')

$script:StageNumber = 0
function Write-Stage {
    param([string]$Message)
    $script:StageNumber++
    Write-Host ''
    Write-Host "=== [$script:StageNumber] $Message ===" -ForegroundColor Cyan
}

function Get-Field {
    <#
    .SYNOPSIS
        Reads a property off a ConvertFrom-Json object, returning $null when
        it's absent instead of throwing under Set-StrictMode.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()]$Object,
        [Parameter(Mandatory)][string]$Name
    )
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-Path {
    <#
    .SYNOPSIS
        Walks a dotted path of property names, returning $null the moment any
        link is missing. Test-DataTier.ps1's copy, and the same caution
        applies: it splits on every '.' with no escaping, so it cannot walk a
        Kubernetes label name.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()]$Object,
        [Parameter(Mandatory)][string]$Path
    )
    $current = $Object
    foreach ($segment in $Path.Split('.')) {
        if ($null -eq $current) { return $null }
        $current = Get-Field $current $segment
    }
    return $current
}

function Get-Items {
    <#
    .SYNOPSIS
        The `.items` of a kubectl list, as an array that is empty rather than
        $null when there are none. Every call site wraps this in @( ).
    #>
    param([Parameter(Mandatory)][AllowNull()]$List)
    return @(Get-Field $List 'items' | Where-Object { $_ })
}

function Get-Condition {
    <#
    .SYNOPSIS
        The named entry of an object's status.conditions, or $null.
    #>
    param([Parameter(Mandatory)][AllowNull()]$Object, [Parameter(Mandatory)][string]$Type)
    $conditions = @(Get-Path $Object 'status.conditions' | Where-Object { $_ })
    return ($conditions | Where-Object { (Get-Field $_ 'type') -eq $Type } | Select-Object -First 1)
}

function Format-Condition {
    param([Parameter(Mandatory)][AllowNull()]$Condition, [int]$MaxLength = 160)
    if ($null -eq $Condition) { return 'no condition reported' }
    $reason = [string](Get-Field $Condition 'reason')
    $message = [string](Get-Field $Condition 'message') -replace '\s+', ' '
    $text = (@($reason, $message) | Where-Object { $_ }) -join ': '
    if (-not $text) { $text = [string](Get-Field $Condition 'status') }
    if ($text.Length -gt $MaxLength) { $text = $text.Substring(0, $MaxLength - 1) + '...' }
    return $text
}

function Get-ProbeSection {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Output,
        [Parameter(Mandatory)][string]$Name
    )
    $lines = @($Output -split "`r?`n")
    $collected = New-Object Collections.Generic.List[string]
    $inSection = $false
    foreach ($line in $lines) {
        if ($line.TrimEnd() -eq "--- $Name") { $inSection = $true; continue }
        if ($line -match '^--- \S+$') { if ($inSection) { break }; continue }
        if ($inSection) { $collected.Add($line) }
    }
    return ($collected -join "`n").Trim()
}

function ConvertFrom-ProbeJson {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Output,
        [Parameter(Mandatory)][string]$Name
    )
    $section = Get-ProbeSection -Output $Output -Name $Name
    if ([string]::IsNullOrWhiteSpace($section)) { return $null }
    try { return $section | ConvertFrom-Json }
    catch { return $null }
}

function ConvertTo-UtcDateTime {
    <#
    .SYNOPSIS
        One Kubernetes timestamp as a UTC [DateTime], whatever shape
        ConvertFrom-Json handed it back in - or $null if it is not a
        timestamp at all.

    .DESCRIPTION
        Test-DataTier.ps1's helper verbatim, and its header has the long
        account of why a [string] cast is neither an instant nor a sort key.
        The short version: ConvertFrom-Json deserializes an RFC 3339 string
        into a [DateTime], casting that to [string] renders it in the current
        culture with no zone, and on a runner four hours behind UTC that
        turned a backup taken four hours ago into one taken now. This gate's
        whole backup check is an age comparison, so it is the one helper here
        that cannot be simplified.

        Kind is handled rather than assumed: PowerShell 7 returns Kind=Utc
        for a 'Z' input, Windows PowerShell 5.1 has historically returned the
        same instant as Kind=Local, and the workflow wrapper runs 5.1.
    #>
    param([Parameter(Mandatory)][AllowNull()]$Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Local) { return $Value.ToUniversalTime() }
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
        return $Value
    }

    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    [DateTimeOffset]$parsed = [DateTimeOffset]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if ([DateTimeOffset]::TryParse($text, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed.UtcDateTime
    }
    return $null
}

function Get-YamlScalar {
    <#
    .SYNOPSIS
        Pulls a single `key: value` scalar out of a committed manifest by
        line-matching, not a YAML parser.

    .DESCRIPTION
        Test-DataTier.ps1's helper, and the same argument holds: two scalars
        are read out of one committed, CI-built manifest, and a real YAML
        parser is not part of Windows PowerShell 5.1's base install. A line
        match is proportionate against this repository's own files in a way
        it would not be against arbitrary input.

        Comment lines cannot match: the pattern anchors the key at the start
        of the line after whitespace, and a comment starts with '#'.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Key
    )
    if (-not (Test-Path $Path -PathType Leaf)) { return $null }
    $match = Select-String -Path $Path -Pattern "^\s*${Key}:\s*(.+?)\s*$" | Select-Object -First 1
    if (-not $match) { return $null }
    return $match.Matches[0].Groups[1].Value.Trim('"', "'")
}

$script:Checks = New-Object Collections.Generic.List[psobject]
function Add-Check {
    param(
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('Pass', 'Fail', 'Warn')][string]$Status,
        [string]$Detail = ''
    )
    $script:Checks.Add([pscustomobject]@{ Step = $Step; Check = $Name; Result = $Status; Detail = $Detail })
    $colour = switch ($Status) { 'Pass' { 'DarkGray' } 'Warn' { 'Yellow' } default { 'Red' } }
    $marker = switch ($Status) { 'Pass' { 'ok  ' } 'Warn' { 'warn' } default { 'FAIL' } }
    Write-Host ("  [{0}] {1,-6} {2}{3}" -f $marker, $Step, $Name, $(if ($Detail) { " - $Detail" })) -ForegroundColor $colour
}

$tempKeyFile = $null
$knownHostsFile = $null
$startedUtc = (Get-Date).ToUniversalTime()

try {
    # ---------------------------------------------------------------- #
    Write-Stage 'Preflight'
    # ---------------------------------------------------------------- #

    $failures = New-Object Collections.Generic.List[string]

    if (-not (Test-Path $ClusterManifestPath -PathType Leaf)) {
        $failures.Add("Not found: '$ClusterManifestPath'. The instance count and the ObjectStore name are read from this committed file rather than passed in, so there is nothing to check without it.")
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
            $resolvedKey = Resolve-SshPrivateKeyFile -SshPrivateKey $SshPrivateKey -SshPrivateKeyPath $SshPrivateKeyPath -VMName 'aerie-instance-gate'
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

    # Read now rather than inside the checks, so an unreadable manifest is a
    # named failure row below rather than a surprise mid-report.
    $expectedInstancesRaw = Get-YamlScalar -Path $ClusterManifestPath -Key 'instances'
    $expectedObjectStore = Get-YamlScalar -Path $ClusterManifestPath -Key 'barmanObjectName'

    Write-Host "Cluster:   $Cluster (namespace $Namespace)"
    Write-Host "Node:      $IPAddress"
    Write-Host "Manifest:  $((Resolve-Path $ClusterManifestPath).Path)"
    if ($keyFingerprint) { Write-Host "SSH key:   $keyFingerprint" }
    Write-Host 'Preflight OK. Nothing below writes to the cluster, and nothing below execs into a pod.'

    $knownHostsFile = Join-Path ([IO.Path]::GetTempPath()) "aerie-instance-gate-$([Guid]::NewGuid().ToString('N')).known_hosts"
    $ssh = @{ IPAddress = $IPAddress; User = $Username; KeyPath = $privateKeyPath; KnownHostsFile = $knownHostsFile }

    # ---------------------------------------------------------------- #
    Write-Stage 'Probe'
    # ---------------------------------------------------------------- #

    # One round trip, the same discipline every gate in this directory uses:
    # each command falls back to `echo {}` so a half-built silo answers "no
    # items" rather than aborting the probe on its first missing CRD. Single
    # quotes only, no double quotes anywhere in $probeScript - Invoke-NodeSsh
    # refuses a command containing one, because Windows PowerShell 5.1 lets
    # ssh.exe strip it and run a subtly different script on the node.
    #
    # The ObjectStore is fetched by the name the *manifest* gives rather than
    # by listing the namespace: a gate that reads whatever ObjectStore it
    # finds would pass against a second one somebody added, which is the
    # opposite of what "the ObjectStore this Cluster archives to" means. When
    # the manifest could not be read the name is empty, kubectl reports an
    # error, the section is `{}`, and the check below fails as unproven.
    $probeScript = @(
        'printf ''\n--- cluster\n'''
        "sudo k3s kubectl -n $Namespace get cluster $Cluster -o json 2>/dev/null || echo {}"
        'printf ''\n--- pods\n'''
        "sudo k3s kubectl -n $Namespace get pods -l cnpg.io/cluster=$Cluster -o json 2>/dev/null || echo {}"
        'printf ''\n--- backups\n'''
        "sudo k3s kubectl -n $Namespace get backups.postgresql.cnpg.io -o json 2>/dev/null || echo {}"
        'printf ''\n--- objectstore\n'''
        "sudo k3s kubectl -n $Namespace get objectstores.barmancloud.cnpg.io $expectedObjectStore -o json 2>/dev/null || echo {}"
        'printf ''\n--- end\n'''
    ) -join '; '

    $probe = Invoke-NodeSsh @ssh -Command $probeScript -ConnectTimeoutSec 30
    if ($probe.ExitCode -ne 0) {
        $permanentReason = Get-SshPermanentFailureReason -StdErr $probe.StdErr
        throw "The probe against $IPAddress failed as a whole$(if ($permanentReason) { ": $permanentReason" }). Nothing was checked:`n$($probe.StdErr)"
    }
    if ($probe.StdOut -notmatch '--- end') {
        throw "The probe against $IPAddress did not run to completion - its final marker is missing, so an unknown number of sections below are truncated rather than empty. Raw output:`n$($probe.StdOut)"
    }

    $liveCluster = ConvertFrom-ProbeJson -Output $probe.StdOut -Name 'cluster'
    $pods = @(Get-Items (ConvertFrom-ProbeJson -Output $probe.StdOut -Name 'pods'))
    $backups = @(Get-Items (ConvertFrom-ProbeJson -Output $probe.StdOut -Name 'backups'))
    $objectStore = ConvertFrom-ProbeJson -Output $probe.StdOut -Name 'objectstore'
    Write-Host "Collected $((@($probe.StdOut -split '--- ')).Count - 1) section(s) in one round trip."

    # ---------------------------------------------------------------- #
    Write-Stage 'Checks'
    # ---------------------------------------------------------------- #

    # --- 1: ready at the instance count the manifest declares --------------
    $expectedInstances = 0
    $haveExpectedInstances = $expectedInstancesRaw -and [int]::TryParse($expectedInstancesRaw, [ref]$expectedInstances) -and $expectedInstances -gt 0
    if (-not $haveExpectedInstances) {
        Add-Check -Step 'instances' -Name "Cluster $Cluster ready" -Status 'Fail' -Detail "couldn't read a spec.instances count out of $ClusterManifestPath - the expectation is unknown, so nothing is proven"
    }
    elseif ($null -eq $liveCluster -or -not (Get-Field $liveCluster 'status')) {
        Add-Check -Step 'instances' -Name "Cluster $Cluster ready" -Status 'Fail' -Detail "not found in namespace $Namespace, or it has no status yet"
    }
    else {
        $readyInstances = [string](Get-Path $liveCluster 'status.readyInstances')
        $liveInstances = [string](Get-Path $liveCluster 'spec.instances')
        $phase = [string](Get-Path $liveCluster 'status.phase')
        if ($readyInstances -eq [string]$expectedInstances -and $phase -eq 'Cluster in healthy state') {
            Add-Check -Step 'instances' -Name "Cluster $Cluster ready" -Status 'Pass' -Detail "$readyInstances/$expectedInstances ready, phase: $phase"
        }
        elseif ($liveInstances -ne [string]$expectedInstances) {
            # Worth its own message: this is a manifest that has not
            # reconciled, or a live Cluster somebody edited by hand, and
            # neither is "the database is down".
            Add-Check -Step 'instances' -Name "Cluster $Cluster ready" -Status 'Fail' -Detail "cluster asks for $liveInstances instance(s), the manifest says $expectedInstances - a commit hasn't reconciled, or the live Cluster was hand-edited. readyInstances=$readyInstances, phase: $phase"
        }
        else {
            Add-Check -Step 'instances' -Name "Cluster $Cluster ready" -Status 'Fail' -Detail "readyInstances=$readyInstances (want $expectedInstances), phase: $phase"
        }
    }

    # --- 2: those instances on that many distinct nodes --------------------
    # Checked against where the pods actually landed rather than against the
    # anti-affinity rule that asked for it: a `required` rule that silently
    # did not apply (a wrong label selector, a topologyKey mismatch) looks
    # identical to one that did, right up until a node dies and takes two
    # instances with it.
    if ($pods.Count -eq 0) {
        Add-Check -Step 'spread' -Name 'Instances on distinct nodes' -Status 'Fail' -Detail "no instance pods found (label cnpg.io/cluster=$Cluster in namespace $Namespace)"
    }
    else {
        $nodeNames = @($pods | ForEach-Object { [string](Get-Path $_ 'spec.nodeName') } | Where-Object { $_ })
        $distinct = @($nodeNames | Select-Object -Unique)
        if ($nodeNames.Count -ne $pods.Count) {
            Add-Check -Step 'spread' -Name 'Instances on distinct nodes' -Status 'Fail' -Detail "$($pods.Count - $nodeNames.Count) instance pod(s) not yet scheduled (no spec.nodeName)"
        }
        elseif ($haveExpectedInstances -and $pods.Count -ne $expectedInstances) {
            Add-Check -Step 'spread' -Name 'Instances on distinct nodes' -Status 'Fail' -Detail "$($pods.Count) instance pod(s), the manifest declares $expectedInstances"
        }
        elseif ($distinct.Count -ne $pods.Count) {
            Add-Check -Step 'spread' -Name 'Instances on distinct nodes' -Status 'Fail' -Detail "$($pods.Count) pod(s) across only $($distinct.Count) node(s): $($nodeNames -join ', ') - required anti-affinity did not apply"
        }
        else {
            Add-Check -Step 'spread' -Name 'Instances on distinct nodes' -Status 'Pass' -Detail "$($pods.Count) pod(s) across $($distinct.Count) node(s): $($distinct -join ', ')"
        }
    }

    # --- 3: a completed Backup, recent, named ------------------------------
    # The newest one that actually completed, not the newest one there is: a
    # backup running right now is neither a pass nor a reason to ignore
    # yesterday's good one, and a failed one this morning does not undo it.
    # The threshold is a completion time rather than a start time - a base
    # backup that started inside the window and is still running has not
    # protected anything yet.
    $completed = @($backups | Where-Object { [string](Get-Path $_ 'status.phase') -eq 'completed' })
    if ($backups.Count -eq 0) {
        Add-Check -Step 'backup' -Name 'Completed Backup within window' -Status 'Fail' -Detail "no Backup objects in namespace $Namespace at all - the ScheduledBackup has never produced one"
    }
    elseif ($completed.Count -eq 0) {
        $phases = @($backups | ForEach-Object { "$(Get-Path $_ 'metadata.name')=$(Get-Path $_ 'status.phase')" })
        Add-Check -Step 'backup' -Name 'Completed Backup within window' -Status 'Fail' -Detail "$($backups.Count) Backup object(s), none in phase completed: $($phases -join ', ')"
    }
    else {
        $newest = $completed |
            Sort-Object { $moment = ConvertTo-UtcDateTime (Get-Path $_ 'status.stoppedAt'); if ($null -eq $moment) { [DateTime]::MinValue } else { $moment } } -Descending |
            Select-Object -First 1
        $name = [string](Get-Path $newest 'metadata.name')
        $stoppedAtRaw = Get-Path $newest 'status.stoppedAt'
        $stopped = ConvertTo-UtcDateTime $stoppedAtRaw
        if ($null -eq $stopped) {
            Add-Check -Step 'backup' -Name 'Completed Backup within window' -Status 'Fail' -Detail "$name is completed, but status.stoppedAt ('$stoppedAtRaw') isn't a timestamp - its age cannot be evaluated"
        }
        else {
            $age = (Get-Date).ToUniversalTime() - $stopped
            $stamp = $stopped.ToString('yyyy-MM-ddTHH:mm:ssZ')
            if ($age.TotalHours -le $MaxBackupAgeHours) {
                Add-Check -Step 'backup' -Name 'Completed Backup within window' -Status 'Pass' -Detail "$name stopped $stamp, $([math]::Round($age.TotalHours, 1))h ago (limit ${MaxBackupAgeHours}h)"
            }
            else {
                Add-Check -Step 'backup' -Name 'Completed Backup within window' -Status 'Fail' -Detail "the newest completed Backup is $name, stopped $stamp - $([math]::Round($age.TotalHours, 1))h ago, past the ${MaxBackupAgeHours}h limit"
            }
        }
    }

    # --- 4: continuous archiving, and where the segments land --------------
    # CNPG has no status.lastArchivedWALTime scalar; the live signal is a
    # status.conditions entry of type ContinuousArchiving, which the operator
    # flips to False with a message the moment an archive attempt fails and
    # back to True on the next success - so, unlike a timestamp, it never
    # needs a staleness judgment on a quiet cluster.
    #
    # The prefix is assembled rather than guessed: barman-cloud writes under
    # <destinationPath>/<serverName>, and serverName defaults to the
    # Cluster's own name when the ObjectStore does not override it. Naming it
    # is the point of this row - "archiving is healthy" is worth much less
    # than "archiving is healthy, into this".
    $archivingCondition = Get-Condition $liveCluster 'ContinuousArchiving'
    if (-not $expectedObjectStore) {
        Add-Check -Step 'archiving' -Name 'Continuous WAL archiving' -Status 'Fail' -Detail "couldn't read a barmanObjectName out of $ClusterManifestPath - the destination is unknown, so a healthy condition proves nothing about where segments are going"
    }
    elseif ($null -eq $objectStore -or -not (Get-Path $objectStore 'metadata.name')) {
        Add-Check -Step 'archiving' -Name 'Continuous WAL archiving' -Status 'Fail' -Detail "ObjectStore '$expectedObjectStore' not found in namespace $Namespace, though the manifest names it as this Cluster's barmanObjectName"
    }
    else {
        $destination = [string](Get-Path $objectStore 'spec.configuration.destinationPath')
        $serverName = [string](Get-Path $objectStore 'spec.configuration.serverName')
        if (-not $serverName) { $serverName = $Cluster }
        $prefix = if ($destination) { "$($destination.TrimEnd('/'))/$serverName" } else { "<no destinationPath on $expectedObjectStore>/$serverName" }

        if ($null -eq $archivingCondition) {
            Add-Check -Step 'archiving' -Name 'Continuous WAL archiving' -Status 'Fail' -Detail "no ContinuousArchiving condition on $Cluster - no WAL has ever archived successfully to $prefix. Check the ObjectStore's credential and the barman-cloud plugin"
        }
        elseif ((Get-Field $archivingCondition 'status') -eq 'True') {
            Add-Check -Step 'archiving' -Name 'Continuous WAL archiving' -Status 'Pass' -Detail "healthy, into $prefix (ObjectStore $expectedObjectStore)"
        }
        else {
            Add-Check -Step 'archiving' -Name 'Continuous WAL archiving' -Status 'Fail' -Detail "not healthy, into $prefix - $(Format-Condition $archivingCondition)"
        }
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
    Select-Object Step, Check, Result, @{ Name = 'Detail'; Expression = { if ($_.Detail.Length -gt 90) { $_.Detail.Substring(0, 89) + '...' } else { $_.Detail } } } |
    Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { Write-Host $_.TrimEnd() }

if ($failed -gt 0) {
    Write-Host ''
    Write-Host 'Failures in full:' -ForegroundColor Red
    foreach ($check in ($script:Checks | Where-Object { $_.Result -eq 'Fail' })) {
        Write-Host "  [$($check.Step)] $($check.Check)" -ForegroundColor Red
        Write-Host "      $($check.Detail)"
    }
}

if ($env:GITHUB_STEP_SUMMARY) {
    $tick = [char]0x60
    $lines = @(
        "## $Cluster instance gate - $(if ($failed -gt 0) { 'FAILED' } else { 'passed' })"
        ''
        "$passed passed, $warned warning(s), $failed failed, against $tick$Cluster$tick in namespace $tick$Namespace$tick on $tick$IPAddress$tick in ${elapsed} min."
        ''
        '| Check | Result | Detail |'
        '|---|---|---|'
    )
    foreach ($check in $script:Checks) {
        $mark = switch ($check.Result) { 'Pass' { 'PASS' } 'Warn' { 'WARN' } default { 'FAIL' } }
        $detail = ($check.Detail -replace '\|', '\|')
        $lines += "| $($check.Check) | $mark | $detail |"
    }
    $lines += @(
        ''
        '_Read-only: the Cluster, its instance pods, the Backup objects in that namespace, and the ObjectStore. Nothing here writes, and nothing here execs into a pod._'
    )
    Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value ($lines -join "`n")
}

Write-Host ''
if ($failed -gt 0) {
    Write-Host "$Cluster instance gate FAILED: $failed check(s) of $($script:Checks.Count) in ${elapsed} min." -ForegroundColor Red
    Write-Host 'Nothing was changed. A check this gate could not evaluate is reported as a failure rather than'
    Write-Host 'skipped, so read each line above for which of the two it is. docs/hatch-instance.md has the'
    Write-Host 'silo end to end; docs/disaster-recovery.md has what a failing backup or archiving row costs.'
    exit 1
}

Write-Host "$Cluster instance gate passed: $($script:Checks.Count) check(s) in ${elapsed} min." -ForegroundColor Green
if ($warned -gt 0) {
    Write-Host "$warned advisory warning(s) above - they do not fail the gate, and each says why."
}
Write-Host ''
Write-Host 'This says the database is the declared size, spread, backed up and archiving. It says nothing'
Write-Host 'about whether a restore from those backups works - that is a rehearsal, recorded by date in'
Write-Host 'docs/disaster-recovery.md, and no re-runnable gate can stand in for it.'
exit 0
