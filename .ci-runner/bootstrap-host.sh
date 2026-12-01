#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly SANDBOX_ROOT="/home/ubuntu/hoosh-v04-sandbox"
readonly DEST="${SANDBOX_ROOT}/ci-runner"
readonly BACKUP_ROOT="${SANDBOX_ROOT}/ci-runner-backups"
readonly GITHUB_REPO="hooshedigital/hoosh-mcp-source"
readonly REPOSITORY_URL="https://github.com/${GITHUB_REPO}"
readonly RUNNER_NAME="hoosh-ci-mcp-01"
readonly RUNNER_LABELS="self-hosted,linux,x64,hoosh-ci"
readonly SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly TOKEN_FILE="${DEST}/secrets/runner_registration_token"

TMP_DIR="$(mktemp -d /tmp/hoosh-ci-runner-bootstrap.XXXXXX)"
BACKUP_ARCHIVE=""
RUNNER_ID=""
SERVICE_STARTED=0
SUCCESS=0

log() { printf '[hoosh-ci-bootstrap] %s\n' "$*"; }
fail() { log "ERROR: $*"; return 1; }

cleanup() {
  rm -rf -- "$TMP_DIR"
}
rollback_on_error() {
  local rc=$?
  trap - ERR
  if [[ "$SUCCESS" != 1 ]]; then
    log "Rollback started"
    if [[ "$SERVICE_STARTED" == 1 && -d "$DEST" ]]; then
      (cd "$DEST" && docker compose down --remove-orphans) >/dev/null 2>&1 || true
    fi
    if [[ -n "$RUNNER_ID" ]]; then
      runuser -u ubuntu -- env HOME=/home/ubuntu gh api --method DELETE \
        "repos/${GITHUB_REPO}/actions/runners/${RUNNER_ID}" >/dev/null 2>&1 || true
    fi
    rm -f -- "$TOKEN_FILE" 2>/dev/null || true
    if [[ -n "$BACKUP_ARCHIVE" && -f "$BACKUP_ARCHIVE" ]]; then
      rm -rf -- "$DEST"
      tar -xzf "$BACKUP_ARCHIVE" -C "$SANDBOX_ROOT"
      log "Previous runner directory restored from protected backup"
    else
      rm -rf -- "$DEST"
      log "New runner directory removed"
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT
trap rollback_on_error ERR

[[ "$(id -u)" == 0 ]] || fail "run this bootstrap only through the approved root task"
for cmd in git docker curl python3 runuser tar; do
  command -v "$cmd" >/dev/null 2>&1 || fail "required host command missing: $cmd"
done
docker info >/dev/null 2>&1 || fail "Docker daemon is unavailable"
docker compose version >/dev/null 2>&1 || fail "Docker Compose plugin is unavailable"
[[ -f "${SOURCE_DIR}/Dockerfile" && -f "${SOURCE_DIR}/compose.yaml" && -f "${SOURCE_DIR}/entrypoint.sh" ]] || fail "runner source files are incomplete"

if docker container inspect hoosh-ci-runner >/dev/null 2>&1; then
  fail "container hoosh-ci-runner already exists; refusing to replace it"
fi
if docker network inspect hoosh-ci-isolated >/dev/null 2>&1; then
  fail "network hoosh-ci-isolated already exists; refusing to reuse it"
fi

# Confirm the existing ubuntu GitHub CLI identity can read runner inventory before any host mutation.
runuser -u ubuntu -- env HOME=/home/ubuntu gh auth status --hostname github.com >/dev/null 2>&1 || fail "ubuntu GitHub CLI session is not authenticated"
RUNNER_INVENTORY="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/${GITHUB_REPO}/actions/runners" --jq '.runners[] | [.id,.name,.status] | @tsv')" || fail "GitHub CLI lacks permission to inspect repository runners"
if printf '%s\n' "$RUNNER_INVENTORY" | awk -F '\t' -v name="$RUNNER_NAME" '$2 == name { found=1 } END { exit !found }'; then
  fail "runner name already exists in GitHub; refusing duplicate registration"
fi

install -d -o root -g root -m 0750 "$SANDBOX_ROOT" "$BACKUP_ROOT"
if [[ -e "$DEST" ]]; then
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  BACKUP_ARCHIVE="${BACKUP_ROOT}/ci-runner-${stamp}.tar.gz"
  tar --exclude='ci-runner/secrets/runner_registration_token' -czf "$BACKUP_ARCHIVE" -C "$SANDBOX_ROOT" ci-runner
  chown root:root "$BACKUP_ARCHIVE"
  chmod 0600 "$BACKUP_ARCHIVE"
  log "Existing runner directory backed up"
fi

install -d -o root -g root -m 0750 "$DEST"
cp -a "${SOURCE_DIR}/." "$DEST/"
chmod 0755 "$DEST/entrypoint.sh" "$DEST/bootstrap-host.sh"
install -d -o 1001 -g 1001 -m 0700 "$DEST/state"
install -d -o root -g root -m 0700 "$DEST/secrets"

HOST_IP="$(curl --ipv4 --fail --silent --show-error --max-time 10 https://api.ipify.org | tr -d '\r\n')"
python3 - "$HOST_IP" <<'PY'
import ipaddress
import sys
address = ipaddress.ip_address(sys.argv[1])
if address.version != 4 or not address.is_global:
    raise SystemExit("public egress IP is not a globally routable IPv4 address")
PY

cat > "${DEST}/.env" <<EOF
HOOSH_CI_REPOSITORY_URL=${REPOSITORY_URL}
HOOSH_CI_RUNNER_NAME=${RUNNER_NAME}
HOOSH_CI_RUNNER_LABELS=${RUNNER_LABELS}
HOOSH_CI_HOST_PUBLIC_IP=${HOST_IP}
EOF
chown root:root "${DEST}/.env"
chmod 0600 "${DEST}/.env"
printf 'acl host_block dst %s/32\n' "$HOST_IP" > "${DEST}/host-blocks.conf"
chown root:root "${DEST}/host-blocks.conf"
chmod 0644 "${DEST}/host-blocks.conf"

cd "$DEST"
docker compose config --quiet
docker compose build --pull
docker compose run --rm --no-deps -e CI_RUNNER_SMOKE=1 hoosh-ci-runner
log "Host-specific image and network smoke passed"

# Registration token is generated directly into a root-only file; it never enters chat, Git or process arguments.
runuser -u ubuntu -- env HOME=/home/ubuntu gh api --method POST \
  "repos/${GITHUB_REPO}/actions/runners/registration-token" --jq '.token' > "$TOKEN_FILE"
chown root:root "$TOKEN_FILE"
chmod 0600 "$TOKEN_FILE"
[[ -s "$TOKEN_FILE" ]] || fail "GitHub did not issue a runner registration token"

docker compose up -d
SERVICE_STARTED=1

RUNNER_STATUS=""
for attempt in $(seq 1 45); do
  RUNNER_INFO="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api \
    "repos/${GITHUB_REPO}/actions/runners" \
    --jq ".runners[] | select(.name == \"${RUNNER_NAME}\") | [.id,.status] | @tsv" 2>/dev/null || true)"
  if [[ -n "$RUNNER_INFO" ]]; then
    IFS=$'\t' read -r RUNNER_ID RUNNER_STATUS <<< "$RUNNER_INFO"
    if [[ "$RUNNER_STATUS" == "online" ]]; then
      break
    fi
  fi
  sleep 2
done

[[ -n "$RUNNER_ID" && "$RUNNER_STATUS" == "online" ]] || fail "repository runner did not become online within 90 seconds"
[[ ! -e "$TOKEN_FILE" ]] || fail "one-time registration token was not deleted after registration"
HEALTH="$(docker inspect --format '{{.State.Health.Status}}' hoosh-ci-runner)"
[[ "$HEALTH" == "healthy" ]] || fail "container healthcheck is not healthy"
NETWORK_MODE="$(docker inspect --format '{{.HostConfig.NetworkMode}}' hoosh-ci-runner)"
[[ "$NETWORK_MODE" != "host" ]] || fail "runner unexpectedly uses host networking"
if docker inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' hoosh-ci-runner | grep -Fq '/var/run/docker.sock'; then
  fail "Docker socket is mounted into the runner"
fi

SUCCESS=1
log "runner_status=online"
log "container_health=healthy"
log "registration_token=deleted"
log "runner_target=${GITHUB_REPO}"
log "runner_bootstrap=PASS"
log "backup=${BACKUP_ARCHIVE:-none}"
