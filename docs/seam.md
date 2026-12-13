# The seam

This repository is the public half of a split: a public platform template,
Aviary, and a private household installation that keeps its own files. Every
path in the private installation belongs to exactly one of three halves, and
the rule a stranger can apply to any new path is this: **a file goes public
only if a stranger's installation would run it unchanged; everything the
household alone uses is private; a thing both need goes public and takes a
parameter.** The public half is *platform*, the private half is *house*, and
a third, small category, *scaffolding*, covers the repository-level tooling
(CI, readme, build file, editor settings) that each half writes its own copy
of rather than sharing.

The private installation reads this repository at a pinned release tag. A
platform fix is authored here first, ships in a tagged release, and reaches
the installation when it moves its pin to that tag, not by copying files.

An installation keeps a file of its own under each platform workflow's name
and each top-level platform Kustomization's name. Under a workflow's name it
keeps a **caller**: a `workflow_dispatch` shim whose one job `uses` Aviary's
workflow of the same name at the tag it has pinned, passing that workflow's
inputs and secrets through by name. Under a top-level Kustomization's name it
keeps a **pointer**: a Flux `Kustomization` whose `sourceRef` names the
installation's own `GitRepository` for Aviary, at the tag it has pinned.
Both are the installation's own files, never a copy of Aviary's, and its
manifest calls them house.

An installation does not write them by hand. `scripts/new-starter.sh` reads
Aviary's workflows and its root resource list and writes a caller for each
platform workflow, a pointer for each layer file the list names, the source
for Aviary at a tag and the first root list of its own. Each release carries the
result as `aviary-starter-<tag>.tar.gz`, and `make starter-check` fails unless
what it writes matches the files it was read from. Callers and pointers come
from there, and are replaced from the next release's starter, never edited.

An installation keeps a third kind of file of its own under a platform path:
its **root resource list**, at `deploy/cluster/kustomization.yaml`. It is a
plain kustomize `Kustomization`, so it is neither a caller nor a pointer. The
installation's list names its pointers, its own layers and its source for
Aviary; Aviary's names the platform's layers. Each half writes its own,
neither is a copy of the other, and the installation's manifest calls its own
house.

Scaffolding is the files each half writes its own copy of rather than
sharing one: repository-level tooling such as CI, a readme, a build file, or
editor settings. `.github/workflows/ci.yml`, `.github/workflows/publish.yml`
and `.hatch/` are scaffolding - each tree holds its own, built for itself,
even where `.hatch/README.md` happens to read byte for byte the same,
because Hatch writes it fresh into every repository it tracks.

Callers, pointers, the root resource list and scaffolding are the only paths
both trees hold. The rule: a shared path is scaffolding in both tables, or it
is platform here and the installation's caller, pointer or root resource list
in its manifest. Anything else sharing a path between the two trees is a copy,
and does not belong in both.

A path ending in `/` covers everything under it. Where a directory or a file
needs to be read differently once it reaches Aviary, or carries entries that
belong to the other half, the Note column says so.

| Path | Half | Note |
|---|---|---|
| `.claude/` | scaffolding |  |
| `.dockerignore` | scaffolding |  |
| `.gitattributes` | scaffolding |  |
| `.github/dependabot.yml` | scaffolding |  |
| `.github/actions/` | scaffolding | Composite actions used by both halves' workflows. |
| `.github/workflows/ci.yml` | scaffolding |  |
| `.github/workflows/dr-rehearsal.yml` | platform |  |
| `.github/workflows/drain-rehearsal.yml` | platform |  |
| `.github/workflows/provision-0-new-node.yml` | platform |  |
| `.github/workflows/provision-1-install-k3s.yml` | platform |  |
| `.github/workflows/provision-2-seed-secrets.yml` | platform |  |
| `.github/workflows/provision-3-bootstrap-flux.yml` | platform |  |
| `.github/workflows/provision-4-cluster-config.yml` | platform |  |
| `.github/workflows/provision-5-node-storage.yml` | platform |  |
| `.github/workflows/provision-6-backup-aws.yml` | platform |  |
| `.github/workflows/provision-7-bulk-disk.yml` | platform |  |
| `.github/workflows/provision-8-move-os-disk.yml` | platform |  |
| `.github/workflows/publish.yml` | scaffolding |  |
| `.github/workflows/remove-node.yml` | platform |  |
| `.github/workflows/stagger-update-reboots.yml` | platform |  |
| `.github/workflows/verify-app-tier.yml` | house |  |
| `.github/workflows/verify-backup.yml` | platform |  |
| `.github/workflows/verify-cameras.yml` | house |  |
| `.github/workflows/verify-cluster-platform.yml` | platform |  |
| `.github/workflows/verify-cutover.yml` | platform |  |
| `.github/workflows/verify-data-tier.yml` | platform |  |
| `.github/workflows/verify-hatch.yml` | platform |  |
| `.github/workflows/verify-name-resolution.yml` | platform |  |
| `.github/workflows/verify-node-vm.yml` | platform |  |
| `.github/workflows/verify-observability.yml` | platform |  |
| `.gitignore` | scaffolding |  |
| `.hatch/` | scaffolding |  |
| `.vscode/` | scaffolding |  |
| `CLAUDE.md` | scaffolding |  |
| `Makefile` | scaffolding |  |
| `README.md` | scaffolding |  |
| `aerie-logo.png` | house |  |
| `apps/` | house |  |
| `charts/` | house |  |
| `compose.yaml` | house |  |
| `containers/aerie-db/` | house |  |
| `containers/backup/` | platform |  |
| `containers/hatch-runner/` | house |  |
| `containers/kuma-provision/` | platform |  |
| `deploy/local/` | house |  |
| `deploy/cluster/kustomization.yaml` | platform | The platform's root resource list: it names the platform's layer files. An installation writes its own at this path. |
| `deploy/cluster/apps.yaml` | house |  |
| `deploy/cluster/apps/automation/image-policies.yaml` | house |  |
| `deploy/cluster/apps/automation/image-repositories.yaml` | house |  |
| `deploy/cluster/apps/automation/image-update-automation.yaml` | platform | The site layer (deploy/cluster/site/) - its source is the site GitRepository, and the tracker tenant depends on it. |
| `deploy/cluster/apps/helmrelease.yaml` | house |  |
| `deploy/cluster/apps/kustomization.yaml` | house |  |
| `deploy/cluster/data.yaml` | platform | Copied; drops the data-schema Kustomization (house) and adds a data-backup Kustomization for deploy/cluster/data/backup/, which rides data-schema as a kustomize base on this trunk. |
| `deploy/cluster/data/cluster/` | platform |  |
| `deploy/cluster/data/backup/` | platform | A Kustomization of its own in Aviary's data.yaml. Here it rides data/schema's kustomization.yaml as a base rather than having one. |
| `deploy/cluster/data/schema/` | house |  |
| `deploy/cluster/hatch.yaml` | platform |  |
| `deploy/cluster/hatch/` | platform |  |
| `deploy/cluster/infrastructure.yaml` | platform |  |
| `deploy/cluster/infrastructure/controllers/` | platform |  |
| `deploy/cluster/infrastructure/config/cluster-issuers.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/cluster-secret-store.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/coredns-availability.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/external-secrets/` | platform | Not copied. It is rendered by scripts/secrets/New-ExternalSecrets.ps1 from scripts/secrets/parameters.json; Aviary renders its own from its own parameters file. |
| `deploy/cluster/infrastructure/config/kustomization.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/longhorn-recurringjob.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/longhorn-storageclasses.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/namespaces.yaml` | platform | Declares the house tenant's namespace (immich) beside the platform's own (aerie, observability, hatch). Copied with immich dropped; hatch stays, since it is a platform namespace too. |
| `deploy/cluster/infrastructure/config/traefik-helmchartconfig.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/traefik-tlsstore.yaml` | platform |  |
| `deploy/cluster/infrastructure/config/wildcard-certificate.yaml` | platform |  |
| `deploy/cluster/observability.yaml` | platform |  |
| `deploy/cluster/observability/config/alerts/backup.yaml` | platform |  |
| `deploy/cluster/observability/config/alerts/cluster.yaml` | platform |  |
| `deploy/cluster/observability/config/alerts/flux.yaml` | platform |  |
| `deploy/cluster/observability/config/alerts/kustomization.yaml` | platform |  |
| `deploy/cluster/observability/config/scrape/cloudnative-pg.yaml` | platform |  |
| `deploy/cluster/observability/config/scrape/flux.yaml` | platform |  |
| `deploy/cluster/observability/config/scrape/kustomization.yaml` | platform |  |
| `deploy/cluster/observability/config/scrape/longhorn.yaml` | platform |  |
| `deploy/cluster/observability/config/scrape/traefik.yaml` | platform |  |
| `deploy/cluster/observability/config/scrape/windows-exporter.yaml` | platform |  |
| `deploy/cluster/observability/config/dashboards/` | platform |  |
| `deploy/cluster/observability/config/ingress-logs.yaml` | platform |  |
| `deploy/cluster/observability/config/ingress-status.yaml` | platform |  |
| `deploy/cluster/observability/config/kustomization.yaml` | platform |  |
| `deploy/cluster/observability/config/notification/` | platform |  |
| `deploy/cluster/observability/config/provisioning/apply-index-template.sh` | platform |  |
| `deploy/cluster/observability/config/provisioning/apply-ism-policy.sh` | platform |  |
| `deploy/cluster/observability/config/provisioning/create-fleet-search.sh` | platform |  |
| `deploy/cluster/observability/config/provisioning/create-index-pattern.sh` | platform |  |
| `deploy/cluster/observability/config/provisioning/kuma-provision.yaml` | platform |  |
| `deploy/cluster/observability/config/provisioning/kustomization.yaml` | platform |  |
| `deploy/cluster/observability/config/provisioning/opensearch-provision.yaml` | platform |  |
| `deploy/cluster/observability/controllers/admin-secrets.yaml` | platform |  |
| `deploy/cluster/observability/controllers/autokuma.yaml` | platform |  |
| `deploy/cluster/observability/controllers/fluent-bit.yaml` | platform |  |
| `deploy/cluster/observability/controllers/fluent-bit/` | platform |  |
| `deploy/cluster/observability/controllers/kube-prometheus-stack.yaml` | platform |  |
| `deploy/cluster/observability/controllers/kustomization.yaml` | platform |  |
| `deploy/cluster/observability/controllers/opensearch.yaml` | platform |  |
| `deploy/cluster/observability/controllers/priorityclass.yaml` | platform |  |
| `deploy/cluster/observability/controllers/static-monitors-configmap.yaml` | platform |  |
| `deploy/cluster/observability/controllers/uptime-kuma.yaml` | platform |  |
| `deploy/cluster/photos.yaml` | house |  |
| `deploy/cluster/photos/` | house |  |
| `deploy/cluster/site.yaml` | platform |  |
| `deploy/cluster/site/` | platform |  |
| `deploy/cluster/tailscale.yaml` | platform |  |
| `deploy/cluster/tailscale/` | platform |  |
| `docs/auth-architecture.md` | house |  |
| `docs/camera-devices-architecture.md` | house |  |
| `docs/cfd-validation.md` | house |  |
| `docs/cfd/` | house |  |
| `docs/check-seam-manifest.sh` | house |  |
| `docs/climate-brain-architecture.md` | house |  |
| `docs/dashboard-api-manifest.md` | house |  |
| `docs/delivery-architecture.md` | house | Describes both halves and is split or rewritten, not exported as-is. Stays private until that work authors a platform-appropriate document fresh for Aviary. |
| `docs/design-system-architecture.md` | house |  |
| `docs/device-architecture.md` | house |  |
| `docs/disaster-recovery.md` | platform |  |
| `docs/ethos.md` | platform |  |
| `docs/family-apps-architecture.md` | house |  |
| `docs/file-share.md` | house |  |
| `docs/game.md` | house |  |
| `docs/gather.md` | house |  |
| `docs/gpu-nodes.md` | platform |  |
| `docs/guide/` | platform |  |
| `docs/hatch-at-home.md` | house |  |
| `docs/hatch-instance.md` | platform |  |
| `docs/hatch-planning.md` | house |  |
| `docs/hatch.md` | house |  |
| `docs/kiosk-architecture.md` | house |  |
| `docs/media-library.md` | house |  |
| `docs/metrics-architecture.md` | platform |  |
| `docs/monitoring-alerting-architecture.md` | platform |  |
| `docs/multi-site-architecture.md` | platform |  |
| `docs/purpose.md` | house |  |
| `docs/quill.md` | house |  |
| `docs/race-control.md` | house |  |
| `docs/reverse-proxy-architecture.md` | house |  |
| `docs/seam-manifest.json` | house |  |
| `docs/seam.md` | platform |  |
| `docs/secrets-architecture.md` | platform |  |
| `docs/storage-helper.md` | house |  |
| `docs/tailscale-vpn-architecture.md` | platform |  |
| `docs/values.md` | platform | Generated by `scripts/values/New-ValuesDocument.ps1` from the three maps; never edited by hand. |
| `scripts/check-household-values.sh` | platform |  |
| `scripts/export-aviary.sh` | house | Makes the cut; exists for the one-time import and runs no installation. |
| `scripts/fixtures/household-values/` | platform |  |
| `scripts/iana-tlds.txt` | platform | IANA's top-level domain list, tracked so the scan works offline; the file says where it came from and when. |
| `scripts/fixtures/script-tests/` | platform | Invented names only; the fixtures scripts/tests/ run the libraries and New-ExternalSecrets.ps1 against. |
| `scripts/flux/` | platform |  |
| `scripts/hatch.sh` | house |  |
| `scripts/hyperv/` | platform |  |
| `scripts/k3s/Add-BulkDisk.ps1` | platform |  |
| `scripts/k3s/Initialize-NodeStorage.ps1` | platform |  |
| `scripts/k3s/Install-K3sNode.ps1` | platform |  |
| `scripts/k3s/Invoke-DrRehearsal.ps1` | platform |  |
| `scripts/k3s/Invoke-DrainRehearsal.ps1` | platform |  |
| `scripts/k3s/README.md` | platform |  |
| `scripts/k3s/Remove-K3sNode.ps1` | platform |  |
| `scripts/k3s/Set-ClusterConfig.ps1` | platform |  |
| `scripts/k3s/Test-AppTier.ps1` | house |  |
| `scripts/k3s/Test-Backup.ps1` | platform |  |
| `scripts/k3s/Test-Cameras.ps1` | house |  |
| `scripts/k3s/Test-ClusterPlatform.ps1` | platform |  |
| `scripts/k3s/Test-Cutover.ps1` | platform |  |
| `scripts/k3s/Test-DataTier.ps1` | platform |  |
| `scripts/k3s/Test-HatchInstance.ps1` | platform |  |
| `scripts/k3s/Test-NameResolution.ps1` | platform |  |
| `scripts/k3s/Test-Observability.ps1` | platform |  |
| `scripts/k3s/cluster-config.json` | platform |  |
| `scripts/k3s/cluster-config.house.json` | house | This installation's own cluster-config keys, split out of cluster-config.json along the seam. scripts/lib/AerieOperatorMaps.ps1 merges the two for every reader; a stranger's checkout has no sibling here. |
| `scripts/k3s/lib/` | platform |  |
| `scripts/lib/` | platform |  |
| `scripts/new-starter.sh` | platform | The generator of an installation's callers, pointers and source; run by `make starter`. Writes into an empty directory and is never committed to. |
| `scripts/runner/` | platform |  |
| `scripts/secrets/New-ExternalSecrets.ps1` | platform |  |
| `scripts/secrets/README.md` | platform |  |
| `scripts/secrets/Set-AerieBackupAws.ps1` | platform |  |
| `scripts/secrets/Set-AerieSecretsIam.ps1` | platform |  |
| `scripts/secrets/Sync-AerieSecrets.ps1` | platform |  |
| `scripts/secrets/iam/` | platform |  |
| `scripts/secrets/new-shared-secret.sh` | platform |  |
| `scripts/secrets/parameters.json` | platform |  |
| `scripts/secrets/parameters.house.json` | house | This installation's own parameters, and the house targets of a parameter it shares with the platform, split out of parameters.json along the seam. scripts/lib/AerieOperatorMaps.ps1 merges the two for every reader; a stranger's checkout has no sibling here. |
| `scripts/test-web.sh` | house |  |
| `scripts/starter/` | platform | The templates `scripts/new-starter.sh` fills in: the starter's README, its source for Aviary, the house directory's README and the second repository's root. |
| `scripts/tests/` | platform | Plain pwsh tests run by `make script-tests`. |
| `scripts/values/` | platform | The renderer of `docs/values.md`, and `other-values.json`, the names no other map declares. Structural: no values, and no `*.house.json` sibling is ever read. |
| `scripts/versions.json` | platform |  |
| `src/` | house |  |
