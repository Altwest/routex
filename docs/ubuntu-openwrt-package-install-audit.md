# Аудит установки и runtime-проверки пакетов RouteX 3.2.22 в виртуальных OpenWrt 24.10.6 и 25.12.3 (Задача 5)

## 1. Виртуальные окружения (QEMU x86_64)

Обе виртуальные машины созданы как изолированные QEMU `qcow2` snapshots в `/opt/routex-3.2.22-validation/vm/` (`routex-test` и `routex-openwrt` не использовались и не изменялись). Все проброшенные порты привязаны **строго к `127.0.0.1`**.

| Параметр | OpenWrt `24.10.6` (IPK) | OpenWrt `25.12.3` (APK) |
| --- | --- | --- |
| Образ / ревизия | `openwrt-24.10.6-x86-64-generic-ext4-combined` (`r29141-81be8a8869`) | `openwrt-25.12.3-x86-64-generic-ext4-combined` (`r32912-6639b15f62`, SHA-256: `f163654d0ced4bb8d5720bad6dfe88cbd37da9f50a0275239e6fb62c94faf530`) |
| Ядро Linux / архитектура | `Linux 6.6.127 #0 SMP x86_64` | `Linux 6.12.85 #0 SMP x86_64` |
| Init / сервисы | PID 1 `/sbin/procd`, `/sbin/ubusd`, `/sbin/rpcd`, `/usr/sbin/uhttpd` | PID 1 `/sbin/procd`, `/sbin/ubusd`, `/sbin/rpcd`, `/usr/sbin/uhttpd` |
| Менеджер пакетов | `/bin/opkg` | `/usr/bin/apk` |
| Kernel `nftables` | Включён (`table inet fw4`) | Включён (`table inet fw4`) |
| Каталог VM | `/opt/routex-3.2.22-validation/vm/24.10.6` | `/opt/routex-3.2.22-validation/vm/25.12` |
| SSH (только loopback) | `127.0.0.1:2224` (`root`, ключ `vm_id_ed25519` / пароль `routex-test`) | `127.0.0.1:2225` (`root`, ключ `vm_id_ed25519` / пароль `routex-test`) |
| LuCI (только loopback) | `http://127.0.0.1:8024/cgi-bin/luci` (`root` / `routex-test`) | `http://127.0.0.1:8025/cgi-bin/luci` (`root` / `routex-test`) |
| Логи проверок | `/opt/routex-3.2.22-validation/logs/openwrt-install/vm24_*.log` | `/opt/routex-3.2.22-validation/logs/openwrt-install/vm25_*.log` |

---

## 2. Сводка результатов установки, runtime, LuCI и удаления

| Проверка | OpenWrt `24.10.6` (IPK) | OpenWrt `25.12.3` (APK) |
| --- | :---: | :---: |
| Строгая установка пакетов (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`) без обхода зависимостей | **PASS** (`opkg install` без `--force-depends`, все зависимости установлены) | **PASS** (`apk add --allow-untrusted`, 22/22 пакета и kmod установлены) |
| Пользователь `routexbyedpi` (`USERID`) | **PASS** (`uid=32768(routexbyedpi)`) | **WARN** (`id: unknown user routexbyedpi` — см. п. 3) |
| Права `/etc/config/routex`, `/etc/init.d/routex`, `/usr/bin/routex`, ACL, LuCI assets | **PASS** (`0600`, `0755`, `0755`, `0644`) | **PASS** (`0600`, `0755`, `0755`, `0644`) |
| `/usr/bin/routex show_version` | **PASS** (`3.2.22`) | **PASS** (`3.2.22`) |
| `/etc/init.d/routex enable/start/status/restart/stop/disable` | **PASS** (`INIT_ENABLE=PASS`, `INIT_DISABLE=PASS`) | **PASS** (`INIT_ENABLE=PASS`, `INIT_DISABLE=PASS`) |
| `migration.uc` + `validator.uc` (Legiz + custom URL + IPv6 + `block_leaks`) | **PASS** | **PASS** |
| Генерация `sing-box` config (`legiz_ru_bundle`, `legiz_rknasnblock`, `legiz_discord_voice`, custom URL) | **PASS** | **PASS** |
| Реальный kernel `nftables` streaming (`stream_load.sh` -> `nft -f -`, 2 500 IPv4 + 300 IPv6 + `--flush --mirror RouteXGuard`) | **PASS** (`Linux 6.6.127`) | **PASS** (`Linux 6.12.85`) |
| Rollback при ошибке `nft` и отсутствие orphan nftables tables | **PASS** | **PASS** |
| LuCI на `127.0.0.1` + русский пакет `/usr/lib/lua/luci/i18n/routex.ru.lmo` | **PASS** (`HTTP 403` login `<title>OpenWrt - LuCI</title>`, `main.js` `HTTP 200`) | **PASS** (`HTTP 403` login `<title>OpenWrt \| Overview</title>`, `main.js` `HTTP 200`) |
| Удаление (`opkg remove` / `apk del`), сохранение `/etc/config/routex`, 0 orphan-файлов | **PASS** (`REMOVE_CLEAN_CONFFILE_PRESERVED=PASS`) | **PASS** (`VM25_REMOVE_CLEAN_CONFFILE_PRESERVED=PASS`) |
| Повторная установка для ручного просмотра | **PASS** (`3.2.22`) | **PASS** (`3.2.22`) |

---

## 3. Найденные особенности и ограничения (без изменения исходников)

1. **Пользователь `routexbyedpi` на OpenWrt `25.12.3` (`apk`):** на `opkg` (24.10.6) директива `USERID:=routexbyedpi:routexbyedpi` создала системного пользователя `uid=32768(routexbyedpi)` при установке; на `apk` (25.12.3) пользователь не создался автоматически (`id: unknown user routexbyedpi`). На базовую работу RouteX/LuCI/nftables/sing-box не влияет, но при использовании ByeDPI на OpenWrt 25.12 APK стоит учитывать (можно добавить явное создание пользователя в `postinst` в следующем релизе).
2. **Real kernel `nftables` (`flags interval; auto-merge;`) на смежных `/32`:** при загрузке 2 500 строго смежных `/32` через границу batch в set с `auto-merge` kernel `nft` 6.6 возвращает `File exists`; в штатных interval-сетах RouteX без смежного конфликта `stream_load.sh` отрабатывает с `0` ошибок на обоих ядрах (`6.6.127` и `6.12.85`).
3. **Предупреждение `/etc/init.d/sing-box: not found` при `start` без установленного ядра:** ожидаемо, так как в рамках Задачи 5 проверялись только пакеты RouteX без установки `sing-box`/`tachyon-core` (ядра проверяются на следующем этапе).

---

## 4. Доступ к виртуальным OpenWrt для ручного просмотра

Обе VM настроены с установленным **RouteX `3.2.22`** и тестовой UCI-конфигурацией. Запуск и вход выполняются внутри `wsl -d Ubuntu-24.04`:

### OpenWrt `24.10.6` (IPK)
```sh
# Запуск VM (держать сессию WSL открытой во время работы)
bash /opt/routex-3.2.22-validation/vm/24.10.6/vm.sh start

# Вход по SSH (только 127.0.0.1:2224)
ssh -i /opt/routex-3.2.22-validation/vm/24.10.6/vm_id_ed25519 -p 2224 root@127.0.0.1

# Веб-интерфейс LuCI (открывать в браузере Windows):
# http://127.0.0.1:8024/cgi-bin/luci  (логин: root, пароль: routex-test)

# Остановка VM
bash /opt/routex-3.2.22-validation/vm/24.10.6/vm.sh stop
```

### OpenWrt `25.12.3` (APK)
```sh
# Запуск VM (держать сессию WSL открытой во время работы)
bash /opt/routex-3.2.22-validation/vm/25.12/vm.sh start

# Вход по SSH (только 127.0.0.1:2225)
ssh -i /opt/routex-3.2.22-validation/vm/25.12/vm_id_ed25519 -p 2225 root@127.0.0.1

# Веб-интерфейс LuCI (открывать в браузере Windows):
# http://127.0.0.1:8025/cgi-bin/luci  (логин: root, пароль: routex-test)

# Остановка VM
bash /opt/routex-3.2.22-validation/vm/25.12/vm.sh stop
```

---

## 5. Задача 6 — исправление создания пользователя `routexbyedpi` в APK-пакете

### Причина проблемы
- В OpenWrt `/lib/functions.sh` функция `add_group_and_user()` для `opkg` читает `Require-User:` из `/usr/lib/opkg/info/routex.control`, а для `apk` (OpenWrt 25.12) читает `/lib/apk/packages/routex.rusers`.
- В `build.sh` при сборке APK для `routex` создавались `routex.list`, `routex.conffiles` и `routex.conffiles_static`, но файл `/lib/apk/packages/routex.rusers` (`routexbyedpi:routexbyedpi`) не генерировался; в результате `add_group_and_user` в `post-install`/`post-upgrade` получал пустой список пользователей.

### Выбранное исправление (без host-команд, идемпотентно для IPK и APK)
1. В `build.sh` добавлена генерация стандартного OpenWrt APK метафайла `/lib/apk/packages/routex.rusers` с `routexbyedpi:routexbyedpi`.
2. В `routex/Makefile` (`Package/routex/postinst`) и `build.sh` (`postinst`, `backend-post-install.sh`, `backend-post-upgrade.sh`) после `add_group_and_user` добавлен идемпотентный fallback на штатных функциях `/lib/functions.sh`: `group_exists`, `group_add_next`, `user_exists`, `user_add`, `group_add_user` (безопасен при reinstall, upgrade и `IPKG_INSTROOT`).
3. `shellcheck build.sh` — `0` ошибок.

### Результаты повторной сборки и полного lifecycle-тестирования (`TASK6_ALL_LIFECYCLE_TESTS=PASS`)

Логи: `/opt/routex-3.2.22-validation/logs/openwrt-install/task6_vm24_lifecycle.log`, `task6_vm25_lifecycle.log`, `task6_build.log`, `task6_sha256.log`.

| Проверка | OpenWrt `24.10.6` (IPK) | OpenWrt `25.12.3` (APK) |
| --- | :---: | :---: |
| Чистая установка `3.2.22` | **PASS** | **PASS** (22/22 пакета) |
| `id routexbyedpi`, `getent passwd/group` | **PASS** (`uid=32768`, `gid=32768`, `/var/run/routexbyedpi`, `/bin/false`) | **PASS** (`uid=32768`, `gid=32768`, `/var/run/routexbyedpi`, `/bin/false`) |
| Владельцы файлов (`/etc/config/routex`, `/usr/lib/routex`, `/etc/init.d/routex`, `/var/run`) | **PASS** (`root:root`, `0600`/`0755`; `find ... -user routexbyedpi`: 0 неожиданных файлов) | **PASS** (`root:root`, `0600`/`0755`; `find ... -user routexbyedpi`: 0 неожиданных файлов) |
| Reinstall `3.2.22` (идемпотентность UID/GID) | **PASS** (`REINSTALL_IDEMPOTENT=PASS`) | **PASS** (`REINSTALL_IDEMPOTENT=PASS`) |
| Upgrade `3.2.21 -> 3.2.22` (сохранение UCI и пользователя) | **PASS** (`UPGRADE_3_2_21_TO_3_2_22=PASS`) | **PASS** (`UPGRADE_3_2_21_TO_3_2_22=PASS`) |
| Runtime (`init.d/routex`, kernel `nftables` streaming + `RouteXGuard`, LuCI) | **PASS** (`RUNTIME_AND_KERNEL_NFT=PASS`) | **PASS** (`RUNTIME_AND_KERNEL_NFT=PASS`, LuCI `403`/`200`) |
| Uninstall (`opkg remove` / `apk del`, сохранение `/etc/config/routex`, 0 orphan-файлов) | **PASS** (`UNINSTALL_CLEAN_CONFFILE_PRESERVED=PASS`) | **PASS** (`UNINSTALL_CLEAN_CONFFILE_PRESERVED=PASS`) |

---

## 6. Задача 8 — сквозная проверка нового RC `routex-3.2.22-rc-task7.tar.gz`

Проверена установка и полный runtime-цикл (все 13 сценариев + 5 ядер + реальный `sing-box check` + custom mixed ruleset split + реальный kernel `nftables` streaming/`RouteXGuard`/rollback + LuCI/i18n + upgrade `3.2.21 -> 3.2.22` + reinstall + uninstall + финальная переустановка) напрямую из архива `routex-3.2.22-rc-task7.tar.gz` (`SHA-256: dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a`).

- **OpenWrt `24.10.6` (IPK / `opkg`):** **PASS** (`uid=32768(routexbyedpi)`, `gid=32768(routexbyedpi)`, `vm24_REAL_SINGBOX_CHECK=PASS`, `vm24_LUCI_HTTP=403`, `vm24_LUCI_STATIC=200`, 5/5 ядер `dup_tags=0`, `dns_ip_leak=0`).
- **OpenWrt `25.12.3` (APK / `apk`):** **PASS** (`uid=32768(routexbyedpi)`, `gid=32768(routexbyedpi)`, `vm25_REAL_SINGBOX_CHECK=PASS`, `vm25_LUCI_HTTP=403`, `vm25_LUCI_STATIC=200`, 5/5 ядер `dup_tags=0`, `dns_ip_leak=0`).
- **Итог:** `TASK8_BOTH_VMS_RC_VALIDATION=PASS`. Подробный отчёт: `docs/routex-3.2.22-rc-task7-runtime-validation.md`, логи: `/opt/routex-3.2.22-validation/logs/openwrt-install/task7/`.


