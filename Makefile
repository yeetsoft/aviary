# Several recipes below use process substitution (`<(...)`), which /bin/sh
# does not have on every platform this runs on.
SHELL := /bin/bash

# pwsh is preinstalled on GitHub's hosted Ubuntu runner, and expected on a
# developer's machine the same way kubectl and helm are.
external-secrets-check:
	pwsh -NoProfile -File scripts/secrets/New-ExternalSecrets.ps1 -Check

# `kubectl kustomize` is the runner image's own, deliberately unpinned: this
# is a lint whose worst failure is a false red, not provisioning tooling
# whose version changes what a node becomes.
kustomize-build:
	set -euo pipefail; \
	found=0; \
	while IFS= read -r dir; do \
		found=$$((found + 1)); \
		echo "==> $$dir"; \
		kubectl kustomize "$$dir" > /dev/null; \
	done < <(find deploy -name kustomization.yaml -exec dirname {} \; | sort); \
	if [ "$$found" -eq 0 ]; then \
		echo "No kustomization.yaml found under deploy/ - the Flux root is missing." >&2; \
		exit 1; \
	fi; \
	echo "$$found kustomization(s) built."

# Two checks: no address literal reaches deploy/, and every ${...}
# substitution token Flux would expand is a key this repo declares - Flux
# applies postBuild substitution in strict mode, so an undeclared token
# fails the whole Kustomization rather than expanding to the empty string.
#
# The six tokens listed by hand below are debts - see docs/ethos.md's Known
# debts.
portability:
	set -euo pipefail; \
	hits=$$(grep -rnE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' deploy \
		| grep -vE '\b(1\.1\.1\.1|8\.8\.8\.8)\b' || true); \
	if [ -n "$$hits" ]; then \
		echo "Address literals under deploy/ - these belong in the aerie-cluster-config ConfigMap and reach the tree as \$${...} substitutions (docs/ethos.md):" >&2; \
		echo "$$hits" >&2; \
		exit 1; \
	fi; \
	echo "No address literals under deploy/."
	. scripts/lib/require-jq.sh; require_jq portability || exit 1; \
	set -euo pipefail; \
	export LC_ALL=C; \
	declared=$$(cat <(jq -r '.keys[].key' scripts/k3s/cluster-config.json) \
		<(printf '%s\n' HATCH_IMAGE_TAG HA_ALERT_WEBHOOK_ID HA_HOST HA_PORT SHARE_HOST SHARE_NAME) | sort -u); \
	used=$$(find deploy -name kustomization.yaml -exec dirname {} \; | sort \
		| while IFS= read -r dir; do kubectl kustomize "$$dir"; done \
		| grep -oP '(?<!\$$)\$${[A-Za-z_][A-Za-z0-9_]*}' \
		| tr -d '$${}' | sort -u || true); \
	undeclared=$$(comm -13 <(echo "$$declared") <(echo "$$used") | grep . || true); \
	if [ -n "$$undeclared" ]; then \
		echo "Tokens substituted under deploy/ that scripts/k3s/cluster-config.json does not declare:" >&2; \
		echo "$$undeclared" >&2; \
		exit 1; \
	fi; \
	echo "$$(echo "$$used" | grep -c . || true) token(s) used, all declared."

# scripts/fixtures/household-values/ seeds one value of every shape the scan
# refuses - this proves the scan is actually refusing something, before the
# platform tree below is trusted to be clean.
scan-fixture:
	set -euo pipefail; \
	if bash scripts/check-household-values.sh -- scripts/fixtures/household-values; then \
		echo "check-household-values.sh passed on scripts/fixtures/household-values/, which seeds one value of every shape it refuses - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	echo "Fixture refused, as expected."

# The whole tree, minus the fixture - see scan-fixture's comment.
scan:
	bash scripts/check-household-values.sh -- . ':(exclude)scripts/fixtures/household-values'

# Same scan, replayed against every commit `git rev-list HEAD` reaches - an
# old commit legitimately predates a path that only exists on main today, so
# this skips the "paths resolve to a tracked file" assertion plain mode makes.
scan-history:
	bash scripts/check-household-values.sh --history -- . ':(exclude)scripts/fixtures/household-values'

# The plain pwsh tests under scripts/tests/: each is a script that throws on
# failure (no Pester), so pwsh -File is the whole runner. They dot-source the
# libraries under scripts/lib/ and run New-ExternalSecrets.ps1 against the
# invented fixtures in scripts/fixtures/script-tests/ - never a cluster, and
# never the scripts that dot-source with backslashes (those cannot run on the
# Linux CI runner; their preflight is checked by hand, see scripts/k3s/README.md).
script-tests:
	set -euo pipefail; \
	found=0; \
	for test in scripts/tests/*.test.ps1; do \
		found=$$((found + 1)); \
		echo "==> $$test"; \
		pwsh -NoProfile -NonInteractive -File "$$test"; \
	done; \
	if [ "$$found" -eq 0 ]; then \
		echo "No scripts/tests/*.test.ps1 found." >&2; \
		exit 1; \
	fi; \
	echo "$$found script test file(s) passed."

check: external-secrets-check kustomize-build portability script-tests scan-fixture scan

.PHONY: external-secrets-check kustomize-build portability script-tests scan-fixture scan scan-history check
