# Аудит локальной сборки IPK/APK RouteX 3.2.22 на `Ubuntu-24.04` (Задача 4)

## 1. Команды сборки и версии OpenWrt SDK

- **Каталог исходников (из проверенного RC-архива):** `/opt/routex-3.2.22-validation/source/routex-3.2.22-rc/source`
- **Доустановленная build-зависимость Ubuntu:** `fakeroot` (`1.33-1`)
- **OpenWrt SDK 24.10.6 (IPK):** `openwrt-sdk-24.10.6-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst` (SHA-256: `9e398ea7efc098e4a986f97efff595e32d08c615fe356bcb3d885d7ad3a39ac0`)
- **OpenWrt SDK 25.12.3 (APK):** `openwrt-sdk-25.12.3-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst` (SHA-256: `70fc990b2f9a2705e8bbca610e421a55e789901d4aeba10d9fdd7c89777bf695`)
- **Команды сборки:**
  1. Первая сборка: `bash ./build.sh 3.2.22 /opt/routex-3.2.22-validation/build/first` (артефакты также разложены в `/opt/routex-3.2.22-validation/build/ipk` и `/opt/routex-3.2.22-validation/build/apk`)
  2. Повторная сборка (rebuild): `bash ./build.sh 3.2.22 /opt/routex-3.2.22-validation/build/rebuild`
- **Логи сборки и аудита:** `/opt/routex-3.2.22-validation/logs/build/` (`build_first.log`, `build_rebuild.log`, `first_sha256_verify.log`, `rebuild_sha256_verify.log`, `first_sizes.log`, `artifact_inspection.log`, `sha256_diff.log`)

---

## 2. Список артефактов, размеры и SHA-256 (первая сборка)

Все 8 файлов прошли `sha256sum -c SHA256SUMS` (**8/8 OK**):

| Файл | Размер (байт) | SHA-256 (первая сборка) | SHA-256 (повторная сборка `rebuild`) |
| --- | ---: | --- | --- |
| `routex_3.2.22.ipk` | `648 376` | `4a4429ff24e8a68e26c53dbfdac841b1ed990609447ac8f7b6be925069ef79f1` | `cde04caa7348b441b66cd012c58790f99eb87d37a2c10154b545153e4f1fccee` |
| `routex_3.2.22.apk` | `648 932` | `7cbe46b9c4352d149bf2d8088ee4fdf1f6dd5b6a9358a97dbeaa0d62a245c068` | `a01373a0bd3a5a698d26cb5ae47055c171e626ad7ca8d13085f0c7ce2458c1ec` |
| `luci-app-routex_3.2.22.ipk` | `337 674` | `492a55e9e46803adbb53f3619df59e30f6cfa116ddecd00e0092e98123057d51` | `1999cfcac144bb303ade7a5ede5ab8d7aa25004de56f3d898d75493848a75d06` |
| `luci-app-routex_3.2.22.apk` | `335 162` | `3bdccd618027b1f83c0a99a42a1c11f40e1d190fa5c5cbdec195fae01feb620b` | `a8da1a053fbf74694e7eb3b7173a90041a306941a04b176c590ae126092cb3ca` |
| `luci-i18n-routex-ru_3.2.22.ipk` | `43 000` | `318a464127b1518c3d9ea13099ebb2bf1a8e014d686d4a5ec80d77bad4cb1080` | `8514ae8da8b223eeeb3039f1803a4cc083ba4c685b127d51ff7b6478224dd810` |
| `luci-i18n-routex-ru_3.2.22.apk` | `41 270` | `a3d07eae4c8edfca48a4df03ae9ad1c32242b471f5dca990e2a8370c719d75f8` | `265217b64c353ce075471744e4a6b69ac91bd54d8e4bbf90ff6ccb5ab4ef5e96` |
| `install.sh` | `220 132` | `2025613cb9f64966fbc67f1e49e4253da6194aae009722bd09edbfd81398d1b2` | **идентичен** (`2025613cb9...`) |
| `release.json` | `147` | `78501151293888040746dbfaa9009545d15f7e93c37de0909a76f1e14bc46d63` | **идентичен** (`7850115129...`) |

---

## 3. Результаты проверки содержимого пакетов

- **Формат архивов:** все 3 IPK имеют корректную структуру (`./debian-binary`, `./data.tar.gz`, `./control.tar.gz`); все 3 APK имеют корректный OpenWrt 25.12 APK v3 формат.
- **Версии:** `Version: 3.2.22` во всех `control`-файлах, `c.ROUTEX_VERSION = env("ROUTEX_VERSION", "3.2.22")` в `core/constants.uc`, `ns="3.2.22"` в `main.js`, `"version": "3.2.22"` в `release.json` (**PASS**).
- **Зависимости (`Depends`):**
  - `routex`: `libc, ca-bundle, kmod-inet-diag, kmod-netlink-diag, kmod-tun, curl, ucode, ucode-mod-fs, ucode-mod-uci, kmod-nft-tproxy, coreutils-base64, bind-dig, nftables, kmod-nft-nat, ip-full`
  - `luci-app-routex`: `libc, luci-base, routex`
  - `luci-i18n-routex-ru`: `libc, luci-app-routex`
- **Скрипты пакета и `conffiles`:** `postinst` и `prerm` присутствуют во всех 3 IPK; `conffiles` в `routex` содержит `/etc/config/routex`.
- **Права доступа:** `/usr/bin/routex` (`0755`), `/etc/init.d/routex` (`0755`), LuCI assets (`main.js`, `section.js`) и ACL (`luci-app-routex.json`) на месте.
- **Чистота пакетов:** `NO_TEST_OR_MOCK_FILES=PASS` (`0` тестовых/mock-файлов), `NO_HOST_PATHS_OR_SECRETS=PASS` (`0` локальных путей Windows/WSL и секретов).

---

## 4. Результаты повторной сборки (`rebuild`)

- `install.sh`: **побайтово идентичен** (`INSTALL_SH_IDENTICAL=PASS`).
- `release.json`: **побайтово идентичен** (`RELEASE_JSON_IDENTICAL=PASS`).
- Распакованное содержимое `data/` всех трёх IPK (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`): **побайтово идентично** (`diff -rq` — `0` отличий, `PAYLOAD_IDENTICAL=PASS`).
- **Причина отличия SHA-256 сжатых `.ipk`/`.apk`:** OpenWrt SDK включает текущий timestamp сборки (`mtime` файлов в tar/gzip/apk-v3) при отсутствии фиксированного `SOURCE_DATE_EPOCH`.

---

## 5. Найденные проблемы / заметки

- При первом запуске на свежей `Ubuntu-24.04` потребовалась установка пакета `fakeroot` (установлен локально в Ubuntu).
- `routex/files/usr/lib/routex/nft/stream_load.sh` упаковывается с правами `0644` (корректно выполняется через `sh /usr/lib/routex/nft/stream_load.sh`; на работоспособность не влияет).
- Блокирующих проблем не обнаружено. Ограничения соблюдены (QEMU, установка, изменения кода/окружений/git не выполнялись).
