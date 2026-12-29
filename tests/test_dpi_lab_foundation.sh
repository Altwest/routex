#!/bin/sh
# shellcheck shell=dash
#
# RouteX Smart DPI Lab — Task 2 Foundation Tests
# Covers:
# 1. ucode -c syntax check across all dpi_lab/*.uc modules
# 2. IPv6 capability detection (missing, ULA-only, global+default, partial)
# 3. Sandbox & measurement IPv4/IPv6 separation and sandbox-bypass protection
# 4. uTLS capability, strict profile validation, and transparent curl fallback
# 5. Job kind backward compatibility, watchdog crash/stall cleanup, and Quick/Smart/Full regression

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode not found" >&2
	exit 1
fi

TMP_DIR=$(mktemp -d /tmp/routex-dpi-lab-t2.XXXXXX)
cleanup() {
	rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

echo "[*] 1. Checking ucode syntax for all dpi_lab/*.uc..."
for f in "$LIB_DIR"/dpi_lab/*.uc; do
	ucode -c -o /dev/null "$f"
done
echo "[PASS] ucode -c passed for all dpi_lab/*.uc"

echo "[*] 2. Testing IPv6 capability detection (dpi_lab/ipv6.uc)..."
cat >"$TMP_DIR/test_ipv6.uc" <<'EOF'
let ipv6 = require("dpi_lab.ipv6");

// Case A: /proc/net/if_inet6 missing -> unsupported
let c_unsup = ipv6.detect_capability({ proc_if_inet6: "/nonexistent/if_inet6", default_route_output: "" });
if (c_unsup.supported !== false || c_unsup.status != "unsupported" || c_unsup.schema_version != 1) {
	warn("Expected unsupported when if_inet6 missing, got: " + sprintf("%.2J\n", c_unsup));
	exit(1);
}

// Case B: Only loopback + link-local -> not_configured
let only_ll =
	"00000000000000000000000000000001 01 80 10 80 lo\n" +
	"fe80000000000000123456fffe789abc 02 40 20 80 eth0\n";
let c_none = ipv6.detect_capability({ if_inet6_content: only_ll, default_route_output: "" });
if (c_none.supported !== false || c_none.status != "not_configured" || c_none.has_global_address !== false || c_none.has_default_route !== false) {
	warn("Expected not_configured with no global IPv6, got: " + sprintf("%.2J\n", c_none));
	exit(1);
}

// Case C: ULA-only on br-lan (scope 00, like OpenWrt 24.10.6 / 25.12.3 default) -> not_configured + ula_only
let only_ula =
	"00000000000000000000000000000001 01 80 10 80 lo\n" +
	"fdceba2b42a300000000000000000001 05 40 00 80 br-lan\n" +
	"fe80000000000000505400fffe123456 05 40 20 80 br-lan\n";
let c_ula = ipv6.detect_capability({ if_inet6_content: only_ula, default_route_output: "" });
if (c_ula.supported !== false || c_ula.status != "not_configured" || c_ula.has_global_address !== false || c_ula.ula_only !== true) {
	warn("Expected not_configured + ula_only for ULA on br-lan, got: " + sprintf("%.2J\n", c_ula));
	exit(1);
}

// Case D: Global unicast + default route -> supported
let with_global =
	only_ula +
	"2a0014504001081b000000000000200e 02 40 00 80 wan\n";
let c_ok = ipv6.detect_capability({ if_inet6_content: with_global, default_route_output: "default via fe80::1 dev wan proto ra metric 512\n" });
if (c_ok.supported !== true || c_ok.status != "supported" || c_ok.has_global_address !== true || c_ok.has_default_route !== true) {
	warn("Expected supported for global IPv6 + default route, got: " + sprintf("%.2J\n", c_ok));
	exit(1);
}

// Case E: Global unicast WITHOUT default route -> not_configured
let c_nort = ipv6.detect_capability({ if_inet6_content: with_global, default_route_output: "" });
if (c_nort.supported !== false || c_nort.status != "not_configured" || c_nort.has_global_address !== true || c_nort.has_default_route !== false) {
	warn("Expected not_configured without default route, got: " + sprintf("%.2J\n", c_nort));
	exit(1);
}

// Case F: Default route present, but only ULA address -> not_configured
let c_rt_only = ipv6.detect_capability({ if_inet6_content: only_ula, default_route_output: "default via fe80::1 dev wan\n" });
if (c_rt_only.supported !== false || c_rt_only.status != "not_configured" || c_rt_only.has_global_address !== false || c_rt_only.has_default_route !== true) {
	warn("Expected not_configured when default route has no global unicast address, got: " + sprintf("%.2J\n", c_rt_only));
	exit(1);
}

// Case G: split_ips_by_family
let sp = ipv6.split_ips_by_family([ "142.250.74.78", "2a00:1450:4001:81b::200e", "142.250.74.78", "bad;ip", "999.1.1.1" ]);
if (length(sp.ipv4) != 1 || sp.ipv4[0] != "142.250.74.78" || length(sp.ipv6) != 1 || sp.ipv6[0] != "2a00:1450:4001:81b::200e") {
	warn("split_ips_by_family failed: " + sprintf("%.2J\n", sp));
	exit(1);
}
print("[PASS] IPv6 capability and family helpers\n");
EOF
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$TMP_DIR/test_ipv6.uc"

echo "[*] 3. Testing uTLS capability, profile validation, and curl fallback (dpi_lab/utls.uc)..."
MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$MOCK_BIN"
cat >"$MOCK_BIN/utlscurl-ok" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
	echo "utlscurl 1.0-mock"
	exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN/utlscurl-ok"

cat >"$TMP_DIR/test_utls.uc" <<'EOF'
let utls = require("dpi_lab.utls");

// Missing utlscurl -> unsupported + transparent curl fallback
let cap_miss = utls.get_capability({ binary_path: "/nonexistent/utlscurl" });
if (cap_miss.schema_version != 1 || cap_miss.available !== false || cap_miss.status != "unsupported" ||
	length(cap_miss.profiles) != 0 || cap_miss.fallback != "curl") {
	warn("Unexpected missing utlscurl capability: " + sprintf("%.2J\n", cap_miss));
	exit(1);
}
let fb = utls.resolve_client("chrome", { binary_path: "/nonexistent/utlscurl" });
if (!fb.ok || fb.engine != "curl" || fb.fallback_used !== true || fb.profile != "chrome") {
	warn("Expected transparent curl fallback: " + sprintf("%.2J\n", fb));
	exit(1);
}

// Unknown / malicious profiles MUST be rejected
for (let bad in [ "opera", "Chrome", "chrome;id", "chrome $(whoami)", "../etc/passwd", "123" ]) {
	let r = utls.resolve_client(bad, { binary_path: "/nonexistent/utlscurl" });
	if (r.ok !== false || r.error != "invalid_utls_profile") {
		warn("Expected rejection for profile '" + bad + "', got: " + sprintf("%.2J\n", r));
		exit(1);
	}
}

// Available mock utlscurl -> available + all 6 fixed profiles
let mock_bin = getenv("MOCK_UTLS_BIN");
let cap_ok = utls.get_capability({ binary_path: mock_bin });
if (cap_ok.available !== true || cap_ok.status != "available" || length(cap_ok.profiles) != 6) {
	warn("Expected available utlscurl capability: " + sprintf("%.2J\n", cap_ok));
	exit(1);
}
let cl_and = utls.resolve_client("android", { binary_path: mock_bin });
if (!cl_and.ok || cl_and.engine != "utls" || cl_and.hello != "chrome" || cl_and.fallback_used !== false) {
	warn("Expected utls android->chrome mapping: " + sprintf("%.2J\n", cl_and));
	exit(1);
}
print("[PASS] uTLS capability, strict profile allowlist, and curl fallback\n");
EOF
MOCK_UTLS_BIN="$MOCK_BIN/utlscurl-ok" ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$TMP_DIR/test_utls.uc"

echo "[*] 4. Testing sandbox IPv4/IPv6 sets, measurement family reporting, and bypass protection..."
NFT_LOG="$TMP_DIR/nft_applied.txt"
NFT_STATE="$TMP_DIR/nft_table_present"

cat >"$MOCK_BIN/nft" <<EOF
#!/bin/sh
if [ "\$1" = "-f" ] && [ -f "\$2" ]; then
	cp "\$2" "$NFT_LOG"
	touch "$NFT_STATE"
	exit 0
fi
if [ "\$1" = "list" ] && [ "\$2" = "table" ] && [ "\$3" = "inet" ] && [ "\$4" = "RouteXLabSandbox" ]; then
	[ -f "$NFT_STATE" ] && exit 0 || exit 1
fi
if [ "\$1" = "delete" ] && [ "\$2" = "table" ] && [ "\$3" = "inet" ] && [ "\$4" = "RouteXLabSandbox" ]; then
	rm -f "$NFT_STATE"
	exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN/nft"

cat >"$MOCK_BIN/dig" <<'EOF'
#!/bin/sh
for a in "$@"; do
	if [ "$a" = "AAAA" ]; then
		echo "2a00:1450:4001:81b::200e"
		exit 0
	fi
done
echo "142.250.74.78"
exit 0
EOF
chmod +x "$MOCK_BIN/dig"

cat >"$MOCK_BIN/curl" <<'EOF'
#!/bin/sh
# Fast mock curl supporting both connectivity check and LAB_METRICS format
for a in "$@"; do
	case "$a" in
		*LAB_METRICS*)
			printf '\nLAB_METRICS:204 0.045 0.090 0.120 512000 1024\n'
			exit 0
			;;
	esac
done
printf '204'
exit 0
EOF
chmod +x "$MOCK_BIN/curl"

cat >"$MOCK_BIN/nfqws2" <<'EOF'
#!/bin/sh
sleep 30
EOF
chmod +x "$MOCK_BIN/nfqws2"

# Fake /proc/net/if_inet6 files for ULA-only vs Global IPv6
cat >"$TMP_DIR/if_inet6_ula" <<'EOF'
00000000000000000000000000000001 01 80 10 80 lo
fdceba2b42a300000000000000000001 05 40 00 80 br-lan
EOF

cat >"$TMP_DIR/if_inet6_global" <<'EOF'
00000000000000000000000000000001 01 80 10 80 lo
2a0014504001081b000000000000200e 02 40 00 80 wan
EOF

cat >"$TMP_DIR/test_sandbox_meas.uc" <<'EOF'
let fs = require("fs");
let sandbox = require("dpi_lab.sandbox");
let meas = require("dpi_lab.measurement");
let ipv6 = require("dpi_lab.ipv6");

let nft_log = getenv("ROUTEX_TEST_NFT_LOG");
let svc = {
	id: "youtube",
	name: "YouTube",
	domains: [ "www.youtube.com" ],
	probe_url: "https://www.youtube.com/generate_204",
	speed_url: "https://www.youtube.com/generate_204",
	port: 443,
	expected_codes: [ 200, 204 ]
};

// 4a. DNS resolves both IPv4 and IPv6 separated by family
let resolved = meas.resolve_service_ips(svc);
if (!resolved.ok || length(resolved.ipv4_ips) != 1 || length(resolved.ipv6_ips) != 1) {
	warn("Expected dual-stack DNS resolution: " + sprintf("%.2J\n", resolved));
	exit(1);
}

// 4b. Under ULA-only (IPv6 not_configured), sandbox MUST NOT create lab_targets_v6
let sbx1 = sandbox.create_session({
	component: "zapret2",
	service: "youtube",
	strategy_id: "z2_multisplit_lua",
	strategy_opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld",
	target_ips: resolved.ipv4_ips,
	target_ipv6_ips: resolved.ipv6_ips
});
if (!sbx1.ok) { warn("create_session 1 failed: " + sbx1.error); exit(1); }
let val1 = sandbox.validate_session(sbx1.session);
if (!val1.ok) { warn("validate_session 1 failed: " + val1.message); exit(1); }
let st1 = sandbox.start_session(sbx1.session, val1.comp);
if (!st1.ok) { warn("start_session 1 failed: " + st1.message); exit(1); }
let nft1 = fs.readfile(nft_log) || "";
if (index(nft1, "lab_targets_v4") < 0 || index(nft1, "lab_targets_v6") >= 0 || sbx1.session.ipv6_active !== false) {
	warn("IPv6 set must NOT be created when IPv6 is not_configured:\n" + nft1);
	sandbox.cleanup_session(sbx1.session);
	exit(1);
}
let m1 = meas.measure_service(svc, {
	repeats: 1,
	ipv6_capability: resolved.ipv6_capability,
	sandbox_ipv6_active: sbx1.session.ipv6_active,
	target_ipv6_ips: resolved.ipv6_ips
});
sandbox.cleanup_session(sbx1.session);
if (m1.family != "ipv4" || m1.families.ipv6.status != "not_tested" || m1.families.ipv6.available !== false) {
	warn("Expected ipv6 not_tested under ULA-only: " + sprintf("%.2J\n", m1.families));
	exit(1);
}

// 4c. Under Global IPv6 supported, verify bypass protection: if sandbox_ipv6_active=false, IPv6 MUST remain not_tested
let cap_ok = ipv6.detect_capability({
	if_inet6_content: fs.readfile(getenv("ROUTEX_TEST_IF6_GLOBAL")),
	default_route_output: "default via fe80::1 dev wan\n"
});
let m_bypass = meas.measure_service(svc, {
	repeats: 1,
	ipv6_capability: cap_ok,
	sandbox_ipv6_active: false,
	target_ipv6_ips: resolved.ipv6_ips
});
if (m_bypass.families.ipv6.status != "not_tested" || m_bypass.families.ipv6.available !== false) {
	warn("Bypass protection failed: IPv6 was marked tested without sandbox_ipv6_active!\n");
	exit(1);
}

print("[PASS] Sandbox IPv4/IPv6 sets (ULA-only) and bypass protection\n");
EOF
cat >"$TMP_DIR/loadavg_low" <<'EOF'
0.05 0.05 0.05 1/50 1000
EOF

PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/run1" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/data1" \
ROUTEX_DPI_LAB_PROC_LOADAVG="$TMP_DIR/loadavg_low" \
ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
ZAPRET2_NFQWS2_BIN="$MOCK_BIN/nfqws2" \
ROUTEX_TEST_NFT_LOG="$NFT_LOG" \
ROUTEX_TEST_IF6_GLOBAL="$TMP_DIR/if_inet6_global" \
	ucode -L "$LIB_DIR" "$TMP_DIR/test_sandbox_meas.uc"

# Now verify sandbox WITH global IPv6 enabled creates BOTH lab_targets_v4 and lab_targets_v6
cat >"$TMP_DIR/test_sandbox_dual.uc" <<'EOF'
let fs = require("fs");
let sandbox = require("dpi_lab.sandbox");
let meas = require("dpi_lab.measurement");

let nft_log = getenv("ROUTEX_TEST_NFT_LOG");
let svc = {
	id: "youtube",
	name: "YouTube",
	domains: [ "www.youtube.com" ],
	probe_url: "https://www.youtube.com/generate_204",
	speed_url: "https://www.youtube.com/generate_204",
	port: 443,
	expected_codes: [ 200, 204 ]
};

// Null/invalid session guards must return invalid_session without crashing ucode
let v_null = sandbox.validate_session(null);
if (!v_null || v_null.ok !== false || v_null.error != "invalid_session") {
	warn("Expected invalid_session for validate_session(null): " + sprintf("%.2J\n", v_null));
	exit(1);
}
let s_null = sandbox.start_session(null, null);
if (!s_null || s_null.ok !== false || s_null.error != "invalid_session") {
	warn("Expected invalid_session for start_session(null): " + sprintf("%.2J\n", s_null));
	exit(1);
}
let c_null = sandbox.cleanup_session(null);
if (!c_null || c_null.ok !== false || c_null.error != "invalid_session") {
	warn("Expected invalid_session for cleanup_session(null): " + sprintf("%.2J\n", c_null));
	exit(1);
}

let resolved = meas.resolve_service_ips(svc);
let sbx = sandbox.create_session({
	component: "zapret2",
	service: "youtube",
	strategy_id: "z2_multisplit_lua",
	strategy_opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld",
	target_ips: resolved.ipv4_ips,
	target_ipv6_ips: resolved.ipv6_ips
});
if (!sbx.ok) { warn("dual create_session failed: " + sbx.error + " " + (sbx.message || "")); exit(1); }
let val = sandbox.validate_session(sbx.session);
if (!val.ok) { warn("dual validate_session failed: " + val.error + " " + (val.message || "")); sandbox.cleanup_session(sbx.session); exit(1); }
let st = sandbox.start_session(sbx.session, val.comp);
if (!st.ok) { warn("dual start_session failed: " + st.message); exit(1); }
let nft_txt = fs.readfile(nft_log) || "";
if (index(nft_txt, "lab_targets_v4") < 0 || index(nft_txt, "lab_targets_v6") < 0 || sbx.session.ipv6_active !== true) {
	warn("Expected both lab_targets_v4 and lab_targets_v6 when global IPv6 is supported:\n" + nft_txt);
	sandbox.cleanup_session(sbx.session);
	exit(1);
}
let m = meas.measure_service(svc, {
	repeats: 1,
	ipv6_capability: resolved.ipv6_capability,
	sandbox_ipv6_active: sbx.session.ipv6_active,
	target_ipv6_ips: resolved.ipv6_ips
});
sandbox.cleanup_session(sbx.session);
if (m.family != "dual" || m.families.ipv6.status != "tested" || m.families.ipv6.available !== true) {
	warn("Expected dual-stack tested result: " + sprintf("%.2J\n", m.families));
	exit(1);
}
print("[PASS] Dual-stack sandbox (lab_targets_v4 + lab_targets_v6) and measurement\n");
EOF
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/run2" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/data2" \
ROUTEX_DPI_LAB_PROC_LOADAVG="$TMP_DIR/loadavg_low" \
ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_global" \
ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="default via fe80::1 dev wan" \
ZAPRET2_NFQWS2_BIN="$MOCK_BIN/nfqws2" \
ROUTEX_TEST_NFT_LOG="$NFT_LOG" \
	ucode -L "$LIB_DIR" "$TMP_DIR/test_sandbox_dual.uc"

echo "[*] 5. Testing job_kind, watchdog crash/stall cleanup, and Quick test regression (dpi_lab/lab.uc)..."
cat >"$TMP_DIR/test_watchdog_and_job.uc" <<'EOF'
let fs = require("fs");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");

let lib_dir = getenv("ROUTEX_LIB");
let lab_uc = lib_dir + "/dpi_lab/lab.uc";
let nft_state = getenv("ROUTEX_TEST_NFT_STATE");

function lab_action(payload) {
	let cmd = "ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(lab_uc) +
		" action " + common.shell_quote(sprintf("%J", payload));
	let r = common.capture_cmd(cmd);
	return json(r.out);
}

// 5a. Unknown job_kind must be rejected cleanly
let bad_k = lab_action({ action: "start_test", job_kind: "bogus_kind" });
if (bad_k.success !== false || bad_k.error != "invalid_job_kind") {
	warn("Expected invalid_job_kind, got: " + sprintf("%.2J\n", bad_k));
	exit(1);
}

// 5b. Simulated crashed worker with orphaned sandbox -> overview watchdog cleans sandbox & marks failed
let sbx = sandbox.create_session({
	component: "zapret2",
	service: "youtube",
	strategy_id: "z2_multisplit_lua",
	strategy_opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld",
	target_ips: [ "142.250.74.78" ]
});
let val = sandbox.validate_session(sbx.session);
let st = sandbox.start_session(sbx.session, val.comp);
if (!st.ok || fs.stat(nft_state) == null) {
	warn("Failed to set up orphan sandbox for crash test\n");
	exit(1);
}
let orphan_pid = sbx.session.child_pid;
let crash_job_id = "lab_crash_test_0001";
common.write_json_atomic(common.JOBS_DIR + "/" + crash_job_id + ".json", {
	job_id: crash_job_id,
	job_kind: "strategy_test",
	mode: "quick",
	status: "running",
	worker_pid: 999999,
	worker_starttime: "12345",
	created_at: time() - 10,
	updated_at: time() - 10,
	heartbeat_at: time() - 10
});
fs.writefile(common.JOBS_DIR + "/" + crash_job_id + ".pid", "999999\n");

let ov_crash = lab_action({ action: "overview" });
if (!ov_crash.success || ov_crash.active_job != null) {
	warn("Expected crashed job to be cleared from active_job\n");
	exit(1);
}
let crashed = common.read_json_file(common.JOBS_DIR + "/" + crash_job_id + ".json");
if (!crashed || crashed.status != "failed" || crashed.watchdog_triggered !== true || crashed.watchdog_reason != "worker_exited") {
	warn("Expected watchdog worker_exited state, got: " + sprintf("%.2J\n", crashed));
	exit(1);
}
if (fs.stat(nft_state) != null || common.is_pid_alive(orphan_pid)) {
	warn("Orphaned sandbox nft/process was NOT cleaned after worker crash!\n");
	exit(1);
}

// 5c. Watchdog stall test: launch a real worker that stalls, verify watchdog terminates it & cleans sandbox
// Create a mock slow curl so the worker stays alive inside run-job
let slow_curl = getenv("ROUTEX_TEST_SLOW_CURL");
let stall_job_id = "lab_stall_test_0002";
let sbx2 = sandbox.create_session({
	component: "zapret2",
	service: "youtube",
	strategy_id: "z2_multisplit_lua",
	strategy_opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld",
	target_ips: [ "142.250.74.78" ]
});
let val2 = sandbox.validate_session(sbx2.session);
let st2 = sandbox.start_session(sbx2.session, val2.comp);
if (!st2.ok) { warn("Failed to start sandbox2 for stall test\n"); exit(1); }
let orphan_pid2 = sbx2.session.child_pid;

// Spawn a real dummy ucode process whose cmdline matches dpi_lab/lab.uc run-job <stall_job_id>
let dummy_cmd = "ucode -e 'sleep(20000)' -- /usr/lib/routex/dpi_lab/lab.uc run-job " + stall_job_id +
	" >/dev/null 2>&1 & echo $! > " + common.shell_quote(common.JOBS_DIR + "/" + stall_job_id + ".pid");
common.capture_cmd(dummy_cmd);
sleep(200);
let spid = int(common.trim_str(fs.readfile(common.JOBS_DIR + "/" + stall_job_id + ".pid") || "0"));
let sstart = common.get_pid_starttime(spid);
if (spid <= 1 || !common.is_dpi_lab_worker_pid(spid, stall_job_id, sstart)) {
	warn("Dummy stalled worker did not match worker cmdline check (pid=" + spid + ")\n");
	sandbox.cleanup_all_stale();
	exit(1);
}
common.write_json_atomic(common.JOBS_DIR + "/" + stall_job_id + ".json", {
	job_id: stall_job_id,
	job_kind: "strategy_test",
	mode: "quick",
	status: "running",
	worker_pid: spid,
	worker_starttime: sstart,
	watchdog_timeout_sec: 2,
	created_at: time() - 10,
	updated_at: time() - 10,
	heartbeat_at: time() - 10
});

let ov_stall = lab_action({ action: "overview" });
let stalled = common.read_json_file(common.JOBS_DIR + "/" + stall_job_id + ".json");
if (!stalled || stalled.status != "failed" || stalled.watchdog_triggered !== true || stalled.watchdog_reason != "worker_stalled") {
	warn("Expected watchdog worker_stalled state, got: " + sprintf("%.2J\n", stalled));
	exit(1);
}
if (common.is_pid_alive(spid) || common.is_pid_alive(orphan_pid2) || fs.stat(nft_state) != null) {
	warn("Stalled worker or sandbox was NOT cleaned by watchdog!\n");
	exit(1);
}

// 5d. Quick strategy_test regression: starts with job_kind=strategy_test and completes cleanly
let start_res = lab_action({ action: "start_test", mode: "quick", services: [ "youtube" ], components: [ "zapret2" ] });
if (!start_res.success || !start_res.job || start_res.job.job_kind != "strategy_test") {
	warn("Quick start_test failed or missing job_kind: " + sprintf("%.2J\n", start_res));
	exit(1);
}
let qid = start_res.job_id;
let done_job = null;
for (let i = 0; i < 60; i++) {
	let js = lab_action({ action: "job_status", job_id: qid });
	if (js.job && (js.job.status == "completed" || js.job.status == "failed" || js.job.status == "cancelled")) {
		done_job = js.job;
		break;
	}
	sleep(200);
}
if (!done_job || done_job.status != "completed" || done_job.job_kind != "strategy_test" || length(done_job.results) != 3) {
	warn("Quick strategy_test did not complete with 3 candidates: " + sprintf("%.2J\n", done_job));
	exit(1);
}
if (fs.stat(nft_state) != null) {
	warn("Sandbox nft table remained after Quick test!\n");
	exit(1);
}

print("[PASS] job_kind, watchdog crash/stall cleanup, and Quick test regression\n");
EOF
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/run3" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/data3" \
ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
ROUTEX_DPI_LAB_UTLS_BIN="/nonexistent/utlscurl" \
ZAPRET2_NFQWS2_BIN="$MOCK_BIN/nfqws2" \
ROUTEX_TEST_NFT_STATE="$NFT_STATE" \
	ucode -L "$LIB_DIR" "$TMP_DIR/test_watchdog_and_job.uc"

echo "[PASS] All DPI Lab Task 2 foundation tests passed"
