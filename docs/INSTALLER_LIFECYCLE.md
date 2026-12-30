# Установщик RouteX и жизненный цикл пакетов

> **Область:** модульный POSIX-установщик (`install.sh` + `install/*.sh`) и жизненный цикл пакетов OpenWrt на OpenWrt `24.10.x` (`opkg`) и `25.12.x` (`apk`).

## 1. Поддерживаемые версии OpenWrt и пакетные менеджеры

| Ветка OpenWrt | Пакетный менеджер | Формат пакета | Проверенная цель |
|---|---|---|---|
| `24.10.x` (тестировались `24.10.6`, `24.10.5`) | `opkg` | `.ipk` | `x86_64`, `aarch64_generic`, `aarch64_cortex-a53`, `mipsel_24kc` |
| `25.12.x` (тестировалась `25.12.3`) | `apk` | `.apk` | `x86_64`, `aarch64_generic`, `aarch64_cortex-a53`, `mipsel_24kc` |

*Совместимость с ветками OpenWrt старше `24.10` и нестандартными сторонними форками не тестировалась и не заявляется.*

## 2. Модульная архитектура установщика

`install.sh` координирует POSIX-модули в `install/`: `args.sh`, `version.sh`, `download.sh`, `checksum.sh`, `pkg_detect.sh`, `opkg_backend.sh`, `apk_backend.sh`, `backup.sh`, `forkop.sh`, `routex_install.sh`, `core_select.sh`, `dpi_install.sh`, `rollback.sh`, `verify.sh`, `output.sh` (все совместимы с BusyBox `ash` и `dash`).

## 3. Контроль безопасности и целостности

- **Обязательная проверка SHA-256:** каждый загруженный пакет и архив проверяется по `SHA256SUMS` до установки.
- **Необязательная криптографическая подпись:** при наличии доверенного ключа проверяется `SHA256SUMS.sig` (см. [RELEASE_SIGNING.md](RELEASE_SIGNING.md)).
- **Временная рабочая область:** используется `${TMPDIR:-/tmp}` (`${TMPDIR:-/tmp}/routex-install.XXXXXX`) с проверкой доступности записи и очисткой через `trap`.
- В стандартных путях установки нет обходов `--allow-unverified` и `--force-depends`.

## 4. Особенности `opkg` и `apk`

- **Понижение версии (`opkg`):** требуется `--force-downgrade`; после установки установщик проверяет фактические версии пакетов, чтобы тихий no-op не завершился с `exit 0`.
- **Разрешение конфликта (`apk`):** при миграции с Trafira сначала удаляется `luci-i18n-trafira-ru`, затем `luci-app-trafira` и `trafira`, чтобы избежать конфликта зависимостей.
- **Сервисный пользователь (`apk`):** APK-пакеты содержат `/lib/apk/packages/routex.rusers` и идемпотентный fallback `/lib/functions.sh` для создания `routexbyedpi`.
- **Ограничение chroot:** в `qemu-user-chroot` без работающих `procd`/`ubus` post-install service hooks неприменимы (`NOT_APPLICABLE`); живые hooks `procd`/`ubus` нужно проверять в full-system QEMU или на реальном роутере.

## 5. Офлайн-установка и зеркала

См. [MIRRORS_AND_OFFLINE_INSTALL.md](MIRRORS_AND_OFFLINE_INSTALL.md) для `--offline-dir <dir>` и вариантов fallback-зеркал.

## 6. Операции жизненного цикла

- **Установка / обновление:** `sh /tmp/routex-install.sh --version <version>`
- **Удаление (с сохранением конфигурации):** `sh /tmp/routex-install.sh --uninstall`
- **Удаление (с очисткой конфигурации):** `sh /tmp/routex-install.sh --uninstall --purge`
- **Откат:** резервная копия `/etc/config/routex` и состояния активного ядра автоматически восстанавливается, если проверка после установки завершается ошибкой.
