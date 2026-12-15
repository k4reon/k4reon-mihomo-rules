#!/bin/sh
# ============================================================
#  SSClash: установка SSClash-Go или SSClash 4 (OpenWrt)
#
#  Сам определяет ветку OpenWrt и архитектуру:
#    23.05 / 24.10  -> opkg, .ipk
#    25.12          -> apk, .apk
#    архитектура    -> aarch64 (arm64)
#
#  SSClash 4 ставится из зеркала в этом репозитории (GPL-2.0).
#  SSClash-Go — только по официальным ссылкам через зеркала-прокси
#  (лицензия запрещает перепубликацию), с проверкой sha256.
#  Ядро Mihomo ставится отдельным шагом и общее для обеих версий.
#
#  СТАТУС: в разработке. SSClash 4 работает из зеркала; SSClash-Go
#  зависит от доступа к GitHub (бесплатные прокси слишком медленные).
#
#  Запуск (дальше скрипт спросит):
#    sh install-ssclash.sh
#
#  Без вопросов:
#    sh install-ssclash.sh --go --yes     # SSClash-Go
#    sh install-ssclash.sh --ss4 --yes    # SSClash 4
#    sh install-ssclash.sh --go --client --yes   # только клиент
#    sh install-ssclash.sh --go --client-update --yes  # обновить клиент (без профилей)
#    sh install-ssclash.sh --go --core --yes     # только ядро
#    sh install-ssclash.sh --go --core --yes --upx  # ядро сжатое UPX (меньше flash)
#    sh install-ssclash.sh --go --core --yes --force  # переустановить ту же версию
#    sh install-ssclash.sh --status       # состояние
#    sh install-ssclash.sh --memory       # лимиты памяти GOGC/GOMEMLIMIT
#    sh install-ssclash.sh --profiles     # обновить профили конфигурации
#    sh install-ssclash.sh --dry-run      # только план
#    sh install-ssclash.sh --ss4 --uninstall
#    sh install-ssclash.sh --go --uninstall --purge   # вместе с /opt/clash
#
#  Сервис SSClash 4 после установки остаётся выключенным:
#  включите его в LuCI -> Services -> SSClash.
# ============================================================

set -u

DRY_RUN=0
ASSUME_YES=0
STATUS_ONLY=0
UNINSTALL=0
FORCE=0
MEMORY_ONLY=0
PURGE=0
PROFILES_ONLY=0
USE_UPX=0
VARIANT=""
MODE="full"
FROM_DIR=""
CORE_SELECT=""
WEB_PASSWORD=""
SS4_PROFILE=""
INSTALL_MODE=""

say() { printf '%s\n' "$*"; }
die() { printf 'ОШИБКА: %s\n' "$*"; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)   DRY_RUN=1 ;;
        --yes|-y)    ASSUME_YES=1 ;;
        --force)     FORCE=1 ;;
        --status)    STATUS_ONLY=1 ;;
        --memory)    MEMORY_ONLY=1 ;;
        --profiles)  PROFILES_ONLY=1 ;;
        --uninstall) UNINSTALL=1 ;;
        --purge)     PURGE=1 ;;
        --go)        VARIANT="go" ;;
        --ss4)       VARIANT="ss4" ;;
        --client)    MODE="client" ;;
        --client-update) MODE="client-update" ;;
        --core)      MODE="core" ;;
        --core-version) CORE_SELECT="${2:-}"; shift ;;
        --core-version=*) CORE_SELECT="${1#*=}" ;;
        --web-password) WEB_PASSWORD="${2:-}"; shift ;;
        --web-password=*) WEB_PASSWORD="${1#*=}" ;;
        --ss4-profile) SS4_PROFILE="${2:-}"; shift ;;
        --ss4-profile=*) SS4_PROFILE="${1#*=}" ;;
        --from)      FROM_DIR="${2:-}"; shift ;;
        --from=*)    FROM_DIR="${1#*=}" ;;
        --upx)       USE_UPX=1 ;;
        --help|-h)
            sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) die "неизвестный аргумент: $1" ;;
    esac
    shift
done

# ---------------- версии и адреса --------------------------------

GO_VER="7.7.6"
GO_TAG="v7.7.6"
GO_SHA="c1243a836211a8bbaa534a2562868ef53410df5f4853f763c515c6538b9c392e"
GO_SVC_SHA="94bc78bda8b041e89df5b7d81d7b797689224a50f5d554b08276d67d6e61a76a"
GO_VERSION_CHECKED=0

SS4_VER="4.7.1"
SS4_TAG="v4.7.1"
SS4_APK="luci-app-ssclash-4.7.1-r1.apk"
SS4_IPK="luci-app-ssclash_4.7.1-r1_all.ipk"
SS4_APK_SHA="e8d4f416654792e7541442eb91b751c38d534448301e0c8706bf6f5c6d18074d"
SS4_IPK_SHA="b61c19cd752013208e50107359ad782560b46e554045985e7a2cc3e0182d11f5"

CORE_DEFAULT="v1.19.35"
CORE_DEFAULT_SHA="c905e5b269be631c0b0335ea23e26693d168f01ffc6bedcd818f6e7fa86fcf94"
CORE_LATEST="$CORE_DEFAULT"
CORE_LATEST_SHA="$CORE_DEFAULT_SHA"
CORE_VERSION_CHECKED=0
CORE_VER="$CORE_DEFAULT"
CORE_FILE="mihomo-linux-arm64-$CORE_VER.gz"
CORE_SHA="$CORE_DEFAULT_SHA"

REPO="https://github.com/k4reon/k4reon-mihomo-rules"
RAW_BASE="https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main"
JSD_BASE="https://cdn.jsdelivr.net/gh/k4reon/k4reon-mihomo-rules@main"
GO_BASE="https://github.com/zerolabnet/SSClash-Go/releases/download/$GO_TAG"
SS4_BASE="https://github.com/zerolabnet/SSClash/releases/download/$SS4_TAG"
CORE_BASE="https://github.com/MetaCubeX/mihomo/releases/download/$CORE_VER"
PROXIES="https://ghproxy.net/ https://gh-proxy.com/ https://ghfast.top/"

CLASH_DIR="/opt/clash"
CLASH_BIN="$CLASH_DIR/bin/clash"

# ---------------- окружение --------------------------------------

[ -f /etc/openwrt_release ] || die "не похоже на OpenWrt."
. /etc/openwrt_release

case "$DISTRIB_RELEASE" in
    23.05*|24.10*) ;;
    25.12*) ;;
    *) die "поддерживаются OpenWrt 23.05, 24.10 и 25.12 (у вас $DISTRIB_RELEASE)." ;;
esac

case "$DISTRIB_ARCH" in
    aarch64*) ARCH="arm64" ;;
    *) die "пока поддерживается только aarch64/arm64 (у вас $DISTRIB_ARCH)." ;;
esac

PM=""
if command -v apk >/dev/null 2>&1; then
    PM="apk"
elif command -v opkg >/dev/null 2>&1; then
    PM="opkg"
else
    die "не найден apk или opkg."
fi

if [ "$PM" = "apk" ]; then
    SS4_FILE="$SS4_APK"
    SS4_SHA="$SS4_APK_SHA"
else
    SS4_FILE="$SS4_IPK"
    SS4_SHA="$SS4_IPK_SHA"
fi

# ---------------- helpers ----------------------------------------

fetch() {
    # fetch <output> <url> [<url> ...]
    # На части роутеров curl не умеет GitHub (TLS/SNI), а wget/uclient-fetch
    # работает. Поэтому пробуем оба инструмента для каждого URL.
    out="$1"; shift
    for url in "$@"; do
        for tool in curl wget uclient-fetch; do
            case "$tool" in
                curl)          command -v curl >/dev/null 2>&1 || continue ;;
                wget)          command -v wget >/dev/null 2>&1 || continue ;;
                uclient-fetch) command -v uclient-fetch >/dev/null 2>&1 || continue ;;
            esac
            rm -f "$out"
            (
                unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
                case "$tool" in
                    curl)
                        curl -fsSL --retry 2 --connect-timeout 15 --max-time 300 \
                            --speed-limit 8192 --speed-time 25 -o "$out" "$url" 2>/dev/null
                        ;;
                    wget)
                        wget -q -T 90 -O "$out" "$url" 2>/dev/null
                        ;;
                    uclient-fetch)
                        uclient-fetch -q -T 90 -O "$out" "$url" 2>/dev/null
                        ;;
                esac
            )
            if [ -s "$out" ] && ! head -c 200 "$out" | grep -qi '<html'; then
                return 0
            fi
        done
    done
    rm -f "$out"
    return 1
}

fetch_github() {
    # fetch_github <output> <https://github.com/...>
    out="$1"; url="$2"
    set -- "$url"
    for p in $PROXIES; do set -- "$@" "$p$url"; done
    fetch "$out" "$@"
}

fetch_resume() {
    # fetch_resume <output> <url> [<url> ...] — докачка при обрыве.
    out="$1"; shift
    tries=0
    while [ "$tries" -lt 8 ]; do
        tries=$((tries + 1))
        for url in "$@"; do
            for tool in curl wget uclient-fetch; do
                command -v "$tool" >/dev/null 2>&1 || continue
                rc=1
                (
                    unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
                    case "$tool" in
                        curl)
                            if [ -s "$out" ]; then
                                curl -fsSL -C - --connect-timeout 15 --max-time 600 \
                                    --speed-limit 1024 --speed-time 60 \
                                    -o "$out" "$url" 2>/dev/null
                            else
                                curl -fsSL --connect-timeout 15 --max-time 600 \
                                    --speed-limit 1024 --speed-time 60 \
                                    -o "$out" "$url" 2>/dev/null
                            fi
                            ;;
                        wget)
                            wget -c -T 60 -O "$out" "$url" 2>/dev/null
                            ;;
                        uclient-fetch)
                            uclient-fetch -q -T 60 -O "$out" "$url" 2>/dev/null
                            ;;
                    esac
                )
                rc=$?
                if [ "$rc" -eq 0 ] && [ -s "$out" ] \
                   && ! head -c 200 "$out" | grep -qi '<html'; then
                    return 0
                fi
            done
        done
        sleep 1
    done
    rm -f "$out"
    return 1
}

fetch_github_resume() {
    # fetch_github_resume <output> <https://github.com/...>
    out="$1"; url="$2"
    set -- "$url"
    for p in $PROXIES; do set -- "$@" "$p$url"; done
    fetch_resume "$out" "$@"
}

fetch_meta() {
    # fetch_meta <url> [<url> ...] -> stdout
    # Короткие таймауты: это только проверка версии, а не загрузка файлов.
    for url in "$@"; do
        for tool in curl wget uclient-fetch; do
            case "$tool" in
                curl)          command -v curl >/dev/null 2>&1 || continue ;;
                wget)          command -v wget >/dev/null 2>&1 || continue ;;
                uclient-fetch) command -v uclient-fetch >/dev/null 2>&1 || continue ;;
            esac
            out="$(
                unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
                case "$tool" in
                    curl)
                        curl -fsSL --connect-timeout 5 --max-time 10 "$url" 2>/dev/null
                        ;;
                    wget)
                        wget -q -T 10 -O - "$url" 2>/dev/null
                        ;;
                    uclient-fetch)
                        uclient-fetch -q -T 10 -O - "$url" 2>/dev/null
                        ;;
                esac
            )" || out=""
            if [ -n "$out" ]; then
                printf '%s' "$out"
                return 0
            fi
        done
    done
    return 1
}

resolve_go_version() {
    # Узнаём последнюю версию SSClash-Go без GitHub API, если возможно.
    # releases/latest отдаёт redirect на /releases/tag/vX.Y.Z и не упирается
    # в лимит анонимных запросов API.
    [ "$GO_VERSION_CHECKED" -eq 1 ] && return 0
    GO_VERSION_CHECKED=1

    latest=""
    if command -v curl >/dev/null 2>&1; then
        final="$(curl -sIL --connect-timeout 5 --max-time 10 \
            -o /dev/null -w '%{url_effective}' \
            https://github.com/zerolabnet/SSClash-Go/releases/latest 2>/dev/null)" || final=""
        case "$final" in
            */tag/v[0-9]*) latest="${final##*/tag/}" ;;
        esac
    fi

    if [ -z "$latest" ]; then
        meta="$(fetch_meta https://api.github.com/repos/zerolabnet/SSClash-Go/releases/latest)" || meta=""
        latest="$(printf '%s' "$meta" \
            | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
            | head -n1)"
    fi

    case "$latest" in
        v[0-9]*) ;;
        *)
            say "  не удалось проверить последнюю версию SSClash-Go — использую $GO_VER"
            return 0
            ;;
    esac

    GO_TAG="$latest"
    GO_VER="${latest#v}"
    GO_BASE="https://github.com/zerolabnet/SSClash-Go/releases/download/$GO_TAG"

    sums_url="https://github.com/zerolabnet/SSClash-Go/releases/download/$GO_TAG/sha256sums.txt"
    set -- "$sums_url"
    for p in $PROXIES; do set -- "$@" "$p$sums_url"; done
    sums="$(fetch_meta "$@")" || sums=""
    if [ -n "$sums" ]; then
        GO_SHA="$(printf '%s\n' "$sums" | awk -v f="ssclash-linux-$ARCH" '$2 == f {print $1; exit}')"
        GO_SVC_SHA="$(printf '%s\n' "$sums" | awk -v f="ssclash-openwrt-service.tar.gz" '$2 == f {print $1; exit}')"
    else
        GO_SHA=""
        GO_SVC_SHA=""
        say "  предупреждение: sha256sums.txt для $GO_VER не получен — проверка SHA пропущена"
    fi
}

check_sha() {
    [ -n "$2" ] || { say "  предупреждение: SHA для $1 неизвестна, проверка пропущена"; return 0; }
    actual="$(sha256sum "$1" 2>/dev/null | awk '{print $1}')"
    [ "$actual" = "$2" ] || die "не совпала контрольная сумма: $1"
}

pkg_installed() {
    if [ "$PM" = "apk" ]; then
        apk list -I 2>/dev/null | grep -q "^$1-[0-9]"
    else
        opkg list-installed 2>/dev/null | grep -q "^$1 "
    fi
}

pkg_version() {
    if [ "$PM" = "apk" ]; then
        apk list -I 2>/dev/null \
            | sed -n "s/^$1-\([0-9][^ ]*\) .*/\1/p" \
            | head -n1
    else
        opkg list-installed 2>/dev/null \
            | sed -n "s/^$1 - \(.*\)$/\1/p" \
            | head -n1
    fi
}

go_installed() { [ -x /opt/clash/bin/ssclash ]; }
ss4_installed() { pkg_installed luci-app-ssclash; }

service_running() {
    ubus call service list "{\"name\":\"$1\"}" 2>/dev/null | grep -q '"running": true'
}

go_version() {
    [ -x /opt/clash/bin/ssclash ] || return 0
    v="$(/opt/clash/bin/ssclash version 2>&1 | head -n1)"
    case "$v" in
        *version=*) v="${v#*version=}" ;;
    esac
    v="$(printf '%s' "$v" | grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
    printf '%s' "${v#v}"
}

core_version() {
    [ -x "$CLASH_BIN" ] || return 0
    "$CLASH_BIN" -v 2>/dev/null | grep -o 'v[0-9][0-9.]*' | head -n1
}

core_sha_for_version() {
    case "$1" in
        v1.19.24) printf '%s' "6d4a278e7ace1016f23d7245f6f8911f6f7a4adfba2095704473d937e1911840" ;;
        v1.19.25) printf '%s' "0d2f19c4bf30121feff4ca51a1a5ddd7837ee1f9faaf930ca83533bca51e8b34" ;;
        v1.19.30) printf '%s' "58896873736d28628f66de3677c8654fa0f180662523148e136cff4f6e890069" ;;
        v1.19.31) printf '%s' "9e0f11afbf38426b8bd88fdc594678f8161c57eccb4e1b77acb12b493904f1d4" ;;
        v1.19.34) printf '%s' "daaf78a6240a282cdfd75bcbf98fe321f6bd52765cc29e79f344191198f0b50f" ;;
        v1.19.35) printf '%s' "$CORE_DEFAULT_SHA" ;;
        *) return 1 ;;
    esac
}

set_core_meta() {
    CORE_VER="$1"
    CORE_SHA="$2"
    CORE_FILE="mihomo-linux-arm64-$CORE_VER.gz"
    CORE_BASE="https://github.com/MetaCubeX/mihomo/releases/download/$CORE_VER"
}

use_latest_core() {
    if [ -n "$CORE_SELECT" ]; then
        set_core "$CORE_SELECT"
        return 0
    fi
    resolve_core_version
    set_core_meta "$CORE_LATEST" "$CORE_LATEST_SHA"
}

resolve_core_version() {
    # Последняя версия ядра Mihomo: берём tag из releases/latest.
    # SHA-256 для известных версий зашит в скрипт; для новых версий —
    # digest файла mihomo-linux-arm64-vX.Y.Z.gz из GitHub API.
    [ "$CORE_VERSION_CHECKED" -eq 1 ] && return 0
    CORE_VERSION_CHECKED=1

    latest=""
    if command -v curl >/dev/null 2>&1; then
        final="$(curl -sIL --connect-timeout 5 --max-time 10 \
            -o /dev/null -w '%{url_effective}' \
            https://github.com/MetaCubeX/mihomo/releases/latest 2>/dev/null)" || final=""
        case "$final" in
            */tag/v[0-9]*) latest="${final##*/tag/}" ;;
        esac
    fi

    meta=""
    meta_flat=""
    if [ -z "$latest" ]; then
        meta="$(fetch_meta https://api.github.com/repos/MetaCubeX/mihomo/releases/latest)" || meta=""
        if [ -n "$meta" ]; then
            # GitHub API отдаёт JSON с пробелами/переносами (или компактно);
            # убираем пробелы, чтобы разбор не зависел от форматирования.
            meta_flat="$(printf '%s' "$meta" | tr -d ' \t\r\n')"
            latest="$(printf '%s' "$meta_flat" | tr ',{}' '\n\n\n' \
                | sed -n 's/^"tag_name":"\([^"]*\)"$/\1/p' | head -n1)"
            case "$latest" in
                v[0-9]*) ;;
                *) latest="" ;;
            esac
        fi
    fi

    case "$latest" in
        v[0-9]*) ;;
        *)
            say "  не удалось проверить последнюю версию ядра Mihomo — использую $CORE_DEFAULT"
            return 0
            ;;
    esac

    sha="$(core_sha_for_version "$latest" || true)"
    if [ -z "$sha" ]; then
        if [ -z "$meta" ]; then
            meta="$(fetch_meta https://api.github.com/repos/MetaCubeX/mihomo/releases/latest)" || meta=""
        fi
        asset="mihomo-linux-arm64-$latest.gz"
        if [ -n "$meta" ]; then
            [ -n "$meta_flat" ] || meta_flat="$(printf '%s' "$meta" | tr -d ' \t\r\n')"
            sha="$(printf '%s' "$meta_flat" | tr ',{}' '\n\n\n' \
                | awk -v name="\"name\":\"$asset\"" '
                    $0 == name { found=1; next }
                    found && /"digest":/ {
                        s=$0
                        sub(/.*"sha256:/, "", s)
                        sub(/".*/, "", s)
                        print s
                        exit
                    }')"
        fi
    fi

    if [ -n "$sha" ] && [ "${#sha}" -eq 64 ]; then
        case "$sha" in
            *[!0-9a-f]*) sha="" ;;
        esac
    else
        sha=""
    fi

    if [ -z "$sha" ]; then
        say "  не удалось проверить SHA-256 ядра $latest — использую $CORE_DEFAULT"
        return 0
    fi

    CORE_LATEST="$latest"
    CORE_LATEST_SHA="$sha"
    return 0
}

set_core() {
    ver="$1"
    case "$ver" in
        v*) ;;
        *)  ver="v$ver" ;;
    esac
    sha="$(core_sha_for_version "$ver")" || die "неизвестная версия ядра: $ver"
    set_core_meta "$ver" "$sha"
}

choose_core() {
    if [ -n "$CORE_SELECT" ]; then
        set_core "$CORE_SELECT"
        return 0
    fi
    resolve_core_version
    say ""
    say "Выберите ядро Mihomo:"
    say "  1) v1.19.24 — 31,9 МБ (база, без Tailscale/OpenVPN/ZeroTier/EasyTier)"
    say "  2) v1.19.25 — 41,1 МБ (+ Tailscale, OpenVPN, GOST)"
    say "  3) v1.19.30 — 44,4 МБ (+ ZeroTier, AmneziaWG)"
    say "  4) v1.19.31 — 54,6 МБ (+ EasyTier)"
    say "  5) v1.19.34 — 54,7 МБ"
    say "  6) $CORE_LATEST — последняя"
    say "  0) Отмена"
    printf 'Выбор: '
    read c
    case "$c" in
        1) set_core v1.19.24 ;;
        2) set_core v1.19.25 ;;
        3) set_core v1.19.30 ;;
        4) set_core v1.19.31 ;;
        5) set_core v1.19.34 ;;
        6) set_core_meta "$CORE_LATEST" "$CORE_LATEST_SHA" ;;
        *) say "Отменено."; return 1 ;;
    esac
    say "  выбрано: $CORE_VER"
    return 0
}

# Размер выбранного ядра в МБ (для проверки места до загрузки).
core_size_mb() {
    case "$CORE_VER" in
        v1.19.24) printf '%s' 32 ;;
        v1.19.25) printf '%s' 41 ;;
        v1.19.30) printf '%s' 45 ;;
        v1.19.31) printf '%s' 55 ;;
        *)        printf '%s' 55 ;;
    esac
}

normalize_ss4_profile() {
    [ -n "$SS4_PROFILE" ] || return 0
    case "$SS4_PROFILE" in
        direct|d) SS4_PROFILE="full-direct" ;;
        proxy|p)  SS4_PROFILE="full-proxy" ;;
        full-direct|full-proxy|lite-direct|lite-proxy) ;;
        *) die "неизвестный профиль SSClash 4: $SS4_PROFILE (full-direct|full-proxy|lite-direct|lite-proxy)" ;;
    esac
    return 0
}

choose_ss4_profile() {
    normalize_ss4_profile
    if [ -n "$SS4_PROFILE" ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        SS4_PROFILE="full-direct"
        return 0
    fi
    say ""
    say "Профиль конфигурации SSClash 4:"
    say "  1) full-direct — всё напрямую (MATCH,DIRECT), с геоданными"
    say "  2) full-proxy  — правила, MATCH,PROXY, с геоданными"
    say "  3) lite-direct — без геоданных, MATCH,DIRECT"
    say "  4) lite-proxy  — без геоданных, MATCH,PROXY"
    say "  0) Отмена"
    printf 'Выбор [1]: '
    read p
    case "$p" in
        ""|1) SS4_PROFILE="full-direct" ;;
        2)    SS4_PROFILE="full-proxy" ;;
        3)    SS4_PROFILE="lite-direct" ;;
        4)    SS4_PROFILE="lite-proxy" ;;
        *)    say "Отменено."; return 1 ;;
    esac
    say "  выбрано: $SS4_PROFILE"
    return 0
}

lan_ip() {
    ip="$(uci -q get network.lan.ipaddr 2>/dev/null)"
    [ -n "$ip" ] || ip="$(ip -4 addr show br-lan 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -n1)"
    [ -n "$ip" ] || ip="$(hostname -i 2>/dev/null | awk '{print $1}')"
    ip="${ip%%/*}"
    printf '%s' "${ip:-<IP>}"
}

ui_port() {
    p="$(sed -n 's/.*SSCLASH_ADDR="\{0,1\}[^:]*:\([0-9][0-9]*\)".*/\1/p' /etc/init.d/ssclash 2>/dev/null | head -n1)"
    printf '%s' "${p:-9091}"
}

ask_web_password() {
    [ -n "$WEB_PASSWORD" ] && return 0
    [ -t 0 ] || return 0
    if [ -s /opt/clash/.ssclash/password ]; then
        say "Пароль веб-интерфейса уже задан — оставляю без изменений."
        return 0
    fi
    tries=0
    while [ "$tries" -lt 3 ]; do
        printf 'Пароль веб-интерфейса (мин. 8, пусто — не задавать): '
        stty -echo 2>/dev/null
        read -r pw1
        stty echo 2>/dev/null
        say ""

        [ -n "$pw1" ] || { WEB_PASSWORD=""; return 0; }

        printf 'Повторите пароль: '
        stty -echo 2>/dev/null
        read -r pw2
        stty echo 2>/dev/null
        say ""

        if [ "$pw1" = "$pw2" ]; then
            WEB_PASSWORD="$pw1"
            break
        fi

        tries=$((tries + 1))
        say "Пароли не совпали — попробуйте ещё раз."
    done

    if [ -z "$WEB_PASSWORD" ]; then
        say "Пароль не задан."
        return 0
    fi

    if [ "${#WEB_PASSWORD}" -lt 8 ]; then
        say "Пароль короче 8 символов — не сохраняю."
        WEB_PASSWORD=""
    fi
}

web_setup_password() {
    [ -n "$WEB_PASSWORD" ] || return 1
    tmp="/tmp/ssclash-web.$$"
    pw="$(printf '%s' "$WEB_PASSWORD" | sed 's/%/%25/g; s/ /%20/g; s/&/%26/g; s/+/%2B/g; s/#/%23/g')"
    ok=0

    # GNU wget с cookies — основной путь (curl на части прошивок сломан).
    if command -v wget >/dev/null 2>&1 && wget --help 2>&1 | grep -q -- '--save-cookies'; then
        i=0
        while [ "$i" -lt 10 ]; do
            page="$(wget -q -O - --save-cookies "$tmp" --keep-session-cookies \
                http://127.0.0.1:9091/setup 2>/dev/null)"
            [ -n "$page" ] && break
            i=$((i + 1))
            sleep 1
        done
        csrf="$(printf '%s' "$page" | sed -n 's/.*name="csrf" value="\([^"]*\)".*/\1/p' | head -n1)"
        if [ -n "$csrf" ]; then
            wget -q -O /dev/null --load-cookies "$tmp" --save-cookies "$tmp" \
                --keep-session-cookies \
                --post-data="csrf=$csrf&password=$pw&password2=$pw&next=/setup" \
                http://127.0.0.1:9091/setup 2>/dev/null && ok=1
        fi
    fi

    # Запасной путь — curl, если он рабочий.
    if [ "$ok" -eq 0 ] && command -v curl >/dev/null 2>&1 \
        && curl --version >/dev/null 2>&1; then
        page="$(curl -s -m 10 -c "$tmp" http://127.0.0.1:9091/setup 2>/dev/null)"
        csrf="$(printf '%s' "$page" | sed -n 's/.*name="csrf" value="\([^"]*\)".*/\1/p' | head -n1)"
        if [ -n "$csrf" ]; then
            curl -s -m 10 -b "$tmp" -c "$tmp" \
                --data-urlencode "csrf=$csrf" \
                --data-urlencode "password=$WEB_PASSWORD" \
                --data-urlencode "password2=$WEB_PASSWORD" \
                --data-urlencode "next=/setup" \
                "http://127.0.0.1:9091/setup" >/dev/null 2>&1 && ok=1
        fi
    fi

    rm -f "$tmp"
    if [ "$ok" -eq 1 ]; then
        say "  пароль веб-интерфейса установлен (ядро не запускаю)"
        return 0
    fi
    return 1
}

ask_yes() {
    # ask_yes <вопрос>
    [ "$ASSUME_YES" -eq 1 ] && return 0
    [ -t 0 ] || return 1
    printf '%s [y/N]: ' "$1"
    read ans
    case "$ans" in
        y|Y|yes|да|Да) return 0 ;;
        *) return 1 ;;
    esac
}

ask_confirm_word() {
    # ask_confirm_word <вопрос> — требует ввести слово yes для разрушительных действий
    [ "$ASSUME_YES" -eq 1 ] && return 0
    [ -t 0 ] || return 1
    printf '%s' "$1"
    read ans
    case "$ans" in
        yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

ask_remove_scope() {
    # Спросить, что удалять. Итог в REMOVE_SCOPE:
    #   0 — клиент, профили и настройки (ядро остаётся), 1 — всё, 2 — отмена.
    REMOVE_SCOPE=0
    say "Что удалить?"
    say "  1) клиент, профили и настройки — ядро Mihomo останется"
    say "  2) всё — клиент, ядро, профили и настройки ($CLASH_DIR)"
    say "  0) отмена"
    while :; do
        printf 'Выбор: '
        read ans
        case "$ans" in
            1) REMOVE_SCOPE=0; return 0 ;;
            2) REMOVE_SCOPE=1; return 0 ;;
            0|"") REMOVE_SCOPE=2; return 0 ;;
            *) say "Введите 1, 2 или 0." ;;
        esac
    done
}

choose_remove_scope() {
    # Учитывает --purge, --dry-run и неинтерактивный запуск.
    REMOVE_SCOPE=0
    if [ "$PURGE" -eq 1 ]; then
        REMOVE_SCOPE=1
        if [ "$DRY_RUN" -eq 0 ] && ! ask_confirm_word "Удалить $CLASH_DIR (ядро, профили, настройки)? Введите yes: "; then
            REMOVE_SCOPE=2
        fi
        return 0
    fi
    [ "$DRY_RUN" -eq 1 ] && return 0
    if [ -t 0 ]; then
        ask_remove_scope
        if [ "$REMOVE_SCOPE" -eq 1 ] && ! ask_confirm_word "Удалить $CLASH_DIR (ядро, профили, настройки)? Введите yes: "; then
            REMOVE_SCOPE=2
        fi
    elif [ "$ASSUME_YES" -eq 0 ]; then
        say "Неинтерактивный режим: добавьте --yes (и --purge, чтобы удалить $CLASH_DIR)."
        REMOVE_SCOPE=2
    fi
}

mem_available_mb() {
    awk '/^MemAvailable:/ { printf "%d", $2/1024; exit }' /proc/meminfo 2>/dev/null
}

mem_swap_free_mb() {
    awk '/^SwapFree:/ { printf "%d", $2/1024; exit }' /proc/meminfo 2>/dev/null
}

cleanup_cache() {
    rm -rf /tmp/ssclash /tmp/clash /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null
    rm -f /tmp/ss4-pkg.log 2>/dev/null
    rm -f "$CLASH_DIR/cache.db" 2>/dev/null
    rm -rf "$CLASH_DIR/rule-providers" "$CLASH_DIR/proxy-providers" 2>/dev/null
    say "  кэш очищен"
}

keep_only_core() {
    # Удалить из /opt/clash всё (профили, config.yaml, настройки, кэш),
    # оставив только ядро Mihomo. Перемещение внутри той же ФС, без копии.
    [ -d "$CLASH_DIR" ] || return 0
    keep="$CLASH_DIR/.clash.keep"
    if [ -f "$CLASH_BIN" ]; then
        mv "$CLASH_BIN" "$keep" 2>/dev/null || {
            say "  не удалось сохранить ядро — $CLASH_DIR оставлен как есть."
            return 1
        }
    fi
    for entry in "$CLASH_DIR"/* "$CLASH_DIR"/.[!.]* "$CLASH_DIR"/..?*; do
        [ -e "$entry" ] || continue
        [ "$entry" = "$keep" ] && continue
        rm -rf "$entry" 2>/dev/null
    done
    if [ -f "$keep" ]; then
        mkdir -p "$CLASH_DIR/bin"
        mv "$keep" "$CLASH_BIN"
        chmod 755 "$CLASH_BIN" 2>/dev/null || true
    fi
    return 0
}

# ---------------- DNS перед удалением -----------------------------

dns_clash_active() {
    # SSClash управляет dnsmasq, если там наш сервер или включён noresolv.
    dns_srv="$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null)"
    dns_nr="$(uci -q get dhcp.@dnsmasq[0].noresolv 2>/dev/null)"
    case "$dns_srv" in
        *127.0.0.1#7874*) return 0 ;;
    esac
    [ "$dns_nr" = "1" ] && [ -z "$dns_srv" ] && return 0
    return 1
}

wan_dns_servers() {
    dns_out=""
    if command -v jsonfilter >/dev/null 2>&1; then
        dns_out="$(ubus call network.interface.wan status 2>/dev/null \
            | jsonfilter -e '@["dns-server"][*]' 2>/dev/null)"
    fi
    if [ -z "$dns_out" ]; then
        dns_out="$(sed -n 's/^nameserver[[:space:]]*//p' /tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null)"
    fi
    printf '%s\n' "$dns_out" | grep -vE '^(127\.|::1$)' | sed '/^$/d'
}

dns_probe() {
    nslookup openwrt.org "$1" >/dev/null 2>&1
}

dns_provider_ok() {
    dns_found=0
    for dns_s in $(wan_dns_servers); do
        case "$dns_s" in *:*) continue ;; esac
        dns_found=1
        if dns_probe "$dns_s"; then
            say "  DNS провайдера $dns_s: отвечает"
            return 0
        fi
        say "  DNS провайдера $dns_s: не отвечает"
    done
    [ "$dns_found" -eq 0 ] && say "  DNS провайдера не найден в WAN-настройках."
    return 1
}

dns_internet_ok() {
    ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1
}

dns_set_fallback() {
    uci -q del_list dhcp.@dnsmasq[0].server='127.0.0.1#7874' 2>/dev/null
    uci -q delete dhcp.@dnsmasq[0].noresolv 2>/dev/null
    uci -q delete dhcp.@dnsmasq[0].cachesize 2>/dev/null
    uci -q add_list dhcp.@dnsmasq[0].server='1.1.1.1' 2>/dev/null
    uci -q add_list dhcp.@dnsmasq[0].server='8.8.8.8' 2>/dev/null
    uci commit dhcp 2>/dev/null || { say "  не удалось сохранить DNS."; return 1; }
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    sleep 2
    if dns_probe 127.0.0.1; then
        say "  резервный DNS работает: 1.1.1.1, 8.8.8.8"
        return 0
    fi
    say "  резервный DNS прописан, но пока не отвечает."
    return 1
}

dns_preflight() {
    dns_clash_active || return 0
    say ""
    say "DNS сейчас обслуживает SSClash (dnsmasq → 127.0.0.1#7874)."
    if ! dns_internet_ok; then
        say "  ВНИМАНИЕ: интернет по IP тоже не работает — проверьте WAN."
    fi
    if dns_provider_ok; then
        say "  DNS провайдера рабочий: после удаления SSClash DNS останется."
        return 0
    fi
    say ""
    say "ВНИМАНИЕ: DNS провайдера не отвечает."
    say "После удаления SSClash и перезагрузки интернет может пропасть."
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] будет предложен резервный DNS 1.1.1.1/8.8.8.8"
        return 0
    fi
    if [ "$ASSUME_YES" -eq 0 ] && [ -t 0 ]; then
        if ask_yes "Прописать резервный DNS 1.1.1.1 и 8.8.8.8 перед удалением?"; then
            dns_set_fallback
        fi
    else
        say "  Неинтерактивный режим: DNS провайдера не трогаю."
    fi
}

dns_after_removal() {
    dns_clash_active || { say "  DNS: SSClash больше не управляет dnsmasq."; return 0; }
    say "  [!] dnsmasq всё ещё указывает на 127.0.0.1#7874 — восстанавливаю DNS."
    uci -q del_list dhcp.@dnsmasq[0].server='127.0.0.1#7874' 2>/dev/null
    uci -q delete dhcp.@dnsmasq[0].noresolv 2>/dev/null
    uci -q delete dhcp.@dnsmasq[0].cachesize 2>/dev/null
    uci commit dhcp 2>/dev/null || true
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    sleep 2
    if dns_probe 127.0.0.1; then
        say "  DNS восстановлен (провайдерский)."
        return 0
    fi
    say "  DNS провайдера не работает — включаю 1.1.1.1/8.8.8.8."
    dns_set_fallback
}

free_mb() {
    # Свободное место на writable-overlay. Пробуем /overlay и /,
    # берём максимум: на части прошивок /overlay не отдельный mount.
    best=""
    for p in "$1" /; do
        [ -e "$p" ] || continue
        kb="$(df -k "$p" 2>/dev/null | tail -n 1 | awk '{print $4}')"
        case "$kb" in
            ''|*[!0-9]*) continue ;;
        esac
        mb=$((kb / 1024))
        if [ -z "$best" ] || [ "$mb" -gt "$best" ]; then
            best="$mb"
        fi
    done
    printf '%s' "${best:-0}"
}

upx_binary() { printf '%s' "/tmp/upx"; }

upx_installed() { [ -x "$(upx_binary)" ]; }

# Скачиваем UPX для linux/arm64, если его ещё нет. UPX нужен для сжатия ядра
# Mihomo на роутерах с маленькой флеш-памятью (например, 32 МБ → ~10 МБ).
install_upx() {
    local tmp_dir upx_url upx_tar
    upx_url="https://github.com/upx/upx/releases/download/v4.2.4/upx-4.2.4-arm64_linux.tar.xz"
    upx_tar="/tmp/upx-4.2.4-arm64_linux.tar.xz"

    if upx_installed; then
        return 0
    fi

    say "  скачивание UPX для сжатия ядра..."
    if ! fetch "$upx_tar" "$upx_url"; then
        say "  не удалось скачать UPX"
        return 1
    fi

    tmp_dir="/tmp/upx-$$"
    mkdir -p "$tmp_dir"
    if ! (cd "$tmp_dir" && tar -xf "$upx_tar" 2>/dev/null); then
        say "  не удалось распаковать UPX"
        rm -rf "$tmp_dir" "$upx_tar"
        return 1
    fi

    find "$tmp_dir" -name 'upx' -type f -exec cp {} "$(upx_binary)" \; 2>/dev/null
    rm -rf "$tmp_dir" "$upx_tar"

    if ! chmod +x "$(upx_binary)" 2>/dev/null || ! "$(upx_binary)" --version >/dev/null 2>&1; then
        rm -f "$(upx_binary)"
        say "  UPX не работает"
        return 1
    fi

    say "  UPX готов"
    return 0
}

# Сжимаем бинарник ядра UPX, если включено. Возвращает 0 при успехе.
compress_core_upx() {
    local bin
    bin="$1"
    [ -n "$bin" ] || return 1
    [ -f "$bin" ] || return 1

    if ! install_upx; then
        say "  не удалось подготовить UPX — ядро будет обычного размера"
        return 1
    fi

    local before after
    before="$(wc -c < "$bin" | awk '{print $1}')"
    say "  сжатие ядра UPX ($(($before / 1024 / 1024)) МБ → ...)"
    if ! "$(upx_binary)" --best -q "$bin" >/dev/null 2>&1; then
        say "  сжатие UPX не удалось"
        return 1
    fi
    after="$(wc -c < "$bin" | awk '{print $1}')"
    say "  ядро сжато: $((before / 1024 / 1024)) МБ → $((after / 1024 / 1024)) МБ"
    return 0
}

stop_go() {
    [ -x /etc/init.d/ssclash ] && /etc/init.d/ssclash stop >/dev/null 2>&1
    sleep 1
    if pidof clash >/dev/null 2>&1; then
        kill $(pidof clash) 2>/dev/null
        sleep 2
        pidof clash >/dev/null 2>&1 && kill -9 $(pidof clash) 2>/dev/null
        sleep 1
    fi
}

stop_ss4() {
    [ -x /etc/init.d/clash ] && /etc/init.d/clash stop >/dev/null 2>&1
    sleep 1
    if pidof clash >/dev/null 2>&1; then
        kill $(pidof clash) 2>/dev/null
        sleep 2
        pidof clash >/dev/null 2>&1 && kill -9 $(pidof clash) 2>/dev/null
        sleep 1
    fi
}

install_deps() {
    say "Зависимости..."
    if [ "$PM" = "apk" ]; then
        apk update >/dev/null 2>&1 || true
        apk add kmod-nft-tproxy kmod-tun ca-bundle wget-ssl curl tar >/dev/null 2>&1 \
            || apk add kmod-nft-tproxy kmod-tun ca-bundle wget-ssl tar >/dev/null 2>&1 \
            || say "  (часть зависимостей не установилась — проверьте apk)"
    else
        opkg update >/dev/null 2>&1 || true
        opkg install kmod-nft-tproxy kmod-tun ca-bundle wget-ssl curl tar >/dev/null 2>&1 \
            || opkg install kmod-nft-tproxy kmod-tun ca-bundle wget-ssl tar >/dev/null 2>&1 \
            || say "  (часть зависимостей не установилась — проверьте opkg)"
    fi
}

make_dirs() {
    mkdir -p "$CLASH_DIR/bin" "$CLASH_DIR/.ssclash" "$CLASH_DIR/local-rules" \
        "$CLASH_DIR/rule-providers" "$CLASH_DIR/proxy-providers" \
        "$CLASH_DIR/subscriptions" "$CLASH_DIR/ui"
}

install_core() {
    gz="$1"
    say ""
    say "Ядро Mihomo $CORE_VER..."
    gzip -t "$gz" || { say "Архив ядра повреждён."; return 1; }
    gunzip -c "$gz" > /tmp/clash.new || { say "Не удалось распаковать ядро."; return 1; }
    chmod 755 /tmp/clash.new
    /tmp/clash.new -v >/dev/null 2>&1 || {
        say "Новое ядро не запускается — оставляю старое."
        rm -f /tmp/clash.new
        return 1
    }

    # Если включено UPX, сжимаем ядро перед установкой — полезно для
    # роутеров с маленькой флеш-памятью (32 МБ → ~10 МБ).
    if [ "$USE_UPX" -eq 1 ]; then
        compress_core_upx /tmp/clash.new || {
            say "  UPX не сработал — отмена установки сжатого ядра."
            rm -f /tmp/clash.new
            return 1
        }
        # После сжатия повторно проверяем, что бинарник запускается.
        /tmp/clash.new -v >/dev/null 2>&1 || {
            say "Сжатое ядро не запускается — оставляю старое."
            rm -f /tmp/clash.new
            return 1
        }
    fi

    # Проверяем совместимость с текущим конфигом ДО замены. Только при
    # обновлении одного ядра: при полной установке/установке клиента
    # config.yaml будет обновлён позже, и падать из-за старого конфига нельзя.
    if [ "$FORCE" -eq 0 ] && [ -f "$CLASH_DIR/config.yaml" ] \
       && ! /tmp/clash.new -t -d "$CLASH_DIR" >/dev/null 2>&1; then
        if [ "$INSTALL_MODE" = "core" ]; then
            say "  [!] новое ядро не принимает текущий конфиг — оставляю старое."
            say "      обойти проверку: --force"
            rm -f /tmp/clash.new
            return 1
        fi
        say "  [!] текущий config.yaml не проходит проверку — продолжаю установку."
        say "      конфиг будет обновлён и проверен после запуска службы."
    fi

    # Проверку свободного места не делаем: UBIFS сжимает файлы, и старая
    # проверка часто ошибалась. Если места реально не хватит, mv ниже
    # завершится ошибкой, и старое ядро останется на месте.
    make_dirs
    mv /tmp/clash.new "$CLASH_BIN" || { say "Не удалось заменить ядро."; return 1; }
    if ! "$CLASH_BIN" -v >/dev/null 2>&1; then
        say "Новое ядро не запускается после записи (возможно, кончилось место)."
        return 1
    fi

    # Копию старого ядра не держим: откат — установка прежней версии
    # через «Установить только ядро». Заодно чистим копии прошлых версий скрипта.
    rm -f "$CLASH_BIN.old" 2>/dev/null || true
    rm -f "$CLASH_DIR"/bin/clash.v*.bak 2>/dev/null || true

    say "  установлено: $("$CLASH_BIN" -v 2>/dev/null | head -n1)"
    return 0
}

install_ss4_config() {
    prof="${SS4_PROFILE:-full-direct}"
    case "$prof" in
        full-proxy|lite-proxy|full-direct|lite-direct) ;;
        *) prof="full-direct" ;;
    esac

    # Правила замены config.yaml:
    #   - есть своя подписка          -> не трогаем;
    #   - стоит тот же профиль        -> не трогаем;
    #   - иначе (конфиг от SSClash-Go, другой профиль SSClash 4 или
    #     ручной файл)                -> заменяем без резервной копии.
    keep=0
    if [ -f /opt/clash/config.yaml ]; then
        if has_real_subscription /opt/clash/config.yaml; then
            say "Конфиг содержит свою подписку — не перезаписываю."
            keep=1
        elif [ -f /opt/clash/.ssclash/active-profile ]; then
            say "Найден конфиг SSClash-Go — ставлю профиль SSClash 4."
        elif [ -f /opt/clash/.ss4-profile ] && [ "$(cat /opt/clash/.ss4-profile 2>/dev/null)" = "$prof" ]; then
            say "Профиль $prof уже установлен — оставляю без изменений."
            keep=1
        fi
    fi
    if [ "$keep" -eq 1 ]; then
        printf '%s' "$prof" > /opt/clash/.ss4-profile 2>/dev/null || true
        return 0
    fi

    tmp="/tmp/ssclash-config.$$"
    say "Загрузка конфига SSClash 4 ($prof)..."
    fetch "$tmp" \
        "$RAW_BASE/configs/ssclash-4/$prof.yaml" \
        "$REPO/raw/main/configs/ssclash-4/$prof.yaml" \
        "$JSD_BASE/configs/ssclash-4/$prof.yaml" \
        || { rm -f "$tmp"; say "Не удалось скачать конфиг SSClash 4 ($prof)."; return 1; }
    mkdir -p /opt/clash
    cp "$tmp" /opt/clash/config.yaml \
        && chmod 600 /opt/clash/config.yaml \
        || { rm -f "$tmp"; say "Не удалось записать /opt/clash/config.yaml."; return 1; }
    rm -f "$tmp"
    printf '%s' "$prof" > /opt/clash/.ss4-profile 2>/dev/null || true
    say "  установлен config.yaml (SSClash 4, $prof, подписка — заглушка)"
    return 0
}

install_go_profiles() {
    had_cfg=0
    [ -f /opt/clash/config.yaml ] && had_cfg=1
    mkdir -p /opt/clash/configs /opt/clash/.ssclash
    say "Профили конфигурации:"
    for item in \
        "full-proxy:configs/ssclash-go/full-proxy.yaml" \
        "full-direct:configs/ssclash-go/full-direct.yaml" \
        "lite-proxy:configs/ssclash-go/lite-proxy.yaml" \
        "lite-direct:configs/ssclash-go/lite-direct.yaml"
    do
        name="${item%%:*}"
        rel="${item#*:}"
        tmp="/tmp/ssclash-profile.$$"
        if fetch "$tmp" \
            "$RAW_BASE/$rel" \
            "$REPO/raw/main/$rel" \
            "$JSD_BASE/$rel"
        then
            if [ -f "/opt/clash/configs/$name.yaml" ] \
               && has_real_subscription "/opt/clash/configs/$name.yaml"; then
                say "  $name: содержит свою подписку — не перезаписываю"
            else
                if [ -f "/opt/clash/configs/$name.yaml" ]; then
                    cp "/opt/clash/configs/$name.yaml" "/opt/clash/configs/$name.yaml.bak" 2>/dev/null || true
                fi
                cp "$tmp" "/opt/clash/configs/$name.yaml" \
                    && chmod 600 "/opt/clash/configs/$name.yaml" \
                    && say "  $name"
            fi
        else
            say "  [!] не удалось скачать $name"
        fi
        rm -f "$tmp"
    done

    if [ -f /opt/clash/.ss4-profile ] && [ -f /opt/clash/configs/lite-direct.yaml ]; then
        cp /opt/clash/configs/lite-direct.yaml /opt/clash/config.yaml
        chmod 600 /opt/clash/config.yaml
        printf '%s' 'lite-direct' > /opt/clash/.ssclash/active-profile
        rm -f /opt/clash/.ss4-profile
        say "config.yaml был от SSClash 4 — заменён на lite-direct"
    elif [ "$had_cfg" -eq 0 ] && [ -f /opt/clash/configs/lite-direct.yaml ]; then
        cp /opt/clash/configs/lite-direct.yaml /opt/clash/config.yaml
        chmod 600 /opt/clash/config.yaml
        printf '%s' 'lite-direct' > /opt/clash/.ssclash/active-profile
        say "Активный профиль: lite-direct"
    elif [ "$had_cfg" -eq 1 ]; then
        say "config.yaml уже есть — активный профиль не меняю."
    fi
    if [ ! -f /opt/clash/config.yaml ]; then
        say "Не удалось установить ни одного профиля — config.yaml отсутствует."
        return 1
    fi
    return 0
}

# true, если в proxy-providers указана своя подписка вместо заглушки
has_real_subscription() {
    f="$1"
    [ -f "$f" ] || return 1
    line="$(awk '
        /^proxy-providers:/ { inblk = 1; next }
        inblk && /^[^[:space:]#]/ { inblk = 0 }
        inblk && /url:/ { print; exit }
    ' "$f" 2>/dev/null)"
    [ -n "$line" ] || return 1
    case "$line" in
        *example.com/your-subscription*) return 1 ;;
        *http*) return 0 ;;
        *) return 1 ;;
    esac
}

update_profiles() {
    say ""
    say "Обновление профилей конфигурации"
    say "  изменится:    /opt/clash/configs/*.yaml (старые версии — в .bak)"
    say "  не изменится: клиент, ядро, пароль"
    say "  config.yaml:  только если его не правили вручную"

    if [ "$DRY_RUN" -eq 1 ]; then
        say ""
        say "  будет скачано 4 профиля из репозитория и сверено с локальными"
        return 0
    fi

    [ "$(id -u)" = "0" ] || { say "Нужны права root."; return 1; }

    mkdir -p /opt/clash/configs
    active="$(cat /opt/clash/.ssclash/active-profile 2>/dev/null)"
    active_old="/tmp/ssclash-active-old.$$"
    rm -f "$active_old"
    active_changed=0
    changed=0
    failed=0

    say ""
    for item in \
        "full-proxy:configs/ssclash-go/full-proxy.yaml" \
        "full-direct:configs/ssclash-go/full-direct.yaml" \
        "lite-proxy:configs/ssclash-go/lite-proxy.yaml" \
        "lite-direct:configs/ssclash-go/lite-direct.yaml"
    do
        name="${item%%:*}"
        rel="${item#*:}"
        target="/opt/clash/configs/$name.yaml"
        tmp="/tmp/ssclash-profile.$$"

        if ! fetch "$tmp" \
            "$RAW_BASE/$rel" \
            "$REPO/raw/main/$rel" \
            "$JSD_BASE/$rel"
        then
            say "  [!] не удалось скачать $name"
            failed=$((failed + 1))
            rm -f "$tmp"
            continue
        fi

        if [ -f "$target" ] && has_real_subscription "$target"; then
            say "  $name: содержит свою подписку — не перезаписываю"
            rm -f "$tmp"
            continue
        fi

        if [ -f "$target" ] && cmp -s "$tmp" "$target"; then
            say "  $name: без изменений"
            rm -f "$tmp"
            continue
        fi

        if [ -f "$target" ]; then
            cp "$target" "$target.bak" 2>/dev/null || true
            if [ "$name" = "$active" ]; then
                cp "$target" "$active_old" 2>/dev/null || true
                active_changed=1
            fi
        elif [ "$name" = "$active" ]; then
            active_changed=1
        fi

        if cp "$tmp" "$target"; then
            chmod 600 "$target"
            say "  $name: обновлён"
            changed=1
        else
            say "  [!] не удалось записать $name"
            failed=$((failed + 1))
        fi
        rm -f "$tmp"
    done

    if [ "$changed" -eq 0 ] && [ "$failed" -gt 0 ]; then
        say ""
        say "Профили не обновлены: ошибки загрузки ($failed)."
        say "Проверьте связь с GitHub или повторите позже."
        rm -f "$active_old"
        return 1
    fi
    if [ "$changed" -eq 0 ]; then
        say ""
        say "Профили уже актуальны."
        rm -f "$active_old"
        return 0
    fi

    if [ "$active_changed" -eq 1 ] && [ -n "$active" ] && [ -f "$active_old" ] \
       && [ -f /opt/clash/config.yaml ] && cmp -s /opt/clash/config.yaml "$active_old" \
       && ! has_real_subscription /opt/clash/config.yaml; then
        if cp "/opt/clash/configs/$active.yaml" /opt/clash/config.yaml; then
            chmod 600 /opt/clash/config.yaml
            say ""
            say "config.yaml обновлён из профиля $active (правок не было)"
            say "Перезапуск службы..."
            /etc/init.d/ssclash restart >/dev/null 2>&1 || true
            sleep 5
        fi
    elif [ -n "$active_old" ]; then
        say ""
        say "config.yaml отличается от профиля — оставляю без изменений"
        say "Применить вручную: скопировать профиль из панели"
    fi
    rm -f "$active_old"
    say ""
    say "Готово: профили обновлены."
    return 0
}

# ---------------- настройка памяти ---------------------------------

memory_init_script() {
    if [ -f /etc/init.d/ssclash ]; then
        printf '%s' /etc/init.d/ssclash
    elif [ -f /etc/init.d/clash ]; then
        printf '%s' /etc/init.d/clash
    fi
}

show_memory_state() {
    # Показать, что уже настроено в init-скрипте и в живом процессе mihomo.
    mem_init="$(memory_init_script)"
    if [ -z "$mem_init" ]; then
        say "Состояние памяти: SSClash не установлен."
        say "  нет /etc/init.d/ssclash и /etc/init.d/clash."
        return 1
    fi
    case "$mem_init" in
        */ssclash) mem_kind="SSClash-Go" ;;
        *)         mem_kind="SSClash 4" ;;
    esac
    mem_gogc="$(sed -n 's/.*procd_append_param env GOGC="\([^"]*\)".*/\1/p' "$mem_init" 2>/dev/null | tail -n 1)"
    mem_limit="$(sed -n 's/.*procd_append_param env GOMEMLIMIT="\([^"]*\)".*/\1/p' "$mem_init" 2>/dev/null | tail -n 1)"

    say "Состояние памяти:"
    say "  вариант:   $mem_kind ($mem_init)"
    if [ -n "$mem_gogc" ] || [ -n "$mem_limit" ]; then
        say "  в init:    GOGC=${mem_gogc:-—}, GOMEMLIMIT=${mem_limit:-—}"
    else
        say "  в init:    лимиты не заданы"
    fi

    mem_pid="$(pgrep -f '^/opt/clash/bin/clash ' 2>/dev/null | head -n 1)"
    if [ -n "$mem_pid" ]; then
        mem_env="$(tr '\0' '\n' < "/proc/$mem_pid/environ" 2>/dev/null)"
        run_gogc="$(printf '%s\n' "$mem_env" | sed -n 's/^GOGC=//p' | tail -n 1)"
        run_limit="$(printf '%s\n' "$mem_env" | sed -n 's/^GOMEMLIMIT=//p' | tail -n 1)"
        rss="$(awk '/^VmRSS:/ {print $2" "$3}' "/proc/$mem_pid/status" 2>/dev/null)"
        say "  процесс:   PID $mem_pid, GOGC=${run_gogc:-—}, GOMEMLIMIT=${run_limit:-—}, RSS ${rss:-—}"
    else
        say "  процесс:   mihomo не запущен"
    fi
    return 0
}

run_memory_tool() {
    tmp_mem="/tmp/memory-limit.sh"
    say ""
    if ! show_memory_state; then
        say "Сначала установите SSClash (пункт 1 или 2)."
        return 1
    fi
    say ""
    if [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR/memory-limit.sh" ]; then
        cp "$FROM_DIR/memory-limit.sh" "$tmp_mem" \
            || { say "Не удалось скопировать memory-limit.sh."; return 1; }
    else
        say "Загрузка memory-limit.sh..."
        fetch "$tmp_mem" \
            "$RAW_BASE/scripts/memory-limit.sh" \
            "$JSD_BASE/scripts/memory-limit.sh" \
            || { say "Не удалось скачать memory-limit.sh."; return 1; }
    fi
    chmod 755 "$tmp_mem"
    if [ "$DRY_RUN" -eq 1 ]; then
        sh "$tmp_mem" --dry-run
    elif [ "$ASSUME_YES" -eq 1 ]; then
        sh "$tmp_mem" --yes
    else
        sh "$tmp_mem"
    fi
}

# ---------------- проверка состояния -----------------------------

show_status() {
    say ""
    say "Устройство: $(cat /tmp/sysinfo/model 2>/dev/null || echo '?')"
    say "OpenWrt $DISTRIB_RELEASE, $ARCH, $PM"
    say ""
    say "SSClash-Go:"
    if go_installed; then
        say "  клиент: установлен ($(go_version))"
        if [ -x /etc/init.d/ssclash ]; then
            /etc/init.d/ssclash enabled >/dev/null 2>&1 && say "  автозапуск: включён" || say "  автозапуск: выключен"
            service_running ssclash && say "  служба: запущена" || say "  служба: не запущена"
        fi
    else
        say "  клиент: не установлен"
    fi
    say ""
    say "SSClash 4:"
    if ss4_installed; then
        say "  пакет: установлен ($(pkg_version luci-app-ssclash))"
        if [ -x /etc/init.d/clash ]; then
            /etc/init.d/clash enabled >/dev/null 2>&1 && say "  автозапуск: включён" || say "  автозапуск: выключен"
            service_running clash && say "  служба: запущена" || say "  служба: не запущена"
        fi
    else
        say "  пакет: не установлен"
    fi
    say ""
    say "Ядро Mihomo:"
    if [ -x "$CLASH_BIN" ]; then
        say "  установлено: $(core_version)"
        say "  файл: $CLASH_BIN"
        if pidof clash >/dev/null 2>&1; then
            say "  процесс: запущен"
        else
            say "  процесс: не запущен"
        fi
    else
        say "  не установлено"
    fi
    say ""
}

# ---------------- SSClash-Go -------------------------------------

remove_ss4_for_go() {
    ss4_installed || return 0
    say ""
    say "ВНИМАНИЕ: установлен SSClash 4 — вместе с SSClash-Go он не работает."
    say "Чтобы поставить SSClash-Go, пакет luci-app-ssclash и /etc/init.d/clash"
    say "будут удалены. Каталог /opt/clash, профили и ядро останутся на месте."
    if [ "$DRY_RUN" -eq 0 ]; then
        if ! ask_confirm_word "Удалить SSClash 4? Введите yes: "; then
            say "Отменено — ничего не удалено."
            return 1
        fi
    fi
    dns_preflight
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] удалить SSClash 4"
        return 0
    fi
    stop_ss4
    [ -x /etc/init.d/clash ] && /etc/init.d/clash disable >/dev/null 2>&1
    if [ "$PM" = "apk" ]; then
        apk del luci-app-ssclash >/dev/null 2>&1 || true
    else
        opkg remove luci-app-ssclash >/dev/null 2>&1 || true
    fi
    rm -f /etc/init.d/clash
    say "SSClash 4 удалён."
    dns_after_removal
    return 0
}

install_go() {
    mode="${1:-full}"
    INSTALL_MODE="$mode"
    case "$mode" in
        core) ;;
        *) resolve_go_version ;;
    esac
    say ""

    case "$mode" in
        client-update)
            say "Режим: обновление только клиента"
            say "  изменится:    /opt/clash/bin/ssclash, /etc/init.d/ssclash"
            say "  не изменится: профили, config.yaml, пароль веб-интерфейса, ядро"
            ;;
        client)
            say "Режим: установка только клиента"
            say "  изменятся:    клиент, init-скрипт, профили, пароль (если ещё не задан)"
            ;;
        core)
            say "Режим: только ядро Mihomo"
            say "  изменится:    только /opt/clash/bin/clash"
            ;;
        *)
            say "Режим: клиент + ядро"
            ;;
    esac

    # Чужой продукт (SSClash 4) трогаем только при реальной установке Go
    # и никогда — при обновлении клиента или ядра.
    case "$mode" in
        full|client)
            if ! remove_ss4_for_go; then return 1; fi
            ;;
    esac

    if [ "$DRY_RUN" -eq 1 ]; then
        say "Будет установлено:"
        case "$mode" in
            client-update) say "  только клиент SSClash-Go $GO_VER (без профилей и пароля)" ;;
            client) say "  только клиент SSClash-Go $GO_VER" ;;
            core)   say "  только ядро Mihomo $CORE_VER" ;;
            *)      say "  SSClash-Go $GO_VER и ядро Mihomo $CORE_VER" ;;
        esac
        say "  источник: официальный релиз + зеркала-прокси, sha256"
        say "  служба: /etc/init.d/ssclash"
        return 0
    fi

    # Ничего не качаем, если запрошенная версия уже стоит.
    if [ "$FORCE" -eq 0 ]; then
        case "$mode" in
            full)
                if [ -x /opt/clash/bin/ssclash ] && [ -x "$CLASH_BIN" ] \
                   && [ "$(go_version)" = "$GO_VER" ] && [ "$(core_version)" = "$CORE_VER" ]; then
                    say "SSClash-Go $GO_VER и ядро $CORE_VER уже установлены — обновление не требуется."
                    say "Переустановить принудительно: --force"
                    return 0
                fi
                ;;
            client-update)
                if [ -x /opt/clash/bin/ssclash ] && [ "$(go_version)" = "$GO_VER" ]; then
                    say "SSClash-Go $GO_VER уже установлен — обновление не требуется."
                    say "Переустановить принудительно: --force"
                    return 0
                fi
                ;;
            client)
                if [ -x /opt/clash/bin/ssclash ] && [ "$(go_version)" = "$GO_VER" ] \
                   && [ -f /opt/clash/config.yaml ] \
                   && [ -f /opt/clash/configs/full-proxy.yaml ] \
                   && [ -f /opt/clash/configs/full-direct.yaml ] \
                   && [ -f /opt/clash/configs/lite-proxy.yaml ] \
                   && [ -f /opt/clash/configs/lite-direct.yaml ]; then
                    say "SSClash-Go $GO_VER и профили уже установлены — обновление не требуется."
                    say "Переустановить принудительно: --force"
                    return 0
                fi
                ;;
            core)
                if [ -x "$CLASH_BIN" ] && [ "$(core_version)" = "$CORE_VER" ]; then
                    say "Ядро Mihomo $CORE_VER уже установлено — обновление не требуется."
                    say "Переустановить принудительно: --force"
                    return 0
                fi
                ;;
        esac
    fi

    [ "$(id -u)" = "0" ] || { say "Нужны права root."; return 1; }

    # Проверки свободного места и RAM намеренно убраны: на практике
    # UBIFS сжимает файлы, и скрипт часто ругался зря. Если места реально
    # не хватит, установка завершится ошибкой записи.
    install_deps

    tmp_bin="/tmp/ssclash-linux-$ARCH"
    tmp_svc="/tmp/ssclash-openwrt-service.tar.gz"
    tmp_gz="/tmp/$CORE_FILE"

    need_client=0
    need_core=0
    case "$mode" in
        client|client-update) need_client=1 ;;
        core)   need_core=1 ;;
        *)      need_client=1; need_core=1 ;;
    esac

    if [ "$need_client" -eq 1 ]; then
        say ""
        say "Загрузка SSClash-Go $GO_VER..."
        if [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR/ssclash-linux-$ARCH" ]; then
            cp "$FROM_DIR/ssclash-linux-$ARCH" "$tmp_bin" || return 1
        else
            fetch_github_resume "$tmp_bin" "$GO_BASE/ssclash-linux-$ARCH" \
                || { say "Не удалось скачать клиент."; return 1; }
        fi
        check_sha "$tmp_bin" "$GO_SHA"

        say "Загрузка init-скрипта..."
        if [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR/ssclash-openwrt-service.tar.gz" ]; then
            cp "$FROM_DIR/ssclash-openwrt-service.tar.gz" "$tmp_svc" || return 1
        else
            fetch_github "$tmp_svc" "$GO_BASE/ssclash-openwrt-service.tar.gz" \
                || { say "Не удалось скачать service bundle."; return 1; }
        fi
        check_sha "$tmp_svc" "$GO_SVC_SHA"
    fi

    if [ "$need_core" -eq 1 ]; then
        say "Загрузка ядра Mihomo..."
        if [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR/$CORE_FILE" ]; then
            cp "$FROM_DIR/$CORE_FILE" "$tmp_gz" || return 1
        else
            fetch_github_resume "$tmp_gz" "$CORE_BASE/$CORE_FILE" \
                || { say "Не удалось скачать ядро."; return 1; }
        fi
        check_sha "$tmp_gz" "$CORE_SHA"
        say "sha256: совпали"
    fi

    say "Остановка службы..."
    stop_go

    make_dirs
    if [ "$need_client" -eq 1 ]; then
        cur="$(go_version)"
        if [ -x /opt/clash/bin/ssclash ] && [ "$cur" != "$GO_VER" ]; then
            rm -f /opt/clash/bin/ssclash.*.bak
            cp /opt/clash/bin/ssclash "/opt/clash/bin/ssclash.$cur.bak" 2>/dev/null || true
        fi
        cp "$tmp_bin" /opt/clash/bin/ssclash || { say "Не удалось установить клиент."; return 1; }
        chmod 755 /opt/clash/bin/ssclash
        tar -xzf "$tmp_svc" -C / || { say "Не удалось распаковать init-скрипт."; return 1; }
        chmod 755 /etc/init.d/ssclash
        chown root:root /etc/init.d/ssclash 2>/dev/null || true
        rm -f "$tmp_bin" "$tmp_svc"
    fi

    if [ "$need_core" -eq 1 ]; then
        install_core "$tmp_gz" || return 1
        rm -f "$tmp_gz"
    fi

    case "$mode" in
        full|client)
            install_go_profiles || return 1
            ask_web_password
            ;;
    esac

    /etc/init.d/ssclash enable >/dev/null 2>&1 || true
    /etc/init.d/ssclash start >/dev/null 2>&1 || true
    sleep 3

    if [ -n "$WEB_PASSWORD" ]; then
        say "Настройка веб-интерфейса..."
        web_setup_password || say "  (не удалось автоматически создать пароль веб-интерфейса)"
        sleep 2
    fi

    ip="$(lan_ip)"
    port="$(ui_port)"
    core_now="$(core_version)"
    say ""
    if pidof ssclash >/dev/null 2>&1; then
        if [ -n "$core_now" ]; then
            say "Готово: SSClash-Go $GO_VER, ядро $core_now."
        else
            say "Готово: SSClash-Go $GO_VER, ядро не установлено."
        fi
        say "Веб-интерфейс: http://$ip:$port"
        if [ -z "$core_now" ]; then
            say "Ядро: не установлено. Установите пунктом 4."
        elif pidof clash >/dev/null 2>&1; then
            say "Ядро: запущено."
        else
            say "Ядро: не запущено. Нажмите Start в веб-интерфейсе."
        fi
    else
        say "Пакет установлен, но служба не запустилась — проверьте logread."
    fi
    return 0
}

remove_go() {
    if ! go_installed && [ ! -x /etc/init.d/ssclash ]; then
        say "SSClash-Go не установлен."
        return 0
    fi
    say ""
    say "ВНИМАНИЕ: будет удалён SSClash-Go (клиент и служба)."
    choose_remove_scope
    if [ "$REMOVE_SCOPE" -eq 2 ]; then
        say "Отменено."
        return 1
    fi

    dns_preflight
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] остановить службу, удалить /etc/init.d/ssclash и /opt/clash/bin/ssclash"
        if [ "$REMOVE_SCOPE" -eq 1 ]; then
            say "[dry-run] удалить $CLASH_DIR целиком (ядро, профили, настройки)"
        else
            say "[dry-run] удалить профили и настройки из $CLASH_DIR, ядро Mihomo оставить"
        fi
        return 0
    fi

    stop_go
    [ -x /etc/init.d/ssclash ] && /etc/init.d/ssclash disable >/dev/null 2>&1
    rm -f /etc/init.d/ssclash /opt/clash/bin/ssclash
    say "SSClash-Go удалён."
    dns_after_removal

    if [ "$REMOVE_SCOPE" -eq 1 ]; then
        rm -rf "$CLASH_DIR"
        say "Каталог $CLASH_DIR удалён."
    elif [ -d "$CLASH_DIR" ]; then
        if keep_only_core; then
            say "Профили и настройки удалены, ядро Mihomo сохранено: $CLASH_BIN"
        fi
    fi
    cleanup_cache
    return 0
}

# ---------------- SSClash 4 --------------------------------------

remove_go_for_ss4() {
    go_installed || return 0
    say ""
    say "ВНИМАНИЕ: установлен SSClash-Go — вместе с SSClash 4 он не работает."
    say "Будут удалены /etc/init.d/ssclash и /opt/clash/bin/ssclash."
    say "Каталог /opt/clash, профили и ядро останутся на месте."
    if [ "$DRY_RUN" -eq 0 ]; then
        if ! ask_confirm_word "Удалить SSClash-Go? Введите yes: "; then
            say "Отменено — ничего не удалено."
            return 1
        fi
    fi
    dns_preflight
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] удалить SSClash-Go"
        return 0
    fi
    stop_go
    [ -x /etc/init.d/ssclash ] && /etc/init.d/ssclash disable >/dev/null 2>&1
    rm -f /etc/init.d/ssclash /opt/clash/bin/ssclash
    say "SSClash-Go удалён."
    dns_after_removal
    return 0
}

install_ss4() {
    mode="${1:-full}"
    INSTALL_MODE="$mode"
    say ""
    normalize_ss4_profile
    case "$mode" in
        core) say "Режим: только ядро Mihomo (SSClash 4 не трогаю)" ;;
        *)    say "Режим: SSClash 4 + ядро" ;;
    esac
    # Чужой продукт (SSClash-Go) трогаем только при установке SSClash 4,
    # но никогда — при обновлении одного ядра.
    if [ "$mode" != "core" ]; then
        if ! remove_go_for_ss4; then return 1; fi
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        say "Будет установлено:"
        if [ "$mode" = "core" ]; then
            say "  только ядро Mihomo $CORE_VER"
        else
            say "  SSClash 4 $SS4_VER ($SS4_FILE), профиль ${SS4_PROFILE:-full-direct}, ядро Mihomo $CORE_VER"
            say "  служба останется выключенной до настройки в LuCI"
        fi
        say "  источник: зеркало в репозитории + официальный релиз"
        return 0
    fi

    # Ничего не качаем, если нужная версия уже стоит.
    if [ "$FORCE" -eq 0 ]; then
        if [ "$mode" = "core" ]; then
            if [ -x "$CLASH_BIN" ] && [ "$(core_version)" = "$CORE_VER" ]; then
                say "Ядро Mihomo $CORE_VER уже установлено — обновление не требуется."
                say "Переустановить принудительно: --force"
                return 0
            fi
        elif ss4_installed && [ -x "$CLASH_BIN" ] && [ "$(core_version)" = "$CORE_VER" ]; then
            case "$(pkg_version luci-app-ssclash)" in
                "$SS4_VER"*)
                    say "SSClash 4 $SS4_VER и ядро $CORE_VER уже установлены — обновление не требуется."
                    say "Переустановить принудительно: --force"
                    return 0
                    ;;
            esac
        fi
    fi

    [ "$(id -u)" = "0" ] || { say "Нужны права root."; return 1; }

    # Проверки свободного места и RAM намеренно убраны: на практике
    # UBIFS сжимает файлы, и скрипт часто ругался зря. Если места реально
    # не хватит, установка завершится ошибкой записи.
    if [ "$mode" != "core" ]; then
        if ! choose_ss4_profile; then return 1; fi
    fi

    install_deps

    tmp_pkg="/tmp/$SS4_FILE"
    tmp_gz="/tmp/$CORE_FILE"

    if [ "$mode" != "core" ]; then
        say ""
        say "Загрузка SSClash 4 $SS4_VER..."
        if [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR/$SS4_FILE" ]; then
            cp "$FROM_DIR/$SS4_FILE" "$tmp_pkg" || return 1
        else
            fetch_resume "$tmp_pkg" \
                "$JSD_BASE/third_party/ssclash4/$SS4_FILE" \
                "$RAW_BASE/third_party/ssclash4/$SS4_FILE" \
                "$REPO/raw/main/third_party/ssclash4/$SS4_FILE" \
                "$SS4_BASE/$SS4_FILE" \
                || { say "Не удалось скачать пакет SSClash 4."; return 1; }
        fi
        check_sha "$tmp_pkg" "$SS4_SHA"
    fi

    say "Загрузка ядра Mihomo..."
    if [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR/$CORE_FILE" ]; then
        cp "$FROM_DIR/$CORE_FILE" "$tmp_gz" || return 1
    else
        fetch_github_resume "$tmp_gz" "$CORE_BASE/$CORE_FILE" \
            || { say "Не удалось скачать ядро."; return 1; }
    fi
    check_sha "$tmp_gz" "$CORE_SHA"
    say "sha256: совпали"

    was_running=0
    service_running clash && was_running=1
    stop_ss4
    stop_go

    if [ "$mode" != "core" ]; then
        install_ss4_config || return 1
    fi

    install_core "$tmp_gz" || return 1
    rm -f "$tmp_gz"

    if [ "$mode" != "core" ]; then
        say "Установка пакета..."
        if [ "$PM" = "apk" ]; then
            if ! apk add --allow-untrusted "$tmp_pkg" >/tmp/ss4-pkg.log 2>&1; then
                say "apk add не удался:"; tail -n 20 /tmp/ss4-pkg.log; return 1
            fi
        else
            if ! opkg install "$tmp_pkg" >/tmp/ss4-pkg.log 2>&1; then
                say "opkg install не удался:"; tail -n 20 /tmp/ss4-pkg.log; return 1
            fi
        fi
        # «Collected errors: resolve_conffiles … config.yaml-opkg» — безобидное
        # предупреждение opkg: наш config.yaml поставлен раньше пакета.
        grep -v -E 'Collected errors:|resolve_conffiles|config\.yaml-opkg' /tmp/ss4-pkg.log \
            | sed '/^[[:space:]]*$/d'
        rm -f /tmp/ss4-pkg.log "$tmp_pkg" /opt/clash/config.yaml-opkg
    fi

    if [ "$mode" = "core" ] && [ "$was_running" -eq 1 ]; then
        [ -x /etc/init.d/clash ] && /etc/init.d/clash start >/dev/null 2>&1 || true
    else
        if [ -x /etc/init.d/clash ]; then
            /etc/init.d/clash stop >/dev/null 2>&1 || true
            /etc/init.d/clash disable >/dev/null 2>&1 || true
        fi
    fi

    rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
    /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    /etc/init.d/uhttpd reload >/dev/null 2>&1 || true

    say ""
    if [ "$mode" = "core" ]; then
        say "Готово: ядро Mihomo $CORE_VER."
    else
        say "Готово: SSClash 4 $SS4_VER, профиль ${SS4_PROFILE:-full-direct}, ядро $CORE_VER."
        say "LuCI: http://$(lan_ip)/ → Services → SSClash."
        say "Служба пока не запущена — откройте LuCI и нажмите Start."
    fi
    return 0
}

remove_ss4() {
    if ! ss4_installed && [ ! -x /etc/init.d/clash ]; then
        say "SSClash 4 не установлен."
        return 0
    fi
    say ""
    say "ВНИМАНИЕ: будет удалён SSClash 4 (пакет и init-скрипт)."
    choose_remove_scope
    if [ "$REMOVE_SCOPE" -eq 2 ]; then
        say "Отменено."
        return 1
    fi

    dns_preflight
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] остановить службу и удалить luci-app-ssclash"
        if [ "$REMOVE_SCOPE" -eq 1 ]; then
            say "[dry-run] удалить $CLASH_DIR целиком (ядро, профили, настройки)"
        else
            say "[dry-run] удалить профили и настройки из $CLASH_DIR, ядро Mihomo оставить"
        fi
        return 0
    fi

    stop_ss4
    [ -x /etc/init.d/clash ] && /etc/init.d/clash disable >/dev/null 2>&1
    if [ "$PM" = "apk" ]; then
        apk del luci-app-ssclash >/dev/null 2>&1 || true
    else
        opkg remove luci-app-ssclash >/dev/null 2>&1 || true
    fi
    rm -f /etc/init.d/clash
    rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
    /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    /etc/init.d/uhttpd reload >/dev/null 2>&1 || true
    say "SSClash 4 удалён."
    dns_after_removal

    if [ "$REMOVE_SCOPE" -eq 1 ]; then
        rm -rf "$CLASH_DIR"
        say "Каталог $CLASH_DIR удалён."
    elif [ -d "$CLASH_DIR" ]; then
        if keep_only_core; then
            say "Профили и настройки удалены, ядро Mihomo сохранено: $CLASH_BIN"
        fi
    fi
    cleanup_cache
    return 0
}

# ---------------- сценарии ---------------------------------------

if [ "$MEMORY_ONLY" -eq 1 ]; then
    run_memory_tool
    exit $?
fi

if [ "$PROFILES_ONLY" -eq 1 ]; then
    if ! go_installed; then
        say "SSClash-Go не установлен — профили ставить некуда."
        exit 1
    fi
    update_profiles
    exit $?
fi

if [ "$STATUS_ONLY" -eq 1 ]; then
    show_status
    exit 0
fi

if [ "$UNINSTALL" -eq 1 ]; then
    case "$VARIANT" in
        go)  remove_go; exit $? ;;
        ss4) remove_ss4; exit $? ;;
        "")
            if go_installed && ! ss4_installed; then remove_go; exit $?
            elif ss4_installed && ! go_installed; then remove_ss4; exit $?
            else
                say "Уточните, что удалять: --go или --ss4."
                exit 1
            fi
            ;;
    esac
fi

if [ -n "$VARIANT" ]; then
    if [ "$VARIANT" = "go" ]; then
        if [ "$MODE" = "core" ] && [ -n "$CORE_SELECT" ]; then
            choose_core || exit 1
        elif [ "$MODE" != "client" ] && [ "$MODE" != "client-update" ]; then
            use_latest_core
        fi
        install_go "$MODE"; exit $?
    else
        use_latest_core
        install_ss4 "$MODE"; exit $?
    fi
fi

if [ "$ASSUME_YES" -eq 1 ] || [ "$DRY_RUN" -eq 1 ]; then
    say "Укажите версию: --go или --ss4."
    exit 1
fi

if [ ! -t 0 ]; then
    say "SSClash: установка"
    say "Запустите интерактивно или укажите: sh $0 --go --yes | --ss4 --yes | --memory"
    exit 0
fi

say "========================================"
say " SSClash: установка и обновление"
say "========================================"
say " устройство: $(cat /tmp/sysinfo/model 2>/dev/null || echo '?')"
say " OpenWrt $DISTRIB_RELEASE, $DISTRIB_ARCH"
core_now="$(core_version)"
if [ -n "$core_now" ]; then core_label=" (ядро $core_now)"; else core_label=""; fi
if go_installed; then
    say " установлено: SSClash-Go $(go_version)$core_label"
elif ss4_installed; then
    say " установлено: SSClash 4 $(pkg_version luci-app-ssclash)$core_label"
elif [ -n "$core_now" ]; then
    say " установлено: только ядро Mihomo $core_now"
else
    say " установлено: ничего"
fi

while :; do
    while :; do
        say ""
        say "Что установить?"
    say "  1) SSClash-Go — новая версия, веб-интерфейс :9091"
    say "  2) SSClash 4 — LuCI, Services → SSClash"
    say "  3) Память — лимиты GOGC / GOMEMLIMIT для mihomo"
    say "  0) Выйти"
    printf 'Выбор: '
    read choice

    case "$choice" in
        1|"") run_go_menu=1; break ;;
        2)     run_go_menu=0; break ;;
        3)     run_memory_tool ;;
        0)     say "Выход."; exit 0 ;;
        *)     say "Введите 1, 2, 3 или 0." ;;
    esac
done

use_latest_core

if [ "$run_go_menu" = "1" ]; then
    resolve_go_version
    while :; do
        say ""
        say "SSClash-Go"
        say "  версия: $GO_VER, целевое ядро: $CORE_VER"
        gv="$(go_version)"
        if [ -z "$gv" ]; then
            say "  клиент: не установлен"
        elif [ "$gv" = "$GO_VER" ]; then
            say "  клиент: $gv (последняя)"
        else
            say "  клиент: $gv → доступна $GO_VER"
        fi
        cv="$(core_version)"
        if [ -z "$cv" ]; then
            say "  ядро: не установлено"
        else
            say "  ядро: $cv"
        fi
        say ""
        say "  1) Установить всё (клиент + ядро)"
        say "  2) Установить только клиент"
        say "  3) Обновить только клиент"
        say "  4) Установить только ядро"
        say "  5) Обновить только ядро"
        say "  6) Проверить состояние"
        say "  7) Удалить SSClash-Go"
        say "  8) Обновить профили конфигурации"
        say "  9) Установить/обновить ядро сжатое UPX (для малого flash)"
        say "  0) Назад"
        printf 'Выбор: '
        read choice
        case "$choice" in
            ""|1)
                if [ "$DRY_RUN" -eq 0 ] && [ -x /opt/clash/bin/ssclash ] && [ -x "$CLASH_BIN" ] \
                   && [ "$(go_version)" = "$GO_VER" ] && [ "$(core_version)" = "$CORE_VER" ]; then
                    say "SSClash-Go $GO_VER и ядро $CORE_VER уже установлены — обновление не требуется."
                    if ask_yes "Переустановить принудительно?"; then
                        FORCE=1
                        install_go full
                    fi
                else
                    install_go full
                fi
                ;;
            2)
                if go_installed && [ "$(go_version)" = "$GO_VER" ] && [ -f /opt/clash/config.yaml ]; then
                    say "SSClash-Go $GO_VER и профили уже установлены — обновление не требуется."
                    if [ "$DRY_RUN" -eq 0 ] && ask_yes "Переустановить клиент и профили принудительно?"; then
                        FORCE=1
                        install_go client
                    fi
                else
                    install_go client
                fi
                ;;
            3)
                if go_installed; then
                    gv="$(go_version)"
                    if [ "$gv" = "$GO_VER" ]; then
                        say "SSClash-Go $GO_VER уже установлен — обновление не требуется."
                        if [ "$DRY_RUN" -eq 0 ] && ask_yes "Переустановить клиент принудительно?"; then
                            FORCE=1
                            install_go client-update
                        fi
                    else
                        install_go client-update
                    fi
                else
                    say "SSClash-Go не установлен — сначала пункт 2."
                fi
                ;;
            4)
                if choose_core; then
                    if [ "$DRY_RUN" -eq 0 ] && [ -x "$CLASH_BIN" ] && [ "$(core_version)" = "$CORE_VER" ]; then
                        say "Ядро Mihomo $CORE_VER уже установлено — обновление не требуется."
                        if ask_yes "Переустановить принудительно?"; then
                            FORCE=1
                            install_go core
                        fi
                    else
                        install_go core
                    fi
                    # выбор версии разовый: дальше «целевая» — последняя
                    use_latest_core
                fi
                ;;
            5)
                if go_installed; then
                    cv="$(core_version)"
                    if [ -z "$cv" ]; then
                        say "Ядро не установлено — используйте пункт 4."
                    else
                        # «Обновить ядро» всегда целится в последнюю версию,
                        # независимо от того, что выбирали в пункте 4.
                        use_latest_core
                        if [ "$cv" = "$CORE_VER" ]; then
                            say "Ядро Mihomo $CORE_VER (последнее) уже установлено — обновление не требуется."
                            if [ "$DRY_RUN" -eq 0 ] && ask_yes "Переустановить ядро принудительно?"; then
                                FORCE=1
                                install_go core
                            fi
                        else
                            say "Обновление ядра: $cv → $CORE_VER"
                            install_go core
                        fi
                    fi
                else
                    say "Сначала установите клиент (пункт 2)."
                fi
                ;;
            6)    show_status ;;
            7)    remove_go ;;
            8)    update_profiles ;;
            9)
                if go_installed; then
                    USE_UPX=1
                    cv="$(core_version)"
                    if [ -z "$cv" ]; then
                        if choose_core; then
                            install_go core
                            use_latest_core
                        fi
                    else
                        use_latest_core
                        say "Обновление ядра UPX: $cv → $CORE_VER"
                        install_go core
                    fi
                    USE_UPX=0
                else
                    say "Сначала установите клиент (пункт 2)."
                fi
                ;;
            0)    break ;;
            *)    say "Введите 1–9 или 0." ;;
        esac
    done
else
    while :; do
        say ""
        say "SSClash 4"
        say "  версия: $SS4_VER, целевое ядро: $CORE_VER"
        sv="$(pkg_version luci-app-ssclash)"
        if [ -n "$sv" ]; then
            say "  пакет: $sv (установлен)"
        else
            say "  пакет: не установлен"
        fi
        pr="$(cat /opt/clash/.ss4-profile 2>/dev/null)"
        [ -n "$pr" ] && say "  конфиг: $pr"
        cv2="$(core_version)"
        if [ -n "$cv2" ]; then
            say "  ядро: $cv2"
        else
            say "  ядро: не установлено"
        fi
        gv2="$(go_version)"
        if [ -n "$gv2" ]; then
            say "  SSClash-Go $gv2 — будет удалён при установке SSClash 4"
        fi
        say ""
        say "  1) Установить / обновить"
        say "  2) Обновить только ядро Mihomo"
        say "  3) Проверить состояние"
        say "  4) Удалить SSClash 4"
        say "  0) Назад"
        printf 'Выбор: '
        read choice
        case "$choice" in
            ""|1)
                ss4_ok=0
                case "$(pkg_version luci-app-ssclash)" in
                    "$SS4_VER"*) ss4_ok=1 ;;
                esac
                if [ "$DRY_RUN" -eq 0 ] && [ "$ss4_ok" -eq 1 ] && [ -x "$CLASH_BIN" ] \
                   && [ "$(core_version)" = "$CORE_VER" ]; then
                    say "SSClash 4 $SS4_VER и ядро $CORE_VER уже установлены — обновление не требуется."
                    if ask_yes "Переустановить принудительно?"; then
                        FORCE=1
                        install_ss4 full
                    fi
                else
                    install_ss4 full
                fi
                ;;
            2)
                if [ "$DRY_RUN" -eq 0 ] && [ -x "$CLASH_BIN" ] && [ "$(core_version)" = "$CORE_VER" ]; then
                    say "Ядро Mihomo $CORE_VER уже установлено — обновление не требуется."
                    if ask_yes "Переустановить принудительно?"; then
                        FORCE=1
                        install_ss4 core
                    fi
                else
                    install_ss4 core
                fi
                ;;
            3)    show_status ;;
            4)    remove_ss4 ;;
            0)    break ;;
            *)    say "Введите 1–4 или 0." ;;
        esac
    done
fi
done
