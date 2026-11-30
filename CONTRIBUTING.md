# Contributing

Open a pull request against `main`. Describe what changed and why; a change
that adds an operator-specific fact — a host name, an address, an account —
belongs behind a parameter instead, per [`docs/ethos.md`](docs/ethos.md).

`make check` is what CI runs, so run it before pushing. It builds every
Kustomization under `deploy/`, checks the rendered ExternalSecrets match
`scripts/secrets/parameters.json`, and scans the platform tree for values
that belong to one installation rather than the template — the scan that
gates every change here. A pull request is not merged while any of it is
red.
