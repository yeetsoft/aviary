# New-ValuesDocument.ps1: one row for each name, the merge of a name two sources
# share, what it refuses, that no house file reaches it, the byte rules, the
# -Check modes and the completeness guard - all against invented names. The
# last section reads the real document, because that is what a stranger opens.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')

$generator = Join-Path $PSScriptRoot '../values/New-ValuesDocument.ps1'
$fixtures = Join-Path $PSScriptRoot '../fixtures/script-tests'
$platform = Join-Path $fixtures 'platform'
$realRoot = Join-Path $PSScriptRoot '../..'

function Invoke-Render {
    # In-process, output discarded: a failure arrives as a thrown message, which
    # is what the refusals below assert on.
    param([hashtable]$Arguments)
    & $generator @Arguments 6>$null | Out-Null
}

function Get-Arguments {
    param([string]$Directory, [string]$Output, [string]$Root = $fixtures)
    return @{
        ClusterConfigPath = Join-Path $Directory 'cluster-config.json'
        ParametersPath    = Join-Path $Directory 'parameters.json'
        OtherValuesPath   = Join-Path $Directory 'other-values.json'
        OutputPath        = $Output
        RepositoryRoot    = $Root
    }
}

function Get-RowNames {
    param([string]$Path)
    $names = New-Object Collections.Generic.List[string]
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\| (?:<a id="[^"]*"></a>)?`([^`]+)` \|') { $names.Add($Matches[1]) }
    }
    return $names.ToArray()
}

function Get-Row {
    param([string]$Path, [string]$Name)
    # The comma keeps a single match an array: a lone string would unroll, and
    # its [0] would be its first character.
    return , @([IO.File]::ReadAllLines($Path) | Where-Object { $_.StartsWith("| <a id=""$Name""></a>``$Name`` |") })
}

function Write-Json {
    param([string]$Path, $Object)
    [IO.File]::WriteAllText($Path, ($Object | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
}

function New-MapDirectory {
    # Copies the fixture's three maps into a directory of their own, for a test
    # that has to change one.
    param([string]$Scratch, [string]$Name)
    $directory = Join-Path $Scratch $Name
    New-Item -ItemType Directory -Path $directory | Out-Null
    foreach ($file in 'cluster-config.json', 'parameters.json', 'other-values.json') {
        Copy-Item -Path (Join-Path $platform $file) -Destination $directory
    }
    return $directory
}

function Read-Json {
    param([string]$Path)
    return Get-Content -Path $Path -Raw | ConvertFrom-Json
}

$scratch = New-TestDirectory
try {
    # --- one row for each name ------------------------------------------------
    $out = Join-Path $scratch 'values.md'
    Invoke-Render (Get-Arguments -Directory $platform -Output $out)
    $names = @(Get-RowNames $out)
    $expected = 'ALPHA_KEY', 'BETA_KEY', 'BOOT_KEY_ID', 'BOOT_KEY_SECRET', 'DEFERRED_KEY', 'OTHER_SECRET', 'OTHER_TAG', 'OTHER_VAR', 'SHARED_KEY', 'WIDGET_DOMAIN'
    Assert-Equal 10 $names.Count 'the fixture names ten values, so there are ten rows'
    Assert-Equal 10 @($names | Sort-Object -Unique).Count 'no name has two rows'
    Assert-Equal ($expected -join ',') (($names | Sort-Object { $_ }) -join ',') 'every name the three maps carry has a row, and nothing else does'
    Assert-True ((Get-Row $out 'BOOT_KEY_ID')[0] -match '^\| <a id="BOOT_KEY_ID"></a>`BOOT_KEY_ID` \| yes \|') 'a bootstrap key is required'
    Assert-True ((Get-Row $out 'OTHER_VAR')[0] -match '\| no \|') 'an optional value says so'
    Assert-Match (Get-Row $out 'OTHER_VAR')[0] 'Shape: `invented-value`' 'a variable shows the map''s own example'
    Assert-True ((Get-Row $out 'OTHER_SECRET')[0] -notmatch 'Shape:') 'a secret shows no shape'
    Assert-Match (Get-Row $out 'OTHER_SECRET')[0] 'with a \\\| pipe' 'a pipe in a description is escaped, so it cannot end the cell'
    $text = [IO.File]::ReadAllText($out)
    Assert-Match $text '## Variables \(3\)' 'the variables section counts its rows'
    Assert-Match $text '## Secrets \(6\)' 'the secrets section counts its rows'
    Assert-Match $text '## Site ConfigMap \(1\)' 'the site ConfigMap section counts its rows'
    Assert-Match $text 'fixture-bootstrap' 'the bootstrap Secret''s name comes from the map'
    Assert-Match $text 'platform-ns/alpha. key .key' 'a Secret is named by its namespace, name and key, from the map'
    Assert-Match $text 'flux-system/fixture-cluster-config' 'the ConfigMap is named from the map'
    Assert-Match $text '/fixture/core/alpha-key' 'the parameter path is the map''s prefix and key'
    Assert-Match $text 'fixture-seed.yml' 'the seeding workflow is the one the third map names'
    Assert-Match $text 'fixture-config.yml' 'the cluster-config workflow is the one the third map names'
    Assert-True ($text -notmatch 'consumedBy|the alpha workload|a later phase adds its manifest') 'consumedBy and the deferred note are not printed'
    Complete-Test 'one row for each name'

    # --- a name two sources share is one row with both readers ----------------
    $shared = New-MapDirectory $scratch 'shared'
    $cluster = Read-Json (Join-Path $shared 'cluster-config.json')
    $cluster.keys = @($cluster.keys) + [pscustomobject]@{
        key = 'SHARED_REGION'; env = 'SHARED_REGION'; githubSource = 'SHARED_REGION'; githubKind = 'variable'
        required = $false; pattern = '^.+$'; description = 'The region, as the ConfigMap holds it.'
    }
    Write-Json (Join-Path $shared 'cluster-config.json') $cluster
    $parameters = Read-Json (Join-Path $shared 'parameters.json')
    $parameters.parameters = @($parameters.parameters) + [pscustomobject]@{
        key = 'core/region'; env = 'REGION_FOR_CLI'; githubSource = 'SHARED_REGION'; githubKind = 'variable'
        required = $true; description = 'The region, as a Secret key.'
        kubernetes = [pscustomobject]@{ namespace = 'platform-ns'; secretName = 'region'; secretKey = 'region' }
    }
    Write-Json (Join-Path $shared 'parameters.json') $parameters
    $out = Join-Path $scratch 'shared.md'
    Invoke-Render (Get-Arguments -Directory $shared -Output $out)
    $rows = Get-Row $out 'SHARED_REGION'
    Assert-Equal 1 $rows.Count 'a name two sources declare has one row'
    Assert-Equal 11 @(Get-RowNames $out).Count 'and the row count is one more than the fixture''s'
    Assert-Match $rows[0] 'ConfigMap .flux-system/fixture-cluster-config. key .SHARED_REGION.' 'the row lists the ConfigMap reader'
    Assert-Match $rows[0] 'Parameter .*/fixture/core/region.' 'the row lists the parameter reader'
    Assert-True ($rows[0].IndexOf('ConfigMap') -lt $rows[0].IndexOf('Parameter')) 'readers come in source order'
    Assert-Match $rows[0] '\| yes \|' 'required is true when any reader requires it'
    Assert-Match $rows[0] 'as the ConfigMap holds it\..*as a Secret key\.' 'both descriptions are kept, in source order'
    Complete-Test 'a shared name has one row with both readers'

    # --- the refusals ----------------------------------------------------------
    $conflict = New-MapDirectory $scratch 'conflict'
    Copy-Item (Join-Path $shared 'cluster-config.json') $conflict -Force
    $parameters = Read-Json (Join-Path $shared 'parameters.json')
    @($parameters.parameters)[-1].githubKind = 'secret'
    Write-Json (Join-Path $conflict 'parameters.json') $parameters
    Assert-Throws { Invoke-Render (Get-Arguments -Directory $conflict -Output (Join-Path $scratch 'x.md')) } 'SHARED_REGION is a variable .* a secret' 'a name that is a variable in one source and a secret in another throws'

    $duplicate = New-MapDirectory $scratch 'duplicate'
    $other = Read-Json (Join-Path $duplicate 'other-values.json')
    $other.values = @($other.values) + [pscustomobject]@{ name = 'ALPHA_KEY'; kind = 'secret'; required = $true; readBy = @(); description = 'Declared twice.' }
    Write-Json (Join-Path $duplicate 'other-values.json') $other
    Assert-Throws { Invoke-Render (Get-Arguments -Directory $duplicate -Output (Join-Path $scratch 'x.md')) } 'names ALPHA_KEY, which .* already declares' 'a name the maps declare cannot be repeated in the third map'

    $twice = New-MapDirectory $scratch 'twice'
    $other = Read-Json (Join-Path $twice 'other-values.json')
    $other.values = @($other.values) + @($other.values)[0]
    Write-Json (Join-Path $twice 'other-values.json') $other
    Assert-Throws { Invoke-Render (Get-Arguments -Directory $twice -Output (Join-Path $scratch 'x.md')) } 'names OTHER_VAR more than once' 'the third map cannot name a value twice'

    $missing = New-MapDirectory $scratch 'missing'
    $other = Read-Json (Join-Path $missing 'other-values.json')
    @($other.values)[0].readBy = @([pscustomobject]@{ kind = 'workflow'; path = 'platform/no-such-file.yml' })
    Write-Json (Join-Path $missing 'other-values.json') $other
    Assert-Throws { Invoke-Render (Get-Arguments -Directory $missing -Output (Join-Path $scratch 'x.md')) } 'OTHER_VAR is read by .platform/no-such-file.yml., which is not in the tree' 'a readBy path that is not in the tree throws'
    Complete-Test 'a kind conflict, a duplicate and a missing path each throw'

    # --- a house file beside the maps is never read -----------------------------
    $housed = New-MapDirectory $scratch 'housed'
    Write-Json (Join-Path $housed 'cluster-config.house.json') ([pscustomobject]@{ keys = @([pscustomobject]@{ key = 'HOUSE_ONLY_KEY'; env = 'HOUSE_ONLY_KEY'; githubSource = 'HOUSE_ONLY_KEY'; githubKind = 'variable'; required = $true; description = 'Only one installation has this.' }) })
    Write-Json (Join-Path $housed 'parameters.house.json') ([pscustomobject]@{ parameters = @([pscustomobject]@{ key = 'house/only'; env = 'HOUSE_ONLY_SECRET'; githubSource = 'HOUSE_ONLY_SECRET'; githubKind = 'secret'; required = $true; description = 'Only one installation has this.' }) })
    Write-Json (Join-Path $housed 'other-values.house.json') ([pscustomobject]@{ values = @([pscustomobject]@{ name = 'HOUSE_ONLY_OTHER'; kind = 'variable'; required = $true; readBy = @(); description = 'Only one installation has this.' }) })
    $out = Join-Path $scratch 'housed.md'
    Invoke-Render (Get-Arguments -Directory $housed -Output $out)
    Assert-Equal 10 @(Get-RowNames $out).Count 'a house sibling adds no row'
    Assert-True (([IO.File]::ReadAllText($out)) -notmatch 'HOUSE_ONLY|Only one installation') 'no word of a house file reaches the document'
    Complete-Test 'a house file beside the maps is ignored'

    # --- ordinal order -----------------------------------------------------------
    $ordered = New-MapDirectory $scratch 'ordered'
    $cluster = Read-Json (Join-Path $ordered 'cluster-config.json')
    $extra = foreach ($name in 'zeta', 'ALPHA_B', 'ALPHAB', 'ALPHA') {
        [pscustomobject]@{ key = $name; env = $name; githubSource = $name; githubKind = 'variable'; required = $false; pattern = '^.+$'; description = "The $name value." }
    }
    $cluster.keys = @($cluster.keys) + @($extra)
    Write-Json (Join-Path $ordered 'cluster-config.json') $cluster
    $out = Join-Path $scratch 'ordered.md'
    Invoke-Render (Get-Arguments -Directory $ordered -Output $out)
    $variables = @(@(Get-RowNames $out) | Where-Object { $_ -in 'ALPHA', 'ALPHAB', 'ALPHA_B', 'OTHER_VAR', 'WIDGET_DOMAIN', 'zeta' })
    Assert-Equal 'ALPHA,ALPHAB,ALPHA_B,OTHER_VAR,WIDGET_DOMAIN,zeta' ($variables -join ',') 'rows sort by code point: capitals, then underscore, then lower case, whatever the host culture'
    Complete-Test 'rows come in ordinal order'

    # --- the bytes ----------------------------------------------------------------
    $bytes = [IO.File]::ReadAllBytes($out)
    Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'the document has no byte-order mark'
    Assert-True ($bytes -notcontains 13) 'the document has no carriage return'
    Assert-Equal 10 $bytes[$bytes.Length - 1] 'the document ends in one line feed'
    Assert-True ($bytes.Length -lt 2 -or $bytes[$bytes.Length - 2] -ne 10) 'and not in a blank line'
    $first = [IO.File]::ReadAllLines($out)[0]
    Assert-Match $first '^<!-- Generated by .*Do not edit by hand' 'the first line says the file is generated'
    Assert-Match ([IO.File]::ReadAllText($out)) 'must not be edited by hand' 'a visible sentence says it too'
    Assert-Match ([IO.File]::ReadAllText($out)) 'make values-document' 'and says how to render it again'
    Complete-Test 'UTF-8, no byte-order mark, LF'

    # --- -Check -------------------------------------------------------------------
    $target = Join-Path $scratch 'checked.md'
    $arguments = Get-Arguments -Directory $platform -Output $target
    Assert-Throws { Invoke-Render ($arguments + @{ Check = $true }) } 'is missing' '-Check fails when the document is missing'
    Invoke-Render $arguments
    Invoke-Render ($arguments + @{ Check = $true })
    Complete-Test '-Check passes straight after a write'
    $before = [IO.File]::ReadAllBytes($target)
    [IO.File]::AppendAllText($target, "a hand edit`n")
    Assert-Throws { Invoke-Render ($arguments + @{ Check = $true }) } 'does not match' '-Check fails on an edited document'
    Assert-True (([IO.File]::ReadAllText($target)).EndsWith("a hand edit`n")) '-Check changes nothing'
    Invoke-Render $arguments
    Assert-Equal ([Convert]::ToBase64String($before)) ([Convert]::ToBase64String([IO.File]::ReadAllBytes($target))) 'writing again restores the same bytes'
    [IO.File]::WriteAllText($target, ([IO.File]::ReadAllText($target)).Replace("`n", "`r`n"))
    Invoke-Render ($arguments + @{ Check = $true })
    Complete-Test '-Check fails on an edited or missing file, and ignores line-ending translation'

    # --- the completeness guard -------------------------------------------------------
    $root = Join-Path $scratch 'root'
    New-Item -ItemType Directory -Path (Join-Path $root '.github/workflows'), (Join-Path $root 'scripts/lib'), (Join-Path $root 'scripts/tests'), (Join-Path $root 'platform') | Out-Null
    foreach ($file in 'cluster-config.json', 'parameters.json', 'other-values.json') { Copy-Item (Join-Path $platform $file) (Join-Path $root 'platform') }
    foreach ($workflow in 'fixture-config.yml', 'fixture-seed.yml') { Set-Content -Path (Join-Path $root ".github/workflows/$workflow") -Value 'name: invented' }
    $workflowFile = Join-Path $root '.github/workflows/fixture-reader.yml'
    Set-Content -Path $workflowFile -Value @(
        'env:'
        '  A: ${{ vars.WIDGET_DOMAIN }}'
        '  B: ${{ secrets.OTHER_SECRET }}'
        '  C: ${{ secrets.GITHUB_TOKEN }}'
    )
    $guarded = Get-Arguments -Directory (Join-Path $root 'platform') -Output (Join-Path $root 'values.md') -Root $root
    Invoke-Render $guarded
    Complete-Test 'names the maps declare satisfy the guard, and GITHUB_TOKEN is not one that needs a row'

    Add-Content -Path $workflowFile -Value '  D: ${{ vars.UNDECLARED_WORKFLOW_NAME }}'
    Set-Content -Path (Join-Path $root 'scripts/lib/reader.ps1') -Value @(
        "`$found = Get-AerieSourcedValue -Values `$document -Name 'UNDECLARED_SCRIPT_NAME' -Kind 'variable'"
        "`$known = Get-AerieSourcedValue -Values `$document -Name 'WIDGET_DOMAIN' -Kind 'variable'"
    )
    # A test may name a value on purpose; it is not a reader.
    Set-Content -Path (Join-Path $root 'scripts/tests/reader.test.ps1') -Value "Get-AerieSourcedValue -Values `$x -Name 'UNDECLARED_TEST_NAME' -Kind 'variable'"
    $thrown = $null
    try { Invoke-Render $guarded } catch { $thrown = $_.Exception.Message }
    Assert-True ($null -ne $thrown) 'a workflow that reads a name no map declares fails the render'
    Assert-Match $thrown 'UNDECLARED_WORKFLOW_NAME \(read in \.github/workflows/fixture-reader\.yml\)' 'the failure names the workflow''s value and where it is read'
    Assert-Match $thrown 'UNDECLARED_SCRIPT_NAME \(read in scripts/lib/reader\.ps1\)' 'and names the script''s value'
    Assert-True ($thrown -notmatch 'UNDECLARED_TEST_NAME|GITHUB_TOKEN|WIDGET_DOMAIN') 'and names nothing that is declared, a test or the run''s own token'
    Assert-Throws { Invoke-Render ($guarded + @{ Check = $true }) } 'UNDECLARED_WORKFLOW_NAME' 'the guard runs under -Check as well'
    Complete-Test 'the guard names an undeclared workflow or script name'
}
finally {
    Remove-Item -Path $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

# --- the real document -------------------------------------------------------------
# What a stranger opens: no plan phase, no workflow the tree lacks, no first
# installation's setup, and no row for the run's own token.
$document = [IO.File]::ReadAllText((Join-Path $realRoot 'docs/values.md'))
foreach ($stale in '[Pp]hase \d', '\b\d[ab]\.\d', 'cd\.yml', 'compose\.[a-z.]*yml', 'docs[/]plans', 'cluster plan', 'pfSense') {
    Assert-True ($document -notmatch $stale) "docs/values.md matches none of: $stale"
}
Assert-True ($document -notmatch '(?m)^\| (?:<a id="[^"]*"></a>)?`GITHUB_TOKEN` \|') 'docs/values.md has no GITHUB_TOKEN row'
$names = @(Get-RowNames (Join-Path $realRoot 'docs/values.md'))
Assert-Equal $names.Count @($names | Sort-Object -Unique).Count 'docs/values.md has one row for each name'
Assert-True (@($names | Where-Object { $_ -ceq 'HATCH_IMAGE_TAG' }).Count -eq 1) 'the site ConfigMap''s value has its row'
Complete-Test 'the real document is free of stale citations'
