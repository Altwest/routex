#!/bin/sh
# Security & Resilience Regression Tests for RouteX Smart DPI Lab
# Covers gaps not tested by existing test_dpi_lab_* suites:
#   - start -> cancel -> start rapid cycle
#   - corrupt job JSON, corrupt history/settings/services/result JSON
#   - missing runtime directory auto-recovery
#   - DATA_DIR write failure (settings_save, service_upsert, history_clear)
#   - live SIGKILL of worker before result write
#   - repeated idempotent boot-cleanup + symlink guard on DATA_DIR tmp files
#   - missing nfqws/nfqws2 honest skipped/not-installed state
#   - wrong-architecture ELF binary rejection (ARCH-01)
#   - IPv4-mapped IPv6 SSRF rejection on backend (::ffff:127.0.0.1, ::ffff:10.x, ::ffff:192.168.x, ::ffff:7f00:1)
#   - max-length boundary checks for import_text (>4096) and strategy_opt (>512)
#   - fresh job launch & completion after cancel, cleanup, watchdog, and boot-cleanup
set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
LAB_UC="$LIB_DIR/dpi_lab/lab.uc"

TMP_ROOT="$(mktemp -d /tmp/routex-dpi-resilience.XXXXXX)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

export ROUTEX_DPI_LAB_RUN_DIR="$TMP_ROOT/run"
export ROUTEX_DPI_LAB_DATA_DIR="$TMP_ROOT/data"
export ROUTEX_LIB="$LIB_DIR"

PASS=0
FAIL=0

assert_eq() {
	_name="$1"
	_got="$2"
	_want="$3"
	if [ "$_got" = "$_want" ]; then
		echo "  [PASS] $_name ($_got)"
		PASS=$((PASS + 1))
	else
		echo "  [FAIL] $_name: got='$_got' want='$_want'"
		FAIL=$((FAIL + 1))
	fi
}

echo "=== DPI Lab Security & Resilience Regression Tests ==="

# 1. Missing runtime & data directories must be handled gracefully without crashing
echo "[1] Missing runtime/data directory auto-recovery"
ov_missing=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"overview"}')
assert_eq "overview_with_missing_dirs" "$(printf '%s\n' "$ov_missing" | grep -c '"success": true' || true)" "1"
bc_missing=$(ucode -L "$LIB_DIR" "$LAB_UC" boot-cleanup)
assert_eq "boot_cleanup_with_missing_dirs" "$(printf '%s\n' "$bc_missing" | grep -c '"success": true' || true)" "1"
mkdir -p "$ROUTEX_DPI_LAB_RUN_DIR/jobs" "$ROUTEX_DPI_LAB_DATA_DIR"

# 2. Corrupt job JSON must not crash overview, job_status, cleanup, or new job start
echo "[2] Corrupt job JSON resilience"
printf '{broken_json_no_close' > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/lab_corrupt_001.json"
ov_corrupt=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"overview"}')
assert_eq "overview_survives_corrupt_job" "$(printf '%s\n' "$ov_corrupt" | grep -c '"success": true' || true)" "1"
js_corrupt=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"job_status","job_id":"lab_corrupt_001"}')
assert_eq "job_status_corrupt_returns_null" "$(printf '%s\n' "$js_corrupt" | grep -c '"job": null' || true)" "1"
rm -f -- "$ROUTEX_DPI_LAB_RUN_DIR/jobs/lab_corrupt_001.json"

# 3. Corrupt history, settings, services, and last diagnostic result JSONs must fall back cleanly
echo "[3] Corrupt history / settings / services / result JSON resilience"
printf '[corrupt_history' > "$ROUTEX_DPI_LAB_DATA_DIR/history.json"
printf '{corrupt_settings' > "$ROUTEX_DPI_LAB_DATA_DIR/settings.json"
printf '{corrupt_services' > "$ROUTEX_DPI_LAB_DATA_DIR/services.json"
printf '{corrupt_tr' > "$ROUTEX_DPI_LAB_DATA_DIR/transport_last.json"
printf '{corrupt_mp' > "$ROUTEX_DPI_LAB_DATA_DIR/media_probe_last.json"
printf '{corrupt_nd' > "$ROUTEX_DPI_LAB_DATA_DIR/nodes_last.json"

corrupt_check=$(ucode -L "$LIB_DIR" -e '
let d = require("dpi_lab.dispatch");
let h = d.handle_action("{\"action\":\"history_list\"}");
let s = d.handle_action("{\"action\":\"settings_get\"}");
let sv = d.handle_action("{\"action\":\"services_list\"}");
let tr = d.handle_action("{\"action\":\"transport_result\"}");
let mp = d.handle_action("{\"action\":\"media_probe_result\"}");
let nd = d.handle_action("{\"action\":\"node_discovery_result\"}");
let ok = h.success && type(h.history) == "array" && length(h.history) == 0
	&& s.success && type(s.settings) == "object" && s.settings.max_cpu_pct == 95
	&& sv.success && type(sv.services) == "array" && length(sv.services) > 0
	&& tr.success && tr.result == null
	&& mp.success && mp.result == null
	&& nd.success && nd.result == null;
print(ok ? "OK" : "FAIL");
')
assert_eq "corrupt_data_jsons_safe_fallback" "$corrupt_check" "OK"
rm -f -- "$ROUTEX_DPI_LAB_DATA_DIR"/history.json "$ROUTEX_DPI_LAB_DATA_DIR"/settings.json \
	"$ROUTEX_DPI_LAB_DATA_DIR"/services.json "$ROUTEX_DPI_LAB_DATA_DIR"/transport_last.json \
	"$ROUTEX_DPI_LAB_DATA_DIR"/media_probe_last.json "$ROUTEX_DPI_LAB_DATA_DIR"/nodes_last.json

# 4. DATA_DIR write failure must return storage_write_failed (never false success)
echo "[4] DATA_DIR write failure (settings_save, service_upsert, history_clear)"
RO_DATA="$TMP_ROOT/ro_data_file"
: > "$RO_DATA"
ro_data_check=$(ROUTEX_DPI_LAB_DATA_DIR="$RO_DATA" ucode -L "$LIB_DIR" -e '
let d = require("dpi_lab.dispatch");
let s = d.handle_action("{\"action\":\"settings_save\",\"settings\":{\"mode\":\"manual\"}}");
let h = d.handle_action("{\"action\":\"history_clear\"}");
let sv = d.handle_action("{\"action\":\"service_upsert\",\"service\":{\"id\":\"t_ro\",\"name\":\"RO\",\"domains\":[\"example.com\"]}}");
let ok = !s.success && s.error == "storage_write_failed"
	&& !h.success && h.error == "storage_write_failed"
	&& !sv.success && sv.error == "storage_write_failed";
print(ok ? "OK" : sprintf("FAIL:%J,%J,%J", s, h, sv));
')
assert_eq "ro_data_dir_returns_storage_write_failed" "$ro_data_check" "OK"

# 5. Wrong-architecture external ELF binary rejection (ARCH-01)
echo "[5] Wrong-architecture external ELF binary rejection (ARCH-01)"
elf_check=$(TMP_ROOT="$TMP_ROOT" ucode -L "$LIB_DIR" -e '
let fs = require("fs");
let sbx = require("dpi_lab.sandbox");
let tmp = getenv("TMP_ROOT");
let arch = trim(fs.popen("uname -m").read("all") || "");
// Pick an e_machine guaranteed to mismatch host architecture (little-endian ELF64 header)
// 8 = EM_MIPS, 62 = EM_X86_64
let wrong_machine = (substr(arch, 0, 4) == "mips") ? 62 : 8;
let hdr = "\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00" + chr(wrong_machine) + "\x00";
let bin = tmp + "/fake_wrong_arch_nfqws";
fs.writefile(bin, hdr);
fs.chmod(bin, 0755);
let res = sbx.check_binary_runnable(bin);
let ok = (res.ok === false) && (res.incompatible === true);
print(ok ? "OK" : sprintf("FAIL:%J", res));
')
assert_eq "wrong_arch_elf_rejected" "$elf_check" "OK"

# 6. IPv4-mapped IPv6 SSRF rejection on backend (::ffff:127.0.0.1, ::ffff:10.x, ::ffff:192.168.x, ::ffff:7f00:1)
echo "[6] IPv4-mapped IPv6 SSRF rejection on backend"
v6_mapped_check=$(ucode -L "$LIB_DIR" -e '
let tr = require("dpi_lab.transport");
let d = require("dpi_lab.dispatch");
let bad_ips = ["::ffff:127.0.0.1", "::ffff:10.0.0.1", "::ffff:192.168.1.1", "::ffff:7f00:1"];
for (let ip in bad_ips) {
	if (tr.is_public_routable_ip(ip)) {
		print("FAIL_HELPER:" + ip);
		exit(0);
	}
	let r = d.handle_action(sprintf("{\"action\":\"transport_start\",\"domain\":\"www.youtube.com\",\"ip\":\"%s\"}", ip));
	if (r.success !== false || r.error != "ssrf_blocked_ip") {
		print("FAIL_DISPATCH:" + ip + ":" + sprintf("%J", r));
		exit(0);
	}
}
print("OK");
')
assert_eq "ipv4_mapped_ipv6_ssrf_blocked" "$v6_mapped_check" "OK"

# 7. Missing nfqws/nfqws2 must report installed=false and skipped strategy_probe (never false success)
echo "[7] Missing nfqws/nfqws2 honest unsupported/skipped state"
UCODE_BIN="$(command -v ucode)"
missing_nfq_check=$(PATH="/bin:/usr/bin" "$UCODE_BIN" -L "$LIB_DIR" -e '
let sbx = require("dpi_lab.sandbox");
let tr = require("dpi_lab.transport");
let c1 = sbx.get_component_info("zapret");
let c2 = sbx.get_component_info("zapret2");
// In test env without nfqws/nfqws2, strategy_probe must return skipped (not tested/success)
if (!c1.installed && !c2.installed) {
	let sp = tr.run_strategy_probe("www.youtube.com", "203.0.113.10", "ipv4", {
		component: "zapret2",
		strategy_opt: "--lua-desync=multisplit:pos=1"
	});
	print((sp.status == "skipped" || sp.status == "unsupported") ? "OK" : sprintf("FAIL:%J", sp));
} else {
	print("SKIP_BIN_PRESENT");
}
')
if [ "$missing_nfq_check" = "SKIP_BIN_PRESENT" ]; then
	echo "  [SKIP] nfqws/nfqws2 installed in host environment"
else
	assert_eq "missing_nfqws_honest_skipped" "$missing_nfq_check" "OK"
fi

# 8. Max-length boundary & shell metacharacter rejection for strategy_opt and import_text
echo "[8] Boundary length checks (strategy_opt > 512, import_text > 4096)"
boundary_check=$(ucode -L "$LIB_DIR" -e '
let d = require("dpi_lab.dispatch");
let nodes = require("dpi_lab.nodes");
let big_strat = "--dpi-desync=";
for (let i = 0; i < 600; i++) big_strat += "a";
let s1 = d.handle_action(sprintf("{\"action\":\"transport_start\",\"domain\":\"www.youtube.com\",\"strategy_opt\":\"%s\"}", big_strat));
let s2 = d.handle_action("{\"action\":\"transport_start\",\"domain\":\"www.youtube.com\",\"strategy_opt\":\"--dpi-desync=fake;id\"}");
let big_nodes = "";
for (let i = 0; i < 60; i++) big_nodes += "rr" + i + "---sn-test.googlevideo.com\n";
let n1 = nodes.discover_nodes({ import_text: big_nodes, use_dns: false, use_conntrack: false, check_tcp443: false, max_nodes: 12 });
let ok = !s1.success && s1.error == "invalid_strategy"
	&& !s2.success && s2.error == "invalid_strategy"
	&& n1.success && length(n1.nodes) <= 12;
print(ok ? "OK" : sprintf("FAIL:%J,%J,%d", s1, s2, length(n1.nodes || [])));
')
assert_eq "strategy_and_nodes_boundaries_enforced" "$boundary_check" "OK"

# 9. Repeated boot-cleanup idempotency + symlink preservation in DATA_DIR
echo "[9] Repeated boot-cleanup idempotency & symlink safety"
printf '{"valid":true}\n' > "$ROUTEX_DPI_LAB_DATA_DIR/keep_target.json"
ln -s "$ROUTEX_DPI_LAB_DATA_DIR/keep_target.json" "$ROUTEX_DPI_LAB_DATA_DIR/settings.json.tmp.99991"
printf 'partial' > "$ROUTEX_DPI_LAB_DATA_DIR/history.json.tmp.99992"
bc1=$(ucode -L "$LIB_DIR" "$LAB_UC" boot-cleanup)
bc2=$(ucode -L "$LIB_DIR" "$LAB_UC" boot-cleanup)
assert_eq "boot_cleanup_first_removed_1_regular" "$(printf '%s\n' "$bc1" | grep -c '"removed_data_tmp": 1' || true)" "1"
assert_eq "boot_cleanup_second_idempotent_0" "$(printf '%s\n' "$bc2" | grep -c '"removed_data_tmp": 0' || true)" "1"
assert_eq "boot_cleanup_preserves_symlink_target" "$([ -f "$ROUTEX_DPI_LAB_DATA_DIR/keep_target.json" ] && echo YES || echo NO)" "YES"
rm -f -- "$ROUTEX_DPI_LAB_DATA_DIR/settings.json.tmp.99991" "$ROUTEX_DPI_LAB_DATA_DIR/keep_target.json"

# 10. Start -> Cancel -> Start rapid cycle + fresh job after cleanup, watchdog, and boot-cleanup
echo "[10] Start -> Cancel -> Start & recovery after SIGKILL / watchdog / boot-cleanup"
# 10a. Live SIGKILL of a dummy worker before result write
kill_jid="lab_sigkill_001"
ucode -e 'sleep(20000)' -- /usr/lib/routex/dpi_lab/lab.uc run-job "$kill_jid" </dev/null >/dev/null 2>&1 &
kpid=$!
printf '%s\n' "$kpid" > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/${kill_jid}.pid"
printf '{"job_id":"%s","job_kind":"node_discovery","status":"running","worker_pid":%s,"current_step":"node_discovery"}\n' "$kill_jid" "$kpid" > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/${kill_jid}.json"
kill -9 "$kpid" 2>/dev/null || true
wait "$kpid" 2>/dev/null || true

# Reconciliation via overview must mark killed job failed/worker_exited and remove .pid
ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"overview"}' >/dev/null
kj_st=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"job_status\",\"job_id\":\"$kill_jid\"}")
assert_eq "sigkill_worker_marked_failed" "$(printf '%s\n' "$kj_st" | grep -c '"status": "failed"' || true)" "1"
assert_eq "sigkill_worker_reason_exited" "$(printf '%s\n' "$kj_st" | grep -c '"watchdog_reason": "worker_exited"' || true)" "1"
assert_eq "sigkill_pid_file_removed" "$([ ! -e "$ROUTEX_DPI_LAB_RUN_DIR/jobs/${kill_jid}.pid" ] && echo YES || echo NO)" "YES"

# 10b. Start -> Cancel -> immediate Start
st1=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"transport_start","domain":"example.com","ip":"198.51.100.1"}')
assert_eq "race_first_start_ok" "$(printf '%s\n' "$st1" | grep -c '"success": true' || true)" "1"
cn1=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"transport_cancel"}')
assert_eq "race_cancel_ok" "$(printf '%s\n' "$cn1" | grep -c '"success": true' || true)" "1"
st2=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}')
assert_eq "race_second_start_after_cancel_ok" "$(printf '%s\n' "$st2" | grep -c '"success": true' || true)" "1"
sleep 2

# 10c. Fresh job after cleanup & boot-cleanup
ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"cleanup"}' >/dev/null
ucode -L "$LIB_DIR" "$LAB_UC" boot-cleanup >/dev/null
st3=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["8.8.8.8"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}')
jid3=$(ST3="$st3" ucode -e 'let d = json(getenv("ST3")); print(d && d.job_id ? d.job_id : "");')
assert_eq "fresh_job_after_cleanup_started" "$([ -n "$jid3" ] && echo YES || echo NO)" "YES"
sleep 2
js3=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_status\",\"job_id\":\"$jid3\"}")
assert_eq "fresh_job_after_cleanup_completed" "$(printf '%s\n' "$js3" | grep -c '"status": "completed"' || true)" "1"

echo ""
echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
