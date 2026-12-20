<#
.SYNOPSIS
    What a sound backup of a given database list looks like, and whether two
    repositories agree on holding a cutover-final snapshot - the two things
    Test-Backup.ps1 and Invoke-DrRehearsal.ps1 each need, so that neither
    hardcodes a database name.

.DESCRIPTION
    Dot-source this from either gate script:

        . (Join-Path $PSScriptRoot '..\lib\AerieBackupExpectations.ps1')
        $expected = Get-AerieExpectedBackupFiles -Databases $discovered
        $missing = Test-AerieBackupFilesComplete -Expected $expected -Actual $restoredFiles
        $verdict = Test-AerieCutoverAgreement -Repositories $cutoverByRepo

    Plain functions over plain lists, with no cluster or restic in sight, so
    they are tested without either (scripts/tests/AerieBackupExpectations.test.ps1).
    The database list itself comes from
    containers/backup/scripts/discover-databases.sh, run inside whichever
    short-lived Job each gate script already builds - AV-33's rule, asked of
    the cluster once rather than restated here.
#>

function Get-AerieDiscoverProbeSnippet {
    <#
    .SYNOPSIS
        The shell lines both gate scripts embed in their probe Job to run
        discover-databases.sh and say which of three things happened when it
        gives no list.

    .DESCRIPTION
        Prints one of: the database names, one per line; `error:absent` when
        the image has no /app/scripts/discover-databases.sh at all (an image
        built before the script existed); or `error:failed: ` and the last
        three stderr lines when the script ran and exited non-zero. Anything
        else - an empty list - is left for Read-AerieDatabasesSection to name.

        Stderr is kept, in a file under /tmp as cluster-backup.sh keeps its
        staging, rather than sent to /dev/null: a missing script, a refused
        login and a refused name used to read as the same `ERROR`. It names
        hosts and roles and never the password. Also leaves the list in
        $DATABASES (empty on any failure) for a caller that loops over it.
    #>
    $snippet = @'
DATABASES=""
if [ ! -f /app/scripts/discover-databases.sh ]; then
  echo "error:absent"
else
  DISCOVER_ERR="/tmp/discover-databases.$$.err"
  if DATABASES=$(/app/scripts/discover-databases.sh 2>"$DISCOVER_ERR"); then
    printf '%s\n' "$DATABASES"
  else
    DATABASES=""
    echo "error:failed: $(tail -n 3 "$DISCOVER_ERR" | tr '\n' ' ')"
  fi
  rm -f "$DISCOVER_ERR"
fi
'@
    # Embedded straight after a here-string, whose last line carries no
    # newline of its own, so this opens with one as well as closing with one.
    return "`n" + ($snippet -replace "`r`n", "`n") + "`n"
}

function Read-AerieDatabasesSection {
    <#
    .SYNOPSIS
        The database list, or the plain reason there is none, from the text
        between a probe log's databases markers.

    .PARAMETER Block
        What Get-AerieDiscoverProbeSnippet printed.

    .PARAMETER Image
        The image the probe Job ran, named in the absent-script message so the
        reader knows which image to republish.

    .OUTPUTS
        .Databases (array) and .Error (string, or $null when there is a list).
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Block,
        [AllowEmptyString()][string]$Image = ''
    )

    $lines = @($Block -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $imageName = if ($Image) { $Image } else { '(unknown)' }
    $error = $null

    if ($lines.Count -eq 0) {
        $error = 'discover-databases.sh ran but printed no database names inside the probe Job'
    }
    elseif ($lines.Count -eq 1 -and $lines[0] -ceq 'ERROR') {
        $error = 'discover-databases.sh did not return a database list inside the probe Job'
    }
    elseif ($lines[0] -ceq 'error:absent') {
        $error = "the aerie-backup image $imageName has no /app/scripts/discover-databases.sh - it predates the script; republish it (publish.yml rebuilds it on a push to main)"
    }
    elseif ($lines[0] -cmatch '^error:failed:') {
        $text = ($lines[0] -creplace '^error:failed:\s*', '').Trim()
        $error = if ($text) { "discover-databases.sh failed inside the probe Job: $text" } else { 'discover-databases.sh failed inside the probe Job and wrote nothing to stderr' }
    }
    elseif ($lines[0] -cmatch '^error:') {
        $error = (@($lines | Where-Object { $_ -cmatch '^error:' } | ForEach-Object { $_ -creplace '^error:', '' })) -join '; '
    }

    # Assigned outside the literal: an `if` branch that yields @() unravels to
    # $null, and a caller's .Count would throw under Set-StrictMode.
    $databases = @()
    if (-not $error) { $databases = @($lines) }
    return [pscustomobject]@{ Databases = $databases; Error = $error }
}

function Get-AerieExpectedBackupFiles {
    <#
    .SYNOPSIS
        The file list a sound snapshot holds for a given set of databases:
        one `<name>.dump` per database, plus `parameters.json`.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Databases)
    # The leading comma keeps PowerShell from unravelling the array onto the
    # output stream element by element - without it, a caller that assigns
    # the result directly (rather than re-wrapping the call itself in @()) is
    # safe here because this list always carries at least parameters.json,
    # but Test-AerieBackupFilesComplete below has no such floor and silently
    # became $null on a complete backup until this was added.
    return , @(@($Databases | ForEach-Object { "$_.dump" }) + 'parameters.json')
}

function Test-AerieBackupFilesComplete {
    <#
    .SYNOPSIS
        The subset of -Expected missing from -Actual. Empty means complete.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Expected,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Actual
    )
    # The leading comma matters here specifically: a complete backup is the
    # common case, where this is empty, and `return @(...)` of an empty
    # array writes nothing to the output stream at all - a caller that
    # assigns the result directly gets $null, not an empty array, and
    # `$null.Count` throws under Set-StrictMode rather than reading as zero.
    return , @($Expected | Where-Object { $Actual -notcontains $_ })
}

function Test-AerieCutoverAgreement {
    <#
    .SYNOPSIS
        Whether every repository agrees on holding a cutover-final snapshot.

    .PARAMETER Repositories
        A repository name to [bool] map: whether that repository's newest
        `cutover-final`-tagged snapshot list came back non-empty.

    .OUTPUTS
        .Passed and .Detail. Passes when every repository holds one, and
        passes - distinctly, in its own words - when none of them do: a fresh
        installation never ran the pre-cluster migration this tag protects,
        and that is not a finding. Fails only when the repositories disagree,
        naming the one(s) without it.
    #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Repositories)

    $names = @($Repositories.Keys)
    $holding = @($names | Where-Object { $Repositories[$_] })
    $missing = @($names | Where-Object { -not $Repositories[$_] })

    if ($missing.Count -eq 0) {
        return [pscustomobject]@{ Passed = $true; Detail = "$($names.Count) repo(s), each holding the tagged snapshot" }
    }
    if ($holding.Count -eq 0) {
        return [pscustomobject]@{ Passed = $true; Detail = "neither repository has ever held a cutover-final snapshot - nothing for --keep-tag to protect yet" }
    }
    return [pscustomobject]@{ Passed = $false; Detail = "missing from: $($missing -join ', ')" }
}
