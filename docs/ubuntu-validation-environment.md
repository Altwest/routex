# Подготовка окружения валидации `Ubuntu-24.04` и проверка RC-архива `3.2.22`

## 1. ОС и архитектура

- **ОС:** `Ubuntu 24.04 LTS` (`noble`, WSL 2)
- **Ядро:** `Linux DESKTOP-5739ESM 5.10.16.3-microsoft-standard-WSL2 #1 SMP x86_64 GNU/Linux`
- **Архитектура:** `amd64` (`x86_64`)
- **Рабочий каталог валидации:** `/opt/routex-3.2.22-validation`

---

## 2. Инструменты (версии и пути)

Дополнительно установлены в `Ubuntu-24.04` в рамках Задачи 1: `nodejs`, `qemu-system-x86`, `qemu-utils`.

| Инструмент | Путь | Версия |
| --- | --- | --- |
| `bash` | `/usr/bin/bash` | `5.2.21(1)-release` |
| `dash` | `/usr/bin/dash` | POSIX `dash` |
| `git` | `/usr/bin/git` | `2.43.0` |
| `make` | `/usr/bin/make` | `GNU Make 4.3` |
| `gcc` | `/usr/bin/gcc` | `13.3.0` |
| `g++` | `/usr/bin/g++` | `13.3.0` |
| `curl` | `/usr/bin/curl` | `8.5.0` |
| `jq` | `/usr/bin/jq` | `1.7` |
| `shellcheck` | `/usr/bin/shellcheck` | `0.9.0` |
| `msgfmt` | `/usr/bin/msgfmt` | `GNU gettext-tools 0.21` |
| `node` | `/usr/bin/node` | `v18.19.1` (установлен в Задаче 1) |
| `npm` | `/mnt/c/Program Files/nodejs/npm` | `11.20.0` (из Windows host PATH; локальный пакет `npm` не требовался для `node`-тестов) |
| `python3` | `/usr/bin/python3` | `3.12.3` |
| `tar` | `/usr/bin/tar` | `GNU tar 1.35` |
| `gzip` | `/usr/bin/gzip` | `1.12` |
| `zstd` | `/usr/bin/zstd` | `1.5.5` |
| `sing-box` | `/root/.local/bin/sing-box` | `1.15.0-beta.4` |
| `qemu-system-x86_64` | `/usr/bin/qemu-system-x86_64` | `8.2.2` (установлен в Задаче 1) |
| `ssh` / `scp` | `/usr/bin/ssh`, `/usr/bin/scp` | `OpenSSH_9.6p1` |

---

## 3. Состояние OpenWrt SDK и rootfs

| Компонент | Путь | Размер | Статус |
| --- | --- | ---: | :---: |
| OpenWrt SDK `24.10.6` (`ipk`) | `/root/.cache/routex/openwrt-sdk/extracted/ipk` | `1.4G` | **FOUND** |
| OpenWrt SDK `25.12.3` (`apk`) | `/root/.cache/routex/openwrt-sdk/extracted/apk` | `1.4G` | **FOUND** |
| OpenWrt rootfs `24.10.6` (`x86/64`, `r29141-81be8a8869`) | `/root/.cache/routex/openwrt-24.10.6-rootfs` | `84M` | **FOUND** |

---

## 4. Проверка и распаковка RC-архива `3.2.22`

- **Исходный архив:** `/mnt/c/Users/ПК/.t3/artifacts/routex-3.2.22-rc/routex-3.2.22-rc.tar.gz`
- **Фактический SHA-256:** `de97efe5e001bc4dd3e2a1702d95959eb93337a40b191e899557ea49d42a3b60`
- **Эталонный SHA-256:** `de97efe5e001bc4dd3e2a1702d95959eb93337a40b191e899557ea49d42a3b60`
- **Сверка SHA-256:** **PASS**

### Проверка содержимого (`tar -tzf`) и сканирование
- Всего записей: `352`
- `.git`: `0` (**PASS**)
- Временные файлы (`uc.out`, `*.tmp`, `*.bak`, `*.swp`): `0` (**PASS**)
- Исходники (`routex-3.2.22-rc/source/routex/`): `209` файлов (**PASS**)
- Тесты (`routex-3.2.22-rc/source/tests/`): `14` файлов (**PASS**)
- Документация (`routex-3.2.22-rc/source/docs/`): `17` файлов (**PASS**)
- Release metadata (`routex-3.2.22-rc/release-metadata/`): `4` файла (**PASS**)
- Сканирование распакованного содержимого на секреты/приватные ключи: **PASS** (`0` совпадений)

### Путь распаковки
```text
/opt/routex-3.2.22-validation/source/routex-3.2.22-rc
```
Структура: `source/`, `release-metadata/`, `virtual-openwrt/`.

---

## 5. Соблюдение ограничений

- Тесты проекта, сборка пакетов, QEMU и установка RouteX на виртуальный OpenWrt **не выполнялись**.
- `routex-test`, `routex-openwrt` и `Ubuntu-24.04-backup.tar` **не изменялись**.
- `rm -rf`, `git commit`, `git tag`, `git push` и GitHub Release **не выполнялись**.
