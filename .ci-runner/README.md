# Hoosh isolated GitHub Actions runner

A repository-scoped, low-resource runner for trusted HooshDigital CI jobs. The default target is the private `hooshedigital/hoosh-mcp-source` repository. The image and configuration are versioned here; no source code, token, host IP or production credential is committed.

## Security boundary

- Runs as a dedicated container on a private bridge network; no host network, published ports, host PID/IPC namespace, Docker socket, production mounts, SSH key or production credential.
- The container shares the host kernel, so it is not equivalent to a dedicated VM. Treat this as a constrained sandbox, not a boundary for arbitrary public/fork PR code.
- Container root receives only the capabilities needed to configure its own network namespace and drop privileges. The actual Actions runner process executes as UID/GID 1001 with an empty capability bounding/effective set and `no-new-privileges`.
- The runner user is not in `sudo` or `docker` groups. The job container has no Docker socket.
- Egress is default-deny at the container firewall. Only Squid's unprivileged UID can initiate outbound HTTP(S), and Squid allows the documented GitHub Actions endpoints plus Python/Node package registries. Private, loopback, link-local, metadata, reserved and the host's public IPv4 destinations are denied.
- Runner state is isolated under this directory. The registration token is read from a root-only directory and removed immediately after successful registration.
- One runner accepts one job at a time. Keep jobs bounded; do not attach Production credentials or deployment secrets to this runner.

## Trusted workflow policy

Do not route fork or untrusted pull-request code to this persistent runner. Use it only for owner-controlled branches and same-repository PRs authored by the repository owner. Workflow jobs must use read-only repository permissions, pin third-party actions to immutable commit SHAs, set `persist-credentials: false`, and never pass deployment secrets to test steps.

## Host preparation

The approved installation directory is:

`/home/ubuntu/hoosh-v04-sandbox/ci-runner`

1. Copy this `.ci-runner` directory to that location from the reviewed branch.
2. Create the writable runner state and root-only secret directories:
   - `state`: owner UID/GID 1001, mode 0700.
   - `secrets`: owner root:root, mode 0700.
3. Copy `.env.example` to `.env` and replace `HOOSH_CI_HOST_PUBLIC_IP` with the server's actual public IPv4.
4. Copy `host-blocks.conf.example` to `host-blocks.conf` and set its ACL to exactly `acl host_block dst REAL_PUBLIC_IP/32`. The entrypoint refuses to start if the host address is not blocked.
5. Build and validate the image:
   ```bash
   docker compose -f compose.yaml config --quiet
   docker compose -f compose.yaml build --pull
   docker compose -f compose.yaml run --rm --no-deps -e CI_RUNNER_SMOKE=1 hoosh-ci-runner
   ```
6. Generate a short-lived repository registration token for the exact `HOOSH_CI_REPOSITORY_URL`. Store it at `secrets/runner_registration_token` with owner root:root and mode 0600. Never paste it into chat, a GitHub file, an environment variable or a shell command shown in logs.
7. Start the service. After successful registration, the entrypoint deletes the one-time token file. Verify the runner is online in that repository's Settings → Actions → Runners.
8. Keep the runner scoped to the target repository. To move it to another repository, remove the old registration and generate a new repository-specific token; do not broaden access silently.

## Verification and rollback

Required smoke evidence: UID/GID 1001, zero effective/bounding capabilities, no Docker socket, proxy success to GitHub, direct egress denied, metadata denied, and host-public-IP denied with HTTP 403.

Rollback only this service and its dedicated network:

```bash
docker compose -f compose.yaml down
docker network rm hoosh-ci-isolated 2>/dev/null || true
```

Preserve the runner state until the runner is removed from the target repository's Actions → Runners page. Never run global Docker prune commands or modify other containers/networks.
