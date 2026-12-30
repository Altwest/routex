# Конвейер обновлений RouteX

> **Область:** жизненный цикл обновления списков и подписок на основе поколений, реализованный в `components/updates.uc`, `components/list_update.uc`, `components/subscription_update.uc`, `service/list_generation.uc` и `service/list_diagnostics.uc`.

## 1. Машина состояний поколения

Каждая операция обновления отслеживает явные поколения в `/etc/routex/list-generation-state.json`:

```text
desired
  → staged
  → validated
  → published   (nft_published)
  → reloaded    (service_reloaded)
  → applied
```

Ветка ошибки на любом этапе:

```text
failed
  → rollback
  → предыдущее поколение остаётся активным
```

## 2. Ответственность этапов

| Этап | Ответственность | При ошибке |
|---|---|---|
| `desired` | Назначает уникальный `generation_id`, вычисляет детерминированный `config_hash` по очищенным секциям/источникам/rule-set и сохраняет `previous_generation_id` | Операция прерывается до изменения состояния |
| `staged` | Проверяет место на диске и доступную RAM (`resource_manager.uc`), загружает данные вне блокировок во временные файлы операции, проверяет размер и кодировку | Помечает `failed`, удаляет временные/stage-файлы; `applied` не меняется |
| `validated` | Разбирает и проверяет синтаксис, схемы rule-set/подписок и совместимость routing core | Помечает `failed` (`validation_failed` / `parse_failed`); `applied` не меняется |
| `published` (`nft_published`) | Захватывает блокировку и публикует новые nft-наборы через shadow-поколение (`nft/shadow_publish.uc`) | Удаляет shadow-наборы, сохраняет live-наборы, помечает `failed` с `rollback=success` |
| `reloaded` (`service_reloaded`) | Перезагружает сервис маршрутизации через procd и проверяет состояние runtime | Возвращает предыдущее рабочее состояние и помечает `failed` |
| `applied` | Переводит поколение в `applied` **только** при `validation_result == "ok"` и `nft_result == "ok"` (а reload равен `ok` или `skipped`) | Инвариант публикации отклоняет неполные поколения |

## 3. Формат структурированной диагностики

Каждая ошибка записывает очищенную от секретов запись в `/etc/routex/list-diagnostics.json` и `logread`:

```text
operation_id=<component>-<epoch>-<seq>
component=lists|subscriptions|components
section=<section-name>
stage=download|checksum|parse|validate|stage|lock_wait|nft_publish|service_reload|rollback|cleanup
attempt=<n>
exit_code=<int>
reason=source_unavailable|download_timeout|checksum_mismatch|parse_failed|validation_failed|lock_timeout|nft_command_failed|nft_timeout|reload_failed|rollback_failed|cleanup_failed|state_corrupted|insufficient_space|insufficient_memory|oversize
rollback=success|failed|not_needed
generation_id=<gen-id>
```

## 4. Политика повторных попыток и backoff

- Временные ошибки загрузки, сети и timeout повторяются ограниченное число раз с backoff (`components/update_retry.uc`), при этом сохраняется тот же `operation_id`, а `attempt` увеличивается.
- Детерминированные ошибки клиента и валидации (`400`/`401`/`403`/`404`, `oversize`, `insufficient_space`, `insufficient_memory`) завершаются сразу, без бесполезных повторов.
- Неполные загрузки и неудачные staging-артефакты удаляются немедленно и никогда не переводятся в активное состояние.
