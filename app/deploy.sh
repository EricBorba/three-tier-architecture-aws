#!/usr/bin/env bash
# deploy.sh — Bootstrap script for application-tier EC2 instances
# Run as root (or via sudo) on Amazon Linux 2
#
# Usage:
#   scp -i <KEY>.pem deploy.sh ec2-user@<PRIVATE_IP>:~
#   ssh -i <KEY>.pem ec2-user@<PRIVATE_IP> "sudo bash ~/deploy.sh"
#
# Environment variables (optional overrides):
#   DB_HOST_1   — IP of data-server-1a (default: 10.0.21.10)
#   DB_HOST_2   — IP of data-server-1b (default: 10.0.22.10)

set -euo pipefail

DB_HOST_1="${DB_HOST_1:-10.0.21.10}"
DB_HOST_2="${DB_HOST_2:-10.0.22.10}"
APP_DIR="/home/ec2-user/app"
SERVICE_NAME="app"

log() { echo "[deploy] $*"; }

# ── 1. System update & Node.js install ────────────────────────────────────────
log "Updating system packages..."
yum update -y -q

log "Installing Node.js 18 via NodeSource..."
curl -fsSL https://rpm.nodesource.com/setup_18.x | bash - > /dev/null 2>&1
yum install -y nodejs > /dev/null 2>&1
node --version
npm --version

# ── 2. Application setup ───────────────────────────────────────────────────────
log "Creating application directory: $APP_DIR"
mkdir -p "$APP_DIR"
chown ec2-user:ec2-user "$APP_DIR"

log "Copying application files..."
cp "$(dirname "$0")/server.js" "$APP_DIR/server.js"
cp "$(dirname "$0")/package.json" "$APP_DIR/package.json"
chown ec2-user:ec2-user "$APP_DIR"/*

# ── 3. Systemd service ────────────────────────────────────────────────────────
log "Installing systemd service..."
tee /etc/systemd/system/${SERVICE_NAME}.service > /dev/null <<EOF
[Unit]
Description=Node App — 3-tier demo
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/node ${APP_DIR}/server.js
WorkingDirectory=${APP_DIR}
Restart=always
RestartSec=5
User=root

Environment=NODE_ENV=production
Environment=DB_HOST_1=${DB_HOST_1}
Environment=DB_HOST_2=${DB_HOST_2}

[Install]
WantedBy=multi-user.target
EOF

# ── 4. Enable and start service ───────────────────────────────────────────────
log "Enabling and starting $SERVICE_NAME service..."
systemctl daemon-reload
systemctl enable "$SERVICE_NAME"
systemctl start "$SERVICE_NAME"
systemctl status "$SERVICE_NAME" --no-pager

# ── 5. Smoke test ─────────────────────────────────────────────────────────────
log "Running health check smoke test..."
sleep 2
HEALTH=$(curl -s --max-time 5 http://localhost/health || echo "FAILED")
if echo "$HEALTH" | grep -q '"status":"healthy"'; then
  log "Health check PASSED: $HEALTH"
else
  log "WARNING: Health check returned unexpected response: $HEALTH"
  log "Check logs with: journalctl -u $SERVICE_NAME -n 50"
  exit 1
fi

log "Deploy complete. Application running on port 80."
log "DB_HOST_1=$DB_HOST_1  DB_HOST_2=$DB_HOST_2"
