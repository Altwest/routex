# Release Readiness Report: RouteX Smart DPI Lab — диагностика ТСПУ

> **Status:** `Historical / Superseded` — промежуточный отчёт готовности на этапе первичной сборки `3.2.24` (до Tasks 11–16). Актуальная сводная матрица проверок (включая multi-arch OpenWrt QEMU/chroot, нативный `nfqws`/`nfqws2` NFQUEUE, миграцию/downgrade и воспроизводимую сборку) зафиксирована в [Release Final Report (Task 16)](dpi-lab-tspu-diagnostics-release-final-report.md).

- **Целевая версия релиза:** `3.2.24` (проверено сборкой IPK и APK через `build.sh 3.2.24`)
- **Дата:** 2026-12-26
- **Связанные документы:**
  - ADR: `docs/dpi-lab-tspu-diagnostics-adr.md` (`Implemented`)
  - Статический аудит и исправления F-01…F-07: `docs/dpi-lab-tspu-diagnostics-audit-report.md` (`PASS`)
  - Реальные runtime-тесты: `docs/dpi-lab-tspu-diagnostics-runtime-report.md` (`PASS WITH LIMITATIONS`)
  - Финальный отчёт реализации: `docs/dpi-lab-tspu-diagnostics-final-report.md`
- **Итоговый статус готовности:** **`READY WITH LIMITATIONS`**

---

## 1. Список реализованных возможностей

- **IPv4/IPv6 capability и разделение песочницы (`dpi_lab/ipv6.uc`, `sandbox.uc`, `measurement.uc`):**
  - детекция глобального IPv6 (`supported` / `not_configured` / `unsupported` / `error`) с фильтрацией ULA `fc00::/7`, link-local и loopback и проверкой `default` IPv6 route;
  - раздельные `nftables` sets `lab_targets_v4` (`ipv4_addr`) и `lab_targets_v6` (`ipv6_addr`), защита от ложного «успеха» при `not_tested` / обходе песочницы.
- **uTLS capability и fallback (`dpi_lab/utls.uc`):**
  - обнаружение `/usr/bin/utlscurl`, фиксированный allowlist профилей (`chrome`, `android`, `ios`, `safari`, `firefox`, `edge`), прозрачный fallback на `curl`.
- **Транспортная диагностика (`dpi_lab/transport.uc`):**
  - read-only baseline, целевой SNI vs чужой SNI (`www.cloudflare.com`), изолированная `strategy_probe`, 2-кратная объёмная проба `freeze`, DNS RouteX + DoH bypass, классификация `open` / `sni` / `freeze` / `ipdrop` / `tlsstall` / `inconclusive` (включая составные классы) без смешивания со `score` (`0..100`).
- **Media probe (`dpi_lab/media_probe.uc`):**
  - Range `0-262143` для `videoplayback`/media allowlist, честная трактовка SABR/UMP (`sabr_ump_control_response`), проверка `expire=<unix>` (`expired_url`), SSRF-защита и запрет `curl -L`.
- **Обнаружение узлов (`dpi_lab/nodes.uc`):**
  - ручной список/импорт, раздельные `use_dns` и `check_tcp443`, прямое чтение `/proc/net/nf_conntrack` в `ucode` (без CLI `conntrack`), дедупликация, `max_nodes`, честная классификация (`google`, `ggc`, `unknown`, `fake_ip`, `local_forbidden`).
- **Job-модель, watchdog и LuCI (`dpi_lab/lab.uc`, `routex-read`, `dpi_lab.js`):**
  - все 4 `job_kind` (`strategy_test`, `transport_diagnostic`, `media_probe`, `node_discovery`), промежуточный `heartbeat_at`/`current_step`, безопасная очистка `tr_err_*.tmp`/`mp_hdr_*.tmp`/`mp_err_*.tmp`, TTL-кэш capability в `overview`, вкладка **«ТСПУ и Транспорт»** с desktop/mobile разметкой и баннерами ошибок jobs.

---

## 2. Результаты полного regression-набора

| Набор тестов | Статус | Детали |
| --- | :---: | --- |
| `ucode -c` (все `167` `.uc` файлов) | **PASS** | `0` ошибок |
| `node --check dpi_lab.js` + `bash -n build.sh` | **PASS** | `0` ошибок |
| `shellcheck` (`test_dpi_lab_*.sh`) | **PASS** | `0` предупреждений |
| `tests/test_dpi_lab_foundation.sh` | **PASS** | Ubuntu, OpenWrt 24.10.6, OpenWrt 25.12.3 |
| `tests/test_dpi_lab_audit_fixes.sh` (F-01…F-07) | **PASS** | Все 7 замечаний закрыты |
| `tests/test_dpi_lab_transport.sh` | **PASS** | Все классы, SSRF, редиректы, no-nft, cancel, watchdog |
| `tests/test_dpi_lab_media_nodes.sh` | **PASS** | 206, partial, stall, SABR/UMP, expired, conntrack, dedup |
| `tests/test_luci_dpi_lab.mjs` | **PASS** | Вкладка, 4 секции, валидаторы, polling, cancel, mobile CSS |
| `tests/test_luci_security.mjs` + `tests/test_luci_legiz.mjs` | **PASS** | Без регрессий |
| `tests/test_acl.sh` + `tests/test_rulesets_security.sh` | **PASS** | Read/write ACL, SSRF, symlink, injection |
| `tests/test_config_runtime_invariants.sh` + `tests/test_install.sh` + `tests/test_install_downgrade.sh` + `tests/test_b01..b10_regressions.sh` + `tests/test_task4_regressions.sh` + `tests/test_task7_regressions.sh` + `tests/test_nft_streaming.sh` + `tests/test_rulesets_end_to_end.sh` + `tests/test_adblock.sh` + `tests/test_forkop_*` + `tests/test_mirrors_and_offline.sh` + `tests/test_legiz_cache_isolation.sh` + `tests/test_busybox_ruleset_cleanup.sh` | **PASS** | `0` регрессий в существующем функционале |
| `tests/test_core_compatibility.sh` | `ENV-SKIP` | Требует внешние 5 ядер в `/opt/routex-test/cores/*` |
| `tests/test_openwrt_runtime.sh` | `ENV-PARTIAL` (WSL2) | Все проверки DPI Lab sandbox прошли; тест zombie зависит от OpenWrt `procd` (не WSL2 PID 1) |

---

## 3. Результаты сборки и жизненного цикла пакетов (`3.2.24`)

Сборка выполнена штатным `bash build.sh 3.2.24`:
- **Артефакты:** `routex_3.2.24.ipk` (660K), `routex_3.2.24.apk` (661K), `luci-app-routex_3.2.24.ipk` (338K), `luci-app-routex_3.2.24.apk` (336K), `luci-i18n-routex-ru_3.2.24.ipk` (43K), `luci-i18n-routex-ru_3.2.24.apk` (41K), `install.sh`, `release.json`, `SHA256SUMS` (все суммы `OK`).
- **Метаданные и состав:** `Architecture: all` (`PKGARCH:=all`), `0` новых обязательных зависимостей, все 15 файлов `dpi_lab/*.uc` + `routex-read` + `dpi_lab.js` + `acl.d` + `menu.d` присутствуют, `0` лишних `.tmp`/`.bak`/`.swp` файлов.

| Проверка в disposable QEMU VM | OpenWrt 24.10.6 (IPK / `opkg`) | OpenWrt 25.12.3 (APK / `apk`) |
| --- | :---: | :---: |
| Установка / обновление до `3.2.24` | **PASS** (чистая установка без `--force-depends`, `show_version=3.2.24`) | **PASS** (upgrade `3.2.22 -> 3.2.24`, `show_version=3.2.24`) |
| Переустановка `3.2.24` (идемпотентность) | **PASS** | **PASS** |
| Живой smoke `transport_diagnostic` (`www.cloudflare.com`) | **PASS** (`class: ["open"]`) | **PASS** (`class: ["open"]`) |
| Неизменность `/etc/config/routex` после smoke | **PASS** (`306361ef80322c6d198ee0d67ffbc0cd`) | **PASS** (`f4a541df74afd64f5f9e3c92dc260b31`) |
| Живой LuCI `uhttpd` (`/cgi-bin/luci` + `dpi_lab.js`) | **PASS** (`HTTP 403` / `HTTP 200`) | **PASS** (`HTTP 403` / `HTTP 200`) |
| Удаление (`opkg remove` / `apk del`) + сохранение `/etc/config/routex` | **PASS** (`/usr/lib/routex/dpi_lab` удалён, конфиг сохранён) | **PASS** (`/usr/lib/routex/dpi_lab` удалён, конфиг сохранён) |

---

## 4. Security Checklist

- [x] SSRF: блокировка RFC1918, loopback, link-local, ULA, CGNAT, fake-IP, локальных доменов (pre-DNS и post-DNS).
- [x] IPv4-mapped IPv6 (`::ffff:127.0.0.1`, `::ffff:192.168.x.x`, `::ffff:10.x.x.x`, `::ffff:7f00:1`) блокируется и в LuCI, и в backend.
- [x] Кросс-доменные редиректы заблокированы (`curl -L` не используется).
- [x] Shell-инъекции и произвольные флаги `curl` запрещены; действуют лимиты длины URL (`4096`) и списка узлов (`4096` / `50`).
- [x] Read/write разделение RPC и ACL подтверждено (`routex-read` отклоняет все `*_start`/`*_cancel`).
- [x] Очистка временных файлов удаляет только регулярные файлы `(tr_err|mp_hdr|mp_err)_<num>_<num>.tmp` в `RUN_DIR` (симлинки и чужие файлы не затрагиваются).
- [x] Read-only диагностика не изменяет `/etc/config/routex`, `nftables` rules, DNS и рабочие Zapret-компоненты.

---

## 5. Rollback / Recovery Checklist

- [x] `0` orphan worker-процессов, `0` orphan child-процессов, `0` orphan `RouteXLabSandbox` таблиц, `0` временных файлов после всех тестов.
- [x] Watchdog завершает зависшие и упавшие jobs всех 4 типов и очищает песочницу.
- [x] Следующий job запускается штатно после `cancel`, `watchdog` и `cleanup`.
- [x] `recovery.uc` (`safe_apply` + `rollback_to_backup` через `doctor.backup.manager`) не затронут.
- [x] `downgrade` покрыт регрессионным `tests/test_install_downgrade.sh` (**PASS**).

---

## 6. Известные ограничения (`not_tested`, не маскировались mock-тестами)

1. **Zapret / Zapret2 (`nfqws` / `nfqws2`):** отсутствуют в стандартных репозиториях OpenWrt 24.10.6 / 25.12.3 и не установлены в базовых образах VM -> реальный трафик через `nfqws`/`nfqws2` sandbox имеет статус **`not_tested`**.
2. **Живой подписанный `googlevideo.com/videoplayback` URL:** требует интерактивной YouTube-сессии в браузере -> живой `videoplayback` имеет статус **`not_tested`** (вместо него проверен реальный YouTube CDN `i.ytimg.com` Range 206 + детерминированные тесты SABR/UMP и `data_stall`).
3. **Глобальный IPv6 WAN:** недоступен в QEMU user-net (только ULA `fd...` на `br-lan`) -> живой global IPv6 имеет статус **`not_tested`**.
4. **Интерактивная браузерная сессия LuCI:** проверены живой `uhttpd` (`HTTP 403` / `HTTP 200` для `dpi_lab.js`) и автоматизированные DOM/polling/cancel/mobile-тесты (`tests/test_luci_dpi_lab.mjs`); ручной клик-тест в реальном браузере остаётся **`not_tested`**.

---

## 7. Итоговый вердикт

**`READY WITH LIMITATIONS`** — все обязательные функциональные, регрессионные, security-, сборочные (IPK + APK) и lifecycle-проверки на Ubuntu 24.04, OpenWrt 24.10.6 и OpenWrt 25.12.3 пройдены с нулём дефектов; известные ограничения окружения явно документированы.
