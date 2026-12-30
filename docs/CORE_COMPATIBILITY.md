# Совместимость ядер RouteX и реестр возможностей

> **Область:** единое определение routing core, матрица возможностей и проверки совместимости перед переключением, реализованные в `singbox/core_probe.uc`, `singbox/core_registry.uc`, `singbox/core_capabilities.uc` и `components/core_switch.uc`.

## 1. Единый реестр возможностей

Все backend-модули (`singbox/generator.uc`, `singbox/config_verify.uc`, `components/core_switch.uc`, `config/validator.uc`, `diagnostics/runtime.uc`) используют единый реестр (`singbox/core_registry.uc`).

### Схема реестра (`schema_version: 1`)

- **Идентификация и runtime:** `core_name`, `engine`, `variant`, `binary_path`, `package_name`, `version`, `package_version`, `architecture`, `config_check_command`, `tags`, `ok`, `error`, `error_message`, `cache_hit`.
- **Флаги возможностей:** `supports_xhttp`, `supports_grpc`, `supports_websocket`, `supports_reality`, `supports_wireguard`, `supports_amneziawg`, `supports_hysteria2`, `supports_tuic`, `supports_warp`, `supports_tailscale`, `supports_rule_set`, `supports_fakeip`, `supports_dns_failover`, `supports_vless_encryption`, `legacy_independent_cache`.

### Кэширование и инвалидация

- Результаты проверки кэшируются в `/var/run/routex/core-capabilities.json` (только нечувствительные метаданные; секреты и содержимое UCI не сохраняются).
- При каждом обращении проверяется fingerprint активного бинарника (`binary_path`, `size`, `mtime`, `sha256`, `variant_marker`, `package_version`). Любое обновление бинарника, смена варианта или удаление автоматически инвалидирует кэш.
- `components/action.uc` и `components/core_switch.uc` также явно вызывают `invalidate_cache()` при каждой установке, смене или откате ядра.

## 2. Поддерживаемые ядра и матрица возможностей

| Возможность | `tachyon-core` (`0.7.7`) | `sing-box-extended` | Стандартный `sing-box` (`>= 1.12`) | `sing-box-tiny` (`>= 1.12`) |
|---|---|---|---|---|
| Транспорт `xhttp` | Да | Да | Нет | Нет |
| Шифрование VLESS PQ | Да | Да | Нет | Нет |
| `grpc` / `websocket` | Да | Да | Да | Да |
| TLS `reality` | Да | Да | Да (с `with_utls`) | Зависит от tag |
| `wireguard` / `warp` | Да | Да | Да | Нет |
| `amneziawg` | Да | Да | Нет | Нет |
| `hysteria2` / `tuic` | Да | Да | Да (с `with_quic`) | Нет (если нет `with_quic`) |
| `tailscale` | Да | Да | Только с tag `with_tailscale` | Нет |
| `rule_set` / `FakeIP` / `DNS failover` | Да | Да | Да | Да |

*Примечание: фактическое определение возможностей `sing-box` анализирует реальные `Tags:` из вывода `<binary> version`, а не полагается на статические значения по умолчанию.*

## 3. Классификация ошибок проверки

- `missing_core` — бинарник не найден.
- `corrupt_binary` — пустой файл, отсутствие права на выполнение или ненулевой код возврата `<binary> version`.
- `unsupported_arch` — неизвестная архитектура или несовпадение host/candidate.
- `unknown_version` — в выводе бинарника нет разбираемой версии.

## 4. Предварительная проверка и автоматический откат

При смене ядра `core_registry.guard_core_switch(target_opts, active_config, current_caps)__ проверяет кандидат относительно активной конфигурации **до остановки работающего ядра**:

1. Если активная конфигурация использует возможность, которой нет у целевого ядра (например, `xhttp` при переходе с `tachyon-core` на стандартный `sing-box`), переключение отклоняется с `allow_switch=false`, `stop_active_core=false`, `active_preserved=true`.
2. Если установка пакета или проверка `<binary> check -c` после переключения завершается ошибкой, `components/action.uc` автоматически восстанавливает сохранённые бинарник, маркер варианта и конфигурацию.

## 5. Проверка

Проверка через CLI:

```sh
ucode -L /usr/lib/routex /usr/lib/routex/diagnostics/runtime.uc get-core-capabilities
```

Автоматический набор: `tests/test_core_compatibility.sh` (проверен на Ubuntu и в QEMU VM OpenWrt `24.10.6` / `25.12.3`).
