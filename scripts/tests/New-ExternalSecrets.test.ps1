# New-ExternalSecrets.ps1's halves: -HouseOnly renders exactly what the merged
# rendering has and -PlatformOnly lacks, and each half checks against its own
# directory. Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')

$generator = Join-Path $PSScriptRoot '../secrets/New-ExternalSecrets.ps1'
$fixtures = Join-Path $PSScriptRoot '../fixtures/script-tests'
$platformParameters = Join-Path $fixtures 'platform/parameters.json'
$houseDirectory = Join-Path $fixtures 'house'
$mixedDirectory = Join-Path $fixtures 'house-mixed'
$layerPath = 'deploy/house-layer/external-secrets'

function Invoke-Render {
    # In-process, output discarded: a failure arrives as a thrown message, which
    # is what the refusals below assert on.
    param([hashtable]$Arguments)
    & $generator @Arguments 6>$null | Out-Null
}

function Get-Rendered {
    # Every file a render wrote, keyed by where it is, so the three renderings
    # compare by name: the default directory as 'default/<file>', a block's own
    # directory by its repo-relative path.
    param([string]$Output, [string]$Root)
    $files = [ordered]@{}
    foreach ($file in (Get-ChildItem -Path $Output -Filter '*.yaml' -File -ErrorAction SilentlyContinue)) {
        $files["default/$($file.Name)"] = [IO.File]::ReadAllBytes($file.FullName)
    }
    $layer = Join-Path $Root $layerPath
    foreach ($file in (Get-ChildItem -Path $layer -Filter '*.yaml' -File -ErrorAction SilentlyContinue)) {
        $files["$layerPath/$($file.Name)"] = [IO.File]::ReadAllBytes($file.FullName)
    }
    return $files
}

function Test-BytesEqual {
    param([byte[]]$A, [byte[]]$B)
    return [Convert]::ToBase64String($A) -ceq [Convert]::ToBase64String($B)
}

function Test-IsKustomization {
    param([string]$Name)
    return $Name -like '*/kustomization.yaml'
}

$scratch = New-TestDirectory
try {
    function New-Target {
        param([string]$Name)
        $root = Join-Path $scratch $Name
        New-Item -ItemType Directory -Path $root | Out-Null
        return @{ Root = $root; Output = (Join-Path $root 'out') }
    }

    $merged = New-Target 'merged'
    $platform = New-Target 'platform'
    $house = New-Target 'house'

    Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; OutputPath = $merged.Output; RepositoryRoot = $merged.Root }
    Invoke-Render @{ MapPath = $platformParameters; PlatformOnly = $true; OutputPath = $platform.Output; RepositoryRoot = $platform.Root }
    Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseOnly = $true; OutputPath = $house.Output; RepositoryRoot = $house.Root }

    $mergedFiles = Get-Rendered -Output $merged.Output -Root $merged.Root
    $platformFiles = Get-Rendered -Output $platform.Output -Root $platform.Root
    $houseFiles = Get-Rendered -Output $house.Output -Root $house.Root

    # --- house-only = merged minus platform-only, byte for byte -------------
    $expected = @($mergedFiles.Keys | Where-Object { -not $platformFiles.Contains($_) -and -not (Test-IsKustomization $_) })
    $actual = @($houseFiles.Keys | Where-Object { -not (Test-IsKustomization $_) })
    Assert-Equal (($expected | Sort-Object) -join ',') (($actual | Sort-Object) -join ',') '-HouseOnly renders exactly the files the merged rendering has and -PlatformOnly lacks'
    Assert-True ($expected.Count -ge 3) 'the fixture gives the house at least three files of its own, one of them in a block''s own directory'
    foreach ($name in $expected) {
        Assert-True (Test-BytesEqual $mergedFiles[$name] $houseFiles[$name]) "$name is byte for byte what the merged rendering wrote"
    }
    Assert-True ($houseFiles.Contains('default/house-ns-shared-copy.yaml')) 'a shared parameter''s house target renders as its own file'
    Assert-True ($houseFiles.Contains("$layerPath/house-ns-delta.yaml")) 'a block with a path renders into its own directory, under -RepositoryRoot'
    Complete-Test '-HouseOnly is the merged rendering minus -PlatformOnly, byte for byte'

    # --- its own kustomization.yaml lists only its own files -----------------
    $kustomization = [Text.Encoding]::UTF8.GetString($houseFiles['default/kustomization.yaml'])
    Assert-Match $kustomization '  - house-ns-gamma\.yaml' 'the house kustomization.yaml lists a house file'
    Assert-Match $kustomization '  - house-ns-shared-copy\.yaml' 'the house kustomization.yaml lists the shared parameter''s house file'
    Assert-True ($kustomization -notmatch '  - platform-ns') 'the house kustomization.yaml lists no platform file'
    $platformKustomization = [Text.Encoding]::UTF8.GetString($platformFiles['default/kustomization.yaml'])
    Assert-True ($platformKustomization -notmatch '  - house-ns') 'the platform kustomization.yaml lists no house file'
    Assert-True (-not (Test-BytesEqual $mergedFiles['default/kustomization.yaml'] $houseFiles['default/kustomization.yaml'])) 'the house half has a kustomization.yaml of its own, not the merged one'
    Complete-Test 'the house half has its own kustomization.yaml'

    # --- -Check works for either half against its own directory --------------
    Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseOnly = $true; Check = $true; OutputPath = $house.Output; RepositoryRoot = $house.Root }
    Invoke-Render @{ MapPath = $platformParameters; PlatformOnly = $true; Check = $true; OutputPath = $platform.Output; RepositoryRoot = $platform.Root }
    Complete-Test '-Check passes for each half against its own directory'

    [IO.File]::AppendAllText((Join-Path $house.Output 'house-ns-shared-copy.yaml'), "# edited by hand`n")
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseOnly = $true; Check = $true; OutputPath = $house.Output; RepositoryRoot = $house.Root } } 'changed: house-ns-shared-copy\.yaml' '-Check fails after a rendered house file is edited, naming it'
    # The platform half has its own directory, which was not touched.
    Invoke-Render @{ MapPath = $platformParameters; PlatformOnly = $true; Check = $true; OutputPath = $platform.Output; RepositoryRoot = $platform.Root }
    Complete-Test '-Check fails after an edit, for the half that was edited'

    # --- the refusals ---------------------------------------------------------
    $refusals = New-Target 'refusals'
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $mixedDirectory; HouseOnly = $true; OutputPath = $refusals.Output; RepositoryRoot = $refusals.Root } } 'platform-ns/alpha holds both a platform target and a house one' '-HouseOnly refuses a Secret holding both a platform and a house target'
    # The merged rendering still folds them into one object; only the halves cannot.
    Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $mixedDirectory; OutputPath = $refusals.Output; RepositoryRoot = $refusals.Root }
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseOnly = $true; PlatformOnly = $true; OutputPath = $refusals.Output; RepositoryRoot = $refusals.Root } } 'exclusive' '-HouseOnly and -PlatformOnly together are refused'
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseOnly = $true; RepositoryRoot = $refusals.Root } } 'explicit -OutputPath' '-HouseOnly without an explicit -OutputPath is refused'
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseOnly = $true; OutputPath = $refusals.Output } } 'Pass -RepositoryRoot' '-HouseOnly with a block''s path and no explicit -RepositoryRoot is refused'
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = (Join-Path $scratch 'no-such-directory'); HouseOnly = $true; OutputPath = $refusals.Output; RepositoryRoot = $refusals.Root } } 'does not exist' '-HouseOnly with a missing -HouseDirectory throws'
    $noHouse = Join-Path $scratch 'no-house'
    New-Item -ItemType Directory -Path $noHouse | Out-Null
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $noHouse; HouseOnly = $true; OutputPath = $refusals.Output; RepositoryRoot = $refusals.Root } } 'needs a house parameter map' '-HouseOnly with no house file throws'
    Assert-Throws { Invoke-Render @{ MapPath = $platformParameters; HouseDirectory = $houseDirectory; HouseMapPath = (Join-Path $houseDirectory 'parameters.house.json'); OutputPath = $refusals.Output; RepositoryRoot = $refusals.Root } } 'not both' '-HouseMapPath and -HouseDirectory together are refused'
    Complete-Test 'the refusals'
}
finally {
    Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue
}
