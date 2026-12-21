# The shape LOG_FORWARDS and LOG_FORWARD_SECRET must have before Provision 4
# accepts them. A value that gets past preflight is pasted into the fluent-bit
# HelmRelease, so one that does not parse breaks that release and holds the
# rest of the observability layer back; the pattern in
# scripts/k3s/cluster-config.json is the only thing between the two.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieOperatorMaps.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieValueDocument.ps1')

$platformMap = Get-AerieClusterConfigMap -Path (Join-Path $PSScriptRoot '../k3s/cluster-config.json') -HouseDirectory (Join-Path $PSScriptRoot '../fixtures/script-tests/house')

# Only these two keys, so the other keys the real map requires do not fail the run.
$keys = @(Get-AerieMapField $platformMap 'keys' | Where-Object { $_.key -in @('LOG_FORWARDS', 'LOG_FORWARD_SECRET') })
Assert-Equal 2 $keys.Count 'the map declares LOG_FORWARDS and LOG_FORWARD_SECRET'
foreach ($entry in $keys) {
    Assert-True (-not $entry.required) "$($entry.key) is optional: a site that never sets it must keep working"
}
$map = [pscustomobject]@{ keys = $keys }

function Resolve-Forwards {
    param([string]$Name, [AllowNull()][string]$Value)
    $variables = @{}
    if ($null -ne $Value) { $variables[$Name] = $Value }
    $document = ConvertFrom-AerieValuesJson -Json (@{ variables = $variables; secrets = @{} } | ConvertTo-Json -Depth 4)
    return Resolve-AerieClusterConfigValues -Map $map -Values $document
}

function Assert-Accepted {
    param([string]$Name, [string]$Value, [string]$Message)
    $resolved = Resolve-Forwards $Name $Value
    Assert-Equal 0 @($resolved.Failures).Count "$Message ($(@($resolved.Failures) -join '; '))"
    Assert-Equal $Value $resolved.Values[$Name] "$Message - the value is carried through unchanged"
}

function Assert-Refused {
    param([string]$Name, [string]$Value, [string]$Message)
    $resolved = Resolve-Forwards $Name $Value
    Assert-Equal 1 @($resolved.Failures).Count $Message
    Assert-Match @($resolved.Failures)[0] "(?s)^$Name = .* doesn't look valid" "$Message - and says so"
}

$one = '{"namespaces":["team-a"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"team-a-logs"}'
$two = '{"namespaces":["team-b","team-c"],"host":"search.example.org","region":"eu-west-1","indexPrefix":"team-b-logs"}'

# --- LOG_FORWARDS: what is accepted -------------------------------------------------
$unset = Resolve-Forwards 'LOG_FORWARDS' $null
Assert-Equal 0 @($unset.Failures).Count 'unset is not a failure: the manifest falls back to []'
Assert-True (-not $unset.Values.Contains('LOG_FORWARDS')) 'unset carries no value, so the manifest default applies'
Assert-Accepted 'LOG_FORWARDS' '[]' 'the empty list, which sends nothing'
Assert-Accepted 'LOG_FORWARDS' "[$one]" 'one forward'
Assert-Accepted 'LOG_FORWARDS' "[$one,$two]" 'two forwards, one with two namespaces'
Assert-Accepted 'LOG_FORWARDS' '[{"namespaces":["a"],"host":"h","region":"us-gov-west-1","indexPrefix":"x"}]' 'a one-letter namespace, a bare host name and a gov region'

# --- LOG_FORWARDS: what is refused ----------------------------------------------------
Assert-Refused 'LOG_FORWARDS' "[$one,`n$two]" 'a value on two lines'
Assert-Refused 'LOG_FORWARDS' "[$one]`n[$two]" 'two arrays on two lines'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a"],"host":"logs.example.com","region":"us-east-1"}]' 'a missing key (indexPrefix)'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"p","port":443}]' 'an extra key'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a"],"host":"https://logs.example.com","region":"us-east-1","indexPrefix":"p"}]' 'a scheme on the host'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a"],"host":"logs.example.com:443","region":"us-east-1","indexPrefix":"p"}]' 'a port on the host'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["Team-A"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"p"}]' 'an upper-case namespace'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":[],"host":"logs.example.com","region":"us-east-1","indexPrefix":"p"}]' 'no namespace at all, which would match nothing'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a|team-b"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"p"}]' 'a namespace carrying a regex metacharacter'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a"],"host":"logs.example.com","region":"east","indexPrefix":"p"}]' 'a region that is not an AWS region'
Assert-Refused 'LOG_FORWARDS' '[{"namespaces":["team-a"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"Team A"}]' 'an index prefix with a space and a capital'
Assert-Refused 'LOG_FORWARDS' '[ {"namespaces":["team-a"],"host":"logs.example.com","region":"us-east-1","indexPrefix":"p"} ]' 'a spaced value, which is not the compact form'
Assert-Refused 'LOG_FORWARDS' $one 'an object with no array around it'
Assert-Refused 'LOG_FORWARDS' "[$one,]" 'a trailing comma'
Assert-Refused 'LOG_FORWARDS' '[{"host":"logs.example.com","namespaces":["team-a"],"region":"us-east-1","indexPrefix":"p"}]' 'the keys in another order, which the hint says is not accepted'

# --- LOG_FORWARD_SECRET -----------------------------------------------------------------
Assert-Equal 0 @((Resolve-Forwards 'LOG_FORWARD_SECRET' $null).Failures).Count 'an unset Secret name falls back to the manifest default'
Assert-Accepted 'LOG_FORWARD_SECRET' 'fluent-bit-log-forward' 'the default name'
Assert-Accepted 'LOG_FORWARD_SECRET' 'team-a.logs' 'a dotted DNS name'
Assert-Refused 'LOG_FORWARD_SECRET' 'Fluent_Bit' 'an upper-case name with an underscore'
Assert-Refused 'LOG_FORWARD_SECRET' '-leading' 'a name that starts with a hyphen'
Assert-Refused 'LOG_FORWARD_SECRET' 'observability/fluent-bit' 'a namespace in front of the name'

Write-Host 'The LOG_FORWARDS and LOG_FORWARD_SECRET patterns accept and refuse what they should.'
