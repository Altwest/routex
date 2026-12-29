#!/bin/sh
# shellcheck shell=dash
#
# RouteX Smart DPI Lab — Task 3 Transport Diagnostics Tests
# Covers:
# 1. ucode -c syntax check on transport.uc, lab.uc, routex-read
# 2. All classification classes: open, sni, freeze, ["sni","freeze"], ipdrop, tlsstall, inconclusive
# 3. Anti-false-positive rules: single short probe != freeze; IPv6 ULA-only -> not_tested; missing nft -> skipped
# 4. Security: SSRF (private/loopback/fake-IP/local domains), redirect blocking, shell injection, routex-read ACL
# 5. Async job lifecycle: transport_start, transport_status, transport_result, transport_cancel, watchdog

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
READ_BIN="$REPO_ROOT/routex/files/usr/bin/routex-read"

UCODE_BIN=$(command -v ucode 2>/dev/null || true)
if [ -z "$UCODE_BIN" ]; then
	echo "ERROR: ucode not found" >&2
	exit 1
fi

TMP_DIR=$(mktemp -d /tmp/routex-dpi-lab-t3.XXXXXX)
cleanup() {
	rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

echo "[*] 1. Checking ucode syntax..."
ucode -c -o /dev/null "$LIB_DIR/dpi_lab/transport.uc"
ucode -c -o /dev/null "$LIB_DIR/dpi_lab/lab.uc"
ucode -c -o /dev/null "$READ_BIN"
echo "[PASS] ucode -c passed"

echo "[*] 2. Testing routex-read ACL whitelist for transport actions..."
out_start=$(ROUTEX_LIB="$LIB_DIR" ucode "$READ_BIN" dpi_lab_action '{"action":"transport_start","domain":"example.com"}' 2>&1 || true)
case "$out_start" in
*permission_denied*) ;;
*) echo "[FAIL] routex-read allowed transport_start: $out_start" >&2; exit 1 ;;
esac

out_cancel=$(ROUTEX_LIB="$LIB_DIR" ucode "$READ_BIN" dpi_lab_action '{"action":"transport_cancel"}' 2>&1 || true)
case "$out_cancel" in
*permission_denied*) ;;
*) echo "[FAIL] routex-read allowed transport_cancel: $out_cancel" >&2; exit 1 ;;
esac

out_stat=$(ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/acl_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/acl_data" \
	ucode "$READ_BIN" dpi_lab_action '{"action":"transport_status"}' 2>&1 || true)
case "$out_stat" in
*permission_denied*) echo "[FAIL] routex-read rejected transport_status: $out_stat" >&2; exit 1 ;;
esac

out_res=$(ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/acl_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/acl_data" \
	ucode "$READ_BIN" dpi_lab_action '{"action":"transport_result"}' 2>&1 || true)
case "$out_res" in
*permission_denied*) echo "[FAIL] routex-read rejected transport_result: $out_res" >&2; exit 1 ;;
esac
echo "[PASS] routex-read ACL allows transport_status/transport_result and blocks transport_start/transport_cancel"

echo "[*] 3. Testing SSRF, redirect blocking, shell injection, and classifier edge cases..."
MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$MOCK_BIN"

# Configurable mock curl driven by MOCK_CURL_SCENARIO env var and counter file
cat >"$MOCK_BIN/curl" <<'EOF'
#!/bin/sh
SCEN="${MOCK_CURL_SCENARIO:-open}"
ARGS="$*"

# DoH mock
case "$ARGS" in
	*dns.google/resolve*|*cloudflare-dns.com/dns-query*)
		if [ "$SCEN" = "inconclusive_fakeip" ]; then
			exit 28
		fi
		printf '{"Status":0,"Answer":[{"name":"example.com.","type":1,"TTL":60,"data":"203.0.113.10"}]}\n'
		exit 0
		;;
esac

# Slow scenario for cancel/timeout tests
if [ "$SCEN" = "slow_hang" ]; then
	sleep 15
	printf 'TR_MET:000|0.000|0.000|15.000|0|0|\n'
	exit 28
fi

# Detect whether this is foreign SNI (www.cloudflare.com) or volume probe (-r 0-)
IS_FOREIGN=0
IS_VOLUME=0
case "$ARGS" in
	*www.cloudflare.com*) IS_FOREIGN=1 ;;
esac
case "$ARGS" in
	*"-r 0-"*) IS_VOLUME=1 ;;
esac

if [ "$SCEN" = "open" ]; then
	if [ "$IS_VOLUME" = 1 ]; then
		printf 'TR_MET:206|0.020|0.050|0.300|262144|873813|\n'
	else
		printf 'TR_MET:200|0.020|0.050|0.080|1024|12800|\n'
	fi
	exit 0
fi

if [ "$SCEN" = "sni" ]; then
	if [ "$IS_FOREIGN" = 1 ]; then
		echo "curl: (60) SSL certificate problem: subject name does not match" >&2
		printf 'TR_MET:000|0.022|0.048|0.055|0|0|\n'
		exit 60
	elif [ "$IS_VOLUME" = 1 ]; then
		printf 'TR_MET:206|0.025|0.060|0.320|262144|819200|\n'
		exit 0
	else
		echo "curl: (35) Recv failure: Connection reset by peer" >&2
		printf 'TR_MET:000|0.022|0.000|0.030|0|0|\n'
		exit 35
	fi
fi

if [ "$SCEN" = "sni_freeze" ]; then
	if [ "$IS_FOREIGN" = 1 ]; then
		echo "curl: (60) SSL certificate problem: subject name does not match" >&2
		printf 'TR_MET:000|0.022|0.048|0.055|0|0|\n'
		exit 60
	elif [ "$IS_VOLUME" = 1 ]; then
		echo "curl: (28) Operation too slow. Less than 1000 bytes/sec transferred the last 5 seconds" >&2
		printf 'TR_MET:206|0.025|0.060|5.400|18432|3413|\n'
		exit 28
	else
		echo "curl: (35) Recv failure: Connection reset by peer" >&2
		printf 'TR_MET:000|0.022|0.000|0.030|0|0|\n'
		exit 35
	fi
fi

if [ "$SCEN" = "freeze_single_fluke" ]; then
	if [ "$IS_VOLUME" = 1 ]; then
		CF="${MOCK_VOL_COUNT_FILE:-/tmp/mock_vol_cnt}"
		N=0
		[ -f "$CF" ] && N=$(cat "$CF")
		N=$((N + 1))
		echo "$N" > "$CF"
		if [ "$N" = 1 ]; then
			echo "curl: (28) Operation too slow" >&2
			printf 'TR_MET:206|0.025|0.060|5.200|16384|3150|\n'
			exit 28
		else
			printf 'TR_MET:206|0.025|0.060|0.300|262144|873813|\n'
			exit 0
		fi
	else
		printf 'TR_MET:200|0.020|0.050|0.080|1024|12800|\n'
		exit 0
	fi
fi

if [ "$SCEN" = "ipdrop" ]; then
	if [ -z "$RESOLVE" ]; then
		printf '204\n'
		exit 0
	fi
	echo "curl: (28) Connection timed out after 4001 milliseconds" >&2
	printf 'TR_MET:000|0.000|0.000|4.001|0|0|\n'
	exit 28
fi

if [ "$SCEN" = "wan_offline" ]; then
	echo "curl: (7) Failed to connect: Network is unreachable" >&2
	printf 'TR_MET:000|0.000|0.000|0.010|0|0|\n'
	exit 7
fi

if [ "$SCEN" = "tlsstall" ]; then
	echo "curl: (28) SSL connection timeout" >&2
	printf 'TR_MET:000|0.030|0.000|8.001|0|0|\n'
	exit 28
fi

if [ "$SCEN" = "redirect_ssrf" ]; then
	printf 'TR_MET:302|0.020|0.050|0.070|0|0|http://127.0.0.1/admin\n'
	exit 0
fi

printf 'TR_MET:000|0.000|0.000|1.000|0|0|\n'
exit 28
EOF
chmod +x "$MOCK_BIN/curl"

cat >"$MOCK_BIN/dig" <<'EOF'
#!/bin/sh
if [ "${MOCK_CURL_SCENARIO:-}" = "inconclusive_fakeip" ]; then
	for a in "$@"; do [ "$a" = "AAAA" ] && exit 0; done
	echo "198.18.0.42"
	exit 0
fi
for a in "$@"; do
	if [ "$a" = "AAAA" ]; then
		echo "2001:db8::10"
		exit 0
	fi
done
echo "203.0.113.10"
exit 0
EOF
chmod +x "$MOCK_BIN/dig"

cat >"$TMP_DIR/if_inet6_ula" <<'EOF'
00000000000000000000000000000001 01 80 10 80 lo
fdceba2b42a300000000000000000001 05 40 00 80 br-lan
EOF

cat >"$TMP_DIR/test_transport_scenarios.uc" <<'EOF'
let fs = require("fs");
let tr = require("dpi_lab.transport");

function assert_eq(actual, expected, msg) {
	if (actual != expected) {
		warn("ASSERT FAILED: " + msg + " (expected=" + expected + ", actual=" + actual + ")\n");
		exit(1);
	}
}

// 3a. SSRF & shell injection guards
for (let bad_dom in [ "127.0.0.1", "localhost", "router.lan", "foo.local", "example.com;id", "$(whoami).com", "a b.com" ]) {
	let r = tr.run_diagnostic({ domain: bad_dom });
	assert_eq(r.success, false, "Domain should be rejected: " + bad_dom);
	assert_eq(r.error, "invalid_domain", "Expected invalid_domain for " + bad_dom);
}
for (let bad_ip in [ "127.0.0.1", "10.0.0.1", "172.16.0.5", "192.168.1.1", "169.254.1.1", "198.18.0.1", "::1", "fd00::1", "fe80::1" ]) {
	let r = tr.run_diagnostic({ domain: "example.com", ip: bad_ip });
	assert_eq(r.success, false, "IP should be rejected by SSRF guard: " + bad_ip);
	assert_eq(r.error, "ssrf_blocked_ip", "Expected ssrf_blocked_ip for " + bad_ip);
}
for (let bad_url in [ "http://example.com/file", "https://127.0.0.1/x", "https://localhost/x", "https://example.com:8080/x", "https://example.com/a;id" ]) {
	let r = tr.run_diagnostic({ domain: "example.com", volume_url: bad_url });
	assert_eq(r.success, false, "Volume URL should be rejected: " + bad_url);
}

// 3b. Redirect blocking (no -L, cross-host redirect flagged)
let p_redir = tr.run_https_probe({ host: "example.com", ip: "203.0.113.10", family: "ipv4" });
if (getenv("MOCK_CURL_SCENARIO") == "redirect_ssrf") {
	assert_eq(p_redir.redirect_blocked, true, "Cross-host redirect must be blocked");
	assert_eq(p_redir.ok, false, "Redirect probe must not be marked ok");
}

// 3c. Pure scenario checks via env
let scen = getenv("MOCK_CURL_SCENARIO");
if (scen == "open") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.schema_version, 1, "schema_version");
	assert_eq(r.type, "transport_result", "type");
	assert_eq(r.success, true, "open success");
	assert_eq(r.family, "ipv4", "family ipv4");
	assert_eq(r.ip, "203.0.113.10", "ip");
	assert_eq(join(",", r.class), "open", "class open");
	assert_eq(r.recommendation, "none", "recommendation none");
	assert_eq(r.families.ipv6.status, "not_tested", "ipv6 must be not_tested under ULA-only");
} else if (scen == "sni") {
	let r = tr.run_diagnostic({ domain: "example.com", component: "zapret2", strategy_opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld" });
	assert_eq(r.success, true, "sni success");
	assert_eq(join(",", r.class), "sni", "class sni");
	assert_eq(r.recommendation, "strategy", "recommendation strategy");
	assert_eq(r.sni_probe.foreign_sni.tls_replied, true, "foreign SNI replied");
	// Without nft in PATH, strategy_probe must cleanly skip without breaking diagnostic
	if (getenv("TEST_EXPECT_NO_NFT") == "1")
		assert_eq(r.strategy_probe.reason, "nft_unavailable", "strategy_probe skips cleanly without nft");
} else if (scen == "sni_freeze") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.success, true, "sni_freeze success");
	assert_eq(join(",", r.class), "sni,freeze", "compound class sni+freeze");
	assert_eq(r.recommendation, "tunnel", "recommendation tunnel");
	assert_eq(r.volume_probe.confirmed, true, "volume freeze confirmed on 2 attempts");
} else if (scen == "freeze_single_fluke") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.success, true, "freeze_single_fluke success");
	assert_eq(join(",", r.class), "open", "single short probe must NOT declare freeze");
	assert_eq(r.volume_probe.confirmed, false, "single fluke not confirmed");
} else if (scen == "ipdrop") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.success, true, "ipdrop success");
	assert_eq(join(",", r.class), "ipdrop", "class ipdrop");
	assert_eq(r.recommendation, "change_node", "recommendation change_node");
} else if (scen == "wan_offline") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.success, true, "wan_offline returns structured result");
	assert_eq(join(",", r.class), "inconclusive", "WAN outage must NOT be classified as ipdrop");
	assert_eq(r.recommendation, "retry_later", "WAN outage recommendation retry_later");
} else if (scen == "tlsstall") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.success, true, "tlsstall success");
	assert_eq(join(",", r.class), "tlsstall", "class tlsstall");
	assert_eq(r.recommendation, "strategy", "recommendation strategy");
} else if (scen == "inconclusive_fakeip") {
	let r = tr.run_diagnostic({ domain: "example.com" });
	assert_eq(r.success, true, "inconclusive success");
	assert_eq(join(",", r.class), "inconclusive", "class inconclusive when only fake-IP and no DoH");
	assert_eq(r.recommendation, "retry_later", "recommendation retry_later");
	assert_eq(r.dns.routex.fakeip, true, "routex fakeip detected");
}

// Ensure no leftover tr_err_*.tmp files in RUN_DIR
let run_dir = getenv("ROUTEX_DPI_LAB_RUN_DIR");
if (run_dir && fs.stat(run_dir) != null) {
	for (let f in (fs.lsdir(run_dir) || [])) {
		if (match(f, /^tr_err_.*\.tmp$/)) {
			warn("Temp file leaked: " + f + "\n");
			exit(1);
		}
	}
}
EOF

for SC in open sni sni_freeze freeze_single_fluke ipdrop wan_offline tlsstall inconclusive_fakeip redirect_ssrf; do
	rm -f "$TMP_DIR/vol_cnt"
	PATH="$MOCK_BIN:/usr/bin:/bin" \
	MOCK_CURL_SCENARIO="$SC" \
	MOCK_VOL_COUNT_FILE="$TMP_DIR/vol_cnt" \
	TEST_EXPECT_NO_NFT="1" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/run_$SC" \
	ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/data_$SC" \
	ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
	ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
		"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_transport_scenarios.uc"
done
echo "[PASS] All transport scenarios (open, sni, sni+freeze, single-fluke, ipdrop, tlsstall, inconclusive, redirect, SSRF, no-nft)"

echo "[*] 4. Testing async transport job lifecycle (start, status, result, cancel, watchdog)..."
cat >"$TMP_DIR/test_transport_job.uc" <<'EOF'
let fs = require("fs");
let common = require("dpi_lab.common");

let lib_dir = getenv("ROUTEX_LIB");
let lab_uc = lib_dir + "/dpi_lab/lab.uc";

function lab_action(payload) {
	let cmd = "ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(lab_uc) +
		" action " + common.shell_quote(sprintf("%J", payload));
	let r = common.capture_cmd(cmd);
	return json(r.out);
}

// 4a. Start async transport_diagnostic job -> completes -> transport_result returns saved JSON
let st = lab_action({ action: "transport_start", domain: "example.com" });
if (!st.success || !st.job || st.job.job_kind != "transport_diagnostic") {
	warn("transport_start failed: " + sprintf("%.2J\n", st));
	exit(1);
}
let jid = st.job_id;
let done_job = null;
for (let i = 0; i < 60; i++) {
	let cur = lab_action({ action: "transport_status", job_id: jid });
	if (cur.job && (cur.job.status == "completed" || cur.job.status == "failed" || cur.job.status == "cancelled")) {
		done_job = cur.job;
		break;
	}
	sleep(150);
}
if (!done_job || done_job.status != "completed" || done_job.job_kind != "transport_diagnostic") {
	warn("transport_diagnostic job did not complete: " + sprintf("%.2J\n", done_job));
	exit(1);
}
let res_by_id = lab_action({ action: "transport_result", job_id: jid });
if (!res_by_id.success || !res_by_id.result || res_by_id.result.type != "transport_result" || join(",", res_by_id.result.class) != "sni,freeze") {
	warn("Unexpected transport_result by job_id: " + sprintf("%.2J\n", res_by_id));
	exit(1);
}
let res_last = lab_action({ action: "transport_result" });
if (!res_last.success || !res_last.result || res_last.result.job_id != jid) {
	warn("Unexpected last transport_result: " + sprintf("%.2J\n", res_last));
	exit(1);
}

// 4b. Cancel running transport_diagnostic job
let slow_run = "MOCK_CURL_SCENARIO=slow_hang ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(lab_uc) +
	" action " + common.shell_quote('{"action":"transport_start","domain":"example.com"}');
let st_slow = json(common.capture_cmd(slow_run).out);
if (!st_slow.success) {
	warn("Failed to start slow transport job: " + sprintf("%.2J\n", st_slow));
	exit(1);
}
sleep(300);
let cancel_res = lab_action({ action: "transport_cancel", job_id: st_slow.job_id });
if (!cancel_res.success || cancel_res.status != "cancelled" || cancel_res.worker_stopped !== true) {
	warn("transport_cancel failed: " + sprintf("%.2J\n", cancel_res));
	exit(1);
}

// 4c. Watchdog on stalled transport_diagnostic worker
let wd_id = "lab_tr_wd_0001";
let dummy_cmd = "ucode -e 'sleep(20000)' -- /usr/lib/routex/dpi_lab/lab.uc run-job " + wd_id +
	" >/dev/null 2>&1 & echo $! > " + common.shell_quote(common.JOBS_DIR + "/" + wd_id + ".pid");
common.capture_cmd(dummy_cmd);
sleep(200);
let wpid = int(common.trim_str(fs.readfile(common.JOBS_DIR + "/" + wd_id + ".pid") || "0"));
let wst = common.get_pid_starttime(wpid);
common.write_json_atomic(common.JOBS_DIR + "/" + wd_id + ".json", {
	job_id: wd_id,
	job_kind: "transport_diagnostic",
	mode: "transport",
	status: "running",
	worker_pid: wpid,
	worker_starttime: wst,
	watchdog_timeout_sec: 2,
	created_at: time() - 10,
	updated_at: time() - 10,
	heartbeat_at: time() - 10
});
let wd_stat = lab_action({ action: "transport_status", job_id: wd_id });
if (!wd_stat.job || wd_stat.job.status != "failed" || wd_stat.job.watchdog_triggered !== true || common.is_pid_alive(wpid)) {
	warn("Watchdog did not terminate stalled transport job: " + sprintf("%.2J\n", wd_stat));
	exit(1);
}

print("[PASS] Async transport job lifecycle (start, status, result, cancel, watchdog)\n");
EOF

PATH="$MOCK_BIN:$PATH" \
MOCK_CURL_SCENARIO="sni_freeze" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/job_run" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/job_data" \
ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
	ucode -L "$LIB_DIR" "$TMP_DIR/test_transport_job.uc"

echo "[PASS] All DPI Lab Task 3 transport diagnostics tests passed"
