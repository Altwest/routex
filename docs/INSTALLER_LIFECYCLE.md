# RouteX Installer & Package Lifecycle

> **Scope:** Modular POSIX installer (`install.sh` + `install/*.sh`) and OpenWrt package lifecycle on OpenWrt `24.10.x` (`opkg`) and `25.12.x` (`apk`).

## 1. Supported OpenWrt Versions & Package Managers

| OpenWrt Branch | Package Manager | Package Format | Verified Target |
|---|---|---|---|
| `24.10.x` (tested `24.10.6`, `24.10.5`) | `opkg` | `.ipk` | `x86_64`, `aarch64_generic`, `aarch64_cortex-a53`, `mipsel_24kc` |
| `25.12.x` (tested `25.12.3`) | `apk` | `.apk` | `x86_64`, `aarch64_generic`, `aarch64_cortex-a53`, `mipsel_24kc` |

*Compatibility with OpenWrt branches older than `24.10` or non-standard third-party forks is not tested and not claimed.*

## 2. Modular Installer Architecture

`install.sh` orchestrates 13 POSIX modules under `install/`:
`args.sh`, `version.sh`, `download.sh`, `checksum.sh`, `pkg_detect.sh`, `opkg_backend.sh`, `apk_backend.sh`, `backup.sh`, `forkop.sh`, `routex_install.sh`, `core_select.sh`, `dpi_install.sh`, `rollback.sh`, `verify.sh`, `output.sh` (all BusyBox `ash` and `dash` compatible).

## 3. Security & Integrity Controls

- **Mandatory SHA-256 verification:** Every downloaded package and archive is verified against `SHA256SUMS` before installation.
- **Optional cryptographic signature:** When a trusted signing key is present, `SHA256SUMS.sig` is verified (see [RELEASE_SIGNING.md](RELEASE_SIGNING.md)).
- **Temporary workspace:** Respects `${TMPDIR:-/tmp}` (`${TMPDIR:-/tmp}/routex-install.XXXXXX`) with writability check and `trap` cleanup.
- **No `--allow-unverified` / `--force-depends` bypasses** in standard installation paths.

## 4. `opkg` and `apk` Specific Constraints

- **Downgrade (`opkg`):** Requires `--force-downgrade`; installer verifies actual installed package versions post-install so silent no-ops cannot return `exit 0`.
- **Conflict resolution (`apk`):** Migrating from Trafira removes `luci-i18n-trafira-ru` before `luci-app-trafira` and `trafira` to avoid dependency deadlock.
- **Service user (`apk`):** APK packages include `/lib/apk/packages/routex.rusers` and an idempotent `/lib/functions.sh` fallback to create `routexbyedpi`.
- **Chroot limitation:** In `qemu-user-chroot` without running `procd`/`ubus`, APK `post-install` service hooks are not applicable (`NOT_APPLICABLE`); full-system QEMU or a real router is required to validate live `procd`/`ubus` hooks.

## 5. Offline Install & Mirrors

See [MIRRORS_AND_OFFLINE_INSTALL.md](MIRRORS_AND_OFFLINE_INSTALL.md) for `--offline-dir <dir>` and mirror fallback options.

## 6. Lifecycle Operations

- **Install / Upgrade:** `sh /tmp/routex-install.sh --version <version>`
- **Uninstall (keep config):** `sh /tmp/routex-install.sh --uninstall`
- **Uninstall (purge config):** `sh /tmp/routex-install.sh --uninstall --purge`
- **Rollback:** Pre-install backup of `/etc/config/routex` and installed core state is restored automatically if post-install verification fails.
