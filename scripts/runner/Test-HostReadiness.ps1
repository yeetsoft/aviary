<#
.SYNOPSIS
    Tells a newcomer what is left to do before this Windows computer can build
    a node. Reads the computer, changes nothing, and runs from one file.

.DESCRIPTION
    Copy this one file to the computer and run it in Windows PowerShell 5.1. It
    needs no repository, no runner, no git and no variables. It prints one
    table, a row per check, then names the command that fixes each row that
    did not pass.

    The checks:
      1. The Windows edition can run Hyper-V, and is 64-bit.
      2. Virtualization is on in the firmware.
      3. The Hyper-V hypervisor is running.
      4. A virtual switch of -SwitchName exists and is External.
      5. Git for Windows is installed.
      6. A GitHub Actions runner service exists, is running, and runs as an
         account with local Administrator rights.
      7. Each volume that will hold the virtual machines or the template has
         the room Initialize-AerieNode.ps1 asks for.

    Three more rows are notes: the Hyper-V PowerShell module, the OpenSSH
    client and the execution policy. The workflows fix those, so a note never
    fails the run.

    It does not stop at the first failure. A check that cannot be read counts
    as not passed, and its row says it could not tell. Without an elevated
    session it still reports every row it can, and says which rows need one.

    It knows no VM name, so it always judges a fresh build: a host that is only
    resuming a VM it already built needs less room than this asks for.

    The exit code is 0 only when every check passed. It is 2 when -FactsPath
    cannot be read.

    Kept to Windows PowerShell 5.1 syntax and plain ASCII, so the one file can
    be pasted or copied anywhere.

.PARAMETER SwitchName
    The virtual switch the build attaches the VM to. It must be External.

.PARAMETER VMStoragePath
    Where the VM disks go. The default for both disk paths.

.PARAMETER OsDiskPath
    Where the OS disk goes. Blank means -VMStoragePath.

.PARAMETER DataDiskPath
    Where the data disk goes. Blank means -VMStoragePath.

.PARAMETER TemplatePath
    Where the golden image template is kept.

.PARAMETER OsDiskSizeGB
    The fixed OS disk size the build will ask for.

.PARAMETER DataDiskSizeGB
    The fixed data disk size the build will ask for. 0 means no data disk.

.PARAMETER Distro
    Only decides which template file name would already exist.

.PARAMETER FactsPath
    A JSON file of facts used instead of reading the computer. For the tests,
    which run on a machine that is not the host.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Test-HostReadiness.ps1

.EXAMPLE
    .\Test-HostReadiness.ps1 -SwitchName LanSwitch -VMStoragePath 'E:\vms' -DataDiskSizeGB 0
#>
[CmdletBinding()]
param(
    [string]$SwitchName = 'ExternalSwitch',

    # The defaults below are the ones Initialize-AerieNode.ps1 carries. They
    # are copied, not shared, because this file has to work with nothing else
    # beside it.
    [string]$VMStoragePath = 'D:\aerie\VMs',
    [string]$OsDiskPath,
    [string]$DataDiskPath,
    [string]$TemplatePath = 'D:\aerie\vm-templates',

    [int]$OsDiskSizeGB = 100,
    [int]$DataDiskSizeGB = 200,

    [ValidateSet('Debian', 'Ubuntu')]
    [string]$Distro = 'Debian',

    [string]$FactsPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# The template file name Initialize-AerieNode.ps1 looks for, by distro.
function Get-TemplateFileName {
    param([string]$Distro)
    if ($Distro -eq 'Debian') { return 'debian-13-genericcloud.vhdx' }
    return 'ubuntu-24.04-server-cloudimg.vhdx'
}

# ---------------------------------------------------------------------------
# Part 1: read the computer, once. The only part that touches Windows.
#
# Every fact is $null when it could not be read, so the judging below can say
# "could not tell" rather than guess. Nothing here writes anything.
# ---------------------------------------------------------------------------
function Get-HostReadinessFacts {
    [CmdletBinding()]
    param(
        [string]$SwitchName,
        [string[]]$DiskPaths,
        [string]$TemplateFile
    )

    $isElevated = $null
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
        $isElevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch { $isElevated = $null }

    # Get-Item plus GetValue(), not Get-ItemProperty: under strict mode a
    # value that is absent throws instead of reading as empty.
    $editionId = $null
    try {
        $key = Get-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $editionId = $key.GetValue('EditionID')
    }
    catch { $editionId = $null }

    $is64 = $null
    try { $is64 = [Environment]::Is64BitOperatingSystem } catch { $is64 = $null }

    $hypervisorPresent = $null
    try { $hypervisorPresent = [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).HypervisorPresent }
    catch { $hypervisorPresent = $null }

    # Once the hypervisor runs, Windows reports this field as False, so the
    # judging treats a running hypervisor as proof and reads this only when it
    # is not running. One value for the whole computer: False if any processor
    # says False, null if any says nothing.
    $firmware = $null
    try {
        $values = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | ForEach-Object { $_.VirtualizationFirmwareEnabled })
        if ($values.Count -gt 0) {
            if ($values -contains $false) { $firmware = $false }
            elseif ($values -contains $null) { $firmware = $null }
            else { $firmware = $true }
        }
    }
    catch { $firmware = $null }

    $modulePresent = $null
    try { $modulePresent = [bool](Get-Module -ListAvailable -Name Hyper-V -ErrorAction Stop) }
    catch { $modulePresent = $null }

    # Only asked of an elevated session. The feature state only tells "restart
    # pending" from "not enabled" in the fix; the switch list is a row.
    $featureState = $null
    $switches = $null
    $switchError = $null
    if ($isElevated -eq $true) {
        try {
            $feature = Get-WindowsOptionalFeature -Online -FeatureName 'Microsoft-Hyper-V-Hypervisor' -ErrorAction Stop
            $featureState = [string]$feature.State
        }
        catch { $featureState = $null }

        if ($modulePresent -eq $true) {
            try {
                $switches = @(Get-VMSwitch -ErrorAction Stop | ForEach-Object {
                        [pscustomobject]@{ Name = [string]$_.Name; SwitchType = [string]$_.SwitchType }
                    })
            }
            catch {
                $switches = $null
                $switchError = $_.Exception.Message
            }
        }
    }

    # Where Git for Windows is: '' when looked for and not found, $null when
    # the looking itself failed. The search is copied from Get-AerieGitBashPath
    # in scripts/runner/lib/AerieRunnerDependencies.ps1 (git.exe where bash.exe
    # is there), because this file cannot dot-source it: beside git.exe on PATH,
    # then the default install directories, then the GitForWindows and Inno
    # Setup registry keys.
    $gitPath = $null
    try {
        $candidates = New-Object Collections.Generic.List[string]
        $onPath = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($onPath) { $candidates.Add($onPath.Source) }

        $roots = @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) |
            Where-Object { $_ } |
            Select-Object -Unique
        foreach ($root in $roots) {
            $candidates.Add((Join-Path $root 'Git\cmd\git.exe'))
            $candidates.Add((Join-Path $root 'Git\bin\git.exe'))
            $candidates.Add((Join-Path $root 'Programs\Git\cmd\git.exe'))
            $candidates.Add((Join-Path $root 'Programs\Git\bin\git.exe'))
        }
        foreach ($regKey in @('HKLM:\SOFTWARE\GitForWindows', 'HKLM:\SOFTWARE\WOW6432Node\GitForWindows')) {
            $item = Get-Item -Path $regKey -ErrorAction SilentlyContinue
            if (-not $item) { continue }
            $installPath = $item.GetValue('InstallPath')
            if ($installPath) { $candidates.Add((Join-Path $installPath 'cmd\git.exe')) }
        }
        foreach ($regKey in @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Git_is1',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Git_is1',
                'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Git_is1')) {
            $item = Get-Item -Path $regKey -ErrorAction SilentlyContinue
            if (-not $item) { continue }
            $installLocation = $item.GetValue('InstallLocation')
            if ($installLocation) { $candidates.Add((Join-Path $installLocation 'cmd\git.exe')) }
        }

        $gitPath = ''
        foreach ($candidate in $candidates) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { $gitPath = $candidate; break }
        }
    }
    catch { $gitPath = $null }

    $runnerServices = $null
    try {
        $runnerServices = @(Get-CimInstance -ClassName Win32_Service -Filter "Name LIKE 'actions.runner.%'" -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; State = [string]$_.State; StartName = [string]$_.StartName }
            })
    }
    catch { $runnerServices = $null }

    # By SID, so a localized group name cannot break it.
    $administrators = $null
    try {
        $administrators = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { [string]$_.Name })
    }
    catch { $administrators = $null }

    # [IO.DriveInfo] on the path's root, so a path that does not exist yet
    # still resolves to its drive. A UNC path has no drive letter: $null.
    $volumes = @()
    foreach ($path in @($DiskPaths | Select-Object -Unique)) {
        $root = $null
        $free = $null
        try {
            $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($path))
            if ($root -match '^[A-Za-z]:\\$') {
                $drive = New-Object IO.DriveInfo $root
                if ($drive.IsReady) { $free = [int64]$drive.TotalFreeSpace }
            }
        }
        catch { $free = $null }
        $volumes += [pscustomobject]@{ Path = $path; Root = $root; FreeBytes = $free }
    }

    $templatePresent = $null
    try { $templatePresent = [bool](Test-Path -LiteralPath $TemplateFile -PathType Leaf) }
    catch { $templatePresent = $null }

    $openSsh = $null
    try {
        $openSsh = [bool]((Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue) -or
            (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe') -PathType Leaf))
    }
    catch { $openSsh = $null }

    $policy = $null
    try { $policy = [string](Get-ExecutionPolicy) } catch { $policy = $null }

    return [pscustomobject]@{
        ComputerName           = $env:COMPUTERNAME
        IsElevated             = $isElevated
        EditionId              = $editionId
        Is64BitOS              = $is64
        HypervisorPresent      = $hypervisorPresent
        FirmwareVirtualization = $firmware
        HyperVFeatureState     = $featureState
        HyperVModulePresent    = $modulePresent
        Switches               = $switches
        SwitchError            = $switchError
        GitPath                = $gitPath
        RunnerServices         = $runnerServices
        AdministratorsMembers  = $administrators
        Volumes                = $volumes
        TemplatePresent        = $templatePresent
        OpenSshPresent         = $openSsh
        ExecutionPolicy        = $policy
    }
}

# One fact, or $null if the facts file did not carry it. The comma keeps an
# empty array an empty array: without it the pipeline would turn it into $null,
# and "read and found none" would look like "could not read".
function Get-Fact {
    param($Facts, [string]$Name)
    $property = $Facts.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return , $property.Value
}

# ---------------------------------------------------------------------------
# Part 2: judge the facts. Pure: no reads, no writes, no output.
# Returns one row per check: Id, Check, Status (pass | fail | note), Detail,
# Fix, NeedsElevation.
# ---------------------------------------------------------------------------
function Get-HostReadinessReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Facts,
        [string]$SwitchName = 'ExternalSwitch',
        [string]$VMStoragePath = 'D:\aerie\VMs',
        [string]$OsDiskPath,
        [string]$DataDiskPath,
        [string]$TemplatePath = 'D:\aerie\vm-templates',
        [int]$OsDiskSizeGB = 100,
        [int]$DataDiskSizeGB = 200
    )

    if (-not $OsDiskPath) { $OsDiskPath = $VMStoragePath }
    if (-not $DataDiskPath) { $DataDiskPath = $VMStoragePath }

    $rows = New-Object Collections.Generic.List[object]
    function Add-Row {
        param([string]$Id, [string]$Check, [string]$Status, [string]$Detail, [string]$Fix = '', [bool]$NeedsElevation = $false)
        $rows.Add([pscustomobject]@{
                Id = $Id; Check = $Check; Status = $Status; Detail = $Detail; Fix = $Fix; NeedsElevation = $NeedsElevation
            })
    }

    $isElevated = Get-Fact $Facts 'IsElevated'
    $elevatedNow = ($isElevated -eq $true)
    $needElevation = 'needs an elevated session (open Windows PowerShell as Administrator and run this again)'

    $hypervisor = Get-Fact $Facts 'HypervisorPresent'
    $modulePresent = Get-Fact $Facts 'HyperVModulePresent'
    $enableHyperV = 'Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All   # then restart the computer'

    # --- 1. Edition and architecture ---------------------------------------
    $edition = Get-Fact $Facts 'EditionId'
    $is64 = Get-Fact $Facts 'Is64BitOS'
    $problems = @()
    $fixes = @()
    $unknown = @()
    if ($null -eq $edition -or "$edition" -eq '') { $unknown += 'the Windows edition' }
    elseif ("$edition" -like 'Core*') {
        $problems += "Windows $edition is a Home edition, which cannot run Hyper-V"
        $fixes += 'Upgrade to Windows Pro, Enterprise or Education (Settings > System > Activation). Home cannot run Hyper-V.'
    }
    if ($null -eq $is64) { $unknown += 'whether Windows is 64-bit' }
    elseif ($is64 -ne $true) {
        $problems += 'Windows is 32-bit'
        $fixes += 'Install a 64-bit Windows. Hyper-V needs one.'
    }
    if ($problems.Count -gt 0) {
        Add-Row 'edition' 'Windows edition can run Hyper-V, 64-bit' 'fail' ($problems -join '; ') ($fixes -join ' ')
    }
    elseif ($unknown.Count -gt 0) {
        Add-Row 'edition' 'Windows edition can run Hyper-V, 64-bit' 'fail' ("could not tell: " + ($unknown -join ' and ') + ' could not be read') 'Run this again. If it still cannot tell, check the edition by hand with winver.'
    }
    else {
        Add-Row 'edition' 'Windows edition can run Hyper-V, 64-bit' 'pass' "$edition, 64-bit"
    }

    # --- 2. Virtualization in the firmware ---------------------------------
    $firmware = Get-Fact $Facts 'FirmwareVirtualization'
    $firmwareFix = 'Turn on Intel Virtualization Technology (VT-x) or AMD SVM Mode in the computer''s firmware settings (BIOS or UEFI), then restart. See "One-time host prerequisites" in scripts/hyperv/README.md.'
    if ($hypervisor -eq $true) {
        Add-Row 'firmware' 'Virtualization is on in the firmware' 'pass' 'the hypervisor is running, which it could not without it'
    }
    elseif ($null -eq $firmware) {
        Add-Row 'firmware' 'Virtualization is on in the firmware' 'fail' 'could not tell: Windows did not report it' $firmwareFix
    }
    elseif ($firmware -eq $true) {
        Add-Row 'firmware' 'Virtualization is on in the firmware' 'pass' 'on'
    }
    else {
        Add-Row 'firmware' 'Virtualization is on in the firmware' 'fail' 'off' $firmwareFix
    }

    # --- 3. The hypervisor is running --------------------------------------
    $featureState = Get-Fact $Facts 'HyperVFeatureState'
    if ($hypervisor -eq $true) {
        Add-Row 'hypervisor' 'Hyper-V hypervisor is running' 'pass' 'running'
    }
    else {
        if ("$featureState" -in @('Enabled', 'EnablePending')) {
            $hvFix = 'The hypervisor is enabled but not running: restart the computer.'
        }
        else {
            $hvFix = $enableHyperV
        }
        if ($null -eq $hypervisor) {
            Add-Row 'hypervisor' 'Hyper-V hypervisor is running' 'fail' 'could not tell: Windows did not report it' $hvFix
        }
        else {
            Add-Row 'hypervisor' 'Hyper-V hypervisor is running' 'fail' 'not running' $hvFix
        }
    }

    # --- 4. The external virtual switch ------------------------------------
    $switchCheck = "External virtual switch '$SwitchName'"
    $switches = Get-Fact $Facts 'Switches'
    $switchError = Get-Fact $Facts 'SwitchError'
    $quotedName = $SwitchName.Replace("'", "''")
    $newSwitch = "Get-NetAdapter -Physical | Where-Object Status -eq 'Up'   # find the adapter name`r`n" +
    "New-VMSwitch -Name '$quotedName' -NetAdapterName '<adapter name>' -AllowManagementOS `$true"
    if ($null -eq $switches) {
        if ($modulePresent -eq $false) {
            $detail = 'could not tell: the Hyper-V PowerShell module is missing, and the switch is read with it'
            $fix = 'Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-Management-PowerShell   # then run this again'
        }
        elseif (-not $elevatedNow) {
            $detail = "could not tell: $needElevation"
            $fix = 'Run this again from an elevated Windows PowerShell.'
        }
        elseif ($switchError) {
            $detail = "could not tell: Get-VMSwitch failed: $switchError"
            $fix = 'Fix what Get-VMSwitch reports, then run this again.'
        }
        else {
            $detail = 'could not tell: the switch list could not be read'
            $fix = 'Run Get-VMSwitch in an elevated Windows PowerShell and see what it says.'
        }
        Add-Row 'switch' $switchCheck 'fail' $detail $fix $true
    }
    else {
        $found = @($switches | Where-Object { "$($_.Name)" -ieq $SwitchName } | Select-Object -First 1)
        if ($found.Count -eq 0) {
            $names = @($switches | ForEach-Object { "$($_.Name)" })
            $have = if ($names.Count -gt 0) { 'switches here: ' + ($names -join ', ') } else { 'no virtual switch exists' }
            Add-Row 'switch' $switchCheck 'fail' "not found ($have)" $newSwitch $true
        }
        elseif ("$($found[0].SwitchType)" -ine 'External') {
            Add-Row 'switch' $switchCheck 'fail' "exists but is $($found[0].SwitchType), not External" ("Make an External switch under another name and pass it with -SwitchName, or remove this one first with Remove-VMSwitch -Name '$quotedName'.`r`n" + $newSwitch) $true
        }
        else {
            Add-Row 'switch' $switchCheck 'pass' 'External' '' $true
        }
    }

    # --- 5. Git for Windows ------------------------------------------------
    $gitPath = Get-Fact $Facts 'GitPath'
    $gitFix = 'winget install --id Git.Git --source winget --silent'
    if ($null -eq $gitPath) {
        Add-Row 'git' 'Git for Windows is installed' 'fail' 'could not tell: the search for git.exe failed' $gitFix
    }
    elseif ("$gitPath" -eq '') {
        Add-Row 'git' 'Git for Windows is installed' 'fail' 'git.exe not found on PATH, in the default install folders or in the registry' $gitFix
    }
    else {
        Add-Row 'git' 'Git for Windows is installed' 'pass' "$gitPath"
    }

    # --- 6. The runner service ---------------------------------------------
    $runnerCheck = 'Actions runner service runs as an Administrator'
    $services = Get-Fact $Facts 'RunnerServices'
    $members = Get-Fact $Facts 'AdministratorsMembers'
    $computer = Get-Fact $Facts 'ComputerName'
    $registerFix = 'Register the runner: in the repository, Settings > Actions > Runners > New self-hosted runner, and follow the steps there. Run config.cmd with --runasservice and --windowslogonaccount set to a local Administrator account. See scripts/runner/README.md.'
    if ($null -eq $services) {
        Add-Row 'runner' $runnerCheck 'fail' 'could not tell: the list of services could not be read' $registerFix
    }
    elseif (@($services).Count -eq 0) {
        Add-Row 'runner' $runnerCheck 'fail' 'no service named actions.runner.* exists' $registerFix
    }
    else {
        # Lower-cased, with a leading .\ meaning this computer. Nested groups
        # are not followed: an account that is an Administrator only through a
        # group inside the Administrators group reads as not one.
        $normalize = {
            param($name)
            $text = "$name".Trim().ToLowerInvariant()
            if ($text.StartsWith('.\') -and $computer) { $text = "$("$computer".ToLowerInvariant())\" + $text.Substring(2) }
            return $text
        }
        $memberSet = $null
        if ($null -ne $members) { $memberSet = @(@($members) | ForEach-Object { & $normalize $_ }) }

        $passing = $null
        $verdicts = @()
        foreach ($service in @($services)) {
            $running = ("$($service.State)" -ieq 'Running')
            $account = "$($service.StartName)"
            $admin = $null
            if ($account -ieq 'LocalSystem') { $admin = $true }
            elseif ($account -match '^(NT AUTHORITY\\)?(NetworkService|LocalService)$' -or $account -match '^NT SERVICE\\') { $admin = $false }
            elseif ($null -ne $memberSet) { $admin = ($memberSet -contains (& $normalize $account)) }

            if ($running -and $admin -eq $true) { if ($null -eq $passing) { $passing = $service } }
            $verdicts += [pscustomobject]@{ Service = $service; Running = $running; Admin = $admin; Account = $account }
        }

        if ($passing) {
            Add-Row 'runner' $runnerCheck 'pass' "$($passing.Name) is running as $($passing.StartName)"
        }
        else {
            $descriptions = @()
            foreach ($v in $verdicts) {
                $parts = @("$($v.Service.State)")
                if ($null -eq $v.Admin) { $parts += "as $($v.Account), which could not be checked against the local Administrators" }
                elseif ($v.Admin -eq $true) { $parts += "as $($v.Account), an Administrator" }
                else { $parts += "as $($v.Account), not an Administrator" }
                $descriptions += "$($v.Service.Name): " + ($parts -join ' ')
            }
            $unreadable = (@($verdicts | Where-Object { $null -eq $_.Admin }).Count -gt 0)
            $prefix = if ($unreadable) { 'could not tell: ' } else { '' }
            $detail = $prefix + ($descriptions -join '; ') + ' (nested groups are not followed)'

            # The fix for the service nearest to passing.
            $nearest = @($verdicts | Where-Object { $_.Admin -eq $true } | Select-Object -First 1)
            if ($nearest.Count -eq 0) { $nearest = @($verdicts | Select-Object -First 1) }
            $near = $nearest[0]
            $svc = $near.Service.Name.Replace("'", "''")
            $runnerFix = @()
            if ($near.Admin -ne $true) {
                $runnerFix += "sc.exe config '$svc' obj= '.\<local administrator>' password= '<its password>'   # the runner must run as a local Administrator, not $($near.Account)"
            }
            if (-not $near.Running) { $runnerFix += "Start-Service -Name '$svc'" }
            elseif ($near.Admin -ne $true) { $runnerFix += "Restart-Service -Name '$svc'" }
            Add-Row 'runner' $runnerCheck 'fail' $detail ($runnerFix -join "`r`n")
        }
    }

    # --- 7. Room on each volume --------------------------------------------
    # The preflight of Initialize-AerieNode.ps1: each fixed disk costs its full
    # size, the template costs 4 GB only when its file is absent, charged per
    # volume, plus 2 GB of headroom. Exactly enough passes.
    $volumes = Get-Fact $Facts 'Volumes'
    $templatePresent = Get-Fact $Facts 'TemplatePresent'
    $demands = @(
        [pscustomobject]@{ Path = $OsDiskPath; Bytes = ([int64]$OsDiskSizeGB * 1GB); What = "${OsDiskSizeGB} GB OS disk" }
    )
    if ($DataDiskSizeGB -gt 0) {
        $demands += [pscustomobject]@{ Path = $DataDiskPath; Bytes = ([int64]$DataDiskSizeGB * 1GB); What = "${DataDiskSizeGB} GB data disk" }
    }
    $templateNote = ''
    if ($templatePresent -ne $true) {
        $demands += [pscustomobject]@{ Path = $TemplatePath; Bytes = [int64](4GB); What = '4 GB for the template build' }
        if ($null -eq $templatePresent) { $templateNote = ' (could not tell whether the template exists, so it is counted)' }
    }

    $groups = @{}
    $order = New-Object Collections.Generic.List[string]
    foreach ($demand in $demands) {
        $volume = $null
        if ($null -ne $volumes) { $volume = @(@($volumes) | Where-Object { "$($_.Path)" -ieq "$($demand.Path)" } | Select-Object -First 1) }
        $root = $null
        $free = $null
        if ($volume -and @($volume).Count -gt 0) {
            $root = $volume[0].Root
            $free = $volume[0].FreeBytes
        }
        $key = if ($root) { "$root".ToUpperInvariant() } else { "path:$($demand.Path)".ToUpperInvariant() }
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = [pscustomobject]@{ Root = $root; Paths = @(); Free = $free; Bytes = [int64]0; What = @() }
            $order.Add($key)
        }
        $groups[$key].Bytes += $demand.Bytes
        $groups[$key].What += $demand.What
        $groups[$key].Paths += "$($demand.Path)"
    }

    foreach ($key in $order) {
        $group = $groups[$key]
        $paths = ($group.Paths | Select-Object -Unique) -join ', '
        $label = if ($group.Root) { $group.Root } else { $paths }
        $check = "Room on $label"
        $needed = $group.Bytes + 2GB
        $neededText = [math]::Round($needed / 1GB, 1)
        $what = ($group.What -join ' + ') + ' + 2 GB headroom'
        if ($null -eq $group.Free) {
            $why = if ($group.Root) { "the free space on $($group.Root) could not be read" } else { "no local drive letter could be found for $paths" }
            Add-Row "space:$key" $check 'fail' "could not tell: $why; $neededText GB needed ($what)$templateNote" "Make sure $paths is on a local drive that exists, or point the storage paths at one (-VMStoragePath, -OsDiskPath, -DataDiskPath, -TemplatePath)."
        }
        elseif ($group.Free -lt $needed) {
            $haveText = [math]::Round($group.Free / 1GB, 1)
            Add-Row "space:$key" $check 'fail' "$haveText GB free, $neededText GB needed ($what)$templateNote" "Free about $([math]::Ceiling(($needed - $group.Free) / 1GB)) GB on $label, or point the storage paths at a volume with more room (-VMStoragePath, -OsDiskPath, -DataDiskPath, -TemplatePath)."
        }
        else {
            $haveText = [math]::Round($group.Free / 1GB, 1)
            Add-Row "space:$key" $check 'pass' "$haveText GB free, $neededText GB needed ($what)$templateNote"
        }
    }

    # --- Notes: the workflows fix these, so they never fail the run --------
    if ($modulePresent -eq $true) {
        Add-Row 'note-module' 'Hyper-V PowerShell module' 'note' 'present'
    }
    elseif ($modulePresent -eq $false) {
        Add-Row 'note-module' 'Hyper-V PowerShell module' 'note' 'missing. The workflows turn it on, and the switch row needs it' 'Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-Management-PowerShell'
    }
    else {
        Add-Row 'note-module' 'Hyper-V PowerShell module' 'note' 'could not tell whether it is present'
    }

    $openSsh = Get-Fact $Facts 'OpenSshPresent'
    if ($openSsh -eq $true) {
        Add-Row 'note-openssh' 'OpenSSH client' 'note' 'present'
    }
    elseif ($openSsh -eq $false) {
        Add-Row 'note-openssh' 'OpenSSH client' 'note' 'missing. The workflows install it' 'Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0'
    }
    else {
        Add-Row 'note-openssh' 'OpenSSH client' 'note' 'could not tell whether it is present'
    }

    $policy = Get-Fact $Facts 'ExecutionPolicy'
    if ($null -eq $policy) {
        Add-Row 'note-policy' 'Execution policy' 'note' 'could not tell what it is'
    }
    elseif ("$policy" -in @('Restricted', 'AllSigned', 'Undefined')) {
        Add-Row 'note-policy' 'Execution policy' 'note' "$policy for this account, which will not load a script file. The workflows raise it for the runner account" 'Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned'
    }
    else {
        Add-Row 'note-policy' 'Execution policy' 'note' "$policy"
    }

    return , $rows.ToArray()
}

# ---------------------------------------------------------------------------
# Part 3: print the table, then the fixes, then exit.
# ---------------------------------------------------------------------------
if ($FactsPath) {
    try {
        $facts = Get-Content -LiteralPath $FactsPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        Write-Host "Could not read the facts file '$FactsPath': $($_.Exception.Message)" -ForegroundColor Red
        exit 2
    }
}
else {
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        Write-Host 'This is not Windows, so most of what follows could not be read.' -ForegroundColor Yellow
    }
    $osPath = if ($OsDiskPath) { $OsDiskPath } else { $VMStoragePath }
    $dataPath = if ($DataDiskPath) { $DataDiskPath } else { $VMStoragePath }
    $facts = Get-HostReadinessFacts -SwitchName $SwitchName `
        -DiskPaths @($osPath, $dataPath, $TemplatePath) `
        -TemplateFile (Join-Path $TemplatePath (Get-TemplateFileName -Distro $Distro))
}

# No @() around the call: the report returns its array wrapped once, and @()
# would wrap it a second time.
$rows = Get-HostReadinessReport -Facts $facts -SwitchName $SwitchName -VMStoragePath $VMStoragePath `
    -OsDiskPath $OsDiskPath -DataDiskPath $DataDiskPath -TemplatePath $TemplatePath `
    -OsDiskSizeGB $OsDiskSizeGB -DataDiskSizeGB $DataDiskSizeGB

$checks = @($rows | Where-Object { $_.Status -ne 'note' })
$failed = @($rows | Where-Object { $_.Status -eq 'fail' })
$notes = @($rows | Where-Object { $_.Status -eq 'note' })

function Get-ResultLabel {
    param($Row)
    switch ($Row.Status) {
        'pass' { return 'pass' }
        'fail' { return 'FAIL' }
        default { return 'note' }
    }
}

# Padded by hand, with the detail last and unpadded, so a long detail wraps in
# the terminal instead of being cut off.
$width = (@($rows | ForEach-Object { $_.Check.Length }) | Measure-Object -Maximum).Maximum
Write-Host ''
Write-Host 'Host readiness for building a node'
Write-Host ''
Write-Host ('  ' + 'Check'.PadRight($width) + '  ' + 'Result' + '  ' + 'Detail')
Write-Host ('  ' + ('-' * $width) + '  ' + '------' + '  ' + '------')
foreach ($row in $rows) {
    $label = Get-ResultLabel $row
    $colour = switch ($row.Status) { 'pass' { 'Green' } 'fail' { 'Red' } default { 'Yellow' } }
    Write-Host ('  ' + $row.Check.PadRight($width) + '  ' + $label.PadRight(6) + '  ' + $row.Detail) -ForegroundColor $colour
}

$elevated = ((Get-Fact $facts 'IsElevated') -eq $true)
$needElevationRows = @($rows | Where-Object { $_.NeedsElevation })
if (-not $elevated -and $needElevationRows.Count -gt 0) {
    Write-Host ''
    Write-Host 'This is not an elevated session. These rows need one, and count as not passed until they are read in one:' -ForegroundColor Yellow
    foreach ($row in $needElevationRows) { Write-Host "  - $($row.Check)" -ForegroundColor Yellow }
    Write-Host 'Open Windows PowerShell as Administrator and run this again.' -ForegroundColor Yellow
}

if ($failed.Count -gt 0) {
    Write-Host ''
    Write-Host 'What to do:' -ForegroundColor Red
    foreach ($row in $failed) {
        Write-Host "  $($row.Check)" -ForegroundColor Red
        foreach ($line in ($row.Fix -split "`r?`n")) { if ($line) { Write-Host "      $line" } }
    }
}

$noteFixes = @($notes | Where-Object { $_.Fix })
if ($noteFixes.Count -gt 0) {
    Write-Host ''
    Write-Host 'Notes. The workflows fix these, so they do not fail this run. By hand:'
    foreach ($row in $noteFixes) {
        Write-Host "  $($row.Check)"
        foreach ($line in ($row.Fix -split "`r?`n")) { Write-Host "      $line" }
    }
}

Write-Host ''
if ($failed.Count -gt 0) {
    Write-Host "Not ready: $($failed.Count) of $($checks.Count) check(s) did not pass. Nothing on this computer was changed." -ForegroundColor Red
    exit 1
}
Write-Host "Ready: all $($checks.Count) check(s) passed. Nothing on this computer was changed." -ForegroundColor Green
exit 0
