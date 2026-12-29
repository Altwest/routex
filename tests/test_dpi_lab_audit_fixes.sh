#!/bin/sh
# shellcheck shell=dash
#
# RouteX Smart DPI Lab — Audit Findings Regression Tests (F-01, F-03, F-05, F-06, F-07)

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"

UCODE_BIN=$(command -v ucode 2>/dev/null || true)
if [ -z "$UCODE_BIN" ]; then
	echo "ERROR: ucode not found" >&2
	exit 1
fi

TMP_DIR=$(mktemp -d /tmp/routex-dpi-lab-f01-07.XXXXXX)
cleanup() {
	rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$MOCK_BIN"

cat >"$MOCK_BIN/dig" <<'EOF'
#!/bin/sh
for a in "$@"; do
	[ "$a" = "AAAA" ] && exit 0
done
echo "74.125.103.71"
exit 0
EOF
chmod +x "$MOCK_BIN/dig"

cat >"$MOCK_BIN/curl" <<'EOF'
#!/bin/sh
case "$*" in
	*dns.google/resolve*|*cloudflare-dns.com/dns-query*)
		printf '{"Status":0,"Answer":[{"name":"rr1---sn-test.googlevideo.com.","type":1,"TTL":60,"data":"74.125.103.71"}]}\n'
		exit 0
		;;
	*TR_MET:*)
		printf 'TR_MET:200|0.020|0.050|0.080|1024|12800|\n'
		exit 0
		;;
	*MP_MET:*)
		printf 'MP_MET:206|0.040|0.095|0.145|0.420|262144|624152|\n'
		exit 0
		;;
	*"%{time_connect}"*)
		printf '0.020'
		exit 0
		;;
esac
printf '204'
exit 0
EOF
chmod +x "$MOCK_BIN/curl"

echo "[*] 1. Testing F-01 (safe diagnostic temp file cleanup, preserving unrelated files and symlinks)..."
cat >"$TMP_DIR/test_f01.uc" <<'EOF'
let fs = require("fs");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");

common.ensure_lab_dirs();
let keep_target = common.RUN_DIR + "/keep_target.txt";
let unrelated = common.RUN_DIR + "/unrelated.tmp";
let f1 = common.RUN_DIR + "/tr_err_1234_5678.tmp";
let f2 = common.RUN_DIR + "/mp_hdr_1234_5678.tmp";
let f3 = common.RUN_DIR + "/mp_err_1234_5678.tmp";
let sym = common.RUN_DIR + "/tr_err_9999_1111.tmp";

fs.writefile(keep_target, "keep");
fs.writefile(unrelated, "keep");
fs.writefile(f1, "tmp");
fs.writefile(f2, "tmp");
fs.writefile(f3, "tmp");
fs.symlink(keep_target, sym);

let res = sandbox.cleanup_all_stale();
if (res.cleaned_tmp_files != 3) {
	warn("Expected 3 diagnostic temp files cleaned, got: " + res.cleaned_tmp_files + "\n");
	exit(1);
}
if (fs.stat(f1) != null || fs.stat(f2) != null || fs.stat(f3) != null) {
	warn("Diagnostic temp file was not deleted\n");
	exit(1);
}
if (fs.stat(unrelated) == null || fs.stat(keep_target) == null || fs.lstat(sym) == null) {
	warn("Unrelated file or symlink target was erroneously removed!\n");
	exit(1);
}
print("[PASS] F-01 safe diagnostic temp file cleanup verified\n");
EOF
ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/f01_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/f01_data" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_f01.uc"

echo "[*] 2. Testing F-03 (all 4 combinations of use_dns x check_tcp443)..."
cat >"$TMP_DIR/test_f03.uc" <<'EOF'
let nodes = require("dpi_lab.nodes");

function assert_eq(a, b, msg) {
	if (a != b) { warn("ASSERT FAILED: " + msg + " (expected=" + b + ", actual=" + a + ")\n"); exit(1); }
}

// 1) DNS=true, TCP=false
let r1 = nodes.discover_nodes({
	manual_nodes: [ "rr1---sn-test.googlevideo.com" ],
	use_dns: true, check_tcp443: false, use_conntrack: false
});
assert_eq(length(r1.nodes), 1, "DNS=true TCP=false resolves hostname");
assert_eq(r1.nodes[0].tcp443, "not_tested", "DNS=true TCP=false skips TCP");

// 2) DNS=false, TCP=true
let r2 = nodes.discover_nodes({
	manual_nodes: [ "rr1---sn-test.googlevideo.com", "74.125.103.71" ],
	use_dns: false, check_tcp443: true, use_conntrack: false
});
assert_eq(length(r2.nodes), 1, "DNS=false keeps raw IP only");
assert_eq(r2.nodes[0].tcp443, "reachable", "DNS=false TCP=true checks TCP on raw IP");
assert_eq(length(r2.filtered), 1, "DNS=false filters hostname");
assert_eq(r2.filtered[0].reason, "dns_disabled", "Filtered reason dns_disabled");

// 3) DNS=true, TCP=true
let r3 = nodes.discover_nodes({
	manual_nodes: [ "rr1---sn-test.googlevideo.com" ],
	use_dns: true, check_tcp443: true, use_conntrack: false
});
assert_eq(length(r3.nodes), 1, "DNS=true TCP=true resolves hostname");
assert_eq(r3.nodes[0].tcp443, "reachable", "DNS=true TCP=true checks TCP");

// 4) DNS=false, TCP=false
let r4 = nodes.discover_nodes({
	manual_nodes: [ "rr1---sn-test.googlevideo.com", "74.125.103.71" ],
	use_dns: false, check_tcp443: false, use_conntrack: false
});
assert_eq(length(r4.nodes), 1, "DNS=false TCP=false keeps raw IP");
assert_eq(r4.nodes[0].tcp443, "not_tested", "DNS=false TCP=false skips TCP");

print("[PASS] F-03 all 4 use_dns x check_tcp443 combinations verified\n");
EOF
PATH="$MOCK_BIN:$PATH" ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/f03_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/f03_data" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_f03.uc"

echo "[*] 3. Testing F-05 (intermediate heartbeat/progress callbacks in transport, media_probe, nodes)..."
cat >"$TMP_DIR/test_f05.uc" <<'EOF'
let tr = require("dpi_lab.transport");
let mp = require("dpi_lab.media_probe");
let nd = require("dpi_lab.nodes");

let tr_steps = [];
tr.run_diagnostic({
	domain: "example.com", ip: "203.0.113.10",
	on_progress: function(s, d, t) { push(tr_steps, s + ":" + d + "/" + t); }
});
if (length(tr_steps) < 3) { warn("Expected >=3 transport progress steps, got: " + sprintf("%J\n", tr_steps)); exit(1); }

let mp_steps = [];
mp.run_media_probe({
	url: "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1999999999",
	on_progress: function(s, d, t) { push(mp_steps, s + ":" + d + "/" + t); }
});
if (length(mp_steps) < 3) { warn("Expected >=3 media_probe progress steps, got: " + sprintf("%J\n", mp_steps)); exit(1); }

let nd_steps = [];
nd.discover_nodes({
	manual_nodes: [ "74.125.103.71" ], use_conntrack: false,
	on_progress: function(s, d, t) { push(nd_steps, s + ":" + d + "/" + t); }
});
if (length(nd_steps) < 3) { warn("Expected >=3 node_discovery progress steps, got: " + sprintf("%J\n", nd_steps)); exit(1); }

print("[PASS] F-05 intermediate progress/heartbeat steps verified for all 3 diagnostic engines\n");
EOF
PATH="$MOCK_BIN:$PATH" ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/f05_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/f05_data" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_f05.uc"

echo "[*] 4. Testing F-06 (missing curl returns unsupported/curl_not_found, never ipdrop/tcp_failure/tls_failure)..."
NO_CURL_BIN="$TMP_DIR/no_curl_bin"
mkdir -p "$NO_CURL_BIN"
cp "$MOCK_BIN/dig" "$NO_CURL_BIN/dig"
# Provide minimal POSIX utilities (sh, date) without curl
for u in sh date; do
	p=$(command -v "$u" 2>/dev/null || true)
	[ -n "$p" ] && ln -sf "$p" "$NO_CURL_BIN/$u"
done

cat >"$TMP_DIR/test_f06.uc" <<'EOF'
let tr = require("dpi_lab.transport");
let mp = require("dpi_lab.media_probe");

let r_tr = tr.run_diagnostic({ domain: "example.com", ip: "203.0.113.10" });
if (r_tr.status != "unsupported" || r_tr.reason != "curl_not_found" || index(r_tr.class, "ipdrop") >= 0) {
	warn("F-06 transport missing curl failed: " + sprintf("%.2J\n", r_tr));
	exit(1);
}

let r_mp = mp.run_media_probe({ url: "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1999999999" });
if (r_mp.status != "unsupported" || r_mp.reason != "curl_not_found" || r_mp.data_phase != "unsupported") {
	warn("F-06 media_probe missing curl failed: " + sprintf("%.2J\n", r_mp));
	exit(1);
}
print("[PASS] F-06 missing curl returns status=unsupported, reason=curl_not_found\n");
EOF
PATH="$NO_CURL_BIN" ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/f06_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/f06_data" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_f06.uc"

echo "[*] 5. Testing F-07 (overview capability cache TTL and explicit refresh invalidation)..."
cat >"$TMP_DIR/test_f07.uc" <<'EOF'
let common = require("dpi_lab.common");
let lib_dir = getenv("ROUTEX_LIB");
let lab_uc = lib_dir + "/dpi_lab/lab.uc";

function call(payload) {
	let r = common.capture_cmd(common.shell_quote(getenv("TEST_UCODE_BIN")) + " -L " + common.shell_quote(lib_dir) +
		" " + common.shell_quote(lab_uc) + " action " + common.shell_quote(sprintf("%J", payload)));
	return json(r.out);
}

let o1 = call({ action: "overview" });
let o2 = call({ action: "overview" });
let o3 = call({ action: "overview", refresh: true });
if (o1.capabilities_cached !== false || o2.capabilities_cached !== true || o3.capabilities_cached !== false) {
	warn(sprintf("F-07 capability cache mismatch: o1=%J o2=%J o3=%J\n", o1.capabilities_cached, o2.capabilities_cached, o3.capabilities_cached));
	exit(1);
}
print("[PASS] F-07 overview capability cache and refresh invalidation verified\n");
EOF
TEST_UCODE_BIN="$UCODE_BIN" ROUTEX_LIB="$LIB_DIR" ROUTEX_DPI_LAB_RUN_DIR="$TMP_DIR/f07_run" ROUTEX_DPI_LAB_DATA_DIR="$TMP_DIR/f07_data" \
	"$UCODE_BIN" -L "$LIB_DIR" "$TMP_DIR/test_f07.uc"

echo "[PASS] All F-01..F-07 backend audit fix regression tests passed"
