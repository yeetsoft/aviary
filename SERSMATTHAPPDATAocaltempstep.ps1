$ErrorActionPreference = "Stop"
$tailscaleExe = "C:\Program Files\Tailscale\tailscale.exe"

. .\scripts\lib\AerieTailscale.ps1

# Tailscale is optional: an installation with no account must still
# be able to build a node. `tailscale up` on a host that has not
# joined waits for someone to sign in at a web address, and nobody
# does here, so the step goes on only when it can finish without a
# person. And an empty --advertise-routes on a joined host withdraws
# its route, so the routes are required whenever a key is set.
$gate = Get-AerieTailscaleGate `
  -AuthKey $env:TAILSCALE_AUTH_KEY `
  -Routes $env:TAILSCALE_ADVERTISE_ROUTES `
  -Installed ([bool](Get-Service -Name Tailscale -ErrorAction SilentlyContinue))
if ($gate.Action -eq 'Skip') {
  Write-Host $gate.Message
  exit 0
}
if ($gate.Action -eq 'Fail') { throw $gate.Message }

if (-not (Get-Service -Name Tailscale -ErrorAction SilentlyContinue)) {
  $version = "1.98.10"
  $msiPath = Join-Path $env:TEMP "tailscale-setup-$version-amd64.msi"
  $logPath = Join-Path $env:TEMP "tailscale-install.log"
  $msiUrl = "https://pkgs.tailscale.com/stable/tailscale-setup-$version-amd64.msi"
  Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath
  # TS_UNATTENDEDMODE keeps tailscaled running with nobody logged
  # into the console - this host never has an interactive desktop
  # session. TS_NOLAUNCH skips starting the GUI client post-install,
  # which has nothing to attach to under the runner service account.
  $proc = Start-Process msiexec.exe -ArgumentList "/i `"$msiPath`" TS_UNATTENDEDMODE=always TS_NOLAUNCH=1 /qn /L*V `"$logPath`"" -Wait -PassThru
  if ($proc.ExitCode -ne 0) {
    Get-Content $logPath -Tail 40 -ErrorAction SilentlyContinue | Write-Output
    throw "Tailscale install failed with exit code $($proc.ExitCode)"
  }
  Remove-Item $msiPath -ErrorAction SilentlyContinue
  Remove-Item $logPath -ErrorAction SilentlyContinue
}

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
  -AuthKey $env:TAILSCALE_AUTH_KEY `
  -Routes $env:TAILSCALE_ADVERTISE_ROUTES `
  -Hostname $env:TAILSCALE_HOSTNAME `
  -BackendState $status.BackendState
if ($null -eq $arguments) {
  Write-Host "Skipping tailscale up: this host has not joined a tailnet and TAILSCALE_AUTH_KEY is unset, so it cannot join without a person."
  exit 0
}
& $tailscaleExe up @arguments
if ($LASTEXITCODE -ne 0) { throw "tailscale up failed with exit code $LASTEXITCODE" }

