# The five workflows an installation can point at its own value files: each
# declares `values_from_caller` the same under both triggers, checks out the
# caller's repository into .installation only when it is true, and hands the
# script that directory through -HouseDirectory only when it is true.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')

$workflows = Join-Path $PSScriptRoot '../../.github/workflows'
$names = 'provision-2-seed-secrets', 'provision-4-cluster-config', 'verify-cluster-platform', 'verify-data-tier', 'verify-backup'

foreach ($name in $names) {
    $lines = Get-Content -Path (Join-Path $workflows "$name.yml")
    $text = ($lines | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"

    # The declaration, once under each trigger, word for word the same.
    $declaration = '(?m)^      values_from_caller:\n        description: .*\n        required: false\n        default: false\n        type: boolean$'
    $declarations = @([regex]::Matches($text, $declaration) | ForEach-Object { $_.Value })
    Assert-Equal 2 $declarations.Count "$name declares values_from_caller under workflow_dispatch and workflow_call"
    Assert-Equal $declarations[0] $declarations[1] "$name declares it identically under both triggers"

    # The second checkout: the caller's repository at the caller's commit, only on request.
    $checkout = "(?s)if: \$\{\{ inputs\.values_from_caller \}\}\n(?:        timeout-minutes: \d+\n)?        uses: actions/checkout@v7\n        with:\n          repository: \$\{\{ github\.repository \}\}\n          ref: \$\{\{ github\.sha \}\}\n          path: \.installation\n          persist-credentials: false"
    Assert-Match $text $checkout "$name checks out the caller's repository into .installation when values_from_caller is true"

    # The hand-off: guarded by the switch, nothing else sets the parameter.
    Assert-Match $text 'VALUES_FROM_CALLER: \$\{\{ inputs\.values_from_caller \}\}' "$name reads the input as an environment variable"
    $guarded = "if \(\`$env:VALUES_FROM_CALLER -eq 'true'\) \{\n\s+\`$(arguments|params)\.HouseDirectory = Join-Path \`$PWD\.Path '\.installation\\scripts\\k3s'\n\s+\}"
    Assert-Match $text $guarded "$name passes -HouseDirectory only when values_from_caller is true"
    Assert-Equal 1 @([regex]::Matches($text, 'HouseDirectory')).Count "$name sets -HouseDirectory in one place"
}
Complete-Test 'the value-file switch is declared, checked out and passed, only when true'
