# Production readiness contract (advisory)

The bounded CI worker is not a deployment service. Keep its no-network, no-deployment-credentials, fixed test-profile and owner-managed admission boundaries unchanged.

This generic, pure evaluator identifies missing or inconsistent release evidence before an independently authorized operator reviews a release. It does not read host state, sign evidence, consume approvals, launch subprocesses, deploy or roll back. All fixtures are synthetic. Do not copy private project identifiers, artifact digests, credentials or logs into this public repository.

## Required independent inputs

- Exact project identity, commit, artifact SHA-256 and expected baseline inventory SHA-256.
- Verified evidence for build, unit, HTTP, browser, security and restore checks (maximum 24 hours old).
- Independent review tied to the exact identity, with at most one hour validity.
- A fresh independently measured preflight (maximum five minutes old): matching live baseline, protected backup with verified restoration, validated native configuration and capacity.

The evaluator accepts structured observations, not proof of authenticity. A real control plane must authenticate evidence sources, bind the review to a trusted owner identity, prevent replay with durable transactional state, and re-check the live baseline under exclusive release coordination. This change does not implement that control plane. Even a complete input set returns READY_FOR_INDEPENDENT_OPERATOR_REVIEW, never execution_authorized or production_deployed.

## Production-first policy

Use production read-only observations to prioritize work and confirm real outcomes. Low-risk approved application releases may use standard release windows and reviewed scoped interfaces once available. Configuration changes, identity, network, payment and destructive operations retain separate risk gates. On missing or contradictory evidence, stop the release and report the exact reason. A green build is not a deployment.

## Tests

Run `python3 -m unittest discover -s local-ci -p 'test_*.py' -v`. The new evaluator tests integrate with the existing synthetic CI job. The existing worker, scheduler and service configuration are not modified. No production service or permission is created by this source change.
