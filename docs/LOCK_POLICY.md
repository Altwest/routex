# RouteX Lock Policy

> **Scope:** Concurrency control, lock ordering, and stale-lock recovery implemented in `service/runtime_dir_lock.uc`, `components/update_lock.uc`, `service/resource_manager.uc`, and `nft/apply.uc`.

## 1. Lock Implementation

RouteX uses BusyBox-compatible atomic `mkdir` directory locks (avoiding non-portable `flock -w` dependencies on OpenWrt). Each lock records structured owner metadata (`pid`, `owner`, `operation`, `created_at`, `ticks`/`start_time`, `ttl`) to detect dead processes, zombies, and PID reuse.

## 2. Lock Map and Acquiring Order (Acyclic DAG)

To prevent deadlocks across concurrent CLI, LuCI, cron, and procd operations, nested locks must be acquired strictly in ascending level order:

| Level | Lock | Location | Owner / Operations |
|---|---|---|---|
| `L1` | Update orchestration lock | `/var/run/routex/updates.lock` | `components/update_lock.uc` (cron/CLI list & subscription updates) |
| `L2` | Subscription source lock | `/etc/routex/subscription-cache/.lock.<id>` | `subscription/cache.uc` (per-source publish/rollback) |
| `L3` | Service reload / lifecycle lock | `/var/run/routex/reload.lock` | `service/lifecycle.uc`, `service/runtime_dir_lock.uc` (reload, restart, LuCI Apply) |
| `L4` | nftables publication lock | `/var/run/routex/nft.lock` | `nft/apply.uc` (atomic `RouteXTable` publication) |

Valid nesting paths: `L1 → L3 → L4`, `L2 → L3`, `L3 → L4`. Acquiring a lower-numbered lock while holding a higher-numbered lock is prohibited.

## 3. Rules for Concurrent Operations

- **No network I/O under locks:** Remote downloads (`curl`/`uclient-fetch`) and subscription parsing/staging run **outside** `L3`/`L4` locks. Locks are held only for atomic publish, nft switch, and service reload.
- **Same-section serialization:** Two concurrent updates targeting the same section serialize cleanly without corrupting state or nft sets.
- **Cross-section isolation:** Independent subscription sources use distinct per-source locks (`L2`) and per-operation temp directories (`op-*`).
- **Timeout behavior:** If a lock cannot be acquired within its configured timeout, the operation exits cleanly with `reason=lock_timeout` and logs the current owner and wait duration without breaking the active state.

## 4. Stale-Lock Recovery

- Before reclaiming a lock, RouteX checks:
  1. Owner PID liveness (`/proc/<pid>` existence and zombie/start-time verification).
  2. Lock age against TTL (`ROUTEX_ORPHAN_LOCK_TTL_SEC`, default `300 s`) when PID metadata is missing or incomplete.
- A live owner's lock is never stolen or released by a non-owner.
- After `SIGKILL` or unexpected reboot, dead-PID locks are reclaimed automatically with `reason=dead_pid` diagnostics (verified by `tests/test_lock_concurrency.sh` and `tests/test_resource_management.sh`).
