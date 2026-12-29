# RouteX Smart DPI Lab — Multi-Architecture Real Runtime Report (Task 11)

> **Status:** `Active (Base Multi-Arch Runtime)` — дополнен последующей проверкой нативных `nfqws`/`nfqws2` в [Task 12](dpi-lab-tspu-diagnostics-native-nfqws-report.md) и объединён в итоговую матрицу [Release Final Report (Task 16)](dpi-lab-tspu-diagnostics-release-final-report.md). В рамках Task 11 проверялся реальный OpenWrt userspace **без** сторонних бинарников (`nfqws`/`nfqws2`/`utlscurl`/`ciadpi`); нативный NFQUEUE для `aarch64_generic` и `mipsel_24kc` проверен в Task 12 (`PASS` в full-system QEMU), а `aarch64_cortex-a53` (chroot) имеет статус `NOT APPLICABLE` для kernel NFQUEUE. Физическое роутерное железо не тестировалось (`NOT TESTED`).

**Date:** 2026-12-26
**Package Version:** RouteX `3.2.24` (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`, `Architecture: all` / `noarch`)
**OpenWrt Versions Tested:** **OpenWrt 24.10.6** (`opkg`) and **OpenWrt 25.12.3** (`apk`)
**Final Verdict:** **PASS WITH LIMITATIONS** *(full real OpenWrt userspace runtime verified across all 3 target architectures × 2 OpenWrt releases = 6 environments: 4 full-system QEMU VMs + 2 `qemu-aarch64-static` chroot rootfs; на момент Task 11 сторонние бинарники `nfqws`/`nfqws2` не устанавливались — их нативная проверка на `aarch64_generic` и `mipsel_24kc` выполнена в [Task 12](dpi-lab-tspu-diagnostics-native-nfqws-report.md); физическое роутерное железо остаётся `NOT TESTED`)*

---

## 1. Tested Architectures & Runtime Execution Methods

| Architecture | OpenWrt Release | Pkg Manager | Target / Rootfs | Runtime Method | `uname -m` / `DISTRIB_ARCH` | RAM / Disk | Result |
|---|---|---|---|---|---|---|---|
| **`aarch64_generic`** | `24.10.6` | `opkg` | `armsr/armv8` (`ext4-rootfs` + `kernel.bin`) | `qemu-system-aarch64 -M virt -cpu cortex-a53` | `aarch64` / `aarch64_generic` | 484 MiB / 221 MiB | **PASS** |
| **`aarch64_generic`** | `25.12.3` | `apk` | `armsr/armv8` (`ext4-rootfs` + `kernel.bin`) | `qemu-system-aarch64 -M virt -cpu cortex-a53` | `aarch64` / `aarch64_generic` (`apk: aarch64`) | 482 MiB / 222 MiB | **PASS** |
| **`aarch64_cortex-a53`** | `24.10.6` | `opkg` | `bcm27xx/bcm2710` (`rpi-3-ext4-factory` rootfs) | Disposable rootfs + `qemu-aarch64-static` (`binfmt_misc`) | `aarch64` / `aarch64_cortex-a53` | Host chroot | **PASS** |
| **`aarch64_cortex-a53`** | `25.12.3` | `apk` | `bcm27xx/bcm2710` (`rpi-3-ext4-factory` rootfs) | Disposable rootfs + `qemu-aarch64-static` (`binfmt_misc`) | `aarch64` / `aarch64_cortex-a53` (`apk: aarch64`) | Host chroot | **PASS** |
| **`mipsel_24kc`** | `24.10.6` | `opkg` | `malta/le` (`rootfs-ext4` + `vmlinux.elf`) | `qemu-system-mipsel -M malta -cpu 24Kc` | `mips` / `mipsel_24kc` | 242 MiB / 224 MiB | **PASS** |
| **`mipsel_24kc`** | `25.12.3` | `apk` | `malta/le` (`rootfs-ext4` + `vmlinux.elf`) | `qemu-system-mipsel -M malta -cpu 24Kc` | `mips` / `mipsel_24kc` (`apk: mipsel`) | 242 MiB / 224 MiB | **PASS** |

> **Untested architectures:** None of the requested 3 architectures (`aarch64_cortex-a53`, `aarch64_generic`, `mipsel_24kc`) were skipped — all 3 were executed in real OpenWrt userspace (4 full QEMU system VMs + 2 `qemu-aarch64-static` chroot rootfs for `bcm27xx/bcm2710` `aarch64_cortex-a53`, because RPi3 rootfs lacks `virtio_net.ko` for `armsr` kernel).

---

## 2. Package Installation & Lifecycle Results

| Check | `aarch64_generic` (24/25) | `aarch64_cortex-a53` (24/25) | `mipsel_24kc` (24/25) |
|---|---|---|---|
| Clean install `3.2.24` (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`) | **PASS / PASS** | **PASS / PASS** | **PASS / PASS** |
| `ucode -c` on all `/usr/lib/routex/dpi_lab/*.uc` | **PASS / PASS** | **PASS / PASS** | **PASS / PASS** |
| Reinstall `3.2.24` preserves UCI, `settings.json`, `history.json`, ACL, menu | **PASS / PASS** | **PASS / PASS** | **PASS / PASS** |
| Upgrade `3.2.22 → 3.2.24` preserves custom UCI option & installs new modules | **PASS / PASS** | **PASS / PASS** | **PASS / PASS** |
| Uninstall preserves `/etc/config/routex` & removes `/usr/lib/routex/dpi_lab` | **PASS / PASS** | **PASS / PASS** | **PASS / PASS** |
| Reinstall after uninstall & run fresh DPI Lab job (`8.8.8.8`) | **PASS / PASS** | **PASS / PASS** | **PASS / PASS** |
| LuCI/uhttpd serving (`HTTP 403` login, `HTTP 200` `dpi_lab.js`, «ТСПУ и Транспорт») | **PASS / PASS** | `dpi_lab.js` verified | **PASS / PASS** |

### Observed `opkg` (24.10.6) vs `apk` (25.12.3) Differences
- **`opkg remove` (OpenWrt 24.10.6):** Removes only `luci-i18n-routex-ru`, `luci-app-routex`, and `routex` (preserving modified `/etc/config/routex` with `"Not deleting modified conffile /etc/config/routex"`). Auto-installed dependencies (`kmod-tun`, `kmod-nft-tproxy`, `bind-dig`, etc.) remain installed.
- **`apk del` (OpenWrt 25.12.3):** Automatically purges all 22 unreferenced auto-installed dependencies (including `kmod-nf-tproxy` and `kmod-tun`, e.g., `227 → 205 packages` on `aarch64_generic`, `174 → 152 packages` on `mipsel_24kc`, `185 → 163 packages` on `aarch64_cortex-a53`). Subsequent `apk add --allow-untrusted` cleanly re-installs all 22 packages from feeds and restores full functionality.

---

## 3. Base RouteX & New DPI Lab Verification

All 6 real environments passed:
- **`overview` & capabilities:** `success=true`, `ipv6.status=not_configured`, `utls=unsupported/curl`, `zapret.installed=false`, `zapret2.installed=false`.
- **Base RouteX operations:** `Quick Test`, `Smart Test`, `Retest` (with clean cancel), `History` (`history_list`), `Scheduler` (`settings_save` `scheduler_enabled: true`), `Safe Apply` (honest `success: false` when component is absent), `Rollback` (honest `success: false` on missing backup), `cleanup`, `boot-cleanup`.
- **New DPI Lab operations:**
  - `media_probe`: deterministic `expired_url` detection & result retrieval.
  - `node_discovery`: manual IP (`1.1.1.1`, `8.8.8.8`) discovery & result retrieval.
  - `transport_diagnostic`: async start, `transport_cancel`, terminal status (`cancelled`/`completed`/`failed`).
  - `watchdog`: stale running job (`worker_pid=999999`) detected and transitioned via `watchdog_triggered: true` (verified on full system VMs `aarch64_generic` & `mipsel_24kc`).
  - **Read-only ACL enforcement:** `routex-read dpi_lab_action '{"action":"transport_start",...}'` rejected on all 6 environments.
  - **UCI read-only invariant:** `md5sum /etc/config/routex` identical before and after all diagnostics on all 6 environments.

---

## 4. Optional Components & ELF Compatibility Check (`ARCH-01`)

### Official Feed Availability (Verified Live inside Each Runtime)
| Component | `aarch64_generic` (24/25) | `aarch64_cortex-a53` (24/25) | `mipsel_24kc` (24/25) | Notes |
|---|---|---|---|---|
| `kmod-nft-queue` | Available (`1` / `1`) | Available (`1` / `1`) | Available (`1` / `1`) | Present in official OpenWrt `kmods/` feeds |
| `sing-box` | Available (`1` / `2`) | Available (`1` / `2`) | Available (`1` / `2`) | Present in official OpenWrt `packages` feeds |
| `nfqws` (Zapret) | Not in base feed (`not_tested` native NFQUEUE) | Not in base feed (`not_tested`) | Not in base feed (`not_tested`) | Optional external binary; RouteX runs cleanly without it |
| `nfqws2` (Zapret2) | Not in base feed (`not_tested` native NFQUEUE) | Not in base feed (`not_tested`) | Not in base feed (`not_tested`) | Optional external binary; RouteX runs cleanly without it |
| `utlscurl` | Not in base feed | Not in base feed | Not in base feed | Transparent fallback to `curl` verified |
| `ciadpi` (ByeDPI) | Not in base feed (`not_tested`) | Not in base feed (`not_tested`) | Not in base feed (`not_tested`) | Optional; out of scope per Task 8 |

### Live Wrong-Architecture ELF Rejection Results
- **On `aarch64_generic` & `aarch64_cortex-a53` (`uname -m = aarch64`, expected `e_machine = 183`):**
  - `EM_X86_64` (`62`) placed at `/opt/zapret/nfq/nfqws` → `installed=false, arch_incompatible=true` (`Incompatible ELF architecture (e_machine=62, expected 183 for aarch64)`).
  - `EM_MIPS` (`8`) placed at `/opt/zapret2/nfq2/nfqws2` → `installed=false, arch_incompatible=true` (`Incompatible ELF architecture (e_machine=8, expected 183 for aarch64)`).
  - Wrong-arch `utlscurl` → `available=false, status="unsupported", fallback="curl"`.
- **On `mipsel_24kc` (`uname -m = mips`, expected `e_machine = 8`):**
  - `EM_X86_64` (`62`) placed at `/opt/zapret/nfq/nfqws` → `installed=false, arch_incompatible=true` (`Incompatible ELF architecture (e_machine=62, expected 8 for mips)`).
  - `EM_AARCH64` (`183`) placed at `/opt/zapret2/nfq2/nfqws2` → `installed=false, arch_incompatible=true` (`Incompatible ELF architecture (e_machine=183, expected 8 for mips)`).
  - Wrong-arch `utlscurl` → `available=false, status="unsupported", fallback="curl"`.

---

## 5. Runtime Invariants, Regressions & Cleanup

- **Post-test runtime invariants (verified on all QEMU system VMs `aarch64_generic` & `mipsel_24kc` × 24.10.6/25.12.3):**
  - `orphan_workers=0`, `sandbox_tbl=0` (`RouteXLabSandbox` absent), `stale_locks=0`, `tmp_files=0`, `/etc/config/routex` unchanged by read-only operations.
- **Defects found during Task 11:** `0` new defects in RouteX / DPI Lab across `aarch64_generic`, `aarch64_cortex-a53`, and `mipsel_24kc`.
- **Regressions:** `test_acl.sh`, `test_dpi_lab_foundation.sh`, `test_dpi_lab_transport.sh`, `test_dpi_lab_media_nodes.sh`, `test_dpi_lab_chaos_fixes.sh` (`15/15`), `test_luci_dpi_lab.mjs`, `test_luci_security.mjs` — **ALL PASS**.
- **Cleanup:** All disposable QEMU VMs, chroot rootfs, and `/tmp/routex-t11-*` artifacts removed (`QEMU_CLEAN=0`).
