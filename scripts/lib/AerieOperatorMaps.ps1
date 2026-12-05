<#
.SYNOPSIS
    Reads an operator-value map - cluster-config.json or parameters.json -
    merged with this installation's house half, its sibling <name>.house.json.

.DESCRIPTION
    Dot-source this from any script that reads one of the two maps the seam
    (docs/seam.md) splits in half:

        . (Join-Path $PSScriptRoot '..\lib\AerieOperatorMaps.ps1')
        $map = Get-AerieClusterConfigMap -Path $MapPath
        $parameters = Get-AerieParameterMap -Path $ParametersPath

    scripts/k3s/cluster-config.json and scripts/secrets/parameters.json carry
    only the platform's keys and parameters - structural, identical for every
    installation, which is why they are committed to the public half. This
    installation's own values sit in the sibling file the house half adds
    beside each, <name>.house.json, same shape, same top-level array. The two
    functions below merge them back into one map, platform entries first,
    so every reader sees the whole truth and a stranger's checkout - which has
    no house file at all - reads the platform half unchanged.

    Cluster-config merge: the house file's 'keys' are appended after the
    platform file's. A house key the platform file already names is a
    failure - a key belongs to exactly one half - and a key repeated within
    either file on its own is also a failure.

    Parameter merge is narrower, because a house installation sometimes only
    adds a *target* to a parameter the platform already defines (the house
    tenants a shared credential like postgres/wal-s3-access-key-id also
    reaches). A house entry naming a key the platform file already has may
    carry only 'key' and 'kubernetes': every other field belongs to the
    platform entry, and the house entry's targets are appended to it. A house
    entry naming no platform key is a whole parameter, and must carry every
    field a platform entry would. A key repeated within either file on its
    own is a failure, the same as above.

    Where the house half lives. By default it is the sibling above. An
    installation whose value files live in its own repository passes
    -HouseDirectory to each loader (and, through them, to every script that
    reads a map): a directory holding cluster-config.house.json and/or
    parameters.house.json. A directory that does not exist throws - a typo must
    not silently drop house keys - while a file missing from it means that map
    has no house half. An explicit -HousePath that names a missing file throws
    for the same reason. With neither, the sibling is read as before.
#>

function Get-AerieMapField {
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

function Get-AerieHouseMapPath {
    <#
    .SYNOPSIS
        The default house sibling of a platform map path: <name>.house<ext>.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $directory = Split-Path -Path $Path -Parent
    $leaf = Split-Path -Path $Path -Leaf
    $extension = [IO.Path]::GetExtension($leaf)
    $stem = $leaf.Substring(0, $leaf.Length - $extension.Length)
    return Join-Path $directory "$stem.house$extension"
}

function Resolve-AerieHouseFile {
    <#
    .SYNOPSIS
        Where a map's house half is, or $null when it has none.

        -HousePath wins and must exist. -HouseDirectory must exist, and the
        house file is <name>.house<ext> inside it, absent meaning no house half.
        With neither, the sibling of -Path, absent meaning no house half.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$HousePath,
        [string]$HouseDirectory
    )
    if ($HousePath -and $HouseDirectory) {
        throw "Give -HousePath or -HouseDirectory, not both."
    }
    if ($HousePath) {
        if (-not (Test-Path $HousePath -PathType Leaf)) {
            throw "House map not found at '$HousePath'."
        }
        return $HousePath
    }
    $sibling = Get-AerieHouseMapPath -Path $Path
    if ($HouseDirectory) {
        if (-not (Test-Path $HouseDirectory -PathType Container)) {
            throw "House directory '$HouseDirectory' does not exist."
        }
        $candidate = Join-Path $HouseDirectory (Split-Path -Path $sibling -Leaf)
        if (Test-Path $candidate -PathType Leaf) { return $candidate }
        return $null
    }
    if (Test-Path $sibling -PathType Leaf) { return $sibling }
    return $null
}

function Read-AerieMapJson {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Noun
    )
    try {
        return Get-Content -Path $Path -Raw | ConvertFrom-Json
    }
    catch {
        throw "$Noun '$Path' is not valid JSON: $($_.Exception.Message)"
    }
}

function Copy-AerieMapWithProperty {
    <#
    .SYNOPSIS
        A shallow copy of a ConvertFrom-Json object with one property's value
        replaced - a plain hashtable round trip rather than PSObject.Copy(),
        so this works identically under Windows PowerShell 5.1 and pwsh.
    #>
    param(
        [Parameter(Mandatory)]$Object,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Value
    )
    $result = [ordered]@{}
    foreach ($property in $Object.PSObject.Properties) { $result[$property.Name] = $property.Value }
    $result[$Name] = $Value
    return [pscustomobject]$result
}

function Get-AerieClusterConfigMap {
    <#
    .SYNOPSIS
        scripts/k3s/cluster-config.json, with the house sibling's 'keys'
        appended if one exists.

    .PARAMETER Path
        The platform map - cluster-config.json.

    .PARAMETER HousePath
        Overrides the default sibling, <name>.house.json beside -Path. Must
        exist.

    .PARAMETER HouseDirectory
        A directory holding cluster-config.house.json. Must exist; the file in
        it may be absent. Not with -HousePath.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$HousePath,
        [string]$HouseDirectory
    )

    if (-not (Test-Path $Path -PathType Leaf)) {
        throw "Cluster config map not found at '$Path'."
    }
    $platform = Read-AerieMapJson -Path $Path -Noun 'Cluster config map'

    $housePath = Resolve-AerieHouseFile -Path $Path -HousePath $HousePath -HouseDirectory $HouseDirectory
    if (-not $housePath) {
        return $platform
    }
    $house = Read-AerieMapJson -Path $housePath -Noun 'House cluster config map'

    $platformKeys = @(Get-AerieMapField $platform 'keys')
    $houseKeys = @(Get-AerieMapField $house 'keys')

    $platformNames = @{}
    foreach ($entry in $platformKeys) {
        $key = [string](Get-AerieMapField $entry 'key')
        if ($platformNames.ContainsKey($key)) {
            throw "Cluster config map '$Path' names '$key' more than once."
        }
        $platformNames[$key] = $true
    }

    $houseNames = @{}
    foreach ($entry in $houseKeys) {
        $key = [string](Get-AerieMapField $entry 'key')
        if ($platformNames.ContainsKey($key)) {
            throw "House cluster config map '$housePath' names '$key', which '$Path' already names. A key belongs to exactly one half."
        }
        if ($houseNames.ContainsKey($key)) {
            throw "House cluster config map '$housePath' names '$key' more than once."
        }
        $houseNames[$key] = $true
    }

    return Copy-AerieMapWithProperty -Object $platform -Name 'keys' -Value @($platformKeys + $houseKeys)
}

function Get-AerieKubernetesTargets {
    <#
    .SYNOPSIS
        A parameter's 'kubernetes' field, normalized to an array - it may be
        one block or an array of them, for a value landing in more than one
        namespace.
    #>
    param([Parameter(Mandatory)][AllowNull()]$Parameter)
    $target = Get-AerieMapField $Parameter 'kubernetes'
    return @(if ($null -eq $target) { } elseif ($target -is [array]) { $target } else { $target })
}

function Assert-AerieParameterDescriptionLength {
    <#
    .SYNOPSIS
        Throws when a parameter's description is longer than SSM accepts.
    .DESCRIPTION
        PutParameter refuses a Description over 1024 characters, and
        Sync-AerieSecrets.ps1 sends each parameter's 'description' as one. An
        installation's copy of hatch/secret-key reached 1033 characters, and
        the seed that should have written it failed partway through its
        writes. Every reader loads the map through Get-AerieParameterMap,
        CI's New-ExternalSecrets.ps1 -Check included, so checking here fails
        a pull request instead of a seed run.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][object[]]$Parameters,
        [Parameter(Mandatory)][string]$Source
    )
    $limit = 1024
    foreach ($parameter in @($Parameters)) {
        $description = [string](Get-AerieMapField $parameter 'description')
        if ($description.Length -gt $limit) {
            $key = [string](Get-AerieMapField $parameter 'key')
            throw "$Source entry '$key' has a description of $($description.Length) characters. SSM refuses a parameter description over $limit, so a seed would fail writing it. Shorten it."
        }
    }
}

function Get-AerieParameterMap {
    <#
    .SYNOPSIS
        scripts/secrets/parameters.json, with the house sibling's parameters
        merged in - a whole new parameter, or house targets appended to a
        platform parameter of the same key - if one exists.

    .PARAMETER Path
        The platform map - parameters.json.

    .PARAMETER HousePath
        Overrides the default sibling, <name>.house.json beside -Path. Must
        exist.

    .PARAMETER HouseDirectory
        A directory holding parameters.house.json. Must exist; the file in it
        may be absent. Not with -HousePath.

    .PARAMETER HouseOnly
        Returns only the house half, in the order the merged map has it: the
        platform's order for a shared parameter, then the house's own appended.
        A shared parameter carries the platform's fields and only the house
        targets. Throws when there is no house file.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$HousePath,
        [string]$HouseDirectory,
        [switch]$HouseOnly
    )

    if (-not (Test-Path $Path -PathType Leaf)) {
        throw "Parameter map not found at '$Path'."
    }
    $platform = Read-AerieMapJson -Path $Path -Noun 'Parameter map'
    Assert-AerieParameterDescriptionLength -Parameters @(Get-AerieMapField $platform 'parameters') -Source "Parameter map '$Path'"

    $housePath = Resolve-AerieHouseFile -Path $Path -HousePath $HousePath -HouseDirectory $HouseDirectory
    if (-not $housePath) {
        if ($HouseOnly) {
            throw "-HouseOnly needs a house parameter map, and none was found for '$Path'. Point -HouseDirectory (or -HousePath) at one."
        }
        return $platform
    }
    $house = Read-AerieMapJson -Path $housePath -Noun 'House parameter map'

    $platformParameters = @(Get-AerieMapField $platform 'parameters')
    $houseParameters = @(Get-AerieMapField $house 'parameters')

    $byKey = [ordered]@{}
    foreach ($parameter in $platformParameters) {
        $key = [string](Get-AerieMapField $parameter 'key')
        if ($byKey.Contains($key)) {
            throw "Parameter map '$Path' names '$key' more than once."
        }
        $byKey[$key] = $parameter
    }

    $houseNames = @{}
    $houseShared = @{}
    $appended = New-Object Collections.Generic.List[object]
    foreach ($parameter in $houseParameters) {
        $key = [string](Get-AerieMapField $parameter 'key')
        if ($houseNames.ContainsKey($key)) {
            throw "House parameter map '$housePath' names '$key' more than once."
        }
        $houseNames[$key] = $true

        if ($byKey.Contains($key)) {
            # Shared with the platform: only a target to append, nothing else.
            # The platform entry owns every other field, so the merged entry
            # has to come from it, not from this one.
            $allowed = @('key', 'kubernetes')
            $extra = @($parameter.PSObject.Properties.Name | Where-Object { $allowed -notcontains $_ })
            if ($extra.Count -gt 0) {
                throw "House parameter map '$housePath' entry '$key' is also in '$Path', so it may carry only 'key' and 'kubernetes' - its targets are appended to the platform entry's. It also has: $($extra -join ', ')."
            }
            $houseTargets = @(Get-AerieKubernetesTargets $parameter)
            if ($houseTargets.Count -eq 0) {
                throw "House parameter map '$housePath' entry '$key' is also in '$Path' but names no 'kubernetes' target to append."
            }
            $platformTargets = @(Get-AerieKubernetesTargets $byKey[$key])
            $houseShared[$key] = Copy-AerieMapWithProperty -Object $byKey[$key] -Name 'kubernetes' -Value @($houseTargets)
            $byKey[$key] = Copy-AerieMapWithProperty -Object $byKey[$key] -Name 'kubernetes' -Value @($platformTargets + $houseTargets)
        }
        else {
            $appended.Add($parameter)
        }
    }

    # Only the house's own parameters can carry a description: a shared entry
    # carrying one has already been refused above.
    Assert-AerieParameterDescriptionLength -Parameters $appended.ToArray() -Source "House parameter map '$housePath'"

    # .ToArray(), not @(...): wrapping a List[object] of PSCustomObjects in the
    # array subexpression operator throws 'Argument types do not match' - a
    # PowerShell quirk @() otherwise never shows wrapping a plain array.
    $merged = New-Object Collections.Generic.List[object]
    if ($HouseOnly) {
        # The merged order, restricted to the house half: platform order for
        # the shared parameters, then the house's own as appended.
        foreach ($key in $byKey.Keys) {
            if ($houseShared.ContainsKey($key)) { $merged.Add($houseShared[$key]) }
        }
    }
    else {
        foreach ($key in $byKey.Keys) { $merged.Add($byKey[$key]) }
    }
    foreach ($parameter in $appended) { $merged.Add($parameter) }

    return Copy-AerieMapWithProperty -Object $platform -Name 'parameters' -Value $merged.ToArray()
}
