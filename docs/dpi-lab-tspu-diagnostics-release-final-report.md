# RouteX 3.2.24 — Финальный отчёт о готовности воспроизводимого релиза (Задача 16)

- **Версия релиза:** `3.2.24`
- **Дата релиза:** `2026-12-26`
- **Значение `SOURCE_DATE_EPOCH`:** `1798243200` (`2026-12-26T00:00:00Z`)
  - Берётся из переменной окружения `SOURCE_DATE_EPOCH`, если она задана.
  - При отсутствии переменной в git-репозитории используется `git log -1 --format=%ct`.
  - В чистой staging-копии без `.git` используется стабильный `DEFAULT_RELEASE_EPOCH=1798243200`.
- **Финальный статус:** **`READY WITH LIMITATIONS`** (все блокирующие и release-hygiene требования закрыты; полный перечень фактических статусов `PASS` / `PASS WITH LIMITATIONS` / `SKIP` / `NOT TESTED` / `NOT APPLICABLE` — включая отсутствие проверок на физическом роутере, повторного ARM64/MIPS downgrade/re-upgrade, ByeDPI, kernel OOM и живого `googlevideo.com/videoplayback` — зафиксирован в разделе 5).

---

## 1. Детерминированная сборка (`build.sh`)

В `build.sh` внедрена полная поддержка воспроизводимой сборки:
- Валидация и экспорт `SOURCE_DATE_EPOCH` (с `TZ=UTC`, `LC_ALL=C`).
- Функция `normalize_package_timestamps()` (`touch -h -d "@${SOURCE_DATE_EPOCH}"`) применяется ко всем файлам и каталогам перед упаковкой `.ipk` и `.apk`.
- Для `.ipk` (`ipkg-build`): `LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" fakeroot ...` (`--format=gnu --numeric-owner --sort=name --mtime=... | gzip -n`).
- Для `.apk` (`apk mkpkg`, APK v3 / ADB): `LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" unshare -r ...` с явным `-I "build-time:${SOURCE_DATE_EPOCH}"`.
- В пакеты не попадают текущая дата хоста, локальный путь сборки или hostname.

### Результаты двух независимых чистых staging-сборок (пауза 3с)

- **Build A:** чистая staging-копия `/tmp/t16-stage-a` (без `.git`, `dist` и временных файлов), `env -u SOURCE_DATE_EPOCH bash ./build.sh 3.2.24 /tmp/t16-out-a`.
- **Build B:** чистая staging-копия `/tmp/t16-stage-b`, `SOURCE_DATE_EPOCH=1798243200 bash ./build.sh 3.2.24 /tmp/t16-out-b`.
- **Побайтовое сравнение (`cmp -s` и `diff -u SHA256SUMS`):** **100% БИТ-В-БИТ СОВПАДЕНИЕ всех 9 файлов**.

| Артефакт | Raw SHA-256 (Build A == Build B) | Статус |
|---|---|---|
| `routex_3.2.24.apk` | `e34e7d430b14ee6c5a7ba344cb92affca6b913c72d472156b6dd9286354605f3` | **IDENTICAL** |
| `routex_3.2.24.ipk` | `2ae3c54cee88499f67330f54308069ba2da4f24aeaa2f892c01dc78038302501` | **IDENTICAL** |
| `luci-app-routex_3.2.24.apk` | `e6fad17a38790ee7872088adf5641ec8de4a981163dfe3b2033c07233682696e` | **IDENTICAL** |
| `luci-app-routex_3.2.24.ipk` | `16c8df8bd9758c60c2c318f5f5813ff9a413f83db168d708c95fbf5afdc2bec5` | **IDENTICAL** |
| `luci-i18n-routex-ru_3.2.24.apk` | `8dbdc2496c57455ac97c8e8afc0dc1dc5af6da3fbe78a19cba0cd1d7485b3fe5` | **IDENTICAL** |
| `luci-i18n-routex-ru_3.2.24.ipk` | `72987a3825475be92a63322e9809f7ee258e404247c68192eb65d1de563636c6` | **IDENTICAL** |
| `install.sh` | `9bac33e828c45941113e9e737c5dd87d3357ab57ddcc7864d1f8cb869caf5fd4` | **IDENTICAL** |
| `release.json` | `4c22274ec50c6e20c0e18933378c612d45e57f288ffa6e0b6d0a42d991c792f2` | **IDENTICAL** |
| `SHA256SUMS` | Проверено `diff -u` + `sha256sum -c` (8/8 OK) | **IDENTICAL** |

---

## 2. Финализация метаданных и версий

Проверена и синхронизирована версия `3.2.24` (дата `2026-12-26`) во всех точках:
- `CHANGELOG.md`: `## Unreleased` заменён на `## [3.2.24] — 2026-12-26 — Smart DPI Lab: диагностика ТСПУ и транспорта`; перечислены все изменения DPI Lab (включая `sing-box` TPROXY bypass, `ARCH-01` ELF-проверку, `SAFE-01..05`, `MIG-01..04` и `SOURCE_DATE_EPOCH`).
- `routex/Makefile`: `PKG_VERSION` / `ROUTEX_COMPILED_VERSION` fallback обновлён до `3.2.24`.
- `luci-app-routex/Makefile`: `PKG_VERSION` / `ROUTEX_COMPILED_VERSION` fallback обновлён до `3.2.24`.
- `README.md`: бейдж релиза, ссылки на `SHA256SUMS`, примеры `routex-install.sh` и `./build.sh` обновлены до `3.2.24`.
- `release.json` и метаданные всех 6 пакетов (`control` / `.PKGINFO`): `Version: 3.2.24`, `Architecture: all` / `noarch`.
- `install.sh`: идентичен в обеих сборках, поддерживает `--source offline --offline-dir <path>`.

---

## 3. Повторная offline-проверка на OpenWrt VM

Собранные воспроизводимые артефакты `/tmp/t16-out-a` установлены offline в disposable QEMU VM:

| Проверка | OpenWrt 24.10.6 (`opkg`) | OpenWrt 25.12.3 (`apk`) |
|---|---|---|
| `sha256sum -c SHA256SUMS` внутри VM | `PASS` (8/8 OK) | `PASS` (8/8 OK) |
| Offline-установка (`opkg --nodeps` / `apk --no-network`) | `PASS` (`3.2.24`) | `PASS` (`routex-3.2.24`) |
| `ucode -c /usr/lib/routex/dpi_lab/*.uc` | `PASS` | `PASS` |
| `lab.uc overview` | `PASS` | `PASS` |
| `transport_diagnostic` (`example.com`) | `PASS` (`completed`) | `PASS` (`completed`) |
| `media_probe` (expired `googlevideo.com`) | `PASS` (`completed`) | `PASS` (`completed`) |
| `node_discovery` (`1.1.1.1` + DNS + conntrack) | `PASS` (`completed`) | `PASS` (`completed`) |
| `lab.uc cleanup` | `PASS` | `PASS` |
| Удаление пакета + сохранение `/etc/config/routex` (`t16_keep='keep_3224'`) | `PASS` | `PASS` |

Все временные файлы и VM очищены (`QEMU_CLEAN=0`).

---

## 4. Регрессионные тесты (10/10)

| Тест | Результат |
|---|---|
| `tests/test_install.sh` | `PASS` (626/626) |
| `tests/test_install_downgrade.sh` | `PASS` (5/5) |
| `tests/test_config_runtime_invariants.sh` | `PASS` (3/3) |
| `tests/test_dpi_lab_foundation.sh` | `PASS` |
| `tests/test_dpi_lab_transport.sh` | `PASS` |
| `tests/test_dpi_lab_media_nodes.sh` | `PASS` |
| `tests/test_dpi_lab_chaos_fixes.sh` | `PASS` (15/15) |
| `tests/test_luci_dpi_lab.mjs` | `PASS` |
| `tests/test_luci_security.mjs` | `PASS` (Node.js v26.13.1) |
| `tests/test_acl.sh` | `PASS` |

---

## 5. Единая матрица фактических статусов проверок (`3.2.24`)

Настоящая таблица является единым источником истины для релиза `3.2.24` и заменяет устаревшие промежуточные статусы из `final-report.md`, `release-readiness.md` и `architecture-compatibility-report.md`.

Используемые статусы:
- **`PASS`** — проверка выполнена в полном объёме без ограничений.
- **`PASS WITH LIMITATIONS`** — проверка выполнена частично или с документированными ограничениями окружения.
- **`SKIP`** — проверка намеренно пропущена по решению пользователя или политики CI.
- **`NOT TESTED`** — проверка не выполнялась в данном релизном цикле.
- **`NOT APPLICABLE`** — проверка технически неприменима к данному типу окружения.

| Проверка | Архитектура | Окружение | Результат | Ограничения |
|---|---|---|---|---|
| Static / package compatibility (`PKGARCH:=all` / `noarch`, `0` ELF, `ARCH-01` ELF guard, фиды OpenWrt 24.10.6 & 25.12.3) | `x86_64`, `aarch64_generic`, `aarch64_cortex-a53`, `mipsel_24kc` | Host + OpenWrt SDK 24.10.6 / 25.12.3 (Task 10, 16) | **PASS** | Побайтовая воспроизводимость `.ipk`/`.apk` подтверждена (`SOURCE_DATE_EPOCH=1798243200`) |
| OpenWrt userspace (чистая установка, reinstall, `ucode -c`, DPI Lab jobs, ACL, LuCI `uhttpd`) | `x86_64`, `aarch64_generic`, `mipsel_24kc` | Full-system QEMU VM: OpenWrt 24.10.6 (`opkg`) и 25.12.3 (`apk`) (Task 10, 11, 16) | **PASS** | Для чистой offline-установки на пустой OpenWrt 25.12.3 (`apk`) нужны 8 системных зависимостей из фида/кэша |
| OpenWrt userspace (`qemu-user` / chroot) | `aarch64_cortex-a53` (`bcm27xx/bcm2710`) | Disposable rootfs + `qemu-aarch64-static` (`binfmt_misc`) (Task 11, 12) | **PASS WITH LIMITATIONS** | Без гостевого ядра: проверены пакеты, `ucode`, DPI Lab jobs, `ARCH-01` ELF; kernel NFQUEUE и `reboot` неприменимы к chroot |
| Реальный router hardware (физический маршрутизатор) | `x86_64`, `aarch64`, `mipsel` | Физическое устройство | **NOT TESTED** | Все OpenWrt-проверки выполнены в disposable QEMU VM и `qemu-aarch64-static` chroot |
| Native NFQUEUE (`nfqws` v72.13 queue `4900`, `nfqws2` v1.0.9 queue `4950`, `kmod-nft-queue`, `SANDBOX_BYPASS_MARK`, `SIGTERM`/`SIGKILL`/`reboot`) | `x86_64`, `aarch64_generic` (`-cpu cortex-a53`), `mipsel_24kc` | Full-system QEMU VM: OpenWrt 24.10.6 и 25.12.3 (Task 12) | **PASS** | Проверено с официальными статическими бинарниками `bol-van/zapret` и `zapret2`; на физическом роутере `NOT TESTED` |
| Native NFQUEUE в `qemu-user` chroot | `aarch64_cortex-a53` (`bcm27xx/bcm2710`) | `qemu-aarch64-static` chroot (Task 12) | **NOT APPLICABLE** | Нет гостевого ядра и `kmod-nft-queue`; CPU `cortex-a53` с kernel NFQUEUE проверен в `armsr/armv8` QEMU VM (`-cpu cortex-a53`) |
| Upgrade / Downgrade / Re-upgrade (`3.2.22` / `3.2.23` <-> `3.2.24`, сохранность UCI и JSON-хранилищ) | `x86_64` | Full-system QEMU VM: OpenWrt 24.10.6 и 25.12.3 (Task 14) | **PASS** | Полный цикл upgrade + reboot + downgrade + re-upgrade + JSON corruption/RO-FS |
| Upgrade (`3.2.22 -> 3.2.24`) | `aarch64_generic`, `aarch64_cortex-a53`, `mipsel_24kc` | Full-system QEMU VM & chroot: OpenWrt 24.10.6 и 25.12.3 (Task 11) | **PASS** | Первичный upgrade проверен; полный повторный downgrade / re-upgrade цикл (`3.2.24 <-> 3.2.23/3.2.22`, Task 14) на ARM64/MIPS — **`NOT TESTED`** |
| ByeDPI (`ciadpi`) в DPI Lab | Все архитектуры | — | **SKIP** | Пропущено по решению пользователя (Задача 8); не затрагивает `zapret`/`zapret2` и `sing-box` |
| Kernel OOM-killer (soak / resource failure) | `x86_64` | OpenWrt QEMU VM (Task 4 soak) | **NOT TESTED** | Проверен программный Resource Guard (`stopped_resource_limit` — **PASS WITH LIMITATIONS**); принудительный kernel OOM-killer не вызывался |
| Живой подписанный `googlevideo.com/videoplayback` media probe | Все архитектуры | OpenWrt QEMU VM | **NOT TESTED** | Требует интерактивной YouTube-сессии; проверен реальный YouTube CDN `i.ytimg.com` Range 206 + детерминированные SABR/UMP, `expired_url`, `data_stall` (**PASS WITH LIMITATIONS**) |
| Production traffic / реальный ТСПУ ISP | Все архитектуры | Реальная сеть провайдера | **NOT TESTED** | Диагностика проверена в изолированных QEMU-стендах и синтетических/CDN-пробах, без боевого пользовательского трафика |
| Глобальный IPv6 WAN | Все архитектуры | QEMU user-net | **NOT TESTED** | В QEMU user-net доступен только ULA `fc00::/7`; детекция `not_configured` и защита от ложного успеха проверены (**PASS WITH LIMITATIONS**) |
| Интерактивная браузерная сессия LuCI | Все архитектуры | Реальный браузер | **NOT TESTED** | Проверены живой `uhttpd` (`HTTP 403`/`200`) и автотесты `tests/test_luci_dpi_lab.mjs` (**PASS WITH LIMITATIONS**) |

### Исторические и заменённые отчёты
- `docs/dpi-lab-tspu-diagnostics-final-report.md` (`Historical / Superseded`, этапы 1–6)
- `docs/dpi-lab-tspu-diagnostics-release-readiness.md` (`Historical / Superseded`, первичный снимок до Tasks 11–16)
- `docs/dpi-lab-tspu-diagnostics-architecture-compatibility-report.md` (`Historical / Superseded` для ARM64/MIPS runtime; статика и `ARCH-01` актуальны)
- `docs/dpi-lab-tspu-diagnostics-architecture-runtime-report.md` (`Active` для базового multi-arch runtime без сторонних бинарников; дополнен `native-nfqws-report.md`)

---

## 6. Финальный вердикт

**`READY WITH LIMITATIONS` (`GO WITH LIMITATIONS`)** — релиз-кандидат RouteX **`3.2.24`** (не опубликован: Git tag, GitHub Release и публикация пакетов не выполнялись) воспроизводим побайтово (`.ipk`, `.apk`, `install.sh`, `release.json`, `SHA256SUMS`), метаданные и `CHANGELOG.md` финализированы, локальные x86_64 OpenWrt `24.10.6`/`25.12.3` runtime (`25/25 PASS`), все 6 multi-arch ARM64/MIPS окружений и регрессионные наборы пройдены; оставшиеся ограничения (`NOT TESTED`: физический роутер, повторный ARM64/MIPS downgrade/re-upgrade, kernel OOM, живой `googlevideo.com/videoplayback`, реальный ТСПУ/production traffic, global IPv6 WAN, optional `nfqws`/`nfqws2`/`utlscurl`/`ciadpi` в финальном post-task20 прогоне; `NOT APPLICABLE`: live `procd`/`ubus`, reboot и native NFQUEUE в `qemu-user-chroot`) явно зафиксированы выше и ниже.

---

## 7. Пост-аудитные исправления и финальная верификация (Задачи 20–25)

После финальной сборки и модульной реструктуризации (`dist/post-task20-3.2.24/`) выполнены дополнительные runtime-исправления и повторная верификация на актуальных пакетах (версия `3.2.24` **не опубликована**):

1. **Исправления runtime-дефектов DPI Lab (Задача 20):**
   - `sandbox.uc`: null-safe валидация сессий (`invalid_session` без падения `ucode`).
   - `job_handlers.uc` / `watchdog.uc`: запись `worker_pid`/`worker_starttime` под `job_start.lock` и 3-секундный startup grace для `queued`-воркеров.
   - `common.uc`: опциональный test hook `ROUTEX_DPI_LAB_PROC_LOADAVG` для детерминированной изоляции тестов без ослабления production-порогов Resource Guard.
2. **Воспроизводимая пересборка и локальный x86_64 OpenWrt runtime (Задача 21):**
   - `dist/post-task20-3.2.24/` vs `dist/post-task20-3.2.24-repro/`: побайтовое совпадение (`PASS`), `sha256sum -c SHA256SUMS` (`PASS`), совпадение SHA-256 всех 4 обновлённых `.uc` и 9 LuCI-модулей.
   - OpenWrt `24.10.6` (`opkg`, `x86_64`) и OpenWrt `25.12.3` (`apk`, `x86_64`): 10-шаговый lifecycle (reinstall, downgrade `3.2.23`, upgrade `3.2.24`, reboot, `overview`, `diagnostics_export`, `cleanup`/`boot-cleanup`, remove + conffile, reinstall) — **`PASS`**; полный runtime-набор — **`25/25 PASS`** на обеих VM (`0` orphan workers, `0` `RouteXLabSandbox` tables, `0` stale `/tmp/routex-dpi-lab*`).
3. **Локальный ARM64/MIPS multi-arch runtime (Задачи 22–24, `dist/local-multiarch-audit-final-3.2.24/`):**
   - `aarch64_generic` × OpenWrt `24.10.6` (`opkg`) и `25.12.3` (`apk`), `full-system-qemu` (`armsr/armv8`): **`PASS`** (включая live `procd`/`ubus` post-install, `ROUTEX_NIGHTLY_RC=0`).
   - `mipsel_24kc` × OpenWrt `24.10.6` (`opkg`) и `25.12.3` (`apk`), `full-system-qemu` (`malta/le`): **`PASS`** (включая live `procd`/`ubus` post-install, `ROUTEX_NIGHTLY_RC=0`).
   - `aarch64_cortex-a53` × OpenWrt `24.10.6` (`opkg`) и `25.12.3` (`apk`), `qemu-user-chroot` (`bcm27xx/bcm2710`): userspace/lifecycle **`PASS`** (`GUEST_ALL_MANDATORY_CHECKS_PASS`); live `procd`/`ubus` post-install, init/reboot и native NFQUEUE — **`NOT APPLICABLE`** (отсутствует гостевое ядро).
4. **Ограничения финального post-task20 аудита:**
   - Optional DPI-бинарники (`nfqws`, `nfqws2`, `utlscurl`, `ciadpi`/ByeDPI) в финальном прогоне не устанавливались — **`NOT TESTED`**.
   - Физический маршрутизатор и боевой ISP/ТСПУ трафик — **`NOT TESTED`**.
   - Релиз `3.2.24` не опубликован (`git commit`, `git push`, `git tag`, GitHub Release не выполнялись).
