# The certificate solver's and the restic bucket's IAM policies:
# scripts/secrets/Set-AerieSecretsIam.ps1 run as a child process, so the real
# parameters, the real render and the real apply loop are what is tested, and
# scripts/lib/AerieIamPolicy.ps1, the comparison the apply loop's guard uses.
# Rendering runs with `aws` taken off PATH. The apply path runs against a fake
# `aws` that records what it was asked and answers from files - never AWS.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieIamPolicy.ps1')

$script = Join-Path $PSScriptRoot '../secrets/Set-AerieSecretsIam.ps1'
$pwshPath = (Get-Process -Id $PID).Path
$onWindows = $IsWindows
$work = New-TestDirectory
try {
    # Invented values only.
    $account = '123456789012'
    $region = 'us-east-1'
    $zoneOne = 'ZTESTZONE000001'
    $zoneTwo = 'ZTESTZONE000002'
    $bucket = 'example-restic-test'

    $realPath = $env:PATH
    $sep = [IO.Path]::PathSeparator

    # Every name Windows, or Get-Command, would run as `aws`: the plain name
    # everywhere, plus each PATHEXT extension and `.ps1` on Windows, since
    # Get-Command resolves a `.ps1` there too.
    $awsNames = @('aws')
    if ($onWindows) {
        $pathExt = if ($env:PATHEXT) { $env:PATHEXT } else { '.COM;.EXE;.BAT;.CMD' }
        $awsNames += @($pathExt -split ';' | Where-Object { $_ } | ForEach-Object { "aws$_" })
        $awsNames += 'aws.ps1'
    }

    # PATH with every directory that holds any name `aws` would resolve to
    # taken out, so a render that reached for the CLI would fail here and not
    # only on a bare laptop.
    $withoutAws = ($realPath -split [regex]::Escape($sep) | Where-Object {
            $dir = $_
            $dir -and -not ($awsNames | Where-Object { Test-Path (Join-Path $dir $_) })
        }) -join $sep

    $env:PATH = $withoutAws
    try {
        Assert-True (-not (Get-Command aws -ErrorAction SilentlyContinue)) 'the filtered PATH resolves no aws, the installed aws.exe included'
    }
    finally {
        $env:PATH = $realPath
    }

    function Invoke-IamScript {
        <# Runs the script in a child pwsh and returns its exit code and output. #>
        param([string[]]$Arguments, [string]$Path)
        $env:PATH = $Path
        try {
            $out = & $pwshPath -NoProfile -NonInteractive -File $script @Arguments 2>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
        }
        finally {
            $env:PATH = $realPath
        }
    }

    function ConvertTo-FlatText {
        <# PowerShell wraps an error across lines and colours it; this undoes both. #>
        param([string]$Text)
        $plain = $Text -replace "`e\[[0-9;]*m", ''
        return ($plain -replace '\s*\|\s*', ' ' -replace '\s+', ' ')
    }

    function Get-RenderedDocument {
        <# The JSON the script printed under '--- user / policy ---'. #>
        param([string]$Output, [string]$User, [string]$Policy)
        $pattern = '(?s)--- ' + [regex]::Escape($User) + ' / ' + [regex]::Escape($Policy) + ' ---\s*(\{.*?\r?\n\})'
        Assert-Match $Output $pattern "the output holds a document for $User / $Policy"
        $null = $Output -match $pattern
        return $Matches[1]
    }

    function Get-Actions {
        param($Document)
        @($Document.Statement | ForEach-Object { $_.Action }) | Sort-Object
    }

    $renderBase = @('-Render', '-AwsAccountId', $account, '-AwsRegion', $region, '-EsoUserName', '')

    # --- both documents render, with no CLI and no credentials ------------------------------
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @(
            '-Route53UserName', 'user-solver', '-Route53HostedZoneId', $zoneOne,
            '-ResticBucketUserName', 'user-restic', '-ResticBucket', $bucket))
    Assert-Equal 0 $run.ExitCode "the render succeeds without aws on PATH:`n$($run.Output)"

    $routeText = Get-RenderedDocument $run.Output 'user-solver' 'aerie-acme-dns01-route53'
    $resticText = Get-RenderedDocument $run.Output 'user-restic' 'aerie-restic-repository-s3'
    $route = $routeText | ConvertFrom-Json
    $restic = $resticText | ConvertFrom-Json

    Assert-True ($routeText -match [regex]::Escape("arn:aws:route53:::hostedzone/$zoneOne")) 'the Route53 document holds the zone'
    Assert-True ($resticText -match [regex]::Escape("arn:aws:s3:::$bucket/*")) 'the restic document holds the bucket'
    Assert-True ($routeText -notmatch '<[A-Z0-9_]+>') 'the Route53 document has no placeholder left'
    Assert-True ($resticText -notmatch '<[A-Z0-9_]+>') 'the restic document has no placeholder left'
    Complete-Test 'both documents render with no aws on PATH, filled in, with no placeholder left'

    # --- the Route53 document grants exactly three actions ----------------------------------
    $actions = Get-Actions $route
    Assert-Equal 3 @($actions).Count 'exactly three Route53 actions'
    Assert-Equal 'route53:ChangeResourceRecordSets,route53:GetChange,route53:ListResourceRecordSets' ($actions -join ',') 'the three are the ones cert-manager needs'

    $change = $route.Statement | Where-Object { $_.Action -eq 'route53:ChangeResourceRecordSets' }
    Assert-Equal 'TXT' (@($change.Condition.'ForAllValues:StringEquals'.'route53:ChangeResourceRecordSetsRecordTypes') -join ',') 'changes are limited to TXT'
    Assert-Equal '_acme-challenge.*' (@($change.Condition.'ForAllValues:StringLike'.'route53:ChangeResourceRecordSetsNormalizedRecordNames') -join ',') 'changes are limited to _acme-challenge names'
    $getChange = $route.Statement | Where-Object { $_.Action -eq 'route53:GetChange' }
    Assert-Equal 'arn:aws:route53:::change/*' $getChange.Resource 'GetChange is on change ids'
    Complete-Test 'the Route53 document is three actions, TXT only, _acme-challenge names only'

    # --- the restic document grants exactly four actions ------------------------------------
    $resticActions = @($restic.Statement | ForEach-Object { $_.Action } | ForEach-Object { $_ }) | Sort-Object
    Assert-Equal 's3:DeleteObject,s3:GetObject,s3:ListBucket,s3:PutObject' ($resticActions -join ',') 'exactly the four restic needs'
    Assert-True ($resticText -notmatch 's3:\*') 'no s3 wildcard'
    Assert-True ($resticText -notmatch 'CreateBucket|GetBucketLocation') 'no bucket creation or location'
    Complete-Test 'the restic document is four actions and no wildcard'

    # --- the same Route53 document for a second zone ----------------------------------------
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @(
            '-Route53UserName', 'user-solver', '-Route53HostedZoneId', $zoneOne,
            '-HatchRoute53UserName', 'user-other', '-HatchRoute53HostedZoneId', $zoneTwo))
    Assert-Equal 0 $run.ExitCode "two Route53 targets render:`n$($run.Output)"
    $first = Get-RenderedDocument $run.Output 'user-solver' 'aerie-acme-dns01-route53'
    $second = Get-RenderedDocument $run.Output 'user-other' 'aerie-acme-dns01-route53'
    Assert-True ($first -match $zoneOne -and $first -notmatch $zoneTwo) 'the first target names only its zone'
    Assert-True ($second -match $zoneTwo -and $second -notmatch $zoneOne) 'the second target names only its zone'
    Assert-Equal $first.Replace($zoneOne, $zoneTwo) $second 'the two differ in the zone and nothing else'
    Complete-Test 'two Route53 targets render the same statements with different zones'

    # --- a default render names neither ----------------------------------------------------
    $run = Invoke-IamScript -Path $withoutAws -Arguments @('-Render', '-AwsAccountId', $account, '-AwsRegion', $region)
    Assert-Equal 0 $run.ExitCode "a default render succeeds:`n$($run.Output)"
    Assert-True ($run.Output -notmatch 'aerie-acme-dns01-route53') 'a default render does not name the Route53 policy'
    Assert-True ($run.Output -notmatch 'aerie-restic-repository-s3') 'a default render does not name the restic bucket policy'
    Complete-Test 'a default render names neither new policy'

    # --- each half-given pair throws, and the bad values are refused ------------------------
    $halves = @(
        @{ Args = @('-Route53UserName', 'u'); Want = 'Route53HostedZoneId' },
        @{ Args = @('-Route53HostedZoneId', $zoneOne); Want = 'Route53UserName' },
        @{ Args = @('-HatchRoute53UserName', 'u'); Want = 'HatchRoute53HostedZoneId' },
        @{ Args = @('-HatchRoute53HostedZoneId', $zoneTwo); Want = 'HatchRoute53UserName' },
        @{ Args = @('-ResticBucketUserName', 'u'); Want = 'ResticBucket' },
        @{ Args = @('-ResticBucket', $bucket); Want = 'ResticBucketUserName' }
    )
    foreach ($half in $halves) {
        $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + $half.Args)
        Assert-True ($run.ExitCode -ne 0) "a half-given pair fails: $($half.Args -join ' ')"
        Assert-Match $run.Output $half.Want "and names $($half.Want)"
    }
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @(
            '-ResticBucketUserName', 'u', '-ResticBucket', 'shared-bucket',
            '-CnpgUserName', 'c', '-WalBucket', 'shared-bucket'))
    Assert-True ($run.ExitCode -ne 0) 'the restic bucket may not be the WAL bucket'
    Assert-Match $run.Output 'WalBucket' 'and the refusal names it'
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @(
            '-ResticBucketUserName', 'u', '-ResticBucket', 'shared-bucket',
            '-LonghornUserName', 'l', '-LonghornBucket', 'shared-bucket'))
    Assert-True ($run.ExitCode -ne 0) 'the restic bucket may not be the Longhorn bucket'
    Assert-Match $run.Output 'LonghornBucket' 'and the refusal names it'
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @('-Route53UserName', 'u', '-Route53HostedZoneId', 'not-a-zone'))
    Assert-True ($run.ExitCode -ne 0) 'a malformed zone id is refused'
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @('-ResticBucketUserName', 'u', '-ResticBucket', 'Bad_Bucket'))
    Assert-True ($run.ExitCode -ne 0) 'a malformed bucket name is refused'
    Complete-Test 'each half-given pair throws, and a shared or malformed value is refused'

    # --- the comparison ---------------------------------------------------------------------
    $base = '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject"],"Resource":"arn:aws:s3:::example-restic-test/*"}]}'
    $reordered = '{"Statement":[{"Resource":"arn:aws:s3:::example-restic-test/*","Action":["s3:GetObject","s3:PutObject"],"Effect":"Allow"}],"Version":"2012-10-17"}'
    $changedAction = $base.Replace('s3:PutObject', 's3:DeleteObject')
    $reorderedArray = $base.Replace('"s3:GetObject","s3:PutObject"', '"s3:PutObject","s3:GetObject"')
    Assert-True (Test-AerieIamPolicyEqual -Left $base -Right $reordered) 'reordered keys are the same document'
    Assert-True (-not (Test-AerieIamPolicyEqual -Left $base -Right $changedAction)) 'a changed action is a different document'
    Assert-True (-not (Test-AerieIamPolicyEqual -Left $base -Right $reorderedArray)) 'array order is kept'
    $encoded = [System.Uri]::EscapeDataString($base)
    Assert-True (Test-AerieIamPolicyEqual -Left $encoded -Right $base) 'a URL-encoded document, as IAM can return one, compares by its content'
    Complete-Test 'the comparison ignores key order, sees a changed action, and keeps array order'

    # --- the apply path, against a fake aws ------------------------------------------------
    $fakeDir = Join-Path $work 'bin'
    New-Item -ItemType Directory -Path $fakeDir | Out-Null
    $log = Join-Path $work 'aws.log'
    $reply = Join-Path $work 'policy-reply.json'
    $modeFile = Join-Path $work 'mode'
    function ConvertTo-SingleQuoted {
        <# A path as a single-quoted literal, with any embedded ' doubled. #>
        param([string]$Text)
        "'" + $Text.Replace("'", "''") + "'"
    }
    # Answers get-user with success, get-user-policy from the mode file, and
    # put-user-policy with success. Every call is logged.
    if ($onWindows) {
        # Named anything but `aws`, so only aws.cmd resolves as `aws`.
        $fakeScript = Join-Path $fakeDir 'fake-aws.ps1'
        $fake = Join-Path $fakeDir 'aws.cmd'
        Set-Content -Path $fakeScript -Value @"
Add-Content -Path $(ConvertTo-SingleQuoted $log) -Value (`$args -join ' ')
switch (`$args[1]) {
    'get-user' { [Console]::Out.Write('{"User":{}}') }
    'get-user-policy' {
        switch ((Get-Content -Path $(ConvertTo-SingleQuoted $modeFile) -Raw).Trim()) {
            'exists' { [Console]::Out.Write((Get-Content -Path $(ConvertTo-SingleQuoted $reply) -Raw)) }
            'missing' {
                [Console]::Error.WriteLine('An error occurred (NoSuchEntity) when calling the GetUserPolicy operation: not found')
                exit 254
            }
            'denied' {
                [Console]::Error.WriteLine('An error occurred (AccessDenied) when calling the GetUserPolicy operation: no')
                exit 254
            }
        }
    }
    'put-user-policy' { }
}
"@
        Set-Content -Path $fake -Value "@echo off`r`n`"$pwshPath`" -NoProfile -NonInteractive -File `"%~dp0fake-aws.ps1`" %*`r`n"
    }
    else {
        $fake = Join-Path $fakeDir 'aws'
        Set-Content -Path $fake -Value @"
#!/bin/sh
echo "`$*" >> $(ConvertTo-SingleQuoted $log)
case "`$2" in
  get-user) echo '{"User":{}}' ;;
  get-user-policy)
    case "`$(cat $(ConvertTo-SingleQuoted $modeFile))" in
      exists) cat $(ConvertTo-SingleQuoted $reply) ;;
      missing) echo "An error occurred (NoSuchEntity) when calling the GetUserPolicy operation: not found" >&2; exit 254 ;;
      denied) echo "An error occurred (AccessDenied) when calling the GetUserPolicy operation: no" >&2; exit 254 ;;
    esac ;;
  put-user-policy) ;;
esac
"@
        & chmod +x $fake
    }
    $withFake = "$fakeDir$sep$withoutAws"

    if ($onWindows) {
        $env:PATH = $withFake
        try {
            Assert-Equal $fake (Get-Command aws).Source 'the fake aws.cmd is what Get-Command aws resolves, ahead of any real aws.exe'
        }
        finally {
            $env:PATH = $realPath
        }
    }

    $applyArgs = @('-EsoUserName', '', '-AwsAccountId', $account, '-AwsRegion', $region,
        '-ResticBucketUserName', 'user-restic', '-ResticBucket', $bucket)

    # The document the script would put, from a render of its own.
    $run = Invoke-IamScript -Path $withoutAws -Arguments ($renderBase + @('-ResticBucketUserName', 'user-restic', '-ResticBucket', $bucket))
    $wanted = Get-RenderedDocument $run.Output 'user-restic' 'aerie-restic-repository-s3'

    function Reset-Fake {
        param([string]$Mode)
        Remove-Item $log -Force -ErrorAction SilentlyContinue
        Set-Content -Path $modeFile -Value $Mode
    }
    function Get-AwsLog { if (Test-Path $log) { Get-Content $log -Raw } else { '' } }

    # Same document, keys in IAM's own order: unchanged, and no put.
    $parsed = $wanted | ConvertFrom-Json
    $statements = @($parsed.Statement | ForEach-Object {
            $s = [ordered]@{}
            foreach ($name in ($_.PSObject.Properties.Name | Sort-Object -Descending)) { $s[$name] = $_.$name }
            $s
        })
    $sameDocument = [ordered]@{ Version = $parsed.Version; Statement = $statements }
    Set-Content -Path $reply -Value (@{ UserName = 'user-restic'; PolicyName = 'aerie-restic-repository-s3'; PolicyDocument = $sameDocument } | ConvertTo-Json -Depth 20)
    Reset-Fake 'exists'
    $run = Invoke-IamScript -Path $withFake -Arguments $applyArgs
    Assert-Equal 0 $run.ExitCode "the same document is not an error:`n$($run.Output)"
    Assert-Match $run.Output 'unchanged' 'the run says unchanged'
    Assert-Match (Get-AwsLog) 'get-user-policy' 'and the fake aws was actually called to read it'
    Assert-True ((Get-AwsLog) -notmatch 'put-user-policy') 'and the put is skipped'
    Complete-Test 'an identical existing policy is reported unchanged and not written'

    # A different document: stop, name the user and the policy, no put.
    $different = [ordered]@{
        Version   = $parsed.Version
        Statement = @(@{ Effect = 'Allow'; Action = 's3:*'; Resource = '*' })
    }
    Set-Content -Path $reply -Value (@{ UserName = 'user-restic'; PolicyName = 'aerie-restic-repository-s3'; PolicyDocument = $different } | ConvertTo-Json -Depth 20)
    Reset-Fake 'exists'
    $run = Invoke-IamScript -Path $withFake -Arguments $applyArgs
    Assert-True ($run.ExitCode -ne 0) 'a different existing document stops the run'
    $flat = ConvertTo-FlatText $run.Output
    Assert-Match $flat "User 'user-restic' already has inline policy 'aerie-restic-repository-s3' with a different document" 'naming the user and the policy'
    Assert-Match $flat 'Not replacing it' 'and saying it did not replace it'
    Assert-True ((Get-AwsLog) -notmatch 'put-user-policy') 'and nothing is put'
    Complete-Test 'a different existing policy stops the run, names user and policy, and is not replaced'

    # No such policy: put.
    Reset-Fake 'missing'
    $run = Invoke-IamScript -Path $withFake -Arguments $applyArgs
    Assert-Equal 0 $run.ExitCode "NoSuchEntity is the way to a first put:`n$($run.Output)"
    Assert-Match (Get-AwsLog) 'put-user-policy --user-name user-restic --policy-name aerie-restic-repository-s3' 'the policy is put'
    Complete-Test 'a missing policy is put'

    # Any other read failure: throw, and never write.
    Reset-Fake 'denied'
    $run = Invoke-IamScript -Path $withFake -Arguments $applyArgs
    Assert-True ($run.ExitCode -ne 0) 'a read that fails for another reason stops the run'
    Assert-Match (ConvertTo-FlatText $run.Output) 'nothing was written' 'and says nothing was written'
    Assert-True ((Get-AwsLog) -notmatch 'put-user-policy') 'and nothing is put'
    Complete-Test 'an unreadable policy is never written over'

    # The older targets are not guarded: repairing aerie-eso overwrites by name.
    Reset-Fake 'exists'
    $run = Invoke-IamScript -Path $withFake -Arguments @('-AwsAccountId', $account, '-AwsRegion', $region)
    Assert-Equal 0 $run.ExitCode "the default target still applies:`n$($run.Output)"
    Assert-True ((Get-AwsLog) -notmatch 'get-user-policy') 'an unguarded target is not read first'
    Assert-Match (Get-AwsLog) 'put-user-policy --user-name aerie-eso' 'and is overwritten by name, as before'
    Complete-Test 'the older targets still overwrite by name'
}
finally {
    $env:PATH = $realPath
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
