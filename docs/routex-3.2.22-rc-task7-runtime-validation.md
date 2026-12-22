# Валидация нового Release Candidate `routex-3.2.22-rc-task7` на QEMU OpenWrt `24.10.6` и `25.12.3` (Задача 8)

## 1. Проверяемый Release Candidate

- **Архив:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7.tar.gz`
- **SHA-256 архива:** `dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a` (проверено перед распаковкой)
- **Проверка `SHA256SUMS` внутри архива:** **8/8 OK** (`routex_3.2.22.ipk`, `routex_3.2.22.apk`, `luci-app-routex_3.2.22.ipk`, `luci-app-routex_3.2.22.apk`, `luci-i18n-routex-ru_3.2.22.ipk`, `luci-i18n-routex-ru_3.2.22.apk`, `install.sh`, `release.json`)
- **Каталог логов:** `/opt/routex-3.2.22-validation/logs/openwrt-install/task7/`
- **Изоляция:** исходный код проекта, `routex-test`, `routex-openwrt` и `C:\Users\ПК\Desktop\Ubuntu-24.04-backup.tar` не изменялись; публикация/commit/tag/push не выполнялись.

---

## 2. Матрица 13 сценариев (IPK vs APK)

| № | Сценарий / Проверка | OpenWrt `24.10.6` (IPK / `opkg`) | OpenWrt `25.12.3` (APK / `apk`) |
| :---: | --- | --- | --- |
| 1 | Удаление предыдущей тестовой установки с сохранением `/etc/config/routex` | **PASS** (`SCENARIO_1_REMOVE_PRESERVED_UCI=PASS`) | **PASS** (`SCENARIO_1_REMOVE_PRESERVED_UCI=PASS`, purge 22 пакетов) |
| 2 | Установка новых пакетов RC `3.2.22` без `--force-depends` | **PASS** (`SCENARIO_2_INSTALL_NO_FORCE_DEPENDS=PASS`, `opkg install`) | **PASS** (`SCENARIO_2_INSTALL_NO_FORCE_DEPENDS=PASS`, `apk add --allow-untrusted`, 22/22 пакета) |
| 3 | Проверка пользователя и группы `routexbyedpi` (`id`, `getent passwd`, `getent group`) | **PASS** — `uid=32768(routexbyedpi)`, `gid=32768(routexbyedpi)`, `/var/run/routexbyedpi`, `/bin/false` | **PASS** — `uid=32768(routexbyedpi)`, `gid=32768(routexbyedpi)`, `/var/run/routexbyedpi`, `/bin/false` |
| 4 | Проверка `postinst`, `migration.uc`, `validator.uc`, `routex show_version` | **PASS** (`3.2.22`, `SCENARIO_4_MIGRATION_VALIDATOR=PASS`) | **PASS** (`3.2.22`, `SCENARIO_4_MIGRATION_VALIDATOR=PASS`) |
| 5–6 | Запуск `routex`, `restart` и `stop` | **PASS** (`SCENARIO_5_6_START_RESTART_STOP=PASS`) | **PASS** (`SCENARIO_5_6_START_RESTART_STOP=PASS`) |
| 7 | Реальный kernel `nftables` streaming (IPv4 + IPv6) + `RouteXGuard` + rollback при ошибке `nft` + 0 orphan rules | **PASS** (`Linux 6.6.127`, `SCENARIO_7_NFT_GUARD_ROLLBACK_CLEAN=PASS`) | **PASS** (`Linux 6.12.85`, `SCENARIO_7_NFT_GUARD_ROLLBACK_CLEAN=PASS`) |
| 8 | LuCI на `127.0.0.1` + русский пакет `/usr/lib/lua/luci/i18n/routex.ru.lmo` + ACL | **PASS** (`HTTP 403` login, `main.js HTTP 200`, `SCENARIO_8_LUCI_FILES_I18N=PASS`) | **PASS** (`HTTP 403` login, `main.js HTTP 200`, `SCENARIO_8_LUCI_FILES_I18N=PASS`) |
| 9 | Сохранение UCI и `custom_rulesets` URL | **PASS** (`SCENARIO_9_UCI_PRESERVED=PASS`) | **PASS** (`SCENARIO_9_UCI_PRESERVED=PASS`) |
| 10 | `reinstall` `3.2.22` (идемпотентность и сохранение conffile) | **PASS** (`SCENARIO_10_REINSTALL=PASS`) | **PASS** (`SCENARIO_10_REINSTALL=PASS`) |
| 11 | `upgrade` с `3.2.21` на `3.2.22` (сохранение UCI и пользователя) | **PASS** (`SCENARIO_11_UPGRADE=PASS`) | **PASS** (`SCENARIO_11_UPGRADE=PASS`) |
| 12 | Удаление пакета (`opkg remove` / `apk del`), сохранение conffile и 0 orphan-файлов | **PASS** (`SCENARIO_12_REMOVE_CONFFILE=PASS`) | **PASS** (`SCENARIO_12_REMOVE_CONFFILE=PASS`) |
| 13 | Повторная установка `3.2.22` для ручной проверки + владельцы файлов + 0 временных файлов | **PASS** (`SCENARIO_13_FINAL_REINSTALL=PASS`, `NO_TEMP_FILES=PASS`) | **PASS** (`SCENARIO_13_FINAL_REINSTALL=PASS`, `NO_TEMP_FILES=PASS`) |

---

## 3. Дополнительные проверки (5 ядер, `sing-box check`, custom mixed rulesets, права)

| Проверка | OpenWrt `24.10.6` (IPK) | OpenWrt `25.12.3` (APK) |
| --- | --- | --- |
| Генерация конфига для **всех 5 ядер** (`stable`, `tiny`, `extended`, `extended-compressed`, `tachyon-core`) с Legiz lists, custom rulesets, IPv4+IPv6 и `block_leaks` | **PASS** — все 5 вариантов: `dup_tags=0`, `dns_ip_leak=0` | **PASS** — все 5 вариантов: `dup_tags=0`, `dns_ip_leak=0` |
| Реальный `sing-box check -c` (`sing-box 1.15.0-beta.4`) по сгенерированному `extended.json` | **PASS** (`vm24_REAL_SINGBOX_CHECK=PASS`) | **PASS** (`vm25_REAL_SINGBOX_CHECK=PASS`) |
| Разделение mixed custom ruleset на `*-custom-domains-ruleset.json` и `*-custom-subnets-ruleset.json` | **PASS** (`CUSTOM_MIXED_SPLIT=PASS`) | **PASS** (`CUSTOM_MIXED_SPLIT=PASS`) |
| Владельцы и права ключевых файлов после финальной установки | `/etc/config/routex` `0600 root:root`, `/etc/init.d/routex` `0755 root:root`, `/usr/lib/routex` `0755 root:root` | `/etc/config/routex` `0600 root:root`, `/etc/init.d/routex` `0755 root:root`, `/usr/lib/routex` `0755 root:root` |
| Временные файлы после прогона | **0** (`NO_TEMP_FILES=PASS`) | **0** (`NO_TEMP_FILES=PASS`) |
| Orphan nftables rules после stop/rollback | **0** | **0** |

### Детализация 5 ядер (идентично на `24.10.6` и `25.12.3`)
- `stable` (`1.12.22`): `PASS (dup_tags=0, dns_ip_leak=0)`
- `tiny` (`1.12.22`): `PASS (dup_tags=0, dns_ip_leak=0)`
- `extended` (`1.14.10-extended-2.7.6`): `PASS (dup_tags=0, dns_ip_leak=0)`
- `extended-compressed` (`1.14.10-extended-2.7.6`): `PASS (dup_tags=0, dns_ip_leak=0)`
- `tachyon-core` (`tachyon-0.7.7`): `PASS (dup_tags=0, dns_ip_leak=0)`

---

## 4. Логи проверок

Все логи сохранены в `/opt/routex-3.2.22-validation/logs/openwrt-install/task7/`:
- `rc_packages_sha256.log` — проверка SHA-256 архива и всех 8 артефактов из `SHA256SUMS`
- `vm24_rc_validation.log`, `vm24_extended_singbox.json`, `vm24_singbox_check.log`, `vm24_luci_check.log`
- `vm25_rc_validation.log`, `vm25_extended_singbox.json`, `vm25_singbox_check.log`, `vm25_luci_check.log`

---

## 5. Команды ручного доступа к обеим QEMU VM

После завершения Задачи 8 на обеих VM установлена финальная сборка **RouteX `3.2.22`** из `routex-3.2.22-rc-task7.tar.gz`, VM аккуратно остановлены (порты привязаны строго к `127.0.0.1`). Запускать внутри `wsl -d Ubuntu-24.04`:

### OpenWrt `24.10.6` (IPK)
```sh
bash /opt/routex-3.2.22-validation/vm/24.10.6/vm.sh start
ssh -i /opt/routex-3.2.22-validation/vm/24.10.6/vm_id_ed25519 -p 2224 root@127.0.0.1
# LuCI: http://127.0.0.1:8024/cgi-bin/luci (root / routex-test)
bash /opt/routex-3.2.22-validation/vm/24.10.6/vm.sh stop
```

### OpenWrt `25.12.3` (APK)
```sh
bash /opt/routex-3.2.22-validation/vm/25.12/vm.sh start
ssh -i /opt/routex-3.2.22-validation/vm/25.12/vm_id_ed25519 -p 2225 root@127.0.0.1
# LuCI: http://127.0.0.1:8025/cgi-bin/luci (root / routex-test)
bash /opt/routex-3.2.22-validation/vm/25.12/vm.sh stop
```
