<div align="center">
  <img src="assets/icon.svg" width="72" height="72" alt="RouteX logo">
  <h1>RouteX</h1>
  <p><b>Гибкая маршрутизация трафика по правилам для OpenWrt с гибридной оркестрацией sing-box, Zapret / Zapret2 и ByeDPI</b></p>

  <p>
    <a href="https://github.com/Altwest/routex/releases/latest"><img src="https://img.shields.io/github/v/release/Altwest/routex?label=Release&color=dc2626" alt="Release"></a>
    <a href="https://github.com/Altwest/routex/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Altwest/routex/ci.yml?label=CI" alt="CI"></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--or--later-blue.svg" alt="License"></a>
    <img src="https://img.shields.io/badge/OpenWrt-24.10%2B%20%7C%20opkg%20%26%20apk-00B5E2" alt="OpenWrt">
  </p>

  <p>
    <a href="#установка-и-обновление">Установка</a> ·
    <a href="#миграция-с-trafira">Миграция с Trafira</a> ·
    <a href="#возможности">Возможности</a> ·
    <a href="#cli-и-диагностика">CLI</a> ·
    <a href="#сборка-пакетов">Сборка</a>
  </p>
</div>

---

## О проекте

**RouteX** — независимое продолжение и полный ребрендинг проекта **Trafira** (ранее развивавшегося в репозитории `petrouspetr-pixel/trafira`, форка Forkop) для роутеров на базе **OpenWrt**.

Проект объединяет политическую маршрутизацию на уровне `nftables` + `sing-box` с провайдерами DPI-обхода (`zapret`, `zapret2`, `ByeDPI`), управлением подписками, серверными inbound-подключениями, DNS-резервированием и единым веб-интерфейсом LuCI.

> [!NOTE]
> Все внутренние пакеты, конфигурация, CLI-утилиты, nftables-таблицы, переменные окружения, сервис `init.d` и интерфейс LuCI полностью переведены на пространство имён **RouteX** (`routex`).

---

## Возможности

- **Секции и приоритетные правила** — маршрутизация по доменам, спискам сообщества, remote rule-set (`.srs` / `.json`), подсетям, портам и исходным IP/MAC-адресам.
- **Гибридная оркестрация провайдеров** — совместная работа `sing-box` (VLESS, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, AmneziaWG, WARP, Tailscale, HTTP/SOCKS), **Zapret** (`nfqws`), **Zapret2** (`nfqws2`) и **ByeDPI** (`ciadpi`).
- **Подписки и URLTest / Fallback** — фоновое обновление подписок, фильтрация узлов (regex/страны/теги), автоопределение страны, кэширование и балансировка по задержке.
- **Режим устройств (Alice Mode)** — точечное управление маршрутизацией конкретных локальных устройств и интерфейсов.
- **Игровые пресеты** — встроенные профили маршрутизации для популярных игровых сервисов.
- **Встроенный VPN/Proxy-сервер** — приём внешних подключений (VLESS Reality, MTProto, Tailscale, JSON inbound) и их маршрутизация через правила RouteX.
- **DNS и отказоустойчивость** — поддержка DoH / DoT / UDP DNS, FakeIP, мониторинг доступности DNS и автоматический failover.
- **Менеджер компонентов в LuCI** — проверка обновлений и установка/смена вариантов ядра `sing-box`, `zapret`, `zapret2`, `ByeDPI` и самого `RouteX` прямо из веб-интерфейса.
- **Диагностика и мониторинг** — Clash API дашборд, проверка маршрута (`route_explain`), тесты задержек, проверка `nftables`, `dnsmasq` и логов.

---

## Требования

- **OpenWrt 24.10** или новее (поддерживаются как `opkg` / `.ipk`, так и `apk` / `.apk`).
- Минимум **128 МБ RAM** (рекомендуется **256 МБ+** при использовании `sing-box-extended` и крупных rule-set).
- Зависимости (устанавливаются автоматически скриптом `install.sh` / менеджером пакетов):
  `ca-bundle`, `curl`, `ucode`, `ucode-mod-fs`, `ucode-mod-uci`, `kmod-inet-diag`, `kmod-netlink-diag`, `kmod-tun`, `kmod-nft-tproxy`, `kmod-nft-nat`, `coreutils-base64`, `bind-dig`, `nftables`, `ip-full`.

---

## Установка и обновление

Подключитесь к роутеру по SSH и выполните:

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/Altwest/routex/master/install.sh)"
```

Или через `wget`:

```sh
sh -c "$(wget -qO- https://raw.githubusercontent.com/Altwest/routex/master/install.sh)"
```

### Полезные параметры `install.sh`

| Параметр | Описание |
| --- | --- |
| `--version <x.y.z>` | Установить или откатиться на конкретный релиз |
| `--no-i18n` | Не устанавливать пакет русской локализации `luci-i18n-routex-ru` |
| `--lang <ru\|en>` | Язык вывода установщика |
| `--uninstall` | Удалить пакеты RouteX (конфигурация сохраняется) |
| `--uninstall --purge` | Полностью удалить пакеты и конфигурацию (`/etc/config/routex`, `/etc/routex`) |
| `--quiet` | Тихий режим для автоматизации |

> [!TIP]
> После установки откройте веб-интерфейс OpenWrt: **Сервисы → RouteX** (**Services → RouteX**), перейдите на вкладку **Компоненты** и установите нужное ядро `sing-box`.

### Обновление

Для обновления до последней версии повторно выполните команду установки выше **или** нажмите **Проверить обновления / Установить** на вкладке **Компоненты** в LuCI.

---

## Миграция с Trafira

Скрипт `install.sh` автоматически распознаёт установленный ранее `trafira`:

1. Останавливает службу `/etc/init.d/trafira` и отключает её автозапуск.
2. Копирует `/etc/config/trafira` в `/etc/config/routex` (с резервной копией `/etc/config/trafira.routex-backup`).
3. Переносит состояние `/etc/trafira` в `/etc/routex`.
4. Удаляет старые пакеты `trafira`, `luci-app-trafira`, `luci-i18n-trafira-ru`.
5. Устанавливает пакеты `routex` и выполняет автоматическую миграцию конфигурации (`migration.uc`).

---

## CLI и диагностика

Основные команды утилиты `/usr/bin/routex`:

```sh
routex start                  # Запустить сервис RouteX
routex stop                   # Остановить сервис RouteX
routex reload                 # Перезагрузить конфигурацию
routex restart                # Перезапустить сервис
routex get_status             # Статус сервиса в JSON
routex show_version           # Версия RouteX
routex show_config            # Текущая UCI-конфигурация
routex list_update            # Обновить удалённые списки правил
routex subscription_update    # Обновить подписки
routex global_check           # Полная диагностика системы
routex check_logs             # Просмотр логов RouteX
```

Дополнительные точки входа для LuCI RPC:
- `/usr/bin/routex-read` — безопасный read-only диспетчер диагностики и статусов;
- `/usr/bin/routex-config` — обработчик профилей, выбора ядра и игровых пресетов.

---

## Структура репозитория

```text
routex/
├── .github/                  # GitHub Actions (сборка релизов и CI), шаблоны Issue/PR
├── assets/                   # Логотип проекта
├── luci-app-routex/          # LuCI веб-интерфейс, ACL, меню и перевод (po/ru/routex.po)
│   ├── htdocs/               # Клиентские JS-модули и шрифты флагов
│   ├── po/ru/                # Русская локализация LuCI
│   ├── root/                 # menu.d, rpcd/acl.d, uci-defaults
│   └── Makefile              # Makefile пакета OpenWrt
├── routex/                   # Бэкенд RouteX на ucode + init.d + UCI конфиг
│   ├── files/
│   │   ├── etc/config/       # Конфигурация по умолчанию (/etc/config/routex)
│   │   ├── etc/init.d/       # Скрипт службы procd (/etc/init.d/routex)
│   │   ├── usr/bin/          # CLI-утилиты routex, routex-config, routex-read
│   │   ├── usr/lib/routex/   # Модули ucode (nft, dns, singbox, providers, components, service)
│   │   └── usr/share/routex/ # Игровые пресеты (gaming-presets.json)
│   └── Makefile              # Makefile пакета OpenWrt
├── build.sh                  # Локальная и CI-сборка .ipk / .apk, release.json и SHA256SUMS
├── install.sh                # Установщик / обновитель / мигратор для OpenWrt
├── CHANGELOG.md              # История изменений
├── CONTRIBUTING.md           # Руководство для контрибьюторов
├── SECURITY.md               # Политика безопасности
└── LICENSE                   # Лицензия GPL-2.0-or-later
```

---

## Сборка пакетов

Для сборки пакетов `.ipk` и `.apk` на Linux (используется OpenWrt SDK 24.10 / 25.12):

```sh
./build.sh 3.2.2
```

Готовые артефакты появятся в `dist/release/`:
- `routex_3.2.2.ipk` / `routex_3.2.2.apk`
- `luci-app-routex_3.2.2.ipk` / `luci-app-routex_3.2.2.apk`
- `luci-i18n-routex-ru_3.2.2.ipk` / `luci-i18n-routex-ru_3.2.2.apk`
- `install.sh`, `release.json`, `SHA256SUMS`

---

## Поддержка и обратная связь

- Сообщить об ошибке или предложить улучшение можно в [Issues](https://github.com/Altwest/routex/issues).
- Перед отправкой Pull Request ознакомьтесь с [CONTRIBUTING.md](CONTRIBUTING.md).

## Лицензия

RouteX распространяется на условиях лицензии **GPL-2.0-or-later** — подробности в файле [LICENSE](LICENSE).
