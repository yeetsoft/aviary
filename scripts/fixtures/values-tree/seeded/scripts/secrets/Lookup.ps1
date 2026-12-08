# Fixture for scripts/check-values-tree.sh: a lookup the maps do not declare.
$undeclaredLookupFound = Get-AerieSourcedValue -Values $document -Name 'UNDECLARED_LOOKUP' -Kind 'variable'
