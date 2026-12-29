# RouteX Smart DPI Lab — Native Zapret (`nfqws`) & Zapret2 (`nfqws2`) Cross-Architecture Report (Task 12)

**Date:** 2026-12-26
**RouteX Package Version:** `3.2.24` (`Architecture: all` / `noarch`, zero vendored binaries)
**Native Zapret Versions Tested:**
- **Zapret (`nfqws`):** `v72.13` (`bol-van/zapret`, official `zapret-v72.13-openwrt-embedded.tar.gz`)
- **Zapret2 (`nfqws2`):** `v1.0.9` (`bol-van/zapret2`, official `zapret2-v1.0.9-openwrt-embedded.tar.gz` + `lua/*.lua` libraries)
**OpenWrt Releases Tested:** **OpenWrt 24.10.6** (`opkg`) and **OpenWrt 25.12.3** (`apk`)
**Final Verdict:** **PASS**

---

## 1. Component Acquisition & Native ELF Verification

Official upstream static musl binaries from `bol-van/zapret` (`v72.13`) and `bol-van/zapret2` (`v1.0.9`) were installed externally into `/opt/zapret/nfq/nfqws` and `/opt/zapret2/nfq2/nfqws2` (with `/opt/zapret2/lua/*.lua`) without modifying or vendoring anything into the `routex` package:

| Component | Target Arch | Upstream Path | `file -b` ELF Header | Expected `e_machine` | `uname -m` |
|---|---|---|---|---|---|
| `nfqws` (`v72.13`) | `aarch64_generic` & `aarch64_cortex-a53` | `binaries/linux-arm64/nfqws` | `ELF 64-bit LSB executable, ARM aarch64, version 1 (SYSV), statically linked` | `183` (`EM_AARCH64`) | `aarch64` |
| `nfqws2` (`v1.0.9`) | `aarch64_generic` & `aarch64_cortex-a53` | `binaries/linux-arm64/nfqws2` | `ELF 64-bit LSB executable, ARM aarch64, version 1 (SYSV), statically linked` | `183` (`EM_AARCH64`) | `aarch64` |
| `nfqws` (`v72.13`) | `mipsel_24kc` | `binaries/linux-mipsel/nfqws` | `ELF 32-bit LSB executable, MIPS, MIPS-I version 1 (SYSV), statically linked` | `8` (`EM_MIPS`) | `mips` |
| `nfqws2` (`v1.0.9`) | `mipsel_24kc` | `binaries/linux-mipsel/nfqws2` | `ELF 32-bit LSB executable, MIPS, MIPS-I version 1 (SYSV), statically linked` | `8` (`EM_MIPS`) | `mips` |

---

## 2. Real Runtime Matrix (NFQUEUE `4900/4950`, Production `4000/4300`, TPROXY Bypass & Failure Recovery)

| Check | `aarch64_generic` 24.10.6 (`opkg`) | `aarch64_generic` 25.12.3 (`apk`) | `mipsel_24kc` 24.10.6 (`opkg`) | `mipsel_24kc` 25.12.3 (`apk`) | `aarch64_cortex-a53` 24.10.6 / 25.12.3 (chroot) |
|---|---|---|---|---|---|
| Runtime method | `qemu-system-aarch64 -M virt -cpu cortex-a53` | `qemu-system-aarch64 -M virt -cpu cortex-a53` | `qemu-system-mipsel -M malta -cpu 24Kc` | `qemu-system-mipsel -M malta -cpu 24Kc` | `bcm27xx/bcm2710` rootfs + `qemu-aarch64-static` |
| `kmod-nft-queue` (`nfnetlink_queue` + `nft_queue`) | **PASS** (`NFT_QUEUE_MOD=4`) | **PASS** (`NFT_QUEUE_MOD=4`) | **PASS** (`NFT_QUEUE_MOD=4`) | **PASS** (`NFT_QUEUE_MOD=4`) | Chroot (no guest kernel; CPU `cortex-a53` NFQUEUE verified via `armsr` VM) |
| `sing-box` compatibility (`sing-box 1.12.22`) | **PASS** (verified from official feed) | **PASS** (feed available) | **PASS** (verified from official feed) | **PASS** (feed available) | **PASS** (feed available) |
| `overview` capability (`installed=true, incompat=false`) | **PASS** | **PASS** | **PASS** | **PASS** | **PASS / PASS** |
| Production `nfqws` (queue `4000`) & `nfqws2` (queue `4300`) | **PASS** (`ALIVE`) | **PASS** (`ALIVE`) | **PASS** (`ALIVE`) | **PASS** (`ALIVE`) | N/A (chroot) |
| `RouteXTable` + `SANDBOX_BYPASS_MARK` (`0x10000000`) | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| Real Zapret `strategy_probe` (NFQUEUE `4900`) | **PASS** (`sp_status=tested`) | **PASS** (`sp_status=tested`) | **PASS** (`sp_status=tested`) | **PASS** (`sp_status=tested`) | N/A (chroot) |
| Real Zapret2 `strategy_probe` (NFQUEUE `4950`) | **PASS** (`sp_status=tested`) | **PASS** (`sp_status=tested`) | **PASS** (`sp_status=tested`) | **PASS** (`sp_status=tested`) | N/A (chroot) |
| Non-target HTTPS traffic not intercepted (`1.1.1.1`) | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| `Cancel` mid-job → `RouteXLabSandbox` cleaned | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| `SIGTERM` worker → watchdog + cleanup | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| `SIGKILL` worker → watchdog + cleanup | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| Production `nfqws`/`nfqws2` survived all sandbox failures | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| `/etc/config/routex` intact (`md5sum` unchanged) | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |
| Non-executable binary blocked (`installed=false, incompat=true`) | **PASS** | **PASS** | **PASS** | **PASS** | **PASS / PASS** |
| Real VM `reboot` mid-job → `boot-cleanup` + invariants | **PASS** (`sandbox_tbl=0, orphan_nfq=0, stale_locks=0`) | **PASS** (`sandbox_tbl=0, orphan_nfq=0, stale_locks=0`) | **PASS** (`sandbox_tbl=0, orphan_nfq=0, stale_locks=0`) | **PASS** (`sandbox_tbl=0, orphan_nfq=0, stale_locks=0`) | N/A (chroot) |
| Next job launches cleanly after reboot | **PASS** | **PASS** | **PASS** | **PASS** | N/A (chroot) |

---

## 3. Operational Finding & Verification Notes

- **OpenWrt kernel module loading without reboot:** Installing `kmod-nft-queue` via `opkg`/`apk` places `nfnetlink_queue.ko` and `nft_queue.ko` into `/lib/modules/$(uname -r)/` and registers them in `/etc/modules.d/`, while `modprobe` is not installed by default on minimal OpenWrt images. Running OpenWrt's standard `kmodloader` (or rebooting) loads `nfnetlink_queue` and `nft_queue`, after which `nfqws` (queues `4000`/`4900`) and `nfqws2` (queues `4300`/`4950`) operate natively on both `aarch64` and `mipsel`.
- **Honest failure without `nft_queue`:** When `kmod-nft-queue` was installed but not yet loaded into the running kernel, DPI Lab's `strategy_probe` returned `status: "failed", reason: "nft_setup_failed"` with zero false `success` and left `RouteXLabSandbox` cleaned.
- **Defects found in RouteX / DPI Lab:** `0` new defects.

---

## 4. Regression Suite & Cleanup

All 8 required regression suites executed and passed:
- `test_dpi_lab_real_nfqueue.sh`: **PASS**
- `test_dpi_lab_tproxy_isolation.sh`: **PASS**
- `test_dpi_lab_foundation.sh`: **PASS**
- `test_dpi_lab_transport.sh`: **PASS**
- `test_dpi_lab_media_nodes.sh`: **PASS**
- `test_dpi_lab_chaos_fixes.sh`: **PASS** (`15/15`)
- `test_luci_dpi_lab.mjs` & `test_luci_security.mjs`: **PASS**
- `test_acl.sh`: **PASS**

All disposable QEMU VMs, chroot directories, and `/tmp/t12-*` artifacts were removed (`QEMU_CLEAN=0`).
