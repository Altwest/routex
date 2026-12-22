# Baseline для глубокого аудита RouteX `3.2.22` (Задача 1)

**Дата фиксации:** `2026-12-21`  
**Рабочий каталог аудита:** `/opt/routex-3.2.22-deep-audit`  
**Распакованный исходник (read-only):** `/opt/routex-3.2.22-deep-audit/source/routex-3.2.22-rc-task7/source`  
**Каталог логов baseline:** `/opt/routex-3.2.22-deep-audit/logs/baseline/`

---

## 1. Проверка RC-архива и состояния Git

- **Архив:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7.tar.gz`
- **SHA-256 (ожидаемый):** `dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a`
- **SHA-256 (фактический):** `dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a` (**MATCH / PASS**)
- **Число записей в архиве:** `348` (полный список сохранён в `/opt/routex-3.2.22-deep-audit/logs/baseline/archive_files.log`)
- **Текущий commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1` (сохранён в `git_commit.log`, `git status --short` сохранён в `git_status.log`)

---

## 2. Версии инструментов и окружений

| Компонент | Версия / Путь / Состояние |
| --- | --- |
| **Ubuntu** | `Ubuntu 24.04 LTS (Noble Numbat)`, `x86_64` |
| **WSL** | WSL 2, ядро `5.10.16.3-microsoft-standard-WSL2` (`wsl_state.log`) |
| **OpenWrt 24.10.6** | QEMU VM `/opt/routex-3.2.22-validation/vm/24.10.6` (`r29141-81be8a8869`, `Linux 6.6.127`, `opkg`), статус: **`stopped`** (не запускалась и не изменялась) |
| **OpenWrt 25.12.3** | QEMU VM `/opt/routex-3.2.22-validation/vm/25.12` (`r32912-6639b15f62`, `Linux 6.12.85`, `apk`), статус: **`stopped`** (не запускалась и не изменялась) |
| **Node.js / npm** | `v22.14.0` / `10.9.2` (`/opt/routex-3.2.22-validation/tools/node/bin/node`) |
| **`ucode`** | `/usr/local/bin/ucode` (обёртка над OpenWrt 24.10.6 rootfs `ucode 2025.07.18~3f64c808-r1` через `ld-musl-x86_64.so.1`) |
| **`sing-box`** | В `PATH` Ubuntu host отсутствует; локально доступен `sing-box 1.14.10-extended-2.7.6` в `/root/.cache/routex/cores-matrix/extended/sing-box` (а также `stable`, `tiny`, `extended-compressed`) |
| **`tachyon-core`** | На Ubuntu host не установлен в `PATH`; musl-бинарник `0.7.7` находится в `/root/.cache/routex/cores-matrix/tachyon-core/tachyon-core` (также установлен в `routex-test` и `routex-openwrt`) |
| **OpenWrt SDK** | `/root/.cache/routex/openwrt-sdk/openwrt-sdk-24.10.6-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst` и `openwrt-sdk-25.12.3-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst` (распакованы в `extracted/ipk` и `extracted/apk`) |
| **QEMU** | `QEMU emulator version 8.2.2 (Debian 1:8.2.2+ds-0ubuntu1.20)` |
| **`nftables`** | На Ubuntu host (`WSL2 5.10.16`) не установлен; реальный kernel `nftables` доступен внутри обеих OpenWrt QEMU VM |
| **`shellcheck`** | `0.9.0` |
| **`jq`** | `1.7` |
| **`msgfmt`** | `GNU gettext-tools 0.21` |

### Состояние WSL-дистрибутивов и VM (read-only)
- `Ubuntu-24.04` (default, WSL 2): использовался только для распаковки и прогона проверок внутри `/opt/routex-3.2.22-deep-audit`
- `routex-test` (WSL 2): `Running` — не изменялся
- `routex-openwrt` (WSL 2): `Running` — не изменялся
- QEMU VM `24.10.6` и `25.12.3`: `stopped` — диски не изменялись

---

## 3. Результаты baseline-прогона (без изменений кода)

| # | Проверка | Exit code | Статус | Лог |
| ---: | --- | ---: | :---: | --- |
| 1 | `shellcheck` (проектный профиль `CONTRIBUTING.md`) | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/01_shellcheck_project.log` |
| 2 | `jq empty` (все `.json`) | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/02_jq_empty.log` |
| 3 | `msgfmt -c luci-app-routex/po/ru/routex.po` | `0` | **PASS** *(3 header warnings)* | `/opt/routex-3.2.22-deep-audit/logs/baseline/03_msgfmt_po.log` |
| 4 | `node --check` (все `.js`/`.mjs` в `luci-app-routex`) | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/04_node_check_js.log` |
| 5 | `node scripts/build-luci-main.mjs --check` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/05_luci_bundle_check.log` |
| 6 | `ucode -c` (все `.uc` в `routex`) | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/06_ucode_syntax.log` |
| 7 | `node tests/test_luci_legiz.mjs` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/07_test_luci_legiz.log` |
| 8 | `node tests/test_luci_security.mjs` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/08_test_luci_security.log` |
| 9 | `dash tests/test_acl.sh` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/09_test_acl.log` |
| 10 | `dash tests/test_nft_streaming.sh` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/10_test_nft_streaming.log` |
| 11 | `dash tests/test_rulesets_security.sh` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/11_test_rulesets_security.log` |
| 12 | `dash tests/test_rulesets_end_to_end.sh` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/12_test_rulesets_end_to_end.log` |
| 13 | `dash tests/test_forkop_migration.sh` | `0` | **PASS** | `/opt/routex-3.2.22-deep-audit/logs/baseline/13_test_forkop_migration.log` |
| 14 | `dash tests/test_core_compatibility.sh` (на Ubuntu host без `CORES_DIR`) | `1` | **FAIL (env path)** | `/opt/routex-3.2.22-deep-audit/logs/baseline/14_test_core_compatibility.log` |

---

## 4. Найденные ошибки / расхождения до начала аудита (не исправлялись)

1. **`tests/test_core_compatibility.sh` (`EXIT=1` на `Ubuntu-24.04` host):**
   - По умолчанию скрипт ищет 5 бинарников ядер в `/opt/routex-test/cores/{stable,tiny,extended,extended-compressed,tachyon-core}` (путь из WSL-стенда `routex-test`). В `Ubuntu-24.04` этот каталог отсутствует, поэтому все 5 ядер получили `SKIP` и итоговый код `1` (`SOME_CORES_FAILED=CHECK_MATRIX`).
   - Кроме того, бинарник `/root/.cache/routex/cores-matrix/tachyon-core/tachyon-core` собран под OpenWrt/musl (на glibc Ubuntu требует запуска в OpenWrt rootfs/VM).
2. **`msgfmt -c` (`EXIT=0`, 3 предупреждения):**
   - Предупреждения заголовка PO (`PO-Revision-Date`, `Last-Translator`, `Language-Team`), ошибок синтаксиса нет.
3. **`sing-box` и `nft` отсутствуют в системном `PATH` `Ubuntu-24.04`:**
   - На хосте `Ubuntu-24.04` отсутствуют `sing-box` и `nft` в системном `PATH` (используются локальные бинарники из кэша и kernel `nftables` внутри QEMU VM).

---

## 5. Сохранённые артефакты baseline

Все файлы в `/opt/routex-3.2.22-deep-audit/logs/baseline/`:
- `archive_sha256.log`, `archive_files.log`
- `git_commit.log`, `git_status.log`, `wsl_state.log`
- `versions.log`, `summary.log`
- `01_shellcheck_project.log` .. `14_test_core_compatibility.log`

Ограничения соблюдены: исходный код, security-код, пакеты, QEMU-диски, `routex-test`, `routex-openwrt` и `Ubuntu-24.04-backup.tar` не изменялись; `git commit`, `tag`, `push` и release не выполнялись.
