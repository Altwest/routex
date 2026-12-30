# Forkop → RouteX Migration Guide

> **Scope:** Actual migration, preview, overwrite protection, and rollback behavior implemented in `install.sh` (`install/forkop.sh`) and `routex/files/usr/lib/routex/config/forkop_migration.uc`.
> For detailed field-by-field mapping and historical test plans, see [FORKOP_MIGRATION.md](FORKOP_MIGRATION.md).

## 1. Migration Workflow

### Step 1: Dry-Run Preview (Read-Only)

```sh
sh /tmp/routex-install.sh --version <version> --preview-forkop
```

- Inspects `/etc/config/forkop` without modifying files, UCI, packages, or services.
- Validates Forkop schema version, sections, URLs, domains, CIDRs, and routing core compatibility before any changes.

### Step 2: Apply Migration

```sh
sh /tmp/routex-install.sh --version <version> --migrate-forkop
```

- Creates a verified pre-migration rollback backup in `/etc/routex/forkop-migration-rollback`.
- Converts subscriptions, servers, DNS, manual domains, CIDRs, community lists, custom URL lists, and core settings into `/etc/config/routex`.
- Validates the generated routing core configuration (`sing-box check` / `tachyon-core check`) before finalizing.

## 2. Overwrite Protection (Actual Behavior)

- **Safe refusal by default:** If RouteX is already installed and `/etc/config/routex` already exists, running `--migrate-forkop` exits safely with code `2` without overwriting `/etc/config/routex` or losing user settings.
- **Explicit forced overwrite:** Only when explicitly requested via `--force-migrate-forkop` does the installer overwrite an existing `/etc/config/routex`, after emitting a warning and saving a fresh rollback backup.

## 3. Rollback

```sh
routex migrate_forkop rollback
```

- Restores `/etc/config/forkop`, `/etc/config/routex`, and pre-migration service state byte-for-byte from `/etc/routex/forkop-migration-rollback` (with backwards compatibility for legacy `/etc/routex/forkop-rollback`).
- Verifies backup integrity before modifying live configs; returns a non-zero exit code if the backup is missing or corrupted.

## 4. Verification

Automated regression suites:
- `tests/test_forkop_migration.sh`
- `tests/test_forkop_install.sh`
- `tests/test_forkop_p1_p2_p3.sh` (34 checks covering overwrite protection, `--force-migrate-forkop`, rollback integrity, and `TMPDIR`)
