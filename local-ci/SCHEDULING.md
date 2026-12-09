# Scheduling, admission policy, and shared lock

## Admission model

The scheduler consumes a private, operator-owned manifest of exact commits, local repository paths, and immutable local image digests. It does not poll GitHub or resolve branch names. It does not fetch source, accept arbitrary commands, or deploy. A maximum of three jobs per tick is permitted by the schema; the live host currently uses a limit of one. A deferred job remains queued.

The JSON shape is:

    {"version":1,"max_jobs":1,"jobs":[]}

Each admission requires three fields:
- `repo`: absolute path to an approved local checkout;
- `sha`: 40 lowercase hexadecimal characters identifying the exact commit;
- `image`: immutable repository@sha256:digest already present on the host.

The only optional field in the V0.6 source schema is `profile`. If omitted, it defaults to `python-tests`; `local-ci-tests` is also allowed. Other fields are rejected. This describes the source schema, not the version installed on any host.

The manifest must be a regular file, owned by the worker, mode 0600, and no larger than the configured limit. Use an empty list until a project, its test profile, and its dependency image have been reviewed. Updating the manifest is a privileged operator action; do not make it writable by PARSA or any job.

## Host scheduler

The dedicated host runs hoosh-local-ci.timer and hoosh-local-ci.service. The timer is configured with OnBootSec=3min, OnUnitInactiveSec=2min, and a randomized delay of up to 15 seconds. The service is a bounded one-shot tick; it does not stay resident. The service uses a private state directory and publishes an atomic status summary without source paths or raw logs.

A successful idle tick means the scheduler ran and found no admitted work. It does not mean that all GitHub repositories or all private projects were tested. The manifest was intentionally empty during the last recorded host verification. V0.6 profile support is merged in GitHub, but host rollout and a non-empty approved manifest remain pending.

## Shared Native CI admission

The host provisions /run/hoosh-ci-coordination/execution.lock as a root-owned regular file mode 0644 inside a root-owned 0755 directory. The local scheduler and enrolled Native CI profiles use the same inode. The lock is nonblocking: a contender defers before claiming work. Missing, unsafe, or symlinked lock paths fail closed.

The outer Native CI all-profile coordinator is not wrapped because it invokes the individual enrolled profiles; wrapping both levels would deadlock. Existing profile commands and their test gates must remain intact when changing the drop-ins.

GitHub-hosted Actions runners do not participate in this host mutex. The dedicated GitHub self-hosted runner is a separate execution plane and needs independent health monitoring. Do not infer its online status from the Docker container health check alone; verify its GitHub runner registration state.

## Evidence and retention

V0.5 receipts bind a passing local job to its exact commit, immutable image, worker/profile hashes, and bounded log digest. Keep logs and receipts private; test output may contain sensitive project details. Receipt SHA-256 is an integrity check inside the private database, not a digital signature against a privileged host administrator.

The SQLite history is bounded. Archive evidence through an approved retention process before rotating state. Do not delete the lock while a participant is running. On interruption, the worker marks the job interrupted and does not automatically retry it; reconciliation is required.

## Installation and rollback

Systemd units and source are installed only through an owner-approved operation after inspecting the actual host, preserving the previous files and database, verifying exact Git source hashes, and testing the synthetic offline fixture. Rollback restores the prior coordinator source and restarts only the dedicated local CI timer. No application service should be modified by this CI installation.

## Allowlisted test profiles

V0.6 adds two static identifiers: `python-tests` (`tests/`) and `local-ci-tests` (`local-ci/`). The manifest may specify `profile`; if omitted it uses the backward-compatible `python-tests` profile. The scheduler rejects any other profile and never accepts a shell command or path from the manifest. Each receipt records the profile identifier and hash of its fixed command. The existing queue database gains one additive `profile` column with a legacy-safe default; existing records are preserved.
