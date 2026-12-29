# RouteX Smart DPI Lab — Cross-Architecture Package Compatibility Report (Task 10)

> **Status:** `Historical / Superseded (ARM64/MIPS runtime)` — статический аудит пакетов (`PKGARCH:=all` / `noarch`), проверка `ARCH-01` и проверка официальных фидов остаются актуальными. Runtime-статус `aarch64_generic`, `aarch64_cortex-a53` и `mipsel_24kc` обновлён в последующих отчётах: [Multi-Architecture Real Runtime Report (Task 11)](dpi-lab-tspu-diagnostics-architecture-runtime-report.md), [Native Zapret/Zapret2 Report (Task 12)](dpi-lab-tspu-diagnostics-native-nfqws-report.md) и сводной матрице [Release Final Report (Task 16)](dpi-lab-tspu-diagnostics-release-final-report.md).

**Date:** 2026-12-26
**Package Version:** RouteX `3.2.24` (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`)
**Build Workflow:** `./build.sh 3.2.24` (OpenWrt SDK 24.10.6 `.ipk` + OpenWrt SDK 25.12.3 `.apk`)
**Task 10 Snapshot Verdict:** **PASS WITH LIMITATIONS** *(на момент Task 10 runtime был проверен только на `x86_64`; non-`x86_64` runtime отмечен `NOT TESTED` в рамках Task 10 и закрыт позднее в Task 11–12; физическое роутерное железо остаётся `NOT TESTED`)*

---

## 1. Architecture Matrix

| Architecture | OpenWrt Targets (Example) | 24.10.6 (`opkg`) | 25.12.3 (`apk`) | `ucode` | `nftables` | `curl` | `kmod-nft-queue` | Zapret / Zapret2 | RAM / Disk (Tested) | Build / Static | Runtime Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| **`x86_64`** | `x86/64` | `opkg` | `apk` | Present (repo + VM) | Present (repo + VM) | Present (repo + VM) | Available (`kmods/`) | Optional (`nfqws`/`nfqws2` verified) | 482 MiB RAM / 57–60 MiB overlay | **PASS** | **PASS** (24.10.6 & 25.12.3) |
| **`aarch64_cortex-a53`** | `mediatek/filogic` | `opkg` | `apk` | Present (official repo) | Present (official repo) | Present (official repo) | Available (`kmods/`) | Optional (upstream arm64) | N/A (no local VM) | **PASS** | **`not_tested`** |
| **`armv8` (`aarch64_generic`)** | `armsr/armv8` | `opkg` | `apk` | Present (official repo) | Present (official repo) | Present (official repo) | Available (`kmods/`) | Optional (upstream arm64) | N/A (no local VM) | **PASS** | **`not_tested`** |
| **`mipsel_24kc`** | `ramips/mt7621` | `opkg` | `apk` | Present (official repo) | Present (official repo) | Present (official repo) | Available (`kmods/`) | Optional (upstream mipsel) | N/A (no local VM) | **PASS** | **`not_tested`** |

> **Official OpenWrt repository verification (2026-12-26):**
> - OpenWrt `24.10.6` (`opkg`): `Packages.gz` verified for all 4 architectures (`x86_64`, `aarch64_cortex-a53`, `aarch64_generic`, `mipsel_24kc`) — `ucode`, `nftables-json`, and `curl` present in `base`/`packages`, `kmod-nft-queue` shipped in target `kmods/`.
> - OpenWrt `25.12.3` (`apk`): `base/packages.adb` and `targets/<target>/packages/packages.adb` returned `HTTP 200` for all 4 architectures.

---

## 2. Package Build & Static Architecture-Independence Audit

Fresh release artifacts were built with `./build.sh 3.2.24` (`SHA256SUMS` verified `OK` for all 8 release files):

| Check | Result | Evidence |
|---|---|---|
| Build exit code | **PASS** (`0`) | Both `.ipk` (24.10.6 SDK) and `.apk` (25.12.3 SDK) built cleanly |
| `Architecture` metadata | **PASS** | `.ipk`: `Architecture: all`; `.apk`: `routex-3.2.24 noarch` |
| Compiled ELF / `x86_64` binaries in packages | **PASS** (`0`) | `file -b` across all files in `routex`, `luci-app-routex`, `luci-i18n-routex-ru`: `ELF_BINARIES=0` |
| Junk files (`.tmp`, `.bak`, `.swp`, `*~`) | **PASS** (`0`) | `JUNK_FILES=0` |
| All `dpi_lab/*.uc` packaged | **PASS** | `common.uc`, `ipv6.uc`, `utls.uc`, `sandbox.uc`, `measurement.uc`, `transport.uc`, `media_probe.uc`, `nodes.uc`, `lab.uc` (all mode `644`) |
| LuCI & RPC files packaged | **PASS** | `dpi_lab.js` (`644`), `rpcd/acl.d/luci-app-routex.json` (`644`), `luci/menu.d/luci-app-routex.json` (`644`), `routex-read` (`755`), `routex-config` (`755`), `/etc/config/routex` (`600`) |
| Architecture-specific strings in `dpi_lab/*.uc` | **PASS** (`0`) | `grep` for `x86_64`, `amd64`, `aarch64`, `mipsel`, `armv7`, `/lib64`: `ARCH_SPECIFIC_REFS=0` (except generic ELF `e_machine` table in `ARCH-01`) |
| Optional binary deps NOT forced in `Depends` | **PASS** | `Depends` excludes `nfqws`, `nfqws2`, `utlscurl`, `ciadpi`, `kmod-nft-queue` (`FORCED_OPT_DEP=NO`) |

---

## 3. Runtime Lifecycle Verification (`x86_64`: OpenWrt 24.10.6 `opkg` & 25.12.3 `apk`)

| Lifecycle Stage | OpenWrt 24.10.6 (`opkg`) | OpenWrt 25.12.3 (`apk`) | Details |
|---|---|---|---|
| Clean install `3.2.24` | **PASS** (`Architecture: all`) | **PASS** (`noarch`) | Installs without optional DPI binaries |
| `ucode -c` on all installed `dpi_lab/*.uc` | **PASS** | **PASS** | Zero syntax errors |
| Reinstall `3.2.24` (config/settings/history/ACL) | **PASS** | **PASS** | `/etc/config/routex`, `settings.json` (`max_cpu_pct=88`), `history.json`, and ACL preserved |
| Upgrade `3.2.22 → 3.2.24` | **PASS** | **PASS** | Custom UCI option `routex.settings.arch_test_marker=keep_me` preserved; new `transport.uc`/`media_probe.uc`/`nodes.uc` installed |
| LuCI HTTP + `overview` + capabilities | **PASS** (`HTTP 403`) | **PASS** (`HTTP 403`) | `overview` returns `success: true`, `ipv6` & `utls` capabilities intact |
| `media_probe` (`expired_url`) & `node_discovery` | **PASS** | **PASS** | Both jobs run asynchronously and return valid results without Zapret/Zapret2 |
| Uninstall & cleanup | **PASS** | **PASS** | `/etc/config/routex` preserved as conffile; `/usr/lib/routex/dpi_lab` removed; `RouteXLabSandbox` absent |

### `opkg` vs `apk` Observed Differences
- **OpenWrt 24.10.6 (`opkg`):** Uses `Architecture: all`; `opkg remove` keeps auto-installed `kmod-*` dependencies unless `--autoremove` is passed; `opkg install --force-reinstall` works offline directly from local `.ipk` files.
- **OpenWrt 25.12.3 (`apk`):** Uses `noarch` in APKv3 ADB format; `apk del routex` automatically purges unreferenced auto-installed dependencies (`kmod-tun`, `kmod-nft-tproxy`, `kmod-netlink-diag`), so a subsequent clean `apk add --allow-untrusted` requires repo/cache access (without `--no-network`) to restore kernel module dependencies. Upgrade (`3.2.22 → 3.2.24`) runs `pre-upgrade`/`post-upgrade` hooks seamlessly.

---

## 4. Architecture-Dependent Components & Defect Fixed (`ARCH-01`)

### Defect Found & Fixed: **`ARCH-01`** (`sandbox.uc`)
- **Finding:** `sandbox.uc`'s `get_component_info()` previously checked only `fs.stat(bin) != null`. If a user accidentally placed a wrong-architecture ELF binary (e.g., `aarch64` or `mipsel` `nfqws`/`nfqws2` on `x86_64`), `overview` would report `installed: true` and sandbox would attempt to execute it.
- **Fix:** Added non-executing ELF header validation `check_binary_runnable(bin)` in `routex/files/usr/lib/routex/dpi_lab/sandbox.uc` (reads first 20 bytes, parses endianness `e_ident[5]` and `e_machine`, compares against `uname -m` for `x86_64`/`aarch64`/`arm*`/`mips*`/`riscv64`/`i386` with zero fork overhead) and exposed `arch_incompatible` and `reason` in `get_sandbox_status()`.
- **Verification:**
  - `EM_AARCH64` (`183`) placed on `x86_64`: `ok=false, arch_incompatible=true` (`Incompatible ELF architecture (e_machine=183, expected 62 for x86_64)`).
  - `EM_MIPS` (`8`) placed on `x86_64`: `ok=false, arch_incompatible=true` (`Incompatible ELF architecture (e_machine=8, expected 62 for x86_64)`).
  - `EM_X86_64` (`62`) on `x86_64`: `ok=true, arch_incompatible=false`.
  - Wrong-arch `utlscurl` (`EM_AARCH64` on `x86_64`): `utls.uc` returned `available: false, status: "unsupported", fallback: "curl"` (**PASS** on both OpenWrt 24.10.6 and 25.12.3).
  - Missing `nfqws`, `nfqws2`, `utlscurl`, `ciadpi`, `kmod-nft-queue`: RouteX installs cleanly, DPI Lab runs in `unsupported/skipped` mode with zero false `success`.

---

## 5. Untested Architectures (Honest Scope Disclosure)

Runtime execution on **`aarch64_cortex-a53`**, **`armv8` (`aarch64_generic`)**, and **`mipsel_24kc`** is marked **`not_tested`** (NOT substituted with mocks):
- **Required environment:** `qemu-system-aarch64` + OpenWrt `armsr/armv8` VM disk image (or physical `mediatek/filogic` / `aarch64_cortex-a53` router) and `qemu-system-mipsel` + OpenWrt `malta/le` VM disk image (or physical `ramips/mt7621` router).
- **Reason unavailable:** Only `qemu-system-x86_64` and `x86_64` OpenWrt 24.10.6/25.12.3 VM images are provisioned in this WSL environment.
- **Static checks completed instead:** Verified `PKGARCH:=all` / `noarch` packaging, `0` ELF binaries in packages, `0` arch-specific assumptions in `dpi_lab/*.uc`, ELF `e_machine` guard (`ARCH-01`) covering `aarch64`/`arm`/`mips`/`x86_64`, and official OpenWrt 24.10.6 & 25.12.3 feed availability for all 4 architectures.

---

## 6. Regressions & Cleanup

- `test_acl.sh`: **PASS**
- `test_dpi_lab_foundation.sh`: **PASS**
- `test_dpi_lab_transport.sh`: **PASS**
- `test_dpi_lab_media_nodes.sh`: **PASS**
- `test_dpi_lab_chaos_fixes.sh`: **PASS** (`15/15`)
- `test_luci_dpi_lab.mjs` & `test_luci_security.mjs`: **PASS**
- All disposable QEMU VMs and `/tmp/routex-arch-*` artifacts cleaned (`QEMU_CLEAN=0`).
