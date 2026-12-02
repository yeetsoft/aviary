<#
.SYNOPSIS
    Judges each Flux layer against the source it actually reads.

.DESCRIPTION
    Dot-source this from a script that holds the cluster's Kustomizations and
    GitRepositories as parsed `kubectl get -o json` objects:

        . (Join-Path $PSScriptRoot '..\lib\AerieFluxSources.ps1')
        $report = Get-AerieLayerSourceReport -Kustomizations $k -GitRepositories $g `
            -Layers 'flux-system', 'infra-controllers', 'infra-config'
        $verdict = Format-AerieLayerSourceVerdict -Report $report

    A Kustomization says where it reads from in spec.sourceRef: a kind, a name,
    and a namespace that defaults to the Kustomization's own. Comparing every
    layer to one GitRepository called flux-system holds only while every layer
    reads from it. An installation that reads the platform layers from the
    platform's repository at a tag and its own layer from its own repository
    has two sources at two revisions, each correct, and a single-source check
    reports one of them as behind. So each layer is compared to its own.

    Plain functions over plain objects, with no cluster in sight, so the
    comparison is tested without one (scripts/tests/AerieFluxSources.test.ps1).
#>

function Format-Revision {
    <#
    .SYNOPSIS
        Shortens a Flux source revision to something a table column can hold.
    #>
    param([AllowNull()][string]$Revision)
    if ([string]::IsNullOrWhiteSpace($Revision)) { return '(none)' }
    # `main@sha1:6b59a9...` - the branch is the half that identifies it to a
    # human, and seven hex digits is what git itself considers enough.
    if ($Revision -match '^(?<branch>[^@]+)@sha\d+:(?<sha>[0-9a-f]{7})') {
        return "$($Matches['branch'])@$($Matches['sha'])"
    }
    if ($Revision.Length -gt 24) { return $Revision.Substring(0, 23) + '…' }
    return $Revision
}

function Get-AerieFluxValue {
    <#
    .SYNOPSIS
        A dotted path into a parsed object ('spec.sourceRef.name'), $null when
        any step is absent - safe under Set-StrictMode.
    #>
    param(
        [AllowNull()]$Object,
        [Parameter(Mandatory)][string]$Path
    )
    $current = $Object
    foreach ($segment in $Path -split '\.') {
        if ($null -eq $current) { return $null }
        $property = $current.PSObject.Properties[$segment]
        if ($null -eq $property) { return $null }
        $current = $property.Value
    }
    return $current
}

function Get-AerieLayerSourceReport {
    <#
    .SYNOPSIS
        For each named layer, the source it reads from and whether it is at that
        source's revision.

    .PARAMETER Kustomizations
        The Kustomization objects (the items of a list).

    .PARAMETER GitRepositories
        The GitRepository objects, from every namespace.

    .PARAMETER Layers
        The Kustomization names to report on, in the order to report them. A
        layer with no Kustomization is left out: its absence is reported
        wherever the Kustomization itself is checked, and saying it twice buries
        the first finding.

    .OUTPUTS
        One object per layer found, with Layer, Source ('namespace/name'),
        SourceKind, SourceNamespace, SourceName, SourceRevision,
        AppliedRevision, Behind, and Problem - $null, or a sentence naming the
        layer and its source when the source cannot be compared: a kind other
        than GitRepository, one that is not in the cluster, or one that has
        fetched nothing. Behind is only meaningful when Problem is $null.
    #>
    param(
        [AllowNull()]$Kustomizations,
        [AllowNull()]$GitRepositories,
        [Parameter(Mandatory)][string[]]$Layers
    )

    $repositories = @{}
    foreach ($repository in @($GitRepositories | Where-Object { $_ })) {
        $namespace = [string](Get-AerieFluxValue $repository 'metadata.namespace')
        $name = [string](Get-AerieFluxValue $repository 'metadata.name')
        $repositories["$namespace/$name"] = $repository
    }

    $report = New-Object Collections.Generic.List[object]
    foreach ($layer in $Layers) {
        $kustomization = @($Kustomizations | Where-Object { $_ -and (Get-AerieFluxValue $_ 'metadata.name') -eq $layer }) | Select-Object -First 1
        if ($null -eq $kustomization) { continue }

        $kind = [string](Get-AerieFluxValue $kustomization 'spec.sourceRef.kind')
        $sourceName = [string](Get-AerieFluxValue $kustomization 'spec.sourceRef.name')
        $sourceNamespace = [string](Get-AerieFluxValue $kustomization 'spec.sourceRef.namespace')
        if (-not $sourceNamespace) { $sourceNamespace = [string](Get-AerieFluxValue $kustomization 'metadata.namespace') }
        $label = if ($sourceNamespace) { "$sourceNamespace/$sourceName" } else { $sourceName }
        $applied = [string](Get-AerieFluxValue $kustomization 'status.lastAppliedRevision')

        $problem = $null
        $sourceRevision = $null
        if ($kind -ne 'GitRepository') {
            $shown = if ($kind) { $kind } else { 'no kind' }
            $problem = "$layer's source $label is a $shown, and only a GitRepository is compared here"
        }
        elseif (-not $repositories.ContainsKey("$sourceNamespace/$sourceName")) {
            $problem = "$layer's source GitRepository $label is not in the cluster"
        }
        else {
            $sourceRevision = [string](Get-AerieFluxValue $repositories["$sourceNamespace/$sourceName"] 'status.artifact.revision')
            if ([string]::IsNullOrWhiteSpace($sourceRevision)) {
                $problem = "$layer's source GitRepository $label has no artifact, so Flux has never fetched it and $layer is reconciling against nothing"
            }
        }

        $report.Add([pscustomobject]@{
                Layer           = $layer
                Source          = $label
                SourceKind      = $kind
                SourceNamespace = $sourceNamespace
                SourceName      = $sourceName
                SourceRevision  = $sourceRevision
                AppliedRevision = $applied
                Behind          = ($null -eq $problem -and $applied -ne $sourceRevision)
                Problem         = $problem
            })
    }
    return $report.ToArray()
}

function Format-AerieLayerSourceVerdict {
    <#
    .SYNOPSIS
        Turns a report into a pass or a fail and the sentence that goes with it.

    .OUTPUTS
        .Passed, .Behind (true when any layer lags its source - a roll-out that
        may still be in flight, as opposed to a source that cannot be read), and
        .Detail. A pass lists each source and revision with the layers reading
        from it; a fail names each layer and the source it is wrong against.
    #>
    param([AllowNull()]$Report)

    $items = @($Report | Where-Object { $_ })
    $failed = New-Object Collections.Generic.List[string]
    foreach ($item in $items) {
        if ($item.Problem) { $failed.Add($item.Problem) }
        elseif ($item.Behind) {
            $failed.Add("$($item.Layer) at $(Format-Revision $item.AppliedRevision), but its source $($item.Source) is at $(Format-Revision $item.SourceRevision)")
        }
    }

    if ($failed.Count -gt 0) {
        return [pscustomobject]@{
            Passed = $false
            Behind = [bool]@($items | Where-Object { $_.Behind }).Count
            Detail = ($failed -join '; ')
        }
    }

    $parts = New-Object Collections.Generic.List[string]
    foreach ($group in ($items | Group-Object { $_.Source })) {
        $first = $group.Group[0]
        $layers = ($group.Group | ForEach-Object { $_.Layer }) -join ', '
        $parts.Add("$($group.Name) at $(Format-Revision $first.SourceRevision) ($layers)")
    }
    return [pscustomobject]@{ Passed = $true; Behind = $false; Detail = ($parts -join '; ') }
}
