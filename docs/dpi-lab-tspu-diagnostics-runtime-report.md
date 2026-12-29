# Отчёт реальных runtime-тестов жизненного цикла jobs: RouteX Smart DPI Lab

- **Дата:** 2026-12-25
- **Стенды:** Disposable QCOW2 overlay VM (исходные образы VM и `/etc/config/routex` не изменялись):
  - **OpenWrt 24.10.6** (`x86_64`, `Linux 6.6.127`, `opkg`, `nftables v1.1.1`)
  - **OpenWrt 25.12.3** (`x86_64`, `Linux 6.12.85`, `apk`, `nftables v1.1.6`)
- **Итоговый статус:** **`PASS WITH LIMITATIONS`** (все реальные сценарии без `nfqws`/`nfqws2` и без живой YouTube-сессии пройдены на обеих VM с нулём дефектов, нулём orphan-ресурсов и неизменным `/etc/config/routex`; отсутствующие в стандартных фидах OpenWrt `zapret`/`zapret2` честно зафиксированы как `not_tested`).

---

## 1. Сводка по окружениям (до и после тестов)

| Параметр | OpenWrt 24.10.6 (disposable) | OpenWrt 25.12.3 (disposable) |
| --- | --- | --- |
| `/etc/config/routex` MD5 (до -> после) | `7290aabe1a727427a73c5945917f1213` -> **идентичен** | `f4a541df74afd64f5f9e3c92dc260b31` -> **идентичен** |
| `nft list tables` MD5 (до -> после) | `be7034ae4ac867a209cac947279167e9` -> **идентичен** | `be7034ae4ac867a209cac947279167e9` -> **идентичен** |
| RAM (MemAvailable до -> после) | `416 572 kB` -> `409 052 kB` (из `493 428 kB`) | `421 808 kB` -> `406 076 kB` (из `494 256 kB`) |
| Диск `/` свободно | `56.6 MB` (`41%` used) | `57.2 MB` (`41%` used) |
| `/tmp` свободно | `240.8 MB` (`0%` used) | `241.2 MB` (`0%` used) |
| `nft` / `curl` / `dig` / `/proc/net/nf_conntrack` | Все **PRESENT** | Все **PRESENT** |
| `nfqws` / `nfqws2` / `utlscurl` | **MISSING** (не в стандартных фидах OpenWrt) | **MISSING** (не в стандартных фидах OpenWrt) |
| IPv6 | Только ULA (`not_configured`, `ula_only: true`) | Только ULA (`not_configured`, `ula_only: true`) |
| Orphan worker / `RouteXLabSandbox` / `*.tmp` после тестов | `0` / `0` / `0` | `0` / `0` / `0` |

---

## 2. Результаты по типам jobs и реальным доменам

### 2.1. `overview` и capability cache (F-07)
- **OpenWrt 24.10.6:** `refresh: true` -> `capabilities_cached: false`; повторный вызов -> `capabilities_cached: true` (**PASS**).
- **OpenWrt 25.12.3:** `refresh: true` -> `capabilities_cached: false`; повторный вызов -> `capabilities_cached: true` (**PASS**).

### 2.2. `strategy_test` + Resource Guard (`stopped_resource_limit`)
- **Quick Test (без установленных `nfqws`/`nfqws2`):** корректно завершается со статусом `completed`, `job_kind: "strategy_test"`, `total_steps: 0`, без падений и без orphan-ресурсов на обеих VM (**PASS**).
- **Resource Guard:** при `min_free_ram_mb: 99999` (в изолированном `ROUTEX_DPI_LAB_DATA_DIR`) задача корректно остановилась со статусом `stopped_resource_limit` на обеих VM (**PASS**).
- **Watchdog / `SIGKILL` / `cancel`:** подтверждены в `tests/test_dpi_lab_foundation.sh` и `tests/test_dpi_lab_transport.sh` на обеих VM (**PASS**).

### 2.3. `transport_diagnostic` на реальных доменах

| Домен | OpenWrt 24.10.6 (IP / Class / Confidence) | OpenWrt 25.12.3 (IP / Class / Confidence) | IPv6 | `strategy_probe` |
| --- | --- | --- | :---: | :---: |
| `www.cloudflare.com` | `104.16.124.96` / `["open"]` / `90%` | `104.16.124.96` / `["open"]` / `90%` | `not_tested` | `skipped` |
| `www.youtube.com` | `142.251.154.4` / `["open"]` / `90%` | `142.251.157.4` / `["open"]` / `90%` | `not_tested` | `skipped` |
| `discord.com` | `162.159.138.232` / `["open"]` / `90%` | `162.159.135.232` / `["open"]` / `90%` | `not_tested` | `skipped` |
| `telegram.org` | `149.154.167.99` / `["open"]` / `90%` | `149.154.167.99` / `["open"]` / `90%` | `not_tested` | `skipped` |

- Защита от параллельного запуска сработала в реальном времени на обеих VM (`"error": "job_already_running"`, **PASS**).
- Живой `transport_cancel` корректно остановил выполняющийся job (`status: "cancelled"`) с очисткой временных файлов на обеих VM (**PASS**).
- Отсутствие Zapret/Zapret2 не вызывало ошибку `transport_diagnostic` (`strategy_probe` корректно `skipped`).

### 2.4. `media_probe` на реальном YouTube CDN + граничные случаи
- **Реальный media endpoint (`https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg`, Range `0-262143`):**
  - **OpenWrt 24.10.6:** `http_code: 206`, `bytes_received: 65324`, `ttfb_ms: 673`, `data_phase: "partial"`, `stall: false` (**PASS**).
  - **OpenWrt 25.12.3:** `http_code: 206`, `bytes_received: 65324`, `ttfb_ms: 659`, `data_phase: "partial"`, `stall: false` (**PASS**).
- **Истёкший URL (`expire=1600000000`):** `data_phase: "expired_url"`, `retryable: true` на обеих VM (**PASS**).
- **IPv6 (`family: "ipv6"` под ULA-only):** `ipv6_status: "not_tested"`, `data_phase: "unsupported"` на обеих VM (**PASS**).

### 2.5. `node_discovery` на реальной сети и живом `/proc/net/nf_conntrack`
- **Комбинация `manual` + `DNS` + `/proc/net/nf_conntrack` + `check_tcp443: true`:** реальные домены (`www.youtube.com`, `i.ytimg.com`) разрешены, дубликат `www.youtube.com` дедуплицирован, запрещённые `192.168.1.1` и `127.0.0.1` отфильтрованы (`local_forbidden`), `nf_conntrack` прочитан напрямую в `ucode` на обеих VM (**PASS**).
- **Комбинация `use_dns: false, check_tcp443: false`:** hostname отфильтрован с `reason: "dns_disabled"`, для raw IP `tcp443: "not_tested"` на обеих VM (**PASS**).

### 2.6. LuCI HTTP и RPC
- На обеих disposable VM `uhttpd` отдал обновлённый `/luci-static/resources/view/routex/dpi_lab.js` с **`HTTP 200`** (проверено наличие `renderJobStatusBanner` и `nd_check_tcp443`).
- Все read-only запросы выполнены через `/usr/bin/routex-read`, все запуски/отмены — через `/usr/bin/routex-config`.

---

## 3. Найденные и исправленные runtime-дефекты

- В ходе реального runtime-прогона на обеих OpenWrt VM **новых дефектов не выявлено** (`0` ошибок, `0` утечек процессов/nftables/временных файлов).

---

## 4. Непроверенные сценарии (`not_tested`) и причины

| Сценарий | Статус | Причина |
| --- | :---: | --- |
| Реальный трафик через sandbox с `nfqws` / `nfqws2` + `kmod-nft-queue` | `not_tested` | Пакеты `zapret`/`zapret2` отсутствуют в стандартных репозиториях OpenWrt 24.10.6 / 25.12.3 и не установлены в базовых образах VM (не подменялось mock-тестом). |
| Живой подписанный браузером URL `googlevideo.com/videoplayback` (SABR/UMP, live `data_stall`) | `not_tested` | Требует активной интерактивной YouTube-сессии в браузере (короткоживущий `expire`); вместо этого проверен реальный YouTube CDN endpoint `i.ytimg.com` (HTTP 206) + детерминированные тесты SABR/UMP и `data_stall`. |
| Интерактивная клик-сессия в реальном браузере LuCI | `not_tested` | Проверены раздача `dpi_lab.js` живым `uhttpd` (`HTTP 200`) и автоматизированные DOM/polling/cancel/mobile-тесты (`tests/test_luci_dpi_lab.mjs`). |
| Реальный глобальный IPv6 WAN | `not_tested` | В QEMU user-net (`-netdev user`) отсутствует глобальный IPv6 WAN (только ULA `fd...` на `br-lan`). |
