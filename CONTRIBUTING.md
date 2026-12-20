# Contributing

Open a pull request against `main`. Describe what changed and why; a change
that adds an operator-specific fact — a host name, an address, an account —
belongs behind a parameter instead, per [`docs/ethos.md`](docs/ethos.md).

`make check` is what CI runs, so run it before pushing. It builds every
Kustomization under `deploy/`, checks the rendered ExternalSecrets match
`scripts/secrets/parameters.json`, checks that relative links in the docs
resolve, refuses a citation of the old build plan or a router vendor's name,
and scans the platform tree for values that belong to one installation
rather than the template — the scan that gates every change here. A pull
request is not merged while any of it is red.

## Releases

A release is cut from Actions: run the Release workflow on the default
branch, with a bump (`major`, `minor` or `patch`) or an explicit version
(`gh workflow run release.yml -f release=minor`). Run it first with
`-f dry_run=true`: it prints the version and the notes and writes nothing.
It refuses unless Build and test is green on the commit, the version is
semantic, and the tag is new. The tag is `vMAJOR.MINOR.PATCH` on the tip of
the default branch, the release notes list the pull requests merged since the
previous tag, and a tag is never moved. An installation pins an exact tag,
never the branch, so what it runs is what the notes describe.

Each release also carries `aviary-starter-<tag>.tar.gz`, the starter for a new
installation: the callers, pointers and source an installation's repository
needs, for that tag. The Release workflow makes it with `make starter` from the
tag once the tag exists, and a dry run builds it, lists it and attaches
nothing. `make starter-check`, part of `make check`, generates a starter for an
invented owner and tag and fails unless it matches the workflows and layers it
was made from.
