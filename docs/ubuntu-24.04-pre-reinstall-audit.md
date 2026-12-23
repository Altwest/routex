# Аудит `Ubuntu-24.04` перед переустановкой (Этапы 3–5)

## 1. Состояние WSL до переустановки

- `wsl --list --verbose`:
  - `Ubuntu-24.04` — `Stopped` (WSL 2, дистрибутив по умолчанию)
  - `<test-stand>` — `Running` (WSL 2, новый изолированный стенд OpenWrt 24.10.6 + RouteX 3.2.22)
  - `<test-env>` — `Running` (WSL 2, не изменялся)
- `wsl --status`: версия по умолчанию `2`, версия ядра `5.10.16`.
- `wsl -d Ubuntu-24.04 -- pwd`: завершилась с кодом `1` (дистрибутив не стартует, так как в корневом разделе отсутствуют системные каталоги `/etc` и `/lib`).
- Никаких изменений или удалений внутри `Ubuntu-24.04` во время аудита не выполнялось.

---

## 2. Резервная копия (Этап 4)

Выполнен экспорт:
```powershell
wsl --export Ubuntu-24.04 "<local-backup-archive>"
```

### Результаты проверки архива
- **Путь к архиву (вне WSL):** `<local-backup-archive>`
- **Размер архива:** `6 727 444 480` байт (~`6.27 GiB`, больше нуля)
- **SHA-256:** `1cde59866e17877383bf282e3fda71555f0eb5dab83e9c3b2abcf5a0654a2a14`
- **Файл контрольной суммы:** `<local-backup-sha256>`
- **Читаемость (`tar -tf`):** **PASS** (`169 534` записей прочитано без ошибок)

---

## 3. Инвентаризация важных данных в `Ubuntu-24.04-backup.tar`

### Верхнеуровневые каталоги
`bin`, `dev`, `init`, `mnt`, `opt`, `proc`, `root`, `run`, `sbin`, `snap`, `srv`, `sys`, `tmp`, `usr`, `var`, `work` (каталоги `/etc`, `/home`, `/lib` отсутствуют — причина невозможности запуска `Ubuntu-24.04`).

### Найденные важные данные (все сохранены в `Ubuntu-24.04-backup.tar`)

| Категория | Найденные пути в архиве | Комментарий |
| --- | --- | --- |
| **QEMU OpenWrt VM и SSH-ключи VM** | `./root/openwrt-vm-test/` (`openwrt-24.10.6-base.qcow2`, `openwrt-24.10.6-snap.qcow2`, `openwrt-24.10.6-x86-64-generic-ext4-combined.img.gz`, `<vm-ssh-key>`, `<vm-ssh-key>.pub`, `console.log`) | Сохранены в backup; при необходимости легко восстанавливаются после переустановки |
| **SSH / GPG / shell-профили** | `./root/.ssh/`, `./root/.gnupg/trustdb.gpg`, `./root/.bash_history`, `./root/.bashrc`, `./root/.profile` | Пользовательские файлы `/home/*` отсутствуют; все профили находились в `/root` |
| **Кэши сборки и OpenWrt SDK** | `./root/.cache/routex/` (`openwrt-sdk`, `openwrt-24.10.6-rootfs`, `cores-matrix`) | Можно восстановить из backup или пересобрать в чистом Ubuntu-24.04 |
| **Локальные инструменты** | `./root/.local/` (включая `sing-box 1.15.0-beta.4`) | Сохранено в backup |
| **Исходники проектов** | Основные исходники RouteX находятся на Windows-хосте (`<repo-root>`) и не затронуты | Внутри WSL-образа исходники RouteX не хранились |
| **Секреты / облачные токены** | `.netrc`, `.git-credentials`, `.kube/`, `.aws/`, `.config/gh/`, `.npmrc`, `.pypirc` — **не обнаружены** (кроме `<vm-ssh-key>` в `./root/openwrt-vm-test/`) | Ключи VM сохранены в backup |

---

## 4. Статус перед Этапом 6 (ОСТАНОВКА)

- Новый стенд `<test-stand>` полностью проверен и работает (`docs/routex-openwrt-stand-audit.md`).
- Резервная копия `<local-backup-archive>` создана и верифицирована (`SHA-256` и `tar -tf`).
- Команда `wsl --unregister Ubuntu-24.04` **НЕ выполнялась**. Ожидается отдельное ручное подтверждение владельца на переход к Этапу 6.
