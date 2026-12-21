# Several recipes below use process substitution (`<(...)`), which /bin/sh
# does not have on every platform this runs on.
SHELL := /bin/bash

# pwsh is preinstalled on GitHub's hosted Ubuntu runner, and expected on a
# developer's machine the same way kubectl and helm are.
external-secrets-check:
	pwsh -NoProfile -File scripts/secrets/New-ExternalSecrets.ps1 -Check

# The write half of the check above: run it after a change to
# scripts/secrets/parameters.json, then commit what it changed.
external-secrets:
	pwsh -NoProfile -File scripts/secrets/New-ExternalSecrets.ps1

# docs/values.md is rendered from cluster-config.json, parameters.json and
# scripts/values/other-values.json. Edit those, never the document; run this
# after, and commit the result. The check fails until the two agree.
values-document:
	pwsh -NoProfile -File scripts/values/New-ValuesDocument.ps1

values-document-check:
	pwsh -NoProfile -File scripts/values/New-ValuesDocument.ps1 -Check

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
# The 'site-configmap' entry of scripts/values/other-values.json is declared
# below because it is not an operator value and so does not belong in
# cluster-config.json: it comes from the image-tags ConfigMap the site
# repository carries, which image automation rewrites.
#
# The token listing is scripts/list-substitution-tokens.sh, the same piece of
# code scripts/check-values-tree.sh uses, so the two cannot drift apart - and
# it gives the same answer with BSD and GNU tools, which a raw `grep -oP` does
# not. The word boundary around an address is written as a character class for
# the same reason: BSD grep's `\b` is not portable.
portability:
	set -euo pipefail; \
	bound_pre='(^|[^0-9A-Za-z_])'; \
	bound_post='([^0-9A-Za-z_]|$$)'; \
	hits=$$(grep -rnE "$${bound_pre}([0-9]{1,3}\.){3}[0-9]{1,3}$${bound_post}" deploy \
		| grep -vE "$${bound_pre}(1\.1\.1\.1|8\.8\.8\.8)$${bound_post}" || true); \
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
		<(jq -r '.values[]|select(.kind=="site-configmap").name' scripts/values/other-values.json) | sort -u); \
	used=$$(bash scripts/list-substitution-tokens.sh | cut -f1 | sort -u); \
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
	set -uo pipefail; \
	output=$$(bash scripts/check-household-values.sh -- scripts/fixtures/household-values 2>&1) && status=0 || status=$$?; \
	if [ "$$status" -ne 1 ]; then \
		echo "check-household-values.sh exited $$status against scripts/fixtures/household-values/, which seeds one value of every shape it refuses - expected exactly 1 (refused), not a pass (0) or the script failing on itself (2 or 3):" >&2; \
		echo "$$output" >&2; \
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

# The release version arithmetic: which tag comes next, and what it refuses.
# Bash, run against invented tag lists - never this repository's tags.
release-test:
	bash scripts/tests/next-version.test.sh

# What LOG_FORWARDS does to the fluent-bit config: nothing when it is empty,
# one more output per forward when it is not. Renders the HelmRelease's own
# chart with helm - needs kubectl, yq, helm and the network.
fluent-bit-forwards-test:
	bash scripts/tests/fluent-bit-forwards.test.sh

# Every platform workflow is dispatchable and callable from an installation
# at a tag, and checks Aviary out at the commit it was called at - see the top
# of scripts/check-workflows-callable.sh. Needs yq (preinstalled on GitHub's
# hosted runners); jq comes from scripts/lib/require-jq.sh.
workflows-callable:
	bash scripts/check-workflows-callable.sh

# scripts/fixtures/workflows-callable/ seeds one workflow per rule the check
# enforces. This proves the check refuses each of them, by the message that
# names it, before the real tree above is trusted.
workflows-callable-fixture:
	set -euo pipefail; \
	out=$$(mktemp); \
	trap 'rm -f "$$out"' EXIT; \
	if bash scripts/check-workflows-callable.sh -- scripts/fixtures/workflows-callable 2> "$$out"; then \
		echo "check-workflows-callable.sh passed on scripts/fixtures/workflows-callable/, which seeds every defect it refuses - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	for expected in \
		"no-call.yml: does not declare workflow_call" \
		"bad-inputs.yml: input host is under workflow_dispatch but not workflow_call" \
		"bad-inputs.yml: input extra is under workflow_call but not workflow_dispatch" \
		"bad-inputs.yml: input count: default is" \
		"bad-inputs.yml: input mode: type is" \
		"bad-checkout.yml: job run, step \"Check out scripts\": a checkout of Aviary must take repository:" \
		"bad-checkout.yml: job run, step \"Check out scripts\": a checkout of Aviary must take ref:" \
		"bad-checkout.yml: job run, step \"Check out the caller\": a checkout into .installation must take repository:" \
		"bad-checkout.yml: secret EXAMPLE_TOKEN is read but not declared"; do \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "The fixture was refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	echo "Fixture refused for every seeded defect, as expected."

# The seed workflow declares exactly the secrets the platform reads on its path
# - see the top of scripts/check-seed-secrets.sh. Needs yq, like the check above.
seed-secrets:
	bash scripts/check-seed-secrets.sh

# scripts/fixtures/seed-secrets/ holds one tree per direction the check refuses:
# a secret declared and not read, and one read and not declared.
seed-secrets-fixture:
	set -euo pipefail; \
	out=$$(mktemp); \
	trap 'rm -f "$$out"' EXIT; \
	for fixture in extra-declared missing-declared; do \
		if bash scripts/check-seed-secrets.sh -- "scripts/fixtures/seed-secrets/$$fixture" 2>> "$$out"; then \
			echo "check-seed-secrets.sh passed on scripts/fixtures/seed-secrets/$$fixture, which seeds a defect it refuses - the guard is not refusing anything." >&2; \
			exit 1; \
		fi; \
	done; \
	for expected in \
		"secret STALE_TOKEN is declared under workflow_call.secrets but the platform does not read it" \
		"secret ALPHA_KEY is read on this path but not declared" \
		"secret OPERATOR_KEY is read on this path but not declared"; do \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "The fixtures were refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	echo "Fixtures refused for every seeded defect, as expected."

# Every value a token, a workflow or a script reads is declared by a map, and
# every value a map declares is read by one of them - see the top of
# scripts/check-values-tree.sh for the two directions and the exceptions.
# Needs yq and jq, like the checks above.
values-tree:
	bash scripts/check-values-tree.sh

# scripts/fixtures/values-tree/seeded/ seeds one defect per message the check
# refuses, plus the two exceptions and the prose-only mention that must not be
# flagged. scripts/fixtures/values-tree/no-tokens, no-workflows and
# no-map-entries each hold a tree missing the one thing their name says, so
# the check refuses before any comparison - a guard that looked at nothing
# does not pass.
values-tree-fixture:
	set -euo pipefail; \
	out=$$(mktemp); \
	trap 'rm -f "$$out"' EXIT; \
	if bash scripts/check-values-tree.sh -- scripts/fixtures/values-tree/seeded 2> "$$out"; then \
		echo "check-values-tree.sh passed on scripts/fixtures/values-tree/seeded/, which seeds one defect per message it refuses - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	for expected in \
		"token UNDECLARED_TOKEN is neither a declared key nor the image tag" \
		"vars.UNDECLARED_VAR is read but no map declares it" \
		"secrets.UNDECLARED_SECRET is read but no map declares it" \
		"lookup UNDECLARED_LOOKUP is read but no map declares it" \
		"scripts/k3s/cluster-config.json: key ORPHAN_CLUSTER_KEY is declared but no token reads it" \
		"scripts/secrets/parameters.json: parameter core/orphan-param is declared but no ExternalSecret names it" \
		"scripts/secrets/parameters.json: bootstrap key orphan-boot-key is declared but no manifest reads it" \
		"scripts/values/other-values.json: ORPHAN_OTHER is declared but nothing reads it" \
		"scripts/values/other-values.json: key SEEDED_SITE_TAG is declared but no token reads it"; do \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "The seeded fixture was refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	for excused in "GITHUB_TOKEN is read" "PROSE_ONLY" "TEST_ONLY_LOOKUP"; do \
		if grep -qF -- "$$excused" "$$out"; then \
			echo "The seeded fixture was refused for $$excused, which the check's own exceptions must excuse." >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	for pair in \
		"no-tokens:no tokens were found" \
		"no-workflows:no workflows were found" \
		"no-map-entries:scripts/k3s/cluster-config.json has no entries"; do \
		fixture="$${pair%%:*}"; \
		expected="$${pair#*:}"; \
		if bash scripts/check-values-tree.sh -- "scripts/fixtures/values-tree/$$fixture" 2> "$$out"; then \
			echo "check-values-tree.sh passed on scripts/fixtures/values-tree/$$fixture/, which looks at nothing - the guard is not refusing anything." >&2; \
			exit 1; \
		fi; \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "scripts/fixtures/values-tree/$$fixture/ was refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	echo "Fixtures refused for every seeded defect and every empty tree, as expected."

# Every relative link in the tracked markdown leads to something tracked - see
# the top of scripts/check-links.sh for what counts as a link.
links:
	bash scripts/check-links.sh

# scripts/fixtures/links/seeded/ seeds one dead inline link and one dead
# reference definition, plus link syntax in a fence and a code span that must
# not be flagged. scripts/fixtures/links/no-links/ has no relative link at all,
# so the check refuses it - a guard that looked at nothing does not pass.
links-fixture:
	set -euo pipefail; \
	out=$$(mktemp); \
	trap 'rm -f "$$out"' EXIT; \
	if bash scripts/check-links.sh -- scripts/fixtures/links/seeded 2> "$$out"; then \
		echo "check-links.sh passed on scripts/fixtures/links/seeded/, which seeds dead links - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	for expected in \
		"gone.md -> gone.md" \
		"gone-too.md -> gone-too.md"; do \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "The seeded fixture was refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	for excused in "in-a-fence" "in-a-code-span"; do \
		if grep -qF -- "$$excused" "$$out"; then \
			echo "The seeded fixture was refused for $$excused, which is not a link." >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	if bash scripts/check-links.sh -- scripts/fixtures/links/no-links 2> "$$out"; then \
		echo "check-links.sh passed on scripts/fixtures/links/no-links/, which looks at nothing - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	if ! grep -qF -- "no relative links were found" "$$out"; then \
		echo "scripts/fixtures/links/no-links/ was refused, but not for: no relative links were found" >&2; \
		cat "$$out" >&2; \
		exit 1; \
	fi; \
	echo "Fixtures refused for every seeded dead link and the tree with no links, as expected."

# Every tracked file is checked for a citation of the old build plan or a
# router vendor's name - see the top of scripts/check-citations.sh.
citations:
	bash scripts/check-citations.sh

# scripts/fixtures/citations/seeded/ seeds one file per shape the check
# refuses, plus files in the extensions and shapes it must not refuse - see
# that directory's README.md. A tree with no tracked file is itself a
# failure, so an empty repository is checked too.
citations-fixture:
	set -euo pipefail; \
	out=$$(mktemp); \
	dir=$$(mktemp -d); \
	trap 'rm -f "$$out"; rm -rf "$$dir"' EXIT; \
	if bash scripts/check-citations.sh -- scripts/fixtures/citations/seeded 2> "$$out"; then \
		echo "check-citations.sh passed on scripts/fixtures/citations/seeded/, which seeds every shape it refuses - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	for expected in \
		"plan-citation.txt:1: plan-citation" \
		"plan-citation.txt:2: plan-citation" \
		"plan-citation.txt:3: plan-citation" \
		"plan-citation.txt:4: plan-citation" \
		"step-id.yaml:1: step-id" \
		"router-vendor.txt:1: router-vendor" \
		"router-vendor.txt:2: router-vendor"; do \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "The seeded fixture was refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	for excused in "allowed-step-id.ps1" "allowed-step-id.md" "allowed.txt"; do \
		if grep -qF -- "$$excused" "$$out"; then \
			echo "The seeded fixture was refused for $$excused, which must not be." >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	git init -q "$$dir"; \
	if bash scripts/check-citations.sh -- "$$dir" 2> "$$out"; then \
		echo "check-citations.sh passed on an empty repository, which has no tracked file - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	if ! grep -qF -- "no tracked file was found" "$$out"; then \
		echo "An empty repository was refused, but not for: no tracked file was found" >&2; \
		cat "$$out" >&2; \
		exit 1; \
	fi; \
	echo "Fixtures refused for every seeded shape and the tree with no tracked file, and allowed every shape that must pass, as expected."

# The starter for a new installation's repository: a caller for each platform
# workflow, a pointer for each layer, the source for Aviary at a tag, the
# second repository's root and a README. Written into an empty directory, for
# the Aviary at <owner>/<repo> and a release tag, and never committed here:
#
#   make starter REPO=<owner>/<repo> TAG=<tag> OUT=<empty directory>
#
# The Release workflow runs this on each tag and attaches the result to the
# release. Needs yq and jq, like the checks above.
starter:
	set -euo pipefail; \
	if [ -z "$(REPO)" ] || [ -z "$(TAG)" ] || [ -z "$(OUT)" ]; then \
		echo "usage: make starter REPO=<owner>/<repo> TAG=<tag> OUT=<empty directory>" >&2; \
		exit 2; \
	fi; \
	bash scripts/new-starter.sh "$(REPO)" "$(TAG)" "$(OUT)"

# Generates a starter into a temporary directory with an invented owner and
# tag, and fails unless every caller and pointer matches the file it was made
# from and `kubectl kustomize` builds the starter's roots - see the top of
# scripts/check-starter.sh. Nothing generated is kept.
starter-check:
	set -euo pipefail; \
	dir=$$(mktemp -d); \
	trap 'rm -rf "$$dir"' EXIT; \
	bash scripts/new-starter.sh example-owner/example-aviary v9.9.9 "$$dir/starter"; \
	bash scripts/check-starter.sh --repo example-owner/example-aviary --tag v9.9.9 . "$$dir/starter"

# scripts/fixtures/starter/aviary/ is a small invented Aviary. This writes a
# starter from it and expects the check to pass, then expects the check to
# refuse scripts/fixtures/starter/bad/, a hand-broken starter of it, for each
# defect by the message that names it - see that directory's README.md. It
# also expects the generator to refuse a directory that is not empty.
starter-check-fixture:
	set -euo pipefail; \
	dir=$$(mktemp -d); \
	out=$$(mktemp); \
	trap 'rm -rf "$$dir"; rm -f "$$out"' EXIT; \
	bash scripts/new-starter.sh example-owner/example-aviary v9.9.9 "$$dir/starter" scripts/fixtures/starter/aviary; \
	if ! bash scripts/check-starter.sh --repo example-owner/example-aviary --tag v9.9.9 scripts/fixtures/starter/aviary "$$dir/starter" 2> "$$out"; then \
		echo "check-starter.sh refused a starter that new-starter.sh wrote from scripts/fixtures/starter/aviary/:" >&2; \
		cat "$$out" >&2; \
		exit 1; \
	fi; \
	if bash scripts/check-starter.sh --repo example-owner/example-aviary --tag v9.9.9 scripts/fixtures/starter/aviary scripts/fixtures/starter/bad 2> "$$out"; then \
		echo "check-starter.sh passed on scripts/fixtures/starter/bad/, which seeds every defect it refuses - the guard is not refusing anything." >&2; \
		exit 1; \
	fi; \
	for expected in \
		"gamma.yml: no caller in the starter" \
		"alpha.yml: dispatch input host is not the called workflow's" \
		"alpha.yml: secret EXAMPLE_TOKEN is declared by the called workflow but not passed" \
		"beta.yml: the job's permissions are null, the called workflow's are" \
		"layer.yaml: Kustomization layer-one still names the flux-system source" \
		"deploy/cluster: kubectl kustomize does not build it"; do \
		if ! grep -qF -- "$$expected" "$$out"; then \
			echo "The fixture was refused, but not for: $$expected" >&2; \
			cat "$$out" >&2; \
			exit 1; \
		fi; \
	done; \
	if bash scripts/new-starter.sh example-owner/example-aviary v9.9.9 "$$dir/starter" scripts/fixtures/starter/aviary 2> "$$out"; then \
		echo "new-starter.sh wrote into a directory that was not empty." >&2; \
		exit 1; \
	fi; \
	if ! grep -qF -- "is not an empty directory" "$$out"; then \
		echo "new-starter.sh refused a directory that was not empty, but not for that: $$(cat "$$out")" >&2; \
		exit 1; \
	fi; \
	echo "Fixture refused for every seeded defect, as expected."

check: external-secrets-check values-document-check kustomize-build portability values-tree-fixture values-tree script-tests release-test fluent-bit-forwards-test scan-fixture scan workflows-callable-fixture workflows-callable seed-secrets-fixture seed-secrets links-fixture links citations-fixture citations starter-check-fixture starter-check

.PHONY: external-secrets-check external-secrets values-document values-document-check kustomize-build portability values-tree-fixture values-tree script-tests release-test fluent-bit-forwards-test scan-fixture scan scan-history workflows-callable-fixture workflows-callable seed-secrets-fixture seed-secrets links-fixture links citations-fixture citations starter starter-check-fixture starter-check check
