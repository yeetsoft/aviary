<#
.SYNOPSIS
    Takes one node out of the cluster for good: cordons and drains it,
    uninstalls k3s on the guest if it still answers SSH, deletes its Node and
    Longhorn objects, and verifies both are gone.

.DESCRIPTION
    The cluster-side half of removing a node that is never coming back -
    dispatched by .github/workflows/remove-node.yml after the node itself is
    already off. It reaches the cluster over SSH to a k3s **server**
    (-ServerAddress), never to the node being removed, so it works when that
    machine is already gone.

    Copies its SSH mechanics from Install-K3sNode.ps1 (lib\AerieSsh.ps1,
    Write-Stage) and its cluster-reading shape from Move-NodeOsDisk.ps1
    (ConvertTo-ClusterNodeList, the quorum count against the full etcd
    membership rather than just the Ready members).

    Stages, each reporting what it found before it acts:
      1. Preflight - the server answers, and the target node's object, its
                     Ready condition and its role (server or agent, from the
                     node-role.kubernetes.io/etcd label) are read. A target
                     not found in `get nodes` is "already absent", not an
                     error - every later stage's no-op branch depends on
                     that. Removing a server takes an etcd member with it, so
                     a server target's full etcd membership is counted here
                     too, and the run refuses outright if removing it would
                     leave fewer than 2 members standing - not waived by
                     -EvenIfReady, which is about readiness, not quorum. See
                     scripts/k3s/README.md's "Servers and agents" section for
                     the arithmetic.
      2. Guard     - a node whose Ready condition is True stops the run here,
                     naming the node, its role and the two objects stage 5/6
                     would delete. -EvenIfReady is the only way past.
                     -PreflightOnly prints that same plan and returns here,
                     before anything is touched.
      3. Cordon and drain - skipped (reported) when the node is absent, or
                     already NotReady with no running pods.
      4. Uninstall - only if the guest itself answers port 22 on its own
                     InternalIP (never -ServerAddress). A guest that does not
                     answer is the expected case, not a failure. One that
                     does gets the uninstall script matching the role read in
                     stage 1 - k3s-uninstall.sh for a server,
                     k3s-agent-uninstall.sh for an agent - and a non-zero exit
                     there is a failure.
      5. Delete    - `kubectl delete node`, then the Longhorn node's
                     scheduling turned off (its webhook refuses to delete a
                     schedulable node), then
                     `kubectl -n longhorn-system delete nodes.longhorn.io`,
                     both with --ignore-not-found=true, which is what makes a
                     re-run against a half-removed node a no-op instead of a
                     NotFound error.
      6. Verify    - re-reads both lists and asserts the name is in neither.

    Idempotent throughout: an object that is already absent is a reported
    no-op at every stage, not an error.

.PARAMETER ServerAddress
    A k3s **server**'s LAN address - never the node being removed. Every
    cluster read and write in this script goes through this node's own
    `sudo k3s kubectl`.

.PARAMETER NodeName
    The node to remove. Matched against the live Node object's name
    case-insensitively on input, then compared lower-cased - k3s registers
    nodes under their lower-cased hostname.

.PARAMETER EvenIfReady
    The only way past Guard. A node whose Ready condition is True is refused
    otherwise, since removing one that is still answering skips the chance to
    drain it cleanly.

.PARAMETER PreflightOnly
    Prints the plan - the node, its role, its readiness, and the exact
    objects stages 5 and 6 would touch - and returns before anything is
    cordoned, drained, uninstalled or deleted.

.EXAMPLE
    # A worker that is already powered off
    .\Remove-K3sNode.ps1 -ServerAddress 192.0.2.21 -NodeName aerie-node-4 `
        -SshPrivateKeyPath ~\.ssh\id_ed25519

.EXAMPLE
    # Checking what a removal would do, without touching anything
    .\Remove-K3sNode.ps1 -ServerAddress 192.0.2.21 -NodeName aerie-node-4 `
        -SshPrivateKeyPath ~\.ssh\id_ed25519 -PreflightOnly

.EXAMPLE
    # A node that is still Ready and is being removed anyway
    .\Remove-K3sNode.ps1 -ServerAddress 192.0.2.21 -NodeName aerie-node-4 `
        -SshPrivateKeyPath ~\.ssh\id_ed25519 -EvenIfReady
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^(\d{1,3}\.){3}\d{1,3}$')]
    [string]$ServerAddress,

    [Parameter(Mandatory)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$')]
    [string]$NodeName,

    [string]$Username = 'aerie',

    [string]$SshPrivateKeyPath,
    [string]$SshPrivateKey,

    [switch]$EvenIfReady,
    [switch]$PreflightOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\hyperv\lib\AerieSsh.ps1')
. (Join-Path $PSScriptRoot 'lib\AerieNodeDisk.ps1')

# Lower-cased once: k3s registers a node under its lower-cased hostname, the
# same normalisation Install-K3sNode.ps1 applies to -VMName before using it
# as a node name.
$targetName = $NodeName.ToLowerInvariant()

function ConvertTo-ClusterNodeList {
    <#
    .SYNOPSIS
        Turns `kubectl get nodes -o json` into the four facts this script
        reasons about: name, address, readiness, and whether the node carries
        an etcd member. Copied from Move-NodeOsDisk.ps1, which this mirrors.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)

    $nodes = New-Object Collections.Generic.List[psobject]
    if ([string]::IsNullOrWhiteSpace($Json)) { return $nodes }

    $parsed = $Json | ConvertFrom-Json
    foreach ($item in @(Get-Field $parsed 'items' | Where-Object { $_ })) {
        $metadata = Get-Field $item 'metadata'
        $status = Get-Field $item 'status'
        $labels = if ($metadata) { Get-Field $metadata 'labels' } else { $null }

        $addresses = if ($status) { @(Get-Field $status 'addresses' | Where-Object { $_ }) } else { @() }
        $internalIp = ''
        foreach ($address in $addresses) {
            if ([string](Get-Field $address 'type') -eq 'InternalIP') { $internalIp = [string](Get-Field $address 'address'); break }
        }

        $conditions = if ($status) { @(Get-Field $status 'conditions' | Where-Object { $_ }) } else { @() }
        $ready = $false
        foreach ($condition in $conditions) {
            if ([string](Get-Field $condition 'type') -eq 'Ready') { $ready = ([string](Get-Field $condition 'status') -eq 'True'); break }
        }

        $nodes.Add([pscustomobject]@{
                Name         = [string](Get-Field $metadata 'name')
                InternalIp   = $internalIp
                Ready        = $ready
                IsEtcdMember = $null -ne $labels -and $null -ne (Get-Field $labels 'node-role.kubernetes.io/etcd')
            })
    }
    return $nodes
}

function Invoke-K3sKubectl {
    <#
    .SYNOPSIS
        Runs `sudo k3s kubectl <Arguments>` on a server and throws on a
        non-zero exit, naming the command and the server. Copied from
        Move-NodeOsDisk.ps1's own helper of the same name and shape.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Ssh,
        [Parameter(Mandatory)][string]$Arguments,
        [int]$ConnectTimeoutSec = 30
    )
    $result = Invoke-NodeSsh @Ssh -Command "sudo k3s kubectl $Arguments" -ConnectTimeoutSec $ConnectTimeoutSec
    if ($result.ExitCode -ne 0) {
        throw "kubectl $Arguments failed on $($Ssh.IPAddress) (exit $($result.ExitCode)):`n$($result.StdOut)$($result.StdErr)"
    }
    return $result.StdOut
}

function Write-RemovalPlan {
    <#
    .SYNOPSIS
        The plan Guard refuses to proceed past without -EvenIfReady, and the
        same text -PreflightOnly prints instead of refusing.
    #>
    param(
        [Parameter(Mandatory)][bool]$Found,
        [string]$Role,
        [Nullable[bool]]$Ready
    )
    Write-Host ''
    Write-Host 'Plan:'
    if (-not $Found) {
        Write-Host "  '$targetName' is already absent from 'kubectl get nodes' - nothing to cordon, drain or uninstall."
        Write-Host '  Delete would still (idempotently) ensure absence of:'
    }
    else {
        Write-Host "  Node:  $targetName"
        Write-Host "  Role:  $Role"
        Write-Host "  Ready: $Ready"
        Write-Host '  Would delete:'
    }
    Write-Host "    - node/$targetName"
    Write-Host "    - nodes.longhorn.io/$targetName (longhorn-system)"
}

$tempKeyFile = $null
$knownHostsFile = $null
$startedUtc = (Get-Date).ToUniversalTime()

# Carried into the GITHUB_STEP_SUMMARY block at the end.
$targetFoundAtStart = $false
$roleDescription = 'unknown - node not found in the cluster'
$readyAtStart = $null
$cordonDrainSummary = ''
$uninstallSummary = ''
$hyperVSummary = ''

try {
    # ---------------------------------------------------------------- #
    Write-Stage 'Preflight'
    # ---------------------------------------------------------------- #

    $failures = New-Object Collections.Generic.List[string]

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
            $resolvedKey = Resolve-SshPrivateKeyFile -SshPrivateKey $SshPrivateKey -SshPrivateKeyPath $SshPrivateKeyPath -VMName $targetName
            $privateKeyPath = $resolvedKey.Path
            $tempKeyFile = $resolvedKey.TempFile
            $keyFingerprint = $resolvedKey.Fingerprint
        }
        catch {
            $failures.Add($_.Exception.Message)
        }
    }

    if (-not (Test-TcpPort -IPAddress $ServerAddress -Port 22)) {
        $failures.Add("$ServerAddress isn't answering on port 22. Confirm -ServerAddress names a live k3s server, not the node being removed.")
    }

    if ($failures.Count -gt 0) {
        $detail = ($failures | ForEach-Object { "  - $_" }) -join "`n"
        throw "Preflight failed for '$targetName' via $ServerAddress with $($failures.Count) problem(s):`n$detail"
    }

    Write-Host "Server:  $ServerAddress"
    Write-Host "Node:    $targetName"
    if ($keyFingerprint) { Write-Host "SSH key: $keyFingerprint" }

    # GetTempPath, not $env:TEMP: this script only reaches the cluster over SSH,
    # so it runs from any machine with pwsh and a key, and $env:TEMP is unset
    # off Windows (lib/AerieSsh.ps1 makes the same choice).
    $knownHostsFile = Join-Path ([IO.Path]::GetTempPath()) "aerie-remove-k3s-$targetName-$([Guid]::NewGuid().ToString('N')).known_hosts"
    $ssh = @{ IPAddress = $ServerAddress; User = $Username; KeyPath = $privateKeyPath; KnownHostsFile = $knownHostsFile }

    $nodesProbe = Invoke-NodeSsh @ssh -Command 'sudo k3s kubectl get nodes -o json 2>/dev/null || echo {}' -ConnectTimeoutSec 20
    if ($nodesProbe.ExitCode -ne 0) {
        $permanentReason = Get-SshPermanentFailureReason -StdErr $nodesProbe.StdErr
        throw "SSH to $ServerAddress as '$Username' failed$(if ($permanentReason) { ": $permanentReason" }):`n$($nodesProbe.StdErr)"
    }

    $clusterNodes = @(ConvertTo-ClusterNodeList -Json $nodesProbe.StdOut)
    $targetMatches = @($clusterNodes | Where-Object { $_.Name -eq $targetName })
    $targetFound = $targetMatches.Count -gt 0
    $targetNode = if ($targetFound) { $targetMatches[0] } else { $null }
    $targetFoundAtStart = $targetFound

    if (-not $targetFound) {
        Write-Host "'$targetName' was not found in 'kubectl get nodes' - already absent. Treating every later stage as a no-op where there is nothing left to do."
    }
    else {
        $roleDescription = if ($targetNode.IsEtcdMember) { 'server (etcd member)' } else { 'agent (worker)' }
        $readyAtStart = $targetNode.Ready
        Write-Host "Role:       $roleDescription"
        Write-Host "Ready:      $($targetNode.Ready)"
        Write-Host "InternalIP: $(if ($targetNode.InternalIp) { $targetNode.InternalIp } else { '(none)' })"

        # --- quorum: the refusal -EvenIfReady does not widen ------------- #
        if ($targetNode.IsEtcdMember) {
            # The full membership, not just the Ready ones - a planned
            # removal should not trust a member that is itself already down.
            # Same reasoning Move-NodeOsDisk.ps1 counts quorum with.
            $etcdMemberCount = @($clusterNodes | Where-Object { $_.IsEtcdMember }).Count
            $remaining = $etcdMemberCount - 1
            if ($remaining -lt 2) {
                throw "Removing '$targetName' takes an etcd member with it: $etcdMemberCount member(s) today, and removing this one would leave $remaining - below the 2 a cluster needs to keep quorum. See scripts/k3s/README.md's 'Servers and agents' section for the arithmetic. This refusal is not waived by -EvenIfReady, which is about readiness, not quorum."
            }
            Write-Host "Quorum:     $etcdMemberCount etcd member(s) today; removing this one leaves $remaining, which is >= 2."
        }
    }

    $hyperVModuleAvailable = [bool](Get-Module -ListAvailable -Name Hyper-V)
    $hyperVVm = if ($hyperVModuleAvailable) { Get-VM -Name $targetName -ErrorAction SilentlyContinue } else { $null }

    # ---------------------------------------------------------------- #
    Write-Stage 'Guard'
    # ---------------------------------------------------------------- #

    $wouldBlock = $targetFound -and $targetNode.Ready -and -not $EvenIfReady

    if ($PreflightOnly) {
        Write-RemovalPlan -Found $targetFound -Role $roleDescription -Ready $readyAtStart
        if ($wouldBlock) {
            Write-Host ''
            Write-Host "Without -PreflightOnly, this would stop here: '$targetName' is Ready and -EvenIfReady was not passed. Pass -EvenIfReady to remove it anyway." -ForegroundColor Yellow
        }

        Write-Host ''
        Write-Host 'Hyper-V:'
        if (-not $hyperVModuleAvailable) {
            Write-Host "  Hyper-V module not available on $env:COMPUTERNAME - this stage would skip."
        }
        elseif (-not $hyperVVm) {
            Write-Host "  No VM named '$targetName' on $env:COMPUTERNAME - this stage would skip."
        }
        else {
            Write-Host "  VM:    $targetName ($($hyperVVm.State))"
            $taskName = "Aerie-VMConsoleLog-$targetName"
            $taskExists = [bool](Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)
            Write-Host "  Task:  $taskName $(if ($taskExists) { 'exists' } else { 'already absent' })"
            $planDisks = @(Get-VMHardDiskDrive -VMName $targetName | ForEach-Object { Get-VHD -Path $_.Path })
            foreach ($disk in $planDisks) {
                Write-Host "  VHDX:  $($disk.Path)  $(Format-Size ([int64]$disk.Size)) virtual"
            }
            Write-Host '  Neither VHDX would be deleted - reclaiming disk space is a decision for the operator.'
        }

        Write-Host ''
        Write-Host '-PreflightOnly: stopping here without touching the cluster.' -ForegroundColor Yellow
        return
    }

    if ($wouldBlock) {
        throw "Node '$targetName' ($roleDescription) is Ready. Removing a node that is still answering skips the chance to drain it cleanly - pass -EvenIfReady to proceed anyway. This would delete:`n  - node/$targetName`n  - nodes.longhorn.io/$targetName (longhorn-system)"
    }

    # ---------------------------------------------------------------- #
    Write-Stage 'Cordon and drain'
    # ---------------------------------------------------------------- #

    if (-not $targetFound) {
        Write-Host "'$targetName' is not present - nothing to cordon or drain."
        $cordonDrainSummary = 'skipped - node already absent'
    }
    else {
        $skipDrain = $false
        if (-not $targetNode.Ready) {
            $podsCheck = Invoke-NodeSsh @ssh -Command "sudo k3s kubectl get pods -A --field-selector spec.nodeName=$targetName --no-headers 2>/dev/null" -ConnectTimeoutSec 20
            if ($podsCheck.ExitCode -eq 0 -and -not $podsCheck.StdOut.Trim()) { $skipDrain = $true }
        }

        if ($skipDrain) {
            Write-Host "'$targetName' is NotReady and holds no running pods - skipping cordon and drain."
            $cordonDrainSummary = 'skipped - NotReady with no running pods'
        }
        else {
            Invoke-K3sKubectl -Ssh $ssh -Arguments "cordon $targetName" | Out-Null
            Write-Host "  cordoned."
            Invoke-K3sKubectl -Ssh $ssh -Arguments "drain $targetName --ignore-daemonsets --delete-emptydir-data" -ConnectTimeoutSec 20 | Out-Null
            Write-Host "  drained."
            $cordonDrainSummary = 'cordoned and drained'
        }
    }

    # ---------------------------------------------------------------- #
    Write-Stage 'Uninstall'
    # ---------------------------------------------------------------- #

    if (-not $targetFound -or -not $targetNode.InternalIp) {
        Write-Host "No InternalIP known for '$targetName' - nothing to probe. If the guest is still running, uninstall it by hand."
        $uninstallSummary = 'skipped - no InternalIP known'
    }
    elseif (-not (Test-TcpPort -IPAddress $targetNode.InternalIp -Port 22)) {
        Write-Host "  $($targetNode.InternalIp):22 not answering - expected, the node is gone."
        $uninstallSummary = "skipped - $($targetNode.InternalIp):22 did not answer"
    }
    else {
        $uninstallScript = if ($targetNode.IsEtcdMember) { '/usr/local/bin/k3s-uninstall.sh' } else { '/usr/local/bin/k3s-agent-uninstall.sh' }
        # Best-effort: the same key material reaches the node as reaches the
        # server, which is usually but not necessarily true of the node's
        # own credentials.
        $nodeSsh = @{ IPAddress = $targetNode.InternalIp; User = $Username; KeyPath = $privateKeyPath; KnownHostsFile = $knownHostsFile }
        $uninstall = Invoke-NodeSsh @nodeSsh -Command "test -x $uninstallScript && sudo $uninstallScript || echo 'no $uninstallScript found'" -ConnectTimeoutSec 20
        if ($uninstall.ExitCode -ne 0) {
            throw "$uninstallScript failed on $($targetNode.InternalIp) (exit $($uninstall.ExitCode)):`n$($uninstall.StdOut)$($uninstall.StdErr)"
        }
        Write-Host "  $uninstallScript ran on $($targetNode.InternalIp)."
        $uninstallSummary = "ran $uninstallScript on $($targetNode.InternalIp)"
    }

    # ---------------------------------------------------------------- #
    Write-Stage 'Delete'
    # ---------------------------------------------------------------- #

    Invoke-K3sKubectl -Ssh $ssh -Arguments "delete node $targetName --ignore-not-found=true" | Out-Null
    Write-Host "  node/${targetName}: deleted (or already absent)."

    # Longhorn's admission webhook refuses to delete a node that still allows
    # scheduling, even one whose Kubernetes node is gone and that holds no
    # replica or engine ("could not delete node ... node schedulable true").
    # Turning scheduling off is what it asks for, and costs nothing on a node
    # about to go. Read first, so an absent object stays a no-op. YAML, not
    # JSON, for the patch: Invoke-NodeSsh refuses a double quote.
    $longhornNode = Invoke-K3sKubectl -Ssh $ssh -Arguments "-n longhorn-system get nodes.longhorn.io $targetName --ignore-not-found=true -o name"
    if ("$longhornNode".Trim()) {
        Invoke-K3sKubectl -Ssh $ssh -Arguments "-n longhorn-system patch nodes.longhorn.io $targetName --type merge -p 'spec: {allowScheduling: false}'" | Out-Null
        Write-Host "  nodes.longhorn.io/${targetName}: scheduling turned off."
    }
    Invoke-K3sKubectl -Ssh $ssh -Arguments "-n longhorn-system delete nodes.longhorn.io $targetName --ignore-not-found=true" | Out-Null
    Write-Host "  nodes.longhorn.io/${targetName}: deleted (or already absent)."

    # ---------------------------------------------------------------- #
    Write-Stage 'Verify'
    # ---------------------------------------------------------------- #

    $finalNodesProbe = Invoke-NodeSsh @ssh -Command 'sudo k3s kubectl get nodes -o json 2>/dev/null || echo {}' -ConnectTimeoutSec 20
    if ($finalNodesProbe.ExitCode -ne 0) {
        throw "Could not re-read 'kubectl get nodes' on $ServerAddress to verify (exit $($finalNodesProbe.ExitCode)):`n$($finalNodesProbe.StdOut)$($finalNodesProbe.StdErr)"
    }
    $finalClusterNodes = @(ConvertTo-ClusterNodeList -Json $finalNodesProbe.StdOut)
    if (@($finalClusterNodes | Where-Object { $_.Name -eq $targetName }).Count -gt 0) {
        throw "'$targetName' is still present in 'kubectl get nodes' after Delete."
    }
    Write-Host "  node/${targetName}: absent."

    $finalLonghorn = Invoke-NodeSsh @ssh -Command "sudo k3s kubectl -n longhorn-system get nodes.longhorn.io $targetName 2>&1" -ConnectTimeoutSec 20
    if ($finalLonghorn.ExitCode -eq 0) {
        throw "'nodes.longhorn.io/$targetName' (longhorn-system) is still present after Delete:`n$($finalLonghorn.StdOut)"
    }
    if ($finalLonghorn.StdOut -notmatch 'NotFound') {
        throw "Could not confirm 'nodes.longhorn.io/$targetName' is absent - the read itself failed (exit $($finalLonghorn.ExitCode)):`n$($finalLonghorn.StdOut)$($finalLonghorn.StdErr)"
    }
    Write-Host "  nodes.longhorn.io/${targetName}: absent."

    # ---------------------------------------------------------------- #
    Write-Stage 'Hyper-V'
    # ---------------------------------------------------------------- #

    $disks = @()
    if (-not $hyperVModuleAvailable) {
        Write-Host "Hyper-V module not available on $env:COMPUTERNAME - skipping VM and console-log cleanup."
        $hyperVSummary = 'skipped - Hyper-V module not available on this host'
    }
    elseif (-not $hyperVVm) {
        Write-Host "No VM named '$targetName' on $env:COMPUTERNAME - skipping VM and console-log cleanup."
        $hyperVSummary = "skipped - no VM named '$targetName' on $env:COMPUTERNAME"
    }
    else {
        if ($hyperVVm.State -ne 'Off') {
            Stop-VM -Name $targetName -Force -ErrorAction SilentlyContinue
        }
        $hyperVVm = Get-VM -Name $targetName
        Write-Host "  VM '$targetName' is $($hyperVVm.State)."

        $taskName = "Aerie-VMConsoleLog-$targetName"
        if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
            $taskResult = 'unregistered'
        }
        else {
            $taskResult = 'already absent'
        }
        Write-Host "  ${taskName}: $taskResult."

        # console-log-shipper.ps1 lives beside os-disk.vhdx (scripts/hyperv/README.md,
        # On-disk layout) - found from the live VM rather than reconstructed from
        # -OsDiskPath, which this script never takes.
        $osDrive = Get-VMHardDiskDrive -VMName $targetName | Where-Object { (Split-Path -Leaf $_.Path) -eq 'os-disk.vhdx' } | Select-Object -First 1
        if ($osDrive) {
            $shipperScript = Join-Path (Split-Path -Parent $osDrive.Path) 'console-log-shipper.ps1'
            if (Test-Path $shipperScript -PathType Leaf) {
                Remove-Item -Path $shipperScript -Force
                $shipperResult = "removed $shipperScript"
            }
            else {
                $shipperResult = "$shipperScript already absent"
            }
        }
        else {
            $shipperResult = 'could not locate os-disk.vhdx, so the shipper script location is unknown - nothing removed'
        }
        Write-Host "  $shipperResult."

        $disks = @(Get-VMHardDiskDrive -VMName $targetName | ForEach-Object { Get-VHD -Path $_.Path })
        Write-Host ''
        foreach ($disk in $disks) {
            Write-Host "  $($disk.Path)  $(Format-Size ([int64]$disk.Size)) virtual"
        }
        Write-Host 'Neither VHDX was deleted - reclaiming disk space is a decision for the operator.'

        $hyperVSummary = "VM $($hyperVVm.State); task $taskResult; shipper $shipperResult"
    }

    # ---------------------------------------------------------------- #
    Write-Stage 'Done'
    # ---------------------------------------------------------------- #

    $elapsed = [math]::Round(((Get-Date).ToUniversalTime() - $startedUtc).TotalMinutes, 1)
    Write-Host "'$targetName' is removed from the cluster in ${elapsed} min." -ForegroundColor Green

    if ($env:GITHUB_STEP_SUMMARY) {
        $tick = [char]0x60
        $lines = @(
            "## k3s node removed: $tick$targetName$tick"
            ''
            '| | |'
            '|---|---|'
            "| Server | $tick$ServerAddress$tick |"
            "| Role | $roleDescription |"
            "| Already absent at start | $(-not $targetFoundAtStart) |"
            "| Cordon/drain | $cordonDrainSummary |"
            "| Uninstall | $uninstallSummary |"
            "| node/$targetName | deleted (--ignore-not-found) |"
            "| nodes.longhorn.io/$targetName | deleted (--ignore-not-found) |"
            "| Verified absent | yes |"
            "| Hyper-V | $hyperVSummary |"
        )
        if ($disks) {
            foreach ($disk in $disks) {
                $lines += "| VHDX | $tick$($disk.Path)$tick - $(Format-Size ([int64]$disk.Size)) virtual, not deleted |"
            }
        }
        $lines += "| Elapsed | ${elapsed} min |"
        Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value ($lines -join "`n")
    }
}
finally {
    if ($tempKeyFile) { Remove-Item $tempKeyFile -Force -ErrorAction SilentlyContinue }
    if ($knownHostsFile) { Remove-Item $knownHostsFile -Force -ErrorAction SilentlyContinue }
}
