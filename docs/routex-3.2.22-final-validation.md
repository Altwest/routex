# Финальный регрессионный отчёт валидации RouteX `3.2.22` (Задача 9)

**Дата сводки:** `2026-12-21`  
**Версия кандидата на выпуск:** `3.2.22`  
**Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1` (ветка `master`; функциональный код после Задачи 8 не изменялся, `git diff --check` — `0` ошибок)  
**Статус публикации:** **НЕ ПУБЛИКОВАЛСЯ** (`git commit`, `git tag`, `git push`, GitHub Release и установка на пользовательский роутер не выполнялись)

---

## 1. Проверенные локальные Release Candidate архивы и SHA-256

Оба архива сохранены в `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\` и прошли повторную сверку контрольных сумм:

| Архив | Назначение | Размер (байт) | SHA-256 | Статус |
| --- | --- | ---: | --- | :---: |
| **`routex-3.2.22-rc-task7.tar.gz`** *(актуальный RC)* | Финальный RC с исправлением APK `routex.rusers` + fallback создания `routexbyedpi` | `5 653 831` | `dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a` | **PASS (Verified)** |
| `routex-3.2.22-rc.tar.gz` *(исходный RC)* | Первичный снимок до исправления APK (сохранён для истории) | `3 589 814` | `de97efe5e001bc4dd3e2a1702d95959eb93337a40b191e899557ea49d42a3b60` | **Preserved** |
| `C:\Users\ПК\Desktop\Ubuntu-24.04-backup.tar` | Резервная копия прежнего WSL `Ubuntu-24.04` | `6 727 444 480` | `1cde59866e17877383bf282e3fda71555f0eb5dab83e9c3b2abcf5a0654a2a14` | **Preserved** |

### Production-артефакты внутри `routex-3.2.22-rc-task7.tar.gz` (`8/8 SHA256SUMS OK`)

| Файл | Размер (байт) | SHA-256 |
| --- | ---: | --- |
| `routex_3.2.22.ipk` | `648 457` | `f4a7f4cd63a05c01499fb1387b489a527bcf012ff8f51bad1bcd70e5ed156383` |
| `routex_3.2.22.apk` | `649 132` | `f9ff2d8407c7c6578d5d70e5ae759349c73d440034efaae6b231abaa44b19551` |
| `luci-app-routex_3.2.22.ipk` | `337 675` | `b6141b470439efb70300ee5985079cbfc274334b1eba531e428106e8ef41f135` |
| `luci-app-routex_3.2.22.apk` | `335 161` | `fe756a0d49e0e5cf900e52c4274679ebf13b9142275f4e91780d4916466a0330` |
| `luci-i18n-routex-ru_3.2.22.ipk` | `43 005` | `4922fb725c56200430405d8fff1ce222dfc74b310f8a69aaed1ea64a9968c9c7` |
| `luci-i18n-routex-ru_3.2.22.apk` | `41 272` | `91a3f11bf461e71b6c006f247e948b63c30d72949512bd19c58b381547963feb` |
| `install.sh` | `220 132` | `2025613cb9f64966fbc67f1e49e4253da6194aae009722bd09edbfd81398d1b2` |
| `release.json` | `147` | `78501151293888040746dbfaa9009545d15f7e93c37de0909a76f1e14bc46d63` |

---

## 2. Проверенные версии OpenWrt, SDK и ядер

### OpenWrt (QEMU `x86_64` с реальным `procd`, `ubusd`, `rpcd`, `uhttpd` и kernel `nftables`)
- **OpenWrt `24.10.6`** (`r29141-81be8a8869`, `Linux 6.6.127 #0 SMP x86_64`, `opkg`, SDK `gcc-13.3.0_musl`)
- **OpenWrt `25.12.3`** (`r32912-6639b15f62`, `Linux 6.12.85 #0 SMP x86_64`, `apk`, SDK `gcc-14.3.0_musl`)

### Проверенные ядра (матрица из 5 вариантов + host `sing-box`)
| Ядро | Версия | Результат генерации и `check -c` |
| --- | --- | :---: |
| `sing-box stable` | `1.12.22` | **PASS** (`dup_tags=0`, `dns_ip_leak=0`) |
| `sing-box tiny` | `1.12.22` | **PASS** (`dup_tags=0`, `dns_ip_leak=0`) |
| `sing-box extended` | `1.14.10-extended-2.7.6` | **PASS** (`dup_tags=0`, `dns_ip_leak=0`) |
| `sing-box extended-compressed` | `1.14.10-extended-2.7.6` | **PASS** (`dup_tags=0`, `dns_ip_leak=0`) |
| `tachyon-core` | `0.7.7` (`full`) | **PASS** (`dup_tags=0`, `dns_ip_leak=0`) |
| Host validator `sing-box` | `1.15.0-beta.4` (`Ubuntu-24.04`) | **PASS** (`vm24_REAL_SINGBOX_CHECK=PASS`, `vm25_REAL_SINGBOX_CHECK=PASS`) |

---

## 3. Сводные результаты всех pipeline

| Pipeline / Область проверки | Окружение | Результат | Подробный отчёт / Логи |
| --- | --- | :---: | --- |
| **Host-проверки исходников** (`shellcheck` проектный профиль, `jq empty`, `msgfmt -c`, `build-luci-main.mjs --check`, `node --check`, `ucode -c` 162 файла) | `Ubuntu-24.04` (`Node v22.14.0`, `ucode 2025.07.18`) | **PASS** | `docs/ubuntu-host-validation.md`, `/opt/routex-3.2.22-validation/logs/host/` |
| **LuCI-тесты и безопасность UI** (`test_luci_legiz.mjs`, `test_luci_security.mjs`, `test_acl.sh`) | `Ubuntu-24.04` | **PASS** | `docs/ubuntu-host-validation.md`, `docs/security-rulesets-audit.md` |
| **Security & Hardening** (`test_rulesets_security.sh`: URL-схемы, HTML HTTP 200, symlink traversal, JSON depth/size DoS, section/CIDR/nft injection, redaction логов) | `Ubuntu-24.04` + OpenWrt `ucode` | **PASS** | `docs/security-rulesets-audit.md`, `/opt/routex-3.2.22-validation/logs/host/task3/` |
| **Потоковая загрузка nftables** (`test_nft_streaming.sh`: 57 000+ IPv4 CIDR, IPv6, batch `nft -f -`, 0 `E2BIG`, `RouteXGuard`, rollback) | `Ubuntu-24.04` + реальный kernel `nft` на QEMU `6.6.127`/`6.12.85` | **PASS** | `docs/nft-streaming-load-audit.md`, `docs/routex-3.2.22-rc-task7-runtime-validation.md` |
| **End-to-End и миграции** (`test_rulesets_end_to_end.sh`, `test_forkop_migration.sh`, `test_openwrt_runtime.sh`) | `Ubuntu-24.04` + OpenWrt rootfs | **PASS** | `docs/rulesets-end-to-end-audit.md`, `/opt/routex-3.2.22-validation/logs/host/task3/` |
| **Сборка IPK/APK и повторяемость** (`build.sh 3.2.22` + независимый rebuild, `apk adbdump`, `PAYLOAD_CLEAN_SCAN=PASS`) | OpenWrt SDK `24.10.6` & `25.12.3` | **PASS** | `docs/ubuntu-package-build-audit.md`, `docs/routex-3.2.22-rc-task7-preservation.md` |
| **Совместимость 5 ядер** (`test_core_compatibility.sh`, capability gating XHTTP/DNS/SRS, региональное переключение) | `routex-test` + QEMU `24.10.6` & `25.12.3` | **PASS** (5/5) | `docs/core-compatibility-audit.md`, `docs/routex-3.2.22-rc-task7-runtime-validation.md` |
| **Установка IPK и полный lifecycle (13 сценариев)** | QEMU OpenWrt `24.10.6` (`opkg`) | **PASS** | `docs/routex-3.2.22-rc-task7-runtime-validation.md`, `/opt/routex-3.2.22-validation/logs/openwrt-install/task7/vm24_*` |
| **Установка APK и полный lifecycle (13 сценариев)** | QEMU OpenWrt `25.12.3` (`apk`) | **PASS** | `docs/routex-3.2.22-rc-task7-runtime-validation.md`, `/opt/routex-3.2.22-validation/logs/openwrt-install/task7/vm25_*` |

---

## 4. Детальная сводка по ключевым подсистемам (из `routex-3.2.22-rc-task7.tar.gz`)

- **Установка IPK / APK:**
  - OpenWrt `24.10.6`: строгий `opkg install` **без `--force-depends`** — **PASS**; все runtime-зависимости, `conffiles`, `postinst`, `prerm` отработали штатно.
  - OpenWrt `25.12.3`: строгий `apk add --allow-untrusted` — **PASS** (22/22 пакета, включая все `kmod-*`, `curl`, `bind-dig`, `coreutils-base64`, `ip-full`).
- **Пользователь и группа `routexbyedpi`:**
  - OpenWrt `24.10.6` (IPK): `uid=32768(routexbyedpi)`, `gid=32768(routexbyedpi)`, home `/var/run/routexbyedpi`, shell `/bin/false` — **PASS**.
  - OpenWrt `25.12.3` (APK): `uid=32768(routexbyedpi)`, `gid=32768(routexbyedpi)`, home `/var/run/routexbyedpi`, shell `/bin/false` (через `/lib/apk/packages/routex.rusers` + идемпотентный fallback `/lib/functions.sh`) — **PASS**.
- **LuCI и локализация:**
  - На обеих VM (`127.0.0.1:8024` и `127.0.0.1:8025`): login-страница отвечает `HTTP 403` (требуется аутентификация), `main.js` отдаётся `HTTP 200`, ACL `/usr/share/rpcd/acl.d/luci-app-routex.json` и русский перевод `/usr/lib/lua/luci/i18n/routex.ru.lmo` установлены и проверены — **PASS**.
- **Kernel `nftables` и `RouteXGuard`:**
  - Потоковая загрузка IPv4 + IPv6 через `stream_load.sh` (`nft -f -`), зеркалирование в `RouteXGuard`, откат при ошибке `nft`, отсутствие orphan-правил после `stop` — **PASS** на реальных ядрах Linux `6.6.127` и `6.12.85`.
- **Upgrade, Reinstall и Uninstall:**
  - `reinstall` `3.2.22` — идемпотентно сохраняет `routexbyedpi` (UID/GID `32768`) и `/etc/config/routex` (включая `custom_rulesets` URL) — **PASS**.
  - `upgrade` `3.2.21 -> 3.2.22` — штатно обновляет все 3 пакета на `opkg` и `apk` с сохранением UCI и пользователя — **PASS**.
  - `uninstall` (`opkg remove` / `apk del`) — полностью удаляет пакеты, сохраняет модифицированный conffile `/etc/config/routex`, оставляет `0` orphan-файлов и `0` временных файлов — **PASS**.

---

## 5. Реестр найденных проблем и их статусы

| № | Проблема | Где выявлена | Статус | Комментарий |
| :---: | --- | --- | :---: | --- |
| 1 | В APK-пакете `routex_3.2.22.apk` не создавался пользователь `routexbyedpi` из-за отсутствия `/lib/apk/packages/routex.rusers` | Задача 5 (OpenWrt `25.12.3` APK) | **Исправлено** | Исправлено в `build.sh` и `routex/Makefile` (Задача 6), пересобрано в `routex-3.2.22-rc-task7.tar.gz` (Задача 7), подтверждено на обеих VM (Задача 8) |
| 2 | Риски symlink traversal, прав `0600`, глубины JSON (`MAX_LOGICAL_DEPTH`), валидации `section_name` и XSS в `rawhtml` LuCI | Задача 9 (аудит безопасности) | **Исправлено** | Усилено в `custom_rulesets.uc`, `stream_load.sh`, `rule.uc`, `section.js`; покрыто негативными тестами |
| 3 | `import.meta.dirname` в `tests/test_luci_*.mjs` требует Node.js `20.11+` (не работает на Ubuntu apt Node 18) | Задача 2 (Ubuntu host) | **Принято как ограничение** | CI и dev-окружение используют Node 20+/22+ (на роутере Node.js не требуется) |
| 4 | Общий `shellcheck -s dash` ругается на `build.sh` (`bash`) и `init.d/routex` (`rc.common`) | Задача 2 (Ubuntu host) | **Принято как ограничение** | Проектный профиль ShellCheck из `CONTRIBUTING.md` и CI проходит с `exit code 0` |
| 5 | `msgfmt -c` выдаёт 3 предупреждения заголовка PO (`PO-Revision-Date`, `Last-Translator`, `Language-Team`) | Задача 2 (Ubuntu host) | **Принято как ограничение** | Ошибок синтаксиса/дублей нет (`exit code 0`), `.lmo` компилируется корректно |
| 6 | При `start` на VM без установленного пакета `sing-box` выводится `/etc/init.d/sing-box: not found` | Задачи 5, 8 (QEMU VM без ядра) | **Принято как ограничение** | Ожидаемо при проверке чистых пакетов RouteX без установленного бинарника ядра |
| 7 | `sing-box stable`/`tiny` `1.12.22` (OpenWrt 24.10) не поддерживают XHTTP и `.srs` v4; `sing-box-extended` (`CGO=0`) не включает `naive` outbound | Задача 11 (матрица ядер) | **Принято как ограничение** | Реализован capability gating с понятными предупреждениями; рекомендованы `tachyon-core` / `sing-box-extended` `1.14+` |
| — | Блокирующие проблемы, требующие решения перед выпуском | Все этапы | **Нет (0)** | Открытых блокеров не осталось |

---

## 6. Проверка чистоты артефактов и рабочего дерева

- **Production-пакеты (`PAYLOAD_CLEAN_SCAN=PASS`):** `0` секретов, `0` mock-файлов, `0` тестовых файлов, `0` Windows/WSL-путей, `0` временных файлов.
- **Рабочее дерево (`routex/`, `luci-app-routex/`):** `0` незапланированных бинарников (`.exe`, `.bin`, `.ipk`, `.apk`, `.tmp`, `.bak`, `.log`), `git diff --check` — `0` ошибок.
- **Документация и логи:** все `25` отчётов в `docs/` и полный комплект логов в `/opt/routex-3.2.22-validation/logs/` (`build/`, `host/`, `host/task3/`, `openwrt-install/`, `openwrt-install/task7/`) присутствуют.
- **Изоляция окружений:** `Ubuntu-24.04`, `routex-test`, `routex-openwrt` и `Ubuntu-24.04-backup.tar` не изменялись.

---

## 7. Рекомендации по выпуску `3.2.22`

1. **Готовность к выпуску:** **ГОТОВ (GO)** — все автоматические, host-, build-, security-, 5-core- и реальные QEMU OpenWrt `24.10.6` (IPK) / `25.12.3` (APK) проверки пройдены без блокеров.
2. **Публикуемый артефакт:** использовать пакеты и метаданные из **`routex-3.2.22-rc-task7.tar.gz`** (`SHA-256: dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a`).
3. **В Release Notes рекомендуется указать:**
   - поддержку встроенных Legiz community lists, регионального переключения с дедупликацией и пользовательских `custom_rulesets` URL (`.srs`, `.json`, `.lst`, `.txt`, mixed domain/IP);
   - потоковую загрузку крупных списков в `nftables` (`nft -f -`) и зеркалирование `RouteXGuard`;
   - исправление создания системного пользователя `routexbyedpi` для OpenWrt `25.12` APK (`/lib/apk/packages/routex.rusers` + fallback);
   - рекомендацию по ядру: **`tachyon-core` `0.7.7+`** или **`sing-box-extended` `1.14+`** для полной поддержки `.srs` v4 и XHTTP.
4. **Дальнейшие шаги (только по отдельному решению владельца):** зафиксировать commit, создать tag `v3.2.22`, выполнить `git push` и опубликовать GitHub Release.
