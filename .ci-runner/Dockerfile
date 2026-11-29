FROM ubuntu:24.04
ARG DEBIAN_FRONTEND=noninteractive
ARG RUNNER_VERSION=2.338.2
ARG RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git iptables squid util-linux python3 python3-venv python3-pip && rm -rf /var/lib/apt/lists/*
RUN groupadd --gid 10001 runner && useradd --uid 10001 --gid 10001 --home-dir /runner --create-home --shell /usr/sbin/nologin runner && mkdir -p /opt/runner-dist /runner && chown -R runner:runner /runner
RUN curl --fail --location --silent --show-error "https://github.com/actions/runner/releases/download/v\${RUNNER_VERSION}/actions-runner-linux-x64-\${RUNNER_VERSION}.tar.gz" -o /tmp/actions-runner.tar.gz && echo "\${RUNNER_SHA256}  /tmp/actions-runner.tar.gz" | sha256sum --check --status && tar -xzf /tmp/actions-runner.tar.gz -C /opt/runner-dist && rm -f /tmp/actions-runner.tar.gz && /opt/runner-dist/bin/installdependencies.sh && chown -R root:root /opt/runner-dist && chmod -R a-w /opt/runner-dist
COPY squid.conf /etc/squid/squid.conf
COPY entrypoint.sh /usr/local/sbin/hoosh-runner-entrypoint
RUN chmod 0755 /usr/local/sbin/hoosh-runner-entrypoint && mkdir -p /var/log/squid /var/spool/squid /run/squid && chown -R proxy:proxy /var/log/squid /var/spool/squid /run/squid
ENV HOME=/runner HTTP_PROXY=http://127.0.0.1:3128 HTTPS_PROXY=http://127.0.0.1:3128 http_proxy=http://127.0.0.1:3128 https_proxy=http://127.0.0.1:3128 NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
WORKDIR /opt/runner-dist
ENTRYPOINT ["/usr/local/sbin/hoosh-runner-entrypoint"]
