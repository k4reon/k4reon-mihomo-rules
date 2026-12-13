#!/bin/bash
# Headscale backup — SQLite, systemd and Docker
# One file: detect / setup / backup / list / check / schedule / telegram

set -euo pipefail
set -E
umask 077
exec 3>&1 4>&2

VERSION="2.1"
CONFIG="/etc/headscale-backup.conf"
TELEGRAM_CONFIG="/etc/headscale-backup.telegram"
TIMER_SERVICE="/etc/systemd/system/headscale-backup.service"
TIMER_FILE="/etc/systemd/system/headscale-backup.timer"
INSTALL_PATH="/usr/local/sbin/headscale-backup"
SHORT_PATH="/usr/local/sbin/hs-backup"

MODE=""
SERVICE="headscale"
CONTAINER=""
CONFIG_FILE="/etc/headscale/config.yaml"
CONFIG_DIR="/etc/headscale"
DATA_DIR="/var/lib/headscale"
DB_TYPE="sqlite"
HS_BIN="headscale"
BACKUP_DIR="/root/backups/headscale"
KEEP=5
LOG="/var/log/headscale-backup.log"
LOCK="/run/headscale-backup.lock"
TELEGRAM_ENABLED=0
TELEGRAM_BOT_TOKEN=""
TELEGRAM_CHAT_ID=""
TELEGRAM_LAST_CODE=""

LOGGING_ENABLED=0
SERVICE_STARTED=0
RESTORE_ACTIVE=0
RESTORE_PRE=""
RESTORE_MOVED_DATA=0
RESTORE_MOVED_CONFIG=0
RESTORE_EXTRACTED=0

TUI_ACTIVE=0
if [ -t 0 ] && [ -t 1 ] && [ "${TERM:-}" != "dumb" ] && [ "${NO_TUI:-0}" != "1" ]; then
    TUI_ACTIVE=1
fi

if [ -r "$CONFIG" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG"
fi
if [ -r "$TELEGRAM_CONFIG" ]; then
    # shellcheck disable=SC1090
    . "$TELEGRAM_CONFIG"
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

usage() {
    cat <<'EOF'
Usage:
  headscale-backup detect              show detected Headscale setup
  headscale-backup setup [options]     interactive first-time setup
  headscale-backup backup              create a backup
  headscale-backup restore [latest|PATH] [--dry-run] [--server-url URL]
                                       restore config and database
  headscale-backup list                list backups
  headscale-backup check               verify the latest backup
  headscale-backup schedule [show|remove]
  headscale-backup telegram-test       send a Telegram test message
  headscale-backup telegram-send       send the latest backup
  headscale-backup menu                interactive menu

Setup options:
  --yes
  --mode systemd|docker
  --service NAME
  --container NAME
  --config PATH
  --data PATH
  --backup-dir PATH
  --keep N
  --telegram-token TOKEN
  --telegram-chat-id ID
  --no-telegram
  --schedule none|daily|weekly|monthly
  --time HH:MM                 (MSK, default 03:00)
  --weekly-day 0-7             (0/7 = Sunday, default 0)
  --monthly-day 1-31           (default 1)
  --backup-now
  --no-backup-now
  --install
  --no-install
EOF
}

is_root() {
    [ "$(id -u)" -eq 0 ]
}

hs_cmd() {
    if [ "$MODE" = "docker" ]; then
        docker exec "$CONTAINER" headscale "$@"
    else
        "$HS_BIN" "$@"
    fi
}

hs_active() {
    if [ "$MODE" = "docker" ]; then
        [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || echo false)" = "true" ]
    else
        systemctl is-active --quiet "$SERVICE"
    fi
}

hs_stop() {
    if [ "$MODE" = "docker" ]; then
        docker stop "$CONTAINER" >/dev/null
    else
        systemctl stop "$SERVICE"
    fi
}

hs_start() {
    if [ "$MODE" = "docker" ]; then
        docker start "$CONTAINER" >/dev/null
        local i
        for i in $(seq 1 20); do
            hs_active && return 0
            sleep 1
        done
        return 1
    fi
    systemctl start "$SERVICE"
}

restore_service() {
    if [ "$SERVICE_STARTED" -eq 1 ]; then
        hs_start >/dev/null 2>&1 || log "WARN: failed to start Headscale"
    fi
}

parse_config() {
    local cfg="$1"
    [ -f "$cfg" ] || return 1

    DB_TYPE=$(awk '
        /^database:[[:space:]]*$/ { in_db=1; next }
        in_db && /^[^[:space:]]/ { in_db=0 }
        in_db && /^[[:space:]]+type:[[:space:]]*/ {
            sub(/^[[:space:]]+type:[[:space:]]*/, "")
            print
            exit
        }
    ' "$cfg" 2>/dev/null)

    [ -n "$DB_TYPE" ] || DB_TYPE="sqlite"
    if [ "$DB_TYPE" != "sqlite" ]; then
        return 2
    fi

    local sqlite_path
    sqlite_path=$(awk '
        /^database:[[:space:]]*$/ { in_db=1; next }
        in_db && /^[^[:space:]]/ { in_db=0 }
        in_db && /^[[:space:]]+sqlite:[[:space:]]*$/ { in_sqlite=1; next }
        in_sqlite && /^[[:space:]]+path:[[:space:]]*/ {
            sub(/^[[:space:]]+path:[[:space:]]*/, "")
            print
            exit
        }
    ' "$cfg" 2>/dev/null)

    [ -n "$sqlite_path" ] || sqlite_path="/var/lib/headscale/db.sqlite"
    DATA_DIR=$(dirname "$sqlite_path")
    CONFIG_DIR=$(dirname "$cfg")
    return 0
}

detect_systemd() {
    command -v systemctl >/dev/null 2>&1 || return 1

    local unit
    unit=""
    if systemctl cat headscale.service >/dev/null 2>&1; then
        unit="headscale.service"
    else
        unit=$(systemctl list-unit-files --type=service --no-legend 2>/dev/null \
            | awk '$1 ~ /^headscale.*\.service$/ && $1 !~ /^headscale-(backup|client-prune)/ { print $1; exit }')
        [ -n "$unit" ] || unit=$(systemctl list-units --type=service --all --no-legend 2>/dev/null \
            | awk '$1 ~ /^headscale.*\.service$/ && $1 !~ /^headscale-(backup|client-prune)/ { print $1; exit }')
    fi
    [ -n "$unit" ] || return 1

    MODE="systemd"
    SERVICE="${unit%.service}"
    CONFIG_FILE="/etc/headscale/config.yaml"

    local exec_line argv bin
    exec_line=$(systemctl show -p ExecStart --value "$unit" 2>/dev/null || true)
    argv=$(printf '%s\n' "$exec_line" | sed -n 's/.*argv\[\]=\([^;]*\).*/\1/p')
    bin=$(printf '%s' "${argv:-}" | awk '{ print $1 }')
    if [ -n "$bin" ]; then
        HS_BIN="$bin"
    else
        HS_BIN=$(command -v headscale 2>/dev/null || echo headscale)
    fi

    if [ -n "${argv:-}" ]; then
        # shellcheck disable=SC2086
        set -- $argv
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -c|--config)
                    shift
                    [ "$#" -gt 0 ] && CONFIG_FILE="$1"
                    ;;
                --config=*)
                    CONFIG_FILE="${1#*=}"
                    ;;
            esac
            shift
        done
    fi

    [ -f "$CONFIG_FILE" ] || CONFIG_FILE="/etc/headscale/config.yaml"

    local rc=0
    if parse_config "$CONFIG_FILE"; then
        :
    else
        rc=$?
    fi
    [ "$rc" -eq 2 ] && return 2
    if [ "$rc" -eq 1 ]; then
        CONFIG_DIR="/etc/headscale"
        DATA_DIR="/var/lib/headscale"
        DB_TYPE="sqlite"
    fi
    return 0
}

detect_docker() {
    command -v docker >/dev/null 2>&1 || return 1
    docker info >/dev/null 2>&1 || return 1

    local container
    container=$(docker ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null \
        | awk 'tolower($1) ~ /headscale/ || tolower($2) ~ /headscale/ { print $1; exit }')
    [ -n "$container" ] || return 1

    MODE="docker"
    CONTAINER="$container"

    local mounts config_src config_file_src data_src
    mounts=$(docker inspect -f '{{range .Mounts}}{{.Destination}}={{.Source}}{{"\n"}}{{end}}' "$container" 2>/dev/null || true)
    config_src=$(printf '%s\n' "$mounts" | awk -F= '$1=="/etc/headscale" { print $2; exit }')
    config_file_src=$(printf '%s\n' "$mounts" | awk -F= '$1=="/etc/headscale/config.yaml" { print $2; exit }')
    data_src=$(printf '%s\n' "$mounts" | awk -F= '$1=="/var/lib/headscale" { print $2; exit }')

    if [ -n "$config_src" ]; then
        CONFIG_DIR="$config_src"
        CONFIG_FILE="$CONFIG_DIR/config.yaml"
    elif [ -n "$config_file_src" ]; then
        CONFIG_FILE="$config_file_src"
        CONFIG_DIR=$(dirname "$CONFIG_FILE")
    else
        return 1
    fi

    [ -n "$data_src" ] || return 1
    DATA_DIR="$data_src"

    local rc=0
    if parse_config "$CONFIG_FILE"; then
        :
    else
        rc=$?
    fi
    [ "$rc" -eq 2 ] && return 2
    [ "$rc" -eq 1 ] && return 1
    return 0
}

detect_all() {
    local rc
    if detect_systemd; then
        return 0
    else
        rc=$?
    fi
    [ "$rc" -eq 2 ] && return 2

    if detect_docker; then
        return 0
    else
        rc=$?
    fi
    [ "$rc" -eq 2 ] && return 2
    return 1
}

detect_print() {
    echo "OS:        $(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}")"
    echo "Kernel:    $(uname -r)"
    echo "Headscale: $MODE"
    if [ "$MODE" = "docker" ]; then
        echo "Container: $CONTAINER"
    else
        echo "Service:   $SERVICE"
        echo "Binary:    $HS_BIN"
    fi
    echo "Version:   $(hs_cmd version 2>/dev/null | head -n1 | sed -E 's/^headscale version[[:space:]]+//' || echo unknown)"
    echo "Config:    $CONFIG_FILE"
    echo "Data:      $DATA_DIR"
    echo "DB:        $DB_TYPE"
    echo "Nodes:     $(hs_cmd nodes list -o json 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); n=d if isinstance(d,list) else (d or {}).get("nodes",[]); print(len(n))' 2>/dev/null || echo unknown)"
    echo "Disk:      $(df -h / 2>/dev/null | awk 'NR==2 { print $4 " free of " $2 " (" $5 " used)" }')"
}

validate_time() {
    [[ "$1" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]
}

day_name() {
    case "$1" in
        0|7) echo "Sun" ;;
        1) echo "Mon" ;;
        2) echo "Tue" ;;
        3) echo "Wed" ;;
        4) echo "Thu" ;;
        5) echo "Fri" ;;
        6) echo "Sat" ;;
        *) return 1 ;;
    esac
}

write_timer() {
    local mode="$1" time="$2" weekly_day="${3:-0}" monthly_day="${4:-1}" calendar day
    local time_sec="${time}:00"

    case "$mode" in
        daily)
            calendar="*-*-* $time_sec Europe/Moscow"
            ;;
        weekly)
            day=$(day_name "$weekly_day") || die "invalid weekly day"
            calendar="$day *-*-* $time_sec Europe/Moscow"
            ;;
        monthly)
            [[ "$monthly_day" =~ ^([1-9]|[12][0-9]|3[01])$ ]] || die "invalid monthly day"
            calendar="*-*-$(printf '%02d' "$monthly_day") $time_sec Europe/Moscow"
            ;;
        *)
            die "unknown schedule mode: $mode"
            ;;
    esac

    cat > "$TIMER_SERVICE" <<EOF
[Unit]
Description=Headscale backup
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$INSTALL_PATH backup
Nice=10
IOSchedulingClass=best-effort
EOF

    cat > "$TIMER_FILE" <<EOF
[Unit]
Description=Headscale backup timer

[Timer]
OnCalendar=$calendar
Persistent=true
RandomizedDelaySec=0

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now headscale-backup.timer >/dev/null
    systemctl restart headscale-backup.timer >/dev/null
    log "schedule: $mode $time MSK ($calendar)"
}

remove_timer() {
    systemctl disable --now headscale-backup.timer >/dev/null 2>&1 || true
    rm -f "$TIMER_SERVICE" "$TIMER_FILE"
    systemctl daemon-reload 2>/dev/null || true
    log "schedule removed"
}

show_timer() {
    if [ -f "$TIMER_FILE" ]; then
        log "schedule:"
        grep -E '^OnCalendar=|^Persistent=' "$TIMER_FILE" | sed 's/^/  /'
        systemctl list-timers headscale-backup.timer --all --no-pager 2>/dev/null || true
    else
        log "no schedule configured"
    fi
}

telegram_ready() {
    [ "${TELEGRAM_ENABLED:-0}" = "1" ] || return 1
    [ -n "${TELEGRAM_BOT_TOKEN:-}" ] || { log "telegram: token is empty"; return 1; }
    [ -n "${TELEGRAM_CHAT_ID:-}" ] || { log "telegram: chat_id is empty"; return 1; }
    command -v curl >/dev/null 2>&1 || { log "telegram: curl not found"; return 1; }
    command -v python3 >/dev/null 2>&1 || { log "telegram: python3 not found"; return 1; }
    return 0
}

telegram_request() {
    local method="$1"
    shift
    local url="https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/${method}"
    local cfg resp code attempt desc

    cfg=$(mktemp)
    resp=$(mktemp)
    chmod 600 "$cfg" "$resp"
    printf 'url = "%s"\n' "$url" > "$cfg"

    TELEGRAM_LAST_CODE=""
    for attempt in 1 2 3; do
        code=$(curl -4 -K "$cfg" -sS -m 60 --connect-timeout 10 -o "$resp" -w '%{http_code}' "$@" 2>/dev/null || echo 000)
        TELEGRAM_LAST_CODE="$code"
        if [ "$code" = "200" ] && python3 - "$resp" <<'PY' 2>/dev/null
import json
import sys
raise SystemExit(0 if json.load(open(sys.argv[1])).get('ok') else 1)
PY
        then
            rm -f "$cfg" "$resp"
            return 0
        fi

        desc=$(python3 - "$resp" <<'PY' 2>/dev/null || true
import json
import sys
try:
    data = json.load(open(sys.argv[1]))
    print(data.get('description', '') or data.get('error_code', ''))
except Exception:
    pass
PY
)
        log "telegram: $method attempt $attempt failed (HTTP $code)${desc:+ — $desc}"
        sleep 2
    done

    rm -f "$cfg" "$resp"
    return 1
}

telegram_message() {
    local text="$1"
    telegram_request sendMessage \
        --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" \
        --data-urlencode "text=$text"
}

telegram_send_file() {
    local file="$1"
    local caption="$2"
    [ -f "$file" ] || { log "telegram: file not found: $file"; return 1; }
    if telegram_request sendDocument \
        -F "chat_id=$TELEGRAM_CHAT_ID" \
        -F "document=@$file" \
        --form-string "caption=$caption"; then
        log "telegram: sent $(basename "$file")"
        return 0
    fi
    return 1
}

headscale_version() {
    local value
    value=$(hs_cmd version 2>/dev/null | head -n1 | sed -E 's/^headscale version[[:space:]]+//')
    if [ -n "$value" ]; then
        printf '%s' "$value"
    else
        printf 'unknown'
    fi
}

disk_info() {
    df -h / 2>/dev/null | awk 'NR==2 { print $4 " свободно из " $2 " (" $5 " занято)" }'
}

nodes_count() {
    local nodes_file="$1"
    local count

    if [ -f "$nodes_file" ]; then
        count=$(python3 - "$nodes_file" <<'PY' 2>/dev/null || true
import re
import sys

text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
text = re.sub(r"\x1b\[[0-9;?]*[ -/]*[@-~]", "", text)
lines = text.splitlines()
print(sum(1 for line in lines[1:] if re.match(r"^\d+\s", line)))
PY
)
        if [ -n "$count" ]; then
            printf '%s' "$count"
            return 0
        fi
    fi

    count=$(hs_cmd nodes list -o json 2>/dev/null | python3 -c 'import json, sys; data = json.load(sys.stdin); print(len(data) if isinstance(data, list) else len(data.get("nodes", [])))' 2>/dev/null || true)
    if [ -n "$count" ]; then
        printf '%s' "$count"
        return 0
    fi

    printf '0'
}

telegram_send_latest() {
    telegram_ready || return 1

    local latest nodes version size date integrity check count disk caption
    latest=$(ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null | head -n1 || true)
    [ -n "$latest" ] || { log "telegram: no backups found"; return 1; }

    nodes="${latest%.tar.gz}.nodes.txt"
    version=$(headscale_version)
    size=$(du -h "$latest" | awk '{print $1}')
    date=$(date -r "$latest" '+%Y-%m-%d %H:%M:%S')
    integrity=$(verify_sqlite "$latest")
    if [ "$integrity" = "ok" ]; then
        check="пройдена"
    else
        check="ОШИБКА: $integrity"
    fi
    count=$(nodes_count "$nodes")
    disk=$(disk_info)

    caption="🛠 Headscale Backup
📦 #backup_success
─────────────────
✅ Бэкап успешно создан
• Тип бэкапа: конфиг + БД
• Headscale: $version
• Тип БД: SQLite
• Размер: $size
• Дата: $date
• Проверка: $check
• Узлов: $count
• Диск сервера: $disk"

    telegram_send_file "$latest" "$caption" || return 1
    if [ -f "$nodes" ]; then
        telegram_send_file "$nodes" "📋 Список узлов Headscale
$(basename "$nodes")
Узлов: $count" || return 1
    fi
    log "telegram: latest backup sent"
    return 0
}

telegram_test() {
    telegram_ready || die "Telegram is not configured"
    telegram_message "Headscale backup: Telegram test OK ($(date '+%F %T'))" || die "Telegram test failed"
    log "telegram: test message sent"
}

sqlite_integrity_file() {
    local db="$1"
    python3 - "$db" <<'PY' 2>/dev/null || echo error
import sqlite3
import sys

conn = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
print(conn.execute("pragma integrity_check").fetchone()[0])
conn.close()
PY
}

verify_sqlite() {
    local file="$1"
    local tmp db integrity
    tmp=$(mktemp -d)
    if tar -xzf "$file" -C "$tmp" >/dev/null 2>&1; then
        db=$(find "$tmp" -name db.sqlite -type f 2>/dev/null | head -n1)
        if [ -n "$db" ]; then
            integrity=$(python3 - "$db" <<'PY' 2>/dev/null
import sqlite3
import sys
conn = sqlite3.connect(sys.argv[1])
print(conn.execute('pragma integrity_check').fetchone()[0])
conn.close()
PY
) || integrity="error"
            rm -rf "$tmp"
            printf '%s' "$integrity"
            return 0
        fi
    fi
    rm -rf "$tmp"
    printf 'db-not-found'
}

backup() {
    local ts file nodes_file integrity archive avail_kb
    [ -n "$MODE" ] || die "Headscale mode is not configured; run setup"
    [ "$DB_TYPE" = "sqlite" ] || die "only SQLite is supported"
    [ -d "$CONFIG_DIR" ] || die "config dir not found: $CONFIG_DIR"
    [ -d "$DATA_DIR" ] || die "data dir not found: $DATA_DIR"

    mkdir -p "$BACKUP_DIR"
    chmod 700 "$BACKUP_DIR"

    exec 9>"$LOCK"
    flock -n 9 || die "another backup process is already running"

    avail_kb=$(df -Pk "$BACKUP_DIR" | awk 'NR==2 {print $4}')
    [ -n "$avail_kb" ] || avail_kb=0
    [ "$avail_kb" -ge 51200 ] || die "not enough free space in $BACKUP_DIR"

    ts=$(date '+%Y-%m-%d_%H-%M-%S')
    file="$BACKUP_DIR/headscale-backup-$ts.tar.gz"
    nodes_file="${file%.tar.gz}.nodes.txt"

    log "starting backup: $file"

    if hs_active; then
        log "saving nodes snapshot"
        if hs_cmd nodes list 2>/dev/null \
            | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;?]*[ -/]*[@-~]", "", sys.stdin.read()))' \
            >"$nodes_file"; then
            chmod 600 "$nodes_file"
        else
            rm -f "$nodes_file"
        fi
    fi

    SERVICE_STARTED=0
    if hs_active; then
        log "stopping Headscale"
        hs_stop
        SERVICE_STARTED=1
    else
        log "Headscale is not active; backing up without stopping"
    fi

    trap restore_service EXIT INT TERM HUP
    if ! tar -czf "$file" "$CONFIG_DIR" "$DATA_DIR"; then
        rm -f "$file"
        die "tar failed"
    fi
    restore_service
    trap - EXIT INT TERM HUP

    tar -tzf "$file" >/dev/null || die "archive is not readable"
    chmod 600 "$file"

    integrity=$(verify_sqlite "$file")
    log "sqlite integrity: $integrity"
    [ "$integrity" = "ok" ] || log "WARN: sqlite integrity check failed"

    if [ "$KEEP" -gt 0 ]; then
        mapfile -t archives < <(ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null || true)
        if [ "${#archives[@]}" -gt "$KEEP" ]; then
            for ((i=KEEP; i<${#archives[@]}; i++)); do
                archive="${archives[$i]}"
                log "removing old backup: $(basename "$archive")"
                rm -f "$archive" "${archive%.tar.gz}.nodes.txt"
            done
        fi
    fi

    log "backup complete: $file ($(stat -c%s "$file") bytes)"
    log "service state: $(hs_active && echo active || echo inactive)"

    if [ "${TELEGRAM_ENABLED:-0}" = "1" ]; then
        if telegram_send_latest; then
            log "telegram: backup sent"
        else
            log "WARN: telegram send failed"
        fi
    fi
}

list_backups() {
    local files=()
    shopt -s nullglob
    files=("$BACKUP_DIR"/headscale-backup-*.tar.gz)
    shopt -u nullglob

    if [ "${#files[@]}" -eq 0 ]; then
        log "no backups in $BACKUP_DIR"
        return 0
    fi

    log "backups in $BACKUP_DIR:"
    ls -lh "${files[@]}"
    for f in "${files[@]}"; do
        local n="${f%.tar.gz}.nodes.txt"
        if [ -f "$n" ]; then
            log "  nodes: $(basename "$n") ($(nodes_count "$n") nodes)"
        fi
    done
}

check_latest() {
    local latest integrity
    latest=$(ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null | head -n1 || true)
    [ -n "$latest" ] || die "no backups in $BACKUP_DIR"

    log "checking: $latest"
    tar -tzf "$latest" >/dev/null || die "archive is not readable"
    integrity=$(verify_sqlite "$latest")
    log "sqlite integrity: $integrity"
    [ "$integrity" = "ok" ] || die "sqlite integrity check failed"
    log "backup is OK"
}

# ---------- restore ----------

pick_restore_archive() {
    local files=() sorted=() i choice nodes size
    shopt -s nullglob
    files=("$BACKUP_DIR"/headscale-backup-*.tar.gz)
    shopt -u nullglob

    if [ "${#files[@]}" -eq 0 ]; then
        echo "Нет архивов в $BACKUP_DIR" >&2
        return 1
    fi

    if [ ! -t 0 ]; then
        echo "Нет терминала: укажи latest или путь к архиву." >&2
        return 1
    fi

    mapfile -t sorted < <(ls -1t "${files[@]}")

    echo "Доступные архивы:" >&2
    for i in "${!sorted[@]}"; do
        nodes=""
        if [ -f "${sorted[$i]%.tar.gz}.nodes.txt" ]; then
            nodes=", $(nodes_count "${sorted[$i]%.tar.gz}.nodes.txt") узлов"
        fi
        size=$(du -h "${sorted[$i]}" | cut -f1)
        printf '  %d) %s (%s%s)\n' "$((i + 1))" "$(basename "${sorted[$i]}")" "$size" "$nodes" >&2
    done

    read -r -p "Номер архива [1]: " choice
    choice="${choice:-1}"
    if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#sorted[@]}" ]; then
        echo "Неверный номер." >&2
        return 1
    fi

    printf '%s' "${sorted[$((choice - 1))]}"
}

restore_info() {
    local file="$1" nodes_file="${1%.tar.gz}.nodes.txt"
    log "архив:   $(basename "$file")"
    log "размер:  $(du -h "$file" | cut -f1)"
    log "создан:  $(date -r "$file" '+%Y-%m-%d %H:%M:%S')"
    if [ -f "$nodes_file" ]; then
        log "узлов:   $(nodes_count "$nodes_file") (снимок на момент бэкапа)"
    fi
    log "sqlite:  $(verify_sqlite "$file")"
}

restore_check_paths() {
    local file="$1" c d bad
    c="${CONFIG_DIR#/}"
    d="${DATA_DIR#/}"
    bad=$(tar -tzf "$file" 2>/dev/null | awk -v c="$c" -v d="$d" '
        {
            p = $0
            sub(/^\.\//, "", p)
            sub(/^\//, "", p)
            if (p == c || index(p, c "/") == 1) next
            if (p == d || index(p, d "/") == 1) next
            print p
        }
    ')
    if [ -n "$bad" ]; then
        log "архив содержит посторонние пути:"
        printf '%s\n' "$bad" | head -n 5
        return 1
    fi
    return 0
}

restore_rollback() {
    trap - ERR
    log "RESTORE: откат к pre-restore"

    hs_stop >/dev/null 2>&1 || true

    if [ "$RESTORE_EXTRACTED" -eq 1 ]; then
        if [ "$CONFIG_DIR" != "$DATA_DIR" ]; then
            rm -rf "$CONFIG_DIR"
        fi
        rm -rf "$DATA_DIR"
    fi

    if [ "$RESTORE_MOVED_CONFIG" -eq 1 ] && [ -d "$RESTORE_PRE/config" ]; then
        rm -rf "$CONFIG_DIR"
        mv "$RESTORE_PRE/config" "$CONFIG_DIR" || log "WARN: не удалось вернуть $CONFIG_DIR"
    fi
    if [ "$RESTORE_MOVED_DATA" -eq 1 ] && [ -d "$RESTORE_PRE/data" ]; then
        rm -rf "$DATA_DIR"
        mv "$RESTORE_PRE/data" "$DATA_DIR" || log "WARN: не удалось вернуть $DATA_DIR"
    fi

    RESTORE_ACTIVE=0
    if [ "$SERVICE_STARTED" -eq 1 ]; then
        hs_start >/dev/null 2>&1 || log "WARN: не удалось запустить Headscale после отката"
    else
        log "Headscale был остановлен до restore; оставляю остановленным"
    fi
}

restore_on_error() {
    local rc=$?
    trap - ERR
    if [ "$RESTORE_ACTIVE" -eq 1 ]; then
        restore_rollback
    fi
    exit "$rc"
}

restore_cmd() {
    local arg="" dry_run=0 set_server_url="" a file integrity pre ts real_int
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dry-run) dry_run=1; shift ;;
            --server-url) set_server_url="${2:-}"; shift 2 ;;
            "") shift ;;
            *) [ -z "$arg" ] && arg="$1"; shift ;;
        esac
    done

    if [ -n "$set_server_url" ]; then
        case "$set_server_url" in
            http://*|https://*) ;;
            *) die "--server-url должен начинаться с http:// или https://" ;;
        esac
    fi

    enable_logging

    if [ -z "$MODE" ]; then
        detect_all >/dev/null 2>&1 || die "Headscale не найден; сначала setup"
    fi
    [ "$DB_TYPE" = "sqlite" ] || die "only SQLite is supported"
    [ -n "$CONFIG_DIR" ] && [ "$CONFIG_DIR" != "/" ] || die "некорректный CONFIG_DIR"
    [ -n "$DATA_DIR" ] && [ "$DATA_DIR" != "/" ] || die "некорректный DATA_DIR"

    case "$BACKUP_DIR" in
        "$CONFIG_DIR"|"$CONFIG_DIR"/*|"$DATA_DIR"|"$DATA_DIR"/*)
            die "BACKUP_DIR не должен находиться внутри $CONFIG_DIR или $DATA_DIR"
            ;;
    esac

    if [ "$arg" = "latest" ]; then
        file=$(ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null | head -n1 || true)
        [ -n "$file" ] || die "нет архивов в $BACKUP_DIR"
    elif [ -n "$arg" ]; then
        [ -f "$arg" ] || die "архив не найден: $arg"
        file=$(readlink -f "$arg")
    else
        file=$(pick_restore_archive) || return 1
    fi

    [ -f "$file" ] || die "архив не найден: $file"
    tar -tzf "$file" >/dev/null 2>&1 || die "архив не читается: $file"

    echo
    restore_info "$file"
    restore_check_paths "$file" || die "архив не соответствует путям $CONFIG_DIR и $DATA_DIR"

    integrity=$(verify_sqlite "$file")
    [ "$integrity" = "ok" ] || die "sqlite integrity: $integrity"

    if [ "$dry_run" -eq 1 ]; then
        echo
        log "dry-run: будет восстановлено в $CONFIG_DIR и $DATA_DIR"
        log "dry-run: Headscale не останавливаю и не меняю"
        return 0
    fi

    if [ ! -t 0 ]; then
        die "restore требует терминал; для проверки используй --dry-run"
    fi

    echo
    echo "Будут заменены:"
    echo "  $CONFIG_DIR"
    echo "  $DATA_DIR"
    echo "Текущие данные сохранятся в $BACKUP_DIR/pre-restore-*"
    echo "Введи RESTORE для подтверждения:"
    read -r a
    [ "$a" = "RESTORE" ] || die "отменено"

    ts=$(date '+%Y-%m-%d_%H-%M-%S')
    pre="$BACKUP_DIR/pre-restore-$ts"
    mkdir -p "$pre" || die "не удалось создать $pre"
    chmod 700 "$pre"

    SERVICE_STARTED=0
    if hs_active; then
        log "останавливаю Headscale"
        hs_stop || die "не удалось остановить Headscale"
        SERVICE_STARTED=1
    fi

    trap restore_on_error ERR
    RESTORE_ACTIVE=1
    RESTORE_PRE="$pre"
    RESTORE_MOVED_CONFIG=0
    RESTORE_MOVED_DATA=0
    RESTORE_EXTRACTED=0

    if [ "$CONFIG_DIR" = "$DATA_DIR" ]; then
        if [ -e "$CONFIG_DIR" ]; then
            log "сохраняю текущие данные: $pre/data"
            mv "$CONFIG_DIR" "$pre/data"
            RESTORE_MOVED_CONFIG=1
            RESTORE_MOVED_DATA=1
        fi
    else
        if [ -e "$CONFIG_DIR" ]; then
            log "сохраняю текущий конфиг: $pre/config"
            mv "$CONFIG_DIR" "$pre/config"
            RESTORE_MOVED_CONFIG=1
        fi
        if [ -e "$DATA_DIR" ]; then
            log "сохраняю текущие данные: $pre/data"
            mv "$DATA_DIR" "$pre/data"
            RESTORE_MOVED_DATA=1
        fi
    fi

    log "распаковываю архив"
    tar -xzf "$file" -C /
    RESTORE_EXTRACTED=1

    if [ ! -f "$CONFIG_FILE" ]; then
        log "в архиве нет $CONFIG_FILE"
        restore_rollback
        die "restore не удался"
    fi
    if [ ! -f "$DATA_DIR/db.sqlite" ]; then
        log "в архиве нет $DATA_DIR/db.sqlite"
        restore_rollback
        die "restore не удался"
    fi

    if [ -n "$set_server_url" ]; then
        log "меняю server_url на $set_server_url"
        python3 - "$CONFIG_FILE" "$set_server_url" <<'PY'
import re
import sys

path, url = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8").read()
new, count = re.subn(r"(?m)^server_url:.*$", f'server_url: "{url}"', text, count=1)
if count != 1:
    raise SystemExit("server_url not found in config")
open(path, "w", encoding="utf-8").write(new)
PY
    fi

    if id headscale >/dev/null 2>&1; then
        chown -R headscale:headscale "$DATA_DIR" 2>/dev/null || true
    fi
    if [ "$CONFIG_DIR" != "$DATA_DIR" ]; then
        chown -R root:root "$CONFIG_DIR" 2>/dev/null || true
    fi
    chmod 600 "$DATA_DIR/db.sqlite" 2>/dev/null || true

    if ! hs_start; then
        log "Headscale не запустился"
        restore_rollback
        die "restore не удался"
    fi
    sleep 2

    if ! hs_active; then
        log "Headscale не active после запуска"
        restore_rollback
        die "restore не удался"
    fi

    real_int=$(sqlite_integrity_file "$DATA_DIR/db.sqlite")
    if [ "$real_int" != "ok" ] || ! hs_cmd nodes list >/dev/null 2>&1; then
        log "проверка после restore не прошла (sqlite: $real_int)"
        restore_rollback
        die "restore не удался"
    fi

    trap - ERR
    RESTORE_ACTIVE=0

    if [ "$SERVICE_STARTED" -eq 0 ]; then
        log "Headscale был остановлен до restore; останавливаю снова"
        hs_stop >/dev/null 2>&1 || true
    fi

    log "restore завершён: $(basename "$file")"
    log "sqlite integrity: $real_int"
    log "предыдущие данные: $pre"
    log "Headscale: $(hs_active && echo active || echo inactive)"
}

install_self() {
    if [ -x "$INSTALL_PATH" ] && [ "$INSTALL_PATH" -ef "$0" ]; then
        ln -sf "$INSTALL_PATH" "$SHORT_PATH"
        return 0
    fi
    mkdir -p "$(dirname "$INSTALL_PATH")"
    cp "$0" "$INSTALL_PATH"
    chmod 700 "$INSTALL_PATH"
    ln -sf "$INSTALL_PATH" "$SHORT_PATH"
    log "installed: $INSTALL_PATH"
    log "shortcut:  $SHORT_PATH"
}

ask() {
    local prompt="$1" default="$2" answer
    read -r -p "$prompt [$default]: " answer
    printf '%s' "${answer:-$default}"
}

confirm() {
    local prompt="$1" default="$2" answer
    read -r -p "$prompt [$default]: " answer
    case "${answer:-$default}" in
        y|Y|yes|да|Да) return 0 ;;
        *) return 1 ;;
    esac
}

live_nodes_count() {
    local count
    count=$(hs_cmd nodes list -o json 2>/dev/null | python3 -c 'import json, sys; data = json.load(sys.stdin); nodes = data if isinstance(data, list) else (data or {}).get("nodes", []); print(len(nodes))' 2>/dev/null || true)
    if [ -n "$count" ]; then
        printf '%s' "$count"
    else
        printf '?'
    fi
}

live_nodes_online() {
    local count
    count=$(hs_cmd nodes list -o json 2>/dev/null | python3 -c 'import json, sys; data = json.load(sys.stdin); nodes = data if isinstance(data, list) else (data or {}).get("nodes", []); print(sum(1 for n in nodes if n.get("online")))' 2>/dev/null || true)
    if [ -n "$count" ]; then
        printf '%s' "$count"
    else
        printf '?'
    fi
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

tui_message() {
    printf '  %s%s%s\n' "$C_YELLOW" "$*" "$C_RESET"
}

tui_input() {
    local __var="$1" label="$2" default="${3:-}" value
    printf '  %s%s%s' "$C_BOLD" "$label" "$C_RESET"
    if [ -n "$default" ]; then
        printf ' %s[%s]%s' "$C_DIM" "$default" "$C_RESET"
    fi
    printf '\n  %s›%s ' "$C_GREEN" "$C_RESET"
    IFS= read -r value || value=""
    printf -v "$__var" '%s' "${value:-$default}"
}

tui_secret() {
    local __var="$1" label="$2" value="" ch
    printf '  %s%s%s %s(ввод скрыт, символы заменяются на *%s)\n  %s›%s ' \
        "$C_BOLD" "$label" "$C_RESET" "$C_DIM" "$C_RESET" "$C_GREEN" "$C_RESET"
    while IFS= read -rsn1 ch; do
        case "$ch" in
            "")
                break
                ;;
            $'\x7f'|$'\b')
                if [ -n "$value" ]; then
                    value="${value%?}"
                    printf '\b \b'
                fi
                ;;
            $'\x15')
                while [ -n "$value" ]; do
                    value="${value%?}"
                    printf '\b \b'
                done
                ;;
            *)
                value+="$ch"
                printf '*'
                ;;
        esac
    done
    printf '\n'
    printf -v "$__var" '%s' "$value"
}

tui_confirm() {
    local prompt="$1" default="$2" answer
    printf '  %s?%s %s [%sY%s/%sN%s]: ' \
        "$C_GREEN" "$C_RESET" "$prompt" "$C_GREEN" "$C_RESET" "$C_RED" "$C_RESET"
    read -r answer
    case "${answer:-$default}" in
        y|Y|yes|да|Да) return 0 ;;
        *) return 1 ;;
    esac
}

tui_draw_status() {
    local version nodes online url archives latest sched tg disk
    local mode_val nodes_val archives_val sched_val tg_val title

    title="${C_GREEN}${C_BOLD}HEADSCALE BACKUP${C_RESET}  ${C_DIM}· v${VERSION}${C_RESET}"

    if [ -z "$MODE" ]; then
        tui_status_card "$title" \
            "Статус" "${C_YELLOW}не настроен${C_RESET}" \
            "Архивы" "$(find "$BACKUP_DIR" -maxdepth 1 -name 'headscale-backup-*.tar.gz' 2>/dev/null | wc -l || true)"
        return 0
    fi

    version=$(headscale_version)
    nodes=$(live_nodes_count)
    online=$(live_nodes_online)
    if [ "$online" != "?" ]; then
        nodes_val="${C_BOLD}${nodes}${C_RESET} ${C_DIM}· ${online} online${C_RESET}"
    else
        nodes_val="${C_BOLD}${nodes}${C_RESET}"
    fi

    url=$(grep -E '^server_url:' "$CONFIG_FILE" 2>/dev/null | head -n1 \
        | sed -E 's/^server_url:[[:space:]]*"?([^"]*)"?.*/\1/')
    [ -n "$url" ] || url="—"

    archives=$(find "$BACKUP_DIR" -maxdepth 1 -name 'headscale-backup-*.tar.gz' 2>/dev/null | wc -l || true)
    [ -n "$archives" ] || archives=0
    latest=$(ls -1t "$BACKUP_DIR"/headscale-backup-*.tar.gz 2>/dev/null | head -n1 || true)
    if [ -n "$latest" ]; then
        archives_val="${C_BOLD}${archives}${C_RESET} ${C_DIM}· $(date -r "$latest" '+%d.%m %H:%M') · $(du -h "$latest" | cut -f1)${C_RESET}"
    else
        archives_val="${C_BOLD}0${C_RESET} ${C_DIM}· нет${C_RESET}"
    fi

    sched=$(grep '^OnCalendar=' "$TIMER_FILE" 2>/dev/null | cut -d= -f2- || true)
    if [ -n "$sched" ]; then
        local hm
        hm=$(printf '%s' "$sched" | grep -oE '[0-9]{2}:[0-9]{2}' | head -n1 || true)
        sched_val="${C_BOLD}${hm:-$sched}${C_RESET} ${C_DIM}МСК${C_RESET}"
    else
        sched_val="${C_YELLOW}нет${C_RESET}"
    fi

    if [ "${TELEGRAM_ENABLED:-0}" = "1" ]; then
        tg_val="${C_GREEN}включён${C_RESET}"
    else
        tg_val="${C_DIM}выключен${C_RESET}"
    fi

    disk=$(disk_info)
    [ -n "$disk" ] || disk="—"

    tui_status_card "$title" \
        "Headscale" "${C_BOLD}${MODE}${C_RESET} ${C_DIM}· ${version}${C_RESET}" \
        "Адрес" "$url" \
        "Узлы" "$nodes_val" \
        "Архивы" "$archives_val" \
        "Расписание" "$sched_val" \
        "Telegram" "$tg_val" \
        "Диск" "$disk"
}

print_header() {
    echo "========================================"
    echo " Headscale Backup"
    echo "========================================"
}

print_status() {
    if [ -z "$MODE" ]; then
        echo " Статус:     не настроен"
        return 0
    fi

    local version nodes archives timer telegram
    version=$(headscale_version)
    nodes=$(live_nodes_count)
    archives=$(find "$BACKUP_DIR" -maxdepth 1 -name 'headscale-backup-*.tar.gz' 2>/dev/null | wc -l || true)
    [ -n "$archives" ] || archives=0
    if [ -f "$TIMER_FILE" ]; then
        timer=$(grep '^OnCalendar=' "$TIMER_FILE" | cut -d= -f2-)
    else
        timer="нет"
    fi
    if [ "${TELEGRAM_ENABLED:-0}" = "1" ]; then
        telegram="включён"
    else
        telegram="выключен"
    fi

    echo " Headscale:  $MODE, $version"
    echo " Узлов:      $nodes"
    echo " Архивов:    $archives"
    echo " Расписание: $timer"
    echo " Telegram:   $telegram"
}

print_schedule() {
    if [ -f "$TIMER_FILE" ]; then
        echo "  OnCalendar: $(grep '^OnCalendar=' "$TIMER_FILE" | cut -d= -f2-)"
        echo "  Persistent: $(grep '^Persistent=' "$TIMER_FILE" | cut -d= -f2-)"
    else
        echo "  нет"
    fi
}

write_telegram_config() {
    cat > "$TELEGRAM_CONFIG" <<EOF
TELEGRAM_ENABLED=$TELEGRAM_ENABLED
TELEGRAM_BOT_TOKEN="$TELEGRAM_BOT_TOKEN"
TELEGRAM_CHAT_ID="$TELEGRAM_CHAT_ID"
EOF
    chmod 600 "$TELEGRAM_CONFIG"
}

telegram_fail_hint() {
    if [ "${TELEGRAM_LAST_CODE:-}" = "000" ]; then
        echo "Нет связи с api.telegram.org (HTTP 000)."
        echo "Токен не проверен: проверь сеть, DNS или блокировку."
        echo "Проверка: curl -4 -I https://api.telegram.org"
    else
        echo "Не прошло. Проверь токен и chat_id."
    fi
}

telegram_configure() {
    local token chat old_enabled old_token old_chat
    old_enabled="${TELEGRAM_ENABLED:-0}"
    old_token="${TELEGRAM_BOT_TOKEN:-}"
    old_chat="${TELEGRAM_CHAT_ID:-}"

    if [ -n "$old_token" ]; then
        read -r -p "Токен бота (Enter — оставить текущий): " token
    else
        read -r -p "Токен бота: " token
    fi
    [ -n "$token" ] || token="$old_token"

    if [ -n "$old_chat" ]; then
        read -r -p "chat_id [$old_chat]: " chat
    else
        read -r -p "chat_id: " chat
    fi
    [ -n "$chat" ] || chat="$old_chat"

    [ -n "$token" ] || { echo "Токен пустой."; return 1; }
    [ -n "$chat" ] || { echo "chat_id пустой."; return 1; }

    TELEGRAM_ENABLED=1
    TELEGRAM_BOT_TOKEN="$token"
    TELEGRAM_CHAT_ID="$chat"
    echo "Проверяю Telegram (может занять до минуты)..."
    if telegram_message "Headscale backup: setup test"; then
        write_telegram_config
        echo "Telegram настроен."
        return 0
    fi

    TELEGRAM_ENABLED="$old_enabled"
    TELEGRAM_BOT_TOKEN="$old_token"
    TELEGRAM_CHAT_ID="$old_chat"
    telegram_fail_hint
    return 1
}

telegram_disable() {
    confirm "Отключить Telegram?" "N" || return 0
    TELEGRAM_ENABLED=0
    TELEGRAM_BOT_TOKEN=""
    TELEGRAM_CHAT_ID=""
    write_telegram_config
    echo "Telegram отключён."
}

schedule_menu_plain() {
    local time day
    if [ ! -x "$INSTALL_PATH" ]; then
        echo "Сначала установи скрипт: пункт 1."
        return 0
    fi

    while :; do
        print_header
        echo " Расписание"
        print_schedule
        echo "----------------------------------------"
        echo "  1) Ежедневно"
        echo "  2) Еженедельно"
        echo "  3) Ежемесячно"
        echo "  4) Показать"
        echo "  5) Удалить"
        echo "  0) Назад"
        read -r -p "Выбор: " choice
        case "$choice" in
            1)
                time=$(ask "Время (МСК)" "03:00")
                validate_time "$time" || { echo "Неверное время."; continue; }
                write_timer daily "$time"
                ;;
            2)
                time=$(ask "Время (МСК)" "03:00")
                validate_time "$time" || { echo "Неверное время."; continue; }
                day=$(ask "День недели (0/7=Вс, 1=Пн ... 6=Сб)" "0")
                [[ "$day" =~ ^[0-7]$ ]] || { echo "Неверный день."; continue; }
                write_timer weekly "$time" "$day"
                ;;
            3)
                time=$(ask "Время (МСК)" "03:00")
                validate_time "$time" || { echo "Неверное время."; continue; }
                day=$(ask "День месяца (1-31, лучше 1-28)" "1")
                [[ "$day" =~ ^([1-9]|[12][0-9]|3[01])$ ]] || { echo "Неверный день."; continue; }
                write_timer monthly "$time" 0 "$day"
                ;;
            4) show_timer ;;
            5) confirm "Удалить расписание?" "N" && remove_timer ;;
            0) return 0 ;;
            *) echo "Введите 1–5 или 0." ;;
        esac
    done
}

telegram_menu_plain() {
    while :; do
        print_header
        echo " Telegram"
        if [ "${TELEGRAM_ENABLED:-0}" = "1" ]; then
            echo "  Статус: включён"
        else
            echo "  Статус: выключен"
        fi
        echo "----------------------------------------"
        echo "  1) Настроить / изменить"
        echo "  2) Отправить тест"
        echo "  3) Отправить последний архив"
        echo "  4) Отключить"
        echo "  0) Назад"
        read -r -p "Выбор: " choice
        case "$choice" in
            1) telegram_configure ;;
            2)
                telegram_ready || { echo "Telegram не настроен."; continue; }
                if telegram_message "Headscale backup: test $(date '+%F %T')"; then
                    echo "OK"
                else
                    echo "Ошибка отправки."
                fi
                ;;
            3) telegram_send_latest || true ;;
            4) telegram_disable ;;
            0) return 0 ;;
            *) echo "Введите 1–4 или 0." ;;
        esac
    done
}

tui_draw_schedule_status() {
    local title cal persistent active
    title="${C_GREEN}${C_BOLD}РАСПИСАНИЕ${C_RESET}"

    if [ -f "$TIMER_FILE" ]; then
        cal=$(grep '^OnCalendar=' "$TIMER_FILE" | cut -d= -f2-)
        persistent=$(grep '^Persistent=' "$TIMER_FILE" | cut -d= -f2-)
    else
        cal="нет"
        persistent="—"
    fi

    active=$(systemctl is-active headscale-backup.timer 2>/dev/null || echo inactive)
    if [ "$active" = "active" ]; then
        active="${C_GREEN}active${C_RESET}"
    else
        active="${C_RED}${active}${C_RESET}"
    fi

    tui_status_card "$title" \
        "OnCalendar" "$cal" \
        "Persistent" "${persistent:-—}" \
        "Таймер" "$active"
}

schedule_menu() {
    if ! tui_interactive; then
        schedule_menu_plain
        return 0
    fi

    if [ ! -x "$INSTALL_PATH" ]; then
        echo "Сначала установи скрипт: пункт 1."
        tui_pause
        return 0
    fi

    disable_logging
    local choice time day

    while :; do
        tui_clear
        tui_draw_schedule_status
        tui_menu_reset
        tui_menu_add 1 "Ежедневно"
        tui_menu_add 2 "Еженедельно"
        tui_menu_add 3 "Ежемесячно"
        tui_menu_add 4 "Показать"
        tui_menu_gap
        tui_menu_add 5 "Удалить" danger
        tui_menu_add 0 "Назад"
        tui_menu_footer "Время указывается по МСК"
        tui_menu_choose choice 1

        case "$choice" in
            1)
                while :; do
                    tui_input time "Время (МСК)" "03:00"
                    validate_time "$time" && break
                    tui_message "Неверное время, нужно HH:MM"
                done
                enable_logging
                write_timer daily "$time"
                disable_logging
                tui_pause
                ;;
            2)
                while :; do
                    tui_input time "Время (МСК)" "03:00"
                    validate_time "$time" && break
                    tui_message "Неверное время, нужно HH:MM"
                done
                while :; do
                    tui_input day "День недели (0/7=Вс, 1=Пн ... 6=Сб)" "0"
                    [[ "$day" =~ ^[0-7]$ ]] && break
                    tui_message "Неверный день"
                done
                enable_logging
                write_timer weekly "$time" "$day"
                disable_logging
                tui_pause
                ;;
            3)
                while :; do
                    tui_input time "Время (МСК)" "03:00"
                    validate_time "$time" && break
                    tui_message "Неверное время, нужно HH:MM"
                done
                while :; do
                    tui_input day "День месяца (1-31, лучше 1-28)" "1"
                    [[ "$day" =~ ^([1-9]|[12][0-9]|3[01])$ ]] && break
                    tui_message "Неверный день"
                done
                enable_logging
                write_timer monthly "$time" 0 "$day"
                disable_logging
                tui_pause
                ;;
            4)
                show_timer
                tui_pause
                ;;
            5)
                if tui_confirm "Удалить расписание?" "N"; then
                    enable_logging
                    remove_timer
                    disable_logging
                fi
                tui_pause
                ;;
            0)
                return 0
                ;;
        esac
    done
}

tui_draw_telegram_status() {
    local title status token chat
    title="${C_GREEN}${C_BOLD}TELEGRAM${C_RESET}"

    if [ "${TELEGRAM_ENABLED:-0}" = "1" ]; then
        status="${C_GREEN}включён${C_RESET}"
    else
        status="${C_DIM}выключен${C_RESET}"
    fi

    if [ -n "${TELEGRAM_BOT_TOKEN:-}" ]; then
        token="${C_GREEN}настроен${C_RESET}"
    else
        token="${C_DIM}нет${C_RESET}"
    fi

    chat="${TELEGRAM_CHAT_ID:-—}"
    [ -n "$chat" ] || chat="—"

    tui_status_card "$title" \
        "Статус" "$status" \
        "chat_id" "$chat" \
        "Токен" "$token"
}

telegram_configure_tui() {
    local token chat old_enabled old_token old_chat

    old_enabled="${TELEGRAM_ENABLED:-0}"
    old_token="${TELEGRAM_BOT_TOKEN:-}"
    old_chat="${TELEGRAM_CHAT_ID:-}"

    if [ -n "$old_token" ]; then
        tui_secret token "Токен бота (Enter — оставить текущий)"
    else
        tui_secret token "Токен бота"
    fi
    [ -n "$token" ] || token="$old_token"

    tui_input chat "chat_id" "$old_chat"
    [ -n "$chat" ] || chat="$old_chat"

    if [ -z "$token" ] || [ -z "$chat" ]; then
        tui_message "Токен или chat_id пустой"
        return 1
    fi

    TELEGRAM_ENABLED=1
    TELEGRAM_BOT_TOKEN="$token"
    TELEGRAM_CHAT_ID="$chat"

    enable_logging
    echo "Проверяю Telegram (может занять до минуты)..."
    if telegram_message "Headscale backup: setup test"; then
        write_telegram_config
        disable_logging
        echo "Telegram настроен."
        return 0
    fi
    disable_logging

    TELEGRAM_ENABLED="$old_enabled"
    TELEGRAM_BOT_TOKEN="$old_token"
    TELEGRAM_CHAT_ID="$old_chat"
    telegram_fail_hint
    return 1
}

telegram_menu() {
    if ! tui_interactive; then
        telegram_menu_plain
        return 0
    fi

    disable_logging
    local choice

    while :; do
        tui_clear
        tui_draw_telegram_status
        tui_menu_reset
        tui_menu_add 1 "Настроить / изменить"
        tui_menu_add 2 "Отправить тест"
        tui_menu_add 3 "Отправить последний архив"
        tui_menu_gap
        tui_menu_add 4 "Отключить" danger
        tui_menu_add 0 "Назад"
        tui_menu_footer "Токен хранится в /etc/headscale-backup.telegram"
        tui_menu_choose choice 1

        case "$choice" in
            1)
                telegram_configure_tui || true
                tui_pause
                ;;
            2)
                if ! telegram_ready; then
                    tui_message "Telegram не настроен"
                else
                    enable_logging
                    if telegram_message "Headscale backup: test $(date '+%F %T')"; then
                        disable_logging
                        echo "OK"
                    else
                        disable_logging
                        echo "Ошибка отправки."
                    fi
                fi
                tui_pause
                ;;
            3)
                enable_logging
                telegram_send_latest || true
                disable_logging
                tui_pause
                ;;
            4)
                if tui_confirm "Отключить Telegram?" "N"; then
                    enable_logging
                    TELEGRAM_ENABLED=0
                    TELEGRAM_BOT_TOKEN=""
                    TELEGRAM_CHAT_ID=""
                    write_telegram_config
                    disable_logging
                    echo "Telegram отключён."
                fi
                tui_pause
                ;;
            0)
                return 0
                ;;
        esac
    done
}

uninstall_all() {
    echo "Будут удалены: таймер, сервис, конфиг, Telegram-настройки и скрипт."
    echo "Архивы в $BACKUP_DIR останутся."
    confirm "Удалить установку?" "N" || return 0
    remove_timer
    rm -f "$TIMER_SERVICE" "$TIMER_FILE" "$CONFIG" "$TELEGRAM_CONFIG" "$INSTALL_PATH" "$SHORT_PATH"
    systemctl daemon-reload 2>/dev/null || true
    echo "Удалено."
    exit 0
}

main_menu_plain() {
    is_root || die "run as root"
    enable_logging

    while :; do
        print_header
        print_status
        echo "----------------------------------------"
        echo "  1) Установить / настроить"
        echo "  2) Сделать бэкап"
        echo "  3) Восстановить из архива"
        echo "  4) Показать архивы"
        echo "  5) Проверить последний архив"
        echo "  6) Расписание"
        echo "  7) Telegram"
        echo "  8) Показать настройки"
        echo "  9) Удалить установку"
        echo "  0) Выход"
        read -r -p "Выбор: " choice
        case "$choice" in
            1) setup ;;
            2)
                if [ -n "$MODE" ]; then
                    backup
                else
                    echo "Сначала настрой: пункт 1."
                fi
                ;;
            3)
                if [ -n "$MODE" ]; then
                    restore_cmd "" || true
                    read -r -p "Enter — продолжить..." _
                else
                    echo "Сначала настрой: пункт 1."
                fi
                ;;
            4) list_backups ;;
            5) check_latest ;;
            6) schedule_menu ;;
            7) telegram_menu ;;
            8)
                if [ -n "$MODE" ]; then
                    detect_print
                else
                    echo "Headscale не настроен."
                fi
                ;;
            9) uninstall_all ;;
            0) exit 0 ;;
            *) echo "Введите 1–9 или 0." ;;
        esac
    done
}

main_menu() {
    is_root || die "run as root"

    if ! tui_interactive; then
        main_menu_plain
        return 0
    fi

    local choice backup_style setup_style
    while :; do
        tui_clear
        tui_draw_status

        backup_style=""
        setup_style=""
        if [ -n "$MODE" ]; then
            backup_style="primary"
        else
            setup_style="primary"
        fi

        tui_menu_reset
        tui_menu_add 1 "Установить / настроить" "$setup_style"
        tui_menu_add 2 "Сделать бэкап сейчас" "$backup_style"
        tui_menu_add 3 "Восстановить из архива"
        tui_menu_add 4 "Показать архивы"
        tui_menu_add 5 "Проверить последний архив"
        tui_menu_gap
        tui_menu_add 6 "Расписание"
        tui_menu_add 7 "Telegram"
        tui_menu_gap
        tui_menu_add 8 "Показать настройки"
        tui_menu_add 9 "Удалить установку" danger
        tui_menu_add 0 "Выход"
        tui_menu_footer "Быстрый запуск: hs-backup доступен из любой точки системы"
        tui_menu_footer "Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/headscale-backup.md"
        if [ -n "$MODE" ]; then
            tui_menu_choose choice 2
        else
            tui_menu_choose choice 1
        fi

        enable_logging
        case "$choice" in
            1) setup ;;
            2)
                if [ -n "$MODE" ]; then
                    backup
                else
                    echo "Сначала настрой: пункт 1."
                fi
                ;;
            3)
                if [ -n "$MODE" ]; then
                    restore_cmd "" || true
                else
                    echo "Сначала настрой: пункт 1."
                fi
                ;;
            4) list_backups ;;
            5) check_latest ;;
            6)
                disable_logging
                schedule_menu
                continue
                ;;
            7)
                disable_logging
                telegram_menu
                continue
                ;;
            8)
                if [ -n "$MODE" ]; then
                    detect_print
                else
                    echo "Headscale не настроен."
                fi
                ;;
            9) uninstall_all ;;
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

setup() {
    local yes=0 install=0 backup_now=0 no_telegram=0
    local set_mode="" set_config="" set_data="" set_service="" set_container=""
    local set_backup_dir="" set_keep="" set_schedule="" set_time="" set_weekly_day="" set_monthly_day=""
    local set_tg_token="" set_tg_chat=""

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --yes) yes=1 ;;
            --install) install=1 ;;
            --no-install) install=0 ;;
            --backup-now) backup_now=1 ;;
            --no-backup-now) backup_now=0 ;;
            --no-telegram) no_telegram=1 ;;
            --mode) set_mode="$2"; shift ;;
            --service) set_service="$2"; shift ;;
            --container) set_container="$2"; shift ;;
            --config) set_config="$2"; shift ;;
            --data) set_data="$2"; shift ;;
            --backup-dir) set_backup_dir="$2"; shift ;;
            --keep) set_keep="$2"; shift ;;
            --schedule) set_schedule="$2"; shift ;;
            --time) set_time="$2"; shift ;;
            --weekly-day) set_weekly_day="$2"; shift ;;
            --monthly-day) set_monthly_day="$2"; shift ;;
            --telegram-token) set_tg_token="$2"; shift ;;
            --telegram-chat-id) set_tg_chat="$2"; shift ;;
            --help|-h) usage; return 0 ;;
            *) die "unknown setup option: $1" ;;
        esac
        shift
    done

    enable_logging

    echo
    echo "========================================"
    echo " Headscale Backup: настройка"
    echo "========================================"

    local rc=0
    if detect_all; then
        :
    else
        rc=$?
    fi
    if [ "$rc" -eq 2 ]; then
        die "PostgreSQL обнаружен, но поддерживается только SQLite"
    fi
    if [ "$rc" -ne 0 ]; then
        die "Headscale не найден. Укажи --mode/--config/--data вручную"
    fi

    [ -n "$set_mode" ] && MODE="$set_mode"
    [ -n "$set_service" ] && SERVICE="$set_service"
    [ -n "$set_container" ] && CONTAINER="$set_container"
    [ -n "$set_config" ] && CONFIG_FILE="$set_config"
    [ -n "$set_data" ] && DATA_DIR="$set_data"
    if [ -n "$set_backup_dir" ]; then
        case "$set_backup_dir" in
            /*) BACKUP_DIR="$set_backup_dir" ;;
            *) die "--backup-dir должен быть абсолютным путём" ;;
        esac
    fi
    [ -n "$set_keep" ] && KEEP="$set_keep"

    case "$BACKUP_DIR" in
        /*) ;;
        *) BACKUP_DIR="/root/backups/headscale" ;;
    esac

    if [ "$MODE" = "docker" ] && [ -z "$CONTAINER" ]; then
        die "container is not set"
    fi
    [ "$DB_TYPE" = "sqlite" ] || die "only SQLite is supported"

    if [ "$yes" -eq 0 ]; then
        echo
        echo "=== 1. Определение ==="
        detect_print
        echo
        echo "=== 2. Пути и хранение ==="
        confirm "Всё верно?" "Y" || die "используй --config/--data/--mode для ручной настройки"
        while :; do
            BACKUP_DIR=$(ask "Куда складывать бэкапы" "$BACKUP_DIR")
            case "$BACKUP_DIR" in
                /*) break ;;
                *) echo "Нужен абсолютный путь, например /root/backups/headscale." ;;
            esac
        done
        KEEP=$(ask "Сколько архивов хранить" "$KEEP")
    fi

    if ! [[ "$KEEP" =~ ^[0-9]+$ ]]; then
        die "KEEP должен быть числом"
    fi

    echo
    echo "=== 3. Telegram ==="
    if [ "$no_telegram" -eq 1 ]; then
        TELEGRAM_ENABLED=0
    elif [ -n "$set_tg_token" ] || [ -n "$set_tg_chat" ]; then
        [ -n "$set_tg_token" ] && TELEGRAM_BOT_TOKEN="$set_tg_token"
        [ -n "$set_tg_chat" ] && TELEGRAM_CHAT_ID="$set_tg_chat"
        TELEGRAM_ENABLED=1
        telegram_message "Headscale backup: setup test" || die "Telegram token/chat_id не прошли проверку"
    elif [ "$yes" -eq 0 ]; then
        if [ "${TELEGRAM_ENABLED:-0}" = "1" ] && [ -n "$TELEGRAM_BOT_TOKEN" ] && [ -n "$TELEGRAM_CHAT_ID" ]; then
            confirm "Оставить текущий Telegram?" "Y" || TELEGRAM_ENABLED=0
        else
            if confirm "Настроить Telegram?" "N"; then
                local attempt
                for attempt in 1 2 3; do
                    TELEGRAM_BOT_TOKEN=$(ask "Токен бота" "")
                    TELEGRAM_CHAT_ID=$(ask "chat_id" "")
                    TELEGRAM_ENABLED=1
                    if telegram_message "Headscale backup: setup test"; then
                        break
                    fi
                    echo "Не прошло. Проверь токен/chat_id."
                    TELEGRAM_ENABLED=0
                done
                [ "$TELEGRAM_ENABLED" = "1" ] || die "Telegram не настроен"
            else
                TELEGRAM_ENABLED=0
            fi
        fi
    fi

    echo
    echo "=== 4. Расписание ==="
    if [ -n "$set_schedule" ]; then
        SCHEDULE_MODE="$set_schedule"
    elif [ "$yes" -eq 0 ]; then
        echo "Расписание: 1) день 2) неделя 3) месяц 0) не сейчас"
        SCHEDULE_MODE=$(ask "Выбор" "0")
        case "$SCHEDULE_MODE" in
            1) SCHEDULE_MODE=daily ;;
            2) SCHEDULE_MODE=weekly ;;
            3) SCHEDULE_MODE=monthly ;;
            0) SCHEDULE_MODE=none ;;
            *) die "неверный выбор расписания" ;;
        esac
    else
        SCHEDULE_MODE="none"
    fi

    SCHEDULE_TIME="${set_time:-03:00}"
    WEEKLY_DAY="${set_weekly_day:-0}"
    MONTHLY_DAY="${set_monthly_day:-1}"

    if [ "$SCHEDULE_MODE" != "none" ]; then
        validate_time "$SCHEDULE_TIME" || die "время должно быть HH:MM"
        if [ "$SCHEDULE_MODE" = "weekly" ] && ! [[ "$WEEKLY_DAY" =~ ^[0-7]$ ]]; then
            die "день недели: 0-7"
        fi
        if [ "$SCHEDULE_MODE" = "monthly" ] && ! [[ "$MONTHLY_DAY" =~ ^([1-9]|[12][0-9]|3[01])$ ]]; then
            die "день месяца: 1-31"
        fi
    fi

    echo
    echo "=== 5. Установка ==="
    if [ "$yes" -eq 0 ] && [ "$install" -eq 0 ]; then
        if ! [ "$0" -ef "$INSTALL_PATH" ]; then
            confirm "Установить скрипт в $INSTALL_PATH?" "Y" && install=1
        fi
    fi

    cat > "$CONFIG" <<EOF
MODE="$MODE"
SERVICE="$SERVICE"
CONTAINER="$CONTAINER"
CONFIG_FILE="$CONFIG_FILE"
CONFIG_DIR="$CONFIG_DIR"
DATA_DIR="$DATA_DIR"
DB_TYPE="$DB_TYPE"
HS_BIN="$HS_BIN"
BACKUP_DIR="$BACKUP_DIR"
KEEP="$KEEP"
LOG="$LOG"
LOCK="$LOCK"
EOF
    chmod 600 "$CONFIG"

    if [ "$TELEGRAM_ENABLED" = "1" ]; then
        cat > "$TELEGRAM_CONFIG" <<EOF
TELEGRAM_ENABLED=1
TELEGRAM_BOT_TOKEN="$TELEGRAM_BOT_TOKEN"
TELEGRAM_CHAT_ID="$TELEGRAM_CHAT_ID"
EOF
    else
        cat > "$TELEGRAM_CONFIG" <<EOF
TELEGRAM_ENABLED=0
TELEGRAM_BOT_TOKEN=""
TELEGRAM_CHAT_ID=""
EOF
    fi
    chmod 600 "$TELEGRAM_CONFIG"

    [ "$install" -eq 1 ] && install_self

    if [ "$SCHEDULE_MODE" != "none" ]; then
        [ -x "$INSTALL_PATH" ] || install_self
        write_timer "$SCHEDULE_MODE" "$SCHEDULE_TIME" "$WEEKLY_DAY" "$MONTHLY_DAY"
    else
        remove_timer
    fi

    echo
    echo "=== 6. Тестовый бэкап ==="
    if [ "$yes" -eq 0 ]; then
        confirm "Сделать бэкап сейчас?" "Y" && backup_now=1
    fi
    if [ "$backup_now" -eq 1 ]; then
        backup
    fi

    log "setup complete"
    detect_print
}

schedule_cmd() {
    enable_logging
    case "${1:-show}" in
        show) show_timer ;;
        remove) remove_timer ;;
        daily|weekly|monthly)
            local time="${2:-03:00}"
            local weekly="${3:-0}"
            local monthly="${4:-1}"
            validate_time "$time" || die "время должно быть HH:MM"
            write_timer "$1" "$time" "$weekly" "$monthly"
            ;;
        *) usage; return 1 ;;
    esac
}

menu() {
    main_menu
}

case "${1:-}" in
    detect)
        if detect_all; then
            detect_print
        else
            rc=$?
            [ "$rc" -eq 2 ] && { echo "PostgreSQL не поддерживается: только SQLite"; exit 2; }
            echo "Headscale не найден"
            exit 1
        fi
        ;;
    setup)
        shift
        setup "$@"
        ;;
    backup)
        enable_logging
        backup
        ;;
    restore)
        shift
        restore_cmd "$@"
        ;;
    list)
        enable_logging
        list_backups
        ;;
    check)
        enable_logging
        check_latest
        ;;
    schedule)
        shift
        schedule_cmd "$@"
        ;;
    telegram-test)
        enable_logging
        telegram_test
        ;;
    telegram-send)
        enable_logging
        telegram_send_latest || exit 1
        ;;
    menu)
        main_menu
        ;;
    uninstall)
        uninstall_all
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
