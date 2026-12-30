# RouteX Architecture

> **Scope:** Actual runtime architecture of RouteX (`3.2.24` candidate) on OpenWrt `24.10.x` (`opkg`) and `25.12.x` (`apk`).

## 1. High-Level Overview

RouteX is a modular OpenWrt routing manager written primarily in `ucode` (`/usr/lib/routex/`), paired with a POSIX shell installer (`install.sh` + `install/*.sh`), procd init integration (`/etc/init.d/routex`), and a LuCI frontend (`luci-app-routex`).

```text
LuCI (luci-app-routex) / CLI (/usr/bin/routex, /usr/bin/routex-read)
        │
        ▼
Orchestration & Validation
  ├── config/validator.uc, config/connections.uc, config/forkop_migration.uc
  ├── components/updates.uc (scheduler, list_update, subscription_update, component_update)
  ├── components/action.uc (package_transaction, core_switch, component_lifecycle, backup/verify)
  └── service/lifecycle.uc, service/state.uc, service/resource_manager.uc
        │
        ├──► Routing Core Config Generator (singbox/generator.uc + 10 submodules)
        │       └── singbox/core_registry.uc & core_probe.uc (sing-box / tachyon-core)
        ├──► Subscription Pipeline (subscription/cache.uc + transport, stage, parser, probe, publish)
        ├──► nftables Publication (nft/apply.uc + exec, transaction, set_builder, shadow_publish, verify)
        └──► Diagnostics & DPI Lab (diagnostics/runtime.uc, diagnostics/status.uc, dpi_lab/*)
```

## 2. Core Runtime Modules

| Layer | Modules (`routex/files/usr/lib/routex/`) | Responsibility |
|---|---|---|
| Core utilities | `core/common.uc`, `core/constants.uc`, `core/uci.uc`, `core/ip.uc`, `core/url.uc` | UCI access, IP/URL parsing, shared constants |
| Configuration | `config/validator.uc`, `config/connections.uc`, `config/rule.uc`, `config/alice.uc`, `config/migration.uc`, `config/forkop_migration.uc` | Schema validation, section normalization, migrations |
| Routing core & generator | `singbox/generator.uc`, `singbox/core_probe.uc`, `singbox/core_registry.uc`, `singbox/core_capabilities.uc`, `singbox/model.uc`, `singbox/dns_generator.uc`, `singbox/fakeip_generator.uc`, `singbox/inbound_generator.uc`, `singbox/outbound_generator.uc`, `singbox/ruleset_generator.uc`, `singbox/route_generator.uc`, `singbox/config_verify.uc`, `singbox/json_renderer.uc` | Unified capability probing, deterministic JSON generation, structural and capability verification |
| Subscriptions | `subscription/cache.uc`, `subscription/transport.uc`, `subscription/cache_store.uc`, `subscription/subscription_stage.uc`, `subscription/subscription_probe.uc`, `subscription/subscription_publish.uc`, `subscription/parser.uc` (+ 10 `parser_*.uc` submodules) | Atomic download, staging, multi-protocol parsing, health probing, generation-aware publish & rollback |
| Updates & components | `components/updates.uc`, `components/update_scheduler.uc`, `components/list_update.uc`, `components/subscription_update.uc`, `components/component_update.uc`, `components/update_lock.uc`, `components/update_retry.uc`, `components/action.uc`, `components/package_transaction.uc`, `components/core_switch.uc`, `components/component_lifecycle.uc`, `components/action_backup.uc`, `components/action_verify.uc` | Scheduled/manual updates, `opkg`/`apk` package transactions, routing core switch, DPI component lifecycle |
| nftables | `nft/apply.uc`, `nft/exec.uc`, `nft/transaction.uc`, `nft/set_builder.uc`, `nft/shadow_publish.uc`, `nft/section_replace.uc`, `nft/runtime_builder.uc`, `nft/verify.uc`, `nft/stream_load.sh` | Shadow-set staging, atomic `nft -f -` publication, streaming CIDR load |
| Service & resources | `service/lifecycle.uc`, `service/state.uc`, `service/runtime_dir_lock.uc`, `service/list_generation.uc`, `service/list_diagnostics.uc`, `service/resource_manager.uc`, `service/ui.uc` | procd lifecycle, lock serialization, generation state, structured diagnostics, disk/RAM/cleanup limits |
| Diagnostics & DPI Lab | `diagnostics/runtime.uc`, `diagnostics/status.uc`, `dpi_lab/*` | Runtime checks, `global_check`, isolated DPI Lab sandbox |

## 3. Configuration Flow

1. User edits UCI (`/etc/config/routex`) via LuCI or CLI.
2. `config/validator.uc` validates sections, domains, CIDRs, URLs, detours, and download targets.
3. `singbox/core_registry.uc` supplies active core capabilities (`tachyon-core` or `sing-box`).
4. `singbox/generator.uc` builds the deterministic JSON config via its 10 acyclic submodules and runs `singbox/config_verify.uc`.
5. Routing core validates the rendered JSON (`<binary> check -c <path>`) before live activation.
6. `nft/apply.uc` publishes `RouteXTable` sets atomically via shadow sets.
7. `service/lifecycle.uc` reloads/restarts the service under procd.

## 4. Rollback Model

- **List updates:** Previous `applied` generation and live `RouteXTable` sets remain untouched until staging, validation, and atomic switch succeed (see [UPDATE_PIPELINE.md](UPDATE_PIPELINE.md) and [NFT_PUBLICATION.md](NFT_PUBLICATION.md)).
- **Subscriptions:** Active `<id>.json` and rollback `<id>.prev.json` are stored atomically in `/etc/routex/subscription-cache`; failed download/parse/probe never overwrites active cache.
- **Core switch:** Incompatible target cores are rejected before stopping the running core (see [CORE_COMPATIBILITY.md](CORE_COMPATIBILITY.md)).
- **Packages & Forkop migration:** Pre-change backups are verified before rollback (see [INSTALLER_LIFECYCLE.md](INSTALLER_LIFECYCLE.md) and [MIGRATION_FORKOP.md](MIGRATION_FORKOP.md)).

## 5. LuCI, CLI, and Backend Interaction

- **Read-only boundary:** `/usr/bin/routex-read` exposes an allowlist of read-only diagnostic and status calls (including masked config export and DPI Lab overview).
- **Mutating boundary:** `/usr/bin/routex` executes privileged operations (`start`, `reload`, `list_update`, `component_action`, `migrate_forkop`), governed by LuCI RPCD ACL separation.
- **LuCI diagnostics:** `luci-app-routex/src/update-diagnostics.js` consumes `service/list_diagnostics.uc` (`ui-summary`) and `service/list_generation.uc` (`status-json`) to render structured operation state and errors without exposing secrets.

## 6. Related Documents

- [RUNTIME_STATE.md](RUNTIME_STATE.md)
- [UPDATE_PIPELINE.md](UPDATE_PIPELINE.md)
- [NFT_PUBLICATION.md](NFT_PUBLICATION.md)
- [LOCK_POLICY.md](LOCK_POLICY.md)
- [CORE_COMPATIBILITY.md](CORE_COMPATIBILITY.md)
- [OPERATIONS_RUNBOOK.md](OPERATIONS_RUNBOOK.md)
