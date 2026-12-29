# RouteX Smart DPI Lab — Отчёт по чистой сборке и воспроизводимости релиза (Задача 15)

- **Дата проверки:** 2026-12-26
- **Целевая версия релиза:** `3.2.24`
- **Инструмент сборки:** `build.sh 3.2.24 <output-dir>` (использует OpenWrt SDK 24.10.6 / 25.12.3 и `po2lmo` с проверкой SHA256/GPG-подписей)
- **Стенды clean-room установки:** disposable QEMU VM (`x86_64`, overlay qcow2):
  - OpenWrt `24.10.6` (`opkg`)
  - OpenWrt `25.12.3` (`apk`)
- **Итоговый статус:** **`PASS`**

---

## 1. Создание чистых staging-копий

Из исходного дерева проекта созданы две полностью независимые чистые staging-копии (`/tmp/t15-stage-a` и `/tmp/t15-stage-b`) через `rsync -a` с явным исключением:
- `.git`
- `dist`
- `*.tmp`, `*.bak`, `*.swp`, `*~`
- `README.preview.html`, `.DS_Store`

Основная рабочая копия не модифицировалась. Сборка в каждом staging-каталоге выполнялась в отдельный чистый каталог вывода (`/tmp/t15-out-a` и `/tmp/t15-out-b`) с паузой 2 секунды для проверки влияния временных меток.

---

## 2. Две независимые сборки и анализ воспроизводимости

Обе сборки завершились успешно (`RouteX 3.2.24 packages built in /tmp/t15-out-a` и `/tmp/t15-out-b`) и породили идентичный список из 9 файлов:

- `routex_3.2.24.ipk`, `routex_3.2.24.apk`
- `luci-app-routex_3.2.24.ipk`, `luci-app-routex_3.2.24.apk`
- `luci-i18n-routex-ru_3.2.24.ipk`, `luci-i18n-routex-ru_3.2.24.apk`
- `install.sh`
- `release.json`
- `SHA256SUMS`

### Сравнение Build A vs Build B

| Артефакт | Raw SHA256 (A vs B) | Нормализованное содержимое и права | Причина отличия raw SHA256 |
|---|---|---|---|
| `install.sh` | **Идентичен байт-в-байт** (`9bac33e8...`) | Идентично | — |
| `release.json` | **Идентичен байт-в-байт** (`4c22274e...`) | Идентично | — |
| `routex_3.2.24.ipk` (219 записей) | Отличается | **0 отличий по содержимому, 0 отличий по правам** | Только `mtime` tar/gzip заголовков |
| `luci-app-routex_3.2.24.ipk` (46 записей) | Отличается | **0 отличий по содержимому, 0 отличий по правам** | Только `mtime` tar/gzip заголовков |
| `luci-i18n-routex-ru_3.2.24.ipk` (15 записей) | Отличается | **0 отличий по содержимому, 0 отличий по правам** | Только `mtime` tar/gzip заголовков |
| `routex_3.2.24.apk` (APK v3 / ADB) | Отличается | **Идентично** (`apk adbdump`, 0 отличий по файлам/правам) | Только `build-time`, `mtime` и хэш/размер ADB-блока |
| `luci-app-routex_3.2.24.apk` (APK v3 / ADB) | Отличается | **Идентично** (`apk adbdump`, 0 отличий по файлам/правам) | Только `build-time`, `mtime` и хэш/размер ADB-блока |
| `luci-i18n-routex-ru_3.2.24.apk` (APK v3 / ADB) | Отличается | **Идентично** (`apk adbdump`, 0 отличий по файлам/правам) | Только `build-time`, `mtime` и хэш/размер ADB-блока |

> **Замечание по воспроизводимости:** содержимое всех файлов, права доступа, `install.sh` и `release.json` полностью детерминированы; единственная причина различия raw SHA256 архивов `.ipk`/`.apk` — текущее время (`mtime` / `build-time`) при упаковке без `SOURCE_DATE_EPOCH`.

---

## 3. Проверка `SHA256SUMS`, метаданных и `CHANGELOG.md`

- `sha256sum -c SHA256SUMS`: **8/8 OK** для Build A и **8/8 OK** для Build B (также перепроверено внутри обеих OpenWrt VM).
- Покрытие manifest: все 8 релизных артефактов перечислены в `SHA256SUMS`, незаявленных файлов в каталоге релиза **0**, отсутствующих в manifest файлов **0**.
- `release.json`: `"schema": 1`, `"name": "routex"`, `"version": "3.2.24"`, `"tag": "3.2.24"`.
- Метаданные пакетов (`control` / `.PKGINFO`):
  - `routex`: `Version: 3.2.24`, `Architecture: all`
  - `luci-app-routex`: `Version: 3.2.24`, `Architecture: all`, `Depends: libc, luci-base, routex`
  - `luci-i18n-routex-ru`: `Version: 3.2.24`, `Architecture: all`, `Depends: libc, luci-app-routex`
- `CHANGELOG.md`: содержит раздел `## Unreleased` с полным описанием изменений Smart DPI Lab (ТСПУ и транспорт, `ipv6.uc`, `utls.uc`, `transport.uc`, `media_probe.uc`, `nodes.uc`, LuCI вкладка «ТСПУ и Транспорт», тесты). Перед финальной публикацией тега `3.2.24` достаточно переименовать заголовок `## Unreleased` в `## 3.2.24`.

---

## 4. Package Boundary Audit

Автоматический аудит всех 280 записей внутри пакетов `routex`, `luci-app-routex` и `luci-i18n-routex-ru`:

- **Обязательные файлы DPI Lab и LuCI:** все 12 модулей `dpi_lab/*.uc` (`ipv6.uc`, `utls.uc`, `transport.uc`, `media_probe.uc`, `nodes.uc`, `sandbox.uc`, `measurement.uc`, `lab.uc`, `recovery.uc`, `scheduler.uc`, `history.uc`, `services.uc`), `/usr/bin/routex-read`, `/www/luci-static/resources/view/routex/dpi_lab.js`, ACL `/usr/share/rpcd/acl.d/luci-app-routex.json`, menu `/usr/share/luci/menu.d/luci-app-routex.json` — **все на месте (`REQUIRED_FILES_MISSING=[]`)**.
- **Чужие ELF-бинарники (`\x7fELF`), `nfqws`, `nfqws2`, `utlscurl`, `ciadpi`:** **0**.
- **Запрещённые артефакты (`.git`, `.tmp`, `.bak`, `.swp`):** **0**.
- **Локальные пути сборки (`/mnt/c/`, `/opt/routex-3.2.22`):** **0**.
- **Секреты / credentials:** **0** (единственное совпадение regex `PRIVATE KEY` в `server/service.uc:568,700` — это строковая константа-маркер `"-----BEGIN PRIVATE KEY-----"` для функции `pem_block()`).
- **Чистота удаления:** после `opkg remove` / `apk del` файлы `/usr/lib/routex/dpi_lab/lab.uc`, `/www/luci-static/resources/view/routex/dpi_lab.js` и `/usr/bin/routex-read` полностью удалены; `/etc/config/routex` (conffile) сохранён вместе с пользовательским значением `t15_user_keep='preserved_on_remove'` (единственное изменение при `prerm` → `lifecycle.uc stop` — штатный allowlisted флаг `shutdown_correctly`).

---

## 5. Clean-Room и Offline-установка на OpenWrt VM

Проведена установка артефактов из чистой сборки `/tmp/t15-out-a` без обращений к GitHub и внешним зеркалам:

| Проверка | OpenWrt 24.10.6 (`opkg`) | OpenWrt 25.12.3 (`apk`) |
|---|---|---|
| `sha256sum -c SHA256SUMS` внутри VM | `PASS` (8/8 OK) | `PASS` (8/8 OK) |
| Offline-установка (`opkg install --nodeps` / `apk add --allow-untrusted --no-network`) | `PASS` (`3.2.24`) | `PASS` (`routex-3.2.24`) |
| `ucode -c /usr/lib/routex/dpi_lab/*.uc` | `PASS` | `PASS` |
| `lab.uc overview` | `PASS` (`success: true`) | `PASS` (`success: true`) |
| LuCI (`uhttpd`) | `PASS` (`HTTP 403` без сессии) | `PASS` (`HTTP 403` без сессии) |
| `transport_diagnostic` (`example.com`) | `PASS` (`completed`) | `PASS` (`completed`) |
| `media_probe` (expired `googlevideo.com`) | `PASS` (`completed`) | `PASS` (`completed`) |
| `node_discovery` (`1.1.1.1` + DNS + conntrack) | `PASS` (`completed`) | `PASS` (`completed`) |
| `lab.uc cleanup` | `PASS` (`success: true`) | `PASS` (`success: true`) |
| Полное удаление пакета + сохранение `/etc/config/routex` | `PASS` | `PASS` |

### Зафиксированные обязательные зависимости и внешние обращения для offline-режима
- `install.sh` поддерживает официальный offline-режим: `--source offline --offline-dir <path>` с обязательной верификацией `SHA256SUMS` (без обращений к `github.com` / `api.github.com` / внешним зеркалам).
- Обязательные системные зависимости пакета `routex` (должны быть предустановлены на роутере либо присутствовать в локальном кэше при полностью offline-установке без доступа к OpenWrt feeds `downloads.openwrt.org`):
  `libc`, `ca-bundle`, `kmod-inet-diag`, `kmod-netlink-diag`, `kmod-tun`, `curl`, `ucode`, `ucode-mod-fs`, `ucode-mod-uci`, `kmod-nft-tproxy`, `coreutils-base64`, `bind-dig`, `nftables`, `kmod-nft-nat`, `ip-full` (для LuCI дополнительно `luci-base`).
- В `OpenWrt 25.12.3 (apk)` зафиксировано штатное поведение `apk del routex`: при удалении пакета `apk` удаляет 8 auto-зависимостей (`bind-dig`, `coreutils-base64`, `curl`, `ip-full`, `kmod-inet-diag`, `kmod-netlink-diag`, `kmod-nft-tproxy`, `kmod-tun`), если они не закреплены в `/etc/apk/world`. При повторной полностью offline-установке на таком устройстве эти пакеты должны находиться в локальном кэше `apk`.

---

## 6. Регрессионные тесты из чистой staging-копии

Все 9 обязательных наборов пройдены с **`0` ошибок**:

| Тест | Окружение | Результат |
|---|---|---|
| `tests/test_dpi_lab_foundation.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` |
| `tests/test_dpi_lab_transport.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` |
| `tests/test_dpi_lab_media_nodes.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` |
| `tests/test_dpi_lab_chaos_fixes.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` (15/15) |
| `tests/test_luci_dpi_lab.mjs` | Clean staging (WSL Ubuntu 24.04) | `PASS` |
| `tests/test_luci_security.mjs` | Windows Node.js `v26.13.1` (требует `import.meta.dirname`, Node 20.11+) | `PASS` |
| `tests/test_acl.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` |
| `tests/test_install.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` (626/626) |
| `tests/test_config_runtime_invariants.sh` | Clean staging (WSL Ubuntu 24.04) | `PASS` (3/3) |

---

## 7. Найденные дефекты и очистка

- Критических и функциональных дефектов сборки/упаковки не выявлено.
- Зафиксированы два неблокирующих замечания:
  1. `build.sh` не задаёт `SOURCE_DATE_EPOCH` при упаковке `.ipk`/`.apk`, поэтому raw SHA256 архивов зависит от `mtime`/`build-time` (при 100% идентичном содержимом и правах всех файлов).
  2. В `CHANGELOG.md` изменения `3.2.24` находятся под заголовком `## Unreleased` (требует стандартного переименования в `## 3.2.24` в момент тегирования релиза).
- Все временные staging-каталоги, образы и VM удалены (`QEMU_CLEAN=0`).

## 8. Итог

**Вердикт: `PASS`.** Релиз RouteX `3.2.24` чисто собирается из изолированной staging-копии без артефактов предыдущих сборок, воспроизводим по содержимому и правам всех файлов, проходит аудит `SHA256SUMS` и package boundary, устанавливается offline и корректно работает/удаляется на OpenWrt 24.10.6 (`opkg`) и OpenWrt 25.12.3 (`apk`), а все 9 регрессионных наборов пройдены.
