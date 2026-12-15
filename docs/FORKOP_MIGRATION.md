# Миграция Forkop → RouteX (UCI 2.0.0 → 1.0.6)

Документ описывает проверенное соответствие схем между **Forkop** (базовая точка: коммит `129d303`, формат UCI `2.0.0`) и **RouteX** (формат UCI `1.0.6`), поведение при несовместимых версиях, оценку поддержки Forkop `1.x`, а также порядок предпросмотра, предварительной проверки ядром, применения и отката миграции.

### Ключевые правила и гарантии

- **Поддерживается Forkop `2.0.0`** (формат UCI `2.0.0`).
- **Forkop `1.x` нужно сначала обновить до `2.0.0`**: прямая миграция с `1.x` отклоняется до изменения системы с кодом `unsupported_version_1x` и инструкцией по предварительному обновлению Forkop до `2.0.0`.
- **Миграция выполняется с предпросмотром**: до остановки Forkop и записи `/etc/config/routex` выводится сводка преобразований, предупреждений и замаскированная копия итогового UCI (`<REDACTED>` вместо паролей, токенов, ключей и учётных данных), а также выполняется предварительная валидация (`validator.uc`) и проверка сгенерированной конфигурации выбранным ядром (`sing-box check` / `tachyon-core check`).
- **Предусмотрен автоматический откат**: при сбое установки, запуска или проверки работоспособности RouteX установщик автоматически выполняет офлайн-откат к прежним пакетам, конфигу, правилам `nftables`, `dnsmasq` и рабочему состоянию сервисов `forkop` и `forkop-state` (включая восстановление после прерывания по журналу состояния).
- **Для Tachyon Core проверяется и сохраняется SHA-256 проверенного бинарника**: бинарник `tachyon-core` (установленный или подготовленный во временном каталоге на этапе pre-flight) фиксируется по точному пути и SHA-256 до переключения; при установке повторное разрешение релиза не выполняется, а установленный `/usr/bin/tachyon-core` повторно сверяется по SHA-256.

---

## 1. Поддерживаемые версии и реакция на 1.x / неизвестные версии

| `settings.config_version` | Статус | Код ошибки | Действие и рекомендация пользователю |
|---|---|---|---|
| `2.0.0` | Поддерживается | `ok` | Полный предпросмотр (`preview`), конвертация и переключение с офлайн-откатом. |
| `1.*` (например `1.0.2`–`1.0.5`) | Не поддерживается напрямую | `unsupported_version_1x` | Миграция останавливается **до** любых изменений системы с понятным сообщением: сначала обновите Forkop до `2.0.0` (чтобы Forkop штатно перевёл UCI в `2.0.0` и очистил перехват `dnsmasq`/записи `crontab` от `1.x`), убедитесь в его работе и повторите миграцию. |
| Отсутствует секция `settings` | Отклоняется | `missing_settings` | Проверить, что указан корректный файл `/etc/config/forkop`. |
| Пустой `config_version` | Отклоняется | `missing_version` | Убедиться, что установлен Forkop `2.0.0` и файл содержит `option config_version '2.0.0'`. |
| Невалидный формат | Отклоняется | `invalid_version` | Проверить целостность `/etc/config/forkop` или перенести настройки вручную. |
| Новее `2.0.0` (`> 2.0.0`) | Отклоняется | `newer_version` | Обновить RouteX до релиза с поддержкой новой схемы Forkop или перенести настройки вручную. |
| Прочие (`0.x` и т.п.) | Отклоняется | `unknown_version` | Обновить Forkop до UCI `2.0.0` либо настроить RouteX вручную. |

---

## 2. Отдельная оценка поддержки Forkop 1.x

**Вывод:** прямое добавление мигратора `1.x → RouteX` в текущий этап **нецелесообразно**; оптимальная и самая безопасная стратегия — требовать штатного обновления Forkop `1.x → 2.0.0` перед миграцией (или реализовать `1.x` отдельным изолированным конвейером только при реальном массовом спросе).

**Аргументы и технический анализ:**
1. **Неоднородность схем 1.x (`1.0.2`–`1.0.5`)**:
   - В `1.0.2`–`1.0.5` одновременно встречались легаси-формы: `action` со значениями `proxy`/`outbound`/`vpn`, одиночный `outbound_json`, JSON-карты `subscription_url_settings` / `interface_settings` / `urltest_settings`, раздельные текстовые/списочные поля `domain_text`, `domain_suffix_text`, `domain_keyword`, `domain_regex`, `ip_cidr_text`, `conditions_text_mode`, старые `server_users` (`name|uuid|flow`), DPI-секции и т.д.
2. **Системные побочные эффекты 1.x (вне `/etc/config/forkop`)**:
   - Forkop `1.0.x` модифицировал `/etc/config/dhcp` (создавал секцию `dhcp.forkop` и бэкап-опции `forkop_server` / `forkop_noresolv` / `forkop_cachesize` / `forkop_rebind_protection` / `forkop_notinterface` в `dhcp.@dnsmasq[0]`), добавлял собственные строки в `crontab` и оставлял ~30 runtime-артефактов в `/var/run/forkop` и `/etc/forkop`.
   - В Forkop `2.0.0` (`forkop/files/usr/lib/config/migrations/v2_0_0.uc`, ~1200 строк кода) уже есть протестированная самим автором Forkop логика `1.0.2/1.0.5 → 2.0.0` + `restore_dnsmasq()` + `remove_crontab_lines()` + `leftovers()`.
3. **Трудоёмкость и риски дублирования**:
   - Поддержка `1.x` напрямую потребовала бы дублировать и сопровождать ~600–900 строк разбора легаси-форм 1.x, логику восстановления `dhcp` и `crontab` с учётом отката в исходное `1.x`-состояние, а также отдельный матричный набор тестов для `1.0.2`, `1.0.5`, DPI и старых `dnsmasq`-перехватов.
   - При этом если пользователь всё же находится на `1.x`, штатное обновление до Forkop `2.0.0` занимает 1 команду, нормализует схему и `dnsmasq`, после чего миграция `Forkop 2.0.0 → RouteX` работает детерминированно и чисто.

---

## 3. Подтверждённая таблица соответствия схем (Forkop UCI `2.0.0` → RouteX UCI `1.0.6`)

Соответствие проверено по исходному коду обоих проектов (`forkop/files/usr/lib/config/*`, `forkop/files/usr/lib/singbox/*`, `tests/fixtures/page_contract.json` vs `routex/files/usr/lib/routex/config/*`, `routex/files/usr/lib/routex/singbox/*`) и подтверждено на реальных конфигурациях, созданных штатными средствами Forkop на OpenWrt.

### 3.1. `config settings 'settings'`

| Forkop 2.0.0 | RouteX 1.0.6 | Примечания |
|---|---|---|
| `option config_version '2.0.0'` | `option config_version '1.0.6'` + `list applied_migrations` (`interface_sections`, `enable_component_checks`, `http_connection_urls`, `catalog_subscriptions_and_tunnels`) | Исключает повторный запуск легаси-миграций RouteX 1.0.x. |
| `list dns_server` (URI: `77.88.8.8`, `udp://`, `tls://`, `https://`) | `option dns_type 'udp'\|'dot'\|'doh'` + `list dns_server` | Схемы `tcp://`, `quic://`, `h3://` и смешанные схемы выдают предупреждение; при отсутствии совместимых — резервный `udp` + `77.88.8.8`. |
| `list bootstrap_dns_server` | `list bootstrap_dns_server` | В RouteX bootstrap всегда UDP IP[:port]; при не-UDP схеме извлекается IP с предупреждением. |
| `dns_rewrite_ttl`, `dns_strategy`, `dns_detour_enabled`, `dns_detour_section` | 1:1 | Ссылка `dns_detour_section` переписывается при санитизации имени секции и сбрасывается, если целевая секция отключена. |
| `dns_timeout`, `dns_main_fallback_strategy`, `dns_bootstrap_fallback_strategy` | `dns_check_interval`, `dns_recovery_check_interval`, `dns_check_timeout`, `dns_failure_threshold`, `dns_recovery_threshold` | RouteX использует активный health-check failover вместо кастомного `fallback` DNS из `sing-box-forkop`. |
| `option unmatched_dns_mode 'forkop'\|'router'` | `option dont_touch_dhcp '0'\|'1'` | `'router'` → `'1'`, `'forkop'` → `'0'`. |
| `option static_hosts_text` | *(нет в UCI RouteX)* | Предупреждение: перенести записи в `/etc/hosts` или LuCI DHCP Hostnames. |
| `list source_network_interfaces` | `list source_network_interfaces` | 1:1 (по умолчанию `br-lan`). |
| `option routing_excluded_ips` | `alice_mode_enabled '1'`, `alice_list_mode 'deny'`, `list alice_ips` | IP/CIDR переносятся в Alice Mode (`deny`); `@system` опускается (в RouteX трафик роутера по умолчанию исключён). |
| `enable_output_network_interface`, `output_network_interface`, `enable_badwan_interface_monitoring`, `badwan_monitored_interfaces`, `badwan_reload_delay`, `service_listen_address` | 1:1 | — |
| `disable_quic` | `disable_quic` | 1:1 |
| `bittorrent_direct` | `exclude_bittorrent` | Переименование. |
| `list_update_enabled`, `update_interval`, `latency_test_url`, `download_lists_via_proxy`, `download_lists_via_proxy_section` | 1:1 | — |
| `warp_profiles_via_proxy`, `warp_profiles_via_proxy_section` | *(нет)* | Предупреждение (относится к встроенному WARP Forkop). |
| `enable_yacd`, `enable_yacd_wan_access`, `yacd_secret_key` | `clash_api_lan_enabled`, `clash_api_secret` | RouteX имеет встроенный LuCI Dashboard; WAN-доступ Clash API отключён по соображениям безопасности (предупреждение). |
| `config_path`, `cache_path`, `log_level` | 1:1 + `core_engine 'sing-box'` | — |

### 3.2. `config section`

| Forkop 2.0.0 | RouteX 1.0.6 | Примечания |
|---|---|---|
| Имя секции, `label`, `enabled`, `action` (`connection`, `bypass`, `block`, `dns`) | 1:1 | Имя приводится к `[A-Za-z0-9_]+` с переписыванием всех ссылок. |
| `option destinations` (домены, `full:`, `keyword:`, `regex:`, IP/CIDR) | `option domain` + `list ip_cidr` | В секции `action='dns'` IP/CIDR игнорируются с предупреждением. |
| `list ports` | `list ports` | 1:1 (в `action='dns'` пропускаются с предупреждением). |
| `list fully_routed_ips` (включая `@system`) | `list fully_routed_ips` + `settings.router_origin_enabled` / `router_origin_section` | `@system` в первой активной `connection`-секции переносится в `router_origin_*`. |
| `list community_lists` (28 списков `forkop-lists`) | 17 прямых `community_lists` + 11 URL `forkop-lists/*.srs` в `rule_set` / `rule_set_with_subnets` | 17 прямых: `ru_blocked_geo→geoblock`, `ua_blocked→ukraine_inside`, `gemini→google_ai`, `x→twitter`, `ads→ads_hagezi_pro` + 12 совпадающих. 11 уникальных для Forkop (`ru_blocked_all`, `ru_blocked_rkn`, `ru_only`, `ai`, `chatgpt`, `claude`, `facebook`, `instagram`, `spotify`, `twitch`, `whatsapp`) сохраняются без потерь как удалённые `.srs` URL из `ushan0v/forkop-lists`. |
| `list rule_set`, `list rule_set_with_subnets` | `list rule_set`, `list rule_set_with_subnets`, `list domain_ip_lists` | Текстовые `.lst`/`.txt` автоматически переносятся в `domain_ip_lists`. |
| `action='dns'`: `list dns_server`, `dns_detour_*` | `option dns_type`, `option dns_server`, `dns_detour_*` | Берётся первый совместимый URI; при отсутствии совместимых секция безопасно отключается с предупреждением. |
| `outbound_jsons` | `list outbound_jsons` | Автоматически добавляется недостающий `tag`, переписываются `detour`-ссылки на секции в формат `<section>-out`. |
| Каскад `detour_section` на `connection_link`/`subscription_url` | `outbound_detour_enabled`, `outbound_detour_section` на секции | Если все ссылки/подписки секции используют один каскад — переносится 1:1; при выборочном/смешанном каскаде остаётся выключенным с предупреждением. |

### 3.3. Дочерние секции подключения и балансировки

| Forkop 2.0.0 | RouteX 1.0.6 | Примечания |
|---|---|---|
| `config connection_link` (`uri`, `name`, `order`, `detour_section`) | `section.selector_proxy_links` (или `outbound_jsons` для `http://`/`https://`) | Сохраняется порядок `order` и отображаемое имя `#name`. Схемы `ss/vmess/vless/trojan/hy2/hysteria2/socks*` → `selector_proxy_links`; `http/https` → `outbound_jsons`; `socks5h` → `socks5`; неподдерживаемые схемы (`tuic`, `anytls`, `naive`, `mieru`, `tt` и др.) помечаются в `unsupported`. |
| `config subscription_url` (`url`, `tag`, `header`, `override_*`, `exclude_types`, `download_via_proxy_*`, `subscription_update_*`) | `config catalog_subscription 'sub_N'` + `section.subscription_refs` (+ `config subscription_filter 'flt_M'`) | Заголовки `User-Agent`, `x-hwid`, `x-device-os`, `x-ver-os`, `x-device-model`, `x-device-locale`, `x-app-version`, `accept-language` разбираются в нативные поля RouteX; `override_prefix` → `prefix_nodes`/`node_prefix`; `exclude_types` → `subscription_filter`. Локальные файлы подписок и `override_suffix`/`override_rename`/`override_patch` выводятся в предупреждения/неподдерживаемые. |
| `config section_interface` (`name`, `display_name`, `domain_resolver_*`) | `config catalog_tunnel 'tun_N'` + `section.tunnel_refs` | DNS URI разбирается в `domain_resolver_dns_type` + `domain_resolver_dns_server`. |
| `config tunnel` + `config tunnel_peer` (`wireguard`, `amneziawg`, `warp`, `tailscale`, `openvpn-client`, `openconnect`, `json`) | *(нет прямого аналога в UCI RouteX)* | Помечаются в `unsupported` с рекомендацией (настроить WG/AWG как интерфейс OpenWrt и подключить в «Туннели» RouteX). Если секция осталась без источников, она безопасно отключается. |
| `config urltest` | `config urltest` | `server_filter_mode='all'` → `filter_mode='disabled'`; `include_regex`/`exclude_regex` → списки с проверкой совместимости с ucode regexp; `exclude_types` → `exclude_proxy_parameters`/`exclude_protocols`; явно сохраняется `interrupt_exist_connections`. |
| `config fallback_group` + `config fallback_level` | `config priority_group` (`implementation='watchdog'`) + `config priority_level` | `health_check_url→health_url`, `health_check_timeout→check_timeout`, `health_check_interval→recovery_check_interval`; `server_filter_mode='direct'` → `option direct '1'`; `include_groups` выдаёт предупреждение. |

### 3.4. `config server` и `config server_client`

| Forkop 2.0.0 | RouteX 1.0.6 | Примечания |
|---|---|---|
| `vless`, `vmess`, `trojan`, `shadowsocks`, `hysteria2` (1 клиент) | Нативный `config server` RouteX | Inline TLS-сертификаты (`self_signed`/`custom`) материализуются в `/etc/routex/server-certs/<server>.{crt,key}` (`0600`). |
| Те же протоколы (>1 клиента или Shadowsocks-2022 PSK+users) | `config server` с `protocol='json_inbound'` | Сохраняет **всех** клиентов без потери данных. |
| `mixed` | `config server` с `protocol='json_inbound'` | Сохраняет адрес, порт, маршрутизацию и учётные записи. |
| `tailscale` | `config server` (`protocol='tailscale'`) | Также копирует состояние `/etc/forkop/tailscale/<name>` → `/etc/routex/tailscale/<name>`. |
| `json_inbound` | `config server` (`protocol='json_inbound'`) | 1:1. |
| `tuic`, `anytls`, `naive`, `mieru`, `trusttunnel`, `openvpn`, `wireguard`, `amneziawg` | *(не поддерживается в RouteX Servers)* | Помечаются в `unsupported` и не переносятся в нерабочем виде. |

---

## 4. Использование: предпросмотр, переключение и откат

### Через установщик `install.sh` (основной сценарий на роутере с установленным Forkop)

1. **Предпросмотр без изменений в системе:**
   ```sh
   sh install.sh --preview-forkop
   # или для произвольного файла конфигурации:
   sh install.sh --preview-forkop --forkop-config /path/to/forkop
   ```
   Установщик проверит версию схемы, выведет сводку преобразований, предупреждения, неподдерживаемые элементы, список создаваемых файлов и замаскированный итоговый `/etc/config/routex` (все секреты скрыты маркером `<REDACTED>`), а также выполнит предварительную валидацию и проверку выбранным ядром во временном каталоге — не останавливая Forkop и не меняя ни одного файла на роутере.

2. **Миграция Forkop → RouteX с автоматическим офлайн-откатом:**
   ```sh
   sh install.sh --migrate-forkop
   # в неинтерактивном режиме:
   sh install.sh --migrate-forkop --yes
   # с переключением на Tachyon Core (бинарник фиксируется по SHA-256 на этапе pre-flight):
   sh install.sh --migrate-forkop --core tachyon-core --yes
   ```
   Перед удалением пакетов Forkop установщик:
   - скачивает и проверяет пакеты RouteX (`SHA256SUMS` / подпись `SHA256SUMS.sig`);
   - выполняет проверку версии, предпросмотр с маскированием секретов, предварительную валидацию (`config/validator.uc`), генерацию временного конфига (`singbox/generator.uc`) и проверку именно выбранным ядром (`sing-box check` или `tachyon-core check`, fail-closed — при отсутствии валидатора, генератора или бинарника выбранного ядра миграция прерывается до остановки Forkop);
   - для `--core tachyon-core` фиксирует конкретный проверенный бинарник (установленный или подготовленный во временном каталоге) и его SHA-256, исключая повторное разрешение релиза после проверки и сверяя SHA-256 после установки;
   - при ошибках валидатора, генератора, ядра или перезапуска сервиса выводит и записывает в журнал только безопасную сводку с этапом и кодом возврата (`stage=..., exit_code=...`), без сырых строк диагностики;
   - создаёт локальный офлайн-комплект отката (`/etc/routex/forkop-rollback`): базу `opkg`/`apk`, сжатые `.tar.gz`-архивы пакетов `forkop`, `luci-app-forkop`, `luci-i18n-forkop-ru` (установленный `sing-box-forkop` сохраняется без дублирования на flash), `/etc/config/forkop`, `/etc/forkop`, `/etc/init.d/forkop`, `/etc/init.d/forkop-state`, `/usr/share/nftables.d/chain-pre/input/forkop.nft`, `/etc/sing-box/config.json`, `/etc/config/sing-box`, `/etc/config/dhcp`, а также состояния запуска и автозапуска `forkop` и `forkop-state`;
   - ведёт журнал состояния (`forkop_migrating` → `forkop_removed` → `installing` → `backend_installed` → `completed` / `rolling_back`) для восстановления после прерванного переключения.

   Если установка пакетов, смена ядра, запуск `/etc/init.d/routex` или проверка работоспособности (`verify_service_health`) не удались — установщик автоматически удаляет RouteX, восстанавливает пакеты, конфиги, nft-правила, `dnsmasq` и сервисы Forkop и подтверждает, что `forkop status` снова работает.

### Через CLI RouteX (для уже установленного RouteX или внешнего файла)

```sh
routex migrate_forkop preview /etc/config/forkop --lang ru
routex migrate_forkop preview /etc/config/forkop --json
routex migrate_forkop apply /etc/config/forkop --lang ru
routex migrate_forkop rollback --lang ru
```
