#!/bin/bash
set -e
# ------------------------------------------------------------------------------
# Install Node.js
# AL2023 ships nodejs natively — no external repo needed.
# "nodejs20" is the package name for Node 20 LTS on AL2023.
# Script runs as root via EC2 user data, so no sudo required.
# ------------------------------------------------------------------------------
dnf update -y
dnf install -y nodejs20
# Make node/npm available on PATH via alternatives
alternatives --install /usr/bin/node node /usr/bin/node-20 1
node --version >> /var/log/user-data-debug.log 2>&1
# ------------------------------------------------------------------------------
# Create app directory
# ------------------------------------------------------------------------------
mkdir -p /home/ec2-user/app
# ------------------------------------------------------------------------------
# Write server.js
# ------------------------------------------------------------------------------
cat > /home/ec2-user/app/server.js <<'EOF'
const http = require('http');
const net = require('net');

// ─── Config via environment variables (no hardcoding) ────────────────────────
// Set these in /etc/systemd/system/app.service under [Service]:
//   Environment=DB_HOST_1=10.0.21.10
//   Environment=DB_HOST_2=10.0.22.10
const DB_HOSTS = [
  process.env.DB_HOST_1,
  process.env.DB_HOST_2,
].filter(Boolean);

const DB_PORTS = [3306, 5432]; // MySQL + Postgres

// ─── EC2 Metadata ─────────────────────────────────────────────────────────────
async function getMetadata(path) {
  try {
    const token = await fetch("http://169.254.169.254/latest/api/token", {
      method: "PUT",
      headers: { "X-aws-ec2-metadata-token-ttl-seconds": "21600" }
    }).then(r => r.text());
    return await fetch(
      `http://169.254.169.254/latest/meta-data/${path}`,
      { headers: { "X-aws-ec2-metadata-token": token } }
    ).then(r => r.text());
  } catch {
    return "unknown";
  }
}

// ─── TCP port probe ────────────────────────────────────────────────────────────
function probePort(host, port, timeoutMs = 2000) {
  return new Promise((resolve) => {
    const start = Date.now();
    const socket = new net.Socket();
    socket.setTimeout(timeoutMs);
    socket.connect(port, host, () => {
      const latency = Date.now() - start;
      socket.destroy();
      resolve({ reachable: true, latency });
    });
    socket.on('error', () => { socket.destroy(); resolve({ reachable: false, latency: null }); });
    socket.on('timeout', () => { socket.destroy(); resolve({ reachable: false, latency: null }); });
  });
}

// ─── Check all databases ──────────────────────────────────────────────────────
async function checkDatabases() {
  if (DB_HOSTS.length === 0) {
    return [{ host: 'Not configured', note: 'Set DB_HOST_1 / DB_HOST_2 env vars', ports: [] }];
  }
  return Promise.all(DB_HOSTS.map(async (host) => {
    const portResults = await Promise.all(DB_PORTS.map(async (port) => {
      const result = await probePort(host, port);
      const label = port === 3306 ? 'MySQL' : port === 5432 ? 'Postgres' : `Port ${port}`;
      return { port, label, ...result };
    }));
    return { host, ports: portResults };
  }));
}

// ─── Instance metadata cache ─────────────────────────────────────────────────
let INSTANCE_ID = "loading...";
let AZ = "loading...";
let INSTANCE_TYPE = "loading...";

(async () => {
  [INSTANCE_ID, AZ, INSTANCE_TYPE] = await Promise.all([
    getMetadata("instance-id"),
    getMetadata("placement/availability-zone"),
    getMetadata("instance-type"),
  ]);
})();

// ─── HTML renderer ────────────────────────────────────────────────────────────
function statusBadge(reachable, latency) {
  if (reachable) {
    return `<span class="badge ok">● ONLINE${latency != null ? ` &nbsp;${latency}ms` : ''}</span>`;
  }
  return `<span class="badge fail">● OFFLINE</span>`;
}

function renderPage(dbResults) {
  const dbRows = dbResults.map(db => {
    if (db.note) {
      return `
        <div class="db-card unconfigured">
          <div class="db-host">${db.host}</div>
          <div class="db-note">${db.note}</div>
        </div>`;
    }
    const portBadges = db.ports.map(p =>
      `<div class="port-row">
        <span class="port-label">${p.label} <span class="port-num">:${p.port}</span></span>
        ${statusBadge(p.reachable, p.latency)}
      </div>`
    ).join('');
    const anyUp = db.ports.some(p => p.reachable);
    return `
      <div class="db-card ${anyUp ? 'up' : 'down'}">
        <div class="db-host-row">
          <span class="db-icon">🗄</span>
          <span class="db-host">${db.host}</span>
          <span class="db-status-dot ${anyUp ? 'dot-up' : 'dot-down'}"></span>
        </div>
        <div class="port-list">${portBadges}</div>
      </div>`;
  }).join('');

  const now = new Date().toLocaleString('en-GB', { timeZone: 'UTC', hour12: false });

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>App Tier — Node Dashboard</title>
<link rel="preconnect" href="https://fonts.googleapis.com">
<link href="https://fonts.googleapis.com/css2?family=JetBrains+Mono:wght@400;600;700&family=DM+Sans:wght@300;400;500&display=swap" rel="stylesheet">
<style>
  :root {
    --bg: #0b0f19;
    --surface: #111827;
    --surface2: #1a2233;
    --border: #1e2d45;
    --text: #e2e8f0;
    --muted: #64748b;
    --accent: #38bdf8;
    --accent2: #818cf8;
    --ok: #34d399;
    --fail: #f87171;
    --warn: #fbbf24;
    --mono: 'JetBrains Mono', monospace;
    --sans: 'DM Sans', sans-serif;
  }

  *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }

  body {
    background: var(--bg);
    color: var(--text);
    font-family: var(--sans);
    min-height: 100vh;
    padding: 2rem 1.5rem 4rem;
    background-image:
      radial-gradient(ellipse 80% 60% at 50% -10%, rgba(56,189,248,0.07) 0%, transparent 70%),
      radial-gradient(ellipse 50% 40% at 90% 90%, rgba(129,140,248,0.06) 0%, transparent 60%);
  }

  .container { max-width: 820px; margin: 0 auto; }

  /* ── Header ── */
  header {
    display: flex; align-items: center; gap: 1rem;
    border-bottom: 1px solid var(--border);
    padding-bottom: 1.5rem; margin-bottom: 2.5rem;
    animation: fadeDown .5s ease both;
  }
  .header-icon {
    width: 44px; height: 44px; border-radius: 10px;
    background: linear-gradient(135deg, var(--accent), var(--accent2));
    display: flex; align-items: center; justify-content: center;
    font-size: 1.3rem; flex-shrink: 0;
    box-shadow: 0 0 18px rgba(56,189,248,0.3);
  }
  h1 { font-family: var(--mono); font-size: 1.25rem; font-weight: 700; letter-spacing: -0.02em; }
  h1 span { color: var(--accent); }
  .subtitle { font-size: .8rem; color: var(--muted); font-family: var(--mono); margin-top: 2px; }

  .timestamp {
    margin-left: auto; font-family: var(--mono);
    font-size: .75rem; color: var(--muted);
    background: var(--surface); border: 1px solid var(--border);
    padding: .35rem .75rem; border-radius: 6px; white-space: nowrap;
  }

  /* ── Section titles ── */
  .section-title {
    font-family: var(--mono); font-size: .7rem; font-weight: 600;
    text-transform: uppercase; letter-spacing: .12em;
    color: var(--muted); margin-bottom: 1rem;
    display: flex; align-items: center; gap: .5rem;
  }
  .section-title::after {
    content: ''; flex: 1; height: 1px; background: var(--border);
  }

  /* ── Instance card ── */
  .instance-grid {
    display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr));
    gap: .75rem; margin-bottom: 2.5rem;
    animation: fadeUp .5s .1s ease both;
  }
  .info-card {
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 12px; padding: 1rem 1.25rem;
    transition: border-color .2s;
  }
  .info-card:hover { border-color: var(--accent); }
  .info-card .label {
    font-family: var(--mono); font-size: .65rem;
    text-transform: uppercase; letter-spacing: .1em;
    color: var(--muted); margin-bottom: .4rem;
  }
  .info-card .value {
    font-family: var(--mono); font-size: .95rem;
    font-weight: 600; color: var(--accent); word-break: break-all;
  }

  /* ── DB cards ── */
  .db-grid {
    display: grid; grid-template-columns: repeat(auto-fit, minmax(280px, 1fr));
    gap: 1rem; animation: fadeUp .5s .2s ease both;
  }
  .db-card {
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 12px; padding: 1.1rem 1.25rem;
    transition: border-color .2s, transform .2s;
  }
  .db-card:hover { transform: translateY(-2px); }
  .db-card.up { border-color: rgba(52,211,153,.25); }
  .db-card.down { border-color: rgba(248,113,113,.2); }
  .db-card.unconfigured { border-color: rgba(251,191,36,.2); }

  .db-host-row {
    display: flex; align-items: center; gap: .6rem;
    margin-bottom: .9rem;
  }
  .db-icon { font-size: 1.1rem; line-height: 1; }
  .db-host { font-family: var(--mono); font-size: .9rem; font-weight: 600; flex: 1; }
  .db-status-dot {
    width: 8px; height: 8px; border-radius: 50%; flex-shrink: 0;
  }
  .dot-up  { background: var(--ok);   box-shadow: 0 0 6px var(--ok); }
  .dot-down{ background: var(--fail); box-shadow: 0 0 6px var(--fail); }

  .port-list { display: flex; flex-direction: column; gap: .45rem; }
  .port-row {
    display: flex; align-items: center; justify-content: space-between;
    background: var(--surface2); border-radius: 7px;
    padding: .4rem .75rem;
  }
  .port-label {
    font-family: var(--mono); font-size: .8rem; color: var(--text);
  }
  .port-num { color: var(--muted); font-size: .75rem; }

  .badge {
    font-family: var(--mono); font-size: .72rem; font-weight: 600;
    padding: .2rem .6rem; border-radius: 4px;
    letter-spacing: .03em;
  }
  .badge.ok   { background: rgba(52,211,153,.12); color: var(--ok); }
  .badge.fail { background: rgba(248,113,113,.12); color: var(--fail); }

  .db-note { font-size: .82rem; color: var(--warn); font-family: var(--mono); }

  /* ── Animations ── */
  @keyframes fadeDown {
    from { opacity: 0; transform: translateY(-12px); }
    to   { opacity: 1; transform: translateY(0); }
  }
  @keyframes fadeUp {
    from { opacity: 0; transform: translateY(12px); }
    to   { opacity: 1; transform: translateY(0); }
  }

  /* ── Health endpoint note ── */
  .footer {
    margin-top: 3rem; text-align: center;
    font-family: var(--mono); font-size: .72rem; color: var(--muted);
    animation: fadeUp .5s .35s ease both;
  }
  .footer a { color: var(--accent); text-decoration: none; }
  .footer a:hover { text-decoration: underline; }
</style>
</head>
<body>
<div class="container">

  <header>
    <div class="header-icon">⚡</div>
    <div>
      <h1>App <span>Tier</span></h1>
      <div class="subtitle">Node.js · EC2 Instance Dashboard</div>
    </div>
    <div class="timestamp">🕐 ${now} UTC</div>
  </header>

  <div class="section-title">Instance Info</div>
  <div class="instance-grid">
    <div class="info-card">
      <div class="label">Instance ID</div>
      <div class="value">${INSTANCE_ID}</div>
    </div>
    <div class="info-card">
      <div class="label">Availability Zone</div>
      <div class="value">${AZ}</div>
    </div>
    <div class="info-card">
      <div class="label">Instance Type</div>
      <div class="value">${INSTANCE_TYPE}</div>
    </div>
  </div>

  <div class="section-title">Database Status</div>
  <div class="db-grid">
    ${dbRows}
  </div>

  <div class="footer">
    Health check → <a href="/health">/health</a> &nbsp;·&nbsp; Page auto-refreshes every 30s
  </div>
</div>

<script>setTimeout(() => location.reload(), 30000);</script>
</body>
</html>`;
}

// ─── Server ───────────────────────────────────────────────────────────────────
const server = http.createServer(async (req, res) => {

  if (req.url === '/health') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    return res.end(JSON.stringify({
      status: 'healthy',
      instance: INSTANCE_ID,
      az: AZ,
      timestamp: new Date().toISOString()
    }));
  }

  const dbResults = await checkDatabases();

  res.writeHead(200, { 'Content-Type': 'text/html' });
  res.end(renderPage(dbResults));
});

server.listen(80, '0.0.0.0', () => {
  console.log(`Server running on port 80`);
  console.log(`DB hosts: ${DB_HOSTS.length ? DB_HOSTS.join(', ') : '(none configured)'}`);
});
EOF
# ------------------------------------------------------------------------------
# Ownership
# ------------------------------------------------------------------------------
chown -R ec2-user:ec2-user /home/ec2-user/app
# ------------------------------------------------------------------------------
# Create systemd service
# ------------------------------------------------------------------------------
cat > /etc/systemd/system/app.service <<'EOF'
[Unit]
Description=Node App
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/node /home/ec2-user/app/server.js
WorkingDirectory=/home/ec2-user/app
Restart=always
RestartSec=5
User=root
Environment=NODE_ENV=production
Environment=DB_HOST_1=10.0.21.10
Environment=DB_HOST_2=10.0.22.10

[Install]
WantedBy=multi-user.target
EOF
# ------------------------------------------------------------------------------
# Enable + start service
# ------------------------------------------------------------------------------
systemctl daemon-reload
systemctl enable app.service
systemctl start app.service
# ------------------------------------------------------------------------------
# Debugging logs
# ------------------------------------------------------------------------------
{
  echo "=== node version ==="
  node --version
  echo "=== service status ==="
  systemctl status app.service
  echo "=== journal (last 50 lines) ==="
  journalctl -u app.service -n 50 --no-pager
} > /var/log/app-service.log 2>&1
