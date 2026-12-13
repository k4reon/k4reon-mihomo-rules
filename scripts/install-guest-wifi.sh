#!/bin/sh
# ============================================================
#  Гостевая Wi-Fi сеть для OpenWrt (+ обход SSClash)
#
#  Создаёт отдельную сеть guest, SSID на всех radio, DHCP, firewall
#  и исключает гостевую подсеть из SSClash (Go / 4 / без SSClash).
#
#  Запуск:
#    sh install-guest-wifi.sh
#
#  Без вопросов:
#    sh install-guest-wifi.sh --ssid "Kavaka-Guest" --password "12345678" --yes
#    sh install-guest-wifi.sh --status
#    sh install-guest-wifi.sh --repair       # починить br-guest без смены SSID/пароля
#    sh install-guest-wifi.sh --qr           # только QR по текущей сети
#    sh install-guest-wifi.sh --uninstall --yes
#    sh install-guest-wifi.sh --dry-run
#
#  Пароль в интерактивном режиме вводится открыто и дважды.
#  При создании делает QR (WIFI:...) для печати: SVG/PNG + HTML-карточка.
#  Только OpenWrt 24.10 / 25.12.
# ============================================================

set -u

DRY_RUN=0
ASSUME_YES=0
STATUS_ONLY=0
UNINSTALL=0
REPAIR=0
QR_ONLY=0
QR_AT_CREATE=1
SSID=""
PASSWORD=""
SUBNET=""
DNS=""
ISOLATE=1
PM=""
IP=""
NETMASK=""
PREFIX=""
NETWORK=""
BROADCAST=""

say() { printf '%s\n' "$*"; }
die() { printf 'ОШИБКА: %s\n' "$*"; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --yes|-y)  ASSUME_YES=1 ;;
        --status)  STATUS_ONLY=1 ;;
        --uninstall) UNINSTALL=1 ;;
        --repair)  REPAIR=1 ;;
        --qr)      QR_ONLY=1 ;;
        --no-qr)   QR_AT_CREATE=0 ;;
        --ssid) SSID="${2:-}"; shift ;;
        --ssid=*) SSID="${1#*=}" ;;
        --password) PASSWORD="${2:-}"; shift ;;
        --password=*) PASSWORD="${1#*=}" ;;
        --subnet) SUBNET="${2:-}"; shift ;;
        --subnet=*) SUBNET="${1#*=}" ;;
        --dns) DNS="${2:-}"; shift ;;
        --dns=*) DNS="${1#*=}" ;;
        --no-isolate) ISOLATE=0 ;;
        --help|-h)
            sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) die "неизвестный аргумент: $1" ;;
    esac
    shift
done

[ -f /etc/openwrt_release ] || die "не похоже на OpenWrt."
[ "$(id -u)" = "0" ] || [ "$STATUS_ONLY" -eq 1 ] || [ "$DRY_RUN" -eq 1 ] || die "нужны права root."

command -v uci >/dev/null 2>&1 || die "не найден uci."
[ -x /bin/ipcalc.sh ] || die "не найден /bin/ipcalc.sh."

if command -v apk >/dev/null 2>&1; then
    PM="apk"
elif command -v opkg >/dev/null 2>&1; then
    PM="opkg"
fi

# ---------------- SSClash ----------------------------------------

SS_MODE="none"
if [ -x /etc/init.d/ssclash ] && [ -x /opt/clash/bin/ssclash ]; then
    SS_MODE="go"
elif [ -x /etc/init.d/clash ]; then
    SS_MODE="ss4"
fi

# ---------------- helpers ----------------------------------------

detect_radios() {
    uci show wireless 2>/dev/null \
        | sed -n "s/^wireless\.\([^.=]*\)=wifi-device$/\1/p"
}

existing_value() {
    uci -q get "$1" 2>/dev/null || true
}

parse_subnet() {
    # parse_subnet <cidr>; sets IP NETMASK PREFIX NETWORK BROADCAST COUNT
    sub="$1"
    case "$sub" in
        */*) ;;
        *) sub="$sub/24" ;;
    esac
    eval "$(ipcalc.sh "$sub")" || return 1
    [ -n "${IP:-}" ] && [ -n "${PREFIX:-}" ] && [ -n "${NETWORK:-}" ]
}

validate_ssid() {
    # Достаточно непустого имени. Ограничение 802.11 в 32 байта не проверяем:
    # при необходимости драйвер сам обрежет SSID.
    [ -n "$1" ]
}

validate_password() {
    p="$1"
    [ "${#p}" -ge 8 ] && [ "${#p}" -le 63 ]
}

ask_ssid() {
    [ -n "$SSID" ] && return 0
    def="$(existing_value wireless.guest_radio0.ssid)"
    [ -n "$def" ] || def="Guest"
    if [ ! -t 0 ]; then
        SSID="$def"
        return 0
    fi
    while :; do
        printf 'Имя гостевой сети (SSID) [%s]: ' "$def"
        read -r ans
        [ -n "$ans" ] && SSID="$ans" || SSID="$def"
        validate_ssid "$SSID" && break
        say "Имя сети не может быть пустым."
        SSID=""
    done
}

ask_password() {
    [ -n "$PASSWORD" ] && { validate_password "$PASSWORD" || die "пароль должен быть 8–63 символа."; return 0; }
    cur="$(existing_value wireless.guest_radio0.key)"
    if [ ! -t 0 ]; then
        if [ -n "$PASSWORD" ]; then
            validate_password "$PASSWORD" || die "пароль должен быть 8–63 символа."
            return 0
        fi
        if [ -n "$cur" ]; then
            PASSWORD="$cur"
            return 0
        fi
        die "неинтерактивный режим: укажите --password."
    fi
    tries=0
    while [ "$tries" -lt 3 ]; do
        tries=$((tries + 1))
        if [ -n "$cur" ]; then
            printf 'Пароль Wi-Fi (мин. 8 символов, Enter — оставить текущий): '
        else
            printf 'Пароль Wi-Fi (мин. 8 символов): '
        fi
        read -r pw1
        if [ -z "$pw1" ] && [ -n "$cur" ]; then
            PASSWORD="$cur"
            return 0
        fi
        if ! validate_password "$pw1"; then
            say "Пароль должен быть от 8 до 63 символов."
            continue
        fi
        printf 'Повторите пароль: '
        read -r pw2
        if [ "$pw1" = "$pw2" ]; then
            PASSWORD="$pw1"
            return 0
        fi
        say "Пароли не совпали, попробуйте ещё раз."
    done
    die "не удалось задать пароль."
}

ask_subnet() {
    [ -n "$SUBNET" ] && return 0
    cur="$(existing_value network.guest.ipaddr)"
    curm="$(existing_value network.guest.netmask)"
    if [ -n "$cur" ]; then
        case "$cur" in
            */*) def="$cur" ;;
            *)   def="$cur/24" ;;
        esac
    else
        def="192.168.30.1/24"
    fi
    if [ ! -t 0 ]; then
        SUBNET="$def"
        return 0
    fi
    while :; do
        printf 'Подсеть [%s]: ' "$def"
        read -r ans
        [ -n "$ans" ] && SUBNET="$ans" || SUBNET="$def"
        if parse_subnet "$SUBNET"; then
            case "$PREFIX" in
                24|25|26|27|28|29) break ;;
                *) say "Для гостевой сети нужна маска /24–/29." ;;
            esac
        else
            say "Не удалось разобрать подсеть: $SUBNET"
        fi
    done
}

ask_dns() {
    [ -n "$DNS" ] && return 0
    cur="$(uci -q get dhcp.guest.dhcp_option 2>/dev/null | sed -n 's/^6,//p' | head -n1)"
    [ -n "$cur" ] || cur="8.8.8.8,77.88.8.8"
    if [ ! -t 0 ]; then
        DNS="$cur"
        return 0
    fi
    printf 'DNS для гостей [%s]: ' "$cur"
    read -r ans
    [ -n "$ans" ] && DNS="$ans" || DNS="$cur"
    case "$DNS" in
        *[!0-9.,]*) die "неверный DNS: $DNS" ;;
    esac
}

check_subnet_conflict() {
    # Не даём занять сеть, которая уже используется (кроме самого guest).
    for cidr in $(ip addr show 2>/dev/null | sed -n 's/.*inet \([0-9.]*\/[0-9]*\).*/\1/p'); do
        cnet="$(ipcalc.sh "$cidr" 2>/dev/null | sed -n 's/^NETWORK=//p')"
        cpref="$(ipcalc.sh "$cidr" 2>/dev/null | sed -n 's/^PREFIX=//p')"
        [ "$cnet" = "$NETWORK" ] && [ "$cpref" = "$PREFIX" ] || continue
        case "$cidr" in
            "$IP"/"$PREFIX") continue ;;
        esac
        say "Подсеть $NETWORK/$PREFIX уже используется ($cidr)."
        return 1
    done
    return 0
}

backup_configs() {
    bk="/root/guest-wifi-bak-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$bk" || return 1
    chmod 700 "$bk" 2>/dev/null || true

    for f in /etc/config/network /etc/config/dhcp /etc/config/wireless /etc/config/firewall \
             /etc/config/clash /etc/config/ssclash \
             /opt/clash/config.yaml /opt/clash/.ssclash/settings; do
        [ -f "$f" ] && cp "$f" "$bk"/ 2>/dev/null || true
    done

    find "$bk" -type f -exec chmod 600 {} \; 2>/dev/null || true

    # Храним только 5 последних бэкапов этого скрипта.
    ls -1dt /root/guest-wifi-bak-* 2>/dev/null | tail -n +6 | while read -r old; do
        [ -n "$old" ] && rm -rf "$old" 2>/dev/null || true
    done

    say "  бэкап: $bk (хранятся 5 последних)"
    return 0
}

# ---------------- QR --------------------------------------------

qr_escape() {
    printf '%s' "$1" | sed 's/[\\;,:"]/\\&/g'
}

html_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}

qr_install() {
    case "$PM" in
        apk)  apk update >/dev/null 2>&1 || true
              apk add qrencode >/dev/null 2>&1 ;;
        opkg) opkg update >/dev/null 2>&1 || true
              opkg install qrencode >/dev/null 2>&1 ;;
        *)    return 1 ;;
    esac
}

qr_generate() {
    ssid="${SSID:-$(uci -q get wireless.guest_radio0.ssid 2>/dev/null)}"
    pass="${PASSWORD:-$(uci -q get wireless.guest_radio0.key 2>/dev/null)}"
    [ -n "$ssid" ] || { say "Гостевая сеть не настроена — QR не для чего делать."; return 1; }
    [ -n "$pass" ] || { say "Не найден пароль гостевой сети."; return 1; }

    wifi="WIFI:T:WPA;S:$(qr_escape "$ssid");P:$(qr_escape "$pass");;"
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] QR: $wifi"
        return 0
    fi

    if ! command -v qrencode >/dev/null 2>&1; then
        if [ "$ASSUME_YES" -eq 1 ]; then
            say "Установка qrencode..."
            qr_install >/dev/null 2>&1 || true
        elif [ -t 0 ]; then
            printf 'qrencode не установлен. Установить (≈24 КБ)? [Y/n]: '
            read -r ans
            case "$ans" in
                n|N|no|нет) ;;
                *) qr_install >/dev/null 2>&1 || true ;;
            esac
        fi
    fi

    if ! command -v qrencode >/dev/null 2>&1; then
        say "qrencode недоступен. WIFI-строка для QR:"
        say "  $wifi"
        return 1
    fi

    svg="/www/guest-wifi-qr.svg"
    png="/www/guest-wifi-qr.png"
    rm -f "$svg" "$png"
    qrencode -t SVG -o "$svg" "$wifi" 2>/dev/null || true
    qrencode -t PNG -o "$png" "$wifi" 2>/dev/null || true
    if [ ! -s "$svg" ] && [ ! -s "$png" ]; then
        say "Не удалось создать QR-код."
        return 1
    fi

    img="/guest-wifi-qr.svg"
    [ -s "$svg" ] || img="/guest-wifi-qr.png"
    cat > /www/guest-wifi-card.html <<HTML
<!doctype html>
<html><head><meta charset="utf-8"><title>Wi-Fi</title>
<style>
body{font-family:sans-serif;text-align:center;margin:24px}
h1{font-size:28px;margin:8px 0}
.p{font-size:22px;margin:4px 0 16px}
img{width:320px;height:320px}
</style></head><body>
<h1>$(html_escape "$ssid")</h1>
<p class="p">Пароль: <b>$(html_escape "$pass")</b></p>
<img src="$img" alt="QR">
<p>Наведите камеру телефона на QR-код</p>
</body></html>
HTML

    cp "$svg" /root/guest-wifi-qr.svg 2>/dev/null || true
    cp "$png" /root/guest-wifi-qr.png 2>/dev/null || true
    cp /www/guest-wifi-card.html /root/guest-wifi-card.html 2>/dev/null || true
    chmod 644 "$svg" "$png" /www/guest-wifi-card.html 2>/dev/null || true
    chmod 600 /root/guest-wifi-qr.svg /root/guest-wifi-qr.png /root/guest-wifi-card.html 2>/dev/null || true

    lanip="$(uci -q get network.lan.ipaddr 2>/dev/null | cut -d/ -f1)"
    say ""
    say "QR-код для печати:"
    say "  http://${lanip:-192.168.1.1}/guest-wifi-card.html"
    say "  /www/guest-wifi-card.html, /www/guest-wifi-qr.svg"
    say "  WIFI: $wifi"
    return 0
}

# ---------------- SSClash bypass --------------------------------

ssclash_go_bypass() {
    settings="/opt/clash/.ssclash/settings"
    [ -f "$settings" ] || return 0
    cidr="$NETWORK/$PREFIX"
    cur="$(sed -n 's/^BYPASS_SOURCES=//p' "$settings" | head -n1)"
    case ",$cur," in
        *",$cidr,"*) say "  SSClash-Go: $cidr уже в BYPASS_SOURCES"; return 0 ;;
    esac
    if [ -z "$cur" ]; then
        new="$cidr"
    else
        new="$cur,$cidr"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        say "  [dry-run] SSClash-Go: BYPASS_SOURCES → $new"
        return 0
    fi
    cp "$settings" "$settings.bak.guest" 2>/dev/null || true
    sed -i "s#^BYPASS_SOURCES=.*#BYPASS_SOURCES=$new#" "$settings" \
        || { say "  [!] не удалось обновить BYPASS_SOURCES"; return 1; }
    say "  SSClash-Go: добавлен $cidr в BYPASS_SOURCES, перезапуск..."
    /etc/init.d/ssclash restart >/dev/null 2>&1 || say "  [!] SSClash не перезапустился"
    sleep 5
    if nft list table inet clash 2>/dev/null | grep -q "$cidr"; then
        say "  SSClash-Go: обход применён (nft)."
    else
        say "  [!] $cidr не появился в nft — проверьте SSClash."
        return 1
    fi
}

ssclash_ss4_bypass() {
    cidr="$NETWORK/$PREFIX"
    nft list table inet clash >/dev/null 2>&1 || return 0
    if nft list chain inet clash CLASH_MARK 2>/dev/null | grep -q "ip saddr $cidr"; then
        say "  SSClash 4: $cidr уже обходится (nft)."
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        say "  [dry-run] SSClash 4: nft insert $cidr → mark 0x2"
        return 0
    fi
    nft insert rule inet clash CLASH_MARK ip saddr "$cidr" meta mark set 0x2 2>/dev/null || true
    nft insert rule inet clash CLASH_MARK ip daddr "$cidr" meta mark set 0x2 2>/dev/null || true
    say "  SSClash 4: nft-обход добавлен."

    # Постоянный обход после загрузки (SSClash 4 пересоздаёт nft при старте).
    init="/etc/init.d/guest-wifi-bypass"
    cat > "$init" <<EOF
#!/bin/sh /etc/rc.common
START=99
start() {
    n=0
    while [ \$n -lt 30 ]; do
        nft list table inet clash >/dev/null 2>&1 && break
        n=\$((n + 1))
        sleep 1
    done
    nft list chain inet clash CLASH_MARK 2>/dev/null | grep -q "ip saddr $cidr" && return 0
    nft insert rule inet clash CLASH_MARK ip saddr $cidr meta mark set 0x2 2>/dev/null || true
    nft insert rule inet clash CLASH_MARK ip daddr $cidr meta mark set 0x2 2>/dev/null || true
}
EOF
    chmod 755 "$init"
    "$init" enable >/dev/null 2>&1 || true
    say "  SSClash 4: создан $init (обход после загрузки)."
}

ssclash_apply_bypass() {
    case "$SS_MODE" in
        go)  ssclash_go_bypass ;;
        ss4) ssclash_ss4_bypass ;;
        *)   say "  SSClash не найден — обход не требуется." ;;
    esac
}

ssclash_remove_bypass() {
    [ -n "$NETWORK" ] && [ -n "$PREFIX" ] || return 0
    cidr="$NETWORK/$PREFIX"
    case "$SS_MODE" in
        go)
            settings="/opt/clash/.ssclash/settings"
            [ -f "$settings" ] || return 0
            sed -i "s#,$cidr##g; s#$cidr,##g; s#^BYPASS_SOURCES=$cidr\$#BYPASS_SOURCES=#" "$settings" 2>/dev/null || true
            /etc/init.d/ssclash restart >/dev/null 2>&1 || true
            ;;
        ss4)
            if nft list table inet clash >/dev/null 2>&1; then
                nft -a list chain inet clash CLASH_MARK 2>/dev/null \
                    | grep -F "$cidr" \
                    | sed -n 's/.*handle \([0-9][0-9]*\).*/\1/p' \
                    | while read -r h; do
                        [ -n "$h" ] && nft delete rule inet clash CLASH_MARK handle "$h" 2>/dev/null || true
                    done
            fi
            rm -f /etc/init.d/guest-wifi-bypass
            /etc/init.d/guest-wifi-bypass disable >/dev/null 2>&1 || true
            ;;
    esac
}

# ---------------- repair ----------------------------------------

repair_guest_bridge() {
    say ""
    if ! uci -q get network.guest >/dev/null 2>&1; then
        say "Гостевая сеть не настроена."
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] br-guest будет постоянным устройством, Wi-Fi перезапустится."
        return 0
    fi

    backup_configs || die "не удалось создать бэкап."

    uci set network.guest_dev=device
    uci set network.guest_dev.name='br-guest'
    uci set network.guest_dev.type='bridge'
    uci set network.guest_dev.bridge_empty='1'
    uci -q delete network.guest.type
    uci -q delete network.guest.ifname
    uci set network.guest.device='br-guest'
    uci commit network

    say "Перезапуск сети и Wi-Fi..."
    /etc/init.d/network reload >/dev/null 2>&1 || true
    sleep 2
    wifi down
    sleep 2
    wifi up
    sleep 12
    ifup guest >/dev/null 2>&1 || true
    sleep 2

    if ip -4 addr show br-guest 2>/dev/null | grep -q 'inet '; then
        say "Готово: br-guest поднят."
        say "Мост: $(ls /sys/class/net/br-guest/brif 2>/dev/null | tr '\n' ' ')"
    else
        say "[!] Гостевой интерфейс не получил адрес."
        say "    Перезагрузи роутер: reboot"
        return 1
    fi
    return 0
}

# ---------------- create/update --------------------------------

create_guest() {
    say ""
    say "Гостевая сеть:"

    keep=0
    if uci -q get network.guest >/dev/null 2>&1; then
        if [ "$ASSUME_YES" -eq 1 ]; then
            keep=1
        else
            printf 'Сеть уже настроена. Оставить текущие SSID, пароль, подсеть и DNS? [Y/n]: '
            read -r ans
            case "$ans" in
                n|N|no|нет|Нет) keep=0 ;;
                *) keep=1 ;;
            esac
        fi
    fi

    if [ "$keep" -eq 1 ]; then
        [ -n "$SSID" ] || SSID="$(existing_value wireless.guest_radio0.ssid)"
        [ -n "$PASSWORD" ] || PASSWORD="$(existing_value wireless.guest_radio0.key)"
        curip="$(existing_value network.guest.ipaddr)"
        curmask="$(existing_value network.guest.netmask)"
        if [ -n "$curip" ] && [ -z "$SUBNET" ]; then
            case "$curip" in
                */*) SUBNET="$curip" ;;
                *)   SUBNET="$curip/${curmask:-24}" ;;
            esac
        fi
        [ -n "$DNS" ] || DNS="$(uci -q get dhcp.guest.dhcp_option 2>/dev/null | sed -n 's/^6,//p' | head -n1)"
        [ -n "$DNS" ] || DNS="8.8.8.8,77.88.8.8"
        [ -n "$SSID" ] || die "не удалось прочитать текущий SSID."
        [ -n "$PASSWORD" ] || die "не удалось прочитать текущий пароль."
        [ -n "$SUBNET" ] || die "не удалось прочитать текущую подсеть."
        say "  параметры: оставляю текущие"
    fi

    ask_ssid
    ask_password
    ask_subnet
    ask_dns

    parse_subnet "$SUBNET" || die "не удалось разобрать подсеть."
    [ "$IP" != "$NETWORK" ] || die "укажите адрес роутера в подсети, например 192.168.30.1/24."
    check_subnet_conflict || die "подсеть конфликтует с существующей."

    say ""
    if [ "$PREFIX" = "24" ]; then
        base="${NETWORK%.*}"
        dhcp_plan="$base.100–$base.199"
    else
        dhcp_plan="смещение 100–199 от $NETWORK"
    fi
    say "  SSID:        $SSID"
    say "  пароль:      $PASSWORD"
    say "  подсеть:     $IP/$PREFIX"
    say "  DHCP:        $dhcp_plan"
    say "  DNS:         $DNS"
    say "  изоляция:    $([ "$ISOLATE" -eq 1 ] && echo да || echo нет)"
    say "  SSClash:     $SS_MODE"
    say ""

    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] конфиги не меняются."
        return 0
    fi
    if [ "$ASSUME_YES" -eq 0 ]; then
        printf 'Применить? [Y/n]: '
        read -r ans
        case "$ans" in
            n|N|no|нет) say "Отменено."; return 1 ;;
        esac
    fi

    backup_configs || die "не удалось создать бэкап."

    # network
    # br-guest как отдельное устройство: netifd не удаляет его при
    # wifi/roamd reload, иначе hostapd не может поднять гостевой BSS.
    uci set network.guest_dev=device
    uci set network.guest_dev.name='br-guest'
    uci set network.guest_dev.type='bridge'
    uci set network.guest_dev.bridge_empty='1'
    uci set network.guest=interface
    uci set network.guest.proto='static'
    uci -q delete network.guest.type
    uci -q delete network.guest.ifname
    uci set network.guest.device='br-guest'
    uci set network.guest.ipaddr="$IP"
    uci set network.guest.netmask="$NETMASK"
    uci commit network
    /etc/init.d/network reload >/dev/null 2>&1 || true

    # dhcp
    uci set dhcp.guest=dhcp
    uci set dhcp.guest.interface='guest'
    uci set dhcp.guest.start='100'
    uci set dhcp.guest.limit='100'
    uci set dhcp.guest.leasetime='2h'
    uci set dhcp.guest.dhcpv4='server'
    uci set dhcp.guest.dhcpv6='disabled'
    uci set dhcp.guest.ra='disabled'
    uci set dhcp.guest.ndp='disabled'
    uci -q delete dhcp.guest.dhcp_option
    uci add_list dhcp.guest.dhcp_option="6,$DNS"
    uci commit dhcp

    # wireless
    for radio in $(detect_radios); do
        sec="guest_$radio"
        uci set wireless.$sec=wifi-iface
        uci set wireless.$sec.device="$radio"
        uci set wireless.$sec.mode='ap'
        uci set wireless.$sec.network='guest'
        uci set wireless.$sec.ssid="$SSID"
        uci set wireless.$sec.encryption='psk2'
        uci set wireless.$sec.key="$PASSWORD"
        uci set wireless.$sec.disabled='0'
        if [ "$ISOLATE" -eq 1 ]; then
            uci set wireless.$sec.isolate='1'
        else
            uci -q delete wireless.$sec.isolate
        fi
    done
    uci commit wireless

    # firewall
    uci set firewall.guest=zone
    uci set firewall.guest.name='guest'
    uci set firewall.guest.input='REJECT'
    uci set firewall.guest.output='ACCEPT'
    uci set firewall.guest.forward='REJECT'
    uci set firewall.guest.network='guest'

    uci set firewall.guest_wan=forwarding
    uci set firewall.guest_wan.src='guest'
    uci set firewall.guest_wan.dest='wan'

    uci set firewall.guest_dhcp=rule
    uci set firewall.guest_dhcp.name='Guest-DHCP'
    uci set firewall.guest_dhcp.src='guest'
    uci set firewall.guest_dhcp.proto='udp'
    uci set firewall.guest_dhcp.dest_port='67'
    uci set firewall.guest_dhcp.target='ACCEPT'

    uci set firewall.guest_dns=rule
    uci set firewall.guest_dns.name='Guest-DNS'
    uci set firewall.guest_dns.src='guest'
    uci set firewall.guest_dns.proto='tcpudp'
    uci set firewall.guest_dns.dest_port='53'
    uci set firewall.guest_dns.target='ACCEPT'
    uci commit firewall

    say "Применение Wi-Fi..."
    wifi reload
    sleep 2
    /etc/init.d/network reload >/dev/null 2>&1 || true
    ifup guest >/dev/null 2>&1 || true
    sleep 3
    /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
    /etc/init.d/firewall reload >/dev/null 2>&1 || true
    sleep 2

    ssclash_apply_bypass

    say ""
    say "Готово."
    if [ -d /sys/class/net/br-guest/brif ]; then
        say "Мост: br-guest ($(ls /sys/class/net/br-guest/brif 2>/dev/null | tr '\n' ' '))"
    else
        say "[!] br-guest не создан — проверьте network.guest.type=bridge и radio."
    fi
    say "SSID: $SSID, подсеть: $IP/$PREFIX"
    if [ "$QR_AT_CREATE" -eq 1 ]; then
        qr_generate || true
    fi
    return 0
}

# ---------------- status ----------------------------------------

show_status() {
    say ""
    say "Гостевая сеть:"
    if uci -q get network.guest >/dev/null 2>&1; then
        say "  интерфейс: guest"
        say "  адрес:     $(uci -q get network.guest.ipaddr)/$(uci -q get network.guest.netmask)"
        say "  bridge:    $(uci -q get network.guest_dev.name || uci -q get network.guest.type)"
        if [ -z "$(uci -q get network.guest_dev)" ] && [ "$(uci -q get network.guest.type)" = "bridge" ]; then
            say "  [!] старый формат bridge: перезапустите создание/обновление,"
            say "      иначе br-guest может пропасть после reboot/reload."
        fi
        say "  SSID:      $(uci -q get wireless.guest_radio0.ssid)"
        say "  DHCP:      $(uci -q get dhcp.guest.start)–$(( $(uci -q get dhcp.guest.start) + $(uci -q get dhcp.guest.limit) - 1 ))"
        say "  DNS:       $(uci -q get dhcp.guest.dhcp_option | sed -n 's/^6,//p' | head -n1)"
        say "  изоляция:  $(uci -q get wireless.guest_radio0.isolate)"
    else
        say "  не настроена"
    fi
    say "  SSClash:   $SS_MODE"
    if [ "$SS_MODE" = "go" ]; then
        say "  bypass:    $(sed -n 's/^BYPASS_SOURCES=//p' /opt/clash/.ssclash/settings | head -n1)"
    elif [ "$SS_MODE" = "ss4" ]; then
        say "  nft:       $(nft list chain inet clash CLASH_MARK 2>/dev/null | grep -c '0x2' ) правил mark 0x2"
    fi
    if [ -d /sys/class/net/br-guest/brif ]; then
        say "  мост:      $(ls /sys/class/net/br-guest/brif 2>/dev/null | tr '\n' ' ')"
    fi
    say ""
    say "SSID на радио:"
    iw dev 2>/dev/null | grep -E 'Interface|ssid' | sed 's/^/  /' || true
    say ""
    say "Гостевые leases:"
    awk '$2 ~ /^'"$NETWORK"'\./ {print}' /tmp/dhcp.leases 2>/dev/null | sed 's/^/  /' || true
    if [ -f /www/guest-wifi-card.html ]; then
        lanip="$(uci -q get network.lan.ipaddr 2>/dev/null | cut -d/ -f1)"
        say ""
        say "QR/карточка: http://${lanip:-192.168.1.1}/guest-wifi-card.html"
    fi
    say ""
}

# ---------------- uninstall -------------------------------------

uninstall_guest() {
    say ""
    if ! uci -q get network.guest >/dev/null 2>&1; then
        say "Гостевая сеть не настроена."
        return 0
    fi
    say "Будет удалено: сеть guest, SSID на радио, DHCP, зона firewall, обход SSClash."
    if [ "$DRY_RUN" -eq 1 ]; then
        say "[dry-run] ничего не меняется."
        return 0
    fi
    if [ "$ASSUME_YES" -eq 0 ]; then
        printf 'Удалить гостевую сеть? [y/N]: '
        read -r ans
        case "$ans" in
            y|Y|yes|да|Да) ;;
            *) say "Отменено."; return 1 ;;
        esac
    fi
    backup_configs || true

    ip="$(uci -q get network.guest.ipaddr)"
    mask="$(uci -q get network.guest.netmask)"
    if [ -n "$ip" ]; then
        case "$ip" in
            */*) parse_subnet "$ip" 2>/dev/null || true ;;
            *)   parse_subnet "$ip/$mask" 2>/dev/null || true ;;
        esac
    fi

    ssclash_remove_bypass

    for radio in $(detect_radios); do
        uci -q delete "wireless.guest_$radio"
    done
    uci -q delete network.guest_dev
    uci -q delete network.guest
    uci -q delete dhcp.guest
    uci -q delete firewall.guest
    uci -q delete firewall.guest_wan
    uci -q delete firewall.guest_dhcp
    uci -q delete firewall.guest_dns
    uci commit wireless
    uci commit network
    uci commit dhcp
    uci commit firewall

    wifi reload
    sleep 3
    /etc/init.d/network reload >/dev/null 2>&1 || true
    /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
    /etc/init.d/firewall reload >/dev/null 2>&1 || true

    rm -f /www/guest-wifi-qr.svg /www/guest-wifi-qr.png /www/guest-wifi-card.html
    rm -f /root/guest-wifi-qr.svg /root/guest-wifi-qr.png /root/guest-wifi-card.html
    say "Гостевая сеть удалена."
    return 0
}

# ---------------- сценарии ---------------------------------------

if [ "$QR_ONLY" -eq 1 ]; then
    if qr_generate; then exit 0; else exit 1; fi
fi

if [ "$STATUS_ONLY" -eq 1 ]; then
    show_status
    exit 0
fi

if [ "$REPAIR" -eq 1 ]; then
    if repair_guest_bridge; then exit 0; else exit 1; fi
fi

if [ "$UNINSTALL" -eq 1 ]; then
    if uninstall_guest; then exit 0; else exit 1; fi
fi

if [ "$ASSUME_YES" -eq 1 ] || [ "$DRY_RUN" -eq 1 ]; then
    create_guest || exit 1
    exit 0
fi

if [ ! -t 0 ]; then
    say "Гостевая Wi-Fi: установка"
    say "Запустите интерактивно или укажите: sh $0 --ssid \"Guest\" --password \"...\" --yes"
    exit 0
fi

say "========================================"
say " Гостевая Wi-Fi сеть"
say "========================================"
say " устройство: $(cat /tmp/sysinfo/model 2>/dev/null || echo '?')"
say " OpenWrt:    $(. /etc/openwrt_release 2>/dev/null; echo "$DISTRIB_RELEASE")"
say " SSClash:    $SS_MODE"
say ""

while :; do
    say "Что сделать?"
    say "  1) Создать / обновить гостевую сеть"
    say "  2) Проверить состояние"
    say "  3) Сделать QR-код для печати"
    say "  4) Удалить гостевую сеть"
    say "  5) Исправить br-guest (без смены SSID/пароля)"
    say "  0) Выйти"
    printf 'Выбор: '
    read -r choice
    case "$choice" in
        ""|1) create_guest; continue ;;
        2)    show_status; continue ;;
        3)    qr_generate; continue ;;
        4)    uninstall_guest; continue ;;
        5)    repair_guest_bridge; continue ;;
        0)    say "Выход."; exit 0 ;;
        *)    say "Введите 1–5 или 0." ;;
    esac
done
