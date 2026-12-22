# Аудит проверки реальным `sing-box` и локальной установки пакетов RouteX

Дата: 2026-12-20  
Задача: проверка реальных `.srs`, source JSON, сгенерированных конфигураций через настоящий бинарник `sing-box` (>= 1.14), а также локальная установка, обновление и удаление собранных IPK-пакетов в изолированном OpenWrt 24.10.6 rootfs.

---

## 1. Локально установленный бинарник `sing-box`

| Параметр | Значение |
| --- | --- |
| Версия | `sing-box version 1.15.0-beta.4` (`go1.27.5`, `CGO: disabled`, `>= 1.14`) |
| Архитектура | `linux/amd64` (`ELF 64-bit LSB executable, x86-64`) |
| Путь | `/root/.local/bin/sing-box` (WSL `Ubuntu-24.04`; на роутер не устанавливался) |
| Источник загрузки | `https://github.com/SagerNet/sing-box/releases/download/v1.15.0-beta.4/sing-box-1.15.0-beta.4-linux-amd64.tar.gz` |
| SHA256 архива | `33956e3565c410bfe62ed5d31b5eeb201283a48276745403f5900617cb703ce6` (совпал с `digest` GitHub Releases API) |
| SHA256 бинарника | `0d62f5116d54bd1676867bede07c8dc7410b6a4517775aedaf1c0ceedf6be0d0` |

---

## 2. Проверка реальных rule-set через `sing-box rule-set decompile` и `match`

### 2.1. Встроенные списки `legiz-ru/sb-rule-sets` (реальные `.srs` с GitHub)

| Список | Файл | Размер (байт) | SHA256 (префикс) | Содержимое (из `decompile`) | `rule-set match` (binary / source) |
| --- | --- | ---: | --- | --- | --- |
| `legiz_ru_bundle` | `ru-bundle.srs` | `16 692` | `30452edf1040825a` | `version=1`, `domain_suffix=2131`, `ipv4=0`, `ipv6=0` | `rc=0` / `rc=0` |
| `legiz_no_russia_hosts` | `no-russia-hosts.srs` | `6 504` | `cd43c9118f3c821a` | `version=2`, `domain_suffix=973`, `ipv4=0`, `ipv6=0` | `rc=0` / `rc=0` |
| `legiz_rknasnblock` | `rknasnblock.srs` | `163 951` | `4d8119a3260dd814` | `version=1`, `domain*=0`, `ipv4=47264`, `ipv6=10120` (**57 384 CIDR**) | `rc=0` / `rc=0` |
| `legiz_discord_voice` | `discord-voice-ip-list.srs` | `180` | `5209167508499c45` | `version=1`, `domain*=0`, `ipv4=43`, `ipv6=0` | `rc=0` / `rc=0` |

Подтверждено: `legiz_rknasnblock` и `legiz_discord_voice` действительно являются строго **IP-only (`subnets-only`)** списками (`domain=0`, `domain_suffix=0`, `domain_keyword=0`, `domain_regex=0`).

### 2.2. Пользовательские rule-set (`routing/custom_rulesets.uc`)

Сгенерированы `main-custom-domains-ruleset.json` и `main-custom-subnets-ruleset.json` из смешанного JSON + plain-text с `full:`, `domain:`, `keyword:`, `regex:`, `regexp:`, IPv4/IPv6 CIDR и отбракованным `process_name`:
- `sing-box rule-set match -f source main-custom-domains-ruleset.json exact.example.org` -> **MATCH** (`domain=exact.example.org`)
- `sing-box rule-set match -f source main-custom-domains-ruleset.json a.dom.example.org` -> **MATCH** (`domain_suffix=dom.example.org`)
- `sing-box rule-set match -f source main-custom-subnets-ruleset.json 198.51.100.5` -> **MATCH** (`ip_cidr=[198.51.100.0/24 ...]`)
- `sing-box rule-set match -f source main-custom-subnets-ruleset.json 2001:db8:1::5` -> **MATCH** (`ip_cidr=[... 2001:db8:1::/48]`)
- `sing-box rule-set compile` обоих файлов в `.srs` -> **OK** (`exit 0`).

---

## 3. Проверка реальных конфигураций (`sing-box check -c`)

Все конфигурации сгенерированы реальным `singbox/generator.uc` под OpenWrt 24.10.6 `ucode` (профиль `1.14.0`) и проверены `/root/.local/bin/sing-box check -c <config>`:

| Сценарий | Состав | `sing-box check -c` | IP-only / subnet в `dns.rules` |
| --- | --- | --- | ---: |
| `standard` | Обычная routing-секция (`russia_inside`) | **PASS (`exit 0`)** | `0` |
| `dns_section` | DNS-секция (`action='dns'`, `legiz_ru_bundle`) | **PASS (`exit 0`)** | `0` |
| `full_multi_ipv6_leaks` | `legiz_ru_bundle` + `legiz_rknasnblock` + `legiz_discord_voice` + custom `.json`/`.txt` (mixed) + `block_leaks=1` + `enable_ipv6=1` + DNS-секция + legacy-секция | **PASS (`exit 0`)** | `0` |
| `switched_ru` | После `switch_regional_community_list("main", "russia_inside")` | **PASS (`exit 0`)** | `0` |
| `switched_back` | После возврата `switch_regional_community_list("main", "legiz_ru_bundle")` | **PASS (`exit 0`)** | `0` |

---

## 4. Локальная установка, обновление и удаление IPK-пакетов

- **Изолированное окружение**: временные копии OpenWrt `24.10.6` (`x86_64`) rootfs (`/tmp/openwrt-iso-fresh`, `/tmp/openwrt-iso-upgrade`, удалены после проверки). Пользовательский роутер не использовался.
- **Собранные пакеты**: `routex_3.2.22.ipk`, `luci-app-routex_3.2.22.ipk`, `luci-i18n-routex-ru_3.2.22.ipk`.

### 4.1. Свежая установка (`3.2.22`)
- Установлены `routex 3.2.22`, `luci-app-routex 3.2.22`, `luci-i18n-routex-ru 3.2.22`.
- Проверено наличие и права:
  - `/etc/config/routex`, `/etc/init.d/routex` (исполняемый, `sh -n` OK), `/usr/bin/routex*` (исполняемые);
  - `/usr/lib/routex/routing/custom_rulesets.uc`, `/usr/lib/routex/nft/stream_load.sh` (`sh -n` OK), `singbox/rulesets.uc`, `singbox/generator.uc`, `nft/apply.uc`, `config/migration.uc`, `config/validator.uc`;
  - LuCI assets `/www/luci-static/resources/view/routex/main.js`, `section.js`, перевод `/usr/lib/lua/luci/i18n/routex.ru.lmo`, ACL `/usr/share/rpcd/acl.d/luci-app-routex.json`;
  - отсутствуют конфликтующие пакеты (`podkop`, `forkop`, `trafira`, `passwall`, `https-dns-proxy`, `nextdns`).
- Выполнены `migration.uc migrate` (`rc=0`), `validator.uc validate-runtime` (`rc=0`), генерация конфига из установленного `/usr/lib/routex` и реальный `sing-box check -c` -> **PASS**.

### 4.2. Удаление (`opkg remove`)
- `opkg remove luci-i18n-routex-ru luci-app-routex routex` -> **PASS**.
- Удалены `custom_rulesets.uc`, `stream_load.sh`, `/etc/init.d/routex`, ACL и LuCI assets; изменённый conffile `/etc/config/routex` корректно сохранён (`Not deleting modified conffile /etc/config/routex`).

### 4.3. Обновление (`3.2.16 -> 3.2.22`)
- Установлены `3.2.16` IPK, записан пользовательский `/etc/config/routex` (с `my-user-domain.example`, `https://example.org/user-custom.srs`, `russia_inside`, `legiz_ru_bundle`, `legiz_no_russia_hosts`, `legiz_rknasnblock`).
- Выполнено реальное обновление `opkg install ..._3.2.22.ipk`:
  - `Upgrading routex on root from 3.2.16 to 3.2.22...`
  - `Upgrading luci-app-routex on root from 3.2.16 to 3.2.22...`
  - `Upgrading luci-i18n-routex-ru on root from 3.2.16 to 3.2.22...`
  - `resolve_conffiles`: пользовательский `/etc/config/routex` сохранён (новый шаблон положен в `/etc/config/routex-opkg`).
- Проверено:
  - пользовательские `my-user-domain.example` и `https://example.org/user-custom.srs` сохранены;
  - `migration.uc migrate` дедуплицировал `russia_inside` и `legiz_no_russia_hosts` в `community_lists_disabled` без удаления из UCI;
  - `validator.uc` и реальный `sing-box check -c` после обновления -> **PASS** (`bad_dns=0`).

---

## 5. Известные ограничения

- В минимальном OpenWrt 24.10.6 rootfs отсутствуют kernel-модули (`kmod-inet-diag`, `kmod-netlink-diag`, `kmod-tun`, `kmod-nft-tproxy`) и `procd`/`ubusd`, поэтому `opkg` при свежей установке запускался с `--force-depends`, а в тесте обновления 8 runtime/kmod-зависимостей были зарегистрированы в локальном `/usr/lib/opkg/status` временного rootfs.
- По этой же причине живой запуск демона через `procd` и загрузка правил в kernel `nft_tables` в WSL2 не выполняются и проверяются на целевом OpenWrt-роутере или в GitHub Actions.
