# Финальный отчёт валидации: интеграция диагностики ТСПУ в RouteX Smart DPI Lab

> **Status:** `Historical / Superseded` — промежуточный отчёт по завершении этапов 1–6 (2026-12-25, до Tasks 10–16). Актуальный сводный статус релиза `3.2.24` и единая матрица проверок находятся в [Release Final Report (Task 16)](dpi-lab-tspu-diagnostics-release-final-report.md).

- **Дата:** 2026-12-25
- **Этапы:** Задачи 1–6 (Аудит -> Фундамент IPv4/IPv6 и uTLS -> Transport Diagnostics -> Media Probe & Node Discovery -> LuCI UI -> Финальная валидация и документация)
- **ADR:** `docs/dpi-lab-tspu-diagnostics-adr.md` (статус: `Implemented`)

---

## 1. Реализованные функции

1. **IPv6 capability и разделение семейств (`dpi_lab/ipv6.uc`, `sandbox.uc`, `measurement.uc`):**
   - точная детекция глобального IPv6 (`supported` / `not_configured` / `unsupported` / `error`), фильтрация ULA `fc00::/7`, link-local `fe80::/10`, loopback `::1` и проверка `default` IPv6 route;
   - раздельные `nftables` sets `lab_targets_v4` (`ipv4_addr`) и `lab_targets_v6` (`ipv6_addr`) в `RouteXLabSandbox`;
   - явное поле `family` и блок `families.ipv4` / `families.ipv6`, статус `not_tested` при отсутствии IPv6 или неактивном IPv6 sandbox (защита от ложного «успеха»).
2. **uTLS capability и fallback (`dpi_lab/utls.uc`):**
   - обнаружение `/usr/bin/utlscurl`, фиксированный allowlist профилей (`chrome`, `android`, `ios`, `safari`, `firefox`, `edge`), отклонение неизвестных/вредоносных профилей, прозрачный fallback на `curl`.
3. **Транспортная диагностика (`dpi_lab/transport.uc`):**
   - read-only проверки: baseline без стратегии, целевой SNI vs чужой SNI (`www.cloudflare.com`), изолированная `strategy_probe` через `sandbox.uc`, 2-кратная объёмная проба на `freeze`, DNS через RouteX и мимо FakeIP (DoH);
   - таксономия `open`, `sni`, `freeze`, `ipdrop`, `tlsstall`, `inconclusive` (включая составные классы, например `["sni", "freeze"]`) и рекомендации (`none`, `strategy`, `change_node`, `strategy_or_change_node`, `tunnel`, `retry_later`);
   - строгая изоляция от числового `score` (`0..100`) стратегий.
4. **Media probe (`dpi_lab/media_probe.uc`):**
   - Range-проба `videoplayback` (`0-262143`, 256 КБ) с измерением DNS/TCP/TLS/TTFB/скорости/data-фазы;
   - честная трактовка SABR/UMP (`status: "service_response"`, `media_interpretation: "sabr_ump_control_response"`, `stall: false`), проверка `expire=<unix>` (`expired_url`, `retryable: true`), SSRF-allowlist (pre-DNS и post-DNS) и запрет `curl -L`.
5. **Обнаружение узлов (`dpi_lab/nodes.uc`):**
   - ручной список и импорт, DNS A/AAAA, прямое чтение `/proc/net/nf_conntrack` в `ucode` (без CLI `conntrack`), дедупликация, TCP 443 check, `max_nodes`, честная классификация (`google`, `ggc`, `unknown`, `fake_ip`, `local_forbidden`).
6. **Job-инфраструктура и watchdog (`dpi_lab/lab.uc`, `routex-read`):**
   - поддержка всех 4 `job_kind`: `strategy_test`, `transport_diagnostic`, `media_probe`, `node_discovery`;
   - защита от параллельных jobs, PID + `starttime` контроль, watchdog для зависших/упавших worker-процессов с автоматической очисткой песочницы;
   - строгое разделение read-only (`routex-read`) и write (`routex-config`) действий.
7. **LuCI UI (`luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js`):**
   - вкладка **«ТСПУ и Транспорт»** с 4 секциями (Транспортная диагностика, Media probe, Обнаружение узлов, Возможности окружения), адаптивной desktop/mobile разметкой, polling/cancel/reload и клиентской валидацией.

---

## 2. Список изменённых и созданных файлов

| Файл | Изменение |
| --- | --- |
| `routex/files/usr/lib/routex/dpi_lab/ipv6.uc` | Создан |
| `routex/files/usr/lib/routex/dpi_lab/utls.uc` | Создан |
| `routex/files/usr/lib/routex/dpi_lab/transport.uc` | Создан |
| `routex/files/usr/lib/routex/dpi_lab/media_probe.uc` | Создан |
| `routex/files/usr/lib/routex/dpi_lab/nodes.uc` | Создан |
| `routex/files/usr/lib/routex/dpi_lab/sandbox.uc` | Обновлён (IPv4/IPv6 sets) |
| `routex/files/usr/lib/routex/dpi_lab/measurement.uc` | Обновлён (A/AAAA, `families`, bypass guard) |
| `routex/files/usr/lib/routex/dpi_lab/lab.uc` | Обновлён (`job_kind`, watchdog, 12 новых actions, `capabilities`) |
| `routex/files/usr/bin/routex-read` | Обновлён (read-only whitelist для 6 диагностических actions) |
| `luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js` | Обновлён (вкладка «ТСПУ и Транспорт», валидаторы, responsive CSS) |
| `tests/test_dpi_lab_foundation.sh` | Создан |
| `tests/test_dpi_lab_transport.sh` | Создан |
| `tests/test_dpi_lab_media_nodes.sh` | Создан |
| `tests/test_luci_dpi_lab.mjs` | Создан |
| `docs/dpi-lab-tspu-diagnostics-adr.md` | Создан и обновлён (`Implemented`) |
| `docs/dpi-lab-tspu-diagnostics-final-report.md` | Создан |
| `README.md`, `CHANGELOG.md` | Обновлены |

---

## 3. Список тестов и результаты

| Набор / проверка | Результат | Комментарий |
| --- | :---: | --- |
| `ucode -c` (все `.uc` в `routex/files/`) | **PASS** | `0` ошибок синтаксиса |
| `node --check dpi_lab.js` + `bash -n build.sh` | **PASS** | `0` ошибок |
| `shellcheck` (`test_dpi_lab_*.sh`) | **PASS** | `0` предупреждений и ошибок |
| `tests/test_dpi_lab_foundation.sh` | **PASS** | Ubuntu, OpenWrt 24.10.6, OpenWrt 25.12.3 |
| `tests/test_dpi_lab_transport.sh` | **PASS** | Ubuntu, OpenWrt 24.10.6, OpenWrt 25.12.3 |
| `tests/test_dpi_lab_media_nodes.sh` | **PASS** | Ubuntu, OpenWrt 24.10.6, OpenWrt 25.12.3 |
| `tests/test_luci_dpi_lab.mjs` | **PASS** | Все 4 секции, валидаторы, polling, cancel, pagehide, SABR/UMP, mobile CSS |
| `tests/test_luci_security.mjs` | **PASS** | URL schemes, XSS escaping, ACL |
| `tests/test_luci_legiz.mjs` | **PASS** | Без регрессий |
| `tests/test_acl.sh` | **PASS** | ACL read/write подтверждены |
| Существующие `tests/*.sh` (21 регрессионный скрипт) | **19 PASS / 2 ENV-SKIP** | Все применимые к хосту тесты (`test_install.sh`, `test_install_downgrade.sh`, `test_adblock.sh`, `test_nft_streaming.sh`, `test_rulesets_*`, `test_b01..b10_*`, `test_task4_*`, `test_task7_*`, `test_forkop_*`, `test_mirrors_*`, `test_config_runtime_invariants.sh`, `test_legiz_cache_isolation.sh`, `test_busybox_ruleset_cleanup.sh`) — **PASS**. `test_core_compatibility.sh` требует внешние бинари в `/opt/routex-test/cores/`; `test_openwrt_runtime.sh` на WSL2 прошёл все проверки DPI Lab sandbox и остановился на создании zombie-процесса под WSL2 PID 1. |

---

## 4–6. Результаты по окружениям

| Параметр | Ubuntu 24.04 (WSL2 host) | OpenWrt 24.10.6 (QEMU VM) | OpenWrt 25.12.3 (QEMU VM) |
| --- | --- | --- | --- |
| Архитектура | `x86_64` | `x86_64` (`Linux 6.6.127`, `opkg`) | `x86_64` (`Linux 6.12.85`, `apk`) |
| `nft` | `/usr/sbin/nft` | `/usr/sbin/nft` (`v1.1.1`) | `/usr/sbin/nft` (`v1.1.6`) |
| `curl` | `/usr/bin/curl` (`8.5.0`) | `/usr/bin/curl` (`8.23.0`) | `/usr/bin/curl` (`8.23.0`) |
| `dig` | отсутствует | `/usr/bin/dig` | `/usr/bin/dig` |
| `conntrack` CLI / `/proc/net/nf_conntrack` | нет / нет | CLI нет / `/proc/net/nf_conntrack` **PRESENT** | CLI нет / `/proc/net/nf_conntrack` **PRESENT** |
| `utlscurl` | отсутствует (`fallback: curl`) | отсутствует (`fallback: curl`) | отсутствует (`fallback: curl`) |
| IPv6 | нет default / global | только ULA `fdce:...` (`not_configured`, `ula_only: true`) | только ULA `fd3b:...` (`not_configured`, `ula_only: true`) |
| Доступная RAM | `5985 MB` / `6262 MB` | `404 MB` / `482 MB` | `407 MB` / `483 MB` |
| Свободный диск | `232 GB` (`/`) | `59.9 MB` (`/`), `237.4 MB` (`/tmp`) | `57.4 MB` (`/`), `237.8 MB` (`/tmp`) |
| Тесты DPI Lab + ACL | **PASS** | **PASS** | **PASS** |
| `/etc/config/routex` (read-only инвариант) | — | **UNCHANGED** (`7290aabe1a727427a73c5945917f1213`) | **UNCHANGED** (`f4a541df74afd64f5f9e3c92dc260b31`) |

---

## 7. Установленные зависимости

- **Новых обязательных зависимостей не добавлено (`0` пакетов установлено в окружениях).** Пакет `routex` остаётся `PKGARCH:=all`.

---

## 8. Проверки безопасности

- **SSRF:** отклоняются `http://`, IP-литералы в доменах/URL, RFC1918 (`10/8`, `172.16/12`, `192.168/16`), loopback (`127/8`, `::1`), link-local (`169.254/16`, `fe80::/10`), ULA (`fc00::/7`), CGNAT (`100.64/10`), fake-IP (`198.18/15`, `2001:2::/48`) и локальные домены (`.lan`, `.local`, `localhost`) как до DNS, так и после DNS-резолва.
- **Редиректы:** `curl -L` не используется ни в одном диагностическом модуле; кросс-доменные `3xx` помечаются `redirect_blocked: true`.
- **Инъекции и curl-флаги:** shell-метасимволы отклоняются в UI и backend; в UI отсутствуют поля для передачи произвольных флагов `curl`; действуют лимиты длины URL (`4096` байт) и списка узлов (`4096` байт / `50` записей).
- **ACL и read/write:** `routex-read` разрешает только `*_status` и `*_result`, отклоняя `*_start` и `*_cancel` (`permission_denied`); `test_luci_security.mjs` и `test_acl.sh` пройдены.
- **Read-only гарантия:** ни один из новых режимов не изменяет `/etc/config/routex` и не применяет стратегии автоматически.

---

## 9. Проверки cleanup / recovery / rollback

- После завершения всех тестов в OpenWrt 24.10.6 и 25.12.3 подтверждено:
  - `0` оставшихся таблиц `inet RouteXLabSandbox`;
  - `0` зависших worker-процессов `dpi_lab/lab.uc run-job`;
  - `0` утёкших временных файлов `tr_err_*.tmp`, `mp_hdr_*.tmp`, `mp_err_*.tmp`;
  - watchdog корректно завершает зависшие/аварийные jobs всех 4 типов и очищает песочницу;
  - Quick Test / Smart / Full / Retest / History / Scheduler / Safe Apply / Rollback сохранили полную обратную совместимость, а `transport_class` не смешивается со `score`.

---

## 10. Известные ограничения

- Без `/usr/bin/utlscurl` используется системный `curl` (`fallback: "curl"`).
- Без пассивного SNI-сниффера `/proc/net/nf_conntrack` отдаёт только IP и объём трафика (hostname заполняется из ручного/импортированного списка).
- Без установленных `zapret`/`zapret2` или `nft` шаг `strategy_probe` пропускается (`status: "skipped"`).
- Ссылки `videoplayback` имеют ограниченный срок жизни (`expire=<unix>`) и при истечении требуют обновления из DevTools.

---

## 11. Рекомендации для следующего релиза

1. Добавить опциональный архитектурный пакет/провайдер для `utlscurl` (x86_64 / aarch64 / mips) при наличии открытых сборок с верификацией SHA-256.
2. Рассмотреть опциональную кнопку ручного копирования выбранного `googlevideo`-узла из таблицы Node Discovery в форму Transport Diagnostics.
3. Добавить `tests/test_dpi_lab_*.sh` и `tests/test_luci_dpi_lab.mjs` в `.github/workflows/ci.yml` для автоматического прогона на каждом PR.
