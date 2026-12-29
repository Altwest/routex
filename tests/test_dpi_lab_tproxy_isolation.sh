#!/bin/sh
# Regression tests for DPI Lab Sandbox <-> sing-box TPROXY isolation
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

echo "=== DPI Lab <-> sing-box TPROXY Isolation Regression Tests ==="

# 1. Syntax check
ucode -c -o /dev/null "$LIB_DIR/dpi_lab/common.uc"
ucode -c -o /dev/null "$LIB_DIR/dpi_lab/sandbox.uc"
ucode -c -o /dev/null "$LIB_DIR/nft/apply.uc"
echo "  [PASS] ucode syntax check (common.uc, sandbox.uc, nft/apply.uc)"
PASS=$((PASS + 1))

# 2. Verify SANDBOX_BYPASS_MARK bitmask is distinct from fakeip/outbound/desync marks
CORE_JSON="$(ucode -L "$LIB_DIR" "$LIB_DIR/core/constants.uc" json)"
bit_check=$(CORE_JSON="$CORE_JSON" ucode -L "$LIB_DIR" -e '
let c = require("dpi_lab.common");
let core_c = json(getenv("CORE_JSON"));
let sb = hex(c.SANDBOX_BYPASS_MARK);
let fk = hex(core_c.NFT_FAKEIP_MARK);
let ob = hex(core_c.NFT_OUTBOUND_MARK);
let zd = hex(core_c.ZAPRET_DESYNC_MARK);
let zp = hex(core_c.ZAPRET_DESYNC_MARK_POSTNAT);
let ok = (sb == 0x10000000) && ((sb & fk) == 0) && ((sb & ob) == 0) && ((sb & zd) == 0) && ((sb & zp) == 0);
print(ok ? "OK" : "FAIL");
')
assert_eq "sandbox_bypass_mark_disjoint" "$bit_check" "OK"

# 3. Verify nft/apply.uc places 0x40000000, 0x20000000, 0x10000000 bypass rules BEFORE @routex_subnets / fakeip_mark
order_check=$(APPLY_UC="$LIB_DIR/nft/apply.uc" ucode -e '
let fs = require("fs");
let text = fs.readfile(getenv("APPLY_UC")) || "";
let idx_outbound = index(text, "[ \"meta\", \"mark\", outbound_mark, \"counter\", \"return\" ]");
let idx_40 = index(text, "[ \"meta\", \"mark\", \"&\", \"0x40000000\", \"==\", \"0x40000000\", \"return\" ]");
let idx_20 = index(text, "[ \"meta\", \"mark\", \"&\", \"0x20000000\", \"==\", \"0x20000000\", \"return\" ]");
let idx_10 = index(text, "[ \"meta\", \"mark\", \"&\", \"0x10000000\", \"==\", \"0x10000000\", \"return\" ]");
let idx_subnets = index(text, "nft_add_rule(table, \"mangle_output\", [ \"ip\", \"daddr\", \"@\" + as_string(common_set)");
let ok = (0 < idx_outbound) && (idx_outbound < idx_40) && (idx_40 < idx_20) && (idx_20 < idx_10) && (idx_10 < idx_subnets);
print(ok ? "OK" : sprintf("FAIL:%d,%d,%d,%d,%d", idx_outbound, idx_40, idx_20, idx_10, idx_subnets));
')
assert_eq "mangle_output_bypass_before_tproxy_mark" "$order_check" "OK"

# 4. Verify sandbox.uc emits SANDBOX_BYPASS_MARK before queue num for both IPv4 and IPv6
sbx_check=$(SANDBOX_UC="$LIB_DIR/dpi_lab/sandbox.uc" ucode -e '
let fs = require("fs");
let text = fs.readfile(getenv("SANDBOX_UC")) || "";
let v4_tcp = "ip daddr @lab_targets_v4 tcp dport { 80, 443, 2053, 2083, 2087, 2096, 8443 } meta mark set mark or \" + common.SANDBOX_BYPASS_MARK + \" queue num \"";
let v4_udp = "ip daddr @lab_targets_v4 udp dport 443 meta mark set mark or \" + common.SANDBOX_BYPASS_MARK + \" queue num \"";
let v6_tcp = "ip6 daddr @lab_targets_v6 tcp dport { 80, 443, 2053, 2083, 2087, 2096, 8443 } meta mark set mark or \" + common.SANDBOX_BYPASS_MARK + \" queue num \"";
let v6_udp = "ip6 daddr @lab_targets_v6 udp dport 443 meta mark set mark or \" + common.SANDBOX_BYPASS_MARK + \" queue num \"";
let no_rxt_del = index(text, "delete table inet RouteXTable") < 0;
let ok = (index(text, v4_tcp) >= 0) && (index(text, v4_udp) >= 0) && (index(text, v6_tcp) >= 0) && (index(text, v6_udp) >= 0) && no_rxt_del;
print(ok ? "OK" : "FAIL");
')
assert_eq "sandbox_emits_bypass_mark_v4_v6_and_never_deletes_RouteXTable" "$sbx_check" "OK"

# 5. Verify nft/apply.uc mock-nft execution (active & inactive sing-box output rules)
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
NFT_LOG="$TMP_DIR/nft.log"
mkdir -p "$TMP_DIR/bin"
cat << EOF > "$TMP_DIR/bin/nft"
#!/bin/sh
if [ "\$1" = "-f" ]; then
    cat "\$2" >> "$NFT_LOG"
else
    echo "\$*" >> "$NFT_LOG"
fi
exit 0
EOF
chmod +x "$TMP_DIR/bin/nft"

# Run nft/apply.uc nft-create-runtime-base + nft-create-runtime-output-rules with mock nft
PATH="$TMP_DIR/bin:$PATH" ucode -L "$LIB_DIR" "$LIB_DIR/nft/apply.uc" \
    nft-create-runtime-base RouteXTable localv4 routex_subnets routex_ports routex_ip_ports routex_ifaces br-lan 0x04000000 0x08000000 198.18.0.0/15 12345 0 localv6 routex_subnets6 routex_ip6_ports 2001:2::/112 ::1
PATH="$TMP_DIR/bin:$PATH" ucode -L "$LIB_DIR" "$LIB_DIR/nft/apply.uc" \
    nft-create-runtime-output-rules RouteXTable localv4 routex_subnets routex_ports routex_ip_ports 0x04000000 198.18.0.0/15 localv6 routex_subnets6 routex_ip6_ports 2001:2::/112

line_10=$(grep -n 'mangle_output meta mark & 0x10000000 == 0x10000000 return' "$NFT_LOG" | head -n1 | cut -d: -f1 || true)
line_40=$(grep -n 'mangle_output meta mark & 0x40000000 == 0x40000000 return' "$NFT_LOG" | head -n1 | cut -d: -f1 || true)
line_sb=$(grep -n 'mangle_output ip daddr @routex_subnets meta l4proto tcp meta mark set' "$NFT_LOG" | head -n1 | cut -d: -f1 || true)
if [ -n "$line_10" ] && [ -n "$line_40" ] && [ -n "$line_sb" ] && [ "$line_40" -lt "$line_sb" ] && [ "$line_10" -lt "$line_sb" ]; then
    echo "  [PASS] runtime_output_rule_order (desync=$line_40 sandbox=$line_10 < tproxy_subnets=$line_sb)"
    PASS=$((PASS + 1))
else
    echo "  [FAIL] runtime_output_rule_order (desync=$line_40 sandbox=$line_10 tproxy=$line_sb)"
    FAIL=$((FAIL + 1))
fi

# Inactive sing-box scenario: only nft-create-runtime-base (no output TPROXY rules) still has bypass guards cleanly
: > "$NFT_LOG"
PATH="$TMP_DIR/bin:$PATH" ucode -L "$LIB_DIR" "$LIB_DIR/nft/apply.uc" \
    nft-create-runtime-base RouteXTable localv4 routex_subnets routex_ports routex_ip_ports routex_ifaces br-lan 0x04000000 0x08000000 198.18.0.0/15 12345 0 localv6 routex_subnets6 routex_ip6_ports 2001:2::/112 ::1
has_base_10=$(grep -c 'mangle_output meta mark & 0x10000000 == 0x10000000 return' "$NFT_LOG" || true)
has_tproxy_sub=$(grep -c 'mangle_output ip daddr @routex_subnets' "$NFT_LOG" || true)
assert_eq "inactive_singbox_base_has_bypass_and_no_tproxy_output" "${has_base_10}:${has_tproxy_sub}" "1:0"

echo ""
echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
