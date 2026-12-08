<#
.SYNOPSIS
    Drains a Hyper-V VM's COM1 named pipe and ships each line to the log
    receiver's /api/vm-console-logs, so it flows into the existing
    fluent-bit -> OpenSearch pipeline instead of (or in addition to) vmconnect.

.DESCRIPTION
    Registered as a per-VM Scheduled Task by Register-VmConsoleLogShipper.ps1
    (called from New-AerieVM.ps1) - not meant to be run standalone except for
    debugging a shipper that isn't delivering lines.

    Hyper-V's worker process owns the named pipe as its server side only
    while the VM is running (see New-AerieVM.ps1's Set-VMComPort call), so
    this reconnects in a loop rather than treating a connect failure or a
    mid-stream disconnect (VM stopped/recreated) as fatal.

    Lines are also written to -LogFilePath on the host. OpenSearch is the
    better place to read them from, but it's reachable only once the rest of
    Aviary is up and the VM has a working network - and the boots worth
    reading are exactly the ones where neither is true. cloud-init prints its
    datasource, the host key fingerprints, and the authorized-keys
    fingerprints to this console, which makes a local copy the one diagnostic
    that survives a node that never reaches the LAN at all.
#>
param(
    [Parameter(Mandatory)][string]$VMName,
    [Parameter(Mandatory)][string]$PipeName,
    [Parameter(Mandatory)][string]$IngestUrl,
    [Parameter(Mandatory)][string]$Token,
    [string]$LogFilePath
)

$ErrorActionPreference = 'Stop'

# This task runs for the VM's lifetime - months - so the on-disk copy needs a
# ceiling. One rollover keeps the current boot plus the previous window,
# which is as far back as any of this is useful.
$MaxLogBytes = 32MB

function Write-ConsoleLine {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)

    if (-not $LogFilePath) { return }
    try {
        if ((Test-Path $LogFilePath) -and (Get-Item $LogFilePath).Length -ge $MaxLogBytes) {
            Move-Item -Path $LogFilePath -Destination "$LogFilePath.1" -Force
        }
        # Round-trip ('o') rather than a hand-rolled format string: 'T' and
        # 'Z' aren't custom format specifiers, so spelling ISO-8601 out by
        # hand is a FormatException waiting to happen.
        Add-Content -Path $LogFilePath -Value ('{0} {1}' -f (Get-Date).ToUniversalTime().ToString('o'), $Line)
    }
    catch {
        # Never let the local copy take down the shipper - OpenSearch is
        # still the primary sink.
        Write-Warning "console log write to '$LogFilePath' failed: $($_.Exception.Message)"
    }
}

# Batched rather than one HTTP call per line - a chatty boot (kernel +
# cloud-init) can produce hundreds of lines a second.
$FlushEvery = 20
$FlushIntervalSeconds = 5

Add-Type -AssemblyName System.Net.Http
$httpClient = [System.Net.Http.HttpClient]::new()
$httpClient.DefaultRequestHeaders.Add('X-Vm-Log-Token', $Token)
$httpClient.Timeout = [TimeSpan]::FromSeconds(10)

function Send-LineBatch {
    param([string[]]$Lines)

    if ($Lines.Count -eq 0) { return }

    # Built by joining individually-serialized entries rather than
    # `$entries | ConvertTo-Json`, which on a single-element array collapses
    # to a bare JSON object instead of a one-element array on Windows
    # PowerShell 5.1.
    $entries = $Lines | ForEach-Object {
        [PSCustomObject]@{ vmName = $VMName; line = $_; hostName = $env:COMPUTERNAME } | ConvertTo-Json -Compress
    }
    $json = '[' + ($entries -join ',') + ']'

    try {
        $content = [System.Net.Http.StringContent]::new($json, [System.Text.Encoding]::UTF8, 'application/json')
        $response = $httpClient.PostAsync($IngestUrl, $content).GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) {
            Write-Warning "vm-console-logs POST returned $($response.StatusCode)"
        }
    }
    catch {
        Write-Warning "vm-console-logs POST failed: $($_.Exception.Message)"
    }
}

while ($true) {
    $pipe = $null
    $reader = $null
    try {
        $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', $PipeName, [System.IO.Pipes.PipeDirection]::In)
        $pipe.Connect(30000)
        $reader = [System.IO.StreamReader]::new($pipe)

        $buffer = [System.Collections.Generic.List[string]]::new()
        $lastFlush = Get-Date
        while ($pipe.IsConnected) {
            # Blocks until a line is available or the pipe breaks - fine
            # here since flushing on a timer would otherwise need a second
            # thread just to notice the pipe went away.
            $line = $reader.ReadLine()
            if ($null -eq $line) { break }
            $buffer.Add($line)
            # Written through immediately rather than on the batch flush: a
            # VM that panics mid-boot is precisely when the last few lines
            # matter, and they'd be the ones still sitting in $buffer.
            Write-ConsoleLine -Line $line

            if ($buffer.Count -ge $FlushEvery -or ((Get-Date) - $lastFlush).TotalSeconds -ge $FlushIntervalSeconds) {
                Send-LineBatch -Lines $buffer
                $buffer.Clear()
                $lastFlush = Get-Date
            }
        }
        if ($buffer.Count -gt 0) { Send-LineBatch -Lines $buffer }
    }
    catch {
        Write-Warning "console pipe '$PipeName' error: $($_.Exception.Message)"
    }
    finally {
        if ($reader) { $reader.Dispose() }
        if ($pipe) { $pipe.Dispose() }
    }
    Start-Sleep -Seconds 5
}
