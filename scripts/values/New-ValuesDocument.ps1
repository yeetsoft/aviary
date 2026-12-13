<#
.SYNOPSIS
    Generates docs/values.md - every value an installation sets - from the
    three maps that name them, or checks the committed document still matches.

.DESCRIPTION
    A stranger deploying this template has to set a lot of repository
    variables and secrets, and the names live in three places:

      - scripts/k3s/cluster-config.json   the operator values that become the
                                          cluster's ConfigMap,
      - scripts/secrets/parameters.json   the secrets that are seeded into the
                                          parameter store, and the two keys of
                                          the bootstrap Secret,
      - scripts/values/other-values.json  everything a workflow or a script
                                          reads that neither map declares.

    docs/values.md is a rendering of those three, one row for each name, with
    what reads it and what it is for. It is not written by hand: ci.yml runs
    this script with -Check, so a change to any source fails a build until the
    document is rendered again. It is the same arrangement as
    scripts/secrets/New-ExternalSecrets.ps1, and the same byte rules: UTF-8, no
    BOM, LF, so the file is identical on Linux, macOS and Windows.

    No value is ever printed. The one shape a row may carry is the map's own
    'example', a placeholder that is deliberately nobody's installation. The
    maps are read with ConvertFrom-Json directly, never through the loaders in
    scripts/lib/AerieOperatorMaps.ps1: those merge an installation's own
    *.house.json sibling, and this document is public. What an installation
    adds of its own is not listed here.

    A name read by two sources (AWS_REGION is both a cluster key and the region
    of a parameter) is one row listing both readers. The two must agree on
    whether it is a variable or a secret, or the script throws.

    A completeness guard runs in both modes. Every uppercase vars.X or
    secrets.X in .github/workflows/*.yml (GITHUB_TOKEN excepted - it is the
    run's own) and every literal name a script under scripts/ looks up in the
    values document must be a row. A name that is read and not listed throws, naming
    it: that is how the readme tables this document replaces went stale.
    The guard is skipped when the root has no .github/workflows directory.

    Each row's Name cell opens with an HTML anchor whose id is the name, in its
    own case, so a guide page can link to one row as values.md#NAME.

.PARAMETER ClusterConfigPath
    cluster-config.json.

.PARAMETER ParametersPath
    parameters.json.

.PARAMETER OtherValuesPath
    other-values.json: the names the two maps do not declare.

.PARAMETER OutputPath
    The document to write, or to compare against with -Check.

.PARAMETER RepositoryRoot
    What a 'readBy' path in other-values.json is relative to, and where the
    completeness guard looks for workflows and scripts. Defaults to this
    checkout's root; a test passes a fixture tree.

.PARAMETER Check
    Render into memory and compare against the committed document, changing
    nothing. Exits non-zero when it differs or is missing. What ci.yml runs.

.EXAMPLE
    # After a change to any of the three maps
    make values-document

.EXAMPLE
    # What CI runs - no writes, non-zero exit on drift
    make values-document-check
#>
[CmdletBinding()]
param(
    # Forward slashes deliberately, as in New-ExternalSecrets.ps1: this runs on
    # the Linux CI runner as well, and a backslash is a file-name character there.
    [string]$ClusterConfigPath = (Join-Path $PSScriptRoot '../k3s/cluster-config.json'),

    [string]$ParametersPath = (Join-Path $PSScriptRoot '../secrets/parameters.json'),

    [string]$OtherValuesPath = (Join-Path $PSScriptRoot 'other-values.json'),

    [string]$OutputPath = (Join-Path $PSScriptRoot '../../docs/values.md'),

    [string]$RepositoryRoot = (Join-Path $PSScriptRoot '../..'),

    [switch]$Check
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Only Get-AerieMapField and Read-AerieMapJson are used from here, and neither
# merges a house file.
. (Join-Path $PSScriptRoot '../lib/AerieOperatorMaps.ps1')

$utf8 = New-Object Text.UTF8Encoding($false)

function ConvertTo-Lf {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return $Text.Replace("`r`n", "`n")
}

function Read-Map {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Noun)
    if (-not (Test-Path $Path -PathType Leaf)) { throw "$Noun not found at '$Path'." }
    return Read-AerieMapJson -Path $Path -Noun $Noun
}

function ConvertTo-Cell {
    <#
    .SYNOPSIS
        Text made safe for one table cell: a pipe would end the cell and a
        newline would end the row.
    #>
    param([AllowEmptyString()][string]$Text)
    return ($Text.Replace('|', '\|') -replace '\r?\n', ' ').Trim()
}

function Get-Text {
    param($Object, [string]$Name)
    $value = Get-AerieMapField $Object $Name
    if ($null -eq $value) { return '' }
    return [string]$value
}

function Get-Targets {
    param($Parameter)
    $target = Get-AerieMapField $Parameter 'kubernetes'
    return @(if ($null -eq $target) { } else { $target })
}

# ---------------------------------------------------------------- #
# Collect: one record per name, merged across the sources.
# ---------------------------------------------------------------- #

$clusterConfig = Read-Map -Path $ClusterConfigPath -Noun 'Cluster config map'
$parameters = Read-Map -Path $ParametersPath -Noun 'Parameter map'
$other = Read-Map -Path $OtherValuesPath -Noun 'Other-values map'

$configMapRef = "$(Get-Text $clusterConfig 'namespace')/$(Get-Text $clusterConfig 'configMapName')"
$prefix = (Get-Text $parameters 'prefix').TrimEnd('/')
$sources = Get-AerieMapField $other 'sources'
$clusterWorkflow = Get-Text $sources 'clusterConfig'
$parametersWorkflow = Get-Text $sources 'parameters'
foreach ($pair in @(@('clusterConfig', $clusterWorkflow), @('parameters', $parametersWorkflow))) {
    if (-not $pair[1]) { throw "'$OtherValuesPath' has no sources.$($pair[0]): the workflow that applies that map." }
}

$records = @{}
$declaredByMaps = @{}

function Add-Record {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][bool]$Required,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Readers,
        [string]$Description,
        [string]$Example,
        [Parameter(Mandatory)][string]$From
    )
    if (-not $records.ContainsKey($Name)) {
        $records[$Name] = [pscustomobject]@{
            Name         = $Name
            Kind         = $Kind
            Required     = $Required
            Readers      = New-Object Collections.Generic.List[string]
            Descriptions = New-Object Collections.Generic.List[string]
            Example      = ''
        }
    }
    $record = $records[$Name]
    if ($record.Kind -cne $Kind) {
        throw "$Name is a $($record.Kind) where one source declares it and a $Kind in $From. A name is on one tab, so the sources must agree."
    }
    if ($Required) { $record.Required = $true }
    foreach ($reader in $Readers) {
        if (-not $record.Readers.Contains($reader)) { $record.Readers.Add($reader) }
    }
    if ($Description -and -not $record.Descriptions.Contains($Description)) { $record.Descriptions.Add($Description) }
    if ($Example -and -not $record.Example) { $record.Example = $Example }
}

# The ConfigMap's keys: always variables, applied by the cluster-config workflow.
foreach ($entry in @(Get-AerieMapField $clusterConfig 'keys')) {
    $key = Get-Text $entry 'key'
    $name = @((Get-Text $entry 'githubSource'), (Get-Text $entry 'env'), $key | Where-Object { $_ })[0]
    $kind = if (Get-Text $entry 'githubKind') { Get-Text $entry 'githubKind' } else { 'variable' }
    $declaredByMaps[$name] = $true
    Add-Record -Name $name -Kind $kind -Required ([bool](Get-AerieMapField $entry 'required')) `
        -Readers @("ConfigMap ``$configMapRef`` key ``$key``, applied by ``$clusterWorkflow``") `
        -Description (Get-Text $entry 'description') -Example (Get-Text $entry 'example') `
        -From $ClusterConfigPath
}

# The parameters: seeded into the store, then read back into one or more Secrets.
foreach ($entry in @(Get-AerieMapField $parameters 'parameters')) {
    $key = Get-Text $entry 'key'
    $name = @((Get-Text $entry 'githubSource'), (Get-Text $entry 'env') | Where-Object { $_ })[0]
    $readers = New-Object Collections.Generic.List[string]
    $readers.Add("Parameter ``$prefix/$key``, seeded by ``$parametersWorkflow``")
    foreach ($target in @(Get-Targets $entry)) {
        $readers.Add("Secret ``$(Get-Text $target 'namespace')/$(Get-Text $target 'secretName')`` key ``$(Get-Text $target 'secretKey')``")
    }
    $declaredByMaps[$name] = $true
    Add-Record -Name $name -Kind (Get-Text $entry 'githubKind') -Required ([bool](Get-AerieMapField $entry 'required')) `
        -Readers $readers.ToArray() -Description (Get-Text $entry 'description') -Example '' `
        -From $ParametersPath
}

# The two keys of the bootstrap Secret: the cluster cannot start without them.
$bootstrap = Get-AerieMapField $parameters 'bootstrap'
if ($null -ne $bootstrap) {
    $bootstrapRef = "$(Get-Text $bootstrap 'namespace')/$(Get-Text $bootstrap 'secretName')"
    foreach ($property in (Get-AerieMapField $bootstrap 'keys').PSObject.Properties) {
        $entry = $property.Value
        $name = @((Get-Text $entry 'githubSource'), (Get-Text $entry 'env') | Where-Object { $_ })[0]
        $declaredByMaps[$name] = $true
        Add-Record -Name $name -Kind (Get-Text $entry 'githubKind') -Required $true `
            -Readers @("Bootstrap Secret ``$bootstrapRef`` key ``$($property.Name)``, planted by ``$parametersWorkflow``") `
            -Description (Get-Text $entry 'description') -Example '' -From $ParametersPath
    }
}

# What the two maps do not declare.
$seenOther = @{}
foreach ($entry in @(Get-AerieMapField $other 'values')) {
    $name = Get-Text $entry 'name'
    if (-not $name) { throw "'$OtherValuesPath' has an entry with no name." }
    if ($declaredByMaps.ContainsKey($name)) {
        throw "'$OtherValuesPath' names $name, which cluster-config.json or parameters.json already declares. A name is declared once."
    }
    if ($seenOther.ContainsKey($name)) { throw "'$OtherValuesPath' names $name more than once." }
    $seenOther[$name] = $true

    $readers = New-Object Collections.Generic.List[string]
    foreach ($reader in @(Get-AerieMapField $entry 'readBy')) {
        $path = Get-Text $reader 'path'
        if (-not (Test-Path (Join-Path $RepositoryRoot $path))) {
            throw "'$OtherValuesPath' says $name is read by '$path', which is not in the tree."
        }
        $readers.Add("$(Get-Text $reader 'kind') ``$path``")
    }
    Add-Record -Name $name -Kind (Get-Text $entry 'kind') -Required ([bool](Get-AerieMapField $entry 'required')) `
        -Readers $readers.ToArray() -Description (Get-Text $entry 'description') `
        -Example (Get-Text $entry 'example') -From $OtherValuesPath
}

# ---------------------------------------------------------------- #
# The completeness guard.
# ---------------------------------------------------------------- #

$workflowsDirectory = Join-Path $RepositoryRoot '.github/workflows'
if (Test-Path $workflowsDirectory -PathType Container) {
    foreach ($workflow in @($clusterWorkflow, $parametersWorkflow)) {
        if (-not (Test-Path (Join-Path $workflowsDirectory $workflow) -PathType Leaf)) {
            throw "'$OtherValuesPath' names the workflow $workflow, which is not under .github/workflows."
        }
    }

    $read = @{}
    foreach ($file in (Get-ChildItem -Path $workflowsDirectory -Filter '*.yml' -File)) {
        $text = [IO.File]::ReadAllText($file.FullName, $utf8)
        foreach ($match in [regex]::Matches($text, '\b(?:vars|secrets)\.([A-Z][A-Z0-9_]*)\b')) {
            $name = $match.Groups[1].Value
            if ($name -ne 'GITHUB_TOKEN' -and -not $read.ContainsKey($name)) { $read[$name] = ".github/workflows/$($file.Name)" }
        }
    }
    $scriptsDirectory = Join-Path $RepositoryRoot 'scripts'
    if (Test-Path $scriptsDirectory -PathType Container) {
        # Tests and fixtures name values on purpose, and are not readers.
        $rootFull = [IO.Path]::GetFullPath($RepositoryRoot).TrimEnd('/', '\')
        $skipped = @('tests', 'fixtures') | ForEach-Object { [IO.Path]::GetFullPath((Join-Path $scriptsDirectory $_)) + [IO.Path]::DirectorySeparatorChar }
        foreach ($file in (Get-ChildItem -Path $scriptsDirectory -Filter '*.ps1' -File -Recurse)) {
            if (@($skipped | Where-Object { $file.FullName.StartsWith($_, [StringComparison]::Ordinal) }).Count -gt 0) { continue }
            foreach ($line in [IO.File]::ReadAllLines($file.FullName, $utf8)) {
                if ($line -notmatch 'Get-AerieSourcedValue') { continue }
                foreach ($match in [regex]::Matches($line, "-Name\s+'([A-Za-z0-9_]+)'")) {
                    $name = $match.Groups[1].Value
                    if (-not $read.ContainsKey($name)) {
                        $read[$name] = $file.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
                    }
                }
            }
        }
    }

    $unlisted = [string[]]@($read.Keys | Where-Object { -not $records.ContainsKey($_) })
    [Array]::Sort($unlisted, [StringComparer]::Ordinal)
    if ($unlisted.Count -gt 0) {
        $detail = ($unlisted | ForEach-Object { "  - $_ (read in $($read[$_]))" }) -join "`n"
        throw "A workflow or script reads $($unlisted.Count) value(s) that no map declares, so docs/values.md would not list them:`n$detail`n`nAdd each to $OtherValuesPath, with the path that reads it."
    }
}

# ---------------------------------------------------------------- #
# Render.
# ---------------------------------------------------------------- #

function New-Section {
    param([string]$Heading, [string]$Intro, [string]$Kind)
    $names = [string[]]@($records.Values | Where-Object { $_.Kind -ceq $Kind } | ForEach-Object { $_.Name })
    # Ordinal, not Sort-Object: that follows the host's culture, and the same
    # names would come out in a different order on another operating system.
    [Array]::Sort($names, [StringComparer]::Ordinal)

    $lines = New-Object Collections.Generic.List[string]
    $lines.Add("## $Heading ($($names.Count))")
    $lines.Add('')
    $lines.Add($Intro)
    $lines.Add('')
    $lines.Add('| Name | Required | Read by | What it is for |')
    $lines.Add('|---|---|---|---|')
    foreach ($name in $names) {
        $record = $records[$name]
        $readBy = ($record.Readers | ForEach-Object { ConvertTo-Cell $_ }) -join '<br>'
        $purpose = ($record.Descriptions | ForEach-Object { ConvertTo-Cell $_ }) -join '<br><br>'
        if ($record.Example) { $purpose += "<br><br>Shape: ``$(ConvertTo-Cell $record.Example)``" }
        $lines.Add("| <a id=""$name""></a>``$name`` | $(if ($record.Required) { 'yes' } else { 'no' }) | $readBy | $purpose |")
    }
    $lines.Add('')
    return ,$lines
}

$count = @{ variable = 0; secret = 0; 'site-configmap' = 0 }
foreach ($record in $records.Values) {
    if (-not $count.ContainsKey($record.Kind)) {
        throw "$($record.Name) has kind '$($record.Kind)'. A value is a 'variable', a 'secret' or a 'site-configmap'."
    }
    $count[$record.Kind]++
}

$document = New-Object Collections.Generic.List[string]
$document.AddRange([string[]]@(
        '<!-- Generated by scripts/values/New-ValuesDocument.ps1. Do not edit by hand. -->'
        ''
        '# Installation values'
        ''
        'This file is generated by `scripts/values/New-ValuesDocument.ps1` and must not be edited by hand. To change a row, edit the map it comes from - `scripts/k3s/cluster-config.json`, `scripts/secrets/parameters.json` or `scripts/values/other-values.json` - then run `make values-document` and commit the result. CI fails until the two agree.'
        ''
        "Every value an installation sets, with what reads it and what it is for. $($count['variable']) repository variables and $($count['secret']) repository secrets go under Settings > Secrets and variables > Actions, on the tab each section names; $($count['site-configmap']) more comes from the site repository. No row holds a value. A shape, where one is shown, is a placeholder and not anyone's own."
        ''
        'A value stored on the wrong tab reads back as empty rather than as an error. **Required** means a run that reads the value fails when it is missing; where the answer depends on how a run is dispatched, the description says so.'
        ''
    ))
$document.AddRange([string[]](New-Section -Heading 'Variables' -Kind 'variable' `
            -Intro 'Repository variables, on the Variables tab. They are not masked in run logs, so none of them is a credential.'))
$document.AddRange([string[]](New-Section -Heading 'Secrets' -Kind 'secret' `
            -Intro 'Repository secrets, on the Secrets tab. They are masked in run logs.'))
$document.AddRange([string[]](New-Section -Heading 'Site ConfigMap' -Kind 'site-configmap' `
            -Intro 'Values the site repository supplies, in a ConfigMap it carries. They are not repository variables or secrets.'))

$rendered = (($document -join "`n").TrimEnd("`n")) + "`n"

# ---------------------------------------------------------------- #
# Check or write.
# ---------------------------------------------------------------- #

$rows = $records.Count
if ($Check) {
    if (-not (Test-Path $OutputPath -PathType Leaf)) {
        throw "The values document is missing at '$OutputPath'. Render it and commit it: make values-document"
    }
    $committed = ConvertTo-Lf ([IO.File]::ReadAllText($OutputPath, $utf8))
    if ($committed -cne $rendered) {
        throw "The committed values document at '$OutputPath' does not match the maps it is generated from. Render it again and commit it: make values-document"
    }
    Write-Host "In sync: $rows value(s) match the maps." -ForegroundColor Green
}
else {
    $directory = Split-Path -Path $OutputPath -Parent
    if ($directory -and -not (Test-Path $directory -PathType Container)) {
        New-Item -Path $directory -ItemType Directory -Force | Out-Null
    }
    [IO.File]::WriteAllText($OutputPath, $rendered, $utf8)
    Write-Host "Wrote $OutputPath ($rows value(s))." -ForegroundColor Green
}
