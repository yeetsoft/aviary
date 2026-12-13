# Prepare a YeetBox

This page turns a fresh computer into a YeetBox that Aviary's workflows can
run on. When you finish, the computer has Windows, Hyper-V, Git and a GitHub
Actions runner registered to your own repository, and a check run from your
repository has said it is ready. You do not build a node here. The next page
does that.

Words such as YeetBox, node and runner are explained in
[Concepts](concepts.md). The page assumes nothing is installed on the
computer.

Names in angle brackets, such as `<name>`, stand in for values this guide
cannot know. Wherever you see one, put your own.

## Before you begin

- Read [Before you start](before-you-start.md). It says which computers can be
  a YeetBox and has the worksheet you fill in as you go.
- Finish [Your repository](your-repository.md). The runner registers to the
  first, private repository that page makes. Its address is
  `https://github.com/<your-owner>/<your-repo>`, and this page calls it your
  repository.
- Sit at the computer, with its keyboard and screen. Step 5 interrupts the
  network for a moment, and you must not do it from another computer.
- Repeat this whole page once for each YeetBox. Each gets its own name,
  address and runner label.

## How each step says what the writer did

Every step ends with a line that begins "Written from:". It says whether the
person who wrote the step ran it or only read about it. "Read, not run" means
the commands and the checks come from Microsoft's documentation, from GitHub's
documentation and from Aviary's own scripts and workflows, and nobody has yet
seen their output on a Windows computer. If a step's output differs from what
the page says, trust your computer and fix the page. A step the writer has run
says "run on" and names the computer and the date.

## What am I doing?

1. Install Windows and its updates, and give the computer a name.
2. Reserve an address for the computer on your router.
3. Switch on virtualization in the firmware.
4. Enable Hyper-V.
5. Create the external virtual switch.
6. Choose where the virtual machines will live.
7. Install Git for Windows.
8. Register the GitHub Actions runner.
9. Restart the runner service.
10. Run the readiness check.
11. Dispatch `Provision 0` with `preflight_only` ticked.

Run every PowerShell command in an elevated window unless the step says
otherwise. Elevated means started with "Run as administrator": search for
Windows PowerShell in the Start menu, right-click it and choose that. A
command that needs it fails without it, and says so.

### 1. Install Windows and its updates, and give the computer a name

Install Windows 10 or 11 Pro or Enterprise, or Windows Server, 64-bit. If
the computer came with Windows already, check the edition under Settings,
System, About. Home cannot run Hyper-V. Then run Windows Update until it has
nothing left to offer, restarting as often as it asks.

Give the computer a name you will recognise, such as `yeetbox-1`. Names use
letters, digits and hyphens, and are at most 15 characters long.

```powershell
Rename-Computer -NewName <name> -Restart
```

You know it worked when, after the restart, this prints the name you chose:

```powershell
hostname
```

Written from: read, not run.

### 2. Reserve an address for the computer on your router

A YeetBox's health is charted by its address, so the address must never
change. You ask your router to always give this computer's network card the
same address. That is a DHCP reservation, and it is described in
[Before you start](before-you-start.md#what-do-i-need-on-my-network).

The router's screens are the router's own, and this guide cannot show them.
Look for a page called "DHCP", "static leases" or "reservations". It asks for
the card's hardware address, which is also called a MAC address. This command
lists the card's:

```powershell
Get-NetAdapter -Physical | Select-Object Name, MacAddress, Status
```

Use the row whose Status is `Up`. Its MacAddress is written like
`AA-BB-CC-DD-EE-FF`. Write the address you reserve on the worksheet in
[Before you start](before-you-start.md#what-should-i-decide-first), in the row
"A fixed address per YeetBox".

Restart the computer so it asks the router for its address again, then check.

You know it worked when this lists the address you reserved, against the card
whose MacAddress you gave the router:

```powershell
Get-NetIPAddress -AddressFamily IPv4 | Select-Object InterfaceAlias, IPAddress
```

Written from: read, not run.

### 3. Switch on virtualization in the firmware

Firmware is the software that runs before Windows does. Restart the computer
and press the key it names on its first screen, often Delete, F2 or F10, to
open its settings. Find the setting for virtualization. It is called "Intel
Virtualization Technology" or "VT-x" on an Intel computer, and "SVM Mode" or
"AMD-V" on an AMD one. Turn it on, save and leave. The names and the menus
differ for every make of computer, so this guide cannot be more exact.

You know it worked when Windows' Task Manager, on its Performance tab, under
CPU, says "Virtualization: Enabled".

Written from: read, not run.

### 4. Enable Hyper-V

Hyper-V is the Microsoft feature that lets this computer host virtual
machines. This command turns on the hypervisor and every tool that comes with
it:

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All
```

It asks to restart the computer. Say yes, and wait for it to come back.

You do this by hand, and no workflow does it for you. Turning on the
hypervisor needs a restart, and a workflow that restarts somebody's computer
is a worse failure than the one it would fix.

You know it worked when this prints `True` after the restart:

```powershell
(Get-CimInstance Win32_ComputerSystem).HypervisorPresent
```

Written from: read, not run.

### 5. Create the external virtual switch

A virtual switch is the part of Hyper-V that connects a virtual machine to
your network. An external switch is joined to the computer's real network
card, so the node gets an address from your router like any other device.

**Warning: the computer loses its network for a moment while the switch is
made.** Hyper-V takes over the card, and the computer then uses a virtual
card on the switch in its place. Do this at the keyboard. If you do it over a
remote session, the session ends and you cannot get back in to finish.

First find the card's name. Use the one whose Status is `Up`:

```powershell
Get-NetAdapter -Physical | Where-Object Status -eq 'Up'
```

Then make the switch. `-AllowManagementOS $true` keeps the computer itself on
the network. Without it, the computer is cut off for good:

```powershell
New-VMSwitch -Name ExternalSwitch -NetAdapterName "<adapter name>" -AllowManagementOS $true
```

You know it worked when this lists `ExternalSwitch` with SwitchType
`External`:

```powershell
Get-VMSwitch
```

Then check the computer is back on the network and still has the address you
reserved in step 2, with the same command as there. A short gap is normal.

`ExternalSwitch` is the name Provision 0 and the readiness check expect. If
you choose another name, you must type it into the form's `switch_name` field
in step 11 and pass it to the check in step 10 as `-SwitchName`.

Written from: read, not run.

### 6. Choose where the virtual machines will live

Decide this now, because steps 10 and 11 ask for it. Aviary puts a node's disk
files, and the golden image every node is copied from, in two folders:

| What | Provision 0 form field | Default |
|---|---|---|
| The node's virtual machine and its disks | `vm_storage_path` | `D:\aerie\VMs` |
| The golden image | `template_path` | `D:\aerie\vm-templates` |

You do not create the folders. The workflow makes them on its first run. You
choose the drive.

If the computer has a `D:` drive with room, do nothing now. The room it needs
is each disk you ask for, plus 2 GB to spare, plus 4 GB for the first golden
image; the sums are in [Before you start](before-you-start.md#what-computer-do-i-need).

If it has no `D:`, pick a drive letter that exists and has the room, for
example `E:\aerie\VMs` and `E:\aerie\vm-templates`. Write them on the
worksheet. You will type them into `vm_storage_path` and `template_path` in
step 11, and pass them to the check in step 10 as `-VMStoragePath` and
`-TemplatePath`.

If the computer has more than one disk, the fastest volume suits the node's
system disk, and the largest suits its data disk. The form has two optional
fields for that, `os_disk_path` and `data_disk_path`. Leave them blank to put
both on `vm_storage_path`, which is right for a first node. When it is not,
[Choosing the OS disk's volume](../../scripts/hyperv/README.md#choosing-the-os-disks-volume--measure-dont-infer)
shows how to measure.

You know it worked when you can name the drive, and this shows it has the
room. The last column is the free space in gigabytes:

```powershell
Get-Volume | Select-Object DriveLetter, FileSystemLabel, @{ Name = 'FreeGB'; Expression = { [math]::Round($_.SizeRemaining / 1GB) } }
```

Written from: read, not run.

### 7. Install Git for Windows

Git is the program that keeps a repository's history. The runner uses it to
fetch your repository at the start of every run. Without it, the fetch does
not fail. It quietly downloads a plain archive of the files instead, and the
folder it makes is not a repository, so anything later that reads history
breaks in a way that does not point back to Git. Nothing can install Git for
you, because the fetch runs before any step that could.

```powershell
winget install --id Git.Git --source winget --silent
```

`winget` is Windows' own installer program. If the computer has none, which a
Windows Server computer may not, download Git for Windows from [git-scm.com](https://git-scm.com/download/win)
and run its installer with the default choices.

You know it worked when this prints a version, in a **new** PowerShell
window. An old window does not see programs installed after it opened:

```powershell
git --version
```

Written from: read, not run.

### 8. Register the GitHub Actions runner

The runner is the program that takes jobs from GitHub and runs them on this
computer. Register it to your repository, not to Aviary's.

GitHub's own page,
[Adding self-hosted runners](https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/adding-self-hosted-runners),
is the guide to follow. In your repository, choose Settings, Actions, Runners,
then New self-hosted runner, and pick Windows. That screen shows the download
and the address and token to use, and the token is yours alone. Follow it
until it asks you to run `config.cmd`. Aviary needs three things from you on
that command line:

| What | Flag | Why |
|---|---|---|
| Run as a service | `--runasservice` | The runner starts with the computer and keeps running when nobody is signed in. |
| Run as a local Administrator | `--windowslogonaccount <account>` and `--windowslogonpassword <password>` | The Hyper-V commands need Administrator rights. Being in the Hyper-V Administrators group is not enough. |
| A label of your choosing | `--labels <label>` | The label is how a workflow picks this computer. |

The account is a local one, written `<computer name>\<account name>`, and it
must be a member of the local Administrators group. A network service
account does not do.

Choose the label as the computer's name, such as `yeetbox-1`, or any short
name you will remember. **You will type this label into the `host` field of
every Provision form, and into the `hosts` list of the Windows Update
stagger.** It must match a runner's label exactly. A workflow whose `host`
matches no runner waits for one and never starts.

#### What the runner's rights mean

The runner is an Administrator on this computer. So **anyone who can start a
workflow in your repository runs commands as an Administrator on the
YeetBox.** That is why [Your repository](your-repository.md#why-is-my-installation-not-a-public-copy-of-aviary)
insists the repository is private, and why you should add collaborators to it
only if you would trust them with the keys to this computer.

You know it worked when the repository's Settings, Actions, Runners page lists
this computer with the label you chose and the status **Idle**.

Written from: read, not run.

### 9. Restart the runner service

A Windows service keeps the environment it started with. The runner started
before Git was visible to it, or before anything else you installed after, so
it cannot see them. Restart it now, so that it can:

```powershell
Restart-Service actions.runner.*
```

You know it worked when this lists the service with Status `Running`:

```powershell
Get-Service actions.runner.*
```

And the repository's Runners page goes back to Idle after a short moment.

Written from: read, not run.

### 10. Run the readiness check

`Test-HostReadiness.ps1` is a single file that looks at the computer and says
what is left to do. It changes nothing. Copy it to the computer from Aviary's own repository, at the release tag you
are installing. Its path there is `scripts/runner/Test-HostReadiness.ps1`.

In an elevated Windows PowerShell window, in the folder holding the file, run:

```powershell
powershell -ExecutionPolicy Bypass -File .\Test-HostReadiness.ps1
```

If you chose a switch name other than `ExternalSwitch`, or folders other than
the defaults in step 6, pass the same values here:

```powershell
powershell -ExecutionPolicy Bypass -File .\Test-HostReadiness.ps1 -SwitchName <switch name> -VMStoragePath <path> -TemplatePath <path>
```

It prints one row for each check and, under the table, the command that fixes
each row that did not pass. Run those commands, then run the check again.

You know it worked when it ends with no failing row, and its exit code is 0:

```powershell
$LASTEXITCODE
```

Three more rows are only notes: the Hyper-V PowerShell module, the OpenSSH
client and the script execution policy. They never fail the check, because
the workflows install and set all three for you. The section below says how.

What each row checks, and what it cannot tell, is in
[Checking a host before you start](../../scripts/runner/README.md#checking-a-host-before-you-start).

Written from: read, not run.

### 11. Dispatch Provision 0 with `preflight_only` ticked

This is the first time your repository's own workflow runs on the YeetBox. It
checks that the host is ready, then stops without building anything.

**Before you dispatch,** the workflow needs three values from your repository,
and the page that explains them, "Accounts and values", comes later. Without
them the run stops before it checks anything.

1. On any computer, make an SSH key pair. It is the key every node will trust.
   Press Enter at each question to accept the defaults:

   ```
   ssh-keygen -t ed25519
   ```

2. In your repository, open Settings, Secrets and variables, Actions. On the
   **Variables** tab, add `NODE_SSH_PUBLIC_KEY`, holding the whole contents of
   the key's `.pub` file. Add `NTP_SERVER`, holding the address of the time
   server on your network, which is often the router. These are
   **variables**, not secrets: on the wrong tab the workflow reads them as
   empty.
3. Tick `skip_wait` when you dispatch. The workflow also wants the private
   key as the secret `NODE_SSH_PRIVATE_KEY`, but only to test a node after it
   is built, and this run builds none. You will add the secret later.

[Accounts and values](../values.md) is the list of every name, with the tab
each belongs on. Do not fill in any others yet.

Now dispatch. In your repository, choose Actions, then **Provision 0: New
node VM**, then Run workflow. Tick `preflight_only` and `skip_wait`. The form
still insists on every required field, even though nothing is built, so fill
them in as you would for the real run:

| Field | What goes in it |
|---|---|
| `host` | The runner label from step 8. |
| `vm_name` | The name for your first node, such as `node-a`. |
| `mac_address` | The card address for that node, by the rule in [Before you start](before-you-start.md#what-do-i-need-on-my-network). |
| `expected_ip` | The address your router reserves for that card. |
| `memory_gb`, `os_disk_gb`, `data_disk_gb`, `cpu_count` | The defaults, or your own sizes. |
| `distro` | The default. |
| `switch_name` | The switch from step 5. |
| `vm_storage_path`, `template_path` | The folders from step 6. |
| `automatic_start_action` | The default. |

Leave the other fields as they are.

You know it worked when the run goes green and the log of its **Provision
node** step ends with this line:

```
-PreflightOnly: stopping here without creating anything.
```

Written from: read, not run.

## What the workflows install for you

Do not install these yourself. The workflows put each in place, and a run that
finds it already there leaves it alone.

| What | When | By |
|---|---|---|
| The OpenSSH client, for testing a node | Every Provision 0 run | The "Ensure runner dependencies" step |
| The Hyper-V PowerShell module | Every Provision 0 run | The same step |
| `windows_exporter`, which reports the computer's own health to your charts | Every Provision 0 run | The same step |
| A script execution policy that loads script files: `RemoteSigned`, for the runner's account only | The start of every workflow | The "Ensure PowerShell can run repository scripts" step |
| Tailscale | Only when you use it: when `TAILSCALE_AUTH_KEY` and `TAILSCALE_ADVERTISE_ROUTES` are both set. With neither, the step does nothing. A key without the range fails the run. | The "Ensure Tailscale is installed and running" step |

Aviary never installs three things: Git, which is step 7; the runner, which is
step 8; and Docker.

## What Aviary puts on the computer, and where

The virtual machines' files sit under one folder: the two paths from step 6,
with everything else for each node beneath `vm_storage_path`. A few things
sit elsewhere, so a computer is not clean once that folder is gone:

| What | Where | Put there by |
|---|---|---|
| Downloaded tools | `%ProgramData%\Aerie\runner-tools\` | Provision 0, when it installs a tool |
| `windows_exporter` | A Windows service, and a firewall rule named `aerie-windows-exporter` that opens TCP port 9182 to the local network only | Provision 0 |
| Tailscale | A Windows service | Provision 0, when it is used |
| Console-log shipping | A scheduled task named `Aerie-VMConsoleLog-<vm name>`, for each node | Provision 0, when `VM_LOG_SHIPPER_URL` and `VM_LOG_SHIPPER_TOKEN` are both set |
| Windows Update policy | The registry, under the Windows Update policy key | The Windows Update stagger |

## More than one YeetBox

Windows Update restarts each computer when it likes, and a cluster survives
only one node being down. Two YeetBoxes restarting together freeze it. Once
every YeetBox is registered, run the Windows Update stagger. It spreads the
restarts across the week, and
[Windows Update reboot staggering](../../scripts/hyperv/README.md#windows-update-reboot-staggering)
says how. Give it every runner label, one per YeetBox, in its `hosts` field.

## What next?

The next page, "Build a node", uses the YeetBox you prepared here. It
dispatches Provision 0 again without `preflight_only`.
