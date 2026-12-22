# Исправление функциональных проблем B-03, B-04 и B-05 (Задача 5)

**Дата:** `2026-12-21`  
**Область:** только **B-03**, **B-04** и **B-05** из [deep-audit-backend-findings.md](deep-audit-backend-findings.md)  
**Логи проверок:** `/opt/routex-3.2.22-deep-audit/logs/fixes-b03-b04-b05/`

---

## 1. Изменённые файлы

| Файл | Проблема | Описание изменения |
| --- | :---: | --- |
| `routex/files/usr/lib/routex/routing/custom_rulesets.uc` | **B-03** | В `norm_num_array()` добавлена проверка диапазона `1..65535` для скалярного `int`; добавлена функция `norm_port_range_array()` для валидации формата, порядка (`start <= end`) и диапазона `1..65535` в `port_range` |
| `routex/files/usr/lib/routex/config/connections.uc` | **B-04** | В `has_dns_matchers()` добавлены проверки `has_domain_community_list()` (исключает `is_community_subnets_only`), `has_domain_rule_sets()`, `has_custom_domain_ruleset()` (проверяет непустоту `rules` у материализованного `*-custom-domains-ruleset.json`) и исключение `rule_sets_with_subnets` для `action=dns` |
| `routex/files/usr/lib/routex/singbox/rulesets.uc` | **B-05** | В `reconcile_community_lists()` невалидный или пустой не-`null` `target_regional` возвращает `{ ok: false, error: "invalid_regional_target", message: "...", active: raw_active, disabled: raw_disabled, regional: current_regional }` без сброса активного региона; успешный результат помечается `ok: true` |
| `routex/files/usr/lib/routex/config/rule.uc` | **B-05** | В `switch_regional_community_list()` добавлена валидация `target_regional` до любых изменений UCI — при невалидном target возвращается `{ ok: false, error: "invalid_regional_target", message: "Invalid regional community list target" }`, файл UCI не изменяется |
| `tests/test_b03_b04_b05_regressions.sh` | **B-03/04/05** | Новый регрессионный тест, покрывающий все кейсы B-03, B-04 и B-05 |

---

## 2. Поведение до и после

| Проблема | Поведение до исправления | Поведение после исправления |
| --- | --- | --- |
| **B-03** (`port` и `port_range`) | Скалярные `port: 0`, `port: 65536`, `port: 99999` проходили в `subnet_rules`; `port_range: ["8443:443", "0:443", "1:65536", ":"]` пропускались без проверки | Скалярные и списочные `port` строго ограничены `1..65535`; `port_range` принимает только корректные диапазоны `start:end` (`1..65535`, `start <= end`), остальные отбрасываются |
| **B-04** (`has_dns_matchers()`) | DNS-секция только с `legiz_rknasnblock` / `legiz_discord_voice` возвращала `true`, расходясь с `validator.uc` и `generator.uc` | DNS-секция только с `subnets-only` списками или custom subnet-only ruleset (без domains) возвращает `false`; доменные списки, custom domains и смешанные DNS-секции возвращают `true` |
| **B-05** (невалидный `target_regional`) | `reconcile_community_lists` и `switch_regional_community_list` при `""`, `"unknown_region"`, `"../evil"`, `"main;id"` молча сбрасывали текущий регион и перезаписывали UCI | Возвращается `{ ok: false, error: "invalid_regional_target", message: "..." }`; текущий регион и файл UCI остаются без изменений; повторный выбор и все 4 валидных региона работают штатно |

---

## 3. Результаты проверок

### Host-проверки, 5 ядер и `sing-box check`
| Проверка | Результат | Лог |
| --- | :---: | --- |
| `ucode -c` (все `.uc`) | **PASS** | `01_ucode_syntax.log` |
| `shellcheck -s dash` (`test_b03_b04_b05_regressions.sh`, `test_b01_b02_regressions.sh`) | **PASS** | `02_shellcheck.log` |
| `dash tests/test_b03_b04_b05_regressions.sh` | **PASS** | `03_test_b03_b04_b05.log` |
| `dash tests/test_b01_b02_regressions.sh` | **PASS** | `04_test_b01_b02.log` |
| `dash tests/test_rulesets_security.sh` | **PASS** | `05_test_rulesets_security.log` |
| `dash tests/test_rulesets_end_to_end.sh` | **PASS** | `06_test_rulesets_end_to_end.log` |
| `dash tests/test_forkop_migration.sh` | **PASS** | `07_test_forkop_migration.log` |
| `node tests/test_luci_legiz.mjs` | **PASS** | `08_test_luci_legiz.log` |
| `node tests/test_luci_security.mjs` | **PASS** | `09_test_luci_security.log` |
| `tests/test_core_compatibility.sh` (все 5 ядер) | **PASS (5/5)** | `10_test_core_compatibility.log` |
| Реальный `sing-box check -c` (`1.14.10-extended-2.7.6`) | **PASS** | `11_singbox_check.log` |

### Сборка IPK/APK и проверка на обеих QEMU VM OpenWrt
Собранные пакеты в `/opt/routex-3.2.22-deep-audit/build-b03-b04-b05/src/dist/release/`:
- `routex_3.2.22.ipk` (`649 152` Б, `SHA-256: 4d335323808312975441cef9ea4f9974ab013143bf0ceeb7854ad8767324be54`)
- `routex_3.2.22.apk` (`649 788` Б, `SHA-256: 8dfa54239d5601a69706ec7ea9aea96ebdc78d56b765d39c1fbb57953dd44350`)

| Проверка на QEMU VM | OpenWrt `24.10.6` (IPK / `opkg`) | OpenWrt `25.12.3` (APK / `apk`) |
| --- | :---: | :---: |
| Установка + reinstall / replace `3.2.22` | **PASS** | **PASS** |
| Пользователь `routexbyedpi` (`uid=32768`, `gid=32768`) | **PASS** | **PASS** |
| Регрессии B-03, B-04, B-05 на нативном OpenWrt `ucode` | **PASS** (`GUEST_B03_B04_B05_LOGIC=PASS`) | **PASS** (`GUEST_B03_B04_B05_LOGIC=PASS`) |
| LuCI на `127.0.0.1` (`login` + `main.js`) | **PASS** (`HTTP 403` / `200`) | **PASS** (`HTTP 403` / `200`) |
| Лог | `13_vm_24.10.6_b03_b04_b05.log` | `13_vm_25.12_b03_b04_b05.log` |

---

## 4. Подтверждение соблюдения ограничений

- **B-06–B-10 не изменялись** (`routing/community.uc`, `singbox/rulesets.uc:community_url()`, публикация парных файлов в `custom_rulesets.uc:import_for_section()`, `nft/stream_load.sh` не изменялись).
- **Security hardening, URL validation, ACL и формат UCI не изменялись** (`test_rulesets_security.sh`, `test_luci_security.mjs`, `test_acl.sh` не нарушены).
- `git commit`, `git tag`, `git push`, GitHub Release и изменения в `routex-test`, `routex-openwrt`, `Ubuntu-24.04-backup.tar` и пользовательском роутере **не выполнялись**.
