# Руководство по миграции Forkop → RouteX

> **Область:** фактическая миграция, предварительный просмотр, защита от перезаписи и откат, реализованные в `install.sh` (`install/forkop.sh`) и `routex/files/usr/lib/routex/config/forkop_migration.uc`.
> Подробное сопоставление полей и исторические планы тестирования см. в [FORKOP_MIGRATION.md](FORKOP_MIGRATION.md).

## 1. Порядок миграции

### Шаг 1: предпросмотр без изменений

```sh
sh /tmp/routex-install.sh --version <version> --preview-forkop
```

- Читает `/etc/config/forkop`, не изменяя файлы, UCI, пакеты или сервисы.
- До любых изменений проверяет версию схемы Forkop, секции, URL, домены, CIDR и совместимость routing core.

### Шаг 2: применение миграции

```sh
sh /tmp/routex-install.sh --version <version> --migrate-forkop
```

- Создаёт проверенную резервную копию для отката в `/etc/routex/forkop-migration-rollback`.
- Переносит подписки, серверы, DNS, ручные домены, CIDR, community-листы, пользовательские URL-списки и настройки ядра в `/etc/config/routex`.
- Проверяет сгенерированную конфигурацию routing core (`sing-box check` / `tachyon-core check`) до завершения миграции.

## 2. Защита от перезаписи (фактическое поведение)

- **Безопасный отказ по умолчанию:** если RouteX уже установлен и `/etc/config/routex` существует, `--migrate-forkop` завершается с кодом `2`, не перезаписывая конфигурацию и не теряя пользовательские настройки.
- **Явная принудительная перезапись:** только при явном `--force-migrate-forkop` установщик перезаписывает существующий `/etc/config/routex`, предварительно выводя предупреждение и сохраняя новую резервную копию для отката.

## 3. Откат

```sh
routex migrate_forkop rollback
```

- Побайтно восстанавливает `/etc/config/forkop`, `/etc/config/routex` и состояние сервисов до миграции из `/etc/routex/forkop-migration-rollback` (с обратной совместимостью для старого `/etc/routex/forkop-rollback`).
- Проверяет целостность backup до изменения активной конфигурации и возвращает ненулевой код, если backup отсутствует или повреждён.

## 4. Проверка

Автоматические регрессионные наборы:
- `tests/test_forkop_migration.sh`
- `tests/test_forkop_install.sh`
- `tests/test_forkop_p1_p2_p3.sh` (34 проверки защиты от перезаписи, `--force-migrate-forkop`, целостности rollback и `TMPDIR`)
