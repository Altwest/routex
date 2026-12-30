#!/bin/sh
# shellcheck shell=dash
# Resource limits, pre-staging guards, orphan cleanup, reboot recovery & metrics test suite (Task 21).

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/test_harness.sh
. "$REPO_ROOT/tests/lib/test_harness.sh"

LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
if [ ! -d "$LIB_DIR" ]; then
	LIB_DIR="/usr/lib/routex"
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-res-mgr.XXXXXX")"
cleanup() {
	rm -rf "$TMP_ROOT"
}
trap cleanup EXIT INT TERM

run_uc() {
	ucode -L "$LIB_DIR" -e "$1"
}

# 1. ucode compilation of all new/updated modules
test_start "ucode compilation of resource_manager and integrated modules"
for mod in \
	"$LIB_DIR/service/resource_manager.uc" \
	"$LIB_DIR/subscription/cache_store.uc" \
	"$LIB_DIR/subscription/subscription_stage.uc" \
	"$LIB_DIR/subscription/transport.uc" \
	"$LIB_DIR/service/list_diagnostics.uc" \
	"$LIB_DIR/service/state.uc"; do
	if ! ucode -c -o /dev/null "$mod"; then
		test_fail "ucode -c failed for $mod"
	fi
done
test_pass "ok"

# 2. Normal cleanup & idempotent repeat cleanup
test_start "normal cleanup and idempotent repeated cleanup"
T1="$TMP_ROOT/t1"
mkdir -p "$T1/cache/.stage" "$T1/temp/op-old-1" "$T1/locks" "$T1/gens" "$T1/logs"
printf 'orphan-stage' > "$T1/cache/.stage/sub1.stage.json"
printf 'orphan-tmp' > "$T1/temp/foo.tmp"
printf 'orphan-part' > "$T1/temp/bar.part.123.456"
printf 'nested' > "$T1/temp/op-old-1/data.json"
printf '{"active":true}\n' > "$T1/cache/sub1.json"
printf '{"prev":true}\n' > "$T1/cache/sub1.prev.json"
out="$(run_uc "
	let rm = require('service.resource_manager');
	let opts = { cache_dir: '$T1/cache', temp_dir: '$T1/temp', lock_dir: '$T1/locks', gen_dir: '$T1/gens', log_dir: '$T1/logs' };
	let r1 = rm.cleanup_all(opts);
	let r2 = rm.cleanup_all(opts);
	let fs = require('fs');
	print(sprintf('%J', {
		r1_ok: r1.ok, r1_temp: r1.temp_removed,
		r2_ok: r2.ok, r2_temp: r2.temp_removed,
		active_kept: fs.stat('$T1/cache/sub1.json') != null,
		prev_kept: fs.stat('$T1/cache/sub1.prev.json') != null
	}));
")"
assert_contains "$out" '"r1_ok": true' "first cleanup ok"
assert_contains "$out" '"r2_ok": true' "repeat cleanup ok"
assert_contains "$out" '"r2_temp": 0' "repeat cleanup removes 0"
assert_contains "$out" '"active_kept": true' "active generation preserved"
assert_contains "$out" '"prev_kept": true' "previous generation preserved"
test_pass "ok"

# 3. Orphan lock cleanup (dead PID removed, live PID preserved)
test_start "orphan lock cleanup removes dead PID and preserves live PID"
T2="$TMP_ROOT/t2"
mkdir -p "$T2/locks/live.lock" "$T2/locks/dead.lock"
printf '%s\n' "$$" > "$T2/locks/live.lock/pid"
printf '999999\n' > "$T2/locks/dead.lock/pid"
printf '999998\n' > "$T2/locks/.lock.stale"
out="$(run_uc "
	let rm = require('service.resource_manager');
	let r = rm.cleanup_orphan_locks('$T2/locks', {});
	let fs = require('fs');
	print(sprintf('%J', {
		ok: r.ok, removed: r.removed,
		live_exists: fs.stat('$T2/locks/live.lock') != null,
		dead_exists: fs.stat('$T2/locks/dead.lock') != null,
		stale_exists: fs.stat('$T2/locks/.lock.stale') != null
	}));
")"
assert_contains "$out" '"ok": true' "orphan lock cleanup ok"
assert_contains "$out" '"removed": 2' "2 dead locks removed"
assert_contains "$out" '"live_exists": true' "live lock preserved"
assert_contains "$out" '"dead_exists": false' "dead dir lock removed"
assert_contains "$out" '"stale_exists": false' "dead file lock removed"
test_pass "ok"

# 4. Corrupted cache metadata recovery without touching active cache
test_start "corrupted cache metadata recovers safely without deleting active cache"
T3="$TMP_ROOT/t3"
mkdir -p "$T3/cache"
printf '{"outbounds":[{"type":"vless","tag":"ok","server":"1.2.3.4","server_port":443}]}\n' > "$T3/cache/s1.json"
printf '{BROKEN JSON!!!' > "$T3/cache/s1.state.json"
out="$(run_uc "
	let cs = require('subscription.cache_store');
	let st = cs.load_state('$T3/cache', 's1');
	let active = cs.read_active_json('$T3/cache', 's1');
	print(sprintf('%J', {
		recovered: st.corrupted_recovered,
		active_ok: active != null && length(active.outbounds) == 1
	}));
")"
assert_contains "$out" '"recovered": true' "corrupt state flagged"
assert_contains "$out" '"active_ok": true' "active cache intact"
test_pass "ok"

# 5. Insufficient disk space & insufficient memory pre-staging guards
test_start "insufficient disk space and insufficient memory reject cleanly without touching active state"
T4="$TMP_ROOT/t4"
mkdir -p "$T4/cache"
printf '{"outbounds":[{"type":"vless","tag":"active","server":"1.1.1.1","server_port":443}]}\n' > "$T4/cache/s1.json"
printf '{"outbounds":[{"type":"vless","tag":"new","server":"2.2.2.2","server_port":443}]}\n' > "$T4/raw.json"
out="$(run_uc "
	let stage = require('subscription.subscription_stage');
	let tr = require('subscription.transport');
	let fs = require('fs');
	let r_space = stage.stage_source({
		store_dir: '$T4/cache', source_id: 's1', raw_path: '$T4/raw.json',
		free_space_fn: function() { return 512; }, min_free_space_bytes: 1048576
	});
	let r_mem = stage.stage_source({
		store_dir: '$T4/cache', source_id: 's1', raw_path: '$T4/raw.json',
		free_space_fn: function() { return 104857600; },
		avail_memory_fn: function() { return 1024; }, min_free_memory_bytes: 8388608
	});
	let r_dl = tr.download({
		url: 'https://example.com/sub', filepath: '$T4/dl.out',
		free_space_fn: function() { return 128; }, min_free_space_bytes: 1048576
	});
	let active_raw = fs.readfile('$T4/cache/s1.json');
	print(sprintf('%J', {
		space_ok: r_space.ok, space_reason: r_space.reason,
		mem_ok: r_mem.ok, mem_reason: r_mem.reason,
		dl_stage: r_dl.stage, dl_exists: fs.stat('$T4/dl.out') != null,
		active_intact: index(active_raw, '1.1.1.1') >= 0
	}));
")"
assert_contains "$out" '"space_ok": false' "space guard rejected"
assert_contains "$out" '"space_reason": "insufficient_space"' "space reason"
assert_contains "$out" '"mem_ok": false' "memory guard rejected"
assert_contains "$out" '"mem_reason": "insufficient_memory"' "memory reason"
assert_contains "$out" '"dl_stage": "insufficient_space"' "transport space guard"
assert_contains "$out" '"dl_exists": false' "no partial download file"
assert_contains "$out" '"active_intact": true' "active cache preserved"
test_pass "ok"

# 6. Oversize payload limit (subscription, ruleset, transport)
test_start "size limits reject oversized subscription, ruleset, and download payload"
T5="$TMP_ROOT/t5"
mkdir -p "$T5/cache"
printf '01234567890123456789012345678901234567890123456789\n' > "$T5/big.json"
out="$(run_uc "
	let rm = require('service.resource_manager');
	let stage = require('subscription.subscription_stage');
	let tr = require('subscription.transport');
	let fs = require('fs');
	let c_rs = rm.check_size_limit('ruleset', 20000000, { ruleset_max_bytes: 16777216 });
	let r_stage = stage.stage_source({ store_dir: '$T5/cache', source_id: 's1', raw_path: '$T5/big.json', max_bytes: 16 });
	let r_dl = tr.download({
		url: 'https://example.com/big', filepath: '$T5/out.json', max_bytes: 16,
		check_disk_space: false,
		runner: function(ctx) {
			fs.writefile(ctx.tmpfile, '01234567890123456789012345');
			return { status: 0, ok: false, bytes: 26, too_large: true, http_code: 200 };
		}
	});
	print(sprintf('%J', {
		rs_ok: c_rs.ok, rs_reason: c_rs.reason,
		stage_ok: r_stage.ok, stage_reason: r_stage.reason,
		dl_stage: r_dl.stage, dl_status: r_dl.status, dl_exists: fs.stat('$T5/out.json') != null
	}));
")"
assert_contains "$out" '"rs_ok": false' "ruleset oversize rejected"
assert_contains "$out" '"rs_reason": "oversize"' "ruleset reason"
assert_contains "$out" '"stage_ok": false' "stage oversize rejected"
assert_contains "$out" '"stage_reason": "oversize"' "stage reason"
assert_contains "$out" '"dl_stage": "oversize"' "download oversize"
assert_contains "$out" '"dl_exists": false' "oversize download not promoted"
test_pass "ok"

# 7. Max generations & TTL pruning (strictly preserves active + previous)
test_start "generation pruning enforces max count & TTL while preserving active and previous"
T6="$TMP_ROOT/t6"
mkdir -p "$T6/gens"
for g in gen-1 gen-2 gen-3 gen-4 gen-5 gen-active gen-prev; do
	printf '{"id":"%s"}\n' "$g" > "$T6/gens/${g}.gen.json"
done
out="$(run_uc "
	let rm = require('service.resource_manager');
	let fs = require('fs');
	let r = rm.prune_generations('$T6/gens', {
		max_generations: 3,
		generation_ttl_sec: 604800,
		active_generation_id: 'gen-active',
		previous_generation_id: 'gen-prev'
	});
	print(sprintf('%J', {
		ok: r.ok, removed: r.removed, kept: r.kept,
		active_ok: fs.stat('$T6/gens/gen-active.gen.json') != null,
		prev_ok: fs.stat('$T6/gens/gen-prev.gen.json') != null
	}));
")"
assert_contains "$out" '"ok": true' "prune ok"
assert_contains "$out" '"removed": 4' "4 excess generations removed"
assert_contains "$out" '"kept": 3' "3 generations kept"
assert_contains "$out" '"active_ok": true' "active generation preserved"
assert_contains "$out" '"prev_ok": true' "previous generation preserved"
test_pass "ok"

# 8. Safe cleanup path guard (blocks /, /tmp, /etc, /etc/config, ..)
test_start "safe cleanup path guard blocks overly broad paths and user configs"
out="$(run_uc "
	let rm = require('service.resource_manager');
	print(sprintf('%J', {
		root: rm.is_safe_cleanup_path('/', '/tmp/routex-x'),
		tmp: rm.is_safe_cleanup_path('/tmp', '/tmp/routex-x'),
		etc_cfg: rm.is_safe_cleanup_path('/etc/config/routex', '/etc'),
		trav: rm.is_safe_cleanup_path('/tmp/routex-x/../etc/passwd', '/tmp/routex-x'),
		same: rm.is_safe_cleanup_path('/tmp/routex-x', '/tmp/routex-x'),
		valid: rm.is_safe_cleanup_path('/tmp/routex-x/op-1', '/tmp/routex-x')
	}));
")"
assert_contains "$out" '"root": false' "blocks /"
assert_contains "$out" '"tmp": false' "blocks /tmp"
assert_contains "$out" '"etc_cfg": false' "blocks /etc/config/routex"
assert_contains "$out" '"trav": false' "blocks .. traversal"
assert_contains "$out" '"same": false' "blocks deleting root itself"
assert_contains "$out" '"valid": true' "allows child inside allowed_root"
test_pass "ok"

# 9. Reboot during staging / cleanup recovery & diagnostic log pruning
test_start "reboot recovery during staging/cleanup & diagnostic log size pruning"
T7="$TMP_ROOT/t7"
mkdir -p "$T7/cache/.stage" "$T7/temp" "$T7/logs"
printf '1700000000\n' > "$T7/temp/.cleanup-in-progress"
printf 'partial-stage' > "$T7/cache/.stage/interrupted.stage.json"
printf '{"active":true}\n' > "$T7/cache/s1.json"
printf '{"prev":true}\n' > "$T7/cache/s1.prev.json"
printf '012345678901234567890123456789\n' > "$T7/logs/old1.log"
printf '012345678901234567890123456789\n' > "$T7/logs/old2.log"
printf '012345678901234567890123456789\n' > "$T7/logs/old3.log"
out="$(run_uc "
	let rm = require('service.resource_manager');
	let fs = require('fs');
	let r = rm.cleanup_all({
		cache_dir: '$T7/cache', temp_dir: '$T7/temp', log_dir: '$T7/logs',
		diag_log_max_bytes: 40
	});
	print(sprintf('%J', {
		ok: r.ok, recovered: r.recovered_interrupted,
		logs_removed: r.logs_removed,
		marker_gone: fs.stat('$T7/temp/.cleanup-in-progress') == null,
		stage_gone: fs.stat('$T7/cache/.stage/interrupted.stage.json') == null,
		active_kept: fs.stat('$T7/cache/s1.json') != null,
		prev_kept: fs.stat('$T7/cache/s1.prev.json') != null
	}));
")"
assert_contains "$out" '"ok": true' "recovery ok"
assert_contains "$out" '"recovered": true' "detected interrupted cleanup"
assert_contains "$out" '"logs_removed": 2' "pruned excess diagnostic logs"
assert_contains "$out" '"marker_gone": true' "cleanup marker cleared"
assert_contains "$out" '"stage_gone": true' "interrupted stage cleared"
assert_contains "$out" '"active_kept": true' "active preserved after reboot"
assert_contains "$out" '"prev_kept": true' "previous preserved after reboot"
test_pass "ok"

# 10. Per-operation unique temp dirs (parallel safety) & cache budget enforcement
test_start "per-operation unique temp dirs and cache budget enforcement"
T8="$TMP_ROOT/t8"
mkdir -p "$T8/tmp" "$T8/cache"
printf '{"active":true,"pad":"12345678901234567890"}\n' > "$T8/cache/keep1.json"
printf '{"prev":true,"pad":"12345678901234567890"}\n' > "$T8/cache/keep1.prev.json"
printf '{"stale":true,"pad":"12345678901234567890"}\n' > "$T8/cache/stale9.json"
out="$(run_uc "
	let rm = require('service.resource_manager');
	let cs = require('subscription.cache_store');
	let fs = require('fs');
	let d1 = rm.create_op_temp_dir('$T8/tmp', 'sub');
	let d2 = rm.create_op_temp_dir('$T8/tmp', 'sub');
	let unique = d1.ok && d2.ok && d1.path != d2.path;
	rm.safe_remove_path(d1.path, '$T8/tmp');
	rm.safe_remove_path(d2.path, '$T8/tmp');
	let cb = cs.enforce_cache_budget('$T8/cache', { keep1: true }, { cache_max_bytes: 10 });
	print(sprintf('%J', {
		unique,
		cb_ok: cb.ok,
		keep_active: fs.stat('$T8/cache/keep1.json') != null,
		keep_prev: fs.stat('$T8/cache/keep1.prev.json') != null,
		stale_gone: fs.stat('$T8/cache/stale9.json') == null
	}));
")"
assert_contains "$out" '"unique": true' "unique per-op temp dirs"
assert_contains "$out" '"cb_ok": true' "cache budget ok"
assert_contains "$out" '"keep_active": true' "kept active never deleted even over budget"
assert_contains "$out" '"keep_prev": true' "kept previous never deleted even over budget"
assert_contains "$out" '"stale_gone": true' "stale unkept cache removed"
test_pass "ok"

# 11. Resource metrics collection before/after & zero secrets in metrics/diagnostics
test_start "resource metrics before/after and zero secrets in output"
T9="$TMP_ROOT/t9"
mkdir -p "$T9/cache" "$T9/temp/op-leak" "$T9/locks" "$T9/gens" "$T9/logs"
printf 'junk' > "$T9/temp/op-leak/a.tmp"
printf '999997\n' > "$T9/locks/orphan.lock"
out="$(run_uc "
	let rm = require('service.resource_manager');
	let opts = { cache_dir: '$T9/cache', temp_dir: '$T9/temp', lock_dir: '$T9/locks', gen_dir: '$T9/gens', log_dir: '$T9/logs' };
	let before = rm.collect_metrics(opts);
	rm.cleanup_all(opts);
	let after = rm.collect_metrics(opts);
	print(sprintf('%J', {
		before_temp: before.temp_file_count,
		after_temp: after.temp_file_count,
		before_locks: before.lock_file_count,
		after_locks: after.lock_file_count,
		has_space: after.free_space_bytes >= 0,
		has_mem: after.available_memory_bytes >= 0
	}));
")"
assert_contains "$out" '"after_temp": 0' "temp files cleaned to 0"
assert_contains "$out" '"after_locks": 0' "orphan locks cleaned to 0"
assert_contains "$out" '"has_space": true' "free_space_bytes reported"
assert_contains "$out" '"has_mem": true' "available_memory_bytes reported"
for forbidden in "vless://" "password" "uuid" "private_key"; do
	case "$out" in
		*"$forbidden"*) test_fail "metrics leaked forbidden token: $forbidden" ;;
	esac
done
test_pass "ok"

harness_finish
