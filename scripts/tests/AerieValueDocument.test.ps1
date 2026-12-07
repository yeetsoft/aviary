# The values document: how a key is found in it, what a missing one says, and
# that the two provisioning workflows no longer name keys by hand.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieOperatorMaps.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieValueDocument.ps1')

$fixtures = Join-Path $PSScriptRoot '../fixtures/script-tests'
$platformConfig = Join-Path $fixtures 'platform/cluster-config.json'
$platformParameters = Join-Path $fixtures 'platform/parameters.json'
$houseDirectory = Join-Path $fixtures 'house'
$workflows = Join-Path $PSScriptRoot '../../.github/workflows'

function ConvertTo-Document {
    param([hashtable]$Variables = @{}, [hashtable]$Secrets = @{})
    return ConvertFrom-AerieValuesJson -Json (@{ variables = $Variables; secrets = $Secrets } | ConvertTo-Json -Depth 4)
}

# The map a house installation has: the platform's one key and the house's two.
$map = Get-AerieClusterConfigMap -Path $platformConfig -HouseDirectory $houseDirectory

# --- a house key resolves from the document -----------------------------------
# The house key's repository name is not its key name: GADGET_COLOR is read from
# GADGET_COLOUR_SETTING, which is what githubSource is for.
$document = ConvertTo-Document -Variables @{ WIDGET_DOMAIN = 'Alpha'; GADGET_COLOUR_SETTING = 'teal'; SPROCKET_COUNT = '4' }
$resolved = Resolve-AerieClusterConfigValues -Map $map -Values $document
Assert-Equal 0 $resolved.Failures.Count 'a document holding every key resolves with no failure'
Assert-Equal 'alpha' $resolved.Values['WIDGET_DOMAIN'] 'a platform key resolves, and normalize folds it'
Assert-Equal 'teal' $resolved.Values['GADGET_COLOR'] 'a house key resolves by its githubSource, not its key name'
Assert-Equal '4' $resolved.Values['SPROCKET_COUNT'] 'a house key with no githubSource resolves by its env name'
Assert-Equal 'WIDGET_DOMAIN,GADGET_COLOR,SPROCKET_COUNT' ($resolved.Values.Keys -join ',') 'values come out in the map''s order'
Complete-Test 'a house key resolves from the document'

# --- a missing key is named -----------------------------------------------------
$short = ConvertTo-Document -Variables @{ WIDGET_DOMAIN = 'alpha' }
$resolved = Resolve-AerieClusterConfigValues -Map $map -Values $short
Assert-Equal 1 $resolved.Failures.Count 'one required key missing is one failure'
Assert-Match $resolved.Failures[0] '^GADGET_COLOR is not set\.' 'the failure names the key'
Assert-Match $resolved.Failures[0] 'GADGET_COLOUR_SETTING' 'the failure names the repository variable to set'
Assert-True (-not $resolved.Values.Contains('GADGET_COLOR')) 'an unset key is not in the resolved values'
Assert-True (-not $resolved.Values.Contains('SPROCKET_COUNT')) 'an optional key left unset is neither a failure nor a value'
Complete-Test 'a missing key is named'

# --- a value on the wrong tab is named in the failure ----------------------------
$wrong = ConvertTo-Document -Variables @{ GADGET_COLOUR_SETTING = 'teal' } -Secrets @{ WIDGET_DOMAIN = 'alpha' }
$resolved = Resolve-AerieClusterConfigValues -Map $map -Values $wrong
Assert-Equal 1 $resolved.Failures.Count 'a key found only in the other table is a failure'
Assert-Match $resolved.Failures[0] 'WIDGET_DOMAIN is not set' 'the failure names the key'
Assert-Match $resolved.Failures[0] 'set as a repository secret on the Secrets tab instead' 'the failure says the key is on the other tab'
Assert-Match $resolved.Failures[0] 'put it on the Variables tab' 'the failure says where to put it'
Complete-Test 'the wrong tab is named'

# --- case is not significant in a name; blank is unset ------------------------------
$lower = ConvertTo-Document -Variables @{ widget_domain = 'alpha'; gadget_colour_setting = 'teal'; SPROCKET_COUNT = '   ' }
$resolved = Resolve-AerieClusterConfigValues -Map $map -Values $lower
Assert-Equal 0 $resolved.Failures.Count 'names are looked up case-insensitively'
Assert-True (-not $resolved.Values.Contains('SPROCKET_COUNT')) 'a blank value is an unset one'
$blankRequired = ConvertTo-Document -Variables @{ WIDGET_DOMAIN = ''; GADGET_COLOUR_SETTING = 'teal' }
Assert-Match (Resolve-AerieClusterConfigValues -Map $map -Values $blankRequired).Failures[0] '^WIDGET_DOMAIN is not set' 'a blank required value is a failure, not an empty ConfigMap entry'
$badShape = ConvertTo-Document -Variables @{ WIDGET_DOMAIN = 'alpha'; GADGET_COLOUR_SETTING = 'Teal' }
Assert-Match (Resolve-AerieClusterConfigValues -Map $map -Values $badShape).Failures[0] 'GADGET_COLOR = ''Teal'' doesn''t look valid' 'a value is still checked against its pattern, case-sensitively'
Complete-Test 'case and blanks'

# --- no document: the environment, by each key's env name -----------------------------
$names = 'WIDGET_DOMAIN', 'GADGET_COLOR', 'SPROCKET_COUNT'
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
try {
    [Environment]::SetEnvironmentVariable('WIDGET_DOMAIN', 'Alpha')
    [Environment]::SetEnvironmentVariable('GADGET_COLOR', 'teal')
    [Environment]::SetEnvironmentVariable('SPROCKET_COUNT', $null)
    $resolved = Resolve-AerieClusterConfigValues -Map $map -Values $null
    Assert-Equal 0 $resolved.Failures.Count 'with no document, the environment supplies the values'
    Assert-Equal 'teal' $resolved.Values['GADGET_COLOR'] 'with no document, a key is read from its env name, not its githubSource'

    # Given a document, the environment is not consulted - a stray variable on a
    # runner must not stand in for a value the caller never set.
    $resolved = Resolve-AerieClusterConfigValues -Map $map -Values (ConvertTo-Document -Variables @{ WIDGET_DOMAIN = 'alpha' })
    Assert-Match ($resolved.Failures -join "`n") 'GADGET_COLOR is not set' 'with a document, an environment variable does not fill a gap in it'
}
finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
}
Complete-Test 'the environment path is unchanged when there is no document'

# --- a parameter map's entries, as Sync-AerieSecrets looks them up ------------------------
$parameters = Get-AerieParameterMap -Path $platformParameters -HouseDirectory $houseDirectory
$gamma = $parameters.parameters | Where-Object { $_.key -eq 'house/gamma-key' }
$delta = $parameters.parameters | Where-Object { $_.key -eq 'house/delta-id' }
$alpha = $parameters.parameters | Where-Object { $_.key -eq 'core/alpha-key' }
$both = ConvertTo-Document -Variables @{ DELTA_ID = 'd-1' } -Secrets @{ GAMMA_KEY_SOURCE = 'g-secret'; ALPHA_KEY = 'a-secret' }
Assert-Equal 'g-secret' (Get-AerieEntryValue -Values $both -Entry $gamma).Value 'a secret parameter resolves from the secrets table by its githubSource'
Assert-Equal 'd-1' (Get-AerieEntryValue -Values $both -Entry $delta).Value 'a variable parameter resolves from the variables table'
$swapped = ConvertTo-Document -Variables @{ ALPHA_KEY = 'a-secret' }
$found = Get-AerieEntryValue -Values $swapped -Entry $alpha
Assert-True ($null -eq $found.Value) 'a secret parameter set as a variable is not used'
Assert-Equal 'variable' $found.FoundIn 'and the lookup says it is on the other tab'
Assert-Match (Get-AerieTabHint -Name $found.Name -Kind $found.Kind -FoundIn $found.FoundIn) 'ALPHA_KEY. is set as a repository variable on the Variables tab instead' 'the hint a parameter failure carries names the other tab'
# The names Sync-AerieSecrets reads outside the map.
$outside = ConvertTo-Document -Variables @{ SSM_AWS_ACCESS_KEY_ID = 'id'; AWS_REGION = 'zone-1' } -Secrets @{ SSM_AWS_SECRET_ACCESS_KEY = 'shh' }
Assert-Equal 'id' (Get-AerieSourcedValue -Values $outside -Name 'SSM_AWS_ACCESS_KEY_ID' -Kind 'variable').Value 'the seed writer''s key id is a variable'
Assert-Equal 'shh' (Get-AerieSourcedValue -Values $outside -Name 'SSM_AWS_SECRET_ACCESS_KEY' -Kind 'secret').Value 'the seed writer''s secret is a secret'
Assert-Equal 'zone-1' (Get-AerieSourcedValue -Values $outside -Name 'AWS_REGION' -Kind 'variable').Value 'the region is a variable'
Complete-Test 'parameter entries resolve by githubSource and githubKind'

# --- the document itself ----------------------------------------------------------------------
Assert-Throws { ConvertFrom-AerieValuesJson -Json '' } 'is empty' 'an empty document is refused'
Assert-Throws { ConvertFrom-AerieValuesJson -Json '{not json' } 'not valid JSON' 'a malformed document is refused, without echoing it'
Assert-Throws { ConvertFrom-AerieValuesJson -Json '{"variables":{},"secrets":{},"extras":{}}' } 'unknown member: extras' 'an unknown top-level member is refused'
Assert-Throws { ConvertFrom-AerieValuesJson -Json '{"variables":["a"]}' } '''variables'' must be a JSON object' 'a table that is not an object is refused'
$onlyVariables = ConvertFrom-AerieValuesJson -Json '{"variables":{"A":"1"}}'
Assert-Equal 0 $onlyVariables.Secrets.Count 'a document with no secrets member has an empty secrets table'
Complete-Test 'the document is validated'

# --- the workflows hand the document over and name no key -----------------------------------
function Get-WorkflowCode {
    # The workflow without its comment lines: the header prose may say `vars.`,
    # the code may not.
    param([string]$Name)
    $lines = Get-Content -Path (Join-Path $workflows $Name)
    return ($lines | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
}

$provision4 = Get-WorkflowCode 'provision-4-cluster-config.yml'
Assert-True ($provision4 -notmatch '\bvars\.') 'provision-4 has no per-key vars. reference'
Assert-Match $provision4 'AERIE_VALUES_JSON: \$\{\{ format\(.\{\{"variables":\{0\}\}\}., toJSON\(vars\)\) \}\}' 'provision-4 hands the caller''s variables over as one document'
Assert-Match $provision4 '\$params\.ValuesJson = \$env:AERIE_VALUES_JSON' 'provision-4 passes the document as -ValuesJson'
$provision4Env = [regex]::Matches($provision4, '(?m)^          [A-Z][A-Z0-9_]*:') | ForEach-Object { $_.Value.Trim() }
Assert-Equal 'IP_ADDRESS:,PREFLIGHT_ONLY:,VALUES_FROM_CALLER:,AERIE_VALUES_JSON:,NODE_SSH_PRIVATE_KEY:' ($provision4Env -join ',') 'provision-4''s step env holds the document, its own inputs and the value-file switch, no per-key line'

$provision2 = Get-WorkflowCode 'provision-2-seed-secrets.yml'
Assert-True ($provision2 -notmatch '\bvars\.') 'provision-2 has no per-key vars. reference'
$secretReferences = @([regex]::Matches($provision2, '\bsecrets\.[A-Z0-9_]+') | ForEach-Object { $_.Value } | Sort-Object -Unique)
Assert-Equal 'secrets.INSTALLATION_SECRETS_JSON,secrets.NODE_SSH_PRIVATE_KEY' ($secretReferences -join ',') 'provision-2 names two secrets by hand: the installation''s own document and the node''s SSH key'
Assert-Match $provision2 '\$params\.InstallationSecretsJson = \$env:INSTALLATION_SECRETS_JSON' 'provision-2 passes the installation secrets as -InstallationSecretsJson'
Assert-Match $provision2 'AERIE_VALUES_JSON: \$\{\{ format\(.\{\{"variables":\{0\},"secrets":\{1\}\}\}., toJSON\(vars\), toJSON\(secrets\)\) \}\}' 'provision-2 hands the caller''s variables and secrets over as one document'
Assert-Match $provision2 '\$params\.ValuesJson = \$env:AERIE_VALUES_JSON' 'provision-2 passes the document as -ValuesJson'
Assert-True ($provision2 -notmatch '\$tab\b' -and $provision2 -notmatch '\$names\b') 'provision-2 has no tab-name guard of its own: the script''s preflight names the tab'
Complete-Test 'the workflows name no key'
