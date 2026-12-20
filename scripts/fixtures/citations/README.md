Seeded-bad files for `make citations-fixture`, a small tree for
`scripts/check-citations.sh` with invented content only.

`seeded/` holds one file per refused shape:

- `plan-citation.txt`: `cluster plan` and `CLUSTER PLAN`, and `Phase 4` and
  `PHASE 4`.
- `step-id.yaml`: a bare step id, `3b.10`, in a file extension the rule does
  not excuse.
- `router-vendor.txt`: `pfSense` and `PFSENSE`.

Beside them, files the check must *not* refuse:

- `allowed-step-id.ps1` and `allowed-step-id.md`: the same bare step id, but
  in the two extensions where it may be quoted as a label.
- `allowed.txt`: `unbounded` and `unbound`, ordinary words this check does
  not read as the router vendor; a version and a hash shaped like a step id
  but not one; and a `"phase": 3` field, not the prose citation.
