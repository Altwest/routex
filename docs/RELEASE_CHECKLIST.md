# Контрольный список релиза RouteX

> **Область:** контроль готовности к релизу RouteX `3.2.24` и последующих версий. Документ заменяет старые отдельные checklist по версиям (например, `docs/release-3.2.22-checklist.md`).

## 1. Согласованность версии и метаданных

- [ ] Целевая версия (`<version>`, например `3.2.24`) совпадает в:
  - `CHANGELOG.md`
  - `routex/Makefile` и `luci-app-routex/Makefile`
  - `install.sh` / `install/version.sh`
  - `README.md` (обновляется при публикации GitHub Release)
- [ ] В `.github/workflows/ci.yml` и `.github/workflows/build.yml` нет устаревших зашитых версий (`scripts/ci-version.sh` динамически определяет tag / вход `workflow_dispatch`).

## 2. Статическая и host-проверка

- [ ] `git diff --check` завершается без ошибок.
- [ ] `sh -n` и `shellcheck -s dash` проходят для `install.sh`, `install/*.sh`, `build.sh` и `tests/*.sh`.
- [ ] `ucode -c -o /dev/null` проходит для всех модулей `routex/files/usr/lib/routex/**/*.uc`.
- [ ] Проверка LuCI bundle проходит (`node luci-app-routex/scripts/build-luci-main.mjs --check`) и все `tests/test_luci_*.mjs` завершаются успешно.
- [ ] Host-регрессионные наборы проходят:
  - `test_install.sh`, `test_install_modules.sh`, `test_mirrors_and_offline.sh`
  - `test_forkop_migration.sh`, `test_forkop_install.sh`, `test_forkop_p1_p2_p3.sh`
  - `test_list_update_lock.sh`, `test_list_generation_state.sh`, `test_list_diagnostics.sh`, `test_lock_concurrency.sh`
  - `test_nft_shadow_negative.sh`, `test_nft_streaming.sh`
  - `test_core_compatibility.sh`, `test_singbox_generator_modules.sh`
  - `test_subscription_cache_modules.sh`, `test_subscription_parser_modules.sh`
  - `test_action_modules.sh`, `test_resource_management.sh`, `test_harness_self.sh`
  - `test_dpi_lab_*.sh`, `test_rulesets_security.sh`, `test_ci_version_propagation.sh`

## 3. Воспроизводимая сборка и подпись

- [ ] Две независимые сборки с одинаковым `SOURCE_DATE_EPOCH` дают побайтно идентичные `.ipk`, `.apk`, `SHA256SUMS` и `release.json` (`scripts/verify-reproducible-build.sh`).
- [ ] `sha256sum -c SHA256SUMS` завершается успешно.
- [ ] Проверки подписи manifest релиза и защиты от подмены проходят (см. [RELEASE_SIGNING.md](RELEASE_SIGNING.md)).

## 4. Runtime и проверка нескольких архитектур

- [ ] Одноразовые QEMU VM OpenWrt `24.10.6` (`opkg`) и `25.12.3` (`apk`) проходят install, upgrade/downgrade, `reload`/`restart`/`enable`, cold reboot и soak-тесты (`tests/test_soak_runtime.sh`).
- [ ] Nightly smoke нескольких архитектур (`scripts/nightly-multiarch-smoke.sh`) проходит во всех 6 окружениях (`aarch64_generic`, `mipsel_24kc`, `aarch64_cortex-a53` на `24.10.6` и `25.12.3`).
- [ ] GitHub Actions CI (`ci.yml`) и nightly workflow (`nightly-runtime.yml`) зелёные на release commit.

## 5. Проверка безопасности и чистоты дерева

- [ ] В отслеживаемых файлах и документации нет секретов, токенов, закрытых ключей, паролей, внутренних IP и локальных путей пользователя.
- [ ] Граница безопасности (LuCI ACL, allowlist `routex-read`, инварианты firewall/nft и проверка SHA-256) подтверждена без изменений.
- [ ] Рабочее дерево чистое (нет untracked preview, временных сборок и посторонних артефактов) до создания tag и публикации.

## 6. Явные ограничения релиза (документировать честно)

- Тестирование на физическом роутере с реальным DPI-трафиком провайдера проводится отдельно от автоматического CI QEMU; непроверенные сочетания hardware/ISP нельзя выдавать за проверенные.
- `qemu-user-chroot` проверяет только userspace (`procd`/`ubus`/`NFQUEUE` имеют статус `NOT_APPLICABLE` в chroot и проверяются в full-system QEMU).
