# Zapret2 Manager: обход DPI для YouTube на VPS

Памятка: как поставить и настроить `zapret2` на VPS с Ubuntu/Debian,
чтобы YouTube открывался и видео шло через Direct-соединение.

Скрипт: [`scripts/zapret2-manager.sh`](https://github.com/k4reon/k4reon-mihomo-rules/blob/main/scripts/zapret2-manager.sh)

Назначение: только YouTube. Другие сервисы не настраиваются.

## Что делает

1. Проверяет сервер: ОС, systemd, `nftables`, UFW, Docker, nginx,
   WAN-интерфейс, IPv6, swap и состояние `nftables.service`.
2. Проверяет доступность YouTube (`www.youtube.com`, `youtu.be`,
   `redirector.googlevideo.com` и реальный CDN видео `rr*.googlevideo.com`).
   Если YouTube уже открывается — установка не требуется.
3. Берёт **последнюю** версию `zapret2` через GitHub API
   `releases/latest`.
4. Скачивает архив и сверяет `sha256` архива и бинарников.
5. Ставит зависимости и запускает `install_easy.sh` с фиксированными
   ответами: `nftables`, `hostlist`, нужный WAN, IPv4-only, TCP-only.
6. Пишет минимальный YouTube-hostlist.
7. Отключает UDP/QUIC-профиль — на серверах с Hysteria это безопаснее.
8. Ставит systemd drop-in с `PIDFile` и `Restart=on-failure`.
9. Подбирает стратегию через `blockcheck2` или даёт править вручную
   в `nano`.
10. Делает бэкапы, умеет откатывать конфиг и писать отчёт.

`nftables.service` не включается: в `/etc/nftables.conf` может быть
`flush ruleset`, который снесёт правила UFW, Docker и Remnawave.

## Запуск

Установка и сразу запуск меню одной командой:

```sh
wget -4 -O /usr/local/sbin/zapret2-manager \
  https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/zapret2-manager.sh \
  && chmod 700 /usr/local/sbin/zapret2-manager \
  && ln -sf /usr/local/sbin/zapret2-manager /usr/local/sbin/zapret2 \
  && /usr/local/sbin/zapret2-manager
```

При повторном запуске:

```sh
zapret2
```

Полная команда тоже работает:

```sh
zapret2-manager
```

Сетевые запросы скрипта идут по IPv4: GitHub — `curl -4`,
`apt` — `Acquire::ForceIPv4=true`, проверка YouTube — `curl -4`,
`blockcheck2` — `IPVS=4`. Системный IPv6 при этом не отключается.

## Меню

```text
1. Проверить сервер
2. Проверить YouTube и скорость
3. Установить / обновить zapret2
4. Стратегии
5. Показать статус
6. Настроить swap
7. Отчёт
8. Удалить / откатить
0. Выход
```

Стратегии:

```text
1. Проверить текущую стратегию и скорость
2. Подобрать / выбрать стратегию (blockcheck2)
3. Редактировать вручную (nano)
4. Применить профиль из файла
0. Назад
```

## Стратегии

| Стратегия | Что делает |
|---|---|
| `default` | стандартная стратегия `zapret2` |
| `auto` | `blockcheck2` по `youtu.be` и `rr*.googlevideo.com`, проверка кандидатов на CDN видео, выбор лучшей/списка |
| `manual` | файл `/etc/zapret2-manager/profiles/manual.conf`, правка в `nano` |
| `custom` | профиль из файла через `apply` |
| `rollback` | возврат предыдущего конфига |

Перед применением стратегии делается бэкап. Если после рестарта
YouTube не проходит проверку — конфиг автоматически возвращается.
Проверка включает не только `www.youtube.com` и `youtu.be`, но и
`rr*.googlevideo.com` — CDN, с которого грузятся сами ролики.

Скорость проверяется загрузкой крупного JS-файла плеера YouTube
(`/s/player/.../*.js`, ~3 МБ; если его не удалось найти — страницы
`www.youtube.com`), 2 прогона: средняя скорость в МБ/с и Мбит/с, плюс
задержка `rr*.googlevideo.com`; вывод содержит оценку запаса (`1080p+`,
`1080p`, `~720p` или предупреждение о низкой скорости).
Это тест пропускной способности HTTP-загрузки с YouTube через текущую
стратегию, а не загрузка самого видеопотока.

При подборе `blockcheck2` тестирует текущий `rr*.googlevideo.com` (самый
проблемный узел — CDN видео); если его не удалось получить, используется
`youtu.be`. Найденные рабочие кандидаты проверяются и на `youtu.be`,
и на всех полученных CDN-хостах. По умолчанию проверяются до 30
кандидатов; `SCAN_MAX_CANDIDATES=0 zapret2 scan` проверяет все найденные;
в TUI показывается список с задержкой CDN, можно выбрать номер или
нажать Enter для лучшей (минимальная задержка). В CLI (`zapret2 scan`)
выбирается лучшая автоматически. Список сохраняется в
`/root/zapret2-reports/strategies-*.txt`.

Для ручной правки используется файл:

```text
/etc/zapret2-manager/profiles/manual.conf
```

Внутри — только строки `--filter-tcp=...` / `--lua-desync=...`.

## Swap

Пункт `6. Настроить swap`:

```text
1. Автоматически (2 ГБ)
2. Вручную (размер в ГБ)
0. Назад
```

Автоматический размер:

| RAM | Swap |
|---|---|
| до 2 ГБ | 2 ГБ |
| до 4 ГБ | 4 ГБ |
| до 8 ГБ | 4 ГБ |
| больше 8 ГБ | 8 ГБ |

Создаётся `/swapfile`, прописывается в `/etc/fstab`,
`vm.swappiness=10`. Повторный запуск заменяет существующий
`/swapfile` на новый размер.

## CLI

```sh
zapret2 check              # проверить сервер, ничего не менять
zapret2 test               # проверить YouTube (включая CDN видео)
zapret2 speed              # тест скорости загрузки страницы YouTube и задержки CDN
zapret2 status             # статус
zapret2 install            # установить/обновить latest
zapret2 install --force    # установить, даже если YouTube уже работает
zapret2 scan               # blockcheck2, проверка CDN видео и выбор стратегии
zapret2 swap               # меню swap (авто/вручную)
zapret2 swap auto          # авто-размер swap
zapret2 swap 4             # swap 4 ГБ
zapret2 edit               # редактировать стратегию в nano
zapret2 apply FILE         # применить профиль из файла
zapret2 rollback           # откатить последний конфиг
zapret2 uninstall          # удалить zapret2
zapret2 report             # записать отчёт
```

## Что настраивается

| Параметр | Значение |
|---|---|
| `FWTYPE` | `nftables` |
| `MODE_FILTER` | `hostlist` |
| `IFACE_WAN` | определяется автоматически (`ens3`, `eth0`, …) |
| `DISABLE_IPV6` | `1` |
| `NFQWS2_ENABLE` | `1` |
| `NFQWS2_PORTS_TCP` | `80,443` |
| `NFQWS2_PORTS_UDP` | пусто — TCP-only |
| `FLOWOFFLOAD` | `none` |
| systemd | `PIDFile=/run/nfqws2_1.pid`, `Restart=on-failure` |

Hostlist:

```text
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
```

## Файлы

```text
/opt/zapret2/                                  zapret2
/etc/zapret2-manager/state.conf                версия и стратегия
/etc/zapret2-manager/profiles/                 профили стратегий
/root/zapret2-backups/                         бэкапы
/root/zapret2-reports/                         отчёты, список стратегий и логи blockcheck2
/etc/systemd/system/zapret2.service.d/restart.conf
/var/log/zapret2-manager.log
```

## Ограничения

- только YouTube;
- zapret не меняет регион и не убирает рекламу;
- UDP/QUIC-профиль выключен, Hysteria на UDP/443 не затрагивается;
- при недоступном GitHub API установка останавливается с ошибкой;
- `blockcheck2` может идти несколько минут и пишет большой лог;
- список `rr*.googlevideo.com` берётся со страницы YouTube и кешируется на 6 часов в `/run/zapret2-googlevideo-edge`.

## Проверено

Сервер: `owrt.k4reon.com` (37.235.152.124), Ubuntu 24.04.5, WAN `ens3`.

- установка latest `v1.0.9` — OK;
- YouTube до установки — timeout, после — `200 / 303 / 404`;
- `blockcheck2` — 179 кандидатов, стратегия `auto` применена;
- `apply` профиля из файла — OK;
- `rollback` — OK;
- `report` — OK;
- реальная перезагрузка — `zapret2` active, стратегия `auto`, YouTube работает;
- Headscale, Headplane, nginx — не затронуты.
