# zapret2-manager

Скрипт: [`scripts/zapret2-manager.sh`](https://github.com/k4reon/k4reon-mihomo-rules/blob/main/scripts/zapret2-manager.sh)

Прямая ссылка для скачивания:

```text
https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/zapret2-manager.sh
```

Установка на сервер:

```sh
wget -O /usr/local/sbin/zapret2-manager \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/zapret2-manager.sh
chmod 700 /usr/local/sbin/zapret2-manager
ln -sf /usr/local/sbin/zapret2-manager /usr/local/sbin/zapret2
zapret2
```

Назначение: обход DPI для **YouTube** на VPS с Ubuntu/Debian.
Другие сервисы не настраиваются.

## Что делает

- проверяет сервер и доступность YouTube;
- устанавливает **последнюю** release-версию zapret2 с GitHub;
- проверяет sha256 архива и бинарников;
- настраивает `nftables`, `hostlist`, `IFACE_WAN`;
- отключает UDP/QUIC-профиль (TCP-only, безопасно для Hysteria);
- ставит systemd drop-in с `PIDFile` и `Restart=on-failure`;
- подбирает стратегию через `blockcheck2` или даёт править вручную в `nano`;
- делает бэкапы и откат;
- пишет отчёт.

`nftables.service` не включается: в `/etc/nftables.conf` может быть
`flush ruleset`, который снесёт UFW/Docker/Remnawave.

## Меню

```text
1. Проверить сервер
2. Проверить YouTube
3. Установить / обновить zapret2
4. Стратегии
5. Показать статус
6. Отчёт
7. Удалить / откатить
0. Выход
```

Стратегии:

```text
1. Проверить текущую стратегию
2. Подобрать автоматически (blockcheck2)
3. Редактировать вручную (nano)
4. Применить профиль из файла
0. Назад
```

## CLI

После первого запуска скрипт ставит себя в `/usr/local/sbin`:

```text
/usr/local/sbin/zapret2-manager
/usr/local/sbin/zapret2 -> zapret2-manager
```

Короткая команда:

```sh
zapret2
```

Полная:

```sh
zapret2-manager
```

```sh
zapret2-manager.sh                 # меню
zapret2-manager.sh check
zapret2-manager.sh test
zapret2-manager.sh status
zapret2-manager.sh install
zapret2-manager.sh install --force
zapret2-manager.sh scan
zapret2-manager.sh edit
zapret2-manager.sh apply FILE
zapret2-manager.sh rollback
zapret2-manager.sh uninstall
zapret2-manager.sh report
```

## Установка

1. Проверяет root, systemd, nftables, WAN, swap, `nftables.service`.
2. Проверяет YouTube (`www.youtube.com`, `youtu.be`,
   `redirector.googlevideo.com`). Если доступен — установка не нужна.
3. Берёт latest release из GitHub API:
   `repos/bol-van/zapret2/releases/latest`.
4. Скачивает `zapret2-<tag>.tar.gz`, проверяет sha256.
5. Ставит зависимости и запускает `install_easy.sh` с фиксированными
   ответами (nftables, hostlist, WAN, IPv4-only, TCP-only).
6. Пишет минимальный YouTube-hostlist.
7. Включает `zapret2.service` и проверяет YouTube.

## Стратегии

- `default` — стандартная стратегия zapret2.
- `auto` — `blockcheck2` по `youtu.be` и `redirector.googlevideo.com`,
  затем проверка кандидатов.
- `manual` — файл `/etc/zapret2-manager/profiles/manual.conf`,
  редактируется в `nano`.
- `custom` — профиль из файла через `apply`.

Перед применением стратегии делается бэкап конфига. Если после
рестарта YouTube не работает — конфиг автоматически возвращается.

## Файлы

```text
/opt/zapret2/                         zapret2
/etc/zapret2-manager/state.conf       версия и выбранная стратегия
/etc/zapret2-manager/profiles/        профили стратегий
/root/zapret2-backups/                бэкапы
/root/zapret2-reports/                отчёты и blockcheck2-логи
/etc/systemd/system/zapret2.service.d/restart.conf
/var/log/zapret2-manager.log
```

## Проверено на тестовом сервере

Сервер: `owrt.k4reon.com` (37.235.152.124), Ubuntu 24.04.5, WAN `ens3`.

```text
install latest v1.0.9        OK
YouTube                      200 / 303 / 404
blockcheck2 scan             OK, 179 кандидатов
auto strategy                OK
apply / rollback             OK
Headscale/panel/nginx        не затронуты
```
