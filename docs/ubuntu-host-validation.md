# Host-проверки исходников RouteX 3.2.22 на `Ubuntu-24.04` (Задача 2)

## 1. Условия выполнения

- **Рабочий каталог исходников (из распакованного RC-архива):** `/opt/routex-3.2.22-validation/source/routex-3.2.22-rc/source`
- **Каталог логов:** `/opt/routex-3.2.22-validation/logs/host/`
- **Версии инструментов на `Ubuntu 24.04 LTS` (`amd64`):**
  - `bash 5.2.21`, `dash` (POSIX), `shellcheck 0.9.0`, `jq 1.7`, `msgfmt 0.21`, `node v18.19.1` (Ubuntu apt)
  - `ucode`: отсутствует на Ubuntu host (устанавливается только в OpenWrt runtime/rootfs)
- **Ограничения соблюдены:** исходники не изменялись, IPK/APK не собирались, QEMU и OpenWrt не запускались, `routex-test`/`routex-openwrt`/`Ubuntu-24.04-backup.tar` не затрагивались.

---

## 2. Сводная таблица результатов и exit codes

| # | Проверка | Команда | Exit code | Статус | Лог |
| --- | --- | --- | ---: | :---: | --- |
| 1a | ShellCheck (все `.sh` + `init.d` в режиме `-s dash`) | `find . -type f \( -name '*.sh' -o -path '*/init.d/*' \) -print0 \| xargs -0 shellcheck -s dash` | `123` | **FAIL (ожидаемо для `build.sh` и `init.d`)** | `/opt/routex-3.2.22-validation/logs/host/01a_shellcheck_all_dash.log` |
| 1b | ShellCheck (проектный профиль CI / `CONTRIBUTING.md`) | `shellcheck -s dash install.sh ... tests/*.sh`, `shellcheck build.sh`, `shellcheck -s dash -e SC1091,... routex/files/etc/init.d/routex` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/01b_shellcheck_project.log` |
| 2 | JSON validation | `find . -type f -name '*.json' -print0 \| xargs -0 -n1 jq empty` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/02_jq_json.log` |
| 3 | Локализация PO | `msgfmt -c -o /dev/null luci-app-routex/po/ru/routex.po` | `0` | **PASS** *(3 header warnings)* | `/opt/routex-3.2.22-validation/logs/host/03_msgfmt_po.log` |
| 4a | LuCI main bundle check | `node scripts/build-luci-main.mjs --check` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/04a_luci_bundle_check.log` |
| 4b | JS syntax check | `find luci-app-routex -type f \( -name '*.js' -o -name '*.mjs' \) -print0 \| xargs -0 -n1 node --check` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/04b_js_syntax.log` |
| 5 | `ucode` syntax check (Ubuntu host) | `find routex -type f -name '*.uc' -print0 \| xargs -0 -n1 ucode -c` | `127` | **BLOCKED (нет `ucode` в Ubuntu)** | `/opt/routex-3.2.22-validation/logs/host/05_ucode_syntax.log` |
| 6 | LuCI Legiz tests | `node tests/test_luci_legiz.mjs` | `1` | **FAIL (Node v18.19.1)** | `/opt/routex-3.2.22-validation/logs/host/06_test_luci_legiz.log` |
| 7 | LuCI security tests | `node tests/test_luci_security.mjs` | `1` | **FAIL (Node v18.19.1)** | `/opt/routex-3.2.22-validation/logs/host/07_test_luci_security.log` |
| 8 | ACL separation test | `dash tests/test_acl.sh` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/08_test_acl.log` |
| 9 | Streaming nftables test | `dash tests/test_nft_streaming.sh` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/09_test_nft_streaming.log` |
| 10 | Rulesets security test (Ubuntu host) | `dash tests/test_rulesets_security.sh` | `1` | **BLOCKED (нет `ucode` в Ubuntu)** | `/opt/routex-3.2.22-validation/logs/host/10_test_rulesets_security.log` |
| 11 | Rulesets end-to-end test (Ubuntu host) | `dash tests/test_rulesets_end_to_end.sh` | `127` | **BLOCKED (нет `ucode` в Ubuntu)** | `/opt/routex-3.2.22-validation/logs/host/11_test_rulesets_end_to_end.log` |
| 12 | Forkop migration test (Ubuntu host) | `dash tests/test_forkop_migration.sh` | `1` | **BLOCKED (нет `ucode` в Ubuntu)** | `/opt/routex-3.2.22-validation/logs/host/12_test_forkop_migration.log` |

---

## 3. Полный список ошибок и разбор причин

1. **`01a_shellcheck_all_dash` (exit code `123`):**
   - `build.sh` имеет shebang `#!/usr/bin/env bash` и использует bash-конструкции (`BASH_SOURCE[0]`, `[[ ]]`, `(( ))`), поэтому при принудительном `-s dash` выдает `SC3028`/`SC3054`/`SC3010`/`SC3006`.
   - `routex/files/etc/init.d/routex` — скрипт OpenWrt `rc.common`, требующий проектного списка исключений `-e SC1091,SC2034,SC2086,SC2097,SC2098,SC2154,SC3043`.
   - При запуске по проектному профилю CI (`01b_shellcheck_project`) — **`exit code 0` (PASS)**.
2. **`06_test_luci_legiz` и `07_test_luci_security` (exit code `1` на `Node.js v18.19.1`):**
   - Ошибка в обоих тестах на строке 7:
     `TypeError [ERR_INVALID_ARG_TYPE]: The "paths[0]" argument must be of type string. Received undefined` (`path.resolve(import.meta.dirname, ...)`).
   - **Причина:** `import.meta.dirname` появился в **Node.js `20.11+`**, а в стандартном репозитории `Ubuntu 24.04` установлен `Node.js v18.19.1` (на Windows `Node v26.13.1` и в GitHub Actions `Node 20` оба теста проходят с `exit code 0`).
   - **Рекомендация (без изменения исходников на этом этапе):** либо использовать в тестах совместимый с Node 18 `path.dirname(fileURLToPath(import.meta.url))`, либо обновить Node.js в Ubuntu-24.04 до 20+/22+.
3. **`05_ucode_syntax` (`127`), `10_test_rulesets_security` (`1`), `11_test_rulesets_end_to_end` (`127`), `12_test_forkop_migration` (`1`):**
   - `ucode: No such file or directory` / `ucode: not found` — `ucode` отсутствует в стандартном `Ubuntu 24.04` и выполняется внутри OpenWrt rootfs/VM (на следующем этапе валидации).
4. **`03_msgfmt_po` (exit code `0`):**
   - 3 некритичных предупреждения заголовка PO (`PO-Revision-Date`, `Last-Translator`, `Language-Team` missing), ошибок синтаксиса/дублей нет.

---

## 4. Задача 3 — подготовка недостающих host-инструментов и повторный прогон

### Установленные / настроенные инструменты (без изменения исходников)
- **Node.js:** `v22.14.0` (`npm 10.9.2`), установлен локально в `/opt/routex-3.2.22-validation/tools/node/bin/node` (`import.meta.dirname` работает).
- **`ucode`:** обёртка `/usr/local/bin/ucode` поверх нативного бинарника OpenWrt 24.10.6 rootfs (`/root/.cache/routex/openwrt-24.10.6-rootfs/usr/bin/ucode`, версия пакета `2025.07.18~3f64c808-r1`, с загрузкой `fs.so` и `uci.so` через `ld-musl-x86_64.so.1`; на роутер не устанавливался).

### Результаты повторных проверок (логи в `/opt/routex-3.2.22-validation/logs/host/task3/`)

| # | Проверка | Exit code | Статус | Лог |
| --- | --- | ---: | :---: | --- |
| 1 | `node tests/test_luci_legiz.mjs` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/01_test_luci_legiz.log` |
| 2 | `node tests/test_luci_security.mjs` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/02_test_luci_security.log` |
| 3 | `ucode -c` по всем `.uc` (`162` файла) | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/03_ucode_syntax.log` |
| 4 | `dash tests/test_rulesets_security.sh` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/04_test_rulesets_security.log` |
| 5 | `dash tests/test_rulesets_end_to_end.sh` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/05_test_rulesets_end_to_end.log` |
| 6 | `dash tests/test_forkop_migration.sh` | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/06_test_forkop_migration.log` |
| 7 | ShellCheck (проектный профиль из `CONTRIBUTING.md`) | `0` | **PASS** | `/opt/routex-3.2.22-validation/logs/host/task3/07_shellcheck_project.log` |

### Устранённые ошибки и оставшиеся предупреждения
- **Устранены полностью (все 6 ранее падавших проверок теперь `PASS`):**
  - `test_luci_legiz.mjs` и `test_luci_security.mjs` — устранено установкой `Node.js v22.14.0`.
  - `ucode -c`, `test_rulesets_security.sh`, `test_rulesets_end_to_end.sh`, `test_forkop_migration.sh` — устранено подключением `ucode` (`2025.07.18~3f64c808-r1`) из OpenWrt 24.10.6 rootfs.
- **Оставшиеся некритичные предупреждения / известные ограничения:**
  - `msgfmt -c`: 3 предупреждения заголовка PO (`PO-Revision-Date`, `Last-Translator`, `Language-Team`), ошибок нет.
  - Общий запуск `shellcheck -s dash` по `build.sh` (`bash`) и `init.d/routex` (OpenWrt `rc.common`) остаётся известным ограничением — используется проектный профиль из `CONTRIBUTING.md` (`exit code 0`).

