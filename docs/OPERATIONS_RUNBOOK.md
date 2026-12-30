# Операционное руководство RouteX

> **Область:** практические процедуры диагностики ошибок обновления, проверки поколений и блокировок, восстановления после сбоев/перезагрузок и безопасного downgrade/reinstall на роутерах OpenWrt (`<router-ip>`).

## 1. Проверка активного / применённого поколения

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/list_generation.uc status
# Машиночитаемый JSON:
ucode -L /usr/lib/routex /usr/lib/routex/service/list_generation.uc status-json
```

Проверьте `in_sync: yes` и убедитесь, что у `applied` указаны `validation=ok` и `nft=ok`.

## 2. Просмотр последней структурированной ошибки обновления

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/list_diagnostics.uc last-error
# Машиночитаемый JSON:
ucode -L /usr/lib/routex /usr/lib/routex/service/list_diagnostics.uc last-error --json
```

Проверьте `operation_id`, `stage`, `reason`, `attempt`, `exit_code` и `rollback`:
- `rollback=success` подтверждает, что предыдущее рабочее поколение и наборы `RouteXTable` остаются активными.
- `reason=insufficient_space` или `insufficient_memory`: освободите место в `/tmp` или `/overlay` и выполните очистку (раздел 5), затем повторите операцию.
- `reason=lock_timeout`: проверьте активные блокировки (раздел 4).

## 3. Безопасный повтор после устранения причины

```sh
routex list_update
```

Или перезагрузите конфигурацию после проверки синтаксиса UCI:

```sh
routex global_check
/etc/init.d/routex reload
```

## 4. Проверка блокировок и восстановление осиротевших блокировок

Проверьте активные блокировки в `/var/run/routex/` и `/etc/routex/subscription-cache/`:

```sh
ls -la /var/run/routex/*.lock /etc/routex/subscription-cache/.lock.* 2>/dev/null || true
```

*Рекомендация:* не удаляйте вручную `rm -rf` блокировку, которую удерживает работающий PID. Используйте встроенную очистку ресурсов: она проверяет состояние PID перед удалением блокировки мёртвого процесса:

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-cleanup
```

## 5. Проверка метрик ресурсов и использования диска/RAM

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-metrics
```

Проверьте `free_space_bytes`, `available_memory_bytes`, `cache_bytes`, `generation_count`, `temp_file_count`, `lock_file_count`, `log_bytes` и `routex_process_count`.

## 6. Проверка возможностей активного routing core

```sh
ucode -L /usr/lib/routex /usr/lib/routex/diagnostics/runtime.uc get-core-capabilities
```

Команда подтверждает `core_name`, `version`, `architecture`, `supports_xhttp`, `config_check_command` и статус проверки (`ok: true`).

## 7. Восстановление после сбоя или неожиданной перезагрузки

1. Проверьте автозапуск и состояние сервиса:
   `sh
   /etc/init.d/routex enabled && /etc/init.d/routex status
   `
2. Запустите идемпотентную очистку orphan-данных (она сохраняет поколения `active` и `previous` и `/etc/config/routex`):
   `sh
   ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-cleanup
   `
3. Проверьте routing core и активные nftables-наборы:
   `sh
   routex show_version
   nft list table inet RouteXTable | head -n 40
   `

## 8. Downgrade, reinstall и uninstall

- **Downgrade (локальные пакеты с проверенным `SHA256SUMS`):**
  - OpenWrt `24.10.x` (`opkg`):
    `sh
    opkg install --force-downgrade /tmp/pkg/routex_<prev>.ipk /tmp/pkg/luci-app-routex_<prev>.ipk
    `
  - OpenWrt `25.12.x` (`apk`):
    `sh
    apk add --allow-untrusted /tmp/pkg/routex_<prev>.apk /tmp/pkg/luci-app-routex_<prev>.apk
    `
  После downgrade всегда проверяйте `routex show_version`.
- **Переустановка:** повторно запустите `sh /tmp/routex-install.sh --version <version>` (конфигурация `/etc/config/routex` сохраняется).
- **Удаление (с сохранением конфигурации):** `sh /tmp/routex-install.sh --uninstall`
- **Удаление (с удалением конфигурации):** `sh /tmp/routex-install.sh --uninstall --purge`
