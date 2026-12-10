# Hoosh Local CI — worker and evidence

This is the source and operator guide for the private, bounded CI worker. The public repository contains only generic code and synthetic fixtures. Private repositories, logs, receipts, access tokens, and state databases remain on the dedicated host.

## What runs

The operator-owned systemd timer invokes a bounded scheduler. The scheduler reads a root-owned, mode-0600 manifest of exact local checkout paths, immutable commit SHAs, and immutable Docker image digests. It admits at most the configured number of jobs per tick and uses the SQLite queue for idempotency and history.

The worker exports the exact Git commit, excluding untracked and modified worktree content, and executes only the fixed Python unittest profile inside an already-present, digest-pinned image. No arbitrary command is accepted. The container has no network, Docker socket, or deployment credentials; source is read-only, execution uses a non-root identity, and CPU, memory, PIDs, runtime, log size, and temporary storage are bounded.

## V0.4/V0.5/V0.6 behavior

- A shared nonblocking host lock coordinates this worker with the enrolled Native CI profiles. A busy lock defers work before a job is claimed; there is no tight retry loop.
- The scheduler has a bounded history and queue. Duplicate repo + commit + image admissions reuse the existing job identity.
- V0.5 creates an additive SQLite evidence table. A passing job stores the exact commit, immutable image reference, fixed profile hash, worker source hash, bounded log SHA-256, outcome details, and a receipt SHA-256.
- Verify a receipt with the local command: coordinator.py --state-dir "$CI_STATE" receipt --job <job-id>. Verification fails closed for altered logs, altered receipt records, non-passing jobs, and legacy passing records created before V0.5 that have no evidence row.
- Receipts are local integrity checks. They are not signed against a privileged administrator, do not prove that every relevant test exists, and do not authorize deployment.
- Docker image layers are reused by digest. Jobs run with pull disabled; dependencies must already be present in the reviewed image. No arbitrary shared pip/npm cache or network package installation is exposed to jobs.

## Operator commands

Use only reviewed local paths and exact commit IDs. Run these operator examples from `local-ci/` in an authorized checkout. They are templates, not credentials or live project admissions:

    python3 coordinator.py --state-dir "$CI_STATE" status
    python3 coordinator.py --state-dir "$CI_STATE" enqueue --repo /approved/local/checkout --sha <40-character-commit-sha> --image <reviewed-image@sha256:digest>
    python3 coordinator.py --state-dir "$CI_STATE" work-once
    python3 coordinator.py --state-dir "$CI_STATE" receipt --job <job-id>

To run only the Python unit tests, use the same discovery path as CI from the **repository root**:

```bash
python3 -m unittest discover -s local-ci -p 'test_*.py' -v
```

This unit-test command does not enroll a project, start the worker, or run the separate Docker fixture in GitHub CI.

The scheduler manifest is deliberately owner-managed. Do not give PARSA, a public endpoint, a fork, or an arbitrary agent Docker access or write access to the manifest. The host manifest was empty at the last recorded verification. V0.6 host rollout has not been verified yet, so do not assume the deployed host accepts the new profile identifiers. Idle ticks do not imply that real project heads are being tested.

## Host verification (2026-12-02)

- Exact V0.5 source blob was checked against GitHub and installed with a rollback copy.
- All 23 coordinator and scheduler tests passed on the host.
- A synthetic offline Docker job passed; its receipt matched the commit, immutable image, worker/profile hashes, and log digest.
- The installed receipt command accepted the valid record, rejected a deliberately modified log, and accepted the restored original log.
- Existing two legacy queue records were preserved. They remain marked passed, but V0.5 correctly refuses to issue a receipt for them because they predate evidence capture.
- The official empty scheduler tick returned success. The timer is enabled and uses a two-minute inactive interval plus a randomized delay; verify the live timer status before relying on a particular next-run time.

## Limits

This is CI, not CD. It does not fetch remote GitHub commits, build arbitrary project dependency images, sign attestations, publish artifacts, promote releases, deploy applications, or perform automatic Production rollback. Those capabilities require separate designs, permissions, tests, and owner-approved rollout.

## Allowlisted test profiles (V0.6 merged; host rollout pending)

V0.6 is merged into the public `main` branch. The manifest may optionally select a static profile identifier; it cannot supply shell code, test paths or arbitrary arguments. `python-tests` discovers `tests/test_*.py`; `local-ci-tests` discovers `local-ci/test_*.py`, matching this repository's actual layout. The selected profile identifier and its fixed script hash are included in each receipt. Existing V0.5 database rows migrate additively to `python-tests`; an existing repo/commit/image identity cannot silently change profile. Unknown profiles fail closed. No live project is admitted by changing the profile registry alone; the operator still controls the exact-commit manifest.
