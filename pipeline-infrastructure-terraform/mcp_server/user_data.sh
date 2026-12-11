#!/bin/bash
# First-boot setup for the MCP server host (Amazon Linux 2023): Docker, the
# Compose and Buildx plugins, git and jq. The server itself is installed and
# updated by the <environment>-<mission>-mcp-server-deploy SSM document.
set -euo pipefail

COMPOSE_VERSION="v2.29.7"
BUILDX_VERSION="v0.17.1"

dnf install -y docker git jq
systemctl enable --now docker

case "$(uname -m)" in
  aarch64) compose_arch="aarch64"; buildx_arch="arm64" ;;
  x86_64) compose_arch="x86_64"; buildx_arch="amd64" ;;
  *) echo "Unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

plugins=/usr/local/lib/docker/cli-plugins
install -d -m 755 "$plugins"
curl -fsSL -o "$plugins/docker-compose" \
  "https://github.com/docker/compose/releases/download/${COMPOSE_VERSION}/docker-compose-linux-${compose_arch}"
curl -fsSL -o "$plugins/docker-buildx" \
  "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/buildx-${BUILDX_VERSION}.linux-${buildx_arch}"
chmod 755 "$plugins/docker-compose" "$plugins/docker-buildx"

install -d -m 700 /opt/mcp-server
