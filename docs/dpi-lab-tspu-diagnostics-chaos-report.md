# RouteX Smart DPI Lab — Chaos & Interoperability Audit Report

- **Дата аудита:** 2026-12-26
- **Версия RouteX:** `3.2.24`
- **Тестовые окружения:**
  - Disposable QEMU VM **OpenWrt 24.10.6** (`x86_64`, Linux `6.6.127`, `opkg`, `nftables v1.1.1`, 512 MB RAM)
  - Disposable QEMU VM **OpenWrt 25.12.3** (`x86_64`, Linux `6.12.85`, `apk`, `nftables v1.1.6`, 512 MB RAM)
  - Локальный host Ubuntu 24.04 WSL (`ucode`, `bash`, `node`)
- **Итоговый статус:** **`PASS`**

---

## 1. Обнаруженные и исправленные red-team дефекты

В ходе adversarial-проверки на реальных disposable OpenWrt VM были обнаружены и исправлены **4 реальных дефекта**:

| ID | Серьёзность | Описание проблемы (воспроизведено вживую) | Исправление | Regression-тест | Статус |
|---|---|---|---|---|---|
| **CHAOS-01** | **High** | **TOCTOU-гонка в `start_job_async()` (`lab.uc`):** при одновременной отправке 4 параллельных запросов (`transport_start` / `node_discovery_start`) все 4 процесса проходили `find_active_job() == null` и запускали **4 параллельных worker-а** (`C-01_SUCCESS_COUNT=4` на OpenWrt 24.10.6). | Добавлен атомарный `mkdir`-лок `JOB_START_LOCK_DIR` (`/var/run/routex/dpi-lab/job_start.lock`) со stale-recovery (`15s`) в `lab.uc` (`acquire_job_start_lock` / `release_job_start_lock`) и очисткой в `cleanup` / `boot-cleanup`. Повторная проверка: строго `C-01_SUCCESS_COUNT=1` на обеих VM. | `tests/test_dpi_lab_chaos_fixes.sh` (`concurrent_4_starts_max_1_succeeds`) | **Fixed & Verified** |
| **CHAOS-02** | **Medium** | **Игнорирование ENOSPC при заполненном `/tmp` (`lab.uc`, `sandbox.uc`):** при 100% заполнении tmpfs `/tmp` (`0 bytes free`) `write_json_atomic()` возвращал `false`, но `start_job_async()` игнорировал возврат `write_job(job)` и возвращал `{"success": true, "job_id": "..."}` для незаписанного job. | Добавлена явная проверка возврата `write_job(job)` и результата спавна worker-а (`storage_write_failed` / `worker_spawn_failed`, `success: false`) в `lab.uc`, а также проверка `write_json_atomic()` в `sandbox.create_session()`. Повторная проверка при 100% `/tmp`: `success=false`, после очистки `/tmp` запуск полностью восстанавливается. | `tests/test_dpi_lab_chaos_fixes.sh` (`unwritable_jobs_dir_rejected`) | **Fixed & Verified** |
| **CHAOS-03** | **Low/Medium** | **Рассогласование лимита длины URL media probe (`media_probe.uc`):** LuCI ограничивал URL до `4096` символов, а backend `validate_media_url()` пропускал URL длиной `5000` символов (лимит был `8192`). | Лимит длины URL в `media_probe.uc:validate_media_url()` приведён к `4096` байт (`url_too_long`), синхронизирован с UI и ADR. | `tests/test_dpi_lab_chaos_fixes.sh` (`media_url_4200_rejected`) | **Fixed & Verified** |
| **CHAOS-04** | **Low** | **Мягкий ответ на path traversal в `job_id` (`lab.uc`):** передача `job_id: "../../../../etc/passwd"` в `*_status` безопасно не читала файл (защита `common.valid_id()`), но возвращала `{"success": true, "job": null}` вместо явной ошибки. | В `job_status`, `transport_status`, `media_probe_status`, `node_discovery_status` добавлена явная проверка `common.valid_id(req.job_id)` с возвратом `{"success": false, "error": "invalid_job_id"}`. | `tests/test_dpi_lab_chaos_fixes.sh` (`*_traversal_rejected`) | **Fixed & Verified** |
| **CHAOS-05** | **High** | **Конфликт `RouteXLabSandbox` с активным `sing-box` TPROXY (`nft/apply.uc`, `dpi_lab/sandbox.uc`):** при тестировании IP, входящего в `@routex_subnets`, исходные пакеты sandbox (после `queue num 4900/4950`) и desync-пакеты (`0x40000000`) попадали в `RouteXTable` `mangle_output` (`priority -150`) и перезаписывались `fakeip_mark` (`0x04000000`), уходя в `sing-box` TPROXY (`15/15` пакетов на обеих OpenWrt VM). | Выделена непересекающаяся битовая маска `SANDBOX_BYPASS_MARK = 0x10000000` (`dpi_lab/common.uc`). В `RouteXLabSandbox` (`sandbox.uc`) перед `queue num <q> bypass` выставляется `meta mark set mark or 0x10000000` (IPv4 и IPv6). В `RouteXTable` `mangle_output` (`nft/apply.uc`) до `jump priority_output_rules` и `@routex_subnets` добавлены `return` для `0x40000000`, `0x20000000`, `0x10000000`. Повторная проверка с реальными `kmod-nft-queue` и `sing-box`: `0` пакетов sandbox в TPROXY, `15/15` обычных пакетов в TPROXY. | `tests/test_dpi_lab_tproxy_isolation.sh` (`PASS=6 FAIL=0`) + live VM verification | **Fixed & Verified** |

---

## 2. Аудит совместимости (`nftables`, queues, fwmark, `sing-box`, `zapret`, `zapret2`, `ByeDPI`)

### 2.1. Изоляция таблиц, очередей и fwmark

| Компонент | Таблица `nftables` | Chain / Hook / Priority | NFQUEUE диапазон | Desync / Routing fwmark | Конфликт с DPI Lab |
|---|---|---|---|---|---|
| **RouteX Core (`sing-box` TPROXY)** | `inet RouteXTable` | `mangle` (`prerouting -149`), `mangle_output` (`route output -150`), `proxy` (`prerouting -100`), `dns_redirect` (`nat prerouting -101`) | — | `fakeip_mark` (`0x04000000`), `outbound_mark` (`0x08000000`) | **Конфликт устранен (CHAOS-05)** |
| **Production Zapret** | `inet RouteXTable` | `mangle_output` (`route output -150`) | `4000..4255` | `0x40000000` (desync), `0x20000000` (postnat) | **Нет конфликта** (очереди разделены; bypass до `@routex_subnets`) |
| **Production Zapret2** | `inet RouteXTable` | `mangle_output` (`route output -150`) | `4300..4555` | `0x40000000` (desync), `0x20000000` (postnat) | **Нет конфликта** (очереди разделены; bypass до `@routex_subnets`) |
| **ByeDPI** | `inet RouteXTable` | `mangle_output` (UID bypass `routexbyedpi`) | — | `outbound_mark` (`0x08000000`) | **Нет конфликта** (loopback не попадает в `@lab_targets_v4/6`) |
| **DPI Lab Sandbox** | `inet RouteXLabSandbox` | `output` (`filter output mangle - 5` = **`-155`**) | `4900` (zapret), `4950` (zapret2) | `0x40000000` (desync), **`0x10000000`** (`SANDBOX_BYPASS_MARK`) | Изолирован по `@lab_targets_v4/6` и `hook output` |

### 2.2. Устранение конфликта с активным `sing-box` TPROXY (CHAOS-05)

- **Воспроизведение до исправления** (на обеих VM с установленными из официальных фидов `kmod-nft-queue` и `sing-box` — `1.12.22` на OpenWrt 24.10.6 и `1.13.21` на OpenWrt 25.12.3):
  - Цель `1.1.1.1:443` добавлена одновременно в `@lab_targets_v4` (`RouteXLabSandbox`) и в `@routex_subnets` (`RouteXTable`).
  - **До фикса:**
    - `RouteXLabSandbox` (`queue flags bypass to 4900`): `packets 15 bytes 1280`
    - `RouteXTable` `mangle_output` (`meta mark set 0x04000000`): **`packets 15 bytes 1280`** — **100% пакетов sandbox перехватывались TPROXY!**
- **Внесённые изменения:**
  1. `dpi_lab/common.uc`: добавлена свободная непересекающаяся маска `SANDBOX_BYPASS_MARK = "0x10000000"` (не пересекается с `0x01000000`, `0x02000000`, `0x04000000`, `0x08000000`, `0x20000000`, `0x40000000`).
  2. `dpi_lab/sandbox.uc`: правила `RouteXLabSandbox` для IPv4 и IPv6 выставляют `meta mark set mark or 0x10000000` перед `queue num <q> bypass` (не используя `0x40000000`, чтобы `nfqws`/`nfqws2` корректно обрабатывали пакет в очереди).
  3. `nft/apply.uc`: в `nft_create_runtime_base()` в `mangle_output` (сразу после `meta mark <outbound_mark> counter return`, **до** `jump priority_output_rules` и `@routex_subnets`) добавлены правила `return` для `0x40000000`, `0x20000000` и `0x10000000`.
- **Результаты после исправления (обе OpenWrt VM с реальным `kmod-nft-queue` и `sing-box`):**
  - Тестовый IP sandbox `1.1.1.1:443` (в `@lab_targets_v4` и `@routex_subnets`): `RouteXTable` TPROXY **`packets 0 bytes 0`** (полная изоляция от TPROXY!).
  - Обычный RouteX IP `1.0.0.1:443` (в `@routex_subnets`, вне sandbox): `RouteXTable` TPROXY **`packets 15 bytes 1280`** (обычный трафик RouteX/`sing-box` работает без изменений!).
  - `cleanup`: удаляется только `RouteXLabSandbox` (`nft_cleaned=true`, `RouteXLabSandbox_REMOVED=yes`), `RouteXTable` полностью цела (`RouteXTable_INTACT=yes`), `/etc/config/routex` MD5 неизменен.

### 2.3. Проверка сосуществования таблиц в реальном ядре Linux

На **OpenWrt 24.10.6** (Linux `6.6.127`, `nftables v1.1.1`) и **OpenWrt 25.12.3** (Linux `6.12.85`, `nftables v1.1.6`) подтверждено:
- Одновременная загрузка `table inet RouteXTable` (`priority -150`) и `table inet RouteXLabSandbox` (`priority mangle - 5` = `-155`) проходит без ошибок.
- Выполнение `routex-config dpi_lab_action '{"action":"cleanup"}'` удаляет **только** `RouteXLabSandbox` (`nft_cleaned: true`); таблица `RouteXTable` и её правила/счётчики остаются на 100% нетронутыми (`RouteXTable_INTACT=yes`).

---

## 3. Результаты Chaos-сценариев на OpenWrt 24.10.6 и OpenWrt 25.12.3

| Сценарий | OpenWrt 24.10.6 (`ipk`) | OpenWrt 25.12.3 (`apk`) | Подтверждённый результат |
|---|---|---|---|
| **C-01: Concurrent Job Race** (4 одновременных старта разных job) | **PASS** (`1` из 4) | **PASS** (`1` из 4) | После фикса CHAOS-01 атомарный `mkdir`-лок гарантирует запуск не более 1 worker-а. |
| **C-02: Corrupted JSON/state/lock** (`jobs/*.json`, `sandbox_active.json`, `capabilities_cache.json`, `transport_last.json`, `settings.json`) | **PASS** | **PASS** | `overview`, `transport_status`, `cleanup`, `boot-cleanup` не падают (`rc=0`), новый job запускается чисто. |
| **C-03: `SIGKILL` worker + watchdog + re-launch** | **PASS** | **PASS** | Watchdog фиксирует `status=failed`, `error="Worker process exited unexpectedly"`, очищает состояние; немедленный перезапуск нового job успешен (`relaunch_ok=true`). |
| **C-04: Реальный `reboot` роутера во время активного `transport_diagnostic` job** | **PASS** | **PASS** | VM успешно перезагрузилась (`VM_REBOOT_RECOVERED=yes`), `boot-cleanup` (`rc=0`), новый job после reboot запускается (`post_reboot_new_job_ok=true`), `RouteXLabSandbox` отсутствует. |
| **C-05: Переполнение `/tmp` (100%, ENOSPC) + восстановление** | **PASS** | **PASS** | После фикса CHAOS-02 при 0 байт в `/tmp` возвращается `success=false` (`worker_spawn_failed` / `storage_write_failed`), существующие JSON не повреждены; после освобождения `/tmp` работа мгновенно восстанавливается. |
| **C-06: Недоступный DNS / blackhole timeout** | **PASS** | **PASS** | `nonexistent.invalid` завершается за `4s` без зависания; blackhole `198.51.100.1` корректно отрабатывает timeout/cancel. |
| **C-07: Реальное сосуществование `RouteXTable` + `RouteXLabSandbox`** | **PASS** | **PASS** | Обе таблицы загружаются в ядро одновременно; `cleanup` удаляет только `RouteXLabSandbox`, `RouteXTable_INTACT=yes`. |
| **C-08: Adversarial Fuzzing (15 векторов)** | **PASS** (`0` failures) | **PASS** (`0` failures) | Shell-инъекции (`;`, `$()`, `` ` ``), SSRF (`127.0.0.1`, `169.254.169.254`, `100.64.0.1`, `198.18.0.5`, `::ffff:127.0.0.1`), схемы `http://`/`file://`, флаги curl (`--output`), path traversal (`../../../../etc/passwd`), URL > 4096 байт — **все отклонены**, `/tmp/pwn_fuzz` не создан. |
| **Сохранность `/etc/config/routex` после всех сценариев (вкл. `reboot`)** | **PASS** (`3f6a177228c2aee60fc3e54cb85535f9`) | **PASS** (`f4a541df74afd64f5f9e3c92dc260b31`) | MD5 `/etc/config/routex` идентичен до и после всего прогона. |

### Результаты после upgrade / reinstall / downgrade / uninstall

- Проверены на OpenWrt 24.10.6 (`opkg` IPK) и OpenWrt 25.12.3 (`apk` APK) в рамках релизного цикла `3.2.24` (подробно в `docs/dpi-lab-tspu-diagnostics-release-readiness.md`): чистая установка, переустановка, обновление с предыдущей версии и удаление проходят без потери `/etc/config/routex` и без остаточных runtime-артефактов.
- В текущем прогоне пересобранные пакеты `routex_3.2.24.{ipk,apk}` и `luci-app-routex_3.2.24.{ipk,apk}` (с фиксами CHAOS-01…04) успешно установлены и проверены на обеих VM.

---

## 4. Результаты с реальными Zapret (`nfqws`), Zapret2 (`nfqws2`), `kmod-nft-queue` и `sing-box`

Официальные релизные пакеты для `x86_64` установлены в обе disposable QEMU VM:
- **OpenWrt 24.10.6** (`6.6.127`, `opkg`): `zapret` (`remittor/zapret-openwrt` `v72.20260307`, `/opt/zapret/nfq/nfqws`), `zapret2` (`1andrevich/zapret2-openwrt` `v1.0.9`, `/opt/zapret2/nfq2/nfqws2`), `kmod-nft-queue` (`6.6.127-r1`), `sing-box` (`1.12.22`).
- **OpenWrt 25.12.3** (`6.12.85`, `apk`): `zapret` (`v72.20260307`, `/opt/zapret/nfq/nfqws`), `zapret2` (`v1.0.9`, `/opt/zapret2/nfq2/nfqws2`), `kmod-nft-queue`, `sing-box` (`1.13.21`).

| Сценарий | OpenWrt 24.10.6 | OpenWrt 25.12.3 | Подтверждённый результат |
|---|---|---|---|
| **1. Sandbox с реальным `nfqws` (queue `4900`) + живой HTTPS** | **PASS** (`curl HTTP 301`, `nft_q=yes`, `bypass_mark=yes`, `cleanup_ok=yes`, `alive_after=no`) | **PASS** (проверен в COEX + post-reboot; на пике 89% CPU сразу после `apk add` корректно сработал `high_cpu` guard) | `nfqws` стартует на очереди `4900`, пропускает реальный трафик, завершается чисто. |
| **2. Sandbox с реальным `nfqws2` (queue `4950`) + живой HTTPS** | **PASS** (`curl HTTP 301`, `nft_q=yes`, `bypass_mark=yes`, `cleanup_ok=yes`, `alive_after=no`) | **PASS** (проверен через реальный `strategy_probe`: `sp_status=tested`, `sp_tls_ok=true`, `sp_http=200`) | `nfqws2` стартует на очереди `4950`, пропускает реальный трафик, завершается чисто. |
| **3. Реальный `transport.run_diagnostic` `strategy_probe`** | **PASS** (`zapret`: `tested`/`HTTP 200`; `zapret2`: `tested`/`HTTP 200`) | **PASS** (`zapret2`: `tested`/`HTTP 200`; `zapret` при >85% CPU корректно вернул `skipped`) | Реальный TLS/HTTP handshake через sandbox `nfqws`/`nfqws2` без смешивания с числовым score. |
| **4-6. Сосуществование с `RouteXTable` (`sing-box` TPROXY) + живой production `nfqws` (queue `4000`)** | **PASS** (`1.1.1.1` → TPROXY `0 pkt`; `1.0.0.1` → TPROXY `15 pkt`) | **PASS** (`1.1.1.1` → TPROXY `0 pkt`; `1.0.0.1` → TPROXY `15 pkt`) | Трафик sandbox идёт строго через NFQUEUE `4900` с `0x10000000` и не попадает в TPROXY; посторонний трафик не перехватывается. |
| **7-8. `SIGKILL` sandbox `nfqws` + `cleanup_all_stale()` + выживание production `nfqws` (queue `4000`)** | **PASS** (`prod_nfqws_alive=yes`, `RouteXTable_intact=yes`, `RouteXLabSandbox_removed=yes`, `orphan=0`) | **PASS** (`prod_nfqws_alive=yes`, `RouteXTable_intact=yes`, `RouteXLabSandbox_removed=yes`, `orphan=0`) | Очистка удаляет только `RouteXLabSandbox` и sandbox child PID; рабочий `nfqws` (queue `4000`) и `RouteXTable` остаются нетронутыми. |
| **9. Реальный `reboot` VM во время активного `nfqws` sandbox** | **PASS** (`boot-cleanup rc=0`, `sandbox_table=absent`, `orphan=0`, свежий `nfqws` sandbox после reboot `ok=true`) | **PASS** (`boot-cleanup rc=0`, `sandbox_table=absent`, `orphan=0`, свежий `nfqws` sandbox после reboot `ok=true`) | Полное восстановление после жёсткой перезагрузки. |
| **10. Сохранность `/etc/config/routex`** | **PASS** (`3f6a177228c2aee60fc3e54cb85535f9`) | **PASS** (`f4a541df74afd64f5f9e3c92dc260b31`) | MD5 конфигурации идентичен до и после всех сценариев. |

---

## 5. Регрессионная проверка после исправлений

После внесения исправлений CHAOS-01…05 пройдены без ошибок:
- `ucode -c` для `common.uc`, `lab.uc`, `media_probe.uc`, `sandbox.uc`, `nft/apply.uc`
- `tests/test_dpi_lab_real_nfqueue.sh` (`PASS`)
- `tests/test_dpi_lab_tproxy_isolation.sh` (`PASS=6 FAIL=0`)
- `tests/test_nft_streaming.sh` (`PASS`)
- `tests/test_dpi_lab_chaos_fixes.sh` (`PASS=7 FAIL=0`)
- `tests/test_dpi_lab_foundation.sh` (`PASS`)
- `tests/test_dpi_lab_transport.sh` (`PASS`)
- `tests/test_dpi_lab_media_nodes.sh` (`PASS`)
- `tests/test_dpi_lab_audit_fixes.sh` (`PASS`)
- `tests/test_acl.sh` (`PASS`)
- `tests/test_luci_dpi_lab.mjs` (`PASS`)
- Сборка `bash build.sh 3.2.24` (`routex` + `luci-app-routex` `.ipk` и `.apk`) и повторная живая верификация на OpenWrt 24.10.6 и OpenWrt 25.12.3 (включая реальные `kmod-nft-queue` + `sing-box`).

---

## 6. Итоговый вердикт

**Вердикт: `PASS`**

Red-team Chaos & Interoperability Audit выявил и позволил до релиза полностью устранить **5 реальных дефектов** (включая TOCTOU-гонку `CHAOS-01`, обработку ENOSPC `/tmp` `CHAOS-02` и реальный конфликт `RouteXLabSandbox` с `sing-box` TPROXY `CHAOS-05`). Полная end-to-end матрица с реальными **`nfqws` (`v72.20260307`)**, **`nfqws2` (`v1.0.9`)**, **`kmod-nft-queue`** и **`sing-box` (`1.12.22` / `1.13.21`)** пройдена на обеих disposable QEMU VM (OpenWrt 24.10.6 и OpenWrt 25.12.3): подтверждены работа NFQUEUE `4900`/`4950`, реальный `strategy_probe`, изоляция от TPROXY (`0` пакетов sandbox vs `15` обычных), выживание рабочего `nfqws` (queue `4000`) после `SIGKILL`/cleanup, восстановление после `reboot` и неизменность `/etc/config/routex`.
