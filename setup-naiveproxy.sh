#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
#  NaiveProxy + Caddy — установка прямо на сервере Ubuntu
#  Запуск:
#    bash <(curl -fsSL https://raw.githubusercontent.com/FenomeN-Sandess/scripts/master/setup-naiveproxy.sh)
# ─────────────────────────────────────────────────────────────

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

TOTAL_STEPS=10
CURRENT_STEP=0

step() {
    CURRENT_STEP=$((CURRENT_STEP + 1))
    PERCENT=$((CURRENT_STEP * 100 / TOTAL_STEPS))
    local filled=$((PERCENT / 5))
    local empty=$((20 - filled))
    local bar="[" i
    for i in $(seq 1 $filled); do bar="${bar}="; done
    for i in $(seq 1 $empty);  do bar="${bar}-"; done
    bar="${bar}]"
    echo ""
    echo -e "${CYAN}${bar}${NC} ${BOLD}${PERCENT}%${NC}  Step ${CURRENT_STEP}/${TOTAL_STEPS}: ${GREEN}$1${NC}"
    echo "-------------------------------------------------------"
}

ok()  { echo -e "  ${GREEN}OK${NC} $1"; }
err() { echo -e "\n  ${RED}ERROR: $1${NC}\n"; exit 1; }

# ── Проверка root ───────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    err "Run as root: sudo -i"
fi

# ── Шапка ──────────────────────────────────────────────────
echo ""
echo "================================================="
echo "     NaiveProxy + Caddy -- Setup"
echo "================================================="
echo ""

# ── Ввод параметров ────────────────────────────────────────
echo "Enter setup parameters:"
echo ""

read -r -p "  Paid domain       : " PAID_DOMAIN
read -r -p "  Email (TLS)       : " MAIL
read -r -p "  Proxy username    : " PROXY_USER
read -r -p "  Proxy password    : " PROXY_PASS
read -r -p "  Website (reverse) : " WEBSITE

echo ""
echo "-------------------------------------------------"
echo "  Domain   : $PAID_DOMAIN"
echo "  Email    : $MAIL"
echo "  User     : $PROXY_USER"
echo "  Password : $PROXY_PASS"
echo "  Website  : $WEBSITE"
echo "-------------------------------------------------"
read -r -p "  Continue? [y/N] " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

# ═══════════════════════════════════════════════════════════
step "System update"
DEBIAN_FRONTEND=noninteractive apt update -y
DEBIAN_FRONTEND=noninteractive apt upgrade -y
ok "System updated"

# ═══════════════════════════════════════════════════════════
step "Enable BBR"
grep -qxF "net.core.default_qdisc=fq" /etc/sysctl.conf \
    || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
grep -qxF "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf \
    || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
sysctl -p
ok "BBR enabled"

# ═══════════════════════════════════════════════════════════
step "Install Go 1.22.0"
cd /root
echo "  Downloading Go 1.22.0..."
curl -L --progress-bar -o go1.22.0.linux-amd64.tar.gz \
    https://go.dev/dl/go1.22.0.linux-amd64.tar.gz
echo "  Extracting..."
rm -rf /usr/local/go
tar -C /usr/local -xzf go1.22.0.linux-amd64.tar.gz
rm -f go1.22.0.linux-amd64.tar.gz
grep -qxF 'export PATH=$PATH:/usr/local/go/bin' ~/.profile \
    || echo 'export PATH=$PATH:/usr/local/go/bin' >> ~/.profile
export PATH=$PATH:/usr/local/go/bin
ok "Go $(go version) installed"

# ═══════════════════════════════════════════════════════════
step "Install xcaddy"
go install github.com/caddyserver/xcaddy/cmd/xcaddy@latest \
    || err "xcaddy install failed"
ok "xcaddy installed"

# ═══════════════════════════════════════════════════════════
step "Create temp dir"
mkdir -p /root/tmp
export TMPDIR=/root/tmp
ok "TMPDIR=/root/tmp"

# ═══════════════════════════════════════════════════════════
step "Build Caddy with NaiveProxy  (3-7 min, please wait...)"
cd /root
~/go/bin/xcaddy build \
    --with github.com/caddyserver/forwardproxy@caddy2=github.com/klzgrad/forwardproxy@naive \
    || err "Caddy build failed"
ok "Caddy built: $(ls -lh /root/caddy | awk '{print $5}')"

# ═══════════════════════════════════════════════════════════
step "Create /etc/caddy/Caddyfile"
mkdir -p /etc/caddy
cat > /etc/caddy/Caddyfile << EOF
:443, ${PAID_DOMAIN}
tls ${MAIL}

route {
 forward_proxy {
   basic_auth ${PROXY_USER} ${PROXY_PASS}
   hide_ip
   hide_via
   probe_resistance
 }

 reverse_proxy ${WEBSITE} {
   header_up Host {upstream_hostport}
   header_up X-Forwarded-Host {host}
 }
}
EOF
ok "Caddyfile created"

# ═══════════════════════════════════════════════════════════
step "Install Caddy binary"
mv /root/caddy /usr/bin/caddy
chmod +x /usr/bin/caddy
ok "Installed to /usr/bin/caddy"

# ═══════════════════════════════════════════════════════════
step "Setup systemd service"
cat > /etc/systemd/system/caddy.service << 'EOF'
[Unit]
Description=Caddy with NaiveProxy
After=network.target network-online.target
Requires=network-online.target

[Service]
Type=notify
User=root
Group=root
ExecStart=/usr/bin/caddy run --environ --config /etc/caddy/Caddyfile
ExecReload=/usr/bin/caddy reload --config /etc/caddy/Caddyfile --force
TimeoutStopSec=5s
LimitNOFILE=1048576
LimitNPROC=512
PrivateTmp=true
ProtectSystem=full
AmbientCapabilities=CAP_NET_BIND_SERVICE
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now caddy
ok "caddy service enabled and started"

# ═══════════════════════════════════════════════════════════
step "Verify"
sleep 2
if systemctl is-active --quiet caddy; then
    ok "caddy is running"
else
    echo "  WARNING: caddy not active -- check: journalctl -u caddy -e"
fi

# ── Итог ───────────────────────────────────────────────────
echo ""
echo "================================================="
echo "     Done! Setup complete."
echo "================================================="
echo ""
echo "  Domain  : $PAID_DOMAIN"
echo "  Connect : naive+https://${PROXY_USER}:${PROXY_PASS}@${PAID_DOMAIN}:443"
echo ""
echo "  Logs    : journalctl -u caddy -f"
echo "  Config  : /etc/caddy/Caddyfile"
echo ""
