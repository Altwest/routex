# Сохранение нового локального Release Candidate после глубокого аудита (Задача 9)

**Дата сохранения:** `2026-12-21 16:02 +04:00`  
**Дата последней проверки архива:** `2026-12-21 16:08 +04:00`  
**Версия:** `3.2.22` (после закрытия всех 10 ошибок глубокого аудита **B-01–B-10**)  
**Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1`  
**Источник финальных пакетов:** `/opt/routex-3.2.22-deep-audit/build-final/src/dist/release/`

---

## 1. Параметры сохранённого архива

- **Путь к архиву:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-deep-audit.tar.gz`
- **Файл контрольной суммы:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-deep-audit-SHA256.txt`
- **Копия отчёта сохранности рядом с архивом:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\deep-audit-rc-preservation.md`
- **Размер архива:** `3 580 581` байт (~`3.41 MiB`)
- **SHA-256 архива (проверено `Get-FileHash` и `sha256sum`):** `5e0897c370f0b66c67cb9a5aa37624fe4d4a1c76ac35fcb257be029e09010ec5` (**MATCH**)
- **Проверка `tar -tf`:** `337` записей (`GIT_ENTRIES=0`, `TMP_CACHE_ENTRIES=0`, `0` секретов, `0` mock-файлов в production, `0` пользовательских данных)

---

## 2. Сохранность старых RC-архивов и окружений

- `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc.tar.gz` (`3 589 814` байт) — сохранён без изменений
- `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-task7.tar.gz` (`5 653 831` байт) — сохранён без изменений
- `C:\Users\ПК\Desktop\Ubuntu-24.04-backup.tar` — сохранён без изменений
- `Ubuntu-24.04`, `routex-test`, `routex-openwrt` и QEMU-диски — не изменялись

---

## 3. Список проверенного содержимого архива (`337` записей)

- **`routex-3.2.22-rc-deep-audit/packages/` (`8/8 SHA256SUMS OK`, `IPK_PAYLOAD_CLEAN=PASS`, `APK_ROUTEX_RUSERS=PASS`):**
  - `routex_3.2.22.ipk` (`650 135` Б, `SHA-256: 56d84310e5b70c0fb6042140cb5ce682fb9c138b0ca4b9365ca9352244b50f8c`)
  - `routex_3.2.22.apk` (`650 885` Б, `SHA-256: 98f7c20ce413924338d87e50e8bb32823611adce96bb5ac6c1b88940c744d215`)
  - `luci-app-routex_3.2.22.ipk` (`337 668` Б, `SHA-256: 4fc28db35f2f8a6088b62fe36984a1bd31610fd6d6d31c3a6ed2553480569577`)
  - `luci-app-routex_3.2.22.apk` (`335 161` Б, `SHA-256: 6e84faf8e6ce40b40f38b3f111ab59595a1f030bc2c465113907d0aecb9f229a`)
  - `luci-i18n-routex-ru_3.2.22.ipk` (`43 003` Б, `SHA-256: e4df2d56b50cb2de17b2c98f9bd166cbe6022574c9f2f0d35b804de9c9e8e518`)
  - `luci-i18n-routex-ru_3.2.22.apk` (`41 272` Б, `SHA-256: 1b7fb6544559119c15ed76ab2e46ec37312e2467aaf274f628e300e0605db0e4`)
  - `install.sh` (`220 132` Б, `SHA-256: 2025613cb9f64966fbc67f1e49e4253da6194aae009722bd09edbfd81398d1b2`)
  - `release.json` (`147` Б, `SHA-256: 78501151293888040746dbfaa9009545d15f7e93c37de0909a76f1e14bc46d63`)
  - `SHA256SUMS`
- **`routex-3.2.22-rc-deep-audit/source/`:** чистые исходники `routex/`, `luci-app-routex/`, `scripts/`, `build.sh`, `install.sh`, `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `.github/workflows/ci.yml`
- **`routex-3.2.22-rc-deep-audit/tests/`:** все проектные тесты и регрессионные наборы B-01–B-10 (`test_b01_b02_regressions.sh`, `test_b03_b04_b05_regressions.sh`, `test_b06_b07_b08_regressions.sh`, `test_b09_b10_regressions.sh`)
- **`routex-3.2.22-rc-deep-audit/docs/`:** полный комплект документации и отчётов глубокого аудита (`deep-audit-baseline.md`, `deep-audit-compatibility-baseline.md`, `deep-audit-backend-findings.md`, `deep-audit-fixes-b01-b02.md`, `deep-audit-fixes-b03-b04-b05.md`, `deep-audit-fixes-b06-b07-b08.md`, `deep-audit-fixes-b09-b10.md`, `deep-audit-final-report.md`, `deep-audit-regression-summary.md`)

---

## 4. Подтверждение отсутствия публикации

- Исходный код после финальной валидации **не изменялся**.
- `git commit`, `git tag`, `git push`, GitHub Release, публикация файлов и установка на пользовательский роутер **не выполнялись**.
- Архив оставлен исключительно локально в ожидании отдельного решения о размещении или выпуске.

---

## 5. Команды проверки архива (PowerShell)

```powershell
Get-FileHash "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-deep-audit.tar.gz" -Algorithm SHA256
Get-Content "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-deep-audit-SHA256.txt"
tar -tf "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc-deep-audit.tar.gz"
```
