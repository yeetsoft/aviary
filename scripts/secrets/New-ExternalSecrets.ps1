<#
.SYNOPSIS
    Generates the ExternalSecret manifests under deploy/ from parameters.json,
    or checks the committed ones still match it.

.DESCRIPTION
    This is the cluster plan Phase 3b.6. docs/secrets-architecture.md promises
    that both halves of the secret story - the seeding script and the manifests
    that read the values back out - agree on one file, and that promise is only
    true if nobody has to remember it. So the manifests are not written by
    hand: they are a rendering of scripts/secrets/parameters.json, and ci.yml
    runs this script with -Check to fail a build where the two have drifted.

    What comes out is one ExternalSecret per (namespace, secretName) pair named
    by the map's 'kubernetes' blocks, with one 'data' entry per parameter that
    names it. A credential pair - an access key id and its secret half - is
    therefore a single object with two keys, not two objects that can
    half-rotate. 'kubernetes' may be a single block or an array of them, for a
    value that lands in more than one namespace (a pull secret both the
    kubelet and image-reflector-controller need); every block across every
    parameter that names the same (namespace, secretName) still folds into one
    ExternalSecret.

    A block may also carry 'dockerconfigjson', naming a registry host. That
    Secret renders with ESO's target.template instead of a plain data list -
    kubernetes.io/dockerconfigjson, keyed by whichever entry's secretKey is
    literally 'username' and the other one, whatever it's called - because a
    kubelet or image-reflector-controller pull secret is not a value a
    Deployment reads as an env var.

    Which parameters get a manifest is entirely the map's business, and it is
    checked here rather than assumed:

      - a parameter with a 'kubernetes' block must be 'required: true'. An
        ExternalSecret pointing at a parameter that no run ever seeded reports
        SecretSyncError forever, which becomes a NotReady Kustomization and
        then a failed phase gate - a whole tree held down by an optional value
        this installation was never going to supply. The one exception is a
        block with a 'path' (below): it renders into the layer that reads it,
        so the stall stays in that layer.
      - a 'required: true' parameter must have either a 'kubernetes' block or a
        'kubernetesDeferred' note saying which phase adds one. This is the
        direction that would otherwise rot silently: a secret seeded into the
        parameter store and then never consumed looks, from every side, like a
        secret that works.

    A block may also carry 'path', a repo-relative directory, for a credential
    that is meant to arrive after the manifest merges (a Tailscale operator's
    OAuth client, made by hand once the operator is running). The default
    directory is part of the infra-config layer, which is wait: true and which
    every other layer depends on, so one unseeded parameter there holds the
    whole cluster NotReady. With 'path' the ExternalSecret renders into the
    directory of the layer that reads it, with its own kustomization.yaml, and
    an unseeded parameter stalls that layer alone - or nothing at all, where the
    layer holds only an optional credential and does not wait (the
    observability-alert-token layer). The directory must sit under
    deploy/ and be named external-secrets (see Assert-ExternalSecretsPath), and
    that layer's own kustomization.yaml must list it by hand - nothing checks
    that. Every block landing in one Secret must name the same directory.

    Idempotent: running it twice writes the same bytes, and running it after a
    change to parameters.json is the only way the tree is meant to change.

.PARAMETER MapPath
    parameters.json. The single source for paths, and now for targets.

.PARAMETER HouseMapPath
    Overrides the default house sibling, parameters.house.json beside -MapPath.
    Must exist when given. Without it or -HouseDirectory, the sibling is used if
    present; a stranger's checkout with none renders the platform parameters
    unchanged.

.PARAMETER HouseDirectory
    A directory holding parameters.house.json, for an installation whose value
    files live in a repository of their own. A directory that does not exist is
    an error, so a typo cannot silently drop house parameters; a directory
    without the file means no house half. Not with -HouseMapPath. Ignored with
    -PlatformOnly.

.PARAMETER PlatformOnly
    Renders the platform parameters alone, ignoring any house sibling - what a
    platform-only installation renders, and the way to prove one still would.
    Never pass this together with -Check against the real tree: a house
    installation's committed manifests include the house targets, and
    -PlatformOnly would report every one of them as stale.

.PARAMETER HouseOnly
    Renders the house half alone: the files the merged rendering has that
    -PlatformOnly lacks, byte for byte, plus a kustomization.yaml of its own
    listing only them. This is what an installation's repository commits, next
    to the platform's own rendering, so each half is checked in the place it
    lives. Needs a house parameter map (-HouseDirectory, -HouseMapPath or the
    sibling), and an explicit -OutputPath - the default points into the
    platform's tree - and an explicit -RepositoryRoot when a house block names
    a 'path'. Refuses a Secret that carries both a platform target and a house
    one: the two halves would each render one object of that name. Not with
    -PlatformOnly. With -Check, compares against its own directory only.

.PARAMETER OutputPath
    The default directory the manifests and their kustomization.yaml are
    written to: the one a block without 'path' renders into. Its entire .yaml
    content is owned by this script - a file in here that the map doesn't
    account for is reported as drift, not left alone. The same is true of every
    directory a block's 'path' names.

.PARAMETER RepositoryRoot
    What a block's 'path' is relative to. Defaults to this checkout's root; a
    test passes a temp tree so the real one is never written.

.PARAMETER ParameterPrefix
    Overrides parameters.json's prefix (default '/aerie'). Must match whatever
    Sync-AerieSecrets.ps1 seeded with: these manifests carry absolute paths,
    because the ClusterSecretStore deliberately sets no 'prefix' of its own.

.PARAMETER StoreName
    The ClusterSecretStore every generated manifest references. Matches
    deploy/cluster/infrastructure/config/cluster-secret-store.yaml, and carries
    no provider in its name for the reason that file explains.

.PARAMETER RefreshInterval
    How often ESO re-reads each parameter, and therefore the worst-case lag
    between rotating a value and the cluster holding it.

.PARAMETER Check
    Render into memory and compare against what's committed, changing nothing.
    Exits non-zero on any difference, naming the files - in every directory the
    map renders into, which is why ci.yml needs no list of them. What ci.yml
    runs.

.EXAMPLE
    # After adding or retargeting a parameter in parameters.json
    pwsh ./scripts/secrets/New-ExternalSecrets.ps1

.EXAMPLE
    # What CI runs - no writes, non-zero exit on drift
    pwsh ./scripts/secrets/New-ExternalSecrets.ps1 -Check
#>
[CmdletBinding()]
param(
    [string]$MapPath = (Join-Path $PSScriptRoot 'parameters.json'),

    [string]$HouseMapPath,

    [string]$HouseDirectory,

    [switch]$PlatformOnly,

    [switch]$HouseOnly,

    # Forward slashes deliberately: this is the one script in scripts/ that
    # runs on the Linux CI runner as well as on the Windows box, and a
    # backslash-separated relative path is a single literal file name on Linux.
    [string]$OutputPath = (Join-Path $PSScriptRoot '../../deploy/cluster/infrastructure/config/external-secrets'),

    [string]$RepositoryRoot = (Join-Path $PSScriptRoot '../..'),

    [ValidatePattern('^/[a-z0-9][a-z0-9\-_/]*[a-z0-9]$')]
    [string]$ParameterPrefix,

    [string]$StoreName = 'aerie-secrets',

    [ValidatePattern('^[0-9]+(s|m|h)$')]
    [string]$RefreshInterval = '1h',

    [switch]$Check
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Forward slashes deliberately, the same reason -OutputPath's default gives:
# this script also runs on the Linux CI runner.
. (Join-Path $PSScriptRoot '../lib/AerieOperatorMaps.ps1')

$script:StageNumber = 0

function Write-Stage {
    param([string]$Message)
    $script:StageNumber++
    Write-Host ''
    Write-Host "=== [$script:StageNumber] $Message ===" -ForegroundColor Cyan
}

function Get-Field {
    <#
    .SYNOPSIS
        Reads a property off a ConvertFrom-Json object, returning $null when
        it's absent instead of throwing under Set-StrictMode.
    #>
    param(
        [Parameter(Mandatory)]$Object,
        [Parameter(Mandatory)][string]$Name
    )
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Write-Utf8Lf {
    <#
    .SYNOPSIS
        Writes text as UTF-8, no BOM, LF line endings.

    .DESCRIPTION
        Both halves matter for -Check to mean anything. The content is compared
        byte for byte against a checkout that may have happened on Windows, so
        the bytes have to be the ones git stores - which is also why
        .gitattributes pins *.yaml to eol=lf. A BOM would additionally reach
        the cluster: it is not whitespace to a YAML parser, and kustomize
        rejects the file rather than ignoring the first three bytes.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false)))
}

function ConvertTo-Lf {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return $Text.Replace("`r`n", "`n")
}

function Assert-Name {
    <#
    .SYNOPSIS
        Rejects a name Kubernetes would reject, at generation time.

    .DESCRIPTION
        The alternative is a manifest that builds, commits, reconciles, and is
        then refused by the apiserver - surfacing as one NotReady Kustomization
        blocking a whole layer, with the actual complaint several kubectl calls
        away. The map is the right place to be wrong, so this is where the
        wrongness is reported.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][ValidateSet('Namespace', 'SecretName', 'SecretKey')][string]$Kind,
        [Parameter(Mandatory)][string]$Context,
        # Empty is the normal case - it is the list being filled in.
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Failures
    )

    # DNS-1123 label for a namespace, subdomain for an object name, and the
    # Secret-key charset (which allows dots and underscores, and is the reason
    # these are three checks rather than one).
    $rules = @{
        Namespace  = @{ Pattern = '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'; MaxLength = 63; Hint = 'lowercase alphanumerics and dashes' }
        SecretName = @{ Pattern = '^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$'; MaxLength = 253; Hint = 'lowercase alphanumerics, dashes and dots' }
        SecretKey  = @{ Pattern = '^[-._a-zA-Z0-9]+$'; MaxLength = 253; Hint = 'alphanumerics, dashes, dots and underscores' }
    }
    $rule = $rules[$Kind]

    if ([string]::IsNullOrWhiteSpace($Value)) {
        $Failures.Add("$Context has no '$Kind'.")
        return
    }
    # -cmatch, not -match: PowerShell's default is case-INsensitive, so an
    # uppercase namespace would pass a pattern written to forbid one.
    if ($Value -cnotmatch $rule.Pattern -or $Value.Length -gt $rule.MaxLength) {
        $Failures.Add("$Context has an invalid $Kind '$Value'. Kubernetes allows $($rule.Hint), starting and ending alphanumeric, up to $($rule.MaxLength) characters.")
    }
}

function Assert-ExternalSecretsPath {
    <#
    .SYNOPSIS
        Rejects a block's 'path' that this script should not own.

    .DESCRIPTION
        Every directory this script renders into has its whole .yaml content
        treated as generated: a file the map doesn't account for is deleted by a
        run without -Check. So a typo such as 'deploy/cluster' would delete the
        hand-written manifests there. The path therefore has to be one that can
        only be an ExternalSecret directory: relative, forward slashes, under
        deploy/, no '.' or '..' segment, and named external-secrets.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][string]$Context,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Failures
    )

    $problem = $null
    $segments = $Value -split '/'
    if ($Value.Contains('\')) { $problem = 'uses a backslash; write it with forward slashes' }
    elseif ($Value.StartsWith('/') -or $Value -match '^[A-Za-z]:') { $problem = 'is not relative to the repository root' }
    elseif (@($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) { $problem = "has an empty, '.' or '..' segment" }
    elseif ($segments[0] -cne 'deploy') { $problem = "doesn't start with 'deploy/'" }
    elseif ($segments[-1] -cne 'external-secrets') { $problem = "doesn't end in 'external-secrets'" }

    if ($problem) {
        $Failures.Add("$Context has an invalid 'path' '$Value': it $problem. A 'path' must be a repo-relative directory under deploy/ whose last segment is 'external-secrets', because this script deletes every .yaml file in a directory it owns that the map doesn't account for - a path that named a directory of hand-written manifests would delete them.")
    }
}

function Format-Comment {
    <#
    .SYNOPSIS
        Renders one prose field from the map as YAML comment lines.

    .DESCRIPTION
        A description is prose the map's author wrote for a human, and prose
        runs to more than one line as soon as a value is worth explaining at
        length - go2rtc's streams file quotes its own YAML shape. Emitting it
        with a single "# " prefix comments out the first line only, and drops
        the rest into the manifest as bare YAML at whatever indent it happened
        to carry. That is not a cosmetic failure: it is a document the API
        server rejects, or worse, one it accepts with fields nobody wrote.

        So every line gets its own prefix, and an empty one gets a bare '#'
        rather than a '# ' with trailing whitespace no editor would keep.
    #>
    param(
        [Parameter(Mandatory)][string]$Indent,
        [Parameter(Mandatory)][string]$Text
    )
    # -split on both endings: the map is edited on Windows as well, and a lone
    # CR left inside a comment line is invisible in review and in a diff.
    return @($Text -split "\r?\n" | ForEach-Object {
            if ([string]::IsNullOrWhiteSpace($_)) { "$Indent#" } else { "$Indent# $_" }
        })
}

function New-ManifestHeader {
    param(
        [Parameter(Mandatory)][string]$Summary,
        # Set for a directory a block's 'path' named, rather than the default.
        [switch]$Layer
    )
    $lines = @(
        '# GENERATED FILE - do not edit.'
        '#'
        "# $Summary"
        '#'
        '# Source:    scripts/secrets/parameters.json'
        '# Generator: scripts/secrets/New-ExternalSecrets.ps1'
        '# Step:      docs/plans/swarm/phase-3-platform-services.md 3b.6'
        '#'
        '# Regenerate:  pwsh ./scripts/secrets/New-ExternalSecrets.ps1'
        '# Verify:      pwsh ./scripts/secrets/New-ExternalSecrets.ps1 -Check   (ci.yml runs this)'
        '#'
        '# An edit here survives until the next run of either, and then loses. The'
        '# paths, the target namespace, the Secret name and the key inside it are all'
        '# fields of parameters.json - change one there.'
    )
    if ($Layer) {
        $lines += @(
            '#'
            '# Rendered into this layer, not infra-config, because the credential may'
            '# arrive after the manifest merges, or never: an unseeded parameter can'
            "# stall this layer at most, never the cluster. This layer's own"
            '# kustomization.yaml must list this directory by hand - nothing checks that.'
        )
    }
    return $lines
}

function New-ExternalSecretManifest {
    <#
    .SYNOPSIS
        Renders one ExternalSecret: a Secret's worth of parameters.
    #>
    param(
        [Parameter(Mandatory)][string]$Namespace,
        [Parameter(Mandatory)][string]$SecretName,
        [Parameter(Mandatory)][object[]]$Entries,
        [Parameter(Mandatory)][string]$StoreName,
        [Parameter(Mandatory)][string]$RefreshInterval,
        # Set when any entry in this group named a 'dockerconfigjson' host -
        # every entry in the group agreed on it, Assert-DockerConfigJsonGroup
        # already checked that.
        [string]$DockerConfigJsonHost,
        # True for a directory a block's 'path' named: the store file is not at
        # '../' from there.
        [switch]$Layer
    )

    $storeFile = if ($Layer) { 'deploy/cluster/infrastructure/config/cluster-secret-store.yaml' } else { '../cluster-secret-store.yaml' }

    $lines = New-Object Collections.Generic.List[string]
    foreach ($line in (New-ManifestHeader -Layer:$Layer -Summary "Secret '$SecretName' in namespace '$Namespace', synced from the $($Entries.Count) parameter(s) below.")) {
        $lines.Add($line)
    }

    $lines.AddRange([string[]]@(
            'apiVersion: external-secrets.io/v1'
            'kind: ExternalSecret'
            'metadata:'
            "  name: $SecretName"
            "  namespace: $Namespace"
            'spec:'
            '  # How long a rotated parameter takes to reach the cluster, worst case.'
            '  # Each tick is one SSM read per data entry, so this is also the cost: the'
            '  # whole tree is a handful of calls an hour.'
            "  refreshInterval: $RefreshInterval"
            '  secretStoreRef:'
            '    # ClusterSecretStore, not SecretStore - one store serves every namespace,'
            '    # and its name carries no provider so swapping Parameter Store for OpenBao'
            "    # stays the one-file change $storeFile describes. That"
            '    # store names the namespace of its own credential explicitly, so nothing'
            '    # here needs a copy of the bootstrap Secret alongside it.'
            '    kind: ClusterSecretStore'
            "    name: $StoreName"
            '  target:'
            "    name: $SecretName"
            '    # Owner: ESO creates the Secret and owns it, so deleting this manifest'
            '    # deletes the Secret with it - which is what makes the git tree the whole'
            '    # truth. Merge would leave orphans behind after a prune.'
            '    creationPolicy: Owner'
            '    # Retain is the default and is set anyway, because the failure it governs'
            '    # is silent and severe: if the parameter disappears upstream, keep the last'
            '    # good value and report SecretSyncError, rather than deleting a live'
            '    # credential out from under a running workload.'
            '    deletionPolicy: Retain'
        ))

    if ($DockerConfigJsonHost) {
        $userEntry = @($Entries | Where-Object { $_.SecretKey -eq 'username' })
        $passEntry = @($Entries | Where-Object { $_.SecretKey -ne 'username' })
        if ($Entries.Count -ne 2 -or $userEntry.Count -ne 1 -or $passEntry.Count -ne 1) {
            throw "Secret '$SecretName' in namespace '$Namespace' targets dockerconfigjson host '$DockerConfigJsonHost' but doesn't have exactly two keys, one of them named 'username'. Got: $((($Entries | ForEach-Object { $_.SecretKey }) -join ', '))."
        }
        $passKey = $passEntry[0].SecretKey
        # A literal template, not an interpolated string: '{{ }}' is ESO's Go
        # template syntax, not PowerShell's, and every '"' below is data. Only
        # the host and the pass-side key name are ever substituted in.
        $authTemplate = '{"auths":{"__HOST__":{"username":"{{ .username }}","password":"{{ .__PASSKEY__ }}","auth":"{{ printf "%s:%s" .username .__PASSKEY__ | b64enc }}"}}}'
        $authJson = $authTemplate.Replace('__HOST__', $DockerConfigJsonHost).Replace('__PASSKEY__', $passKey)
        $lines.AddRange([string[]]@(
                '    template:'
                '      type: kubernetes.io/dockerconfigjson'
                '      # v2 is not optional: b64enc is a v2 template function. v1 renders the'
                '      # call as literal text instead, producing a Secret that is structurally'
                '      # valid and rejected by every registry.'
                '      engineVersion: v2'
                '      data:'
                '        .dockerconfigjson: |'
                "          $authJson"
            ))
    }

    $lines.Add('  data:')

    foreach ($entry in $Entries) {
        if ($entry.Description) { $lines.AddRange([string[]](Format-Comment -Indent '    ' -Text $entry.Description)) }
        if ($entry.ConsumedBy) { $lines.AddRange([string[]](Format-Comment -Indent '    ' -Text "Consumed by: $($entry.ConsumedBy)")) }
        $lines.AddRange([string[]]@(
                "    - secretKey: $($entry.SecretKey)"
                '      remoteRef:'
                # Absolute, not relative to a store prefix: parameters.json holds
                # the prefix, and the store deliberately doesn't, so an
                # installation that renames it regenerates this file and changes
                # nothing else.
                "        key: $($entry.Path)"
            ))
    }

    return (($lines -join "`n") + "`n")
}

function New-KustomizationManifest {
    param(
        [Parameter(Mandatory)][string[]]$FileNames,
        [switch]$Layer
    )

    $lines = New-Object Collections.Generic.List[string]
    foreach ($line in (New-ManifestHeader -Layer:$Layer -Summary 'Every ExternalSecret the map asks for, one file per target Secret.')) {
        $lines.Add($line)
    }
    if ($Layer) {
        $lines.AddRange([string[]]@(
                '#'
                "# Referenced by the owning layer's own kustomization.yaml, not by the"
                '# infra-config one. That layer has to start after infra-controllers, which'
                '# registers the ExternalSecret CRD every file here is an instance of.'
            ))
    }
    else {
        $lines.AddRange([string[]]@(
                '#'
                '# Referenced by ../kustomization.yaml, so these land in the infra-config'
                '# layer - which starts only after infra-controllers has converged External'
                '# Secrets and registered the ExternalSecret CRD every file here is an'
                '# instance of. See ../../../infrastructure.yaml.'
            ))
    }
    $lines.AddRange([string[]]@(
            'apiVersion: kustomize.config.k8s.io/v1beta1'
            'kind: Kustomization'
            'resources:'
        ))
    foreach ($name in $FileNames) { $lines.Add("  - $name") }

    return (($lines -join "`n") + "`n")
}

$startedUtc = (Get-Date).ToUniversalTime()

# ---------------------------------------------------------------- #
Write-Stage 'Read and validate the map'
# ---------------------------------------------------------------- #

if ($HouseOnly -and $PlatformOnly) {
    throw '-HouseOnly and -PlatformOnly are exclusive: each is one half of the merged rendering.'
}
if ($HouseMapPath -and $HouseDirectory) {
    throw 'Give -HouseMapPath or -HouseDirectory, not both.'
}
if ($HouseOnly -and -not $PSBoundParameters.ContainsKey('OutputPath')) {
    throw '-HouseOnly needs an explicit -OutputPath: the default is the platform''s directory, and the house half belongs in the installation''s own.'
}

$map = if ($PlatformOnly) {
    if (-not (Test-Path $MapPath -PathType Leaf)) {
        throw "Parameter map not found at '$MapPath'."
    }
    try {
        Get-Content -Path $MapPath -Raw | ConvertFrom-Json
    }
    catch {
        throw "Parameter map '$MapPath' is not valid JSON: $($_.Exception.Message)"
    }
}
else {
    Get-AerieParameterMap -Path $MapPath -HousePath $HouseMapPath -HouseDirectory $HouseDirectory -HouseOnly:$HouseOnly
}

$prefix = if ($ParameterPrefix) { $ParameterPrefix } else { Get-Field $map 'prefix' }
if (-not $prefix) {
    throw "Parameter map '$MapPath' has no 'prefix' and -ParameterPrefix wasn't passed."
}
$prefix = $prefix.TrimEnd('/')

$outputFull = [IO.Path]::GetFullPath($OutputPath)

$failures = New-Object Collections.Generic.List[string]
$entries = New-Object Collections.Generic.List[psobject]
$deferred = New-Object Collections.Generic.List[psobject]
$rootGiven = $PSBoundParameters.ContainsKey('RepositoryRoot')

foreach ($parameter in (Get-Field $map 'parameters')) {
    $key = [string](Get-Field $parameter 'key')
    $required = [bool](Get-Field $parameter 'required')
    $target = Get-Field $parameter 'kubernetes'
    $deferral = [string](Get-Field $parameter 'kubernetesDeferred')

    # A single block is the common case; an array is a value landing in more
    # than one namespace (the registry pull secret: kubelet in 'aerie',
    # image-reflector-controller in 'flux-system'). Normalizing here means
    # everything below - including the empty case - only has one shape to
    # handle.
    # @(...) around the whole expression, not just the empty-array branch:
    # PowerShell unravels a script block's pipeline output on assignment, and
    # an if-branch that emits zero objects becomes $null rather than an empty
    # array - which is exactly the branch this takes most often, since most
    # parameters carry no 'kubernetes' block at all.
    $targets = @(if ($null -eq $target) { } elseif ($target -is [array]) { $target } else { $target })

    if ($targets.Count -gt 0 -and $deferral) {
        $failures.Add("$key has both 'kubernetes' and 'kubernetesDeferred'. It is one or the other: either a manifest is generated for it or it is written down why not.")
        continue
    }

    if ($targets.Count -eq 0) {
        if ($required -and -not $deferral) {
            $failures.Add("$key is required but has neither a 'kubernetes' block nor a 'kubernetesDeferred' note. A required parameter is seeded by every run of Sync-AerieSecrets.ps1, so if nothing consumes it, that has to be a decision on the record - name the phase that adds the manifest.")
        }
        if ($deferral) {
            $deferred.Add([pscustomobject]@{ Key = $key; Reason = $deferral })
        }
        continue
    }

    $refusedOptional = $false

    foreach ($t in $targets) {
        $blockPath = [string](Get-Field $t 'path')

        # The rule that matters most in this file. An optional parameter is one
        # this installation may legitimately never supply; an ExternalSecret for
        # it in the default directory is a SecretSyncError that never clears, and
        # infra-config's wait: true turns that into a phase gate nobody can pass.
        # A block with a 'path' renders into the layer that reads it instead, so
        # the stall stays there - a cost that block's author has accepted.
        if (-not $required -and -not $blockPath) {
            if (-not $refusedOptional) {
                $failures.Add("$key has a 'kubernetes' block but is 'required: false'. An ExternalSecret for a parameter no run seeds sits in SecretSyncError indefinitely and holds its Kustomization NotReady. Flip it to required in the phase that creates the value, and add the manifest then - or give the block a 'path' into the layer that reads it.")
                $refusedOptional = $true
            }
            continue
        }

        $dir = $null
        $displayDir = $null
        if ($blockPath -and $HouseOnly -and -not $rootGiven) {
            $failures.Add("$key's kubernetes block names a 'path', which is relative to -RepositoryRoot, and under -HouseOnly the default root is the platform's tree. Pass -RepositoryRoot, the installation's own checkout.")
            $rootGiven = $true
        }
        if ($blockPath) {
            Assert-ExternalSecretsPath -Value $blockPath -Context "$key's kubernetes block" -Failures $failures
            $dir = [IO.Path]::GetFullPath((Join-Path $RepositoryRoot $blockPath))
            $displayDir = $blockPath
        }
        # Full paths compared, so an explicit 'path' naming the default directory
        # is the default directory and not a second one.
        if ($null -eq $dir -or $dir -ieq $outputFull) {
            $dir = $outputFull
            $displayDir = $null
        }

        $namespace = [string](Get-Field $t 'namespace')
        $secretName = [string](Get-Field $t 'secretName')
        $secretKey = [string](Get-Field $t 'secretKey')

        Assert-Name -Value $namespace -Kind 'Namespace' -Context "$key's kubernetes block" -Failures $failures
        Assert-Name -Value $secretName -Kind 'SecretName' -Context "$key's kubernetes block" -Failures $failures
        Assert-Name -Value $secretKey -Kind 'SecretKey' -Context "$key's kubernetes block" -Failures $failures

        $entries.Add([pscustomobject]@{
                Key              = $key
                Path             = "$prefix/$key"
                Namespace        = $namespace
                SecretName       = $secretName
                SecretKey        = $secretKey
                ConsumedBy       = [string](Get-Field $t 'consumedBy')
                Description      = [string](Get-Field $parameter 'description')
                DockerConfigJson = [string](Get-Field $t 'dockerconfigjson')
                Dir              = $dir
                DisplayDir       = $displayDir
            })
    }
}

# The house half renders on its own, so a Secret that is also a platform
# target would be rendered twice, once by each half, as one object name with
# two sets of keys. The merged rendering folds them into one file; the halves
# cannot, so a house target has to name a Secret of its own.
if ($HouseOnly) {
    $platformMap = Read-AerieMapJson -Path $MapPath -Noun 'Parameter map'
    $platformSecrets = @{}
    foreach ($parameter in @(Get-Field $platformMap 'parameters')) {
        foreach ($t in @(Get-AerieKubernetesTargets $parameter)) {
            $platformSecrets["$([string](Get-Field $t 'namespace'))/$([string](Get-Field $t 'secretName'))"] = $true
        }
    }
    foreach ($group in ($entries | Group-Object { "$($_.Namespace)/$($_.SecretName)" })) {
        if ($platformSecrets.ContainsKey($group.Name)) {
            $names = ($group.Group | ForEach-Object { $_.Key }) -join ', '
            $failures.Add("$($group.Name) holds both a platform target and a house one ($names). -HouseOnly and -PlatformOnly would each render an object of that name. Give the house target a Secret of its own.")
        }
    }
}

# Two parameters may share a Secret - that is how a credential pair stays one
# object - but not a key within it, where the second would silently overwrite
# the first at sync time with no complaint from anything.
foreach ($collision in ($entries | Group-Object { "$($_.Namespace)/$($_.SecretName)/$($_.SecretKey)" } | Where-Object { $_.Count -gt 1 })) {
    $keys = ($collision.Group | ForEach-Object { $_.Key }) -join ', '
    $failures.Add("$($collision.Name) is claimed by more than one parameter ($keys). Two parameters can share a Secret, but not a key inside it - one would overwrite the other with no error anywhere.")
}

# Every block landing in the same Secret has to agree on 'dockerconfigjson':
# it decides the whole Secret's shape (a template, not a plain data list), so
# one key opting in while another doesn't is a contradiction, not a merge.
foreach ($group in ($entries | Group-Object { "$($_.Namespace)/$($_.SecretName)" })) {
    # One Secret is one ExternalSecret, and that is one file in one directory:
    # blocks that disagree on 'path' ask for it to be in two places.
    $placed = @($group.Group | Group-Object { $_.Dir })
    if ($placed.Count -gt 1) {
        $where = ($group.Group | ForEach-Object { "$($_.Key) -> $(if ($_.DisplayDir) { $_.DisplayDir } else { 'the default directory' })" } | Select-Object -Unique) -join ', '
        $failures.Add("$($group.Name) is split across directories: $where. Every block landing in the same Secret has to name the same 'path', or none.")
    }

    $hosts = @($group.Group | ForEach-Object { $_.DockerConfigJson } | Where-Object { $_ } | Select-Object -Unique)
    if ($hosts.Count -gt 1) {
        $failures.Add("$($group.Name) names more than one 'dockerconfigjson' host across its parameters ($($hosts -join ', ')). Every key landing in the same Secret has to agree on the registry host.")
    }
    elseif ($hosts.Count -eq 1) {
        $plain = @($group.Group | Where-Object { -not $_.DockerConfigJson })
        if ($plain.Count -gt 0) {
            $names = ($plain | ForEach-Object { $_.Key }) -join ', '
            $failures.Add("$($group.Name) mixes a 'dockerconfigjson' block with a plain one ($names). The whole Secret renders as one shape or the other - give every key in it the same 'dockerconfigjson' host.")
        }
    }
}

if ($failures.Count -gt 0) {
    $detail = ($failures | ForEach-Object { "  - $_" }) -join "`n"
    throw "$MapPath has $($failures.Count) problem(s):`n$detail"
}

Write-Host "Map:       $MapPath$(if ($HouseOnly) { ' (house half only)' } elseif ($PlatformOnly) { ' (platform half only)' })"
Write-Host "Prefix:    $prefix"
Write-Host "Store:     $StoreName (refresh $RefreshInterval)"
$directoryCount = @($entries | ForEach-Object { $_.Dir } | Select-Object -Unique).Count
Write-Host "Targets:   $($entries.Count) parameter(s) with a Kubernetes target in $([math]::Max($directoryCount, 1)) director$(if ($directoryCount -gt 1) { 'ies' } else { 'y' }), $($deferred.Count) required and deliberately deferred"
foreach ($item in $deferred) {
    Write-Host "  deferred: $($item.Key) - $($item.Reason)"
}

# ---------------------------------------------------------------- #
Write-Stage 'Render'
# ---------------------------------------------------------------- #

# One bucket per directory: the default one always exists (a map with nothing
# to render still owns its kustomization.yaml), the others exist because a block
# named them. Each carries its own file map, so two Secrets only collide on a
# file name when they would land in the same directory.
$outputs = [ordered]@{}
$outputs[$outputFull] = [pscustomobject]@{ Full = $outputFull; Display = $null; Files = [ordered]@{} }
foreach ($entry in ($entries | Where-Object { $_.DisplayDir } | Sort-Object { $_.DisplayDir })) {
    if (-not $outputs.Contains($entry.Dir)) {
        $outputs[$entry.Dir] = [pscustomobject]@{ Full = $entry.Dir; Display = $entry.DisplayDir; Files = [ordered]@{} }
    }
}

# Sorted by namespace then Secret name so the file set is a function of the
# map's content, not of the order its entries happen to appear in; the keys
# *inside* each manifest keep the map's order, which is what puts an access key
# id above its secret half rather than alphabetically below it.
$groups = $entries | Group-Object { "$($_.Namespace)/$($_.SecretName)" } | Sort-Object Name
foreach ($group in $groups) {
    $first = $group.Group[0]
    # Every entry in a group names the same directory - checked above.
    $output = $outputs[$first.Dir]
    $isLayer = [bool]$output.Display
    $fileName = "$($first.Namespace)-$($first.SecretName).yaml"
    if ($output.Files.Contains($fileName)) {
        throw "Two Secrets render to the same file name '$fileName'$(if ($isLayer) { " in $($output.Display)" }). Rename one in parameters.json."
    }
    $dockerConfigJsonHost = ($group.Group | ForEach-Object { $_.DockerConfigJson } | Where-Object { $_ } | Select-Object -First 1)
    $output.Files[$fileName] = New-ExternalSecretManifest `
        -Namespace $first.Namespace `
        -SecretName $first.SecretName `
        -Entries ([object[]]$group.Group) `
        -StoreName $StoreName `
        -RefreshInterval $RefreshInterval `
        -DockerConfigJsonHost $dockerConfigJsonHost `
        -Layer:$isLayer
}

foreach ($output in $outputs.Values) {
    $output.Files['kustomization.yaml'] = New-KustomizationManifest -FileNames ([string[]]@($output.Files.Keys)) -Layer:([bool]$output.Display)
}

# What a file is called in a message: the bare name in the default directory,
# as it always has been, and the repo-relative path anywhere else, because two
# directories now each have a kustomization.yaml.
function Get-FileLabel {
    param($Target, [string]$FileName)
    if ($Target.Display) { return "$($Target.Display)/$FileName" }
    return $FileName
}

# Flux expands every $VAR in the built output of a path it reconciles, and an
# undefined one becomes an empty string rather than an error. Nothing generated
# here has any business containing a '$', so finding one means a description or
# a consumedBy note picked one up - which would reach the cluster silently
# mangled. Fail here instead, where the fix is to escape it as '$$' in the map.
foreach ($output in $outputs.Values) {
    foreach ($fileName in $output.Files.Keys) {
        if ($output.Files[$fileName].Contains('$')) {
            throw "'$(Get-FileLabel $output $fileName)' contains a '`$'. Flux's postBuild substitution expands it in the built output and an undefined token becomes an empty string, so text from parameters.json that needs a literal dollar sign has to be written '`$`$' there."
        }
    }
}

foreach ($output in $outputs.Values) {
    foreach ($fileName in $output.Files.Keys) {
        Write-Host "  $(Get-FileLabel $output $fileName)"
    }
}

# ---------------------------------------------------------------- #
Write-Stage $(if ($Check) { 'Check against what is committed' } else { 'Write' })
# ---------------------------------------------------------------- #

$drift = New-Object Collections.Generic.List[string]
$renderedCount = 0
foreach ($output in $outputs.Values) {
    Write-Host "Directory: $($output.Full)"
    $renderedCount += $output.Files.Count

    $existing = @{}
    if (Test-Path $output.Full -PathType Container) {
        foreach ($file in (Get-ChildItem -Path $output.Full -Filter '*.yaml' -File)) {
            $existing[$file.Name] = ConvertTo-Lf (Get-Content -Path $file.FullName -Raw)
        }
    }
    $output | Add-Member -NotePropertyName Existing -NotePropertyValue $existing

    foreach ($fileName in $output.Files.Keys) {
        $label = Get-FileLabel $output $fileName
        if (-not $existing.ContainsKey($fileName)) {
            $drift.Add("missing: $label")
        }
        elseif ($existing[$fileName] -cne $output.Files[$fileName]) {
            $drift.Add("changed: $label")
        }
    }
    # The directory's whole .yaml content is generated, so a file the map no longer
    # accounts for is not an unrelated extra - it is an ExternalSecret still syncing
    # a credential into the cluster that nothing in parameters.json describes.
    foreach ($fileName in $existing.Keys) {
        if (-not $output.Files.Contains($fileName)) {
            $drift.Add("stale (no longer in the map): $(Get-FileLabel $output $fileName)")
        }
    }
}

if ($Check) {
    if ($drift.Count -gt 0) {
        $detail = ($drift | Sort-Object | ForEach-Object { "  - $_" }) -join "`n"
        throw "The committed ExternalSecrets don't match $MapPath ($($drift.Count) difference(s)):`n$detail`n`nRegenerate and commit: pwsh ./scripts/secrets/New-ExternalSecrets.ps1"
    }
    Write-Host "In sync: $renderedCount file(s) match the map." -ForegroundColor Green
}
else {
    foreach ($output in $outputs.Values) {
        if (-not (Test-Path $output.Full -PathType Container)) {
            New-Item -Path $output.Full -ItemType Directory -Force | Out-Null
        }
        foreach ($fileName in $output.Files.Keys) {
            Write-Utf8Lf -Path (Join-Path $output.Full $fileName) -Content $output.Files[$fileName]
        }
        foreach ($fileName in $output.Existing.Keys) {
            if (-not $output.Files.Contains($fileName)) {
                Remove-Item -Path (Join-Path $output.Full $fileName) -Force
            }
        }
    }
    if ($drift.Count -eq 0) {
        Write-Host "Already up to date: $renderedCount file(s) unchanged." -ForegroundColor Green
    }
    else {
        Write-Host "Wrote $renderedCount file(s):" -ForegroundColor Green
        foreach ($item in ($drift | Sort-Object)) { Write-Host "  $item" }
    }
}

# ---------------------------------------------------------------- #
Write-Stage 'Done'
# ---------------------------------------------------------------- #

$elapsed = [math]::Round(((Get-Date).ToUniversalTime() - $startedUtc).TotalSeconds, 1)
Write-Host "Finished in ${elapsed}s."
if (-not $Check) {
    Write-Host ''
    Write-Host 'Nothing has reached a cluster: these are files. Flux applies them when they are'
    Write-Host 'committed, and each one is Ready when ESO has read the parameter behind it -'
    Write-Host '`kubectl -n <namespace> get externalsecret` is the check.'
}
