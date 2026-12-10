# Headscale install

Скрипт: [`scripts/headscale-install.sh`](../scripts/headscale-install.sh).

Один файл для установки нового сервера Headscale: пакеты, Docker,
nginx, certbot, Headplane и backup-скрипт. Ставится на чистую
Ubuntu/Debian.

## Что устанавливает

```text
Docker            — если ещё не установлен
Headscale         — контейнер, host network
nginx             — на хосте
certbot           — на хосте, webroot + автопродление
Headplane         — отдельным пунктом, контейнер
headscale-backup  — отдельным пунктом
```

Headscale и Headplane работают в Docker. nginx и certbot остаются на
хосте: так проще и надёжнее автопродление сертификатов.

Данные Headscale лежат на хосте:

```text
/etc/headscale
/var/lib/headscale
```

Это те же пути, что и у systemd-установки, поэтому backup и restore
работают без изменений.

## Требования

- Ubuntu или Debian, root;
- свободные 80 и 443;
- для домена — A-запись, указывающая на сервер;
- доступ в интернет для GitHub, Docker Hub и Let's Encrypt.

## Установка

```sh
wget -4 -qO /tmp/headscale-install.sh \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/headscale-install.sh && \
  bash /tmp/headscale-install.sh
```

Откроется меню. Дальше — `1) Установить Headscale (новая база)`.

После первого запуска скрипт ставит себя в
`/usr/local/sbin/headscale-install` и создаёт короткий алиас
`hs-install`.

## Меню

```text
╭──────────────────────────────────────╮
│  HEADSCALE INSTALLER  · v1.0         │
├──────────────────────────────────────┤
│  Режим        domain · 0.29.8        │
│  Адрес        https://hs.example.com │
│  Контейнер    running                │
│  nginx        active                 │
│  Сертификат   до 09.03.2027          │
│  Headplane    running                │
│  Backup       установлен · таймер    │
╰──────────────────────────────────────╯
    1. Установить Headscale (новая база)
    2. Восстановить из архива
    3. Обновить Headscale
    4. Установить Headplane
    5. Показать доступ к Headplane
    6. Установить backup-скрипт

    7. Статус
    8. Удалить установку
    0. Выход

   ↑/↓ или номер пункта · Enter — выбрать
   Быстрый запуск: hs-install доступен из любой точки системы
   Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/headscale-install.md
```

Управление: стрелки, `j/k`, номер + `Enter`, `q`/`Esc`.
Если TUI недоступен или выставлен `NO_TUI=1`, показывается
простое текстовое меню:

```sh
NO_TUI=1 headscale-install
```

## Доступ к Headplane

Пункт `5) Показать доступ к Headplane` показывает ссылку, логин и
пароль, сгенерированный при установке:

```text
╭───────────────────────────────────────────╮
│  HEADPLANE                                │
├───────────────────────────────────────────┤
│  Статус   running                         │
│  URL      https://hs.example.com/admin/   │
│  Логин    admin                           │
│  Пароль   ********                        │
╰───────────────────────────────────────────╯
```

То же самое командой:

```sh
hs-install headplane-info
```

Пароль хранится в `/root/headplane-credentials.txt` с правами `600`.
При показе через меню он не пишется в лог установщика.

## Удаление

Пункт `8) Удалить установку` открывает меню:

```text
1) Удалить всё полностью (включая бэкапы)
2) Удалить всё, кроме бэкапов
3) Только контейнеры (данные сохранить)
0) Назад
```

«Полностью» удаляет:

```text
контейнеры headscale и headplane
nginx-сайт и basic auth
/etc/headscale и /var/lib/headscale
/etc/headplane и /var/lib/headplane
/etc/headscale-install.conf
/root/headplane-credentials.txt
backup-скрипт, конфиг, таймер и сервис
сертификат Let's Encrypt
логи установщика и бэкапа
/root/backups/headscale (только в варианте 1)
```

Для полного удаления нужно ввести слово `DELETE`.
Пакеты `nginx`, `docker` и `certbot` не удаляются — они могут быть
нужны другим сервисам.

Команды:

```sh
hs-install uninstall --containers   # только контейнеры
hs-install uninstall --all          # всё, кроме бэкапов
hs-install uninstall --purge        # всё, включая бэкапы
```

## Новая база: домен или IP

При установке скрипт спрашивает:

```text
1) Домен (HTTPS, certbot)
2) IP (только новая база, без TLS)
```

### Домен

- `server_url: https://domain`;
- nginx слушает 80 и 443;
- certbot выпускает сертификат через webroot;
- HTTP автоматически перенаправляется на HTTPS;
- сертификат продлевается `certbot.timer`.

### IP

- `server_url: http://IP`;
- nginx слушает только 80;
- без сертификата и редиректа.

IP-режим разрешён только для новой базы. Restore всегда использует
домен. Учти: Tailscale-клиенты в ряде случаев ожидают HTTPS на 443,
поэтому IP-режим подходит для тестов, а не для постоянной работы.

## Версии Headscale

Для новой базы по умолчанию ставится latest.

Для restore версия фиксируется: скрипт спросит её и по умолчанию
предложит `0.27.1`. Это важно:

```text
0.29 запрещает перескок 0.27 → 0.29
0.29 требует обновляться по одной minor-версии
```

Если архив снят с 0.27.1, на новом сервере нужно сначала поднять
0.27.1, восстановить данные, и только потом обновляться:

```text
0.27.1 → 0.28.0 → 0.29.x
```

Обновление лучше делать на новом сервере до переключения DNS, пока
старый сервер ещё работает.

### Обновление

```sh
headscale-install upgrade --version 0.28.0
headscale-install upgrade --version 0.29.8
```

Перед обновлением скрипт делает бэкап, меняет образ контейнера и
проверяет `/health`. Перескок через minor-версию запрещён: сначала
следующая, потом следующая.

## Что происходит при установке

```text
1. проверка ОС, архитектуры, root;
2. установка недостающих пакетов;
3. запуск Docker;
4. скачивание config-example.yaml нужной версии;
5. запись /etc/headscale/config.yaml;
6. запуск контейнера headscale;
7. проверка /health;
8. выпуск сертификата (домен);
9. настройка nginx;
10. открытие 80/443 в ufw, если он активен.
```

## Headplane

Отдельный пункт меню. Ставит контейнер
`ghcr.io/tale/headplane:0.8.2`, генерирует:

- `cookie_secret`;
- API-ключ Headscale;
- пароль basic auth для nginx.

Панель доступна по адресу:

```text
https://domain/admin/
```

Логин и пароль один раз пишутся в:

```text
/root/headplane-credentials.txt
```

## Backup-скрипт

Отдельный пункт меню. Скачивает `headscale-backup.sh`, кладёт в
`/usr/local/sbin/headscale-backup` и пишет конфиг для Docker-режима:

```text
MODE="docker"
CONTAINER="headscale"
CONFIG_DIR="/etc/headscale"
DATA_DIR="/var/lib/headscale"
```

Дальше можно настроить расписание и Telegram через меню
`headscale-backup` или короткий `hs-backup`.

## Restore на новом сервере

Порядок для переезда:

```text
0. Уменьшить TTL A-записи до 300 секунд.

1. На старом сервере:
   certbot + свежий бэкап:
     /usr/local/sbin/headscale-backup backup

2. На новый сервер скопировать /etc/letsencrypt:
     scp -r /etc/letsencrypt root@NEW:/etc/letsencrypt
   (или tar через ssh). Тогда HTTPS работает ещё до
   переключения DNS, а установщик увидит готовый сертификат
   и не будет выпускать новый.

3. На новом сервере установить Headscale версии архива:
     headscale-install install --mode domain \
       --domain hs.example.com --version 0.27.1
     headscale-install backup-tool

4. Скопировать архив на новый сервер и восстановить:
     scp /root/backups/headscale/headscale-backup-*.tar.gz root@NEW:/root/
     headscale-backup restore /root/headscale-backup-*.tar.gz \
       --server-url https://hs.example.com

5. Проверить:
   docker exec headscale headscale nodes list
   curl --resolve hs.example.com:443:<новый_ip> https://hs.example.com/health

6. Переключить A-запись на новый сервер.

7. Убедиться, что узлы подключились, и только потом
   остановить старый Headscale, отключить на нём
   headscale-backup.timer и certbot.timer.
```

Если не хочешь копировать сертификат, можно переключить DNS
раньше и дать установщику выпустить новый. Но тогда будет
короткое окно, когда HTTPS на новом сервере ещё не работает.

Если после restore нужен latest, обновляй новый сервер до
переключения DNS:

```sh
headscale-install upgrade --version 0.28.0
headscale-install upgrade --version 0.29.8
```

`--server-url` переписывает `server_url` в восстановленном конфиге.
Если домен тот же, можно не указывать — значение не изменится.

Если Headplane уже установлен, после restore нужно пересоздать
API-ключ: база заменяется архивом, старый ключ перестаёт работать.
Установщик делает это автоматически.

## Откат

Пока DNS не переключён, откат не нужен: старый сервер работает.

После переключения:

```text
1. вернуть A-запись на старый IP;
2. запустить старый Headscale;
3. дождаться TTL.
```

Старый сервер лучше не удалять, пока новый не проработает хотя бы
сутки.

## Файлы

```text
/usr/local/sbin/headscale-backup
/etc/headscale-backup.conf
/etc/headscale/config.yaml
/var/lib/headscale/
/etc/headplane/config.yaml
/etc/nginx/sites-available/headscale
/etc/nginx/headplane.htpasswd
/etc/letsencrypt/live/<domain>/
/root/headplane-credentials.txt
/root/backups/headscale/
/var/log/headscale-install.log
```

## Ограничения

- только Ubuntu/Debian;
- IP-режим без TLS и только для новой базы;
- restore требует совпадения версии Headscale с архивом;
- nginx и certbot не контейнеризованы;
- при переезде сертификат нужно либо выпустить заново, либо
  перенести `/etc/letsencrypt` со старого сервера.
