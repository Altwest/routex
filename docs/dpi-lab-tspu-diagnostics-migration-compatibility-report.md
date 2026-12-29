# RouteX Smart DPI Lab — Отчёт по миграции и обратной совместимости пользовательских конфигураций (Задача 14)

- **Дата проверки:** 2026-12-26
- **Проверяемые версии RouteX:** чистая установка `3.2.24`, апгрейд `3.2.22 → 3.2.24`, апгрейд `3.2.23 → 3.2.24`, даунгрейд `3.2.24 → 3.2.23`, даунгрейд `3.2.24 → 3.2.22` и повторные апгрейды `3.2.23 → 3.2.24`, `3.2.22 → 3.2.24`.
- **Пакеты:** `routex`, `luci-app-routex`, `luci-i18n-routex-ru` (`PKGARCH:=all`, форматы `.ipk` и `.apk`).
- **Стенд:** disposable QEMU VM (`x86_64`, overlay qcow2):
  - OpenWrt `24.10.6` (`opkg`)
  - OpenWrt `25.12.3` (`apk`)
- **Итоговый статус:** **`PASS`** (с явно зафиксированным ограничением по повторному upgrade/downgrade в ARM64/MIPS QEMU VM в рамках Task 14 — см. раздел 7).

---

## 1. Выявленные и исправленные дефекты (`MIG-01`…`MIG-04`)

Перед прогоном на VM был проведён аудит `config/migration.uc`, `dpi_lab/scheduler.uc`, `dpi_lab/history.uc`, `dpi_lab/services.uc` и `dpi_lab/lab.uc`. Обнаружены и устранены 4 реальных дефекта обратной совместимости и отказоустойчивости JSON-хранилищ:

| ID | Модуль | Проблема до исправления | Исправление |
|---|---|---|---|
| **MIG-01** | `dpi_lab/scheduler.uc` | `load_settings()` слепо копировал поля из `settings.json` без проверки типов и диапазонов (`mode: 12345`, `interval_hours: "bad"`, `components: "zapret"`, `max_cpu_pct: 999`, `min_free_ram_mb: -10`). `save_settings()` игнорировал возврат `write_json_atomic()` и возвращал `ok: true` даже при read-only ФС. | Добавлена строгая функция `sanitize_settings(raw, base)` с валидацией типов/диапазонов и безопасным откатом каждого поля к default. `save_settings()` проверяет результат `write_json_atomic()` и при ошибке возвращает `{ ok: false, error: "storage_write_failed" }`. |
| **MIG-02** | `dpi_lab/history.uc`, `dpi_lab/lab.uc` | `load_history()` пропускал не-объектные элементы массива (`[null, 123, "junk", {...}]`). `append_entry()` и `lab.uc` (`history_clear`) игнорировали ошибку записи и возвращали `ok: true` / `success: true` на read-only ФС. | `load_history()` и `save_history()` фильтруют массив, сохраняя только валидные объекты. `append_entry()` и `history_clear` честно возвращают `storage_write_failed` при отказе записи. |
| **MIG-03** | `dpi_lab/services.uc` | `load_services()` возвращал сырой массив без санитизации (мог пропустить не-объекты, path-traversal `id: "../evil"`, невалидные порты/домены). `save_services()` игнорировал возврат `write_json_atomic()`. | Добавлена `sanitize_services_list()` (валидация `valid_id`, доменов, URL, порта `1..65535`, `expected_codes`, дедупликация; валидные пользовательские сервисы сохраняются, невалидные отбрасываются; при пустом результате — безопасный fallback к `DEFAULT_SERVICES`). `save_services()` возвращает `{ ok: false, error: "storage_write_failed" }` при ошибке записи. |
| **MIG-04** | `dpi_lab/lab.uc` | `cleanup` и `boot-cleanup` не удаляли оборванные временные файлы `*.json.tmp.<pid>` в `DATA_DIR` после прерванной atomic-записи. | Добавлена `cleanup_stale_data_tmp()` со строгим allowlist-шаблоном имён DPI Lab (`settings|history|services|scheduler_state|best_strategies|catalog|transport_last|media_probe_last|nodes_last`) и проверкой `lstat().type == "file"` (без затрагивания симлинков и чужих файлов). |

Синтаксическая проверка `ucode -c` пройдена для всех `dpi_lab/*.uc` и `config/migration.uc`.

---

## 2. Подготовленные варианты `/etc/config/routex` и legacy DPI Lab данных

На обеих disposable VM (`OpenWrt 24.10.6` и `25.12.3`) проверена объединённая богатая пользовательская конфигурация, включающая все требуемые классы:

- **Глобальная секция `settings`:** `config_version '1.0.6'`, `dns_type 'udp'`, `dns_server '8.8.8.8'`, а также старые/неизвестные пользовательские UCI-опции `legacy_custom_flag 'keep_me_3222'` и `old_dpi_hint 'v3222_legacy'`.
- **Множественные routing sections (в строгом порядке):**
  1. `main_tproxy` (`mode 'proxy'`, `proxy_config_type 'url'`, неизвестная опция `legacy_section_opt 'preserve_tproxy'`);
  2. `gaming_direct` (`mode 'direct'`);
  3. `zapret_yt` (`mode 'zapret'`, `zapret_preset 'custom'`, `zapret_custom_params '--dpi-desync=fake,multisplit --dpi-desync-ttl=4'`);
  4. `zapret_tg` (`mode 'zapret'`, вторая секция того же компонента, `zapret_custom_params '--dpi-desync=disorder2'`);
  5. `zapret_empty` (`mode 'zapret'`, пустой параметр `zapret_custom_params ''`);
  6. `zapret2_dc` (`mode 'zapret2'`, `zapret2_preset 'custom'`, `zapret2_custom_params '--lua-desync=multisplit:pos=1,midsld'`);
  7. `zapret2_tw` (`mode 'zapret2'`, вторая секция того же компонента с частично заполненными DPI-параметрами без `zapret2_custom_params`);
  8. `byedpi_custom` (`mode 'byedpi'`, `byedpi_params '--split 1 --disorder 2'`).
- **Legacy DPI Lab JSON-данные (без новых полей):**
  - `settings.json`: только `{"mode": "observer", "interval_hours": 12}`;
  - `history.json`: 1 запись `legacy_run_001` (`youtube`, `zapret`, `score: 88`);
  - `services.json`: `youtube` + пользовательский сервис `my_custom_svc` (`example.com`).

---

## 3. Результаты Upgrade, Reboot, Downgrade и Re-upgrade

Обе VM прошли идентичный сквозной сценарий:

| Сценарий | OpenWrt 24.10.6 (`opkg`) | OpenWrt 25.12.3 (`apk`) | Проверка UCI и данных |
|---|---|---|---|
| Чистая установка `3.2.24` | `PASS` (`3.2.24`) | `PASS` (`routex-3.2.24`) | `overview` → `success: true`, безопасные defaults |
| Upgrade `3.2.22 → 3.2.24` + `reload` | `PASS` | `PASS` | Все пользовательские опции, порядок 8 секций, `zapret`/`zapret2`, `byedpi`, unknown opts и legacy DPI JSON сохранены |
| Реальный `reboot` VM после `3.2.22 → 3.2.24` | `PASS` | `PASS` | UCI 100% сохранён, LuCI отвечает (`HTTP 403` на `/cgi-bin/luci/` без сессии — uhttpd/LuCI активен) |
| Upgrade `3.2.23 → 3.2.24` | `PASS` | `PASS` | Все пользовательские опции и порядок секций сохранены |
| Использование новых функций `3.2.24` (`node_discovery`, `settings_save`, `service_upsert`) | `PASS` | `PASS` | `node_discovery` → `completed`, новый сервис `t14_new_svc` сохранён |
| Downgrade `3.2.24 → 3.2.23` | `PASS` (`3.2.23`) | `PASS` (`routex-3.2.23`) | Пакет установлен, RouteX и DPI Lab `overview`/`services_list` работают (`t14_new_svc` читается), UCI не повреждён |
| Re-upgrade `3.2.23 → 3.2.24` | `PASS` (`3.2.24`) | `PASS` (`routex-3.2.24`) | Без ошибок миграции, UCI и DPI Lab данные сохранены |
| Downgrade `3.2.24 → 3.2.22` | `PASS` (`3.2.22`) | `PASS` (`routex-3.2.22`) | Пакет установлен, RouteX и `overview` работают, новые поля/файлы безопасно игнорируются, UCI не повреждён |
| Re-upgrade `3.2.22 → 3.2.24` | `PASS` (`3.2.24`) | `PASS` (`routex-3.2.24`) | Без ошибок миграции, UCI и DPI Lab данные сохранены |

### Точный Diff `/etc/config/routex` при апгрейде `3.2.22 → 3.2.24`

На обеих OpenWrt (`24.10.6` и `25.12.3`) контрольные суммы и diff `uci export routex` идентичны:
- **MD5 до апгрейда:** `ee64cbb4e1db8a0653f56b7fdcdfca7a`
- **MD5 после апгрейда:** `5150a2e8275f1184a6aedb36c3388385`
- **Единственные добавленные строки (в секцию `settings`, системные метаданные миграции):**
  ```text
  option shutdown_correctly '1'
  list applied_migrations 'interface_sections'
  list applied_migrations 'enable_component_checks'
  list applied_migrations 'http_connection_urls'
  list applied_migrations 'catalog_subscriptions_and_tunnels'
  list applied_migrations 'regional_community_lists_dedup'
  ```
- **Удалённые/изменённые пользовательские опции или секции:** `0`.
- **Порядок секций до и после всех переходов:** `main_tproxy,gaming_direct,zapret_yt,zapret_tg,zapret_empty,zapret2_dc,zapret2_tw,byedpi_custom` (идентичен).
- **Изоляция компонентов:** `zapret_yt`/`zapret_tg` и `zapret2_dc`/`zapret2_tw` не перепутаны; `byedpi_custom` осталась `mode 'byedpi'` с исходным `byedpi_params '--split 1 --disorder 2'`.

---

## 4. Проверка JSON-файлов конфигурации и состояния (`settings.json`, `history.json`, `services.json`)

Все 8 групп сценариев пройдены на обеих OpenWrt (`24.10.6` и `25.12.3`):

| Сценарий | Поведение | 24.10.6 | 25.12.3 |
|---|---|---|---|
| **JSON-01:** Отсутствующие `settings.json`, `history.json`, `services.json` | Безопасные defaults (`max_cpu_pct: 95`, встроенные сервисы, пустая история), `overview` → `success: true` | `PASS` | `PASS` |
| **JSON-02:** Старый формат + лишние поля (`legacy_extra`, `future_flag`) | Валидные поля (`mode: "observer"`) сохранены, недостающие получили defaults, лишние поля отфильтрованы | `PASS` | `PASS` |
| **JSON-03:** Повреждённый и усечённый JSON (`{broken_json`, `[corrupt`, `{"not_array":`) | Безопасный откат к defaults без исключений | `PASS` | `PASS` |
| **JSON-04:** Пустые массивы `[]` в `history.json` и `services.json` | История `[]`, сервисы безопасно восстанавливаются к `DEFAULT_SERVICES` | `PASS` | `PASS` |
| **JSON-05:** Неверные типы значений и смешанные валидные/битые элементы | Неверные типы в `settings.json` заменены defaults; в `history.json` и `services.json` валидные записи (`valid_hist_1`, `valid_svc_1`) сохранены, мусор и `../evil` отброшены, порт `99999` нормализован до `443` | `PASS` | `PASS` |
| **JSON-06:** Read-only `DATA_DIR` (tmpfs `remount,ro`) | Чтение (`overview`) → `success: true`; все записи (`settings_save`, `service_upsert`, `history_clear`) → `success: false`, `error: "storage_write_failed"` (нет ложного `success`) | `PASS` | `PASS` |
| **JSON-07:** Path traversal (`../../etc/passwd`, `../../etc/shadow`) | Отклонено (`success: false`) в `service_upsert`, `job_status`, `rollback` | `PASS` | `PASS` |
| **JSON-08:** Восстановление через `boot-cleanup` | Оставленный `settings.json.tmp.99999` удалён (`removed_data_tmp: 1`), валидные пользовательские файлы (`history.json` и др.) сохранены | `PASS` | `PASS` |

---

## 5. Post-migration Runtime и инварианты

На обеих VM после всех циклов upgrade/downgrade и JSON-тестов выполнены:
- `transport_diagnostic` (`example.com`) → `status: "completed"`
- `media_probe` (expired `googlevideo.com` URL) → `status: "completed"`
- `node_discovery` (`manual_nodes: ["1.1.1.1"]`, `use_dns: true`, `use_conntrack: true`, `check_tcp443: true`) → `status: "completed"`
- `strategy_test` (`mode: "quick"`, `services: ["youtube"]`, `components: ["zapret2"]`) → `status: "completed"`
- Финальный реальный `reboot` VM + проверка `overview` → `FINAL_POST_REBOOT_OK`

**Инварианты после завершения (на обеих VM):**
- `/etc/config/routex` MD5 до и после всех read-only диагностических операций: **идентичен** (0 изменений).
- Orphan worker-процессы (`dpi_lab/lab.uc run-job`): **`0`**.
- Таблицы `RouteXLabSandbox`: **`0`**.
- Stale locks (`/var/run/routex/dpi-lab/*.lock`): **`0`**.
- Зависшие QEMU-процессы на хосте после завершения: **`QEMU_CLEAN=0`**.

---

## 6. Регрессионные тесты

Все 9 обязательных регрессионных наборов пройдены с **`FAILED=0`**:

| Тест | Результат |
|---|---|
| `tests/test_install.sh` | `PASS` |
| `tests/test_install_downgrade.sh` | `PASS` (5/5) |
| `tests/test_config_runtime_invariants.sh` | `PASS` (3/3) |
| `tests/test_dpi_lab_foundation.sh` | `PASS` |
| `tests/test_dpi_lab_transport.sh` | `PASS` |
| `tests/test_dpi_lab_media_nodes.sh` | `PASS` |
| `tests/test_dpi_lab_chaos_fixes.sh` | `PASS` (15/15) |
| `tests/test_luci_dpi_lab.mjs` | `PASS` |
| `tests/test_acl.sh` | `PASS` |

---

## 7. Ограничения и заметки

- **Кросс-архитектурный повторный upgrade/downgrade (`aarch64`, `mipsel`):** пакеты `routex`, `luci-app-routex`, `luci-i18n-routex-ru` собираются с `PKGARCH:=all` (идентичный код `ucode`/JS/shell без архитектурно-зависимых бинарников), а post-migration runtime, `safe_apply`, `rollback` и нативные `nfqws`/`nfqws2` на `aarch64` и `mipsel` подтверждены ранее в Задачах 11–13. Отдельный повторный цикл upgrade/downgrade в ARM64/MIPS QEMU VM в рамках Задачи 14 не запускался (образы ARM64/MIPS не кэшированы локально после cleanup Задачи 13).
- **Clean install `opkg` на OpenWrt 24.10.6:** на базовом стендовом образе, где ранее присутствовал пустой `/etc/config/routex` без секции `settings`, `opkg` по правилам `conffiles` не перезаписывает существующий файл без `--force-maintainer`, а `routex.postinst` корректно останавливает установку с диагностической ошибкой `UCI config 'routex' is empty or missing required 'settings' section`. На чистом устройстве или с валидной существующей конфигурацией установка и апгрейд проходят штатно.

---

## 8. Итог

**Вердикт: `PASS`.**

Обновление RouteX (`3.2.22 → 3.2.24` и `3.2.23 → 3.2.24`), даунгрейд (`3.2.24 → 3.2.23`/`3.2.22`), повторный апгрейд и обработка всех edge-cases JSON-файлов (`settings.json`, `history.json`, `services.json`) подтверждены на реальных disposable QEMU VM `OpenWrt 24.10.6 (opkg)` и `OpenWrt 25.12.3 (apk)` с реальными перезагрузками, нулевой потерей пользовательских UCI-данных и 100% прохождением всех 9 регрессионных наборов.
