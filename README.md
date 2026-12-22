<p align="center"><img src="assets/branding/github-header.png" alt="RouteX" width="760" /></p>

<div align="center">
  <p><b>Гибкая маршрутизация трафика по правилам для OpenWrt с выбором ядра (sing-box или Tachyon Core) и оркестрацией Zapret / Zapret2 и ByeDPI</b></p>

  <p>
    <a href="https://github.com/Altwest/routex/releases/latest"><img src="https://img.shields.io/github/v/release/Altwest/routex?label=Release&color=0ea5e9" alt="Release"></a>
    <a href="https://github.com/Altwest/routex/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Altwest/routex/ci.yml?label=CI" alt="CI"></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--or--later-blue.svg" alt="License"></a>
    <img src="https://img.shields.io/badge/OpenWrt-24.10%2B%20%7C%20opkg%20%26%20apk-00B5E2" alt="OpenWrt">
  </p>

  <p>
    <a href="#выбор-ядра-sing-box-или-tachyon-core">Выбор ядра</a> ·
    <a href="#установка-и-обновление">Установка</a> ·
    <a href="#миграция-с-trafira">Миграция с Trafira</a> ·
    <a href="#миграция-с-forkop">Миграция с Forkop</a> ·
    <a href="#источники-загрузки">Источники загрузки</a> ·
    <a href="#офлайн-установка">Офлайн-установка</a> ·
    <a href="#возможности">Возможности</a> ·
    <a href="#списки-правил-и-custom-rule-set-url">Списки правил</a> ·
    <a href="#интерфейс-luci">Интерфейс LuCI</a> ·
    <a href="#cli-и-диагностика">CLI</a> ·
    <a href="#сборка-пакетов">Сборка</a>
  </p>
</div>

---

## О проекте

**RouteX** — независимое продолжение и полный ребрендинг проекта **Trafira** (ранее развивавшегося в репозитории `petrouspetr-pixel/trafira`, форка Forkop) для роутеров на базе **OpenWrt**.

Проект объединяет политическую маршрутизацию на уровне `nftables` с выбором ядра (**`sing-box`** или **`Tachyon Core`**) и провайдерами DPI-обхода (`zapret`, `zapret2`, `ByeDPI`), управлением подписками, серверными inbound-подключениями, DNS-резервированием и единым веб-интерфейсом LuCI.

> [!NOTE]
> Все внутренние пакеты, конфигурация, CLI-утилиты, nftables-таблицы, переменные окружения, сервис `init.d` и интерфейс LuCI полностью переведены на пространство имён **RouteX** (`routex`).

---

## Выбор ядра: sing-box или Tachyon Core

Начиная с версии **3.2.3**, при установке через `install.sh` и прямо в веб-интерфейсе LuCI (**Сервисы → RouteX → Компоненты / Настройки**) доступен выбор между классическим **`sing-box`** и лёгким нативным Rust-ядром **`Tachyon Core`** ([`Dushnilin/tachyon-core`](https://github.com/Dushnilin/tachyon-core)).

### Плюсы Tachyon Core перед стандартным sing-box

| Характеристика | `sing-box` (OpenWrt) | `Tachyon Core` (`0.6.9`) |
| --- | --- | --- |
| **Размер на флеше** | `40–45 MiB` (полный пакет) | **`~10.9 MiB`** (в ~4 раза компактнее — подходит даже для роутеров с малым объёмом памяти) |
| **Потребление RAM (`VmRSS`)** | `~37 MiB` (6 потоков, Go runtime) | **`~8.4 MiB`** (1 поток, Rust — более чем в 4 раза ниже) |
| **Проверка конфигурации** | `~0.17s` | **`~0.01s`** (быстрее валидация и холодный старт) |
| **Транспорт XHTTP и Tailscale** | Только в отдельной сборке `sing-box-extended` | **Доступны из коробки** |
| **DNS-схема** | Зависит от ветки пакета (`1.12` / `1.13` / `1.14`) | **Современная схема 1.14+** (`disable_cache`, без устаревшего `independent_cache`) |

<details>
<summary>Методика замеров CPU, RAM и времени запуска (ARM и x86/64)</summary>

- **Профили:** `x86/64` (OpenWrt 24.10.6 / 25.12.3, 2 vCPU, 512 MiB RAM) и типовой ARM-роутер (`aarch64` / `armv7`, 128–256 MiB RAM, без активного swap).
- **Фиксированная нагрузка:** 100 правил маршрутизации (домены + подсети, без крупных `.srs` rule-set) и 10 одновременных TCP/UDP-соединений через `sing-box` / `tachyon-core` в режиме `tproxy`/`tun` с включённым Clash API.
- **Метрики:**
  - **RAM (`VmRSS`):** снимается через `/proc/$(pidof <core>)/status` спустя 30 с после прогрева и под нагрузкой 10 соединений.
  - **CPU:** среднее % CPU за 60 с нагрузки по `/proc/<pid>/stat` (или `top -b -n 6 -d 10`).
  - **Время запуска и проверки:** `time <core> check -c /etc/sing-box/config.json` (холодный старт после сброса кэша) и время до готовности Clash API (`127.0.0.1:9090/version`) после `/etc/init.d/routex restart`.

</details>

### Миграция между ядрами без потери настроек

- В разделе **Компоненты** можно **удалить текущее ядро** (освободив память на флеше), а затем установить другое (`Tachyon Core ↔ sing-box`), либо переключаться **в один клик** между ними.
- Конфигурация пользователя (`/etc/config/routex` со всеми правилами, подписками и серверами) сохраняется и дополнительно резервируется в `/etc/routex/core-migration.uci`, а конфиг маршрутизации автоматически пересобирается под выбранное ядро.
- Проверка обновлений и автоустановка новых релизов `Tachyon Core` работают прямо из карточки компонента по аналогии с `sing-box`.

---

## Возможности

- **Секции и приоритетные правила** — маршрутизация по доменам, спискам сообщества, remote rule-set (`.srs` / `.json`), подсетям, портам и исходным IP/MAC-адресам.
- **Гибридная оркестрация провайдеров** — совместная работа `sing-box` (VLESS, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, AmneziaWG, WARP, Tailscale, HTTP/SOCKS), **Zapret** (`nfqws`), **Zapret2** (`nfqws2`) и **ByeDPI** (`ciadpi`).
- **Подписки и URLTest / Fallback** — фоновое обновление подписок, фильтрация узлов (regex/страны/теги), автоопределение страны, кэширование и балансировка по задержке.
- **Режим устройств (Alice Mode)** — точечное управление маршрутизацией конкретных локальных устройств и интерфейсов.
- **Игровые пресеты** — встроенные профили маршрутизации для популярных игровых сервисов.
- **Встроенный VPN/Proxy-сервер** — приём внешних подключений (VLESS Reality, MTProto, Tailscale, JSON inbound) и их маршрутизация через правила RouteX.
- **DNS и отказоустойчивость** — поддержка DoH / DoT / UDP DNS, FakeIP, мониторинг доступности DNS и автоматический failover.
- **Менеджер компонентов в LuCI** — проверка обновлений и установка/удаление/смена ядер (`Tachyon Core`, `sing-box` `Stable` / `Tiny` / `Extended` / `Extended compressed`), `zapret`, `zapret2`, `ByeDPI` и самого `RouteX` с сохранением конфигурации для миграции прямо из веб-интерфейса.
- **Диагностика и мониторинг** — Clash API дашборд, проверка маршрута (`route_explain`), тесты задержек, проверка `nftables`, `dnsmasq` и логов.

---

## Списки правил и Custom Rule-Set URL

### Встроенные списки сообщества (включая Legiz)

RouteX поддерживает встроенные community lists, включая 4 набора из [`legiz-ru/sb-rule-sets`](https://github.com/legiz-ru/sb-rule-sets):

| Идентификатор | Тип | Использование | Назначение |
| --- | --- | --- | --- |
| `legiz_ru_bundle` | `domains` | `dns.rules` + `route.rules` | Объединённый доменный bundle RU |
| `legiz_no_russia_hosts` | `domains` | `dns.rules` + `route.rules` | Домены, размещённые вне РФ |
| `legiz_rknasnblock` | `subnets-only` | только `route.rules` | IPv4/IPv6 ASN-подсети, блокируемые РКН |
| `legiz_discord_voice` | `subnets-only` | только `route.rules` | IPv4/IPv6 подсети голосовых серверов Discord |

#### Переключение региональных списков и защита от дублей

- Региональные списки (`russia_inside`, `russia_outside`, `ukraine_inside`, `legiz_ru_bundle`) переключаются взаимоисключающе.
- При выборе `legiz_ru_bundle` перекрывающиеся списки (`legiz_no_russia_hosts`, `geoblock`, `block`, `porn`, `news`, `anime`, `youtube`, `hdrezka`, `tiktok`) и прежний региональный список автоматически переносятся в `community_lists_disabled` без удаления из UCI и восстанавливаются при обратном переключении.

#### Ограничения DNS и `subnets-only`

- Списки с пометкой `subnets-only` (`legiz_rknasnblock`, `legiz_discord_voice`, а также subnet-часть пользовательских rule-set) **никогда не добавляются в `dns.rules`** и запрещены для выбора в DNS-секциях — они применяются исключительно в `route.rules`.
- В LuCI такие списки помечены как `[subnets-only]`, а при попытке использовать их в DNS-секции отображается предупреждение.

> [!IMPORTANT]
> Для современных бинарных `.srs` rule-set (включая списки `legiz-ru/sb-rule-sets` формата v3/v4) и расширенной схемы DNS требуется **`sing-box` 1.14+** (или **`Tachyon Core`**).

### Пользовательские Rule-Set URL (`custom_rulesets`)

В каждой секции маршрутизации доступны параметры `custom_rulesets_enabled` (включение/выключение без удаления сохранённых URL) и `custom_rulesets` (список HTTP/HTTPS URL).

**Поддерживаемые форматы** (определяются автоматически по содержимому, а не только по расширению):
- `.srs` — бинарный rule-set sing-box (определяется по magic bytes `SRS`);
- `.json` — source JSON rule-set sing-box (проверяется структура; неподдерживаемые `process_*`, `source_*`, `invert` и чрезмерно вложенные `logical` отбрасываются);
- `.lst` / `.txt` — текстовые списки с поддержкой префиксов `full:`, `domain:`, `keyword:`, `regex:`, `regexp:` и IPv4/IPv6 CIDR;
- URL без расширения — формат определяется по magic bytes / JSON / plain-text fallback.

**Разделение смешанных списков:** если источник содержит одновременно домены и IP/CIDR, RouteX автоматически разделяет его на два файла в кэше:
- `*-custom-domains-ruleset.json` — подключается в `dns.rules` и `route.rules`;
- `*-custom-subnets-ruleset.json` — подключается **только в `route.rules`** (в DNS-секциях игнорируется).

**Поведение при недоступности URL:**
- загрузка идёт во временный файл (`0600`) с таймаутами, лимитом размера, проверкой на HTML-страницу ошибки (даже при HTTP 200) и атомарной заменой;
- сбой одного URL не блокирует обработку остальных;
- если один или все URL недоступны, **сохраняются предыдущие валидные файлы кэша** (rollback без потери маршрутизации).

#### Пример настройки UCI (`/etc/config/routex`)

```text
config section 'main'
	option connection_type 'proxy'
	list community_lists 'legiz_ru_bundle'
	list community_lists 'legiz_rknasnblock'
	option custom_rulesets_enabled '1'
	list custom_rulesets 'https://example.com/rules/services.srs'
	list custom_rulesets 'https://example.com/rules/mixed-list.txt'
```

#### Настройка в LuCI

1. Откройте **Сервисы → RouteX → Настройки** и выберите секцию.
2. В блоке **Списки сообщества** выберите нужные списки (`legiz_ru_bundle`, `legiz_rknasnblock` и др.). При выборе `legiz_ru_bundle` интерфейс покажет предупреждение об автоматически снятых дублях.
3. Включите переключатель **Custom rule-set URLs** (`custom_rulesets_enabled`) и добавьте ссылки кнопкой **`+`**. При выключении переключателя список URL сохраняется в UCI.

#### Пример пользовательского `.txt` (смешанный domain/IP список)

```text
# Комментарии начинаются с #
full:api.example.org
domain:example.com
keyword:cdn-example
regex:^media[0-9]+\.example\.net$
regexp:^edge-.*\.example\.io$
198.51.100.0/24
2001:db8:abcd::/48
```

Из такого файла RouteX сгенерирует `*-custom-domains-ruleset.json` (для DNS и route) и `*-custom-subnets-ruleset.json` (только для route).

---

## Интерфейс LuCI

Веб-интерфейс **Сервисы → RouteX** адаптирован для работы как на экране ПК, так и со смартфона. Ниже представлены ключевые разделы актуальной версии **RouteX 3.2.22**.

### Подписки и туннели

Единый каталог прокси-подписок и сетевых туннелей: запись настраивается один раз и переиспользуется сразу в нескольких секциях маршрутизации. Для каждой подписки доступны именованные фильтры с предпросмотром и встроенным фильтром **«Все»**, единое обновление с общим кэшем, полный список узлов и проверка доступности (одного, выбранных или всех узлов, включая узлы вне рабочих секций) с отображением прогресса, задержки и кнопкой отмены.

| ПК (`1440×900`) | Телефон (`390×844`) |
| :---: | :---: |
| <img src="assets/screenshots/catalog-desktop.png" alt="Подписки и туннели — ПК" width="680" /> | <img src="assets/screenshots/catalog-mobile.png" alt="Подписки и туннели — телефон" width="220" /> |

### Блокировка рекламы

DNS-фильтрация рекламы, трекеров и угроз в связке с RouteX (`DNS → tachyon-core / sing-box`). Из вкладки можно включить или поставить на паузу блокировку (5 / 15 мин), выбрать профиль списков (HaGeZi `Light`–`Ultimate` и списки Tachyon), управлять белым и чёрным списками и устройствами без блокировки, а также отслеживать текущее состояние, число заблокированных доменов, память `dnsmasq`, свободную RAM и журнал применения.

| ПК (`1440×900`) | Телефон (`390×844`) |
| :---: | :---: |
| <img src="assets/screenshots/adblock-desktop.png" alt="Блокировка рекламы — ПК" width="680" /> | <img src="assets/screenshots/adblock-mobile.png" alt="Блокировка рекламы — телефон" width="220" /> |

### RouteX Доктор

Встроенная диагностика проверяет состояние службы RouteX, активного ядра (`tachyon-core` / `sing-box`), конфигурации, DNS и правил файрвола. На экране отображаются общий статус (**«Исправно»** или список предупреждений), счётчики обнаруженных и автоматически исправленных проблем, кнопки быстрого/полного запуска, автоисправления и формирования отчёта, а также таблица **«История последних проверок»** с просмотром подробностей.

| ПК (`1440×900`) | Телефон (`390×844`) |
| :---: | :---: |
| <img src="assets/screenshots/doctor-desktop.png" alt="RouteX Доктор — ПК" width="680" /> | <img src="assets/screenshots/doctor-mobile.png" alt="RouteX Доктор — телефон" width="220" /> |

### Проверка сервисов

Сквозная диагностика всей цепочки прохождения трафика от роутера до выбранных сервисов: **DNS, TCP, TLS, HTTP, UDP/QUIC** и телеметрия маршрутизации. Во вкладках **«Обзор»**, **«Проверка сервисов»**, **«Тест DNS»**, **«Маршрутизация»** и **«История и отчёты»** можно выбрать нужный сервис, запустить полную или точечную проверку и сразу увидеть статус всех подсистем (версия, активное ядро, Clash API, DNS, FakeIP, `dnsmasq`, `nftables`, `TProxy`).

| ПК (`1440×900`) | Телефон (`390×844`) |
| :---: | :---: |
| <img src="assets/screenshots/service-check-desktop.png" alt="Проверка сервисов — ПК" width="680" /> | <img src="assets/screenshots/service-check-mobile.png" alt="Проверка сервисов — телефон" width="220" /> |

### Лаборатория DPI

Автономная лаборатория подбора и сравнения стратегий обхода DPI для **Zapret (`nfqws`)** и **Zapret 2 (`nfqws2`)** в изолированной песочнице. Пользователь запускает **«Быстрый тест»**, **«Интеллектуальный подбор»** или **«Полный тест»** (с кнопками аварийной остановки и очистки песочницы), сравнивает результаты стратегий во вкладках **«Сервисы»**, **«Сравнение»** и **«История»** и применяет проверенные конфигурации из блока **«Умные рекомендации»**.

| ПК (`1440×900`) | Телефон (`390×844`) |
| :---: | :---: |
| <img src="assets/screenshots/dpi-lab-desktop.png" alt="Лаборатория DPI — ПК" width="680" /> | <img src="assets/screenshots/dpi-lab-mobile.png" alt="Лаборатория DPI — телефон" width="220" /> |

---

## Требования

- **OpenWrt 24.10** или новее (поддерживаются как `opkg` / `.ipk`, так и `apk` / `.apk`).
- Минимум **128 МБ RAM** (рекомендуется **256 МБ+** при использовании `sing-box-extended` и крупных rule-set).
- Зависимости (устанавливаются автоматически скриптом `install.sh` / менеджером пакетов):
  `ca-bundle`, `curl`, `ucode`, `ucode-mod-fs`, `ucode-mod-uci`, `kmod-inet-diag`, `kmod-netlink-diag`, `kmod-tun`, `kmod-nft-tproxy`, `kmod-nft-nat`, `coreutils-base64`, `bind-dig`, `nftables`, `ip-full`.

---

## Установка и обновление

### Если на роутере отсутствует `curl`

Установщик RouteX использует `curl` для загрузки релизов. При необходимости установите его через пакетный менеджер OpenWrt:

Для OpenWrt с `opkg`:

```sh
opkg update && opkg install curl
```

Для OpenWrt 24.10+ или snapshot-сборок с `apk`:

```sh
apk update && apk add curl
```

Перед выполнением команд убедитесь, что подключены именно к своему роутеру и используете подходящий для этой сборки пакетный менеджер.

Подключитесь к роутеру по SSH и выполните установку **конкретного проверенного релиза** (рекомендуемый способ — установщик скачивается из фиксированного релиза и проверяет `SHA256SUMS` всех пакетов перед установкой):

```sh
VER="3.2.22"
curl -fsSL -o /tmp/routex-install.sh "https://github.com/Altwest/routex/releases/download/${VER}/install.sh" && \
curl -fsSL -o /tmp/routex-SHA256SUMS "https://github.com/Altwest/routex/releases/download/${VER}/SHA256SUMS" && \
awk '$2 == "install.sh" { print $1 "  /tmp/routex-install.sh" }' /tmp/routex-SHA256SUMS | sha256sum -c - && \
sh /tmp/routex-install.sh --version "${VER}"
```

Или через `wget`:

```sh
VER="3.2.22"
wget -qO /tmp/routex-install.sh "https://github.com/Altwest/routex/releases/download/${VER}/install.sh" && \
wget -qO /tmp/routex-SHA256SUMS "https://github.com/Altwest/routex/releases/download/${VER}/SHA256SUMS" && \
awk '$2 == "install.sh" { print $1 "  /tmp/routex-install.sh" }' /tmp/routex-SHA256SUMS | sha256sum -c - && \
sh /tmp/routex-install.sh --version "${VER}"
```

> [!IMPORTANT]
> Установщик **требует** наличия `SHA256SUMS` и совпадения контрольных сумм для всех обязательных пакетов RouteX (иначе установка прерывается). При наличии доверенного публичного ключа (`/etc/routex/release-signing.pub`, встроенного ключа в релизном `install.sh` или `ROUTEX_SIGNING_PUBKEY`) автоматически проверяется подпись `SHA256SUMS.sig` — как для целевого релиза, так и для rollback-бандла предыдущей версии. При миграции с Trafira пакеты загружаются и проверяются **до** остановки старого сервиса, а при сбое запуска RouteX выполняется автоматический откат.

### Подписанные релизы и ротация ключей

- **CLI (`install.sh`) и LuCI (`action.uc`)** поддерживают проверку `SHA256SUMS.sig` через `usign` (Ed25519) или `openssl` (PEM).
- Переменные окружения: `ROUTEX_SIGNING_PUBKEY` (путь к доверенному публичному ключу), `ROUTEX_REQUIRE_SIGNATURE=1|0|auto` (по умолчанию `auto`: строгая проверка включается автоматически при наличии ключа).
- При плановой ротации ключа `K1 → K2` новый ключ `K2` доставляется только в составе верифицированного переходного релиза (`N+1`), подписанного `K1`; прежний ключ `K1` сохраняется в `/etc/routex/release-signing.prev.pub` **исключительно для проверки rollback-бандла** (никогда не используется для новых релизов) и автоматически удаляется после успешного обновления на релиз `N+2`, подписанный `K2`.
- Подробное описание модели доверия и выпуска подписанных релизов см. в [docs/RELEASE_SIGNING.md](docs/RELEASE_SIGNING.md).

### Полезные параметры `install.sh`

| Параметр | Описание |
| --- | --- |
| `--core <sing-box\|tachyon-core>` | Выбрать ядро маршрутизации без интерактивного запроса |
| `--sing-box` | Установить и активировать ядро `sing-box` |
| `--tachyon-core` | Установить и активировать ядро `Tachyon Core` |
| `--version <x.y.z>` | Установить или откатиться на конкретный релиз |
| `--no-i18n` | Не устанавливать пакет русской локализации `luci-i18n-routex-ru` |
| `--lang <ru\|en>` | Язык вывода установщика |
| `--uninstall` | Удалить пакеты RouteX (конфигурация сохраняется) |
| `--uninstall --purge` | Полностью удалить пакеты и конфигурацию (`/etc/config/routex`, `/etc/routex`) |
| `--allow-unverified` | Отключить обязательную проверку `SHA256SUMS` (только для отладки, не рекомендуется) |
| `--quiet` | Тихий режим для автоматизации |

### Разделение прав LuCI (ACL)

При делегировании доступа в `/etc/config/rpcd` доступны три независимые роли:
- `luci-app-routex-status` — только просмотр состояния и диагностики (без доступа к UCI `routex` и бэкапам).
- `luci-app-routex` — просмотр и настройка RouteX (без доступа к полному системному архиву `/tmp/all_system_backup.tar.gz`).
- `luci-app-routex-backup` — привилегированный доступ к экспорту и восстановлению полного бэкапа `/overlay` (`/tmp/all_system_backup.tar.gz`, создаётся с правами `0600`).

> [!TIP]
> При интерактивном запуске `install.sh` предложит выбрать ядро (**`sing-box`** или **`tachyon-core`**). Поменять ядро также можно в любое время в веб-интерфейсе: **Сервисы → RouteX → Компоненты** (или **Настройки → Ядро маршрутизации**).

### Обновление

Для обновления до последней версии повторно выполните команду установки выше **или** нажмите **Проверить обновления / Установить** на вкладке **Компоненты** в LuCI.

---

## Офлайн-установка

Скопируйте на роутер установщик и каталог релиза с пакетами для вашего OpenWrt, `SHA256SUMS` и его подписью `SHA256SUMS.sig`. На роутере должен быть доверенный публичный ключ. Для обновления также подготовьте подписанные пакеты предыдущей версии для отката. Установите необходимые системные зависимости заранее.

```sh
sh /tmp/routex-install.sh --version 3.2.22 --offline-dir /tmp/routex-3.2.22
```

Зеркала и офлайн-режим требуют подписанный комплект с `SHA256SUMS.sig` и доверенный публичный ключ на роутере. [Структура каталога и настройка ключа](docs/MIRRORS_AND_OFFLINE_INSTALL.md)

### Источники загрузки

Установщик поддерживает следующие источники.

- GitHub напрямую (`--source github`). [Скачать install.sh 3.2.22](https://github.com/Altwest/routex/releases/download/3.2.22/install.sh)
- jsDelivr (`--source jsdelivr`). [Скачать install.sh 3.2.22](https://cdn.jsdelivr.net/gh/Altwest/routex@3.2.22/install.sh)
- gh-proxy (`--source gh-proxy`). [Скачать install.sh 3.2.22](https://gh-proxy.com/https://github.com/Altwest/routex/releases/download/3.2.22/install.sh)
- ghfast (`--source ghfast`). [Скачать install.sh 3.2.22](https://ghfast.top/https://github.com/Altwest/routex/releases/download/3.2.22/install.sh)

Сохраните скачанный файл на роутере как `/tmp/routex-install.sh` и сверьте его SHA-256 с опубликованным манифестом. Для установки версии 3.2.22 используйте команду из начала раздела. [SHA256SUMS релиза 3.2.22](https://github.com/Altwest/routex/releases/download/3.2.22/SHA256SUMS)

Ссылки выше загружают сам скрипт. Параметр `--source` задаёт источник пакетов. Для 3.2.22 пакеты доступны в GitHub Releases, а в Git-дереве, которое обслуживает jsDelivr, есть только скрипт из перечисленных файлов релиза. Для установки через прокси нужен подписанный комплект с `SHA256SUMS.sig` (актуальный статус подписи указан на странице релиза).

В режиме `auto` без дополнительных настроек установщик использует GitHub напрямую (а при указании `--mirror` или `--proxy` пробует их перед GitHub). Сторонние прокси (`jsdelivr`, `gh-proxy`, `ghfast`) исключены из автоматического перебора и используются только при явном указании `--source`. Для загрузки через прокси требуется подписанный комплект. [Порядок переключения и требования](docs/MIRRORS_AND_OFFLINE_INSTALL.md)

---

## Миграция с Trafira

Скрипт `install.sh` автоматически распознаёт установленный ранее `trafira`:

1. Останавливает службу `/etc/init.d/trafira` и отключает её автозапуск.
2. Копирует `/etc/config/trafira` в `/etc/config/routex` (с резервной копией `/etc/config/trafira.routex-backup`).
3. Переносит состояние `/etc/trafira` в `/etc/routex`.
4. Удаляет старые пакеты `trafira`, `luci-app-trafira`, `luci-i18n-trafira-ru`.
5. Устанавливает пакеты `routex` и выполняет автоматическую миграцию конфигурации (`migration.uc`).

---

## Миграция с Forkop

Прямая миграция поддерживается с Forkop 2.0.0. Если у вас Forkop 1.x, сначала обновите его до 2.0.0. Скачайте установщик 3.2.22 по инструкции выше и выполните предпросмотр по SSH.

```sh
sh /tmp/routex-install.sh --version 3.2.22 --preview-forkop
```

Проверьте сводку преобразований и предупреждения. Затем запустите миграцию.

```sh
sh /tmp/routex-install.sh --version 3.2.22 --migrate-forkop
```

Установщик проверяет конфигурацию выбранным ядром до переключения и восстанавливает Forkop при сбое установки или запуска RouteX. [Поддерживаемые настройки и порядок отката](docs/FORKOP_MIGRATION.md)

## CLI и диагностика

Основные команды утилиты `/usr/bin/routex`:

```sh
routex start                  # Запустить сервис RouteX
routex stop                   # Остановить сервис RouteX
routex reload                 # Перезагрузить конфигурацию
routex restart                # Перезапустить сервис
routex get_status             # Статус сервиса в JSON
routex show_version           # Версия RouteX
routex show_config            # Текущая UCI-конфигурация
routex list_update            # Обновить удалённые списки правил
routex subscription_update    # Обновить подписки
routex global_check           # Полная диагностика системы
routex check_logs             # Просмотр логов RouteX
```

Дополнительные точки входа для LuCI RPC:
- `/usr/bin/routex-read` — безопасный read-only диспетчер диагностики и статусов;
- `/usr/bin/routex-config` — обработчик профилей, выбора ядра и игровых пресетов.

---

## Надёжность и безопасность

- RouteX проверяет целостность загружаемых пакетов (`SHA256SUMS` и цифровая подпись `SHA256SUMS.sig`);
- конфигурационные значения, пути и внешние параметры проходят валидацию до применения;
- сетевые запросы, диагностика, API и фоновые операции LuCI имеют таймауты;
- DPI Lab корректно завершает worker-процессы и очищает sandbox и правила `nftables` при остановке;
- пустые, отсутствующие и повреждённые конфигурации обрабатываются безопасно с возможностью восстановления из истории.

---

## Структура репозитория

```text
routex/
├── .github/                  # GitHub Actions (сборка релизов и CI), шаблоны Issue/PR
├── assets/                   # Фирменная графика (branding/)
├── luci-app-routex/          # LuCI веб-интерфейс, ACL, меню и перевод (po/ru/routex.po)
│   ├── htdocs/               # Клиентские JS-модули и шрифты флагов
│   ├── po/ru/                # Русская локализация LuCI
│   ├── root/                 # menu.d, rpcd/acl.d, uci-defaults
│   └── Makefile              # Makefile пакета OpenWrt
├── routex/                   # Бэкенд RouteX на ucode + init.d + UCI конфиг
│   ├── files/
│   │   ├── etc/config/       # Конфигурация по умолчанию (/etc/config/routex)
│   │   ├── etc/init.d/       # Скрипт службы procd (/etc/init.d/routex)
│   │   ├── usr/bin/          # CLI-утилиты routex, routex-config, routex-read
│   │   ├── usr/lib/routex/   # Модули ucode (nft, dns, singbox, providers, components, service)
│   │   └── usr/share/routex/ # Игровые пресеты (gaming-presets.json)
│   └── Makefile              # Makefile пакета OpenWrt
├── build.sh                  # Локальная и CI-сборка .ipk / .apk, release.json и SHA256SUMS
├── install.sh                # Установщик / обновитель / мигратор для OpenWrt
├── CHANGELOG.md              # История изменений
├── CONTRIBUTING.md           # Руководство для контрибьюторов
├── SECURITY.md               # Политика безопасности
└── LICENSE                   # Лицензия GPL-2.0-or-later
```

---

## Сборка пакетов

Для сборки пакетов `.ipk` и `.apk` на Linux (используется OpenWrt SDK 24.10.6 / 25.12.3):

```sh
./build.sh 3.2.22
```

Готовые артефакты появятся в `dist/release/`:
- `routex_3.2.22.ipk` / `routex_3.2.22.apk`
- `luci-app-routex_3.2.22.ipk` / `luci-app-routex_3.2.22.apk`
- `luci-i18n-routex-ru_3.2.22.ipk` / `luci-i18n-routex-ru_3.2.22.apk`
- `install.sh`, `release.json`, `SHA256SUMS` (а при сборке с ключом подписи — также `SHA256SUMS.sig` и `release-signing.pub`)

---

## Поддержка и обратная связь

- Сообщить об ошибке или предложить улучшение можно в [Issues](https://github.com/Altwest/routex/issues).
- Перед отправкой Pull Request ознакомьтесь с [CONTRIBUTING.md](CONTRIBUTING.md).

## Благодарности

RouteX построен на основе и при активном использовании следующих проектов с открытым исходным кодом:

- **[OpenWrt](https://openwrt.org/)** — операционная система для роутеров (`uci`, `procd`, среда `ucode`).
- **[LuCI](https://github.com/openwrt/luci)** — веб-интерфейс OpenWrt.
- **[sing-box](https://github.com/SagerNet/sing-box)** — ядро маршрутизации (VLESS, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, AmneziaWG, WARP, Tailscale и др.).
- **[Tachyon Core](https://github.com/Dushnilin/tachyon-core)** — лёгкое нативное Rust-ядро маршрутизации.
- **[Zapret](https://github.com/bol-van/zapret)** (`nfqws`), **[Zapret2](https://github.com/bol-van/zapret2)** (`nfqws2`), **[zapret2-openwrt](https://github.com/Dushnilin/zapret2-openwrt)** / **[1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt)** и **[ByeDPI](https://github.com/hufrea/byedpi)** (`ciadpi`) — инструменты обхода DPI.
- **[HaGeZi DNS Blocklists](https://github.com/hagezi/dns-blocklists)** и **[Tachyon Lists](https://github.com/Dushnilin/tachyon-lists)** — доменные и IP-списки блокировки для Adblock.
- **[Zapret-Manager](https://github.com/StressOzz/Zapret-Manager)** — архитектура и идеи модуля блокировки рекламы, а также каталог DPI-стратегий.
- **[dnsmasq](https://thekelleys.org.uk/dnsmasq/doc.html)** и **[nftables](https://netfilter.org/projects/nftables/)** — DNS-сервер и межсетевой экран.
- **[Trafira](https://github.com/petrouspetr-pixel/trafira)**, **Podkop / Forkop** — проекты-предшественники и архитектурные идеи маршрутизации и мульти-подписок.
- **[zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube)** и **[blockcheck2](https://github.com/bol-van/zapret2)** — наборы проверенных DPI-стратегий.
- **[Twemoji](https://github.com/jdecked/twemoji)** — шрифт флагов стран для веб-интерфейса.

## Лицензия

RouteX распространяется на условиях лицензии **GPL-2.0-or-later** — подробности в файле [LICENSE](LICENSE).

## Отказ от ответственности

**Назначение программного обеспечения.** RouteX является универсальным техническим средством маршрутизации сетевого трафика, балансировки нагрузки, диагностики сетевых соединений, обеспечения информационной безопасности и построения защищённых корпоративных и личных каналов связи (VPN) для маршрутизаторов OpenWrt и Entware.

**Соблюдение законодательства.** Программное обеспечение не создавалось, не предназначено и не распространяется для целей нарушения законодательства Российской Федерации (включая ФЗ № 149-ФЗ «Об информации, информационных технологиях и о защите информации») или законодательства любой иной юрисдикции, а равно для неправомерного получения доступа к информационным ресурсам, доступ к которым ограничен в соответствии с законом.

**Использование на собственный страх и риск.** Автор и правообладатель не предоставляют никаких прокси/VPN-серверов, узлов связи, подписок, ключей доступа или готовых списков маршрутизации. Программное обеспечение поставляется по принципу «КАК ЕСТЬ» (AS IS). Любая установка, настройка и эксплуатация программы осуществляются пользователем исключительно по собственной инициативе, на свой страх и риск и под свою полную единоличную ответственность. Правообладатель не несёт ответственности за действия пользователя, выбранные им конфигурации и любые последствия использования программного обеспечения.
