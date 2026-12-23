# RouteX 3.2.22 — Чек-лист готовности Release Candidate

## 1. Состояние Git и базовый commit

- **Финальный code commit (`HEAD` перед doc-cleanup):** `03e5f9b4f5124c29b4054af4670fe2be7b64fe85` (ветка `master`, `origin/master`: `ca4fc61fabd880e13e701dd0a3e24926ce556ea1`)
- **Целевая версия RC:** `3.2.22` (предыдущий релиз `3.2.21`)
- **Публикация / git tag / remote push:** **не выполнялись** (ожидает ручного решения владельца репозитория)
- **Статус `Ubuntu-24.04`:** **не изменялся** (находится в `Stopped`, не запускался и не удалялся)

### Результаты git-проверок
- `git diff --check`: **0 замечаний** (чистые LF, без лишних пробелов и конфликтов).
- `git status --short`: 22 изменённых и 20 новых файлов (включая данный чек-лист) — **100% относятся к Задачам 1–12**.
- Временные файлы (`uc.out`, `dist/`, `*.ipk`, `*.apk`, `*.log`), mock-файлы в production-каталогах, незапланированные бинарники, архивы с приватными данными: **отсутствуют (0)**.
- Локальные пути Windows/WSL (`/mnt/c/`, `C:\Users`, `C:/Users`) в production-коде (`routex/`, `luci-app-routex/`, `install.sh`, `build.sh`, `.github/`): **отсутствуют (0)**.
- Утечки секретов, токенов, тестовых credentials в production-коде: **отсутствуют (0)** (единственные совпадения `Authorization: Bearer ` — штатная передача переменной `secret` в Clash API).
- `.gitignore`: покрывает `.DS_Store`, `.idea/`, `.vscode/`, `dist/`, `*.ipk`, `*.apk`, `*.lmo`, `*.mo`, `*.log`.

---

## 2. Проверка production-пакетов (`3.2.22`) и `SHA256SUMS`

Финальные воспроизводимые артефакты `3.2.22` собраны с `SOURCE_DATE_EPOCH=1766320000` (подтверждено повторной сборкой: `8/8 OK`, 100% совпадение `SHA256SUMS`).

| Артефакт | Размер (байт) | SHA-256 | Версия |
| --- | ---: | --- | --- |
| `routex_3.2.22.ipk` | `650 547` | `79e9dc4aeb03797668f1b9209d9ee5271e1b75a72061eb8486a360fdc6c60bda` | `3.2.22` |
| `routex_3.2.22.apk` | `650 772` | `60b849e5cb276e43c7441fd790239c41244fe919a40fc1ceb5756d1e870f603a` | `3.2.22` |
| `luci-app-routex_3.2.22.ipk` | `337 645` | `0d9a372a17714997fa3f4315b9e38da4b89ac35a8f09cccd63d6500462a01501` | `3.2.22` |
| `luci-app-routex_3.2.22.apk` | `335 083` | `d3eb211daf3904fab52b8215e53e0e0e6a4ed4e6090e5f47388350fea1b0d70b` | `3.2.22` |
| `luci-i18n-routex-ru_3.2.22.ipk` | `42 999` | `6a6b114fd2ab58975c350662352e1d9cfe4d616a05e573d20d176b08822bb749` | `3.2.22` |
| `luci-i18n-routex-ru_3.2.22.apk` | `41 250` | `947ea7337d08fdb7fe28cf45e77ecef79c6558209a9ab195a1cd2c07d8655f29` | `3.2.22` |
| `install.sh` | `223 214` | `d602761a13c4123e7ec33fbfcb87e685c8bea1e704cce056649749955e69d3b7` | `3.2.22` |
| `release.json` | `147` | `78501151293888040746dbfaa9009545d15f7e93c37de0909a76f1e14bc46d63` | `3.2.22` |

### Проверенные атрибуты пакетов
- **Единая версия `3.2.22`:** `routex/Makefile`, `luci-app-routex/Makefile`, `core/constants.uc`, `luci-app-routex/src/main.js`, `htdocs/.../main.js`, `README.md`, `CHANGELOG.md`, `release.json`, метаданные control всех IPK/APK — **PASS**.
- **Runtime `DEPENDS`:** `routex` (`+libc +ca-bundle +kmod-inet-diag +kmod-netlink-diag +kmod-tun +curl +ucode +ucode-mod-fs +ucode-mod-uci +kmod-nft-tproxy +coreutils-base64 +bind-dig +nftables +kmod-nft-nat +ip-full`), `luci-app-routex` (`+luci-base +routex`), `USERID:=routexbyedpi:routexbyedpi` — проверено строгим `opkg` без `--force-depends` (**PASS**).
- **Conffiles, postinst/prerm, init script, LuCI assets, ACL:** проверены свежая установка, переустановка, downgrade `3.2.22 -> 3.2.16`, upgrade `3.2.16 -> 3.2.22` и uninstall с сохранением `/etc/config/routex` (**PASS**).
- **Чистота payload:** 0 тестовых/mock-файлов, 0 локальных путей, 0 секретов (**PASS**).
- **Примечание по повторной SDK-сборке:** повторная локальная сборка через OpenWrt SDK в WSL `Ubuntu-24.04` не запускалась из-за строгого запрета на работу с `Ubuntu-24.04`; воспроизводимая чистая сборка IPK/APK и проверка `SHA256SUMS` на чистом checkout выполняются автоматически в `.github/workflows/ci.yml` (`package-install-and-procd-smoke`) и `.github/workflows/build.yml`.

---

## 3. Результаты финального pipeline

| Проверка | Окружение | Результат |
| --- | --- | --- |
| `shellcheck` (`install.sh`, `build.sh`, `init.d/routex`, `procd-stop.sh`, `stream_load.sh`, `scripts/reproduce-core-compatibility.sh`, `tests/*.sh`) | Windows host (`shellcheck 0.10.0`) | **PASS** |
| `jq empty` (все JSON-манифесты, ACL, menu.d, пресеты) | Windows host (`jq 1.7.1`) | **PASS** |
| `node scripts/build-luci-main.mjs --check` & `node --check` по всем `.js`/`.mjs` | Windows host (`node v26.13.1`) | **PASS** |
| `node tests/test_luci_legiz.mjs` | Windows host | **PASS** |
| `node tests/test_luci_security.mjs` | Windows host | **PASS** |
| `tests/test_acl.sh` | `<test-env>` & `<test-stand>` | **PASS** |
| `tests/test_nft_streaming.sh` (57 000 IPv4 + 5 000 IPv6 + rollback + `RouteXGuard`) | `<test-env>` & `<test-stand>` | **PASS** |
| `tests/test_rulesets_security.sh` | `<test-env>` & `<test-stand>` | **PASS** |
| `tests/test_rulesets_end_to_end.sh` (18 шагов) | `<test-env>` & `<test-stand>` | **PASS** |
| `tests/test_forkop_migration.sh` | `<test-env>` | **PASS** |
| `ucode -c` по всем `.uc` файлам | `<test-env>` (OpenWrt 24.10.6 `ucode`) | **PASS** |
| `tests/test_core_compatibility.sh` (все 5 реальных ядер: `sing-box` stable/tiny/extended/extended-compressed + `tachyon-core`) | `<test-env>` & `<test-stand>` | **PASS (5/5)** |
| `msgfmt -c` (`luci-app-routex/po/ru/routex.po`) | Задача 10 (файл `.po` не менялся) | **PASS** |
| `tests/test_openwrt_runtime.sh` | Задача 10 (код `routex/` не менялся) | **PASS** |
| Строгий `opkg` install / reinstall / downgrade / upgrade / uninstall + `./build.sh 3.2.22` | Задача 10 (код `routex/` и `luci-app-routex/` не менялся) | **PASS** |

---

## 4. Аудит документации

| Документ | Проверенное содержание | Статус |
| --- | --- | --- |
| [`README.md`](../README.md) | Версия `3.2.22`, Legiz lists, региональное переключение, `subnets-only`/DNS-ограничения, custom rule-set URL (`.srs`/`.json`/`.lst`/`.txt`/без расширения), примеры UCI/LuCI/`.txt`/mixed, требование `sing-box 1.14+`, сохранение кэша при недоступном URL | **PASS** |
| [`CHANGELOG.md`](../CHANGELOG.md) | Финальная секция `## [3.2.22]` со всеми изменениями Задач 1–10 | **PASS** |
| [`CONTRIBUTING.md`](../CONTRIBUTING.md) | Актуальные команды `shellcheck`, `jq`, `msgfmt`, LuCI/security/nft/E2E тестов и `./build.sh 3.2.22` | **PASS** |
| [`docs/release-readiness-audit.md`](release-readiness-audit.md) | Замеры производительности, `VmHWM` (`2 832 kB`), размеры пакетов, `SHA256SUMS`, обратная совместимость, Release Notes | **PASS** |
| [`docs/core-compatibility-audit.md`](core-compatibility-audit.md) | Матрица 5 ядер, capabilities, SHA-256, capability gating, ограничения, рекомендация по ядру по умолчанию | **PASS** |
| [`docs/core-compatibility-access.md`](core-compatibility-access.md) | Доступ к `<test-stand>` (LuCI на `<test-endpoint>`, `<test-user>`/`<test-password>`) и `<test-env>`, команды входа, проверки, очистки и остановки | **PASS** |
| Доп. аудиты | `docs/netshift-rulesets-audit.md`, `docs/nft-streaming-load-audit.md`, `docs/rulesets-end-to-end-audit.md`, `docs/real-singbox-package-install-audit.md`, `docs/package-dependencies-ci-audit.md`, `docs/security-rulesets-audit.md` | **PASS** |

---

## 5. Найденные проблемы и замечания

- **Блокирующих проблем не обнаружено.**
- **Локальные ограничения (не влияющие на release candidate):**
  1. Повторная локальная сборка через OpenWrt SDK не выполнялась в Задаче 12 из-за запрета на запуск `Ubuntu-24.04`; production-код не менялся со времени подтверждённой сборки `3.2.22` в Задаче 10, а повторная чистая сборка выполняется в GitHub Actions CI/Release workflows.
  2. Ядро WSL2 (`5.10.16.3-microsoft-standard-WSL2`) не содержит модуль `nft_tables` и PID 1 `procd`, что компенсируется stateful mock `nft` локально и CI job `package-install-and-procd-smoke` на Linux runner.

---

## 6. Подтверждение готовности Release Candidate

**Статус:** **READY FOR RELEASE CANDIDATE (`3.2.22`)**

Все 12 задач выполнены последовательно и подтверждены тестами, аудитом безопасности, проверкой производительности, матрицей 5 реальных ядер и проверкой пакетов. Репозиторий готов к ручному commit, созданию тега `3.2.22` и публикации релиза по решению владельца.
