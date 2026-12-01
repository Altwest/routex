# Changelog

Все заметные изменения проекта **RouteX** документируются в этом файле.

## [3.2.3] — Поддержка Tachyon Core, миграция ядер и обновление LuCI

### Добавлено
- Поддержка альтернативного Rust-ядра **`Tachyon Core`** (`Dushnilin/tachyon-core`):
  - интерактивный выбор ядра при установке в `install.sh` и CLI-флаги `--core <sing-box|tachyon-core>`, `--sing-box`, `--tachyon-core` (плюс переменная `ROUTEX_CORE`);
  - установка, проверка обновлений (с резервным определением последнего релиза через `releases/latest` при rate-limit GitHub API) и обновление `Tachyon Core` прямо из вкладки **Компоненты** в LuCI;
  - нативная поддержка `XHTTP`, `Tailscale`, `rule-set decompile`, генерации ключей/UUID и современной DNS-схемы `1.14+` без legacy `independent_cache` (с автоматическим созданием `workdir` для `procd`).
- Безопасное удаление активного ядра в разделе **Компоненты** (`sing_box:remove`) с сохранением пользовательского конфига `/etc/config/routex` и резервного снимка миграции (`/etc/routex/core-migration.uci`, `/etc/routex/core-migration.json`), а также автоматическая очистка старого ядра при переключении `sing-box ↔ tachyon-core`.
- Параметр **Core Engine** (`Ядро маршрутизации`) в разделе **Настройки** (`settings.js`) и карточка со ссылкой **DUALIZM-выход в свободный интернет** между карточками `RouteX` и ядра в **Компонентах**.
- Русская локализация (`luci-i18n-routex-ru`) для всех новых элементов интерфейса и статусов `Tachyon Core`.

### Изменено
- Единообразное отображение активного ядра во всём интерфейсе LuCI: в виджете **Services info** на главной странице, в карточке **Компоненты**, в проверках **Диагностики**, на кнопке просмотра конфигурации (`Show tachyon-core config` / `Show sing-box config`) и в блоке **System information** (включая автозагрузку системной информации при открытии Dashboard/Diagnostics).

---

## [3.2.2-routex] — Ребрендинг и оформление репозитория RouteX

### Изменено
- Полный ребрендинг проекта **Trafira** в **RouteX** во всех модулях бэкенда (`ucode`), веб-интерфейсе LuCI, конфигурации UCI, службе `init.d`, `nftables`-таблицах, переменных окружения (`ROUTEX_*`) и русской локализации (`luci-i18n-routex-ru`).
- Обновлён репозиторий обновлений по умолчанию на `Altwest/routex`.
- Добавлены `Makefile` для OpenWrt (`routex` и `luci-app-routex`), скрипт сборки `.ipk`/`.apk` (`build.sh`), GitHub Actions CI/Release workflows, шаблоны Issue/PR и документация.
- В `install.sh` добавлена автоматическая установка, обновление, удаление (`--uninstall` / `--purge`) и перенос настроек с `trafira` на `routex`.

---

## История базовых релизов (Trafira)

### [3.2.2]
- Выделены отдельные модули загрузки и обработки списков/подписок: `routing/list_download.uc`, `subscription/bundle.uc`, `subscription/ech.uc`, `subscription/io.uc`.
- Добавлены блокировки runtime-каталога и отслеживание владельца фоновых воркеров (`service/runtime_dir_lock.uc`, `service/worker_owner.uc`).
- Улучшена совместимость ECH / DoH, кэширования подписок и управления фоновыми операциями.

### [3.2.1]
- Улучшена стабильность обновления компонентов и валидации стратегий `zapret` / `zapret2` / `ByeDPI`.
- Доработан интерфейс LuCI и обработка кэшей.

### [3.1.16]
- Базовый снимок ветки Trafira с гибридной оркестрацией `sing-box` + `zapret` + `zapret2` + `ByeDPI`, профилями, игровыми пресетами, Alice Mode и встроенными серверными inbound-ами.
