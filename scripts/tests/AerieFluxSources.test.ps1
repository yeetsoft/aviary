# The per-layer source comparison Test-ClusterPlatform's check 3b.3 makes.
# Plain objects in, no cluster: the script around it cannot run in CI.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieFluxSources.ps1')

$layers = 'flux-system', 'infra-controllers', 'infra-config'

function New-Revision {
    param([string]$Ref, [string]$Sha)
    return "$Ref@sha1:$($Sha)0123456789abcdef0123456789abcdef"
}

function New-Source {
    param([string]$Namespace, [string]$Name, [string]$Revision)
    # Nested objects, not hashtables: this is what ConvertFrom-Json hands the script.
    $status = if ($Revision) { [pscustomobject]@{ artifact = [pscustomobject]@{ revision = $Revision } } } else { [pscustomobject]@{} }
    return [pscustomobject]@{
        metadata = [pscustomobject]@{ namespace = $Namespace; name = $Name }
        status   = $status
    }
}

function New-Layer {
    # A Kustomization. -SourceNamespace left out is the Flux default: the
    # Kustomization's own namespace.
    param([string]$Name, [string]$SourceName, [string]$Applied, [string]$SourceNamespace, [string]$Kind = 'GitRepository')
    $ref = @{ kind = $Kind; name = $SourceName }
    if ($SourceNamespace) { $ref.namespace = $SourceNamespace }
    return [pscustomobject]@{
        metadata = [pscustomobject]@{ namespace = 'flux-system'; name = $Name }
        spec     = [pscustomobject]@{ sourceRef = [pscustomobject]$ref }
        status   = [pscustomobject]@{ lastAppliedRevision = $Applied }
    }
}

$platformRevision = New-Revision 'v1.2.0' 'e4f5a6b'
$ownRevision = New-Revision 'main' 'a1b2c3d'

# --- two sources at different revisions, every layer matching: passes ---------------
$sources = @(
    (New-Source 'flux-system' 'platform' $platformRevision)
    (New-Source 'flux-system' 'flux-system' $ownRevision)
)
$kustomizations = @(
    (New-Layer 'flux-system' 'flux-system' $ownRevision)
    (New-Layer 'infra-controllers' 'platform' $platformRevision)
    (New-Layer 'infra-config' 'platform' $platformRevision -SourceNamespace 'flux-system')
)
$report = Get-AerieLayerSourceReport -Kustomizations $kustomizations -GitRepositories $sources -Layers $layers
Assert-Equal 3 @($report).Count 'every layer is in the report'
Assert-Equal 'flux-system/flux-system' $report[0].Source 'a sourceRef with no namespace takes the Kustomization''s'
Assert-Equal 'flux-system/platform' $report[2].Source 'a sourceRef with a namespace keeps it'
Assert-True (@($report | Where-Object { $_.Problem -or $_.Behind }).Count -eq 0) 'no layer is behind or has a problem'
$verdict = Format-AerieLayerSourceVerdict -Report $report
Assert-True $verdict.Passed 'two sources at different revisions with every layer matching passes'
Assert-Match $verdict.Detail 'flux-system/platform at v1\.2\.0@e4f5a6b \(infra-controllers, infra-config\)' 'the pass lists the platform source, its revision and its layers'
Assert-Match $verdict.Detail 'flux-system/flux-system at main@a1b2c3d \(flux-system\)' 'the pass lists the other source, its revision and its layer'
Complete-Test 'two sources at different revisions pass when every layer matches its own'

# --- a layer behind its own source fails, naming layer and source ----------------------
$lagging = @(
    (New-Layer 'flux-system' 'flux-system' $ownRevision)
    (New-Layer 'infra-controllers' 'platform' $platformRevision)
    (New-Layer 'infra-config' 'platform' $ownRevision)
)
$report = Get-AerieLayerSourceReport -Kustomizations $lagging -GitRepositories $sources -Layers $layers
$verdict = Format-AerieLayerSourceVerdict -Report $report
Assert-True (-not $verdict.Passed) 'a layer behind its own source fails'
Assert-True $verdict.Behind 'and the verdict says it is behind, not unreadable'
Assert-Equal 'infra-config at main@a1b2c3d, but its source flux-system/platform is at v1.2.0@e4f5a6b' $verdict.Detail 'the failure names the layer, its revision, its source and the source''s revision'
Complete-Test 'a layer behind its own source fails, naming layer and source'

# --- the single flux-system source, as before ------------------------------------------
$single = @((New-Source 'flux-system' 'flux-system' $ownRevision))
$all = @(
    (New-Layer 'flux-system' 'flux-system' $ownRevision)
    (New-Layer 'infra-controllers' 'flux-system' $ownRevision)
    (New-Layer 'infra-config' 'flux-system' $ownRevision)
)
$verdict = Format-AerieLayerSourceVerdict -Report (Get-AerieLayerSourceReport -Kustomizations $all -GitRepositories $single -Layers $layers)
Assert-True $verdict.Passed 'one flux-system source with every layer at it passes'
Assert-Equal 'flux-system/flux-system at main@a1b2c3d (flux-system, infra-controllers, infra-config)' $verdict.Detail 'one source is listed once, with all its layers'
$behind = @(
    (New-Layer 'flux-system' 'flux-system' $ownRevision)
    (New-Layer 'infra-controllers' 'flux-system' (New-Revision 'main' '9999999'))
    (New-Layer 'infra-config' 'flux-system' $ownRevision)
)
$verdict = Format-AerieLayerSourceVerdict -Report (Get-AerieLayerSourceReport -Kustomizations $behind -GitRepositories $single -Layers $layers)
Assert-True (-not $verdict.Passed) 'one flux-system source with a layer behind it fails'
Assert-Match $verdict.Detail '^infra-controllers at main@9999999, but its source flux-system/flux-system is at main@a1b2c3d$' 'the single-source failure names the layer and the source'
Complete-Test 'a single flux-system source behaves as it did'

# --- an absent source, an artifact-less one, and a kind that is not a GitRepository ----------
$orphaned = @(
    (New-Layer 'flux-system' 'flux-system' $ownRevision)
    (New-Layer 'infra-controllers' 'platform' $platformRevision)
)
$report = Get-AerieLayerSourceReport -Kustomizations $orphaned -GitRepositories $single -Layers $layers
Assert-Equal 2 @($report).Count 'a layer with no Kustomization is left out of the report'
$verdict = Format-AerieLayerSourceVerdict -Report $report
Assert-True (-not $verdict.Passed) 'a layer whose source is not in the cluster fails'
Assert-True (-not $verdict.Behind) 'and is not mistaken for a roll-out in flight'
Assert-Match $verdict.Detail 'infra-controllers''s source GitRepository flux-system/platform is not in the cluster' 'the failure names the layer and the absent source'

$unfetched = @((New-Source 'flux-system' 'flux-system' $ownRevision), (New-Source 'flux-system' 'platform' ''))
$verdict = Format-AerieLayerSourceVerdict -Report (Get-AerieLayerSourceReport -Kustomizations $kustomizations -GitRepositories $unfetched -Layers $layers)
Assert-True (-not $verdict.Passed) 'a source with no artifact fails'
Assert-Match $verdict.Detail 'infra-controllers''s source GitRepository flux-system/platform has no artifact' 'the failure names the layer and the source that fetched nothing'
Assert-Match $verdict.Detail 'infra-config''s source GitRepository flux-system/platform has no artifact' 'every layer reading it is named'

$oci = @((New-Layer 'infra-controllers' 'platform' $platformRevision -Kind 'OCIRepository'))
$report = Get-AerieLayerSourceReport -Kustomizations $oci -GitRepositories $sources -Layers $layers
Assert-Match $report[0].Problem 'infra-controllers''s source flux-system/platform is a OCIRepository' 'a non-GitRepository kind is a problem naming the layer and the source'
Complete-Test 'an absent, artifact-less or non-Git source fails, naming layer and source'

# --- the revision shortener moved here with the report ------------------------------------------
Assert-Equal 'main@a1b2c3d' (Format-Revision $ownRevision) 'Format-Revision shortens branch@sha1:<sha>'
Assert-Equal '(none)' (Format-Revision $null) 'Format-Revision names an empty revision'
Complete-Test 'Format-Revision'
