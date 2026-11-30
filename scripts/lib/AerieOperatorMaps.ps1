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
        Overrides the default sibling, <name>.house.json beside -Path.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$HousePath
    )

    if (-not (Test-Path $Path -PathType Leaf)) {
        throw "Cluster config map not found at '$Path'."
    }
    $platform = Read-AerieMapJson -Path $Path -Noun 'Cluster config map'

    $housePath = if ($HousePath) { $HousePath } else { Get-AerieHouseMapPath -Path $Path }
    if (-not (Test-Path $housePath -PathType Leaf)) {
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

function Get-AerieParameterMap {
    <#
    .SYNOPSIS
        scripts/secrets/parameters.json, with the house sibling's parameters
        merged in - a whole new parameter, or house targets appended to a
        platform parameter of the same key - if one exists.

    .PARAMETER Path
        The platform map - parameters.json.

    .PARAMETER HousePath
        Overrides the default sibling, <name>.house.json beside -Path.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$HousePath
    )

    if (-not (Test-Path $Path -PathType Leaf)) {
        throw "Parameter map not found at '$Path'."
    }
    $platform = Read-AerieMapJson -Path $Path -Noun 'Parameter map'

    $housePath = if ($HousePath) { $HousePath } else { Get-AerieHouseMapPath -Path $Path }
    if (-not (Test-Path $housePath -PathType Leaf)) {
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
            $byKey[$key] = Copy-AerieMapWithProperty -Object $byKey[$key] -Name 'kubernetes' -Value @($platformTargets + $houseTargets)
        }
        else {
            $appended.Add($parameter)
        }
    }

    # .ToArray(), not @(...): wrapping a List[object] of PSCustomObjects in the
    # array subexpression operator throws 'Argument types do not match' - a
    # PowerShell quirk @() otherwise never shows wrapping a plain array.
    $merged = New-Object Collections.Generic.List[object]
    foreach ($key in $byKey.Keys) { $merged.Add($byKey[$key]) }
    foreach ($parameter in $appended) { $merged.Add($parameter) }

    return Copy-AerieMapWithProperty -Object $platform -Name 'parameters' -Value $merged.ToArray()
}
