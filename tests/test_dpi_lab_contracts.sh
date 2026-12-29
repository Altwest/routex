#!/bin/sh
# Contract tests for RouteX Smart DPI Lab JSON API (backend <-> LuCI)
set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
LAB_UC="$LIB_DIR/dpi_lab/lab.uc"
READ_BIN="$REPO_ROOT/routex/files/usr/bin/routex-read"
SCHEMA_DIR="$REPO_ROOT/docs/schemas/dpi-lab"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

export ROUTEX_DPI_LAB_RUN_DIR="$TMP_ROOT/run"
export ROUTEX_DPI_LAB_DATA_DIR="$TMP_ROOT/data"
export ROUTEX_LIB="$LIB_DIR"
mkdir -p "$ROUTEX_DPI_LAB_RUN_DIR" "$ROUTEX_DPI_LAB_DATA_DIR"

echo "=== DPI Lab JSON Contract Tests ==="

# 1. Verify all dpi_lab/*.uc compile cleanly without creating uc.out
for f in "$LIB_DIR"/dpi_lab/*.uc; do
	ucode -c -o /dev/null "$f"
done
echo "  [PASS] ucode -c -o /dev/null passed for all dpi_lab/*.uc"

# 2. Verify all JSON Schema files are valid JSON and declare $schema/type/required
SCHEMA_CHECK=$(SCHEMA_DIR="$SCHEMA_DIR" ucode -e '
let fs = require("fs");
let dir = getenv("SCHEMA_DIR");
let expected = [
	"generic-error.schema.json",
	"overview.schema.json",
	"job-status.schema.json",
	"job-result.schema.json",
	"transport.schema.json",
	"media-probe.schema.json",
	"node-discovery.schema.json",
	"management.schema.json",
	"diagnostics-export.schema.json"
];
for (let name in expected) {
	let raw = fs.readfile(dir + "/" + name);
	if (!raw) { print("MISSING:" + name); exit(1); }
	let obj = json(raw);
	let schema_key = "$" + "schema";
	if (type(obj) != "object" || !obj[schema_key] || obj.type != "object" || type(obj.required) != "array") {
		print("INVALID_SCHEMA:" + name);
		exit(1);
	}
}
print("OK:" + length(expected));
')
[ "$SCHEMA_CHECK" = "OK:9" ] || { echo "FAIL: schema check ($SCHEMA_CHECK)" >&2; exit 1; }
echo "  [PASS] All 9 JSON Schema files validated ($SCHEMA_CHECK)"

# 3. Verify schema_version=1, required fields, types, and enums across read/write/error responses
CONTRACT_OUT=$(ucode -L "$LIB_DIR" -e '
let dispatch = require("dpi_lab.dispatch");

function assert_true(cond, msg) {
	if (!cond) {
		warn("FAIL: " + msg + "\n");
		exit(1);
	}
}

// 3a. overview
let ov = dispatch.handle_action("{\"action\":\"overview\"}");
assert_true(ov.schema_version === 1, "overview.schema_version === 1");
assert_true(ov.success === true, "overview.success === true");
assert_true(index(["idle", "running", "cleanup_required"], ov.status) >= 0, "overview.status enum");
assert_true(type(ov.ipv6) == "object" && index(["supported", "not_configured", "unsupported", "error"], ov.ipv6.status) >= 0, "overview.ipv6.status enum");
assert_true(type(ov.utls) == "object" && type(ov.utls.available) == "bool", "overview.utls.available bool");
assert_true(type(ov.capabilities) == "object" && type(ov.capabilities.nft) == "bool", "overview.capabilities.nft bool");
assert_true(type(ov.counts) == "object" && type(ov.counts.total) == "int", "overview.counts.total int");
assert_true(type(ov.comparison) == "array" && type(ov.restore_points) == "array", "overview arrays");

// 3b. services_list, catalog_list, comparison, history_list, history_get, settings_get, restore_points
let read_actions = [
	["services_list", "services", "array"],
	["catalog_list", "catalog", "object"],
	["comparison", "comparison", "array"],
	["history_list", "history", "array"],
	["settings_get", "settings", "object"],
	["restore_points", "restore_points", "array"]
];
for (let rec in read_actions) {
	let r = dispatch.handle_action(sprintf("{\"action\":\"%s\"}", rec[0]));
	assert_true(r.schema_version === 1, rec[0] + ".schema_version === 1");
	assert_true(r.success === true, rec[0] + ".success === true");
	assert_true(type(r[rec[1]]) == rec[2], rec[0] + "." + rec[1] + " type " + rec[2]);
}

// 3c. job_status & *_status / *_result
for (let act in ["job_status", "transport_status", "media_probe_status", "node_discovery_status"]) {
	let r = dispatch.handle_action(sprintf("{\"action\":\"%s\"}", act));
	assert_true(r.schema_version === 1 && r.success === true, act + " schema_version & success");
	assert_true(r.job == null || type(r.job) == "object", act + ".job object|null");
}
for (let act in ["transport_result", "media_probe_result", "node_discovery_result"]) {
	let r = dispatch.handle_action(sprintf("{\"action\":\"%s\"}", act));
	assert_true(r.schema_version === 1 && r.success === true, act + " schema_version & success");
	assert_true(r.result == null || type(r.result) == "object", act + ".result object|null");
}

// 3d. Error responses must include schema_version=1 and never leak secrets/subscription links
let err_cases = [
	["{bad json", "invalid_json"],
	["[]", "invalid_request"],
	["{\"action\":\"nonexistent_action_xyz\"}", "unknown_action"],
	["{\"action\":\"job_status\",\"job_id\":\"../../etc/passwd\"}", "invalid_job_id"],
	["{\"action\":\"transport_start\",\"domain\":\"127.0.0.1\"}", "invalid_domain"],
	["{\"action\":\"transport_start\",\"domain\":\"www.youtube.com\",\"ip\":\"192.168.1.1\"}", "ssrf_blocked_ip"],
	["{\"action\":\"media_probe_start\",\"url\":\"http://example.com/v\"}", null]
];
for (let ec in err_cases) {
	let r = dispatch.handle_action(ec[0]);
	assert_true(r.schema_version === 1, "error schema_version for " + ec[0]);
	assert_true(r.success === false, "error success=false for " + ec[0]);
	assert_true(type(r.error) == "string" && length(r.error) > 0, "error string present");
	if (ec[1])
		assert_true(r.error == ec[1], "expected error " + ec[1] + " got " + r.error);
	let serialized = sprintf("%J", r);
	assert_true(!match(serialized, /(vless|vmess|trojan|hysteria2|ss):\/\//), "no subscription URI leak");
	assert_true(!match(serialized, /(BEGIN PRIVATE KEY|ROUTEX_SIGNING_SECRET)/), "no secret leak");
}

// 3e. cleanup & stop_all
let cl = dispatch.handle_action("{\"action\":\"cleanup\"}");
assert_true(cl.schema_version === 1 && cl.success === true && type(cl.removed_data_tmp) == "int", "cleanup contract");
let st = dispatch.handle_action("{\"action\":\"stop_all\"}");
assert_true(st.schema_version === 1 && type(st.stopped_jobs) == "array", "stop_all contract");

print("CONTRACT_OK");
')
[ "$CONTRACT_OUT" = "CONTRACT_OK" ] || { echo "FAIL: contract assertions ($CONTRACT_OUT)" >&2; exit 1; }
echo "  [PASS] All dispatch.uc success & error responses satisfy schema_version=1 contract"

# 4. Verify CLI entrypoint lab.uc emits schema_version=1 on overview, cleanup, stop, and unknown action
for cli_cmd in "overview" "cleanup" "stop"; do
	out=$(ucode -L "$LIB_DIR" "$LAB_UC" "$cli_cmd")
	printf '%s\n' "$out" | grep -q '"schema_version": 1'
done
set +e
err_out=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"unknown_cli_test"}')
err_rc=$?
set -e
[ "$err_rc" -ne 0 ] || { echo "FAIL: unknown action must return non-zero exit code" >&2; exit 1; }
printf '%s\n' "$err_out" | grep -q '"schema_version": 1'
printf '%s\n' "$err_out" | grep -q '"unknown_action"'
echo "  [PASS] CLI lab.uc emits schema_version=1 and preserves exit codes"

# 5. Verify read/write separation in /usr/bin/routex-read
for write_act in start_test cancel_test transport_start transport_cancel media_probe_start media_probe_cancel node_discovery_start node_discovery_cancel cleanup stop_all settings_save service_upsert service_remove history_clear safe_apply rollback scheduler_tick; do
	set +e
	rw_out=$(ucode "$READ_BIN" dpi_lab_action "{\"action\":\"$write_act\"}" 2>&1)
	rw_rc=$?
	set -e
	[ "$rw_rc" -ne 0 ] || { echo "FAIL: routex-read allowed write action $write_act" >&2; exit 1; }
	printf '%s\n' "$rw_out" | grep -q 'permission_denied'
done
echo "  [PASS] routex-read blocks all 17 mutating DPI Lab actions with permission_denied"

echo ""
echo "=== All DPI Lab JSON Contract Tests PASSED ==="
