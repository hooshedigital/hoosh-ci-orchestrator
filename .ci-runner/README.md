# Hoosh isolated self-hosted runner

Repository-scoped runner for \`hooshedigital/hoosh-ci-orchestrator\` only. It uses GitHub's published minimal ARC runner image as the base and removes the base image's passwordless sudo path before execution.

## Security model

- One Docker container; no host network, published ports, Docker socket, host PID/IPC namespace, or production mounts.
- 1 CPU, 1536 MiB RAM, 384 PIDs, read-only root filesystem, bounded tmpfs and rotated logs.
- Container receives only \`CAP_NET_ADMIN\` to install firewall rules inside its own network namespace. The runner process drops the entire capability bounding set and runs as UID/GID 1001 with no-new-privileges.
- Passwordless sudo and membership in sudo/docker groups are removed from the runner user.
- Container OUTPUT policy is DROP. Only the unprivileged Squid proxy UID can initiate outbound TCP 80/443.
- Squid allows only GitHub and package-registry domains and denies private, loopback, link-local, metadata, reserved and host addresses.
- IPv6 egress is disabled. The host-specific public IP deny rule is supplied locally in \`host-blocks.conf\`, which is ignored by Git.
- No deployment credentials. Only trusted \`workflow_dispatch\` and scheduled workflows; never add pull_request, pull_request_target, workflow_run from untrusted workflows, or fork triggers.

This is still a container sharing the production host kernel, not a separate VM. A dedicated VM provides a stronger isolation boundary.

## Host preparation

1. Create \`state\` and \`secrets\`; set both to mode 0700. Set state ownership to UID/GID 1001.
2. Copy \`host-blocks.conf.example\` to \`host-blocks.conf\` and replace the example with the host's own public IPv4 /32. Do not commit the real address.
3. Build with \`docker compose -f compose.yaml build\`.
4. Run the security smoke test using \`CI_RUNNER_SMOKE=1\`, no registration token, and no runner registration. Require proxy access to GitHub, direct egress denial, metadata denial, and zero effective/bounding capabilities.
5. Generate a repository-level runner token at Settings → Actions → Runners → New self-hosted runner. Store it in \`secrets/runner_registration_token\` using a root-only file operation. Never paste it into chat or Git.
6. Start the service once. After the runner is online, delete the token file immediately.
7. Keep workflow triggers to \`workflow_dispatch\` and trusted schedules only. Use \`runs-on: [self-hosted, linux, x64, hoosh-ci]\`.
8. Test with the harmless smoke workflow before adding private-source checkout and test suites.

## Rollback

Stop and remove only this Compose service and its \`hoosh-ci-isolated\` network. Preserve state until the repository runner is removed from GitHub Settings → Actions → Runners. Never prune Docker system-wide or touch other containers/networks.
