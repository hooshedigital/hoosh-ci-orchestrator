# Hoosh isolated GitHub Actions runner

A repository-scoped, low-resource runner for trusted HooshDigital CI jobs. The default target is the private `hooshedigital/hoosh-mcp-source` repository. The image and configuration are versioned here; no source code, token, host IP or production credential is committed.

## Security boundary

- Runs on Docker's default `bridge` network (not a user-defined network), with no published ports, host network, host PID/IPC namespace, Docker socket, production mounts, SSH key or production credential. This deliberately avoids Docker's `127.0.0.11` embedded DNS proxy, which can bypass per-UID filtering inside the container.
- The container shares the host kernel, so it is not equivalent to a dedicated VM. Treat this as a constrained sandbox, not a boundary for arbitrary public/fork PR code.
- Container root receives only the capabilities needed to configure its own network namespace and drop privileges. Squid starts under that constrained root identity solely to perform its documented `cache_effective_user=proxy` drop; all serving Squid processes are verified as UID/GID 13. The actual Actions runner process executes as UID/GID 1001 with an empty capability bounding/effective set and `no-new-privileges`.
- The runner user is not in `sudo` or `docker` groups. The job container has no Docker socket.
- Egress is default-deny at the container firewall. Loopback is allowlisted by identity: trusted Squid/root service identities can use loopback IPC but are explicitly denied Docker's DNS stub at 127.0.0.11; runner UID 1001 can reach only TCP 3128. IPv6 loopback is similarly restricted to the Squid/root IPC identities. Only Squid can initiate outbound HTTP(S), and Squid allows the documented GitHub Actions endpoints plus Python/Node package registries. Private, loopback, link-local, metadata, reserved and the host's public IPv4 destinations are denied.
- Runner state is isolated under this directory. The registration token is read from a root-only directory and removed immediately after successful registration.
- One runner accepts one job at a time. Keep jobs bounded; do not attach Production credentials or deployment secrets to this runner.

## Trusted workflow policy

Do not route fork or untrusted pull-request code to this persistent runner. Use it only for owner-controlled branches and same-repository PRs authored by the repository owner. Workflow jobs must use read-only repository permissions, pin third-party actions to immutable commit SHAs, set `persist-credentials: false`, and never pass deployment secrets to test steps.

## Host preparation

The approved installation directory is:

`/home/ubuntu/hoosh-v04-sandbox/ci-runner`

The reviewed `bootstrap-host.sh` performs the installation as one bounded operation after independent owner approval. It requires the caller to provide the exact reviewed source commit in `HOOSH_CI_SOURCE_SHA`:

1. Verifies the exact GitHub CLI identity (`hooshedigital`), private target repository, runner-admin API access, Docker and Compose.
2. Backs up an existing runner directory (maximum 1 GiB) before replacing source files; it refuses to replace an existing runner container or duplicate GitHub runner.
3. Detects the host's public IPv4, writes it only to ignored local `.env` and `host-blocks.conf`, and enforces the exact host-IP deny rule.
4. Builds the pinned image and runs the host-specific isolation smoke before registration.
5. Generates a short-lived repository registration token using the existing `ubuntu` GitHub CLI login, writes it directly to the root-only ignored secret directory, starts the runner and verifies that it is online.
6. The container deletes the one-time token after successful registration. The runner is repository-scoped to `hooshedigital/hoosh-mcp-source` and restarts automatically with Docker after a host reboot.

The bootstrap stops and rolls back only its own container and runner registration if a gate fails. It never prints or commits a token, reads Production credentials, edits host firewall policy directly or modifies existing application services. It uses the pre-existing Docker default bridge and does not create, change or remove shared Docker networks. If the existing GitHub CLI identity lacks repository runner-administration permission, it stops without attempting a broader credential workaround.

Do not run the script manually outside the approved root-task flow. The bootstrap refuses to proceed unless at least 1.8 GiB RAM and 5 GiB disk are available, the existing GitHub CLI identity is exactly `hooshedigital`, and the target repository is private and grants runner-administration access. The source branch and exact commit must be reviewed before the root task invokes it.

## Verification and rollback

Required smoke evidence: UID/GID 1001, zero effective/bounding capabilities, no Docker socket, proxy success to GitHub, direct egress denied, metadata denied, and host-public-IP denied with HTTP 403.

Rollback only this service:

```bash
docker compose -f compose.yaml down
```

Preserve the runner state until the runner is removed from the target repository's Actions → Runners page. Never run global Docker prune commands or modify other containers/networks.
