# The assertions the scripts/tests/*.test.ps1 files share. No Pester: a test is
# a plain script that throws on the first failure, so `pwsh -File` is its whole
# runner and a non-zero exit is its whole report.

function Assert-True {
    param($Condition, [Parameter(Mandatory)][string]$Message)
    if (-not $Condition) { throw "FAILED: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [Parameter(Mandatory)][string]$Message)
    if ($Expected -cne $Actual) {
        throw "FAILED: $Message`n  expected: $Expected`n  actual:   $Actual"
    }
}

function Assert-Match {
    param([string]$Text, [Parameter(Mandatory)][string]$Pattern, [Parameter(Mandatory)][string]$Message)
    if ($Text -notmatch $Pattern) {
        throw "FAILED: $Message`n  wanted a match for: $Pattern`n  in: $Text"
    }
}

function Assert-Throws {
    <#
    .SYNOPSIS
        The script block must throw, and its message must match -Pattern.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$Block,
        [Parameter(Mandatory)][string]$Pattern,
        [Parameter(Mandatory)][string]$Message
    )
    $thrown = $null
    try { & $Block | Out-Null } catch { $thrown = $_.Exception.Message }
    if ($null -eq $thrown) { throw "FAILED: $Message`n  nothing was thrown" }
    if ($thrown -notmatch $Pattern) {
        throw "FAILED: $Message`n  wanted a throw matching: $Pattern`n  got: $thrown"
    }
}

function New-TestDirectory {
    $path = Join-Path ([IO.Path]::GetTempPath()) "aerie-script-test-$([Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $path | Out-Null
    return $path
}

function Complete-Test {
    param([Parameter(Mandatory)][string]$Name)
    Write-Host "ok - $Name"
}
