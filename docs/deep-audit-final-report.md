# Финальный отчёт глубокого аудита и валидации RouteX `3.2.22` (Задача 8)

**Дата:** `2026-12-21`  
**Версия:** `3.2.22` (после закрытия всех 10 функциональных ошибок глубокого аудита **B-01–B-10**)  
**Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1`  
**Каталог логов финального прогона:** `/opt/routex-3.2.22-deep-audit/logs/final/`  
**Каталог финальной сборки IPK/APK:** `/opt/routex-3.2.22-deep-audit/build-final/src/dist/release/`  
**Статус публикации:** **НЕ ПУБЛИКОВАЛСЯ** (ожидает отдельного решения владельца)

---

## 1. Статус всех 10 функциональных проблем глубокого аудита (`10/10 FIXED`)

| ID | Проблема | Приоритет | Статус | Изменённые файлы | Регрессионный тест |
| :---: | --- | :---: | :---: | --- | --- |
| **B-01** | Custom subnet rulesets (`*-custom-subnets-ruleset.json`) → `nftables` (`@routex_subnets`, `@routex_subnets6`, `RouteXGuard`) и сигнатуры | High | **FIXED** | `components/updates.uc`, `service/state.uc`, `nft/apply.uc`, `config/connections.uc` | `tests/test_b01_b02_regressions.sh` |
| **B-02** | `legiz_rknasnblock` и `legiz_discord_voice` в `community_subnet_lists`, `nft_signature`, `list_signature` и nftables | High | **FIXED** | `config/rule.uc`, `service/state.uc`, `components/updates.uc` | `tests/test_b01_b02_regressions.sh` |
| **B-03** | Валидация скалярных `port` (`1..65535`) и формата/порядка `port_range` | Medium | **FIXED** | `routing/custom_rulesets.uc` | `tests/test_b03_b04_b05_regressions.sh` |
| **B-04** | `has_dns_matchers()` не считает `subnets-only` списки и custom subnet-only rulesets за DNS-матчеры | Medium | **FIXED** | `config/connections.uc` | `tests/test_b03_b04_b05_regressions.sh` |
| **B-05** | Отклонение пустого/невалидного `target_regional` со структурированной ошибкой без сброса региона и изменения UCI | Medium | **FIXED** | `singbox/rulesets.uc`, `config/rule.uc` | `tests/test_b03_b04_b05_regressions.sh` |
| **B-06** | Самовосстановление повреждённого кэша, уникальный staging (`O_CREAT\|O_EXCL`, `0600`) и защита symlink в `community.uc` | Medium | **FIXED** | `routing/community.uc` | `tests/test_b06_b07_b08_regressions.sh` |
| **B-07** | Замена неподдерживаемого режима `"space"` на `"comma-space"` в `community.uc` | Low–Med | **FIXED** | `routing/community.uc` | `tests/test_b06_b07_b08_regressions.sh` |
| **B-08** | `community_url()` возвращает `null` / CLI `exit 1` для неизвестного имени | Low | **FIXED** | `singbox/rulesets.uc`, `components/updates.uc` | `tests/test_b06_b07_b08_regressions.sh` |
| **B-09** | Двухфазная атомарная публикация пары `(domains, subnets)` с backup и полным rollback | Medium | **FIXED** | `routing/custom_rulesets.uc` | `tests/test_b09_b10_regressions.sh` |
| **B-10** | Безопасный `--flush` в `stream_load.sh`: без destructive flush на пустых/комментариях/полностью битых файлах, предупреждение о пропусках | Low–Med | **FIXED** | `nft/stream_load.sh` | `tests/test_b09_b10_regressions.sh` |

---

## 2. Итоговые результаты проверок (Host, 5 ядер, IPK/APK, обе QEMU VM)

### 2.1. Host-проверки (`Ubuntu 24.04 LTS`, `Node v22.14.0`, `ucode 2025.07.18`)
- `shellcheck` (проектный профиль + все 4 новых `test_b*.sh` + `stream_load.sh`): **PASS** (`01_shellcheck.log`)
- `jq empty` (все `.json`): **PASS** (`02_jq_empty.log`)
- `msgfmt -c luci-app-routex/po/ru/routex.po`: **PASS** *(3 header warnings)* (`03_msgfmt_po.log`)
- `node scripts/build-luci-main.mjs --check` + `node --check`: **PASS** (`04_luci_bundle.log`)
- `ucode -c` (все `.uc` файлы): **PASS** (`05_ucode_syntax.log`)
- **Все 11 наборов тестов (`06`–`16`):** **11/11 PASS** (подробная матрица в [deep-audit-regression-summary.md](deep-audit-regression-summary.md)).

### 2.2. Матрица 5 ядер и реальный `sing-box check`
- `sing-box-stable` (`1.12.22`): **PASS**
- `sing-box-tiny` (`1.12.22`): **PASS**
- `sing-box-extended` (`1.14.10-extended-2.7.6`): **PASS**
- `sing-box-extended-compressed` (`1.14.10-extended-2.7.6`): **PASS**
- `tachyon-core` (`tachyon-0.7.7`): **PASS**
- Итог: **`ALL_5_CORES_COMPATIBILITY=PASS`** (`17_test_core_compatibility.log`), реальный `sing-box check -c` — **PASS** (`18_singbox_check.log`).

### 2.3. Финальная сборка IPK / APK и аудит чистоты production-пакетов (`8/8 SHA256SUMS OK`)

| Артефакт | Размер (байт) | SHA-256 |
| --- | ---: | --- |
| `routex_3.2.22.ipk` | `650 135` | `56d84310e5b70c0fb6042140cb5ce682fb9c138b0ca4b9365ca9352244b50f8c` |
| `routex_3.2.22.apk` | `650 885` | `98f7c20ce413924338d87e50e8bb32823611adce96bb5ac6c1b88940c744d215` |
| `luci-app-routex_3.2.22.ipk` | `337 668` | `4fc28db35f2f8a6088b62fe36984a1bd31610fd6d6d31c3a6ed2553480569577` |
| `luci-app-routex_3.2.22.apk` | `335 161` | `6e84faf8e6ce40b40f38b3f111ab59595a1f030bc2c465113907d0aecb9f229a` |
| `luci-i18n-routex-ru_3.2.22.ipk` | `43 003` | `e4df2d56b50cb2de17b2c98f9bd166cbe6022574c9f2f0d35b804de9c9e8e518` |
| `luci-i18n-routex-ru_3.2.22.apk` | `41 272` | `1b7fb6544559119c15ed76ab2e46ec37312e2467aaf274f628e300e0605db0e4` |
| `install.sh` | `220 132` | `2025613cb9f64966fbc67f1e49e4253da6194aae009722bd09edbfd81398d1b2` |
| `release.json` | `147` | `78501151293888040746dbfaa9009545d15f7e93c37de0909a76f1e14bc46d63` |

- Аудит production-пакетов (`21_payload_audit.log`): **`IPK_PAYLOAD_CLEAN=PASS`** (0 тестов, 0 mock-файлов, 0 секретов, 0 локальных Windows/WSL путей), **`APK_ROUTEX_RUSERS=PASS`** (`/lib/apk/packages/routex.rusers` присутствует).

### 2.4. Установка, runtime, реальный kernel `nftables` и lifecycle на обеих QEMU VM

| Проверка | OpenWrt `24.10.6` (IPK / `opkg`) | OpenWrt `25.12.3` (APK / `apk`) |
| --- | :---: | :---: |
| Установка без `--force-depends` + `id routexbyedpi` | **PASS** (`uid=32768`, `gid=32768`) | **PASS** (`uid=32768`, `gid=32768`, 22/22 пакета) |
| Совместимость старых UCI (`migration.uc`) + сохранение `custom_rulesets` URL | **PASS** | **PASS** |
| Реальный kernel `nftables` streaming (IPv4+IPv6) + `RouteXGuard` + B-10 `--flush` safety + rollback + 0 orphan tables | **PASS** (`Linux 6.6.127`) | **PASS** (`Linux 6.12.85`) |
| Reinstall + Uninstall (сохранение `/etc/config/routex`, 0 файлов в `/usr/lib/routex`) + финальная переустановка + 0 temp-файлов | **PASS** | **PASS** |
| LuCI (`127.0.0.1`) + русский перевод `routex.ru.lmo` | **PASS** (`HTTP 403` / `main.js 200`) | **PASS** (`HTTP 403` / `main.js 200`) |
| Лог | `22_vm_24.10.6_final.log` | `22_vm_25.12_final.log` |

---

## 3. Производительность

- Host `stream_load.sh emit` на **57 000 IPv4 CIDR** (`--flush`, batch `1000`): **`529 ms`**.
- Реальный kernel `nftables` (`nft -f -`, **2 000 IPv4 `/32`** в QEMU TCG без KVM): **`2 s`** на OpenWrt `24.10.6` (`Linux 6.6.127`), **`3 s`** на OpenWrt `25.12.3` (`Linux 6.12.85`).

---

## 4. Оставшиеся известные ограничения (не блокирующие)

1. `tests/test_core_compatibility.sh` читает переменную `ROUTEX_CORES_DIR` (а не `CORES_DIR`).
2. `msgfmt -c` выводит 3 некритичных предупреждения заголовка PO (`PO-Revision-Date`, `Last-Translator`, `Language-Team`).
3. `tests/test_luci_*.mjs` используют `import.meta.dirname` (требуется Node.js `20.11+` для dev/CI; на роутере Node.js не требуется).
4. `sing-box stable`/`tiny` `1.12.22` (OpenWrt 24.10) не поддерживают XHTTP и `.srs` v4 — для полной функциональности рекомендуются `tachyon-core` `0.7.7+` или `sing-box-extended` `1.14+`.

---

## 5. Подтверждение безопасности и ограничений

- **Security hardening, URL validation, ACL, маскирование секретов, защита временных файлов и symlink protection не изменялись** (`test_rulesets_security.sh`, `test_luci_security.mjs`, `test_acl.sh` — **PASS**).
- Формат UCI не изменялся; `git commit`, `git tag`, `git push`, GitHub Release, `routex-test`, `routex-openwrt`, `Ubuntu-24.04-backup.tar` и пользовательский роутер **не затрагивались**.

**Вердикт:** RouteX `3.2.22` (с закрытыми **B-01–B-10**) полностью проверен и готов к ручному решению о сохранении нового RC и/или публикации.
