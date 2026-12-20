<#
.SYNOPSIS
    Installs Tailscale on this host, starts it, and joins it to the hosts'
    tailnet as a subnet router - or does nothing at all when the installation
    supplied no way to.

.DESCRIPTION
    What the Provision 0 workflow's "Ensure Tailscale is installed and
    running" step calls, and what a host built by hand runs for the same
    result. The MSI itself is Install-RunnerDependencies.ps1's `Tailscale`
    dependency (pinned and hash-checked in scripts\versions.json); this script
    decides whether to install it, and what to tell it afterwards.

    Tailscale is optional: an installation with no account must still be able
    to build a node. `tailscale up` on a host that has not joined waits for
    someone to sign in at a web address, and nobody does here, so this goes on
    only when it can finish without a person. And an empty --advertise-routes
    on a joined host withdraws its route, so the routes are required whenever
    a key is set. With neither a key nor routes, and Tailscale not installed,
    nothing is installed and no sign-in is attempted.

    Idempotent: an installed, running, joined host is left as it is.

.PARAMETER AuthKey
    The Tailscale auth key. Used for the first sign-in only; see below.

.PARAMETER Routes
    The subnet routes to advertise, comma separated.

.PARAMETER Hostname
    The name this host registers under in the tailnet. Each host advertises
    the same route under its own hostname, for redundancy - Tailscale supports
    more than one subnet router for a given CIDR.

.EXAMPLE
    .\Connect-AerieTailscale.ps1 -AuthKey $key -Routes '192.0.2.0/24' -Hostname aerie-host1
#>
[CmdletBinding()]
param(
    [AllowNull()][AllowEmptyString()][string]$AuthKey,
    [AllowNull()][AllowEmptyString()][string]$Routes,
    [AllowNull()][AllowEmptyString()][string]$Hostname
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib\AerieRunnerDependencies.ps1')
. (Join-Path $PSScriptRoot '..\lib\AerieTailscale.ps1')

$tailscaleExe = 'C:\Program Files\Tailscale\tailscale.exe'

$installed = [bool](Get-Service -Name Tailscale -ErrorAction SilentlyContinue)
$gate = Get-AerieTailscaleGate -AuthKey $AuthKey -Routes $Routes -Installed $installed
if ($gate.Action -eq 'Skip') {
    Write-Host $gate.Message
    return
}
if ($gate.Action -eq 'Fail') { throw $gate.Message }

Install-AerieTailscale

Set-Service -Name Tailscale -StartupType Automatic
if ((Get-Service -Name Tailscale).Status -ne 'Running') {
    Start-Service -Name Tailscale
}

# `tailscale up` flags aren't cumulative - every call must restate
# the full desired flag set, or an omitted flag resets to default.
# --unattended must be restated too: TS_UNATTENDEDMODE=always at
# install time makes it a persistent non-default setting, and
# `tailscale up` refuses to run if any non-default flag goes
# unmentioned.
# --authkey is included only on first auth: re-passing it on every
# run is tempting for idempotency, but tailscaled unconditionally
# attempts to register with a supplied key even when a valid
# authenticated state already exists on disk
# (tailscale/tailscale#19501) - so a since-expired reusable key
# would break every run after its expiry, not just the one that
# actually needed it.
$status = & $tailscaleExe status --json | ConvertFrom-Json
$arguments = Get-AerieTailscaleUpArguments `
    -AuthKey $AuthKey `
    -Routes $Routes `
    -Hostname $Hostname `
    -BackendState $status.BackendState
if ($null -eq $arguments) {
    Write-Host 'Skipping tailscale up: this host has not joined a tailnet and TAILSCALE_AUTH_KEY is unset, so it cannot join without a person.'
    return
}
& $tailscaleExe up @arguments
if ($LASTEXITCODE -ne 0) { throw "tailscale up failed with exit code $LASTEXITCODE" }
