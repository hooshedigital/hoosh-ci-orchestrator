FROM ghcr.io/actions/actions-runner:2.337.0
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git iptables squid util-linux python3 python3-venv python3-pip \
 && (apt-get purge -y sudo || true) \
 && (gpasswd -d runner sudo || true) \
 && (gpasswd -d runner docker || true) \
 && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /opt/runner-dist /home/runner \
 && cp -a /home/runner/. /opt/runner-dist/ \
 && chown -R root:root /opt/runner-dist \
 && chmod -R a-w /opt/runner-dist \
 && chown -R runner:runner /home/runner
COPY squid.conf /etc/squid/squid.conf
COPY entrypoint.sh /usr/local/sbin/hoosh-runner-entrypoint
RUN chmod 0755 /usr/local/sbin/hoosh-runner-entrypoint \
 && mkdir -p /var/log/squid /var/spool/squid /run/squid \
 && chown -R proxy:proxy /var/log/squid /var/spool/squid /run/squid
ENV HOME=/home/runner \
    HTTP_PROXY=http://127.0.0.1:3128 \
    HTTPS_PROXY=http://127.0.0.1:3128 \
    http_proxy=http://127.0.0.1:3128 \
    https_proxy=http://127.0.0.1:3128 \
    NO_PROXY=localhost,127.0.0.1 \
    no_proxy=localhost,127.0.0.1
WORKDIR /opt/runner-dist
ENTRYPOINT ["/usr/local/sbin/hoosh-runner-entrypoint"]
