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
  if [[ -f /var/log/squid/cache.log ]]; then
    echo "--- squid cache log (last 60 lines) ---" >&2
    tail -n 60 /var/log/squid/cache.log >&2 || true
  fi
  if [[ -f /var/log/squid/access.log ]]; then
    echo "--- squid access log (last 60 lines) ---" >&2
    tail -n 60 /var/log/squid/access.log >&2 || true
  fi
  if command -v iptables >/dev/null 2>&1; then
    echo "--- container OUTPUT firewall ---" >&2
    iptables -S OUTPUT >&2 || true
  fi
  echo "--- container resolver ---" >&2
  cat /etc/resolv.conf >&2 || true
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
# Missing firewall tooling is a hard failure, never a reason to run unfiltered.
for firewall in iptables ip6tables; do
  command -v "$firewall" >/dev/null 2>&1 || fail "required firewall tool is missing: $firewall"
done

iptables -w -F INPUT
iptables -w -P INPUT DROP
iptables -w -A INPUT -i lo -j ACCEPT
iptables -w -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -w -F FORWARD
iptables -w -P FORWARD DROP
iptables -w -F OUTPUT
iptables -w -P OUTPUT DROP
# Permit DNS only from Squid. Reject other UIDs before allowing loopback,
# otherwise a job could bypass the proxy with DNS queries to 127.0.0.11.
# Squid may resolve only through the two explicit Cloudflare DNS servers.
# Job UID 1001 is denied DNS to these same resolvers by the owner match.
for dns_ip in 1.1.1.1 1.0.0.1; do
  iptables -w -A OUTPUT -d "$dns_ip/32" -p udp --dport 53 -m owner --uid-owner proxy -j ACCEPT
  iptables -w -A OUTPUT -d "$dns_ip/32" -p tcp --dport 53 -m owner --uid-owner proxy -j ACCEPT
done
iptables -w -A OUTPUT -p udp --dport 53 -j REJECT
iptables -w -A OUTPUT -p tcp --dport 53 -j REJECT
iptables -w -A OUTPUT -o lo -j ACCEPT
# No generic ESTABLISHED rule: only Squid's UID may open external TCP sessions.
iptables -w -A OUTPUT -m owner --uid-owner proxy -p tcp -m multiport --dports 80,443 -j ACCEPT

ip6tables -w -F INPUT
ip6tables -w -P INPUT DROP
ip6tables -w -A INPUT -i lo -j ACCEPT
ip6tables -w -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ip6tables -w -F FORWARD
ip6tables -w -P FORWARD DROP
ip6tables -w -F OUTPUT
ip6tables -w -P OUTPUT DROP
ip6tables -w -A OUTPUT -p udp --dport 53 -j REJECT
ip6tables -w -A OUTPUT -p tcp --dport 53 -j REJECT
ip6tables -w -A OUTPUT -o lo -j ACCEPT

# Validate ACL/config syntax before starting the proxy.
# Squid validates its configuration during startup; any startup error is captured in cache.log.

# Squid runs as the unprivileged proxy account; it is the only egress identity.
setsid setpriv --reuid=13 --regid=13 --clear-groups --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs /usr/sbin/squid -N -f /etc/squid/squid.conf &
SQUID_PID=$!
RUNNER_PID=""

stop_process_group() {
  local pid="${1:-}"
  [[ -n "$pid" ]] || return 0
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  for attempt in $(seq 1 30); do
    kill -0 -- "-$pid" 2>/dev/null || break
    sleep 0.1
  done
  kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

cleanup() {
  stop_process_group "$RUNNER_PID"
  pkill -TERM -u 13 2>/dev/null || true
  stop_process_group "$SQUID_PID"
  pkill -KILL -u 13 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 143' TERM INT

for attempt in $(seq 1 8); do
  if curl --silent --fail --proxy "$HTTPS_PROXY" --connect-timeout 2 --max-time 3 https://api.github.com/zen >/dev/null; then
    break
  fi
  sleep 1
done
curl --silent --fail --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 8 https://api.github.com/zen >/dev/null || fail "GitHub proxy egress is unavailable"

if [[ "$CI_RUNNER_SMOKE" == 1 ]]; then
  set +e
  timeout --signal=TERM --kill-after=5s 90s setpriv --reuid="$RUNNER_UID" --regid="$RUNNER_GID" --clear-groups --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs /bin/bash -c '
    set -Eeuo pipefail
    id
    grep -E "^(CapEff|CapBnd|NoNewPrivs):" /proc/self/status
    test "$(id -u)" = "1001"
    test "$(grep "^CapEff:" /proc/self/status | awk "{print \$2}")" = "0000000000000000"
    test "$(grep "^CapBnd:" /proc/self/status | awk "{print \$2}")" = "0000000000000000"
    grep -q "^NoNewPrivs:[[:space:]]*1$" /proc/self/status
    test ! -S /var/run/docker.sock || { echo "ERROR: Docker socket is mounted"; exit 10; }
    echo "docker_socket_absent=PASS"
    ! command -v sudo >/dev/null 2>&1 || { echo "ERROR: sudo is available"; exit 11; }
    echo "sudo_absent=PASS"
    python3 --version
    echo "python_runtime=PASS"
    test ! -r /run/secrets/runner_registration_token || { echo "ERROR: registration token is readable by runner"; exit 12; }
    echo "registration_token_unreadable=PASS"
    github_status="$(curl --silent --output /dev/null --write-out "%{http_code}" --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 8 https://api.github.com/zen || true)"
    echo "runner_github_http=$github_status"
    test "$github_status" = "200" || {
      echo "ERROR: runner user cannot reach GitHub through Squid" >&2
      tail -n 60 /var/log/squid/access.log >&2 || true
      tail -n 60 /var/log/squid/cache.log >&2 || true
      exit 20
    }
    if env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl --noproxy "*" --connect-timeout 3 --max-time 5 https://api.github.com/zen >/dev/null 2>&1; then
      echo "ERROR: direct egress succeeded"; exit 21
    fi
    set +e
    timeout --signal=TERM --kill-after=1s 5s getent ahostsv4 example.com >/dev/null 2>&1
    dns_status=$?
    set -e
    if [[ "$dns_status" -eq 0 ]]; then
      echo "ERROR: direct DNS resolution succeeded" >&2
      echo "--- resolver ---" >&2; cat /etc/resolv.conf >&2 || true
      echo "--- hosts match ---" >&2; grep -n "example.com" /etc/hosts >&2 || true
      echo "--- output firewall ---" >&2; iptables -S OUTPUT >&2 || true
      exit 24
    elif [[ "$dns_status" -eq 124 || "$dns_status" -eq 137 ]]; then
      echo "ERROR: direct DNS probe timed out; isolation is unverified"; exit 25
    fi
    echo "direct_dns_block=PASS"
    metadata_status="$(curl --silent --output /dev/null --write-out "%{http_code}" --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 5 http://169.254.169.254/latest/meta-data/ || true)"
    echo "metadata_probe_http=$metadata_status"
    if [[ "$metadata_status" =~ ^2[0-9]{2}$ ]]; then
      echo "ERROR: metadata endpoint returned a success response" >&2
      exit 22
    fi
    host_status="$(curl --silent --output /dev/null --write-out "%{http_code}" --proxy "$HTTPS_PROXY" --connect-timeout 3 --max-time 5 "http://${HOOSH_CI_HOST_PUBLIC_IP}/" || true)"
    echo "host_public_ip_probe_http=$host_status"
    test "$host_status" = "403" || { echo "ERROR: host public IP was not denied (HTTP $host_status)"; exit 23; }
    echo "proxy_allowlist=PASS"
    echo "direct_egress_block=PASS"
    echo "metadata_block=PASS"
    echo "host_public_ip_block=PASS"
    echo "runner_capabilities=ZERO"
  '
  SMOKE_STATUS=$?
  set -e
  if [[ "$SMOKE_STATUS" -ne 0 ]]; then
    echo "runner_smoke_failed_status=$SMOKE_STATUS" >&2
    exit "$SMOKE_STATUS"
  fi
  echo "runner_smoke=PASS"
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
    --work "$WORK_DIR" --disableupdate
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
