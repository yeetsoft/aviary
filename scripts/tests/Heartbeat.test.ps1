# The heartbeat script (deploy/cluster/observability/config/provisioning/
# heartbeat.sh) against local stand-ins - no cluster, no network:
#
#   - the ingress is a TLS listener in this process, with a certificate made
#     here and trusted through CURL_CA_BUNDLE; a second certificate is the bad
#     one; a port nobody listens on is an ingress that gives no HTTP answer
#   - the address is a plain listener that records the request it was sent
#   - DNS is a fake `nslookup` placed first on PATH
#
# Every row of the script's table is a case below, with the number of calls the
# address saw: one or none. The address carries a token that is looked for in
# every run's output.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')

$script:repoRoot = Resolve-Path (Join-Path $PSScriptRoot '../..')
$script:heartbeat = (Join-Path $repoRoot 'deploy/cluster/observability/config/provisioning/heartbeat.sh') -replace '\\', '/'

foreach ($tool in 'bash', 'curl', 'timeout') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "heartbeat test needs '$tool' on PATH" }
}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;

// A one-purpose HTTP server on a loopback port. With a certificate it speaks
// TLS (the ingress); without one it is plain (the address). It records every
// request it fully reads, headers and body, and answers each with StatusCode.
public class HeartbeatStub : IDisposable
{
    private readonly TcpListener listener;
    private readonly X509Certificate2 certificate;
    private readonly List<string> requests = new List<string>();
    private int accepted;
    private volatile bool stopped;

    public int Port;
    public int StatusCode = 200;
    // The first N connections are closed without an answer: one slow answer.
    public int DropFirst = 0;

    public HeartbeatStub(X509Certificate2 certificate)
    {
        this.certificate = certificate;
        listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        Thread thread = new Thread(Loop);
        thread.IsBackground = true;
        thread.Start();
    }

    public string[] Requests()
    {
        lock (requests) { return requests.ToArray(); }
    }

    private void Loop()
    {
        while (!stopped)
        {
            TcpClient client;
            try { client = listener.AcceptTcpClient(); }
            catch { return; }
            ThreadPool.QueueUserWorkItem(delegate { Handle(client); });
        }
    }

    private void Handle(TcpClient client)
    {
        try
        {
            using (client)
            {
                int number = Interlocked.Increment(ref accepted);
                if (number <= DropFirst) { return; }
                Stream stream = client.GetStream();
                if (certificate != null)
                {
                    SslStream tls = new SslStream(stream, false);
                    tls.AuthenticateAsServer(certificate);
                    stream = tls;
                }
                MemoryStream received = new MemoryStream();
                byte[] one = new byte[1];
                int tail = 0;
                while (tail < 4)
                {
                    if (stream.Read(one, 0, 1) != 1) { return; }
                    received.WriteByte(one[0]);
                    byte b = one[0];
                    tail = ((b == 13 && (tail == 0 || tail == 2)) || (b == 10 && (tail == 1 || tail == 3))) ? tail + 1 : (b == 13 ? 1 : 0);
                }
                string head = Encoding.ASCII.GetString(received.ToArray());
                int length = 0;
                foreach (string line in head.Split(new string[] { "\r\n" }, StringSplitOptions.None))
                {
                    if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                    {
                        length = int.Parse(line.Substring(15).Trim());
                    }
                }
                byte[] body = new byte[length];
                int got = 0;
                while (got < length)
                {
                    int n = stream.Read(body, got, length - got);
                    if (n <= 0) { break; }
                    got += n;
                }
                lock (requests) { requests.Add(head + Encoding.ASCII.GetString(body, 0, got)); }
                byte[] reply = Encoding.ASCII.GetBytes("HTTP/1.1 " + StatusCode + " Stub\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                stream.Write(reply, 0, reply.Length);
                stream.Flush();
            }
        }
        catch { }
    }

    public void Dispose()
    {
        stopped = true;
        try { listener.Stop(); } catch { }
    }
}
'@

function New-TestCertificate {
    param([Parameter(Mandatory)][string]$DnsName)
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        "CN=$DnsName", $rsa, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $names = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
    $names.AddDnsName($DnsName)
    $request.CertificateExtensions.Add($names.Build())
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true, $false, 0, $true))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
            [Security.Cryptography.X509Certificates.X509KeyUsageFlags]'DigitalSignature, KeyEncipherment, KeyCertSign', $true))
    $made = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(1))
    [pscustomobject]@{
        Certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new($made.Export('Pfx'))
        Pem         = $made.ExportCertificatePem()
    }
}

function ConvertTo-ShellPath { param([string]$Path) return $Path -replace '\\', '/' }

# A port nothing listens on: the ingress that gives no HTTP answer.
function Get-ClosedPort {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $probe.Start()
    $port = ([Net.IPEndPoint]$probe.LocalEndpoint).Port
    $probe.Stop()
    return $port
}

# curl built on Schannel (a Windows build) takes its trust from the Windows
# store and ignores CURL_CA_BUNDLE, so it cannot be told to trust the
# certificate made here. The cases that need a trusted certificate say so with
# -NeedsTrust and are skipped there, loudly; CI's curl (OpenSSL) runs them.
$script:trustsBundle = -not ((curl --version 2>&1 | Out-String) -match 'Schannel')
$script:skipped = @()

$hatchHost = 'hatch.test.invalid'
$workDir = New-TestDirectory
$goodCertificate = New-TestCertificate -DnsName $hatchHost
$badCertificate = New-TestCertificate -DnsName $hatchHost
$bundle = Join-Path $workDir 'trusted.pem'
Set-Content -LiteralPath $bundle -Value $goodCertificate.Pem -NoNewline

# The fake nslookup. FAKE_DNS picks the answer; every call is logged, and
# FAKE_DNS=flaky times out once and then answers.
$fakeBin = Join-Path $workDir 'bin'
New-Item -ItemType Directory -Path $fakeBin | Out-Null
$fakeNslookup = @'
#!/bin/sh
echo "$*" >> "$FAKE_STATE/nslookup.log"
case "$FAKE_DNS" in
  exists)
    printf 'Server:\t\t192.0.2.10\nAddress:\t192.0.2.10:53\n\nName:\t%s\nAddress: 192.0.2.20\n' "${1%.}"
    exit 0 ;;
  nxdomain)
    printf "** server can't find %s: NXDOMAIN\n" "${1%.}"
    exit 1 ;;
  timeout)
    printf ';; connection timed out; no servers could be reached\n'
    exit 1 ;;
  servfail)
    printf "** server can't find %s: SERVFAIL\n" "${1%.}"
    exit 1 ;;
  flaky)
    if [ -f "$FAKE_STATE/flaky" ]; then
      printf 'Name:\t%s\nAddress: 192.0.2.20\n' "${1%.}"
      exit 0
    fi
    : > "$FAKE_STATE/flaky"
    printf ';; connection timed out; no servers could be reached\n'
    exit 1 ;;
esac
exit 2
'@
$fakePath = Join-Path $fakeBin 'nslookup'
[IO.File]::WriteAllText($fakePath, ($fakeNslookup -replace "`r`n", "`n"))
if (-not $IsWindows) { chmod +x $fakePath }

$clusterResolv = Join-Path $workDir 'resolv-cluster.conf'
Set-Content -LiteralPath $clusterResolv -Value "search observability.svc.cluster.local svc.cluster.local cluster.local`nnameserver 192.0.2.10`n"
$bareResolv = Join-Path $workDir 'resolv-bare.conf'
Set-Content -LiteralPath $bareResolv -Value "nameserver 192.0.2.10`n"

$token = [Guid]::NewGuid().ToString('N')

function Invoke-Heartbeat {
    <#
    .SYNOPSIS
        Runs heartbeat.sh once against the stand-ins and returns its exit code
        and everything it printed. -Address $null sets no address at all.
    #>
    param(
        [AllowNull()][string]$Address,
        [Parameter(Mandatory)][int]$IngressPort,
        [string]$Dns = 'exists',
        [string]$ResolvConf = $clusterResolv
    )
    $state = Join-Path $workDir ([Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $state | Out-Null
    $names = 'HEARTBEAT_URL', 'HATCH_HOST', 'INGRESS_VIP', 'INGRESS_PORT', 'RETRY_SLEEP', 'RESOLV_CONF', 'FAKE_DNS', 'FAKE_STATE', 'CURL_CA_BUNDLE', 'PATH'
    $saved = @{}
    foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    try {
        if ($null -eq $Address) { [Environment]::SetEnvironmentVariable('HEARTBEAT_URL', $null) }
        else { $env:HEARTBEAT_URL = $Address }
        $env:HATCH_HOST = $hatchHost
        $env:INGRESS_VIP = '127.0.0.1'
        $env:INGRESS_PORT = "$IngressPort"
        $env:RETRY_SLEEP = '0'
        $env:RESOLV_CONF = ConvertTo-ShellPath $ResolvConf
        $env:FAKE_DNS = $Dns
        $env:FAKE_STATE = ConvertTo-ShellPath $state
        $env:CURL_CA_BUNDLE = ConvertTo-ShellPath $bundle
        $env:PATH = "$fakeBin$([IO.Path]::PathSeparator)$($saved['PATH'])"
        $output = (& bash $script:heartbeat 2>&1 | Out-String)
        $exit = $LASTEXITCODE
    }
    finally {
        foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    }
    $lookups = @()
    $lookupLog = Join-Path $state 'nslookup.log'
    if (Test-Path -LiteralPath $lookupLog) { $lookups = @(Get-Content -LiteralPath $lookupLog) }
    [pscustomobject]@{ ExitCode = $exit; Output = $output; Lookups = $lookups }
}

$script:reportedSkips = 0
function Complete-Group {
    param([Parameter(Mandatory)][string]$Name)
    $newSkips = $script:skipped.Count - $script:reportedSkips
    $script:reportedSkips = $script:skipped.Count
    if ($newSkips -gt 0) { Complete-Test "$Name ($newSkips case(s) skipped)" } else { Complete-Test $Name }
}

function Test-Case {
    <#
    .SYNOPSIS
        One case: stands up the ingress and the address, runs the script and
        asserts the exit code and how many calls the address saw. Whatever the
        case, the address's token and port must be in none of the output.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('good', 'bad', 'none')][string]$Ingress = 'good',
        [int]$IngressStatus = 200,
        [int]$IngressDropFirst = 0,
        [string]$Dns = 'exists',
        [int]$AddressStatus = 204,
        [switch]$NeedsTrust,
        [switch]$NoAddress,
        [switch]$AddressUnreachable,
        [string]$ResolvConf = $clusterResolv,
        [Parameter(Mandatory)][int]$Calls,
        [int]$ExitCode = 0,
        [string]$OutputMatches = ''
    )
    if ($NeedsTrust -and -not $script:trustsBundle) {
        Write-Warning "SKIPPED ${Name}: this curl ignores CURL_CA_BUNDLE (Schannel), so it cannot trust the test certificate"
        $script:skipped += $Name
        return $null
    }
    $ingressStub = $null
    $addressStub = $null
    try {
        $ingressPort = Get-ClosedPort
        if ($Ingress -ne 'none') {
            $certificate = if ($Ingress -eq 'good') { $goodCertificate } else { $badCertificate }
            $ingressStub = [HeartbeatStub]::new($certificate.Certificate)
            $ingressStub.StatusCode = $IngressStatus
            $ingressStub.DropFirst = $IngressDropFirst
            $ingressPort = $ingressStub.Port
        }
        $addressStub = [HeartbeatStub]::new($null)
        $addressStub.StatusCode = $AddressStatus
        $addressPort = $addressStub.Port
        if ($AddressUnreachable) { $addressPort = Get-ClosedPort }
        $address = if ($NoAddress) { $null } else { "http://127.0.0.1:$addressPort/hooks/$token" }

        $run = Invoke-Heartbeat -Address $address -IngressPort $ingressPort -Dns $Dns -ResolvConf $ResolvConf

        $seen = @($addressStub.Requests())
        Assert-Equal $Calls $seen.Count "${Name}: the address saw $($seen.Count) call(s), not $Calls`n$($run.Output)"
        Assert-Equal $ExitCode $run.ExitCode "${Name}: exit code`n$($run.Output)"
        if ($OutputMatches) { Assert-Match $run.Output $OutputMatches "${Name}: what the run logged" }
        Assert-True ($run.Output -notmatch [regex]::Escape($token)) "${Name}: the address's token appears in the output"
        Assert-True ($run.Output -notmatch [regex]::Escape("127.0.0.1:$addressPort")) "${Name}: the address's host and port appear in the output"
        Assert-True ($run.Output -notmatch 'hooks') "${Name}: the address's path appears in the output"
        if ($ExitCode -eq 0 -and $Calls -eq 0 -and -not $NoAddress) {
            $lines = @($run.Output -split "`r?`n" | Where-Object { $_.Trim() })
            Assert-Equal 1 $lines.Count "${Name}: a held-back run logs one line`n$($run.Output)"
        }
        $ingressSeen = @()
        if ($ingressStub) { $ingressSeen = @($ingressStub.Requests()) }
        return [pscustomobject]@{ Run = $run; Requests = $seen; IngressRequests = $ingressSeen }
    }
    finally {
        if ($ingressStub) { $ingressStub.Dispose() }
        if ($addressStub) { $addressStub.Dispose() }
    }
}

try {
    # --- No address: nothing is asked and nothing is sent ------------------
    $r = Test-Case -Name 'no address' -NoAddress -Calls 0 -OutputMatches 'no address set'
    Assert-Equal 0 $r.Run.Lookups.Count 'no address: DNS is not asked'
    Assert-Equal 0 $r.IngressRequests.Count 'no address: the ingress is not asked'
    [void](Test-Case -Name 'an empty address' -NoAddress -Calls 0 -OutputMatches 'no address set')
    Complete-Group 'heartbeat: with no address nothing is asked and nothing is sent'

    # --- Table row 1: the ingress gives no HTTP answer, whatever Hatch is --
    foreach ($dns in 'exists', 'nxdomain', 'timeout') {
        [void](Test-Case -Name "ingress silent, DNS $dns" -Ingress none -Dns $dns -Calls 0 -OutputMatches 'held back.*no HTTP answer')
    }
    Complete-Group 'heartbeat: an ingress that gives no HTTP answer holds the call back'

    # --- Table row 2: installed, ready through the ingress, certificate valid
    $r = Test-Case -Name 'installed and ready' -NeedsTrust -Ingress good -Dns exists -Calls 1
    if ($r) {
    Assert-Equal 'hatch-api.hatch.svc.cluster.local.' ($r.Run.Lookups | Select-Object -First 1) 'the lookup is for the full name of Hatch''s Service, with its trailing dot'
    Assert-True ($r.IngressRequests.Count -ge 2) 'installed: the ingress was asked about /health/ready, then again with the certificate checked'
    Assert-Match $r.IngressRequests[0] '^GET /health/ready HTTP/1\.1' 'the ingress is asked for /health/ready'
    Assert-Match $r.IngressRequests[0] "(?im)^Host: $([regex]::Escape($hatchHost))" 'the ingress is asked by Hatch''s own host name'
    }
    Complete-Group 'heartbeat: installed and ready through the ingress makes the call'

    # --- Table row 3: installed, anything else ------------------------------
    [void](Test-Case -Name 'installed, 503' -NeedsTrust -Ingress good -IngressStatus 503 -Dns exists -Calls 0 -OutputMatches 'held back.*HTTP 503')
    [void](Test-Case -Name 'installed, 302' -NeedsTrust -Ingress good -IngressStatus 302 -Dns exists -Calls 0 -OutputMatches 'held back')
    [void](Test-Case -Name 'installed, bad certificate' -Ingress bad -Dns exists -Calls 0 -OutputMatches 'held back')
    Complete-Group 'heartbeat: installed and anything but a valid 200 holds the call back'

    # --- Table row 4: not installed -----------------------------------------
    [void](Test-Case -Name 'not installed' -Ingress good -Dns nxdomain -Calls 1)
    [void](Test-Case -Name 'not installed, ingress 503' -Ingress good -IngressStatus 503 -Dns nxdomain -Calls 1)
    [void](Test-Case -Name 'not installed, bad certificate' -Ingress bad -Dns nxdomain -Calls 1)
    Complete-Group 'heartbeat: not installed, with an ingress that answers, makes the call'

    # --- DNS that does not say NXDOMAIN holds the call back ----------------
    $r = Test-Case -Name 'DNS timeout' -Ingress good -Dns timeout -Calls 0 -OutputMatches 'held back.*DNS'
    Assert-Equal 3 $r.Run.Lookups.Count 'a DNS timeout is tried three times'
    [void](Test-Case -Name 'DNS SERVFAIL' -Ingress good -Dns servfail -Calls 0 -OutputMatches 'held back')
    [void](Test-Case -Name 'no cluster domain' -Ingress good -Dns nxdomain -ResolvConf $bareResolv -Calls 0 -OutputMatches 'held back.*cluster domain')
    Complete-Group 'heartbeat: a DNS timeout or error, or no cluster domain, holds the call back'

    # --- One slow answer does not cost a call -------------------------------
    [void](Test-Case -Name 'ingress slow once, not installed' -Ingress good -IngressDropFirst 1 -Dns nxdomain -Calls 1)
    [void](Test-Case -Name 'ingress slow once' -NeedsTrust -Ingress good -IngressDropFirst 1 -Dns exists -Calls 1)
    $r = Test-Case -Name 'DNS slow once' -NeedsTrust -Ingress good -Dns flaky -Calls 1
    if ($r) { Assert-Equal 2 $r.Run.Lookups.Count 'a DNS timeout followed by an answer is two lookups' }
    Complete-Group 'heartbeat: each question is tried again, so one slow answer costs no call'

    # --- A refused call fails the run, once, and says nothing of the address
    $r = Test-Case -Name 'refused call' -Ingress good -Dns nxdomain -AddressStatus 500 -Calls 1 -ExitCode 1 -OutputMatches 'call refused \(HTTP 500\)'
    [void](Test-Case -Name 'unreachable address' -Ingress good -Dns nxdomain -AddressUnreachable -Calls 0 -ExitCode 1 -OutputMatches 'call refused \(HTTP 000\)')
    Complete-Group 'heartbeat: a refused call fails the run, is not retried and prints no address'

    # --- What the address is sent ------------------------------------------
    $r = Test-Case -Name 'request shape' -Ingress good -Dns nxdomain -Calls 1
    $request = $r.Requests[0]
    $head, $body = $request -split "`r`n`r`n", 2
    $headLines = @($head -split "`r`n")
    Assert-Equal "GET /hooks/$token HTTP/1.1" $headLines[0] 'the address gets a GET'
    Assert-Equal '' $body 'the call has no body'
    $sent = @($headLines | Select-Object -Skip 1 | ForEach-Object { ($_ -split ':', 2)[0].Trim().ToLowerInvariant() })
    $extra = @($sent | Where-Object { $_ -notin 'host', 'user-agent', 'accept' })
    Assert-Equal 0 $extra.Count "the call adds no header beyond curl's own (found: $($extra -join ', '))"
    Complete-Group 'heartbeat: the call is one GET with no body and no added header'
}
finally {
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:skipped.Count -gt 0) {
    Write-Warning "heartbeat test: $($script:skipped.Count) case(s) skipped on this machine: $($script:skipped -join '; ')"
}
