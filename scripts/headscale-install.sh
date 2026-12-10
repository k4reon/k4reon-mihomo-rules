#!/bin/bash
# Headscale installer — Docker, nginx, certbot, Headplane
# One file: install / restore / headplane / backup tool / status

set -euo pipefail
set -E
umask 077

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

INSTALL_MODE=""
INSTALL_DOMAIN=""
INSTALL_IP=""
INSTALL_URL=""
INSTALL_VERSION=""
HEADPLANE_INSTALLED=0

ASSUME_YES=0
CERT_EMAIL=""
LOGGING_ENABLED=0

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

is_root() {
    [ "$(id -u)" -eq 0 ]
}

ask() {
    local prompt="$1" default="$2" answer
    if [ "$ASSUME_YES" -eq 1 ]; then
        printf '%s' "$default"
        return 0
    fi
    read -r -p "$prompt [$default]: " answer
    printf '%s' "${answer:-$default}"
}

confirm() {
    local prompt="$1" default="$2" answer
    if [ "$ASSUME_YES" -eq 1 ]; then
        return 0
    fi
    read -r -p "$prompt [$default]: " answer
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
  headscale-install backup-tool           install headscale-backup
  headscale-install status                show installed state
  headscale-install uninstall [--purge]   remove containers (data kept)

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

write_state() {
    cat > "$STATE_FILE" <<EOF
INSTALL_MODE="$INSTALL_MODE"
INSTALL_DOMAIN="$INSTALL_DOMAIN"
INSTALL_IP="$INSTALL_IP"
INSTALL_URL="$INSTALL_URL"
INSTALL_VERSION="$INSTALL_VERSION"
HEADPLANE_INSTALLED="$HEADPLANE_INSTALLED"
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
    write_state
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
    echo "Подключение клиента:"
    echo "  tailscale up --login-server $INSTALL_URL"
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

cmd_status() {
    is_root || die "run as root"
    echo "========================================"
    echo " Headscale"
    echo "========================================"
    if [ -n "$INSTALL_MODE" ]; then
        echo " Режим:     $INSTALL_MODE"
        echo " Адрес:     $INSTALL_URL"
        echo " Версия:    $INSTALL_VERSION"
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

cmd_uninstall() {
    local purge=0
    [ "${1:-}" = "--purge" ] && purge=1
    is_root || die "run as root"

    echo "Будут удалены контейнеры headscale и headplane."
    echo "Данные $CONFIG_DIR и $DATA_DIR сохранятся."
    confirm "Удалить контейнеры?" "N" || return 0

    docker rm -f headscale headplane >/dev/null 2>&1 || true
    rm -f "$NGINX_LINK"
    nginx -t >/dev/null 2>&1 && systemctl reload nginx || true

    if [ "$purge" -eq 1 ]; then
        echo
        echo "PURGE: будут удалены $CONFIG_DIR, $DATA_DIR и $HEADPLANE_DIR."
        confirm "Точно удалить данные?" "N" || { echo "Данные оставлены."; return 0; }
        rm -rf "$CONFIG_DIR" "$DATA_DIR" "$HEADPLANE_DIR" "$HEADPLANE_DATA"
    fi

    log "контейнеры удалены"
}

main_menu() {
    is_root || die "run as root"
    enable_logging

    while :; do
        echo
        echo "========================================"
        echo " Headscale Installer"
        echo "========================================"
        if [ -n "$INSTALL_MODE" ]; then
            echo " Режим:     $INSTALL_MODE"
            echo " Адрес:     $INSTALL_URL"
            echo " Версия:    $INSTALL_VERSION"
        else
            echo " Статус:    не установлен"
        fi
        echo "----------------------------------------"
        echo "  1) Установить Headscale (новая база)"
        echo "  2) Восстановить из архива"
        echo "  3) Обновить Headscale"
        echo "  4) Установить Headplane"
        echo "  5) Установить backup-скрипт"
        echo "  6) Статус"
        echo "  7) Удалить контейнеры"
        echo "  0) Выход"
        read -r -p "Выбор: " choice
        case "$choice" in
            1) cmd_install ;;
            2) cmd_restore ;;
            3) cmd_upgrade ;;
            4) cmd_headplane ;;
            5) cmd_backup_tool ;;
            6) cmd_status ;;
            7) cmd_uninstall ;;
            0) exit 0 ;;
            *) echo "Введите 1–7 или 0." ;;
        esac
    done
}

case "${1:-}" in
    install)
        shift
        cmd_install "$@"
        ;;
    restore)
        shift
        cmd_restore "$@"
        ;;
    upgrade)
        shift
        cmd_upgrade "$@"
        ;;
    headplane)
        cmd_headplane
        ;;
    backup-tool)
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
        main_menu
        ;;
    "")
        if [ -t 0 ]; then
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
