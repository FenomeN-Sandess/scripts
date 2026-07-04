#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
#  NaiveProxy + Caddy — установка прямо на сервере Ubuntu
#  Запуск:
#    bash setup-naiveproxy.sh
#  Или напрямую с GitHub:
#    bash <(curl -fsSL https://raw.githubusercontent.com/FenomeN-Sandess/scripts/master/setup-naiveproxy.sh)
# ─────────────────────────────────────────────────────────────

set -euo pipefail

# ── Цвета ──────────────────────────────────────────────────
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
    local bar="["
    local i
    for i in $(seq 1 $filled); do bar="${bar}█"; done
    for i in $(seq 1 $empty);  do bar="${bar}░"; done
    bar="${bar}]"
    echo ""
    echo -e "${CYAN}${bar}${NC} ${BOLD}${PERCENT}%${NC}  —  Шаг ${CURRENT_STEP}/${TOTAL_STEPS}: ${GREEN}$1${NC}"
    echo -e "${CYAN}$(printf '─%.0s' {1..55})${NC}"
}

ok()  { echo -e "  ${GREEN}✓${NC} $1"; }
err() { echo -e "\n  ${RED}✗ ОШИБКА: $1${NC}\n"; exit 1; }

# ── Проверка root ───────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    err "Скрипт нужно запускать от root (sudo -i или su -)"
fi

# ── Шапка ──────────────────────────────────────────────────
echo -e "${YELLOW}${BOLD}"
echo "  ╔═══════════════════════════════════════════════╗"
echo "  ║     NaiveProxy + Caddy — Установка            ║"
echo "  ╚═══════════════════════════════════════════════╝"
echo -e "${NC}"

# ── Ввод параметров ────────────────────────────────────────
# read работает корректно и при запуске через bash <(curl ...)
# потому что /dev/tty открывается напрямую
exec 3</dev/tty 2>/dev/null || exec 3<&0

ask() {
    local var="$1" msg="$2" secret="${3:-}"
    while true; do
        printf "  ${CYAN}%-22s${NC}" "$msg" >&2
        if [[ -n "$secret" ]]; then
            IFS= read -rs "$var" <&3; echo "" >&2
        else
            IFS= read -r "$var" <&3
        fi
        # не даём оставить поле пустым
        local val; val=$(eval echo "\$$var")
        [[ -n "$val" ]] && break
        echo -e "  ${RED}Поле не может быть пустым.${NC}" >&2
    done
}

ask PAID_DOMAIN "Paid domain       : "
ask MAIL        "Email (TLS)       : "
ask PROXY_USER  "Proxy username    : "
ask PROXY_PASS  "Proxy password    : " secret
ask WEBSITE     "Website (reverse) : "

exec 3<&-

echo ""
echo -e "  ${BOLD}Домен   :${NC} $PAID_DOMAIN"
echo -e "  ${BOLD}Email   :${NC} $MAIL"
echo -e "  ${BOLD}Сайт    :${NC} $WEBSITE"
echo ""
printf "  Всё верно? [y/N] "
read -r confirm </dev/tty
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Отменено."; exit 0; }

# ═══════════════════════════════════════════════════════════
# ШАГ 1: Обновление системы
# ═══════════════════════════════════════════════════════════
step "Обновление системы"
DEBIAN_FRONTEND=noninteractive apt update -y && DEBIAN_FRONTEND=noninteractive apt upgrade -y \
    || err "Не удалось обновить систему"
ok "Система обновлена"

# ═══════════════════════════════════════════════════════════
# ШАГ 2: BBR
# ═══════════════════════════════════════════════════════════
step "Включение BBR (оптимизация TCP)"
grep -qxF "net.core.default_qdisc=fq" /etc/sysctl.conf \
    || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
grep -qxF "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf \
    || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
sysctl -p
ok "BBR настроен"

# ═══════════════════════════════════════════════════════════
# ШАГ 3: Установка Go 1.22.0
# ═══════════════════════════════════════════════════════════
step "Установка Go 1.22.0"
cd /root
wget -q --show-progress https://go.dev/dl/go1.22.0.linux-amd64.tar.gz
rm -rf /usr/local/go
tar -C /usr/local -xzf go1.22.0.linux-amd64.tar.gz
rm -f go1.22.0.linux-amd64.tar.gz
grep -qxF 'export PATH=$PATH:/usr/local/go/bin' ~/.profile \
    || echo 'export PATH=$PATH:/usr/local/go/bin' >> ~/.profile
export PATH=$PATH:/usr/local/go/bin
ok "Go $(go version) установлен"

# ═══════════════════════════════════════════════════════════
# ШАГ 4: Установка xcaddy
# ═══════════════════════════════════════════════════════════
step "Установка xcaddy"
go install github.com/caddyserver/xcaddy/cmd/xcaddy@latest \
    || err "Не удалось установить xcaddy"
ok "xcaddy установлен"

# ═══════════════════════════════════════════════════════════
# ШАГ 5: Временная директория
# ═══════════════════════════════════════════════════════════
step "Создание временной директории /root/tmp"
mkdir -p /root/tmp
export TMPDIR=/root/tmp
ok "TMPDIR=$TMPDIR"

# ═══════════════════════════════════════════════════════════
# ШАГ 6: Сборка Caddy + NaiveProxy
# ═══════════════════════════════════════════════════════════
step "Сборка Caddy с NaiveProxy (займёт 3–7 минут...)"
cd /root
~/go/bin/xcaddy build \
    --with github.com/caddyserver/forwardproxy@caddy2=github.com/klzgrad/forwardproxy@naive \
    || err "Сборка Caddy завершилась с ошибкой"
ok "Caddy собран: $(ls -lh /root/caddy | awk '{print $5}')"

# ═══════════════════════════════════════════════════════════
# ШАГ 7: Caddyfile
# ═══════════════════════════════════════════════════════════
step "Создание /etc/caddy/Caddyfile"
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
ok "Caddyfile создан"

# ═══════════════════════════════════════════════════════════
# ШАГ 8: Установка бинарника
# ═══════════════════════════════════════════════════════════
step "Установка бинарника Caddy в /usr/bin/"
mv /root/caddy /usr/bin/caddy
chmod +x /usr/bin/caddy
ok "Caddy → /usr/bin/caddy"

# ═══════════════════════════════════════════════════════════
# ШАГ 9: systemd-сервис
# ═══════════════════════════════════════════════════════════
step "Создание и запуск systemd-сервиса caddy"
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
ok "Сервис caddy запущен и добавлен в автозагрузку"

# ═══════════════════════════════════════════════════════════
# ШАГ 10: Проверка
# ═══════════════════════════════════════════════════════════
step "Финальная проверка"
sleep 2
if systemctl is-active --quiet caddy; then
    ok "Caddy работает (systemd: active)"
else
    echo -e "  ${YELLOW}⚠ caddy не active — проверь логи: journalctl -u caddy -e${NC}"
fi

# ── Итог ───────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}"
echo "  ╔═══════════════════════════════════════════════╗"
echo "  ║   ✓  Установка завершена успешно!             ║"
echo "  ╚═══════════════════════════════════════════════╝"
echo -e "${NC}"
echo -e "  Домен   : ${CYAN}${PAID_DOMAIN}${NC}"
echo -e "  Строка подключения для NaiveProxy-клиента:"
echo -e "  ${BOLD}naive+https://${PROXY_USER}:${PROXY_PASS}@${PAID_DOMAIN}:443${NC}"
echo ""
echo -e "  Логи    : ${YELLOW}journalctl -u caddy -f${NC}"
echo -e "  Конфиг  : ${YELLOW}/etc/caddy/Caddyfile${NC}"
echo ""
