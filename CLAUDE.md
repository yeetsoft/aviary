# Working on Aviary

Notes for Claude. Read [`README.md`](README.md) for what Aviary is and
[`docs/ethos.md`](docs/ethos.md) for the one rule that constrains every
commit: **nothing in this repo may be true of exactly one installation.**
Every host name, domain, address, credential, and account is a parameter,
supplied by whoever deploys this template — never a value baked into a file.

## House rules

- Build with `make` (`make check` runs everything CI runs), never a bare
  `kubectl` or `pwsh` invocation — the Makefile recipes are the only copy of
  the logic CI calls.
- Never commit unless asked.
- No hardcoded domains, addresses, hostnames, or people, anywhere — including
  in commit messages and pull request descriptions. The one exception is
  GitHub handles in `.github/CODEOWNERS`: they name this repository's own
  maintainers, not anyone's installation.
- `make scan` gates every change. It refuses a platform path that carries a
  value belonging to one installation — an address, a domain, an image under a
  literal registry namespace, or a secret-shaped string. A change that fails it
  is fixed by parameterizing the value, not by narrowing what the scan looks at.
