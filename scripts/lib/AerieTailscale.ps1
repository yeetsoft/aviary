<#
.SYNOPSIS
    Decides whether the Provision 0 Tailscale step can finish without a person,
    and what it passes to `tailscale up`.

.DESCRIPTION
    Dot-source this from the workflow step:

        . .\scripts\lib\AerieTailscale.ps1
        $gate = Get-AerieTailscaleGate -AuthKey $env:TAILSCALE_AUTH_KEY -Routes $env:TAILSCALE_ADVERTISE_ROUTES -Installed $installed

    `tailscale up` on a host that is not joined waits for someone to sign in at
    a web address. With no auth key nobody does, and the step runs out its
    time. And `tailscale up` with an empty --advertise-routes on a joined host
    withdraws its route. So the step calls `tailscale up` only when it can
    finish unattended, and says why when it does not.

    Plain functions over plain values, so the decision is tested without a
    Windows host (scripts/tests/AerieTailscale.test.ps1). They must run on
    Windows PowerShell 5.1, the step's shell, and on pwsh 7: no `??`, no
    ternary. Neither returns the key anywhere but in the --authkey= argument.
#>

function Test-AerieBlank {
    <# .SYNOPSIS $true for $null, an empty string or whitespace only. #>
    param([AllowNull()][AllowEmptyString()]$Value)
    return [string]::IsNullOrWhiteSpace([string]$Value)
}

function Get-AerieTailscaleGate {
    <#
    .SYNOPSIS
        Before the install: Proceed, Skip or Fail, and the line to say why.
    .OUTPUTS
        An object with Action ('Proceed', 'Skip' or 'Fail') and Message.
    #>
    param(
        [AllowNull()][AllowEmptyString()][string]$AuthKey,
        [AllowNull()][AllowEmptyString()][string]$Routes,
        [bool]$Installed
    )
    $noKey = Test-AerieBlank $AuthKey
    $noRoutes = Test-AerieBlank $Routes

    if ($noRoutes -and $noKey) {
        return [pscustomobject]@{
            Action  = 'Skip'
            Message = 'Skipping Tailscale: TAILSCALE_AUTH_KEY and TAILSCALE_ADVERTISE_ROUTES are both unset, so there is nothing to join or advertise.'
        }
    }
    if ($noRoutes) {
        return [pscustomobject]@{
            Action  = 'Fail'
            Message = 'TAILSCALE_AUTH_KEY is set but TAILSCALE_ADVERTISE_ROUTES is not. Set TAILSCALE_ADVERTISE_ROUTES to the LAN range to advertise: an empty value would withdraw the route of a host that has already joined.'
        }
    }
    if ($noKey -and -not $Installed) {
        return [pscustomobject]@{
            Action  = 'Skip'
            Message = 'Skipping Tailscale: TAILSCALE_AUTH_KEY is unset and Tailscale is not installed, so the host cannot join without a person.'
        }
    }
    return [pscustomobject]@{ Action = 'Proceed'; Message = '' }
}

function Get-AerieTailscaleUpArguments {
    <#
    .SYNOPSIS
        After the service is running and `tailscale status --json` is read: the
        arguments for `tailscale up`, or $null when the host is not joined and
        has no key to join with.
    .DESCRIPTION
        The flags are not cumulative: each call restates the whole set.
        --authkey is passed only when the host is not yet joined, because
        tailscaled tries to register with a supplied key even when valid state
        exists, so an expired reusable key would break every later run.
    #>
    param(
        [AllowNull()][AllowEmptyString()][string]$AuthKey,
        [Parameter(Mandatory)][string]$Routes,
        [Parameter(Mandatory)][string]$Hostname,
        [AllowNull()][AllowEmptyString()][string]$BackendState
    )
    $joined = ($BackendState -eq 'Running')
    if (-not $joined -and (Test-AerieBlank $AuthKey)) { return $null }

    $arguments = @()
    if (-not $joined) { $arguments += "--authkey=$AuthKey" }
    $arguments += "--advertise-routes=$Routes"
    $arguments += '--accept-routes=false'
    $arguments += "--hostname=$Hostname"
    $arguments += '--unattended'
    return , $arguments
}
