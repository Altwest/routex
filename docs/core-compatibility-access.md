# Ручной доступ к виртуальной OpenWrt 24.10.6 (`<test-stand>`)

Документ описывает новый изолированный WSL2-дистрибутив **`<test-stand>`** (официальный **OpenWrt `24.10.6` `x86_64`**), в котором установлены **RouteX `3.2.22`**, все 5 проверенных ядер и локальный веб-интерфейс **LuCI** (только на `<test-endpoint>`).

> [!IMPORTANT]
> - Прежний WSL-дистрибутив `Ubuntu-24.04` **не изменялся и не удалялся**.
> - Пользовательский роутер не подключался и не затрагивался.
> - Веб-интерфейс привязан **строго к `<test-endpoint>`** (доступ из интернета и LAN закрыт).
> - Все рабочие файлы, ядра, логи и конфиги находятся строго внутри **`<validation-artifacts>`**.

---

## 1. Вход, запуск веб-интерфейса и остановка

### Вход в виртуальную OpenWrt (PowerShell)
```powershell
wsl -d <test-stand>
```

### Запуск локального веб-интерфейса LuCI (внутри открытой сессии `wsl -d <test-stand>`)
```sh
sh <validation-artifacts>/web-local.sh start
sh <validation-artifacts>/web-local.sh status
```
*(Держите сессию `wsl -d <test-stand>` открытой во время работы в браузере, чтобы WSL не останавливал фоновые процессы `ubusd`/`rpcd`/`uhttpd`.)*

- **Адрес и порт:** `http://<test-endpoint>/cgi-bin/luci`
- **Тестовый логин:** `<test-user>`
- **Тестовый пароль:** `<test-password>`
- **Остановка веб-сервера внутри WSL:** `sh <validation-artifacts>/web-local.sh stop`

### Остановка виртуального окружения (PowerShell)
```powershell
wsl --terminate <test-stand>
```

---

## 2. Основные пути внутри `<test-stand>`

| Назначение | Путь внутри `<test-stand>` |
| --- | --- |
| Установленный RouteX `3.2.22` | `/usr/lib/routex/`, `/usr/bin/routex`, `/usr/bin/routex-config`, `/usr/bin/routex-read`, `/etc/init.d/routex` |
| Конфигурация UCI | `/etc/config/routex` |
| LuCI-ассеты, ACL и меню | `/www/luci-static/resources/view/routex/`, `/usr/share/rpcd/acl.d/`, `/usr/share/luci/menu.d/` |
| Логи проверок и веб-сервера | `<validation-artifacts>/runs/<core>/logs/` и `<validation-artifacts>/logs/uhttpd.log` |
| Сгенерированные конфигурации `sing-box` | `<validation-artifacts>/runs/<core>/configs/` (`01_standard.json` .. `10_xhttp.json`) |
| Кэш custom rule-set | `<validation-artifacts>/runs/<core>/cache/` |
| Сводная матрица и `SHA256SUMS` | `<validation-artifacts>/runs/matrix.tsv`, `<validation-artifacts>/runs/SHA256SUMS` |
| Установленные ядра и `SHA256SUMS` | `<validation-artifacts>/cores/` и `<validation-artifacts>/cores/SHA256SUMS` |

---

## 3. Установленные ядра

В `/usr/bin/` доступны `/usr/bin/sing-box` (`1.14.10-extended-2.7.6`) и `/usr/bin/tachyon-core` (`0.7.7`). Все 5 проверенных ядер хранятся в `<validation-artifacts>/cores/`:

| Ядро | Путь | Версия | SHA-256 бинарника |
| --- | --- | --- | --- |
| `sing-box stable` | `<validation-artifacts>/cores/stable/sing-box` | `1.12.22` | `1a82457c6185bc544782cad0456b4e1eedabe211094efe42668e7af570c8ad8e` |
| `sing-box tiny` | `<validation-artifacts>/cores/tiny/sing-box` | `1.12.22` | `367b2879dd9cbadb2c6a0f93c1daa27de9ea5df517d1310077fe0752d3b11835` |
| `sing-box extended` | `<validation-artifacts>/cores/extended/sing-box` | `1.14.10-extended-2.7.6` | `b118ea7955cb548dd3002464f18d7c3db1d031e30e108bbb84863678ae9ee04f` |
| `sing-box extended-compressed` | `<validation-artifacts>/cores/extended-compressed/sing-box` | `1.14.10-extended-2.7.6` | `3c50e101c00a75b1ab321342b97bc3091ad6c0d0009388561b8543a39b65e051` |
| `tachyon-core` | `<validation-artifacts>/cores/tachyon-core/tachyon-core` | `0.7.7` | `ccc7988423f9b309cd96a30817a7f41acea1028616bd83480ed685fbc48db4ab` |

---

## 4. Команды проверки внутри `<test-stand>`

```sh
/usr/bin/routex show_version
/usr/bin/routex --help
/etc/init.d/routex status
/etc/init.d/routex start
/etc/init.d/routex stop
cat /etc/config/routex
cat <validation-artifacts>/runs/matrix.tsv
```

Повторный запуск всех тестов внутри `<test-stand>`:
```sh
cd <repo-root>
sh tests/test_acl.sh
sh tests/test_nft_streaming.sh
ROUTEX_LIB=/usr/lib/routex sh tests/test_rulesets_security.sh
ROUTEX_LIB=/usr/lib/routex sh tests/test_rulesets_end_to_end.sh
ROUTEX_TEST_BASE=<validation-artifacts> ROUTEX_LIB=/usr/lib/routex sh tests/test_core_compatibility.sh
```

---

## 5. Безопасная очистка (только внутри `<validation-artifacts>/`)

Перед удалением скрипт проверяет `pwd` и `realpath` и разрешает очистку **только** подкаталогов `<validation-artifacts>/*`:

```sh
sh <validation-artifacts>/clean-local.sh
```

Полное удаление тестового дистрибутива (выполнять только после завершения проверок; `Ubuntu-24.04` не затрагивается):

```powershell
wsl --unregister <test-stand>
```

---

## 6. Доступ к базовой виртуальной сборке `<test-env>`

Помимо `<test-stand>`, также доступна базовая виртуальная сборка **`<test-env>`** (OpenWrt `24.10.6` `x86_64`, рабочий каталог `<validation-artifacts>`, те же 5 ядер и RouteX `3.2.22`):

- **Вход:** `wsl -d <test-env>`
- **Статус и повторный прогон матрицы:** `wsl -d <test-env> -- sh "<repo-root>/scripts/reproduce-core-compatibility.sh" status` / `run`
- **Очистка внутри `<validation-artifacts>/`:** `wsl -d <test-env> -- sh "<repo-root>/scripts/reproduce-core-compatibility.sh" clean`
- **Остановка:** `wsl --terminate <test-env>`
