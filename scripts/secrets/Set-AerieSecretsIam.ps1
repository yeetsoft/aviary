<#
.SYNOPSIS
    Renders and applies the IAM policies Provision 2, Phase 4 and Phase 8
    depend on - the read-only 'aerie-eso' policy, the seed writer's, CNPG's
    WAL archiving user, Longhorn's backup target user, and the parameter-tree
    read 'aerie-restic' grows for Phase 8's export - from the committed
    documents in iam\, scoped to this account, region, parameter prefix and
    (for the bucket users) their bucket. On request it also attaches the
    certificate solver's Route53 policy and the restic repository bucket's.

.DESCRIPTION
    The policies in iam\*.policy.json are the structural half: identical for
    every installation, with <AWS_REGION>, <AWS_ACCOUNT_ID> and
    <PARAMETER_PREFIX> left as placeholders so no account-specific value is
    committed. This script fills them in and puts them as inline policies.

    It exists because the policy is easy to get subtly wrong in a way that
    only surfaces at Provision 2's verify stage. Scoping the ESO user to
    '<prefix>/*' alone reads as correct and fails, because GetParametersByPath
    authorizes against the *path* - 'arn:...:parameter/aerie', with no
    trailing slash - which '<prefix>/*' does not match. Both ARNs are needed,
    and iam\aerie-eso.policy.json carries both.

    What it deliberately does not do is create users or access keys. A script
    that minted a credential would have to print it, and Aviary's ethos keeps
    secret bytes out of logs as firmly as out of git. Create the users once in
    the console, then point this at them.

    Idempotent: put-user-policy overwrites an inline policy of the same name,
    so re-running after changing the prefix is the way to move the tree.
    The exception is the certificate solver's policy and the restic bucket
    policy (-Route53UserName, -HatchRoute53UserName, -ResticBucketUserName):
    those are Guarded. An existing policy of the same name that holds the same
    document is left alone, and one that holds a different document stops the
    run. Nothing is replaced for them, and nothing is attached unless asked.

.PARAMETER EsoUserName
    The read-only user held by the cluster as the ESO bootstrap Secret.

.PARAMETER SeedWriterUserName
    The user behind SSM_AWS_ACCESS_KEY_ID. Omit to leave the writer's policy
    alone - useful when only the ESO half needs repair.

.PARAMETER CnpgUserName
    The user CloudNativePG's Barman Cloud Plugin holds for WAL archiving and
    base backups (the cluster plan Phase 4a.3/4b.2). Omit to leave its policy
    alone. Requires -WalBucket.

.PARAMETER WalBucket
    The S3 bucket -CnpgUserName is scoped to - a dedicated bucket, not the
    restic one, per 4a.2. Required when -CnpgUserName is passed.

.PARAMETER LonghornUserName
    The user longhorn-manager holds for its backup target (the cluster plan
    Phase 8a.1/8b.9). Omit to leave its policy alone. Requires
    -LonghornBucket.

.PARAMETER LonghornBucket
    The S3 bucket -LonghornUserName is scoped to. A third dedicated bucket:
    Longhorn owns its own backupstore/ layout and expects to be the only
    writer, so it is neither the WAL bucket nor the restic one. Required when
    -LonghornUserName is passed. This is the value cluster-config.json carries
    as LONGHORN_BACKUP_BUCKET.

.PARAMETER ResticUserName
    The Phase 0 restic user, which Phase 8a.1 grows a parameter-tree read on
    so 8b.7's export can dump /aerie/* into the backup repository. Omit to
    leave it alone.

    This attaches a SECOND inline policy ('aerie-parameter-export-read')
    rather than editing the bucket policy that user already carries. Inline
    policies union, and put-user-policy overwrites by name, so this never
    touches the bucket policy that user already carries. The bucket document
    is separate: see -ResticBucketUserName.

.PARAMETER Route53UserName
    The user cert-manager answers DNS challenges as. Omit to leave it alone;
    a default run attaches nothing here. Requires -Route53HostedZoneId. The
    policy is 'aerie-acme-dns01-route53', from iam\aerie-route53.policy.json:
    three actions, TXT records named '_acme-challenge.*', on one zone. It is
    Guarded: if the user already has an inline policy of that name with a
    different document, the script stops and says so rather than replacing it.

.PARAMETER Route53HostedZoneId
    The id of the hosted zone -Route53UserName is scoped to, such as the one
    the cluster issuers' first solver names as hostedZoneID.

.PARAMETER HatchRoute53UserName
    The second solver's user - the one for the standalone Hatch's zone, which
    may live in another account. Same document and policy name as
    -Route53UserName, filled in with its own zone. Requires
    -HatchRoute53HostedZoneId. Guarded in the same way.

.PARAMETER HatchRoute53HostedZoneId
    The id of the hosted zone -HatchRoute53UserName is scoped to. Route53 ARNs
    carry no account, so a zone in another account renders from the same file.

.PARAMETER ResticBucketUserName
    The backup user's access to its own bucket: list it, and read, write and
    delete its objects, which is what restic needs. For a newcomer who has no
    such policy yet. Omit to leave it alone. Requires -ResticBucket. The
    policy is 'aerie-restic-repository-s3', from
    iam\aerie-restic-bucket.policy.json. It unions with any bucket policy
    the user already has, so an installation whose backups work should not
    attach it. Guarded: it will not replace a different policy of that name.

.PARAMETER ResticBucket
    The S3 bucket -ResticBucketUserName is scoped to. It is neither the WAL
    bucket nor the Longhorn one, and the script refuses either.

.PARAMETER ParameterPrefix
    Overrides parameters.json's prefix. Must match what Sync-AerieSecrets.ps1
    and the Phase 3 ClusterSecretStore use, or ESO reads an empty tree.

.PARAMETER AwsAccountId
    The 12-digit account the policies name. Normally discovered from
    sts:GetCallerIdentity; pass it to skip that call, which is what makes
    -Render work on a machine with no AWS CLI and no credentials at all.

.PARAMETER Render
    Print the rendered policies and exit without calling IAM. What to use when
    the operator credentials that can write IAM aren't the ones on this
    machine - paste the output into the console instead. With -AwsAccountId
    and -AwsRegion it needs nothing installed but PowerShell.

.EXAMPLE
    # Repair the ESO policy in place, as an operator identity that can write IAM
    .\Set-AerieSecretsIam.ps1

.EXAMPLE
    # Both users, explicit region
    .\Set-AerieSecretsIam.ps1 -SeedWriterUserName aerie-ssm-seed -AwsRegion us-east-1

.EXAMPLE
    # Just show me the JSON to paste - no AWS CLI, no credentials
    .\Set-AerieSecretsIam.ps1 -Render -AwsAccountId 123456789012 -AwsRegion us-east-1

.EXAMPLE
    # The CNPG WAL archiving user, scoped to its own bucket
    .\Set-AerieSecretsIam.ps1 -CnpgUserName aerie-cnpg -WalBucket my-aerie-cnpg-wal

.EXAMPLE
    # The certificate solver's policy, and the restic repository bucket's -
    # print them filled in, with no AWS CLI and no credentials
    .\Set-AerieSecretsIam.ps1 -Render -AwsAccountId 123456789012 -AwsRegion us-east-1 `
        -EsoUserName '' `
        -Route53UserName aerie-cert-manager -Route53HostedZoneId ZEXAMPLEZONE01 `
        -ResticBucketUserName aerie-restic -ResticBucket my-aerie-restic

.EXAMPLE
    # The same Route53 document for a second zone, another solver's user
    .\Set-AerieSecretsIam.ps1 -EsoUserName '' `
        -HatchRoute53UserName aerie-hatch-cert-manager -HatchRoute53HostedZoneId ZEXAMPLEZONE02

.EXAMPLE
    # Phase 8a.1's two policies, and nothing else - an empty -EsoUserName is
    # how to skip the default target. This is what Set-AerieBackupAws.ps1 calls.
    .\Set-AerieSecretsIam.ps1 -EsoUserName '' `
        -LonghornUserName aerie-longhorn -LonghornBucket my-aerie-longhorn `
        -ResticUserName aerie-restic
#>
[CmdletBinding()]
param(
    [string]$EsoUserName = 'aerie-eso',

    [string]$SeedWriterUserName,

    [string]$CnpgUserName,

    [string]$WalBucket,

    [string]$LonghornUserName,

    [string]$LonghornBucket,

    [string]$ResticUserName,

    [string]$Route53UserName,

    [ValidatePattern('^Z[A-Z0-9]{1,31}$')]
    [string]$Route53HostedZoneId,

    [string]$HatchRoute53UserName,

    [ValidatePattern('^Z[A-Z0-9]{1,31}$')]
    [string]$HatchRoute53HostedZoneId,

    [string]$ResticBucketUserName,

    [ValidatePattern('^[a-z0-9][a-z0-9.\-]{1,61}[a-z0-9]$')]
    [string]$ResticBucket,

    [string]$MapPath = (Join-Path $PSScriptRoot 'parameters.json'),

    [ValidatePattern('^/[a-z0-9][a-z0-9\-_/]*[a-z0-9]$')]
    [string]$ParameterPrefix,

    [string]$AwsRegion,

    [ValidatePattern('^\d{12}$')]
    [string]$AwsAccountId,

    [switch]$Render
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($CnpgUserName -and -not $WalBucket) {
    throw '-CnpgUserName needs -WalBucket: the policy scopes to one bucket and nothing else.'
}
if ($WalBucket -and -not $CnpgUserName) {
    throw '-WalBucket has no effect without -CnpgUserName.'
}
if ($LonghornUserName -and -not $LonghornBucket) {
    throw '-LonghornUserName needs -LonghornBucket: the policy scopes to one bucket and nothing else.'
}
if ($LonghornBucket -and -not $LonghornUserName) {
    throw '-LonghornBucket has no effect without -LonghornUserName.'
}
if ($LonghornBucket -and $LonghornBucket -eq $WalBucket) {
    throw "-LonghornBucket and -WalBucket are both '$LonghornBucket'. They are separate buckets by design (4a.2, 8a.1): each of these two writers assumes it owns the whole prefix layout."
}

if ($Route53UserName -and -not $Route53HostedZoneId) {
    throw '-Route53UserName needs -Route53HostedZoneId: the policy scopes to one hosted zone and nothing else.'
}
if ($Route53HostedZoneId -and -not $Route53UserName) {
    throw '-Route53HostedZoneId has no effect without -Route53UserName.'
}
if ($HatchRoute53UserName -and -not $HatchRoute53HostedZoneId) {
    throw '-HatchRoute53UserName needs -HatchRoute53HostedZoneId: the policy scopes to one hosted zone and nothing else.'
}
if ($HatchRoute53HostedZoneId -and -not $HatchRoute53UserName) {
    throw '-HatchRoute53HostedZoneId has no effect without -HatchRoute53UserName.'
}
if ($ResticBucketUserName -and -not $ResticBucket) {
    throw '-ResticBucketUserName needs -ResticBucket: the policy scopes to one bucket and nothing else.'
}
if ($ResticBucket -and -not $ResticBucketUserName) {
    throw '-ResticBucket has no effect without -ResticBucketUserName.'
}
if ($ResticBucket -and $ResticBucket -eq $WalBucket) {
    throw "-ResticBucket and -WalBucket are both '$ResticBucket'. They are separate buckets by design (4a.2): each writer assumes it owns the whole prefix layout."
}
if ($ResticBucket -and $ResticBucket -eq $LonghornBucket) {
    throw "-ResticBucket and -LonghornBucket are both '$ResticBucket'. They are separate buckets by design (8a.1): each writer assumes it owns the whole prefix layout."
}

. (Join-Path $PSScriptRoot '../lib/AerieIamPolicy.ps1')

if ($Route53UserName -and $Route53UserName -eq $HatchRoute53UserName) {
    throw "-Route53UserName and -HatchRoute53UserName are both '$Route53UserName'. Each solver's user is scoped to its own zone; one user would be given one policy name twice."
}

$script:StageNumber = 0
$script:AwsCommand = 'aws'

function Write-Stage {
    param([string]$Message)
    $script:StageNumber++
    Write-Host ''
    Write-Host "=== [$script:StageNumber] $Message ===" -ForegroundColor Cyan
}

function Invoke-Aws {
    <#
    .SYNOPSIS
        Runs one AWS CLI command and returns its exit code and output without
        throwing - the same shape and the same Windows PowerShell 5.1
        stderr-redirection reason as Sync-AerieSecrets.ps1's copy.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Arguments)

    $stdout = [IO.Path]::GetTempFileName()
    $stderr = [IO.Path]::GetTempFileName()
    try {
        $ErrorActionPreference = 'Continue'
        & $script:AwsCommand @Arguments 1> $stdout 2> $stderr
        $exitCode = $LASTEXITCODE

        [pscustomobject]@{
            ExitCode = $exitCode
            StdOut   = [string](Get-Content -Path $stdout -Raw -ErrorAction SilentlyContinue)
            StdErr   = [string](Get-Content -Path $stderr -Raw -ErrorAction SilentlyContinue)
        }
    }
    finally {
        Remove-Item $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Write-Utf8NoBom {
    <#
    .SYNOPSIS
        Writes text as UTF-8 without a byte-order mark, which is the only
        encoding the AWS CLI's file:// argument reliably parses on Windows
        PowerShell 5.1.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false)))
}

# ---------------------------------------------------------------- #
Write-Stage 'Preflight'
# ---------------------------------------------------------------- #

if (-not (Test-Path $MapPath)) {
    throw "The parameter map isn't at $MapPath. Pass -MapPath, or run this from scripts\secrets\."
}
$map = Get-Content -Path $MapPath -Raw | ConvertFrom-Json

$prefix = if ($ParameterPrefix) { $ParameterPrefix } else { $map.prefix }
if (-not $prefix) {
    throw "No parameter prefix: $MapPath has no 'prefix' and -ParameterPrefix wasn't passed."
}

$region = $AwsRegion
if (-not $region) { $region = $env:AWS_REGION }
if (-not $region) { $region = $env:AWS_DEFAULT_REGION }
if (-not $region) {
    throw "No region. Pass -AwsRegion, or set AWS_REGION - it has to match the repository variable Provision 2 runs with, because the parameter tree lives in exactly one region."
}

# Rendering is pure string substitution, so the CLI is only needed to apply,
# or to discover the account id when it wasn't given. Requiring it to print
# JSON would defeat -Render's purpose - it exists for the machine that has no
# IAM-capable credentials, which is usually the machine with no AWS CLI.
$needsCli = (-not $Render) -or (-not $AwsAccountId)
if ($needsCli) {
    $resolved = Get-Command $script:AwsCommand -ErrorAction SilentlyContinue
    if (-not $resolved) {
        $hint = if ($Render) { " To render without it, pass -AwsAccountId and -AwsRegion." } else { '' }
        throw "The AWS CLI isn't on PATH. Install AWS CLI v2 - scripts\runner\ pins the version the runner uses.$hint"
    }
    $script:AwsCommand = $resolved.Source
    Write-Host "AWS CLI: $script:AwsCommand"
}

if ($AwsAccountId) {
    $accountId = $AwsAccountId
    Write-Host "Account: $accountId (from -AwsAccountId)"
}
else {
    $identity = Invoke-Aws @('sts', 'get-caller-identity', '--output', 'json')
    if ($identity.ExitCode -ne 0) {
        throw "Couldn't resolve the calling identity (exit $($identity.ExitCode)). These have to be operator credentials that can read IAM, not the seed writer's:`n$($identity.StdErr)"
    }
    $caller = $identity.StdOut | ConvertFrom-Json
    $accountId = $caller.Account
    Write-Host "Account: $accountId"
    Write-Host "Caller:  $($caller.Arn)"
}
Write-Host "Region:  $region"
Write-Host "Prefix:  $prefix"

# ---------------------------------------------------------------- #
Write-Stage 'Render'
# ---------------------------------------------------------------- #

$targets = [System.Collections.Generic.List[object]]::new()
# The one target with a default, because repairing it is why this script
# exists. Pass -EsoUserName '' to skip it - what a caller wanting only the
# Phase 8 pair does, so a backup provisioning run does not silently re-apply
# the credential the whole cluster reads.
if ($EsoUserName) {
    $targets.Add([pscustomobject]@{
            UserName   = $EsoUserName
            PolicyName = 'aerie-secrets-read'
            FileName   = 'aerie-eso.policy.json'
        })
}
else {
    Write-Host "No -EsoUserName: leaving the ESO read policy untouched."
}
if ($SeedWriterUserName) {
    $targets.Add([pscustomobject]@{
            UserName   = $SeedWriterUserName
            PolicyName = 'aerie-secrets-seed'
            FileName   = 'seed-writer.policy.json'
        })
}
else {
    Write-Host 'No -SeedWriterUserName: leaving the writer policy untouched.'
}
if ($CnpgUserName) {
    $targets.Add([pscustomobject]@{
            UserName   = $CnpgUserName
            PolicyName = 'aerie-cnpg-wal-s3'
            FileName   = 'aerie-cnpg.policy.json'
        })
}
else {
    Write-Host 'No -CnpgUserName: leaving the CNPG WAL policy untouched.'
}
if ($LonghornUserName) {
    $targets.Add([pscustomobject]@{
            UserName   = $LonghornUserName
            PolicyName = 'aerie-longhorn-backup-s3'
            FileName   = 'aerie-longhorn.policy.json'
        })
}
else {
    Write-Host 'No -LonghornUserName: leaving the Longhorn backup policy untouched.'
}
if ($ResticUserName) {
    $targets.Add([pscustomobject]@{
            UserName   = $ResticUserName
            PolicyName = 'aerie-parameter-export-read'
            FileName   = 'aerie-restic-ssm.policy.json'
        })
}
else {
    Write-Host 'No -ResticUserName: leaving the parameter-export read untouched.'
}
# The three below are asked for by name and never default, and each is
# Guarded: the Apply stage reads the user's inline policy of that name first
# and refuses to replace a different document. A newcomer's user has none; an
# installation that already has working policies under these names keeps them.
if ($Route53UserName) {
    $targets.Add([pscustomobject]@{
            UserName    = $Route53UserName
            PolicyName  = 'aerie-acme-dns01-route53'
            FileName    = 'aerie-route53.policy.json'
            HostedZone  = $Route53HostedZoneId
            Bucket      = ''
            Guarded     = $true
        })
}
else {
    Write-Host 'No -Route53UserName: leaving the certificate solver policy untouched.'
}
if ($HatchRoute53UserName) {
    $targets.Add([pscustomobject]@{
            UserName    = $HatchRoute53UserName
            PolicyName  = 'aerie-acme-dns01-route53'
            FileName    = 'aerie-route53.policy.json'
            HostedZone  = $HatchRoute53HostedZoneId
            Bucket      = ''
            Guarded     = $true
        })
}
else {
    Write-Host 'No -HatchRoute53UserName: leaving the second certificate solver policy untouched.'
}
if ($ResticBucketUserName) {
    $targets.Add([pscustomobject]@{
            UserName    = $ResticBucketUserName
            PolicyName  = 'aerie-restic-repository-s3'
            FileName    = 'aerie-restic-bucket.policy.json'
            HostedZone  = ''
            Bucket      = $ResticBucket
            Guarded     = $true
        })
}
else {
    Write-Host 'No -ResticBucketUserName: leaving the restic repository bucket policy untouched.'
}

if ($targets.Count -eq 0) {
    throw 'Every target was skipped, so there is nothing to do. Name at least one user.'
}

foreach ($target in $targets) {
    # The zone and the bucket are per target - two targets can share one file
    # and differ in the zone - so they cannot come from a script-level value.
    # The older targets carry neither, nor a Guarded flag.
    foreach ($default in @(@('HostedZone', ''), @('Bucket', ''), @('Guarded', $false))) {
        if (-not $target.PSObject.Properties[$default[0]]) {
            Add-Member -InputObject $target -NotePropertyName $default[0] -NotePropertyValue $default[1]
        }
    }
    $targetZone = [string]$target.HostedZone
    $targetBucket = [string]$target.Bucket

    $path = Join-Path $PSScriptRoot (Join-Path 'iam' $target.FileName)
    if (-not (Test-Path $path)) {
        throw "Missing policy document $path."
    }
    $document = (Get-Content -Path $path -Raw).
        Replace('<AWS_REGION>', $region).
        Replace('<AWS_ACCOUNT_ID>', $accountId).
        Replace('<PARAMETER_PREFIX>', $prefix).
        Replace('<WAL_BUCKET>', [string]$WalBucket).
        Replace('<LONGHORN_BUCKET>', [string]$LonghornBucket).
        Replace('<HOSTED_ZONE_ID>', $targetZone).
        Replace('<RESTIC_BUCKET>', $targetBucket)

    # Catches a placeholder renamed in the JSON but not here, which would
    # otherwise be applied verbatim and deny everything at runtime.
    if ($document -match '<[A-Z0-9_]+>') {
        throw "$($target.FileName) still has an unsubstituted placeholder ($($Matches[0])) after rendering."
    }
    # Proves the result is still valid JSON before IAM sees it.
    $null = $document | ConvertFrom-Json

    Add-Member -InputObject $target -NotePropertyName 'Document' -NotePropertyValue $document
    Write-Host "$($target.FileName) -> user '$($target.UserName)', inline policy '$($target.PolicyName)'"
}

if ($Render) {
    foreach ($target in $targets) {
        Write-Host ''
        Write-Host "--- $($target.UserName) / $($target.PolicyName) ---" -ForegroundColor Yellow
        Write-Host $target.Document
    }
    Write-Host ''
    Write-Host '-Render: nothing was applied.'
    return
}

# ---------------------------------------------------------------- #
Write-Stage 'Apply'
# ---------------------------------------------------------------- #

foreach ($target in $targets) {
    # Fail on a missing user rather than creating one: a user created here
    # would still need an access key, and minting one means printing it.
    $user = Invoke-Aws @('iam', 'get-user', '--user-name', $target.UserName, '--output', 'json')
    if ($user.ExitCode -ne 0) {
        throw "IAM user '$($target.UserName)' doesn't exist or isn't readable (exit $($user.ExitCode)). Create it in the console first, then re-run:`n$($user.StdErr)"
    }

    # A Guarded target is one nobody has had to repair: the user may already
    # carry a policy of this name from before this repository held the
    # document, and put-user-policy would silently replace it. Read first.
    # Never write when the read itself failed.
    if ($target.Guarded) {
        $existing = Invoke-Aws @(
            'iam', 'get-user-policy',
            '--user-name', $target.UserName,
            '--policy-name', $target.PolicyName,
            '--output', 'json'
        )
        if ($existing.ExitCode -eq 0) {
            $found = $existing.StdOut | ConvertFrom-Json
            $foundDocument = $found.PolicyDocument
            if ($foundDocument -isnot [string]) {
                $foundDocument = $foundDocument | ConvertTo-Json -Depth 32 -Compress
            }
            if (Test-AerieIamPolicyEqual -Left $foundDocument -Right $target.Document) {
                Write-Host "  $($target.UserName): inline policy '$($target.PolicyName)' is already this document - unchanged"
                continue
            }
            throw "User '$($target.UserName)' already has inline policy '$($target.PolicyName)' with a different document. Not replacing it. To use this repository's document instead, compare the two (aws iam get-user-policy --user-name $($target.UserName) --policy-name $($target.PolicyName)) and, if the existing one is not needed, delete it with aws iam delete-user-policy and re-run. To keep it, leave this user out of the run."
        }
        if ($existing.StdErr -notmatch 'NoSuchEntity') {
            throw "Couldn't read inline policy '$($target.PolicyName)' on user '$($target.UserName)' (exit $($existing.ExitCode)), so nothing was written:`n$($existing.StdErr)"
        }
    }

    $documentFile = [IO.Path]::GetTempFileName()
    try {
        Write-Utf8NoBom -Path $documentFile -Content $target.Document
        $put = Invoke-Aws @(
            'iam', 'put-user-policy',
            '--user-name', $target.UserName,
            '--policy-name', $target.PolicyName,
            '--policy-document', "file://$documentFile"
        )
        if ($put.ExitCode -ne 0) {
            throw "Attaching '$($target.PolicyName)' to '$($target.UserName)' failed (exit $($put.ExitCode)):`n$($put.StdErr)"
        }
        Write-Host "  $($target.UserName): inline policy '$($target.PolicyName)' applied"
    }
    finally {
        Remove-Item $documentFile -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host 'Done. IAM is eventually consistent, so give it a few seconds before re-running Provision 2.'
