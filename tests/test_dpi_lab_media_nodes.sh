#!/bin/sh
# shellcheck shell=dash
#
# RouteX Smart DPI Lab — Task 4 Media Probe & Node Discovery Tests
# Covers:
# 1. ucode -c syntax check on media_probe.uc, nodes.uc, lab.uc, routex-read
# 2. routex-read ACL whitelist for media_probe_* and node_discovery_* actions
# 3. Media probe: complete 206, partial 206, data_stall, SABR/UMP, expired URL, IPv6 not_tested, SSRF, fake-IP, redirect
# 4. Node discovery: manual/import, dedup, Google/GGC/unknown/fake-IP/local_forbidden, /proc/net/nf_conntrack, missing conntrack, max_nodes
# 5. Async job lifecycle: start/status/result/cancel/watchdog + parallel job guard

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

TMP_DIR=$(mktemp -d /tmp/routex-dpi-lab-t4.XXXXXX)
cleanup() {
	rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

echo "[*] 1. Checking ucode syntax..."
"$UCODE_BIN" -c -o /dev/null "$LIB_DIR/dpi_lab/media_probe.uc"
"$UCODE_BIN" -c -o /dev/null "$LIB_DIR/dpi_lab/nodes.uc"
"$UCODE_BIN" -c -o /dev/null "$LIB_DIR/dpi_lab/lab.uc"
"$UCODE_BIN" -c -o /dev/null "$READ_BIN"
echo "[PASS] ucode -c passed"

echo "[*] 2. Testing routex-read ACL whitelist for media_probe & node_discovery..."
for act in media_probe_start media_probe_cancel node_discovery_start node_discovery_cancel; do
	out=$(ROUTEX_LIB="$LIB_DIR" "$UCODE_BIN" "$READ_BIN" dpi_lab_action "{\"action\":\"$act\"}" 2>&1 || true)
	case "$out" in
	*permission_denied*) ;;
	*) echo "[FAIL] routex-read allowed mutating action $act: $out" >&2; exit 1 ;;
	esac
done
for act in media_probe_status media_probe_result node_discovery_status node_discovery_result; do
	out=$(ROUTEX_LIB="$LIB_DIR" "$UCODE_BIN" "$READ_BIN" dpi_lab_action "{\"action\":\"$act\"}" 2>&1 || true)
	case "$out" in
	*permission_denied*) echo "[FAIL] routex-read rejected read-only action $act: $out" >&2; exit 1 ;;
	esac
done
echo "[PASS] routex-read ACL allows read-only media/node actions and blocks mutating actions"

MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$MOCK_BIN"

cat >"$MOCK_BIN/curl" <<'EOF'
#!/bin/sh
SCEN="${MOCK_MP_SCENARIO:-complete}"
ARGS="$*"

# DoH mock
case "$ARGS" in
	*dns.google/resolve*|*cloudflare-dns.com/dns-query*)
		if [ "$SCEN" = "dns_ssrf_private" ]; then
			printf '{"Status":0,"Answer":[{"name":"rr1---sn-test.googlevideo.com.","type":1,"TTL":60,"data":"10.0.0.5"}]}\n'
			exit 0
		elif [ "$SCEN" = "dns_fakeip" ]; then
			exit 28
		fi
		case "$ARGS" in
			*type=AAAA*)
				printf '{"Status":0,"Answer":[{"name":"rr1---sn-test.googlevideo.com.","type":28,"TTL":60,"data":"2a00:1450:4001:81b::10"}]}\n'
				exit 0
				;;
			*rr2---sn-ggc.googlevideo.com*)
				printf '{"Status":0,"Answer":[{"name":"rr2---sn-ggc.googlevideo.com.","type":1,"TTL":60,"data":"203.0.113.20"}]}\n'
				exit 0
				;;
			*fake.googlevideo.com*)
				exit 28
				;;
			*)
				printf '{"Status":0,"Answer":[{"name":"rr1---sn-test.googlevideo.com.","type":1,"TTL":60,"data":"74.125.103.71"}]}\n'
				exit 0
				;;
		esac
		;;
esac

# TCP 443 probe from nodes.uc (only when NOT a media_probe MP_MET call)
case "$ARGS" in
	*MP_MET:*) ;;
	*"%{time_connect}"*)
		if [ "$SCEN" = "slow_hang" ]; then
			sleep 15
		fi
		printf '0.025'
		exit 0
		;;
esac

if [ "$SCEN" = "slow_hang" ]; then
	sleep 15
	printf 'MP_MET:000|0.000|0.000|0.000|15.000|0|0|\n'
	exit 28
fi

# Extract -D header file path
HDR_FILE=""
PREV=""
for a in "$@"; do
	if [ "$PREV" = "-D" ]; then
		HDR_FILE="$a"
		break
	fi
	PREV="$a"
done

if [ "$SCEN" = "complete" ]; then
	[ -n "$HDR_FILE" ] && printf 'HTTP/2 206\r\nContent-Type: video/mp4\r\nContent-Range: bytes 0-262143/15843210\r\n\r\n' > "$HDR_FILE"
	printf 'MP_MET:206|0.040|0.095|0.145|0.420|262144|624152|\n'
	exit 0
fi

if [ "$SCEN" = "partial" ]; then
	[ -n "$HDR_FILE" ] && printf 'HTTP/2 206\r\nContent-Type: video/mp4\r\nContent-Range: bytes 0-65535/15843210\r\n\r\n' > "$HDR_FILE"
	printf 'MP_MET:206|0.040|0.095|0.150|0.310|65536|211406|\n'
	exit 0
fi

if [ "$SCEN" = "data_stall" ]; then
	[ -n "$HDR_FILE" ] && printf 'HTTP/2 206\r\nContent-Type: video/mp4\r\nContent-Range: bytes 0-262143/15843210\r\n\r\n' > "$HDR_FILE"
	echo "curl: (28) Operation too slow. Less than 20000 bytes/sec transferred the last 8 seconds" >&2
	printf 'MP_MET:206|0.040|0.095|0.150|8.400|18432|2194|\n'
	exit 28
fi

if [ "$SCEN" = "sabr" ]; then
	[ -n "$HDR_FILE" ] && printf 'HTTP/2 200\r\nContent-Type: application/vnd.yt-ump\r\n\r\n' > "$HDR_FILE"
	printf 'MP_MET:200|0.035|0.080|0.110|0.120|31|258|\n'
	exit 0
fi

if [ "$SCEN" = "redirect_other_host" ]; then
	[ -n "$HDR_FILE" ] && printf 'HTTP/2 302\r\nLocation: https://evil.example.net/payload\r\n\r\n' > "$HDR_FILE"
	printf 'MP_MET:302|0.030|0.070|0.090|0.095|0|0|https://evil.example.net/payload\n'
	exit 0
fi

printf 'MP_MET:000|0.000|0.000|0.000|1.000|0|0|\n'
exit 28
EOF
chmod +x "$MOCK_BIN/curl"

cat >"$MOCK_BIN/dig" <<'EOF'
#!/bin/sh
if [ "${MOCK_MP_SCENARIO:-}" = "dns_ssrf_private" ]; then
	for a in "$@"; do [ "$a" = "AAAA" ] && exit 0; done
	echo "10.0.0.5"
	exit 0
fi
if [ "${MOCK_MP_SCENARIO:-}" = "dns_fakeip" ]; then
	for a in "$@"; do [ "$a" = "AAAA" ] && exit 0; done
	echo "198.18.0.42"
	exit 0
fi
case "$*" in
	*fake.googlevideo.com*)
		for a in "$@"; do [ "$a" = "AAAA" ] && exit 0; done
		echo "198.18.0.42"
		exit 0
		;;
	*AAAA*)
		echo "2a00:1450:4001:81b::10"
		exit 0
		;;
	*)
		echo "74.125.103.71"
		exit 0
		;;
esac
EOF
chmod +x "$MOCK_BIN/dig"

cat >"$TMP_DIR/if_inet6_ula" <<'EOF'
00000000000000000000000000000001 01 80 10 80 lo
fdceba2b42a300000000000000000001 05 40 00 80 br-lan
EOF

cat >"$TMP_DIR/mock_conntrack" <<'EOF'
ipv4     2 tcp      6 431999 ESTABLISHED src=192.168.1.50 dst=74.125.103.71 sport=51234 dport=443 packets=80 bytes=65536 src=74.125.103.71 dst=192.168.1.50 sport=443 dport=51234 packets=900 bytes=1048576 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 431999 ESTABLISHED src=192.168.1.50 dst=142.250.74.78 sport=51235 dport=443 packets=40 bytes=12000 src=142.250.74.78 dst=192.168.1.50 sport=443 dport=51235 packets=300 bytes=524288 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 431999 ESTABLISHED src=192.168.1.50 dst=192.168.1.1 sport=51236 dport=443 packets=10 bytes=1000 src=192.168.1.1 dst=192.168.1.50 sport=443 dport=51236 packets=10 bytes=1000 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 431999 ESTABLISHED src=192.168.1.50 dst=198.18.0.99 sport=51237 dport=443 packets=5 bytes=512 src=198.18.0.99 dst=192.168.1.50 sport=443 dport=51237 packets=5 bytes=2048 [ASSURED] mark=0 use=2
EOF

echo "[*] 3. Testing media_probe scenarios (complete, partial, data_stall, SABR/UMP, expired, IPv6, SSRF, fake-IP, redirect)..."
cat >"$TMP_DIR/test_media.uc" <<'EOF'
let fs = require("fs");
let mp = require("dpi_lab.media_probe");

function assert_eq(a, b, msg) {
	if (a != b) {
		warn("ASSERT FAILED: " + msg + " (expected=" + b + ", actual=" + a + ")\n");
		exit(1);
	}
}

let scen = getenv("MOCK_MP_SCENARIO");
let valid_url = "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1999999999&mime=video%2Fmp4";

if (scen == "complete") {
	// SSRF & shell injection rejections
	for (let bad in [
		"http://rr1---sn-test.googlevideo.com/videoplayback",
		"https://127.0.0.1/videoplayback",
		"https://evil.example.net/videoplayback",
		"https://rr1---sn-test.googlevideo.com/videoplayback;id",
		"https://rr1---sn-test.googlevideo.com:8443/videoplayback"
	]) {
		let br = mp.run_media_probe({ url: bad });
		assert_eq(br.success, false, "Bad URL must be rejected: " + bad);
	}

	// Expired URL
	let exp = mp.run_media_probe({ url: "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1600000000" });
	assert_eq(exp.status, "expired_url", "expired status");
	assert_eq(exp.url_status, "expired_url", "expired url_status");
	assert_eq(exp.retryable, true, "expired retryable");

	// IPv6 not_tested under ULA-only
	let v6 = mp.run_media_probe({ url: valid_url, family: "ipv6" });
	assert_eq(v6.status, "unsupported", "ipv6 unsupported status");
	assert_eq(v6.ipv6_status, "not_tested", "ipv6_status not_tested");
	assert_eq(v6.data_phase, "unsupported", "ipv6 data_phase unsupported");

	// Full 206 Range response
	let r = mp.run_media_probe({ url: valid_url, bytes: 262144, family: "ipv4" });
	assert_eq(r.schema_version, 1, "schema_version");
	assert_eq(r.type, "media_probe_result", "type");
	assert_eq(r.success, true, "complete success");
	assert_eq(r.http_code, 206, "http 206");
	assert_eq(r.content_type, "video/mp4", "content_type");
	assert_eq(r.bytes_received, 262144, "bytes_received");
	assert_eq(r.data_phase, "complete", "data_phase complete");
	assert_eq(r.stall, false, "stall false");
} else if (scen == "partial") {
	let r = mp.run_media_probe({ url: valid_url, bytes: 262144 });
	assert_eq(r.data_phase, "partial", "data_phase partial");
	assert_eq(r.stall, false, "partial stall false");
} else if (scen == "data_stall") {
	let r = mp.run_media_probe({ url: valid_url, bytes: 262144 });
	assert_eq(r.data_phase, "data_stall", "data_phase data_stall");
	assert_eq(r.stall, true, "stall true");
	assert_eq(r.stall_after_bytes, 18432, "stall_after_bytes");
} else if (scen == "sabr") {
	let r = mp.run_media_probe({ url: valid_url + "&sabr=1", bytes: 262144 });
	assert_eq(r.status, "service_response", "SABR status service_response");
	assert_eq(r.media_interpretation, "sabr_ump_control_response", "SABR media_interpretation");
	assert_eq(r.data_phase, "sabr_ump_control_response", "SABR data_phase");
	assert_eq(r.stall, false, "SABR must NOT be classified as data_stall");
} else if (scen == "redirect_other_host") {
	let r = mp.run_media_probe({ url: valid_url });
	assert_eq(r.success, false, "Cross-host redirect must fail");
	assert_eq(r.error, "redirect_blocked", "redirect_blocked error");
} else if (scen == "dns_ssrf_private") {
	let r = mp.run_media_probe({ url: valid_url });
	assert_eq(r.success, false, "Post-DNS RFC1918 IP must be blocked");
	assert_eq(r.error, "ssrf_blocked_ip", "ssrf_blocked_ip error");
} else if (scen == "dns_fakeip") {
	let r = mp.run_media_probe({ url: valid_url });
	assert_eq(r.success, false, "Post-DNS fake-IP must be blocked");
	assert_eq(r.error, "fake_ip_blocked", "fake_ip_blocked error");
}

// Verify zero leaked temp files
let rd = getenv("ROUTEX_DPI_LAB_RUN_DIR");
if (rd && fs.stat(rd) != null) {
	for (let f in (fs.lsdir(rd) || [])) {
		if (match(f, /^mp_(hdr|err)_.*\.tmp$/)) {
			warn("Temp file leaked: " + f + "\n");
			exit(1);
		}
	}
}
EOF

for SC in complete partial data_stall sabr redirect_other_host dns_ssrf_private dns_fakeip; do
	PATH="$MOCK_BIN:$PATH" \
	MOCK_MP_SCENARIO="$SC" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/mp_run_$SC" \
	ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/mp_data_$SC" \
	ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
	ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
		"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_media.uc"
done
echo "[PASS] All media_probe scenarios passed"

echo "[*] 4. Testing nodes.uc (manual, import, dedup, Google/GGC/unknown/fake-IP/local, conntrack, missing conntrack, max_nodes)..."
cat >"$TMP_DIR/test_nodes.uc" <<'EOF'
let nodes = require("dpi_lab.nodes");

function assert_eq(a, b, msg) {
	if (a != b) {
		warn("ASSERT FAILED: " + msg + " (expected=" + b + ", actual=" + a + ")\n");
		exit(1);
	}
}

// 4a. Full discovery with manual list + import text + duplicates + forbidden + fake-IP + conntrack
let r = nodes.discover_nodes({
	manual_nodes: [
		"rr1---sn-test.googlevideo.com",
		"rr1---sn-test.googlevideo.com", // duplicate
		"rr2---sn-ggc.googlevideo.com",
		"fake.googlevideo.com",
		"192.168.1.1",
		"127.0.0.1",
		"203.0.113.99" // non-Google raw IP without googlevideo hostname -> must be "unknown"
	],
	import_text: "rr1---sn-test.googlevideo.com\n10.0.0.1\n",
	use_conntrack: true,
	check_tcp443: true,
	max_nodes: 12
});

assert_eq(r.schema_version, 1, "schema_version");
assert_eq(r.type, "node_discovery_result", "type");
assert_eq(r.success, true, "success");
if (index(r.source, "manual") < 0 || index(r.source, "dns") < 0 || index(r.source, "nf_conntrack") < 0) {
	warn("Expected manual, dns, nf_conntrack sources, got: " + sprintf("%.2J\n", r.source));
	exit(1);
}

let found_google = false, found_ggc = false, found_unknown = false, found_fake = false, found_ct_ip = false, found_v6_nt = false;
let rr1_v4_count = 0;
for (let n in r.nodes) {
	if (n.hostname == "rr1---sn-test.googlevideo.com" && n.family == "ipv4") {
		rr1_v4_count++;
		assert_eq(n.kind, "google", "rr1 kind google");
		assert_eq(n.tcp443, "reachable", "rr1 tcp443 reachable");
		if (n.bytes_seen >= 1048576) found_google = true;
	}
	if (n.hostname == "rr1---sn-test.googlevideo.com" && n.family == "ipv6") {
		assert_eq(n.tcp443, "not_tested", "ipv6 tcp443 not_tested under ULA-only");
		found_v6_nt = true;
	}
	if (n.hostname == "rr2---sn-ggc.googlevideo.com" && n.family == "ipv4") {
		assert_eq(n.kind, "ggc", "rr2 kind ggc");
		found_ggc = true;
	}
	if (length(n.ips) == 1 && n.ips[0] == "203.0.113.99") {
		assert_eq(n.kind, "unknown", "raw non-Google IP must be unknown, not falsely google/ggc");
		found_unknown = true;
	}
	if (n.fake_ip === true) found_fake = true;
	if (n.hostname == "" && index(n.ips, "142.250.74.78") >= 0 && n.kind == "google") found_ct_ip = true;
}
assert_eq(rr1_v4_count, 1, "duplicate rr1 hostname must be deduplicated");
assert_eq(found_google, true, "google node with conntrack bytes found");
assert_eq(found_v6_nt, true, "ipv6 node marked not_tested");
assert_eq(found_ggc, true, "ggc node found");
assert_eq(found_unknown, true, "unknown raw IP classified honestly");
assert_eq(found_fake, true, "fake_ip node flagged");
assert_eq(found_ct_ip, true, "conntrack-only Google IP discovered");
if (length(r.filtered) < 3) {
	warn("Expected 192.168.1.1, 127.0.0.1, 10.0.0.1 in filtered, got: " + sprintf("%.2J\n", r.filtered));
	exit(1);
}

// 4b. Missing /proc/net/nf_conntrack -> graceful warning, still succeeds
let r_noct = nodes.discover_nodes({
	manual_nodes: [ "rr1---sn-test.googlevideo.com" ],
	proc_conntrack: "/nonexistent/nf_conntrack",
	use_conntrack: true,
	check_tcp443: false
});
assert_eq(r_noct.success, true, "missing conntrack still succeeds");
if (length(r_noct.warnings) == 0) {
	warn("Expected warning when conntrack is missing\n");
	exit(1);
}

// 4c. max_nodes cap
let r_cap = nodes.discover_nodes({
	manual_nodes: [ "rr1---sn-test.googlevideo.com", "rr2---sn-ggc.googlevideo.com", "203.0.113.99" ],
	proc_conntrack: "/nonexistent/nf_conntrack",
	check_tcp443: false,
	max_nodes: 2
});
assert_eq(length(r_cap.nodes), 2, "max_nodes cap enforced");

print("[PASS] All node discovery scenarios passed\n");
EOF
PATH="$MOCK_BIN:$PATH" \
MOCK_MP_SCENARIO="complete" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/nd_run" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/nd_data" \
ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
ROUTEX_DPI_LAB_PROC_CONNTRACK="$TMP_DIR/mock_conntrack" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_nodes.uc"

echo "[*] 5. Testing async media_probe & node_discovery jobs (start, status, result, cancel, watchdog)..."
cat >"$TMP_DIR/test_t4_jobs.uc" <<'EOF'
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

// 5a. media_probe async job
let mp_st = lab_action({
	action: "media_probe_start",
	url: "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1999999999&mime=video%2Fmp4",
	bytes: 262144,
	family: "ipv4"
});
if (!mp_st.success || mp_st.job.job_kind != "media_probe") {
	warn("media_probe_start failed: " + sprintf("%.2J\n", mp_st));
	exit(1);
}
let mp_done = null;
for (let i = 0; i < 60; i++) {
	let s = lab_action({ action: "media_probe_status", job_id: mp_st.job_id });
	if (s.job && (s.job.status == "completed" || s.job.status == "failed")) { mp_done = s.job; break; }
	sleep(150);
}
if (!mp_done || mp_done.status != "completed") {
	warn("media_probe job did not complete: " + sprintf("%.2J\n", mp_done));
	exit(1);
}
let mp_res = lab_action({ action: "media_probe_result", job_id: mp_st.job_id });
if (!mp_res.success || !mp_res.result || mp_res.result.type != "media_probe_result" || mp_res.result.data_phase != "complete") {
	warn("Unexpected media_probe_result: " + sprintf("%.2J\n", mp_res));
	exit(1);
}

// 5b. node_discovery async job
let nd_st = lab_action({
	action: "node_discovery_start",
	manual_nodes: [ "rr1---sn-test.googlevideo.com", "rr2---sn-ggc.googlevideo.com" ],
	use_conntrack: true
});
if (!nd_st.success || nd_st.job.job_kind != "node_discovery") {
	warn("node_discovery_start failed: " + sprintf("%.2J\n", nd_st));
	exit(1);
}
let nd_done = null;
for (let i = 0; i < 60; i++) {
	let s = lab_action({ action: "node_discovery_status", job_id: nd_st.job_id });
	if (s.job && (s.job.status == "completed" || s.job.status == "failed")) { nd_done = s.job; break; }
	sleep(150);
}
if (!nd_done || nd_done.status != "completed") {
	warn("node_discovery job did not complete: " + sprintf("%.2J\n", nd_done));
	exit(1);
}
let nd_res = lab_action({ action: "node_discovery_result", job_id: nd_st.job_id });
if (!nd_res.success || !nd_res.result || nd_res.result.type != "node_discovery_result" || length(nd_res.result.nodes) < 2) {
	warn("Unexpected node_discovery_result: " + sprintf("%.2J\n", nd_res));
	exit(1);
}

// 5c. Parallel job protection + cancel
let slow_cmd = "MOCK_MP_SCENARIO=slow_hang ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(lab_uc) +
	" action " + common.shell_quote('{"action":"media_probe_start","url":"https://rr1---sn-test.googlevideo.com/videoplayback?expire=1999999999"}');
let sl = json(common.capture_cmd(slow_cmd).out);
if (!sl.success) { warn("Failed to start slow media_probe\n"); exit(1); }
sleep(300);
let par = lab_action({ action: "node_discovery_start", manual_nodes: [ "rr1---sn-test.googlevideo.com" ] });
if (par.success !== false || par.error != "job_already_running") {
	warn("Parallel job guard did not block second job: " + sprintf("%.2J\n", par));
	exit(1);
}
let canc = lab_action({ action: "media_probe_cancel", job_id: sl.job_id });
if (!canc.success || canc.status != "cancelled" || canc.worker_stopped !== true) {
	warn("media_probe_cancel failed: " + sprintf("%.2J\n", canc));
	exit(1);
}

// 5c2. Direct back-to-back node_discovery_start -> node_discovery_start must block second job
let nd1 = lab_action({ action: "node_discovery_start", manual_nodes: [ "rr1---sn-test.googlevideo.com", "rr2---sn-ggc.googlevideo.com" ], use_conntrack: true });
if (!nd1.success) { warn("node_discovery_start #1 failed: " + sprintf("%.2J\n", nd1)); exit(1); }
let nd2 = lab_action({ action: "node_discovery_start", manual_nodes: [ "rr1---sn-test.googlevideo.com" ] });
if (nd2.success !== false || (nd2.error != "job_already_running" && nd2.error != "job_start_in_progress")) {
	// Only acceptable if nd1 already completed before nd2 ran
	let st1 = lab_action({ action: "node_discovery_status", job_id: nd1.job_id });
	if (!st1.job || st1.job.status != "completed") {
		warn("Back-to-back node_discovery_start did not block while active: " + sprintf("%.2J\n", nd2));
		exit(1);
	}
}
for (let i = 0; i < 60; i++) {
	let s = lab_action({ action: "node_discovery_status", job_id: nd1.job_id });
	if (s.job && (s.job.status == "completed" || s.job.status == "failed" || s.job.status == "cancelled")) break;
	sleep(100);
}

// 5d. Watchdog on stalled node_discovery job
let wd_id = "lab_nd_wd_0001";
let dcmd = "ucode -e 'sleep(20000)' -- /usr/lib/routex/dpi_lab/lab.uc run-job " + wd_id +
	" >/dev/null 2>&1 & echo $! > " + common.shell_quote(common.JOBS_DIR + "/" + wd_id + ".pid");
common.capture_cmd(dcmd);
sleep(200);
let wpid = int(common.trim_str(fs.readfile(common.JOBS_DIR + "/" + wd_id + ".pid") || "0"));
let wst = common.get_pid_starttime(wpid);
common.write_json_atomic(common.JOBS_DIR + "/" + wd_id + ".json", {
	job_id: wd_id,
	job_kind: "node_discovery",
	mode: "node_discovery",
	status: "running",
	worker_pid: wpid,
	worker_starttime: wst,
	watchdog_timeout_sec: 2,
	created_at: time() - 10,
	updated_at: time() - 10,
	heartbeat_at: time() - 10
});
let wd_s = lab_action({ action: "node_discovery_status", job_id: wd_id });
if (!wd_s.job || wd_s.job.status != "failed" || wd_s.job.watchdog_triggered !== true || common.is_pid_alive(wpid)) {
	warn("Watchdog did not terminate stalled node_discovery job: " + sprintf("%.2J\n", wd_s));
	exit(1);
}

print("[PASS] Async media_probe & node_discovery jobs (start, status, result, parallel guard, cancel, watchdog)\n");
EOF
cat >"$TMP_DIR/loadavg_low" <<'EOF'
0.05 0.05 0.05 1/50 1000
EOF
PATH="$MOCK_BIN:$PATH" \
MOCK_MP_SCENARIO="complete" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/job_run" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/job_data" \
ROUTEX_DPI_LAB_PROC_LOADAVG="$TMP_DIR/loadavg_low" \
ROUTEX_DPI_LAB_PROC_IF_INET6="$TMP_DIR/if_inet6_ula" \
ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE="" \
ROUTEX_DPI_LAB_PROC_CONNTRACK="$TMP_DIR/mock_conntrack" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_t4_jobs.uc"

echo "[PASS] All DPI Lab Task 4 media probe & node discovery tests passed"
