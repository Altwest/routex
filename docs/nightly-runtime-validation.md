# Nightly / Manual Multi-Architecture Runtime Validation

Этот документ описывает периодический и ручной pipeline проверки совместимости RouteX на архитектурах ARM64 и MIPS, который не блокирует обычные Pull Request CI-проверки.

- **Workflow:** [.github/workflows/nightly-runtime.yml](../.github/workflows/nightly-runtime.yml)
- **Скрипт запуска:** [scripts/nightly-multiarch-smoke.sh](../scripts/nightly-multiarch-smoke.sh)
- **Триггеры:** `schedule` (ежедневно `03:15 UTC`) и `workflow_dispatch` (ручной запуск с параметром `version`, по умолчанию `3.2.24`).
- **Ограничения публикации:** workflow имеет `permissions: contents: read` и **никогда** не создаёт Git tag, GitHub Release и не публикует пакеты.

---

## 1. Матрица поддерживаемых окружений

| Архитектура | OpenWrt | Пакетный менеджер | Target | Окружение |
|---|---|---|---|---|
| `aarch64_generic` | `24.10.6` | `opkg` | `armsr/armv8` | Full-system QEMU (`qemu-system-aarch64 -M virt -cpu cortex-a53`) |
| `aarch64_generic` | `25.12.3` | `apk` | `armsr/armv8` | Full-system QEMU (`qemu-system-aarch64 -M virt -cpu cortex-a53`) |
| `mipsel_24kc` | `24.10.6` | `opkg` | `malta/le` | Full-system QEMU (`qemu-system-mipsel -M malta -cpu 24Kc`) |
| `mipsel_24kc` | `25.12.3` | `apk` | `malta/le` | Full-system QEMU (`qemu-system-mipsel -M malta -cpu 24Kc`) |
| `aarch64_cortex-a53` | `24.10.6` | `opkg` | `bcm27xx/bcm2710` | `qemu-aarch64-static` chroot |
| `aarch64_cortex-a53` | `25.12.3` | `apk` | `bcm27xx/bcm2710` | `qemu-aarch64-static` chroot |

---

## 2. Обязательные и опциональные проверки

### Обязательные проверки (для каждого доступного окружения)
1. Проверка архитектуры (`uname -m`) и `/etc/openwrt_release`.
2. Проверка наличия и SHA-256 образов OpenWrt по официальному `sha256sums`.
3. Установка `routex`, `luci-app-routex`, `luci-i18n-routex-ru` через `opkg` (`24.10.6`) или `apk` (`25.12.3`).
4. Проверка post-install пользователя и группы `routexbyedpi`.
5. Проверка наличия `/etc/config/routex`.
6. Выполнение `config/migration.uc migrate`.
7. Проверка `/usr/bin/routex show_version` (совпадение с целевой версией).
8. Проверка `/usr/bin/routex-read dpi_lab_action '{"action":"overview"}'` (`success: true`, `schema_version: 1`).
9. Проверка job lifecycle DPI Lab (`node_discovery_start` через `routex-config`).
10. Проверка `cleanup` и `dpi_lab_boot_cleanup`.
11. Проверка ACL read/write separation (`routex-read` обязан отклонять `transport_start`).
12. Удаление пакетов с сохранением `/etc/config/routex` и очисткой `/usr/lib/routex/dpi_lab`.
13. Проверка отсутствия orphan-процессов, таблиц `RouteXLabSandbox` и временных файлов.

### Опциональные проверки и DPI-компоненты
- **Upgrade / Downgrade / Re-upgrade (пункты 13–14):** выполняются при наличии предварительно подготовленных пакетов предыдущей версии; без них помечаются `NOT_TESTED`.
- **`nfqws` / `nfqws2` (Zapret / Zapret2):** сторонние бинарники не скачиваются без зафиксированной версии и SHA-256; в `qemu-user-chroot` без гостевого ядра native NFQUEUE всегда имеет статус `NOT_APPLICABLE`.
- **`utlscurl` / `ciadpi` (ByeDPI):** отсутствуют в базовых фидах OpenWrt, без pinned checksum имеют статус `NOT_TESTED`.
- **`kmod-nft-queue` / `kmod-nft-tproxy`:** `kmod-nft-tproxy` устанавливается как зависимость `routex`; `kmod-nft-queue` проверяется по доступности в target `kmods` фиде (и в full-system QEMU при наличии pinned `nfqws`).

---

## 3. Различие между `full-system-qemu` и `qemu-user-chroot`

| Область проверки | `full-system-qemu` (`aarch64_generic`, `mipsel_24kc`) | `qemu-user-chroot` (`aarch64_cortex-a53`) |
|---|---|---|
| Гостевое ядро, `procd`, `ubus`, `init.d`, reboot | Загружается полноценная VM OpenWrt (`PASS`/`FAIL`) | Отсутствуют -> **`NOT_APPLICABLE`** (`qemu-user-chroot has no guest kernel/procd/ubus runtime`) |
| Установка пакетов (`opkg`/`apk`) | Полный live install включая `package_postinst` | `opkg`: `IPKG_INSTROOT="/"` (установка зависимостей, распаковка файлов, создание `routexbyedpi`); `apk`: `--no-scripts` (т.к. `apk` v3 очищает env и не передаёт `IPKG_INSTROOT` в `post-install`), с обязательной проверкой зависимостей, распаковки файлов и userspace runtime; live `procd/ubus` post-install фиксируется как `NOT_APPLICABLE` |
| Userspace runtime (`migration.uc`, `show_version`, `overview`, DPI Lab lifecycle, ACL, `cleanup`, uninstall + conffile) | Проверяется полностью (`PASS`/`FAIL`) | Проверяется полностью через явный `/usr/bin/qemu-aarch64-static /bin/sh` (`PASS`/`FAIL`) |
| Модули ядра (`kmod-nft-queue`, `kmod-nft-tproxy`) и native NFQUEUE | Проверяются в контексте гостевого ядра (`PASS` / `NOT_TESTED` для внешних бинарников) | **`NOT_APPLICABLE`** (нет гостевого ядра) |

**Как интерпретировать `PASS` вместе с `NOT_APPLICABLE` в `qemu-user-chroot`:**
- `PASS` в строке userspace подтверждает, что пакеты корректно устанавливаются под `aarch64_cortex-a53`, файлы распакованы, пользователь `routexbyedpi` создан, `ucode`/миграция/`show_version`/DPI Lab CLI/ACL/uninstall работают без ошибок архитектуры.
- `NOT_APPLICABLE` в строках `Live procd/ubus post-install, init & reboot` и `Native NFQUEUE` честно фиксирует, что эти проверки технически невозможны без гостевого ядра и покрываются full-system QEMU (`aarch64_generic`, `mipsel_24kc`, `x86_64`).
- Любая реальная ошибка (несовпадение SHA-256, ошибка установки/зависимостей, падение `ucode`/ACL/uninstall) по-прежнему даёт жёсткий **`FAIL`**.

---

## 4. Семантика статусов

| Статус | Значение |
|---|---|
| `PASS` | Проверка реально выполнена и завершилась успешно |
| `FAIL` | Реальная ошибка (ошибка установки, несовпадение SHA-256, нарушение ACL/версии, таймаут VM) — **валит job** (`continue-on-error` не используется) |
| `SKIP` | Шаг намеренно пропущен политикой теста |
| `NOT_TESTED` | Образ, эмулятор или опциональный бинарник с pinned checksum недоступны в данном запуске (никогда не подменяется `PASS`) |
| `NOT_APPLICABLE` | Проверка технически неприменима к данному окружению (например, `procd`/`ubus`/reboot/kernel NFQUEUE в `qemu-user` chroot) |

---

## 5. Чтение логов и артефактов

- Вкладка **Summary** запуска GitHub Actions содержит сводную Markdown-таблицу (`$GITHUB_STEP_SUMMARY`) по каждой из 6 комбинаций матрицы.
- Для каждой комбинации матрицы загружается артефакт `nightly-runtime-logs-<arch>-openwrt-<openwrt>` (хранится 14 дней, загружается при `always()`), содержащий:
  - `<arch>-openwrt-<openwrt>.log` — полный лог загрузки, SHA-256 проверки и serial-консоли QEMU / вывода chroot;
  - `<arch>-openwrt-<openwrt>-summary.md` — копию таблицы результатов.
- Все временные образы дисков и chroot-каталоги создаются исключительно в `$RUNNER_TEMP/nightly-work` и удаляются через `trap cleanup EXIT`.
