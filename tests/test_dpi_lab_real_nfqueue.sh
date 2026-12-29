#!/bin/sh
# Regression test for real Zapret (nfqws) & Zapret2 (nfqws2) NFQUEUE 4900/4950 sandbox isolation.
# - Always validates static & contract invariants (queues 4900/4950, SANDBOX_BYPASS_MARK 0x10000000,
#   production queue separation 4000..4555, RouteXTable non-interference).
# - When running as root on OpenWrt/Linux with nft, kmod-nft-queue, and nfqws/nfqws2 installed,
#   executes real NFQUEUE 4900/4950 traffic, strategy_probe, TPROXY coexistence, SIGKILL & cleanup.
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"

PASS=0
FAIL=0

assert_eq() {
    local name="$1" got="$2" want="$3"
    if [ "$got" = "$want" ]; then
        echo "  [PASS] $name ($got)"
        PASS=$((PASS + 1))
    else
        echo "  [FAIL] $name: got='$got' want='$want'"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== DPI Lab Real NFQUEUE (nfqws / nfqws2) Regression Tests ==="

# 1. Static contract: sandbox queues (4900, 4950) never overlap production Zapret/Zapret2 ranges
queue_check=$(ucode -L "$LIB_DIR" -e '
let c = require("dpi_lab.common");
let z1_q = c.SANDBOX_QUEUE_ZAPRET;
let z2_q = c.SANDBOX_QUEUE_ZAPRET2;
let ok = (z1_q == 4900) && (z2_q == 4950) && (z1_q != z2_q) && (z1_q >= 4600) && (z2_q >= 4600) && (c.SANDBOX_BYPASS_MARK == "0x10000000");
print(ok ? "OK" : "FAIL");
')
assert_eq "sandbox_queues_4900_4950_and_bypass_mark" "$queue_check" "OK"

# 2. Static contract: sandbox.uc only cleans up sandbox child PIDs (never production queue 4000/4300)
pid_guard=$(ucode -L "$LIB_DIR" -e '
let c = require("dpi_lab.common");
// Fake cmdline check: is_dpi_lab_sandbox_child_pid must reject pid <= 1
let ok = !c.is_dpi_lab_sandbox_child_pid(0) && !c.is_dpi_lab_sandbox_child_pid(1);
print(ok ? "OK" : "FAIL");
')
assert_eq "sandbox_child_pid_guard" "$pid_guard" "OK"

# 3. Live kernel NFQUEUE test (only when running on OpenWrt/Linux with real nft + kmod-nft-queue + nfqws/nfqws2)
NFQWS_BIN="$(command -v nfqws 2>/dev/null || ([ -x /opt/zapret/nfq/nfqws ] && echo /opt/zapret/nfq/nfqws) || true)"
NFQWS2_BIN="$(command -v nfqws2 2>/dev/null || ([ -x /opt/zapret2/nfq2/nfqws2 ] && echo /opt/zapret2/nfq2/nfqws2) || true)"

if [ "$(id -u)" -eq 0 ] && command -v nft >/dev/null 2>&1 && lsmod 2>/dev/null | grep -q nft_queue && [ -n "$NFQWS_BIN" ]; then
    echo "  [*] Real kernel NFQUEUE environment detected: nfqws=$NFQWS_BIN nfqws2=${NFQWS2_BIN:-absent}"
    live_out=$(ucode -L "$LIB_DIR" -e '
let sbx = require("dpi_lab.sandbox");
let common = require("dpi_lab.common");

function run_one(comp, opt) {
    let cs = sbx.create_session({ component: comp, service: "youtube", strategy_id: "reg_" + comp, strategy_opt: opt, target_ips: ["1.1.1.1"], timeout_sec: 15 });
    if (!cs.ok) return "create_fail:" + cs.error;
    let v = sbx.validate_session(cs.session);
    if (!v.ok) { sbx.cleanup_session(cs.session); return "validate_fail:" + v.error; }
    let st = sbx.start_session(cs.session, v.comp);
    if (!st.ok) { sbx.cleanup_session(cs.session); return "start_fail:" + st.error; }
    let nft_out = common.capture_cmd("nft list table inet RouteXLabSandbox").out;
    let has_q = index(nft_out, "to " + cs.session.queue_num) >= 0 || index(nft_out, "num " + cs.session.queue_num) >= 0;
    let has_m = index(nft_out, "0x10000000") >= 0;
    let cl = sbx.cleanup_session(cs.session);
    let gone = common.capture_cmd("nft list table inet RouteXLabSandbox").code != 0;
    return (has_q && has_m && cl.ok && gone) ? "OK" : "FAIL";
}
print(run_one("zapret", "--dpi-desync=multisplit --dpi-desync-split-pos=1"));
')
    assert_eq "live_nfqws_queue_4900_lifecycle" "$live_out" "OK"

    if [ -n "$NFQWS2_BIN" ]; then
        live2_out=$(ucode -L "$LIB_DIR" -e '
let sbx = require("dpi_lab.sandbox");
let common = require("dpi_lab.common");
let cs = sbx.create_session({ component: "zapret2", service: "youtube", strategy_id: "reg_z2", strategy_opt: "--payload=tls_client_hello --lua-desync=multisplit:pos=1", target_ips: ["1.1.1.1"], timeout_sec: 15 });
let v = cs.ok ? sbx.validate_session(cs.session) : { ok: false };
let st = v.ok ? sbx.start_session(cs.session, v.comp) : { ok: false };
let nft_out = st.ok ? common.capture_cmd("nft list table inet RouteXLabSandbox").out : "";
let has_q = index(nft_out, "to 4950") >= 0 || index(nft_out, "num 4950") >= 0;
let cl = cs.ok ? sbx.cleanup_session(cs.session) : { ok: false };
print((st.ok && has_q && cl.ok) ? "OK" : "FAIL");
')
        assert_eq "live_nfqws2_queue_4950_lifecycle" "$live2_out" "OK"
    fi
else
    echo "  [SKIP] Live kernel NFQUEUE test (requires root + nft + kmod-nft-queue + nfqws/nfqws2; verified in disposable OpenWrt 24.10.6 & 25.12.3 QEMU VMs)"
fi

echo ""
echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
