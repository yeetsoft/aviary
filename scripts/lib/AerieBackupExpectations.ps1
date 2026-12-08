<#
.SYNOPSIS
    What a sound backup of a given database list looks like, and whether two
    repositories agree on holding a cutover-final snapshot - the two things
    Test-Backup.ps1 and Invoke-DrRehearsal.ps1 used to hardcode as `aerie` and
    `quartz`.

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
