FROM registry.fedoraproject.org/fedora:45
RUN dnf -yq install systemd firewalld podman caddy python3 openssl iproute curl fail2ban-server procps-ng util-linux shadow-utils && dnf clean all
