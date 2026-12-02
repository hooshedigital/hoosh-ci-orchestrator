# Local CI coordinator — experimental candidate

This operator-only Linux CLI runs a fixed Python unittest profile against an exact local Git commit, using a local Docker engine rather than GitHub Actions. SQLite records deduplicated jobs and outcomes. A single worker lock prevents concurrent execution. Interrupted jobs require reconciliation; no automatic retry or deployment. The worker must be run only on a dedicated, trusted CI host/VM with a private state directory and approved local checkouts. Docker daemon access is privileged; never expose this CLI as a public endpoint or give arbitrary agents access to it.

Prerequisites: Python 3.10+, Git, Docker, an operator-reviewed Python image already present by immutable digest, and a trusted local repository checkout. Never put private source, logs, credentials or job state in this public repository.

Commands (replace placeholders with locally approved values):
```sh
python3 local-ci/coordinator.py --state-dir /private/ci-state enqueue --repo /approved/checkout --sha <40-hex-commit> --image <python-image@sha256:digest>
python3 local-ci/coordinator.py --state-dir /private/ci-state work-once
python3 local-ci/coordinator.py --state-dir /private/ci-state status
python3 -m unittest discover -s local-ci -p 'test_*.py' -v
```

Source is exported from the pinned commit, excluding untracked and modified files; Git archive attributes apply. Symlinks and special files are rejected. The container has no network, Docker socket or deployment credentials; read-only root/source mounts, bounded writable tmpfs, nonroot identity, no capabilities, bounded CPU/RAM/PIDs/runtime/logs. Dependencies must already exist in the reviewed image. Job output stays in the private state directory. Logs may contain sensitive project output; do not publish them. Only a fixed unittest command is supported; no arbitrary commands, checkout credentials, automatic GitHub writes, service installation or Production deployment.

Current limitations: no scheduling service, no remote API, no private-project-specific dependency image, no artifact signing, no promotion or deployment. A dedicated VM and operator-approved policy are required before real private workloads. The public verification workflow tests synthetic fixtures only. A successful unit test is not evidence of live installation or Production readiness.
