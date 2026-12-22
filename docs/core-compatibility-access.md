# Ручной доступ к виртуальной OpenWrt 24.10.6 (`routex-openwrt`)

Документ описывает новый изолированный WSL2-дистрибутив **`routex-openwrt`** (официальный **OpenWrt `24.10.6` `x86_64`**), в котором установлены **RouteX `3.2.22`**, все 5 проверенных ядер и локальный веб-интерфейс **LuCI** (только на `127.0.0.1:8088`).

> [!IMPORTANT]
> - Прежний WSL-дистрибутив `Ubuntu-24.04` **не изменялся и не удалялся**.
> - Пользовательский роутер не подключался и не затрагивался.
> - Веб-интерфейс привязан **строго к `127.0.0.1:8088`** (доступ из интернета и LAN закрыт).
> - Все рабочие файлы, ядра, логи и конфиги находятся строго внутри **`/opt/routex-openwrt`**.

---

## 1. Вход, запуск веб-интерфейса и остановка

### Вход в виртуальную OpenWrt (PowerShell)
```powershell
wsl -d routex-openwrt
```

### Запуск локального веб-интерфейса LuCI (внутри открытой сессии `wsl -d routex-openwrt`)
```sh
sh /opt/routex-openwrt/web-local.sh start
sh /opt/routex-openwrt/web-local.sh status
```
*(Держите сессию `wsl -d routex-openwrt` открытой во время работы в браузере, чтобы WSL не останавливал фоновые процессы `ubusd`/`rpcd`/`uhttpd`.)*

- **Адрес и порт:** `http://127.0.0.1:8088/cgi-bin/luci`
- **Тестовый логин:** `root`
- **Тестовый пароль:** `routex-test`
- **Остановка веб-сервера внутри WSL:** `sh /opt/routex-openwrt/web-local.sh stop`

### Остановка виртуального окружения (PowerShell)
```powershell
wsl --terminate routex-openwrt
```

---

## 2. Основные пути внутри `routex-openwrt`

| Назначение | Путь внутри `routex-openwrt` |
| --- | --- |
| Установленный RouteX `3.2.22` | `/usr/lib/routex/`, `/usr/bin/routex`, `/usr/bin/routex-config`, `/usr/bin/routex-read`, `/etc/init.d/routex` |
| Конфигурация UCI | `/etc/config/routex` |
| LuCI-ассеты, ACL и меню | `/www/luci-static/resources/view/routex/`, `/usr/share/rpcd/acl.d/`, `/usr/share/luci/menu.d/` |
| Логи проверок и веб-сервера | `/opt/routex-openwrt/runs/<core>/logs/` и `/opt/routex-openwrt/logs/uhttpd.log` |
| Сгенерированные конфигурации `sing-box` | `/opt/routex-openwrt/runs/<core>/configs/` (`01_standard.json` .. `10_xhttp.json`) |
| Кэш custom rule-set | `/opt/routex-openwrt/runs/<core>/cache/` |
| Сводная матрица и `SHA256SUMS` | `/opt/routex-openwrt/runs/matrix.tsv`, `/opt/routex-openwrt/runs/SHA256SUMS` |
| Установленные ядра и `SHA256SUMS` | `/opt/routex-openwrt/cores/` и `/opt/routex-openwrt/cores/SHA256SUMS` |

---

## 3. Установленные ядра

В `/usr/bin/` доступны `/usr/bin/sing-box` (`1.14.10-extended-2.7.6`) и `/usr/bin/tachyon-core` (`0.7.7`). Все 5 проверенных ядер хранятся в `/opt/routex-openwrt/cores/`:

| Ядро | Путь | Версия | SHA-256 бинарника |
| --- | --- | --- | --- |
| `sing-box stable` | `/opt/routex-openwrt/cores/stable/sing-box` | `1.12.22` | `1a82457c6185bc544782cad0456b4e1eedabe211094efe42668e7af570c8ad8e` |
| `sing-box tiny` | `/opt/routex-openwrt/cores/tiny/sing-box` | `1.12.22` | `367b2879dd9cbadb2c6a0f93c1daa27de9ea5df517d1310077fe0752d3b11835` |
| `sing-box extended` | `/opt/routex-openwrt/cores/extended/sing-box` | `1.14.10-extended-2.7.6` | `b118ea7955cb548dd3002464f18d7c3db1d031e30e108bbb84863678ae9ee04f` |
| `sing-box extended-compressed` | `/opt/routex-openwrt/cores/extended-compressed/sing-box` | `1.14.10-extended-2.7.6` | `3c50e101c00a75b1ab321342b97bc3091ad6c0d0009388561b8543a39b65e051` |
| `tachyon-core` | `/opt/routex-openwrt/cores/tachyon-core/tachyon-core` | `0.7.7` | `ccc7988423f9b309cd96a30817a7f41acea1028616bd83480ed685fbc48db4ab` |

---

## 4. Команды проверки внутри `routex-openwrt`

```sh
/usr/bin/routex show_version
/usr/bin/routex --help
/etc/init.d/routex status
/etc/init.d/routex start
/etc/init.d/routex stop
cat /etc/config/routex
cat /opt/routex-openwrt/runs/matrix.tsv
```

Повторный запуск всех тестов внутри `routex-openwrt`:
```sh
cd /mnt/c/Users/ПК/.t3/projects/routex
sh tests/test_acl.sh
sh tests/test_nft_streaming.sh
ROUTEX_LIB=/usr/lib/routex sh tests/test_rulesets_security.sh
ROUTEX_LIB=/usr/lib/routex sh tests/test_rulesets_end_to_end.sh
ROUTEX_TEST_BASE=/opt/routex-openwrt ROUTEX_LIB=/usr/lib/routex sh tests/test_core_compatibility.sh
```

---

## 5. Безопасная очистка (только внутри `/opt/routex-openwrt/`)

Перед удалением скрипт проверяет `pwd` и `realpath` и разрешает очистку **только** подкаталогов `/opt/routex-openwrt/*`:

```sh
sh /opt/routex-openwrt/clean-local.sh
```

Полное удаление тестового дистрибутива (выполнять только после завершения проверок; `Ubuntu-24.04` не затрагивается):

```powershell
wsl --unregister routex-openwrt
```

---

## 6. Доступ к базовой виртуальной сборке `routex-test`

Помимо `routex-openwrt`, также доступна базовая виртуальная сборка **`routex-test`** (OpenWrt `24.10.6` `x86_64`, рабочий каталог `/opt/routex-test`, те же 5 ядер и RouteX `3.2.22`):

- **Вход:** `wsl -d routex-test`
- **Статус и повторный прогон матрицы:** `wsl -d routex-test -- sh "/mnt/c/Users/ПК/.t3/projects/routex/scripts/reproduce-core-compatibility.sh" status` / `run`
- **Очистка внутри `/opt/routex-test/`:** `wsl -d routex-test -- sh "/mnt/c/Users/ПК/.t3/projects/routex/scripts/reproduce-core-compatibility.sh" clean`
- **Остановка:** `wsl --terminate routex-test`
