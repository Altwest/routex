# RouteX Smart DPI Lab — Cancel, Retry & Race Soak Test Report (400 Cycles + 6 Race Scenarios)

- **Дата прогона:** 2026-12-26
- **Версия RouteX:** `3.2.24`
- **Тестовые окружения (disposable QEMU VM, `x86_64`, 512 MB RAM):**
  - **OpenWrt 24.10.6** (`6.6.127`, `opkg`, `nftables v1.1.1`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.12.22`, активная `RouteXTable`.
  - **OpenWrt 25.12.3** (`6.12.85`, `apk`, `nftables v1.1.6`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.13.21`, активная `RouteXTable`.
- **Объём прогона:** **50 циклов** × 4 типа job (`node_discovery`, `media_probe`, `transport_diagnostic`, `strategy_test`) = **200 циклов на каждой VM** (**400 циклов суммарно**) + 6 стресс-сценариев гонок (`R-01`…`R-06`).
- **Итоговый статус:** **`PASS`**

---

## 1. Найденные и исправленные дефекты (`SOAK-CANCEL-01`, `SOAK-CANCEL-02`)

| ID | Серьёзность | Описание дефекта | Исправление (`dpi_lab/lab.uc`) | Regression-тест | Статус |
|---|---|---|---|---|---|
| **SOAK-CANCEL-01** | **High** | `cancel_job(job_id)` безусловно перезаписывал статус **уже завершённого** (`completed`/`failed`/`timeout`) job на `cancelled` и запускал `sandbox.cleanup_all_stale()` (риск убить чужой активный sandbox при отмене старого `job_id`, а также гонка при одновременном `cancel` и естественном завершении worker-а). | Добавлен `is_terminal_job_status()`; при вызове `cancel_job()` на терминальном job или если worker успел завершить job до остановки, возвращается `{success: true, already_terminal: true, status: <true_status>}` без перезаписи и без лишнего cleanup. | `tests/test_dpi_lab_chaos_fixes.sh` (`[6] SOAK-CANCEL-01`) | **Fixed & Verified** |
| **SOAK-CANCEL-02** | **Medium** | `cancel_job(job_id)` не валидировал `job_id` на path traversal явной ошибкой `invalid_job_id` и не вызывал `prune_completed_jobs(20)` после отмены. | Добавлена проверка `common.valid_id(job_id)` (`error: "invalid_job_id"`) и вызов `prune_completed_jobs(20)` в конце `cancel_job()`. | `tests/test_dpi_lab_chaos_fixes.sh` (`cancel_traversal_rejected`) | **Fixed & Verified** |

---

## 2. Матрица сценариев (чередование в каждых 50 циклах на тип job)

В каждом блоке из 50 циклов (`node_discovery`, `media_probe`, `transport_diagnostic`, `strategy_test`) циклически выполнялись все 10 сценариев (по 5 раз каждый):

| Мод (`i % 10`) | Сценарий | Ожидаемое поведение | 24.10.6 | 25.12.3 |
|---|---|---|---|---|
| `0` | Штатное завершение | `completed`, `current_step == ""`, `heartbeat_at > 0` | **PASS** | **PASS** |
| `1` | `cancel` сразу после старта (`0 ms`) | `cancelled` (или `completed` при мгновенном финише), `0` orphan | **PASS** | **PASS** |
| `2` | `cancel` во время выполнения (`250 ms`) | `cancelled`, `RouteXLabSandbox` удалён, `0` orphan | **PASS** | **PASS** |
| `3` | Повторный `cancel` (2 раза подряд) | 2-й вызов возвращает `already_terminal: true`, статус неизменен | **PASS** | **PASS** |
| `4` | Немедленный повторный запуск после `cancel` | Запуск без ручного cleanup → `completed` | **PASS** | **PASS** |
| `5` | Запуск после предыдущего `failed` | Запуск без ручного cleanup → `completed` | **PASS** | **PASS** |
| `6` | Запуск после предыдущего `timeout` | Запуск без ручного cleanup → `completed` | **PASS** | **PASS** |
| `7` | Два конкурентных запуска (`start` + `start`) | Ровно `1` `success`, `1` отклонён (`job_already_running`/`job_start_in_progress`), затем `cancel` | **PASS** | **PASS** |
| `8` | `cancel` сразу после появления результата | `already_terminal: true`, статус остаётся `completed` (не перезаписан!) | **PASS** | **PASS** |
| `9` | `cancel` уже завершённой задачи (`last_completed_jid`) | `already_terminal: true`, статус остаётся `completed` | **PASS** | **PASS** |

---

## 3. Результаты 400 циклов и метрики по типам job

### 3.1. OpenWrt 24.10.6 (`6.6.127`, `opkg`)

| Тип job | Циклов | Completed | Cancelled | Ошибок (`err`) | `inv_fail` | Сред. время `cancel` | Сред. cleanup | Max lock wait |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `node_discovery` | 50 | 30 | 20 | **0** | **0** | 1349 ms | 115 ms | 429 ms |
| `media_probe` (`nfqws` 4900) | 50 | 30 | 20 | **0** | **0** | 1388 ms | 123 ms | 464 ms |
| `transport_diagnostic` (`nfqws2` 4950) | 50 | 30 | 20 | **0** | **0** | 1342 ms | 129 ms | 619 ms |
| `strategy_test` (`nfqws` 4900) | 50 | 30 | 20 | **0** | **0** | 1401 ms | 110 ms | 192 ms |
| **Итого** | **200** | **120** | **80** | **0** | **0** | — | — | **619 ms** |

### 3.2. OpenWrt 25.12.3 (`6.12.85`, `apk`)

| Тип job | Циклов | Completed | Cancelled | Ошибок (`err`) | `inv_fail` | Сред. время `cancel` | Сред. cleanup | Max lock wait |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `node_discovery` | 50 | 30 | 20 | **0** | **0** | 1393 ms | 114 ms | 355 ms |
| `media_probe` (`nfqws` 4900) | 50 | 30 | 20 | **0** | **0** | 1361 ms | 129 ms | 379 ms |
| `transport_diagnostic` (`nfqws2` 4950) | 50 | 30 | 20 | **0** | **0** | 1427 ms | 134 ms | 642 ms |
| `strategy_test` (`nfqws` 4900) | 50 | 30 | 20 | **0** | **0** | 1467 ms | 120 ms | 491 ms |
| **Итого** | **200** | **120** | **80** | **0** | **0** | — | — | **642 ms** |

---

## 4. Результаты стресс-сценариев гонок (`R-01`…`R-06`)

| ID | Сценарий гонки | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|---|
| **R-01** | 10 одновременных `transport_start` | **PASS** (`ok=1`, `rejected=9`) | **PASS** (`ok=1`, `rejected=9`) |
| **R-02** | 10 одновременных `transport_cancel` | **PASS** (`ok=10/10`, `orphans=0`, `locks=0`) | **PASS** (`ok=10/10`, `orphans=0`, `locks=0`) |
| **R-03** | `cancel` одновременно с естественным завершением | **PASS** (`status=completed`, `inv=0`) | **PASS** (`status=completed`, `inv=0`) |
| **R-04** | `cancel` одновременно с watchdog (`WATCHDOG_SEC=1`) | **PASS** (`status=cancelled`, `inv=0`) | **PASS** (`status=cancelled`, `inv=0`) |
| **R-05** | Повторный `start` в момент удаления старого job | **PASS** (`ok=true`, `inv=0`) | **PASS** (`ok=true`, `inv=0`) |
| **R-06** | `cancel` после реального `reboot` VM во время активного job | **PASS** (`already_terminal=true`, новый `start` успешен) | **PASS** (`already_terminal=true`, новый `start` успешен) |

---

## 5. Состояние процессов, ресурсов, nftables и UCI (до / после)

| Метрика / Инвариант | OpenWrt 24.10.6 (Baseline → Final) | OpenWrt 25.12.3 (Baseline → Final) |
|---|---|---|
| RAM avail | `395 800 KB` → `392 208 KB` | `395 344 KB` → `391 228 KB` |
| `/tmp` free | `245 480 KB` → `245 316 KB` (`-164 KB` O(1)) | `245 144 KB` → `244 984 KB` (`-160 KB` O(1)) |
| `/var/run/routex` | `4 KB` → `164 KB` | `12 KB` → `172 KB` |
| `jobs` / `sandbox` / `logs` | `20` / `0` / `20` (строгий O(1) cap) | `20` / `0` / `20` (строгий O(1) cap) |
| Процессы | `95` → `85` (`0` orphan workers/nfqws) | `96` → `98` (`0` orphan workers/nfqws) |
| `nftables` rules | `154` → **`154`** (`0` дрейфа, `RouteXLabSandbox` отсутствует) | `154` → **`154`** (`0` дрейфа, `RouteXLabSandbox` отсутствует) |
| Production `nfqws` (4000) / `nfqws2` (4300) / `sing-box` | **Все 3 живы** (`6408`, `6409`, `6410`) все 200 циклов | **Все 3 живы** (`9477`, `9478`, `9479`) все 200 циклов |
| `/etc/config/routex` MD5 | `3f6a177228c2aee60fc3e54cb85535f9` (**MATCH**) | `f4a541df74afd64f5f9e3c92dc260b31` (**MATCH**) |

---

## 6. Регрессионные тесты (после завершения всех циклов)

Все 8 требуемых наборов пройдены на `PASS`:
- `tests/test_dpi_lab_chaos_fixes.sh`: **`PASS=12 FAIL=0`** (включая `SOAK-01` и `SOAK-CANCEL-01`)
- `tests/test_dpi_lab_tproxy_isolation.sh`: **`PASS=6 FAIL=0`**
- `tests/test_dpi_lab_real_nfqueue.sh`: **`PASS=2 FAIL=0`**
- `tests/test_dpi_lab_foundation.sh`: **`PASS`**
- `tests/test_dpi_lab_transport.sh`: **`PASS`**
- `tests/test_dpi_lab_media_nodes.sh`: **`PASS`**
- `tests/test_luci_dpi_lab.mjs`: **`PASS`**
- `tests/test_acl.sh`: **`PASS`**

---

## 7. Итоговый вердикт

**Итоговый статус: `PASS`**

Все **400 циклов** (по 50 на каждый из 4 типов job на OpenWrt 24.10.6 и 25.12.3) и все **6 стресс-сценариев гонок (`R-01`…`R-06`)** пройдены с `0` ошибок и `0` нарушений инвариантов. Дефекты `SOAK-CANCEL-01/02` устранены и покрыты регрессией; все три production-демона (`nfqws`, `nfqws2`, `sing-box`), `RouteXTable` и `/etc/config/routex` остались полностью нетронутыми.
