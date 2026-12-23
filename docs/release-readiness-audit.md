# RouteX 3.2.22 — Финальный аудит производительности и готовности к релизу

## 1. Версии и исходная ревизия

- **Целевая версия релиза:** `3.2.22` (предыдущая — `3.2.21`)
- **Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1` (ветка `master`)
- **Эталонная ревизия Netshift для аудита (только чтение):** `0.9.17` (`ff76a7b314f47381bcf309ae24b99bb7a000ec51`)
- **Проверенный бинарник `sing-box`:** `1.15.0-beta.4` (`linux/amd64`, SHA-256 бинарника `0d62f5116d54bd1676867bede07c8dc7410b6a4517775aedaf1c0ceedf6be0d0`)
- **Целевые OpenWrt SDK / rootfs:** OpenWrt `24.10.6` (`opkg`/IPK, `ucode`, BusyBox `ash`/`awk`) и OpenWrt `25.12.3` (`apk`/APK)

### Согласованность версий во всех артефактах

| Компонент / файл | Версия | Статус |
| --- | --- | --- |
| `routex/Makefile` (`PKG_VERSION` / `ROUTEX_COMPILED_VERSION`) | `3.2.22` | PASS |
| `luci-app-routex/Makefile` (`PKG_VERSION` / `ROUTEX_COMPILED_VERSION`) | `3.2.22` | PASS |
| `routex/files/usr/lib/routex/core/constants.uc` (`ROUTEX_VERSION`) | `3.2.22` | PASS |
| `luci-app-routex/src/main.js` & `htdocs/.../main.js` (`ns`) | `3.2.22` | PASS |
| `README.md` (`VER="3.2.22"`, ссылки и примеры) | `3.2.22` | PASS |
| `CHANGELOG.md` (`## [3.2.22]`) | `3.2.22` | PASS |
| `release.json` (`version`) | `3.2.22` | PASS |
| `routex_3.2.22.ipk`, `luci-app-routex_3.2.22.ipk`, `luci-i18n-routex-ru_3.2.22.ipk` | `3.2.22` | PASS |
| `routex_3.2.22.apk`, `luci-app-routex_3.2.22.apk`, `luci-i18n-routex-ru_3.2.22.apk` | `3.2.22` | PASS |

---

## 2. Результаты проверки производительности

Замеры выполнены внутри чистого `chroot` **OpenWrt 24.10.6** (реальные `ucode`, BusyBox `ash`, BusyBox `awk`, без `node`, `jq`, `python`, `docker` и без доступа к checkout Netshift).

| Сценарий | Время (мс) | Примечание |
| --- | ---: | --- |
| Генерация `sing-box` config — пустая конфигурация | `516 ms` | Базовый прогрев `ucode` + генератор |
| Генерация `sing-box` config — одна секция | `366 ms` | Стандартная proxy-секция |
| Генерация `sing-box` config — мульти-секции + 4 Legiz + custom rulesets + IPv6 + `block_leaks` | `323 ms` | Все новые возможности включены одновременно |
| Разделение mixed custom rule-set (4 000 записей: 2 000 доменов + 2 000 CIDR) | `1 112 ms` | Парсинг, валидация, разделение на domains/subnets JSON |
| Потоковая загрузка `57 000` IPv4 CIDR (`stream_load.sh` -> `nft -f -`, `--flush --mirror RouteXGuard`) | `2 529 ms` | 57 батчей по 1 000 элементов, однопроходный BusyBox `awk`, 0 ошибок `E2BIG` |
| Потоковая загрузка `5 000` IPv6 CIDR (`stream_load.sh` -> `nft -f -`, `--flush --mirror RouteXGuard`) | `365 ms` | 5 батчей по 1 000 элементов |
| Обновление кэша нескольких rule-set (`cache_refresh_multi`) | `146 ms` | Атомарная публикация во временный файл `0600` + `rename` |
| Переключение региональных списков (`legiz_ru_bundle -> russia_inside -> legiz_ru_bundle`) | `48 ms` | Полный цикл дедупликации и восстановления в UCI |
| Обратная совместимость: `2x` идемпотентная миграция + валидация + генерация legacy-конфига | `1 059 ms` | Старый UCI без новых опций (`rule_set`, `rule_set_with_subnets`, `domain_ip_lists`, DNS, bypass) |

### Потребление памяти и размеры кэш-файлов

- **Пиковое потребление памяти `ucode` (`VmHWM`):** **`2 832 kB` (~2.8 МБ)** — безопасно для роутеров OpenWrt со 128 МБ RAM.
- **Размер кэш-файлов для mixed custom rule-set (4 000 записей):**
  - `*-custom-domains-ruleset.json`: **`48 945` байт** (~47.8 KiB)
  - `*-custom-subnets-ruleset.json`: **`37 169` байт** (~36.3 KiB)
- **Размеры загруженных реальных Legiz `.srs`:**
  - `ru-bundle.srs`: `16 692` байт (2 131 `domain_suffix`)
  - `no-russia-hosts.srs`: `6 504` байт (973 `domain_suffix`)
  - `rknasnblock.srs`: `163 951` байт (47 264 IPv4 + 10 120 IPv6)
  - `discord-voice-ip-list.srs`: `180` байт (43 IPv4)

---

## 3. Проверка ограниченных устройств

Внутри `chroot` OpenWrt 24.10.6 подтверждено (`OPENWRT_MINIMAL_RUNTIME_ONLY=PASS`):
- отсутствуют `node`, `jq`, `python`/`python3`, `docker`, checkout Netshift;
- весь backend (`config/*`, `routing/custom_rulesets.uc`, `singbox/*`, `nft/apply.uc`, `nft/stream_load.sh`) выполняется исключительно штатными средствами OpenWrt (`ucode`, `ucode-mod-fs`, `ucode-mod-uci`, BusyBox `ash`/`awk`, `curl`, `nft`), объявленными в `DEPENDS` пакета `routex`.

---

## 4. Размеры артефактов и `SHA256SUMS`

Сборка выполнена командой `./build.sh 3.2.22`. Все контрольные суммы подтверждены (`sha256sum -c SHA256SUMS` — 8/8 OK):

| Файл | Размер (байт) | SHA-256 |
| --- | ---: | --- |
| `routex_3.2.22.ipk` | `650 547` | `79e9dc4aeb03797668f1b9209d9ee5271e1b75a72061eb8486a360fdc6c60bda` |
| `routex_3.2.22.apk` | `650 772` | `60b849e5cb276e43c7441fd790239c41244fe919a40fc1ceb5756d1e870f603a` |
| `luci-app-routex_3.2.22.ipk` | `337 645` | `0d9a372a17714997fa3f4315b9e38da4b89ac35a8f09cccd63d6500462a01501` |
| `luci-app-routex_3.2.22.apk` | `335 083` | `d3eb211daf3904fab52b8215e53e0e0e6a4ed4e6090e5f47388350fea1b0d70b` |
| `luci-i18n-routex-ru_3.2.22.ipk` | `42 999` | `6a6b114fd2ab58975c350662352e1d9cfe4d616a05e573d20d176b08822bb749` |
| `luci-i18n-routex-ru_3.2.22.apk` | `41 250` | `947ea7337d08fdb7fe28cf45e77ecef79c6558209a9ab195a1cd2c07d8655f29` |
| `install.sh` | `223 214` | `d602761a13c4123e7ec33fbfcb87e685c8bea1e704cce056649749955e69d3b7` |
| `release.json` | `147` | `78501151293888040746dbfaa9009545d15f7e93c37de0909a76f1e14bc46d63` |

### Аудит содержимого пакетов

- Тестовые и mock-файлы (`tests/`, `mockbin`, `scratch`, `.git`, `netshift`): **0** (PASS).
- Windows / host пути (`/mnt/c/`, `C:\Users`, `C:/Users`): **0** (PASS).
- Утечки секретов/токенов: **0** (PASS; единственное совпадение строкового литерала `"-----BEGIN PRIVATE KEY-----"` — парсер PEM-блоков в `server/service.uc:568,700`).
- Незакоммиченные временные файлы в рабочем дереве (`uc.out` и др.): **0** (PASS).

---

## 5. Обратная совместимость и жизненный цикл пакетов

Проверено в изолированном OpenWrt 24.10.6 rootfs:

- **Старая конфигурация RouteX** (без `custom_rulesets_enabled`/`custom_rulesets`, со старыми `community_lists`, `rule_set`, `rule_set_with_subnets`, `domain_ip_lists`, DNS-секцией, bypass-секцией, IPv4-only, без `block_leaks`):
  - повторная миграция идемпотентна;
  - `validator.uc` и `generator.uc` проходят без ошибок;
  - сгенерированный конфиг принят реальным `sing-box 1.15.0-beta.4 check -c` (`LEGACY_CONFIG_REAL_SING_BOX_CHECK=PASS`).
- **Установка без `--force-depends`:**
  - при отсутствии обязательной зависимости `opkg` отклоняет установку (`STRICT_MISSING_DEP_REJECTED=PASS`);
  - при удовлетворённых `DEPENDS` пакеты `routex`, `luci-app-routex`, `luci-i18n-routex-ru` устанавливаются без `--force-depends` (`STRICT_INSTALL_NO_FORCE_DEPENDS=PASS`), создаётся пользователь/группа `routexbyedpi:routexbyedpi` (`USER_GROUP_CREATED=PASS`).
- **Жизненный цикл:**
  - `init.d/routex enable/enabled/disable` (`INIT_ENABLE_DISABLE=PASS`);
  - переустановка с сохранением пользовательского UCI (`REINSTALL_PRESERVES_UCI=PASS`);
  - downgrade `3.2.22 -> 3.2.16` с сохранением UCI (`DOWNGRADE_PRESERVES_UCI=PASS`);
  - upgrade `3.2.16 -> 3.2.22` + `migration.uc` + `validator.uc` (`UPGRADE_BACK_TO_3_2_22=PASS`);
  - удаление пакетов с очисткой файлов в `/usr/lib/routex` и `/etc/init.d/routex` и сохранением изменённого conffile `/etc/config/routex` (`UNINSTALL_CLEAN_CONFFILE_PRESERVED=PASS`).

---

## 6. Результаты полного финального pipeline

| Проверка | Команда / источник | Результат |
| --- | --- | --- |
| ShellCheck | `install.sh`, `build.sh`, `init.d/routex`, `procd-stop.sh`, `stream_load.sh`, `tests/*.sh` | PASS |
| JSON validation | `jq empty` (menu.d, acl.d, gaming-presets, service-check-profiles, `release.json`) | PASS |
| Локализация PO | `msgfmt -c -o /dev/null luci-app-routex/po/ru/routex.po` | PASS |
| LuCI bundle & JS syntax | `node scripts/build-luci-main.mjs --check`, `node --check` по всем `.js`/`.mjs` | PASS |
| LuCI unit tests | `node tests/test_luci_legiz.mjs` | PASS |
| LuCI security tests | `node tests/test_luci_security.mjs` | PASS |
| ACL tests | `dash tests/test_acl.sh` | PASS |
| OpenWrt ucode runtime tests | `tests/test_openwrt_runtime.sh` (в OpenWrt 24.10.6 `chroot`) | PASS |
| Streaming nftables tests | `tests/test_nft_streaming.sh` (57 000 IPv4 + 5 000 IPv6 + rollback + Guard) | PASS |
| End-to-End integration tests | `tests/test_rulesets_end_to_end.sh` (18 шагов) | PASS |
| Security negative tests | `tests/test_rulesets_security.sh` | PASS |
| Forkop migration tests | `tests/test_forkop_migration.sh` | PASS |
| Real `sing-box` checks | `sing-box 1.15.0-beta.4` (`decompile`, `match`, `compile`, 5× `check -c` + legacy `check -c`) | PASS |
| Package install / upgrade / downgrade / remove | `verify-task8-deps.sh` (строгий `opkg`, без `--force-depends`) | PASS |
| IPK & APK build + `SHA256SUMS` | `./build.sh 3.2.22` | PASS |

---

## 7. Известные ограничения локального окружения

- В локальном ядре WSL2 (`5.10.16.3-microsoft-standard-WSL2`) отсутствует модуль ядра `nft_tables`, а в минимальном OpenWrt rootfs не запущены `procd` и `ubusd` (из-за чего `postinst` при вызове `ubus`/`procd` возвращает предупреждение в chroot без daemon'ов, а `nft` локально тестируется через stateful mock).
- Для полного kernel-level тестирования (`nft` с реальным ядром Linux и `procd`/CI smoke) в `.github/workflows/ci.yml` добавлен отдельный job `package-install-and-procd-smoke`.
- На пользовательский роутер установка не выполнялась; Netshift на роутер не устанавливался.

---

## 8. Release Notes для RouteX `3.2.22`

### Новые возможности
- **Встроенные списки Legiz (`legiz-ru/sb-rule-sets`):** добавлены `legiz_ru_bundle`, `legiz_no_russia_hosts`, `legiz_rknasnblock` (`subnets-only`) и `legiz_discord_voice` (`subnets-only`). IP-only списки автоматически исключаются из `dns.rules` и недоступны для выбора в DNS-секциях.
- **Переключение региональных списков и защита от дублей:** при переключении между `russia_inside`, `russia_outside`, `ukraine_inside` и `legiz_ru_bundle` перекрывающиеся списки автоматически переносятся в `community_lists_disabled` без удаления из UCI и восстанавливаются при обратном переключении. Добавлены предупреждения и защита от дублей в LuCI.
- **Пользовательские Rule-Set URL (`custom_rulesets_enabled`, `custom_rulesets`):** поддержка `.srs`, `.json`, `.lst`, `.txt` и URL без расширения с автоопределением формата по содержимому, поддержкой префиксов `full:`, `domain:`, `keyword:`, `regex:`, `regexp:` и IPv4/IPv6 CIDR, автоматическим разделением смешанных списков на доменную (`dns.rules` + `route.rules`) и subnet-часть (только `route.rules`), атомарным обновлением и сохранением старого кэша при недоступности источника.
- **Потоковая загрузка крупных подсетей в `nftables`:** однопроходный BusyBox `awk` -> `nft -f -` (`nft/stream_load.sh`) с поддержкой `57 000+` IPv4/IPv6 CIDR, `--flush`, зеркалированием в `RouteXGuard` (`block_leaks`) и устранением ошибки `E2BIG`.

### Безопасность и надёжность
- Валидация URL (только `http://`/`https://`), отклонение HTML-заглушек (HTTP 200), ограничение размера и глубины вложенных JSON-правил, запрет symlink traversal, права `0600` для временных файлов, экранирование LuCI `rawhtml` (`escapeHtmlText`) и защита от инъекций в именах секций и `nftables`.
- Подтверждённая совместимость с `sing-box 1.14+` / `1.15.0-beta.4`, строгими `DEPENDS` OpenWrt 24.10/25.12 и полным обновлением с предыдущих версий RouteX без потери UCI.
