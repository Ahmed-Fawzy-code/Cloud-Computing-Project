# PlantRelay EC2 first-boot bootstrap fragment (Amazon Linux 2023).
#
# deploy/aws/01-provision.sh assembles the cloud-init user-data file from:
#   1. a generated header (#!/bin/bash, set -euo pipefail, logging to
#      /var/log/plantrelay-bootstrap.log),
#   2. THIS file (installs Docker Engine and the Compose plugin),
#   3. instance/ebs-mount.sh (written to /usr/local/sbin/plantrelay-ebs-mount
#      and executed once),
#   4. a sentinel file /var/lib/plantrelay-bootstrap-done that
#      02-deploy-app.sh waits for.
# Do not add a shebang line here; this file is a fragment.

echo "== PlantRelay bootstrap started: $(date -u +%FT%TZ) =="

# Docker Engine from the Amazon Linux 2023 repositories. e2fsprogs provides
# mkfs.ext4 for the EBS data volume.
dnf install -y docker e2fsprogs tar gzip

# Rotate container logs so application output cannot fill the small root disk.
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'DOCKER_DAEMON_EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
DOCKER_DAEMON_EOF

systemctl enable --now docker

# Allow the default login user to run docker/compose without sudo.
# (Each new SSH session picks up the new group membership.)
usermod -aG docker ec2-user

# Docker Compose v2 CLI plugin from the official Docker release channel.
# The Amazon Linux 2023 repositories do not ship the Compose v2 plugin, so the
# single official static binary is placed in Docker's standard plugin folder.
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) COMPOSE_ARCH="x86_64" ;;
  aarch64) COMPOSE_ARCH="aarch64" ;;
  *) echo "Unsupported CPU architecture: $ARCH" >&2; exit 1 ;;
esac
mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-${COMPOSE_ARCH}" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

# Buildx plugin: Docker Compose v5 requires buildx >= 0.17, but Amazon Linux
# 2023 ships an older buildx (0.12), so install the latest official release.
# Read the API response into a variable first: piping curl into grep -m1 under
# pipefail lets grep close the pipe early, which makes curl exit 23 and aborts
# the whole bootstrap script.
BUILDX_JSON="$(curl -fsSL https://api.github.com/repos/docker/buildx/releases/latest)"
BUILDX_TAG="$(printf '%s\n' "$BUILDX_JSON" \
  | grep -m1 '"tag_name"' | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/')"
[[ -n "$BUILDX_TAG" ]] || { echo "Could not resolve the latest buildx release tag" >&2; exit 1; }
curl -fsSL "https://github.com/docker/buildx/releases/download/${BUILDX_TAG}/buildx-${BUILDX_TAG}.linux-amd64" \
  -o /usr/local/lib/docker/cli-plugins/docker-buildx
chmod +x /usr/local/lib/docker/cli-plugins/docker-buildx

docker --version
docker compose version
docker buildx version

echo "== PlantRelay bootstrap: Docker is ready =="
