# Руководство по тестированию RouteX

> **Область:** локальная проверка на хосте, POSIX test harness, runtime-тестирование OpenWrt в QEMU и smoke-тесты нескольких архитектур.

## 1. Общий POSIX test harness

Shell-тесты используют `tests/lib/test_harness.sh` (совместим с `dash` на Linux-хостах и BusyBox `ash` в OpenWrt) и предоставляют `test_start`, `test_pass`, `test_fail`, `test_skip`, `assert_eq`, `assert_ne`, `assert_contains`, `assert_file_exists`, `assert_file_absent`, `assert_command_success`, `assert_command_failure`, `assert_timeout` и `harness_finish`.

Самопроверка: `dash tests/test_harness_self.sh`.

## 2. Статические проверки и проверка синтаксиса

```sh
sh -n install.sh
shellcheck -s dash install.sh
shellcheck build.sh
shellcheck -s dash tests/*.sh
ucode -c -o /dev/null routex/files/usr/lib/routex/singbox/generator.uc
```

## 3. Основные автоматические наборы

| Область | Файл(ы) тестов |
|---|---|
| Установщик и его модули | `tests/test_install.sh`, `tests/test_install_modules.sh`, `tests/test_mirrors_and_offline.sh` |
| Миграция Forkop | `tests/test_forkop_migration.sh`, `tests/test_forkop_install.sh`, `tests/test_forkop_p1_p2_p3.sh` |
| Обновление списков, состояние, диагностика, блокировки | `tests/test_list_update_lock.sh`, `tests/test_list_generation_state.sh`, `tests/test_list_diagnostics.sh`, `tests/test_lock_concurrency.sh` |
| Shadow-публикация и потоковая загрузка nftables | `tests/test_nft_shadow_negative.sh`, `tests/test_nft_streaming.sh` |
| Routing core и генератор | `tests/test_core_compatibility.sh`, `tests/test_singbox_generator_modules.sh` |
| Подписки и parser | `tests/test_subscription_cache_modules.sh`, `tests/test_subscription_parser_modules.sh` |
| Компоненты и действия | `tests/test_action_modules.sh` |
| Лимиты ресурсов и очистка | `tests/test_resource_management.sh` |
| DPI Lab и безопасность | `tests/test_dpi_lab_foundation.sh`, `tests/test_dpi_lab_transport.sh`, `tests/test_dpi_lab_media_nodes.sh`, `tests/test_dpi_lab_audit_fixes.sh`, `tests/test_dpi_lab_chaos_fixes.sh`, `tests/test_rulesets_security.sh` |
| LuCI frontend (Node.js) | `tests/test_luci_update_diagnostics.mjs`, `tests/test_luci_dpi_lab.mjs`, `tests/test_luci_legiz.mjs`, `tests/test_luci_security.mjs` |
| CI и воспроизводимые сборки | `tests/test_ci_version_propagation.sh`, `scripts/verify-reproducible-build.sh` |
| Длительный runtime / soak | `tests/test_soak_runtime.sh` |

## 4. Проверка OpenWrt в QEMU и нескольких архитектур

- **Одноразовые QEMU VM `x86_64`:** тестировать OpenWrt `24.10.6` (`opkg`) и `25.12.3` (`apk`) с одноразовыми overlay `qcow2` (`qemu-img create -f qcow2 -F qcow2 -b <base> <overlay>`). Базовые образы не изменять.
- **Nightly smoke нескольких архитектур:** `scripts/nightly-multiarch-smoke.sh` проверяет 6 окружений OpenWrt (`aarch64_generic`, `mipsel_24kc` в `full-system-qemu` и `aarch64_cortex-a53` в `qemu-user-chroot` для `24.10.6` и `25.12.3`). См. [nightly-runtime-validation.md](nightly-runtime-validation.md).

## 5. Известные ограничения тестирования

- Локальные и CI-тесты QEMU не проверяют реальный DPI-трафик провайдера, аппаратное offloading сетевой карты и настоящие endpoints потокового `videoplayback`.
- `qemu-user-chroot` проверяет только userspace; живые `procd`, `ubus` и `NFQUEUE` имеют статус `NOT_APPLICABLE` в chroot и проверяются в full-system QEMU.
- Изолированные host-тесты должны задавать `SB_VARIANT_STATE_FILE` во временный путь, чтобы не использовать состояние хоста из `/etc/routex/sing-box-variant`.
