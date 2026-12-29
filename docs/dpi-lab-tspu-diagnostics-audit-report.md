# Отчёт аудита diff и статического анализа: RouteX Smart DPI Lab (ТСПУ-диагностика)

- **Дата аудита:** 2026-12-25
- **Статус после Задачи 2 (исправление F-01…F-07):** **`PASS`** (все 7 замечаний F-01…F-07 исправлены и покрыты регрессионными тестами)

---

## 1. Проверенные файлы

### Новые файлы
- `routex/files/usr/lib/routex/dpi_lab/ipv6.uc`
- `routex/files/usr/lib/routex/dpi_lab/utls.uc`
- `routex/files/usr/lib/routex/dpi_lab/transport.uc`
- `routex/files/usr/lib/routex/dpi_lab/media_probe.uc`
- `routex/files/usr/lib/routex/dpi_lab/nodes.uc`
- `tests/test_dpi_lab_foundation.sh`
- `tests/test_dpi_lab_transport.sh`
- `tests/test_dpi_lab_media_nodes.sh`
- `tests/test_luci_dpi_lab.mjs`
- `docs/dpi-lab-tspu-diagnostics-adr.md`
- `docs/dpi-lab-tspu-diagnostics-final-report.md`

### Изменённые файлы
- `routex/files/usr/lib/routex/dpi_lab/sandbox.uc` (`+72/-29`)
- `routex/files/usr/lib/routex/dpi_lab/measurement.uc` (`+187/-19`)
- `routex/files/usr/lib/routex/dpi_lab/lab.uc` (`+460/-170`)
- `routex/files/usr/bin/routex-read` (`+1/-1`, read-only whitelist для `dpi_lab_action`)
- `luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js` (`+668/-19`)
- `luci-app-routex/root/usr/share/rpcd/acl.d/luci-app-routex.json` (проверен без изменений)
- `README.md`, `CHANGELOG.md`

---

## 2. Результаты статических проверок

| Проверка | Область | Результат | Подробности |
| --- | --- | :---: | --- |
| `ucode -c -o /dev/null` | Все `routex/files/**/*.uc` | **PASS** | `167 / 167` файлов (`UC_FAIL=0`) |
| `node --check` | `luci-app-routex/.../dpi_lab.js` | **PASS** | Синтаксис JS корректен |
| `bash -n` | `tests/test_dpi_lab_*.sh` | **PASS** | 3/3 скрипта корректны |
| `shellcheck` | `tests/test_dpi_lab_*.sh` | **PASS** | `0` ошибок и предупреждений |
| `sh tests/test_acl.sh` | `luci-app-routex.json` | **PASS** | Read/write разделение подтверждено |
| `node tests/test_luci_security.mjs` | `main.js`, `section.js`, ACL | **PASS** | URL schemes, XSS escaping, ACL |
| `node tests/test_luci_dpi_lab.mjs` | `dpi_lab.js` | **PASS** | Валидаторы, вкладка, polling, cancel, mobile CSS |

---

## 3. Проверка связей с существующими подсистемами

| Подсистема | Статус | Анализ взаимодействия |
| --- | :---: | --- |
| Quick / Smart / Full / Retest | **OK** | `intelligence.uc` и `best_strategy.uc` не изменялись; `start_test` по умолчанию использует `job_kind: "strategy_test"`; `transport_class` не смешивается со `score` (`0..100`). |
| History (`history.uc`) | **OK** | Модуль не изменялся; в записи добавлены обратно совместимые поля `family` и `families`. |
| Scheduler (`scheduler.uc`) | **OK** | Модуль не изменялся; `scheduler_tick` продолжает запускать `strategy_test`. |
| Safe Apply / Rollback (`recovery.uc`, `doctor`) | **OK** | Модуль не изменялся; новые диагностические режимы строго read-only и не вызывают `safe_apply` или `uci.commit`. |
| Service Check (`service_check_probe.uc`) | **OK** | Переиспользуется только read-only (`probe_dns`, `probe_tcp`). |
| Zapret / Zapret2 / ByeDPI | **OK** | `providers/zapret*` и `ByeDPI` не изменялись; песочница продолжает использовать очереди `4900` / `4950` и fwmark `0x40000000`. |
| `nftables` и `RouteXTable` | **OK** | `RouteXLabSandbox` использует раздельные `lab_targets_v4` и `lab_targets_v6` (последний создаётся только при `ipv6.supported === true`); `RouteXTable` не затрагивается. |
| Параллельные jobs | **OK** | Единый замок `find_active_job()` блокирует одновременный запуск любых двух jobs независимо от `job_kind`. |

---

## 4. Найденные ошибки и статус исправлений (F-01…F-07)

| ID | Приоритет | Статус | Изменённые файлы | Регрессионный тест | Результат |
| --- | :---: | :---: | --- | --- | :---: |
| **F-01** | Medium | **fixed** | `dpi_lab/sandbox.uc`, `dpi_lab/lab.uc` | `tests/test_dpi_lab_audit_fixes.sh` (п. 1) | **PASS** — удаляются только регулярные файлы `(tr_err\|mp_hdr\|mp_err)_<num>_<num>.tmp` в `RUN_DIR`; чужие файлы и симлинки не затрагиваются |
| **F-02** | Medium | **fixed** | `luci-app-routex/.../dpi_lab.js` | `tests/test_luci_dpi_lab.mjs` | **PASS** — добавлены селектор uTLS (allowlist, передаётся в `transport_start`) и выбор/поле стратегии Media probe (передаётся в `media_probe_start`) |
| **F-03** | Medium | **fixed** | `dpi_lab/nodes.uc`, `dpi_lab/lab.uc`, `dpi_lab.js` | `tests/test_dpi_lab_audit_fixes.sh` (п. 2), `tests/test_luci_dpi_lab.mjs` | **PASS** — проверены все 4 комбинации `use_dns` × `check_tcp443` и раздельные чекбоксы в LuCI |
| **F-04** | Medium | **fixed** | `luci-app-routex/.../dpi_lab.js` | `tests/test_luci_dpi_lab.mjs` | **PASS** — `renderJobStatusBanner` показывает `job.error` и `[watchdog]` для `failed`/`cancelled`/`timeout`/`stopped_resource_limit` с сохранением после reload/polling |
| **F-05** | Medium | **fixed** | `dpi_lab/transport.uc`, `dpi_lab/media_probe.uc`, `dpi_lab/nodes.uc`, `dpi_lab/lab.uc` | `tests/test_dpi_lab_audit_fixes.sh` (п. 3) | **PASS** — промежуточные `on_progress` обновляют `heartbeat_at`, `current_step`, `completed_steps`/`total_steps` |
| **F-06** | Low | **fixed** | `dpi_lab/transport.uc`, `dpi_lab/media_probe.uc` | `tests/test_dpi_lab_audit_fixes.sh` (п. 4) | **PASS** — при отсутствии `curl` в `PATH` возвращается `status: "unsupported"`, `reason: "curl_not_found"` (не `ipdrop`/`tcp_failure`/`tls_failure`) |
| **F-07** | Low | **fixed** | `luci-app-routex/.../dpi_lab.js`, `dpi_lab/lab.uc` | `tests/test_dpi_lab_audit_fixes.sh` (п. 5), `tests/test_luci_dpi_lab.mjs` | **PASS** — клиентский `isPrivateOrForbiddenIp` блокирует `::ffff:127.0.0.1`, `::ffff:192.168.x.x`, `::ffff:10.x.x.x`, `::ffff:7f00:1`, `100::1`; `build_overview()` использует TTL-кэш 30 с + принудительный `refresh: true` при загрузке/старте/cleanup |

### Подробности исходных замечаний (история аудита)

### [F-01 | Medium] Потенциальная утечка временных файлов `tr_err_*.tmp`, `mp_hdr_*.tmp`, `mp_err_*.tmp` при `SIGKILL` / `cancel` / `watchdog`
- **Файлы:** `dpi_lab/transport.uc` (`run_https_probe`), `dpi_lab/media_probe.uc` (`exec_range_probe`), `dpi_lab/sandbox.uc` (`cleanup_all_stale`).
- **Суть:** При штатном завершении `curl` временные файлы удаляются сразу после `capture_cmd()`. Однако при принудительном завершении worker-процесса (`cancel_job`, `stop_all_jobs`, `watchdog` -> `SIGTERM`/`SIGKILL`) во время выполнения `curl` файлы `tr_err_*.tmp`, `mp_hdr_*.tmp`, `mp_err_*.tmp` в `common.RUN_DIR` остаются на диске, так как `sandbox.cleanup_all_stale()` очищает только `common.SANDBOX_ROOT`.
- **Рекомендация:** Очищать `tr_err_*.tmp`, `mp_hdr_*.tmp`, `mp_err_*.tmp` внутри `sandbox.cleanup_all_stale()` (или размещать их в подкаталоге внутри `common.SANDBOX_ROOT`).

### [F-02 | Medium] Неподключённые поля UI: uTLS-профиль в «Транспортной диагностике» и стратегия в «Media probe»
- **Файл:** `luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js` (`state.diagForm`, `renderTspuTab`).
- **Суть:** В `state.diagForm` объявлены `trUtls: 'chrome'` и `mpStrategyOpt: ''`, но соответствующие элементы управления не отрендерены и значения `utls_profile` (в `transport_start`) и `strategy_opt` (в `media_probe_start`) не передаются в backend.
- **Рекомендация:** Либо добавить селекторы `utls_profile` / `strategy_opt` в UI и передавать их в RPC, либо убрать неиспользуемые поля из `state.diagForm`.

### [F-03 | Medium] Неочевидная связка чекбокса `DNS` с `check_tcp443` в «Обнаружении узлов»
- **Файлы:** `luci-app-routex/.../dpi_lab.js` (секция `node_discovery`), `dpi_lab/nodes.uc` (`discover_nodes`).
- **Суть:** В `dpi_lab.js` чекбокс `DNS` передаётся в параметр `check_tcp443: !!f.ndUseDns`, тогда как `nodes.uc` всегда выполняет DNS-резолв для переданных hostname и не принимает флаг `use_dns`. При снятой галочке `DNS` пользователь ожидает отключения DNS-резолва, но фактически отключается проверка TCP 443.
- **Рекомендация:** Разделить `use_dns` и `check_tcp443` в `nodes.uc` и `dpi_lab.js`.

### [F-04 | Medium] Отображение ошибки упавшего / прерванного watchdog job в секциях вкладки «ТСПУ и Транспорт»
- **Файл:** `luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js` (`renderTspuTab`).
- **Суть:** Если `transport_diagnostic`, `media_probe` или `node_discovery` завершились со статусом `failed` / `stopped_resource_limit` / `cancelled` (включая срабатывание watchdog), секции показывают только последний успешный `*_result` (или «Результатов диагностики пока нет»), не выводя `job.error` и статус неудачного запуска.
- **Рекомендация:** Добавить компактный баннер состояния `job.status` + `job.error` в каждую из трёх секций при `status === 'failed' || status === 'cancelled' || status === 'stopped_resource_limit'`.

### [F-05 | Medium] Отсутствие промежуточных обновлений `heartbeat_at` и шагов прогресса в длительных диагностических jobs
- **Файл:** `dpi_lab/lab.uc` (`execute_transport_job`, `execute_media_probe_job`, `execute_node_discovery_job`).
- **Суть:** Все три новых типа job выставляют `total_steps = 1` и обновляют `heartbeat_at` только на старте и в конце. При большом числе узлов (например, 32 узла с TCP 443 проверкой) или уменьшенном `ROUTEX_DPI_LAB_WATCHDOG_SEC` возможен ложный срабатывающий watchdog и отсутствие промежуточного прогресса в UI.
- **Рекомендация:** Передавать optional callback `on_progress(step_name)` в `run_diagnostic` / `discover_nodes` для обновления `heartbeat_at` и `current_step`.

### [F-06 | Low] Отсутствие явной проверки `cmd_exists("curl")` в `run_https_probe` и `exec_range_probe`
- **Файлы:** `dpi_lab/transport.uc`, `dpi_lab/media_probe.uc`.
- **Суть:** Если в окружении отсутствует бинарь `curl`, `run_https_probe` и `exec_range_probe` получают `curl_rc = 127` и классифицируют это как `ipdrop` / `tcp_failure`, вместо явной ошибки `curl_unavailable`.
- **Рекомендация:** Проверять `common.cmd_exists("curl")` до запуска пробы (аналогично `doh_query_type` и `nodes.uc:probe_tcp443`).

### [F-07 | Low] Неполный паритет клиентской валидации IPv6 в `dpi_lab.js` и повторные вызовы `detect_capability` на каждый poll `overview`
- **Файлы:** `dpi_lab.js` (`isPrivateOrForbiddenIp`), `dpi_lab/lab.uc` (`build_overview`).
- **Суть:**
  1. Клиентский `isPrivateOrForbiddenIp()` не отсекает IPv4-mapped IPv6 (`::ffff:127.0.0.1`) и не-глобальные IPv6 вне `2000::/3` (на backend `transport.is_public_routable_ip()` их **корректно блокирует**, т.е. обхода SSRF нет, но лучше выровнять клиентскую проверку).
  2. `build_overview()` вызывает `ipv6.detect_capability()` и `utls.get_capability()` на каждый 2.5-секундный poll — на слабых роутерах лучше кэшировать или не запускать внешние процессы при активном polling.

---

## 5. Потенциальные конфликты

- **Side-effect watchdog при вызове read-only `*_status`:** `find_active_job()` вызывается внутри `overview`, `job_status`, `transport_status`, `media_probe_status`, `node_discovery_status` и при обнаружении упавшего/зависшего worker выполняет `write_job()` и `sandbox.cleanup_all_stale()`. Это повторяет существующее поведение `overview`/`job_status` и работает через `rpcd` (от `root`), но должно учитываться при тестировании прав доступа.
- **Дополнительные изменения вне скоупа DPI Lab в рабочем дереве:** `git status` показывает ранее присутствовавшие локальные изменения в `install.sh`, `tests/test_install.sh`, `README.preview.html` — они не затрагивались в рамках задач DPI Lab.

---

## 6. План тестов для следующего этапа (Задача 2: реальные runtime-тесты жизненного цикла jobs)

На следующем этапе выполнить реальные runtime-проверки на Ubuntu/QEMU VM, OpenWrt 24.10.6 и OpenWrt 25.12.3:
1. Полный цикл `start -> status -> progress -> completed -> result` для всех 4 `job_kind` (`strategy_test`, `transport_diagnostic`, `media_probe`, `node_discovery`).
2. `cancel` во время активного выполнения каждого типа job + проверка отсутствия зависших дочерних процессов (`curl`, `nfqws2`), `RouteXLabSandbox` и временных файлов `*.tmp` (проверка **F-01**).
3. `watchdog` на `worker_stalled` (живой зависший worker) и `worker_exited` (`kill -9` аварийное завершение) для каждого типа job + повторный запуск нового job сразу после cleanup.
4. Проверка блокировки параллельного запуска (`job_already_running`) при любых комбинациях `job_kind`.
5. Проверка восстановления UI-состояния после перезагрузки страницы (активный job -> возобновление polling -> остановка после терминального статуса).
6. Проверка сохранности `/etc/config/routex` (MD5 до и после) и неизменности `RouteXTable`.
