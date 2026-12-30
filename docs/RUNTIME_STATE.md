# RouteX Runtime State & Resource Management

> **Scope:** Persistent and volatile state files, resource limits, and cleanup policies implemented in `service/list_generation.uc`, `service/list_diagnostics.uc`, `service/resource_manager.uc`, and `subscription/cache_store.uc`.

## 1. State Directories and Files

| Path | Persistence | Owner Module | Purpose |
|---|---|---|---|
| `/etc/config/routex` | Persistent (UCI) | User / LuCI / CLI | User configuration (never deleted by runtime cleanup) |
| `/etc/routex/list-generation-state.json` | Persistent | `service/list_generation.uc` | Active (`applied`), `desired`, `staged`, `validated`, and `failed` list generations |
| `/etc/routex/list-diagnostics.json` | Persistent | `service/list_diagnostics.uc` | Last structured error, last success, and bounded error history (`MAX_HISTORY = 10`) |
| `/etc/routex/subscription-cache/` | Persistent | `subscription/cache_store.uc` | Active `<id>.json`, rollback `<id>.prev.json`, state `<id>.state.json`, staging `.stage/` |
| `/etc/routex/sing-box-variant`, `/etc/routex/sing-box-version` | Persistent | `components/action.uc` | Active routing core variant and version markers |
| `/var/run/routex/` | Volatile (tmpfs) | `service/state.uc`, `service/runtime_dir_lock.uc` | Runtime mirrors, lock directories/files, capability cache (`core-capabilities.json`) |
| `/tmp/sing-box/` | Volatile (tmpfs) | `singbox/generator.uc`, `service/resource_manager.uc` | Rendered runtime configs, rulesets, per-operation `op-*` temp directories |

## 2. Resource Limits (Actual Defaults)

Managed centrally by `service/resource_manager.uc` (overridable via environment variables):

| Limit | Default | Env Override |
|---|---|---|
| Subscription payload max size | `8 MiB` | `ROUTEX_SUBSCRIPTION_LIMIT_BYTES` |
| Ruleset payload max size | `16 MiB` | `ROUTEX_RULESET_LIMIT_BYTES` |
| Total subscription cache budget | `32 MiB` | `ROUTEX_CACHE_TOTAL_LIMIT_BYTES` |
| Max stored generations | `3` (`active` + `previous` + 1) | `ROUTEX_MAX_GENERATIONS` |
| Old generation TTL | `7 days` (`604800 s`) | `ROUTEX_GENERATION_TTL_SEC` |
| Pre-staging free disk reserve | `2 MiB` + payload margin | `ROUTEX_MIN_FREE_SPACE_BYTES` |
| Pre-staging available RAM reserve | `8 MiB` + payload margin | `ROUTEX_MIN_FREE_MEMORY_BYTES` |
| Diagnostic log budget / TTL | `512 KiB` / `7 days` | `ROUTEX_DIAG_LOG_MAX_BYTES`, `ROUTEX_DIAG_LOG_TTL_SEC` |
| Orphan lock TTL | `5 min` (`300 s`) | `ROUTEX_ORPHAN_LOCK_TTL_SEC` |

## 3. Protection and Recovery Guarantees

- **Active & rollback preservation:** Cleanup and cache budget enforcement sort protected generations (`active`, `previous`) first and never delete `<id>.json`, `<id>.prev.json`, or `/etc/config/*`.
- **Safe cleanup path guard:** `is_safe_cleanup_path()` rejects `/`, `/tmp`, `/etc`, `/etc/config/*`, `/var`, `/usr`, `/root`, `..` traversal, and deletion of the allowed root itself.
- **Corrupt state recovery:** Both `list_generation.uc`, `list_diagnostics.uc`, and `cache_store.uc` recover cleanly from truncated or invalid JSON without crashing startup or deleting active data.
- **Reboot during staging/cleanup:** Volatile `/var/run/routex` and `/tmp/sing-box` reset on reboot; persistent `.stage/*` orphans and `.cleanup-in-progress` markers are cleared by `cleanup_all()` while active and previous generations remain intact.
- **Secret redaction:** State files, capability cache, and diagnostics never store raw share links, passwords, tokens, UUIDs, or private keys.

## 4. Runtime Metrics

Collected via `ucode -L /usr/lib/routex /usr/lib/routex/service/state.uc resource-metrics`:
`free_space_bytes`, `available_memory_bytes`, `cache_bytes`, `cache_files`, `generation_count`, `temp_file_count`, `lock_file_count`, `log_bytes`, `routex_process_count`.
