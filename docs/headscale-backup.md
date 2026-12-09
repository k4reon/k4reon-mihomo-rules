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

```sh
wget -O /tmp/headscale-backup.sh \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/headscale-backup.sh
chmod +x /tmp/headscale-backup.sh
/tmp/headscale-backup.sh detect
/tmp/headscale-backup.sh setup
```

`setup` сам скопирует скрипт в `/usr/local/sbin/headscale-backup`.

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
headscale-backup detect
headscale-backup setup
headscale-backup backup
headscale-backup list
headscale-backup check
headscale-backup schedule show
headscale-backup schedule remove
headscale-backup telegram-test
headscale-backup telegram-send
headscale-backup menu
```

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
- Restore пока не входит — это отдельный шаг.
- Docker-ветка требует bind-монтирования config/data.
