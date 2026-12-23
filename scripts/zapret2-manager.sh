#!/bin/bash
# zapret2-manager — YouTube DPI bypass manager for Ubuntu/Debian VPS
# Scope: YouTube only. Latest zapret2 release. TUI + CLI.

set -uo pipefail

VERSION="1.0"
ZAPRET_DIR="/opt/zapret2"
CONF="$ZAPRET_DIR/config"
HOSTS="$ZAPRET_DIR/ipset/zapret-hosts-user.txt"
STATE_DIR="/etc/zapret2-manager"
STATE_FILE="$STATE_DIR/state.conf"
PROFILE_DIR="$STATE_DIR/profiles"
BACKUP_ROOT="/root/zapret2-backups"
REPORT_DIR="/root/zapret2-reports"
LOG="/var/log/zapret2-manager.log"
DROPIN="/etc/systemd/system/zapret2.service.d/restart.conf"
LOCK="/run/zapret2-manager.lock"
FALLBACK_VERSION="1.0.9"
WAN=""
TUI=1

if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_YELLOW=$'\033[33m'; C_BLUE=$'\033[36m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""; C_GREEN=""; C_RED=""; C_YELLOW=""; C_BLUE=""
    TUI=0
fi

[ "${NO_TUI:-0}" = "1" ] && TUI=0

say()  { printf '%s\n' "$*"; }
ok()   { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
fail() { printf '%s[FAIL]%s %s\n' "$C_RED" "$C_RESET" "$*"; }
die()  { fail "$*"; exit 1; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG" 2>/dev/null || true; }

ask() {
    local prompt="$1" def="${2:-}" ans
    if [ -n "$def" ]; then
        printf '%s [%s]: ' "$prompt" "$def" >&2
    else
        printf '%s: ' "$prompt" >&2
    fi
    read -r ans || ans=""
    printf '%s' "${ans:-$def}"
}

confirm() {
    local prompt="$1" def="${2:-N}" ans
    printf '%s [%s]: ' "$prompt" "$def" >&2
    read -r ans || ans=""
    ans="${ans:-$def}"
    case "$ans" in y|Y|yes|да|Да|1) return 0 ;; *) return 1 ;; esac
}

pause() {
    [ "$TUI" -eq 1 ] || return 0
    printf '\n  %sEnter — продолжить...%s' "$C_DIM" "$C_RESET"
    read -r _ || true
}

tui_clear() {
    [ "$TUI" -eq 1 ] && printf '\033[H\033[2J'
}

strip_ansi() {
    sed $'s/\x1b\\[[0-9;]*m//g' <<<"$1"
}

card() {
    local title="$1"; shift
    local pairs=("$@") i label value plain lw=0 vw=0 inner line title_plain
    title_plain=$(strip_ansi "$title")
    for ((i = 0; i < ${#pairs[@]}; i += 2)); do
        label="${pairs[$i]}"; value="${pairs[$((i+1))]}"
        plain=$(strip_ansi "$value")
        (( ${#label} > lw )) && lw=${#label}
        (( ${#plain} > vw )) && vw=${#plain}
    done
    inner=$((lw + 3 + vw))
    (( ${#title_plain} > inner )) && inner=${#title_plain}
    [ "$inner" -lt 42 ] && inner=42
    local hr=""
    for ((i = 0; i < inner + 4; i++)); do hr+="─"; done
    printf '%s╭%s╮%s\n' "$C_GREEN" "$hr" "$C_RESET"
    printf '%s│%s  %s%s%*s%s│%s\n' "$C_GREEN" "$C_RESET" "$title" "$C_RESET" \
        "$((inner - ${#title_plain} + 2))" "" "$C_GREEN" "$C_RESET"
    printf '%s├%s┤%s\n' "$C_GREEN" "$hr" "$C_RESET"
    for ((i = 0; i < ${#pairs[@]}; i += 2)); do
        label="${pairs[$i]}"; value="${pairs[$((i+1))]}"
        plain=$(strip_ansi "$value")
        printf '%s│%s  %s%s%s%*s%s%s%*s%s│%s\n' \
            "$C_GREEN" "$C_RESET" "$C_DIM" "$label" "$C_RESET" \
            "$((lw - ${#label} + 3))" "" "$value" "$C_RESET" \
            "$((inner - lw - 3 - ${#plain} + 2))" "" "$C_GREEN" "$C_RESET"
    done
    printf '%s╰%s╯%s\n' "$C_GREEN" "$hr" "$C_RESET"
}

_TUI_KEYS=()
_TUI_LABELS=()
_TUI_STYLES=()
_TUI_FOOTER=()

tui_menu_reset() {
    _TUI_KEYS=(); _TUI_LABELS=(); _TUI_STYLES=(); _TUI_FOOTER=()
}
tui_menu_add() {
    _TUI_KEYS+=("$1"); _TUI_LABELS+=("$2"); _TUI_STYLES+=("${3:-}")
}
tui_menu_gap() {
    _TUI_KEYS+=(""); _TUI_LABELS+=(""); _TUI_STYLES+=("gap")
}
tui_menu_footer() {
    _TUI_FOOTER+=("$1")
}

_tui_next() {
    local i="$1" dir="$2" n=${#_TUI_KEYS[@]} step
    for ((step = 0; step < n; step++)); do
        i=$(( (i + dir + n) % n ))
        [ "${_TUI_STYLES[$i]}" != "gap" ] && { echo "$i"; return; }
    done
    echo "$1"
}

_tui_index_of() {
    local i
    for ((i = 0; i < ${#_TUI_KEYS[@]}; i++)); do
        if [ "${_TUI_STYLES[$i]}" != "gap" ] && [ "${_TUI_KEYS[$i]}" = "$1" ]; then
            echo "$i"; return 0
        fi
    done
    return 1
}

_tui_draw_menu() {
    local sel="$1" i n=${#_TUI_KEYS[@]} key label style line
    for ((i = 0; i < n; i++)); do
        key="${_TUI_KEYS[$i]}"; label="${_TUI_LABELS[$i]}"; style="${_TUI_STYLES[$i]}"
        if [ "$style" = "gap" ]; then
            printf '\033[K\n'; continue
        fi
        if [ "$i" = "$sel" ]; then
            if [ "$style" = "danger" ]; then
                printf '\033[41;97m › %2s. %s \033[0m\033[K\n' "$key" "$label"
            else
                printf '\033[42;30m › %2s. %s \033[0m\033[K\n' "$key" "$label"
            fi
        else
            case "$style" in
                primary) printf '   %s%2s.%s %s%s%s\033[K\n' "$C_GREEN" "$key" "$C_RESET" "$C_BOLD" "$label" "$C_RESET" ;;
                danger)  printf '   %s%2s.%s %s\033[K\n' "$C_RED" "$key" "$C_RESET" "$label" ;;
                *)       printf '   %s%2s.%s %s\033[K\n' "$C_BLUE" "$key" "$C_RESET" "$label" ;;
            esac
        fi
    done
    printf '\033[K\n  %s↑/↓ или номер пункта · Enter — выбрать%s\033[K\n' "$C_DIM" "$C_RESET"
    for line in "${_TUI_FOOTER[@]}"; do
        printf '  %s%s%s\033[K\n' "$C_DIM" "$line" "$C_RESET"
    done
}

tui_menu_choose() {
    local __var="$1" init="${2:-1}" n=${#_TUI_KEYS[@]} i sel=0 key rest typed=""
    if [ "$TUI" -eq 0 ] || [ ! -t 0 ] || [ ! -t 1 ]; then
        for ((i = 0; i < n; i++)); do
            [ "${_TUI_STYLES[$i]}" = "gap" ] && { echo ""; continue; }
            printf '  %2s. %s\n' "${_TUI_KEYS[$i]}" "${_TUI_LABELS[$i]}"
        done
        printf '\n  ↑/↓ или номер пункта · Enter — выбрать\n'
        for line in "${_TUI_FOOTER[@]}"; do printf '  %s\n' "$line"; done
        printf '\n'
        read -r key || key=""
        printf -v "$__var" '%s' "$key"
        return 0
    fi

    if i=$(_tui_index_of "$init"); then sel=$i; elif [ "${_TUI_STYLES[0]:-}" = "gap" ]; then sel=$(_tui_next 0 1); fi
    local drawn=0
    printf '\e[?25l'
    trap 'printf "\e[?25h"; exit 130' INT TERM
    while :; do
        if [ "$drawn" -gt 0 ]; then printf '\e[%dA' "$drawn"; fi
        _tui_draw_menu "$sel"
        drawn=$((n + 2 + ${#_TUI_FOOTER[@]}))
        IFS= read -rsn1 key || key=""
        case "$key" in
            $'\e')
                rest=""
                IFS= read -rsn2 -t 0.05 rest || true
                case "$rest" in
                    '[A'|'OA') sel=$(_tui_next "$sel" -1) ;;
                    '[B'|'OB') sel=$(_tui_next "$sel" 1) ;;
                    '[H'|'OH') sel=$(_tui_next -1 1) ;;
                    '[F'|'OF') sel=$(_tui_next "$n" -1) ;;
                    '')
                        if i=$(_tui_index_of "0"); then sel=$i; break; fi
                        ;;
                esac
                typed=""
                ;;
            k) sel=$(_tui_next "$sel" -1); typed="" ;;
            j) sel=$(_tui_next "$sel" 1); typed="" ;;
            q|Q)
                if i=$(_tui_index_of "0"); then sel=$i; break; fi
                ;;
            '')
                if [ -n "$typed" ] && i=$(_tui_index_of "$typed"); then sel=$i; fi
                break
                ;;
            [0-9])
                typed+="$key"
                if i=$(_tui_index_of "$typed"); then sel=$i; fi
                ;;
            *)
                ;;
        esac
    done
    printf '\e[?25h'
    trap - INT TERM
    printf -v "$__var" '%s' "${_TUI_KEYS[$sel]}"
    return 0
}

# ------------------------- helpers -------------------------

headscale_or_none() { :; }

wan_iface() {
    local v
    v=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    [ -n "$v" ] || v=$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    printf '%s' "$v"
}

wan_index() {
    local i idx=1
    for i in $(ls /sys/class/net 2>/dev/null); do
        idx=$((idx + 1))
        [ "$i" = "$WAN" ] && { printf '%s' "$idx"; return 0; }
    done
    printf '2'
}

installed_version() {
    if [ -f "$STATE_FILE" ]; then
        # shellcheck disable=SC1090
        . "$STATE_FILE" 2>/dev/null || true
        printf '%s' "${INSTALLED_VERSION:-unknown}"
        return
    fi
    if [ -x "$ZAPRET_DIR/nfq2/nfqws2" ]; then
        local v
        v=$("$ZAPRET_DIR/nfq2/nfqws2" --version 2>/dev/null | sed -n 's/.* \(v[0-9][^ ]*\).*/\1/p' | head -n1)
        [ -n "$v" ] && { printf '%s' "$v"; return; }
    fi
    printf 'unknown'
}

state_get() {
    local key="$1"
    [ -f "$STATE_FILE" ] || return 1
    # shellcheck disable=SC1090
    ( . "$STATE_FILE" 2>/dev/null; eval "printf '%s' \"\${$key:-}\"" )
}

state_write() {
    local version="$1" strategy="$2" hostlist="$3" udp="$4" last="$5"
    mkdir -p "$STATE_DIR" "$PROFILE_DIR"
    cat > "$STATE_FILE" <<EOF
INSTALLED_VERSION="$version"
STRATEGY="$strategy"
HOSTLIST="$hostlist"
UDP="$udp"
LAST_TEST="$last"
EOF
    chmod 600 "$STATE_FILE"
}

yt_edge_hosts() {
    local f="/run/zapret2-googlevideo-edge" tmp age
    if [ -s "$f" ]; then
        age=$(( $(date +%s) - $(stat -c %Y "$f" 2>/dev/null || echo 0) ))
        if [ "$age" -ge 0 ] && [ "$age" -lt 21600 ]; then
            cat "$f"
            return 0
        fi
    fi
    tmp="/tmp/zapret2-yt-edge.$$"
    curl -4 -sS -A 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36' \
        --connect-timeout 5 --max-time 15 -H 'Accept-Language: en-US,en;q=0.9' \
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ&hl=en&gl=US" -o "$tmp" 2>/dev/null || true
    if [ -s "$tmp" ]; then
        grep -oE 'rr[0-9]+---sn-[a-z0-9-]+\.googlevideo\.com' "$tmp" 2>/dev/null \
            | sort -u | head -n 3 > "$f.tmp.$$" || true
        if [ -s "$f.tmp.$$" ]; then
            mv -f "$f.tmp.$$" "$f" 2>/dev/null || true
        else
            rm -f "$f.tmp.$$" 2>/dev/null || true
        fi
    fi
    rm -f "$tmp" 2>/dev/null || true
    [ -s "$f" ] && cat "$f"
    return 0
}

yt_edge_ok() {
    local max="${1:-8}" hosts h code
    hosts=$(yt_edge_hosts)
    [ -n "$hosts" ] || return 0
    for h in $hosts; do
        code=$(curl -4 -sS -o /dev/null --connect-timeout 4 --max-time "$max" \
            -w '%{http_code}' "https://$h/generate_204" 2>/dev/null || true)
        [ "$code" = "204" ] || return 1
    done
    return 0
}

yt_edge_score() {
    local max="${1:-8}" hosts h out code t ms worst=0
    hosts=$(yt_edge_hosts)
    [ -n "$hosts" ] || { echo 999999; return 0; }
    for h in $hosts; do
        out=$(curl -4 -sS -o /dev/null --connect-timeout 4 --max-time "$max" \
            -w '%{http_code} %{time_total}' "https://$h/generate_204" 2>/dev/null || true)
        code="${out%% *}"
        t="${out#* }"
        [ "$code" = "204" ] || { echo 999999; return 0; }
        ms=$(awk -v t="$t" 'BEGIN { printf "%d", t * 1000 + 0.5 }')
        [ "$ms" -gt "$worst" ] && worst=$ms
    done
    echo "$worst"
}

yt_speed_url() {
    local tmp="/tmp/zapret2-ytpage.$$" path
    curl -4 -sS -A 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36' \
        --connect-timeout 5 --max-time 15 "https://www.youtube.com/" -o "$tmp" 2>/dev/null || true
    path=$(grep -oE '/s/player/[^"'\'' ]+\.js' "$tmp" 2>/dev/null | head -n 1)
    rm -f "$tmp" 2>/dev/null || true
    if [ -n "$path" ]; then
        printf 'https://www.youtube.com%s\n' "$path"
    else
        printf 'https://www.youtube.com/\n'
    fi
}

yt_speed_test() {
    local max="${1:-15}" runs="${YT_SPEED_RUNS:-2}" url label i out code size time speed sum=0 avg avg_mb mbit edge_ms
    url=$(yt_speed_url)
    label="${url#https://}"
    say "Тест скорости YouTube (IPv4, $label, прогонов: $runs)..."
    for i in $(seq 1 "$runs"); do
        out=$(curl -4 -sS -A Mozilla --connect-timeout 5 --max-time "$max" -o /dev/null \
            -w '%{http_code} %{size_download} %{time_total} %{speed_download}' "$url" 2>/dev/null || true)
        set -- $out
        code="${1:-000}"
        size="${2:-0}"
        time="${3:-0}"
        speed="${4:-0}"
        if [ "$code" != "200" ]; then
            fail "www.youtube.com вернул $code"
            return 1
        fi
        printf '  Прогон %s: %.2f МБ за %.2f с, %.2f Мбит/с\n' \
            "$i" "$(awk -v s="$size" 'BEGIN { print s / 1048576 }')" \
            "$time" "$(awk -v s="$speed" 'BEGIN { print s * 8 / 1000000 }')"
        sum=$(awk -v a="$sum" -v b="$speed" 'BEGIN { print a + b }')
    done
    avg=$(awk -v s="$sum" -v n="$runs" 'BEGIN { printf "%.0f", s / n }')
    avg_mb=$(awk -v s="$avg" 'BEGIN { printf "%.2f", s / 1048576 }')
    mbit=$(awk -v s="$avg" 'BEGIN { printf "%.2f", s * 8 / 1000000 }')
    edge_ms=$(yt_edge_score 8)
    say "Средняя скорость: ${avg_mb} МБ/с (${mbit} Мбит/с)"
    if [ "$edge_ms" = "999999" ]; then
        fail "CDN видео (rr*.googlevideo.com): недоступен"
        return 1
    fi
    say "CDN видео (rr*.googlevideo.com): ${edge_ms} ms"
    if [ "$(awk -v s="$avg" 'BEGIN { print (s >= 2097152) ? 1 : 0 }')" = "1" ]; then
        ok "Запас скорости: 1080p+"
    elif [ "$(awk -v s="$avg" 'BEGIN { print (s >= 1048576) ? 1 : 0 }')" = "1" ]; then
        ok "Запас скорости: 1080p"
    elif [ "$(awk -v s="$avg" 'BEGIN { print (s >= 524288) ? 1 : 0 }')" = "1" ]; then
        warn "Запас скорости: ~720p"
    else
        warn "Скорость низкая (<720p) — видео может буферизоваться"
    fi
    return 0
}

yt_test() {
    local max="${1:-10}" failed=0 i url code line edge
    local -a urls=(
        "https://www.youtube.com"
        "https://youtu.be/dQw4w9WgXcQ"
        "https://redirector.googlevideo.com"
    )
    edge=$(yt_edge_hosts | head -n 1)
    [ -n "$edge" ] && urls+=("https://$edge/generate_204")
    local -a pids=()
    local tmpd
    tmpd=$(mktemp -d 2>/dev/null || true)
    if [ -z "$tmpd" ]; then
        tmpd="/tmp/zapret2-yt.$$"
        mkdir -p "$tmpd" 2>/dev/null || true
    fi
    for i in "${!urls[@]}"; do
        url="${urls[$i]}"
        (
            if [ "${url##*/}" = "generate_204" ]; then
                code=$(curl -4 -sS -A Mozilla --connect-timeout 4 --max-time "$max" \
                    -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)
            else
                code=$(curl -4I -Ss -A Mozilla --connect-timeout 4 --max-time "$max" \
                    -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)
            fi
            [ -n "$code" ] || code="000"
            printf '%-38s %s\n' "$url" "$code" > "$tmpd/$i" 2>/dev/null || true
        ) &
        pids+=("$!")
    done
    for i in "${pids[@]}"; do
        wait "$i" 2>/dev/null || true
    done
    for i in "${!urls[@]}"; do
        if [ -f "$tmpd/$i" ]; then
            line=$(cat "$tmpd/$i" 2>/dev/null || true)
            printf '%s\n' "$line"
            code="${line##* }"
            [ "$code" = "000" ] && failed=1
        else
            printf '%-38s %s\n' "${urls[$i]}" "000"
            failed=1
        fi
    done
    rm -rf "$tmpd" 2>/dev/null || true
    return "$failed"
}

yt_ok() {
    local max="${1:-6}" code
    code=$(curl -4I -Ss -A Mozilla --max-time "$max" -o /dev/null -w '%{http_code}' \
        "https://youtu.be/dQw4w9WgXcQ" 2>/dev/null || true)
    [ -n "$code" ] && [ "$code" != "000" ] && [ "${code:0:1}" != "5" ] || return 1
    yt_edge_ok "$max"
}

service_active() {
    systemctl is-active --quiet zapret2 2>/dev/null
}

nft_has_table() {
    nft list table inet zapret2 >/dev/null 2>&1
}

nft_has_udp() {
    nft list table inet zapret2 2>/dev/null | grep -q 'udp dport 443'
}

# ------------------------- check -------------------------

check_server() {
    local fails=0
    say "=== Проверка сервера ==="
    [ "$(id -u)" = "0" ] && ok "root" || { fail "нужен root"; fails=$((fails+1)); }
    if [ -f /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        ok "ОС: ${PRETTY_NAME:-unknown}"
    else
        warn "не найден /etc/os-release"
    fi
    command -v systemctl >/dev/null 2>&1 && ok "systemd" || { fail "systemd не найден"; fails=$((fails+1)); }
    command -v nft >/dev/null 2>&1 && ok "nftables" || { fail "nft не найден"; fails=$((fails+1)); }
    command -v curl >/dev/null 2>&1 && ok "curl" || warn "curl не установлен"
    command -v python3 >/dev/null 2>&1 && ok "python3" || warn "python3 не установлен"
    if command -v ufw >/dev/null 2>&1; then
        ufw status 2>/dev/null | grep -q '^Status: active' && warn "UFW активен (не трогаем)" || ok "UFW неактивен"
    else
        warn "UFW не найден"
    fi
    command -v docker >/dev/null 2>&1 && ok "Docker" || warn "Docker не найден"
    command -v nginx >/dev/null 2>&1 && ok "nginx" || warn "nginx не найден"
    WAN=$(wan_iface)
    if [ -n "$WAN" ]; then ok "WAN: $WAN"; else fail "не определён WAN"; fails=$((fails+1)); fi
    if ip -6 route show default 2>/dev/null | grep -q default; then
        warn "IPv6 default route есть; zapret будет только IPv4"
    else
        ok "IPv6 default route отсутствует"
    fi
    if swapon --show 2>/dev/null | grep -q .; then
        ok "swap: $(swapon --show --noheadings 2>/dev/null | awk '{print $1" "$3}' | tr '\n' ' ')"
    else
        warn "swap отсутствует"
    fi
    if command -v systemctl >/dev/null 2>&1 && systemctl is-enabled nftables 2>/dev/null | grep -q '^enabled'; then
        fail "nftables.service включён — возможен flush ruleset"
        fails=$((fails+1))
    else
        ok "nftables.service не включён"
    fi
    if [ -d "$ZAPRET_DIR" ]; then
        ok "zapret2: $(installed_version) $(service_active && echo active || echo inactive)"
    else
        ok "zapret2 не установлен"
    fi
    [ "$fails" -eq 0 ] && ok "критических проблем нет" || fail "критических проблем: $fails"
    return "$fails"
}

# ------------------------- latest / download -------------------------

latest_release() {
    local api="/tmp/zapret2-api.json"
    rm -f "$api"
    if ! curl -4 -fsSL --max-time 25 "https://api.github.com/repos/bol-van/zapret2/releases/latest" -o "$api" 2>/dev/null; then
        rm -f "$api"
        return 1
    fi
    if ! python3 - "$api" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
tag = d.get("tag_name", "")
tar = ""
sha = ""
digest = ""
for a in d.get("assets", []):
    name = a.get("name", "")
    if name == f"zapret2-{tag}.tar.gz":
        tar = a.get("browser_download_url", "")
        digest = (a.get("digest") or "").replace("sha256:", "")
    elif name == "sha256sum.txt":
        sha = a.get("browser_download_url", "")
if not tag or not tar or not sha:
    sys.exit(1)
print(tag)
print(tar)
print(sha)
print(digest)
PY
    then
        rm -f "$api"
        return 1
    fi
    rm -f "$api"
    return 0
}

download_zapret() {
    local tag="$1" tar_url="$2" sha_url="$3" digest="$4"
    local src="/root/Zapret"
    local tarball="$src/zapret2-${tag}.tar.gz"
    local dir="$src/zapret2-${tag}"
    mkdir -p "$src"
    say "Скачивание zapret2 $tag..." >&2
    if ! curl -4 -fL --retry 3 --connect-timeout 15 -o "$tarball" "$tar_url"; then
        return 1
    fi
    if [ -n "$digest" ]; then
        if ! printf '%s  %s\n' "$digest" "$tarball" | sha256sum -c - >/dev/null 2>&1; then
            fail "sha256 архива не совпал" >&2
            return 1
        fi
    fi
    rm -rf "$dir"
    tar -xzf "$tarball" -C "$src" 2>/dev/null || return 1
    [ -d "$dir" ] || { fail "каталог $dir не найден" >&2; return 1; }
    if [ -f "$dir/sha256sum.txt" ]; then
        if ! (cd "$dir" && sha256sum -c sha256sum.txt >/dev/null 2>&1); then
            fail "sha256 бинарников не совпал" >&2
            return 1
        fi
    fi
    printf '%s' "$dir"
}

install_deps() {
    say "Установка зависимостей..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get -o Acquire::ForceIPv4=true update -qq || return 1
    apt-get -o Acquire::ForceIPv4=true install -y -qq curl wget ca-certificates nftables conntrack \
        dnsutils iproute2 procps python3 iptables ipset >/dev/null || return 1
    return 0
}

# ------------------------- backup -------------------------

backup_all() {
    local bk="$BACKUP_ROOT/$(date '+%Y-%m-%d_%H-%M-%S')"
    mkdir -p "$bk"
    chmod 700 "$bk"
    nft list ruleset > "$bk/nft-before.txt" 2>/dev/null || true
    ufw status verbose > "$bk/ufw-before.txt" 2>/dev/null || true
    [ -f /etc/nginx/conf.d/msk-all.conf ] && cp -a /etc/nginx/conf.d/msk-all.conf "$bk/" 2>/dev/null || true
    [ -f /opt/remnanode/docker-compose.yml ] && cp -a /opt/remnanode/docker-compose.yml "$bk/" 2>/dev/null || true
    [ -f "$CONF" ] && cp -a "$CONF" "$bk/config" 2>/dev/null || true
    [ -f "$HOSTS" ] && cp -a "$HOSTS" "$bk/zapret-hosts-user.txt" 2>/dev/null || true
    systemctl cat zapret2 > "$bk/zapret2.service.txt" 2>/dev/null || true
    printf '%s\n' "$bk"
}

# ------------------------- configure -------------------------

write_hostlist_minimal() {
    mkdir -p "$(dirname "$HOSTS")"
    cat > "$HOSTS" <<'EOF'
youtube.com
www.youtube.com
m.youtube.com
youtu.be
youtube-nocookie.com
youtube.googleapis.com
youtubei.googleapis.com
youtubeembeddedplayer.googleapis.com
ytimg.com
i.ytimg.com
s.ytimg.com
ggpht.com
yt3.ggpht.com
googlevideo.com
EOF
    chmod 644 "$HOSTS" 2>/dev/null || true
}

configure_zapret() {
    [ -f "$CONF" ] || { fail "нет $CONF"; return 1; }
    WAN=$(wan_iface)
    sed -i 's/^FWTYPE=.*/FWTYPE=nftables/' "$CONF"
    sed -i 's/^MODE_FILTER=.*/MODE_FILTER=hostlist/' "$CONF"
    sed -i 's/^FLOWOFFLOAD=.*/FLOWOFFLOAD=none/' "$CONF"
    sed -i 's/^NFQWS2_ENABLE=.*/NFQWS2_ENABLE=1/' "$CONF"
    sed -i 's/^NFQWS2_PORTS_TCP=.*/NFQWS2_PORTS_TCP=80,443/' "$CONF"
    sed -i 's/^NFQWS2_PORTS_UDP=.*/NFQWS2_PORTS_UDP=/' "$CONF"
    sed -i 's/^DISABLE_IPV6=.*/DISABLE_IPV6=1/' "$CONF"
    if [ -n "$WAN" ]; then
        sed -i "s|^IFACE_WAN=.*|IFACE_WAN=$WAN|" "$CONF"
    fi
    # TCP-only: remove QUIC profile line (Hysteria/QUIC is handled by mihomo)
    sed -i '/--filter-udp=443 --filter-l7=quic/d' "$CONF"
    write_hostlist_minimal
    return 0
}

install_override() {
    mkdir -p "$(dirname "$DROPIN")"
    cat > "$DROPIN" <<'EOF'
[Unit]
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
PIDFile=/run/nfqws2_1.pid
Restart=on-failure
RestartSec=3
EOF
    systemctl daemon-reload
    systemctl enable zapret2 >/dev/null 2>&1 || true
}

configure_profile_file() {
    # $1 = file with only --filter-... lines; $2 = strategy label; $3 = save profile/state (1/0)
    local file="$1" label="${2:-manual}" save="${3:-1}" tmp bk
    [ -f "$file" ] || { fail "нет файла $file"; return 1; }
    if ! grep -q -- '--filter-tcp=443' "$file"; then
        fail "в профиле нет строки --filter-tcp=443"
        return 1
    fi
    bk="$BACKUP_ROOT/$(date '+%Y-%m-%d_%H-%M-%S')"
    mkdir -p "$bk" && chmod 700 "$bk"
    cp -a "$CONF" "$bk/config" 2>/dev/null || true
    python3 - "$CONF" "$file" <<'PY'
import re, sys
conf, prof = sys.argv[1], open(sys.argv[2]).read().strip()
s = open(conf).read()
new = 'NFQWS2_OPT="\n' + prof + '\n"'
pat = re.compile(r'^NFQWS2_OPT=".*?"', re.M | re.S)
if pat.search(s):
    s = pat.sub(new, s, count=1)
else:
    s += "\n" + new + "\n"
open(conf, 'w').write(s)
PY
    systemctl reset-failed zapret2 >/dev/null 2>&1 || true
    systemctl restart zapret2
    sleep 2
    if service_active && yt_ok 8; then
        if [ "$save" = "1" ]; then
            mkdir -p "$PROFILE_DIR"
            if [ "$(readlink -f "$file")" != "$(readlink -f "$PROFILE_DIR/$label.conf" 2>/dev/null || true)" ]; then
                cp -a "$file" "$PROFILE_DIR/$label.conf"
            fi
            state_write "$(installed_version)" "$label" "minimal" "off" "$(date '+%F %T')"
            ok "стратегия $label применена"
        fi
        return 0
    fi
    fail "стратегия $label не работает — откат"
    cp -a "$bk/config" "$CONF"
    systemctl reset-failed zapret2 >/dev/null 2>&1 || true
    systemctl restart zapret2 >/dev/null 2>&1 || true
    return 1
}

# ------------------------- install -------------------------

do_install() {
    local force="${1:-0}" tag tar_url sha_url digest src dir answers
    check_server || true
    if [ "$force" != "1" ] && yt_ok 6; then
        ok "YouTube уже доступен, установка не требуется (--force для принудительной)"
        return 0
    fi

    if systemctl is-enabled nftables 2>/dev/null | grep -q '^enabled'; then
        fail "nftables.service включён. Отключите его вручную: systemctl disable nftables"
        return 1
    fi

    install_deps || { fail "не удалось установить зависимости"; return 1; }

    local rel
    rel=$(latest_release) || {
        fail "не удалось получить latest-релиз zapret2"
        say "Проверь доступ к GitHub API или укажи версию вручную."
        return 1
    }
    tag=$(sed -n '1p' <<<"$rel")
    tar_url=$(sed -n '2p' <<<"$rel")
    sha_url=$(sed -n '3p' <<<"$rel")
    digest=$(sed -n '4p' <<<"$rel")
    say "Последняя версия: $tag"

    src=$(download_zapret "$tag" "$tar_url" "$sha_url" "$digest") || return 1
    dir="$src"

    local bk
    bk=$(backup_all)
    say "Бэкап: $bk"

    if [ -d "$ZAPRET_DIR" ]; then
        systemctl stop zapret2 >/dev/null 2>&1 || true
        mv "$ZAPRET_DIR" "$bk/opt-zapret2" || { fail "не удалось отодвинуть старый zapret2"; return 1; }
    fi

    WAN=$(wan_iface)
    [ -n "$WAN" ] || { fail "не удалось определить WAN"; return 1; }
    local wi
    wi=$(wan_index)

    say "Установка zapret2 $tag..."
    answers=$(printf 'Y\n2\nN\n1\n3\nY\nN\n1\n%s\nN\n' "$wi")
    if ! printf '%s' "$answers" | "$dir/install_easy.sh" >>"$LOG" 2>&1; then
        fail "install_easy.sh завершился с ошибкой, смотри $LOG"
        return 1
    fi
    [ -f "$CONF" ] || { fail "после установки нет $CONF"; return 1; }

    configure_zapret || return 1
    install_override
    systemctl restart zapret2
    sleep 3

    if ! service_active; then
        fail "zapret2 не запустился"
        journalctl -u zapret2 -n 30 --no-pager || true
        return 1
    fi
    if ! yt_ok 10; then
        warn "zapret2 установлен, но YouTube пока не проходит проверку"
        state_write "$tag" "default" "minimal" "off" "$(date '+%F %T')"
        return 2
    fi
    state_write "$tag" "default" "minimal" "off" "$(date '+%F %T')"
    ok "zapret2 $tag установлен, YouTube работает"
    return 0
}

# ------------------------- strategy scan -------------------------

parse_candidates() {
    local logfile="$1" out="$2"
    python3 - "$logfile" >"$out" <<'PY'
import sys
lines = open(sys.argv[1], errors="replace").read().splitlines()
seen = set()
for i, line in enumerate(lines):
    marker = "nfqws2 "
    if marker not in line or "curl_test_https" not in line:
        continue
    opts = line.split(marker, 1)[1].strip()
    if not opts.startswith("--"):
        continue
    # Only exact success lines count. "UNAVAILABLE" also contains "AVAILABLE".
    ok = False
    for x in lines[i+1:i+6]:
        x = x.strip()
        if x == "!!!!! AVAILABLE !!!!!":
            ok = True
            break
        if x.startswith("UNAVAILABLE"):
            break
    if ok and opts not in seen:
        seen.add(opts)
        print(opts)
PY
}

build_profile_from_opts() {
    local opts="$1" out="$2" tls_opts
    case " $opts " in
        *" --payload="*) tls_opts="$opts" ;;
        *) tls_opts="--payload=tls_client_hello $opts" ;;
    esac
    cat > "$out" <<EOF
--filter-tcp=80 --filter-l7=http <HOSTLIST_NOAUTO> --payload=http_req --lua-desync=fake:blob=fake_default_http:tcp_md5 --lua-desync=multisplit:pos=method+2 --new
--filter-tcp=443 --filter-l7=tls <HOSTLIST_NOAUTO> $tls_opts
EOF
}

do_scan() {
    [ -d "$ZAPRET_DIR" ] || { fail "zapret2 не установлен"; return 1; }
    local log="$REPORT_DIR/blockcheck-$(date '+%Y-%m-%d_%H-%M-%S').log"
    local cand="/tmp/zapret2-candidates.$$"
    local tmpd="/tmp/zapret2-scan.$$"
    local scan_timeout scan_level edge_host scan_domains
    local total maxc n i ch best_idx best_score score chosen rep
    local -a ok_opts=() ok_prof=() ok_score=()
    scan_timeout="${SCAN_TIMEOUT:-900}"
    scan_level="${SCAN_LEVEL:-veryquick}"
    maxc="${SCAN_MAX_CANDIDATES:-30}"
    mkdir -p "$REPORT_DIR" "$tmpd"
    backup_all >/dev/null
    edge_host=$(yt_edge_hosts | head -n 1)
    if [ -n "$edge_host" ]; then
        scan_domains="$edge_host"
        say "Проверяю CDN видео: $edge_host (youtu.be проверится при отборе)"
    else
        scan_domains="youtu.be"
        warn "не удалось получить rr*.googlevideo.com — проверяю только youtu.be"
    fi
    say "Останавливаю zapret2 и запускаю blockcheck2 (это может занять несколько минут)..."
    systemctl stop zapret2 >/dev/null 2>&1 || true
    systemctl reset-failed zapret2 >/dev/null 2>&1 || true
    trap 'systemctl start zapret2 >/dev/null 2>&1 || true' EXIT
    if command -v timeout >/dev/null 2>&1; then
        timeout "$scan_timeout" env BATCH=1 DOMAINS="$scan_domains" CURL_CMD=1 \
            IPVS=4 SKIP_DNSCHECK=1 SKIP_IPBLOCK=1 ENABLE_HTTP3=0 SCANLEVEL="$scan_level" \
            "$ZAPRET_DIR/blockcheck2.sh" >"$log" 2>&1 || true
    else
        env BATCH=1 DOMAINS="$scan_domains" CURL_CMD=1 \
            IPVS=4 SKIP_DNSCHECK=1 SKIP_IPBLOCK=1 ENABLE_HTTP3=0 SCANLEVEL="$scan_level" \
            "$ZAPRET_DIR/blockcheck2.sh" >"$log" 2>&1 || true
    fi
    systemctl start zapret2 >/dev/null 2>&1 || true
    trap - EXIT
    say "Лог: $log"
    parse_candidates "$log" "$cand"
    if [ ! -s "$cand" ]; then
        rm -rf "$cand" "$tmpd"
        fail "рабочие стратегии в логе не найдены"
        return 1
    fi
    total=$(wc -l < "$cand")
    if [ "$maxc" -gt 0 ] && [ "$maxc" -lt "$total" ]; then
        say "Найдено кандидатов: $total (проверяю первые $maxc, SCAN_MAX_CANDIDATES=0 — все)"
    else
        say "Найдено кандидатов: $total (проверяю все)"
    fi
    n=0
    while IFS= read -r opts; do
        n=$((n + 1))
        [ "$maxc" -gt 0 ] && [ "$n" -gt "$maxc" ] && break
        say "Проверка кандидата $n/$total..."
        build_profile_from_opts "$opts" "$tmpd/$n.conf"
        if configure_profile_file "$tmpd/$n.conf" "scan" 0; then
            score=$(yt_edge_score 8)
            [ -n "$score" ] || score=999999
            ok_opts+=("$opts")
            ok_prof+=("$tmpd/$n.conf")
            ok_score+=("$score")
            say "  OK, CDN видео: ${score} ms"
        fi
    done < "$cand"
    rm -f "$cand"
    if [ "${#ok_opts[@]}" -eq 0 ]; then
        rm -rf "$tmpd"
        fail "ни один кандидат не прошёл проверку"
        return 1
    fi
    best_idx=0
    best_score=${ok_score[0]}
    say ""
    say "Рабочие стратегии:"
    for i in "${!ok_opts[@]}"; do
        say "  $((i + 1)). ${ok_opts[$i]}  [CDN: ${ok_score[$i]} ms]"
        if [ "${ok_score[$i]}" -lt "$best_score" ]; then
            best_score=${ok_score[$i]}
            best_idx=$i
        fi
    done
    say ""
    chosen=$((best_idx + 1))
    if [ "$TUI" -eq 1 ]; then
        chosen=$(ask "Выбери стратегию [1-${#ok_opts[@]}] (Enter — лучшая $chosen)" "$chosen")
        case "$chosen" in ''|*[!0-9]*) chosen=$((best_idx + 1)) ;; esac
        if [ "$chosen" -lt 1 ] || [ "$chosen" -gt "${#ok_opts[@]}" ]; then
            chosen=$((best_idx + 1))
        fi
    fi
    rep="$REPORT_DIR/strategies-$(date '+%Y-%m-%d_%H-%M-%S').txt"
    {
        echo "Лог: $log"
        echo "CDN: $(yt_edge_hosts | tr '\n' ' ')"
        echo
        for i in "${!ok_opts[@]}"; do
            echo "$((i + 1)). ${ok_opts[$i]} [CDN: ${ok_score[$i]} ms]"
        done
        echo
        echo "Выбрана: $chosen"
    } > "$rep" 2>/dev/null || true
    if configure_profile_file "${ok_prof[$((chosen - 1))]}" "auto" 1; then
        say "Выбрана стратегия #$chosen (CDN: ${ok_score[$((chosen - 1))]} ms)"
        say "Список стратегий: $rep"
        rm -rf "$tmpd"
        return 0
    fi
    rm -rf "$tmpd"
    fail "не удалось применить выбранную стратегию"
    return 1
}

edit_strategy() {
    local file="$PROFILE_DIR/manual.conf"
    mkdir -p "$PROFILE_DIR"
    if [ ! -f "$file" ]; then
        cat > "$file" <<'EOF'
--filter-tcp=80 --filter-l7=http <HOSTLIST_NOAUTO> --payload=http_req --lua-desync=fake:blob=fake_default_http:tcp_md5 --lua-desync=multisplit:pos=method+2 --new
--filter-tcp=443 --filter-l7=tls <HOSTLIST_NOAUTO> --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_md5:tcp_seq=-10000 --lua-desync=multidisorder:pos=1,midsld
EOF
    fi
    if ! command -v nano >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::ForceIPv4=true install -y -qq nano >/dev/null 2>&1 || true
    fi
    if command -v nano >/dev/null 2>&1; then
        nano "$file"
    else
        vi "$file"
    fi
    configure_profile_file "$file" "manual" || return 1
}

# ------------------------- status / report -------------------------

status_card() {
    local v s yt udp sw nftst
    [ -n "$WAN" ] || WAN=$(wan_iface)
    if [ -d "$ZAPRET_DIR" ]; then
        v="$(installed_version)"
        service_active && s="${C_GREEN}active${C_RESET}" || s="${C_RED}inactive${C_RESET}"
    else
        v="не установлен"; s="${C_DIM}—${C_RESET}"
    fi
    yt="—"
    if [ -d "$ZAPRET_DIR" ]; then
        yt=$(yt_test 5 | awk '/^https:\/\//{print $2}' | tr '\n' ' ')
    fi
    udp=$( [ -f "$CONF" ] && grep -q '^NFQWS2_PORTS_UDP=.*443' "$CONF" && echo "on" || echo "off" )
    sw=$(swapon --show 2>/dev/null | awk 'NR>1{print $3" "$1}' | tr '\n' ' ')
    [ -n "$sw" ] || sw="нет"
    nftst=$(systemctl is-enabled nftables 2>/dev/null || true)
    [ -n "$nftst" ] || nftst="unknown"
    [ "$nftst" = "disabled" ] || nftst="${C_YELLOW}$nftst${C_RESET}"
    local hostname_short
    hostname_short=$(hostname 2>/dev/null | cut -c1-28)
    card "${C_GREEN}${C_BOLD}ZAPRET2 MANAGER${C_RESET}  ${C_DIM}· v$VERSION${C_RESET}" \
        "Сервер" "${hostname_short:-—}" \
        "WAN" "${WAN:-—}" \
        "Zapret2" "$v" \
        "Сервис" "$s" \
        "Стратегия" "$(state_get STRATEGY 2>/dev/null || echo '—')" \
        "YouTube" "$yt" \
        "UDP/QUIC" "$udp" \
        "Swap" "$sw" \
        "nftables.service" "$nftst"
}

do_status() {
    WAN=$(wan_iface)
    tui_clear
    status_card
    say ""
    if [ -d "$ZAPRET_DIR" ]; then
        say "Хостлист: $(wc -l < "$HOSTS" 2>/dev/null || echo 0) строк"
        say "Проверка YouTube:"
        yt_test 8
        say ""
        say "nft-очереди:"
        nft list table inet zapret2 2>/dev/null | grep -E 'queue|udp' | sed 's/^/  /' || true
    fi
}

do_report() {
    mkdir -p "$REPORT_DIR"
    local f="$REPORT_DIR/report-$(date '+%Y-%m-%d_%H-%M-%S').txt"
    {
        echo "zapret2-manager report $(date)"
        echo "host: $(hostname 2>/dev/null)"
        echo "wan: $(wan_iface)"
        echo
        check_server 2>&1 || true
        echo
        do_status 2>&1 || true
        echo
        systemctl cat zapret2 2>/dev/null || true
        echo
        cat "$CONF" 2>/dev/null | grep -E '^(FWTYPE|MODE_FILTER|DISABLE_IPV6|IFACE_WAN|NFQWS2_ENABLE|NFQWS2_PORTS_TCP|NFQWS2_PORTS_UDP|FLOWOFFLOAD)=' || true
    } > "$f"
    chmod 600 "$f"
    ok "Отчёт: $f"
}

# ------------------------- swap -------------------------

swap_summary() {
    local s
    s=$(swapon --show --noheadings 2>/dev/null | awk '{print $1" "$3}' | tr '\n' ' ')
    [ -n "$s" ] && printf '%s' "$s" || printf 'нет'
}

auto_swap_gb() {
    local ram
    ram=$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
    if [ -z "$ram" ] || [ "$ram" -le 2048 ]; then
        printf '2'
    elif [ "$ram" -le 4096 ]; then
        printf '4'
    elif [ "$ram" -le 8192 ]; then
        printf '4'
    else
        printf '8'
    fi
}

configure_swap() {
    local spec="${1:-auto}" size_gb free_mb need_mb
    if [ "$spec" = "auto" ]; then
        size_gb=$(auto_swap_gb)
    else
        size_gb="$spec"
    fi
    case "$size_gb" in
        ''|*[!0-9]*) fail "размер swap должен быть числом ГБ"; return 1 ;;
    esac
    if [ "$size_gb" -lt 1 ] || [ "$size_gb" -gt 32 ]; then
        fail "размер swap должен быть от 1 до 32 ГБ"
        return 1
    fi
    free_mb=$(df -Pm / 2>/dev/null | awk 'NR==2{print $4}')
    need_mb=$((size_gb * 1024 + 256))
    if [ -n "$free_mb" ] && [ "$free_mb" -lt "$need_mb" ]; then
        fail "недостаточно места на /: свободно ${free_mb} МБ, нужно ~${need_mb} МБ"
        return 1
    fi

    if swapon --show=NAME --noheadings 2>/dev/null | grep -qx '/swapfile'; then
        swapoff /swapfile 2>/dev/null || { fail "не удалось отключить старый /swapfile"; return 1; }
    fi
    rm -f /swapfile
    if ! fallocate -l "${size_gb}G" /swapfile 2>/dev/null; then
        dd if=/dev/zero of=/swapfile bs=1M count=$((size_gb * 1024)) status=none || { fail "не удалось создать /swapfile"; return 1; }
    fi
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null 2>&1 || { fail "mkswap не удался"; return 1; }
    swapon /swapfile 2>/dev/null || { fail "swapon не удался"; return 1; }

    if grep -q '^/swapfile[[:space:]]' /etc/fstab 2>/dev/null; then
        sed -i '/^\/swapfile[[:space:]]/d' /etc/fstab
    fi
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
    echo 'vm.swappiness=10' > /etc/sysctl.d/99-swappiness.conf
    sysctl -p /etc/sysctl.d/99-swappiness.conf >/dev/null 2>&1 || true

    ok "swap ${size_gb}G создан"
    swapon --show
    free -h | head -n 3
}

swap_menu() {
    local c size
    while :; do
        tui_clear
        status_card
        say ""
        say "Swap сейчас: $(swap_summary)"
        say "Размер автоматически: $(auto_swap_gb) ГБ"
        tui_menu_reset
        tui_menu_add 1 "Автоматически ($(auto_swap_gb) ГБ)"
        tui_menu_add 2 "Вручную (размер в ГБ)"
        tui_menu_add 0 "Назад"
        tui_menu_footer "Быстрый запуск: zapret2 доступен из любой точки системы"
        tui_menu_footer "Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/zapret2-manager.md"
        tui_menu_choose c 1
        case "$c" in
            1) configure_swap auto; pause ;;
            2)
                size=$(ask "Размер swap в ГБ" "$(auto_swap_gb)")
                [ -n "$size" ] && configure_swap "$size"
                pause
                ;;
            0) return 0 ;;
        esac
    done
}

# ------------------------- rollback / uninstall -------------------------

rollback_last() {
    local bk
    bk=$(ls -1dt "$BACKUP_ROOT"/* 2>/dev/null | head -n1 || true)
    [ -n "$bk" ] && [ -f "$bk/config" ] || { fail "нет бэкапа конфига"; return 1; }
    cp -a "$bk/config" "$CONF"
    [ -f "$bk/zapret-hosts-user.txt" ] && cp -a "$bk/zapret-hosts-user.txt" "$HOSTS"
    systemctl restart zapret2 >/dev/null 2>&1 || true
    sleep 2
    if service_active && yt_ok 8; then
        state_write "$(installed_version)" "rollback" "minimal" "off" "$(date '+%F %T')"
        ok "Откат выполнен, YouTube работает"
    else
        fail "после отката YouTube не работает"
        return 1
    fi
}

do_uninstall() {
    confirm "Удалить zapret2 полностью?" "N" || return 0
    systemctl stop zapret2 >/dev/null 2>&1 || true
    systemctl disable zapret2 >/dev/null 2>&1 || true
    rm -f "$DROPIN"
    rm -f /etc/systemd/system/zapret2.service /usr/lib/systemd/system/zapret2.service /lib/systemd/system/zapret2.service
    systemctl daemon-reload
    rm -rf "$ZAPRET_DIR"
    ok "zapret2 удалён. Бэкапы сохранены в $BACKUP_ROOT"
}

# ------------------------- menu -------------------------

strategy_menu() {
    local c
    while :; do
        tui_clear
        status_card
        say ""
        tui_menu_reset
        tui_menu_add 1 "Проверить текущую стратегию и скорость"
        tui_menu_add 2 "Подобрать / выбрать стратегию (blockcheck2)"
        tui_menu_add 3 "Редактировать вручную (nano)"
        tui_menu_add 4 "Применить профиль из файла"
        tui_menu_add 0 "Назад"
        tui_menu_footer "Быстрый запуск: zapret2 доступен из любой точки системы"
        tui_menu_footer "Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/zapret2-manager.md"
        tui_menu_choose c 1
        case "$c" in
            1) tui_clear; say "Проверка YouTube (IPv4, таймаут до 8 с)..."; say ""; yt_test 8; say ""; yt_speed_test 15; pause ;;
            2) do_scan; pause ;;
            3) edit_strategy; pause ;;
            4)
                local f
                f=$(ask "Путь к файлу профиля" "")
                [ -n "$f" ] && configure_profile_file "$f" "custom" || true
                pause
                ;;
            0) return 0 ;;
        esac
    done
}

main_menu() {
    local c
    while :; do
        tui_clear
        status_card
        say ""
        tui_menu_reset
        tui_menu_add 1 "Проверить сервер"
        tui_menu_add 2 "Проверить YouTube и скорость"
        tui_menu_add 3 "Установить / обновить zapret2" primary
        tui_menu_add 4 "Стратегии"
        tui_menu_add 5 "Показать статус"
        tui_menu_add 6 "Настроить swap"
        tui_menu_add 7 "Отчёт"
        tui_menu_add 8 "Удалить / откатить" danger
        tui_menu_add 0 "Выход"
        tui_menu_footer "Быстрый запуск: zapret2 доступен из любой точки системы"
        tui_menu_footer "Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/zapret2-manager.md"
        tui_menu_choose c 1
        case "$c" in
            1) tui_clear; check_server; pause ;;
            2)
                tui_clear
                if [ -d "$ZAPRET_DIR" ]; then
                    say "Проверка YouTube (IPv4, таймаут до 8 с)..."
                    say ""
                    yt_test 8
                else
                    warn "zapret2 не установлен — проверяю YouTube напрямую, без обхода DPI"
                    say "Проверка YouTube (IPv4, таймаут до 5 с)..."
                    say ""
                    yt_test 5
                fi
                say ""
                yt_speed_test 15
                pause
                ;;
            3)
                if [ -d "$ZAPRET_DIR" ] && yt_ok 6; then
                    if confirm "YouTube уже доступен. Установить принудительно?" "N"; then
                        do_install 1
                    fi
                else
                    do_install 0
                fi
                pause
                ;;
            4) strategy_menu ;;
            5) do_status; pause ;;
            6) swap_menu ;;
            7) tui_clear; do_report; pause ;;
            8)
                local u
                tui_clear
                status_card
                say ""
                tui_menu_reset
                tui_menu_add 1 "Откатить последнюю стратегию"
                tui_menu_add 2 "Удалить zapret2 полностью" danger
                tui_menu_add 0 "Назад"
                tui_menu_footer "Быстрый запуск: zapret2 доступен из любой точки системы"
                tui_menu_footer "Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/zapret2-manager.md"
                tui_menu_choose u 1
                case "$u" in
                    1) rollback_last; pause ;;
                    2) do_uninstall; pause ;;
                esac
                ;;
            0) exit 0 ;;
        esac
    done
}

install_self() {
    local src target short
    src=$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")
    target="/usr/local/sbin/zapret2-manager"
    short="/usr/local/sbin/zapret2"
    mkdir -p /usr/local/sbin 2>/dev/null || true
    if [ "$src" != "$(readlink -f "$target" 2>/dev/null || true)" ] && [ -f "$src" ]; then
        install -m 700 "$src" "$target" 2>/dev/null || true
    fi
    if [ -x "$target" ]; then
        ln -sf "$target" "$short" 2>/dev/null || true
    fi
}

usage() {
    cat <<EOF
zapret2-manager $VERSION
short command: zapret2

Usage:
  zapret2-manager.sh                 interactive menu
  zapret2-manager.sh check           check server, change nothing
  zapret2-manager.sh test            test YouTube
  zapret2-manager.sh speed           test YouTube throughput
  zapret2-manager.sh status          status
  zapret2-manager.sh install         install/update latest zapret2
  zapret2-manager.sh install --force install even if YouTube works
  zapret2-manager.sh scan            blockcheck2, test video CDN, pick best strategy
  zapret2-manager.sh edit            edit manual strategy in nano
  zapret2-manager.sh swap [auto|GB]  configure swap
  zapret2-manager.sh apply FILE      apply profile file
  zapret2-manager.sh rollback        rollback last config
  zapret2-manager.sh uninstall       remove zapret2
  zapret2-manager.sh report          write report
EOF
}

# ------------------------- main -------------------------

[ "$TUI" -eq 1 ] && mkdir -p "$REPORT_DIR"
exec 9>"$LOCK" || true
if command -v flock >/dev/null 2>&1; then
    flock -n 9 || die "уже запущен другой экземпляр"
fi

[ "$(id -u)" = "0" ] && install_self

case "${1:-}" in
    "") main_menu ;;
    check) check_server ;;
    test)
        say "Проверка YouTube (IPv4, таймаут до 10 с)..."
        yt_test 10
        ;;
    speed) yt_speed_test 15 ;;
    status) do_status ;;
    install)
        shift || true
        force=0
        [ "${1:-}" = "--force" ] && force=1
        do_install "$force"
        ;;
    scan) do_scan ;;
    swap)
        shift || true
        if [ -n "${1:-}" ]; then configure_swap "$1"; else swap_menu; fi
        ;;
    edit) edit_strategy ;;
    apply) shift || true; [ -n "${1:-}" ] || die "укажи файл"; configure_profile_file "$1" "${2:-custom}" ;;
    rollback) rollback_last ;;
    uninstall) do_uninstall ;;
    report) do_report ;;
    help|--help|-h) usage ;;
    *) usage; exit 1 ;;
esac
