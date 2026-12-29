# RouteX Smart DPI Lab — Формальные JSON-контракты (Backend ↔ LuCI)

- **Версия контракта (`schema_version`):** `1`
- **Версия RouteX:** `3.2.24`
- **Точки входа:**
  - Read-only RPC: `/usr/bin/routex-read dpi_lab_action '<json>'`
  - Write RPC: `/usr/bin/routex-config dpi_lab_action '<json>'`
  - CLI entrypoint: `ucode -L /usr/lib/routex /usr/lib/routex/dpi_lab/lab.uc action '<json>'`
- **Формальные JSON Schema (Draft 2020-12):** [docs/schemas/dpi-lab/](schemas/dpi-lab/)
  - `generic-error.schema.json`
  - `overview.schema.json`
  - `job-status.schema.json`
  - `job-result.schema.json`
  - `transport.schema.json`
  - `media-probe.schema.json`
  - `node-discovery.schema.json`
  - `management.schema.json`
  - `diagnostics-export.schema.json`

---

## 1. Версионирование и совместимость (`schema_version`)

- Каждый JSON-ответ DPI Lab (как успешный, так и ошибочный, включая CLI-команды `action`, `stop`, `boot-cleanup`, `cleanup`, `overview`) содержит поле верхнего уровня:
  ```json
  { "schema_version": 1 }
  ```
- **Обратная совместимость:** LuCI (`dpi_lab/rpc.js`) принимает ответы старого backend **без** поля `schema_version` без предупреждений и ошибок.
- **Прямая совместимость:** при получении неизвестного `schema_version` (отличного от `1`) LuCI выводит однократное некритичное предупреждение (`ui.addNotification(..., 'warning')`) и продолжает работу без падения страницы.
- **Guard `routex-read`:** при отклонении неразрешённого action на уровне общего ACL-фильтра `/usr/bin/routex-read` возвращается `{"success":false,"error":"permission_denied"}` (exit code `1`), который LuCI также корректно обрабатывает.

---

## 2. Общие ограничения и перечисления (Enums)

- **Максимальный размер RPC-аргумента:** `65536` байт (`routex-read` / `routex-config`).
- **Лимиты входных полей:**
  - `domain`: `3..253` символов, без IP-литералов, без `.local`/`.lan`/`localhost`, без shell-метасимволов;
  - `url` (`media_probe_start`): до `4096` байт, только `https://`, порт `443`, без shell-метасимволов;
  - `strategy_opt`: до `512` байт, без `; & | \` $ < > ( ) # " ' \ \n \r`;
  - `manual_nodes` / `import_text`: до `4096` байт, не более `50` записей; `max_nodes`: `1..32`;
  - `utls_profile`: allowlist `["chrome", "android", "ios", "safari", "firefox", "edge"]`.
- **Job kinds (`job_kind`):** `"strategy_test" | "transport_diagnostic" | "media_probe" | "node_discovery"`.
- **Job statuses (`status`):**
  - Активные: `"queued" | "running" | "cancelling"`.
  - Терминальные: `"completed" | "failed" | "cancelled" | "timeout" | "stopped_resource_limit"`.
- **Lab status (`overview.status`):** `"idle" | "running" | "cleanup_required"`.
- **IPv6 capability (`ipv6.status`):** `"supported" | "not_configured" | "unsupported" | "error"`.
- **Transport classes (`class[]`):** `"open" | "sni" | "freeze" | "ipdrop" | "tlsstall" | "inconclusive"`.
- **Transport recommendations:** `"none" | "strategy" | "change_node" | "strategy_or_change_node" | "tunnel" | "retry_later"`.
- **Media probe `data_phase`:** `"complete" | "partial" | "data_stall" | "sabr_ump_control_response" | "expired_url" | "tls_failure" | "tcp_failure" | "unsupported" | "inconclusive"`.
- **Node discovery `kind`:** `"google" | "ggc" | "unknown" | "fake_ip" | "local_forbidden"`.
- **Node discovery `tcp443`:** `"reachable" | "unreachable" | "not_tested"`.

---

## 3. Полный реестр DPI Lab API (`dispatch.uc`)

### 3.1. Read-only API (`/usr/bin/routex-read` и `/usr/bin/routex-config`)

| Action | Request JSON | Response JSON (обязательные поля) | Необязательные / `null` поля | Схема |
|---|---|---|---|---|
| `overview` / `status` | `{"action":"overview","refresh":false}` (`refresh` bool, опц.) | `schema_version`, `success`, `status`, `active_job`, `last_job`, `sandbox`, `ipv6`, `utls`, `capabilities`, `capabilities_cached`, `settings`, `scheduler_state`, `counts`, `top_strategy`, `overall_score`, `services_count`, `comparison`, `restore_points` | `active_job`, `last_job`, `top_strategy` могут быть `null` | `overview.schema.json` |
| `services_list` | `{"action":"services_list"}` | `schema_version`, `success`, `services` (array) | — | `management.schema.json` |
| `catalog_list` | `{"action":"catalog_list"}` | `schema_version`, `success`, `catalog` (`{zapret:[], zapret2:[]}`) | — | `management.schema.json` |
| `comparison` | `{"action":"comparison"}` | `schema_version`, `success`, `comparison` (array) | — | `management.schema.json` |
| `history_list` | `{"action":"history_list","limit":100}` (`limit`, `service_id`, `component` опц.) | `schema_version`, `success`, `history` (array) | — | `management.schema.json` |
| `history_get` | `{"action":"history_get","id":"<id>"}` | `schema_version`, `success`, `entry` | `entry`: object или `null` | `management.schema.json` |
| `settings_get` | `{"action":"settings_get"}` | `schema_version`, `success`, `settings`, `scheduler_state` | — | `management.schema.json` |
| `restore_points` | `{"action":"restore_points"}` | `schema_version`, `success`, `restore_points` (array) | — | `management.schema.json` |
| `job_status` | `{"action":"job_status","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `job` | `job`: object или `null` (при отсутствии активного/найденного job) | `job-status.schema.json` |
| `transport_status` | `{"action":"transport_status","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `job` | `job`: object (`job_kind="transport_diagnostic"`) или `null` | `job-status.schema.json` |
| `transport_result` | `{"action":"transport_result","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `result` | `job_id`, `status` (при запросе по `job_id`); `result`: `transport_result` или `null` | `job-result.schema.json`, `transport.schema.json` |
| `media_probe_status` | `{"action":"media_probe_status","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `job` | `job`: object (`job_kind="media_probe"`) или `null` | `job-status.schema.json` |
| `media_probe_result` | `{"action":"media_probe_result","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `result` | `job_id`, `status`; `result`: `media_probe_result` или `null` | `job-result.schema.json`, `media-probe.schema.json` |
| `node_discovery_status` | `{"action":"node_discovery_status","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `job` | `job`: object (`job_kind="node_discovery"`) или `null` | `job-status.schema.json` |
| `node_discovery_result` | `{"action":"node_discovery_result","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success`, `result` | `job_id`, `status`; `result`: `node_discovery_result` или `null` | `job-result.schema.json`, `node-discovery.schema.json` |
| `diagnostics_export` | `{"action":"diagnostics_export","kind":"all\|overview\|transport\|media_probe\|node_discovery","data":{...}}` (`data` опц.) | `schema_version`, `success`, `redacted`, `kind`, `exported_at`, `data`, `json_report`, `text_report` | **Только `/usr/bin/routex-read`** (запрещён через `/usr/bin/routex-config` с ошибкой `read_only_action`); не читает `/etc/config/routex` и не меняет состояние | `diagnostics-export.schema.json` |

> **Примечание по `job_result`:** отдельного action `job_result` в `dispatch.uc` нет. Результаты `strategy_test` возвращаются в `job.results` внутри `job_status` и в `history_list`/`comparison`, а для диагностических jobs используются `transport_result`, `media_probe_result` и `node_discovery_result`.

---

### 3.2. Job Lifecycle Write API (только `/usr/bin/routex-config`)

| Action | Request JSON | Response JSON (успех) | Основные ошибки |
|---|---|---|---|
| `start_test` | `{"action":"start_test","mode":"quick\|smart\|full\|retest","services":[...],"components":[...]}` | `schema_version`, `success:true`, `job_id`, `job` | `job_already_running`, `job_start_in_progress`, `invalid_job_kind`, `storage_write_failed`, `worker_spawn_failed` |
| `cancel_test` | `{"action":"cancel_test","job_id":"<id>"}` (`job_id` опц.) | `schema_version`, `success:true`, `already_terminal`, `status`, `job_id` (опц.), `worker_stopped`, `skipped_reused_pid`, `cleanup` | `invalid_job_id` |
| `transport_start` | `{"action":"transport_start","domain":"...","ip":"...","component":"...","strategy_id":"...","strategy_opt":"...","utls_profile":"...","volume_url":"...","force_volume_probe":false}` | `schema_version`, `success:true`, `job_id`, `job` | `job_already_running`, `invalid_domain`, `ssrf_blocked_ip`, `unsupported_utls_profile`, `storage_write_failed` |
| `transport_cancel` | `{"action":"transport_cancel","job_id":"<id>"}` | Аналогично `cancel_test` | `invalid_job_id` |
| `media_probe_start` | `{"action":"media_probe_start","url":"https://...","bytes":262144,"family":"ipv4\|ipv6","component":"...","strategy_id":"...","strategy_opt":"...","utls_profile":"...","timeout_sec":20}` | `schema_version`, `success:true`, `job_id`, `job` | `job_already_running`, `url_too_long`, `invalid_media_url`, `unsupported_utls_profile`, `storage_write_failed` |
| `media_probe_cancel` | `{"action":"media_probe_cancel","job_id":"<id>"}` | Аналогично `cancel_test` | `invalid_job_id` |
| `node_discovery_start` | `{"action":"node_discovery_start","manual_nodes":[...],"import_text":"...","use_dns":true,"use_conntrack":true,"check_tcp443":true,"max_nodes":12}` | `schema_version`, `success:true`, `job_id`, `job` | `job_already_running`, `storage_write_failed` |
| `node_discovery_cancel` | `{"action":"node_discovery_cancel","job_id":"<id>"}` | Аналогично `cancel_test` | `invalid_job_id` |
| `stop_all` | `{"action":"stop_all","reason":"api_stop"}` | `schema_version`, `success`, `stopped_jobs` (array), `skipped_reused_pids` (int), `cleanup` (object) | — |

---

### 3.3. Config, Maintenance & Recovery Write API (только `/usr/bin/routex-config`)

| Action | Request JSON | Response JSON | Основные ошибки |
|---|---|---|---|
| `cleanup` | `{"action":"cleanup"}` | `schema_version`, `success:true`, `removed_data_tmp` (int), `cleanup` (object) | — |
| `service_upsert` | `{"action":"service_upsert","service":{...}}` | `schema_version`, `success`, `error` (`string\|null`), `services` (array) | `invalid_service`, `storage_write_failed` |
| `service_remove` | `{"action":"service_remove","service_id":"<id>"}` | `schema_version`, `success`, `error` (`string\|null`), `services` (array) | `invalid_service_id`, `cannot_remove_builtin`, `storage_write_failed` |
| `history_clear` | `{"action":"history_clear"}` | `schema_version`, `success`, `error` (`string\|null`) | `storage_write_failed` |
| `settings_save` | `{"action":"settings_save","settings":{...}}` | `schema_version`, `success`, `error` (`string\|null`), `settings` (object) | `storage_write_failed` |
| `safe_apply` | `{"action":"safe_apply","component":"...","strategy_id":"...","strategy_opt":"...","service_id":"...","section_name":"...","create_per_service":true}` | `schema_version`, `success`, `error` (`string\|null`), `result` (object) | `job_already_running`, `safe_apply_failed` |
| `rollback` | `{"action":"rollback","backup_id":"<id>","reason":"...","component":"..."}` | `schema_version`, `success`, `error` (`string\|null`), `result` (object) | `job_already_running`, `rollback_failed` |
| `scheduler_tick` | `{"action":"scheduler_tick"}` | Если не пора: `schema_version`, `success:true`, `ran:false`, `reason`; если запущен: ответ `start_test` | `job_already_running`, `storage_write_failed` |

---

### 3.4. Error Responses

Все ошибки DPI Lab (`dispatch.uc`) соответствуют `generic-error.schema.json`:
```json
{
  "schema_version": 1,
  "success": false,
  "error": "unknown_action",
  "action": "foo"
}
```
Типовые коды ошибок:
- `invalid_json` — невалидный JSON во входном аргументе;
- `invalid_request` — входной JSON не является объектом;
- `unknown_action` — неизвестное значение `action`;
- `invalid_job_id` — `job_id` не проходит `common.valid_id()` (включая path traversal `../`);
- `invalid_job_kind`, `invalid_domain`, `ssrf_blocked_ip`, `url_too_long` — ошибки валидации;
- `job_already_running`, `job_start_in_progress` — конфликт параллельного запуска;
- `transport_job_not_found`, `media_probe_job_not_found`, `node_discovery_job_not_found`;
- `storage_write_failed`, `worker_spawn_failed`, `safe_apply_failed`, `rollback_failed`;
- `permission_denied` — отказ `/usr/bin/routex-read` при попытке вызвать write-action.

Ошибки **не содержат** секретов, приватных ключей и ссылок подписок (`vless://`, `vmess://`, `trojan://`, `ss://`, `hysteria2://`).

---

## 4. История версий контракта

- **`schema_version: 1` (RouteX `3.2.24`):**
  - унифицировано присутствие `schema_version: 1` во всех успешных и ошибочных ответах DPI Lab (`dispatch.uc` и CLI `lab.uc`);
  - добавлены формальные JSON Schema в `docs/schemas/dpi-lab/`;
  - добавлена прямая и обратная совместимость `schema_version` в LuCI (`dpi_lab/rpc.js`).
