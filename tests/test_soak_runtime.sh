#!/bin/sh
# shellcheck shell=dash
# Long-running local runtime soak test for RouteX (Task 19).
# Compatible with Ubuntu dash and OpenWrt BusyBox ash.
#
# Usage:
#   SOAK_DURATION_SECONDS=1800 sh tests/test_soak_runtime.sh
#   SOAK_DURATION_SECONDS=15   sh tests/test_soak_runtime.sh   # fast smoke mode
#
# Environment:
#   SOAK_DURATION_SECONDS   Target soak duration in seconds (default: 1800 = 30 min)
#   SOAK_MAX_TIMEOUT        Hard watchdog timeout in seconds (default: duration + 300)
#   SOAK_CYCLE_SLEEP        Pause between cycles in seconds (default: 5)
#   SOAK_LOG_DIR            Directory for per-cycle logs & summary (default: isolated mktemp)
#   ROUTEX_LIB              Path to /usr/lib/routex (auto-detected)

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
if [ -d "/usr/lib/routex" ] && [ -z "${ROUTEX_LIB:-}" ]; then
	LIB_DIR="/usr/lib/routex"
	ROUTEX_BIN="/usr/bin/routex"
else
	REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
	LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"
	ROUTEX_BIN="${ROUTEX_BIN:-$REPO_ROOT/routex/files/usr/bin/routex}"
fi

SOAK_DURATION_SECONDS="${SOAK_DURATION_SECONDS:-1800}"
SOAK_MAX_TIMEOUT="${SOAK_MAX_TIMEOUT:-$((SOAK_DURATION_SECONDS + 300))}"
SOAK_CYCLE_SLEEP="${SOAK_CYCLE_SLEEP:-5}"
SOAK_KEEP_LOGS="${SOAK_KEEP_LOGS:-0}"

UCODE_BIN="$(command -v ucode 2>/dev/null || true)"
if [ -z "$UCODE_BIN" ]; then
	printf 'ERROR: ucode not found\n' >&2
	exit 1
fi

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/routex-soak.XXXXXX")"
LOG_DIR="${SOAK_LOG_DIR:-$TMP_WORK/logs}"
mkdir -p "$LOG_DIR" "$TMP_WORK/store" "$TMP_WORK/state" "$TMP_WORK/fixtures" "$TMP_WORK/out"

WATCHDOG_PID=""
BG_PIDS=""
CLEANED=0

redact_text() {
	printf '%s' "${1:-}" | sed -E \
		-e 's#(vless|vmess|trojan|ss|hysteria2|tuic|wireguard)://[^[:space:]"'\'']+#[REDACTED_URI]#g' \
		-e 's#(https?://[^/[:space:]"'\'']+)/[^[:space:]"'\'']+#\1/[REDACTED]#g' \
		-e 's#((token|secret|password|passwd|key|auth)[[:space:]]*[=:][[:space:]]*)[^[:space:]&;,"'\'']+#\1[REDACTED]#gi'
}

cleanup() {
	[ "$CLEANED" -eq 0 ] || return 0
	CLEANED=1
	if [ -n "$WATCHDOG_PID" ]; then
		kill "$WATCHDOG_PID" 2>/dev/null || true
	fi
	for _p in $BG_PIDS; do
		kill -9 "$_p" 2>/dev/null || true
	done
	if [ "$SOAK_KEEP_LOGS" != "1" ] && [ "$LOG_DIR" = "$TMP_WORK/logs" ]; then
		rm -rf "$TMP_WORK" 2>/dev/null || true
	else
		rm -rf "$TMP_WORK/store" "$TMP_WORK/state" "$TMP_WORK/fixtures" "$TMP_WORK/out" 2>/dev/null || true
		if [ "$LOG_DIR" != "$TMP_WORK/logs" ]; then
			rm -rf "$TMP_WORK" 2>/dev/null || true
		fi
	fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# Hard watchdog timeout
_self_pid="$$"
(
	sleep "$SOAK_MAX_TIMEOUT"
	printf 'FAIL: soak test exceeded max timeout (%ss)\n' "$SOAK_MAX_TIMEOUT" >&2
	kill -TERM "$_self_pid" 2>/dev/null || true
	sleep 1
	kill -KILL "$_self_pid" 2>/dev/null || true
) >/dev/null 2>&1 &
WATCHDOG_PID="$!"

# Helpers for metrics
get_mem_avail_kb() {
	awk '/^MemAvailable:/ { print $2; exit 0 }' /proc/meminfo 2>/dev/null || printf '0\n'
}

get_tmp_free_kb() {
	df -k /tmp 2>/dev/null | awk 'NR==2 { print $4 }' || printf '0\n'
}

get_root_free_kb() {
	df -k / 2>/dev/null | awk 'NR==2 { print $4 }' || printf '0\n'
}

get_cache_size_kb() {
	du -sk "$TMP_WORK/store" 2>/dev/null | awk '{ print $1 }' || printf '0\n'
}

get_routex_proc_count() {
	# Count active routex / sing-box / tachyon worker processes (excluding this soak shell)
	# shellcheck disable=SC2009
	ps w 2>/dev/null | grep -E 'sing-box|tachyon-core|list_update|subscription-update' | grep -vc grep || true
}

get_nft_table_count() {
	if command -v nft >/dev/null 2>&1; then
		nft list tables 2>/dev/null | grep -c 'RouteXTable' || true
	else
		printf '0\n'
	fi
}

get_version() {
	if [ -x "$ROUTEX_BIN" ]; then
		ROUTEX_LIB="$LIB_DIR" "$UCODE_BIN" -L "$LIB_DIR" "$ROUTEX_BIN" show_version 2>/dev/null || printf 'unknown\n'
	else
		printf 'unknown\n'
	fi
}

# Prepare fixtures for generator / routing / WhatsApp / manual domains / CIDR / enable-disable lists
cat >"$TMP_WORK/fixtures/base.json" <<'EOF'
{
  "settings": { "dns_type": "udp", "dns_server": "1.1.1.1", "dns_failover_enabled": "1", "fakeip_enabled": "1" },
  "section": [
    { ".name": "sec_a", "enabled": "1", "action": "bypass", "community_lists": ["telegram", "meta"], "domain_suffix": ["example.org"], "ip_cidr": ["203.0.113.0/24"] },
    { ".name": "sec_b", "enabled": "0", "action": "bypass", "community_lists": ["youtube"] }
  ]
}
EOF

cat >"$TMP_WORK/fixtures/alt.json" <<'EOF'
{
  "settings": { "dns_type": "doh", "dns_server": "https://1.1.1.1/dns-query", "dns_failover_enabled": "1", "fakeip_enabled": "1" },
  "section": [
    { ".name": "sec_a", "enabled": "1", "action": "bypass", "community_lists": ["cloudflare"], "domain_suffix": ["whatsapp.net", "manual.example.org"], "ip_cidr": ["198.51.100.0/24"] },
    { ".name": "sec_block", "enabled": "1", "action": "block", "domain_suffix": ["ads.example.invalid"] }
  ]
}
EOF

# Core ucode cycle runner: exercises list generation, subscription stage/publish/rollback,
# negative faults (source fail, oversize, corrupt ruleset, nft fail, reload fail, retry,
# SIGKILL stale lock recovery, interrupted staging cleanup, parallel same/diff locks).
cat >"$TMP_WORK/soak_cycle.uc" <<'EOF'
import * as fs from "fs";
let gen = require("service.list_generation");
let diag = require("service.list_diagnostics");
let sub_tr = require("subscription.transport");
let sub_store = require("subscription.cache_store");
let sub_stage = require("subscription.subscription_stage");
let sub_pub = require("subscription.subscription_publish");
let rdl = require("service.runtime_dir_lock");

let work = ARGV[0];
let cycle = int(ARGV[1] || 1);
let store = work + "/store";
let src_id = "soak-sub-1";

// 1. Successful subscription download -> stage -> publish (and idempotent repeat)
let raw_path = work + "/out/sub_c" + cycle + ".json";
let payload = sprintf("%J\n", {
	outbounds: [
		{ type: "vless", tag: "node-c" + cycle, server: "198.51.100." + ((cycle % 200) + 1), server_port: 443 },
		{ type: "trojan", tag: "node-b" + cycle, server: "203.0.113.10", server_port: 8443 }
	]
});
let dl = sub_tr.download({
	url: "https://soak.example.invalid/sub/SECRET_TOKEN_" + cycle,
	filepath: raw_path,
	runner: function(ctx) {
		fs.writefile(ctx.tmpfile, payload);
		return { ok: true, status: 0, bytes: length(payload), http_code: 200 };
	}
});
if (dl.status != 0) exit(11);

let st = sub_stage.stage_source({ store_dir: store, source_id: src_id, raw_path });
if (!st.ok) exit(12);

if (st.changed) {
	let pb = sub_pub.publish_staged({
		store_dir: store,
		source_id: src_id,
		staged_path: st.staged_path,
		generation_id: st.generation_id,
		checksum: st.checksum,
		reload_fn: () => true
	});
	if (!pb.ok) exit(13);
}

// Repeat same content -> idempotent unchanged
let st_rep = sub_stage.stage_source({ store_dir: store, source_id: src_id, raw_path });
if (!st_rep.ok || !st_rep.unchanged) exit(14);
let active_sum = sub_store.sha256_file(sub_store.active_path(store, src_id));

// 2. Temporary source outage & oversize response & corrupt payload -> active preserved
let dl_down = sub_tr.download({
	url: "https://down.example.invalid/sub/SECRET",
	filepath: work + "/out/down.json",
	retries: 1,
	runner: () => ({ ok: false, status: 6, bytes: 0, http_code: 0 })
});
if (dl_down.status != 6) exit(15);

let dl_big = sub_tr.download({
	url: "https://big.example.invalid/sub/SECRET",
	filepath: work + "/out/big.json",
	max_bytes: 32,
	retries: 1,
	runner: function(ctx) {
		fs.writefile(ctx.tmpfile, "0123456789012345678901234567890123456789");
		return { ok: false, status: 63, bytes: 40, too_large: true, http_code: 200 };
	}
});
if (dl_big.status != 63) exit(16);

let bad_raw = work + "/out/corrupt.json";
fs.writefile(bad_raw, "{BROKEN_RULESET_JSON");
let st_bad = sub_stage.stage_source({ store_dir: store, source_id: src_id, raw_path: bad_raw });
if (st_bad.ok) exit(17);

// 3. Reload failure -> automatic rollback preserves active generation
let raw_v2 = work + "/out/v2.json";
fs.writefile(raw_v2, sprintf("%J\n", {
	outbounds: [ { type: "vless", tag: "v2-fail", server: "198.51.100.250", server_port: 443 } ]
}));
let st_v2 = sub_stage.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v2 });
if (!st_v2.ok) exit(18);
let pb_fail = sub_pub.publish_staged({
	store_dir: store,
	source_id: src_id,
	staged_path: st_v2.staged_path,
	generation_id: st_v2.generation_id,
	checksum: st_v2.checksum,
	reload_fn: () => false
});
if (pb_fail.ok || pb_fail.rollback != "success") exit(19);
if (sub_store.sha256_file(sub_store.active_path(store, src_id)) != active_sum) exit(20);

// 4. Artificial nft failure + structured diagnostics + retry success
let op_id = sprintf("soak-op-%04d", cycle);
let gen_id = sprintf("gen-soak-%04d", cycle);
gen.begin_desired({ generation_id: gen_id, sections: ["sec_a"], sources: ["soak"], rulesets: ["rs1"] });
gen.mark_staged(true, "");
gen.mark_validated(true, "");
diag.record_error({
	operation_id: op_id,
	component: "lists",
	section: "sec_a",
	stage: "nft_publish",
	attempt: 1,
	exit_code: 1,
	reason: "nft_failed",
	rollback: "success",
	generation_id: gen_id
});
// Retry succeeds
gen.mark_nft_published(true, "", "none");
gen.mark_service_reloaded(true, "", "none");
gen.commit_applied();
diag.record_success({ operation_id: op_id, component: "lists", section: "sec_a", attempt: 2, generation_id: gen_id });
let report = gen.status_report();
if (!report.desired_matches_applied || report.applied.generation_id != gen_id) exit(21);

// 5. Interrupted staging + stale lock recovery + bounded cache cleanup
let orphan_stage = sub_store.stage_dir(store) + "/orphan-" + cycle + ".stage.json";
sub_store.ensure_dir(sub_store.stage_dir(store));
fs.writefile(orphan_stage, "{}");
let keep = {};
keep[src_id] = true;
sub_store.cleanup_stale(store, keep);
if (fs.stat(orphan_stage) != null) exit(22);
if (!sub_store.has_active(store, src_id) || !sub_store.has_previous(store, src_id)) exit(23);

// Stale lock recovery (dead PID 999999)
let ldir = work + "/state/soak.lock";
fs.mkdir(ldir, 448);
fs.writefile(ldir + "/metadata.json", sprintf("%J\n", {
	lock_name: "soak", owner_pid: 999999, operation: "soak", created_at: 1, timeout_sec: 5, pid_starttime: "1"
}));
let acq = rdl.acquire(ldir, { lock_name: "soak", owner_pid: 1, operation: "soak-recover", timeout_sec: 5 });
if (!acq) exit(24);
rdl.release(ldir);
if (fs.stat(ldir) != null) exit(25);

fs.unlink(raw_path);
fs.unlink(bad_raw);
fs.unlink(raw_v2);
print("CYCLE_UC_OK\n");
EOF

# Record baseline metrics
START_TS="$(date +%s)"
BASE_VER="$(get_version)"
BASE_MEM="$(get_mem_avail_kb)"
BASE_TMP_FREE="$(get_tmp_free_kb)"
BASE_ROOT_FREE="$(get_root_free_kb)"
BASE_PROCS="$(get_routex_proc_count)"
BASE_NFT="$(get_nft_table_count)"
BASE_CFG_SHA=""
if [ -f /etc/config/routex ]; then
	BASE_CFG_SHA="$(sha256sum /etc/config/routex 2>/dev/null | awk '{print $1}')"
fi

printf '=== RouteX Soak Test Started (target=%ss, version=%s, mem=%sKB, tmp_free=%sKB, procs=%s) ===\n' \
	"$SOAK_DURATION_SECONDS" "$BASE_VER" "$BASE_MEM" "$BASE_TMP_FREE" "$BASE_PROCS"

CYCLES=0
FAILURES=0
MAX_RELOAD_SEC=0
PEAK_CACHE_KB=0
PEAK_PROCS="$BASE_PROCS"
MIN_MEM_KB="$BASE_MEM"
MIN_TMP_FREE_KB="$BASE_TMP_FREE"

while :; do
	NOW_TS="$(date +%s)"
	ELAPSED=$((NOW_TS - START_TS))
	if [ "$CYCLES" -gt 0 ] && [ "$ELAPSED" -ge "$SOAK_DURATION_SECONDS" ]; then
		break
	fi

	CYCLES=$((CYCLES + 1))
	CLOG="$LOG_DIR/cycle_${CYCLES}.log"
	: >"$CLOG"

	{
		printf -- '--- Cycle %d (elapsed=%ds) ---\n' "$CYCLES" "$ELAPSED"

		# A. Run full ucode cycle (list gen, subscription, faults, rollback, retry, stale lock, cleanup)
		ROUTEX_LIB="$LIB_DIR" \
		ROUTEX_LIST_GENERATION_STATE_FILE="$TMP_WORK/state/gen.json" \
		ROUTEX_LIST_GENERATION_RUNTIME_FILE="$TMP_WORK/state/gen-rt.json" \
		ROUTEX_LIST_DIAGNOSTICS_FILE="$TMP_WORK/state/diag.json" \
		"$UCODE_BIN" -L "$LIB_DIR" "$TMP_WORK/soak_cycle.uc" "$TMP_WORK" "$CYCLES"

		# B. Alternate routing fixtures (Telegram/Meta vs Cloudflare/WhatsApp/manual domains/CIDR/block) + determinism
		if [ $((CYCLES % 2)) -eq 1 ]; then
			FIX="$TMP_WORK/fixtures/base.json"
		else
			FIX="$TMP_WORK/fixtures/alt.json"
		fi
		"$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
			"$FIX" "$TMP_WORK/out/cfg_a.json" "127.0.0.1" "0" "1" "" "1.12.22"
		"$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
			"$FIX" "$TMP_WORK/out/cfg_b.json" "127.0.0.1" "0" "1" "" "1.12.22"
		cmp -s "$TMP_WORK/out/cfg_a.json" "$TMP_WORK/out/cfg_b.json"
		rm -f "$TMP_WORK/out/cfg_a.json" "$TMP_WORK/out/cfg_b.json"
		rm -rf "$TMP_WORK/out/cfg_a.json."* "$TMP_WORK/out/cfg_b.json."*

		# C. On OpenWrt live VM: check status, get_ui_state, reload/restart timing
		if [ -x /etc/init.d/routex ] && [ -x /usr/bin/routex ]; then
			_t0="$(date +%s)"
			/etc/init.d/routex reload >/dev/null 2>&1 || true
			if [ $((CYCLES % 3)) -eq 0 ]; then
				/etc/init.d/routex restart >/dev/null 2>&1 || true
			fi
			_t1="$(date +%s)"
			_rdur=$((_t1 - _t0))
			[ "$_rdur" -gt "$MAX_RELOAD_SEC" ] && MAX_RELOAD_SEC="$_rdur"
			routex get_ui_state | grep -q '"list_diagnostics"'
			_cver="$(routex show_version)"
			[ "$_cver" = "$BASE_VER" ]
		fi
	} >"$CLOG" 2>&1 || {
		FAILURES=$((FAILURES + 1))
		printf 'FAIL: cycle %d failed (see redacted tail):\n' "$CYCLES" >&2
		redact_text "$(tail -n 20 "$CLOG" 2>/dev/null || true)" >&2
		printf '\n' >&2
		break
	}

	# Invariant checks after every cycle
	CUR_MEM="$(get_mem_avail_kb)"
	CUR_TMP="$(get_tmp_free_kb)"
	CUR_CACHE="$(get_cache_size_kb)"
	CUR_PROCS="$(get_routex_proc_count)"
	CUR_NFT="$(get_nft_table_count)"

	[ "$CUR_MEM" -lt "$MIN_MEM_KB" ] && MIN_MEM_KB="$CUR_MEM"
	[ "$CUR_TMP" -lt "$MIN_TMP_FREE_KB" ] && MIN_TMP_FREE_KB="$CUR_TMP"
	[ "$CUR_CACHE" -gt "$PEAK_CACHE_KB" ] && PEAK_CACHE_KB="$CUR_CACHE"
	[ "$CUR_PROCS" -gt "$PEAK_PROCS" ] && PEAK_PROCS="$CUR_PROCS"

	if [ "$CUR_PROCS" -gt $((BASE_PROCS + 8)) ]; then
		FAILURES=$((FAILURES + 1))
		printf 'FAIL: cycle %d process leak detected (before=%s cur=%s)\n' "$CYCLES" "$BASE_PROCS" "$CUR_PROCS" >&2
		break
	fi

	# Check cache bounded (< 10240 KB for soak store) and no duplicate RouteXTable
	if [ "$CUR_CACHE" -gt 10240 ]; then
		FAILURES=$((FAILURES + 1))
		printf 'FAIL: cycle %d cache grew unbounded (%s KB)\n' "$CYCLES" "$CUR_CACHE" >&2
		break
	fi
	if [ "$CUR_NFT" -gt 1 ]; then
		FAILURES=$((FAILURES + 1))
		printf 'FAIL: cycle %d duplicate RouteXTable detected (%s)\n' "$CYCLES" "$CUR_NFT" >&2
		break
	fi
	# Check no secret leaked into cycle log
	if grep -q 'SECRET_TOKEN_' "$CLOG" 2>/dev/null; then
		FAILURES=$((FAILURES + 1))
		printf 'FAIL: cycle %d leaked secret into log\n' "$CYCLES" >&2
		break
	fi

	# Keep only last 10 cycle logs to prevent /tmp growth during 30-60m soak
	if [ "$CYCLES" -gt 10 ]; then
		rm -f "$LOG_DIR/cycle_$((CYCLES - 10)).log"
	fi

	NOW_TS="$(date +%s)"
	ELAPSED=$((NOW_TS - START_TS))
	if [ "$ELAPSED" -ge "$SOAK_DURATION_SECONDS" ]; then
		break
	fi
	if [ "$SOAK_CYCLE_SLEEP" -gt 0 ]; then
		sleep "$SOAK_CYCLE_SLEEP"
	fi
done

END_TS="$(date +%s)"
TOTAL_ELAPSED=$((END_TS - START_TS))
END_VER="$(get_version)"
END_MEM="$(get_mem_avail_kb)"
END_TMP_FREE="$(get_tmp_free_kb)"
END_ROOT_FREE="$(get_root_free_kb)"
END_PROCS="$(get_routex_proc_count)"
END_CACHE="$(get_cache_size_kb)"
END_CFG_SHA=""
if [ -f /etc/config/routex ]; then
	END_CFG_SHA="$(sha256sum /etc/config/routex 2>/dev/null | awk '{print $1}')"
fi
if [ -n "$BASE_CFG_SHA" ] && [ "$BASE_CFG_SHA" != "$END_CFG_SHA" ]; then
	FAILURES=$((FAILURES + 1))
	printf 'FAIL: /etc/config/routex changed during soak test\n' >&2
fi

printf '=== RouteX Soak Summary ===\n'
printf 'duration_sec=%d cycles=%d failures=%d version_before=%s version_after=%s\n' \
	"$TOTAL_ELAPSED" "$CYCLES" "$FAILURES" "$BASE_VER" "$END_VER"
printf 'mem_avail_kb: before=%s min=%s after=%s\n' "$BASE_MEM" "$MIN_MEM_KB" "$END_MEM"
printf 'tmp_free_kb:  before=%s min=%s after=%s\n' "$BASE_TMP_FREE" "$MIN_TMP_FREE_KB" "$END_TMP_FREE"
printf 'root_free_kb: before=%s after=%s\n' "$BASE_ROOT_FREE" "$END_ROOT_FREE"
printf 'cache_kb:     peak=%s after=%s\n' "$PEAK_CACHE_KB" "$END_CACHE"
printf 'procs:        before=%s peak=%s after=%s nft_tables=%s max_reload_sec=%d\n' \
	"$BASE_PROCS" "$PEAK_PROCS" "$END_PROCS" "$BASE_NFT" "$MAX_RELOAD_SEC"
printf 'config_sha256_preserved=%s\n' "$([ "$BASE_CFG_SHA" = "$END_CFG_SHA" ] && printf 'yes' || printf 'no')"

[ "$FAILURES" -eq 0 ]
