# Draft PR: Миграция Forkop (UCI 2.0.0) → RouteX (UCI 1.0.6)

> **Статус релиза:** новая публичная версия RouteX **пока не выпускается**. Ветка `feature/forkop-migration` подготовлена только для локального ревью и проверки; теги, публикация артефактов, `git push` и слияние в основную/релизную ветку не выполнялись, публичная версия RouteX не изменялась.

---

## 1. Краткое описание

Реализован безопасный перенос рабочей конфигурации **Forkop** (базовая точка: коммит `129d303`, формат UCI `2.0.0`) в **RouteX** (формат UCI `1.0.6`):

- Пользователь может выполнить **предпросмотр результата до внесения изменений** (`sh install.sh --preview-forkop` или `routex migrate_forkop preview`), увидев сводку, преобразования, предупреждения, неподдерживаемые элементы и замаскированный итоговый `/etc/config/routex` (без утечки секретов).
- До остановки Forkop установщик выполняет **fail-closed pre-flight проверку**: валидирует UCI-модель (`config/validator.uc`), генерирует временную конфигурацию ядра (`singbox/generator.uc`) и проверяет её именно тем ядром (`sing-box check` или `tachyon-core check`), с которым запустится RouteX.
- При сбое переключения (установка пакетов, смена ядра, запуск `/etc/init.d/routex` или health-check) установщик автоматически выполняет **офлайн-откат** к прежним пакетам, конфигам, правилам `nftables`, `dnsmasq` и рабочему состоянию сервисов `forkop` / `forkop-state`.

---

## 2. Изменённые и добавленные компоненты

| Компонент | Назначение |
|---|---|
| `routex/files/usr/lib/routex/config/forkop_migration.uc` | Конвертер Forkop UCI `2.0.0 → 1.0.6` (все 12 типов секций), строгий контроль версий (`2.0.0` only), маскирование секретов (`redact_model`, `sanitize_report_result`), автономный CLI (`preview`, `convert`, `apply`, `rollback`). |
| `routex/files/usr/bin/routex` | Подкоманда `routex migrate_forkop ...`. |
| `routex/files/usr/lib/routex/config/router_origin.uc` | Исправление обработки пустой строки `""` от `uci.get("mwan3.globals.mmx_mask")` при отсутствии `mwan3`. |
| `install.sh` | Флаги `--preview-forkop` / `--dry-run`, `--migrate-forkop`, `--forkop-config`, неинтерактивная защита, fail-closed pre-flight проверка выбранным ядром, фиксация SHA-256 `tachyon-core`, безопасная сводка ошибок (`stage=..., exit_code=...`), офлайн-комплект отката (`/etc/routex/forkop-rollback`), журнал восстановления после прерывания, `apk extract --destination` для OpenWrt 25.x. |
| `tests/test_forkop_migration.sh` | Модульные тесты конвертера, контроля версий, маскирования секретов, `validator.uc` и `singbox/generator.uc` под OpenWrt `ucode` + `libuci`. |
| `tests/test_forkop_install.sh` | 104 песочничных проверки установщика (`opkg` и `apk`, preview, 1.x/unknown, секреты, fail-closed pre-flight, откат, восстановление после обрыва, фиксация SHA-256 `tachyon-core`). |
| `.github/workflows/ci.yml` | Подключение новых тестов и `shellcheck` в CI. |
| `docs/FORKOP_MIGRATION.md` | Документация соответствия схем, оценка `1.x`, руководство пользователя. |
| `docs/FORKOP_MIGRATION_TEST_PLAN.md` | Матрица тестирования миграции. |

---

## 3. Результаты тестов

- `git diff --check` — **OK**
- `shellcheck -s dash install.sh tests/test_forkop_install.sh tests/test_forkop_migration.sh` — **0 предупреждений**
- `sh tests/test_acl.sh` — **PASS**
- `sh tests/test_forkop_install.sh` — **104 passed, 0 failed**
- `sh tests/test_install.sh` — **622 passed, 0 failed**
- `sh tests/test_forkop_migration.sh` (на OpenWrt 24.10.6 VM под реальным `ucode` + `libuci`) — **PASS**
- `sh tests/test_openwrt_runtime.sh` (на OpenWrt 24.10.6 VM) — **PASS**
- Сборка `bash build.sh 3.2.13` + проверка `SHA256SUMS` и содержимого `routex_3.2.13.{ipk,apk}`, `luci-app-routex_3.2.13.{ipk,apk}`, `luci-i18n-routex-ru_3.2.13.{ipk,apk}` — **PASS** (`forkop_migration.uc`, `router_origin.uc`, обновлённый `usr/bin/routex` присутствуют в обоих форматах).

---

## 4. Сценарии pre-flight отказа и автоматического отката

1. **Отказ до остановки Forkop (fail-closed pre-flight):**
   - Отсутствие `config/validator.uc` (`stage=preflight_validator_missing`), `singbox/generator.uc` (`stage=preflight_generator_missing`) или бинарника выбранного ядра (`stage=preflight_core_missing`) немедленно прерывает миграцию с кодом `1`; Forkop не останавливается, `/etc/config/routex` не создаётся.
   - При запрошенном `--core tachyon-core` и отсутствии `tachyon-core` установщик **не** подменяет ядро на `sing-box`.
   - При невалидном параметре в `outbound_jsons` (проходит UCI-конвертацию, но отклоняется `sing-box check`) установщик завершается с `exit 1` (`stage=preflight_core_check`), PID `sing-box` Forkop не меняется, секреты из ошибки не попадают в stdout/stderr/`/tmp/routex-install.log`, LAN-клиент продолжает обслуживаться Forkop.
2. **Автоматический офлайн-откат при сбое переключения:**
   - При занятом обязательном порте RouteX `127.0.0.1:4534` (`service-mixed-in`) pre-flight проходит, но реальный запуск RouteX падает с `EADDRINUSE` → `install.sh` возвращает код `4`, удаляет RouteX и `/etc/config/routex`, восстанавливает пакеты и конфиги Forkop, `forkop.nft`, `dhcp`, перезапускает `forkop` и `forkop-state` и подтверждает возврат `ForkopTable` и живого LAN-трафика.
   - При прерывании процесса на этапе `forkop_removed` следующий запуск установщика восстанавливает Forkop по журналу `/etc/routex/update-state`.

---

## 5. Проверка LAN-маршрутизации

На OpenWrt 24.10.6 VM подключён изолированный LAN-клиент (`ip netns e2e-lan-client`, `192.168.1.50/24`, шлюз и DNS `192.168.1.1`, **без** `--proxy` и proxy-переменных).
Проверены два назначения — совпавшее с правилом (`proxied.routex-e2e.net`) и не совпавшее (`direct.routex-e2e.net`) — в четырёх состояниях:
- **До миграции (Forkop 2.0.0):** `proxied.routex-e2e.net → 198.18.0.x (FakeIP) + route="proxied"`; `direct.routex-e2e.net → 10.0.2.2 + route="direct"`.
- **После pre-flight отказа (Forkop не остановлен):** идентичные DNS-ответы и маршруты.
- **После сбоя переключения и отката (Forkop восстановлен):** идентичные DNS-ответы и маршруты.
- **После успешной миграции (RouteX 3.2.13 на `sing-box-forkop` и на `tachyon-core 0.7.6`):** идентичные DNS-ответы и маршруты.

---

## 6. Проверка SHA-256 `tachyon-core`

- Бинарник `tachyon-core` (установленный или подготовленный во временном каталоге на этапе pre-flight) фиксируется по пути и SHA-256 (`PREFLIGHT_CORE_SOURCE`, `PREFLIGHT_CORE_BIN`, `PREFLIGHT_CORE_SHA256`, `PREFLIGHT_CORE_PKG_FILE`).
- При переключении повторное обращение к API релизов исключено; после установки `/usr/bin/tachyon-core` повторно сверяется по SHA-256.
- Подтверждено:
  - в `tests/test_forkop_install.sh` (Tests 18–19): при подмене источника релизов с `v1.0.0` на `v2.0.0` между pre-flight и установкой устанавливается именно проверенный `v1.0.0` (1 обращение к API); при уже установленном `tachyon-core` — 0 обращений к API и сохранение исходного SHA-256;
  - на OpenWrt 24.10.6 VM: успешный переход `Forkop 2.0.0 → RouteX 3.2.13 + tachyon-core 0.7.6` с совпадением SHA-256 `7974cffd7c643cf7b6fcbcc3da6cf5df3007a1b6a9e1b72aa71f736e911a0cbc` и проверкой LAN-клиента.

---

## 7. Известные ограничения

- **Forkop `1.x`:** прямая миграция не поддерживается (`unsupported_version_1x`). Пользователь должен сначала штатно обновить Forkop до `2.0.0`, чтобы выполнить миграцию схемы `1.x → 2.0.0` и очистить legacy-артефакты `dnsmasq`/`crontab`.
- **VPN-туннели (`config tunnel` / `config tunnel_peer`):** встроенные WireGuard, AmneziaWG, WARP, OpenVPN-client, OpenConnect и Tailscale-outbound не имеют прямого аналога в UCI RouteX — помечаются в `unsupported` с рекомендацией подключить интерфейс через OpenWrt + «Туннели» RouteX; опустевшие connection-секции безопасно отключаются.
- **Неподдерживаемые протоколы и опции:** ссылки/серверы `tuic`, `anytls`, `naive`, `mieru`, `trusttunnel`, серверы `openvpn`/`wireguard`/`amneziawg`, а также `static_hosts_text`, `enable_yacd_wan_access`, локальные файлы подписок, `override_suffix`/`override_rename`/`override_patch`, смешанный per-link `detour_section`, DNS-схемы `tcp://`/`quic://`/`h3://` и `include_groups` в `fallback_level` выводятся в предупреждениях/неподдерживаемых элементах предпросмотра.

---

## 8. Инструкция по ручной проверке

1. **Предпросмотр без изменений (на роутере с Forkop 2.0.0):**
   ```sh
   sh install.sh --preview-forkop --lang ru
   ```
   Убедиться, что выводятся сводка и замаскированный UCI (`<REDACTED>`), `/etc/config/routex` не создан, `forkop` продолжает работать.
2. **Миграция на RouteX (с сохранением `sing-box` или переключением на `tachyon-core`):**
   ```sh
   sh install.sh --migrate-forkop --lang ru
   # или с Tachyon Core:
   sh install.sh --migrate-forkop --core tachyon-core --lang ru
   ```
3. **Проверка после переключения:**
   ```sh
   /etc/init.d/routex status
   nft list table inet RouteXTable
   ucode -L /usr/lib/routex /usr/lib/routex/config/validator.uc validate-runtime
   ```
4. **Повторный предпросмотр или импорт из сохранённой резервной копии:**
   ```sh
   routex migrate_forkop preview /etc/config/forkop.routex-backup --lang ru
   routex migrate_forkop apply /etc/config/forkop.routex-backup --lang ru
   ```
