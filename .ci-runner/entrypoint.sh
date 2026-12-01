#!/usr/bin/env bash
set -Eeuo pipefail

RUNNER_HOME=/home/runner
RUNNER_DIR=/home/runner
WORK_DIR=/home/runner/_work
TOKEN_FILE=/run/secrets/runner_registration_token
RUNNER_UID=1001
RUNNER_GID=1001
CI_RUNNER_SMOKE="${CI_RUNNER_SMOKE:-0}"

fail() {
  printf 'runner-preflight=FAIL reason=%s\n' "$*" >&2
  exit 70
}

as_runner() {
  setpriv --reuid="$RUNNER_UID" --regid="$RUNNER_GID" --clear-groups \
    --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs "$@"
}

[[ "$(id -u)" == 0 ]] || fail "entrypoint must start as container root"
[[ "$(id -u runner)" == "$RUNNER_UID" ]] || fail "unexpected runner UID"
[[ "$(id -g runner)" == "$RUNNER_GID" ]] || fail "unexpected runner GID"
if id -nG runner | tr ' ' '\n' | grep -Eq '^(sudo|docker)$'; then
  fail "runner user belongs to a privileged group"
fi
[[ -d "$RUNNER_HOME" ]] || fail "state volume is missing"
[[ "$(stat -c '%u' "$RUNNER_HOME")" == "$RUNNER_UID" ]] || fail "state volume must be owned by UID 1001"
[[ -d /run/secrets ]] || fail "root-only secrets directory is missing"
[[ "$(stat -c '%u' /run/secrets)" == 0 ]] || fail "secrets directory must be root-owned"
[[ "$(stat -c '%a' /run/secrets)" == 700 ]] || fail "secrets directory must have mode 0700"
[[ -r /etc/squid/host-blocks.conf ]] || fail "host block ACL is missing"
[[ "${HOOSH_CI_REPOSITORY_URL:-}" =~ ^https://github\.com/hooshedigital/(hoosh-mcp-source|CyberPanel-Master|hoosh-cyberagent)$ ]] || fail "HOOSH_CI_REPOSITORY_URL is outside the approved repository allowlist"
[[ "${HOOSH_CI_RUNNER_NAME:-}" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || fail "invalid runner name"
[[ "${HOOSH_CI_HOST_PUBLIC_IP:-}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail "HOOSH_CI_HOST_PUBLIC_IP must be a public IPv4 address"
python3 - "${HOOSH_CI_HOST_PUBLIC_IP}" <<'PY'
import ipaddress
import sys
address = ipaddress.ip_address(sys.argv[1])
if address.version != 4 or not address.is_global:
    raise SystemExit("HOOSH_CI_HOST_PUBLIC_IP must be a globally routable IPv4 address")
PY
if [[ "$CI_RUNNER_SMOKE" != 1 && "$HOOSH_CI_HOST_PUBLIC_IP" == "203.0.113.10" ]]; then
  fail "replace the documentation-only host IP before activation"
fi
grep -Fqx "acl host_block dst ${HOOSH_CI_HOST_PUBLIC_IP}/32" /etc/squid/host-blocks.conf || fail "host public IP is not blocked by Squid"

# The firewall exists only inside this container's network namespace.
iptables -F OUTPUT
iptables -P OUTPUT DROP
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner proxy -p udp -d 127.0.0.11 --dport 53 -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner proxy -p tcp -d 127.0.0.11 --dport 53 -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner proxy -p tcp -m multiport --dports 80,443 -j ACCEPT

if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -F OUTPUT
  ip6tables -P OUTPUT DROP
  ip6tables -A OUTPUT -o lo -j ACCEPT
fi

# Squid runs as the unprivileged proxy account; it is the only egress identity.
runuser -u proxy -- /usr/sbin/squid -N -f /etc/squid/squid.conf &
SQUID_PID=$!
RUNNER_PID=""

cleanup() {
  if [[ -n "$RUNNER_PID" ]]; then
    kill "$RUNNER_PID" 2>/dev/null || true
    wait "$RUNNER_PID" 2>/dev/null || true
  fi
  kill "$SQUID_PID" 2>/dev/null || true
  wait "$SQUID_PID" 2>/dev/null || true
}
trap cleanup EXIT TERM INT

for attempt in $(seq 1 30); do
  if curl --silent --fail --proxy "$HTTPS_PROXY" --connect-timeout 2 --max-time 5 https://api.github.com/zen >/dev/null; then
    break
  fi
  sleep 1
done
curl --silent --fail --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 8 https://api.github.com/zen >/dev/null || fail "GitHub proxy egress is unavailable"

if [[ "$CI_RUNNER_SMOKE" == 1 ]]; then
  as_runner /bin/bash -c '
    set -Eeuo pipefail
    id
    grep -E "^(CapEff|CapBnd|NoNewPrivs):" /proc/self/status
    test "$(id -u)" = "1001"
    test "$(grep "^CapEff:" /proc/self/status | awk "{print \$2}")" = "0000000000000000"
    test "$(grep "^CapBnd:" /proc/self/status | awk "{print \$2}")" = "0000000000000000"
    grep -q "^NoNewPrivs:[[:space:]]*1$" /proc/self/status
    test ! -S /var/run/docker.sock
    ! command -v sudo >/dev/null 2>&1
    test ! -r /run/secrets/runner_registration_token
    curl --silent --fail --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 8 https://api.github.com/zen >/dev/null
    if env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl --noproxy "*" --connect-timeout 3 --max-time 5 https://api.github.com/zen >/dev/null 2>&1; then
      echo "ERROR: direct egress succeeded"; exit 21
    fi
    metadata_status="$(curl --silent --output /dev/null --write-out "%{http_code}" --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 5 http://169.254.169.254/latest/meta-data/ || true)"
    test "$metadata_status" = "403" || { echo "ERROR: metadata endpoint was not denied (HTTP $metadata_status)"; exit 22; }
    host_status="$(curl --silent --output /dev/null --write-out "%{http_code}" --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 5 "http://${HOOSH_CI_HOST_PUBLIC_IP}/" || true)"
    test "$host_status" = "403" || { echo "ERROR: host public IP was not denied (HTTP $host_status)"; exit 23; }
    echo "proxy_allowlist=PASS"
    echo "direct_egress_block=PASS"
    echo "metadata_block=PASS"
    echo "host_public_ip_block=PASS"
    echo "runner_capabilities=ZERO"
  '
  exit 0
fi

as_runner mkdir -p "$WORK_DIR"
if ! as_runner test -x "$RUNNER_DIR/run.sh"; then
  as_runner cp -a /opt/runner-dist/. "$RUNNER_DIR/"
fi

if ! as_runner test -f "$RUNNER_DIR/.runner"; then
  [[ -f "$TOKEN_FILE" && -r "$TOKEN_FILE" ]] || fail "missing repository-scoped runner registration token"
  TOKEN="$(tr -d '\r\n' < "$TOKEN_FILE")"
  [[ -n "$TOKEN" ]] || fail "runner registration token is empty"
  as_runner "$RUNNER_DIR/config.sh" --unattended --url "$HOOSH_CI_REPOSITORY_URL" --token "$TOKEN" \
    --name "$HOOSH_CI_RUNNER_NAME" --labels "${HOOSH_CI_RUNNER_LABELS:-self-hosted,linux,x64,hoosh-ci}" \
    --work "$WORK_DIR"
  unset TOKEN
  rm -f "$TOKEN_FILE"
fi

as_runner "$RUNNER_DIR/run.sh" &
RUNNER_PID=$!
set +e
wait "$RUNNER_PID"
RUNNER_STATUS=$?
set -e
exit "$RUNNER_STATUS"
