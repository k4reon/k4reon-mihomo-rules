<p align="center">
  <img src="docs/images/ssclash-logo.png" alt="SSClash — Super Simple Clash" width="180">
</p>

# k4reon-mihomo-rules

[![build-mrs](https://github.com/k4reon/k4reon-mihomo-rules/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/k4reon/k4reon-mihomo-rules/actions/workflows/build.yml)

![GitHub](https://img.shields.io/badge/GitHub-mihomo--rules--ru-black?style=for-the-badge&logo=github)
![OpenWrt](https://img.shields.io/badge/OpenWrt-Latest-blue?style=for-the-badge&logo=openwrt)
![Mihomo](https://img.shields.io/badge/Mihomo-Clash.Meta-9cf?style=for-the-badge)
![Format](https://img.shields.io/badge/Format-MRS%20%2B%20YAML-red?style=for-the-badge&logo=yaml)
![License](https://img.shields.io/badge/License-MIT-green?style=for-the-badge)

## Дисклеймер

Материалы опубликованы в образовательных целях. Используйте на свой
страх и риск и соблюдайте законы вашей страны и правила провайдеров.

Правила рассчитаны на типовой домашний роутер в России: провайдеры,
регионы и блокировки меняются, конфигурацию стоит проверять на своём
подключении. Секретов и персональных данных в репозитории нет.

## Что в репозитории

- правила доменов и IP под mihomo / Clash.Meta в формате `rule-providers`
  (`mrs` и текстовые наборы);
- по четыре профиля в каждой версии — `full`/`lite` × `MATCH,PROXY`/`MATCH,DIRECT` —
  для SSClash-Go и SSClash 4;
- готовые наборы в `dist/` и читаемые списки в `dist/lists/`;
- скрипт настройки памяти для SSClash-Go и SSClash 4
  (`scripts/memory-limit.sh`);
- архив гайда Notion (`docs/ssclash-notion.md`).

![SSClash-Go: профиль k4reon-proxy](docs/images/ssclash-ui.png)

<sub>SSClash-Go 7.6.0, профиль `k4reon-proxy`: конфиг целиком редактируется
и проверяется в веб-интерфейсе роутера.</sub>

Цель — быстро собрать рабочую конфигурацию для домашнего роутера в России
и удобно обновлять правила по ссылкам (`rule-providers` через `type: http`).
Публичные источники сведены вместе, очищены от мусора и дополнены тем,
чего в них не хватает: это не коллекция чужих конфигов, а рабочая база,
проверенная на реальном роутере.

## Основа

За основу конфигурации взят материал:

https://ssclash.notion.site/Mihomo-SSClash-15989188f6b48051a97fc887adea736a

Полный текст перенесён в `docs/ssclash-notion.md` — включая разделы
про SSClash 4 и SSClash-Go. Изображения в документе ссылаются на
исходные файлы Notion.

## Состав базы

| Категория | Домены | CIDR | Куда идёт |
|---|---:|---:|---|
| private | 126 | 15 | DIRECT |
| ads | 131 | — | REJECT |
| ru | 2161 | — | DIRECT |
| ru-classical | 11 TLD | — | DIRECT |
| torrent | 3890 | 4 | DIRECT |
| youtube | 179 | 2 | YouTube |
| games | 900 | 65 | Games |
| discord | 29 | 1 | Discord |
| ai | 223 | 2 | Ai |
| google | 699 | 2 | DIRECT |
| messengers | 41 | 19 | Messengers |
| social | 590 | 14 | Fast |
| custom | 31 | — | PROXY / DIRECT |

Итого около 9000 доменов и 124 CIDR.

Полные объединённые списки по каждой категории лежат в `dist/lists/`
(`k4reon-<категория>-domains.txt` и `k4reon-<категория>-ip.txt`).
В репозитории также остаются `rules/<категория>/*.txt` — это только
локальные добавления поверх публичных источников; итоговый список
получается их слиянием при сборке.

## Структура

```
configs/     ssclash-go/ и ssclash-4/ — по 4 профиля: full/lite × proxy/direct
dist/        готовые k4reon-*.mrs и classical-*.txt
dist/lists/  полные объединённые списки в читаемом .txt
rules/       локальные добавления по категориям + denylist
scripts/     merge.py — слияние и фильтрация; memory-limit.sh — память SSClash-Go;
             install-ssclash.sh, install-theme.sh, install-mesh.sh, install-guest-wifi.sh,
             headscale-install.sh, headscale-backup.sh
docs/        ssclash-notion.md — гайд, ssclash-install.md — скрипт установки,
             mesh.md, guest-wifi.md, theme.md,
             headscale-install.md, headscale-backup.md — Headscale
sources.json откуда брать публичные списки
build.ps1 / build.sh
```

Памятка: `docs/ssclash-notion.md` — настройка SSClash-Go/4. Установка,
обновление и удаление — скриптом `scripts/install-ssclash.sh`.

`configs/ssclash-go/*.yaml` — полные конфиги в стиле SSClash-Go: tproxy,
DNS, sniffer, proxy-providers, группы `fallback`/`url-test`/`select`,
rule-providers и rules. Их можно брать целиком, а не собирать по частям.

## Источники

База собрана из публичных списков:

- [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat/tree/meta)
  — `category-ru`, `whatsapp`, реклама, AI, соцсети;
- [DustinWin/ruleset_geodata](https://github.com/DustinWin/ruleset_geodata/releases/tag/mihomo-ruleset)
  — `games`, `private`, `trackerslist`, `telegramip`;
- [Keviin560/Shunt_Rules](https://github.com/Keviin560/Shunt_Rules)
  — Google, Steam, YouTube, Gemini, AI, Discord, Telegram, WhatsApp,
  соцсети, PrivateTracker и IP-списки;
- [hydraponique/roscomvpn-geosite](https://cdn.jsdelivr.net/gh/hydraponique/roscomvpn-geosite/release/mihomo/)
  и `roscomvpn-geoip` — torrent и private IP;
- [legiz-ru/mihomo-rule-sets](https://github.com/legiz-ru/mihomo-rule-sets)
  — `torrent-trackers` и `torrent-websites`;
- [HYBB-rash/trackers_list_rule](https://github.com/HYBB-rash/trackers_list_rule)
  — публичные трекеры с IP-адресами.

Для Telegram IP-диапазоны берутся из DustinWin. `Keviin Telegram.lsr`
используется только для доменов: в его IP-списке есть широкий
`91.108.0.0/16`, который цепляет не-Telegram адреса и может отправить
торрент-пира в прокси.

[jameszeroX/zkeen-ip](https://github.com/jameszeroX/zkeen-ip) проверен,
но не используется: `ru` — 13.5k CIDR, которые дублируют `GEOIP,RU`,
а CDN/хостинги (Amazon, Datacamp, OVH и т.д.) для домашнего роутера
слишком широкие. Discord-набор zkeen (`35.192.0.0/11`, `104.16.0.0/13`,
`162.158.0.0/15`) без UDP-портов заворачивает лишнее.

## Полные конфиги

Две папки, в каждой по четыре профиля:

**SSClash-Go** — [`configs/ssclash-go/`](configs/ssclash-go/):

- `full-proxy.yaml` — полный `MATCH,PROXY` (с геоданными);
- `full-direct.yaml` — полный `MATCH,DIRECT` (с геоданными);
- `lite-proxy.yaml` — без геоданных, `MATCH,PROXY`;
- `lite-direct.yaml` — без геоданных, `MATCH,DIRECT`.

В direct-профилях `torrent` и `torrent-ip` стоят сразу после рекламы,
до `custom-proxy` и сервисных групп: иначе торрент-домен может совпасть
с `social`/`AI`/`YouTube` и уйти через Remnawave, где сработает
торрент-блокер.

**SSClash 4** — [`configs/ssclash-4/`](configs/ssclash-4/):

- `full-proxy.yaml` — полный `MATCH,PROXY` (с геоданными);
- `full-direct.yaml` — полный `MATCH,DIRECT` (с геоданными);
- `lite-proxy.yaml` — без геоданных, `MATCH,PROXY`;
- `lite-direct.yaml` — без геоданных, `MATCH,DIRECT`.

Чем lite отличается от полных профилей —
[`configs/ssclash-go/README.md`](configs/ssclash-go/README.md).

`lite` не скачивает `geoip.metadb` (8 МБ) и `GeoSite.dat` (4,2 МБ):
`GEOIP,RU` заменён на `RULE-SET,k4reon-ru-ip`, `geosite:category-ru` —
на маски `'+.ru'`, `'+.su'` и т.п. Это вариант для роутеров с 44–128 МБ
флеша (Cudy WR3000S/E, Netis NX30, Xiaomi AX3000T).

Отличие SSClash 4 от SSClash-Go только в блоке контроллера и UI:

```yaml
external-controller: 0.0.0.0:9090
external-ui: ./ui
external-ui-url: "https://github.com/Zephyruso/zashboard/releases/latest/download/dist-cdn-fonts.zip"
```

В SSClash-Go остаётся `external-controller: 127.0.0.1:9090`, UI отдаёт
сам SSClash. В SSClash 4 API доступен по сети — доступ стоит ограничить
firewall или задать `secret`.

Перед использованием заменить:

- `url` подписки в `proxy-providers.main`;
- при необходимости — фильтры групп (в примерах они закомментированы).

### Почему такие настройки

**`tproxy-port` + `udp: true`**
Роутер работает в режиме шлюза, трафик заворачивается через tproxy.
UDP включён отдельно — без него не работают игры, Discord и часть AI.

**`endpoint-independent-nat: true`**
Full-cone NAT: на порт клиента создаётся одно NAT-отображение.
Это даёт открытый NAT в играх. Побочный эффект: P2P-потоки игры
(например, CoD) не видны в `/connections` отдельными строками — они
переиспользуют одно отображение.

**DNS**
- обычные запросы — DoH через группу `PROXY`;
- `.lan`, `.local` — `127.0.0.1` (dnsmasq роутера);
- `kion.ru`, `wink.ru` — Яндекс DNS (`77.88.8.8/77.88.8.1`);
- `geosite:category-ru` — российские DNS (Yandex), чтобы RU-сервисы
  не зависели от прокси;
- `rule-set:k4reon-ai-domains` — DNS для AI через группу `Ai`;
- `respect-rules: false` — DNS не зависит от правил маршрутизации.

**Sniffer**
`force-dns-mapping` и `parse-pure-ip` нужны, чтобы доменные правила
срабатывали, когда приложение подключается по IP. Без этого часть
трафика уходила бы в `MATCH`.

**Группы**
`PROXY` — общий выход, `Fast` — ручной выбор узла. `YouTube`, `Ai`,
`Discord`, `Games`, `Messengers` — тематические группы. `Games`
по умолчанию `DIRECT`: для части игр прямой маршрут лучше, при
необходимости узел выбирается вручную.

### Параметры конфигурации

Короткий справочник по каждому блоку. В самих конфигах те же пояснения
стоят комментариями рядом с параметрами.

**Общие**

| Параметр | Что это | Почему так |
|---|---|---|
| `mode: rule` | режим маршрутизации по правилам | `global`/`direct` не используются: нужна гибкая схема |
| `tproxy-port: 7894` | порт прозрачного прокси | роутер работает шлюзом, трафик LAN заворачивается в tproxy |
| `udp: true` | проксировать UDP | без UDP не работают игры, Discord, голосовые звонки, часть AI |
| `endpoint-independent-nat: true` | full-cone NAT | открытый NAT в играх; P2P-потоки переиспользуют одно отображение |
| `ipv6: false` | отключить IPv6 | у части провайдеров он ломает маршрутизацию и даёт утечки мимо прокси |
| `log-level: info` | уровень логов | `info` достаточно; `debug` — для отладки, даёт много логов |
| `allow-lan: false` | не слушать прокси/API на всех интерфейсах | доступ только с самого роутера, наружу ничего не открыто |
| `geo-auto-update` + `geo-update-interval: 24` | автообновление geoip/geosite | базы MetaCubeX меняются, раз в сутки хватает |
| `geox-url` | откуда качать базы | официальные релизы `MetaCubeX/meta-rules-dat` |
| `profile.store-selected: true` | запоминать выбранные узлы | после перезапуска группы остаются на том же узле |
| `experimental.connection-pool: true` | пул соединений | меньше задержка и нагрузка на роутер |
| `experimental.udp-fallback-match: true` | UDP без совпадения по правилам | уходит в `MATCH`, а не теряется |
| `udp-timeout: 300` | тайм-аут UDP-сессии | 5 минут простоя — баланс между памятью и переподключениями |
| `routing-mark: 2` | fwmark | помечает трафик самого mihomo, чтобы он не заворачивался в tproxy повторно |
| `unified-delay: true` | единая методика замера задержки | цифры в интерфейсе сравнимы между узлами |
| `tcp-concurrent: true` | параллельные TCP-попытки | соединение устанавливается быстрее |
| `keep-alive-*` | параметры keep-alive | реже переподключения, но без вечно висящих сессий |
| `external-controller` | API mihomo | в SSClash-Go — `127.0.0.1:9090`; в SSClash 4 — `0.0.0.0:9090` + UI, доступ стоит ограничить firewall или `secret` |

**DNS**

| Параметр | Что это | Почему так |
|---|---|---|
| `listen: 127.0.0.1:7874` | локальный DNS-сервер | слушаем только localhost, запросы заворачивает tproxy |
| `ipv6: false` | без AAAA | IPv6 выключен, лишние запросы не нужны |
| `cache-algorithm: arc` | алгоритм кэша | ARC эффективнее LRU при типичном домашнем трафике |
| `respect-rules: false` | DNS не подчиняется правилам | иначе получится рекурсия: резолв зависит от маршрута, а маршрут — от резолва |
| `default-nameserver` | бутстрап | резолвит адреса самих DoH-серверов |
| `proxy-server-nameserver` | резолв адресов прокси | нужен до поднятия прокси, поэтому отдельный список |
| `nameserver` (`#Fast`) | обычные запросы | DoH через группу `Fast`, чтобы не зависеть от DNS провайдера |
| `nameserver-policy` | исключения | `+.lan`/`+.local` — `127.0.0.1` (dnsmasq); `+.kion.ru`/`+.wink.ru` — Яндекс DNS; `category-ru` — DNS Яндекса; AI — DoH через `Ai` |

**Sniffer**

| Параметр | Что это | Почему так |
|---|---|---|
| `enable: true` | определять домен из трафика | иначе соединения «по IP» не попадут в доменные правила |
| `force-dns-mapping` | подставлять домен из DNS | приложение подключается по IP, а правило — доменное |
| `parse-pure-ip` | сниффить соединения без домена | закрывает случаи, когда DNS прошёл мимо mihomo |
| `override-destination: false` | не подменять адрес | только определяем домен, маршрут не меняем |
| `sniff.HTTP/TLS.ports` | какие порты сниффить | 80/8080-8880 и 443/8443 покрывают почти весь веб |
| `skip-domain` | не сниффить | Apple/iCloud ломаются при подмене домена; `.lan`/`.local` — локальные |

**Провайдеры и группы**

| Параметр | Что это | Почему так |
|---|---|---|
| `anchors` | шаблоны rule-providers | одна строка на тип вместо 24 повторов |
| `interval: 21600` | обновление наборов | раз в 6 часов: списки меняются нечасто |
| `proxy: PROXY` | чем качать наборы | `fallback` `Fast`→`DIRECT`: работает и при блокировке GitHub, и без прокси |
| `proxy-providers.proxy: DIRECT` | чем качать подписку | подписка нужна до поднятия прокси, зависимость недопустима |
| `proxy-providers.interval: 3600` | обновление подписки | раз в час: узлы меняются чаще списков |
| `health-check` | проверка узлов | `generate_204`, 10 минут, `lazy` — проверяем только используемые |
| `PROXY` (fallback) | общий выход | первый живой из `Fast`/`DIRECT` |
| `Fast` (url-test) | выбор узла | автоматически лучший по задержке |
| `YouTube`, `Ai`, `Discord`, `Messengers` (fallback) | сервисные группы | у каждого сервиса свой набор подходящих стран |
| `Games` (select, `DIRECT`) | игры | по умолчанию напрямую: для игр прямой маршрут обычно лучше |
| `GLOBAL` (hidden) | переключение всего трафика | нужен для отладки, в обычной работе не используется |

**Правила**

| Приём | Что это | Почему так |
|---|---|---|
| `no-resolve` у IP-правил | не резолвить домен ради IP-правила | быстрее и меньше DNS-запросов |
| `AND,((NETWORK,UDP),(RULE-SET,k4reon-games-ip))` | IP-набор игр только для UDP | в публичном `Game_IP` есть облачные диапазоны; без фильтра туда уйдёт лишний TCP |
| порядок `ads → custom-proxy → ru` | приоритет правил | `.ru` из `ru-classical` перебил бы блокировку рекламы и прокси-исключения |
| `SRC-IP-CIDR` / `IP-CIDR` для LAN | исключение устройства из проксирования | примеры закомментированы в каждом конфиге |

Исключение устройства: раскомментировать в блоке `rules` две строки и указать IP.
`SRC-IP-CIDR` — трафик **от** устройства, `IP-CIDR` — трафик **к** устройству.
Строки стоят после блока рекламы, поэтому реклама для устройства продолжает
блокироваться, а весь остальной трафик идёт напрямую.

### Порядок правил

1. `private` → DIRECT
2. `ads` → REJECT
3. `custom-proxy` → PROXY (выше RU, иначе `.ru` из `ru-classical` перебьёт)
4. `ru` → DIRECT
5. `torrent` + `torrent-ip` → DIRECT
6. `youtube` → YouTube
7. `games` → Games
8. `discord` → Discord
9. `ai` → Ai
10. `google` → DIRECT
11. `messengers` → Messengers
12. `social` → Fast
13. `custom-direct` → DIRECT
14. `GEOIP,RU/SU` → DIRECT (только в PROXY)
15. `MATCH` → PROXY или DIRECT

Ключевые решения:

- **Реклама и custom-proxy выше RU.** `category-ru` содержит TLD `.ru`,
  поэтому `adriver.ru` и другие `.ru`-рекламники нужно блокировать до RU-правил,
  а `.ru`-домены из `custom-proxy` — иначе они уйдут в DIRECT по `DOMAIN-SUFFIX,ru`.
- **AI и YouTube выше Google.** Иначе `google.com` перехватит
  `gemini.google.com` и `youtube.com` и отправит их в DIRECT.
- **Google намеренно DIRECT** — поиск должен видеть российский IP.
  Нейросети при этом идут в `Ai`.
- **`games-ip` только для UDP:**
  `AND,((NETWORK,UDP),(RULE-SET,k4reon-games-ip)),Games`.
  В публичном `Game_IP` есть `35.192.0.0/12` (Google Cloud); без
  UDP-фильтра туда уйдёт лишний TCP.

### mrs и classical

`mrs` поддерживает только `behavior: domain` и `behavior: ipcidr`.
Порты и `AND` лежат в `*-ports.txt` / `*-classical.txt`
(`behavior: classical`, `format: text`).

Домены в базе собираются как **суффиксные** (`+.domain`), а не точные.
Иначе `www.google.com` не совпал бы с `google.com` и ушёл бы в `MATCH`.

## Как использовать

**Вариант 1 — полный конфиг.**
Для SSClash-Go: `configs/ssclash-go/{full,lite}-{proxy,direct}.yaml`.
Для SSClash 4: `configs/ssclash-4/{full,lite}-{proxy,direct}.yaml`.
Заменить подписку и скопировать на роутер как `config.yaml`
(или в профиль SSClash).

**Вариант 2 — только правила.**
Перенести блоки `rule-providers` и `rules` из выбранного полного
конфига в существующий конфиг.

Если в конфиге уже есть anchors, строки можно сократить:

```yaml
k4reon-games-domains: { <<: *domain, url: ... }
k4reon-games-ip: { <<: *ipcidr, url: ... }
k4reon-games-ports: { <<: *classical, url: ... }
```

### Что можно удалить из старого конфига

Эти провайдеры заменены базой:

```
games@domain
games@ip
steam@domain
discord@domain
torrent@domains
privatetracker@domains
privatetracker@ipcidr
ru-whitelist
category-ru@domain
```

Остальные провайдеры (`google`, `youtube`, `telegram`, `ai`, `private`,
`torrent` и т.д.) тоже можно убрать, если они полностью покрыты
`k4reon-*` и имена групп совпадают.

## Обновление

Списки обновляются сами, но не мгновенно — в два шага:

1. **Источники → дистрибутив.** GitHub Actions запускает сборку при
   каждом пуше в `main` и раз в неделю по расписанию (воскресенье,
   03:00 UTC): перекачивает публичные списки, пересобирает
   `dist/*.mrs` и `dist/lists/*.txt` и коммитит изменения, если они есть.
2. **Дистрибутив → роутер.** mihomo обновляет `rule-providers`
   каждые 6 часов (`interval: 21600`), подписку — каждый час
   (`interval: 3600`). Отдельно ничего настраивать не нужно.

Скачивание правил идёт через группу `PROXY`:

```yaml
a1: &domain { type: http, format: mrs, behavior: domain, interval: 21600, proxy: PROXY }
```

`proxy: PROXY` — это `fallback` из `Fast` и `DIRECT`. Поэтому:

- если провайдер режет `raw.githubusercontent.com`, файлы всё равно
  скачаются через прокси-узел;
- если прокси недоступен, используется прямой маршрут;
- если не скачалось ни то ни другое, mihomo оставляет **последнюю
  успешную копию** — правила продолжают работать, просто не обновляются.

Без прокси (или при полностью закрытом GitHub) можно переключить `url`
провайдеров на зеркало, например jsDelivr:

```yaml
url: https://cdn.jsdelivr.net/gh/k4reon/k4reon-mihomo-rules@main/dist/k4reon-games-domains.mrs
```

Зеркала кэшируют файлы дольше (до 12 часов), поэтому правки появляются
там с задержкой.

Вручную: кнопка **Update Providers** в веб-интерфейсе SSClash или
`PUT /providers/rules/<имя>` через API mihomo.

Нюансы:

- `raw.githubusercontent.com` отдаётся через CDN с кэшем около 5 минут,
  поэтому свежий коммит появляется у клиента не сразу;
- если правил нет в кэше клиента, первая загрузка идёт при старте;
- расписание GitHub может отключить после 60 дней без активности
  в репозитории. Тогда придёт уведомление, а включить обратно можно
  кнопкой **Enable workflow** в разделе Actions; запустить сборку
  вручную — **Run workflow**. Любой твой коммит сбрасывает этот счётчик.

## Сборка

```powershell
.\build.ps1
```

или:

```bash
./build.sh
```

Скрипт скачивает mihomo, конвертирует mrs-источники в текст, запускает
`scripts/merge.py`, собирает `dist/*.mrs`, копирует classical-файлы
и публикует полные списки в `dist/lists/`.
GitHub Actions пересобирает `dist/` на каждый пуш и раз в неделю по расписанию.

## Добавление правил

- домен — `rules/<категория>/domains.txt`;
- CIDR — `rules/<категория>/ipcidr.txt`;
- порт/AND — `rules/<категория>/ports.txt` или `classical.txt`;
- новый источник — `sources.json` (`format`: `plain`, `loon`, `v2fly`, `mrs`);
- мусор — `rules/denylist.txt`.

Сборка сама убирает дубли: поддомен/подсеть, покрытые родителем в том же
списке, и записи, которые уже ловятся более ранней группой из
`exclude_groups` в `sources.json`. Разовые исключения — в
`rules/<категория>/domains-exclude.txt` и `ipcidr-exclude.txt`.

Перед добавлением домена проверьте `dist/lists/k4reon-*-domains.txt`:
возможно, он уже есть в другой категории.

После изменений: `./build.ps1`, затем коммит `dist/`.

## Исключение устройств

Иногда нужно, чтобы конкретное устройство в домашней сети не шло через прокси.
Способов два, и результат у них разный.

### 1. Без прокси, но под mihomo

В блоке `rules` каждого конфига есть готовые закомментированные строки:

```yaml
#- SRC-IP-CIDR,IP устройства/32,DIRECT # от устройства
#- IP-CIDR,IP устройства/32,DIRECT # к устройству
```

- `SRC-IP-CIDR` — трафик **от** устройства идёт в `DIRECT`;
- `IP-CIDR` — трафик **к** устройству (например, к локальному сервису).

Раскомментировать и указать свои IP. Строки стоят после блока рекламы:
устройство перестаёт проксироваться, но блокировка рекламы для него
продолжает работать. DNS, сниффинг и остальная логика mihomo тоже остаются.

### 2. Полный обход mihomo (SSClash-Go)

Если устройство должно выходить в интернет вообще без участия mihomo —
не только без прокси, но и без tproxy и DNS-перехвата — используется
настройка SSClash-Go `BYPASS_SOURCES`:

```
BYPASS_SOURCES=IP устройства/32
```

Задаётся в веб-интерфейсе SSClash (настройки перехвата) или в файле
`/opt/clash/.ssclash/settings`. Список — CIDR через запятую.
После изменения нужен перезапуск сервиса: он кратко прерывает соединения.

Это настройка роутера, в конфигах mihomo её нет — при переносе конфига
на другой роутер её нужно задать отдельно.

В **SSClash 4** (LuCI-приложение) клиентского bypass нет: настройки
`BYPASS_SOURCES` там не существует. Для SSClash 4 остаются правила
`SRC-IP-CIDR` из первого способа (без прокси, но под mihomo), исключение
отдельного интерфейса/VLAN или ручное правило в firewall.

### Что выбрать

| Задача | Способ |
|---|---|
| Не проксировать устройство, но оставить блокировку рекламы и DNS mihomo | правила в конфиге |
| Полностью исключить устройство из перехвата mihomo | `BYPASS_SOURCES` (только SSClash-Go) |

## Проверка

Конфиги проверены на роутере:

```
configs/ssclash-go/full-proxy.yaml  → test is successful
configs/ssclash-go/full-direct.yaml → test is successful
configs/ssclash-go/lite-proxy.yaml  → test is successful
configs/ssclash-go/lite-direct.yaml → test is successful
configs/ssclash-4/full-proxy.yaml   → test is successful
configs/ssclash-4/full-direct.yaml  → test is successful
configs/ssclash-4/lite-proxy.yaml   → test is successful
configs/ssclash-4/lite-direct.yaml  → test is successful
```

`lite`-профили проверены на Cudy WR3000S (44 МБ флеша) — геоданные
не скачиваются, `GEOIP` заменён на `k4reon-ru-ip`.

## Память на слабых роутерах

Mihomo написан на Go. На роутерах с небольшим объёмом ОЗУ (128–256 МБ)
он со временем может занимать всё больше памяти: появляются просадки
скорости, подвисает веб-интерфейс, в тяжёлых случаях роутер перезагружается
из-за нехватки памяти.

Скрипт ниже ограничивает память Go-рантайма двумя переменными:

| Переменная | Что делает | По умолчанию |
|---|---|---|
| `GOGC` | как часто запускать сборщик мусора; меньше — чаще, памяти меньше | 100 |
| `GOMEMLIMIT` | мягкий лимит памяти: при приближении сборщик работает активнее | нет |

`GOMEMLIMIT` — **не жёсткий лимит**: он не гарантирует, что процесс
не превысит значение, а лишь подсказывает рантайму, когда убираться.

Скрипт сам определяет вариант: **SSClash-Go** (`/etc/init.d/ssclash`)
или **SSClash 4** (`/etc/init.d/clash`) — выбирать вручную ничего не нужно.

### Нужно ли это вам

Подключитесь к роутеру по SSH и посмотрите объём ОЗУ:

```sh
free -m
```

В строке `Mem` возьмите значение в столбце `total`.

| ОЗУ | Нужно? |
|---|---|
| 128 МБ | да |
| 256 МБ | рекомендуется |
| 512 МБ и больше | обычно нет, памяти хватает |

### Как применить

Все команды выполняются **на роутере по SSH от root**.

Одна команда — скачает скрипт и сразу запустит его:

```sh
wget -O /tmp/memory-limit.sh https://raw.githubusercontent.com/k4reon/k4reon-mihomo-rules/main/scripts/memory-limit.sh && sh /tmp/memory-limit.sh
```

Дальше скрипт сам определит объём ОЗУ, посчитает лимит, скажет, нужно ли
это вам, и предложит меню:

```
========================================
 SSClash: настройка памяти ОЗУ
========================================
 Вариант:      SSClash-Go
 init:         /etc/init.d/ssclash
 ОЗУ роутера:  986 MiB
 Совет:        обычно не требуется
 Памяти достаточно, настройка не обязательна.

Что сделать?
  1) Применить рекомендуемые значения
  2) Указать свои значения
  3) Откатить (убрать настройку)
  0) Выйти
Выбор:
```

Enter — применить рекомендованное. Скрипт сделает бэкап, перезапустит
SSClash и покажет итоговые переменные и текущий RSS.

### Без вопросов

```sh
sh /tmp/memory-limit.sh --yes        # применить рекомендуемые
sh /tmp/memory-limit.sh 50 96MiB     # свои значения
sh /tmp/memory-limit.sh --dry-run    # показать, что изменится
sh /tmp/memory-limit.sh --restore    # откатить
```

Ориентиры для своих значений:

| RAM | GOGC | GOMEMLIMIT |
|---|---:|---|
| 128 МБ | 50 | 64–80 MiB |
| 256 МБ | 50–75 | 96–128 MiB |
| 512 МБ | 75 | 160–192 MiB |
| 1 ГБ | 75–100 | 192–256 MiB |

Не ставьте лимит меньше 64 MiB: сборщик мусора будет работать почти
постоянно, вырастет нагрузка на CPU и появятся просадки скорости.

### Важно

- `scripts/memory-limit.sh` — путь **внутри репозитория**. На роутере скрипт
  лежит там, куда вы его скачали, поэтому запуск — `sh memory-limit.sh`
  (или `sh /tmp/memory-limit.sh`), а не `scripts/memory-limit.sh`;
- обновление SSClash-Go или SSClash 4 заменяет init-скрипт
  (`/etc/init.d/ssclash` или `/etc/init.d/clash`) — после обновления
  настройку нужно применить заново (скрипт можно запускать повторно);
- перезапуск службы кратко прерывает соединения;
- идея и базовая реализация — [F5GO-Mihomo-stuff](https://github.com/F5GO/F5GO-Mihomo-stuff) (MIT).

## Контакты

- GitHub: https://github.com/k4reon
- Telegram: https://t.me/k4reon
- Сайт: https://www.k4reon.com

## Лицензия

Код и текст репозитория распространяются по лицензии **MIT** —
см. [LICENSE](LICENSE).

Сторонние списки правил и архивные материалы сохраняют лицензии своих
источников: MetaCubeX, DustinWin, Keviin560, hydraponique и других,
перечисленных в разделе «Источники».
