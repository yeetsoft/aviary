Seeded-bad workflows for `make workflows-callable-fixture`. Each file breaks
one rule of `scripts/check-workflows-callable.sh`, so the make target can show
the check refuses it by name. This directory is not under `.github/workflows/`,
so GitHub never runs any of them.
