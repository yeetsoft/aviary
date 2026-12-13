# Your value files

Put your two value files in this directory:

- `cluster-config.house.json`
- `parameters.house.json`

They hold the keys that are true of your installation alone. Aviary's own maps
are `scripts/k3s/cluster-config.json` and `scripts/secrets/parameters.json` in
Aviary at v9.9.9; each of your files is merged with its map when a workflow runs.

The callers in `.github/workflows/` check this repository out and point the
scripts at this directory, so a workflow run fails if the directory is missing.
A missing file inside it is fine. This README keeps the directory in git.
