# Аудит безопасности: Legiz, региональные списки, custom rule-sets, nftables и LuCI

Дата: 2026-12-20  
Негативные тесты: `tests/test_rulesets_security.sh`, `tests/test_luci_security.mjs`

---

## 1. Обнаруженные и устранённые риски (Hardening)

В ходе локального аудита были выявлены и усилены следующие механизмы защиты:

1. **Symlink traversal и права файлов (`routing/custom_rulesets.uc`, `nft/stream_load.sh`)**:
   - `parse_raw_file()` переведён с `fs.stat()` на `fs.lstat()` — симлинки на входные файлы отклоняются (`empty_or_oversized_or_symlink`).
   - `write_atomic_ruleset()` проверяет `fs.lstat(target_path)` и отказывается перезаписывать симлинки (`symlink_target_refused`), создаёт временные файлы через `fs.open(tmp, "wex", 384)` (`O_CREAT|O_EXCL`, режим `0600`), рабочий каталог получает `chmod 700`.
   - `nft/stream_load.sh` отклоняет симлинки (`[ -L "$FILEPATH" ]`) и выставляет `chmod 600` на временный `status_file`.
2. **Ограничение глубины и размера вложенных JSON-структур (`routing/custom_rulesets.uc`)**:
   - В `flatten_or_rules()` добавлены жёсткие лимиты `MAX_LOGICAL_DEPTH = 16` и `MAX_FLATTENED_RULES = 200000` для защиты от DoS / переполнения стека на специально сформированных JSON.
   - `norm_str_array()` и `url_is_valid()` отклоняют все управляющие ASCII-символы `[\x00-\x1f\x7f]`.
3. **Инъекции через имена секций (`routing/custom_rulesets.uc`, `config/rule.uc`)**:
   - `import_for_section()` и `switch_regional_community_list()` валидируют `section_name` по строгому `^[A-Za-z0-9_-]+$` (блокируются `../`, `/`, `;`, `$()`, пробелы).
4. **Экранирование HTML/XSS в LuCI (`luci-app-routex/htdocs/luci-static/resources/view/routex/section.js`)**:
   - Добавлен `escapeHtmlText()` для всех `rawhtml` предупреждений (`_community_lists_notice`, `_custom_rulesets_empty_notice`).
   - `validateCustomRulesetUrl()` отклоняет `file://`, `ftp://`, `ssh://`, `javascript:`, `data:`, `vbscript:`, пробелы и управляющие символы `[\x00-\x1f\x7f]`.

---

## 2. Матрица проверок безопасности

| Область | Что проверено | Результат |
| --- | --- | --- |
| **URL и загрузки** | Запрет `file://`, `ftp://`, `ssh://`, `javascript:`, `data:`, `\r\n`, `\x00`, пробелов; таймауты и лимит размера (`list_download.uc`, `MAX_CUSTOM_RULESET_BYTES=8MiB`); отсутствие исполнения загруженного файла (`#!/bin/sh`); отклонение HTML (HTTP 200 + UTF-8 BOM); запрет symlink traversal; права `0600` и атомарная замена | **PASS** |
| **Rule-set parser** | Повреждённый JSON; глубокая вложенность (`depth > 16`); сломанный `domain_regex` (отклонён `sing-box rule-set match`); дедупликация; фильтрация `invert`, `logical` `mode != "or"`, `process_*`, `source_*`; управляющие символы; IPv4/IPv6 CIDR | **PASS** |
| **nftables** | Shell/nft injection через имена таблиц/sets (`;`, `$(...)`, `` `...` ``, `../`, пробелы) и через CIDR-строки (`}; delete table ...; #`); запрет symlink-файлов; передача только через `nft -f -`; атомарный rollback; снятие `RouteXGuard` без orphan-правил | **PASS** |
| **UCI и LuCI** | Инъекции через имена секций; XSS-экранирование (`<script>`, `<img onerror=...>`, кавычки); разделение ACL (`read` не имеет доступа к `/usr/bin/routex-config` и `/usr/bin/routex`, отсутствуют `/bin/sh`, `/bin/ash`, `eval`) | **PASS** |
| **Диагностика и логи** | `redact_url()` и `ruleset_cache.uc` `notify_failure()` удаляют `user:pass@`, `?token=`, `#fragment`; пароли, токены, cookies и Authorization не попадают в логи и события ошибок | **PASS** |

---

## 3. Пройденные проверки

- `tests/test_rulesets_security.sh` (OpenWrt 24.10.6 `ucode` + BusyBox `awk`) — **PASS**
- `tests/test_luci_security.mjs` — **PASS**
- `tests/test_luci_legiz.mjs` + `node scripts/build-luci-main.mjs --check` + `node --check` — **PASS**
- `shellcheck -s dash` (включая `tests/test_rulesets_security.sh`) — **PASS**
- `tests/test_openwrt_runtime.sh`, `tests/test_rulesets_end_to_end.sh`, `tests/test_forkop_migration.sh`, `tests/test_acl.sh` — **PASS**
- Реальный `sing-box 1.15.0-beta.4 check -c` и сборка IPK/APK (`./build.sh 3.2.22`) — **PASS**
