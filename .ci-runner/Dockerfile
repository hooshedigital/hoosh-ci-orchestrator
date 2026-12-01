FROM ghcr.io/actions/actions-runner:2.338.0@sha256:4ffadc0002b2581327e06101fc8c06cd189232baf79fe561fac9caeb76f5e807

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git iptables procps squid util-linux python3 python3-venv python3-pip \
 && (apt-get purge -y sudo || true) \
 && (gpasswd -d runner sudo || true) \
 && (gpasswd -d runner docker || true) \
 && rm -rf /var/lib/apt/lists/*

# Keep the immutable runner distribution outside the writable job workspace.
RUN mkdir -p /opt/runner-dist /home/runner \
 && cp -a /home/runner/. /opt/runner-dist/ \
 && chown -R root:root /opt/runner-dist \
 && chmod -R a-w /opt/runner-dist

COPY squid.conf /etc/squid/squid.conf
COPY entrypoint.sh /usr/local/sbin/hoosh-runner-entrypoint
RUN chmod 0755 /usr/local/sbin/hoosh-runner-entrypoint

ENV HOME=/home/runner \
    HTTP_PROXY=http://127.0.0.1:3128 \
    HTTPS_PROXY=http://127.0.0.1:3128 \
    http_proxy=http://127.0.0.1:3128 \
    https_proxy=http://127.0.0.1:3128 \
    NO_PROXY=localhost,127.0.0.1 \
    no_proxy=localhost,127.0.0.1

WORKDIR /opt/runner-dist
ENTRYPOINT ["/usr/local/sbin/hoosh-runner-entrypoint"]
