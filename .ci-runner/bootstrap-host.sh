#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly SANDBOX_ROOT="/home/ubuntu/hoosh-v04-sandbox"
readonly DEST="$SANDBOX_ROOT/ci-runner"
readonly BACKUP_ROOT="$SANDBOX_ROOT/ci-runner-backups"
readonly GITHUB_REPO="hooshedigital/hoosh-mcp-source"
readonly REPOSITORY_URL="https://github.com/$GITHUB_REPO"
readonly RUNNER_NAME="hoosh-ci-mcp-01"
readonly RUNNER_LABELS="self-hosted,linux,x64,hoosh-ci"
readonly SOURCE_DIR="$(cd -- "$(dirname -- "$BASH_SOURCE")" && pwd)"
readonly SOURCE_REPO_URL="https://github.com/hooshedigital/hoosh-ci-orchestrator.git"
readonly TOKEN_FILE="$DEST/secrets/runner_registration_token"

TMP_DIR="$(mktemp -d /tmp/hoosh-ci-runner-bootstrap.XXXXXX)"
BACKUP_ARCHIVE=""
RUNNER_ID=""
COMPOSE_READY=0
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
    if [[ "$COMPOSE_READY" == 1 && -d "$DEST" ]]; then
      (cd "$DEST" && docker compose down --remove-orphans) >/dev/null 2>&1 || true
    fi
    if [[ -n "$RUNNER_ID" ]]; then
      runuser -u ubuntu -- env HOME=/home/ubuntu gh api --method DELETE \
        "repos/$GITHUB_REPO/actions/runners/$RUNNER_ID" >/dev/null 2>&1 || true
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

[[ "$(id -u)" == 0 ]] || fail "run only through the approved root task"
for cmd in git docker curl python3 runuser tar awk gh stat df du install; do
  command -v "$cmd" >/dev/null 2>&1 || fail "required host command missing: $cmd"
done
docker info >/dev/null 2>&1 || fail "Docker daemon is unavailable"
docker compose version >/dev/null 2>&1 || fail "Docker Compose plugin is unavailable"
[[ -f "$SOURCE_DIR/Dockerfile" && -f "$SOURCE_DIR/compose.yaml" && -f "$SOURCE_DIR/entrypoint.sh" ]] || fail "runner source files are incomplete"
SOURCE_SHA="$(printenv HOOSH_CI_SOURCE_SHA || true)"
[[ "$SOURCE_SHA" =~ ^[0-9a-f]{40}$ ]] || fail "HOOSH_CI_SOURCE_SHA must pin the reviewed source commit"
ACTUAL_SHA="$(git -C "$SOURCE_DIR/.." rev-parse HEAD)" || fail "cannot identify reviewed source commit"
SOURCE_REMOTE="$(git -C "$SOURCE_DIR/.." remote get-url origin)" || fail "cannot verify source repository"
[[ "$ACTUAL_SHA" == "$SOURCE_SHA" && "$SOURCE_REMOTE" == "$SOURCE_REPO_URL" ]] || fail "source repository or commit does not match the reviewed pin"

if docker container inspect hoosh-ci-runner >/dev/null 2>&1; then
  fail "container hoosh-ci-runner already exists; refusing to replace it"
fi
if docker network inspect hoosh-ci-isolated >/dev/null 2>&1; then
  fail "network hoosh-ci-isolated already exists; refusing to reuse it"
fi

# Confirm the exact owner identity and repository permissions before changing the host.
runuser -u ubuntu -- env HOME=/home/ubuntu gh auth status --hostname github.com >/dev/null 2>&1 || fail "ubuntu GitHub CLI session is not authenticated"
GH_ACCOUNT="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api user --jq '.login')" || fail "cannot verify GitHub CLI account"
[[ "$GH_ACCOUNT" == "hooshedigital" ]] || fail "GitHub CLI is not authenticated as hooshedigital"

REPO_FULL_NAME="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/$GITHUB_REPO" --jq '.full_name')" || fail "cannot inspect target repository"
REPO_OWNER="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/$GITHUB_REPO" --jq '.owner.login')" || fail "cannot inspect target repository owner"
REPO_PRIVATE="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/$GITHUB_REPO" --jq '.private')" || fail "cannot inspect target repository visibility"
[[ "$REPO_FULL_NAME" == "$GITHUB_REPO" && "$REPO_OWNER" == "hooshedigital" && "$REPO_PRIVATE" == "true" ]] || fail "target repository identity/visibility does not match the approved private source"

RUNNER_INVENTORY="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/$GITHUB_REPO/actions/runners" --jq '.runners[] | [.id,.name,.status] | @tsv')" || fail "GitHub CLI lacks permission to inspect repository runners"
if printf '%s\n' "$RUNNER_INVENTORY" | awk -F '\t' -v name="$RUNNER_NAME" '$2 == name { found=1 } END { exit !found }'; then
  fail "runner name already exists in GitHub; refusing duplicate registration"
fi

if [[ -d "$SANDBOX_ROOT" ]]; then
  [[ "$(stat -c '%U' "$SANDBOX_ROOT")" == "ubuntu" ]] || fail "sandbox root is not owned by ubuntu; refusing to change shared sandbox ownership"
else
  install -d -o ubuntu -g ubuntu -m 0750 "$SANDBOX_ROOT"
fi
install -d -o root -g root -m 0700 "$BACKUP_ROOT"
MEM_AVAILABLE_KB="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)"
[[ "$MEM_AVAILABLE_KB" =~ ^[0-9]+$ && "$MEM_AVAILABLE_KB" -ge 1843200 ]] || fail "at least 1.8 GiB RAM must be available before runner installation"
DISK_AVAILABLE_KB="$(df -Pk "$SANDBOX_ROOT" | awk 'NR==2 {print $4}')"
[[ "$DISK_AVAILABLE_KB" =~ ^[0-9]+$ && "$DISK_AVAILABLE_KB" -ge 5242880 ]] || fail "at least 5 GiB disk space must be available"

if [[ -e "$DEST" ]]; then
  existing_kb="$(du -sk "$DEST" | awk '{print $1}')"
  [[ "$existing_kb" =~ ^[0-9]+$ && "$existing_kb" -le 1048576 ]] || fail "existing runner directory exceeds the 1 GiB rollback-backup limit"
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  BACKUP_ARCHIVE="$BACKUP_ROOT/ci-runner-$stamp.tar.gz"
  tar --exclude='ci-runner/secrets/runner_registration_token' -czf "$BACKUP_ARCHIVE" -C "$SANDBOX_ROOT" ci-runner
  chown root:root "$BACKUP_ARCHIVE"
  chmod 0600 "$BACKUP_ARCHIVE"
  log "Existing runner directory backed up"
fi

install -d -o root -g root -m 0750 "$DEST"
cp -a "$SOURCE_DIR/." "$DEST/"
chmod 0755 "$DEST/entrypoint.sh" "$DEST/bootstrap-host.sh"
install -d -o 1001 -g 1001 -m 0700 "$DEST/state"
install -d -o root -g root -m 0700 "$DEST/secrets"
if find "$DEST/state" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
  fail "runner state is not empty; manual reconciliation is required before re-registration"
fi
rm -f -- "$TOKEN_FILE"

HOST_IP="$(curl --ipv4 --fail --silent --show-error --max-time 10 https://api.ipify.org | tr -d '\r\n')"
python3 - "$HOST_IP" <<'PY'
import ipaddress
import sys
address = ipaddress.ip_address(sys.argv[1])
if address.version != 4 or not address.is_global:
    raise SystemExit("public egress IP is not a globally routable IPv4 address")
PY

cat > "$DEST/.env" <<EOF
HOOSH_CI_REPOSITORY_URL=$REPOSITORY_URL
HOOSH_CI_RUNNER_NAME=$RUNNER_NAME
HOOSH_CI_RUNNER_LABELS=$RUNNER_LABELS
HOOSH_CI_HOST_PUBLIC_IP=$HOST_IP
EOF
chown root:root "$DEST/.env"
chmod 0600 "$DEST/.env"
printf 'acl host_block dst %s/32\n' "$HOST_IP" > "$DEST/host-blocks.conf"
chown root:root "$DEST/host-blocks.conf"
chmod 0644 "$DEST/host-blocks.conf"

cd "$DEST"
docker compose config --quiet
COMPOSE_READY=1
docker compose build --pull
docker compose run --rm --no-deps -e CI_RUNNER_SMOKE=1 hoosh-ci-runner
log "Host-specific image and network smoke passed"

# Generate the short-lived token directly into a root-only file; never print or commit it.
runuser -u ubuntu -- env HOME=/home/ubuntu gh api --method POST \
  "repos/$GITHUB_REPO/actions/runners/registration-token" --jq '.token' > "$TOKEN_FILE"
chown root:root "$TOKEN_FILE"
chmod 0600 "$TOKEN_FILE"
[[ -s "$TOKEN_FILE" ]] || fail "GitHub did not issue a runner registration token"

docker compose up -d

RUNNER_STATUS=""
for attempt in $(seq 1 60); do
  RUNNER_INFO="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api \
    "repos/$GITHUB_REPO/actions/runners" \
    --jq ".runners[] | select(.name == \"$RUNNER_NAME\") | [.id,.status] | @tsv" 2>/dev/null || true)"
  if [[ -n "$RUNNER_INFO" ]]; then
    IFS=$'\t' read -r candidate_id candidate_status <<< "$RUNNER_INFO"
    RUNNER_ID="$candidate_id"
    RUNNER_STATUS="$candidate_status"
    if [[ "$RUNNER_STATUS" == "online" ]]; then
      break
    fi
  fi
  sleep 2
done

[[ -n "$RUNNER_ID" && "$RUNNER_STATUS" == "online" ]] || fail "repository runner did not become online within 120 seconds"
[[ ! -e "$TOKEN_FILE" ]] || fail "one-time registration token was not deleted after registration"

HEALTH=""
for attempt in $(seq 1 20); do
  HEALTH="$(docker inspect --format '{{.State.Health.Status}}' hoosh-ci-runner)"
  [[ "$HEALTH" == "healthy" ]] && break
  sleep 2
done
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
log "runner_target=$GITHUB_REPO"
log "runner_bootstrap=PASS"
if [[ -n "$BACKUP_ARCHIVE" ]]; then
  log "backup=$BACKUP_ARCHIVE"
else
  log "backup=none"
fi
