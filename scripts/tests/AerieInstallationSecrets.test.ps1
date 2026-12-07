# An installation's own secrets: how they merge into the values document, that
# every one is masked before anything else is written, and that a bad document
# never shows its text. Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieOperatorMaps.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieValueDocument.ps1')

$fixtures = Join-Path $PSScriptRoot '../fixtures/script-tests'
$platformParameters = Join-Path $fixtures 'platform/parameters.json'
$houseDirectory = Join-Path $fixtures 'house'
$syncScript = Join-Path $PSScriptRoot '../secrets/Sync-AerieSecrets.ps1'

function ConvertTo-Document {
    param([hashtable]$Variables = @{}, [hashtable]$Secrets = @{})
    return ConvertFrom-AerieValuesJson -Json (@{ variables = $Variables; secrets = $Secrets } | ConvertTo-Json -Depth 4)
}

$parameters = Get-AerieParameterMap -Path $platformParameters -HouseDirectory $houseDirectory
$gamma = $parameters.parameters | Where-Object { $_.key -eq 'house/gamma-key' }

# --- the merge ----------------------------------------------------------------------------------
# GAMMA_KEY_SOURCE is a name only the house has: the platform's maps never list it.
$document = ConvertTo-Document -Secrets @{ ALPHA_KEY = 'a-named' }
Assert-True ($null -eq (Get-AerieEntryValue -Values $document -Entry $gamma).Value) 'before the merge, a house secret is not found'
$own = ConvertFrom-AerieInstallationSecrets -Json '{"GAMMA_KEY_SOURCE":"g-from-document","ALPHA_KEY":"a-from-document"}'
Add-AerieInstallationSecrets -Values $document -Secrets $own
Assert-Equal 'g-from-document' (Get-AerieEntryValue -Values $document -Entry $gamma).Value 'a name only the document has resolves through the entry'
Assert-Equal 'a-named' $document.Secrets['ALPHA_KEY'] 'a secret passed by name wins a collision'

$document = ConvertTo-Document -Secrets @{ gamma_key_source = 'g-named' }
Add-AerieInstallationSecrets -Values $document -Secrets (ConvertFrom-AerieInstallationSecrets -Json '{"GAMMA_KEY_SOURCE":"g-from-document"}')
Assert-Equal 'g-named' (Get-AerieEntryValue -Values $document -Entry $gamma).Value 'the named secret wins a collision that differs only in case'
Assert-Equal 1 $document.Secrets.Count 'and the document adds no second spelling of the name'

$parsed = ConvertFrom-AerieInstallationSecrets -Json '{"KEPT":"v","BLANK":"   ","NOTHING":null,"COUNT":7}'
Assert-Equal 'COUNT,KEPT' (($parsed.Keys | Sort-Object) -join ',') 'a blank or null value is dropped'
Assert-Equal '7' $parsed['COUNT'] 'a scalar that is not text is read as text'
Assert-Equal 0 (ConvertFrom-AerieInstallationSecrets -Json '{}').Count 'an empty object is no secrets'
Complete-Test 'the document merges under the named secrets'

# --- masking --------------------------------------------------------------------------------------
$values = @(
    'plain-value-one',
    "alpha-one`nbeta-two",
    "gamma-three`r`ndelta-four",
    '50%25off-then-%0A-text',
    'say "quoted" here',
    'back\slash\n-end'
)
$commands = @(Get-AerieMaskCommands -Values $values)
Assert-Equal $values.Count $commands.Count 'one command per value'
foreach ($command in $commands) {
    Assert-True ($command.StartsWith('::add-mask::')) "every line is an add-mask command: $($command.Substring(0, [Math]::Min(12, $command.Length)))"
    Assert-True ($command -notmatch '[\r\n]') 'each command is one line, however many lines its value has'
}

# What the runner does with the command: unescape, then mask the whole value and each line of it.
function ConvertFrom-MaskCommand {
    param([string]$Command)
    return $Command.Substring('::add-mask::'.Length).Replace('%0D', "`r").Replace('%0A', "`n").Replace('%25', '%')
}
for ($i = 0; $i -lt $values.Count; $i++) {
    Assert-Equal $values[$i] (ConvertFrom-MaskCommand $commands[$i]) "command $i decodes to its value"
}

$masked = New-Object Collections.Generic.List[string]
foreach ($command in $commands) {
    $decoded = ConvertFrom-MaskCommand $command
    $masked.Add($decoded)
    foreach ($line in ($decoded -split "`r?`n")) {
        if (-not [string]::IsNullOrWhiteSpace($line)) { $masked.Add($line.Trim()) }
    }
}
$log = New-Object Collections.Generic.List[string]
foreach ($value in $values) {
    $log.Add("value: $value")
    foreach ($line in ($value -split "`r?`n")) { $log.Add("line: $line") }
}
$text = $log -join "`n"
foreach ($secret in ($masked | Sort-Object -Property Length -Descending)) { $text = $text.Replace($secret, '***') }
foreach ($secret in $masked) {
    Assert-True (-not $text.Contains($secret)) "the stand-in masker leaves none of the values or their lines in the log: $($secret.Length) characters"
}
Assert-Equal 0 @(Get-AerieMaskCommands -Values @()).Count 'no values, no commands'
Complete-Test 'every value is masked, whole and by line'

# --- order: masked before the map is read ----------------------------------------------------
$source = Get-Content -Raw -Path $syncScript
$maskAt = $source.IndexOf('Get-AerieMaskCommands -Values')
$mapAt = $source.IndexOf('Get-AerieParameterMap -Path')
Assert-True ($maskAt -ge 0 -and $mapAt -ge 0) 'the script calls both'
Assert-True ($maskAt -lt $mapAt) 'the script masks the installation secrets before it reads the parameter map'
$failuresAt = $source.IndexOf('$failures = New-Object')
Assert-True ($failuresAt -ge 0 -and $failuresAt -lt $maskAt) 'and after the failures list exists, so a parse failure is reported with the rest'
Complete-Test 'masking comes first'

# --- a bad document does not show its text --------------------------------------------------------
$sentinel = 'SENTINEL-not-a-real-value'
$broken = "{`"X`": `"$sentinel"
foreach ($parse in @(
        @{ Name = 'installation secrets'; Block = { ConvertFrom-AerieInstallationSecrets -Json $broken } },
        @{ Name = 'values document'; Block = { ConvertFrom-AerieValuesJson -Json $broken } })) {
    $thrown = $null
    try { & $parse.Block | Out-Null } catch { $thrown = $_.Exception.Message }
    Assert-True ($null -ne $thrown) "a malformed $($parse.Name) is refused"
    Assert-Match $thrown 'not valid JSON' "the $($parse.Name) message says what is wrong"
    Assert-True (-not $thrown.Contains($sentinel)) "the $($parse.Name) message does not echo the text"
    Assert-True (-not $thrown.Contains('SENTINEL')) "nor any part of it"
}
$thrown = $null
try { ConvertFrom-AerieInstallationSecrets -Json "{`"outer`": {`"inner`": `"$sentinel`"}}" | Out-Null } catch { $thrown = $_.Exception.Message }
Assert-Match $thrown "member 'outer'" 'a nested member is named'
Assert-True (-not $thrown.Contains($sentinel)) 'and only the member, not what is in it'
$thrown = $null
try { ConvertFrom-AerieInstallationSecrets -Json "{`"list`": [`"$sentinel`"]}" | Out-Null } catch { $thrown = $_.Exception.Message }
Assert-Match $thrown "member 'list'" 'an array member is named'
Assert-True (-not $thrown.Contains($sentinel)) 'and not its contents'
Assert-Throws { ConvertFrom-AerieInstallationSecrets -Json '' } 'is empty' 'an empty document is refused'
Assert-Throws { ConvertFrom-AerieInstallationSecrets -Json '["a"]' } 'must be a JSON object' 'a document that is not an object is refused'
Complete-Test 'a bad document never echoes its text'
