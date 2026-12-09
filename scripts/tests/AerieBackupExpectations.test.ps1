# The two gate scripts' file-list and cutover-agreement logic, against an
# invented one-database list and an invented two-database list - no cluster,
# no restic, no SSH.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieBackupExpectations.ps1')

# --- Get-AerieExpectedBackupFiles ------------------------------------------
Assert-Equal 'aerie.dump,parameters.json' ((Get-AerieExpectedBackupFiles -Databases @('aerie')) -join ',') 'a platform-only, one-database list expects its dump plus parameters.json'
Assert-Equal 'aerie.dump,quartz.dump,parameters.json' ((Get-AerieExpectedBackupFiles -Databases @('aerie', 'quartz')) -join ',') 'a two-database list expects both dumps, in the order given, plus parameters.json'
Complete-Test 'Get-AerieExpectedBackupFiles builds one dump per database plus parameters.json'

# --- Test-AerieBackupFilesComplete -----------------------------------------
# Assigned directly, never re-wrapped in @() at the call site: both gate
# scripts assign the result straight to a variable, and a $null there (which
# an unwrapped `return @()` of an empty result produces - PowerShell unravels
# an empty array onto the output stream as nothing at all) throws on
# .Count under Set-StrictMode instead of reading as complete.
$oneDbExpected = Get-AerieExpectedBackupFiles -Databases @('aerie')
$missing = Test-AerieBackupFilesComplete -Expected $oneDbExpected -Actual @('aerie.dump', 'parameters.json')
Assert-Equal 0 $missing.Count 'a one-database snapshot holding its dump and parameters.json is complete'
$missing = Test-AerieBackupFilesComplete -Expected $oneDbExpected -Actual @('parameters.json')
Assert-Equal 'aerie.dump' ($missing -join ',') 'a one-database snapshot missing its dump names it'

$twoDbExpected = Get-AerieExpectedBackupFiles -Databases @('aerie', 'quartz')
$missing = Test-AerieBackupFilesComplete -Expected $twoDbExpected -Actual @('aerie.dump', 'quartz.dump', 'parameters.json')
Assert-Equal 0 $missing.Count 'a two-database snapshot holding all three files is complete'
$missing = Test-AerieBackupFilesComplete -Expected $twoDbExpected -Actual @('aerie.dump', 'parameters.json')
Assert-Equal 'quartz.dump' ($missing -join ',') 'a two-database snapshot missing one dump names only that one'
$missing = Test-AerieBackupFilesComplete -Expected $twoDbExpected -Actual @()
Assert-Equal 'aerie.dump,quartz.dump,parameters.json' ($missing -join ',') 'nothing restored means every expected file is missing'
Complete-Test 'Test-AerieBackupFilesComplete reports the missing subset, empty when complete'

# --- Test-AerieCutoverAgreement ---------------------------------------------
$bothHold = Test-AerieCutoverAgreement -Repositories @{ local = $true; s3 = $true }
Assert-True $bothHold.Passed 'both repositories holding a cutover-final snapshot passes'
Assert-Match $bothHold.Detail '2 repo\(s\)' 'the pass names how many repositories were checked'

$neitherHolds = Test-AerieCutoverAgreement -Repositories @{ local = $false; s3 = $false }
Assert-True $neitherHolds.Passed 'neither repository ever holding one also passes'
Assert-Match $neitherHolds.Detail 'neither repository has ever held' 'the neither-case pass says so in its own words, not as a count'

$disagree = Test-AerieCutoverAgreement -Repositories @{ local = $true; s3 = $false }
Assert-True (-not $disagree.Passed) 'the two repositories disagreeing fails'
Assert-Equal 'missing from: s3' $disagree.Detail 'the failure names only the repository without the tagged snapshot'
Complete-Test 'Test-AerieCutoverAgreement: both hold it, neither does, and the two disagree'

# --- Read-AerieDatabasesSection ----------------------------------------------
$image = 'registry.example/aviary-backup:latest'

$one = Read-AerieDatabasesSection -Block "aerie`n" -Image $image
Assert-True ($null -eq $one.Error) 'a one-name list has no error'
Assert-Equal 'aerie' ($one.Databases -join ',') 'a one-name list is returned as is'

$two = Read-AerieDatabasesSection -Block "aerie`r`nquartz`r`n" -Image $image
Assert-True ($null -eq $two.Error) 'a two-name list with CRLF line ends has no error'
Assert-Equal 'aerie,quartz' ($two.Databases -join ',') 'a two-name list keeps its order'

$absent = Read-AerieDatabasesSection -Block 'error:absent' -Image $image
Assert-Equal 0 $absent.Databases.Count 'an absent script yields no databases'
Assert-Match $absent.Error 'registry\.example/aviary-backup:latest' 'the absent-script message names the image'
Assert-Match $absent.Error 'has no /app/scripts/discover-databases\.sh' 'the absent-script message says the script is missing'
Assert-Match $absent.Error 'publish\.yml' 'the absent-script message names what rebuilds the image'

$failed = Read-AerieDatabasesSection -Block 'error:failed: [discover] FATAL: could not query pg_database on db.example ' -Image $image
Assert-Equal 0 $failed.Databases.Count 'a failed script yields no databases'
Assert-Match $failed.Error 'failed inside the probe Job' 'the failed-script message says it ran and failed'
Assert-Match $failed.Error 'could not query pg_database on db\.example' 'the failed-script message carries the stderr text'

$silent = Read-AerieDatabasesSection -Block '' -Image $image
Assert-Equal 0 $silent.Databases.Count 'an empty block yields no databases'
Assert-Match $silent.Error 'printed no database names' 'an empty block says the script printed nothing'

$bare = Read-AerieDatabasesSection -Block 'ERROR' -Image $image
Assert-Match $bare.Error 'did not return a database list' 'the old bare ERROR keeps its message'
Complete-Test 'Read-AerieDatabasesSection: a list, the absent script, a failed run, nothing printed, and bare ERROR'

# --- Get-AerieDiscoverProbeSnippet -------------------------------------------
$snippet = Get-AerieDiscoverProbeSnippet
Assert-Match $snippet '\[ ! -f /app/scripts/discover-databases\.sh \]' 'the snippet tests that the script is a file'
Assert-True (-not $snippet.Contains('2>/dev/null')) 'the snippet never discards the script''s stderr'
Assert-True (-not $snippet.Contains("`r")) 'the snippet is LF only'
# Joined the way both gate scripts join it: after a here-string, before one.
$assembled = @'
echo "--- databases"
'@ + $snippet + @'
echo "--- enddatabases"
'@
Assert-Match $assembled '(?m)^echo "--- databases"\nDATABASES=""$' 'the snippet starts on its own line after the opening marker'
Assert-Match $assembled '(?m)^fi\necho "--- enddatabases"$' 'the closing marker starts on its own line after the snippet'
Complete-Test 'Get-AerieDiscoverProbeSnippet tests for the script and keeps its stderr'
