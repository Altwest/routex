# RouteX 3.2.22 — Чек-лист готовности Release Candidate

## 1. Состояние Git и базовый commit

- **Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1` (ветка `master`)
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

Production-код (`routex/`, `luci-app-routex/`, `install.sh`, `build.sh`) **не изменялся** после сборки и аудита артефактов `3.2.22` в Задаче 10.

| Артефакт | Размер (байт) | SHA-256 | Версия |
| --- | ---: | --- | --- |
| `routex_3.2.22.ipk` | `648 354` | `f37dd86bfbf99fecac3e29c048870484d78742ff16196f61756416581912c80b` | `3.2.22` |
| `routex_3.2.22.apk` | `648 945` | `96f936ca2b6a025e3dce3dd8b8ce4131d8d5368c2861fcd6fc450f62af5bc2ca` | `3.2.22` |
| `luci-app-routex_3.2.22.ipk` | `337 655` | `c5e548a6ba52767621a06cc2d255620c1e29205f9ec2575cfd6afeaad6c7ac0f` | `3.2.22` |
| `luci-app-routex_3.2.22.apk` | `335 162` | `15d73b5a82bd922f7b04da0ae7cfd8c178ab5d6da956a20f054b6075ffda5aa8` | `3.2.22` |
| `luci-i18n-routex-ru_3.2.22.ipk` | `43 001` | `a3e7597762ed9a843af9c34f4898769a779c508fafbf1b97deb22c1b37ed2ee8` | `3.2.22` |
| `luci-i18n-routex-ru_3.2.22.apk` | `41 273` | `338c9fa2258145c87cae231ee304366aa29b7766f8c81a7b7ae471695dd2b7e3` | `3.2.22` |
| `install.sh` | `220 132` | `2025613cb9f64966fbc67f1e49e4253da6194aae009722bd09edbfd81398d1b2` | `3.2.22` |
| `release.json` | `147` | `78501151293888040746dbfaa9009545d15f7e93c37de909a76f1e14bc46d63` | `3.2.22` |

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
| `tests/test_acl.sh` | `routex-test` & `routex-openwrt` | **PASS** |
| `tests/test_nft_streaming.sh` (57 000 IPv4 + 5 000 IPv6 + rollback + `RouteXGuard`) | `routex-test` & `routex-openwrt` | **PASS** |
| `tests/test_rulesets_security.sh` | `routex-test` & `routex-openwrt` | **PASS** |
| `tests/test_rulesets_end_to_end.sh` (18 шагов) | `routex-test` & `routex-openwrt` | **PASS** |
| `tests/test_forkop_migration.sh` | `routex-test` | **PASS** |
| `ucode -c` по всем `.uc` файлам | `routex-test` (OpenWrt 24.10.6 `ucode`) | **PASS** |
| `tests/test_core_compatibility.sh` (все 5 реальных ядер: `sing-box` stable/tiny/extended/extended-compressed + `tachyon-core`) | `routex-test` & `routex-openwrt` | **PASS (5/5)** |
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
| [`docs/core-compatibility-access.md`](core-compatibility-access.md) | Доступ к `routex-openwrt` (LuCI на `127.0.0.1:8088`, `root`/`routex-test`) и `routex-test`, команды входа, проверки, очистки и остановки | **PASS** |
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
