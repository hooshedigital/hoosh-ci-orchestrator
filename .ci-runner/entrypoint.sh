#!/usr/bin/env bash
set -Eeuo pipefail
RUNNER_HOME=/runner
RUNNER_DIR=/runner/runner
WORK_DIR=/runner/_work
TOKEN_FILE=/run/secrets/runner_registration_token
RUNNER_URL=https://github.com/hooshedigital/hoosh-ci-orchestrator
RUNNER_NAME=hoosh-ci-container-01
RUNNER_LABELS=self-hosted,linux,x64,hoosh-ci

iptables -F OUTPUT
iptables -P OUTPUT DROP
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner proxy -p udp -d 127.0.0.11 --dport 53 -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner proxy -p tcp -d 127.0.0.11 --dport 53 -j ACCEPT
iptables -A OUTPUT -m owner --uid-owner proxy -p tcp -m multiport --dports 80,443 -j ACCEPT
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -F OUTPUT || true
  ip6tables -P OUTPUT DROP || true
  ip6tables -A OUTPUT -o lo -j ACCEPT || true
fi

mkdir -p "$RUNNER_HOME" "$WORK_DIR" /run/squid /var/spool/squid /var/log/squid
chown -R runner:runner "$RUNNER_HOME"
if [[ ! -x "$RUNNER_DIR/run.sh" ]]; then
  mkdir -p "$RUNNER_DIR"
  cp -a /opt/runner-dist/. "$RUNNER_DIR/"
  chown -R runner:runner "$RUNNER_DIR"
fi

runuser -u proxy -- /usr/sbin/squid -N -f /etc/squid/squid.conf &
SQUID_PID=$!
cleanup() { kill "$SQUID_PID" 2>/dev/null || true; }
trap cleanup EXIT TERM INT
for attempt in $(seq 1 20); do
  if curl --silent --fail --proxy http://127.0.0.1:3128 https://api.github.com/zen >/dev/null; then break; fi
  sleep 1
done
curl --silent --fail --proxy http://127.0.0.1:3128 https://api.github.com/zen >/dev/null

if [[ "\${CI_RUNNER_SMOKE:-0}" == "1" ]]; then
  setpriv --reuid=10001 --regid=10001 --clear-groups --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs /bin/bash -lc '
    set -e
    id
    grep -E "^(CapEff|CapBnd|NoNewPrivs):" /proc/self/status
    test "$(id -u)" = "10001"
    test "$(grep "^CapEff:" /proc/self/status | awk "{print \\$2}")" = "0000000000000000"
    test "$(grep "^CapBnd:" /proc/self/status | awk "{print \\$2}")" = "0000000000000000"
    curl --silent --fail https://api.github.com/zen >/dev/null
    if env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl --noproxy "*" --connect-timeout 3 --max-time 5 https://api.github.com/zen >/dev/null 2>&1; then echo "ERROR: direct egress succeeded"; exit 21; fi
    if curl --silent --show-error --proxy http://127.0.0.1:3128 --connect-timeout 3 --max-time 5 http://169.254.169.254/latest/meta-data/ >/dev/null 2>&1; then echo "ERROR: metadata endpoint reachable"; exit 22; fi
    echo "proxy_allowlist=PASS"
    echo "direct_egress_block=PASS"
    echo "metadata_block=PASS"
  '
  exit 0
fi

if [[ ! -f "$RUNNER_DIR/.runner" ]]; then
  if [[ ! -r "$TOKEN_FILE" ]]; then echo "Missing runner registration token file" >&2; exit 64; fi
  TOKEN="$(tr -d "\r\n" < "$TOKEN_FILE")"
  if [[ -z "$TOKEN" ]]; then echo "Runner registration token file is empty" >&2; exit 65; fi
  runuser -u runner -- "$RUNNER_DIR/config.sh" --unattended --url "$RUNNER_URL" --token "$TOKEN" --name "$RUNNER_NAME" --labels "$RUNNER_LABELS" --work "$WORK_DIR" --disableupdate
  unset TOKEN
fi
chown -R runner:runner "$RUNNER_HOME"
cd "$RUNNER_DIR"
exec setpriv --reuid=10001 --regid=10001 --clear-groups --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs ./run.sh
