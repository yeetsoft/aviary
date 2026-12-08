# Fixture for scripts/check-values-tree.sh: under tests/, so class (b) excuses
# it - it names a value on purpose and runs nothing an installation runs.
$notARealLookup = Get-AerieSourcedValue -Values $document -Name 'TEST_ONLY_LOOKUP' -Kind 'variable'
