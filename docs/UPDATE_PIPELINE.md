# RouteX Update Pipeline

> **Scope:** Generation-based list and subscription update lifecycle implemented in `components/updates.uc`, `components/list_update.uc`, `components/subscription_update.uc`, `service/list_generation.uc`, and `service/list_diagnostics.uc`.

## 1. Generation State Machine

Every update operation tracks explicit generations in `/etc/routex/list-generation-state.json`:

```text
desired
  → staged
  → validated
  → published   (nft_published)
  → reloaded    (service_reloaded)
  → applied
```

Failure branch at any stage:

```text
failed
  → rollback
  → previous generation remains active
```

## 2. Stage Responsibilities

| Stage | Responsibility | On Failure |
|---|---|---|
| `desired` | Assigns unique `generation_id`, computes deterministic `config_hash` over sanitized sections/sources/rulesets, records `previous_generation_id` | Operation aborted before any mutation |
| `staged` | Pre-checks disk space and available RAM (`resource_manager.uc`), downloads outside locks into per-operation staging files, checks size limits and encoding | Marks `failed`, cleans temp/stage files; `applied` unchanged |
| `validated` | Parses and validates ruleset/subscription syntax, schemas, and core compatibility | Marks `failed` (`validation_failed` / `parse_failed`); `applied` unchanged |
| `published` (`nft_published`) | Acquires lock, publishes new nft sets via shadow generation (`nft/shadow_publish.uc`) | Deletes shadow sets, preserves live sets, marks `failed` with `rollback=success` |
| `reloaded` (`service_reloaded`) | Reloads routing service under procd and verifies runtime health | Rolls back to previous working state, marks `failed` |
| `applied` | Promotes generation to `applied` **only** if `validation_result == "ok"` and `nft_result == "ok"` (and reload `ok`/`skipped`) | Promotion invariant rejects incomplete generations |

## 3. Structured Diagnostics Format

Every failure records a sanitized, secret-free record in `/etc/routex/list-diagnostics.json` and `logread`:

```text
operation_id=<component>-<epoch>-<seq>
component=lists|subscriptions|components
section=<section-name>
stage=download|checksum|parse|validate|stage|lock_wait|nft_publish|service_reload|rollback|cleanup
attempt=<n>
exit_code=<int>
reason=source_unavailable|download_timeout|checksum_mismatch|parse_failed|validation_failed|lock_timeout|nft_command_failed|nft_timeout|reload_failed|rollback_failed|cleanup_failed|state_corrupted|insufficient_space|insufficient_memory|oversize
rollback=success|failed|not_needed
generation_id=<gen-id>
```

## 4. Retry & Backoff Policy

- Transient download/network/timeout errors retry with bounded attempts and backoff (`components/update_retry.uc`) while preserving the same `operation_id` and incrementing `attempt`.
- Deterministic client/validation errors (`400`/`401`/`403`/`404`, `oversize`, `insufficient_space`, `insufficient_memory`) fail fast without wasting retries.
- Partial downloads and failed staging artifacts are deleted immediately and never promoted to active.
