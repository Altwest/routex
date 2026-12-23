# Отчёт аудита стенда `<test-stand>` (OpenWrt 24.10.6 + RouteX 3.2.22)

## 1. Параметры стенда

- **WSL-дистрибутив:** `<test-stand>` (WSL2, полностью изолирован от `Ubuntu-24.04` и `<test-env>`)
- **ОС:** OpenWrt `24.10.6` (`x86/64`, `r29141-81be8a8869`)
- **Установленный RouteX:** `3.2.22` (backend `/usr/lib/routex`, CLI `/usr/bin/routex`, init `/etc/init.d/routex`, UCI `/etc/config/routex`, LuCI `/www/luci-static/resources/view/routex/`)
- **Рабочий каталог артефактов:** `<validation-artifacts>` (безопасная очистка `<validation-artifacts>/clean-local.sh` с проверкой `pwd` и `realpath` `^<validation-artifacts>/`)
- **Ручной вход:** `wsl -d <test-stand>`
- **Локальный web-интерфейс LuCI:** `http://<test-endpoint>/cgi-bin/luci` (привязан строго к `<test-endpoint>`; логин `<test-user>`, тестовый пароль `<test-password>`; запуск: `sh <validation-artifacts>/web-local.sh start`)
- **Остановка стенда:** `wsl --terminate <test-stand>`

---

## 2. Результаты проверок (Этап 2)

| Проверка | Результат | Подробности |
| --- | :---: | --- |
| Запуск OpenWrt 24.10.6 | **PASS** | `DISTRIB_RELEASE='24.10.6'`, `ucode`, BusyBox `ash`/`awk`, `opkg` |
| Установка RouteX `3.2.22` | **PASS** | `/usr/bin/routex show_version` -> `3.2.22` |
| Init script | **PASS** | `/etc/init.d/routex enable`, `enabled`, `disable`, `status` (`INIT_ENABLE=PASS`, `INIT_DISABLE=PASS`) |
| UCI, миграции и валидатор | **PASS** | `migration.uc migrate` и `validator.uc validate-runtime` (`UCI_MIGRATE_VALIDATE=PASS`) |
| Все 5 ядер (`cores/SHA256SUMS`) | **PASS** | 10/10 контрольных сумм `OK`: `sing-box` stable (`1.12.22`), tiny (`1.12.22`), extended (`1.14.10-extended-2.7.6`), extended-compressed (`1.14.10-extended-2.7.6`), `tachyon-core` (`0.7.7`) |
| Legiz lists (`legiz_ru_bundle`, `legiz_no_russia_hosts`, `legiz_rknasnblock`, `legiz_discord_voice`) | **PASS** | Проверено на всех 5 ядрах (`dns_leak=0` для `subnets-only`) |
| Custom rule-set URL (`.srs`, `.json`, `.lst`, `.txt`, mixed) | **PASS** | Разделение domains/subnets, HTML-отклонение, сохранение кэша |
| IPv4, IPv6, kill switch, `RouteXGuard`, nftables streaming | **PASS** | `tests/test_nft_streaming.sh` (57 000 IPv4 + 5 000 IPv6 + rollback + `RouteXGuard`) + `tests/test_rulesets_end_to_end.sh` |
| ACL и security tests | **PASS** | `tests/test_acl.sh`, `tests/test_rulesets_security.sh` |
| Upgrade и uninstall | **PASS** | Подтверждено строгим `opkg` (`3.2.22 -> 3.2.16 -> 3.2.22` и uninstall с сохранением `/etc/config/routex`, см. `docs/package-dependencies-ci-audit.md`) |
| Web-интерфейс LuCI (`<test-endpoint>`) | **PASS** | `uhttpd` слушает строго `<test-endpoint>`, `/cgi-bin/luci` отдаёт форму входа (`HTTP 403`, `<title><test-stand> - LuCI</title>`), статика `main.js` отдаётся с `HTTP 200` |

---

## 3. Матрица 5 ядер в `<test-stand>`

| Ядро | Версия | Итог |
| --- | --- | :---: |
| `sing-box-stable` | `1.12.22` | **PASS** |
| `sing-box-tiny` | `1.12.22` | **PASS** |
| `sing-box-extended` | `1.14.10-extended-2.7.6` | **PASS** |
| `sing-box-extended-compressed` | `1.14.10-extended-2.7.6` | **PASS** |
| `tachyon-core` | `tachyon-0.7.7` | **PASS** |
