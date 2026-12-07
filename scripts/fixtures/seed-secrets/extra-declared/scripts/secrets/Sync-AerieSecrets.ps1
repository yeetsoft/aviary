# Stub for scripts/check-seed-secrets.sh: only the lines it reads.
$writerKeyFound = Get-AerieSourcedValue -Values $document -Name 'WRITER_KEY_ID' -Kind 'variable'
$writerSecretFound = Get-AerieSourcedValue -Values $document -Name 'WRITER_SECRET' -Kind 'secret'
