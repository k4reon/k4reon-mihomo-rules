#!/bin/bash
# Headscale installer — Docker, nginx, certbot, Headplane
# One file: install / restore / headplane / backup tool / status

set -euo pipefail
set -E
umask 077
exec 3>&1 4>&2

SCRIPT_VERSION="1.0"
STATE_FILE="/etc/headscale-install.conf"
LOG="/var/log/headscale-install.log"

CONFIG_DIR="/etc/headscale"
DATA_DIR="/var/lib/headscale"
WEBROOT="/var/www/k4reon"
NGINX_SITE="/etc/nginx/sites-available/headscale"
NGINX_LINK="/etc/nginx/sites-enabled/headscale"
HTPASSWD="/etc/nginx/headplane.htpasswd"
HEADPLANE_DIR="/etc/headplane"
HEADPLANE_DATA="/var/lib/headplane"
HEADPLANE_IMAGE="ghcr.io/tale/headplane:0.8.2"
BACKUP_TOOL="/usr/local/sbin/headscale-backup"
SHORT_BACKUP="/usr/local/sbin/hs-backup"
BACKUP_CONFIG="/etc/headscale-backup.conf"
BACKUP_DIR="/root/backups/headscale"
INSTALLER_PATH="/usr/local/sbin/headscale-install"
INSTALLER_SHORT="/usr/local/sbin/hs-install"
HEADSCALE_CLI="/usr/local/bin/headscale"
PRUNE_BIN="/usr/local/sbin/headscale-client-prune"
PRUNE_SERVICE="/etc/systemd/system/headscale-client-prune.service"
PRUNE_TIMER="/etc/systemd/system/headscale-client-prune.timer"

INSTALL_MODE=""
INSTALL_DOMAIN=""
INSTALL_IP=""
INSTALL_URL=""
INSTALL_VERSION=""
HEADPLANE_INSTALLED=0
CLIENT_RETENTION_DAYS=30

ASSUME_YES=0
CERT_EMAIL=""
LOGGING_ENABLED=0

TUI_ACTIVE=0
if [ -t 0 ] && [ -t 1 ] && [ "${TERM:-}" != "dumb" ] && [ "${NO_TUI:-0}" != "1" ]; then
    TUI_ACTIVE=1
fi

if [ -r "$STATE_FILE" ]; then
    # shellcheck disable=SC1090
    . "$STATE_FILE"
fi

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

die() {
    log "ERROR: $*"
    exit 1
}

enable_logging() {
    [ "$LOGGING_ENABLED" -eq 1 ] && return 0
    mkdir -p "$(dirname "$LOG")"
    touch "$LOG"
    chmod 600 "$LOG"
    exec > >(tee -a "$LOG") 2>&1
    LOGGING_ENABLED=1
}

disable_logging() {
    [ "$LOGGING_ENABLED" -eq 1 ] || return 0
    exec 1>&3 2>&4
    LOGGING_ENABLED=0
}

is_root() {
    [ "$(id -u)" -eq 0 ]
}

install_self() {
    [ "${NO_SELF_INSTALL:-0}" = "1" ] && return 0
    [ "$(id -u)" -eq 0 ] || return 0

    local src
    src=$(readlink -f "$0" 2>/dev/null || echo "$0")
    [ -f "$src" ] || return 0

    if [ -x "$INSTALLER_PATH" ] && [ "$INSTALLER_PATH" -ef "$src" ]; then
        ln -sf "$INSTALLER_PATH" "$INSTALLER_SHORT" 2>/dev/null || true
        return 0
    fi

    mkdir -p "$(dirname "$INSTALLER_PATH")"
    install -m 700 "$src" "$INSTALLER_PATH" 2>/dev/null || return 0
    ln -sf "$INSTALLER_PATH" "$INSTALLER_SHORT" 2>/dev/null || true
}

ask() {
    local prompt="$1" default="$2" answer
    if [ "$ASSUME_YES" -eq 1 ]; then
        printf '%s' "$default"
        return 0
    fi
    read -r -p "$prompt [$default]: " answer || answer=""
    printf '%s' "${answer:-$default}"
}

confirm() {
    local prompt="$1" default="$2" answer
    if [ "$ASSUME_YES" -eq 1 ]; then
        return 0
    fi
    read -r -p "$prompt [$default]: " answer || answer=""
    case "${answer:-$default}" in
        y|Y|yes|да|Да) return 0 ;;
        *) return 1 ;;
    esac
}

usage() {
    cat <<'EOF'
Usage:
  headscale-install                       interactive menu
  headscale-install install [options]     install a new Headscale
  headscale-install restore [options]     restore Headscale from a backup
  headscale-install upgrade [--version V] upgrade one minor version
  headscale-install headplane             install / update Headplane
  headscale-install headplane-info        show Headplane URL, login and password
  headscale-install client-setup          create user, preauthkey and router command
  headscale-install client-info           show saved client keys and commands
  headscale-install group-delete          delete an empty user/group
  headscale-install commands              show server command cheat sheet
  headscale-install backup-tool           install headscale-backup
  headscale-install status                show installed state
  headscale-install uninstall [--containers|--all|--purge]
                                       remove containers / data / backups

Install options:
  --mode domain|ip
  --domain DOMAIN
  --ip IP
  --version VERSION          default: latest
  --email EMAIL              Let's Encrypt email (optional)
  --yes

Restore options:
  --archive PATH
  --domain DOMAIN
  --version VERSION          default: 0.27.1
  --email EMAIL
  --yes

Upgrade options:
  --version VERSION          default: latest
  --yes

IP mode is only allowed for a new database. Restore always uses a domain.
EOF
}

pkg_installed() {
    dpkg -s "$1" >/dev/null 2>&1
}

ensure_packages() {
    local p missing=()
    for p in "$@"; do
        pkg_installed "$p" || missing+=("$p")
    done
    [ "${#missing[@]}" -eq 0 ] && return 0
    log "устанавливаю пакеты: ${missing[*]}"
    apt-get update -y
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
}

detect_os() {
    [ -r /etc/os-release ] || die "не найден /etc/os-release"
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}" in
        ubuntu|debian) ;;
        *) die "поддерживаются только Ubuntu/Debian (найдено: ${ID:-unknown})" ;;
    esac
    local arch
    arch=$(dpkg --print-architecture 2>/dev/null || true)
    case "$arch" in
        amd64|arm64) ;;
        *) die "неподдерживаемая архитектура: ${arch:-unknown}" ;;
    esac
}

fetch_url() {
    local url="$1" out="$2"
    curl -4 -fsSL --retry 3 --connect-timeout 15 "$url" -o "$out"
}

latest_headscale_version() {
    local v
    v=$(curl -4 -fsS --max-time 10 https://api.github.com/repos/juanfont/headscale/releases/latest 2>/dev/null \
        | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))' 2>/dev/null || true)
    v="${v#v}"
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || v="0.29.8"
    printf '%s' "$v"
}

normalize_version() {
    local v="${1#v}"
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "неверная версия: $1"
    printf '%s' "$v"
}

public_ip() {
    local ip
    ip=$(curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null || true)
    printf '%s' "${ip:-}"
}

docker_ready() {
    command -v docker >/dev/null 2>&1 || die "docker не установлен"
    systemctl enable --now docker >/dev/null 2>&1 || true
    docker info >/dev/null 2>&1 || die "docker не запущен"
}

create_headscale_cli() {
    mkdir -p "$(dirname "$HEADSCALE_CLI")"
    cat > "$HEADSCALE_CLI" <<'EOF'
#!/bin/sh
# k4reon headscale docker wrapper
if [ -t 0 ] && [ -t 1 ]; then
    exec docker exec -it headscale headscale "$@"
else
    exec docker exec -i headscale headscale "$@"
fi
EOF
    chmod 755 "$HEADSCALE_CLI"
}

install_client_prune_timer() {
    cat > "$PRUNE_BIN" <<'EOF'
#!/bin/sh
. /etc/headscale-install.conf 2>/dev/null || true
days="${CLIENT_RETENTION_DAYS:-30}"
case "$days" in
    ''|*[!0-9]*) exit 0 ;;
esac
[ "$days" -gt 0 ] || exit 0
find /root -maxdepth 1 -type f -name 'headscale-client-*.txt' -mtime +"$days" -delete 2>/dev/null || true
EOF
    chmod 700 "$PRUNE_BIN"

    cat > "$PRUNE_SERVICE" <<EOF
[Unit]
Description=Prune old Headscale client files
After=local-fs.target

[Service]
Type=oneshot
ExecStart=$PRUNE_BIN
EOF

    cat > "$PRUNE_TIMER" <<'EOF'
[Unit]
Description=Daily prune of Headscale client files

[Timer]
OnCalendar=*-*-* 04:00:00 Europe/Moscow
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable --now headscale-client-prune.timer >/dev/null 2>&1 || true
}

write_state() {
    cat > "$STATE_FILE" <<EOF
INSTALL_MODE="$INSTALL_MODE"
INSTALL_DOMAIN="$INSTALL_DOMAIN"
INSTALL_IP="$INSTALL_IP"
INSTALL_URL="$INSTALL_URL"
INSTALL_VERSION="$INSTALL_VERSION"
HEADPLANE_INSTALLED="$HEADPLANE_INSTALLED"
CLIENT_RETENTION_DAYS="$CLIENT_RETENTION_DAYS"
EOF
    chmod 600 "$STATE_FILE"
}

write_config() {
    local src="$1" dst="${2:-$CONFIG_DIR/config.yaml}"
    python3 - "$src" "$dst" "$INSTALL_URL" <<'PY'
import re
import sys

src, dst, url = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(src, encoding="utf-8").read()


def set_top(key, value):
    global text
    pat = re.compile(rf"(?m)^{re.escape(key)}:.*$")
    if pat.search(text):
        text = pat.sub(f"{key}: {value}", text, count=1)
    else:
        text = f"{key}: {value}\n" + text


set_top("server_url", f'"{url}"')
set_top("listen_addr", '"127.0.0.1:8080"')
set_top("metrics_listen_addr", '"127.0.0.1:9090"')
set_top("tls_cert_path", '""')
set_top("tls_key_path", '""')

block = "trusted_proxies:\n  - 127.0.0.1/32\n  - ::1/128"
pat = re.compile(r"(?ms)^trusted_proxies:.*?(?=^[^\s#]|\Z)")
if pat.search(text):
    text = pat.sub(block + "\n", text, count=1)
else:
    text = re.sub(
        r"(?m)^metrics_listen_addr:.*$",
        lambda m: m.group(0) + "\n\n" + block,
        text,
        count=1,
    )


def set_section(section, key, value):
    global text
    m = re.search(rf"(?ms)^{re.escape(section)}:\n(.*?)(?=^[^\s#]|\Z)", text)
    if not m:
        return
    body = m.group(1)
    kp = re.compile(rf"(?m)^  {re.escape(key)}:.*$")
    if kp.search(body):
        body = kp.sub(f"  {key}: {value}", body, count=1)
    else:
        body = f"  {key}: {value}\n" + body
    text = text[:m.start(1)] + body + text[m.end(1):]


set_section("dns", "magic_dns", "false")
set_section("dns", "override_local_dns", "false")

open(dst, "w", encoding="utf-8").write(text)
PY
}

start_headscale() {
    docker_ready
    log "скачиваю образ Headscale v$INSTALL_VERSION"
    docker pull "ghcr.io/juanfont/headscale:v$INSTALL_VERSION" >/dev/null \
        || die "не удалось скачать ghcr.io/juanfont/headscale:v$INSTALL_VERSION"
    docker rm -f headscale >/dev/null 2>&1 || true
    log "запускаю контейнер headscale"
    docker run -d \
        --name headscale \
        --restart unless-stopped \
        --network host \
        -v "$CONFIG_DIR:/etc/headscale" \
        -v "$DATA_DIR:/var/lib/headscale" \
        "ghcr.io/juanfont/headscale:v$INSTALL_VERSION" serve >/dev/null
    wait_headscale_health || {
        docker logs --tail 80 headscale || true
        die "Headscale не поднялся"
    }
    log "Headscale запущен"
}

wait_headscale_health() {
    local i
    for i in $(seq 1 40); do
        if curl -fsS --max-time 2 http://127.0.0.1:8080/health >/dev/null 2>&1; then
            return 0
        fi
        if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" != "true" ]; then
            return 1
        fi
        sleep 1
    done
    return 1
}

headplane_block() {
    cat <<'EOF'
    location = /admin {
        return 301 /admin/;
    }

    location ^~ /admin/ {
        auth_basic "Headplane";
        auth_basic_user_file /etc/nginx/headplane.htpasswd;

        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Remote-User $remote_user;
        proxy_set_header Connection "";
        proxy_buffering off;
        proxy_read_timeout 3600s;
        proxy_pass http://127.0.0.1:3000;
    }

EOF
}

write_nginx_http_only() {
    cat > "$NGINX_SITE" <<EOF
server {
    listen 80;
    server_name $INSTALL_DOMAIN;

    location ^~ /.well-known/acme-challenge/ {
        root $WEBROOT;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}
EOF
    ln -sf "$NGINX_SITE" "$NGINX_LINK"
    nginx -t
    systemctl enable --now nginx >/dev/null 2>&1 || true
    systemctl reload nginx
}

write_nginx_site() {
    local hp=""
    if [ "$HEADPLANE_INSTALLED" -eq 1 ]; then
        hp=$(headplane_block)
    fi

    if [ "$INSTALL_MODE" = "domain" ]; then
        cat > "$NGINX_SITE" <<EOF
server {
    listen 80;
    server_name $INSTALL_DOMAIN;

    location ^~ /.well-known/acme-challenge/ {
        root $WEBROOT;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl http2;
    server_name $INSTALL_DOMAIN;

    ssl_certificate /etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$INSTALL_DOMAIN/privkey.pem;

$hp
    location / {
        proxy_http_version 1.1;

        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";

        proxy_set_header Host \$host;
        proxy_set_header True-Client-IP \$remote_addr;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_buffering off;
        proxy_pass http://127.0.0.1:8080;
    }
}
EOF
    else
        cat > "$NGINX_SITE" <<EOF
server {
    listen 80 default_server;
    server_name _;

$hp
    location / {
        proxy_http_version 1.1;

        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";

        proxy_set_header Host \$host;
        proxy_set_header True-Client-IP \$remote_addr;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_buffering off;
        proxy_pass http://127.0.0.1:8080;
    }
}
EOF
        if [ -L /etc/nginx/sites-enabled/default ]; then
            rm -f /etc/nginx/sites-enabled/default
        fi
    fi

    ln -sf "$NGINX_SITE" "$NGINX_LINK"
    systemctl enable --now nginx >/dev/null 2>&1 || true
    nginx -t
    systemctl reload nginx
}

write_deploy_hook() {
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    cat > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh <<'EOF'
#!/bin/sh
systemctl reload nginx
EOF
    chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
}

check_dns() {
    local resolved
    resolved=$(dig +short A "$INSTALL_DOMAIN" 2>/dev/null | tail -n1 || true)
    if [ -n "$resolved" ] && [ -n "$INSTALL_IP" ] && [ "$resolved" != "$INSTALL_IP" ]; then
        log "DNS $INSTALL_DOMAIN -> $resolved, сервер -> $INSTALL_IP"
        confirm "DNS пока не указывает на этот сервер. Продолжить выпуск сертификата?" "N" \
            || die "сначала переключи DNS на $INSTALL_IP"
    fi
}

issue_cert() {
    local cert="/etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem"
    mkdir -p "$WEBROOT/.well-known/acme-challenge"
    chmod 755 "$WEBROOT" "$WEBROOT/.well-known" "$WEBROOT/.well-known/acme-challenge" 2>/dev/null || true
    if [ -f "$cert" ]; then
        log "использую существующий сертификат: $cert"
        write_deploy_hook
        systemctl enable --now certbot.timer >/dev/null 2>&1 || true
        return 0
    fi

    ensure_packages certbot
    check_dns

    write_nginx_http_only

    local args=(certonly --webroot -w "$WEBROOT" -d "$INSTALL_DOMAIN"
        --cert-name "$INSTALL_DOMAIN"
        --key-type ecdsa --elliptic-curve secp256r1
        --agree-tos --non-interactive)
    if [ -n "$CERT_EMAIL" ]; then
        args+=(--email "$CERT_EMAIL")
    else
        args+=(--register-unsafely-without-email)
    fi

    log "выпускаю сертификат для $INSTALL_DOMAIN"
    if ! ( umask 022; certbot "${args[@]}" ); then
        rm -f "$NGINX_LINK"
        systemctl reload nginx >/dev/null 2>&1 || true
        die "certbot не смог выпустить сертификат"
    fi
    write_deploy_hook
    systemctl enable --now certbot.timer >/dev/null 2>&1 || true
}

install_base() {
    detect_os
    docker_ready

    mkdir -p "$CONFIG_DIR" "$DATA_DIR"
    chmod 755 "$CONFIG_DIR"
    chmod 750 "$DATA_DIR"

    if [ -f "$CONFIG_DIR/config.yaml" ]; then
        cp -a "$CONFIG_DIR/config.yaml" "$CONFIG_DIR/config.yaml.bak-$(date '+%Y%m%d-%H%M%S')"
    fi

    local example
    example=$(mktemp)
    log "конфиг Headscale v$INSTALL_VERSION"
    fetch_url "https://raw.githubusercontent.com/juanfont/headscale/v$INSTALL_VERSION/config-example.yaml" "$example" \
        || die "не удалось скачать config-example.yaml для v$INSTALL_VERSION"
    write_config "$example"
    rm -f "$example"
    chmod 644 "$CONFIG_DIR/config.yaml"

    start_headscale
    create_headscale_cli
    write_state
    install_client_prune_timer
}

install_stack() {
    detect_os

    local pkgs=(curl wget ca-certificates gnupg jq tar gzip openssl sqlite3
        python3 util-linux dnsutils iproute2 nginx apache2-utils ufw)
    if ! command -v docker >/dev/null 2>&1; then
        pkgs+=(docker.io)
    fi
    ensure_packages "${pkgs[@]}"
    if [ -z "$INSTALL_IP" ]; then
        INSTALL_IP=$(public_ip)
    fi

    install_base

    if [ "$INSTALL_MODE" = "domain" ]; then
        issue_cert
    fi
    write_nginx_site

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
        ufw allow 80/tcp >/dev/null 2>&1 || true
        ufw allow 443/tcp >/dev/null 2>&1 || true
    fi
}

cmd_install() {
    local mode="" domain="" ip="" version="" email=""

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --mode) mode="$2"; shift ;;
            --domain) domain="$2"; shift ;;
            --ip) ip="$2"; shift ;;
            --version) version="$2"; shift ;;
            --email) email="$2"; shift ;;
            --yes) ASSUME_YES=1 ;;
            *) die "неизвестный параметр: $1" ;;
        esac
        shift
    done

    is_root || die "run as root"
    enable_logging

    if [ -f "$CONFIG_DIR/config.yaml" ] || docker inspect headscale >/dev/null 2>&1; then
        confirm "Headscale уже установлен. Переустановить конфиг? Данные сохранятся." "N" || return 0
    fi

    echo
    echo "========================================"
    echo " Headscale: новая установка"
    echo "========================================"

    if [ -z "$mode" ]; then
        echo "  1) Домен (HTTPS, certbot)"
        echo "  2) IP (только новая база, без TLS)"
        local choice
        choice=$(ask "Выбор" "1")
        case "$choice" in
            1) mode="domain" ;;
            2) mode="ip" ;;
            *) die "неверный выбор" ;;
        esac
    fi
    case "$mode" in
        domain|ip) ;;
        *) die "mode должен быть domain или ip" ;;
    esac

    if [ "$mode" = "domain" ]; then
        [ -n "$domain" ] || domain=$(ask "Домен (например hs.example.com)" "")
        case "$domain" in
            ""|*[!A-Za-z0-9.-]*) die "неверный домен: $domain" ;;
        esac
        INSTALL_DOMAIN="$domain"
        INSTALL_IP=$(public_ip)
        INSTALL_URL="https://$domain"
        CERT_EMAIL="$email"
    else
        [ -n "$ip" ] || ip=$(ask "Публичный IP сервера" "$(public_ip)")
        case "$ip" in
            ""|*[!0-9.]*) die "нужен IPv4-адрес: $ip" ;;
        esac
        INSTALL_DOMAIN=""
        INSTALL_IP="$ip"
        INSTALL_URL="http://$ip"
        echo
        echo "ВНИМАНИЕ: IP-режим без TLS. Часть клиентов Tailscale ожидает HTTPS."
        confirm "Продолжить?" "N" || die "отменено"
    fi

    if [ -z "$version" ]; then
        version=$(latest_headscale_version)
        version=$(ask "Версия Headscale" "$version")
    fi
    INSTALL_VERSION=$(normalize_version "$version")
    INSTALL_MODE="$mode"

    install_stack

    log "установка завершена"
    cmd_status
    echo

    if [ "$ASSUME_YES" -eq 0 ]; then
        if confirm "Создать группу и ключ для клиента?" "Y"; then
            client_setup || true
        fi
    else
        echo "Создать группу и ключ: hs-install client-setup"
    fi

    echo
    echo "Памятка команд: hs-install commands"
    echo "Базовое подключение: tailscale up --login-server=$INSTALL_URL"
}

create_api_key() {
    local raw key
    raw=$(docker exec headscale headscale apikeys create -o json --expiration 999d 2>/dev/null || true)
    key=$(printf '%s' "$raw" | python3 -c '
import json, sys
try:
    value = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if isinstance(value, str):
    print(value)
elif isinstance(value, dict):
    print(value.get("key") or value.get("Key") or "")
' 2>/dev/null || true)

    if [ -z "$key" ]; then
        raw=$(docker exec headscale headscale apikeys create 2>/dev/null | tail -n1 || true)
        key=$(printf '%s' "$raw" | tr -d '"[:space:]')
    fi
    [ -n "$key" ] || return 1
    printf '%s' "$key"
}

recreate_headplane_key() {
    docker inspect headplane >/dev/null 2>&1 || return 0
    local key
    key=$(create_api_key) || { log "WARN: не удалось создать API-ключ Headplane"; return 1; }
    printf '%s' "$key" > "$HEADPLANE_DIR/headscale-api-key"
    chmod 600 "$HEADPLANE_DIR/headscale-api-key"
    docker restart headplane >/dev/null 2>&1 || true
    log "API-ключ Headplane обновлён"
}

cmd_headplane() {
    is_root || die "run as root"
    enable_logging
    docker_ready

    if [ -z "$INSTALL_URL" ]; then
        die "сначала установи Headscale (нет $STATE_FILE)"
    fi

    echo
    echo "========================================"
    echo " Headplane"
    echo "========================================"

    ensure_packages apache2-utils
    mkdir -p "$HEADPLANE_DIR" "$HEADPLANE_DATA"
    chmod 700 "$HEADPLANE_DIR" "$HEADPLANE_DATA"

    local cookie password base_url cookie_secure
    cookie=$(openssl rand -hex 16)
    password=$(openssl rand -hex 12)

    if [ "$INSTALL_MODE" = "domain" ]; then
        base_url="$INSTALL_URL"
        cookie_secure="true"
    else
        base_url="$INSTALL_URL"
        cookie_secure="false"
    fi

    local key
    key=$(create_api_key) || die "не удалось создать API-ключ Headscale"
    printf '%s' "$key" > "$HEADPLANE_DIR/headscale-api-key"
    chmod 600 "$HEADPLANE_DIR/headscale-api-key"

    cat > "$HEADPLANE_DIR/config.yaml" <<EOF
server:
  host: "127.0.0.1"
  port: 3000
  base_path: "/admin"
  base_url: "$base_url"
  cookie_secret: "$cookie"
  cookie_secure: $cookie_secure
  cookie_max_age: 86400
  data_path: "$HEADPLANE_DATA"
  proxy_auth:
    enabled: true
    user_header: "Remote-User"
    email_header: "Remote-Email"
    name_header: "Remote-Name"
    allowed_cidrs:
      - "127.0.0.1/32"
      - "::1/128"

headscale:
  url: "http://127.0.0.1:8080"
  config_path: "$CONFIG_DIR/config.yaml"
  api_key_path: "$HEADPLANE_DIR/headscale-api-key"
EOF
    chmod 600 "$HEADPLANE_DIR/config.yaml"

    if command -v htpasswd >/dev/null 2>&1; then
        htpasswd -bc "$HTPASSWD" admin "$password" >/dev/null
    else
        printf 'admin:%s\n' "$(openssl passwd -apr1 "$password")" > "$HTPASSWD"
    fi
    chmod 640 "$HTPASSWD"
    chown root:www-data "$HTPASSWD" 2>/dev/null || true

    docker pull "$HEADPLANE_IMAGE" >/dev/null || die "не удалось скачать $HEADPLANE_IMAGE"
    docker rm -f headplane >/dev/null 2>&1 || true
    docker run -d \
        --name headplane \
        --restart unless-stopped \
        --network host \
        -v "$HEADPLANE_DIR/config.yaml:/etc/headplane/config.yaml:ro" \
        -v "$HEADPLANE_DIR/headscale-api-key:/etc/headplane/headscale-api-key:ro" \
        -v "$HEADPLANE_DATA:/var/lib/headplane" \
        -v "$CONFIG_DIR/config.yaml:/etc/headscale/config.yaml:ro" \
        "$HEADPLANE_IMAGE" >/dev/null

    local i
    for i in $(seq 1 30); do
        if curl -fsS --max-time 2 http://127.0.0.1:3000/ >/dev/null 2>&1 \
            || curl -s -o /dev/null --max-time 2 http://127.0.0.1:3000/; then
            break
        fi
        sleep 1
    done

    if [ "$(docker inspect -f '{{.State.Running}}' headplane 2>/dev/null || echo false)" != "true" ]; then
        docker logs --tail 60 headplane || true
        die "Headplane не запустился"
    fi

    HEADPLANE_INSTALLED=1
    write_state
    write_nginx_site

    umask 077
    cat > /root/headplane-credentials.txt <<EOF
URL:      $base_url/admin/
Login:    admin
Password: $password
EOF
    chmod 600 /root/headplane-credentials.txt

    log "Headplane установлен"
    echo
    echo "Панель:  $base_url/admin/"
    echo "Логин:   admin"
    echo "Пароль:  $password"
    echo "Файл:    /root/headplane-credentials.txt"
}

install_backup_tool() {
    local tmp
    tmp=$(mktemp)
    log "скачиваю headscale-backup"
    fetch_url "https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/headscale-backup.sh" "$tmp" \
        || die "не удалось скачать headscale-backup.sh"
    install -m 700 "$tmp" "$BACKUP_TOOL"
    ln -sf "$BACKUP_TOOL" "$SHORT_BACKUP"
    rm -f "$tmp"

    mkdir -p "$BACKUP_DIR"
    chmod 700 "$BACKUP_DIR"

    if [ -f "$BACKUP_CONFIG" ]; then
        cp -a "$BACKUP_CONFIG" "$BACKUP_CONFIG.bak-$(date '+%Y%m%d-%H%M%S')"
    fi

    cat > "$BACKUP_CONFIG" <<EOF
MODE="docker"
SERVICE="headscale"
CONTAINER="headscale"
CONFIG_FILE="$CONFIG_DIR/config.yaml"
CONFIG_DIR="$CONFIG_DIR"
DATA_DIR="$DATA_DIR"
DB_TYPE="sqlite"
HS_BIN="headscale"
BACKUP_DIR="$BACKUP_DIR"
KEEP="5"
LOG="/var/log/headscale-backup.log"
LOCK="/run/headscale-backup.lock"
EOF
    chmod 600 "$BACKUP_CONFIG"
    log "headscale-backup установлен: $BACKUP_TOOL"
}

cmd_backup_tool() {
    is_root || die "run as root"
    enable_logging
    command -v docker >/dev/null 2>&1 || die "сначала установи Docker/Headscale"
    install_backup_tool

    if confirm "Настроить ежедневный бэкап в 03:00 МСК?" "Y"; then
        "$BACKUP_TOOL" schedule daily 03:00
    fi
    echo
    echo "Дальше: $BACKUP_TOOL  — меню бэкапа"
}

cmd_restore() {
    local archive="" domain="" version="" email=""

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --archive) archive="$2"; shift ;;
            --domain) domain="$2"; shift ;;
            --version) version="$2"; shift ;;
            --email) email="$2"; shift ;;
            --yes) ASSUME_YES=1 ;;
            *) die "неизвестный параметр: $1" ;;
        esac
        shift
    done

    is_root || die "run as root"
    enable_logging

    echo
    echo "========================================"
    echo " Headscale: восстановление"
    echo "========================================"

    if [ -z "$domain" ]; then
        domain=$(ask "Домен нового сервера" "$INSTALL_DOMAIN")
    fi
    case "$domain" in
        ""|*[!A-Za-z0-9.-]*) die "неверный домен: $domain" ;;
    esac
    INSTALL_DOMAIN="$domain"
    INSTALL_MODE="domain"
    INSTALL_IP=$(public_ip)
    INSTALL_URL="https://$domain"
    CERT_EMAIL="$email"

    if [ -z "$version" ]; then
        version=$(ask "Версия Headscale в архиве" "0.27.1")
    fi
    INSTALL_VERSION=$(normalize_version "$version")

    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" = "true" ]; then
        local running
        running=$(docker exec headscale headscale version 2>/dev/null | head -n1 | awk '{print $NF}' \
            | sed -E 's/^v//; s/\+.*$//')
        if [ -n "$running" ] && [ "$running" != "$INSTALL_VERSION" ]; then
            die "в контейнере v$running, а архив требует v$INSTALL_VERSION. Переустанови пустую базу нужной версии."
        fi
    fi

    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" != "true" ]; then
        confirm "Headscale ещё не установлен. Установить пустую базу и восстановить архив?" "Y" \
            || die "отменено"
        if [ -z "$CERT_EMAIL" ] && [ ! -f "/etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem" ]; then
            CERT_EMAIL=$(ask "Email для Let's Encrypt (Enter — без email)" "")
        fi
        install_stack
    fi

    if [ ! -x "$BACKUP_TOOL" ] || ! grep -q -- '--server-url' "$BACKUP_TOOL"; then
        install_backup_tool
    fi

    if [ -z "$archive" ]; then
        echo
        echo "Архивы в $BACKUP_DIR:"
        ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null || true
        archive=$(ask "Путь к архиву" "$(ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null | head -n1 || true)")
    fi
    [ -n "$archive" ] || die "архив не указан"
    [ -f "$archive" ] || die "архив не найден: $archive"

    write_state
    "$BACKUP_TOOL" restore "$archive" --server-url "$INSTALL_URL"

    recreate_headplane_key || true
    log "восстановление завершено"
    cmd_status
}

cmd_upgrade() {
    local version=""

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --version) version="$2"; shift ;;
            --yes) ASSUME_YES=1 ;;
            *) die "неизвестный параметр: $1" ;;
        esac
        shift
    done

    is_root || die "run as root"
    enable_logging

    [ -n "$INSTALL_URL" ] || die "Headscale не установлен"
    [ -n "$version" ] || version=$(ask "Новая версия Headscale" "$(latest_headscale_version)")
    version=$(normalize_version "$version")

    local current="${INSTALL_VERSION#v}"
    local cmaj cmin cpatch nmaj nmin npatch
    IFS=. read -r cmaj cmin cpatch <<< "$current"
    IFS=. read -r nmaj nmin npatch <<< "$version"

    if [ "$nmaj" -lt "$cmaj" ] || { [ "$nmaj" -eq "$cmaj" ] && [ "$nmin" -lt "$cmin" ]; }; then
        die "понижение версии запрещено"
    fi
    if [ "$nmaj" -ne "$cmaj" ] || [ "$nmin" -gt "$((cmin + 1))" ]; then
        die "нельзя перескакивать minor-версию: сначала обнови до следующей"
    fi

    confirm "Обновить Headscale v$current -> v$version? Перед этим будет сделан бэкап." "Y" \
        || return 0

    if [ -x "$BACKUP_TOOL" ]; then
        "$BACKUP_TOOL" backup || die "бэкап не удался, обновление остановлено"
    else
        confirm "backup-скрипт не установлен. Продолжить без бэкапа?" "N" || return 0
    fi

    INSTALL_VERSION="$version"
    start_headscale
    write_state
    log "Headscale обновлён: v$version"
    cmd_status
}

prune_client_files() {
    local days="${CLIENT_RETENTION_DAYS:-30}"
    [[ "$days" =~ ^[0-9]+$ ]] || return 0
    [ "$days" -gt 0 ] || return 0
    find /root -maxdepth 1 -type f -name 'headscale-client-*.txt' -mtime +"$days" -delete 2>/dev/null || true
}

headscale_user_id() {
    local name="$1"
    docker exec headscale headscale users list -o json 2>/dev/null | python3 -c '
import json, sys
name = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for user in data or []:
    if user.get("name") == name:
        print(user.get("id", ""))
        break
' "$name" 2>/dev/null || true
}

headscale_users_tsv() {
    docker exec headscale headscale users list -o json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for user in data or []:
    print(str(user.get("id", "")) + "\t" + str(user.get("name", "")))
' 2>/dev/null || true
}

print_group_header() {
    echo "=== 1. Группа (user) ==="
    echo "Headscale хранит узлы в группах (users). Все роутеры можно положить в одну группу."
    echo
}

client_setup() {
    is_root || die "run as root"

    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" != "true" ]; then
        echo "Headscale не запущен. Сначала установи или запусти его."
        return 1
    fi

    local was_logging="$LOGGING_ENABLED"
    disable_logging
    [ "$TUI_ACTIVE" -eq 1 ] && tui_clear
    prune_client_files

    local login group hostname expiration user_id raw key cmd file safe_host ts router_move
    if [ -n "$INSTALL_URL" ]; then
        login="$INSTALL_URL"
    else
        login=$(grep -E '^server_url:' "$CONFIG_DIR/config.yaml" 2>/dev/null | head -n1 \
            | sed -E 's/^server_url:[[:space:]]*"?([^"]*)"?.*/\1/')
    fi
    [ -n "$login" ] || login="https://<домен>"

    if [ "$TUI_ACTIVE" -eq 0 ]; then
        print_group_header
    fi

    local groups=() line uid uname choice i
    mapfile -t groups < <(headscale_users_tsv)

    while :; do
        if [ "$TUI_ACTIVE" -eq 1 ]; then
            tui_clear
            print_group_header
        fi

        if [ "$TUI_ACTIVE" -eq 1 ]; then
            tui_menu_reset
            tui_menu_add 1 "Создать новую группу"
            if [ "${#groups[@]}" -gt 0 ]; then
                tui_menu_add 2 "Добавить в существующую"
                tui_menu_add 3 "Удалить группу"
            fi
            tui_menu_add 0 "Назад"
            tui_menu_footer "Группа (user) — владелец устройств"
            tui_menu_choose choice 1
        else
            echo "  1) Создать новую группу"
            if [ "${#groups[@]}" -gt 0 ]; then
                echo "  2) Добавить в существующую"
                echo "  3) Удалить группу"
            fi
            echo "  0) Назад"
            choice=$(ask "Выбор" "1")
        fi

        case "$choice" in
            1)
                group=$(ask "Имя новой группы" "routers")
                case "$group" in
                    ""|*[!A-Za-z0-9._-]*)
                        echo "Неверное имя группы."
                        continue
                        ;;
                esac

                user_id=$(headscale_user_id "$group")
                if [ -n "$user_id" ]; then
                    echo "Группа $group уже существует, использую её."
                else
                    docker exec headscale headscale users create "$group" >/dev/null 2>&1 || true
                    user_id=$(headscale_user_id "$group")
                fi

                if [ -n "$user_id" ]; then
                    break
                fi
                echo "Не удалось создать группу $group."
                ;;
            2)
                if [ "${#groups[@]}" -eq 0 ]; then
                    echo "Существующих групп нет."
                    continue
                fi

                if [ "$TUI_ACTIVE" -eq 1 ]; then
                    tui_clear
                    print_group_header
                    echo "Существующие группы:"
                    echo
                    tui_menu_reset
                    i=1
                    for line in "${groups[@]}"; do
                        uid="${line%%$'\t'*}"
                        uname="${line#*$'\t'}"
                        tui_menu_add "$i" "$uname (ID $uid)"
                        i=$((i + 1))
                    done
                    tui_menu_add 0 "Назад"
                    tui_menu_choose choice 1
                else
                    echo "Существующие группы:"
                    i=1
                    for line in "${groups[@]}"; do
                        uid="${line%%$'\t'*}"
                        uname="${line#*$'\t'}"
                        echo "  $i) $uname (ID $uid)"
                        i=$((i + 1))
                    done
                    choice=$(ask "Номер группы" "1")
                fi

                [ "$choice" = "0" ] && continue
                if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#groups[@]}" ]; then
                    echo "Неверный номер."
                    continue
                fi

                line="${groups[$((choice - 1))]}"
                user_id="${line%%$'\t'*}"
                group="${line#*$'\t'}"
                if [ -n "$user_id" ]; then
                    break
                fi
                echo "Не удалось выбрать группу."
                ;;
            3)
                group_delete
                [ "$TUI_ACTIVE" -eq 1 ] && tui_pause
                mapfile -t groups < <(headscale_users_tsv)
                continue
                ;;
            0)
                [ "$was_logging" -eq 1 ] && enable_logging
                return 0
                ;;
            *)
                echo "Введите 1, 2, 3 или 0."
                ;;
        esac
    done

    [ "$TUI_ACTIVE" -eq 1 ] && tui_clear
    echo "Группа: $group (ID $user_id)"
    echo

    echo "=== 2. Тип устройства ==="
    local dev_choice dev_type
    dev_type=""
    while [ -z "$dev_type" ]; do
        if [ "$TUI_ACTIVE" -eq 1 ]; then
            tui_clear
            echo "=== 2. Тип устройства ==="
            echo "Куда подключаем нового клиента."
            echo
            tui_menu_reset
            tui_menu_add 1 "Роутер (Linux / OpenWrt)"
            tui_menu_add 2 "ПК (Windows / macOS / Linux)"
            tui_menu_add 3 "Телефон (Android / iPhone)"
            tui_menu_add 0 "Назад"
            tui_menu_choose dev_choice 1
        else
            echo "  1) Роутер (Linux / OpenWrt)"
            echo "  2) ПК (Windows / macOS / Linux)"
            echo "  3) Телефон (Android / iPhone)"
            echo "  0) Назад"
            dev_choice=$(ask "Выбор" "1")
        fi

        case "$dev_choice" in
            1) dev_type="router" ;;
            2) dev_type="pc" ;;
            3) dev_type="phone" ;;
            0)
                [ "$was_logging" -eq 1 ] && enable_logging
                return 0
                ;;
            *) echo "Введите 1, 2 или 3." ;;
        esac
    done

    router_move="no"
    if [ "$dev_type" = "router" ]; then
        local move_choice
        while :; do
            if [ "$TUI_ACTIVE" -eq 1 ]; then
                tui_clear
                echo "=== 2. Тип роутера ==="
                echo "Роутер уже подключён к другому Tailscale или Headscale?"
                echo
                tui_menu_reset
                tui_menu_add 1 "Нет, новый роутер"
                tui_menu_add 2 "Да, уже подключён"
                tui_menu_add 0 "Назад"
                tui_menu_choose move_choice 1
            else
                echo
                echo "Роутер уже подключён к другому Tailscale или Headscale?"
                echo "  1) Нет, новый роутер"
                echo "  2) Да, уже подключён"
                echo "  0) Назад"
                move_choice=$(ask "Выбор" "1")
            fi

            case "$move_choice" in
                1) router_move="no"; break ;;
                2) router_move="yes"; break ;;
                0)
                    [ "$was_logging" -eq 1 ] && enable_logging
                    return 0
                    ;;
                *) echo "Введите 1 или 2." ;;
            esac
        done
    fi

    if [ "$dev_type" = "phone" ]; then
        echo "=== 3. Телефон ==="
        hostname=$(ask "Имя телефона (для файла)" "phone")
    elif [ "$dev_type" = "pc" ]; then
        echo "=== 3. Ключ для клиента ==="
        echo "Ключ нужен для первичного подключения ПК к Headscale."
        hostname=$(ask "Имя ПК (hostname)" "computer")
    else
        echo "=== 3. Ключ для клиента ==="
        echo "Ключ нужен для первичного подключения роутера к Headscale."
        hostname=$(ask "Имя роутера (hostname)" "router-1")
    fi
    case "$hostname" in
        ""|*[!A-Za-z0-9.-]*)
            echo "Неверное имя."
            [ "$was_logging" -eq 1 ] && enable_logging
            return 1
            ;;
    esac

    if [ "$dev_type" = "phone" ]; then
        [ "$TUI_ACTIVE" -eq 1 ] && tui_clear
        echo "=== 4. Подключение телефона ==="
        echo "Мобильный клиент не принимает --authkey, поэтому вход"
        echo "выполняется в приложении, а устройство подтверждается"
        echo "на сервере."
        echo
        echo "1. Установи Tailscale (Google Play / App Store)."
        echo "2. Открой приложение → аккаунт →"
        echo "   Use a custom coordination server / Use an alternate server."
        echo "3. Укажи адрес:"
        echo
        echo "   $login"
        echo
        echo "4. Войди в аккаунт."
        echo "5. На сервере подтверди устройство:"
        echo "   headscale nodes list"
        echo "   headscale nodes register --user $user_id --key nodekey:..."
        echo "   В 0.29 может быть:"
        echo "   headscale auth register --auth-id ID --user $user_id"
        echo
        echo "Мобильные клиенты работают только по HTTPS."
        case "$login" in
            http://*)
                echo "Внимание: сейчас включён IP-режим без HTTPS —"
                echo "телефон к такому серверу не подключится."
                ;;
        esac

        safe_host=$(printf '%s' "$hostname" | tr -c 'A-Za-z0-9._-' '_')
        ts=$(date '+%Y-%m-%d_%H-%M-%S')
        file="/root/headscale-client-${safe_host}-${ts}.txt"
        {
            echo "Headscale: $login"
            echo "Группа:   $group (ID $user_id)"
            echo "Тип:      телефон (Android / iPhone)"
            echo "Клиент:   $hostname"
            echo
            echo "Подключение:"
            echo "1. Установить Tailscale."
            echo "2. Приложение → аккаунт → Use a custom coordination server."
            echo "3. Указать адрес: $login"
            echo "4. Войти в аккаунт."
            echo "5. Подтвердить устройство на сервере:"
            echo "   headscale nodes list"
            echo "   headscale nodes register --user $user_id --key nodekey:..."
            echo "   В 0.29: headscale auth register --auth-id ID --user $user_id"
            echo
            echo "Мобильные клиенты работают только по HTTPS."
        } > "$file"
        chmod 600 "$file"
        echo
        echo "Сохранено: $file"
        echo "Посмотреть позже: hs-install client-info"

        [ "$was_logging" -eq 1 ] && enable_logging
        return 0
    fi

    expiration=$(ask "Срок ключа" "87600h")

    raw=$(docker exec headscale headscale preauthkeys create \
        --user "$user_id" --reusable --expiration "$expiration" -o json 2>/dev/null || true)
    key=$(printf '%s' "$raw" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if isinstance(data, dict):
    print(data.get("key", ""))
elif isinstance(data, str):
    print(data)
' 2>/dev/null || true)
    if [ -z "$key" ]; then
        key=$(printf '%s' "$raw" | grep -oE 'hskey-auth-[A-Za-z0-9_-]+|[A-Fa-f0-9]{40,}' | head -n1 || true)
    fi

    if [ -z "$key" ]; then
        echo "Не удалось создать ключ."
        [ "$was_logging" -eq 1 ] && enable_logging
        return 1
    fi

    local cmd cmd_full_ps cmd_full_cmd

    if [ "$dev_type" = "pc" ]; then
        cmd="tailscale up --login-server=${login} --authkey=${key} --hostname=${hostname} --accept-dns=false"
        cmd_full_ps="& \"C:\\Program Files\\Tailscale\\tailscale.exe\" up --login-server=${login} --authkey=${key} --hostname=${hostname} --accept-dns=false"
        cmd_full_cmd="\"C:\\Program Files\\Tailscale\\tailscale.exe\" up --login-server=${login} --authkey=${key} --hostname=${hostname} --accept-dns=false"

        echo "Ключ: $key"
        echo
        echo "=== 4. Команда для ПК ==="
        echo "PowerShell или CMD от администратора:"
        echo
        echo "$cmd"
        echo
        echo "Если tailscale не найден в PATH:"
        echo
        echo "PowerShell:"
        echo "$cmd_full_ps"
        echo
        echo "CMD:"
        echo "$cmd_full_cmd"
        echo
        echo "Флаги:"
        echo "  --login-server  адрес Headscale"
        echo "  --authkey       ключ для подключения"
        echo "  --hostname      имя ПК в сети"
        echo "  --accept-dns    не перетирать DNS ПК"
        echo
        echo "С ключом --authkey Tailscale ничего не печатает."
        echo "Проверка: tailscale status"
        echo
        echo "Если ПК уже был подключён к другому tailnet:"
        echo "  добавьте --force-reauth"
        echo
        echo "Важно: --netfilter-mode=off и --reset на Windows не нужны."
    else
        if [ "$router_move" = "yes" ]; then
            cmd="tailscale up --login-server=${login} --authkey=${key} --hostname=${hostname} --accept-dns=false --netfilter-mode=off --force-reauth --accept-risk=lose-ssh"
        else
            cmd="tailscale up --login-server=${login} --authkey=${key} --hostname=${hostname} --accept-dns=false --netfilter-mode=off --reset"
        fi

        echo "Ключ: $key"
        echo
        echo "=== 4. Команда для роутера ==="
        if [ "$router_move" = "yes" ]; then
            echo "Роутер уже подключён к другому Tailscale или Headscale."
            echo "Выполнить на роутере под root:"
            echo
            echo "$cmd"
            echo
            echo "Флаги:"
            echo "  --login-server      адрес Headscale"
            echo "  --authkey           ключ для подключения"
            echo "  --hostname          имя роутера в сети"
            echo "  --accept-dns        не перетирать DNS роутера"
            echo "  --netfilter-mode    не ставить firewall-правила Tailscale"
            echo "  --force-reauth      перелогиниться на новый сервер"
            echo "  --accept-risk=lose-ssh"
            echo "                      подтвердить обрыв SSH через Tailscale"
            echo
            echo "SSH поверх старого Tailscale оборвётся, IP изменится."
            echo "Если доступ только через Tailscale, запусти в фоне:"
            echo
            echo "  nohup sh -c 'sleep 5; $cmd' >/tmp/tailscale-switch.log 2>&1 &"
            echo
            echo "После переключения проверь: headscale nodes list"
        else
            echo "Выполнить на роутере под root:"
            echo
            echo "$cmd"
            echo
            echo "Флаги:"
            echo "  --login-server    адрес Headscale"
            echo "  --authkey         ключ для подключения"
            echo "  --hostname        имя роутера в сети"
            echo "  --accept-dns      не перетирать DNS роутера"
            echo "  --netfilter-mode  не ставить firewall-правила Tailscale"
            echo "  --reset           сбросить старое состояние клиента"
        fi
        echo
        echo "С ключом --authkey Tailscale ничего не печатает."
        echo "Проверка: tailscale status"
    fi

    safe_host=$(printf '%s' "$hostname" | tr -c 'A-Za-z0-9._-' '_')
    ts=$(date '+%Y-%m-%d_%H-%M-%S')
    file="/root/headscale-client-${safe_host}-${ts}.txt"
    if [ "$dev_type" = "pc" ]; then
        {
            echo "Headscale: $login"
            echo "Группа:   $group (ID $user_id)"
            echo "Тип:      ПК (Windows/macOS/Linux)"
            echo "Клиент:   $hostname"
            echo "Ключ:     $key"
            echo "Срок:     $expiration"
            echo
            echo "Команда в PowerShell или CMD от администратора:"
            echo "$cmd"
            echo
            echo "Если tailscale не найден в PATH:"
            echo "  PowerShell: $cmd_full_ps"
            echo "  CMD:        $cmd_full_cmd"
            echo
            echo "С ключом --authkey Tailscale ничего не печатает."
            echo "Проверка: tailscale status"
            echo
            echo "Если ПК уже подключён к другому tailnet, добавьте --force-reauth."
            echo "На Windows не используйте --netfilter-mode и --reset."
        } > "$file"
    else
        {
            echo "Headscale: $login"
            echo "Группа:   $group (ID $user_id)"
            if [ "$router_move" = "yes" ]; then
                echo "Тип:      роутер (переезд с другого Tailscale/Headscale)"
            else
                echo "Тип:      роутер (новый)"
            fi
            echo "Клиент:   $hostname"
            echo "Ключ:     $key"
            echo "Срок:     $expiration"
            echo
            echo "Команда на роутере:"
            echo "$cmd"
            echo
            if [ "$router_move" = "yes" ]; then
                echo "SSH поверх старого Tailscale оборвётся, IP изменится."
                echo "Если доступ только через Tailscale:"
                echo "  nohup sh -c 'sleep 5; $cmd' >/tmp/tailscale-switch.log 2>&1 &"
                echo
                echo "После переключения: headscale nodes list"
                echo
            fi
            echo "С ключом --authkey Tailscale ничего не печатает."
            echo "Проверка: tailscale status"
        } > "$file"
    fi
    chmod 600 "$file"
    echo
    echo "Сохранено: $file"
    echo "Посмотреть позже: hs-install client-info"

    case "$login" in
        http://*)
            echo "Внимание: IP-режим работает без HTTPS. Часть клиентов может его не принять."
            ;;
    esac

    [ "$was_logging" -eq 1 ] && enable_logging
    return 0
}

headscale_user_node_count() {
    local uid="$1"
    docker exec headscale headscale nodes list -o json 2>/dev/null | python3 -c '
import json, sys
uid = int(sys.argv[1])
try:
    data = json.load(sys.stdin)
except Exception:
    data = []
nodes = data if isinstance(data, list) else (data or {}).get("nodes", [])
print(sum(1 for n in nodes if (n.get("user") or {}).get("id") == uid))
' "$uid" 2>/dev/null || echo 0
}

headscale_user_nodes() {
    local uid="$1"
    docker exec headscale headscale nodes list -o json 2>/dev/null | python3 -c '
import json, sys
uid = int(sys.argv[1])
try:
    data = json.load(sys.stdin)
except Exception:
    data = []
nodes = data if isinstance(data, list) else (data or {}).get("nodes", [])
for n in nodes:
    if (n.get("user") or {}).get("id") != uid:
        continue
    name = str(n.get("name") or "")
    given = str(n.get("given_name") or "")
    label = name
    if given and given != name:
        label += " (" + given + ")"
    print("  " + str(n.get("id", "")) + ") " + label)
' "$uid" 2>/dev/null || true
}

headscale_user_node_ids() {
    local uid="$1"
    docker exec headscale headscale nodes list -o json 2>/dev/null | python3 -c '
import json, sys
uid = int(sys.argv[1])
try:
    data = json.load(sys.stdin)
except Exception:
    data = []
nodes = data if isinstance(data, list) else (data or {}).get("nodes", [])
ids = [str(n.get("id")) for n in nodes
       if (n.get("user") or {}).get("id") == uid and n.get("id") is not None]
print(" ".join(ids))
' "$uid" 2>/dev/null || true
}

group_delete() {
    is_root || die "run as root"

    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" != "true" ]; then
        echo "Headscale не запущен."
        return 1
    fi

    local was_logging="$LOGGING_ENABLED"
    disable_logging
    [ "$TUI_ACTIVE" -eq 1 ] && tui_clear
    prune_client_files

    local groups=() line uid uname choice i nodes_count typed typed_name nid ids failed
    mapfile -t groups < <(headscale_users_tsv)
    if [ "${#groups[@]}" -eq 0 ]; then
        echo "Групп нет."
        [ "$was_logging" -eq 1 ] && enable_logging
        return 0
    fi

    while :; do
        if [ "$TUI_ACTIVE" -eq 1 ]; then
            tui_clear
            echo "=== Удалить группу (user) ==="
            echo "Headscale не удаляет группу, пока в ней есть узлы."
            echo
            tui_menu_reset
            i=1
            for line in "${groups[@]}"; do
                uid="${line%%$'\t'*}"
                uname="${line#*$'\t'}"
                nodes_count=$(headscale_user_node_count "$uid")
                tui_menu_add "$i" "$uname (ID $uid, узлов $nodes_count)"
                i=$((i + 1))
            done
            tui_menu_add 0 "Назад"
            tui_menu_choose choice 1
        else
            echo "=== Удалить группу (user) ==="
            echo "Headscale не удаляет группу, пока в ней есть узлы."
            echo
            i=1
            for line in "${groups[@]}"; do
                uid="${line%%$'\t'*}"
                uname="${line#*$'\t'}"
                nodes_count=$(headscale_user_node_count "$uid")
                echo "  $i) $uname (ID $uid, узлов $nodes_count)"
                i=$((i + 1))
            done
            echo "  0) Назад"
            choice=$(ask "Номер группы" "1")
        fi

        if [ "$choice" = "0" ]; then
            [ "$was_logging" -eq 1 ] && enable_logging
            return 0
        fi
        if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#groups[@]}" ]; then
            echo "Неверный номер."
            continue
        fi

        line="${groups[$((choice - 1))]}"
        uid="${line%%$'\t'*}"
        uname="${line#*$'\t'}"
        break
    done

    [ "$TUI_ACTIVE" -eq 1 ] && tui_clear
    nodes_count=$(headscale_user_node_count "$uid")
    echo "Группа: $uname (ID $uid)"
    echo "Узлов:  $nodes_count"
    echo

    typed=0
    if [ "$nodes_count" -gt 0 ] 2>/dev/null; then
        echo "В группе есть узлы. Headscale не удалит её, пока они есть."
        echo "Можно удалить группу вместе со всеми узлами."
        echo "Узлы и их ключи будут удалены безвозвратно:"
        echo
        headscale_user_nodes "$uid"
        echo
        echo "Введи имя группы для подтверждения:"
        typed_name=$(ask "Имя группы" "")
        if [ "$ASSUME_YES" -ne 1 ] && [ "$typed_name" != "$uname" ]; then
            echo "Отменено."
            [ "$was_logging" -eq 1 ] && enable_logging
            return 0
        fi
        typed=1

        ids=$(headscale_user_node_ids "$uid")
        if [ -z "$ids" ]; then
            echo "Не удалось получить список узлов."
            [ "$was_logging" -eq 1 ] && enable_logging
            return 1
        fi

        failed=0
        for nid in $ids; do
            echo "Удаляю узел ID $nid..."
            if docker exec headscale headscale nodes delete -i "$nid" --force >/dev/null 2>&1; then
                echo "  удалён"
            else
                echo "  ошибка"
                failed=1
            fi
        done

        if [ "$failed" -ne 0 ]; then
            echo "Не все узлы удалены. Группа оставлена."
            [ "$was_logging" -eq 1 ] && enable_logging
            return 1
        fi
        echo
    fi

    if [ "$typed" -eq 0 ]; then
        echo "Удаление группы необратимо."
        if ! confirm "Удалить группу $uname?" "N"; then
            [ "$was_logging" -eq 1 ] && enable_logging
            return 0
        fi
    fi

    if docker exec headscale headscale users destroy --identifier "$uid" --force >/dev/null 2>&1; then
        echo "Группа $uname удалена."
        [ "$was_logging" -eq 1 ] && enable_logging
        return 0
    fi

    echo "Не удалось удалить группу $uname."
    [ "$was_logging" -eq 1 ] && enable_logging
    return 1
}

client_info() {
    is_root || die "run as root"

    local was_logging="$LOGGING_ENABLED"
    disable_logging
    [ "$TUI_ACTIVE" -eq 1 ] && tui_clear
    prune_client_files

    local files=() f choice i
    shopt -s nullglob
    files=(/root/headscale-client-*.txt)
    shopt -u nullglob

    if [ "${#files[@]}" -eq 0 ]; then
        echo "Сохранённых клиентов нет."
        echo "Создать: hs-install client-setup"
        [ "$was_logging" -eq 1 ] && enable_logging
        return 0
    fi

    if [ "${#files[@]}" -gt 1 ]; then
        if [ ! -t 0 ]; then
            echo "Сохранённые клиенты:"
            for f in "${files[@]}"; do
                echo "  $f"
            done
            echo "Для просмотра: cat <файл>"
            [ "$was_logging" -eq 1 ] && enable_logging
            return 0
        fi

        if [ "$TUI_ACTIVE" -eq 1 ]; then
            tui_menu_reset
            i=1
            for f in "${files[@]}"; do
                tui_menu_add "$i" "$(basename "$f")"
                i=$((i + 1))
            done
            tui_menu_add 0 "Назад"
            tui_menu_footer "Сохранённые ключи и команды"
            tui_menu_choose choice 1
            if [ "$choice" = "0" ]; then
                [ "$was_logging" -eq 1 ] && enable_logging
                return 0
            fi
            f="${files[$((choice - 1))]}"
        else
            echo "Сохранённые клиенты:"
            i=1
            for f in "${files[@]}"; do
                echo "  $i) $(basename "$f")"
                i=$((i + 1))
            done
            choice=$(ask "Номер клиента" "1")
            if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#files[@]}" ]; then
                echo "Неверный номер."
                [ "$was_logging" -eq 1 ] && enable_logging
                return 1
            fi
            f="${files[$((choice - 1))]}"
        fi
    else
        f="${files[0]}"
    fi

    echo
    echo "=== $(basename "$f") ==="
    cat "$f"
    echo
    echo "Файл: $f"
    echo "Если файл потерян, ключ восстановить нельзя — создай новый через client-setup."
    [ "$was_logging" -eq 1 ] && enable_logging
    return 0
}

print_commands_help() {
    is_root || die "run as root"

    local was_logging="$LOGGING_ENABLED"
    disable_logging
    [ "$TUI_ACTIVE" -eq 1 ] && tui_clear

    local memo="/root/headscale-commands.txt"
    cat > "$memo" <<'EOF'
ПАМЯТКА: КОМАНДЫ HEADSCALE НА СЕРВЕРЕ
=====================================

В Docker-установке команды выполняются через обёртку:
  headscale nodes list

Установщик создаёт /usr/local/bin/headscale, которая выполняет:
  docker exec -it headscale headscale ...

Если обёртки нет:
  docker exec -it headscale headscale nodes list

ID устройства и группы смотри в:
  headscale nodes list
  headscale users list

УСТРОЙСТВА
  headscale nodes list
      Список устройств: ID, имя, IP, online, последняя активность.

  headscale nodes list -o json
      То же в JSON — удобно для скриптов.

  headscale nodes rename НОВОЕ_ИМЯ -i ID
      Переименовать устройство.

  headscale nodes delete -i ID
      Удалить устройство из Headscale.

  headscale nodes expire -i ID
      Разлогинить устройство, потребуется повторная авторизация.

  headscale nodes expire -i ID -d
      Отключить истечение ключа (устройство никогда не истекает).

  headscale nodes list-routes
      Показать маршруты, которые анонсируют устройства.

  headscale nodes approve-routes -i ID -r 192.168.1.0/24
      Одобрить маршрут для устройства.

ГРУППЫ (users)
  headscale users list
      Список групп.

  headscale users create routers
      Создать группу routers.

  headscale users destroy --name routers
      Удалить группу. Осторожно: вместе с ней удалятся её ключи.

КЛЮЧИ ДЛЯ КЛИЕНТОВ
  headscale preauthkeys create --user ID --reusable --expiration 87600h
      Создать переиспользуемый ключ на 10 лет для группы ID.

  headscale preauthkeys list
      Список ключей.

  headscale preauthkeys expire --id ID
      Просрочить ключ.

  headscale preauthkeys delete --id ID
      Удалить ключ.

API-КЛЮЧИ (Headplane, скрипты)
  headscale apikeys create --expiration 999d
      Создать API-ключ. Показывается только один раз.

  headscale apikeys list
      Список API-ключей.

ПРОЧЕЕ
  headscale version
      Версия Headscale.

  headscale nodes list -o json | jq .
      Просмотр списка устройств через jq.

ПОДКЛЮЧЕНИЕ ПК (Windows / macOS / Linux)
  1. Установи Tailscale.
  2. Открой PowerShell или CMD от администратора.
  3. PowerShell или CMD от администратора:
     tailscale up --login-server=https://ДОМЕН --authkey=КЛЮЧ \
       --hostname=ИМЯ --accept-dns=false
     С --authkey Tailscale ничего не печатает.
     Проверка: tailscale status
     На Windows --netfilter-mode и --reset не нужны.
     Если ПК уже был подключён к другому tailnet, добавь --force-reauth.
  4. На сервере проверь:
     headscale nodes list
     Устройство должно стать online.

ПОДКЛЮЧЕНИЕ ANDROID
  1. Установи Tailscale из Google Play.
  2. Открой приложение → Settings (шестерёнка) → Accounts.
  3. В правом верхнем углу (⋮) выбери
     "Use an alternate server" / "Use custom coordination server".
  4. Введи https://ДОМЕН
     (мобильные клиенты требуют HTTPS, IP-режим им не подходит).
  5. Войди; браузер покажет команду для сервера.
  6. На сервере выполни:
     headscale nodes list
     headscale nodes register --user ID --key nodekey:...
     или в 0.29:
     headscale auth register --auth-id ID --user USER_ID
  7. Вернись в приложение и нажми Connect.

ПОДКЛЮЧЕНИЕ IPHONE / IPAD
  1. Установи Tailscale.
  2. Открой приложение → иконка аккаунта → Log in.
  3. В верхнем меню выбери "Use custom coordination server".
  4. Введи https://ДОМЕН и войди.
  5. Подтверди устройство на сервере так же, как для Android.

ПОДКЛЮЧЕНИЕ macOS / WINDOWS через GUI
  1. Tailscale → Settings → Accounts.
  2. Укажи Custom coordination server: https://ДОМЕН.
  3. Войди и подтверди устройство на сервере.
  Для автоматической регистрации удобнее CLI с --authkey.

ПОДКЛЮЧЕНИЕ РОУТЕРА
  tailscale up \
    --login-server=https://ДОМЕН \
    --authkey=КЛЮЧ \
    --hostname=ИМЯ \
    --accept-dns=false \
    --netfilter-mode=off \
    --reset
  С --authkey Tailscale ничего не печатает.
  Проверка: tailscale status

  СМЕНА HOSTNAME
    Hostname меняется только на самом устройстве:
      tailscale set --hostname=НОВОЕ_ИМЯ
    На старых клиентах:
      tailscale up --hostname=НОВОЕ_ИМЯ
    На Linux/OpenWrt выполнять под root.
    Сервер Headscale Hostname изменить не может.

  СМЕНА NAME
    Name меняется только на сервере:
      headscale nodes rename НОВОЕ_ИМЯ -i ID
    Hostname, ID и IP при этом не меняются.

  Если узел уже был зарегистрирован, --hostname меняет только
  Hostname, а Name остаётся старым. Чтобы совпадали оба имени,
  выполни обе команды. Или удали узел и подключи заново.

ПЕРЕЕЗД С ОФИЦИАЛЬНОГО TAILSCALE НА HEADSCALE
  1. Создай группу и ключ:
       hs-install client-setup
  2. Убедись, что знаешь, как вернуться к роутеру,
     если SSH идёт через Tailscale и оборвётся.
  3. Если доступ только через Tailscale, запусти в фоне:
       nohup sh -c '
         sleep 5
         tailscale up \
           --login-server=https://ДОМЕН \
           --authkey=КЛЮЧ \
           --hostname=ИМЯ \
           --accept-dns=false \
           --netfilter-mode=off \
           --force-reauth \
           --accept-risk=lose-ssh
       ' >/tmp/tailscale-switch.log 2>&1 &
     Если есть LAN/публичный IP/OWRT Hub — можно выполнить сразу:
       tailscale up \
         --login-server=https://ДОМЕН \
         --authkey=КЛЮЧ \
         --hostname=ИМЯ \
         --accept-dns=false \
         --netfilter-mode=off \
         --force-reauth \
         --accept-risk=lose-ssh
  4. После переключения проверь на сервере:
       headscale nodes list
     Роутер получит новый IP в Headscale.
  5. Если роутер не переключился, повтори с --reset:
       tailscale up ... --force-reauth --reset --accept-risk=lose-ssh

  --force-reauth   принудительно перелогиниться на новый сервер
  --accept-risk=lose-ssh
                   подтвердить, что SSH через Tailscale оборвётся
  --reset          полный сброс состояния клиента (запасной вариант)

  На ПК:
    --accept-risk=lose-ssh можно убрать;
    --netfilter-mode=off только для Linux.
  На Android/iOS:
    Tailscale → Accounts → Use an alternate/custom server,
    указать https://ДОМЕН и войти заново.

ПРИМЕЧАНИЕ
  Для команд, которые спрашивают подтверждение, можно добавить --force.
EOF
    chmod 600 "$memo"
    cat "$memo"
    echo
    echo "Файл: $memo"

    [ "$was_logging" -eq 1 ] && enable_logging
    return 0
}

cmd_headplane_info() {
    is_root || die "run as root"

    local was_logging="$LOGGING_ENABLED" url login pass status
    disable_logging

    if [ -r /root/headplane-credentials.txt ]; then
        url=$(sed -n 's/^URL:[[:space:]]*//p' /root/headplane-credentials.txt | head -n1)
        login=$(sed -n 's/^Login:[[:space:]]*//p' /root/headplane-credentials.txt | head -n1)
        pass=$(sed -n 's/^Password:[[:space:]]*//p' /root/headplane-credentials.txt | head -n1)
        if [ -z "$pass" ]; then
            pass=$(sed -n 's/^[[:space:]]*admin:[[:space:]]*//p' /root/headplane-credentials.txt | head -n1)
        fi
    fi

    if [ -z "$url" ]; then
        if [ -n "$INSTALL_URL" ]; then
            url="${INSTALL_URL%/}/admin/"
        else
            url="—"
        fi
    fi
    [ -n "$login" ] || login="admin"
    [ -n "$pass" ] || pass="не найден"

    if [ "$(docker inspect -f '{{.State.Running}}' headplane 2>/dev/null || echo false)" = "true" ]; then
        status="${C_GREEN}running${C_RESET}"
    else
        status="${C_RED}stopped / не установлен${C_RESET}"
    fi

    if tui_interactive; then
        tui_clear
        tui_status_card "${C_GREEN}${C_BOLD}HEADPLANE${C_RESET}" \
            "Статус" "$status" \
            "URL" "$url" \
            "Логин" "$login" \
            "Пароль" "$pass"
        tui_pause
    else
        echo "Headplane:"
        echo "  Статус:  $status"
        echo "  URL:     $url"
        echo "  Логин:   $login"
        echo "  Пароль:  $pass"
    fi

    if [ "$was_logging" -eq 1 ]; then
        enable_logging
    fi
}

cmd_status() {
    is_root || die "run as root"
    prune_client_files
    echo "========================================"
    echo " Headscale"
    echo "========================================"
    if [ -n "$INSTALL_MODE" ]; then
        echo " Режим:     $INSTALL_MODE"
        echo " Адрес:     $INSTALL_URL"
        echo " Версия:    $INSTALL_VERSION"
        echo " Клиенты:   $(headscale_nodes_summary)"
    else
        echo " Статус:    не установлен"
        return 0
    fi

    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" = "true" ]; then
        echo " Контейнер: running"
        echo " Headscale: $(docker exec headscale headscale version 2>/dev/null | head -n1 || echo unknown)"
    else
        echo " Контейнер: stopped/missing"
    fi

    if [ -f "$CONFIG_DIR/config.yaml" ]; then
        echo " server_url: $(grep -E '^server_url:' "$CONFIG_DIR/config.yaml" | head -n1 | cut -d: -f2- | tr -d ' \"')"
    fi

    echo " nginx:     $(systemctl is-active nginx 2>/dev/null || echo unknown)"
    if [ -n "$INSTALL_DOMAIN" ] && [ -f "/etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem" ]; then
        echo " Сертификат: $(openssl x509 -in "/etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem" -noout -enddate 2>/dev/null | cut -d= -f2-)"
    fi

    if [ "$(docker inspect -f '{{.State.Running}}' headplane 2>/dev/null || echo false)" = "true" ]; then
        echo " Headplane: running"
    else
        echo " Headplane: не установлен"
    fi

    if [ -x "$BACKUP_TOOL" ]; then
        echo " backup:    установлен"
        if systemctl is-active --quiet headscale-backup.timer 2>/dev/null; then
            echo " Расписание: $(systemctl show headscale-backup.timer -p NextElapseUSecRealtime --value 2>/dev/null || echo active)"
        fi
    else
        echo " backup:    не установлен"
    fi
}

uninstall_containers() {
    echo "Будут удалены контейнеры headscale и headplane, nginx-сайт и basic auth."
    echo "Данные $CONFIG_DIR и $DATA_DIR, сертификат и бэкапы сохранятся."
    confirm "Удалить контейнеры?" "N" || return 0

    docker rm -f headscale headplane >/dev/null 2>&1 || true
    rm -f "$NGINX_LINK" "$NGINX_SITE" "$HTPASSWD"
    nginx -t >/dev/null 2>&1 && systemctl reload nginx || true

    echo "Контейнеры и nginx-сайт удалены. Данные сохранены."
}

uninstall_everything() {
    local include_backups="$1"

    echo "Будут удалены:"
    echo "  контейнеры headscale и headplane"
    echo "  nginx-сайт, basic auth и $WEBROOT"
    echo "  $CONFIG_DIR и $DATA_DIR"
    echo "  $HEADPLANE_DIR и $HEADPLANE_DATA"
    echo "  $STATE_FILE"
    echo "  /root/headplane-credentials.txt"
    echo "  /root/headscale-client-*.txt и памятка команд"
    echo "  /usr/local/bin/headscale (обёртка CLI)"
    echo "  backup-скрипт, конфиг, таймер и сервис"
    echo "  таймер очистки клиентских файлов"
    echo "  сертификат ${INSTALL_DOMAIN:-<домен>}"
    echo "  логи установщика и бэкапа"
    if [ "$include_backups" -eq 1 ]; then
        echo "  $BACKUP_DIR (все архивы)"
    else
        echo "  $BACKUP_DIR сохранится"
    fi
    echo
    echo "Пакеты nginx, docker и certbot не удаляются."
    echo "Введи DELETE для подтверждения:"
    local answer
    read -r answer || answer=""
    [ "$answer" = "DELETE" ] || { echo "Отменено."; return 0; }

    docker rm -f headscale headplane >/dev/null 2>&1 || true
    rm -f "$NGINX_LINK" "$NGINX_SITE" "$HTPASSWD"
    nginx -t >/dev/null 2>&1 && systemctl reload nginx || true

    if [ -n "$INSTALL_DOMAIN" ] && [ -d "/etc/letsencrypt/live/$INSTALL_DOMAIN" ]; then
        if command -v certbot >/dev/null 2>&1; then
            certbot delete --cert-name "$INSTALL_DOMAIN" --non-interactive >/dev/null 2>&1 || true
        fi
    fi

    systemctl disable --now headscale-backup.timer >/dev/null 2>&1 || true
    systemctl disable --now headscale-client-prune.timer >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/headscale-backup.timer \
        /etc/systemd/system/headscale-backup.service \
        "$PRUNE_TIMER" "$PRUNE_SERVICE" "$PRUNE_BIN"
    systemctl daemon-reload 2>/dev/null || true

    rm -rf "$CONFIG_DIR" "$DATA_DIR" "$HEADPLANE_DIR" "$HEADPLANE_DATA" "$WEBROOT"
    rm -f "$STATE_FILE"
    rm -f /root/headplane-credentials.txt
    rm -f /root/headscale-client-*.txt /root/headscale-commands.txt
    rm -f "$HEADSCALE_CLI"
    rm -f "$BACKUP_TOOL" "$SHORT_BACKUP" "$BACKUP_CONFIG"
    rm -f /etc/headscale-backup.telegram
    rm -f /var/log/headscale-install.log /var/log/headscale-backup.log

    if [ "$include_backups" -eq 1 ]; then
        rm -rf "$BACKUP_DIR"
    fi

    rm -f "$INSTALLER_PATH" "$INSTALLER_SHORT"

    echo "Удалено."
    exit 0
}

uninstall_menu() {
    if ! tui_interactive; then
        while :; do
            echo
            echo "========================================"
            echo " Удаление установки"
            echo "========================================"
            echo "  1) Всё полностью (включая бэкапы)"
            echo "  2) Всё, кроме бэкапов"
            echo "  3) Только контейнеры (данные сохранить)"
            echo "  0) Назад"
            read -r -p "Выбор: " choice
            case "$choice" in
                1) uninstall_everything 1 ;;
                2) uninstall_everything 0 ;;
                3) uninstall_containers ;;
                0) return 0 ;;
                *) echo "Введите 1–3 или 0." ;;
            esac
        done
    fi

    disable_logging
    local choice
    while :; do
        tui_clear
        tui_status_card "${C_RED}${C_BOLD}УДАЛЕНИЕ${C_RESET}" \
            "Headscale" "${INSTALL_MODE:-не установлен} · ${INSTALL_VERSION:-—}" \
            "Данные" "$CONFIG_DIR, $DATA_DIR" \
            "Бэкапы" "$BACKUP_DIR"
        tui_menu_reset
        tui_menu_add 1 "Удалить всё полностью (включая бэкапы)" danger
        tui_menu_add 2 "Удалить всё, кроме бэкапов" danger
        tui_menu_add 3 "Только контейнеры (данные сохранить)"
        tui_menu_add 0 "Назад"
        tui_menu_footer "Пароли, ключи, сертификат и бэкапы тоже удаляются"
        tui_menu_choose choice 1

        case "$choice" in
            1) uninstall_everything 1 ;;
            2) uninstall_everything 0 ;;
            3)
                uninstall_containers
                tui_pause
                ;;
            0) return 0 ;;
        esac
    done
}

cmd_uninstall() {
    is_root || die "run as root"

    case "${1:-}" in
        "") uninstall_menu ;;
        --containers|containers) uninstall_containers ;;
        --all|all) uninstall_everything 0 ;;
        --purge|purge) uninstall_everything 1 ;;
        *) usage; return 1 ;;
    esac
}

# ---------- TUI ----------
# UI helpers adapted from remnawave-backup-restore (MIT)
# Copyright (c) 2025 distillium
# https://github.com/distillium/remnawave-backup-restore

if [ -t 1 ] && [ "${TERM:-}" != "dumb" ] && [ -z "${NO_COLOR:-}" ]; then
    C_RESET=$'\e[0m'
    C_BOLD=$'\e[1m'
    C_DIM=$'\e[90m'
    C_GREEN=$'\e[32m'
    C_YELLOW=$'\e[33m'
    C_RED=$'\e[31m'
    C_CYAN=$'\e[36m'
    C_SEL=$'\e[48;5;22m\e[97m'
else
    C_RESET=""
    C_BOLD=""
    C_DIM=""
    C_GREEN=""
    C_YELLOW=""
    C_RED=""
    C_CYAN=""
    C_SEL=""
fi

tui_interactive() {
    [ "${TUI_ACTIVE:-0}" -eq 1 ]
}

tui_clear() {
    printf '\033[H\033[2J'
}

tui_cleanup() {
    printf '\033[?25h'
}

tui_strip() {
    sed $'s/\x1b\\[[0-9;]*m//g' <<< "$1"
}

tui_status_card() {
    local LC_ALL=C.UTF-8
    local title="$1"
    shift
    local title_plain lw=0 vw=0 i j label plain inner cols hr="" pad

    title_plain=$(tui_strip "$title")
    for ((i = 1; i <= $#; i += 2)); do
        j=$((i + 1))
        label="${!i}"
        plain=$(tui_strip "${!j}")
        (( ${#label} > lw )) && lw=${#label}
        (( ${#plain} > vw )) && vw=${#plain}
    done

    inner=$((lw + 3 + vw))
    (( ${#title_plain} > inner )) && inner=${#title_plain}
    cols=$(tput cols 2>/dev/null || echo 80)

    if (( inner + 6 > cols )); then
        printf '  %s\n' "$title"
        for ((i = 1; i <= $#; i += 2)); do
            j=$((i + 1))
            printf '  %s%s\n' "${!i}" "${!j}"
        done
        return 0
    fi

    for ((i = 0; i < inner + 4; i++)); do
        hr+="─"
    done

    printf '%s╭%s╮%s\n' "$C_GREEN" "$hr" "$C_RESET"
    printf '%s│%s  %s%s%*s%s│%s\n' \
        "$C_GREEN" "$C_RESET" "$title" "$C_RESET" \
        "$((inner - ${#title_plain} + 2))" "" "$C_GREEN" "$C_RESET"
    printf '%s├%s┤%s\n' "$C_GREEN" "$hr" "$C_RESET"

    for ((i = 1; i <= $#; i += 2)); do
        j=$((i + 1))
        label="${!i}"
        plain=$(tui_strip "${!j}")
        pad=$((inner - lw - 3 - ${#plain} + 2))
        printf '%s│%s  %s%s%s%*s%s%s%*s%s│%s\n' \
            "$C_GREEN" "$C_RESET" "$C_DIM" "$label" "$C_RESET" \
            "$((lw - ${#label} + 3))" "" "${!j}" "$C_RESET" \
            "$pad" "" "$C_GREEN" "$C_RESET"
    done

    printf '%s╰%s╯%s\n' "$C_GREEN" "$hr" "$C_RESET"
}

_TUI_KEYS=()
_TUI_LABELS=()
_TUI_STYLES=()
_TUI_FOOTER=()
_TUI_TYPED=""
_TUI_WARN=""
_TUI_KW=1
_TUI_DRAWN=0
_TUI_WINDOWED=0

tui_menu_reset() {
    _TUI_KEYS=()
    _TUI_LABELS=()
    _TUI_STYLES=()
    _TUI_FOOTER=()
}

tui_menu_add() {
    _TUI_KEYS+=("$1")
    _TUI_LABELS+=("$2")
    _TUI_STYLES+=("${3:-}")
}

tui_menu_gap() {
    _TUI_KEYS+=("")
    _TUI_LABELS+=("")
    _TUI_STYLES+=("gap")
}

tui_menu_footer() {
    _TUI_FOOTER+=("$1")
}

_tui_style() {
    case "$1" in
        primary) printf '%s' "${C_GREEN}${C_BOLD}" ;;
        warn)    printf '%s' "$C_YELLOW" ;;
        danger)  printf '%s' "$C_RED" ;;
        *)       printf '' ;;
    esac
}

_tui_draw() {
    local sel="$1" first="$2" last="$3" final="${4:-0}"
    local total="${#_TUI_KEYS[@]}" i st lines=0 f num hint hint_color cols fplain fwrapped
    cols=$(tput cols 2>/dev/null || echo 80)

    if (( first > 0 )); then
        printf '\r\e[2K   %s↑ выше%s\n' "$C_DIM" "$C_RESET"
        lines=$((lines + 1))
    elif (( last < total - 1 || _TUI_WINDOWED )); then
        printf '\r\e[2K\n'
        lines=$((lines + 1))
    fi

    for ((i = first; i <= last; i++)); do
        if [[ "${_TUI_STYLES[$i]}" == "gap" ]]; then
            printf '\r\e[2K\n'
            lines=$((lines + 1))
            continue
        fi
        st=$(_tui_style "${_TUI_STYLES[$i]}")
        num=$(printf '%*s' "$_TUI_KW" "${_TUI_KEYS[$i]}")
        if (( i == sel )); then
            printf '\r\e[2K %s▸%s %s%s %s. %s %s\n' \
                "${C_GREEN}${C_BOLD}" "$C_RESET" "$C_SEL" "$C_BOLD" \
                "$num" "${_TUI_LABELS[$i]}" "$C_RESET"
        else
            printf '\r\e[2K   %s %s. %s %s\n' \
                "$st" "$num" "${_TUI_LABELS[$i]}" "$C_RESET"
        fi
        lines=$((lines + 1))
    done

    if (( last < total - 1 )); then
        printf '\r\e[2K   %s↓ ниже%s\n' "$C_DIM" "$C_RESET"
        lines=$((lines + 1))
    elif (( _TUI_WINDOWED )); then
        printf '\r\e[2K\n'
        lines=$((lines + 1))
    fi

    if (( ! final )); then
        hint_color="$C_DIM"
        if [[ -n "$_TUI_WARN" ]]; then
            hint="Нет пункта: $_TUI_WARN"
            hint_color="$C_YELLOW"
        elif [[ -n "$_TUI_TYPED" ]]; then
            hint="Введено: $_TUI_TYPED · Enter — выбрать"
            hint_color="$C_GREEN"
        else
            hint="↑/↓ или номер пункта · Enter — выбрать"
        fi
        printf '\r\e[2K\n\r\e[2K   %s%s%s\n' "$hint_color" "$hint" "$C_RESET"
        lines=$((lines + 2))
        for f in "${_TUI_FOOTER[@]}"; do
            printf '\r\e[2K   %s%s%s\n' "$C_DIM" "$f" "$C_RESET"
            fplain=$(tui_strip "$f")
            fwrapped=$(( (${#fplain} + 4 + cols - 1) / cols ))
            (( fwrapped < 1 )) && fwrapped=1
            lines=$((lines + fwrapped))
        done
    fi

    _TUI_DRAWN=$lines
}

_tui_next() {
    local i="$1" dir="$2" n="${#_TUI_KEYS[@]}" step
    for ((step = 0; step < n; step++)); do
        i=$(( (i + dir + n) % n ))
        [[ "${_TUI_STYLES[$i]}" != "gap" ]] && { echo "$i"; return; }
    done
    echo "$1"
}

_tui_index_of() {
    local i
    for ((i = 0; i < ${#_TUI_KEYS[@]}; i++)); do
        if [[ "${_TUI_STYLES[$i]}" != "gap" && "${_TUI_KEYS[$i],,}" == "${1,,}" ]]; then
            echo "$i"
            return 0
        fi
    done
    return 1
}

_tui_has_prefix() {
    local k
    for k in "${_TUI_KEYS[@]}"; do
        if [[ -n "$k" && "${k,,}" != "${1,,}" && "${k,,}" == "${1,,}"* ]]; then
            return 0
        fi
    done
    return 1
}

tui_menu_choose() {
    local __var="$1" init="${2:-}" n="${#_TUI_KEYS[@]}" sel=0 i key rest
    _TUI_TYPED=""
    _TUI_WARN=""
    _TUI_KW=1

    for i in "${_TUI_KEYS[@]}"; do
        (( ${#i} > _TUI_KW )) && _TUI_KW=${#i}
    done

    if ! tui_interactive; then
        for ((i = 0; i < n; i++)); do
            [[ "${_TUI_STYLES[$i]}" == "gap" ]] && { echo ""; continue; }
            echo " $(_tui_style "${_TUI_STYLES[$i]}")$(printf '%*s' "$_TUI_KW" "${_TUI_KEYS[$i]}"). ${_TUI_LABELS[$i]}${C_RESET}"
        done
        echo ""
        read -r -p "> " key || key=""
        printf -v "$__var" '%s' "$key"
        return 0
    fi

    if [[ -n "$init" ]] && i=$(_tui_index_of "$init"); then
        sel=$i
    elif [[ "${_TUI_STYLES[0]:-}" == "gap" ]]; then
        sel=$(_tui_next 0 1)
    fi

    local rows max first last
    rows=$(tput lines 2>/dev/null || echo 24)
    max=$((rows - 15))
    (( max < 5 )) && max=5
    first=0
    last=$((n - 1))
    _TUI_WINDOWED=0
    (( n > max )) && _TUI_WINDOWED=1

    printf '\e[?25l'
    trap 'tui_cleanup; exit 130' INT TERM
    local drawn=0

    while :; do
        if (( n > max )); then
            (( sel < first )) && first=$sel
            (( sel > first + max - 1 )) && first=$((sel - max + 1))
            last=$((first + max - 1))
            (( last > n - 1 )) && last=$((n - 1))
        fi
        (( drawn > 0 )) && printf '\e[%dA' "$drawn"
        _tui_draw "$sel" "$first" "$last"
        drawn=$_TUI_DRAWN

        IFS= read -rsn1 key || key=""
        case "$key" in
            $'\e')
                rest=""
                IFS= read -rsn2 -t 0.05 rest || true
                case "$rest" in
                    '[A'|'OA')
                        if (( sel < 0 )); then sel=$(_tui_next "$n" -1); else sel=$(_tui_next "$sel" -1); fi
                        ;;
                    '[B'|'OB')
                        if (( sel < 0 )); then sel=$(_tui_next -1 1); else sel=$(_tui_next "$sel" 1); fi
                        ;;
                    '[H'|'OH') sel=$(_tui_next -1 1) ;;
                    '[F'|'OF') sel=$(_tui_next "$n" -1) ;;
                    '')
                        if i=$(_tui_index_of "0"); then sel=$i; break; fi
                        ;;
                    *) IFS= read -rsn5 -t 0.02 rest || true ;;
                esac
                _TUI_TYPED=""
                _TUI_WARN=""
                ;;
            k)
                if (( sel < 0 )); then sel=$(_tui_next "$n" -1); else sel=$(_tui_next "$sel" -1); fi
                _TUI_TYPED=""
                _TUI_WARN=""
                ;;
            j)
                if (( sel < 0 )); then sel=$(_tui_next -1 1); else sel=$(_tui_next "$sel" 1); fi
                _TUI_TYPED=""
                _TUI_WARN=""
                ;;
            q|Q)
                if i=$(_tui_index_of "0"); then sel=$i; break; fi
                ;;
            '')
                (( sel >= 0 )) && break
                ;;
            $'\x7f'|$'\b')
                _TUI_TYPED="${_TUI_TYPED%?}"
                _TUI_WARN=""
                if [[ -n "$_TUI_TYPED" ]] && i=$(_tui_index_of "$_TUI_TYPED"); then
                    sel=$i
                fi
                ;;
            *)
                _TUI_WARN=""
                local cand="${_TUI_TYPED}${key}"
                if i=$(_tui_index_of "$cand"); then
                    _TUI_TYPED="$cand"
                    sel=$i
                elif _tui_has_prefix "$cand"; then
                    _TUI_TYPED="$cand"
                else
                    _TUI_WARN="$cand"
                    _TUI_TYPED=""
                    sel=-1
                fi
                ;;
        esac
    done

    printf '\e[%dA' "$drawn"
    _tui_draw "$sel" "$first" "$last" 1
    printf '\e[J'
    printf '\e[?25h'
    trap - INT TERM
    printf -v "$__var" '%s' "${_TUI_KEYS[$sel]}"
    return 0
}

tui_pause() {
    printf '\n  %sEnter — продолжить...%s' "$C_DIM" "$C_RESET"
    read -r _ || true
}

headscale_nodes_summary() {
    local raw
    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" != "true" ]; then
        printf '%s' "—"
        return 0
    fi

    raw=$(docker exec headscale headscale nodes list -o json 2>/dev/null || true)
    printf '%s' "$raw" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("—")
    sys.exit(0)
nodes = data if isinstance(data, list) else (data or {}).get("nodes", [])
online = sum(1 for n in nodes if n.get("online"))
print(str(len(nodes)) + " · " + str(online) + " online")
' 2>/dev/null || printf '%s' "—"
}

tui_draw_status() {
    local title mode_val url_val clients_val cont_val nginx_val cert_val hp_val backup_val end

    title="${C_GREEN}${C_BOLD}HEADSCALE INSTALLER${C_RESET}  ${C_DIM}· v${SCRIPT_VERSION}${C_RESET}"

    if [ -z "$INSTALL_MODE" ]; then
        tui_status_card "$title" \
            "Статус" "${C_YELLOW}не установлен${C_RESET}"
        return 0
    fi

    mode_val="${C_BOLD}${INSTALL_MODE}${C_RESET} ${C_DIM}· ${INSTALL_VERSION:-—}${C_RESET}"
    url_val="${INSTALL_URL:-—}"

    clients_val=$(headscale_nodes_summary)
    if [ "$clients_val" = "—" ]; then
        clients_val="${C_DIM}—${C_RESET}"
    fi

    if [ "$(docker inspect -f '{{.State.Running}}' headscale 2>/dev/null || echo false)" = "true" ]; then
        cont_val="${C_GREEN}running${C_RESET}"
    else
        cont_val="${C_RED}stopped${C_RESET}"
    fi

    nginx_val=$(systemctl is-active nginx 2>/dev/null || echo unknown)
    if [ "$nginx_val" = "active" ]; then
        nginx_val="${C_GREEN}${nginx_val}${C_RESET}"
    else
        nginx_val="${C_RED}${nginx_val}${C_RESET}"
    fi

    if [ -n "$INSTALL_DOMAIN" ] && [ -f "/etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem" ]; then
        end=$(openssl x509 -in "/etc/letsencrypt/live/$INSTALL_DOMAIN/fullchain.pem" -noout -enddate 2>/dev/null | cut -d= -f2-)
        cert_val="до $(date -d "$end" '+%d.%m.%Y' 2>/dev/null || echo "$end")"
    else
        cert_val="${C_DIM}—${C_RESET}"
    fi

    if [ "$(docker inspect -f '{{.State.Running}}' headplane 2>/dev/null || echo false)" = "true" ]; then
        hp_val="${C_GREEN}running${C_RESET}"
    else
        hp_val="${C_DIM}не установлен${C_RESET}"
    fi

    if [ -x "$BACKUP_TOOL" ]; then
        if systemctl is-active --quiet headscale-backup.timer 2>/dev/null; then
            backup_val="${C_GREEN}установлен${C_RESET} ${C_DIM}· таймер${C_RESET}"
        else
            backup_val="${C_BOLD}установлен${C_RESET}"
        fi
    else
        backup_val="${C_DIM}не установлен${C_RESET}"
    fi

    tui_status_card "$title" \
        "Режим" "$mode_val" \
        "Адрес" "$url_val" \
        "Клиенты" "$clients_val" \
        "Контейнер" "$cont_val" \
        "nginx" "$nginx_val" \
        "Сертификат" "$cert_val" \
        "Headplane" "$hp_val" \
        "Backup" "$backup_val"
}

main_menu() {
    is_root || die "run as root"

    if ! tui_interactive; then
        main_menu_plain
        return 0
    fi

    local choice install_style
    while :; do
        prune_client_files
        tui_clear
        tui_draw_status

        install_style=""
        [ -z "$INSTALL_MODE" ] && install_style="primary"

        tui_menu_reset
        tui_menu_add 1 "Установить Headscale (новая база)" "$install_style"
        tui_menu_add 2 "Восстановить из архива"
        tui_menu_add 3 "Обновить Headscale"
        tui_menu_add 4 "Установить Headplane"
        tui_menu_add 5 "Показать доступ к Headplane"
        tui_menu_add 6 "Установить backup-скрипт"
        tui_menu_gap
        tui_menu_add 7 "Создать клиента (группа + ключ)"
        tui_menu_add 8 "Показать клиентов (ключи и команды)"
        tui_menu_add 9 "Памятка по командам"
        tui_menu_add 10 "Удалить установку" danger
        tui_menu_add 0 "Выход"
        tui_menu_footer "Быстрый запуск: hs-install доступен из любой точки системы"
        tui_menu_footer "Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/headscale-install.md"
        tui_menu_choose choice 1

        enable_logging
        case "$choice" in
            1) cmd_install ;;
            2) cmd_restore ;;
            3) cmd_upgrade ;;
            4) cmd_headplane ;;
            5)
                disable_logging
                cmd_headplane_info
                continue
                ;;
            6) cmd_backup_tool ;;
            7)
                disable_logging
                client_setup
                tui_pause
                continue
                ;;
            8)
                disable_logging
                client_info
                tui_pause
                continue
                ;;
            9)
                disable_logging
                print_commands_help
                tui_pause
                continue
                ;;
            10)
                disable_logging
                cmd_uninstall
                continue
                ;;
            0)
                disable_logging
                tui_cleanup
                exit 0
                ;;
        esac
        disable_logging
        tui_pause
    done
}

main_menu_plain() {
    is_root || die "run as root"
    enable_logging

    while :; do
        prune_client_files
        echo
        echo "========================================"
        echo " Headscale Installer"
        echo "========================================"
        if [ -n "$INSTALL_MODE" ]; then
            echo " Режим:     $INSTALL_MODE"
            echo " Адрес:     $INSTALL_URL"
            echo " Версия:    $INSTALL_VERSION"
            echo " Клиенты:   $(headscale_nodes_summary)"
        else
            echo " Статус:    не установлен"
        fi
        echo "----------------------------------------"
        echo "  1) Установить Headscale (новая база)"
        echo "  2) Восстановить из архива"
        echo "  3) Обновить Headscale"
        echo "  4) Установить Headplane"
        echo "  5) Показать доступ к Headplane"
        echo "  6) Установить backup-скрипт"
        echo "  7) Создать клиента (группа + ключ)"
        echo "  8) Показать клиентов (ключи и команды)"
        echo "  9) Памятка по командам"
        echo "  10) Удалить установку"
        echo "  0) Выход"
        read -r -p "Выбор: " choice
        case "$choice" in
            1) cmd_install ;;
            2) cmd_restore ;;
            3) cmd_upgrade ;;
            4) cmd_headplane ;;
            5) cmd_headplane_info ;;
            6) cmd_backup_tool ;;
            7) client_setup ;;
            8) client_info ;;
            9) print_commands_help ;;
            10) cmd_uninstall ;;
            0) exit 0 ;;
            *) echo "Введите 1–10 или 0." ;;
        esac
    done
}

case "${1:-}" in
    install)
        install_self
        shift
        cmd_install "$@"
        ;;
    restore)
        install_self
        shift
        cmd_restore "$@"
        ;;
    upgrade)
        install_self
        shift
        cmd_upgrade "$@"
        ;;
    headplane)
        install_self
        cmd_headplane
        ;;
    headplane-info)
        install_self
        cmd_headplane_info
        ;;
    client-setup)
        install_self
        client_setup
        ;;
    client-info)
        install_self
        client_info
        ;;
    group-delete)
        install_self
        group_delete
        ;;
    commands)
        print_commands_help
        ;;
    backup-tool)
        install_self
        cmd_backup_tool
        ;;
    status)
        cmd_status
        ;;
    uninstall)
        shift
        cmd_uninstall "$@"
        ;;
    menu)
        install_self
        main_menu
        ;;
    "")
        if [ -t 0 ]; then
            install_self
            main_menu
        else
            usage
            exit 1
        fi
        ;;
    *)
        usage
        exit 1
        ;;
esac
