<#
.SYNOPSIS
    Reads operator values and secrets from one JSON document, or from the
    environment when no document is given.

.DESCRIPTION
    Dot-source this from a script that turns a map entry (cluster-config.json,
    parameters.json) into a value:

        . (Join-Path $PSScriptRoot '..\lib\AerieValueDocument.ps1')
        $values = if ($ValuesJson) { ConvertFrom-AerieValuesJson -Json $ValuesJson } else { $null }
        $resolved = Resolve-AerieClusterConfigValues -Map $map -Values $values

    Why a document. A GitHub Actions workflow that names every key by hand
    cannot be called from an installation that has keys the workflow has never
    heard of. The workflow instead hands over everything the caller has, as one
    JSON document, and the script looks each key up by name:

        {"variables": {"NAME": "value"}, "secrets": {"NAME": "value"}}

    The workflow builds it with
    format('{{"variables":{0},"secrets":{1}}}', toJSON(vars), toJSON(secrets)).
    A secret reaches the script as an argument to an in-process call, never as
    a process argument another user could read in a process list.

    How a key is looked up. By its 'githubSource' (the name on the repository),
    else its 'env', in the table its 'githubKind' names - 'secret' unless the
    entry says 'variable' (the cluster-config map is all variables, and says so
    per entry) - case-insensitively, as GitHub treats names. A blank value is an
    unset one: an unset repository variable arrives as an empty string, not as
    an absent name, so "set" has to mean "has content".

    A key found in the other table is not used, and the failure says so. Reading
    a variable through the secrets table resolves to nothing rather than to an
    error, which makes "not set" and "set on the wrong tab" look the same
    unless the message tells them apart.

    Given a document, the environment is not consulted. Mixing the two would
    let a stray environment variable on a runner quietly stand in for a value
    the caller never set. With no document - a person at a prompt, who sets
    environment variables by hand - the lookup is the 'env' name, as before.
#>

# Get-AerieMapField lives with the map loaders; pull it in so this file works
# whether or not the caller already dot-sourced them.
. (Join-Path $PSScriptRoot 'AerieOperatorMaps.ps1')

function Get-AerieEnvValue {
    <#
    .SYNOPSIS
        An environment variable's value, with whitespace-only as unset.
    #>
    param([Parameter(Mandatory)][string]$Name)
    $item = Get-Item "env:$Name" -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    if ([string]::IsNullOrWhiteSpace($item.Value)) { return $null }
    return $item.Value
}

function New-AerieValueTable {
    # Names are case-insensitive on GitHub; the table has to be too.
    return New-Object Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
}

function Test-AerieJsonObject {
    <#
    .SYNOPSIS
        Whether ConvertFrom-Json returned a JSON object.

    .DESCRIPTION
        `-is [pscustomobject]` is not enough: ConvertFrom-Json unrolls a
        one-element array into its element, and a string that arrives that way
        passes that test. The type is compared by name instead.
    #>
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $false }
    return $Value.PSObject.BaseObject.GetType().FullName -eq 'System.Management.Automation.PSCustomObject'
}

function ConvertFrom-AerieValuesJson {
    <#
    .SYNOPSIS
        Parses the values document into two case-insensitive tables.

    .OUTPUTS
        An object with .Variables and .Secrets, each a hashtable of name to
        string. A blank value is dropped, so a name is either set or absent.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)

    if ([string]::IsNullOrWhiteSpace($Json)) {
        throw "The values document is empty. It must be a JSON object: {""variables"": {...}, ""secrets"": {...}}."
    }
    try {
        $document = $Json | ConvertFrom-Json
    }
    catch {
        # The document carries secrets, so neither the text nor the parser's
        # message is echoed: Windows PowerShell 5.1 quotes the offending text
        # in its message, and the seed step runs under it.
        throw 'The values document is not valid JSON. Its text is not shown, because it carries secrets.'
    }
    if (-not (Test-AerieJsonObject $document)) {
        throw 'The values document must be a JSON object: {"variables": {...}, "secrets": {...}}.'
    }

    $allowed = @('variables', 'secrets')
    $unknown = @($document.PSObject.Properties.Name | Where-Object { $allowed -notcontains $_ })
    if ($unknown.Count -gt 0) {
        throw "The values document has an unknown member: $($unknown -join ', '). It takes 'variables' and 'secrets' only."
    }

    $tables = @{}
    foreach ($member in $allowed) {
        $table = New-AerieValueTable
        $property = $document.PSObject.Properties[$member]
        if ($property -and $null -ne $property.Value) {
            if ($property.Value -isnot [pscustomobject]) {
                throw "The values document's '$member' must be a JSON object of name to value."
            }
            foreach ($entry in $property.Value.PSObject.Properties) {
                if ($null -eq $entry.Value) { continue }
                $text = [string]$entry.Value
                if ([string]::IsNullOrWhiteSpace($text)) { continue }
                $table[$entry.Name] = $text
            }
        }
        $tables[$member] = $table
    }
    return [pscustomobject]@{ Variables = $tables['variables']; Secrets = $tables['secrets'] }
}

function ConvertFrom-AerieInstallationSecrets {
    <#
    .SYNOPSIS
        Parses an installation's own secrets: one JSON object of name to value.

    .DESCRIPTION
        A workflow called from another GitHub account declares the platform's
        secrets by name, and carries everything else the installation holds in
        this one document. It is filled with toJSON(secrets) or written out by
        hand.

        A blank value is dropped, as in the values document. A member whose
        value is an object or an array is refused, and only its name is
        reported: a name is not a secret, and the value may be.

    .OUTPUTS
        A case-insensitive hashtable of name to string.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)

    if ([string]::IsNullOrWhiteSpace($Json)) {
        throw "The installation secrets document is empty. It must be a JSON object of name to value."
    }
    try {
        $document = $Json | ConvertFrom-Json
    }
    catch {
        # Fixed text, never $_.Exception.Message: see ConvertFrom-AerieValuesJson.
        throw 'The installation secrets document is not valid JSON. Its text is not shown, because it carries secrets.'
    }
    if (-not (Test-AerieJsonObject $document)) {
        throw 'The installation secrets document must be a JSON object of name to value.'
    }

    $table = New-AerieValueTable
    foreach ($entry in $document.PSObject.Properties) {
        if ($null -eq $entry.Value) { continue }
        if ((Test-AerieJsonObject $entry.Value) -or $entry.Value -is [array]) {
            throw "The installation secrets document's member '$($entry.Name)' is an object or an array. Each member must be a name and one value."
        }
        $text = [string]$entry.Value
        if ([string]::IsNullOrWhiteSpace($text)) { continue }
        $table[$entry.Name] = $text
    }
    return $table
}

function Get-AerieMaskCommands {
    <#
    .SYNOPSIS
        One workflow command per value that makes the runner mask it in the log.

    .DESCRIPTION
        Each command is `::add-mask::` and the value with '%', CR and LF
        escaped as %25, %0D and %0A, so a multi-line value is still one line of
        output. The runner unescapes it, and registers the whole value and each
        line of it.

    .OUTPUTS
        Strings, one per value.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Values)

    foreach ($value in $Values) {
        $escaped = $value.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
        "::add-mask::$escaped"
    }
}

function Add-AerieInstallationSecrets {
    <#
    .SYNOPSIS
        Adds an installation's own secrets to a parsed values document.

    .DESCRIPTION
        A name the document's secrets table already holds is left alone, so a
        secret the caller passed by name wins over one in the installation
        document. The merge is the same for every name: toJSON(secrets)
        carries the platform's names too.

    .PARAMETER Values
        What ConvertFrom-AerieValuesJson returned.

    .PARAMETER Secrets
        What ConvertFrom-AerieInstallationSecrets returned.
    #>
    param(
        [Parameter(Mandatory)]$Values,
        [Parameter(Mandatory)][AllowEmptyCollection()]$Secrets
    )

    foreach ($name in $Secrets.Keys) {
        if (-not $Values.Secrets.ContainsKey($name)) {
            $Values.Secrets[$name] = [string]$Secrets[$name]
        }
    }
}

function Get-AerieSourcedValue {
    <#
    .SYNOPSIS
        One value by name, from the document's table of that kind - or from the
        environment when there is no document.

    .PARAMETER Values
        What ConvertFrom-AerieValuesJson returned, or $null for the
        environment.

    .PARAMETER Name
        The repository name; with no document, the environment variable.

    .PARAMETER Kind
        'secret' or 'variable': the table to read.

    .OUTPUTS
        An object: .Value (a string, or $null when unset), and .FoundIn, the
        other kind's name when the value is absent here but present there -
        otherwise $null.
    #>
    param(
        [AllowNull()]$Values,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('secret', 'variable')][string]$Kind
    )

    if ($null -eq $Values) {
        return [pscustomobject]@{ Value = (Get-AerieEnvValue -Name $Name); FoundIn = $null }
    }
    $table = if ($Kind -eq 'variable') { $Values.Variables } else { $Values.Secrets }
    $other = if ($Kind -eq 'variable') { $Values.Secrets } else { $Values.Variables }
    if ($table.ContainsKey($Name)) {
        return [pscustomobject]@{ Value = [string]$table[$Name]; FoundIn = $null }
    }
    $foundIn = if ($other.ContainsKey($Name)) { if ($Kind -eq 'variable') { 'secret' } else { 'variable' } } else { $null }
    return [pscustomobject]@{ Value = $null; FoundIn = $foundIn }
}

function Get-AerieEntrySource {
    <#
    .SYNOPSIS
        Where a map entry's value lives: its repository name and its kind.
    #>
    param(
        [Parameter(Mandatory)]$Entry,
        [Parameter(Mandatory)][string]$DefaultKind
    )
    $source = Get-AerieMapField $Entry 'githubSource'
    $envName = Get-AerieMapField $Entry 'env'
    $kind = [string](Get-AerieMapField $Entry 'githubKind')
    $name = if ($source) { [string]$source } else { [string]$envName }
    return [pscustomobject]@{
        Name    = $name
        EnvName = [string]$envName
        Kind    = $(if ($kind) { $kind } else { $DefaultKind })
    }
}

function Get-AerieEntryValue {
    <#
    .SYNOPSIS
        A map entry's value: by 'githubSource' in the document, or by 'env' in
        the environment when there is no document.

    .OUTPUTS
        .Value ($null when unset), .Name and .Kind (where it was looked for),
        and .FoundIn (set when the value is on the other tab).
    #>
    param(
        [AllowNull()]$Values,
        [Parameter(Mandatory)]$Entry,
        [ValidateSet('secret', 'variable')][string]$DefaultKind = 'secret'
    )
    $where = Get-AerieEntrySource -Entry $Entry -DefaultKind $DefaultKind
    if ($where.Kind -notin @('secret', 'variable')) {
        throw "Map entry '$($where.Name)' has githubKind '$($where.Kind)'. It must be 'secret' or 'variable'."
    }
    $lookupName = if ($null -eq $Values) { $where.EnvName } else { $where.Name }
    $found = Get-AerieSourcedValue -Values $Values -Name $lookupName -Kind $where.Kind
    return [pscustomobject]@{ Value = $found.Value; Name = $where.Name; Kind = $where.Kind; FoundIn = $found.FoundIn }
}

function Get-AerieTabHint {
    <#
    .SYNOPSIS
        The tail of a "not set" failure that says which tab to look on, and
        names the other tab when that is where the value was found.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Kind,
        [AllowNull()][string]$FoundIn
    )
    $tab = if ($Kind -eq 'variable') { 'Variables' } else { 'Secrets' }
    $text = "It is read as the '$Name' repository $Kind - Settings > Secrets and variables > Actions, $tab tab."
    if ($FoundIn) {
        $otherTab = if ($FoundIn -eq 'variable') { 'Variables' } else { 'Secrets' }
        $text += " '$Name' is set as a repository $FoundIn on the $otherTab tab instead, and the wrong tab resolves to nothing - put it on the $tab tab."
    }
    return $text
}

function Resolve-AerieClusterConfigValues {
    <#
    .SYNOPSIS
        Resolves every key of a cluster-config map to a validated value.

    .DESCRIPTION
        Every key is collected and checked before anything is applied, so a run
        either writes the whole ConfigMap or writes none of it. A partial
        substitution source is worse than an absent one: a Kustomization missing
        a variable fails loudly, while one that substitutes half its values
        reconciles a manifest nobody wrote.

    .PARAMETER Map
        The merged map from Get-AerieClusterConfigMap.

    .PARAMETER Values
        What ConvertFrom-AerieValuesJson returned, or $null to read the
        environment by each key's 'env' name.

    .OUTPUTS
        .Values, an ordered table of key to value, holding the keys that
        resolved and passed their pattern; and .Failures, the problems found.
    #>
    param(
        [Parameter(Mandatory)]$Map,
        [AllowNull()]$Values
    )

    $resolved = [ordered]@{}
    $failures = New-Object Collections.Generic.List[string]

    foreach ($entry in @(Get-AerieMapField $Map 'keys')) {
        $key = Get-AerieMapField $entry 'key'
        $envName = Get-AerieMapField $entry 'env'
        $required = Get-AerieMapField $entry 'required'
        $pattern = Get-AerieMapField $entry 'pattern'
        $hint = Get-AerieMapField $entry 'hint'
        $example = Get-AerieMapField $entry 'example'
        $normalize = Get-AerieMapField $entry 'normalize'

        if (-not $key -or -not $envName) {
            throw "The cluster config map has an entry missing 'key' or 'env'."
        }

        $found = Get-AerieEntryValue -Values $Values -Entry $entry -DefaultKind 'variable'
        # Trimmed: an operator value with a trailing newline from a paste is a
        # transcription slip, and these are never secret.
        $value = if ($found.Value) { $found.Value.Trim() } else { $null }
        if ($value -and $normalize -eq 'lower') { $value = $value.ToLowerInvariant() }
        if (-not $value) {
            if ($required) {
                $where = if ($null -eq $Values) { "Set the $envName environment variable, or pass -ValuesJson." } else { Get-AerieTabHint -Name $found.Name -Kind $found.Kind -FoundIn $found.FoundIn }
                $failures.Add("$key is not set. $where Example value: $example")
            }
            continue
        }

        # -cnotmatch, not -notmatch: PowerShell's comparison operators are
        # case-*insensitive* by default, so `^[A-Z0-9]+$` accepts lowercase
        # and `^[a-z]` accepts uppercase - the pattern reads as if it
        # constrains case and silently does not. That is not academic here:
        # a Route53 hosted zone id is an opaque, case-sensitive string, so a
        # lowercased one is simply a zone that does not exist, and AWS reports
        # it as NoSuchHostedZone from inside cert-manager. Where case genuinely
        # carries no meaning - a domain name, by RFC - the entry declares
        # `normalize` above and is folded rather than rejected.
        if ($pattern -and $value -cnotmatch $pattern) {
            # The value is echoed back deliberately - it is an operator value,
            # not a secret, and "what you actually typed" is most of
            # diagnosing a transcription error.
            $failures.Add("$key = '$value' doesn't look valid.$(if ($hint) { " $hint" }) Expected something of the shape '$example'.")
            continue
        }

        $resolved[$key] = $value
    }

    return [pscustomobject]@{ Values = $resolved; Failures = $failures }
}
