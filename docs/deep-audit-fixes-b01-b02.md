# Исправление функциональных проблем B-01 и B-02 (Задача 4)

**Дата:** `2026-12-21`  
**Область:** только **B-01** и **B-02** из [deep-audit-backend-findings.md](deep-audit-backend-findings.md)  
**Логи проверок:** `/opt/routex-3.2.22-deep-audit/logs/fixes-b01-b02/`

---

## 1. Изменённые файлы

| Файл | Назначение изменения |
| --- | --- |
| `routex/files/usr/lib/routex/config/rule.uc` | **B-02:** добавлены `legiz_rknasnblock: true` и `legiz_discord_voice: true` в `community_subnet_lists` |
| `routex/files/usr/lib/routex/service/state.uc` | **B-01 / B-02:** добавлен параметр `active_custom_rulesets` в `rule_has_nft_list_update_source()`, `has_nft_list_update_sources_from_sections()` и CLI; добавлен `rule.<name>.custom_rulesets` в `nft_runtime_signature_body()` |
| `routex/files/usr/lib/routex/nft/apply.uc` | **B-01:** `connections.active_custom_rulesets(section)` учтены в `section_has_subnet_update_sources()`, `section_priority_needs_ip_port_rules()`, `nft_rule_signature_body()` и `prepare_retained_destination_sets()` |
| `routex/files/usr/lib/routex/components/updates.uc` | **B-01 / B-02:** в `import_builtin_subnets_from_rule()` добавлена выгрузка и декомпиляция `is_community_subnets_only()` (`.srs` → nftables); `import_custom_rulesets_from_rule()` перенесён в `update_section_subnet_lists()` и передаёт `*-custom-subnets-ruleset.json` в `add_json_ruleset_subnets_to_nft_for_section()` (единая транзакция `finish_section_nft_collection` с rollback) |
| `routex/files/usr/lib/routex/config/connections.uc` | **B-01 (сопутствующий дефект вызова):** в `active_custom_rulesets_value()` заменён вызов `list_option_value_from_array()` (объявленной ниже в файле, что давало `Type error` в `ucode` при первом вызове из `nft/apply.uc`) на `join(" ", active_custom_rulesets(section) || [])` |
| `tests/test_b01_b02_regressions.sh` | Новый регрессионный тест (12 сценариев: B-01, B-02, IPv4/IPv6, `RouteXGuard`, rollback, сохранение cache, `nft_signature`, `list_signature`, отсутствие IP-only в `dns.rules`) |

---

## 2. Причины ошибок и описание исправлений

### B-01 — Custom subnet rulesets (`*-custom-subnets-ruleset.json`) не попадали в `nftables`
- **Причина:** `import_custom_rulesets_from_rule()` вызывался в `list_update_pass()` отдельно после `update_section_subnet_lists()` и не передавал `*-custom-subnets-ruleset.json` в `section_nft_collection` / `nft/apply.uc`; `rule_has_nft_list_update_source()`, `section_has_subnet_update_sources()`, `nft_runtime_signature_body()` и `nft_rule_signature_body()` не учитывали `active_custom_rulesets`. Дополнительно при первом вызове `connections.active_custom_rulesets_value()` из `nft/apply.uc` проявился дефект порядка объявления функции `list_option_value_from_array` в `config/connections.uc:745`.
- **Исправление:**
  1. `active_custom_rulesets` включены в `rule_has_nft_list_update_source()`, `section_has_subnet_update_sources()`, `section_priority_needs_ip_port_rules()`, `prepare_retained_destination_sets()`, `nft_runtime_signature_body()` и `nft_rule_signature_body()`.
  2. `import_custom_rulesets_from_rule()` включён в этапы `update_section_subnet_lists()` и при успешной публикации `*-custom-subnets-ruleset.json` передаёт его в `add_json_ruleset_subnets_to_nft_for_section()`. При ошибке скачивания старые файлы кэша сохраняются (`kept_previous: true`), а при ошибке `nft` `finish_section_nft_collection()` сохраняет предыдущие nft sets без частичного состояния.
  3. Исправлен `connections.active_custom_rulesets_value()`.

### B-02 — `legiz_rknasnblock` и `legiz_discord_voice` не учитывались в subnet signatures и nftables
- **Причина:** В `config/rule.uc:community_subnet_lists` были перечислены только legacy mixed-списки, но отсутствовали `legiz_rknasnblock` и `legiz_discord_voice`; в `components/updates.uc:import_builtin_subnets_from_rule()` обрабатывались только `community_subnets_module().urls[...]`.
- **Исправление:**
  1. `legiz_rknasnblock` и `legiz_discord_voice` добавлены в `config/rule.uc:community_subnet_lists` — `has_community_subnet_list()`, `community_service_has_subnet_list()`, `filter_community_subnet_lists_value()`, `nft_signature` и `list_signature` теперь их учитывают.
  2. В `import_builtin_subnets_from_rule()` для `is_community_subnets_only(service)` выполняется загрузка и декомпиляция `.srs` через `import_custom_ruleset_subnets_from_remote()` с передачей в `nftables`.
  3. В `dns.rules` оба списка по-прежнему не попадают (подтверждено тестами).

---

## 3. Тесты до и после

| Проверка | До исправления | После исправления | Лог |
| --- | :---: | :---: | --- |
| `rule.community_service_has_subnet_list("legiz_rknasnblock" / "legiz_discord_voice")` | `false` / `false` | **`true` / `true` (PASS)** | `03_test_b01_b02_regressions.log` |
| `rule-has-nft-list-update-source` (Legiz IP-only & custom URL) | `EXIT=1` (false) | **`EXIT=0` (PASS)** (`dns` → `EXIT=1`) | `03_test_b01_b02_regressions.log` |
| Изменение `nft_signature` & `list_signature` | не менялись | **PASS (меняются)** | `03_test_b01_b02_regressions.log` |
| `dash tests/test_b01_b02_regressions.sh` (12 сценариев) | — (новый) | **PASS** | `03_test_b01_b02_regressions.log` |
| `ucode -c` (все `.uc`) + `shellcheck -s dash` | PASS | **PASS** | `01_ucode_syntax.log`, `02_shellcheck_b01_b02.log` |
| `dash tests/test_nft_streaming.sh` | PASS | **PASS** | `04_test_nft_streaming.log` |
| `dash tests/test_rulesets_end_to_end.sh` | PASS | **PASS** | `05_test_rulesets_end_to_end.log` |
| `dash tests/test_rulesets_security.sh` | PASS | **PASS** | `06_test_rulesets_security.log` |
| `dash tests/test_forkop_migration.sh` | PASS | **PASS** | `07_test_forkop_migration.log` |
| `node tests/test_luci_legiz.mjs` | PASS | **PASS** | `08_test_luci_legiz.log` |
| `node tests/test_luci_security.mjs` | PASS | **PASS** | `09_test_luci_security.log` |
| `tests/test_core_compatibility.sh` (все 5 ядер) | PASS (5/5) | **PASS (5/5)** | `10_test_core_compatibility.log` |
| Реальный `sing-box check -c` (`1.14.10-extended-2.7.6`) | PASS | **PASS** | `11_singbox_check.log` |

---

## 4. Сборка IPK/APK и проверка на обеих QEMU VM OpenWrt

Сборка выполнена в изолированном каталоге `/opt/routex-3.2.22-deep-audit/build-b01-b02/src/dist/release/` (старые RC-архивы не затрагивались):
- `routex_3.2.22.ipk` (`648 640` Б, `SHA-256: f6d8dddf8f5ac040be6b950587358d1c634a5e79f311c509b3618fba355970a0`)
- `routex_3.2.22.apk` (`649 268` Б, `SHA-256: 066d51b0d295b301cd215ad61883fa8555ce8f94b972253dcfb40e6cd6a04c84`)
- `luci-app-routex_3.2.22.ipk` / `.apk`, `luci-i18n-routex-ru_3.2.22.ipk` / `.apk` — собраны без ошибок (`12_build_ipk_apk.log`).

| Проверка в QEMU VM | OpenWrt `24.10.6` (IPK / `opkg`) | OpenWrt `25.12.3` (APK / `apk`) |
| --- | :---: | :---: |
| Установка пакетов `3.2.22` + `id routexbyedpi` | **PASS** (`uid=32768`, `gid=32768`) | **PASS** (`uid=32768`, `gid=32768`) |
| B-02 (`rule.has_community_subnet_list` + `state.uc`) | **PASS** | **PASS** |
| B-01 (`custom_rulesets` split + `state.uc`) | **PASS** | **PASS** |
| Реальный kernel `nftables` (IPv4 + IPv6 + `RouteXGuard`) | **PASS** (`Linux 6.6.127`) | **PASS** (`Linux 6.12.85`) |
| Rollback при ошибке `nft` + 0 orphan tables | **PASS** | **PASS** |
| Лог | `13_vm_24.10.6_b01_b02.log` | `13_vm_25.12_b01_b02.log` |

---

## 5. Подтверждение соблюдения ограничений

- **B-03–B-10 не изменялись** (`routing/custom_rulesets.uc`, `routing/community.uc`, `singbox/rulesets.uc`, `nft/stream_load.sh`, `has_dns_matchers()` не модифицировались).
- **Security hardening, ACL, LuCI-логика и формат UCI не изменялись** (`test_rulesets_security.sh` и `test_luci_security.mjs` — **PASS**).
- `git commit`, `git tag`, `git push`, GitHub Release и установка на пользовательский роутер **не выполнялись**.
- `routex-test`, `routex-openwrt` и `Ubuntu-24.04-backup.tar` **не изменялись**.
