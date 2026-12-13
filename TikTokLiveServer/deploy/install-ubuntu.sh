#!/usr/bin/env bash
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo 'Run with sudo.'; exit 1; fi
APP=/opt/azawy-tiktok-live
SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
apt-get update
apt-get install -y ca-certificates curl gnupg
if ! command -v node >/dev/null || [[ $(node -p 'Number(process.versions.node.split(".")[0])') -lt 20 ]]; then
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg
  echo 'deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main' > /etc/apt/sources.list.d/nodesource.list
  apt-get update && apt-get install -y nodejs
fi
id azawy-live >/dev/null 2>&1 || useradd --system --home "$APP" --shell /usr/sbin/nologin azawy-live
install -d -o azawy-live -g azawy-live "$APP"
cp -a "$SOURCE_DIR/." "$APP/"
chown -R azawy-live:azawy-live "$APP"
cd "$APP"
npm install --omit=dev
if [[ ! -f /etc/azawy-tiktok-live.env ]]; then
  TOKEN=$(openssl rand -hex 32)
  printf 'API_TOKEN=%s\nPORT=3000\nHOST=127.0.0.1\n' "$TOKEN" > /etc/azawy-tiktok-live.env
  chmod 600 /etc/azawy-tiktok-live.env
  echo 'Generated /etc/azawy-tiktok-live.env. Save the API_TOKEN securely.'
fi
install -m 0644 deploy/azawy-tiktok-live.service /etc/systemd/system/azawy-tiktok-live.service
systemctl daemon-reload
systemctl enable --now azawy-tiktok-live
systemctl --no-pager --full status azawy-tiktok-live || true
