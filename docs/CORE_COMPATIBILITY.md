# RouteX Core Compatibility & Capability Registry

> **Scope:** Unified routing core probing, capability matrix, and pre-switch compatibility checks implemented in `singbox/core_probe.uc`, `singbox/core_registry.uc`, `singbox/core_capabilities.uc`, and `components/core_switch.uc`.

## 1. Unified Capability Registry

All backend modules (`singbox/generator.uc`, `singbox/config_verify.uc`, `components/core_switch.uc`, `config/validator.uc`, `diagnostics/runtime.uc`) consume a single registry (`singbox/core_registry.uc`).

### Registry Schema (`schema_version: 1`)

- **Identity & runtime:** `core_name`, `engine`, `variant`, `binary_path`, `package_name`, `version`, `package_version`, `architecture`, `config_check_command`, `tags`, `ok`, `error`, `error_message`, `cache_hit`.
- **Capability flags:** `supports_xhttp`, `supports_grpc`, `supports_websocket`, `supports_reality`, `supports_wireguard`, `supports_amneziawg`, `supports_hysteria2`, `supports_tuic`, `supports_warp`, `supports_tailscale`, `supports_rule_set`, `supports_fakeip`, `supports_dns_failover`, `supports_vless_encryption`, `legacy_independent_cache`.

### Caching & Invalidation

- Probe results are cached in `/var/run/routex/core-capabilities.json` (non-sensitive metadata only; zero secrets or UCI content).
- Every lookup validates the live binary fingerprint (`binary_path`, `size`, `mtime`, `sha256`, `variant_marker`, `package_version`). Any binary upgrade, variant switch, or deletion automatically invalidates the cache.
- `components/action.uc` and `components/core_switch.uc` also explicitly call `invalidate_cache()` on every core install, switch, or rollback.

## 2. Supported Cores & Capability Matrix

| Feature | `tachyon-core` (`0.7.7`) | `sing-box-extended` | Stock `sing-box` (`>= 1.12`) | `sing-box-tiny` (`>= 1.12`) |
|---|---|---|---|---|
| `xhttp` transport | Yes | Yes | No | No |
| VLESS PQ encryption | Yes | Yes | No | No |
| `grpc` / `websocket` | Yes | Yes | Yes | Yes |
| TLS `reality` | Yes | Yes | Yes (with `with_utls`) | Tag-dependent |
| `wireguard` / `warp` | Yes | Yes | Yes | No |
| `amneziawg` | Yes | Yes | No | No |
| `hysteria2` / `tuic` | Yes | Yes | Yes (with `with_quic`) | No (unless `with_quic`) |
| `tailscale` | Yes | Yes | Only if `with_tailscale` tag | No |
| `rule_set` / `FakeIP` / `DNS failover` | Yes | Yes | Yes | Yes |

*Note: Actual capability detection for `sing-box` inspects real build `Tags:` from `<binary> version` rather than assuming static defaults.*

## 3. Probe Error Classification

- `missing_core` — binary not found.
- `corrupt_binary` — empty file, non-executable, or non-zero exit from `<binary> version`.
- `unsupported_arch` — unrecognized architecture or host/candidate mismatch.
- `unknown_version` — binary output does not contain a parseable version.

## 4. Pre-Switch Gate and Automatic Rollback

When switching cores, `core_registry.guard_core_switch(target_opts, active_config, current_caps)` evaluates the candidate core against the active configuration **before stopping the running core**:

1. If the active configuration uses a feature unsupported by the target core (e.g., `xhttp` when switching from `tachyon-core` to stock `sing-box`), the switch is rejected with `allow_switch=false`, `stop_active_core=false`, `active_preserved=true`.
2. If a package install or post-switch `<binary> check -c` fails, `components/action.uc` restores the backed-up binary, variant marker, and configuration automatically.

## 5. Verification

CLI inspection:

```sh
ucode -L /usr/lib/routex /usr/lib/routex/diagnostics/runtime.uc get-core-capabilities
```

Automated test suite: `tests/test_core_compatibility.sh` (verified on Ubuntu host and OpenWrt `24.10.6` / `25.12.3` QEMU VMs).
