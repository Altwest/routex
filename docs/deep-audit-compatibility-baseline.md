# Compatibility Baseline: 5 реальных ядер в `/opt/routex-3.2.22-deep-audit/cores` (Задача 2)

**Дата:** `2026-12-21`  
**Каталог ядер аудита:** `/opt/routex-3.2.22-deep-audit/cores/`  
**Логи прогона:** `/opt/routex-3.2.22-deep-audit/logs/compatibility/`  
**Исходный код RouteX:** **не изменялся** (`tests/test_core_compatibility.sh` запускался из распакованного RC `/opt/routex-3.2.22-deep-audit/source/routex-3.2.22-rc-task7/source`)

---

## 1. Поиск и инвентаризация ядер

### Найденные источники (исходные каталоги и WSL-окружения не изменялись)
- `/root/.cache/routex/cores-matrix/` (`Ubuntu-24.04`): обнаружены `stable`, `tiny` (OpenWrt musl ELF), `extended`, `extended-compressed` (static Linux `x86_64` ELF). В `/root/.cache/routex/cores-matrix/tachyon-core/` находился Mach-O (darwin) бинарник — не использовался.
- `/root/.local/bin/sing-box` (`Ubuntu-24.04`): glibc `x86_64` ELF (`sing-box 1.15.0-beta.4`, не изменялся).
- `routex-openwrt` (`/opt/routex-openwrt/cores/`, read-only): обнаружены все 5 Linux `x86_64` ядер; оттуда read-only скопирован статический Linux `x86_64` ELF `tachyon-core 0.7.7`.
- `routex-test` (`/opt/routex-test/cores/`): не изменялся.

### Инвентаризация 5 ядер в `/opt/routex-3.2.22-deep-audit/cores/`

| Ядро | Источник | Путь бинарника в аудите | Версия (`version` / `--version`) | Архитектура / тип ELF | Размер (байт) | SHA-256 бинарника |
| --- | --- | --- | --- | --- | ---: | --- |
| **sing-box stable** | `/root/.cache/routex/cores-matrix/stable/sing-box` | `/opt/routex-3.2.22-deep-audit/cores/stable/sing-box.bin` *(запуск через musl-обёртку `sing-box`)* | `1.12.22` (`go1.23.12 linux/amd64`) | ELF 64-bit `x86-64`, dynamic `ld-musl-x86_64.so.1` | `42 376 784` | `1a82457c6185bc544782cad0456b4e1eedabe211094efe42668e7af570c8ad8e` |
| **sing-box tiny** | `/root/.cache/routex/cores-matrix/tiny/sing-box` | `/opt/routex-3.2.22-deep-audit/cores/tiny/sing-box.bin` *(запуск через musl-обёртку `sing-box`)* | `1.12.22` (`go1.23.12 linux/amd64`) | ELF 64-bit `x86-64`, dynamic `ld-musl-x86_64.so.1` | `30 382 512` | `367b2879dd9cbadb2c6a0f93c1daa27de9ea5df517d1310077fe0752d3b11835` |
| **sing-box extended** | `/root/.cache/routex/cores-matrix/extended/sing-box` | `/opt/routex-3.2.22-deep-audit/cores/extended/sing-box` | `1.14.10-extended-2.7.6` (`go1.27.5 linux/amd64`) | ELF 64-bit `x86-64`, statically linked | `100 343 932` | `b118ea7955cb548dd3002464f18d7c3db1d031e30e108bbb84863678ae9ee04f` |
| **sing-box extended-compressed** | `/root/.cache/routex/cores-matrix/extended-compressed/sing-box` | `/opt/routex-3.2.22-deep-audit/cores/extended-compressed/sing-box` | `1.14.10-extended-2.7.6` (`go1.27.5 linux/amd64`) | ELF 64-bit `x86-64`, statically linked (UPX/compressed) | `25 291 364` | `3c50e101c00a75b1ab321342b97bc3091ad6c0d0009388561b8543a39b65e051` |
| **tachyon-core** | `routex-openwrt:/opt/routex-openwrt/cores/tachyon-core/tachyon-core` | `/opt/routex-3.2.22-deep-audit/cores/tachyon-core/tachyon-core` | `tachyon-core 0.7.7` | ELF 64-bit `x86-64`, statically linked | `13 782 232` | `ccc7988423f9b309cd96a30817a7f41acea1028616bd83480ed685fbc48db4ab` |

Полный вывод `version` / `--version` и `file` сохранён в `/opt/routex-3.2.22-deep-audit/logs/compatibility/cores_inventory.log`.

---

## 2. Запуск `tests/test_core_compatibility.sh` и наблюдение по переменным окружения

1. **Запуск с `CORES_DIR=/opt/routex-3.2.22-deep-audit/cores`:**
   - Команда: `CORES_DIR=/opt/routex-3.2.22-deep-audit/cores dash tests/test_core_compatibility.sh`
   - Exit code: **`1`** (лог: `/opt/routex-3.2.22-deep-audit/logs/compatibility/01_run_with_CORES_DIR.log`).
   - Причина: скрипт `tests/test_core_compatibility.sh` считывает переменную **`ROUTEX_CORES_DIR`** (а не `CORES_DIR`) и **`ROUTEX_LIB`** (по умолчанию `/usr/lib/routex`). Код теста не менялся согласно ограничениям Задачи 2.
2. **Запуск с `ROUTEX_CORES_DIR=/opt/routex-3.2.22-deep-audit/cores`:**
   - Команда:
     ```sh
     ROUTEX_TEST_BASE=/opt/routex-test \
     ROUTEX_CORES_DIR=/opt/routex-3.2.22-deep-audit/cores \
     ROUTEX_RUNS_DIR=/opt/routex-3.2.22-deep-audit/logs/compatibility/runs \
     ROUTEX_LIB=/opt/routex-3.2.22-deep-audit/source/routex-3.2.22-rc-task7/source/routex/files/usr/lib/routex \
     dash tests/test_core_compatibility.sh
     ```
   - Exit code: **`0`** (`ALL_5_CORES_COMPATIBILITY=PASS`, лог: `/opt/routex-3.2.22-deep-audit/logs/compatibility/02_run_with_ROUTEX_CORES_DIR.log`).

---

## 3. Результаты по каждому ядру (`0` пропусков, `5/5 PASS`)

| Ядро | Версия | Config | Community | Custom | DNS | IPv6 | Kill switch | nft stream | Regional | Restart | Fallback | Cap gating | Итог |
| --- | --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `sing-box-stable` | `1.12.22` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `sing-box-tiny` | `1.12.22` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `sing-box-extended` | `1.14.10-extended-2.7.6` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `sing-box-extended-compressed` | `1.14.10-extended-2.7.6` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `tachyon-core` | `tachyon-0.7.7` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |

- Пропущенных ядер нет (`SKIP = 0`).
- Все 10 сценариев на каждом из 5 ядер (`01_standard` .. `10_capability_xhttp`, включая `dns_leak=0`, `duplicate_tags=0`, `fallback cache preserved`, `nft_streaming IPv4+IPv6+RouteXGuard via stdin`) завершились с `PASS`.

---

## 4. Подтверждение соблюдения ограничений

- Исходный код RouteX, security-код и тесты **не изменялись**.
- Новые пакеты не собирались, на роутер ничего не устанавливалось.
- `routex-test`, `routex-openwrt`, исходные ядра в кэше, QEMU-диски и `Ubuntu-24.04-backup.tar` **не изменялись и не удалялись**.
- `git commit`, `tag`, `push` и release не выполнялись.
