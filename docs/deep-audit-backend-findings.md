# Статический функциональный аудит backend RouteX `3.2.22` (Задача 3)

**Дата аудита:** `2026-12-21`  
**Область:** `routex/files/usr/lib/routex/{config,core,routing,singbox,components,service,nft,diagnostics}/`, `routex/files/etc/init.d/routex` (`172` файла)  
**Логи аудита:** `/opt/routex-3.2.22-deep-audit/logs/backend-audit/` (`backend_files.log`, `grep_key_symbols.log`, `grep_validator_connections.log`, `static_findings_repro.log`, `control_security_rulesets.log`, `control_security_luci.log`)  
**Контроль security-тестов:** `test_rulesets_security.sh` (`EXIT=0`), `test_luci_security.mjs` (`EXIT=0`). Исходный и security-код **не изменялись**.

---

## 1. Сводка проверенных связок модулей

| Связка модулей | Проверенные аспекты | Итог |
| --- | --- | --- |
| `config/connections.uc` ↔ `singbox/generator.uc` | `community_lists`, `active_custom_rulesets`, `has_dns_matchers`, генерация DNS/route rules | Выявлено расхождение `has_dns_matchers()` для `subnets-only` списков (**B-04**) |
| `singbox/rulesets.uc` ↔ `routing/custom_rulesets.uc` | `reconcile_community_lists`, `community_url`, `norm_num_array`, публикация `domains`/`subnets` | Выявлены **B-03**, **B-05**, **B-06**, **B-09** |
| `components/updates.uc` ↔ `service/state.uc` | `list_update_pass`, `update_section_subnet_lists`, `import_custom_rulesets_from_rule`, `rule_has_nft_list_update_source`, `list_signature` | Выявлены **B-01**, **B-02** |
| `nft/apply.uc` ↔ `nft/stream_load.sh` | `nft_stream_file_to_set`, `nft_guard_mirror_args`, `has_community_subnet_list`, `--flush` при пустом/битом файле | Выявлены **B-01**, **B-02**, **B-10** |
| `config/migration.uc` ↔ `config/validator.uc` | Идемпотентность `migrate_regional_community_lists_dedup`, валидация DNS-секций и `custom_rulesets` | Валидация DNS-секций в `validator.uc:1408-1434` корректно отсекает `subnets-only`; идемпотентность миграций подтверждена |
| `etc/init.d/routex` ↔ `service/initd.uc` / `service/state.uc` | `start/stop/reload/status`, `procd` triggers, locks | Критичных дефектов не выявлено; фоновые `adblock_boot_sync` не блокируют `start_service` |

---

## 2. Реестр найденных функциональных проблем

### B-01 — Подсети из `custom_rulesets` (`*-custom-subnets-ruleset.json`) не загружаются в `nftables` (`RouteXTable` / `RouteXGuard`)
- **Файл:** `routex/files/usr/lib/routex/components/updates.uc` (также `service/state.uc`, `nft/apply.uc`)
- **Функция:** `import_custom_rulesets_from_rule`, `update_section_subnet_lists`, `rule_has_nft_list_update_source`
- **Строка:** `updates.uc:3045-3092`, `service/state.uc:684-694`, `nft/apply.uc:672, 1765`
- **Категория:** nftables integration / custom rulesets / TProxy routing
- **Шаг воспроизведения:** Создать TProxy-секцию с `custom_rulesets_enabled=1`, `custom_rulesets=['https://example.org/mixed.txt']` (содержит IPv4/IPv6 CIDR) без других списков подсетей; вызвать `list_update_pass()` и `nft/apply.uc`.
- **Ожидаемое поведение:** Подсети из `*-custom-subnets-ruleset.json` учитываются в `rule_has_nft_list_update_source()`, попадают в `section_nft_collection` и загружаются в `@routex_subnets` / `@routex_subnets6` (и при `block_leaks=1` в `RouteXGuard`).
- **Фактическое поведение:** `import_custom_rulesets_from_rule()` выполняется отдельным этапом после `update_section_subnet_lists()` и не передаёт извлечённые подсети в `nftables`; `rule_has_nft_list_update_source()` не принимает `active_custom_rulesets`, а `nft/apply.uc:672,1765` не проверяет `custom_rulesets`. Трафик на IP из custom ruleset без DNS не перехватывается TProxy.
- **Уровень влияния:** **High**
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Интеграционный тест TProxy-секции с `custom_rulesets` (IPv4+IPv6 CIDR) — проверка, что `rule_has_nft_list_update_source` возвращает `true`, а подсети из `*-custom-subnets-ruleset.json` попадают в `nft -f -` (`@routex_subnets`, `@routex_subnets6`, `RouteXGuard`).

---

### B-02 — `legiz_rknasnblock` и `legiz_discord_voice` отсутствуют в `config/rule.uc:community_subnet_lists`
- **Файл:** `routex/files/usr/lib/routex/config/rule.uc` (и потребители в `service/state.uc`, `nft/apply.uc`, `components/updates.uc`)
- **Функция:** `community_service_has_subnet_list`, `filter_community_subnet_lists_value`, `has_community_subnet_list`
- **Строка:** `config/rule.uc:286-315` (вызовы: `service/state.uc:676, 689, 893, 1135`, `nft/apply.uc:672, 1667, 1765`, `components/updates.uc:599`)
- **Категория:** community lists / nftables integration / list update signature
- **Шаг воспроизведения:** Вызвать `ucode -e 'let r=require("config.rule"); print(r.community_service_has_subnet_list("legiz_rknasnblock"), r.community_service_has_subnet_list("legiz_discord_voice"))'` (подтверждено в `static_findings_repro.log`: оба `false`).
- **Ожидаемое поведение:** Списки, помеченные в `singbox/rulesets.uc` как `COMMUNITY_SUBNETS_ONLY_SERVICES` (`legiz_rknasnblock`, `legiz_discord_voice`), распознаются как списки подсетей в `nft_signature`, `list_signature` и при проверке необходимости nft-сетов/обновлений.
- **Фактическое поведение:** `community_service_has_subnet_list()` возвращает `false` для обоих списков. При секции только с `legiz_rknasnblock` или `legiz_discord_voice` сигнатуры `community_subnet_lists` пустые, а `rule_has_nft_list_update_source()` возвращает `false`.
- **Уровень влияния:** **High**
- **Требуется ли исправление:** **Да** (согласовать единый источник правды с `singbox/rulesets.uc` и декомпиляцией/загрузкой подсетей для nftables при необходимости)
- **Какой тест нужен:** Unit + E2E тест на `community_service_has_subnet_list`, `rule_has_nft_list_update_source` и `nft_signature` для `legiz_rknasnblock` и `legiz_discord_voice`.

---

### B-03 — `norm_num_array()` пропускает невалидные скалярные порты (`<= 0` или `> 65535`) в JSON rule-set
- **Файл:** `routex/files/usr/lib/routex/routing/custom_rulesets.uc`
- **Функция:** `norm_num_array`
- **Строка:** `custom_rulesets.uc:332-341`
- **Категория:** custom rulesets / input validation
- **Шаг воспроизведения:** Передать в `extract_split()` JSON rule-set с `{ "ip_cidr": ["198.51.100.0/24"], "port": 0 }` и `"port": 99999` (подтверждено в `static_findings_repro.log`: вернулось `[{"ip_cidr":["198.51.100.0/24"],"port":[0]}, {"ip_cidr":["203.0.113.0/24"],"port":[99999]}]`).
- **Ожидаемое поведение:** Скалярный `int` должен валидироваться так же, как элементы массива: `value >= 1 && value <= 65535`; невалидные значения должны отбрасываться (`[]`).
- **Фактическое поведение:** Для массива диапазон `1..65535` проверяется, а для одиночного `int` возвращается `[ value ]` без проверки, что может привести к падению `sing-box rule-set match` / `check -c` на валидном в остальном списке.
- **Уровень влияния:** **Medium**
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Unit-тест `extract_split()` со скалярными `port: 0`, `port: -1`, `port: 65536`, `port: 443`.

---

### B-04 — `connections.has_dns_matchers()` возвращает `true` для DNS-секции с исключительно `subnets-only` списком
- **Файл:** `routex/files/usr/lib/routex/config/connections.uc`
- **Функция:** `has_dns_matchers`
- **Строка:** `connections.uc:771-780`
- **Категория:** UCI parsing / DNS rules / расхождение между `connections.uc` и `generator.uc`
- **Шаг воспроизведения:** Вызвать `connections.has_dns_matchers({ ".name": "dns1", action: "dns", community_lists: ["legiz_rknasnblock"] })` (подтверждено в `static_findings_repro.log`: `true`).
- **Ожидаемое поведение:** `has_dns_matchers()` должен игнорировать `subnets-only` community lists (как это делает `config/validator.uc:1408` и `singbox/generator.uc:2945`) и возвращать `false`, если других доменных матчеров нет.
- **Фактическое поведение:** Проверяется `length(community_lists(section)) > 0` без фильтрации `is_community_subnets_only()`, из-за чего `has_dns_matchers()` расходится с `validator.uc` и `generator.uc`.
- **Уровень влияния:** **Medium**
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Unit-тест `connections.has_dns_matchers()` для секции только с `legiz_rknasnblock` / `legiz_discord_voice` (`false`) и с добавлением `legiz_ru_bundle` (`true`).

---

### B-05 — `reconcile_community_lists()` и `switch_regional_community_list()` молча сбрасывают регион при невалидном `target_regional`
- **Файл:** `routex/files/usr/lib/routex/singbox/rulesets.uc`, `routex/files/usr/lib/routex/config/rule.uc`
- **Функция:** `reconcile_community_lists`, `switch_regional_community_list`
- **Строка:** `singbox/rulesets.uc:175-179`, `config/rule.uc:325-363`
- **Категория:** региональное переключение / потеря UCI-параметров
- **Шаг воспроизведения:** Вызвать `rulesets.reconcile_community_lists(["russia_inside", "youtube"], [], "invalid_region_name")` (подтверждено в `static_findings_repro.log`: `active: ["youtube"]`, `regional: ""` — `russia_inside` молча удалён).
- **Ожидаемое поведение:** Явное снятие региона должно допускаться только при `target_regional == ""`; невалидное непустое имя в `switch_regional_community_list()` должно возвращать `{ ok: false, error: "invalid_regional_list" }` без изменения UCI.
- **Фактическое поведение:** Любая опечатка в `target_regional` трактуется как `chosen_regional = ""` и удаляет текущий региональный список из UCI.
- **Уровень влияния:** **Medium**
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Unit-тест `switch_regional_community_list(section, "typo_region")` — должен возвращать `ok: false` и не изменять `community_lists`.

---

### B-06 — `routing/community.uc:publish()` навсегда блокирует обновление при повреждённом старом JSON-кэше
- **Файл:** `routex/files/usr/lib/routex/routing/community.uc`
- **Функция:** `publish`
- **Строка:** `routing/community.uc:49-64`
- **Категория:** cache / восстановление после повреждения файла
- **Шаг воспроизведения:** Записать повреждённый JSON (`{corrupted_json`) в `entry.path`, передать валидный `input_path` с `198.51.100.0/24` и вызвать `community.publish(entry, input_path, normalized_path)` (подтверждено в `static_findings_repro.log`: вернулось `false`, файл не обновился).
- **Ожидаемое поведение:** Если новый загруженный файл валиден, а старый кэш повреждён, старый повреждённый кэш должен игнорироваться и атомарно заменяться новым валидным файлом (самовосстановление).
- **Фактическое поведение:** `catch (e) { return false; }` прерывает публикацию, и кэш остаётся сломанным до ручного удаления файла. Кроме того, на строке 65 используется статическое имя staging-файла `entry.path + ".new"` без timestamp/PID (потенциальная гонка при конкурентных вызовах).
- **Уровень влияния:** **Medium**
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Тест `community.publish()` при повреждённом предыдущем JSON-файле — проверка успешного самовосстановления и валидного нового JSON.

---

### B-07 — `routing/community.uc:publish()` передаёт неподдерживаемый режим `"space"` в `rule.text_list_values()`
- **Файл:** `routex/files/usr/lib/routex/routing/community.uc`
- **Функция:** `publish`
- **Строка:** `routing/community.uc:36` (вызывает `config/rule.uc:20`)
- **Категория:** parsing / несовпадение контракта между модулями
- **Шаг воспроизведения:** Вызвать `rule.text_list_values("198.51.100.1/32 203.0.113.1/32", "space")` (подтверждено в `static_findings_repro.log`: вернулся 1 элемент `["198.51.100.1/32 203.0.113.1/32"]`, который затем не проходит `ip.ip_family()` и роняет `publish()`).
- **Ожидаемое поведение:** Разделение по пробелам и запятым (`"comma-space"`), либо явная поддержка `"space"` в `text_list_values()`.
- **Фактическое поведение:** `rule.text_list_values()` проверяет только `separator_mode == "comma-space"`; при `"space"` пробелы внутри строки не разделяются.
- **Уровень влияния:** **Low–Medium** (не проявляется на списках с 1 CIDR на строку, но ломается на строках с несколькими CIDR через пробел)
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Тест `community.publish()` со строкой, содержащей два CIDR через пробел.

---

### B-08 — `singbox/rulesets.uc:community_url()` возвращает несуществующий URL для неизвестного имени
- **Файл:** `routex/files/usr/lib/routex/singbox/rulesets.uc`
- **Функция:** `community_url`
- **Строка:** `singbox/rulesets.uc:292-310`
- **Категория:** community lists / обработка невалидного входа
- **Шаг воспроизведения:** Вызвать `rulesets.community_url("nonexistent_list")` (подтверждено в `static_findings_repro.log`: вернулось `https://github.com/itdoginfo/allow-domains/releases/latest/download/nonexistent_list.srs`).
- **Ожидаемое поведение:** При `!is_community(name)` возвращать `""` или `null` (или проверять перед формированием fallback URL), чтобы опечатка не превращалась в сетевой запрос на 404.
- **Фактическое поведение:** Безусловно подставляется `SRS_MAIN_URL + "/" + name + ".srs"`.
- **Уровень влияния:** **Low**
- **Требуется ли исправление:** **Опционально** (проверить, не рассчитывают ли существующие тесты на fallback-формат)
- **Какой тест нужен:** Unit-тест `community_url("")` и `community_url("unknown")`.

---

### B-09 — `custom_rulesets.uc:import_for_section()` не откатывает `domains_path` при ошибке записи `subnets_path`
- **Файл:** `routex/files/usr/lib/routex/routing/custom_rulesets.uc`
- **Функция:** `import_for_section`
- **Строка:** `custom_rulesets.uc:619-637`
- **Категория:** частичное обновление / атомарность публикации
- **Шаг воспроизведения:** В секции с `include_subnets=true` смоделировать успешную запись `domains_path` и ошибку `write_atomic_ruleset()` для `subnets_path` (например, `core_match_failed` или `symlink_target_refused`).
- **Ожидаемое поведение:** Обе части mixed rule-set (`domains` и `subnets`) должны валидироваться во временных файлах до переименования обеих, чтобы при сбое второй части первая не перезаписывалась частично (или отражать точное состояние `kept_previous`).
- **Фактическое поведение:** `domains_path` уже переименован, `subnets_path` остался старым, а в ответе возвращается `published: false, kept_previous: false`.
- **Уровень влияния:** **Medium**
- **Требуется ли исправление:** **Да**
- **Какой тест нужен:** Тест с частичным отказом `subnets_path` (например, read-only каталог или невалидная запись) — проверка, что предыдущий `domains_path` сохранён.

---

### B-10 — `nft/stream_load.sh --flush` при файле с `0` валидных CIDR очищает set, оставляя его пустым
- **Файл:** `routex/files/usr/lib/routex/nft/stream_load.sh`
- **Функция:** `emit_stream`
- **Строка:** `nft/stream_load.sh:39-44`
- **Категория:** nftables / обработка пустого или полностью повреждённого файла
- **Шаг воспроизведения:** Запустить `stream_load.sh emit 4 RouteXTable routex_subnets /tmp/only-garbage.txt 1000 --flush` (файл содержит только невалидные строки).
- **Ожидаемое поведение:** При вызове с `--flush` на файле, содержащем только повреждённые строки (0 валидных CIDR), следует либо не очищать существующий set без явного флага разрешения пустого файла, либо возвращать явный ненулевой код при наличии отброшенных строк и 0 валидных.
- **Фактическое поведение:** `emit_stream` выводит `flush set inet RouteXTable routex_subnets` (и `RouteXGuard`), после чего `awk` не добавляет ни одного элемента, и `nft -f -` завершается с кодом `0`, очищая рабочий set.
- **Уровень влияния:** **Low–Medium** (зависит от намерения вызывающей стороны: при легитимном очищении секции `--flush` с пустым файлом может быть ожидаемым, а при повреждённом входном файле — опасным)
- **Требуется ли исправление:** **Уточнить / добавить проверку в вызывающем коде** (отличать намеренно пустой список от файла, где все строки отброшены как невалидные)
- **Какой тест нужен:** Тест `stream_load.sh --flush` на пустом файле vs файле только с повреждёнными строками.

---

## 3. Сводная приоритезация

- **High (требуют исправления в приоритетном порядке):** **B-01**, **B-02**
- **Medium (рекомендуются к исправлению):** **B-03**, **B-04**, **B-05**, **B-06**, **B-09**
- **Low / Low–Medium:** **B-07**, **B-08**, **B-10**

Ограничения Задачи 3 соблюдены: исходный код и security-код не изменялись, пакеты не собирались, OpenWrt VM не изменялись, `git commit`/`tag`/`push`/release не выполнялись.
