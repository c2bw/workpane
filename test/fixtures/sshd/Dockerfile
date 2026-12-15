FROM mirror.gcr.io/library/debian:trixie-20260713-slim@sha256:020c0d20b9880058cbe785a9db107156c3c75c2ac944a6aa7ab59f2add76a7bd
RUN apt-get update && apt-get install -y --no-install-recommends git openssh-server \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --shell /bin/sh workpane \
    && passwd -d workpane && mkdir -p /run/sshd
COPY sshd_config /etc/workpane-sshd.conf
COPY start /usr/local/bin/workpane-sshd
CMD ["/usr/local/bin/workpane-sshd"]
