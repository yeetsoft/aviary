Fixtures for `make starter-check-fixture`.

`aviary/` is a small invented Aviary: three platform workflows, one workflow
that is not (`ci.yml`), and a root resource list with one layer file. Every name
in it is made up. The make target writes a starter from it with
`scripts/new-starter.sh` and expects `scripts/check-starter.sh` to pass.

`bad/` is a starter of `aviary/` that has been broken by hand, one defect per
message the check gives:

| Where | The defect |
|---|---|
| `.github/workflows/gamma.yml` | missing: no caller |
| `.github/workflows/alpha.yml` | the `host` input's description has drifted, and `EXAMPLE_TOKEN` is not passed |
| `.github/workflows/beta.yml` | the job has lost its `permissions:` |
| `deploy/cluster/layer.yaml` | the first object is still on the `flux-system` source |
| `deploy/cluster/kustomization.yaml` | names a file that is not there, so the root does not build |

The make target expects the check to refuse `bad/` for each of them by name. None
of this is under `.github/workflows/`, so GitHub never runs any of it.
