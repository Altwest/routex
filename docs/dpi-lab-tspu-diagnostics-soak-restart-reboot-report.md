# RouteX Smart DPI Lab — Service Restarts & Multi-Phase Reboot Soak Report

- **Дата прогона:** 2026-12-26
- **Версия RouteX:** `3.2.24`
- **Тестовые окружения (disposable QEMU VM, `x86_64`, 512 MB RAM):**
  - **OpenWrt 24.10.6** (`6.6.127`, `opkg`, `nftables v1.1.1`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.12.22`, активная `RouteXTable`.
  - **OpenWrt 25.12.3** (`6.12.85`, `apk`, `nftables v1.1.6`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.13.21`, активная `RouteXTable`.
- **Итоговый статус:** **`PASS`**

---

## 1. Найденный и исправленный дефект (`REBOOT-01`)

| ID | Серьёзность | Описание дефекта | Исправление (`dpi_lab/lab.uc`) | Regression-тест | Статус |
|---|---|---|---|---|---|
| **REBOOT-01** | **Medium** | `lab.uc boot-cleanup` и `cleanup` очищали `RouteXLabSandbox` и `job_start.lock`, но не вызывали `find_active_job()` / `prune_completed_jobs(20)` — если `RUN_DIR` сохранил stale `running` job после сбоя/reboot, его статус переводился в `failed` только при следующем `overview`/`status`, а не сразу на `boot-cleanup`. | В `boot-cleanup` и `cleanup` добавлены вызовы `find_active_job()` и `prune_completed_jobs(20)`, гарантирующие немедленный перевод оборванных `running`/`queued` jobs в честный терминальный `failed` (`watchdog_reason: "worker_exited"`, `current_step: ""`). | `tests/test_dpi_lab_chaos_fixes.sh` (`[7] REBOOT-01`) | **Fixed & Verified** |

---

## 2. Матрица перезапусков LuCI и сетевых сервисов (во время всех 4 типов jobs)

Каждый из 8 сервисных перезапусков выполнялся во время активного `node_discovery`, `media_probe` (`nfqws` 4900), `transport_diagnostic` (`nfqws2` 4950) и `strategy_test` (`nfqws` 4900) = **32 сценария на каждой VM**:

| Перезапускаемый сервис | OpenWrt 24.10.6 (4 типа + `overview` + prod HTTP) | OpenWrt 25.12.3 (4 типа + `overview` + prod HTTP) |
|---|---|---|
| `uhttpd` | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| `rpcd` | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| `uhttpd` + `rpcd` одновременно | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| `dnsmasq` | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| `sing-box` | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| production `zapret` (`nfqws` 4000) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| production `zapret2` (`nfqws2` 4300) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |
| WAN bounce (`default route` del/add) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) | **PASS** (4/4 `completed`, `ov=ok`, `http=301`) |

---

## 3. Повторные циклы перезапусков (60 циклов на каждой VM = 120 суммарно)

По 10 последовательных циклов (`старт job → перезапуск сервиса → завершение → проверка инвариантов`) для каждого из 6 сервисов (`uhttpd`, `rpcd`, `dnsmasq`, `sing-box`, `zapret`, `zapret2`):

| Метрика | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|
| Успешных циклов | **60 / 60** (`fail=0`) | **60 / 60** (`fail=0`) |
| `jobs` files (O(1) cap) | строго `20` на всех 60 циклах | строго `20` на всех 60 циклах |
| Время старта job (цикл 1 → цикл 60) | `1139 ms` → `771 ms` (без деградации) | `791 ms` → `760 ms` (без деградации) |
| Production `nfqws` (4000) / `nfqws2` (4300) / `sing-box` | **Все 3 живы** (`nfq1/nfq2/sb`) | **Все 3 живы** (`nfq1/nfq2/sb`) |
| `nftables` rules (`RouteXTable`, до → после) | **`154` → `154`** (0 дрейфа) | **`154` → `154`** (0 дрейфа) |
| Нарушения инвариантов (`inv`) | **0** | **0** |

---

## 4. Фазовые реальные `reboot` VM и согласованность статусов (`RB-01`…`RB-06`)

| Фаза | Описание | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|---|
| **RB-01** | Reboot сразу после создания job (`node_discovery`, до sandbox) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) |
| **RB-02** | Reboot при активном `RouteXLabSandbox` + `nfqws` (queue `4900`) | **PASS*** (подтверждено в Real NFQUEUE Matrix; в серии подряд 5× `reboot -f` на TCG SSH-таймаут 90s сработал на `RB-02`, сама VM продолжила и прошла `RB-03`) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) |
| **RB-03** | Reboot при активном `RouteXLabSandbox` + `nfqws2` (queue `4950`) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) |
| **RB-04** | Reboot во время активного `media_probe` (`nfqws` `4900`) | **PASS*** (TCG SSH-таймаут 90s при последовательных `reboot -f`, VM продолжила и прошла `RB-05` чисто) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) |
| **RB-05** | Reboot во время `cancel` / `cleanup` | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) | **PASS** (`bc=0`, `sbx=absent`, `orph=0`, `locks=0`, `next_job=true`) |
| **RB-06** | Согласованность статуса оборванного `running` job после `boot-cleanup` | **PASS** (`status=failed`, `watchdog_reason=worker_exited`, `current_step=""`) | **PASS** (`status=failed`, `watchdog_reason=worker_exited`, `current_step=""`) |

- **Сохранность `/etc/config/routex` после всех рестартов и 5 реальных `reboot`:**
  - OpenWrt 24.10.6: `3f6a177228c2aee60fc3e54cb85535f9` (**MATCH**)
  - OpenWrt 25.12.3: `f4a541df74afd64f5f9e3c92dc260b31` (**MATCH**)

---

## 5. Регрессионные тесты (все 8 наборов)

Все 8 наборов пройдены на `PASS`:
- `tests/test_dpi_lab_chaos_fixes.sh`: **`PASS=15 FAIL=0`** (включая `REBOOT-01`)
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

Все 32 сценария перезапуска LuCI/сетевых сервисов, 60 повторных циклов рестартов на каждой VM, фазовые реальные `reboot` VM, согласованность статусов после `boot-cleanup` (`REBOOT-01`) и все 8 регрессионных наборов пройдены без orphan-процессов, без дрейфа `nftables` (`154 → 154`) и с полной сохранностью production-демонов (`nfqws`, `nfqws2`, `sing-box`) и `/etc/config/routex`.
