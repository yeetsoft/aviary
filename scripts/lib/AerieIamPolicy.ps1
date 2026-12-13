<#
.SYNOPSIS
    Decides whether two IAM policy documents say the same thing.

.DESCRIPTION
    Dot-source this from Set-AerieSecretsIam.ps1:

        . (Join-Path $PSScriptRoot '../lib/AerieIamPolicy.ps1')

    IAM hands a policy back with its keys in its own order and URL-encoded by
    the AWS CLI's JSON output, so a string comparison with the committed
    document would call equal policies different. These functions compare
    the parsed documents instead: object keys in any order, array items in
    order (a statement list is a list, and a reordered one is a change a
    person should look at).

    Plain functions over plain values, so the comparison is tested without
    AWS (scripts/tests/AerieIamPolicies.test.ps1). They run on Windows
    PowerShell 5.1 and pwsh 7: no `??`, no ternary.
#>

function ConvertTo-AerieCanonicalJson {
    <#
    .SYNOPSIS
        One string for a parsed JSON value: object keys sorted, recursively;
        array order kept.
    #>
    param([AllowNull()]$Value)

    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) { return ($Value | ConvertTo-Json -Compress) }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [System.Collections.IDictionary]) {
        $pairs = foreach ($key in ($Value.Keys | Sort-Object { [string]$_ } -CaseSensitive)) {
            '{0}:{1}' -f (([string]$key) | ConvertTo-Json -Compress), (ConvertTo-AerieCanonicalJson $Value[$key])
        }
        return '{' + (@($pairs) -join ',') + '}'
    }
    if ($Value -is [pscustomobject]) {
        $names = @($Value.PSObject.Properties.Name | Sort-Object { [string]$_ } -CaseSensitive)
        $pairs = foreach ($name in $names) {
            '{0}:{1}' -f ($name | ConvertTo-Json -Compress), (ConvertTo-AerieCanonicalJson $Value.$name)
        }
        return '{' + (@($pairs) -join ',') + '}'
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = foreach ($item in $Value) { ConvertTo-AerieCanonicalJson $item }
        return '[' + (@($items) -join ',') + ']'
    }
    return ([string]$Value)
}

function Test-AerieIamPolicyEqual {
    <#
    .SYNOPSIS
        $true when two policy documents, given as JSON text, are the same
        document. Either may be URL-encoded, as `iam get-user-policy` prints it.
    #>
    param(
        [Parameter(Mandatory)][string]$Left,
        [Parameter(Mandatory)][string]$Right
    )

    $a = ConvertFrom-AerieIamPolicyText $Left
    $b = ConvertFrom-AerieIamPolicyText $Right
    return (ConvertTo-AerieCanonicalJson $a) -ceq (ConvertTo-AerieCanonicalJson $b)
}

function ConvertFrom-AerieIamPolicyText {
    param([Parameter(Mandatory)][string]$Text)

    $trimmed = $Text.Trim()
    if (-not $trimmed.StartsWith('{') -and $trimmed -match '%7B|%7b') {
        $trimmed = [System.Uri]::UnescapeDataString($trimmed)
    }
    return ($trimmed | ConvertFrom-Json)
}
