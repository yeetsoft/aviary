<#
.SYNOPSIS
    Builds the golden VHDX template used by New-AerieVM.ps1: downloads the
    official Debian or Ubuntu generic cloud image (qcow2), converts it to a
    Hyper-V-native VHDX, and grows it so cloud-init's growpart module can
    expand the root filesystem into the extra space on first boot.

    The output is a *dynamic* VHDX at -SizeGB (default 100) virtual, and both
    halves of that are deliberate: it is a template to be copied between
    hosts, not a disk to be run, so it stays small on the wire, and
    New-AerieVM.ps1 converts it to fixed when it cuts a VM's OS disk from it.
    The provenance JSON records which it is.

.DESCRIPTION
    Run this ONCE (per distro), not once per host — the output VHDX has no
    per-host state baked in. Copy the resulting file to every Hyper-V host
    that needs it (e.g. robocopy to each host's D:\aerie\vm-templates\), or run
    this script directly on each host if that's easier than moving a large
    file around. Initialize-AerieNode.ps1 calls this automatically when the
    template is missing.

    Requires qemu-img.exe to convert qcow2 -> vhdx; Hyper-V's own Convert-VHD
    only converts between VHD/VHDX, it doesn't read qcow2. With no qemu-img
    arguments this downloads the pinned Cloudbase build (-QemuImgUrl); pass
    -QemuImgZipPath to use a zip you downloaded yourself instead.

.NOTES
    Integrity checking is deliberately asymmetric, because the two upstreams
    differ in what they publish:

    - The distro image is verified against the vendor's own SHA512SUMS /
      SHA256SUMS file, fetched from the same directory. Fully automatic, and
      it fails the run on mismatch.
    - Cloudbase publishes no checksum file, so qemu-img gets pinned by hash
      instead. Both the URL and its SHA256 are committed in
      scripts/versions.json, so every host and every operator converts with
      the same binary. -QemuImgUrl / -QemuImgSha256 override them for a
      one-off run; a real bump is a commit that moves both fields together.
      A run with no hash to check against says so loudly rather than quietly
      proceeding.

.EXAMPLE
    # Fully automatic — downloads a pinned qemu-img build
    .\Get-GoldenImage.ps1 -Distro Debian -OutputPath D:\aerie\vm-templates\debian-13-genericcloud.vhdx

.EXAMPLE
    # Using a qemu-img zip downloaded by hand, with the image hash pinned
    .\Get-GoldenImage.ps1 -Distro Debian -QemuImgZipPath C:\Downloads\qemu-img-win-x64-2_3_0.zip `
        -QemuImgSha256 A1B2... -OutputPath D:\aerie\vm-templates\debian-13-genericcloud.vhdx
#>
#Requires -Modules Hyper-V
[CmdletBinding()]
param(
    [ValidateSet('Debian', 'Ubuntu')]
    [string]$Distro = 'Debian',

    [Parameter(Mandatory)]
    [string]$OutputPath,

    # Official vendor cloud-image URLs. These are stable, long-standing
    # locations, but point releases roll forward — override with -ImageUrl
    # if a download 404s and check the vendor's cloud-image page for the
    # current path.
    [string]$ImageUrl,

    # A qemu-img-windows zip already on disk. Takes precedence over
    # -QemuImgUrl; supply it when the host has no internet path to
    # cloudbase.it, or when you want a specific build.
    [ValidateScript({ Test-Path $_ -PathType Leaf })]
    [string]$QemuImgZipPath,

    # Both default to the committed pin in scripts/versions.json. Cloudbase's
    # release assets are versioned, so this is a fixed URL rather than
    # "latest" — a silently-newer converter is exactly the kind of thing that
    # turns a reproducible template into an irreproducible one.
    [string]$QemuImgUrl,

    # See .NOTES — the hash the downloaded zip must match.
    [string]$QemuImgSha256,

    # Skips verifying the downloaded distro image against the vendor's
    # SHA512SUMS/SHA256SUMS. Off by default - only meant as a short-term
    # unblock (e.g. while cloud.debian.org's "latest" listing is flaky);
    # re-enable once that's sorted rather than leaving this on.
    [switch]$SkipChecksumVerification,

    # Virtual size of the template, and therefore the default size of every
    # OS disk cut from it — cloud-init's growpart expands the root filesystem
    # to fill whatever it is given. 100 rather than 32 because 32 was a
    # template default that nothing measured: it put every node's root
    # filesystem at 80-85% used and climbing 4-5 points a day on image
    # accumulation alone - see scripts/k3s/README.md's node-settings section,
    # which bounds the growth this size accommodates.
    #
    # Costs nothing here: the template stays a dynamic VHDX, so a bigger
    # virtual size is a bigger number in a header, not bigger bytes on disk.
    # It is New-AerieVM.ps1 that pays for it, at VM-create time, where the
    # destination volume is known.
    [int]$SizeGB = 100
)

$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 renders a progress bar for every chunk Invoke-WebRequest
# receives, which costs far more than the download itself on a ~400MB image
# (minutes vs. seconds). Also pin TLS 1.2 — 5.1 still negotiates SSL3/TLS1.0
# by default on some Server SKUs, which these hosts reject outright.
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

. (Join-Path $PSScriptRoot '..\lib\AerieVersions.ps1')

# The qemu-img pin lives in scripts/versions.json rather than in a repository
# variable: the same converter build on every host, for every operator, is
# structural. Resolved here rather than as a param default because param() has
# to be the first statement in the file, before the manifest reader is loaded.
$pinnedQemuImgUrl = Get-AerieVersion -Name 'qemuImg.url' -Pattern '^https://'
$usingPinnedQemuImg = (-not $QemuImgZipPath) -and ((-not $QemuImgUrl) -or ($QemuImgUrl -eq $pinnedQemuImgUrl))
if (-not $QemuImgUrl) { $QemuImgUrl = $pinnedQemuImgUrl }

# The committed hash describes the committed URL, so it is only applied to
# that download. A zip handed in with -QemuImgZipPath, or fetched from an
# overridden -QemuImgUrl, is a different artifact: checking it against this
# hash would fail for a reason that has nothing to do with integrity. Verify
# one of those by passing -QemuImgSha256 explicitly.
if ((-not $QemuImgSha256) -and $usingPinnedQemuImg) {
    $QemuImgSha256 = Get-AerieVersion -Name 'qemuImg.sha256' -Pattern '^[0-9a-fA-F]{64}$'
}

if (-not $ImageUrl) {
    $ImageUrl = switch ($Distro) {
        'Debian' { 'https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2' }
        'Ubuntu' { 'https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img' }
    }
}

# Both vendors publish a sums file next to the images; only the algorithm and
# filename differ.
$checksumFile = if ($Distro -eq 'Debian') { 'SHA512SUMS' } else { 'SHA256SUMS' }
$checksumAlgo = if ($Distro -eq 'Debian') { 'SHA512' } else { 'SHA256' }
$checksumUrl = ($ImageUrl -replace '/[^/]+$', "/$checksumFile")

$work = Join-Path $env:TEMP "aerie-golden-image-$(Get-Date -Format yyyyMMddHHmmss)"
New-Item -ItemType Directory -Path $work | Out-Null

try {
    $imageName = [IO.Path]::GetFileName($ImageUrl)
    $sourceImage = Join-Path $work $imageName

    Write-Host "Downloading $ImageUrl ..."
    Invoke-WebRequest -Uri $ImageUrl -OutFile $sourceImage -UseBasicParsing

    if ($SkipChecksumVerification) {
        Write-Warning "Skipping $checksumAlgo verification (-SkipChecksumVerification). The downloaded image is UNVERIFIED against the vendor's published hash."
        $expected = (Get-FileHash -Path $sourceImage -Algorithm $checksumAlgo).Hash.ToLowerInvariant()
    }
    else {
        # The vendor regenerates the image files and the sums file for "latest"
        # as a batch, then syncs them out; that sync isn't atomic from a reader's
        # perspective, so a request can land mid-rebuild and see a sums file
        # that's momentarily empty/partial and missing our entry. Retry a few
        # times before concluding the image was actually renamed.
        $maxAttempts = 5
        $expected = $null
        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            Write-Host "Verifying against $checksumUrl ... (attempt $attempt/$maxAttempts)"
            $sums = (Invoke-WebRequest -Uri $checksumUrl -UseBasicParsing).Content

            # Both formats are "<hash><whitespace>[*]<filename>"; the leading '*'
            # is coreutils' binary-mode marker, which Ubuntu emits and Debian
            # doesn't.
            foreach ($line in ($sums -split "`r?`n")) {
                if ($line -match '^([0-9a-fA-F]+)\s+\*?(.+)$' -and $Matches[2].Trim() -eq $imageName) {
                    $expected = $Matches[1].ToLowerInvariant()
                    break
                }
            }

            if ($expected) { break }
            if ($attempt -lt $maxAttempts) {
                Write-Warning "No $checksumAlgo entry for '$imageName' yet - the vendor's 'latest' listing may be mid-rebuild. Retrying in 15s..."
                Start-Sleep -Seconds 15
            }
        }
        if (-not $expected) {
            throw "No $checksumAlgo entry for '$imageName' in $checksumUrl after $maxAttempts attempts. The vendor may have renamed the image - check the cloud-image page and pass -ImageUrl explicitly."
        }

        $actual = (Get-FileHash -Path $sourceImage -Algorithm $checksumAlgo).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            throw "$checksumAlgo mismatch for $imageName.`n  expected: $expected`n  actual:   $actual`nRefusing to build a template from an image that doesn't match the vendor's published hash."
        }
        Write-Host "  OK - $checksumAlgo matches the vendor's published hash."
    }

    # --- qemu-img ---

    if ($QemuImgZipPath) {
        $zip = $QemuImgZipPath
        Write-Host "Using qemu-img zip: $zip"
    }
    else {
        $zip = Join-Path $work 'qemu-img.zip'
        Write-Host "Downloading qemu-img from $QemuImgUrl ..."
        Invoke-WebRequest -Uri $QemuImgUrl -OutFile $zip -UseBasicParsing
    }

    $zipHash = (Get-FileHash -Path $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($QemuImgSha256) {
        if ($zipHash -ne $QemuImgSha256.ToLowerInvariant()) {
            throw "qemu-img zip SHA256 mismatch.`n  expected: $($QemuImgSha256.ToLowerInvariant())`n  actual:   $zipHash"
        }
        Write-Host "  OK - qemu-img zip matches the pinned SHA256."
    }
    else {
        Write-Warning "qemu-img zip is UNVERIFIED - it came from outside the pin in scripts/versions.json and no -QemuImgSha256 was given. Its SHA256 is:`n  $zipHash`nRe-run with -QemuImgSha256 to verify it, or commit this build (URL and hash together) to scripts/versions.json to make it the pin."
    }

    $qemuImgDir = Join-Path $work 'qemu-img'
    Expand-Archive -Path $zip -DestinationPath $qemuImgDir

    $qemuImg = Get-ChildItem -Path $qemuImgDir -Filter 'qemu-img.exe' -Recurse | Select-Object -First 1
    if (-not $qemuImg) {
        throw "qemu-img.exe not found inside $zip - check it's the qemu-img-windows release zip, not source."
    }

    # --- convert and grow ---

    # Dynamic on purpose, and recorded as such in the provenance below. The
    # template is a file to be copied to every host that needs it, where a
    # ~2GB sparse file beats a 100GB one over the wire and on the shelf;
    # conversion to fixed belongs at VM-create time, in New-AerieVM.ps1,
    # where the destination volume is known and the disk is the one the guest
    # will actually run on. Aviary runs no VM off a dynamic disk — see
    # scripts/hyperv/README.md's on-disk layout rule — and this file is not
    # one.
    $vhdxSubformat = 'dynamic'

    $rawVhdx = Join-Path $work 'image-raw.vhdx'
    Write-Host "Converting qcow2 -> vhdx ($vhdxSubformat) ..."
    & $qemuImg.FullName convert -O vhdx -o "subformat=$vhdxSubformat" $sourceImage $rawVhdx
    if ($LASTEXITCODE -ne 0) { throw "qemu-img convert failed with exit code $LASTEXITCODE" }

    Write-Host "Growing image to ${SizeGB}GB (cloud-init's growpart module expands the root fs into this on first boot) ..."
    Resize-VHD -Path $rawVhdx -SizeBytes ([int64]$SizeGB * 1GB)

    $outDir = Split-Path -Parent $OutputPath
    if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    Move-Item -Path $rawVhdx -Destination $OutputPath -Force

    # Recorded next to the template so a host can later be asked "which image
    # is this VM's lineage?" without re-downloading anything.
    $provenance = [ordered]@{
        distro        = $Distro
        imageUrl      = $ImageUrl
        imageName     = $imageName
        imageChecksum = if ($SkipChecksumVerification) { "${checksumAlgo}:$expected (UNVERIFIED - built with -SkipChecksumVerification)" } else { "${checksumAlgo}:$expected" }
        qemuImgSource = if ($QemuImgZipPath) { $QemuImgZipPath } else { $QemuImgUrl }
        qemuImgSha256 = $zipHash
        sizeGB        = $SizeGB
        # Which kind of VHDX this file is, so a later reader can tell without
        # opening it. Templates are dynamic and the VMs cut from them are
        # fixed, so "which is this?" is a question the answer to which is
        # otherwise a Get-VHD away on a host that may no longer have the file.
        vhdxSubformat = $vhdxSubformat
        builtUtc      = (Get-Date).ToUniversalTime().ToString('o')
        builtOn       = $env:COMPUTERNAME
    }
    $provenance | ConvertTo-Json | Set-Content -Path "$OutputPath.provenance.json"

    Write-Host "Golden image ready: $OutputPath"
    Write-Host "Provenance:         $OutputPath.provenance.json"
}
finally {
    Remove-Item -Path $work -Recurse -Force -ErrorAction SilentlyContinue
}
