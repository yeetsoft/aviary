# scripts/runner/Test-HostReadiness.ps1, run as a child process against invented
# facts (-FactsPath), so the real table and the real exit code are what is
# tested - no Windows, no Hyper-V, no runner.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')

$script = Join-Path $PSScriptRoot '../runner/Test-HostReadiness.ps1'
$work = New-TestDirectory
$GB = [int64]1GB
$pwshPath = (Get-Process -Id $PID).Path

# A host that passes everything: the defaults of the script, 400 GB free on D:.
function New-GoodFacts {
    [ordered]@{
        ComputerName           = 'TESTBOX'
        IsElevated             = $true
        EditionId              = 'Professional'
        Is64BitOS              = $true
        HypervisorPresent      = $true
        FirmwareVirtualization = $false
        HyperVFeatureState     = 'Enabled'
        HyperVModulePresent    = $true
        Switches               = @(@{ Name = 'ExternalSwitch'; SwitchType = 'External' })
        SwitchError            = $null
        GitPath                = 'C:\Program Files\Git\cmd\git.exe'
        RunnerServices         = @(@{ Name = 'actions.runner.owner-repo.testbox'; State = 'Running'; StartName = 'LocalSystem' })
        AdministratorsMembers  = @('TESTBOX\Administrator')
        Volumes                = @(
            @{ Path = 'D:\aerie\VMs'; Root = 'D:\'; FreeBytes = (400 * $GB) },
            @{ Path = 'D:\aerie\vm-templates'; Root = 'D:\'; FreeBytes = (400 * $GB) }
        )
        TemplatePresent        = $true
        OpenSshPresent         = $true
        ExecutionPolicy        = 'RemoteSigned'
    }
}

# Runs the script on the facts, with the given overrides and extra arguments.
# Returns the output as one string and the real exit code.
function Invoke-Readiness {
    param([hashtable]$Override = @{}, [string[]]$Arguments = @())
    $facts = New-GoodFacts
    foreach ($key in $Override.Keys) { $facts[$key] = $Override[$key] }
    $file = Join-Path $work "facts-$([Guid]::NewGuid().ToString('N')).json"
    ($facts | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $file -Encoding UTF8
    $output = & $pwshPath -NoProfile -NonInteractive -File $script -FactsPath $file @Arguments 2>&1 | Out-String
    [pscustomobject]@{ Output = $output; Code = $LASTEXITCODE }
}

# The table line that starts with the check's name.
function Get-Line {
    param($Run, [string]$Check)
    $lines = @($Run.Output -split "`r?`n" | Where-Object { $_ -match ('^  ' + [regex]::Escape($Check)) })
    if ($lines.Count -eq 0) { throw "FAILED: no table line for '$Check' in:`n$($Run.Output)" }
    return $lines[0]
}

function Assert-Row {
    param($Run, [string]$Check, [string]$Result, [string]$Message)
    $line = Get-Line $Run $Check
    if ($line -cnotmatch ('\s' + $Result + '\s')) { throw "FAILED: $Message`n  wanted '$Result' on: $line" }
}

function Assert-Exit {
    param($Run, [int]$Code, [string]$Message)
    if ($Run.Code -ne $Code) { throw "FAILED: $Message`n  exit code was $($Run.Code), wanted $Code`n$($Run.Output)" }
}

$edition = 'Windows edition can run Hyper-V'
$firmware = 'Virtualization is on in the firmware'
$hypervisor = 'Hyper-V hypervisor is running'
$switch = "External virtual switch 'ExternalSwitch'"
$git = 'Git for Windows is installed'
$runner = 'Actions runner service runs as an Administrator'

try {
    # --- 1. All good: exit 0, every check in the table, no fix lines --------
    $run = Invoke-Readiness
    Assert-Exit $run 0 'a host that passes everything exits 0'
    foreach ($check in @($edition, $firmware, $hypervisor, $switch, $git, $runner, 'Room on D:\')) {
        Assert-Row $run $check 'pass' "'$check' is in the table and passes"
    }
    foreach ($note in @('Hyper-V PowerShell module', 'OpenSSH client', 'Execution policy')) {
        Assert-Row $run $note 'note' "'$note' is a note row"
    }
    Assert-True ($run.Output -notmatch 'What to do') 'no fix section when everything passed'
    Assert-True ($run.Output -notmatch 'FAIL') 'no row failed'
    Assert-Match $run.Output 'Nothing on this computer was changed' 'the script says it changed nothing'

    # --- 2. Everything bad: exit 1, every check fails, every fix is named ---
    $bad = @{
        EditionId = 'Core'; Is64BitOS = $false
        HypervisorPresent = $false; FirmwareVirtualization = $false; HyperVFeatureState = 'Disabled'
        Switches = @(); GitPath = ''; RunnerServices = @()
        Volumes = @(
            @{ Path = 'D:\aerie\VMs'; Root = 'D:\'; FreeBytes = 0 },
            @{ Path = 'D:\aerie\vm-templates'; Root = 'D:\'; FreeBytes = 0 }
        )
        TemplatePresent = $false
    }
    $run = Invoke-Readiness $bad
    Assert-Exit $run 1 'a host that fails everything exits 1'
    foreach ($check in @($edition, $firmware, $hypervisor, $switch, $git, $runner, 'Room on D:\')) {
        Assert-Row $run $check 'FAIL' "'$check' fails"
    }
    $failLines = @($run.Output -split "`r?`n" | Where-Object { $_ -cmatch '^  .+\sFAIL\s' })
    Assert-Equal 7 $failLines.Count 'the run did not stop at the first failure: seven rows failed'
    Assert-Match $run.Output 'What to do' 'the fixes follow the table'
    Assert-Match $run.Output 'Upgrade to Windows Pro' 'the edition fix is named'
    Assert-Match $run.Output 'Intel Virtualization Technology' 'the firmware fix is named'
    Assert-Match $run.Output 'Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All' 'the hypervisor fix is a command'
    Assert-Match $run.Output "New-VMSwitch -Name 'ExternalSwitch' -NetAdapterName '<adapter name>' -AllowManagementOS" 'the switch fix is a command'
    Assert-Match $run.Output 'winget install --id Git.Git' 'the git fix is a command'
    Assert-Match $run.Output '--windowslogonaccount' 'the runner fix names how to register it'
    Assert-Match $run.Output 'Free about 306 GB on D:\\' 'the space fix names the shortfall'

    # --- 3. Home edition and 32-bit ----------------------------------------
    $run = Invoke-Readiness @{ EditionId = 'Core' }
    Assert-Row $run $edition 'FAIL' 'Windows Home fails'
    Assert-Match (Get-Line $run $edition) 'Home edition' 'the row says why'
    Assert-Exit $run 1 'a Home edition fails the run'
    $run = Invoke-Readiness @{ EditionId = 'CoreN' }
    Assert-Row $run $edition 'FAIL' 'Windows Home N fails'
    $run = Invoke-Readiness @{ Is64BitOS = $false }
    Assert-Row $run $edition 'FAIL' '32-bit Windows fails'
    Assert-Match (Get-Line $run $edition) '32-bit' 'the row says it is 32-bit'
    $run = Invoke-Readiness @{ EditionId = 'ServerStandard' }
    Assert-Row $run $edition 'pass' 'a Server edition passes'
    $run = Invoke-Readiness @{ EditionId = $null }
    Assert-Row $run $edition 'FAIL' 'an unreadable edition fails'
    Assert-Match (Get-Line $run $edition) 'could not tell' 'and says it could not tell'

    # --- 4. Firmware --------------------------------------------------------
    $run = Invoke-Readiness @{ HypervisorPresent = $true; FirmwareVirtualization = $false }
    Assert-Row $run $firmware 'pass' 'a running hypervisor passes the firmware row even when the field reads False'
    $run = Invoke-Readiness @{ HypervisorPresent = $false; FirmwareVirtualization = $true }
    Assert-Row $run $firmware 'pass' 'firmware on with the hypervisor off passes the firmware row'
    Assert-Row $run $hypervisor 'FAIL' 'and the hypervisor row fails'
    $run = Invoke-Readiness @{ HypervisorPresent = $false; FirmwareVirtualization = $null }
    Assert-Row $run $firmware 'FAIL' 'an unreadable firmware field fails'
    Assert-Match (Get-Line $run $firmware) 'could not tell' 'and says it could not tell'
    $run = Invoke-Readiness @{ HypervisorPresent = $false; FirmwareVirtualization = $false }
    Assert-Row $run $firmware 'FAIL' 'firmware off fails'
    $run = Invoke-Readiness @{ HypervisorPresent = $null; FirmwareVirtualization = $true }
    Assert-Row $run $hypervisor 'FAIL' 'an unreadable hypervisor fails'
    Assert-Match (Get-Line $run $hypervisor) 'could not tell' 'and says it could not tell'

    # The hypervisor fix tells a restart from an enable.
    $run = Invoke-Readiness @{ HypervisorPresent = $false; HyperVFeatureState = 'Enabled' }
    Assert-Match $run.Output 'enabled but not running: restart' 'an enabled feature that is not running needs a restart'

    # --- 5. Switch ----------------------------------------------------------
    $run = Invoke-Readiness @{ Switches = @() }
    Assert-Row $run $switch 'FAIL' 'no switch fails'
    Assert-Match (Get-Line $run $switch) 'not found' 'the row says it was not found'
    $run = Invoke-Readiness @{ Switches = @(@{ Name = 'ExternalSwitch'; SwitchType = 'Internal' }) }
    Assert-Row $run $switch 'FAIL' 'an Internal switch fails'
    Assert-Match (Get-Line $run $switch) 'Internal, not External' 'the row says it is Internal'
    $run = Invoke-Readiness @{ Switches = @(@{ Name = 'Other'; SwitchType = 'External' }) }
    Assert-Row $run $switch 'FAIL' 'an External switch of another name fails'
    Assert-Match (Get-Line $run $switch) 'Other' 'the row names the switches that do exist'
    $run = Invoke-Readiness @{ Switches = @(@{ Name = 'LanSwitch'; SwitchType = 'External' }) } @('-SwitchName', 'LanSwitch')
    Assert-Row $run "External virtual switch 'LanSwitch'" 'pass' '-SwitchName is honoured'
    $run = Invoke-Readiness @{ Switches = @(@{ Name = 'LanSwitch'; SwitchType = 'External' }) }
    Assert-Row $run $switch 'FAIL' 'the default name is not LanSwitch'

    $run = Invoke-Readiness @{ IsElevated = $false; Switches = $null }
    Assert-Row $run $switch 'FAIL' 'a switch list that needs elevation fails'
    Assert-Match (Get-Line $run $switch) 'could not tell' 'and says it could not tell'
    Assert-Match (Get-Line $run $switch) 'elevated' 'and names elevation'
    Assert-Match $run.Output 'not an elevated session' 'the script says which rows need an elevated session'
    Assert-Row $run $edition 'pass' 'without elevation the other rows are still reported'
    Assert-Row $run $git 'pass' 'without elevation the git row is still reported'
    Assert-Exit $run 1 'an unread switch row fails the run'

    $run = Invoke-Readiness @{ Switches = $null; SwitchError = 'access denied' }
    Assert-Match (Get-Line $run $switch) 'access denied' 'a Get-VMSwitch error is in the row'
    $run = Invoke-Readiness @{ Switches = $null; HyperVModulePresent = $false }
    Assert-Match (Get-Line $run $switch) 'Hyper-V PowerShell module is missing' 'a missing module is named as the reason'
    Assert-Row $run 'Hyper-V PowerShell module' 'note' 'and the module itself is only a note'

    # --- 6. Runner ----------------------------------------------------------
    function New-Runner { param($State, $Account) @{ Name = 'actions.runner.owner-repo.testbox'; State = $State; StartName = $Account } }
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' 'LocalSystem') }
    Assert-Row $run $runner 'pass' 'a running LocalSystem runner passes'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' 'NT AUTHORITY\NetworkService') }
    Assert-Row $run $runner 'FAIL' 'NetworkService never passes'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' 'NT AUTHORITY\LocalService') }
    Assert-Row $run $runner 'FAIL' 'LocalService never passes'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' 'TESTBOX\builder'); AdministratorsMembers = @('TESTBOX\Administrator', 'TESTBOX\builder') }
    Assert-Row $run $runner 'pass' 'a named account that is a local Administrator passes'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' '.\builder'); AdministratorsMembers = @('TESTBOX\Administrator', 'TESTBOX\Builder') }
    Assert-Row $run $runner 'pass' 'a .\ account is matched to this computer, without regard to case'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' 'TESTBOX\builder'); AdministratorsMembers = @('TESTBOX\Administrator') }
    Assert-Row $run $runner 'FAIL' 'a named account that is not listed fails'
    Assert-Match (Get-Line $run $runner) 'not an Administrator' 'and says so'
    Assert-Match (Get-Line $run $runner) 'nested groups are not followed' 'and admits it does not follow nested groups'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Running' 'TESTBOX\builder'); AdministratorsMembers = $null }
    Assert-Row $run $runner 'FAIL' 'an unreadable Administrators group fails'
    Assert-Match (Get-Line $run $runner) 'could not tell' 'and says it could not tell'
    $run = Invoke-Readiness @{ RunnerServices = @(New-Runner 'Stopped' 'LocalSystem') }
    Assert-Row $run $runner 'FAIL' 'a stopped runner fails'
    Assert-Match $run.Output "Start-Service -Name 'actions.runner.owner-repo.testbox'" 'the fix starts it'
    $run = Invoke-Readiness @{ RunnerServices = @() }
    Assert-Row $run $runner 'FAIL' 'no runner service fails'
    Assert-Match (Get-Line $run $runner) 'no service named actions.runner' 'and says none exists'
    $run = Invoke-Readiness @{ RunnerServices = $null }
    Assert-Row $run $runner 'FAIL' 'an unreadable service list fails'
    Assert-Match (Get-Line $run $runner) 'could not tell' 'and says it could not tell'
    $two = @(
        @{ Name = 'actions.runner.owner-repo.alpha'; State = 'Stopped'; StartName = 'NT AUTHORITY\NetworkService' },
        @{ Name = 'actions.runner.owner-repo.beta'; State = 'Running'; StartName = 'LocalSystem' }
    )
    $run = Invoke-Readiness @{ RunnerServices = $two }
    Assert-Row $run $runner 'pass' 'one good runner of two is enough'
    Assert-Match (Get-Line $run $runner) 'actions.runner.owner-repo.beta' 'and the row names it'

    # --- 7. Space -----------------------------------------------------------
    function New-Vol { param($Path, $Root, [int64]$Free) @{ Path = $Path; Root = $Root; FreeBytes = $Free } }
    $one = '-DataDiskSizeGB', '0'
    # OS disk only, template present: 100 GB + 2 GB headroom = 102 GB.
    $run = Invoke-Readiness @{ Volumes = @((New-Vol 'D:\aerie\VMs' 'D:\' (102 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (102 * $GB))) } $one
    Assert-Row $run 'Room on D:\' 'pass' 'exactly 102 GB free passes'
    $run = Invoke-Readiness @{ Volumes = @((New-Vol 'D:\aerie\VMs' 'D:\' (102 * $GB - 1)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (102 * $GB - 1))) } $one
    Assert-Row $run 'Room on D:\' 'FAIL' 'one byte less fails'
    Assert-Exit $run 1 'and fails the run'

    # Both disks on one volume, template present: 302 GB.
    $run = Invoke-Readiness @{ Volumes = @((New-Vol 'D:\aerie\VMs' 'D:\' (302 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (302 * $GB))) }
    Assert-Row $run 'Room on D:\' 'pass' 'both disks and headroom on one volume pass at 302 GB'
    $run = Invoke-Readiness @{ Volumes = @((New-Vol 'D:\aerie\VMs' 'D:\' (301 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (301 * $GB))) }
    Assert-Row $run 'Room on D:\' 'FAIL' 'both disks and headroom on one volume fail at 301 GB'

    # Split volumes are charged apart: one row each.
    $split = @('-OsDiskPath', 'E:\os', '-DataDiskPath', 'F:\data')
    $vols = @((New-Vol 'E:\os' 'E:\' (102 * $GB)), (New-Vol 'F:\data' 'F:\' (202 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (1 * $GB)))
    $run = Invoke-Readiness @{ Volumes = $vols } $split
    Assert-Row $run 'Room on E:\' 'pass' 'the OS volume is charged the OS disk alone'
    Assert-Row $run 'Room on F:\' 'pass' 'the data volume is charged the data disk alone'
    Assert-True ($run.Output -notmatch 'Room on D:') 'a template that is present charges nothing, so its volume has no row'
    Assert-Exit $run 0 'split volumes that each have room pass the run'
    $vols = @((New-Vol 'E:\os' 'E:\' (102 * $GB)), (New-Vol 'F:\data' 'F:\' (202 * $GB - 1)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (1 * $GB)))
    $run = Invoke-Readiness @{ Volumes = $vols } $split
    Assert-Row $run 'Room on E:\' 'pass' 'the OS volume still passes'
    Assert-Row $run 'Room on F:\' 'FAIL' 'the data volume fails one byte short'

    # The template costs 4 GB (plus its own 2 GB headroom) only when absent.
    $tvols = @((New-Vol 'D:\aerie\VMs' 'D:\' (400 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'E:\' (6 * $GB)))
    $run = Invoke-Readiness @{ TemplatePresent = $false; Volumes = $tvols } @('-TemplatePath', 'D:\aerie\vm-templates')
    Assert-Row $run 'Room on E:\' 'pass' 'an absent template needs 6 GB on its own volume, and 6 GB passes'
    $tvols = @((New-Vol 'D:\aerie\VMs' 'D:\' (400 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'E:\' (6 * $GB - 1)))
    $run = Invoke-Readiness @{ TemplatePresent = $false; Volumes = $tvols }
    Assert-Row $run 'Room on E:\' 'FAIL' 'an absent template fails one byte short of 6 GB'
    # Absent, on the same volume as the disks: 100 + 200 + 4 + 2.
    $same = @((New-Vol 'D:\aerie\VMs' 'D:\' (306 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (306 * $GB)))
    $run = Invoke-Readiness @{ TemplatePresent = $false; Volumes = $same }
    Assert-Row $run 'Room on D:\' 'pass' 'the template build is added to the volume it shares with the disks'
    $same = @((New-Vol 'D:\aerie\VMs' 'D:\' (305 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (305 * $GB)))
    $run = Invoke-Readiness @{ TemplatePresent = $false; Volumes = $same }
    Assert-Row $run 'Room on D:\' 'FAIL' 'and fails at 305 GB'

    # The sizes are parameters.
    $run = Invoke-Readiness @{ Volumes = @((New-Vol 'D:\aerie\VMs' 'D:\' (62 * $GB)), (New-Vol 'D:\aerie\vm-templates' 'D:\' (62 * $GB))) } @('-OsDiskSizeGB', '20', '-DataDiskSizeGB', '40')
    Assert-Row $run 'Room on D:\' 'pass' '-OsDiskSizeGB and -DataDiskSizeGB are honoured'

    # Unreadable space fails.
    $unread = @(@{ Path = 'D:\aerie\VMs'; Root = 'D:\'; FreeBytes = $null }, @{ Path = 'D:\aerie\vm-templates'; Root = 'D:\'; FreeBytes = $null })
    $run = Invoke-Readiness @{ Volumes = $unread }
    Assert-Row $run 'Room on D:\' 'FAIL' 'a volume whose free space cannot be read fails'
    Assert-Match (Get-Line $run 'Room on D:\') 'could not tell' 'and says it could not tell'

    # --- 8. Notes print and leave the exit at 0 -----------------------------
    $run = Invoke-Readiness @{ HyperVModulePresent = $false; Switches = @(@{ Name = 'ExternalSwitch'; SwitchType = 'External' }); OpenSshPresent = $false; ExecutionPolicy = 'Restricted' }
    Assert-Exit $run 0 'notes do not fail the run'
    Assert-Row $run 'Hyper-V PowerShell module' 'note' 'the module is a note'
    Assert-Row $run 'OpenSSH client' 'note' 'OpenSSH is a note'
    Assert-Row $run 'Execution policy' 'note' 'the execution policy is a note'
    Assert-Match $run.Output 'Add-WindowsCapability -Online -Name OpenSSH.Client' 'the OpenSSH fix is printed'
    Assert-Match $run.Output 'Microsoft-Hyper-V-Management-PowerShell' 'the module fix is printed'
    Assert-Match $run.Output 'Set-ExecutionPolicy -Scope CurrentUser' 'the policy fix is printed'
    Assert-True ($run.Output -notmatch 'What to do') 'and none of them is under the failures'
    $run = Invoke-Readiness @{ ExecutionPolicy = 'AllSigned' }
    Assert-Match (Get-Line $run 'Execution policy') 'AllSigned' 'AllSigned is a note too'

    # A facts file that cannot be read is neither a pass nor a fail of a check.
    $missing = & $pwshPath -NoProfile -NonInteractive -File $script -FactsPath (Join-Path $work 'nope.json') 2>&1 | Out-String
    Assert-Equal 2 $LASTEXITCODE 'an unreadable facts file exits 2'
    Assert-Match $missing 'Could not read the facts file' 'and says so'

    # --- 9. One file, plain ASCII, nothing that needs a checkout ------------
    $bytes = [IO.File]::ReadAllBytes((Resolve-Path $script).Path)
    $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count
    Assert-Equal 0 $nonAscii 'the script is ASCII only'
    $text = [Text.Encoding]::ASCII.GetString($bytes)
    Assert-True ($text -notmatch '(?im)^\s*#Requires\s+-Modules') 'the script has no #Requires -Modules'
    Assert-True ($text -notmatch '(?im)^\s*#Requires\s+-RunAsAdministrator') 'the script has no #Requires -RunAsAdministrator'
    Assert-True ($text -notmatch '\$PSScriptRoot') 'the script reads nothing beside itself'
    Assert-True ($text -notmatch '(?m)^\s*\.\s+[''"\$.(]') 'the script dot-sources nothing'
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Complete-Test 'Test-HostReadiness: one table, every check, the right fix, and an exit code that means passed'
