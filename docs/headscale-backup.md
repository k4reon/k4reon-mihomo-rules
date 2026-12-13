# Headscale backup

Скрипт: [`scripts/headscale-backup.sh`](../scripts/headscale-backup.sh).

Один файл для резервного копирования Headscale на SQLite. Умеет сам
определить systemd-сервис или Docker-контейнер, предложить настройки,
отправлять архивы в Telegram и работать по расписанию.

## Что делает

- `detect` — показать, что найдено, ничего не меняя;
- `setup` — мастер: пути, keep, Telegram, расписание, тестовый бэкап;
- `backup` — остановить Headscale, сохранить `/etc/headscale` и
  `/var/lib/headscale`, запустить обратно;
- `restore` — полное восстановление конфига и БД из архива, с проверкой
  и откатом при ошибке;
- `list`, `check` — список и проверка архива;
- `schedule` — systemd timer по МСК;
- `telegram-test`, `telegram-send` — проверка и ручная отправка.

Перед остановкой сохраняется `headscale nodes list` в `.nodes.txt`.
После архивации проверяется tar и `pragma integrity_check`.

## Требования

- Linux с systemd;
- Headscale на **SQLite**;
- root;
- `tar`, `gzip`, `flock`, `python3`, `curl` (для Telegram).

PostgreSQL не поддерживается: `detect`/`setup` скажут об этом и остановятся.

## Установка

Одна строка, дальше — меню:

```sh
wget -4 -qO /tmp/headscale-backup.sh \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/headscale-backup.sh && \
  bash /tmp/headscale-backup.sh
```

Откроется меню. Выбери `1) Установить / настроить`.

`-4` нужен, потому что на некоторых серверах `wget` зависает на IPv6
до `raw.githubusercontent.com`. Альтернатива:

```sh
curl -4 -fL -o /tmp/headscale-backup.sh \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/headscale-backup.sh && \
  bash /tmp/headscale-backup.sh
```

`setup` сам скопирует скрипт в `/usr/local/sbin/headscale-backup`.

## Меню

```text
╭───────────────────────────────────────────────────╮
│  HEADSCALE BACKUP  · v2.1                         │
├───────────────────────────────────────────────────┤
│  Headscale    systemd · v0.29.8                   │
│  Адрес        https://hs.k4reon.com               │
│  Узлы         90 · 78 online                      │
│  Архивы       5 · 10.12 05:28 · 60K               │
│  Расписание   03:00 МСК                           │
│  Telegram     включён                             │
│  Диск         3.3G свободно из 9.8G (66% занято)  │
╰───────────────────────────────────────────────────╯
    1. Установить / настроить
 ▸  2. Сделать бэкап сейчас
    3. Восстановить из архива
    4. Показать архивы
    5. Проверить последний архив

    6. Расписание
    7. Telegram

    8. Показать настройки
    9. Удалить установку
    0. Выход

   ↑/↓ или номер пункта · Enter — выбрать
   Быстрый запуск: hs-backup доступен из любой точки системы
   Документация: https://github.com/k4reon/k4reon-mihomo-rules/blob/main/docs/headscale-backup.md
```

Управление: стрелки `↑/↓`, `j/k`, номер пункта + `Enter`,
`q` или `Esc` — выход.

Если терминал не поддерживает TUI, запуск идёт без TTY или
выставлен `NO_TUI=1`, показывается простое текстовое меню:

```sh
NO_TUI=1 headscale-backup
```

Подменю «Расписание» и «Telegram» используют тот же TUI:
стрелки, номера, подсветка и статус-карточка.

## Что спрашивает setup

```text
Куда складывать бэкапы [/root/backups/headscale]:
Сколько архивов хранить [5]:
Настроить Telegram? [y/N]:
Расписание: 1) день 2) неделя 3) месяц 0) не сейчас [0]:
Время по МСК [03:00]:
Сделать бэкап сейчас? [Y/n]:
```

## Команды

```sh
headscale-backup              # меню
hs-backup                     # то же, короткий алиас
headscale-backup detect
headscale-backup setup
headscale-backup backup
headscale-backup restore                 # выбрать архив из списка
headscale-backup restore latest          # последний архив
headscale-backup restore /root/backups/headscale/headscale-backup-....tar.gz
headscale-backup restore latest --server-url https://new.domain
headscale-backup restore --dry-run       # только проверить, ничего не менять
headscale-backup list
headscale-backup check
headscale-backup schedule show
headscale-backup schedule remove
headscale-backup telegram-test
headscale-backup telegram-send
headscale-backup uninstall
```

## Restore

Восстановление полное: и конфиг, и SQLite-база из архива.

```text
1. проверить tar и sqlite integrity;
2. показать архив и запросить подтверждение словом RESTORE;
3. остановить Headscale;
4. переместить текущие /etc/headscale и /var/lib/headscale в
   /root/backups/headscale/pre-restore-YYYY-MM-DD_HH-MM-SS/;
5. распаковать архив;
6. выставить права;
7. запустить Headscale и проверить nodes list + integrity.
```

Если проверка не прошла — скрипт останавливает Headscale, возвращает
`pre-restore` обратно и запускает сервис. Архивы не удаляются.

`--dry-run` проверяет архив и показывает, куда он будет восстановлен,
но Headscale не останавливает и файлы не меняет.

`--server-url` заменяет `server_url` в восстановленном конфиге. Нужен
при переезде на другой домен:

```sh
headscale-backup restore latest --server-url https://new.example.com
```

Версия Headscale на новом сервере должна совпадать с версией архива.
Начиная с 0.29 перескок через minor-версию запрещён, поэтому архив
0.27.1 нельзя восстановить сразу в 0.29.

Для боевого сервера безопасный тест: сделать свежий бэкап и сразу
восстановить именно его — данные не откатываются, но полный путь
restore проверяется на реальном сервере.

Каталоги `pre-restore-*` автоматически не удаляются: это страховка.
После успешной проверки их можно удалить вручную.

## Расписание

systemd timer с часовым поясом `Europe/Moscow`:

```text
ежедневно:   03:00 МСК
еженедельно: воскресенье, 03:00 МСК
ежемесячно:  1-е число, 03:00 МСК
```

`Persistent=true` — пропущенный запуск выполнится после включения сервера.

## Telegram

Необязательно. При настройке скрипт проверяет токен и `chat_id`, затем
пишет их в `/etc/headscale-backup.telegram` с правами `600`.

Отправляется:

- архив `headscale-backup-*.tar.gz`;
- `headscale-backup-*.nodes.txt`;
- подпись с версией, размером, датой, проверкой, числом узлов и диском.

Токен в лог и в командную строку не попадает.

### После restore на другой сервер

Telegram-конфиг не входит в архив Headscale, поэтому после переноса
его нужно настроить заново:

```text
hs-backup → 7) Telegram → 1) Настроить / изменить
```

Старый токен можно использовать повторно. Проверить на новом сервере:

```sh
curl -4 -sS -m 15 \
  "https://api.telegram.org/bot<ТОКЕН>/getMe"
```

- `"ok":true` — токен рабочий, новый бот не нужен;
- `401 Unauthorized` — токен отозван или неверный, нужен новый бот;
- `HTTP 000` / timeout — сервер не видит `api.telegram.org`.
  Это проблема сети, DNS или блокировки, а не токена.

Если после проверки скрипт пишет `HTTP 000`, сначала проверь:

```sh
curl -4 -I https://api.telegram.org
```

## Файлы

```text
/usr/local/sbin/headscale-backup
/etc/headscale-backup.conf
/etc/headscale-backup.telegram
/etc/systemd/system/headscale-backup.service
/etc/systemd/system/headscale-backup.timer
/root/backups/headscale/
/var/log/headscale-backup.log
```

## Docker

Скрипт ищет контейнер по имени/образу `headscale` и берёт **хостовые**
bind-монтирования `/etc/headscale` и `/var/lib/headscale`. Если данные
лежат внутри контейнера, а не в bind-mount, бэкап не делается.

## Ограничения

- SQLite only, PostgreSQL не поддерживается.
- Docker-ветка требует bind-монтирования config/data.
