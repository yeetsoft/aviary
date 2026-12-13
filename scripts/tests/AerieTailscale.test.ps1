# The decisions the Provision 0 Tailscale step makes before and after the
# install: whether it can finish without a person, and what it hands to
# `tailscale up`. Plain values in, no Windows host.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieTailscale.ps1')

# Invented values only.
$key = 'not-a-real-key'
$routes = '192.0.2.0/24'
$hostName = 'aerie-testhost'

# --- the gate ---------------------------------------------------------------------------
$gate = Get-AerieTailscaleGate -AuthKey '' -Routes '' -Installed $false
Assert-Equal 'Skip' $gate.Action 'no key and no routes skips'
Assert-Match $gate.Message 'TAILSCALE_AUTH_KEY' 'and names the key'
Assert-Match $gate.Message 'TAILSCALE_ADVERTISE_ROUTES' 'and the routes'
Complete-Test 'no key and no routes skips and names both values'

$gate = Get-AerieTailscaleGate -AuthKey $null -Routes $null -Installed $true
Assert-Equal 'Skip' $gate.Action 'null values skip even when Tailscale is installed'
Complete-Test 'no key and no routes skips on an installed host too'

$gate = Get-AerieTailscaleGate -AuthKey $key -Routes '' -Installed $false
Assert-Equal 'Fail' $gate.Action 'a key without routes fails'
Assert-Match $gate.Message 'TAILSCALE_ADVERTISE_ROUTES' 'and names the routes'
Assert-True ($gate.Message -notmatch [regex]::Escape($key)) 'and does not print the key'
Complete-Test 'a key without routes fails and names TAILSCALE_ADVERTISE_ROUTES'

$gate = Get-AerieTailscaleGate -AuthKey $key -Routes '' -Installed $true
Assert-Equal 'Fail' $gate.Action 'a key without routes fails on an installed host too'
Complete-Test 'a key without routes fails whether or not Tailscale is installed'

$gate = Get-AerieTailscaleGate -AuthKey '' -Routes $routes -Installed $false
Assert-Equal 'Skip' $gate.Action 'routes without a key skip when not installed'
Assert-Match $gate.Message 'TAILSCALE_AUTH_KEY' 'and name the key'
Complete-Test 'routes without a key skip a host with no Tailscale'

$gate = Get-AerieTailscaleGate -AuthKey '' -Routes $routes -Installed $true
Assert-Equal 'Proceed' $gate.Action 'routes without a key go on when installed'
Complete-Test 'routes without a key go on where Tailscale is installed'

$gate = Get-AerieTailscaleGate -AuthKey $key -Routes $routes -Installed $false
Assert-Equal 'Proceed' $gate.Action 'key and routes proceed when not installed'
$gate = Get-AerieTailscaleGate -AuthKey $key -Routes $routes -Installed $true
Assert-Equal 'Proceed' $gate.Action 'key and routes proceed when installed'
Complete-Test 'key and routes proceed'

$gate = Get-AerieTailscaleGate -AuthKey "  `t" -Routes ' ' -Installed $false
Assert-Equal 'Skip' $gate.Action 'whitespace-only values count as blank'
$gate = Get-AerieTailscaleGate -AuthKey $key -Routes "`n " -Installed $false
Assert-Equal 'Fail' $gate.Action 'whitespace-only routes count as blank beside a key'
Complete-Test 'whitespace-only values count as blank'

# --- the arguments to `tailscale up` ----------------------------------------------------
$tail = @("--advertise-routes=$routes", '--accept-routes=false', "--hostname=$hostName", '--unattended')

$joined = Get-AerieTailscaleUpArguments -AuthKey $key -Routes $routes -Hostname $hostName -BackendState 'Running'
Assert-Equal ($tail -join ' ') ($joined -join ' ') 'a joined host gets the four flags in order'
Assert-True (-not ($joined -like '--authkey*')) 'and no --authkey, even with a key set'
Complete-Test 'a joined host gets no --authkey'

$joinedNoKey = Get-AerieTailscaleUpArguments -AuthKey '' -Routes $routes -Hostname $hostName -BackendState 'Running'
Assert-Equal ($tail -join ' ') ($joinedNoKey -join ' ') 'a joined host needs no key'
Complete-Test 'a joined host with no key still gets its flags'

$fresh = Get-AerieTailscaleUpArguments -AuthKey $key -Routes $routes -Hostname $hostName -BackendState 'NeedsLogin'
Assert-Equal "--authkey=$key" $fresh[0] 'a host not yet joined gets --authkey first'
Assert-Equal ($tail -join ' ') ($fresh[1..($fresh.Count - 1)] -join ' ') 'and the rest is what a joined host gets'
Complete-Test 'a host not yet joined gets --authkey first, then the same flags'

$none = Get-AerieTailscaleUpArguments -AuthKey '' -Routes $routes -Hostname $hostName -BackendState 'NeedsLogin'
Assert-True ($null -eq $none) 'not joined and no key gives $null'
$none = Get-AerieTailscaleUpArguments -AuthKey ' ' -Routes $routes -Hostname $hostName -BackendState $null
Assert-True ($null -eq $none) 'and so does a blank key with no state'
Complete-Test 'a host that is not joined and has no key gets no arguments'
