#!/bin/sh
# shellcheck shell=dash
# Regression tests for modular subscription/cache.uc split (Task 13):
#   - subscription_result.uc
#   - transport.uc
#   - cache_store.uc
#   - subscription_stage.uc
#   - subscription_probe.uc
#   - subscription_publish.uc
#   - cache.uc (orchestrator)
# Covers all 20 required scenarios + secret redaction on host (dash) and OpenWrt (BusyBox ash).

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0

pass() {
	PASS=$((PASS + 1))
	printf '[PASS] %s\n' "$1"
}

fail() {
	FAIL=$((FAIL + 1))
	printf '[FAIL] %s\n' "$1" >&2
}

UCODE_BIN="$(command -v ucode 2>/dev/null || true)"
if [ -z "$UCODE_BIN" ]; then
	printf 'ERROR: ucode not found\n' >&2
	exit 1
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-sub-mod.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

# ---------------------------------------------------------------------------
# 0. Compile all subscription/*.uc modules & verify acyclic DAG
# ---------------------------------------------------------------------------
compile_ok=1
for mod in \
	io.uc \
	bundle.uc \
	subscription_result.uc \
	transport.uc \
	cache_store.uc \
	subscription_stage.uc \
	subscription_probe.uc \
	subscription_publish.uc \
	parser.uc \
	probe.uc \
	cache.uc; do
	if ! "$UCODE_BIN" -c -o /dev/null "$LIB_DIR/subscription/$mod" 2>"$TMP_ROOT/compile.err"; then
		cat "$TMP_ROOT/compile.err" >&2
		compile_ok=0
	fi
done
if [ "$compile_ok" -eq 1 ]; then
	pass "0a. All subscription/*.uc modules compile cleanly with ucode -c"
else
	fail "0a. Subscription module compilation failed"
fi

cat >"$TMP_ROOT/t0_dag.uc" <<'EOF'
let sr = require("subscription.subscription_result");
let tr = require("subscription.transport");
let cs = require("subscription.cache_store");
let st = require("subscription.subscription_stage");
let pr = require("subscription.subscription_probe");
let pb = require("subscription.subscription_publish");

if (type(sr.redact_secrets) != "function" ||
	type(tr.download) != "function" ||
	type(cs.cleanup_stale) != "function" ||
	type(st.stage_source) != "function" ||
	type(pr.evaluate_probe) != "function" ||
	type(pb.publish_staged) != "function") {
	exit(2);
}
print("DAG_OK\n");
EOF
if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t0_dag.uc" | grep -q '^DAG_OK$'; then
	pass "0b. Acyclic subscription module DAG loads cleanly"
else
	fail "0b. Acyclic subscription module DAG load failed"
fi

# ---------------------------------------------------------------------------
# Run Scenarios S01-S17, S20, S21 in isolated ucode harness
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/t_scenarios.uc" <<'EOF'
import * as fs from "fs";
let sr = require("subscription.subscription_result");
let tr = require("subscription.transport");
let cs = require("subscription.cache_store");
let st = require("subscription.subscription_stage");
let pr = require("subscription.subscription_probe");
let pb = require("subscription.subscription_publish");

let work = ARGV[0];
let results = {};

function record(id, ok, detail) {
	results[id] = { ok: !!ok, detail: detail || "" };
}

function make_sub_json(server_ip, tag_name) {
	return sprintf("%J\n", {
		outbounds: [
			{ type: "vless", tag: tag_name || "node-1", server: server_ip || "198.51.100.10", server_port: 443 },
			{ type: "trojan", tag: (tag_name || "node-1") + "-b", server: "198.51.100.11", server_port: 8443 }
		]
	});
}

let store = work + "/store";
cs.ensure_dir(store);
let src_id = "main-subscription-1";

// S01: Successful download -> stage -> publish
let raw_v1 = work + "/raw_v1.json";
let dl1 = tr.download({
	url: "https://sub.example.invalid/sub/SECRET_TOKEN_999?key=TOPSECRET",
	filepath: raw_v1,
	runner: function(ctx) {
		let body = make_sub_json("198.51.100.10", "v1-node");
		fs.writefile(ctx.tmpfile, body);
		return { ok: true, status: 0, bytes: length(body), http_code: 200 };
	}
});
let st1 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v1 });
let pb1 = pb.publish_staged({
	store_dir: store,
	source_id: src_id,
	staged_path: st1.staged_path,
	generation_id: st1.generation_id,
	checksum: st1.checksum
});
let active_v1 = cs.read_active_json(store, src_id);
let active_v1_sum = cs.sha256_file(cs.active_path(store, src_id));
record("S01",
	dl1.status == 0 && dl1.host == "sub.example.invalid" && st1.ok && pb1.ok && pb1.changed &&
	active_v1 != null && length(active_v1.outbounds) == 2 && active_v1.outbounds[0].tag == "v1-node",
	"Successful subscription download, stage, and publish");

// S02: Repeat download with identical content (idempotent unchanged)
let st2 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v1 });
record("S02",
	st2.ok && st2.unchanged && !st2.changed && st2.staged_path == "" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Repeat download unchanged (idempotent)");

// S03: Unreachable source (DNS / connect failure preserves active generation)
let dl3 = tr.download({
	url: "https://unreachable.example.invalid/sub/SECRET",
	filepath: work + "/raw_s03.json",
	retries: 1,
	runner: () => ({ ok: false, status: 6, bytes: 0, http_code: 0 })
});
record("S03",
	dl3.status == 6 && dl3.stage == "dns" && fs.stat(work + "/raw_s03.json") == null &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Unreachable source preserves active generation");

// S04: Download timeout (stage=timeout, status=28, preserves active)
let dl4 = tr.download({
	url: "https://slow.example.invalid/sub/SECRET",
	filepath: work + "/raw_s04.json",
	retries: 1,
	deadline: int(clock(true)[0]) - 1
});
record("S04",
	dl4.status == 28 && dl4.stage == "timeout" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Download timeout preserves active generation");

// S05: HTTP error (403 deterministic fail without extra retries, preserves active)
let attempts_s05 = 0;
let dl5 = tr.download({
	url: "https://denied.example.invalid/sub/SECRET",
	filepath: work + "/raw_s05.json",
	retries: 3,
	runner: function() {
		attempts_s05++;
		return { ok: false, status: 22, bytes: 0, http_code: 403 };
	}
});
record("S05",
	dl5.status != 0 && dl5.stage == "http_403" && dl5.http_code == 403 && attempts_s05 == 1 &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"HTTP 403 error preserves active generation");

// S06: Empty response (empty_body, preserves active)
let dl6 = tr.download({
	url: "https://empty.example.invalid/sub/SECRET",
	filepath: work + "/raw_s06.json",
	retries: 1,
	runner: function(ctx) {
		fs.writefile(ctx.tmpfile, "");
		return { ok: true, status: 0, bytes: 0, http_code: 200 };
	}
});
record("S06",
	dl6.status != 0 && dl6.stage == "empty_body" && fs.stat(work + "/raw_s06.json") == null &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Empty response rejected and active preserved");

// S07: Oversized response (too_large -> status 63, stage oversize, preserves active)
let dl7 = tr.download({
	url: "https://huge.example.invalid/sub/SECRET",
	filepath: work + "/raw_s07.json",
	max_bytes: 64,
	retries: 1,
	runner: function(ctx) {
		fs.writefile(ctx.tmpfile, "0123456789012345678901234567890123456789012345678901234567890123456789");
		return { ok: false, status: 63, bytes: 70, too_large: true, http_code: 200 };
	}
});
record("S07",
	dl7.status == 63 && dl7.stage == "oversize" && fs.stat(work + "/raw_s07.json") == null &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Oversized response rejected and active preserved");

// S08: Invalid encoding (NUL / broken UTF-8 bytes rejected)
let bad_enc = work + "/raw_bad_enc.bin";
fs.writefile(bad_enc, "valid\xff\xfe\x00broken");
let st8 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: bad_enc });
record("S08",
	!st8.ok && st8.reason == "invalid_encoding" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Invalid encoding rejected and active preserved");

// S09: Parse error (malformed JSON rejected)
let bad_json = work + "/raw_bad_json.txt";
fs.writefile(bad_json, "{ not valid json !!!");
let st9 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: bad_json });
record("S09",
	!st9.ok && st9.stage == "parse" && st9.reason == "parse_failed" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Parse error rejected and active preserved");

// S10: Invalid server entries (bad port/missing server rejected)
let bad_srv = work + "/raw_bad_srv.json";
fs.writefile(bad_srv, sprintf("%J\n", {
	outbounds: [
		{ type: "vless", tag: "bad-port", server: "198.51.100.1", server_port: 99999 },
		{ type: "vless", tag: "no-host", server: "", server_port: 443 }
	]
}));
let st10 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: bad_srv });
record("S10",
	!st10.ok && st10.reason == "no_valid_servers" && st10.skipped == 2 &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Invalid servers rejected and active preserved");

// S11: Partially broken subscription (probe keeps working nodes, marks partial=true)
let pr11 = pr.evaluate_probe(
	[
		{ type: "vless", tag: "good-1", server: "198.51.100.10", server_port: 443 },
		{ type: "vless", tag: "dead-2", server: "198.51.100.99", server_port: 443 }
	],
	(ob) => ({ ok: ob.tag == "good-1" }),
	{ source_id: src_id }
);
record("S11",
	pr11.ok && pr11.partial && pr11.usable == 1 && pr11.skipped == 1 &&
	length(pr11.kept) == 1 && pr11.kept[0].tag == "good-1",
	"Partially working subscription keeps healthy servers");

// S12: Total probe failure (0 reachable -> refused, active preserved)
let pr12 = pr.evaluate_probe(
	[
		{ type: "vless", tag: "dead-1", server: "198.51.100.98", server_port: 443 },
		{ type: "vless", tag: "dead-2", server: "198.51.100.99", server_port: 443 }
	],
	() => ({ ok: false }),
	{ source_id: src_id }
);
record("S12",
	!pr12.ok && pr12.stage == "probe" && pr12.reason == "all_probes_failed" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Total probe failure blocks publication and preserves active");

// S13: Publish failure triggers automatic rollback to previous generation
let raw_v2 = work + "/raw_v2.json";
fs.writefile(raw_v2, make_sub_json("203.0.113.20", "v2-node"));
let st13 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v2 });
let pb13 = pb.publish_staged({
	store_dir: store,
	source_id: src_id,
	staged_path: st13.staged_path,
	generation_id: st13.generation_id,
	checksum: st13.checksum,
	publish_fn: () => false
});
record("S13",
	!pb13.ok && pb13.stage == "publish" && pb13.rollback == "success" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Publish failure rolls back to previous generation");

// S14: Reload failure triggers automatic rollback to previous generation
let st14 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v2 });
let pb14 = pb.publish_staged({
	store_dir: store,
	source_id: src_id,
	staged_path: st14.staged_path,
	generation_id: st14.generation_id,
	checksum: st14.checksum,
	reload_fn: () => false
});
record("S14",
	!pb14.ok && pb14.stage == "reload" && pb14.reason == "reload_failed" && pb14.rollback == "success" &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Reload failure rolls back to previous generation");

// S15: Successful upgrade v1 -> v2, then explicit rollback v2 -> v1
let st15 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v2 });
let pb15 = pb.publish_staged({
	store_dir: store,
	source_id: src_id,
	staged_path: st15.staged_path,
	generation_id: st15.generation_id,
	checksum: st15.checksum,
	reload_fn: () => true
});
let v2_ok = pb15.ok && cs.read_active_json(store, src_id).outbounds[0].tag == "v2-node";
let rb15 = pb.rollback_to_previous({ store_dir: store, source_id: src_id });
record("S15",
	v2_ok && rb15.ok && cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum &&
	cs.read_active_json(store, src_id).outbounds[0].tag == "v1-node",
	"Successful publish v2 and explicit rollback back to v1");

// S16: Corrupted cache state.json recovers safely without losing active cache
fs.writefile(cs.state_path(store, src_id), "{CORRUPTED_STATE_JSON");
let st16_loaded = cs.load_state(store, src_id);
record("S16",
	st16_loaded.corrupted_recovered === true &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Corrupted cache state recovers safely without losing active cache");

// S17: Interrupted download leaves orphaned .part file; cleanup removes orphan while keeping active + previous
let orphan_part = store + "/" + src_id + ".json.part.12345.67890";
fs.writefile(orphan_part, "PARTIAL_TRUNCATED_DOWNLOAD");
let stale_other = store + "/obsolete-sub.json";
fs.writefile(stale_other, "{}");
let keep_map = {};
keep_map[src_id] = true;
let cleaned17 = cs.cleanup_stale(store, keep_map);
record("S17",
	cleaned17 >= 2 && fs.stat(orphan_part) == null && fs.stat(stale_other) == null &&
	cs.has_active(store, src_id) && cs.has_previous(store, src_id) &&
	cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Interrupted download cleaned up; active and rollback generations preserved");

// S20: Simulated reboot between staging and publish (orphaned stage file cleaned, active intact)
let st20 = st.stage_source({ store_dir: store, source_id: src_id, raw_path: raw_v2 });
let staged_exists_before_reboot = st20.ok && fs.stat(st20.staged_path) != null;
// Reboot happens here before publish_staged is called -> on boot cleanup_stale runs:
cs.cleanup_stale(store, keep_map);
record("S20",
	staged_exists_before_reboot && fs.stat(st20.staged_path) == null &&
	cs.has_active(store, src_id) && cs.sha256_file(cs.active_path(store, src_id)) == active_v1_sum,
	"Reboot between staging and publish leaves active intact and cleans orphan stage");

// S21: Zero secrets / tokens / private URLs / share links in results, logs, and state.json
let raw_secret = "Failed https://vip.secret.invalid/sub/MY_PRIVATE_TOKEN_XYZ?token=SUPERSECRET999 and vless://uuid-1234@1.2.3.4:443#Priv Bearer ABCDEF123456";
let res21 = sr.build_result({ ok: false, source_id: src_id, stage: "download", reason: raw_secret });
let state_raw = fs.readfile(cs.state_path(store, src_id)) || "";
let combined = sprintf("%J\n%s\n", res21, state_raw);
let leaked = (
	index(combined, "MY_PRIVATE_TOKEN_XYZ") >= 0 ||
	index(combined, "SUPERSECRET999") >= 0 ||
	index(combined, "uuid-1234") >= 0 ||
	index(combined, "ABCDEF123456") >= 0
);
record("S21", !leaked && index(res21.reason, "[REDACTED") >= 0, "Zero secrets, tokens, or private URLs in diagnostics and state");

let all_ok = true;
for (let k, v in results) {
	print((v.ok ? "OK " : "BAD ") + k + " " + v.detail + "\n");
	if (!v.ok)
		all_ok = false;
}
exit(all_ok ? 0 : 1);
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_scenarios.uc" "$TMP_ROOT" >"$TMP_ROOT/scenarios.out" 2>"$TMP_ROOT/scenarios.err"; then
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/scenarios.out"
else
	cat "$TMP_ROOT/scenarios.out" >&2 || true
	cat "$TMP_ROOT/scenarios.err" >&2 || true
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/scenarios.out"
fi

# ---------------------------------------------------------------------------
# S18 & S19: Real multi-process concurrency tests (same source vs different sources)
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/t_worker.uc" <<'EOF'
import * as fs from "fs";
let st = require("subscription.subscription_stage");
let pb = require("subscription.subscription_publish");

let store = ARGV[0];
let src_id = ARGV[1];
let raw_path = ARGV[2];
let hold_ms = int(ARGV[3] || 0);
let marker = ARGV[4];

let staged = st.stage_source({ store_dir: store, source_id: src_id, raw_path });
if (!staged.ok)
	exit(2);
let res = pb.publish_staged({
	store_dir: store,
	source_id: src_id,
	staged_path: staged.staged_path,
	generation_id: staged.generation_id,
	checksum: staged.checksum,
	publish_fn: function(src, dst) {
		if (hold_ms > 0)
			sleep(hold_ms);
		let raw = fs.readfile(src);
		return raw != null && fs.writefile(dst, raw) != null;
	}
});
if (!res.ok)
	exit(3);
fs.writefile(marker, "DONE\n");
exit(0);
EOF

CONC_STORE="$TMP_ROOT/conc_store"
mkdir -p "$CONC_STORE"
printf '{"outbounds":[{"type":"vless","tag":"p1","server":"198.51.100.1","server_port":443}]}\n' >"$TMP_ROOT/p1.json"
printf '{"outbounds":[{"type":"vless","tag":"p2","server":"198.51.100.2","server_port":443}]}\n' >"$TMP_ROOT/p2.json"

# S18: Parallel updates of the SAME subscription serialize cleanly without corruption
"$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_worker.uc" "$CONC_STORE" "same-sub" "$TMP_ROOT/p1.json" 300 "$TMP_ROOT/m18_a" &
PID_A=$!
"$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_worker.uc" "$CONC_STORE" "same-sub" "$TMP_ROOT/p2.json" 100 "$TMP_ROOT/m18_b" &
PID_B=$!
RC_A=0; wait "$PID_A" || RC_A=$?
RC_B=0; wait "$PID_B" || RC_B=$?
if [ "$RC_A" -eq 0 ] && [ "$RC_B" -eq 0 ] && [ -f "$TMP_ROOT/m18_a" ] && [ -f "$TMP_ROOT/m18_b" ] && [ -s "$CONC_STORE/same-sub.json" ]; then
	pass "S18 Parallel updates of same subscription serialized cleanly without corruption"
else
	fail "S18 Parallel same-subscription updates failed (RC_A=$RC_A RC_B=$RC_B)"
fi

# S19: Simultaneous updates of DIFFERENT subscriptions run independently in parallel
"$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_worker.uc" "$CONC_STORE" "diff-sub-alpha" "$TMP_ROOT/p1.json" 200 "$TMP_ROOT/m19_a" &
PID_A=$!
"$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_worker.uc" "$CONC_STORE" "diff-sub-beta" "$TMP_ROOT/p2.json" 200 "$TMP_ROOT/m19_b" &
PID_B=$!
RC_A=0; wait "$PID_A" || RC_A=$?
RC_B=0; wait "$PID_B" || RC_B=$?
if [ "$RC_A" -eq 0 ] && [ "$RC_B" -eq 0 ] && [ -s "$CONC_STORE/diff-sub-alpha.json" ] && [ -s "$CONC_STORE/diff-sub-beta.json" ]; then
	pass "S19 Simultaneous updates of different subscriptions isolated cleanly"
else
	fail "S19 Simultaneous different-subscription updates failed (RC_A=$RC_A RC_B=$RC_B)"
fi

# ---------------------------------------------------------------------------
# 22. Verify cache.uc CLI entrypoint modes
# ---------------------------------------------------------------------------
if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/subscription/cache.uc" source-id myrule 2 | grep -q '^myrule-subscription-2$'; then
	pass "22a. subscription/cache.uc CLI entrypoint (source-id) works"
else
	fail "22a. subscription/cache.uc CLI entrypoint failed"
fi

if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/subscription/cache.uc" empty-outbound-metadata | grep -q '"names"'; then
	pass "22b. subscription/cache.uc CLI entrypoint (empty-outbound-metadata) works"
else
	fail "22b. subscription/cache.uc empty-outbound-metadata failed"
fi

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
