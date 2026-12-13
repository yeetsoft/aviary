# Runner dependencies

The tooling every Aviary workflow expects to find on the self-hosted Windows
runner, installed by the pipeline itself rather than by hand.

Two groups, for two reasons. The provisioning workflows have always needed the
AWS CLI and an SSH client here. The build toolchain — pwsh, kubectl, helm, jq,
gh, the Android SDK — is for a build workflow an installation runs on these
runners. GitHub's `ubuntu-latest` comes with all of it preinstalled. Nothing on
a Windows runner is preinstalled, so it is installed here.

| File | What |
|---|---|
| [`Set-RunnerExecutionPolicy.ps1`](Set-RunnerExecutionPolicy.ps1) | Runs **before** the entry point, and is the reason it can run at all. Raises the runner account's execution policy if a `shell: powershell` step would otherwise be refused. |
| [`Test-HostReadiness.ps1`](Test-HostReadiness.ps1) | Tells a newcomer what is left to do before a fresh computer can build a node. One self-contained file; changes nothing. See [Checking a host before you start](#checking-a-host-before-you-start). |
| [`Install-RunnerDependencies.ps1`](Install-RunnerDependencies.ps1) | Entry point. Ensures the named dependencies, or all of them. |
| [`lib/AerieRunnerDependencies.ps1`](lib/AerieRunnerDependencies.ps1) | The shared functions — resolve, and install. Dot-sourced by the entry point *and* by the provisioning scripts that need to find a tool without installing it. |

## The step before this step

`Install-RunnerDependencies.ps1` is run as a `shell: powershell` step, and
GitHub Actions implements that by writing the step body to a temp `.ps1` and
dot-sourcing it. Under an execution policy of `Restricted` — the Windows
**client** default — that dot-source is refused before a single line runs:

```text
File ...\_temp\<guid>.ps1 cannot be loaded because running scripts is
disabled on this system.
```

Which is why the `Set-ExecutionPolicy -Scope Process` at the top of every step
in this repository does not help: it is inside the file that will not load.
Windows Server defaults to `RemoteSigned`, so the first three hosts never met
it; the fourth is somebody's desktop and met it on its first dispatch.

The fix is a composite action, [`.github/actions/ensure-powershell`](../../.github/actions/ensure-powershell/action.yml),
placed immediately after `actions/checkout` in every workflow that has a
`shell: powershell` step on a self-hosted runner:

```yaml
      - name: Ensure PowerShell can run repository scripts
        uses: ./.github/actions/ensure-powershell
```

`shell: cmd` is the whole trick — cmd is not subject to PowerShell's execution
policy, so it can launch a PowerShell told to ignore it for one process, which
is enough to run `Set-RunnerExecutionPolicy.ps1` and fix the policy properly.
That script raises **CurrentUser** to **RemoteSigned**: enough, because
CurrentUser outranks LocalMachine; and narrow, because the machine most likely
to need it belongs to a person whose own shell should not be reconfigured
because a build agent lives there.

## Why this exists

A prerequisite that lives only in a README is wrong on the next machine. Every
provisioning workflow now runs this as its first step after checkout, so a
runner converges on what it needs by being used:

```yaml
      - name: Ensure runner dependencies
        shell: powershell
        run: |
          $ErrorActionPreference = 'Stop'
          Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
          & .\scripts\runner\Install-RunnerDependencies.ps1 -Dependency AwsCli, OpenSshClient
```

Each workflow names only what its own jobs use, so a k3s install doesn't fail
on a host that has no reason to hold AWS credentials, and a container build
doesn't drag in an Android SDK.

`HyperV` is the one dependency that is mostly a *check*, in the same spirit as
`Docker`. Every script under [`scripts/hyperv/`](../hyperv/README.md) carries
`#Requires -Modules Hyper-V`, which is evaluated before that script's own
preflight — so a host without the module fails with a message that names the
missing module and offers nothing else, after the workflow has already read
every input. This turns that into a sentence with a command in it. It enables
the management-tools feature, which needs no restart; it will **not** enable
the hypervisor itself, which does, because a workflow that reboots somebody's
desktop is a worse failure than the one it was fixing.

Note `shell: powershell`. A build workflow an installation runs on these
runners may set a workflow-level `defaults.run.shell: bash`, because a Windows
runner defaults to PowerShell and its other `run:` blocks are bash. This step
overrides it back: it is the step that installs the toolchain, so it is the one
step that can't assume one.

Two things a job doing this must also get right:

- **`sparse-checkout` must include `scripts`.** The entry point dot-sources
  `scripts/lib/AerieVersions.ps1` and reads `scripts/versions.json`; a sparse
  checkout that omits them fails with a missing-file error that reads like a
  bug in this script.
- **Order matters for `AndroidSdk`** — after `actions/setup-java`, per above.

Idempotent and quick when there's nothing to do: a present, current tool is
resolved and reported, never reinstalled.

## What it installs

| Dependency | What | Pinned? |
|---|---|---|
| `AwsCli` | AWS CLI v2, from the version-specific MSI. Needed by [`Sync-AerieSecrets.ps1`](../secrets/Sync-AerieSecrets.ps1) to write the SSM parameter tree. | Yes — `awsCli` in [`scripts/versions.json`](../versions.json), URL *and* SHA256, verified before the MSI runs. |
| `OpenSshClient` | The `OpenSSH.Client` Windows optional feature (`ssh.exe`, `ssh-keygen.exe`). Every provisioning script reaches the nodes over SSH. | No — it's an OS feature, so the build is whatever the host's Windows ships. There is nothing to download and nothing honest to pin. |
| `GitBash` | **Checked, never installed.** Verifies Git for Windows is present and puts its `bash.exe` ahead of WSL's on `PATH` for the rest of the job. | n/a — see below. |
| `PowerShell7` | `pwsh`, from the version-specific MSI. A build workflow an installation runs on these runners can run [`New-ExternalSecrets.ps1`](../secrets/New-ExternalSecrets.ps1) with it. Installs *beside* Windows PowerShell 5.1, which the provisioning scripts still target. | Yes — `powerShell`, URL and SHA256 (Microsoft's own, from the release's `hashes.sha256`). |
| `Kubectl` | `kubectl.exe`, which carries kustomize. A build workflow an installation runs on these runners can build kustomizations with it. | Yes — `kubectl`, URL and SHA256 (Kubernetes' own). Held to the same minor as the `k3s` pin; bump the two together. |
| `Helm` | `helm.exe`. For a workflow that lints a Helm chart. | Yes — `helm`, URL and SHA256 (Helm's own). Held on the v3 line deliberately — see the note in `versions.json`. |
| `Jq` | `jq.exe`. Used by the [`detect-image-changes`](../../.github/actions/detect-image-changes) and [`wait-for-ci`](../../.github/actions/wait-for-ci) composite actions. A bash script run outside a workflow fetches the same pinned jq for itself through [`require-jq.sh`](../lib/require-jq.sh). | Yes — `jq`, URL and SHA256 (jq's own). |
| `GitHubCli` | `gh.exe`. [`wait-for-ci`](../../.github/actions/wait-for-ci) polls the Actions API with it, which is the gate an image push can wait on. | Yes — `githubCli`, URL and SHA256 (the cli project's own). |
| `AndroidSdk` | Google's command-line tools, then `platform-tools`, `platforms;android-34` and `build-tools;34.0.0` fetched by `sdkmanager`. For a workflow that builds an Android app; the pins follow that app's `compileSdk`. | The bootstrap zip, yes — `androidSdk`, URL and SHA256. The packages `sdkmanager` then downloads are verified by `sdkmanager` against Google's own manifest, which is the only integrity story on offer for them. |
| `WindowsExporter` | The Prometheus exporter for a Hyper-V host's own metrics, from the version-specific MSI. Also converges the service (automatic, running) and the `aerie-windows-exporter` firewall rule (TCP 9182, local subnet), so a host built by hand matches a workflow-built one. | Yes — `windowsExporter`, URL and SHA256 (the project's own `sha256sums.txt`), verified before the MSI runs. A host that already has the service is not reinstalled. |
| `Tailscale` | The Tailscale MSI, installed with unattended mode and no GUI launch. **Install only:** joining a tailnet, and deciding not to when no auth key or routes are set, is [`Connect-AerieTailscale.ps1`](Connect-AerieTailscale.ps1), not this entry point. | Yes — `tailscale`, URL and SHA256 (Tailscale's own `.sha256` beside the installer), verified before the MSI runs. A host that already has the service is not reinstalled. |
| `Docker` | **Checked, never installed.** Verifies `docker.exe` exists, the daemon answers, and it is in *Linux*-container mode. | n/a — see below. |

`AndroidSdk`, `WindowsExporter` and `Tailscale` are left out of the default set.
`AndroidSdk` is ~700MB, and only a workflow that builds an Android app wants it.
The other two belong on a Hyper-V host, not on every runner. Ask for each by
name.
It also has an ordering requirement the others don't — `sdkmanager` is a Java program, so
`actions/setup-java` has to run *before* it.

## The WSL bash trap

A build workflow an installation runs on these runners may set a
workflow-level `defaults.run.shell: bash`, and the runner resolves that shell
from `PATH` — per step, not once per job.

On a Windows host with WSL enabled, `C:\Windows\System32\bash.exe` is the WSL
launcher, and System32 almost always precedes Git's directory on the machine
`PATH`. So `bash` resolves to WSL. The runner service runs as LOCAL SYSTEM,
which WSL refuses to run under, and the first bash step in the job dies with:

```
Running WSL as local system is not supported.
Error code: Bash/WSL_E_LOCAL_SYSTEM_NOT_SUPPORTED
```

It reads like a workflow bug and isn't one — and note that *enabling* WSL is
what causes it, so it appears on exactly the hosts you'd expect to be better
equipped.

The `GitBash` dependency handles this. It finds `bash.exe` by locating Git —
beside `git.exe`, then the default install directories, then the `GitForWindows`
and Inno Setup uninstall registry keys, then `<runner>\externals\git` — and
never by asking `PATH` for `bash`, which is the thing that's broken. It then
prepends that directory via `$GITHUB_PATH`, which wins over System32 for every
later step.

**Git for Windows itself is a prerequisite, not something this installs.** It
cannot be: `actions/checkout` runs before any dependency step, and with no git
on the machine it silently falls back to downloading a tarball through the REST
API — the checkout "succeeds", but the workspace is not a git repository. A git
installed mid-job would arrive too late to fix that, and would only turn a clear
failure into a confusing one. Anything that reads history depends on it: a
version stamp, say, or the
[`detect-image-changes`](../../.github/actions/detect-image-changes) action.

So Git belongs with Docker in *What stays manual* below. Installing it needs a
runner service restart to take effect, for the reason [The PATH problem it
solves](#the-path-problem-it-solves) describes — a Windows service keeps the
environment it started with:

```powershell
winget install --id Git.Git --source winget --silent
Restart-Service actions.runner.*
```

Two consequences for anyone editing a workflow:

- **Any job with a `run:` bash step needs `GitBash`**, and the step that
  ensures it must come *first* — it cannot fix a step that already ran. That
  includes jobs that need nothing else installed.
- Composite actions (`.github/actions/*`) declare `shell: bash` too, but they
  inherit the job's `PATH`, so they're covered by the job's own step.

The machine `PATH` is deliberately left alone. Reordering System32 for every
process on a Hyper-V host, to suit one runner service, is not a trade worth
making.

## Why Docker isn't installed

A build workflow an installation runs on these runners may build Linux images,
which needs a Docker daemon — but a Linux-container daemon on a Windows host is
Docker Desktop with a WSL2 backend, or a daemon in a VM. Neither is a hash-pinned MSI that can be
dropped on a machine unattended, and a half-working silent install of the thing
every image build depends on is worse than a clear message saying it's missing.

So it stays an operator-installed prerequisite, and the `Docker` dependency
reports on it instead. It separates four failures that have four different
fixes:

- `docker.exe` missing entirely. Note this is checked against the registry
  keys Docker Desktop writes and Docker's usual install directories as well as
  `PATH`, for the same reason
  [The PATH problem it solves](#the-path-problem-it-solves) gives: a runner
  service that was already running when Docker was installed cannot see it,
  which looks exactly like Docker not being installed on a box where the
  operator can plainly see the whale in the tray. Docker Desktop makes that
  worse by writing the *installing user's* `PATH`, which the service account
  never had. Restarting the runner service also fixes it; searching the
  registry and install directories means you don't have to.

  When it does fail, the message prints the account the step ran as and every
  path it probed — because "not installed" and "installed somewhere this
  script doesn't look" are otherwise the same message. Two ways to be in the
  second case:

  - **Docker lives only inside WSL.** `apt install docker.io` in a distro is a
    working Docker for a human at a prompt and produces no `docker.exe` at
    all, so no Windows job can reach it. Needs Docker Desktop with the WSL2
    backend, or the Windows CLI with `DOCKER_HOST` pointed at the distro.
  - **Docker is somewhere unusual** — another drive, an unpacked CLI, a shim
    in front of a daemon in a VM. Name it with a machine-level
    `AERIE_DOCKER_PATH` (full path to `docker.exe`), which is probed first,
    then restart the runner service so it picks the variable up:

    ```powershell
    [Environment]::SetEnvironmentVariable('AERIE_DOCKER_PATH', 'D:\Docker\docker.exe', 'Machine')
    Restart-Service actions.runner.*
    ```
- Present, but the daemon isn't answering. **This is the one to expect after a
  reboot**: Docker Desktop is not a Windows service, and it does not start on
  its own with nobody logged in.
- Answering, but in Windows-container mode — everything looks installed and
  every build fails on the base image.
- Daemon healthy but `docker buildx` missing. buildx is a CLI plugin loaded
  from the *invoking user's* Docker config, and jobs run as the runner service
  account rather than whoever installed Docker — so a runner with a perfectly
  healthy daemon can still fail every image job.
  [`detect-image-changes`](../../.github/actions/detect-image-changes) and
  `docker/build-push-action` both need it.

When Docker is found somewhere other than `PATH`, its directory is published to
`$GITHUB_PATH` so the rest of the job can just say `docker`.

## Where installed tools go

Under `%ProgramData%\Aerie\runner-tools\<tool>\<version>\`, not the runner's
work directory — that gets wiped between jobs, which would mean re-downloading
the Android SDK on every push. Version-stamped, so bumping a pin installs
alongside the old copy instead of fighting it, and an unchanged pin costs one
`Test-Path`.

A tool already on `PATH` at or above its pin is left alone rather than
replaced — the same floor-not-exact-match rule the AWS CLI has always used.

The AWS CLI pin is a **floor, not an exact match**: a runner already carrying a
newer `aws.exe` keeps it, with a warning. These runners are shared with
anything else the operator dispatches, so downgrading a CLI
another job depends on would be a worse failure than running one release
ahead. Missing or older installs are brought up to the pinned version exactly.

## The PATH problem it solves

The MSI adds itself to the **machine** PATH. A Windows service only re-reads
its environment when it starts, so the runner service — and every job process
it spawns — can't see that entry until the service is restarted. Installing
and using a tool in the same run would be impossible.

Two things close that gap, both in
[`lib/AerieRunnerDependencies.ps1`](lib/AerieRunnerDependencies.ps1):

- `Get-AerieAwsCliPath` searches the MSI's install directory as well as PATH,
  so a resolve succeeds regardless.
- `Publish-AerieToolPath` prepends the directory to `$env:PATH` (this process)
  and appends it to `$env:GITHUB_PATH` (every later step of the same job).

Neither writes to the machine PATH — the installer already did, for every
process started after the next service restart.

## Checking a host before you start

A fresh computer lacks a registered runner, so `preflight_only` on
`Provision 0` cannot be the first check: it needs the runner. Run this instead.
Copy the one file, [`Test-HostReadiness.ps1`](Test-HostReadiness.ps1), to the
computer. It needs no checkout, no runner, no git and no variables, and runs in
Windows PowerShell 5.1:

```powershell
powershell -ExecutionPolicy Bypass -File .\Test-HostReadiness.ps1
```

It prints one table, a row per check, then under it the command that fixes each
row that did not pass. It does not stop at the first failure. The exit code is
0 only when every check passed.

What it checks:

| Check | Passes when |
|---|---|
| Windows edition | The edition can run Hyper-V (not Home) and Windows is 64-bit. |
| Firmware | Virtualization is on. A running hypervisor counts as proof, because Windows then reports the firmware field as off. |
| Hypervisor | The Hyper-V hypervisor is running. If the feature is on but the hypervisor is not, the fix is a restart. |
| Switch | A virtual switch named `-SwitchName` (default `ExternalSwitch`) exists and is External. |
| Git | Git for Windows is installed. Found the way [`Install-RunnerDependencies.ps1`](Install-RunnerDependencies.ps1) finds it. |
| Runner | A service named `actions.runner.*` exists, is running, and runs as `LocalSystem` or an account in the local Administrators group. `NetworkService` and `LocalService` never pass. |
| Space | Each volume that will hold the VM disks or the template has the room [`Initialize-AerieNode.ps1`](../hyperv/Initialize-AerieNode.ps1) asks for. |

It takes the same names and defaults as `Initialize-AerieNode.ps1`:
`-SwitchName`, `-VMStoragePath`, `-OsDiskPath`, `-DataDiskPath`,
`-TemplatePath`, `-OsDiskSizeGB`, `-DataDiskSizeGB` and `-Distro`. Pass the ones
you will give `Provision 0`.

Three rows are notes, not checks: the Hyper-V PowerShell module, the OpenSSH
client and the execution policy. The workflows fix those, so a note never fails
the run. The note rows print the command if you want to do it by hand.

A check that cannot be read counts as not passed, and its row says it could not
tell.

**It changes nothing.** It reads the registry, WMI, the services list and the
local Administrators group, and asks Hyper-V about switches. It writes no file,
no setting and no service.

**Elevation.** Every row it can read without elevation, it reports. The switch
row needs an elevated session, because `Get-VMSwitch` does. Without one that row
says so and counts as not passed, and the script names it under the table.
Open Windows PowerShell as Administrator and run it again.

What it does not do:

- **It follows no nested groups.** An account that is an Administrator only
  through a group inside the Administrators group reads as not one. So does an
  account written as `user@domain`. The row says "nested groups are not
  followed" so you know to look.
- **It judges every host as a fresh build.** It knows no VM name, so it cannot
  tell that a VM is only being resumed. A host that already holds the VM may
  show a space failure that `Provision 0` would not raise.
- **A folder mount point reads as its drive letter.** The space row looks at
  the drive the path is on, not at a volume mounted into a folder.
- **A UNC path has no drive letter**, so the space row says it could not tell.

## Running it by hand

The fallback, same as everywhere else in `scripts/`:

```powershell
# From an elevated PowerShell, in a full checkout
.\scripts\runner\Install-RunnerDependencies.ps1

# Audit without changing anything (works unelevated)
.\scripts\runner\Install-RunnerDependencies.ps1 -CheckOnly
```

Installing needs an elevated session. Dispatched runs already have one: the
runner service runs as a local Administrator, which
[`provision-0-new-node.yml`](../../.github/workflows/provision-0-new-node.yml)
requires anyway for the Hyper-V cmdlets.

## What stays manual

Three things, all for the same underlying reason — they have to be true *before*
a job starts, so no step inside a job can establish them:

- **Registering the runner.** Needs a registration token only a human can mint.
- **Git for Windows.** `actions/checkout` runs before any dependency step; see
  [The WSL bash trap](#the-wsl-bash-trap).
- **Docker.** See [Why Docker isn't installed](#why-docker-isnt-installed).

The registration is the original of the three — see the runner
requirements in
[`provision-0-new-node.yml`](../../.github/workflows/provision-0-new-node.yml).
