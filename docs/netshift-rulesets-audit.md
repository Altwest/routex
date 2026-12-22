# Аудит окружения, `legiz` и custom rule-sets: Netshift 0.9.17 vs RouteX

Дата проверки: 2026-12-20  
Репозиторий RouteX: `master` @ `ca4fc61` (последний релиз `3.2.21` / `2f3819e`)  
Эталонный checkout Netshift: тег `0.9.17`, commit `ff76a7b314f47381bcf309ae24b99bb7a000ec51` (`2026-12-20 14:30:36 +0300`, `chore: bump version to 0.9.17`)  
Временный checkout Netshift: `/tmp/netshift-0.9.17` (в WSL `Ubuntu-24.04`; на Windows прямой checkout невозможен из-за файлов `*:Zone.Identifier` с двоеточием в репозитории Netshift).  
Лицензии: RouteX — `GPL-2.0-or-later`, Netshift — `GPL-2.0` (`LICENSE` в корне Netshift).

---

## 1. Проверка локального окружения и установленных инструментов

### 1.1. Хост (Windows)

| Инструмент / параметр | Версия / значение | Путь |
| --- | --- | --- |
| ОС / архитектура | Microsoft Windows NT 10.0.19044.0 (`AMD64`) | — |
| Shell | Windows PowerShell `5.1.19041.1320`, Git Bash (`bash`, `sh`) | `C:\Users\ПК\AppData\Local\Programs\Git\usr\bin\bash.exe` |
| `git` | `2.56.1.windows.1` | `C:\Users\ПК\AppData\Local\Programs\Git\cmd\git.exe` |
| `node` | `v26.13.1` | `C:\Program Files\nodejs\node.exe` |
| `npm` | `11.20.0` | `C:\Program Files\nodejs\npm.ps1` |
| `shellcheck` | `0.10.0` | `C:\Users\ПК\.local\bin\shellcheck.exe` |
| `jq` | `1.7.1` | `C:\Users\ПК\.local\bin\jq.exe` |
| `busybox` | локальный бинарник | `C:\Users\ПК\.local\bin\busybox.exe` |
| `curl` | `7.55.1` (WinSSL) | `C:\Windows\System32\curl.exe` |
| `tar` | `bsdtar 3.3.2` | `C:\Windows\System32\tar.exe` |
| `wsl` | WSL 2 (`Ubuntu-24.04`) | `C:\Windows\System32\wsl.exe` |

Проверка фронтенд-бандла LuCI на хосте:
- `node scripts/build-luci-main.mjs --check` -> `OK` (`395992` bytes, `sha256=01c611b63955f66b4ad5a8f4f1b739270891066d25f938caa011b57684a9d87f`).

### 1.2. WSL 2 (`Ubuntu-24.04`, Linux `x86_64`)

| Инструмент / параметр | Версия / значение | Путь |
| --- | --- | --- |
| ОС / ядро | `Linux 5.10.16.3-microsoft-standard-WSL2 x86_64` | WSL `Ubuntu-24.04` |
| Shell | GNU `bash 5.2.21(1)-release`, `dash` | `/usr/bin/bash`, `/usr/bin/dash` |
| `git` | `2.43.0` | `/usr/bin/git` |
| `make` | `GNU Make 4.3` | `/usr/bin/make` |
| `gcc` | `13.3.0` | `/usr/bin/gcc` |
| `shellcheck` | `0.9.0` | `/usr/bin/shellcheck` |
| `jq` | `1.7` | `/usr/bin/jq` |
| `python3` | `3.12.3` | `/usr/bin/python3` |
| `msgfmt` | `GNU gettext-tools 0.21` | `/usr/bin/msgfmt` |
| `curl` / `tar` / `gzip` / `zstd` | `curl 8.5.0`, `tar 1.35`, `gzip 1.12`, `zstd` | `/usr/bin/*` |
| `docker` (CLI) | `29.1.3` (демон не запущен: `/var/run/docker.sock` отсутствует) | `/usr/bin/docker` |
| OpenWrt SDK (IPK) | `openwrt-sdk-24.10.6-x86-64_gcc-13.3.0_musl.Linux-x86_64` | `/root/.cache/routex/openwrt-sdk/extracted/ipk` |
| OpenWrt SDK (APK) | `openwrt-sdk-25.12.3-x86-64_gcc-14.3.0_musl.Linux-x86_64` | `/root/.cache/routex/openwrt-sdk/extracted/apk` |
| OpenWrt rootfs + `ucode` | `OpenWrt 24.10.6 r29141-81be8a8869` (`x86_64`), `/usr/bin/ucode` проверен через `chroot` | `/root/.cache/routex/openwrt-24.10.6-rootfs/usr/bin/ucode` |

### 1.3. Локально установленные недостающие зависимости

В рамках Задачи 1 **дополнительная установка пакетов не потребовалась**: все обязательные инструменты из чеклиста (`git`, `shell`/`dash`, `make`, `shellcheck`, `jq`, `node`/`npm`, `msgfmt`, `ucode` в OpenWrt 24.10.6 rootfs и оба OpenWrt SDK 24.10.6 / 25.12.3) уже присутствуют локально.

Отсутствующие / неактивные опциональные компоненты (зафиксированы для следующих задач):
- `sing-box` не установлен локально ни на Windows, ни в WSL (нужен только для локального `sing-box check` / `sing-box rule-set compile|decompile|match` вне роутера). При необходимости может быть установлен локально в `~/.local/bin/sing-box` из официального релиза `SagerNet/sing-box` без изменения системных настроек.
- `dockerd` не запущен в WSL (`/var/run/docker.sock` отсутствует); runtime-тесты `ucode` и `busybox ash` при этом могут выполняться через уже кэшированный `chroot /root/.cache/routex/openwrt-24.10.6-rootfs`.
- Linux-бинарник `node` отсутствует в WSL (используется Windows `C:\Program Files\nodejs\node.exe` v26.13.1).

---

## 2. Commit Netshift `0.9.17`

- Репозиторий: `https://github.com/yandexru45/netshift.git`
- Тег: `0.9.17`
- Commit SHA: `ff76a7b314f47381bcf309ae24b99bb7a000ec51`
- Дата: `2026-12-20 14:30:36 +0300`
- Сообщение: `chore: bump version to 0.9.17`

---

## 3. Карта файлов: Netshift `0.9.17` и RouteX (`3.2.21`)

### 3.1. Файлы Netshift `0.9.17`, отвечающие за `legiz`, community lists и custom rule-sets

| Файл в Netshift (`0.9.17`) | Назначение |
| --- | --- |
| `netshift/files/usr/lib/constants.sh` | `LEGIZ_BASE_URL`, `SUBNETS_LEGIZ_RKNASNBLOCK`, `SUBNETS_LEGIZ_DISCORD_VOICE`, `COMMUNITY_SERVICES` (включая 4 списка `legiz_*`), `DOMAIN_REGEX_MAX_DROPPED=20`, `TMP_RULESET_FOLDER` |
| `netshift/files/usr/lib/rulesets.sh` | `get_ruleset_tag`, `create_source_rule_set`, `patch_source_ruleset_rules`, бисекция `validate_domain_regex_file` / `_domain_regex_bisect`, `custom_ruleset_url_is_valid`, `custom_ruleset_url_is_github`, `custom_ruleset_url_extension`, `custom_ruleset_parse_plain_to_json` (awk+jq, защита от HTML, поддержка `full:`/`domain:`/`keyword:`/`regex:`/`regexp:` + IPv4/IPv6 CIDR), `custom_ruleset_convert_raw_to_json` (`.srs`/`.json`/magic `SRS`/plain), `custom_ruleset_sanitize_domain_regexes`, `custom_ruleset_validate_source_json` (`sing-box rule-set match`), `custom_ruleset_extract_split` (разделение на чистые domain-правила и subnet-правила + CIDR для nft), `custom_ruleset_write_merged_json` (атомарный `mv`) |
| `netshift/files/usr/bin/netshift` | `get_community_list_srs_url` (маппинг `legiz_*` -> `.srs`), `community_list_is_subnets_only` (`legiz_rknasnblock`, `legiz_discord_voice`), `configure_community_list_handler` (пропуск subnet-only в DNS-секциях), `import_subnets_from_remote_json_file` для `legiz_rknasnblock` / `legiz_discord_voice`, `_import_custom_ruleset_url_handler` и `import_custom_rulesets` (поддержка `non_github_only`, сохранение предыдущих файлов при ошибке, загрузка в nft), подключение `custom` domains/subnets в конфиг секции и cron |
| `netshift/files/etc/config/netshift` | Примеры опций `custom_rulesets_enabled`, `list custom_rulesets`, `list community_lists` |
| `fe-app-netshift/src/constants.ts` | `REGIONAL_OPTIONS` (`legiz_ru_bundle`), `ALLOWED_WITH_RUSSIA_INSIDE`, `ALLOWED_WITH_LEGIZ_RU_BUNDLE`, `DOMAIN_LIST_OPTIONS` (метки `Legiz RU Bundle`, `Legiz RKN ASN Block`, `Legiz No Russia Hosts`, `Legiz Discord Voice`) |
| `fe-app-netshift/src/helpers/tests/communityLists.test.ts` | Юнит-тесты регистрации и совместимости `legiz_*` в UI |
| `fe-app-netshift/src/helpers/tests/sectionSummary.test.ts` | Тесты сводки секции с `custom_rulesets` |
| `fe-app-netshift/src/validators/tests/validateUrl.test.js` | Тесты валидации URL для `.srs` / jsDelivr / GitHub |
| `luci-app-netshift/po/ru/netshift.po` | Русские переводы UI для custom rule-sets и списков |

### 3.2. Соответствующие файлы RouteX (`3.2.21`)

| Файл в RouteX | Текущая роль |
| --- | --- |
| `routex/files/usr/lib/routex/core/constants.uc` | `GITHUB_RAW_URL`, `SRS_MAIN_URL`, `SRS_ADS_HAGEZI_PRO_URL`, `SRS_SUPERCELL_URL`, `SUBNETS_*`, `COMMUNITY_SERVICES` (27 сервисов, без `legiz_*`) |
| `routex/files/usr/lib/routex/singbox/rulesets.uc` | Реестр `COMMUNITY_SERVICES`, `COMMUNITY_MIXED_SERVICES`, `is_community`, `community_kind` (`mixed` / `domains`), `community_url`, `hash12`, `file_extension`, `kind_from_reference_hint` (эвристика по URL), `remote_format` |
| `routex/files/usr/lib/routex/routing/community.uc` | `BUILTIN_SUBNET_URLS` (10 сервисов из `itdoginfo/allow-domains`, plain `.lst` IPv4/IPv6), `entries`, атомарный `publish` в JSON v3 + plain |
| `routex/files/usr/lib/routex/routing/rulesets.uc` | `create_source`, `patch_source_values`, `import_plain_list` (только `domain_suffix` или `ip_cidr`, без префиксов), `extract_ip_cidr`, `extract_ip_cidr_nft_elements` (с поддержкой портов/диапазонов и бюджета nft-транзакции), `has_domain_matchers`, `has_rules` |
| `routex/files/usr/lib/routex/routing/list_download.uc` | Потоковая загрузка с жёстким лимитом размера (независимо от заголовков/версии `curl`) |
| `routex/files/usr/lib/routex/singbox/ruleset_cache.uc` | Стартовый кэш remote rule-sets (`/etc/routex/ruleset-cache`), лимиты `MAX_FILE=4MiB`, `MAX_TOTAL=8MiB`, валидация через `sing-box`/`tachyon-core rule-set compile|decompile`, атомарный staging с `.cache.lock`, `initial_path` для sing-box 1.14+ |
| `routex/files/usr/lib/routex/singbox/ruleset_bootstrap.uc` | Предзагрузка недостающих remote rule-sets до запуска основного ядра с изолированным bootstrap-процессом и бюджетом времени |
| `routex/files/usr/lib/routex/singbox/generator.uc` | `ensure_community_ruleset`, `ensure_custom_ruleset` (`rule_set` / `rule_set_with_subnets`), `add_community_subnet_rulesets`, `add_domain_ip_list_ruleset`, `dns_ruleset_needs_response` + `add_section_ruleset_dns_rules` (разделение query/response для sing-box 1.14+), `add_dns_action_rules_for_section`, `add_combined_route_for_section` |
| `routex/files/usr/lib/routex/singbox/route.uc` | Общие правила маршрутизации и `resolve_rule_for_section` |
| `routex/files/usr/lib/routex/components/updates.uc` | Обновление `community_lists` подсетей, `import_rule_sets_with_subnets_from_rule` (`import_custom_ruleset_subnets_from_local`/`remote`), `rebuild_domain_ip_lists_from_rule` (атомарный staging + rollback), `import_domains_from_remote_domain_lists`, `import_subnets_from_remote_subnet_lists` |
| `routex/files/usr/lib/routex/config/rule.uc` | `prefixed_domain_kind_value` (`full:`, `keyword:`, `regex:` для inline-полей), `community_subnet_lists`, `has_community_subnet_list`, `filter_community_subnet_lists_value` |
| `routex/files/usr/lib/routex/config/connections.uc` | Чтение UCI-списков `community_lists`, `rule_sets`, `rule_sets_with_subnets` |
| `routex/files/usr/lib/routex/config/validator.uc` | `validate_service_value`, `validate_ruleset_reference_value`, `validate_plain_domain_ip_list_reference_value`, `validate_common_rule_references`, `validate_dns_action` |
| `routex/files/usr/lib/routex/nft/apply.uc` | Добавление подсетей и `ip . port` в nftables (`RouteXTable`), расчёт сигнатур и транзакционный apply |
| `routex/files/usr/lib/routex/service/state.uc` | Расчёт сигнатур (`rule_has_list_update_source`, `rule_has_nft_list_update_source`) для определения необходимости обновления списков и nft |
| `luci-app-routex/src/main.js` -> `luci-app-routex/htdocs/luci-static/resources/view/routex/main.js` | Справочник `Pd` (built-in community lists), общие утилиты; собирается через `node scripts/build-luci-main.mjs` |
| `luci-app-routex/htdocs/luci-static/resources/view/routex/section.js` | UI-поля секции: `community_lists`, `rule_set` (`SettingsDynamicList` с модалкой `rule_set_with_subnets`), `_dns_rule_set`, `domain_ip_lists`, `_dns_domain_ip_lists` |
| `luci-app-routex/po/ru/routex.po` | Русский каталог переводов LuCI |
| `tests/test_openwrt_runtime.sh` | Интеграционные/runtime-тесты `ucode` для OpenWrt |

---

## 4. Список отсутствующих возможностей (пробелы RouteX относительно Netshift `0.9.17`)

### 4.1. Встроенные списки `legiz` (`legiz-ru/sb-rule-sets`)

1. **Отсутствуют все 4 встроенных списка `legiz_*`**:
   - `legiz_ru_bundle` (`ru-bundle.srs`, доменный/региональный бандл)
   - `legiz_rknasnblock` (`rknasnblock.srs` + `rknasnblock.json`, subnet-only)
   - `legiz_no_russia_hosts` (`no-russia-hosts.srs`, доменный список)
   - `legiz_discord_voice` (`discord-voice-ip-list.srs` + `discord-voice-ip-list.json`, subnet-only)
2. **Нет категории `subnets`-only среди `community_lists`**:
   - Сейчас `singbox/rulesets.uc` различает только `"domains"` и `"mixed"`.
   - `singbox/generator.uc` (`add_dns_action_rules_for_section` и `add_combined_route_for_section`) добавляет любой `community_lists` в `dns.rules`. Для `legiz_rknasnblock` и `legiz_discord_voice` (содержат только `ip_cidr`) нужен явный пропуск в DNS-секциях (`action == "dns"`) и исключение из `dns_rule_set_tags`.
3. **Нет поддержки JSON-источников подсетей в `routing/community.uc`**:
   - Сейчас `routing/community.uc` (`publish()`) парсит только plain-text `.lst` через `rule.text_list_values()`.
   - `legiz_rknasnblock` и `legiz_discord_voice` публикуются как sing-box JSON (`rknasnblock.json`, `discord-voice-ip-list.json`), поэтому требуется разбор JSON-формата (`rules[].ip_cidr`) с сохранением атомарной публикации и слияния с предыдущим поколением (либо декомпиляция `.srs` / чтение `.json` через существующий `routing/rulesets.uc`).
4. **Отсутствуют UI-метки и правила совместимости `legiz_*` в LuCI**:
   - Нет записей `legiz_*` в `luci-app-routex/src/main.js` (`Pd`) и переводов/описаний.
   - Нет защиты/подсказки от дублирования `legiz_ru_bundle` с `legiz_no_russia_hosts` (и `russia_inside`), как в `ALLOWED_WITH_LEGIZ_RU_BUNDLE` / `REGIONAL_OPTIONS` в Netshift.

### 4.2. Custom rule-set (пользовательские списки и rule-set URL)

RouteX уже имеет `rule_set`, `rule_set_with_subnets`, `domain_ip_lists`, `ruleset_cache.uc` и `ruleset_bootstrap.uc`, но отсутствуют следующие возможности из Netshift `0.9.17`:

1. **Автоопределение формата по содержимому (magic `SRS` / JSON / plain-text) в едином пайплайне**:
   - RouteX требует строго `.srs`/`.json` в `rule_set` и отдельного поля `domain_ip_lists` для plain-text `.lst`. URL без расширения (или редирект/прокси-URL без суффикса) в `rule_set` по умолчанию трактуется как `binary` без проверки magic-байтов `SRS` и без fallback на JSON/plain-text.
2. **Точное разделение (split) смешанного custom rule-set на `domains` и `subnets` вместо эвристики по имени URL**:
   - В RouteX `singbox/rulesets.uc` определяет `kind` по подстрокам в URL (`geosite`, `geoip`, `domain`, `subnet`, `cidr`), что ошибается на произвольных URL (например `ru-bundle.srs`, `custom-list.json`, `rknasnblock.srs`).
   - В Netshift `custom_ruleset_extract_split()` физически раскладывает содержимое на два локальных source-файла: чистый доменный (безопасный для `dns.rules` на sing-box 1.14+) и чистый подсетевой (только для `route.rules` и nftables), отфильтровывая `invert`, non-OR `logical`, `process_*`, `package_name`, `source_*`.
3. **Санитизация и валидация `domain_regex` бисекцией + проверка итогового source JSON через ядро**:
   - В RouteX нет отбраковки отдельных битых `domain_regex` через бисекцию (`sing-box rule-set match`), из-за чего один невалидный regex во внешнем списке может сломать загрузку всего rule-set.
4. **Поддержка префиксов `full:`, `domain:`, `keyword:`, `regex:`/`regexp:` в plain-text списках**:
   - `routing/rulesets.uc` (`import_plain_list`) и `components/updates.uc` (`import_domain_ip_list_file_into_rulesets`) сейчас импортируют только `domain_suffix` и `ip_cidr`.
5. **Явная защита от HTML-ответов (HTTP 200) и частичной недоступности GitHub (`non_github_only`)**:
   - Нет раннего отклонения HTML-страниц (`<...`) при парсинге plain-text списков.
   - Нет режима обновления только не-GitHub custom rule-sets с сохранением ранее загруженных GitHub-списков при недоступности GitHub.
6. **Опционально — совместимость UCI-схемы**:
   - В RouteX нет отдельных опций `custom_rulesets_enabled` / `list custom_rulesets` (вместо этого используются `rule_set`, `rule_set_with_subnets` и `domain_ip_lists`). На этапе проектирования (перед реализацией) нужно решить: расширять существующие `rule_set` / `domain_ip_lists` в RouteX (сохраняя текущую UX-модель RouteX без дублирования полей) или добавить отдельный слой `custom_rulesets` с обратимой миграцией.

---

## 5. Рекомендации перед переходом к реализации

1. **Для `legiz` (`Задача 2`)**: интегрировать 4 списка (`legiz_ru_bundle`, `legiz_rknasnblock`, `legiz_no_russia_hosts`, `legiz_discord_voice`) нативно в `core/constants.uc`, `singbox/rulesets.uc`, `routing/community.uc`, `config/rule.uc`, `singbox/generator.uc`, `components/updates.uc`, `luci-app-routex/src/main.js` (+ пересборка `main.js`) и `luci-app-routex/po/ru/routex.po`, добавив явный тип `subnets` в `community_kind()` и поддержку JSON-источников подсетей в `routing/community.uc`.
2. **Для custom rule-set (`Задача 3`)**: сохранить совместимость с существующими `rule_set`, `rule_set_with_subnets`, `domain_ip_lists`, `ruleset_cache.uc` и `ruleset_bootstrap.uc`, перенеся ключевые защитные механизмы Netshift (`split` на `domains`/`subnets`, фильтрация `invert`/non-OR `logical`/`process_*`, поддержка `full:`/`domain:`/`keyword:`/`regex:` в plain-листах, защита от HTML, валидация regex/JSON, `non_github_only`) в нативный `ucode` без добавления зависимости от `jq` на роутере.
3. **Тестирование**: проверить все изменения через `shellcheck`, `node --check`, `node scripts/build-luci-main.mjs --check`, `jq empty`, `msgfmt -c`, а также runtime-тесты `ucode` в `/root/.cache/routex/openwrt-24.10.6-rootfs`.
