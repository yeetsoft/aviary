Seeded-bad trees for `make seed-secrets-fixture`. Each is a small root for
`scripts/check-seed-secrets.sh`: a seed workflow, a parameter map and a stub of
the seed script, with invented names. `extra-declared` declares a secret nothing
reads (`STALE_TOKEN`); `missing-declared` reads secrets it does not declare
(`ALPHA_KEY`, from the map, and `OPERATOR_KEY`, from the workflow itself). This
directory is not under `.github/workflows/`, so GitHub never runs any of them.
