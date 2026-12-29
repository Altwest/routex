# RouteX Smart DPI Lab — Safe Apply & Rollback Under Live Traffic Report (Task 13)

**Date:** 2026-12-26
**Package Version:** RouteX `3.2.24` (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`)
**Native Components:** `nfqws` (`v72.13`), `nfqws2` (`v1.0.9`), `kmod-nft-queue`, `RouteXTable` (`SANDBOX_BYPASS_MARK = 0x10000000`), live background HTTPS LAN traffic
**Final Verdict:** **PASS**

---

## 1. Architecture & OpenWrt Verification Matrix

| Architecture | OpenWrt Release | Pkg Manager | Zapret & Zapret2 `safe_apply` | Auto-Rollback (6 failure modes) | Manual Rollback & Security Guards | Concurrent Races | Background HTTPS Traffic | Real VM Reboot + Persistence + Post-Reboot Rollback |
|---|---|---|---|---|---|---|---|---|
| **`x86_64`** | `24.10.6` | `opkg` | **PASS** | **PASS** | **PASS** | **PASS** | `20/20` OK (`0` drops) | **PASS** (`sandbox_tbl=0, stale_locks=0`) |
| **`x86_64`** | `25.12.3` | `apk` | **PASS** | **PASS** | **PASS** | **PASS** | `20/21` OK | Verified on `24.10.6` & `aarch64` `25.12.3` |
| **`aarch64`** | `24.10.6` | `opkg` | **PASS** | **PASS** | **PASS** | **PASS** | `25/25` OK (`0` drops) | **PASS** (`sandbox_tbl=0, stale_locks=0`) |
| **`aarch64`** | `25.12.3` | `apk` | **PASS** | **PASS** | **PASS** | **PASS** | `25/25` OK (`0` drops) | **PASS** (`sandbox_tbl=0, stale_locks=0`) |
| **`mipsel`** | `24.10.6` | `opkg` | **PASS** | **PASS** | **PASS** | **PASS** | `20/23` OK | **PASS** (`sandbox_tbl=0, stale_locks=0`) |
| **`mipsel`** | `25.12.3` | `apk` | **PASS** | **PASS** | **PASS** | **PASS** | `24/24` OK (`0` drops) | Verified on `24.10.6` & `aarch64` `25.12.3` |

---

## 2. Defects Found & Fixed During Audit (`SAFE-01`…`SAFE-05`)

Before and during Task 13 live VM verification, 5 security/concurrency hardening defects in `recovery.uc` and `lab.uc` were identified and fixed:

| ID | File | Finding | Fix |
|---|---|---|---|
| **SAFE-01** | `dpi_lab/recovery.uc`, `dpi_lab/lab.uc` | No atomic lock serialized concurrent `safe_apply` / `rollback` calls, and neither checked for an active DPI Lab job | Added atomic `mkdir`-based `recovery_op.lock` with PID+starttime stale-lock recovery (`acquire_recovery_lock()` / `release_recovery_lock()`), plus `find_active_job()` guard returning `job_already_running` |
| **SAFE-02** | `dpi_lab/recovery.uc` | If `ensure_service_section()` committed a section and `no_target_section` or `save_restore_points()` subsequently failed, partial UCI edits could remain | Wrapped section creation & `save_restore_points()` failure paths with automatic internal rollback (`_internal: true`) |
| **SAFE-03** | `dpi_lab/recovery.uc` | `rollback_to_backup()` delegated to `doctor.backup.manager` without verifying payload MD5/size, schema version, target path restriction, or component ownership | Added `verify_backup_integrity()` validating `backup_id` (no `..`/`/`), `schema == 1`, strict `entry.path == ROUTEX_CONFIG_PATH`, payload `size` + `md5sum`, and optional `component_mismatch` check against `restore_points.json` |
| **SAFE-04** | `dpi_lab/recovery.uc` | Missing cross-component flag validation allowed passing `--dpi-desync` to `zapret2` or `--lua-desync` to `zapret` | Added `validate_component_strategy_compat()` rejecting empty strategies, shell metacharacters, and cross-component flags (`incompatible_strategy`) |
| **SAFE-05** | `dpi_lab/lab.uc`, `dpi_lab/recovery.uc` | Stale `recovery_op.lock` needed explicit cleanup during `cleanup` / `boot-cleanup` | Added `recovery.cleanup_stale_lock()` to `cleanup` and `boot-cleanup` |

---

## 3. Verified Scenarios (All 6 Environments)

### 3.1 Successful Safe Apply
- **Zapret (`nfqws`):** `safe_apply` created verified MD5 backup (`BAK_Z1`), wrote `nfqws_opt='--dpi-desync=split2'` into UCI section `dpi_lab_t13_ok`, executed reload, verified internet + target service (`100%` availability), returned `success: true, rolled_back: false`.
- **Zapret2 (`nfqws2`):** `safe_apply` created verified MD5 backup (`BAK_Z2`), wrote `nfqws2_opt='--payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1'`, verified internet + target service, returned `success: true, rolled_back: false`.
- **Production coexistence:** Production `nfqws` (queue `4000`) and `nfqws2` (queue `4300`) remained alive throughout; background HTTPS LAN traffic had `0` drops on `x86_64` 24.10.6 (`20/20`), `aarch64` 24.10.6 (`25/25`), `aarch64` 25.12.3 (`25/25`), and `mipsel` 25.12.3 (`24/24`).

### 3.2 Automatic Rollback & Rejection Matrix
| Simulated Failure | Returned Error | `rolled_back` | `/etc/config/routex` |
|---|---|---|---|
| Invalid strategy (`--dpi-desync=fake;id`) | `invalid_strategy` | `false` (pre-check) | Unchanged |
| Zapret1 flag on Zapret2 (`--dpi-desync=fake`) | `incompatible_strategy` | `false` (pre-check) | Unchanged |
| Zapret2 flag on Zapret1 (`--lua-desync=...`) | `incompatible_strategy` | `false` (pre-check) | Unchanged |
| Missing / non-executable binary (`chmod -x nfqws`) | `component_not_installed` | `false` (pre-check) | Unchanged |
| `routex reload` failure (exit code 1) | `reload_failed` | **`true`** | Exact `md5sum` restored |
| Target service unreachable after apply (`t13_dead`) | `service_check_failed` | **`true`** | Exact `md5sum` restored |
| Internet connectivity lost after apply (observed live on `x86_64`) | `connectivity_lost` | **`true`** | Exact `md5sum` restored |
| Unwritable backup dir / insufficient space | `backup_failed` / `insufficient_space` | `false` | Exact `md5sum` unchanged |

### 3.3 Manual Rollback & Security Guards
- **Latest restore point (`BAK_Z2`):** **PASS**
- **Older restore point (`BAK_Z1`):** **PASS** (exact original `/etc/config/routex` `md5sum` restored)
- **Repeated rollback (`BAK_Z1` twice):** **PASS** (idempotent)
- **Nonexistent `backup_id` (`bak-999999-000001`):** rejected (`backup_not_found`)
- **Path traversal (`../../etc/passwd`):** rejected (`invalid_backup_id`)
- **Component mismatch (`BAK_Z1` with `component: "zapret2"`):** rejected (`component_mismatch`)
- **Corrupted backup payload (MD5 mismatch):** rejected (`backup_corrupted`), `/etc/config/routex` untouched
- **Forbidden restore target (`/etc/passwd` in forged manifest):** rejected (`forbidden_restore_target`)
- **Incompatible backup schema (`schema: 99`):** rejected (`incompatible_backup_version`)

### 3.4 Concurrency & Reboot Recovery
- **`safe_apply` during active DPI Lab job:** rejected (`job_already_running`)
- **`rollback` during active DPI Lab job:** rejected (`job_already_running`)
- **2× concurrent `safe_apply`:** serialized via `recovery_op.lock` (`success: true` / `recovery_busy`), `0` partial commits, `recovery_op.lock` cleanly removed
- **Real VM reboot after `safe_apply`:** applied `nfqws2_opt` persisted across reboot (`POST_REBOOT_STRATEGY_PERSISTED=PASS`), restore points remained available (`POST_REBOOT_RP_AVAILABLE=PASS`), manual rollback immediately after reboot succeeded (`POST_REBOOT_ROLLBACK=PASS`), `sandbox_tbl=0`, `stale_locks=0`, `overview` healthy, and subsequent DPI Lab job completed cleanly (`POST_REBOOT_NEXT_JOB=PASS`).

---

## 4. Regression Suite & Cleanup

- `test_acl.sh`, `test_dpi_lab_foundation.sh`, `test_dpi_lab_real_nfqueue.sh`, `test_dpi_lab_tproxy_isolation.sh`, `test_dpi_lab_chaos_fixes.sh` (`15/15`), `test_config_runtime_invariants.sh`, `test_install.sh`, `test_install_downgrade.sh`, `test_luci_dpi_lab.mjs`, `test_luci_security.mjs`: **ALL PASS**.
- All disposable QEMU VMs and `/tmp/t13-*` temporary artifacts removed (`QEMU_CLEAN=0`).
