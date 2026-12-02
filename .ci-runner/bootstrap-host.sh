#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly SANDBOX_ROOT="/home/ubuntu/hoosh-v04-sandbox"
readonly DEST="${SANDBOX_ROOT}/ci-runner"
readonly BACKUP_ROOT="${DEST}/.bootstrap-backups"
readonly GITHUB_REPO="hooshedigital/hoosh-mcp-source"
readonly REPOSITORY_URL="https://github.com/${GITHUB_REPO}"
readonly RUNNER_NAME="hoosh-ci-mcp-01"
readonly RUNNER_LABELS="self-hosted,linux,x64,hoosh-ci"
readonly SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly TOKEN_FILE="${DEST}/secrets/runner_registration_token"

BACKUP_ARCHIVE=""
RUNNER_ID=""
RUNNER_STATUS=""
RUNNER_LABEL_SET=""
COMPOSE_READY=0
DEST_EXISTED=0
DEST_MUTATED=0
TOKEN_CREATED=0
BACKUP_CANDIDATE=""
SUCCESS=0

log() { printf '[hoosh-ci-bootstrap] %s\n' "$*"; }
fail() { log "ERROR: $*"; exit 1; }

rollback_on_exit() {
  local rc=$?
  trap - EXIT
  if [[ "$SUCCESS" != 1 && "$rc" -ne 0 ]]; then
    log "Rollback started"
    set +e
    if [[ "$COMPOSE_READY" == 1 && -d "$DEST" ]]; then
      (cd "$DEST" && docker compose down --remove-orphans) >/dev/null 2>&1
    fi
    if [[ -n "$RUNNER_ID" ]]; then
      runuser -u ubuntu -- env HOME=/home/ubuntu gh api --method DELETE \
        "repos/${GITHUB_REPO}/actions/runners/${RUNNER_ID}" >/dev/null 2>&1
    fi
    if [[ "$TOKEN_CREATED" == 1 ]]; then
      rm -f -- "$TOKEN_FILE" 2>/dev/null
    fi
    if [[ -n "$BACKUP_CANDIDATE" && -f "$BACKUP_CANDIDATE" ]]; then
      rm -f -- "$BACKUP_CANDIDATE"
    fi
    if [[ -n "$BACKUP_ARCHIVE" && -f "$BACKUP_ARCHIVE" ]]; then
      find "$DEST" -mindepth 1 -maxdepth 1 ! -name '.bootstrap-backups' -exec rm -rf -- {} +
      tar -xzf "$BACKUP_ARCHIVE" -C "$SANDBOX_ROOT"
      rm -rf -- "$BACKUP_ROOT"
      log "Previous runner directory restored from protected in-sandbox backup"
    elif [[ "$DEST_EXISTED" != 1 && "$DEST_MUTATED" == 1 ]]; then
      rm -rf -- "$DEST"
      log "New runner directory removed"
    elif [[ -d "$BACKUP_ROOT" && -z "$BACKUP_ARCHIVE" ]]; then
      rm -rf -- "$BACKUP_ROOT"
    fi
    set -e
  fi
  exit "$rc"
}
trap rollback_on_exit EXIT

[[ "$(id -u)" == 0 ]] || fail "run this bootstrap only through the approved root task"
for cmd in git docker curl python3 runuser tar gh printenv stat df du install awk find grep; do
  command -v "$cmd" >/dev/null 2>&1 || fail "required host command missing: $cmd"
done
docker info >/dev/null 2>&1 || fail "Docker daemon is unavailable"
docker compose version >/dev/null 2>&1 || fail "Docker Compose plugin is unavailable"
[[ -f "${SOURCE_DIR}/Dockerfile" && -f "${SOURCE_DIR}/compose.yaml" && -f "${SOURCE_DIR}/entrypoint.sh" && -f "${SOURCE_DIR}/squid.conf" && -f "${SOURCE_DIR}/resolv.conf" && -f "${SOURCE_DIR}/dns-smoke.py" && -f "${SOURCE_DIR}/.dockerignore" ]] || fail "runner source files are incomplete"
SOURCE_SHA="$(printenv HOOSH_CI_SOURCE_SHA || true)"
[[ "$SOURCE_SHA" =~ ^[0-9a-f]{40}$ ]] || fail "HOOSH_CI_SOURCE_SHA must pin the reviewed source commit"
ACTUAL_SHA="$(git -C "$SOURCE_DIR/.." rev-parse HEAD)" || fail "cannot identify reviewed source commit"
SOURCE_REMOTE="$(git -C "$SOURCE_DIR/.." remote get-url origin)" || fail "cannot verify source repository"
[[ "$ACTUAL_SHA" == "$SOURCE_SHA" && "$SOURCE_REMOTE" == "https://github.com/hooshedigital/hoosh-ci-orchestrator.git" ]] || fail "source repository or commit does not match the reviewed pin"

if docker container inspect hoosh-ci-runner >/dev/null 2>&1; then
  fail "container hoosh-ci-runner already exists; refusing to replace it"
fi
# Confirm the existing ubuntu GitHub CLI identity can inspect the exact private repository.
runuser -u ubuntu -- env HOME=/home/ubuntu gh auth status --hostname github.com >/dev/null 2>&1 || fail "ubuntu GitHub CLI session is not authenticated"
GH_ACCOUNT="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api user --jq '.login')" || fail "cannot verify GitHub CLI account"
[[ "$GH_ACCOUNT" == "hooshedigital" ]] || fail "GitHub CLI is not authenticated as hooshedigital"
REPO_FULL_NAME="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/${GITHUB_REPO}" --jq '.full_name')" || fail "cannot inspect target repository"
REPO_OWNER="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/${GITHUB_REPO}" --jq '.owner.login')" || fail "cannot inspect target repository owner"
REPO_PRIVATE="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/${GITHUB_REPO}" --jq '.private')" || fail "cannot inspect target repository visibility"
[[ "$REPO_FULL_NAME" == "$GITHUB_REPO" && "$REPO_OWNER" == "hooshedigital" && "$REPO_PRIVATE" == "true" ]] || fail "target repository identity/visibility does not match the approved private source"
RUNNER_INVENTORY="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api "repos/$GITHUB_REPO/actions/runners" --jq '.runners[] | [.id,.name,.status,([.labels[].name] | join(","))] | @tsv')" || fail "GitHub CLI lacks permission to inspect repository runners"
if printf '%s\n' "$RUNNER_INVENTORY" | awk -F '\t' -v name="$RUNNER_NAME" '$2 == name || $4 ~ /(^|,)hoosh-ci(,|$)/ { found=1 } END { exit !found }'; then
  fail "runner name or hoosh-ci label already exists in GitHub; refusing duplicate registration"
fi

# Never follow a pre-existing symlink at the privileged installation target.
[[ ! -L "$SANDBOX_ROOT" && ! -L "$DEST" ]] || fail "sandbox or runner path is a symlink"
if [[ -e "$DEST" ]]; then
  [[ -d "$DEST" && "$(stat -c '%u' "$DEST")" == 0 ]] || fail "existing runner path is not a root-owned directory"
  [[ -z "$(find "$DEST" -type l -print -quit)" ]] || fail "existing runner directory contains symlinks; manual reconciliation required"
fi
if [[ -d "$SANDBOX_ROOT" ]]; then
  [[ "$(stat -c '%U' "$SANDBOX_ROOT")" == "ubuntu" ]] || fail "sandbox root is not owned by ubuntu; refusing to change shared sandbox ownership"
else
  install -d -o ubuntu -g ubuntu -m 0700 "$SANDBOX_ROOT"
fi
MEM_AVAILABLE_KB="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)"
[[ "$MEM_AVAILABLE_KB" =~ ^[0-9]+$ && "$MEM_AVAILABLE_KB" -ge 1843200 ]] || fail "at least 1.8 GiB RAM must be available before runner installation"
DISK_AVAILABLE_KB="$(df -Pk "$SANDBOX_ROOT" | awk 'NR==2 {print $4}')"
[[ "$DISK_AVAILABLE_KB" =~ ^[0-9]+$ && "$DISK_AVAILABLE_KB" -ge 5242880 ]] || fail "at least 5 GiB disk space must be available"

if [[ -e "$DEST" ]]; then
  DEST_EXISTED=1
  existing_kb="$(du -sk "$DEST" | awk '{print $1}')"
  [[ "$existing_kb" =~ ^[0-9]+$ && "$existing_kb" -le 1048576 ]] || fail "existing runner directory exceeds the 1 GiB rollback-backup limit"
  install -d -o root -g root -m 0700 "$BACKUP_ROOT"
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  BACKUP_CANDIDATE="${BACKUP_ROOT}/.ci-runner-${stamp}.tar.gz.tmp"
  BACKUP_ARCHIVE="${BACKUP_ROOT}/ci-runner-${stamp}.tar.gz"
  tar --exclude='ci-runner/.bootstrap-backups' -czf "$BACKUP_CANDIDATE" -C "$SANDBOX_ROOT" ci-runner
  tar -tzf "$BACKUP_CANDIDATE" >/dev/null
  chown root:root "$BACKUP_CANDIDATE"
  chmod 0600 "$BACKUP_CANDIDATE"
  mv -- "$BACKUP_CANDIDATE" "$BACKUP_ARCHIVE"
  log "Existing runner directory backed up inside the approved sandbox"
else
  install -d -o root -g root -m 0750 "$DEST"
  DEST_MUTATED=1
  install -d -o root -g root -m 0700 "$BACKUP_ROOT"
fi

# From this point, any failure restores the backup or removes only the new sandbox directory.
DEST_MUTATED=1
# Copy only tracked files from the exact reviewed commit, never untracked,
# ignored or locally modified files from the source checkout.
git -C "$SOURCE_DIR/.." archive "$SOURCE_SHA" .ci-runner | tar -xf - --strip-components=1 -C "$DEST"
chmod 0755 "$DEST/entrypoint.sh" "$DEST/bootstrap-host.sh" "$DEST/dns-smoke.py"
chown root:root "$DEST/resolv.conf"
chmod 0444 "$DEST/resolv.conf"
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
HOOSH_CI_REPOSITORY_URL=${REPOSITORY_URL}
HOOSH_CI_RUNNER_NAME=${RUNNER_NAME}
HOOSH_CI_RUNNER_LABELS=${RUNNER_LABELS}
HOOSH_CI_HOST_PUBLIC_IP=${HOST_IP}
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

# The short-lived token is written straight to a root-only file, never to stdout or Git.
TOKEN_CREATED=1
runuser -u ubuntu -- env HOME=/home/ubuntu gh api --method POST \
  "repos/${GITHUB_REPO}/actions/runners/registration-token" --jq '.token' > "$TOKEN_FILE"
chown root:root "$TOKEN_FILE"
chmod 0600 "$TOKEN_FILE"
[[ -s "$TOKEN_FILE" ]] || fail "GitHub did not issue a runner registration token"

docker compose up -d

for attempt in $(seq 1 45); do
  RUNNER_INFO="$(runuser -u ubuntu -- env HOME=/home/ubuntu gh api \
    "repos/${GITHUB_REPO}/actions/runners" \
    --jq ".runners[] | select(.name == \"${RUNNER_NAME}\") | [.id,.status,([.labels[].name] | join(\",\"))] | @tsv" 2>/dev/null || true)"
  if [[ -n "$RUNNER_INFO" ]]; then
    IFS=$'\t' read -r candidate_id candidate_status candidate_labels <<< "$RUNNER_INFO"
    RUNNER_ID="$candidate_id"
    RUNNER_STATUS="$candidate_status"
    RUNNER_LABEL_SET="$candidate_labels"
    if [[ "$RUNNER_STATUS" == "online" ]]; then
      break
    fi
  fi
  sleep 2
done

[[ -n "$RUNNER_ID" && "$RUNNER_STATUS" == "online" ]] || fail "repository runner did not become online within 90 seconds"
[[ ",${RUNNER_LABEL_SET}," == *",hoosh-ci,"* ]] || fail "registered runner is missing the hoosh-ci label"
[[ ! -e "$TOKEN_FILE" ]] || fail "one-time registration token was not deleted after registration"

HEALTH=""
for attempt in $(seq 1 20); do
  HEALTH="$(docker inspect --format '{{.State.Health.Status}}' hoosh-ci-runner 2>/dev/null || true)"
  [[ "$HEALTH" == "healthy" ]] && break
  sleep 2
done
[[ "$HEALTH" == "healthy" ]] || fail "container healthcheck is not healthy"

NETWORK_MODE="$(docker inspect --format '{{.HostConfig.NetworkMode}}' hoosh-ci-runner)"
[[ "$NETWORK_MODE" != "host" ]] || fail "runner unexpectedly uses host networking"
READONLY_ROOT="$(docker inspect --format '{{.HostConfig.ReadonlyRootfs}}' hoosh-ci-runner)"
[[ "$READONLY_ROOT" == "true" ]] || fail "runner root filesystem is not read-only"
MEMORY_LIMIT="$(docker inspect --format '{{.HostConfig.Memory}}' hoosh-ci-runner)"
[[ "$MEMORY_LIMIT" == "1342177280" ]] || fail "runner memory limit differs from 1280 MiB"
PIDS_LIMIT="$(docker inspect --format '{{.HostConfig.PidsLimit}}' hoosh-ci-runner)"
[[ "$PIDS_LIMIT" == "256" ]] || fail "runner PID limit differs from 256"
if docker inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' hoosh-ci-runner | grep -Fq '/var/run/docker.sock'; then
  fail "Docker socket is mounted into the runner"
fi

SUCCESS=1
log "runner_status=online"
log "runner_labels=${RUNNER_LABEL_SET}"
log "container_health=healthy"
log "registration_token=deleted"
log "runner_target=${GITHUB_REPO}"
log "runner_bootstrap=PASS"
log "rollback_backup=${BACKUP_ARCHIVE:-none}"
