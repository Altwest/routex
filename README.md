<p align="center">
  <img src="assets/branding/github-header.png" alt="RouteX" width="760" />
</p>

<div align="center">

# RouteX

### Умная маршрутизация для OpenWrt

Маршрутизация по доменам, подсетям и устройствам с выбором ядра, подписками, FakeIP, LuCI и управлением DPI-компонентами.

<p>
  <a href="https://github.com/Altwest/routex/releases/tag/3.2.24"><img src="https://img.shields.io/badge/release-3.2.24-0ea5e9" alt="Release 3.2.24"></a>
  <a href="https://github.com/Altwest/routex/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Altwest/routex/ci.yml?label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/OpenWrt-24.10%2B-00b5e2" alt="OpenWrt 24.10+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--2.0--or--later-2563eb" alt="GPL-2.0-or-later"></a>
</p>

<p>
  <a href="#быстрый-старт">Быстрый старт</a> ·
  <a href="#возможности">Возможности</a> ·
  <a href="#rule-set-и-списки">Rule-set</a> ·
  <a href="#luci">LuCI</a> ·
  <a href="#cli">CLI</a> ·
  <a href="#документация">Документация</a>
</p>

</div>

---

<h2 align="center" id="поддержка">Поддержка</h2>

Если RouteX оказался полезен, вы можете поддержать проект:

<p>
  <a href="https://pay.cloudtips.ru/p/d3cf0002" target="_blank" rel="noopener noreferrer">
    <img src="https://img.shields.io/badge/Поддержать_проект-CloudTips-ff5a5f?style=for-the-badge" alt="Поддержать проект">
  </a>
</p>

<h2 align="center" id="быстрый-старт">Быстрый старт</h2>

RouteX устанавливается на OpenWrt `24.10+` через официальный GitHub Release. Установщик сам определит пакетный менеджер (`opkg` или `apk`) и предложит routing core.

```sh
wget -qO /tmp/routex-install.sh \
  'https://raw.githubusercontent.com/Altwest/routex/3.2.24/install.sh' && \
  test -s /tmp/routex-install.sh && \
  sh /tmp/routex-install.sh --version 3.2.24
```

Если на роутере нет `wget`, используйте `curl`:

```sh
curl -fsSL -o /tmp/routex-install.sh \
  'https://github.com/Altwest/routex/releases/download/3.2.24/install.sh' && \
  test -s /tmp/routex-install.sh && \
  sh /tmp/routex-install.sh --version 3.2.24
```

После установки откройте **Сервисы → RouteX** в LuCI.

> [!IMPORTANT]
> Перед запуском проверьте SHA-256 установщика и пакетов по [SHA256SUMS релиза 3.2.24](https://github.com/Altwest/routex/releases/download/3.2.24/SHA256SUMS). Установщик проверяет целостность пакетов до установки.

<h2 align="center" id="что-входит-в-routex">Что входит в RouteX</h2>

| Направление | Возможности |
| --- | --- |
| Маршрутизация | Домены, CIDR, порты, MAC/IP устройств, приоритетные секции, FakeIP и TProxy |
| Routing core | `Tachyon Core` или `sing-box` Stable / Tiny / Extended |
| Подписки | URLTest, fallback, фильтры по regex/странам/тегам, кэш и обновление в фоне |
| Rule-set | Legiz community lists, custom `.srs` / JSON / TXT / CIDR, DNS/route-разделение |
| DPI | `zapret`, `zapret2` и `ByeDPI` с управлением из LuCI |
| Сеть | DoH / DoT / UDP DNS, DNS failover, блокировка рекламы и RouteXGuard |
| Управление | LuCI, CLI, диагностика, backup/restore, миграция и rollback |

<h2 align="center" id="routing-core">Routing core</h2>

Установщик и LuCI поддерживают переключение между `Tachyon Core` и `sing-box` с сохранением конфигурации RouteX.

| | `Tachyon Core` | `sing-box` |
| --- | --- | --- |
| Ресурсы | Компактный Rust-бинарник | Полный набор функций sing-box |
| XHTTP / Tailscale | Поддерживаются | Требуется совместимая сборка |
| Конфигурация | Генерируется RouteX | Генерируется RouteX |
| Переключение | Без удаления пользовательских настроек | С автоматической проверкой конфигурации |

```sh
# Явный выбор ядра во время установки
sh /tmp/routex-install.sh --version 3.2.24 --tachyon-core
sh /tmp/routex-install.sh --version 3.2.24 --sing-box
```

Если выбранное ядро не принимает текущую конфигурацию, установщик отклоняет переключение и восстанавливает рабочее ядро.

<h2 align="center" id="возможности">Возможности</h2>

- **Секции маршрутизации** — домены, community lists, remote rule-set, подсети, порты и устройства.
- **Подписки и туннели** — VLESS, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, AmneziaWG, WARP и Tailscale.
- **DNS и отказоустойчивость** — FakeIP, DoH/DoT/UDP, DNS failover и диагностика `dnsmasq`.
- **Блокировка рекламы** — DNS-фильтрация рекламы, трекеров и угроз, профили списков, whitelist/blacklist и пауза блокировки.
- **Лаборатория DPI** — подбор и проверка стратегий `zapret` / `zapret2` / `ByeDPI` с измерением результата.
- **DPI-компоненты** — установка, обновление, включение, остановка и удаление `zapret`, `zapret2`, `ByeDPI`.
- **Alice Mode** — отдельные правила маршрутизации для локальных устройств и интерфейсов.
- **Игровые пресеты** — готовые профили для популярных игровых сервисов.
- **RouteX Доктор** — диагностика службы, ядра, DNS, firewall и конфигурации с историей проверок.
- **Rollback** — проверка checksum, резервирование конфигурации и автоматическое восстановление при сбое.

<h2 align="center" id="rule-set-и-списки">Rule-set и списки</h2>

<h3 align="center" id="встроенные-community-lists">Встроенные community lists</h3>

RouteX включает списки из [`legiz-ru/sb-rule-sets`](https://github.com/legiz-ru/sb-rule-sets):

| Список | Тип | Применение |
| --- | --- | --- |
| `legiz_ru_bundle` | `domains` | `dns.rules` + `route.rules` |
| `legiz_no_russia_hosts` | `domains` | `dns.rules` + `route.rules` |
| `legiz_rknasnblock` | `subnets-only` | Только `route.rules` |
| `legiz_discord_voice` | `subnets-only` | Только `route.rules` |

Региональные списки (`russia_inside`, `russia_outside`, `ukraine_inside`, `legiz_ru_bundle`) переключаются взаимоисключающе. Дубли автоматически переносятся в `community_lists_disabled` без удаления из UCI.

Списки `subnets-only` никогда не попадают в `dns.rules` и доступны только для маршрутных секций.

Помимо Legiz, в RouteX доступны встроенные списки для регионов, сервисов, облачных провайдеров и рекламы: `russia_inside`, `russia_outside`, `ukraine_inside`, `geoblock`, `block`, `porn`, `news`, `anime`, `youtube`, `hdrezka`, `tiktok`, `google_ai`, `google_play`, `hodca`, `discord`, `meta`, `twitter`, `cloudflare`, `cloudfront`, `digitalocean`, `hetzner`, `ovh`, `telegram`, `roblox`, `ads_hagezi_pro`, `supercell` и `github`.

<details>
<summary>Каталог встроенных списков по группам</summary>

- **Региональные:** `russia_inside`, `russia_outside`, `ukraine_inside`.
- **Контент и сервисы:** `geoblock`, `block`, `porn`, `news`, `anime`, `youtube`, `hdrezka`, `tiktok`, `discord`, `meta`, `twitter`, `telegram`, `roblox`, `hodca`.
- **Google и облачные сервисы:** `google_ai`, `google_play`, `cloudflare`, `cloudfront`, `digitalocean`, `hetzner`, `ovh`, `github`.
- **Игры и реклама:** `supercell`, `ads_hagezi_pro`.
- **Legiz:** `legiz_ru_bundle`, `legiz_no_russia_hosts`, `legiz_rknasnblock`, `legiz_discord_voice`.

</details>

<h3 align="center" id="custom-rule-set-url">Custom rule-set URL</h3>

В секции маршрутизации включите `custom_rulesets_enabled` и добавьте URL. Формат определяется по содержимому:

- `.srs` — бинарный rule-set sing-box;
- `.json` — source JSON;
- `.lst` / `.txt` — домены, keywords, regex и IPv4/IPv6 CIDR;
- URL без расширения — автоматическое определение формата.

Смешанный источник разделяется на два кэша: домены подключаются в DNS и route, подсети — только в route. Загрузка выполняется атомарно, а предыдущий рабочий кэш сохраняется при ошибке источника.

```text
full:api.example.org
domain:example.com
keyword:cdn-example
regex:^media[0-9]+\.example\.net$
198.51.100.0/24
2001:db8:abcd::/48
```

<h2 align="center" id="luci">LuCI</h2>

Основной интерфейс: **Сервисы → RouteX**.

<details>
<summary>Посмотреть интерфейс</summary>

<h3 align="center" id="подписки-и-туннели">Подписки и туннели</h3>

<img src="assets/screenshots/catalog-desktop.png" alt="Каталог подписок RouteX" width="720" />

<h3 align="center" id="блокировка-рекламы">Блокировка рекламы</h3>

<img src="assets/screenshots/adblock-desktop.png" alt="Блокировка рекламы RouteX" width="720" />

<h3 align="center" id="routex-доктор">RouteX Доктор</h3>

<img src="assets/screenshots/doctor-desktop.png" alt="RouteX Доктор" width="720" />

<h3 align="center" id="проверка-сервисов">Проверка сервисов</h3>

<img src="assets/screenshots/service-check-desktop.png" alt="Проверка сервисов RouteX" width="720" />

</details>

<h2 align="center" id="требования">Требования</h2>

- OpenWrt `24.10+` (`opkg` или `apk`);
- архитектура пакета должна совпадать с архитектурой роутера;
- свободное место зависит от выбранного routing core;
- для XHTTP и Tailscale используйте `Tachyon Core` или совместимую сборку `sing-box`.

<h2 align="center" id="установка-обновление-и-удаление">Установка, обновление и удаление</h2>

<h3 align="center" id="обновление">Обновление</h3>

Повторите команду установки или используйте **Компоненты → Проверить обновления** в LuCI:

```sh
sh /tmp/routex-install.sh --version 3.2.24
```

При обновлении RouteX сохраняет пользовательскую UCI-конфигурацию, проверяет пакеты и подготавливает комплект rollback.

<h3 align="center" id="офлайн-установка">Офлайн-установка</h3>

Скопируйте на роутер `install.sh`, пакеты нужной архитектуры, `SHA256SUMS` и при необходимости `SHA256SUMS.sig`:

```sh
sh /tmp/routex-install.sh \
  --version 3.2.24 \
  --offline-dir /tmp/routex-3.2.24
```

Подробности: [MIRRORS_AND_OFFLINE_INSTALL.md](docs/MIRRORS_AND_OFFLINE_INSTALL.md).

<h3 align="center" id="удаление">Удаление</h3>

```sh
sh /tmp/routex-install.sh --uninstall
```

Конфигурация сохраняется. Для полного удаления конфигурации используйте `--uninstall --purge`.

<h3 align="center" id="переезд-с-trafira-или-forkop">Переезд с Trafira или Forkop</h3>

RouteX поддерживает миграцию с Trafira и Forkop 2.0.0 с предварительной проверкой и восстановлением исходного состояния при ошибке:

```sh
sh /tmp/routex-install.sh --version 3.2.24 --preview-forkop
sh /tmp/routex-install.sh --version 3.2.24 --migrate-forkop
```

- [Миграция с Trafira](docs/TASK-netshift-0.9.17-integration.md)
- [Миграция с Forkop](docs/FORKOP_MIGRATION.md)

<h2 align="center" id="cli">CLI</h2>

```sh
routex start
routex stop
routex restart
routex reload
routex get_status
routex show_version
routex show_config
routex list_update
routex subscription_update
routex global_check
routex check_logs
```

Полезные параметры установщика:

| Параметр | Назначение |
| --- | --- |
| `--core <sing-box\|tachyon-core>` | Выбрать ядро без интерактивного запроса |
| `--version <x.y.z>` | Установить или откатиться на конкретный релиз |
| `--no-i18n` | Не устанавливать русскую локализацию |
| `--lang <ru\|en>` | Язык вывода |
| `--uninstall` | Удалить RouteX с сохранением конфигурации |
| `--uninstall --purge` | Удалить пакеты и конфигурацию |
| `--quiet` | Тихий режим для автоматизации |

<h2 align="center" id="надёжность-и-безопасность">Надёжность и безопасность</h2>

- SHA-256-проверка пакетов обязательна;
- при наличии доверенного ключа проверяется подпись `SHA256SUMS.sig`;
- конфигурация и внешние параметры проходят валидацию до применения;
- сетевые запросы и фоновые операции имеют таймауты;
- rollback сохраняет предыдущее рабочее состояние;
- ACL LuCI разделяет просмотр, настройку и privileged backup-доступ.

Подробнее: [RELEASE_SIGNING.md](docs/RELEASE_SIGNING.md), [SECURITY.md](SECURITY.md), [security-rulesets-audit.md](docs/security-rulesets-audit.md).

<h2 align="center" id="документация">Документация</h2>

- [История изменений](CHANGELOG.md)
- [Архитектура RouteX](docs/ARCHITECTURE.md)
- [Состояние и управление ресурсами](docs/RUNTIME_STATE.md)
- [Конвейер обновлений](docs/UPDATE_PIPELINE.md)
- [Публикация nftables](docs/NFT_PUBLICATION.md)
- [Политика блокировок](docs/LOCK_POLICY.md)
- [Совместимость routing core](docs/CORE_COMPATIBILITY.md)
- [Установщик и жизненный цикл пакетов](docs/INSTALLER_LIFECYCLE.md)
- [Миграция Forkop → RouteX](docs/MIGRATION_FORKOP.md)
- [Руководство по тестированию](docs/TESTING_GUIDE.md)
- [Эксплуатационный runbook](docs/OPERATIONS_RUNBOOK.md)
- [Release checklist](docs/RELEASE_CHECKLIST.md)
- [Offline и mirrors](docs/MIRRORS_AND_OFFLINE_INSTALL.md)
- [Contributor guide](CONTRIBUTING.md)
- [Security policy](SECURITY.md)

<details>
<summary>Благодарности</summary>

RouteX построен на основе и при активном использовании следующих проектов с открытым исходным кодом:

- [**OpenWrt**](https://openwrt.org/) — операционная система для роутеров (`uci`, `procd`, среда `ucode`).
- [**LuCI**](https://github.com/openwrt/luci) — веб-интерфейс OpenWrt.
- [**sing-box**](https://github.com/SagerNet/sing-box) — ядро маршрутизации (VLESS, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, AmneziaWG, WARP, Tailscale и др.).
- [**Tachyon Core**](https://github.com/Dushnilin/tachyon-core) — лёгкое нативное Rust-ядро маршрутизации.
- [**Zapret**](https://github.com/bol-van/zapret) (`nfqws`), [**Zapret2**](https://github.com/bol-van/zapret2) (`nfqws2`), [**zapret2-openwrt**](https://github.com/Dushnilin/zapret2-openwrt) / [**1andrevich/zapret2-openwrt**](https://github.com/1andrevich/zapret2-openwrt) и [**ByeDPI**](https://github.com/hufrea/byedpi) (`ciadpi`) — инструменты обхода DPI.
- [**HaGeZi DNS Blocklists**](https://github.com/hagezi/dns-blocklists) и [**Tachyon Lists**](https://github.com/Dushnilin/tachyon-lists) — доменные и IP-списки блокировки для Adblock.
- [**Zapret-Manager**](https://github.com/StressOzz/Zapret-Manager) — архитектура и идеи модуля блокировки рекламы, а также каталог DPI-стратегий.
- [**dnsmasq**](https://thekelleys.org.uk/dnsmasq/doc.html) и [**nftables**](https://netfilter.org/projects/nftables/) — DNS-сервер и межсетевой экран.
- [**Trafira**](https://github.com/petrouspetr-pixel/trafira), **Podkop / Forkop** — проекты-предшественники и архитектурные идеи маршрутизации и мульти-подписок.
- [**zapret-discord-youtube**](https://github.com/Flowseal/zapret-discord-youtube) и [**blockcheck2**](https://github.com/bol-van/zapret2) — наборы проверенных DPI-стратегий.
- [**Twemoji**](https://github.com/jdecked/twemoji) — шрифт флагов стран для веб-интерфейса.

</details>

<h2 align="center" id="сборка">Сборка</h2>

На Linux с OpenWrt SDK:

```sh
./build.sh 3.2.24
```

В `dist/` будут собраны IPK/APK-пакеты RouteX и LuCI, `install.sh`, `release.json` и `SHA256SUMS`.

<h2 align="center" id="поддержка-ссылки">Поддержка</h2>

- [Issues](https://github.com/Altwest/routex/issues)
- [Releases](https://github.com/Altwest/routex/releases)

RouteX распространяется по лицензии [GPL-2.0-or-later](LICENSE).

<h2 align="center" id="отказ-от-ответственности">Отказ от ответственности</h2>

**Назначение программного обеспечения.** RouteX является универсальным техническим средством маршрутизации сетевого трафика, балансировки нагрузки, диагностики сетевых соединений, обеспечения информационной безопасности и построения защищённых корпоративных и личных каналов связи (VPN) для маршрутизаторов OpenWrt и Entware.

**Соблюдение законодательства.** Программное обеспечение не создавалось, не предназначено и не распространяется для целей нарушения законодательства Российской Федерации (включая ФЗ № 149-ФЗ «Об информации, информационных технологиях и о защите информации») или законодательства любой иной юрисдикции, а равно для неправомерного получения доступа к информационным ресурсам, доступ к которым ограничен в соответствии с законом.

**Использование на собственный страх и риск.** Автор и правообладатель не предоставляют никаких прокси/VPN-серверов, узлов связи, подписок, ключей доступа или готовых списков маршрутизации. Программное обеспечение поставляется по принципу «КАК ЕСТЬ» (AS IS). Любая установка, настройка и эксплуатация программы осуществляются пользователем исключительно по собственной инициативе, на свой страх и риск и под свою полную единоличную ответственность. Правообладатель не несёт ответственности за действия пользователя, выбранные им конфигурации и любые последствия использования программного обеспечения.
