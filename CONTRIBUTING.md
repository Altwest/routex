# Руководство для контрибьюторов

Спасибо за интерес к развитию **RouteX**!

## Правила оформления кода

1. **Переводы строк**: используйте только `LF` (`\n`). Настройки в `.gitattributes` применяются автоматически.
2. **Shell-скрипты**: придерживайтесь POSIX `sh` / `dash` (для OpenWrt BusyBox `ash`) в `install.sh` и `init.d`-скриптах, и `bash` в `build.sh`. Все скрипты должны проходить `shellcheck`.
3. **Ucode-модули (`routex/files/usr/lib/routex/`)**:
   - Не оставляйте жёстко зашитых путей без переопределения через `getenv("ROUTEX_...")` или `core/constants.uc`.
   - Используйте аккуратное экранирование аргументов при вызове внешних команд.
4. **LuCI и переводы**:
   - Все пользовательские строки интерфейса должны быть обёрнуты в `_("...")`.
   - При добавлении или изменении строк обновляйте `luci-app-routex/po/ru/routex.po`.
5. **Именование**: используйте префиксы `routex` / `RouteX` / `ROUTEX` для новых идентификаторов, путей и переменных окружения.

## Локальная проверка и сборка

```sh
# Проверка shell-скриптов
shellcheck -s dash install.sh routex/files/usr/lib/routex/service/procd-stop.sh routex/files/usr/lib/routex/nft/stream_load.sh tests/*.sh
shellcheck build.sh
shellcheck -s dash -e SC1091,SC2034,SC2086,SC2097,SC2098,SC2154,SC3043 routex/files/etc/init.d/routex

# Проверка LuCI-бандла, JS, JSON и переводов
node scripts/build-luci-main.mjs --check
node tests/test_luci_legiz.mjs
node tests/test_luci_security.mjs
jq empty luci-app-routex/root/usr/share/luci/menu.d/*.json luci-app-routex/root/usr/share/rpcd/acl.d/*.json routex/files/usr/share/routex/*.json
msgfmt -c -o /dev/null luci-app-routex/po/ru/routex.po

# Локальные тесты ACL, потоковой загрузки nftables, E2E и безопасности
dash tests/test_acl.sh
dash tests/test_nft_streaming.sh
# (В OpenWrt rootfs / среде с ucode)
bash tests/test_openwrt_runtime.sh
bash tests/test_rulesets_end_to_end.sh
bash tests/test_rulesets_security.sh

# Сборка .ipk и .apk пакетов (Linux, требуется docker/unshare или хост с OpenWrt SDK зависимостями)
./build.sh 3.2.22
```

## Процесс отправки изменений

1. Создайте форк репозитория и ветку от `master`.
2. Внесите изменения и проверьте их локально.
3. Откройте Pull Request с понятным описанием изменений и результатов тестирования на OpenWrt.

### Testing Environments & Variables

- **OpenWrt / QEMU required for full runtime coverage:**
  - `tests/test_openwrt_runtime.sh` (specifically zombie-process cleanup and lock tests under real OpenWrt `ucode` + `/proc`).
  - `tests/test_adblock.sh` live checks: `dnsmasq` + `dig` precedence (step 8), `dnsmasq` healthcheck (step 10), and kernel `nftables` `inet` NAT prerouting hook (step 11).
- **WSL2 host skips:**
  - `tests/test_adblock.sh` skips step 11 with `[SKIP]` when the host kernel lacks `nft_chain_nat` (e.g. WSL2 5.10), even if `nft` CLI is installed.
- **Environment variables:**
  - `ROUTEX_LIB`: path to RouteX ucode library (`tests/test_core_compatibility.sh` auto-detects `<repo>/routex/files/usr/lib/routex` if unset and falls back to `/usr/lib/routex`).
  - `ROUTEX_CORES_DIR`: directory containing core binaries for `tests/test_core_compatibility.sh`.
- **Expected exit codes:**
  - `0`: test suite passed (including environment-guarded `[SKIP]` items on WSL2).
  - `2`: `install.sh` non-interactive Forkop detection without `--migrate-forkop` (refuses to modify system).

- **Manual core setup note:** Package installs and `install.sh` populate `option config_path '/etc/sing-box/config.json'` in `/etc/config/routex`. If testing with a manually replaced `/etc/config/routex` and core binary, ensure `routex.settings.config_path` is set.
- **Runtime UCI state invariant:** During normal service lifecycle, `service/lifecycle.uc` toggles only one service-state marker in `/etc/config/routex`: `routex.settings.shutdown_correctly` (`'0'` while running after `start`, `'1'` after clean `stop`). All other user settings must remain unchanged across `start`, `adblock_boot_sync`, `reload`, `restart`, `stop`, and `reboot`. Byte-for-byte config checks in tests should compare user settings separately from `routex.settings.shutdown_correctly`.
