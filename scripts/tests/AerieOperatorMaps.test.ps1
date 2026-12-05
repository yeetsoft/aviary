# The map loaders' house half: where it is found, and what -HouseOnly returns.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieOperatorMaps.ps1')

$fixtures = Join-Path $PSScriptRoot '../fixtures/script-tests'
$platformConfig = Join-Path $fixtures 'platform/cluster-config.json'
$platformParameters = Join-Path $fixtures 'platform/parameters.json'
$houseDirectory = Join-Path $fixtures 'house'

function Get-KeyNames($map) { @($map.keys | ForEach-Object { $_.key }) -join ',' }
function Get-ParameterNames($map) { @($map.parameters | ForEach-Object { $_.key }) -join ',' }

$scratch = New-TestDirectory
try {
    # --- a house directory is found ---------------------------------------
    $merged = Get-AerieClusterConfigMap -Path $platformConfig -HouseDirectory $houseDirectory
    Assert-Equal 'WIDGET_DOMAIN,GADGET_COLOR,SPROCKET_COUNT' (Get-KeyNames $merged) 'cluster-config: platform keys first, then the house directory''s'

    $mergedParameters = Get-AerieParameterMap -Path $platformParameters -HouseDirectory $houseDirectory
    Assert-Equal 'core/alpha-key,core/beta-key,core/shared-key,core/deferred-key,house/gamma-key,house/delta-id' (Get-ParameterNames $mergedParameters) 'parameters: platform first, then the house''s own'
    $shared = $mergedParameters.parameters | Where-Object { $_.key -eq 'core/shared-key' }
    Assert-Equal 2 @($shared.kubernetes).Count 'a shared parameter carries the platform target and the house one'
    Complete-Test 'a house directory is found'

    # --- a missing directory throws; a typo must not drop house keys --------
    $absent = Join-Path $scratch 'no-such-directory'
    Assert-Throws { Get-AerieClusterConfigMap -Path $platformConfig -HouseDirectory $absent } 'does not exist' 'cluster-config: a missing -HouseDirectory throws'
    Assert-Throws { Get-AerieParameterMap -Path $platformParameters -HouseDirectory $absent } 'does not exist' 'parameters: a missing -HouseDirectory throws'
    Complete-Test 'a missing directory throws'

    # --- a directory without the file means no house half -------------------
    $empty = Join-Path $scratch 'empty'
    New-Item -ItemType Directory -Path $empty | Out-Null
    Assert-Equal 'WIDGET_DOMAIN' (Get-KeyNames (Get-AerieClusterConfigMap -Path $platformConfig -HouseDirectory $empty)) 'cluster-config: an empty directory leaves the platform map'
    Assert-Equal 'core/alpha-key,core/beta-key,core/shared-key,core/deferred-key' (Get-ParameterNames (Get-AerieParameterMap -Path $platformParameters -HouseDirectory $empty)) 'parameters: an empty directory leaves the platform map'
    Complete-Test 'a directory without the file has no house half'

    # --- an explicit -HousePath that is missing throws ----------------------
    Assert-Throws { Get-AerieClusterConfigMap -Path $platformConfig -HousePath (Join-Path $scratch 'nothing.json') } 'House map not found' 'a missing -HousePath throws'
    Assert-Throws { Get-AerieParameterMap -Path $platformParameters -HousePath (Join-Path $scratch 'nothing.json') } 'House map not found' 'a missing -HousePath throws for parameters too'
    Assert-Throws { Get-AerieParameterMap -Path $platformParameters -HousePath (Join-Path $houseDirectory 'parameters.house.json') -HouseDirectory $houseDirectory } 'not both' '-HousePath and -HouseDirectory together are refused'
    Complete-Test 'an explicit missing house path throws'

    # --- unset means the sibling, as before ---------------------------------
    $withSibling = Join-Path $scratch 'with-sibling'
    New-Item -ItemType Directory -Path $withSibling | Out-Null
    Copy-Item $platformConfig (Join-Path $withSibling 'cluster-config.json')
    Copy-Item (Join-Path $houseDirectory 'cluster-config.house.json') (Join-Path $withSibling 'cluster-config.house.json')
    Copy-Item $platformParameters (Join-Path $withSibling 'parameters.json')
    Assert-Equal 'WIDGET_DOMAIN,GADGET_COLOR,SPROCKET_COUNT' (Get-KeyNames (Get-AerieClusterConfigMap -Path (Join-Path $withSibling 'cluster-config.json'))) 'a sibling house file is merged when nothing else is given'
    Assert-Equal 'core/alpha-key,core/beta-key,core/shared-key,core/deferred-key' (Get-ParameterNames (Get-AerieParameterMap -Path (Join-Path $withSibling 'parameters.json'))) 'no sibling and no directory: the platform map unchanged'
    Complete-Test 'unset is the sibling'

    # --- -HouseOnly ----------------------------------------------------------
    $houseOnly = Get-AerieParameterMap -Path $platformParameters -HouseDirectory $houseDirectory -HouseOnly
    Assert-Equal 'core/shared-key,house/gamma-key,house/delta-id' (Get-ParameterNames $houseOnly) '-HouseOnly: shared parameters in platform order, then the house''s own, as the merged map orders them'
    $sharedHouse = $houseOnly.parameters | Where-Object { $_.key -eq 'core/shared-key' }
    Assert-Equal 1 @($sharedHouse.kubernetes).Count '-HouseOnly: a shared parameter keeps only its house target'
    Assert-Equal 'house-ns' @($sharedHouse.kubernetes)[0].namespace '-HouseOnly: the target kept is the house one'
    Assert-Match $sharedHouse.description 'platform and the house both consume' '-HouseOnly: a shared parameter carries the platform''s own fields'
    Assert-True ($sharedHouse.required -eq $true) '-HouseOnly: a shared parameter keeps the platform''s required flag'
    Assert-Equal '/fixture' $houseOnly.prefix '-HouseOnly: the platform''s top-level fields come along'
    Assert-Throws { Get-AerieParameterMap -Path $platformParameters -HouseDirectory $empty -HouseOnly } 'needs a house parameter map' '-HouseOnly with no house file throws'
    Assert-Throws { Get-AerieParameterMap -Path $platformParameters -HouseOnly } 'needs a house parameter map' '-HouseOnly with no sibling throws'
    Complete-Test '-HouseOnly returns the house half in merged order'

    # --- a description SSM would refuse is refused on load -------------------
    $longPlatform = Join-Path $scratch 'long-platform'
    New-Item -ItemType Directory -Path $longPlatform | Out-Null
    $longPlatformFile = Join-Path $longPlatform 'parameters.json'
    $map = Get-Content -Raw $platformParameters | ConvertFrom-Json
    $map.parameters[0].description = 'x' * 1024
    $map | ConvertTo-Json -Depth 20 | Set-Content -Path $longPlatformFile
    Assert-Equal 'core/alpha-key,core/beta-key,core/shared-key,core/deferred-key' (Get-ParameterNames (Get-AerieParameterMap -Path $longPlatformFile)) 'a description of exactly 1024 characters loads'
    $map.parameters[0].description = 'x' * 1025
    $map | ConvertTo-Json -Depth 20 | Set-Content -Path $longPlatformFile
    Assert-Throws { Get-AerieParameterMap -Path $longPlatformFile } "'core/alpha-key' has a description of 1025 characters" 'a platform description over 1024 characters throws, with no house file'

    $longHouse = Join-Path $scratch 'long-house'
    New-Item -ItemType Directory -Path $longHouse | Out-Null
    $houseMap = Get-Content -Raw (Join-Path $houseDirectory 'parameters.house.json') | ConvertFrom-Json
    ($houseMap.parameters | Where-Object { $_.key -eq 'house/gamma-key' }).description = 'y' * 1025
    $houseMap | ConvertTo-Json -Depth 20 | Set-Content -Path (Join-Path $longHouse 'parameters.house.json')
    Assert-Throws { Get-AerieParameterMap -Path $platformParameters -HouseDirectory $longHouse } "'house/gamma-key' has a description of 1025 characters" 'a house parameter''s own description over 1024 characters throws'
    Complete-Test 'a description SSM would refuse is refused on load'
}
finally {
    Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue
}
