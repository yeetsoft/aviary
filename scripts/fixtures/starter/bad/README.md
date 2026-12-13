# Your Aviary installation

This is the starter for an installation of Aviary at release v9.9.9. Aviary lives
at `example-owner/example-aviary`. This directory is the first repository of the installation;
`site/` is the root of the second. Neither holds a domain, address or credential
until you add yours.

## What each file is

| Path | What it is |
|---|---|
| `.github/workflows/<name>.yml` | A **caller**: one for each platform workflow, under the same file name and the same workflow name. It has the called workflow's inputs and one job that runs it at v9.9.9, passing the inputs, its secrets by name and its permissions. |
| `deploy/cluster/<name>.yaml` | A **pointer**: Aviary's Flux objects for one layer, with the source changed to `aviary`. An object whose source was never Aviary's own is left as it was. |
| `deploy/cluster/aviary-source.yaml` | The `aviary` source: Aviary at the tag v9.9.9. This is the one place the pin lives for Flux. |
| `deploy/cluster/kustomization.yaml` | **Yours.** The root list Flux reads: the source, the pointers and, beside them, any layer of your own. |
| `scripts/k3s/` | Where your two value files go. See the README in it. |
| `site/` | The root of the second repository, which holds what image automation rewrites. `image-tags.yaml` is the image tags; `HATCH_IMAGE_TAG` starts as `pending`. |

## Callers, pointers and the source are never edited

The callers, the pointers and `deploy/cluster/aviary-source.yaml` are replaced
from the next release's starter, whole. Edit none of them. A change you want
in one belongs in Aviary, or in a file of your own beside it.

Two things are yours to add, and neither is an edit:

- The `schedule:` of a caller whose workflow has one. Its comment says where.
  When you replace the caller, put your schedule back.
- Your own layers, in `deploy/cluster/kustomization.yaml`, and the files they name.

## Moving to a newer release

1. Make the new starter. Either unpack `aviary-starter-<tag>.tar.gz` from the
   release's page, or in a checkout of Aviary at the new tag run
   `make starter REPO=example-owner/example-aviary TAG=<tag> OUT=<an empty directory>`.
2. Copy its `.github/workflows/` and every `deploy/cluster/*.yaml` except
   `kustomization.yaml` over this repository's, replacing what is there. Delete
   a caller or pointer here that the new starter does not have: Aviary dropped it.
3. Compare the new `deploy/cluster/kustomization.yaml` with yours. Add any pointer
   it names that yours does not. Leave your own layers alone.
4. Leave `site/` and `scripts/k3s/` as they are.
5. Commit and push. Flux reads the new tag from `aviary-source.yaml`.
