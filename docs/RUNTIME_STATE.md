# Состояние RouteX во время работы и управление ресурсами

> **Область:** постоянные и временные файлы состояния, лимиты ресурсов и политика очистки, реализованные в `service/list_generation.uc`, `service/list_diagnostics.uc`, `service/resource_manager.uc` и `subscription/cache_store.uc`.

## 1. Каталоги и файлы состояния

| Путь | Хранение | Модуль-владелец | Назначение |
|---|---|---|---|
| `/etc/config/routex` | Постоянное (UCI) | Пользователь / LuCI / CLI | Пользовательская конфигурация (runtime-очистка её не удаляет) |
| `/etc/routex/list-generation-state.json` | Постоянное | `service/list_generation.uc` | Поколения списков: `active` (`applied`), `desired`, `staged`, `validated` и `failed` |
| `/etc/routex/list-diagnostics.json` | Постоянное | `service/list_diagnostics.uc` | Последняя структурированная ошибка, последний успех и ограниченная история ошибок (`MAX_HISTORY = 10`) |
| `/etc/routex/subscription-cache/` | Постоянное | `subscription/cache_store.uc` | Активный `<id>.json`, откатный `<id>.prev.json`, состояние `<id>.state.json`, staging `.stage/` |
| `/etc/routex/sing-box-variant`, `/etc/routex/sing-box-version` | Постоянное | `components/action.uc` | Маркеры активного варианта и версии routing core |
| `/var/run/routex/` | Временное (tmpfs) | `service/state.uc`, `service/runtime_dir_lock.uc` | Runtime-копии, каталоги/файлы блокировок, кэш возможностей (`core-capabilities.json`) |
| `/tmp/sing-box/` | Временное (tmpfs) | `singbox/generator.uc`, `service/resource_manager.uc` | Сгенерированные runtime-конфигурации, rule-set и временные каталоги операций `op-*` |

## 2. Лимиты ресурсов (фактические значения по умолчанию)

Лимиты централизованно управляются `service/resource_manager.uc` и могут быть переопределены переменными окружения:

| Лимит | По умолчанию | Переопределение |
|---|---|---|
| Максимальный размер payload подписки | `8 MiB` | `ROUTEX_SUBSCRIPTION_LIMIT_BYTES` |
| Максимальный размер payload rule-set | `16 MiB` | `ROUTEX_RULESET_LIMIT_BYTES` |
| Общий бюджет кэша подписок | `32 MiB` | `ROUTEX_CACHE_TOTAL_LIMIT_BYTES` |
| Максимум сохранённых поколений | `3` (`active` + `previous` + 1) | `ROUTEX_MAX_GENERATIONS` |
| TTL старого поколения | `7 дней` (`604800 s`) | `ROUTEX_GENERATION_TTL_SEC` |
| Резерв свободного места перед staging | `2 MiB` + запас на payload | `ROUTEX_MIN_FREE_SPACE_BYTES` |
| Резерв доступной RAM перед staging | `8 MiB` + запас на payload | `ROUTEX_MIN_FREE_MEMORY_BYTES` |
| Бюджет/TTL диагностических логов | `512 KiB` / `7 дней` | `ROUTEX_DIAG_LOG_MAX_BYTES`, `ROUTEX_DIAG_LOG_TTL_SEC` |
| TTL осиротевшей блокировки | `5 мин` (`300 s`) | `ROUTEX_ORPHAN_LOCK_TTL_SEC` |

## 3. Гарантии защиты и восстановления

- **Сохранение active и rollback:** очистка и контроль бюджета кэша сначала сортируют защищённые поколения (`active`, `previous`) и никогда не удаляют `<id>.json`, `<id>.prev.json` или `/etc/config/*`.
- **Безопасная проверка пути очистки:** `is_safe_cleanup_path()` отклоняет `/`, `/tmp`, `/etc`, `/etc/config/*`, `/var`, `/usr`, `/root`, переходы через `..` и удаление самого разрешённого корня.
- **Восстановление повреждённого состояния:** `list_generation.uc`, `list_diagnostics.uc` и `cache_store.uc` корректно восстанавливаются после усечённого или невалидного JSON, не ломая запуск и не удаляя активные данные.
- **Перезагрузка во время staging/cleanup:** временные `/var/run/routex` и `/tmp/sing-box` сбрасываются после reboot; оставшиеся `.stage/*` и маркеры `.cleanup-in-progress` удаляются через `cleanup_all()`, а active и previous сохраняются.
- **Скрытие секретов:** файлы состояния, кэш возможностей и диагностика не хранят исходные share-ссылки, пароли, токены, UUID или закрытые ключи.

## 4. Runtime-метрики

Собираются командой `ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-metrics`:
`free_space_bytes`, `available_memory_bytes`, `cache_bytes`, `cache_files`, `generation_count`, `temp_file_count`, `lock_file_count`, `log_bytes`, `routex_process_count`.
