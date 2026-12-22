# RouteX 3.2.22 — Локальное сохранение Release Candidate

## 1. Основные сведения

- **Дата сохранения:** `2026-12-20 21:50 +04:00`
- **Версия Release Candidate:** `3.2.22`
- **Базовый commit (`HEAD`):** `ca4fc61fabd880e13e701dd0a3e24926ce556ea1` (ветка `master`)
- **Путь хранения архива:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc.tar.gz`
- **Файл контрольной суммы рядом с архивом:** `C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\SHA256SUMS`
- **Размер архива:** `3 589 814` байт (~3.42 MiB)
- **SHA-256 архива:** `de97efe5e001bc4dd3e2a1702d95959eb93337a40b191e899557ea49d42a3b60`
- **Количество записей в архиве (`tar -tf`):** `352` (`0` записей `.git`)

---

## 2. Список сохранённых артефактов в архиве

1. **`routex-3.2.22-rc/source/`** — полный чистый срез исходников и документации (без `.git` и `dist/`):
   - `routex/` — backend RouteX `3.2.22` (включая встроенные списки Legiz, переключение региональных списков, `routing/custom_rulesets.uc`, `nft/stream_load.sh`, `Makefile`)
   - `luci-app-routex/` — веб-интерфейс LuCI, пересобранный `main.js`, `section.js`, перевод `po/ru/routex.po`, ACL, menu.d, `Makefile`
   - `scripts/` — `build-luci-main.mjs`, `reproduce-core-compatibility.sh`
   - `tests/` — все shell/ucode/LuCI/security/nft/E2E/core-compatibility тесты
   - `docs/` — все отчёты аудита Задач 1–12 (`netshift-rulesets-audit.md`, `nft-streaming-load-audit.md`, `rulesets-end-to-end-audit.md`, `real-singbox-package-install-audit.md`, `package-dependencies-ci-audit.md`, `security-rulesets-audit.md`, `release-readiness-audit.md`, `core-compatibility-audit.md`, `core-compatibility-access.md`, `release-3.2.22-checklist.md`)
   - `.github/`, `assets/`, `install.sh`, `build.sh`, `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `LICENSE`, `.gitignore`, `.gitattributes`
2. **`routex-3.2.22-rc/release-metadata/`**:
   - `install.sh` (`3.2.22`)
   - `release.json` (`version: "3.2.22"`, `tag: "3.2.22"`)
   - `SHA256SUMS` — зафиксированные контрольные суммы собранных в Задаче 10 пакетов `routex_3.2.22.{ipk,apk}`, `luci-app-routex_3.2.22.{ipk,apk}`, `luci-i18n-routex-ru_3.2.22.{ipk,apk}`, `install.sh` и `release.json` *(бинарные `.ipk`/`.apk` пересобираются командой `./build.sh 3.2.22` в Linux/OpenWrt SDK или CI, так как прежний кэш SDK находился в `Ubuntu-24.04`, который не затрагивался)*
3. **`routex-3.2.22-rc/virtual-openwrt/`** — снимок изолированной виртуальной OpenWrt `routex-test` (без секретов и бинарников):
   - `etc-config-routex` (`/etc/config/routex`)
   - `matrix.tsv` (матрица совместимости 5 ядер)
   - `cores-SHA256SUMS`, `runs-SHA256SUMS`
   - `capabilities/*-capabilities.json` (все 5 ядер)
   - `configs/*-06_full_ipv6_leaks.json` (сгенерированные конфиги всех 5 ядер)

### Исключено из архива
- `.git` (проверено: `0` записей)
- временные файлы, `dist/` (старые релизы), логи с секретами, пароли/токены
- локальные пути, не относящиеся к проекту
- содержимое `Ubuntu-24.04`

---

## 3. Команды проверки архива (PowerShell)

```powershell
# Проверка SHA-256 контрольной суммы
Get-FileHash "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc.tar.gz" -Algorithm SHA256

# Сравнение с эталонным SHA256
Get-Content "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\SHA256SUMS"

# Просмотр содержимого архива
tar -tf "C:\Users\ПК\.t3\artifacts\routex-3.2.22-rc\routex-3.2.22-rc.tar.gz"
```

Ожидаемый SHA-256:
```text
de97efe5e001bc4dd3e2a1702d95959eb93337a40b191e899557ea49d42a3b60
```

---

## 4. Подтверждение отсутствия публикации

- `git commit` **не выполнялся**.
- `git tag` **не создавался**.
- `git push` **не выполнялся**.
- GitHub Release **не создавался**.
- Установка на пользовательский роутер **не выполнялась**.
- Дистрибутив `Ubuntu-24.04` **не изменялся**.
- Исходники RouteX и LuCI **не изменялись**.
