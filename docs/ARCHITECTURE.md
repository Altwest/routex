# Архитектура RouteX

> **Область:** фактическая архитектура RouteX (`3.2.24`) на OpenWrt `24.10.x` (`opkg`) и `25.12.x` (`apk`).

## 1. Общий обзор

RouteX — модульный менеджер маршрутизации OpenWrt, написанный преимущественно на `ucode` (`/usr/lib/routex`), с POSIX-установщиком (`install.sh` и `install/*.sh`), интеграцией procd (`/etc/init.d/routex`) и интерфейсом LuCI (`luci-app-routex`).

```text
LuCI (luci-app-routex) / CLI (/usr/bin/routex, /usr/bin/routex-read)
        │
        ▼
Оркестрация и валидация
  ├── config/validator.uc, config/connections.uc, config/forkop_migration.uc
  ├── components/updates.uc (планировщик, обновление списков, подписок и компонентов)
  ├── components/action.uc (пакетные транзакции, переключение ядра, компоненты, backup/verify)
  └── service/lifecycle.uc, service/state.uc, service/resource_manager.uc
        │
        ├──► Генератор конфигурации routing core (singbox/generator.uc + 10 подмодулей)
        │       └── singbox/core_registry.uc и core_probe.uc (sing-box / tachyon-core)
        ├──► Конвейер подписок (subscription/cache.uc + transport, stage, parser, probe, publish)
        ├──► Публикация nftables (nft/apply.uc + exec, transaction, set_builder, shadow_publish, verify)
        └──► Диагностика и DPI Lab (diagnostics/runtime.uc, diagnostics/status.uc, dpi_lab/*)
```

## 2. Основные runtime-модули

| Слой | Модули (`routex/files/usr/lib/routex/`) | Ответственность |
|---|---|---|
| Базовые утилиты | `core/common.uc`, `core/constants.uc`, `core/uci.uc`, `core/ip.uc`, `core/url.uc` | Доступ к UCI, разбор IP/URL, общие константы |
| Конфигурация | `config/validator.uc`, `config/connections.uc`, `config/rule.uc`, `config/alice.uc`, `config/migration.uc`, `config/forkop_migration.uc` | Проверка схемы, нормализация секций, миграции |
| Routing core и генератор | `singbox/generator.uc`, `singbox/core_probe.uc`, `singbox/core_registry.uc`, `singbox/core_capabilities.uc`, `singbox/model.uc`, `singbox/dns_generator.uc`, `singbox/fakeip_generator.uc`, `singbox/inbound_generator.uc`, `singbox/outbound_generator.uc`, `singbox/ruleset_generator.uc`, `singbox/route_generator.uc`, `singbox/config_verify.uc`, `singbox/json_renderer.uc` | Единая проверка возможностей, детерминированная генерация JSON, структурная проверка и проверка совместимости |
| Подписки | `subscription/cache.uc`, `subscription/transport.uc`, `subscription/cache_store.uc`, `subscription/subscription_stage.uc`, `subscription/subscription_probe.uc`, `subscription/subscription_publish.uc`, `subscription/parser.uc` (+ 10 подмодулей `parser_*.uc`) | Атомарная загрузка, staging, разбор нескольких протоколов, health-check, публикация и rollback по поколениям |
| Обновления и компоненты | `components/updates.uc`, `components/update_scheduler.uc`, `components/list_update.uc`, `components/subscription_update.uc`, `components/component_update.uc`, `components/update_lock.uc`, `components/update_retry.uc`, `components/action.uc`, `components/package_transaction.uc`, `components/core_switch.uc`, `components/component_lifecycle.uc`, `components/action_backup.uc`, `components/action_verify.uc` | Плановые и ручные обновления, транзакции `opkg`/`apk`, переключение ядра, жизненный цикл DPI-компонентов |
| nftables | `nft/apply.uc`, `nft/exec.uc`, `nft/transaction.uc`, `nft/set_builder.uc`, `nft/shadow_publish.uc`, `nft/section_replace.uc`, `nft/runtime_builder.uc`, `nft/verify.uc`, `nft/stream_load.sh` | Подготовка shadow-наборов, атомарная публикация через `nft -f -`, потоковая загрузка CIDR |
| Сервис и ресурсы | `service/lifecycle.uc`, `service/state.uc`, `service/runtime_dir_lock.uc`, `service/list_generation.uc`, `service/list_diagnostics.uc`, `service/resource_manager.uc`, `service/ui.uc` | Жизненный цикл procd, сериализация блокировок, состояния поколений, структурированная диагностика, лимиты диска/RAM и очистка |
| Диагностика и DPI Lab | `diagnostics/runtime.uc`, `diagnostics/status.uc`, `dpi_lab/*` | Runtime-проверки, `global_check`, изолированный sandbox DPI Lab |

## 3. Поток конфигурации

1. Пользователь изменяет UCI (`/etc/config/routex`) через LuCI или CLI.
2. `config/validator.uc` проверяет секции, домены, CIDR, URL, detour и цели загрузки.
3. `singbox/core_registry.uc` предоставляет возможности активного ядра (`tachyon-core` или `sing-box`).
4. `singbox/generator.uc` строит детерминированную JSON-конфигурацию через 10 ациклических подмодулей и запускает `singbox/config_verify.uc`.
5. Routing core проверяет сгенерированный JSON (`<binary> check -c <path>`) до активации.
6. `nft/apply.uc` атомарно публикует наборы `RouteXTable` через shadow-наборы.
7. `service/lifecycle.uc` выполняет reload/restart сервиса под управлением procd.

## 4. Модель отката

- **Обновление списков:** предыдущее поколение `applied` и активные наборы `RouteXTable` не изменяются до успешного staging, валидации и атомарного переключения (см. [UPDATE_PIPELINE.md](UPDATE_PIPELINE.md) и [NFT_PUBLICATION.md](NFT_PUBLICATION.md)).
- **Подписки:** активный `<id>.json` и rollback-файл `<id>.prev.json` атомарно хранятся в `/etc/routex/subscription-cache`; ошибка загрузки, разбора или probe не перезаписывает активный кэш.
- **Переключение ядра:** несовместимое целевое ядро отклоняется до остановки работающего ядра (см. [CORE_COMPATIBILITY.md](CORE_COMPATIBILITY.md)).
- **Пакеты и миграция Forkop:** backup перед изменением проверяется до выполнения rollback (см. [INSTALLER_LIFECYCLE.md](INSTALLER_LIFECYCLE.md) и [MIGRATION_FORKOP.md](MIGRATION_FORKOP.md)).

## 5. Взаимодействие LuCI, CLI и backend

- **Граница чтения:** `/usr/bin/routex-read` предоставляет allowlist read-only диагностических и статусных вызовов, включая masked export конфигурации и обзор DPI Lab.
- **Граница изменений:** `/usr/bin/routex` выполняет privileged-операции (`start`, `reload`, `list_update`, `component_action`, `migrate_forkop`), разделённые ACL RPCD для LuCI.
- **Диагностика LuCI:** `luci-app-routex/src/update-diagnostics.js` использует `service/list_diagnostics.uc` (`ui-summary`) и `service/list_generation.uc` (`status-json`) для отображения структурированного состояния операций и ошибок без раскрытия секретов.

## 6. Связанные документы

- [RUNTIME_STATE.md](RUNTIME_STATE.md)
- [UPDATE_PIPELINE.md](UPDATE_PIPELINE.md)
- [NFT_PUBLICATION.md](NFT_PUBLICATION.md)
- [LOCK_POLICY.md](LOCK_POLICY.md)
- [CORE_COMPATIBILITY.md](CORE_COMPATIBILITY.md)
- [OPERATIONS_RUNBOOK.md](OPERATIONS_RUNBOOK.md)
