# RouteX 3.2.22 — Обновлённый локальный Release Candidate (Задача 7)

## 1. Основные сведения

- **Дата сборки и сохранения:** `2026-12-20 23:28 +04:00`
- **Версия Release Candidate:** `3.2.22` (включая исправление APK packaging из Задачи 6: `/lib/apk/packages/routex.rusers` + идемпотентный fallback создания `routexbyedpi`)
- **Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1` (ветка `master`, локальные изменения Задач 1–7)
- **OpenWrt SDK 24.10.6 (IPK):** `openwrt-sdk-24.10.6-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst`
- **OpenWrt SDK 25.12.3 (APK):** `openwrt-sdk-25.12.3-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst`
- **Новый архив:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7.tar.gz`
- **Файл контрольной суммы:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7-SHA256.txt`
- **Размер архива:** `5 653 831` байт (~`5.39 MiB`, `348` записей, `0` записей `.git`)
- **SHA-256 архива:** `dcd4e317cbc0af047a3f658885317d540a0c270a516f6af4bb41b4d6ef75114a`
- **Старый архив (`routex-3.2.22-rc.tar.gz`):** сохранён без изменений.

---

## 2. Собранные пакеты `3.2.22` (включены в `packages/` внутри архива)

Все 8 файлов прошли `sha256sum -c SHA256SUMS` (**8/8 OK**):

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

## 3. Результаты аудита пакетов и второй сборки

- **IPK metadata (`IPK_METADATA_AND_FALLBACK=PASS`):**
  - `Version: 3.2.22`, `Require-User: routexbyedpi:routexbyedpi`, `conffiles` (`/etc/config/routex`), `prerm`, LuCI ACL (`/usr/share/rpcd/acl.d/luci-app-routex.json`), локализация (`/usr/lib/lua/luci/i18n/routex.ru.lmo`).
  - В `postinst` подтверждено наличие `group_add_next "routexbyedpi"` и `user_add "routexbyedpi"`.
- **APK metadata (`APK_HAS_ROUTEX_RUSERS=PASS`, `APK_POST_INSTALL_AND_UPGRADE_FALLBACK=PASS`):**
  - Через `apk adbdump` подтверждено наличие `/lib/apk/packages/routex.rusers` в `routex_3.2.22.apk`.
  - В обоих скриптах (`post-install` и `post-upgrade`) подтверждено наличие `add_group_and_user` и идемпотентного fallback (`group_add_next`, `user_add`).
- **Чистота production-пакетов (`PAYLOAD_CLEAN_SCAN=PASS`):** 0 тестов, 0 mock-файлов, 0 локальных путей Windows/WSL, 0 секретов, 0 временных файлов.
- **Вторая сборка (`task7-rebuild`):**
  - `install.sh` и `release.json` — **побайтово идентичны** (`INSTALL_SH_IDENTICAL=PASS`, `RELEASE_JSON_IDENTICAL=PASS`).
  - Распакованные `data/` и `control/` всех трёх IPK (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`) — **побайтово идентичны** (`diff -rq`: `0` отличий, `REBUILD_IDENTICAL=PASS`).

---

## 4. Команды проверки архива (PowerShell)

```powershell
Get-FileHash "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7.tar.gz" -Algorithm SHA256
Get-Content "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7-SHA256.txt"
tar -tf "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7.tar.gz"
```

---

## 5. Подтверждение отсутствия публикации

- `git commit`, `git tag`, `git push` и GitHub Release **не выполнялись**.
- Старый архив `routex-3.2.22-rc.tar.gz`, `Ubuntu-24.04-backup.tar`, `routex-test`, `routex-openwrt` и пользовательский роутер **не изменялись**.
