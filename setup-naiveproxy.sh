#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
#  NaiveProxy + Caddy — автоматическая установка на Ubuntu
#  Запуск:
#    bash setup-naiveproxy.sh
#  Или напрямую с GitHub:
#    bash <(curl -fsSL https://raw.githubusercontent.com/<user>/<repo>/main/setup-naiveproxy.sh)
# ─────────────────────────────────────────────────────────────

set -euo pipefail

# ── Цвета ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

TOTAL_STEPS=11
CURRENT_STEP=0

step() {
    CURRENT_STEP=$((CURRENT_STEP + 1))
    PERCENT=$((CURRENT_STEP * 100 / TOTAL_STEPS))
    local bar_filled=$((PERCENT / 5))
    local bar_empty=$((20 - bar_filled))
    local bar
    bar="["
    for _ in $(seq 1 $bar_filled);  do bar="${bar}█"; done
    for _ in $(seq 1 $bar_empty);   do bar="${bar}░"; done
    bar="${bar}]"
    echo ""
    echo -e "${CYAN}${bar}${NC} ${BOLD}${PERCENT}%${NC}  —  Шаг ${CURRENT_STEP}/${TOTAL_STEPS}: ${GREEN}$1${NC}"
    echo -e "${CYAN}$(printf '─%.0s' {1..55})${NC}"
}

ok()  { echo -e "  ${GREEN}✓${NC} $1"; }
err() { echo -e "  ${RED}✗ ОШИБКА: $1${NC}"; exit 1; }

# ── Шапка ──────────────────────────────────────────────────
echo -e "${YELLOW}${BOLD}"
echo "  ╔═══════════════════════════════════════════════╗"
echo "  ║     NaiveProxy + Caddy — Установка            ║"
echo "  ╚═══════════════════════════════════════════════╝"
echo -e "${NC}"

# ── Ввод параметров (работает и через pipe curl | bash) ────
exec 3</dev/tty 2>/dev/null || exec 3<&0   # фолбэк если нет tty

prompt() {
    local __var="$1" __msg="$2" __secret="${3:-}"
    if [[ -n "$__secret" ]]; then
        printf "  %-22s" "$__msg" >&2
        IFS= read -rs "$__var" <&3
        echo "" >&2
    else
        printf "  %-22s" "$__msg" >&2
        IFS= read -r "$__var" <&3
    fi
}

prompt SERVER_IP   "Server IP address : "
prompt PAID_DOMAIN "Paid domain       : "
prompt MAIL        "Email (TLS)       : "
prompt PROXY_USER  "Proxy username    : "
prompt PROXY_PASS  "Proxy password    : " secret
prompt WEBSITE     "Website (reverse) : "

exec 3<&-

echo ""
echo -e "  ${BLUE}Параметры сохранены. Начинаем...${NC}"

SSH="ssh -o StrictHostKeyChecking=no -o BatchMode=yes"

remote() {
    $SSH root@"$SERVER_IP" "$@"
}

remote_script() {
    $SSH root@"$SERVER_IP" bash -s
}

# ═══════════════════════════════════════════════════════════
# ШАГ 1: Копирование SSH-ключа
# ═══════════════════════════════════════════════════════════
step "Копирование SSH-ключа на сервер"
if ! ssh-keygen -F "$SERVER_IP" &>/dev/null; then
    ssh-copy-id root@"$SERVER_IP" || err "Не удалось скопировать SSH-ключ. Убедитесь, что ключ сгенерирован (ssh-keygen)."
fi
ok "SSH-ключ скопирован"

# ═══════════════════════════════════════════════════════════
# ШАГ 2: Обновление системы
# ═══════════════════════════════════════════════════════════
step "Обновление системы"
remote "DEBIAN_FRONTEND=noninteractive apt update -y && apt upgrade -y" \
    || err "Не удалось обновить систему"
ok "Система обновлена"

# ═══════════════════════════════════════════════════════════
# ШАГ 3: BBR
# ═══════════════════════════════════════════════════════════
step "Включение BBR (оптимизация TCP)"
remote_script << 'SCRIPT'
grep -qxF "net.core.default_qdisc=fq" /etc/sysctl.conf \
    || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
grep -qxF "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf \
    || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
sysctl -p
SCRIPT
ok "BBR настроен"

# ═══════════════════════════════════════════════════════════
# ШАГ 4: Установка Go 1.22.0
# ═══════════════════════════════════════════════════════════
step "Установка Go 1.22.0"
remote_script << 'SCRIPT'
set -e
cd /root
wget -q --show-progress https://go.dev/dl/go1.22.0.linux-amd64.tar.gz
rm -rf /usr/local/go
tar -C /usr/local -xzf go1.22.0.linux-amd64.tar.gz
rm go1.22.0.linux-amd64.tar.gz
grep -qxF 'export PATH=$PATH:/usr/local/go/bin' ~/.profile \
    || echo 'export PATH=$PATH:/usr/local/go/bin' >> ~/.profile
SCRIPT
ok "Go 1.22.0 установлен"

# ═══════════════════════════════════════════════════════════
# ШАГ 5: Установка xcaddy
# ═══════════════════════════════════════════════════════════
step "Установка xcaddy"
remote_script << 'SCRIPT'
set -e
export PATH=$PATH:/usr/local/go/bin
go install github.com/caddyserver/xcaddy/cmd/xcaddy@latest
SCRIPT
ok "xcaddy установлен"

# ═══════════════════════════════════════════════════════════
# ШАГ 6: Временная директория
# ═══════════════════════════════════════════════════════════
step "Создание временной директории /root/tmp"
remote "mkdir -p /root/tmp"
ok "/root/tmp создана"

# ═══════════════════════════════════════════════════════════
# ШАГ 7: Сборка Caddy + NaiveProxy
# ═══════════════════════════════════════════════════════════
step "Сборка Caddy с NaiveProxy (займёт 3–7 минут...)"
remote_script << 'SCRIPT'
set -e
export PATH=$PATH:/usr/local/go/bin
export TMPDIR=/root/tmp
cd /root
~/go/bin/xcaddy build \
    --with github.com/caddyserver/forwardproxy@caddy2=github.com/klzgrad/forwardproxy@naive
SCRIPT
ok "Caddy собран"

# ═══════════════════════════════════════════════════════════
# ШАГ 8: Caddyfile
# ═══════════════════════════════════════════════════════════
step "Создание /etc/caddy/Caddyfile"
remote "mkdir -p /etc/caddy"

$SSH root@"$SERVER_IP" "cat > /etc/caddy/Caddyfile" << EOF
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
ok "Caddyfile создан"

# ═══════════════════════════════════════════════════════════
# ШАГ 9: Установка бинарника
# ═══════════════════════════════════════════════════════════
step "Установка бинарника Caddy в /usr/bin/"
remote_script << 'SCRIPT'
set -e
mv /root/caddy /usr/bin/caddy
chmod +x /usr/bin/caddy
SCRIPT
ok "Caddy установлен в /usr/bin/caddy"

# ═══════════════════════════════════════════════════════════
# ШАГ 10: systemd-сервис
# ═══════════════════════════════════════════════════════════
step "Создание и запуск systemd-сервиса caddy"
$SSH root@"$SERVER_IP" "cat > /etc/systemd/system/caddy.service" << 'EOF'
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

remote "systemctl daemon-reload && systemctl enable --now caddy"
ok "Сервис caddy запущен и добавлен в автозагрузку"

# ═══════════════════════════════════════════════════════════
# ШАГ 11: Первый запуск Caddy
# ═══════════════════════════════════════════════════════════
step "Финальная проверка — запуск Caddy"
remote "caddy start --config /etc/caddy/Caddyfile 2>&1 || true"
remote "systemctl is-active caddy" | grep -q "active" \
    && ok "Caddy работает (systemd: active)" \
    || echo -e "  ${YELLOW}⚠ Сервис не активен, проверьте: journalctl -u caddy -e${NC}"

# ── Итог ───────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}"
echo "  ╔═══════════════════════════════════════════════╗"
echo "  ║   ✓  Установка завершена успешно!             ║"
echo "  ╚═══════════════════════════════════════════════╝"
echo -e "${NC}"
echo -e "  Сервер  : ${CYAN}${SERVER_IP}${NC}"
echo -e "  Домен   : ${CYAN}${PAID_DOMAIN}${NC}"
echo -e "  Строка подключения для NaiveProxy-клиента:"
echo -e "  ${BOLD}naive+https://${PROXY_USER}:${PROXY_PASS}@${PAID_DOMAIN}:443${NC}"
echo ""
echo -e "  Логи: ${YELLOW}ssh root@${SERVER_IP} journalctl -u caddy -f${NC}"
echo ""
