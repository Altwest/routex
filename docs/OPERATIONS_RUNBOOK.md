# RouteX Operations Runbook

> **Scope:** Practical operator procedures for diagnosing update failures, inspecting generations and locks, recovering from crashes/reboots, and performing safe downgrade/reinstall on OpenWrt routers (`<router-ip>`).

## 1. Inspect Active / Applied Generation

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/list_generation.uc status
# Machine-readable JSON:
ucode -L /usr/lib/routex /usr/lib/routex/service/list_generation.uc status-json
```

Verify `in_sync: yes` and confirm `applied` has `validation=ok` and `nft=ok`.

## 2. View Last Structured Update Error

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/list_diagnostics.uc last-error
# Machine-readable JSON:
ucode -L /usr/lib/routex /usr/lib/routex/service/list_diagnostics.uc last-error --json
```

Check `operation_id`, `stage`, `reason`, `attempt`, `exit_code`, and `rollback`:
- `rollback=success` confirms the previous working generation and `RouteXTable` sets remain active.
- `reason=insufficient_space` or `insufficient_memory`: free space in `/tmp` or `/overlay` and run cleanup (Section 5) before retrying.
- `reason=lock_timeout`: inspect active locks (Section 4).

## 3. Safe Retry After Fixing Root Cause

```sh
routex list_update
```

Or reload configuration after verifying UCI syntax:

```sh
routex global_check
/etc/init.d/routex reload
```

## 4. Check Locks and Orphan Recovery

Inspect active locks in `/var/run/routex/` and `/etc/routex/subscription-cache/`:

```sh
ls -la /var/run/routex/*.lock /etc/routex/subscription-cache/.lock.* 2>/dev/null || true
```

*Recommendation:* Do not manually `rm -rf` a lock held by a running PID. Use the built-in resource cleanup, which verifies PID liveness before removing dead-PID orphan locks:

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-cleanup
```

## 5. Check Resource Metrics & Disk/RAM Usage

```sh
ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-metrics
```

Review `free_space_bytes`, `available_memory_bytes`, `cache_bytes`, `generation_count`, `temp_file_count`, `lock_file_count`, `log_bytes`, and `routex_process_count`.

## 6. Inspect Active Routing Core Capabilities

```sh
ucode -L /usr/lib/routex /usr/lib/routex/diagnostics/runtime.uc get-core-capabilities
```

Confirms detected `core_name`, `version`, `architecture`, `supports_xhttp`, `config_check_command`, and probe status (`ok: true`).

## 7. Recovery After Crash or Unexpected Reboot

1. Confirm autostart and service state:
   ```sh
   /etc/init.d/routex enabled && /etc/init.d/routex status
   ```
2. Run idempotent orphan cleanup (preserves `active` and `previous` generations and `/etc/config/routex`):
   ```sh
   ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-cleanup
   ```
3. Verify routing core detection and active nftables sets:
   ```sh
   routex show_version
   nft list table inet RouteXTable | head -n 40
   ```

## 8. Downgrade, Reinstall, and Uninstall

- **Downgrade (offline/local packages with `SHA256SUMS` verified):**
  - OpenWrt `24.10.x` (`opkg`):
    ```sh
    opkg install --force-downgrade /tmp/pkg/routex_<prev>.ipk /tmp/pkg/luci-app-routex_<prev>.ipk
    ```
  - OpenWrt `25.12.x` (`apk`):
    ```sh
    apk add --allow-untrusted /tmp/pkg/routex_<prev>.apk /tmp/pkg/luci-app-routex_<prev>.apk
    ```
  Always verify `routex show_version` after downgrade.
- **Reinstall:** Re-run `sh /tmp/routex-install.sh --version <version>` (preserves `/etc/config/routex`).
- **Uninstall (keep config):** `sh /tmp/routex-install.sh --uninstall`
- **Uninstall (remove config):** `sh /tmp/routex-install.sh --uninstall --purge`
