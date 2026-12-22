# Аудит зависимостей пакетов, `postinst`/uninstall, `init.d` и CI (RouteX)

Дата: 2026-12-20

---

## 1. Полный аудит зависимостей (`routex/Makefile` и `luci-app-routex/Makefile`)

### 1.1. Backend (`routex/Makefile`)

`DEPENDS:=+libc +ca-bundle +kmod-inet-diag +kmod-netlink-diag +kmod-tun +curl +ucode +ucode-mod-fs +ucode-mod-uci +kmod-nft-tproxy +coreutils-base64 +bind-dig +nftables +kmod-nft-nat +ip-full`  
`USERID:=routexbyedpi:routexbyedpi`

| Зависимость | Когда нужна | В `DEPENDS` | IPK (24.10) | APK (25.12) | Примечание |
| --- | --- | :---: | :---: | :---: | --- |
| `libc` | runtime | Да | Да | Да | Базовая C-библиотека |
| `ca-bundle` | runtime | Да | Да | Да | TLS CA для `curl` / подписок / rule-sets |
| `curl` | runtime | Да | Да | Да | Загрузка подписок, списков и обновлений |
| `ucode` | runtime | Да | Да | Да | Основной интерпретатор backend RouteX |
| `ucode-mod-fs` | runtime | Да | Да | Да | Файловый I/O, `popen`, атомарный `rename` |
| `ucode-mod-uci` | runtime | Да | Да | Да | Чтение/запись `/etc/config/routex` |
| `nftables` | runtime | Да | Да | Да | Таблица `RouteXTable`, `nft -f -` streaming |
| `kmod-nft-tproxy` | runtime | Да | Да | Да | TProxy перехват трафика |
| `kmod-nft-nat` | runtime | Да | Да | Да | NAT / DNS redirect |
| `kmod-inet-diag` | runtime | Да | Да | Да | Диагностика сокетов |
| `kmod-netlink-diag` | runtime | Да | Да | Да | Netlink-диагностика |
| `kmod-tun` | runtime | Да | Да | Да | TUN-интерфейсы (WireGuard/VPN/sing-box) |
| `bind-dig` | runtime | Да | Да | Да | DNS-диагностика и проверка dnsmasq/FakeIP |
| `coreutils-base64` | runtime | Да | Да | Да | Декодирование подписок (`>= 9.7`) |
| `ip-full` | runtime | Да | Да | Да | Policy routing (`ip rule` / `ip route`) |
| BusyBox (`sh`, `awk`, `sed`, `grep`, `tr`, `mktemp`, `sha256sum`) | runtime | base-system | Да | Да | Входит в базовый образ OpenWrt; `nft/stream_load.sh` использует только POSIX `sh` и BusyBox `awk` |
| `sing-box` | runtime (выбираемое ядро) | Нет (намеренно) | Да | Да | RouteX поддерживает взаимозаменяемые ядра (`sing-box` stable/tiny/extended/extended-compressed и `tachyon-core`); жёсткий `+sing-box` сломал бы альтернативные ядра |
| `jq` | **только build/CI** | Нет (не нужен в runtime) | — | — | В отличие от Netshift, backend RouteX работает на нативном `ucode` `json()` и BusyBox `awk` без зависимости от `jq` на роутере |

### 1.2. Frontend (`luci-app-routex/Makefile`)

`LUCI_DEPENDS:=+luci-base +routex`, `LUCI_PKGARCH:=all`, `LUCI_LANGUAGES:=en ru`.

### 1.3. Различия IPK (OpenWrt 24.10) и APK (OpenWrt 25.12)

- **IPK (`opkg`, SDK 24.10.6)**: пакеты `routex_<v>.ipk`, `luci-app-routex_<v>.ipk`, `luci-i18n-routex-ru_<v>.ipk`; conffiles защищены `Package/routex/conffiles` (`/etc/config/routex`, при отличии новый шаблон кладётся в `/etc/config/routex-opkg`).
- **APK (`apk`, SDK 25.12.3)**: пакеты `routex_<v>.apk`, `luci-app-routex_<v>.apk`, `luci-i18n-routex-ru_<v>.apk`; собираются из тех же `Makefile` через `build.sh` и используют те же имена пакетов `DEPENDS` и `CONFLICTS`.

---

## 2. Результаты проверок `postinst`, зависимостей, `init.d`, upgrade/downgrade/uninstall

Проверено в изолированной копии OpenWrt 24.10.6 rootfs:
- **Отказ без `--force-depends` при отсутствии зависимостей**: `opkg install routex_3.2.22.ipk` завершился с ошибкой (подтверждено, что `DEPENDS` реально проверяются) — **PASS**.
- **Установка без `--force-depends`** (при удовлетворённых зависимостях в opkg DB): установлены `routex 3.2.22`, `luci-app-routex 3.2.22`, `luci-i18n-routex-ru 3.2.22` — **PASS**.
- **`postinst` и пользователь/группа**: созданы `routexbyedpi:routexbyedpi` в `/etc/passwd` и `/etc/group`, выполнена `migration.uc migrate` (`rc=0`) — **PASS**.
- **Отсутствие Windows / host PATH**: `grep` по `/usr/lib/routex`, `/usr/bin/routex*`, `/etc/init.d/routex`, `/www/luci-static/resources/view/routex` не обнаружил утечек — **PASS**.
- **Init script (`/etc/init.d/routex`)**: `enable` (создаёт `/etc/rc.d/S99routex`), `enabled` (`rc=0`), `disable` (удаляет symlink, `enabled` -> non-zero) — **PASS**.
- **Reinstall (`3.2.22`)**: пользовательский `custom_rulesets` URL в `/etc/config/routex` сохранён — **PASS**.
- **Downgrade (`3.2.22 -> 3.2.16`)**: `opkg --force-downgrade` удалил новые файлы (`stream_load.sh`, `custom_rulesets.uc`) и сохранил `/etc/config/routex` — **PASS**.
- **Upgrade (`3.2.16 -> 3.2.22`)**: обновил все 3 пакета, сохранил `/etc/config/routex` и custom URLs, прогнал `migration.uc` и `validator.uc` — **PASS**.
- **Uninstall (`opkg remove`)**: удалил файлы пакетов и сохранил изменённый conffile `/etc/config/routex` — **PASS**.

---

## 3. Обновлённые CI jobs (`.github/workflows/ci.yml`)

1. **`lint-and-validate`**:
   - `shellcheck -s dash` (включая `nft/stream_load.sh`, `tests/test_nft_streaming.sh`, `tests/test_rulesets_end_to_end.sh`)
   - `node --check` по всем `luci-app-routex/**/*.js`
   - `node scripts/build-luci-main.mjs --check` и `node tests/test_luci_legiz.mjs`
   - `jq empty`, `msgfmt -c`, `tests/test_install.sh`, `tests/test_forkop_install.sh`, `tests/test_acl.sh`, `tests/test_nft_streaming.sh`
2. **`openwrt-runtime-smoke` (OpenWrt 24.10 & 25.12 containers)**:
   - `tests/test_openwrt_runtime.sh`
   - `tests/test_rulesets_end_to_end.sh`
   - `tests/test_forkop_migration.sh`
   - `tests/test_adblock.sh`
   - `tests/test_install.sh`
3. **`package-install-and-procd-smoke`** *(новый job)*:
   - сборка IPK + APK через `./build.sh 3.2.22` и `sha256sum -c SHA256SUMS`;
   - загрузка реального `sing-box` (>= 1.14) и проверка `sing-box check -c` на конфиге, сгенерированном внутри установленного OpenWrt-контейнера;
   - строгая проверка отказа `opkg` без зависимостей + установка без `--force-depends` через `opkg update`;
   - проверка `postinst` (`routexbyedpi`), `/etc/init.d/routex enable/enabled/disable`, `migration.uc`, `validator.uc`;
   - проверка потоковой загрузки `nft/stream_load.sh` на реальном kernel `nft` и чистого удаления таблицы без orphan-правил;
   - проверка `opkg remove` и сохранения `/etc/config/routex`.

---

## 4. Ограничения локального rootfs и инструкции для воспроизведения

- В локальном минимальном OpenWrt 24.10.6 rootfs под WSL2 отсутствуют `procd`/`ubusd` и kernel-модуль `nft_tables`; полный `start`/`stop`/`restart` под `procd` и живой kernel `nft` выполняются в CI job `package-install-and-procd-smoke` (`ubuntu-24.04` + privileged OpenWrt container) либо на целевом OpenWrt-роутере.
- Воспроизведение локальных проверок:
  ```sh
  shellcheck -s dash install.sh routex/files/usr/lib/routex/service/procd-stop.sh routex/files/usr/lib/routex/nft/stream_load.sh tests/*.sh
  node scripts/build-luci-main.mjs --check
  node tests/test_luci_legiz.mjs
  msgfmt -c -o /dev/null luci-app-routex/po/ru/routex.po
  dash tests/test_acl.sh && dash tests/test_nft_streaming.sh
  ./build.sh 3.2.22 dist/release
  ```
