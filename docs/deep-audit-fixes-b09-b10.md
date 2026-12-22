# Исправление функциональных проблем B-09 и B-10 (Задача 7)

**Дата:** `2026-12-21`  
**Область:** **B-09** и **B-10** из [deep-audit-backend-findings.md](deep-audit-backend-findings.md) — закрытие последних двух ошибок глубокого аудита (**все 10 из 10 ошибок B-01–B-10 закрыты**)  
**Логи проверок:** `/opt/routex-3.2.22-deep-audit/logs/fixes-b09-b10/`

---

## 1. Изменённые файлы

| Файл | Проблема | Описание изменения |
| --- | :---: | --- |
| `routex/files/usr/lib/routex/routing/custom_rulesets.uc` | **B-09** | Выделена `stage_atomic_ruleset()` (уникальный `.tmp.<sec>.<nsec>.<seq>`, `O_CREAT\|O_EXCL`, `0600`, symlink protection `fs.lstat()`), добавлена `publish_ruleset_pair()` — двухфазная публикация пары `(domains, subnets)` с предварительной валидацией обоих файлов, резервным копированием существующих (`.bak.*`) и полным откатом при сбое любого `rename`; `import_for_section()` переведён на `publish_ruleset_pair()` |
| `routex/files/usr/lib/routex/nft/stream_load.sh` | **B-10** | Вывод `flush set inet ...` перенесён внутрь однопроходного `awk` и выполняется только при обнаружении первого валидного CIDR (`emit_flush_once()`); при `0` валидных записей с `--flush` (или полностью пустом / комментариях / полностью повреждённом файле) `flush` не выполняется, в stderr выводится ошибка и возвращается ненулевой код (`6` → `5`); при частично повреждённом файле валидные элементы загружаются, а число пропущенных невалидных строк выводится в stderr |
| `tests/test_b09_b10_regressions.sh` | **B-09 / B-10** | Новый регрессионный тест, покрывающий все 11 кейсов B-09 (включая rollback пары, отсутствие старых файлов, symlink, параллельную публикацию) и все 9 кейсов B-10 (пустой файл, комментарии, битые IPv4/IPv6, частичный файл, ошибка `nft` после flush, сохранение старого set) |

---

## 2. Причины ошибок и описание исправлений

- **B-09 (`routing/custom_rulesets.uc`):** ранее `domains_path` и `subnets_path` публиковались двумя независимыми вызовами `write_atomic_ruleset()`, поэтому при ошибке записи или `rename` `subnets_path` уже обновлённый `domains_path` оставался изменённым. Теперь оба файла сначала полностью записываются в уникальные временные файлы и валидируются (`stage_atomic_ruleset()`), для существующих целевых файлов создаются уникальные backup-копии, и при ошибке на любой фазе выполняется полный rollback обоих файлов с удалением всех `.tmp.*` и `.bak.*` файлов.
- **B-10 (`nft/stream_load.sh`):** ранее `flush set inet ...` печатался до запуска `awk`, поэтому при пустом, содержащем только комментарии или полностью повреждённом файле `nft -f -` очищал рабочий set и возвращал `0`. Теперь `flush` откладывается до первого валидного элемента в том же одном проходе `awk`; при отсутствии валидных элементов `flush` не выполняется, существующий set сохраняется, а скрипт возвращает ненулевой код (при этом для вызовов без `--flush` на валидном файле другого семейства сохраняется совместимость с `nft_add_file_chunks_to_family_sets`).

---

## 3. Результаты rollback и всех проверок

### Host-тесты, 5 ядер, `sing-box check` и производительность
| Проверка | Результат | Лог |
| --- | :---: | --- |
| `ucode -c` (все `.uc`) | **PASS** | `01_ucode_syntax.log` |
| `shellcheck -s dash` (`stream_load.sh` + все 4 `test_b*.sh`) | **PASS** | `02_shellcheck.log` |
| `dash tests/test_b09_b10_regressions.sh` | **PASS** | `03_test_b09_b10.log` |
| `dash tests/test_b01_b02_regressions.sh` | **PASS** | `04_test_b01_b02.log` |
| `dash tests/test_b03_b04_b05_regressions.sh` | **PASS** | `05_test_b03_b04_b05.log` |
| `dash tests/test_b06_b07_b08_regressions.sh` | **PASS** | `06_test_b06_b07_b08.log` |
| `dash tests/test_rulesets_security.sh` | **PASS** | `07_test_rulesets_security.log` |
| `dash tests/test_rulesets_end_to_end.sh` | **PASS** | `08_test_rulesets_end_to_end.log` |
| `dash tests/test_nft_streaming.sh` (57 000+ IPv4, 5 000 IPv6, guard, rollback) | **PASS** | `09_test_nft_streaming.log` |
| `dash tests/test_forkop_migration.sh` | **PASS** | `10_test_forkop_migration.log` |
| `node tests/test_luci_legiz.mjs` | **PASS** | `11_test_luci_legiz.log` |
| `node tests/test_luci_security.mjs` | **PASS** | `12_test_luci_security.log` |
| `tests/test_core_compatibility.sh` (все 5 ядер) | **PASS (5/5)** | `13_test_core_compatibility.log` |
| Реальный `sing-box check -c` (`1.14.10-extended-2.7.6`) | **PASS** | `14_singbox_check.log` |
| Производительность `stream_load.sh emit` на **57 000 IPv4 CIDR** (`--flush`) | **`529 ms`** | `15_perf.log` |

### Сборка IPK/APK и проверка на обеих QEMU VM OpenWrt
Собранные пакеты в `/opt/routex-3.2.22-deep-audit/build-b09-b10/src/dist/release/`:
- `routex_3.2.22.ipk` (`650 164` Б, `SHA-256: 64ca93e817818be461cb178a4bccf013080c3ad0d916898e3ce774d539c4d3f3`)
- `routex_3.2.22.apk` (`650 884` Б, `SHA-256: 8a3b88218f347985133f7afae9d6400df888a35ae8f930b8b9d8a3a56b33ef21`)

| Проверка на QEMU VM | OpenWrt `24.10.6` (IPK / `opkg`) | OpenWrt `25.12.3` (APK / `apk`) |
| --- | :---: | :---: |
| Установка + reinstall / replace `3.2.22` + `routexbyedpi` (`uid=32768`, `gid=32768`) | **PASS** | **PASS** |
| **B-09:** rollback пары `(domains, subnets)` при сбое `rename`, 0 `.tmp.*`/`.bak.*` | **PASS** (`GUEST_B09_PAIR_ROLLBACK=PASS`) | **PASS** (`GUEST_B09_PAIR_ROLLBACK=PASS`) |
| **B-10:** реальный kernel `nftables` (`--flush` на пустом/комментариях/битых IPv4 & IPv6 сохраняет set, частичный файл загружает валидные и предупреждает) | **PASS** (`Linux 6.6.127`) | **PASS** (`Linux 6.12.85`) |
| Производительность реальной загрузки **2 000 IPv4 `/32`** в kernel `nftables` (QEMU TCG) | **`2 s`** | **`3 s`** |
| Лог | `17_vm_24.10.6_b09_b10.log` | `17_vm_25.12_b09_b10.log` |

---

## 4. Итоговый статус всех 10 ошибок глубокого аудита

| ID | Проблема | Статус | Регрессионный тест |
| :---: | --- | :---: | --- |
| **B-01** | Custom subnet rulesets → `nftables` и сигнатуры | **Закрыта** (Задача 4) | `tests/test_b01_b02_regressions.sh` |
| **B-02** | Legiz IP-only lists в `community_subnet_lists` и nftables | **Закрыта** (Задача 4) | `tests/test_b01_b02_regressions.sh` |
| **B-03** | Валидация скалярных `port` (`1..65535`) и `port_range` | **Закрыта** (Задача 5) | `tests/test_b03_b04_b05_regressions.sh` |
| **B-04** | `has_dns_matchers()` для DNS-секций с `subnets-only` | **Закрыта** (Задача 5) | `tests/test_b03_b04_b05_regressions.sh` |
| **B-05** | Отклонение невалидного `target_regional` без изменения UCI | **Закрыта** (Задача 5) | `tests/test_b03_b04_b05_regressions.sh` |
| **B-06** | Самовосстановление повреждённого кэша и уникальный staging в `community.uc` | **Закрыта** (Задача 6) | `tests/test_b06_b07_b08_regressions.sh` |
| **B-07** | Замена неподдерживаемого режима `"space"` на `"comma-space"` | **Закрыта** (Задача 6) | `tests/test_b06_b07_b08_regressions.sh` |
| **B-08** | `community_url()` возвращает `null` / ошибку для неизвестного имени | **Закрыта** (Задача 6) | `tests/test_b06_b07_b08_regressions.sh` |
| **B-09** | Атомарная публикация пары `(domains, subnets)` с rollback | **Закрыта** (Задача 7) | `tests/test_b09_b10_regressions.sh` |
| **B-10** | Безопасный `--flush` в `stream_load.sh` при пустых/повреждённых файлах | **Закрыта** (Задача 7) | `tests/test_b09_b10_regressions.sh` |

---

## 5. Подтверждение соблюдения ограничений

- **Security hardening, URL validation, ACL и формат UCI не изменялись** (`test_rulesets_security.sh`, `test_luci_security.mjs`, `test_acl.sh` — **PASS**).
- `git commit`, `git tag`, `git push`, GitHub Release, `routex-test`, `routex-openwrt`, `Ubuntu-24.04-backup.tar` и пользовательский роутер **не затрагивались**.
