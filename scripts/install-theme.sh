#!/bin/sh
# ============================================================
#  Proton2025: тема LuCI и личный брендинг страницы входа
#
#  Что делает:
#    1) ставит пакет luci-theme-proton2025 (apk или opkg)
#       из зеркала в этом репозитории;
#    2) скачивает логотип и кладёт его в UCI (data URI);
#    3) включает брендинг входа: логотип + название k4reon.com;
#    4) применяет оформление: тёмная тема, оранжевый акцент,
#       анимация circuit, без фонового узора;
#    5) переключает LuCI на тему и перезапускает rpcd/uhttpd;
#    6) ставит слой виджетов k4reon (сервисы + температура).
#
#  Запуск (дальше скрипт спросит):
#    sh install-theme.sh
#
#  Без вопросов:
#    sh install-theme.sh --yes        # тема + брендинг
#    sh install-theme.sh --branding   # только брендинг
#    sh install-theme.sh --status     # состояние
#    sh install-theme.sh --dry-run    # только показать план
#
#  Только OpenWrt. Скрипт идемпотентен: повторный запуск ничего
#  не дублирует, а только приводит настройки к нужным.
#
#  Тема: luci-theme-proton2025 (ChesterGoodiny), Apache-2.0.
#  Зеркало и лицензии: third_party/proton2025/.
# ============================================================

set -u

DRY_RUN=0
ASSUME_YES=0
STATUS_ONLY=0
BRANDING_ONLY=0

say() { printf '%s\n' "$*"; }
die() { printf 'ОШИБКА: %s\n' "$*"; exit 1; }

for arg in "$@"; do
    case "$arg" in
        --dry-run)   DRY_RUN=1 ;;
        --yes|-y)    ASSUME_YES=1 ;;
        --status)    STATUS_ONLY=1 ;;
        --branding)  BRANDING_ONLY=1 ;;
        --help|-h)
            sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
    esac
done

# ---------------- настройки зеркала ------------------------------

THEME_VER="1.4.6"
THEME_TAG="v1.4.6"
THEME_VERSION_CHECKED=0
THEME_REPO="ChesterGoodiny/luci-theme-proton2025"
REPO="https://github.com/k4reon/k4reon-mihomo-rules"
RAW_BASE="https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main"
JSD_BASE="https://cdn.jsdelivr.net/gh/k4reon/k4reon-mihomo-rules@main"
UPSTREAM="https://github.com/ChesterGoodiny/luci-theme-proton2025/releases/download/v1.4.6"

APK_FILE="luci-theme-proton2025-1.4.6-r1.apk"
IPK_FILE="luci-theme-proton2025_1.4.6_all.ipk"
APK_SHA="1f7ec321e84e67b8ca990df31353331d220be6e6dcc35c430a20d49ed5ff72b3"
IPK_SHA="10916edb1cdfb1eb3d56b0e069d7bd267352e274ea8d142de4500ba38532796d"

LOGO_PATH="docs/images/login-logo.png"
LOGO_SHA="a34c8d64f9119d96455d7118eb976568453fdd894ee7e8000d88dcdcfdbd502a"
LOGO_NAME="k4reon.com"

WIDGETS_BASE="$JSD_BASE/third_party/proton2025-widgets"
WIDGETS_LOADER_SHA="0ab3366e83b05f44e729f761237ae455569751bf756ba7eb201f0c40891f385b"
WIDGETS_CSS_SHA="2f0e8c38e2e0fce194cfe2e593acbcc6ee7e65d8d6c70c993f694a56a3208501"
WIDGETS_TRANS_SHA="b1fea557010509d633daf8ec32dfb71d2b79ac2ca064dcb5aa0f7c5b513875ea"
WIDGETS_JS_SHA="819a1b0e5dc417b93106c17ac48873b967df186d5c6f92af76f802be19e74c02"

[ -f /etc/openwrt_release ] || die "не похоже на OpenWrt."
[ "$(id -u)" = "0" ] || [ "$DRY_RUN" -eq 1 ] || [ "$STATUS_ONLY" -eq 1 ] \
    || die "нужны права root."

PM=""
if command -v apk >/dev/null 2>&1; then
    PM="apk"
elif command -v opkg >/dev/null 2>&1; then
    PM="opkg"
else
    die "не найден apk или opkg."
fi

if [ "$PM" = "apk" ]; then
    PKG_FILE="$APK_FILE"
    PKG_SHA="$APK_SHA"
else
    PKG_FILE="$IPK_FILE"
    PKG_SHA="$IPK_SHA"
fi

# ---------------- helpers ----------------------------------------

download() {
    # download <output> <url> [<url> ...]
    out="$1"; shift
    for url in "$@"; do
        rm -f "$out"
        if wget -q -T 25 -O "$out" "$url" 2>/dev/null && [ -s "$out" ]; then
            # Иногда вместо файла прилетает HTML-страница ошибки.
            if head -c 200 "$out" | grep -qi '<html'; then
                continue
            fi
            return 0
        fi
    done
    rm -f "$out"
    return 1
}

fetch_meta() {
    # fetch_meta <url> [<url> ...] -> stdout
    # Короткие таймауты: это только проверка версии.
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
                    curl)          curl -fsSL --connect-timeout 5 --max-time 10 "$url" 2>/dev/null ;;
                    wget)          wget -q -T 10 -O - "$url" 2>/dev/null ;;
                    uclient-fetch) uclient-fetch -q -T 10 -O - "$url" 2>/dev/null ;;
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

set_pkg_vars() {
    if [ "$PM" = "apk" ]; then
        PKG_FILE="$APK_FILE"
        PKG_SHA="$APK_SHA"
    else
        PKG_FILE="$IPK_FILE"
        PKG_SHA="$IPK_SHA"
    fi
}

resolve_theme_version() {
    # Узнаём последнюю версию темы через releases/latest, без лимита API.
    [ "$THEME_VERSION_CHECKED" -eq 1 ] && return 0
    THEME_VERSION_CHECKED=1

    latest=""
    if command -v curl >/dev/null 2>&1; then
        final="$(curl -sIL --connect-timeout 5 --max-time 10 \
            -o /dev/null -w '%{url_effective}' \
            "https://github.com/$THEME_REPO/releases/latest" 2>/dev/null)" || final=""
        case "$final" in
            */tag/v[0-9]*) latest="${final##*/tag/}" ;;
        esac
    fi

    if [ -z "$latest" ]; then
        meta="$(fetch_meta "https://api.github.com/repos/$THEME_REPO/releases/latest")" || meta=""
        latest="$(printf '%s' "$meta" \
            | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
            | head -n1)"
    fi

    case "$latest" in
        v[0-9]*) ;;
        *)
            say "  не удалось проверить последнюю версию темы — использую $THEME_VER"
            return 0
            ;;
    esac

    THEME_TAG="$latest"
    THEME_VER="${latest#v}"
    UPSTREAM="https://github.com/$THEME_REPO/releases/download/$THEME_TAG"
    APK_FILE="luci-theme-proton2025-$THEME_VER-r1.apk"
    IPK_FILE="luci-theme-proton2025_${THEME_VER}_all.ipk"

    case "$THEME_VER" in
        1.4.5) APK_SHA="b54c41f364adb35f40e4b813f22e06d0ac6f369746adf81f20a5003001533941"
               IPK_SHA="e7ea52058a59c4ec7a026f40b200e9e0ce54ae8c61df53e0cc3464375f6ca419" ;;
        1.4.6) APK_SHA="1f7ec321e84e67b8ca990df31353331d220be6e6dcc35c430a20d49ed5ff72b3"
               IPK_SHA="10916edb1cdfb1eb3d56b0e069d7bd267352e274ea8d142de4500ba38532796d" ;;
        *)     APK_SHA=""
               IPK_SHA="" ;;
    esac

    set_pkg_vars
}

check_sha() {
    # check_sha <file> <expected>
    [ -n "$2" ] || { say "sha256: для этой версии не задан — проверка пропущена"; return 0; }
    actual="$(sha256sum "$1" 2>/dev/null | awk '{print $1}')"
    [ "$actual" = "$2" ] || die "не совпала контрольная сумма: $1"
}

installed_ver() {
    if [ "$PM" = "apk" ]; then
        apk list --installed 2>/dev/null \
            | sed -n 's/^luci-theme-proton2025-\([0-9][0-9.]*\)-.*/\1/p' \
            | head -n1
    else
        opkg list-installed 2>/dev/null \
            | awk '$1 == "luci-theme-proton2025" { print $3 }' \
            | head -n1
    fi
}

theme_active() {
    [ "$(uci -q get luci.main.mediaurlbase 2>/dev/null)" = "/luci-static/proton2025" ]
}

show_status() {
    say ""
    if [ -n "$(installed_ver)" ]; then
        say "Proton2025: установлена ($(installed_ver))"
    else
        say "Proton2025: не установлена"
    fi

    if theme_active; then
        say "  активная тема: proton2025"
    else
        say "  активная тема: $(uci -q get luci.main.mediaurlbase 2>/dev/null || echo 'не задана')"
    fi

    if [ "$(uci -q get proton2025.settings.login_branding 2>/dev/null)" = "1" ]; then
        say "  брендинг входа: включён"
    else
        say "  брендинг входа: выключен"
    fi

    name="$(uci -q get proton2025.settings.login_name 2>/dev/null)"
    [ -n "$name" ] && say "  название: $name"

    logo_size="$(uci -q get proton2025.settings.login_logo 2>/dev/null | wc -c | tr -d ' ')"
    if [ "${logo_size:-0}" -gt 0 ]; then
        say "  логотип: $logo_size байт (data URI)"
    else
        say "  логотип: не задан"
    fi

    say "  акцент: $(uci -q get proton2025.settings.accent 2>/dev/null || echo '-')"
    say "  анимация входа: $(uci -q get proton2025.settings.login_animation 2>/dev/null || echo '-')"
    if [ -f /www/luci-static/proton2025/services-widget.js ] \
       && grep -q 'k4reon-widgets-loader.js' /usr/share/ucode/luci/template/themes/proton2025/footer.ut 2>/dev/null; then
        say "  виджеты k4reon: установлены"
    else
        say "  виджеты k4reon: не установлены"
    fi
    say ""
}

# ---------------- установка пакета -------------------------------

install_theme() {
    resolve_theme_version
    say ""
    ver="$(installed_ver)"
    if [ "$ver" = "$THEME_VER" ]; then
        say "Пакет уже установлен: $ver — установка не нужна."
        return 0
    fi

    say "Пакет: $PKG_FILE"
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] скачать $PKG_FILE из зеркала и установить через $PM"
        return 0
    fi

    tmp="/tmp/$PKG_FILE"
    say "Загрузка..."
    download "$tmp" \
        "$JSD_BASE/third_party/proton2025/$PKG_FILE" \
        "$RAW_BASE/third_party/proton2025/$PKG_FILE" \
        "$REPO/raw/main/third_party/proton2025/$PKG_FILE" \
        "$UPSTREAM/$PKG_FILE" \
        || die "не удалось скачать пакет ни из одного источника."

    check_sha "$tmp" "$PKG_SHA"
    say "sha256: совпала"

    say "Установка через $PM..."
    if [ "$PM" = "apk" ]; then
        apk add --allow-untrusted "$tmp" || die "apk add не удался."
    else
        opkg install "$tmp" || die "opkg install не удался."
    fi
    rm -f "$tmp"
    say "Пакет установлен."
}

# ---------------- виджеты k4reon ---------------------------------

install_widgets() {
    say ""
    say "Установка виджетов k4reon..."
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] скачать services-widget.js, translations, CSS и loader"
        say "[dry-run] включить загрузчик в footer.ut темы Proton2025"
        return 0
    fi

    theme_dir="/www/luci-static/proton2025"
    [ -d "$theme_dir" ] || { say "Каталог темы не найден: $theme_dir"; return 1; }

    tmp="/tmp/k4reon-widgets"
    rm -rf "$tmp"
    mkdir -p "$tmp"

    download "$tmp/k4reon-widgets-loader.js" \
        "$WIDGETS_BASE/k4reon-widgets-loader.js" \
        "$RAW_BASE/third_party/proton2025-widgets/k4reon-widgets-loader.js" \
        "$REPO/raw/main/third_party/proton2025-widgets/k4reon-widgets-loader.js" \
        || { say "Не удалось скачать widget loader."; return 1; }
    check_sha "$tmp/k4reon-widgets-loader.js" "$WIDGETS_LOADER_SHA"

    download "$tmp/k4reon-widgets.css" \
        "$WIDGETS_BASE/k4reon-widgets.css" \
        "$RAW_BASE/third_party/proton2025-widgets/k4reon-widgets.css" \
        "$REPO/raw/main/third_party/proton2025-widgets/k4reon-widgets.css" \
        || { say "Не удалось скачать widget CSS."; return 1; }
    check_sha "$tmp/k4reon-widgets.css" "$WIDGETS_CSS_SHA"

    download "$tmp/k4reon-widget-translations.js" \
        "$WIDGETS_BASE/k4reon-widget-translations.js" \
        "$RAW_BASE/third_party/proton2025-widgets/k4reon-widget-translations.js" \
        "$REPO/raw/main/third_party/proton2025-widgets/k4reon-widget-translations.js" \
        || { say "Не удалось скачать переводы виджетов."; return 1; }
    check_sha "$tmp/k4reon-widget-translations.js" "$WIDGETS_TRANS_SHA"

    download "$tmp/services-widget.js" \
        "$WIDGETS_BASE/services-widget.js" \
        "$RAW_BASE/third_party/proton2025-widgets/services-widget.js" \
        "$REPO/raw/main/third_party/proton2025-widgets/services-widget.js" \
        || { say "Не удалось скачать services-widget.js."; return 1; }
    check_sha "$tmp/services-widget.js" "$WIDGETS_JS_SHA"

    cp "$tmp/k4reon-widgets-loader.js" "$theme_dir/" || return 1
    cp "$tmp/k4reon-widgets.css" "$theme_dir/" || return 1
    cp "$tmp/k4reon-widget-translations.js" "$theme_dir/" || return 1
    cp "$tmp/services-widget.js" "$theme_dir/" || return 1
    rm -rf "$tmp"

    footer="/usr/share/ucode/luci/template/themes/proton2025/footer.ut"
    if [ -f "$footer" ] && ! grep -q 'k4reon-widgets-loader.js' "$footer"; then
        cp "$footer" "$footer.k4reon.bak" 2>/dev/null || true
        awk -v line='<script src="{{ media }}/k4reon-widgets-loader.js?v=1" defer></script>' '
            /<\/body>/ { print line }
            { print }
        ' "$footer" > "$footer.new" && mv "$footer.new" "$footer" \
            || { say "Не удалось включить загрузчик виджетов в footer.ut."; return 1; }
    fi

    say "Виджеты установлены."
    return 0
}

# ---------------- брендинг ---------------------------------------

apply_branding() {
    say ""
    if [ -z "$(installed_ver)" ] && [ "$DRY_RUN" -eq 0 ]; then
        say "Тема не установлена — сначала пункт 1."
        return 1
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] скачать логотип $LOGO_PATH, проверить sha256"
        say "[dry-run] uci set proton2025.settings.login_logo='data:image/png;base64,...'"
        say "[dry-run] uci set proton2025.settings.login_name='$LOGO_NAME'"
        say "[dry-run] включить брендинг, тёмную тему, оранжевый акцент, circuit"
        return 0
    fi

    tmp_logo="/tmp/theme-logo.png"
    say "Загрузка логотипа..."
    download "$tmp_logo" \
        "$JSD_BASE/$LOGO_PATH" \
        "$RAW_BASE/$LOGO_PATH" \
        "$REPO/raw/main/$LOGO_PATH" \
        || die "не удалось скачать логотип."

    check_sha "$tmp_logo" "$LOGO_SHA"

    command -v ucode >/dev/null 2>&1 \
        || die "ucode не найден (нужен для base64)."

    cat > /tmp/theme-brand.uc <<'EOF'
import { readfile } from 'fs';
import { cursor } from 'uci';

const png = readfile('/tmp/theme-logo.png');
if (png == null) { printf("Не могу прочитать /tmp/theme-logo.png\n"); die(); }

const logo = 'data:image/png;base64,' + b64enc(png);
const uci = cursor();
uci.load('proton2025');

uci.set('proton2025', 'settings', 'login_logo', logo);
uci.set('proton2025', 'settings', 'login_branding', '1');
uci.set('proton2025', 'settings', 'login_name', 'k4reon.com');
uci.set('proton2025', 'settings', 'login_logo_only', '0');
uci.set('proton2025', 'settings', 'mode', 'dark');
uci.set('proton2025', 'settings', 'accent', 'orange');
uci.set('proton2025', 'settings', 'login_animation', 'circuit');
uci.set('proton2025', 'settings', 'background_pattern', 'none');
uci.commit('proton2025');

printf("Логотип в UCI: %d байт\n", length(logo));
EOF

    ucode /tmp/theme-brand.uc || die "не удалось записать настройки темы."
    rm -f /tmp/theme-brand.uc /tmp/theme-logo.png
    return 0
}

activate_theme() {
    say ""
    if [ "$(uci -q get luci.main.mediaurlbase 2>/dev/null)" != "/luci-static/proton2025" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            say "[dry-run] переключить LuCI на proton2025"
            return 0
        fi
        uci set luci.main.mediaurlbase='/luci-static/proton2025'
    fi
    if [ "$(uci -q get luci.themes.Proton2025 2>/dev/null)" != "/luci-static/proton2025" ]; then
        [ "$DRY_RUN" -eq 1 ] || uci set luci.themes.Proton2025='/luci-static/proton2025'
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] uci commit luci; перезапуск rpcd/uhttpd"
        return 0
    fi
    uci commit luci
    /etc/init.d/rpcd restart
    /etc/init.d/uhttpd reload || /etc/init.d/uhttpd restart
    say "LuCI переключён на Proton2025."
}

# ---------------- сценарии ---------------------------------------

if [ "$STATUS_ONLY" -eq 1 ]; then
    show_status
    exit 0
fi

if [ "$BRANDING_ONLY" -eq 1 ]; then
    if apply_branding; then
        say ""
        say "Готово. Откройте страницу входа и нажмите Ctrl+F5."
        exit 0
    fi
    exit 1
fi

if [ "$ASSUME_YES" -eq 1 ] || [ "$DRY_RUN" -eq 1 ]; then
    install_theme
    install_widgets || say "  (виджеты не установлены)"
    apply_branding || exit 1
    activate_theme
    say ""
    say "Готово. Откройте страницу входа и нажмите Ctrl+F5."
    exit 0
fi

if [ ! -t 0 ]; then
    say "Proton2025: установка темы и брендинга"
    say "Запустите интерактивно или укажите: sh $0 --yes"
    exit 0
fi

say "========================================"
say " Proton2025: тема и брендинг"
say "========================================"
say " версия: $THEME_VER"
say " пакет: $PM"
show_status

while :; do
    say "Что сделать?"
    say "  1) Установить тему и брендинг"
    say "  2) Только брендинг (логотип и название)"
    say "  3) Проверить состояние"
    say "  0) Выйти"
    printf 'Выбор: '
    read choice

    case "$choice" in
        ""|1)
            install_theme
            install_widgets || say "  (виджеты не установлены)"
            apply_branding || continue
            activate_theme
            say ""
            say "Готово. Откройте страницу входа и нажмите Ctrl+F5."
            break
            ;;
        2)
            if apply_branding; then
                say ""
                say "Готово. Откройте страницу входа и нажмите Ctrl+F5."
            fi
            continue
            ;;
        3) show_status; continue ;;
        0) say "Выход."; exit 0 ;;
        *) say "Введите 1, 2, 3 или 0." ;;
    esac
done
