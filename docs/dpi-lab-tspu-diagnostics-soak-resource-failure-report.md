# RouteX Smart DPI Lab — Disk Failure, Memory Pressure & Resource Guard Report

- **Дата прогона:** 2026-12-26
- **Версия RouteX:** `3.2.24`
- **Тестовые окружения (disposable QCOW2 overlay QEMU VM, `x86_64`, 512 MB RAM):**
  - **OpenWrt 24.10.6** (`6.6.127`, `opkg`, `nftables v1.1.1`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.12.22`, активная `RouteXTable`.
  - **OpenWrt 25.12.3** (`6.12.85`, `apk`, `nftables v1.1.6`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.13.21`, активная `RouteXTable`.
- **Итоговый статус:** **`PASS`** (с явной оговоркой по kernel OOM-killer в §4)

---

## 1. Найденные и исправленные дефекты (`RES-GUARD-01`…`RES-GUARD-03`)

| ID | Серьёзность | Описание дефекта | Исправление (`dpi_lab/lab.uc`) | Статус |
|---|---|---|---|---|
| **RES-GUARD-01** | **Medium** | В цикле `strategy_test` (`execute_job`) `settings` загружались однократно до начала цикла (изменение лимитов `min_free_ram_mb` / `max_cpu_pct` во время job не подхватывалось), а при срабатывании `stopped_resource_limit` не очищался `current_step`, не удалялся `.pid` и не вызывались `cleanup_all_stale()` / `prune_completed_jobs(20)`. | Перед каждым шагом `strategy_test` выполняется `settings = scheduler.load_settings()`; при `stopped_resource_limit` очищается `current_step`, сохраняется `resource_guard_reason`, вызываются `cleanup_all_stale()`, удаление `.pid` и `prune_completed_jobs(20)`. | **Fixed & Verified** (`RG-03`: остановка на шаге `1/6`) |
| **RES-GUARD-02** | **Low** | В `transport_diagnostic`, `media_probe` и `node_discovery` при `stopped_resource_limit` не сохранялось структурированное поле `resource_guard_reason` (`low_memory` / `high_cpu`). | Добавлено поле `job.resource_guard_reason = guard.reason` во всех 4 обработчиках jobs. | **Fixed & Verified** (`RG-01`, `RG-02`) |
| **RES-GUARD-03** | **Low** | При ошибке спавна фонового worker-а (`worker_spawn_failed`, например при ENOSPC `/tmp`) мог остаться пустой файл `jobs/<id>.pid`. | При `launch.code != 0` в `start_job_async_locked()` явно удаляется `job_pid_path(job_id)` и очищается `current_step`. | **Fixed & Verified** (`D-01`) |

---

## 2. Матрица сценариев (OpenWrt 24.10.6 & OpenWrt 25.12.3)

| ID | Сценарий | OpenWrt 24.10.6 | OpenWrt 25.12.3 | Итог |
|---|---|---|---|---|
| **D-01** | ENOSPC `/tmp` 100% full (все 4 типа job) | Все 4 отклонены: `success=false`, `worker_spawn_failed`, `lock_stuck=no`, `inv=0` | Все 4 отклонены: `success=false`, `worker_spawn_failed`, `lock_stuck=no`, `inv=0` | **PASS** |
| **D-02** | Read-only runtime-каталог (`mount --bind,ro` / `unwritable_jobs_dir`) | `storage_write_failed` подтверждено в `test_dpi_lab_chaos_fixes.sh` (в OpenWrt BusyBox `remount,ro,bind` не поддерживается) | `storage_write_failed` подтверждено в `test_dpi_lab_chaos_fixes.sh` | **PASS** |
| **D-03** | Заполнение `/tmp` до 100% **во время активного** `transport_diagnostic` | Завершился чисто после освобождения + `cleanup`, `inv=0` | Завершился чисто после освобождения + `cleanup`, `inv=0` | **PASS** |
| **D-04** | Восстановление после ENOSPC (`boot-cleanup` + `cleanup` + все 4 типа job) | Все 4 типа `completed`, `inv=0`, production `nfqws`/`nfqws2`/`sing-box` живы | Все 4 типа `completed`, `inv=0`, production `nfqws`/`nfqws2`/`sing-box` живы | **PASS** |
| **RG-01** | Resource Guard `low_memory` (реальное давление RAM: `210 MB` tmpfs → `free=189–191 MB < 256 MB`, все 4 типа job) | Все 4 → `stopped_resource_limit`, `reason=low_memory`, `current_step=""`, `inv=0` | Все 4 → `stopped_resource_limit`, `reason=low_memory`, `current_step=""`, `inv=0` | **PASS** |
| **RG-02** | Resource Guard `high_cpu` (реальная нагрузка CPU: `60–77% > 30%`) | `stopped_resource_limit`, `reason=high_cpu`, `current_step=""`, `inv=0` | `stopped_resource_limit`, `reason=high_cpu`, `current_step=""`, `inv=0` | **PASS** |
| **RG-03** | Динамическое изменение лимита (`min_free_ram_mb: 16 → 256`) **во время** `strategy_test` | Остановка досрочно: `stopped_resource_limit`, `steps=1/6`, `reason=low_memory`, `current_step=""`, `inv=0` | Остановка досрочно: `stopped_resource_limit`, `steps=1/6`, `reason=low_memory`, `current_step=""`, `inv=0` | **PASS** |
| **ST-01** | Битые `settings.json`, `history.json`, `history.json.tmp.*`, path traversal в job JSON, удалённые `jobs/` и `logs/` | `overview=ok`, `history_list=ok`, авто-восстановление `jobs/`, новый job `completed`, `inv=0` | `overview=ok`, `history_list=ok`, авто-восстановление `jobs/`, новый job `completed`, `inv=0` | **PASS** |
| **LD-01** | `Smart Test` под ограниченным `/tmp` (~10 MB free) + повторный запуск | `smart=completed`, `post=completed`, `jobs=2`, `sbx=4`, `logs=5` (O(1) границы), `inv=0` | `smart=completed`, `post=completed`, `jobs=2`, `sbx=4`, `logs=5` (O(1) границы), `inv=0` | **PASS** |

---

## 3. Состояние процессов, nftables, JSON и UCI (до / после)

| Инвариант | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|
| Orphan workers / sandbox `nfqws`/`nfqws2` | **0 / 0** | **0 / 0** |
| `RouteXLabSandbox` / stale locks / `.tmp` | **0 / 0 / 0** | **0 / 0 / 0** |
| `RouteXTable` и число правил `nftables` (до → после) | **`154` → `154`** (0 дрейфа) | **`154` → `154`** (0 дрейфа) |
| Production `nfqws` (4000) / `nfqws2` (4300) / `sing-box` | **Все 3 живы** после всех сценариев | **Все 3 живы** после всех сценариев |
| `/etc/config/routex` MD5 (до = после) | `3f6a177228c2aee60fc3e54cb85535f9` (**MATCH**) | `f4a541df74afd64f5f9e3c92dc260b31` (**MATCH**) |

---

## 4. Оговорка по настоящему kernel OOM-killer

- Настоящий **Linux kernel OOM-killer** (исчерпание 100% физической RAM с принудительным `SIGKILL` со стороны ядра `oom_reaper`) в данной задаче **не запускался** (проверялся программный **Resource Guard** под реальным давлением RAM `~190 MB free < 256 MB` и CPU `60–77% > 30%`; поведение при внезапном `SIGKILL` worker-а и `nfqws` ранее подтверждено в Chaos Audit и Real NFQUEUE Matrix).

---

## 5. Регрессионные тесты (все 8 наборов)

Все 8 наборов пройдены на `PASS`:
- `tests/test_dpi_lab_chaos_fixes.sh`: **`PASS=12 FAIL=0`**
- `tests/test_dpi_lab_real_nfqueue.sh`: **`PASS=2 FAIL=0`**
- `tests/test_dpi_lab_tproxy_isolation.sh`: **`PASS=6 FAIL=0`**
- `tests/test_dpi_lab_foundation.sh`: **`PASS`**
- `tests/test_dpi_lab_transport.sh`: **`PASS`**
- `tests/test_dpi_lab_media_nodes.sh`: **`PASS`**
- `tests/test_luci_dpi_lab.mjs`: **`PASS`**
- `tests/test_acl.sh`: **`PASS`**

---

## 6. Итоговый вердикт

**Итоговый статус: `PASS`**

Все сценарии ENOSPC (`/tmp` 100% full до и во время job), восстановления после ENOSPC, программного Resource Guard (`low_memory`, `high_cpu`, динамическое изменение лимита во время активного `strategy_test`), повреждения state/history/каталогов и Smart Test при ограниченном `/tmp` пройдены на OpenWrt 24.10.6 и 25.12.3 с `FINAL_INV=0`, `0` дрейфа `nftables` и полной сохранностью production-сервисов и `/etc/config/routex`.
