Seeded-bad roots for `make values-tree-fixture`, each a small tree for
`scripts/check-values-tree.sh` with invented names only.

`seeded/` holds the three maps, one workflow, two scripts and a `deploy/`
layer that between them seed one defect per message the check refuses: a
token no map declares, a `vars.X`/`secrets.X` no map declares, a lookup no
map declares, and - for each map - a declared name nothing reads. It also
seeds the two things that must *not* be flagged: `secrets.GITHUB_TOKEN`
(exception class a) and a `Get-AerieSourcedValue` lookup under `scripts/tests/`
(exception class b), plus a `run:` string that only mentions `vars.PROSE_ONLY`
in prose, with no `${{ }}` around it.

`no-tokens/`, `no-workflows/` and `no-map-entries/` each hold an otherwise
valid tree missing the one thing their name says - no `deploy/`, no
`.github/workflows/`, an empty `keys` array - so the check refuses before it
reaches any comparison. This directory is not under `.github/workflows/`, so
GitHub never runs any of these workflows.
