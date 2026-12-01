FROM ghcr.io/actions/actions-runner:2.338.0@sha256:4ffadc0002b2581327e06101fc8c06cd189232baf79fe561fac9caeb76f5e807

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git gh iptables procps squid util-linux python3 python3-venv python3-pip \
 && (gpasswd -d runner sudo || true) \
 && (gpasswd -d runner docker || true) \
 && rm -f /usr/bin/sudo /usr/bin/sudoedit /usr/sbin/visudo \
 && rm -f /etc/sudoers.d/* \
 && rm -rf /var/lib/apt/lists/*

# Keep the immutable runner distribution outside the writable job workspace.
RUN mkdir -p /opt/runner-dist /home/runner \
 && cp -a /home/runner/. /opt/runner-dist/ \
 && chown -R root:root /opt/runner-dist \
 && chmod -R a-w /opt/runner-dist \
 && test -x /opt/runner-dist/run.sh \
 && test -x /opt/runner-dist/config.sh \
 && ln -s /opt/runner-dist/externals/node20/bin/node /usr/local/bin/node \
 && test "$(id -u runner)" = "1001" \
 && test ! -x /usr/bin/sudo \
 && test ! -x /usr/sbin/visudo

COPY squid.conf /etc/squid/squid.conf
COPY entrypoint.sh /usr/local/sbin/hoosh-runner-entrypoint
RUN install -d -o root -g root -m 0755 /usr/local/lib/hoosh-ci
COPY dns-smoke.py /usr/local/lib/hoosh-ci/dns-smoke.py
RUN chmod 0755 /usr/local/sbin/hoosh-runner-entrypoint /usr/local/lib/hoosh-ci/dns-smoke.py

ENV HOME=/home/runner \
    GH_NO_UPDATE_NOTIFIER=1 \
    HTTP_PROXY=http://127.0.0.1:3128 \
    HTTPS_PROXY=http://127.0.0.1:3128 \
    http_proxy=http://127.0.0.1:3128 \
    https_proxy=http://127.0.0.1:3128 \
    NO_PROXY=localhost,127.0.0.1 \
    no_proxy=localhost,127.0.0.1

WORKDIR /opt/runner-dist
ENTRYPOINT ["/usr/local/sbin/hoosh-runner-entrypoint"]
