# RouteX Release Checklist

> **Scope:** Release readiness gate for RouteX `3.2.24` and subsequent releases. Supersedes legacy per-version checklists (such as `docs/release-3.2.22-checklist.md`).

## 1. Version & Metadata Consistency

- [ ] Target version (`<version>`, e.g., `3.2.24`) matches across:
  - `CHANGELOG.md`
  - `routex/Makefile` and `luci-app-routex/Makefile`
  - `install.sh` / `install/version.sh`
  - `README.md` (updated when the GitHub Release is published)
- [ ] No hardcoded stale version strings in `.github/workflows/ci.yml` or `.github/workflows/build.yml` (`scripts/ci-version.sh` resolves tag / `workflow_dispatch` input dynamically).

## 2. Static & Host Verification

- [ ] `git diff --check` passes with 0 errors.
- [ ] `sh -n` and `shellcheck -s dash` pass for `install.sh`, `install/*.sh`, `build.sh`, and `tests/*.sh`.
- [ ] `ucode -c -o /dev/null` passes for all `routex/files/usr/lib/routex/**/*.uc` modules.
- [ ] LuCI bundle check passes (`node luci-app-routex/scripts/build-luci-main.mjs --check`) and all `tests/test_luci_*.mjs` pass.
- [ ] Host regression suites pass:
  - `test_install.sh`, `test_install_modules.sh`, `test_mirrors_and_offline.sh`
  - `test_forkop_migration.sh`, `test_forkop_install.sh`, `test_forkop_p1_p2_p3.sh`
  - `test_list_update_lock.sh`, `test_list_generation_state.sh`, `test_list_diagnostics.sh`, `test_lock_concurrency.sh`
  - `test_nft_shadow_negative.sh`, `test_nft_streaming.sh`
  - `test_core_compatibility.sh`, `test_singbox_generator_modules.sh`
  - `test_subscription_cache_modules.sh`, `test_subscription_parser_modules.sh`
  - `test_action_modules.sh`, `test_resource_management.sh`, `test_harness_self.sh`
  - `test_dpi_lab_*.sh`, `test_rulesets_security.sh`, `test_ci_version_propagation.sh`

## 3. Reproducible Build & Signing

- [ ] Two independent builds with the same `SOURCE_DATE_EPOCH` produce byte-identical `.ipk`, `.apk`, `SHA256SUMS`, and `release.json` (`scripts/verify-reproducible-build.sh`).
- [ ] `sha256sum -c SHA256SUMS` passes.
- [ ] Release manifest signing and tamper tests pass (see [RELEASE_SIGNING.md](RELEASE_SIGNING.md)).

## 4. Runtime & Multi-Arch Verification

- [ ] OpenWrt `24.10.6` (`opkg`) and `25.12.3` (`apk`) disposable QEMU VMs pass install, upgrade/downgrade, `reload`/`restart`/`enable`, cold reboot, and soak tests (`tests/test_soak_runtime.sh`).
- [ ] Nightly multi-arch smoke (`scripts/nightly-multiarch-smoke.sh`) passes across all 6 environments (`aarch64_generic`, `mipsel_24kc`, `aarch64_cortex-a53` on `24.10.6` and `25.12.3`).
- [ ] GitHub Actions CI (`ci.yml`) and nightly workflow (`nightly-runtime.yml`) are green on the release commit.

## 5. Security & Clean Tree Gate

- [ ] No secrets, tokens, private keys, passwords, internal IPs, or local user paths in tracked files or docs.
- [ ] Security boundary (LuCI ACL, `routex-read` allowlist, firewall/nft invariants, SHA-256 verification) verified intact.
- [ ] Working tree is clean (no untracked previews, temporary builds, or stray artifacts) before tagging and publishing.

## 6. Explicit Release Limitations (Documented Honestly)

- Physical router testing with live ISP DPI traffic is separate from automated QEMU CI; untested hardware/ISP combinations must not be claimed as verified.
- `qemu-user-chroot` validates userspace only (`procd`/`ubus`/`NFQUEUE` are `NOT_APPLICABLE` in chroot and verified in full-system QEMU).
