# Сводка регрессионных тестов глубокого аудита RouteX `3.2.22` (Задача 8)

**Дата:** `2026-12-21`  
**Логи прогона:** `/opt/routex-3.2.22-deep-audit/logs/final/`

---

## 1. Добавленные регрессионные тесты (Задачи 4–7)

| Файл теста | Покрываемые проблемы | Ключевые сценарии | Результат |
| --- | :---: | --- | :---: |
| `tests/test_b01_b02_regressions.sh` | **B-01, B-02** | `legiz_rknasnblock` / `legiz_discord_voice` в `community_subnet_lists`, `rule_has_nft_list_update_source`, изменение `nft_signature` и `list_signature`, custom domains+subnets split, обновление, сохранение cache при сбое, загрузка IPv4/IPv6 + `RouteXGuard` + rollback, 0 IP-only в `dns.rules` | **PASS** (`06_test_b01_b02.log`) |
| `tests/test_b03_b04_b05_regressions.sh` | **B-03, B-04, B-05** | `port` (`0`, `1`, `65535`, `65536`, `99999`, массивы), `port_range` (валидные и невалидные), `has_dns_matchers()` для `subnets-only`/domain/custom/mixed/empty DNS-секций, отклонение `""`/`unknown`/`../evil`/`main;id` в `reconcile_community_lists` и `switch_regional_community_list` без изменения UCI, все 4 валидных региона | **PASS** (`07_test_b03_b04_b05.log`) |
| `tests/test_b06_b07_b08_regressions.sh` | **B-06, B-07, B-08** | Повреждённый/пустой/отсутствующий кэш `community.publish()`, merge-обновление, ошибки записи и rename, symlink, параллельный `publish`, 0 `.new`/`.tmp.*`, режим `"comma-space"` (пробелы/переносы/комментарии/дубли), `community_url()` → `null` и CLI `exit 1` на неизвестных/инъекционных именах | **PASS** (`08_test_b06_b07_b08.log`) |
| `tests/test_b09_b10_regressions.sh` | **B-09, B-10** | Атомарная публикация пары `(domains, subnets)`, ошибки записи/rename для обоих файлов, rollback пары при сбое `rename` `subnets` (включая отсутствие старых файлов), параллельная публикация, 0 `.tmp.*`/`.bak.*`, `stream_load.sh --flush` на пустом/комментариях/битых IPv4 и IPv6 (сохранение старого set), частичный файл с предупреждением, rollback при ошибке `nft` | **PASS** (`09_test_b09_b10.log`) |

---

## 2. Полная матрица регрессионного прогона (`11/11` наборов + 5 ядер + 2 QEMU VM)

| # | Проверка | Команда | Статус | Лог |
| ---: | --- | --- | :---: | --- |
| 1 | ShellCheck (проектный профиль + `test_b*.sh`) | `shellcheck -s dash ...` | **PASS** | `01_shellcheck.log` |
| 2 | JSON validation | `jq empty` | **PASS** | `02_jq_empty.log` |
| 3 | Локализация PO | `msgfmt -c` | **PASS** | `03_msgfmt_po.log` |
| 4 | LuCI bundle & JS syntax | `build-luci-main.mjs --check`, `node --check` | **PASS** | `04_luci_bundle.log` |
| 5 | ucode syntax (`162` файла) | `ucode -c` | **PASS** | `05_ucode_syntax.log` |
| 6 | Регрессии B-01 / B-02 | `dash tests/test_b01_b02_regressions.sh` | **PASS** | `06_test_b01_b02.log` |
| 7 | Регрессии B-03 / B-04 / B-05 | `dash tests/test_b03_b04_b05_regressions.sh` | **PASS** | `07_test_b03_b04_b05.log` |
| 8 | Регрессии B-06 / B-07 / B-08 | `dash tests/test_b06_b07_b08_regressions.sh` | **PASS** | `08_test_b06_b07_b08.log` |
| 9 | Регрессии B-09 / B-10 | `dash tests/test_b09_b10_regressions.sh` | **PASS** | `09_test_b09_b10.log` |
| 10 | Backend security tests *(без изменений security-кода)* | `dash tests/test_rulesets_security.sh` | **PASS** | `10_test_rulesets_security.log` |
| 11 | End-to-end rulesets | `dash tests/test_rulesets_end_to_end.sh` | **PASS** | `11_test_rulesets_end_to_end.log` |
| 12 | Streaming nftables (57k IPv4 + 5k IPv6) | `dash tests/test_nft_streaming.sh` | **PASS** | `12_test_nft_streaming.log` |
| 13 | Forkop migration | `dash tests/test_forkop_migration.sh` | **PASS** | `13_test_forkop_migration.log` |
| 14 | ACL separation *(без изменений ACL)* | `dash tests/test_acl.sh` | **PASS** | `14_test_acl.log` |
| 15 | LuCI Legiz & regional switch | `node tests/test_luci_legiz.mjs` | **PASS** | `15_test_luci_legiz.log` |
| 16 | LuCI security *(без изменений security-кода)* | `node tests/test_luci_security.mjs` | **PASS** | `16_test_luci_security.log` |
| 17 | Матрица 5 ядер (`stable`, `tiny`, `extended`, `extended-compressed`, `tachyon-core`) | `ROUTEX_CORES_DIR=... dash tests/test_core_compatibility.sh` | **PASS (5/5)** | `17_test_core_compatibility.log` |
| 18 | Реальный `sing-box check -c` (`1.14.10-extended-2.7.6`) | `sing-box check -c ...` | **PASS** | `18_singbox_check.log` |
| 19 | Сборка IPK/APK + `SHA256SUMS` + аудит чистоты + `routex.rusers` | `build.sh 3.2.22`, `sha256sum -c`, `apk adbdump` | **PASS** | `19_build_ipk_apk.log`, `20_sha256_verify.log`, `21_payload_audit.log` |
| 20 | QEMU OpenWrt `24.10.6` (IPK / `opkg` + реальный kernel `nftables` + LuCI + lifecycle) | `run_guest_final.sh opkg` | **PASS** | `22_vm_24.10.6_final.log` |
| 21 | QEMU OpenWrt `25.12.3` (APK / `apk` + реальный kernel `nftables` + LuCI + lifecycle) | `run_guest_final.sh apk` | **PASS** | `22_vm_25.12_final.log` |

---

## 3. Изменённые файлы backend за весь цикл глубокого аудита (Задачи 4–7)

- `routex/files/usr/lib/routex/config/rule.uc` (**B-02, B-05**)
- `routex/files/usr/lib/routex/config/connections.uc` (**B-01, B-04**)
- `routex/files/usr/lib/routex/service/state.uc` (**B-01, B-02**)
- `routex/files/usr/lib/routex/nft/apply.uc` (**B-01**)
- `routex/files/usr/lib/routex/nft/stream_load.sh` (**B-10**)
- `routex/files/usr/lib/routex/components/updates.uc` (**B-01, B-02, B-08**)
- `routex/files/usr/lib/routex/routing/community.uc` (**B-06, B-07**)
- `routex/files/usr/lib/routex/routing/custom_rulesets.uc` (**B-03, B-09**)
- `routex/files/usr/lib/routex/singbox/rulesets.uc` (**B-05, B-08**)

Security-related файлы, ACL, формат UCI и LuCI-логика не изменялись.
