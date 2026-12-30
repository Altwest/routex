# RouteX nftables Publication

> **Scope:** Two-phase shadow-set publication and atomic live switch implemented in `nft/apply.uc`, `nft/shadow_publish.uc`, `nft/transaction.uc`, `nft/set_builder.uc`, `nft/verify.uc`, `nft/exec.uc`, and `nft/stream_load.sh`.

## 1. Core Invariant

**Live `RouteXTable` sets are never flushed outside an atomic `nft -f -` transaction.**
If staging, element population, verification, or the final atomic switch fails, the previously active sets remain intact and continue routing traffic.

## 2. Two-Phase Shadow Publication

```text
Phase 1 (Shadow Staging — live sets untouched)
  1. Create temporary shadow sets in inet RouteXTable
  2. Populate shadow sets inside an atomic transaction (with timeout & byte budget)
  3. Verify shadow sets exist and are readable (nft/verify.uc)

Phase 2 (Atomic Live Switch — single nft -f - transaction)
  1. Flush live sets
  2. Populate live sets with verified elements
  3. Delete shadow sets
```

## 3. Retry and Rollback Behavior

- **Phase 1 failure (create/populate/verify):** Live sets were never modified. Shadow sets are cleaned up via `cleanup_shadow_sets()`. Returns `ok: false` with `stage: "shadow_prepare"` or `"shadow_verify"`.
- **Phase 2 first-attempt failure:** Logs structured warning (`stage=atomic_switch reason=first_attempt_failed`) and performs **one** safe atomic retry of the full Phase 2 transaction.
- **Phase 2 retry failure:** Kernel aborts the failed `nft -f -` transaction atomically (old live sets remain unchanged), `cleanup_shadow_sets()` removes shadow sets, and the caller records `rollback=success` with `reason=nft_command_failed` or `nft_timeout`.

## 4. Large CIDR Streaming

- Large IPv4/IPv6 CIDR lists (e.g., `legiz_rknasnblock`, `legiz_discord_voice`, 50 000+ entries) are streamed via BusyBox `awk` directly into `nft -f -` (`nft/stream_load.sh`) to avoid `E2BIG` argument-length limits and eliminate per-element `nft` invocations.

## 5. Covered Negative Scenarios

Verified by `tests/test_nft_shadow_negative.sh` and `tests/test_nft_streaming.sh`:
- shadow set creation failure;
- element insertion failure;
- shadow verification failure;
- Phase 2 switch failure (with successful retry and double-failure rollback);
- `nft` command timeout;
- malformed/empty ruleset;
- parallel updates to the same section (serialized by lock) and different sections (isolated).
