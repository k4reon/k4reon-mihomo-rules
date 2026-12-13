# Гостевая Wi-Fi сеть

Скрипт: `scripts/install-guest-wifi.sh`.

Делает отдельную сеть `guest` с собственным DHCP и firewall, SSID на всех
radio и **исключает гостевую подсеть из SSClash** (Go / SSClash 4).

## Запуск

```sh
wget -O /tmp/install-guest-wifi.sh \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/install-guest-wifi.sh
sh /tmp/install-guest-wifi.sh
```

Меню:

```text
1) Создать / обновить гостевую сеть
2) Проверить состояние
3) Сделать QR-код для печати
4) Удалить гостевую сеть
5) Исправить br-guest (без смены SSID/пароля)
0) Выйти
```

При создании спрашивает:

```text
Имя гостевой сети (SSID) [Kavaka-Guest]:
Пароль Wi-Fi (мин. 8 символов):
Повторите пароль:
Подсеть [192.168.30.1/24]:
DNS для гостей [8.8.8.8,77.88.8.8]:
```

Пароль вводится **открыто** и дважды, как просил.

Без вопросов:

```sh
sh /tmp/install-guest-wifi.sh --ssid "Kavaka-Guest" --password "..." --yes
sh /tmp/install-guest-wifi.sh --status
sh /tmp/install-guest-wifi.sh --repair    # починить br-guest, настройки не меняются
sh /tmp/install-guest-wifi.sh --qr        # только QR по текущей сети
sh /tmp/install-guest-wifi.sh --uninstall --yes
sh /tmp/install-guest-wifi.sh --dry-run
```

## Что настраивается

```text
сеть guest:    192.168.30.1/24
bridge:        br-guest, постоянное устройство (config device)
DHCP:          100–199, lease 2h
DNS:           8.8.8.8,77.88.8.8
IPv6:          отключён
SSID:          на всех radio, psk2, isolate=1
firewall:      input REJECT, forward REJECT
               разрешены только DHCP (67) и DNS (53)
               forwarding guest → wan
               доступа guest → lan нет
```

Ключевой момент — `br-guest` создаётся как отдельное устройство:

```text
config device 'guest_dev'
    option name 'br-guest'
    option type 'bridge'
    option bridge_empty '1'
```

Раньше использовался `network.guest.type='bridge'`. При `wifi reload`
или перезапуске `roamd` netifd мог убрать пустой мост, hostapd не
находил `br-guest` и гостевой BSS падал, а вместе с ним застревал
5 ГГц. Отдельное `config device` живёт постоянно, поэтому гостевой
мост не пропадает при reload и после перезагрузки. Именно это
ломало гостевую сеть после воскресной перезагрузки роутера.

## Если гостевая сеть уже настроена старой версией

Проще всего запустить скрипт и выбрать
`5) Исправить br-guest (без смены SSID/пароля)` — он только переделает
мост и перезапустит Wi-Fi. Либо `1) Создать / обновить` — на уже
настроенной сети скрипт спросит, оставить ли текущие параметры.

Или примени вручную:

```sh
uci set network.guest_dev=device
uci set network.guest_dev.name='br-guest'
uci set network.guest_dev.type='bridge'
uci set network.guest_dev.bridge_empty='1'
uci -q delete network.guest.type
uci -q delete network.guest.ifname
uci set network.guest.device='br-guest'
uci commit network
/etc/init.d/network reload
ifup guest
```

Если роутер уже был в сломанном состоянии, после этих команд может
потребоваться перезагрузка:

```sh
reboot
```

## SSClash

- **SSClash-Go**: подсеть добавляется в `BYPASS_SOURCES`
  (`/opt/clash/.ssclash/settings`). TPROXY её не перехватывает, включая DNS.
- **SSClash 4**: в `inet clash`/`CLASH_MARK` добавляются nft-правила
  `ip saddr/daddr <subnet> meta mark set 0x2`; создаётся init-скрипт
  `guest-wifi-bypass` для восстановления после загрузки.
- Если SSClash нет — обход не нужен.

После обновления SSClash 4 правку nft нужно повторить (запустить скрипт
ещё раз), пакет может перезаписать init-скрипт.

## QR-код

При создании (или пунктом 3 / `--qr`) скрипт делает QR:

```text
WIFI:T:WPA;S:<SSID>;P:<password>;;
```

Файлы:

```text
/www/guest-wifi-card.html   — карточка для печати
/www/guest-wifi-qr.svg      — QR в SVG
/www/guest-wifi-qr.png      — PNG, если поддерживается qrencode
/root/...                   — те же файлы, chmod 600
```

Открыть с LAN:

```text
http://192.168.21.1/guest-wifi-card.html
```

Гостям эта страница недоступна: зона `guest` имеет `input REJECT`, а
исключение для 53/67 не открывает LuCI/веб-сервер.

Если `qrencode` не установлен, скрипт предложит поставить его (~24 КБ).
При `--yes` установит сам. Если поставить не удалось — выведет строку
`WIFI:...` для генерации QR вручную.

## Проверка

- телефон получает `192.168.30.100–199`, шлюз `192.168.30.1`;
- `https://ifconfig.me` показывает IP провайдера, не прокси;
- в SSClash → Соединения нет источников `192.168.30.x`;
- `192.168.21.1` и LuCI с гостя не открываются;
- гости не видят друг друга (`isolate`).

## Удаление

Пункт 4 или `--uninstall --yes`:

- удаляет SSID на radio, `network.guest`, `dhcp.guest`;
- удаляет зону и правила firewall `guest`;
- убирает гостевую подсеть из обхода SSClash;
- удаляет QR-файлы.

Перед изменениями скрипт делает бэкап в
`/root/guest-wifi-bak-YYYYMMDD-HHMMSS/`:

- `/etc/config/network`, `dhcp`, `wireless`, `firewall`;
- `/etc/config/clash` / `ssclash`, если есть;
- `/opt/clash/config.yaml` (SSClash 4/Go);
- `/opt/clash/.ssclash/settings` (SSClash-Go).

Права: каталог `700`, файлы `600`. Хранятся только **5 последних**
бэкапов этого скрипта, старые удаляются. Один бэкап занимает ~15–50 КБ
(зависит от размера `config.yaml`).

Бэкап не откатывается автоматически — это ручная страховка:

```sh
cp /root/guest-wifi-bak-.../network   /etc/config/network
cp /root/guest-wifi-bak-.../dhcp      /etc/config/dhcp
cp /root/guest-wifi-bak-.../wireless  /etc/config/wireless
cp /root/guest-wifi-bak-.../firewall  /etc/config/firewall
wifi reload; /etc/init.d/network reload; /etc/init.d/dnsmasq restart; /etc/init.d/firewall reload
```
