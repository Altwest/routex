# RouteX Testing Guide

> **Scope:** Local host validation, POSIX test harness, OpenWrt QEMU runtime testing, and multi-arch smoke tests.

## 1. Shared POSIX Test Harness

Shell test suites use `tests/lib/test_harness.sh` (compatible with both `dash` on Linux hosts and BusyBox `ash` on OpenWrt), providing `test_start`, `test_pass`, `test_fail`, `test_skip`, `assert_eq`, `assert_ne`, `assert_contains`, `assert_file_exists`, `assert_file_absent`, `assert_command_success`, `assert_command_failure`, `assert_timeout`, and `harness_finish`.

Self-test: `dash tests/test_harness_self.sh`.

## 2. Static & Syntax Checks

```sh
sh -n install.sh
shellcheck -s dash install.sh
shellcheck build.sh
shellcheck -s dash tests/*.sh
ucode -c -o /dev/null routex/files/usr/lib/routex/singbox/generator.uc
```

## 3. Core Automated Test Suites

| Area | Test File(s) |
|---|---|
| Installer & modular installer | `tests/test_install.sh`, `tests/test_install_modules.sh`, `tests/test_mirrors_and_offline.sh` |
| Forkop migration | `tests/test_forkop_migration.sh`, `tests/test_forkop_install.sh`, `tests/test_forkop_p1_p2_p3.sh` |
| List updates, state, diagnostics, locks | `tests/test_list_update_lock.sh`, `tests/test_list_generation_state.sh`, `tests/test_list_diagnostics.sh`, `tests/test_lock_concurrency.sh` |
| nftables shadow publish & streaming | `tests/test_nft_shadow_negative.sh`, `tests/test_nft_streaming.sh` |
| Routing core & generator | `tests/test_core_compatibility.sh`, `tests/test_singbox_generator_modules.sh` |
| Subscriptions & parser | `tests/test_subscription_cache_modules.sh`, `tests/test_subscription_parser_modules.sh` |
| Components & actions | `tests/test_action_modules.sh` |
| Resource limits & cleanup | `tests/test_resource_management.sh` |
| DPI Lab & security | `tests/test_dpi_lab_foundation.sh`, `tests/test_dpi_lab_transport.sh`, `tests/test_dpi_lab_media_nodes.sh`, `tests/test_dpi_lab_audit_fixes.sh`, `tests/test_dpi_lab_chaos_fixes.sh`, `tests/test_rulesets_security.sh` |
| LuCI frontend (Node.js) | `tests/test_luci_update_diagnostics.mjs`, `tests/test_luci_dpi_lab.mjs`, `tests/test_luci_legiz.mjs`, `tests/test_luci_security.mjs` |
| CI & reproducible builds | `tests/test_ci_version_propagation.sh`, `scripts/verify-reproducible-build.sh` |
| Long-running runtime / soak | `tests/test_soak_runtime.sh` |

## 4. OpenWrt QEMU & Multi-Arch Verification

- **x86_64 disposable QEMU VMs:** Test against OpenWrt `24.10.6` (`opkg`) and `25.12.3` (`apk`) using disposable `qcow2` overlays (`qemu-img create -f qcow2 -F qcow2 -b <base> <overlay>`). Never modify base images.
- **Multi-arch nightly smoke:** `scripts/nightly-multiarch-smoke.sh` verifies 6 OpenWrt environments (`aarch64_generic`, `mipsel_24kc` in `full-system-qemu`, and `aarch64_cortex-a53` in `qemu-user-chroot` across `24.10.6` and `25.12.3`). See [nightly-runtime-validation.md](nightly-runtime-validation.md).

## 5. Known Testing Limitations

- Local/CI QEMU tests do not validate live ISP DPI traffic, physical hardware NIC offloading, or real `videoplayback` streaming endpoints.
- `qemu-user-chroot` validates userspace and CLI only; live `procd`, `ubus`, and `NFQUEUE` are marked `NOT_APPLICABLE` in chroot and verified in full-system QEMU.
- Isolated host tests must set `SB_VARIANT_STATE_FILE` to a temporary path to avoid leaking host state from `/etc/routex/sing-box-variant`.
