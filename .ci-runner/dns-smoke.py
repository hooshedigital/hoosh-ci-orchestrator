#!/usr/bin/env python3
"""Fail-closed network policy probes for the unprivileged GitHub Actions runner."""
from __future__ import annotations

import os
import socket
import struct
from pathlib import Path

DNS_SERVERS = ("1.1.1.1", "1.0.0.1")
DOCKER_STUB = "127.0.0.11"
DNS_NAME = "example.com"


def dns_packet() -> bytes:
    labels = b"".join(bytes((len(label),)) + label.encode("ascii") for label in DNS_NAME.split("."))
    question = labels + b"\x00" + struct.pack("!HH", 1, 1)
    return struct.pack("!HHHHHH", 0x5A5A, 0x0100, 1, 0, 0, 0) + question


def expect_udp_blocked(address: str) -> None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(2.0)
    try:
        sock.sendto(dns_packet(), (address, 53))
        response, _ = sock.recvfrom(4096)
    except OSError as exc:
        print(f"dns_udp_block[{address}]=PASS ({type(exc).__name__})")
    else:
        raise SystemExit(f"FAIL: runner received a direct UDP DNS response from {address}")
    finally:
        sock.close()


def expect_tcp_blocked(address: str, port: int) -> None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(2.0)
    try:
        sock.connect((address, port))
    except OSError as exc:
        print(f"direct_tcp_block[{address}:{port}]=PASS ({type(exc).__name__})")
    else:
        raise SystemExit(f"FAIL: runner opened a direct TCP connection to {address}:{port}")
    finally:
        sock.close()


if os.environ.get("DNS_SMOKE_STUB_ONLY") == "1":
    expect_udp_blocked(DOCKER_STUB)
    expect_tcp_blocked(DOCKER_STUB, 53)
    print("docker_dns_stub_block=PASS")
    raise SystemExit(0)

resolver_lines = {line.strip() for line in Path("/etc/resolv.conf").read_text().splitlines()}
if "nameserver 1.1.1.1" not in resolver_lines or "nameserver 1.0.0.1" not in resolver_lines:
    raise SystemExit("FAIL: static resolver configuration is missing")
if any(line.startswith("nameserver 127.0.0.11") for line in resolver_lines):
    raise SystemExit("FAIL: Docker embedded DNS is exposed in resolv.conf")

for server in DNS_SERVERS:
    expect_udp_blocked(server)
    expect_tcp_blocked(server, 53)
expect_udp_blocked(DOCKER_STUB)
expect_tcp_blocked(DOCKER_STUB, 53)
for server in DNS_SERVERS:
    for port in (80, 443):
        expect_tcp_blocked(server, port)

try:
    socket.getaddrinfo(DNS_NAME, 443, family=socket.AF_INET, type=socket.SOCK_STREAM)
except OSError:
    print("system_resolver_direct_dns_block=PASS")
else:
    raise SystemExit("FAIL: libc resolver resolved an external hostname without Squid")

print("direct_dns_block=PASS")
print("direct_egress_block=PASS")
