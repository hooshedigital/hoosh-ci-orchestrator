# AGENTS.md — Hoosh CI Orchestrator

**Project ID:** `ci`  
**Canonical repository:** `hooshedigital/hoosh-ci-orchestrator`  
**Visibility:** Public — this repository must remain free of private project material.

## First read
Read the central catalog, `README.md`, `.github/workflows/`, `local-ci/` and the current release/acceptance issue. Confirm the exact main commit and latest workflow run before reporting status.

## Public-repository boundary
Never commit private project source, private checkout paths, host inventory, CI logs, receipts containing sensitive metadata, tokens, deployment credentials, host-specific manifests or secrets. Use synthetic fixtures only.

## Execution model
- Preserve the fixed, code-owned test profiles and strict input validation.
- Never introduce arbitrary shell commands, user-supplied paths, branch-following fetches, network-enabled test containers, Docker socket mounts or deployment credentials into the test worker.
- Do not add private projects to the host admission manifest or run their code without explicit owner approval and a separately verified local mapping/image digest.
- A GitHub Actions pass validates only this public source and its synthetic tests. It does not prove host rollout, private-project coverage or Production deployment.
- Keep CI coordination separate from deployment and rollback authorization.

## Verification
Test receipt integrity, tampered-log rejection, profile allowlisting, immutable commit/image binding, time/resource bounds and denial cases. Report the exact workflow run URL and commit SHA.

## Completion receipt
Report baseline/commit SHA, changed paths, test profile and results, whether only synthetic fixtures were used, host rollout state, security findings and next gate.
