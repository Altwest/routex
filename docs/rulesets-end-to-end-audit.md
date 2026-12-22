# Сквозной интеграционный аудит: Legiz, региональные списки, custom rule-sets и потоковый nftables

Дата: 2026-12-20  
Интеграционный тест: `tests/test_rulesets_end_to_end.sh`  
Окружение: OpenWrt 24.10.6 (`x86_64`, реальный `ucode` + BusyBox `awk`), Windows Node.js `v26.13.1`, WSL2 Ubuntu 24.04 (`shellcheck`, `jq`, `msgfmt`, OpenWrt SDK 24.10.6 IPK & 25.12.3 APK).

---

## 1. Тестовая конфигурация UCI

- `settings`: `block_leaks='1'`, `dns_type='udp'`, `dns_server='8.8.8.8'`, `bootstrap_dns_server='8.8.8.8'`, `update_interval='1d'`.
- `section 'main'` (`action='bypass'`):
  - `community_lists`: `legiz_ru_bundle`, `legiz_no_russia_hosts`, `legiz_rknasnblock`, `legiz_discord_voice`
  - `custom_rulesets_enabled='1'`
  - `custom_rulesets`:
    - `https://e2e.example/custom.srs` (`.srs`)
    - `https://e2e.example/custom.json` (`.json`)
    - `https://e2e.example/custom.txt` (`.txt`)
    - `https://e2e.example/mixed-noext` (смешанный domain/IP без расширения)
- `section 'sec_dns'` (`action='dns'`):
  - `community_lists`: `legiz_no_russia_hosts`
  - `custom_rulesets_enabled='1'`
  - `custom_rulesets`: `https://e2e.example/mixed-noext`
- `section 'legacy_section'` (`action='bypass'`):
  - `community_lists`: `russia_inside`, `domain_suffix`: `legacy.example` (проверка обратной совместимости старых секций RouteX без `custom_rulesets_enabled`).

---

## 2. Последовательность действий и результаты (18 шагов)

| Шаги | Действие | Результат |
| --- | --- | --- |
| 1 | Создание тестовой UCI-конфигурации (`main`, `sec_dns`, `legacy_section`) | **PASS** |
| 2 | Миграция `config/migration.uc migrate` и валидация `config/validator.uc validate-runtime` | **PASS**: `legiz_no_russia_hosts` автоматически перенесён из `main.community_lists` в `main.community_lists_disabled` (без удаления из UCI), `custom_rulesets` (4 URL) не изменены |
| 3 | Загрузка и разделение custom rule-sets (`routing/custom_rulesets.uc`, v1) | **PASS**: созданы `main-custom-domains-ruleset.json`, `main-custom-subnets-ruleset.json`, `sec_dns-custom-domains-ruleset.json`; для `sec_dns` подсетевой файл не создаётся |
| 4–6 | Генерация `sing-box` 1.14 config (`singbox/generator.uc`), проверка `dns.rules`, `route.rules`, тегов и remote cache (`ruleset_cache.uc`) | **PASS**: 0 дублирующихся тегов, все IP-only и subnet-списки отсутствуют в `dns.rules`, доменные присутствуют в `dns.rules` и `route.rules`, кэш remote `.srs` создан с `initial_path` |
| 7–8 | Потоковая загрузка IPv4 (4 000+ уник.) + IPv6 (2 уник.) в `RouteXTable` и зеркалирование в `RouteXGuard` (`block_leaks=1`) | **PASS**: только вызовы `nft -f -` через stdin (0 длинных `argv`), `RouteXGuard` получил идентичное число IPv4 и IPv6 подсетей |
| 9–10 | Обновление списков до `v2` (custom + remote cache) | **PASS**: файлы `main-custom-*.json` и `.snapshot` атомарно обновлены до `v2` |
| 11 | Переключение `main`: `legiz_ru_bundle -> russia_inside` | **PASS**: `russia_inside` активен, `legiz_no_russia_hosts` восстановлен, `legiz_ru_bundle` в `community_lists_disabled`, конфиг валиден |
| 12–13 | Возврат `russia_inside -> legiz_ru_bundle` + повторная генерация (перезапуск RouteX) | **PASS**: `russia_inside` и `legiz_no_russia_hosts` в `community_lists_disabled`, 0 дублирующихся `rule_set` tags |
| 14–15 | Имитация недоступных URL (`curl` exit 28) и ошибки `nft` -> проверка rollback | **PASS**: `kept_previous: true`, `main-custom-*.json` и remote `.snapshot` остались идентичны `v2`; при сбое `nft` содержимое `RouteXTable_routex_subnets` не изменено |
| 16–18 | Остановка сервиса, снятие kill switch (`nft delete table inet RouteXGuard`) и повторный запуск | **PASS**: `RouteXGuard` удалён, при перезапуске таблицы и sets восстановлены потоково через `nft -f -`, конфиг пересобран без дублей |

---

## 3. Сгенерированные `rule_set` tags и проверка DNS / route rules

- **Активные `rule_set` tags (`main` на `legiz_ru_bundle`)**:
  - `main-legiz_ru_bundle-community-ruleset` -> `dns.rules` + `route.rules`
  - `main-legiz_rknasnblock-community-ruleset` -> **только `route.rules`** (отсутствует в `dns.rules`)
  - `main-legiz_discord_voice-community-ruleset` -> **только `route.rules`** (отсутствует в `dns.rules`)
  - `main-custom-domains-ruleset` -> `dns.rules` + `route.rules`
  - `main-custom-subnets-ruleset` -> **только `route.rules`** (отсутствует в `dns.rules`)
  - `sec_dns-legiz_no_russia_hosts-community-ruleset` -> `dns.rules`
  - `sec_dns-custom-domains-ruleset` -> `dns.rules` (`sec_dns-custom-subnets-ruleset` отсутствует)
  - `legacy_section-russia_inside-community-ruleset` -> `dns.rules` + `route.rules`
- **Подтверждение отсутствия утечек**:
  - `legiz_rknasnblock`, `legiz_discord_voice`, `main-custom-subnets-ruleset`, `sec_dns-custom-subnets-ruleset` и снятый дубль `main-legiz_no_russia_hosts-community-ruleset` **отсутствуют в `dns.rules`**.
  - При `block_leaks=1` все загруженные подсети зеркалируются в `RouteXGuard` в той же атомарной транзакции `nft -f -`.

---

## 4. Результаты полного pipeline и сборки

- `tests/test_rulesets_end_to_end.sh` (OpenWrt 24.10.6 `ucode` + BusyBox `awk`) — **PASS**
- `tests/test_openwrt_runtime.sh` — **PASS**
- `tests/test_nft_streaming.sh` — **PASS**
- `tests/test_forkop_migration.sh` — **PASS**
- `tests/test_luci_legiz.mjs` + `node scripts/build-luci-main.mjs --check` + `node --check` — **PASS**
- `shellcheck`, `jq empty`, `msgfmt -c`, `dash tests/test_acl.sh` — **PASS**
- `./build.sh 3.2.22` (IPK 24.10.6 + APK 25.12.3) — **PASS**

---

## 5. Известные локальные ограничения

- Локальное ядро WSL2 (`5.10.16.3-microsoft-standard-WSL2`) не поддерживает kernel `nft_tables`, а `dockerd` не запущен; транзакции `nft -f -`, зеркалирование `RouteXGuard` и rollback проверены с помощью stateful mock `nft`.
- Локальный бинарник `sing-box` не установлен; вызовы `sing-box rule-set decompile` и `sing-box rule-set match -f source` проверены через mock `sing-box` + структурную JSON-валидацию в `ucode`.
