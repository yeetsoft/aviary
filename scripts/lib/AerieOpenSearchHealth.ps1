<#
.SYNOPSIS
    The failure detail for a non-green OpenSearch cluster: which indices, or
    failing that which shards, are holding it down.

.DESCRIPTION
    Dot-source this from scripts/k3s/Test-Observability.ps1:

        . (Join-Path $PSScriptRoot '..\lib\AerieOpenSearchHealth.ps1')
        $detail = Get-AerieOpenSearchHealthDetail -Status $osStatus -Indices $osAllIndices -Shards $osShards

    A plain function over plain lists, with no cluster in sight, so it is
    tested without one (scripts/tests/AerieOpenSearchHealth.test.ps1). The two
    lists are `_cat/indices` and `_cat/shards` read as JSON, the first with
    expand_wildcards=all so hidden and closed indices are in it.

    Why shards as well as indices: `_cluster/health` counts every shard of
    every index, hidden and closed ones included, and a bare "yellow" with an
    empty index list used to end the investigation. Naming each unassigned
    shard (index, primary or replica, and the reason OpenSearch gives) turns
    that into a pointer to the index that needs fixing.
#>

function Get-AerieOpenSearchHealthDetail {
    <#
    .SYNOPSIS
        One line saying why the cluster is not green, naming the cause when
        either list holds one.
    #>
    param(
        [Parameter(Mandatory)][string]$Status,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Indices,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Shards
    )

    # Local, not Get-Field from the calling script: this file is dot-sourced
    # before that script defines anything, and under Set-StrictMode a missing
    # property throws instead of reading as empty.
    $read = {
        param($Row, [string]$Name)
        if ($null -eq $Row) { return '' }
        $property = $Row.PSObject.Properties[$Name]
        if ($null -eq $property -or $null -eq $property.Value) { return '' }
        return [string]$property.Value
    }

    # Blank health counts as unhealthy: a closed index reports none, and an
    # index whose health could not be read is no more green than one that
    # said yellow. Skipping blanks is what made a closed index invisible.
    $unhealthy = @($Indices | Where-Object { (& $read $_ 'health') -ne 'green' })
    if ($unhealthy.Count -gt 0) {
        $named = @($unhealthy | ForEach-Object {
            $health = & $read $_ 'health'
            if (-not $health) { $health = 'closed or unreadable' }
            "$(& $read $_ 'index') ($health, rep=$(& $read $_ 'rep'))"
        })
        return "$Status, not green - $($named -join '; ')"
    }

    $unassigned = @($Shards | Where-Object { (& $read $_ 'state') -eq 'UNASSIGNED' })
    if ($unassigned.Count -gt 0) {
        $named = @($unassigned | ForEach-Object {
            $kind = switch (& $read $_ 'prirep') { 'p' { 'primary' } 'r' { 'replica' } default { 'unknown role' } }
            $reason = & $read $_ 'unassigned.reason'
            if (-not $reason) { $reason = 'no reason given' }
            "$(& $read $_ 'index') shard $(& $read $_ 'shard') $kind ($reason)"
        })
        return "$Status, not green - no index reports a non-green health, but $($unassigned.Count) shard(s) are unassigned: $($named -join '; ')"
    }

    return "$Status, not green - no index reports a non-green health and the shard list holds no unassigned shard, so _cat/indices and _cat/shards were unreadable or the cause is not a shard at all"
}
