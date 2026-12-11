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
│  Клиенты      12 · 9 online          │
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

    7. Создать клиента (группа + ключ)
    8. Показать клиентов (ключи и команды)
    9. Памятка по командам
    10. Удалить установку
    0. Выход

   ↑/↓ или номер пункта · Enter — выбрать
   Быстрый запуск: hs-install доступен из любой точки системы
   Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/headscale-install.md
```

Строка `Клиенты` показывает, сколько устройств зарегистрировано
в Headscale и сколько из них сейчас online.

Полный текстовый статус по-прежнему доступен командой:

```sh
hs-install status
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

## Создание клиента

После установки скрипт предлагает сразу создать группу и ключ
для первого роутера. То же самое можно сделать позже:

```sh
hs-install client-setup
```

или пункт `7) Создать клиента (группа + ключ)`.

Скрипт спрашивает:

```text
1) Создать новую группу
2) Добавить в существующую
3) Удалить группу
0) Назад
```

Если выбрать существующую, покажет список групп с ID.
Если создавать новую — спросит имя; если такая уже есть,
использует её. Пункт `3) Удалить группу` описан ниже.

Затем нужно выбрать тип устройства:

```text
1) Роутер (Linux / OpenWrt)
2) ПК (Windows / macOS / Linux)
3) Телефон (Android / iPhone)
0) Назад
```

От типа зависит текст подключения и набор флагов.

### Роутер

После выбора роутера скрипт спрашивает:

```text
Роутер уже подключён к другому Tailscale или Headscale?
1) Нет, новый роутер
2) Да, уже подключён
0) Назад
```

Дальше:

```text
Имя роутера (hostname) [router-1]:
Срок ключа [87600h]:
```

Для нового роутера печатается команда с `--reset`:

```sh
tailscale up \
  --login-server=https://hs.example.com \
  --authkey=КЛЮЧ \
  --hostname=router-1 \
  --accept-dns=false \
  --netfilter-mode=off \
  --reset
```

Для роутера, который уже подключён к другому Tailscale или
Headscale, печатается команда с `--force-reauth`:

```sh
tailscale up \
  --login-server=https://hs.example.com \
  --authkey=КЛЮЧ \
  --hostname=router-1 \
  --accept-dns=false \
  --netfilter-mode=off \
  --force-reauth \
  --accept-risk=lose-ssh
```

При переезде SSH поверх старого Tailscale оборвётся, а IP
изменится. Если доступ только через Tailscale, скрипт
предлагает запуск в фоне:

```sh
nohup sh -c '
  sleep 5
  tailscale up ... --force-reauth --accept-risk=lose-ssh
' >/tmp/tailscale-switch.log 2>&1 &
```

С ключом `--authkey` Tailscale не печатает сообщение об успехе
и просто возвращает приглашение shell. Проверить подключение:

```sh
tailscale status
```

Сообщение `Success.` Tailscale печатает только при интерактивном
входе через браузер, без ключа.

Пояснение флагов:

```text
--login-server    адрес Headscale
--authkey         ключ для подключения
--hostname        имя роутера в сети
--accept-dns      не перетирать DNS роутера
--netfilter-mode  не ставить firewall-правила Tailscale
--reset           сбросить старое состояние (новый роутер)
--force-reauth     перелогиниться на новый сервер (переезд)
--accept-risk=lose-ssh
                   подтвердить обрыв SSH через Tailscale
```

### ПК

Скрипт спрашивает:

```text
Имя ПК (hostname) [computer]:
Срок ключа [87600h]:
```

Печатает команды для PowerShell и CMD от администратора.
Флаги `--netfilter-mode` и `--reset` для Windows не
используются:

```powershell
tailscale up --login-server=https://hs.example.com --authkey=КЛЮЧ --hostname=computer --accept-dns=false
```

То же самое в CMD.

С ключом `--authkey` Tailscale не печатает сообщение об успехе
и просто возвращает приглашение. Проверить подключение:

```powershell
tailscale status
```

Сообщение `Success.` Tailscale печатает только при интерактивном
входе через браузер, без ключа.

Если `tailscale` не найден в `PATH`, в PowerShell:

```powershell
& "C:\Program Files\Tailscale\tailscale.exe" up `
  --login-server=https://hs.example.com `
  --authkey=КЛЮЧ `
  --hostname=computer `
  --accept-dns=false
```

В CMD:

```bat
"C:\Program Files\Tailscale\tailscale.exe" up --login-server=https://hs.example.com --authkey=КЛЮЧ --hostname=computer --accept-dns=false
```

Если ПК уже был подключён к другому tailnet, добавить
`--force-reauth`.

### Телефон

Ключ не создаётся: мобильное приложение не принимает
`--authkey`. Скрипт печатает инструкцию:

```text
1. Установить Tailscale.
2. Приложение → аккаунт → Use a custom coordination server.
3. Указать адрес https://hs.example.com
4. Войти в аккаунт.
5. Подтвердить устройство на сервере:
   headscale nodes list
   headscale nodes register --user ID --key nodekey:...
```

В 0.29 вместо `nodes register` может быть:

```sh
headscale auth register --auth-id ID --user USER_ID
```

Мобильные клиенты работают только по HTTPS, поэтому IP-режим
для них не подходит.

Ключ и команда сохраняются в:

```text
/root/headscale-client-<hostname>-<дата>.txt
```

с правами `600`. Ключ не пишется в общий лог установщика.
Файлы хранятся 30 дней, старые удаляются автоматически.
Срок задаётся в `/etc/headscale-install.conf`:

```text
CLIENT_RETENTION_DAYS="30"
```

`0` — хранить бессрочно.

Очистка старых файлов выполняется при запуске меню, `status`,
`client-info` или `client-setup`, а также ежедневно systemd-таймером
`headscale-client-prune.timer` в 04:00 МСК.

Таймер использует `CLIENT_RETENTION_DAYS` из
`/etc/headscale-install.conf`, поэтому при изменении срока
перезапускать его не нужно.

## Показать клиентов

Если окно создания клиента закрылось, ключ и команда не потерялись:
они сохранены в `/root/headscale-client-<hostname>-<дата>.txt`.

Посмотреть заново:

```sh
hs-install client-info
```

или пункт `8) Показать клиентов (ключи и команды)`.

Если файлов несколько, скрипт предложит выбрать нужный.
Ключ хранится только в этом файле с правами `600`. Если файл
потерян, восстановить сам ключ нельзя — нужно создать новый
через `hs-install client-setup`.

## Удаление группы

Пункт `3) Удалить группу` в меню создания клиента
(`7) Создать клиента`) или:

```sh
hs-install group-delete
```

Скрипт показывает группы и число узлов в каждой.

Пустую группу удаляет после подтверждения `y/N` вместе с её
preauth-ключами.

Если в группе есть узлы, скрипт показывает их и предупреждает,
что узлы будут удалены безвозвратно. Для подтверждения нужно
ввести имя группы:

```text
Введи имя группы для подтверждения: admin
```

После этого скрипт удаляет все узлы группы, затем саму группу.

Узлы можно удалить и вручную:

```sh
headscale nodes delete -i ID
```

После удаления всех узлов группу можно удалить обычным способом.

## Памятка команд

Пункт `10) Памятка по командам` или:

```sh
hs-install commands
```

Показывает шпаргалку и сохраняет её в:

```text
/root/headscale-commands.txt
```

В Docker-установке создаётся обёртка:

```text
/usr/local/bin/headscale
```

Она выполняет `docker exec -it headscale headscale ...`, поэтому
команды можно писать как на обычной установке:

```sh
headscale nodes list
```

Если обёртки нет:

```sh
docker exec -it headscale headscale nodes list
```

Основные команды:

```sh
headscale nodes list
# список устройств: ID, имя, IP, online, last seen

headscale nodes list -o json
# то же в JSON для скриптов

headscale nodes rename НОВОЕ_ИМЯ -i ID
# переименовать устройство

headscale nodes delete -i ID
# удалить устройство

headscale nodes expire -i ID
# разлогинить, потребуется повторная авторизация

headscale nodes expire -i ID -d
# отключить истечение ключа устройства

headscale nodes list-routes
# показать маршруты устройств

headscale nodes approve-routes -i ID -r 192.168.1.0/24
# одобрить маршрут

headscale users list
# список групп (users)

headscale users create routers
# создать группу

headscale users destroy --name routers
# удалить группу и её ключи

headscale preauthkeys create --user ID --reusable --expiration 87600h
# создать ключ для клиента

headscale preauthkeys list
# список ключей

headscale preauthkeys expire --id ID
headscale preauthkeys delete --id ID

headscale apikeys create --expiration 999d
# API-ключ для Headplane/скриптов, показывается один раз

headscale apikeys list
headscale version
```

ID устройства и группы берутся из `nodes list` / `users list`.
Для команд с подтверждением можно добавить `--force`.

## Подключение ПК и телефона

### Windows / macOS / Linux

1. Установить Tailscale.
2. Открыть PowerShell или терминал.
3. Выполнить ту же команду, что для роутера:

```sh
tailscale up \
  --login-server=https://ДОМЕН \
  --authkey=КЛЮЧ \
  --hostname=ИМЯ \
  --accept-dns=false \
  --netfilter-mode=off \
  --reset
```

На Windows/macOS `--netfilter-mode=off` можно убрать, если
команда ругается на неизвестный флаг:

```sh
tailscale up \
  --login-server=https://ДОМЕН \
  --authkey=КЛЮЧ \
  --hostname=ИМЯ \
  --accept-dns=false \
  --reset
```

`--reset` нужен, если компьютер раньше был подключён к другому
серверу.

4. Проверить на сервере:

```sh
headscale nodes list
```

Устройство должно появиться и стать online.

### Android

1. Установить Tailscale из Google Play.
2. Открыть приложение → Settings (шестерёнка) → Accounts.
3. В правом верхнем углу (⋮) выбрать
   **Use an alternate server** / **Use custom coordination server**.
4. Указать:

```text
https://ДОМЕН
```

5. Войти. Браузер покажет команду для регистрации устройства.
6. На сервере выполнить:

```sh
headscale nodes list
headscale nodes register --user ID --key nodekey:...
```

В 0.29 вместо `nodes register` может быть:

```sh
headscale auth register --auth-id ID --user USER_ID
```

7. Вернуться в приложение и нажать **Connect**.

### iPhone / iPad

1. Установить Tailscale.
2. Открыть приложение → иконка аккаунта → **Log in**.
3. В верхнем меню выбрать **Use custom coordination server**.
4. Указать `https://ДОМЕН`, войти.
5. Подтвердить устройство на сервере так же, как для Android.

### macOS / Windows через GUI

1. Tailscale → Settings → Accounts.
2. Указать **Custom coordination server**: `https://ДОМЕН`.
3. Войти и подтвердить устройство на сервере.

Для автоматической регистрации без подтверждения удобнее CLI
с `--authkey`.

Мобильные клиенты работают только с HTTPS, поэтому IP-режим
для телефонов не подходит.

## Переезд с официального Tailscale на Headscale

Этот вариант нужен, когда устройство уже подключено к официальному
Tailscale (или к другому control server) и его нужно перевести на
свой Headscale без переустановки клиента.

Команда та же, что и для обычного подключения, но с двумя
дополнительными флагами:

```sh
tailscale up \
  --login-server=https://ДОМЕН \
  --authkey=КЛЮЧ \
  --hostname=ИМЯ \
  --accept-dns=false \
  --netfilter-mode=off \
  --force-reauth \
  --accept-risk=lose-ssh
```

Флаги:

```text
--force-reauth       принудительно перелогиниться на новый сервер
--accept-risk=lose-ssh
                     подтвердить, что SSH через Tailscale оборвётся
--reset              полный сброс состояния клиента (запасной вариант)
```

`--force-reauth` делает именно переключение. `--accept-risk=lose-ssh`
не сохраняет SSH — он только снимает предупреждение и даёт команде
выполниться. Сессия всё равно оборвётся.

### Если доступ только через Tailscale

Тогда команду нужно запустить в фоне, чтобы она пережила обрыв SSH:

```sh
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
```

Через 5 секунд устройство переключится, SSH-сессия отвалится.

Если есть доступ по LAN, публичному IP или через OWRT Hub, можно
выполнить команду сразу, без `nohup`.

### После переключения

1. На сервере:

```sh
headscale nodes list
```

2. Найти устройство по имени и посмотреть его новый IP.
3. Подключиться уже по новому IP в новом tailnet.

IP может измениться — не рассчитывай, что останется старый
`100.x.x.x`.

Если устройство не переключилось, повтори с `--reset`:

```sh
tailscale up ... --force-reauth --reset --accept-risk=lose-ssh
```

### Что проверить заранее

- ключ создан и действует (`hs-install client-setup`);
- домен Headscale доступен с устройства;
- на устройстве есть `tailscale` и запущен сервис;
- знаешь, как вернуться, если устройство не подключится: LAN,
  публичный IP, OWRT Hub или человек на месте;
- старый tailnet этому устройству больше не нужен.

На ПК флаг `--accept-risk=lose-ssh` можно убрать, а
`--netfilter-mode=off` нужен только для Linux/роутеров.

## Имя узла: Hostname и Name

В `headscale nodes list` есть два имени:

```text
Hostname  имя, которое сообщает сам клиент
Name      имя, присвоенное узлу при регистрации
```

### Сменить Hostname

`Hostname` меняется только на самом устройстве. Сервер Headscale
на него не влияет.

```sh
tailscale set --hostname=asus1
```

На старых клиентах, где `set` не поддерживает hostname:

```sh
tailscale up --hostname=asus1
```

На Linux/OpenWrt выполнять под root.

### Сменить Name

`Name` меняется только на сервере:

```sh
headscale nodes rename asus1 -i 1
```

`Hostname`, ID, IP и ключи при этом не меняются.

Если устройство уже было зарегистрировано, `--hostname` обновит
только `Hostname`, а `Name` останется прежним. Чтобы совпадали
оба имени, выполни обе команды.

Или удали узел и подключи заново — тогда `Name` возьмётся
из нового hostname:

```sh
headscale nodes delete -i 1
```

## Удаление

Пункт `10) Удалить установку` открывает меню:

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
/root/headscale-client-*.txt и памятка команд
/usr/local/bin/headscale (обёртка CLI)
backup-скрипт, конфиг, таймер и сервис
таймер очистки клиентских файлов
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
/usr/local/bin/headscale
/root/headscale-client-*.txt
/root/headscale-commands.txt
/usr/local/sbin/headscale-client-prune
/etc/systemd/system/headscale-client-prune.service
/etc/systemd/system/headscale-client-prune.timer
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
