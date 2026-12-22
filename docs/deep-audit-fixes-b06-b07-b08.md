# Исправление функциональных проблем B-06, B-07 и B-08 (Задача 6)

**Дата:** `2026-12-21`  
**Область:** только **B-06**, **B-07** и **B-08** из [deep-audit-backend-findings.md](deep-audit-backend-findings.md)  
**Логи проверок:** `/opt/routex-3.2.22-deep-audit/logs/fixes-b06-b07-b08/`

---

## 1. Изменённые файлы

| Файл | Проблема | Описание изменения |
| --- | :---: | --- |
| `routex/files/usr/lib/routex/routing/community.uc` | **B-06 / B-07** | Заменён неподдерживаемый режим `"space"` на `"comma-space"` в `rule.text_list_values()`; повреждённый/пустой старый JSON-кэш игнорируется и безопасно пересобирается; staging-файл получил уникальное имя `<path>.tmp.<sec>.<nsec>.<seq>` с `fs.open(..., "wex", 384)` (`O_CREAT\|O_EXCL`, `0600`), проверкой symlink `fs.lstat()` и гарантированным `fs.unlink(staging)` при любой ошибке |
| `routex/files/usr/lib/routex/singbox/rulesets.uc` | **B-08** | В `community_url()` добавлена проверка `if (!is_community(name)) return null;`; в CLI-режиме `community-url` при `null` выводится понятное сообщение `Error: unknown community list: ...` и возвращается `exit(1)` |
| `routex/files/usr/lib/routex/components/updates.uc` | **B-08** | Защитная проверка `srs_url == null \|\| srs_url == ""` перед сетевым вызовом `import_custom_ruleset_subnets_from_remote()` |
| `tests/test_b06_b07_b08_regressions.sh` | **B-06/07/08** | Новый регрессионный тест по всем кейсам B-06, B-07 и B-08 (включая параллельный `publish`) |

---

## 2. Причины ошибок и исправления

- **B-06 (`routing/community.uc:publish`):** ранее `catch (e) { return false; }` навсегда блокировал обновление при повреждённом старом JSON, а статическое имя `entry.path + ".new"` создавало риск гонки при параллельном запуске. Теперь битый/пустой старый кэш безопасно пересобирается, staging-путь уникален (`O_CREAT|O_EXCL`, права `0600`), симлинк на `entry.path` отклоняется, а при ошибке записи или `rename` старый рабочий файл сохраняется и staging удаляется.
- **B-07 (`routing/community.uc:publish`):** ранее передавался неподдерживаемый режим `"space"` в `rule.text_list_values()`, из-за чего несколько CIDR в одной строке через пробел не разделялись. Переведено на штатный `"comma-space"` с сохранением поддержки переносов строк, множественных пробелов, комментариев и дедупликации.
- **B-08 (`singbox/rulesets.uc:community_url`):** ранее для неизвестного имени формировался вымышленный URL `SRS_MAIN_URL + "/" + name + ".srs"`. Теперь возвращается `null` (и `exit 1` с явной ошибкой в CLI), сетевые запросы по несуществующему URL исключены, все валидные и 4 Legiz списка возвращают прежние URL.

---

## 3. Результаты проверок

### Host-тесты, 5 ядер и `sing-box check`
| Проверка | Результат | Лог |
| --- | :---: | --- |
| `ucode -c` (все `.uc`) | **PASS** | `01_ucode_syntax.log` |
| `shellcheck -s dash` (`test_b06_b07_b08`, `test_b01_b02`, `test_b03_b04_b05`) | **PASS** | `02_shellcheck.log` |
| `dash tests/test_b06_b07_b08_regressions.sh` | **PASS** | `03_test_b06_b07_b08.log` |
| `dash tests/test_b01_b02_regressions.sh` | **PASS** | `04_test_b01_b02.log` |
| `dash tests/test_b03_b04_b05_regressions.sh` | **PASS** | `05_test_b03_b04_b05.log` |
| `dash tests/test_rulesets_security.sh` | **PASS** | `06_test_rulesets_security.log` |
| `dash tests/test_rulesets_end_to_end.sh` | **PASS** | `07_test_rulesets_end_to_end.log` |
| `dash tests/test_forkop_migration.sh` | **PASS** | `08_test_forkop_migration.log` |
| `node tests/test_luci_legiz.mjs` | **PASS** | `09_test_luci_legiz.log` |
| `node tests/test_luci_security.mjs` | **PASS** | `10_test_luci_security.log` |
| `tests/test_core_compatibility.sh` (все 5 ядер) | **PASS (5/5)** | `11_test_core_compatibility.log` |
| Реальный `sing-box check -c` (`1.14.10-extended-2.7.6`) | **PASS** | `12_singbox_check.log` |

### Сборка IPK/APK и проверка на обеих QEMU VM OpenWrt
Собранные пакеты в `/opt/routex-3.2.22-deep-audit/build-b06-b07-b08/src/dist/release/`:
- `routex_3.2.22.ipk` (`649 337` Б, `SHA-256: df3d280e479c89727269dc9cb046b645d66db3f57e3353f828db89fe064ba4d6`)
- `routex_3.2.22.apk` (`650 047` Б, `SHA-256: c27139b8b328f20f0f9a36475f9f9cc0c5999f1ab09e6e19077dea1d36845025`)

| Проверка на QEMU VM | OpenWrt `24.10.6` (IPK / `opkg`) | OpenWrt `25.12.3` (APK / `apk`) |
| --- | :---: | :---: |
| Установка + reinstall / replace `3.2.22` + `routexbyedpi` (`uid=32768`, `gid=32768`) | **PASS** | **PASS** |
| Регрессии B-06, B-07, B-08 на нативном OpenWrt `ucode` | **PASS** (`GUEST_B06_B07_B08_LOGIC=PASS`) | **PASS** (`GUEST_B06_B07_B08_LOGIC=PASS`) |
| Реальный kernel `nftables` load из `community.publish()` `normalized_path` | **PASS** (`Linux 6.6.127`) | **PASS** (`Linux 6.12.85`) |
| Лог | `14_vm_24.10.6_b06_b07_b08.log` | `14_vm_25.12_b06_b07_b08.log` |

---

## 4. Подтверждение соблюдения ограничений

- **B-09 и B-10 не изменялись** (`routing/custom_rulesets.uc:import_for_section()` и `nft/stream_load.sh` не затрагивались).
- **Security hardening, ACL и формат UCI не изменялись** (`test_rulesets_security.sh`, `test_luci_security.mjs` — **PASS**).
- `git commit`, `git tag`, `git push`, GitHub Release, `routex-test`, `routex-openwrt`, `Ubuntu-24.04-backup.tar` и пользовательский роутер **не затрагивались**.
