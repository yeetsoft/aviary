# The OpenSearch health check's failure detail, against invented _cat/indices
# and _cat/shards rows - no cluster, no SSH.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieOpenSearchHealth.ps1')

function New-Index { param($Name, $Health, $Rep = '1') [pscustomobject]@{ index = $Name; health = $Health; status = 'open'; pri = '1'; rep = $Rep } }
function New-Shard { param($Name, $Shard, $PriRep, $State, $Reason) [pscustomobject]@{ index = $Name; shard = $Shard; prirep = $PriRep; state = $State; 'unassigned.reason' = $Reason } }

# --- An index that reports a non-green health is named ---------------------
$indices = @((New-Index 'aerie-logs-a' 'green' '0'), (New-Index '.hidden-b' 'yellow' '1'))
$detail = Get-AerieOpenSearchHealthDetail -Status 'yellow' -Indices $indices -Shards @()
Assert-Equal 'yellow, not green - .hidden-b (yellow, rep=1)' $detail 'a yellow index is named with its health and replica count'

# --- A blank health is not skipped -----------------------------------------
$indices = @((New-Index 'aerie-logs-a' 'green' '0'), (New-Index 'aerie-logs-closed' '' '1'))
$detail = Get-AerieOpenSearchHealthDetail -Status 'yellow' -Indices $indices -Shards @()
Assert-Equal 'yellow, not green - aerie-logs-closed (closed or unreadable, rep=1)' $detail 'a closed index, which reports no health, is named rather than dropped'

# --- No unhealthy index: the unassigned shards are named -------------------
$indices = @((New-Index 'aerie-logs-a' 'green' '0'))
$shards = @(
    (New-Shard 'aerie-logs-a' '0' 'p' 'STARTED' ''),
    (New-Shard '.hist-1' '0' 'p' 'STARTED' ''),
    (New-Shard '.hist-1' '0' 'r' 'UNASSIGNED' 'INDEX_CREATED')
)
$detail = Get-AerieOpenSearchHealthDetail -Status 'yellow' -Indices $indices -Shards $shards
Assert-Match $detail '\.hist-1 shard 0 replica \(INDEX_CREATED\)' 'an unassigned replica is named with its index, shard, role and reason'
Assert-True ($detail -notmatch 'aerie-logs-a shard') 'a started shard is not listed'

$shards = @((New-Shard '.hist-1' '0' 'p' 'UNASSIGNED' ''))
$detail = Get-AerieOpenSearchHealthDetail -Status 'red' -Indices @() -Shards $shards
Assert-Match $detail '^red, not green' 'the cluster status leads the detail'
Assert-Match $detail '\.hist-1 shard 0 primary \(no reason given\)' 'a primary with no reason says so'

# --- Both lists empty: the fallback says the shard list was empty too ------
$detail = Get-AerieOpenSearchHealthDetail -Status 'yellow' -Indices @() -Shards @()
Assert-Match $detail 'shard list holds no unassigned shard' 'the fallback names the shard list as well as the index list'

# --- Rows with a property missing do not throw under strict mode -----------
$detail = Get-AerieOpenSearchHealthDetail -Status 'yellow' -Indices @([pscustomobject]@{ index = 'x' }) -Shards @()
Assert-Match $detail '^yellow, not green - x \(closed or unreadable, rep=\)' 'a row with no health or rep field reads as blank'

Complete-Test 'Get-AerieOpenSearchHealthDetail: names indices, then unassigned shards, then admits it found neither'
