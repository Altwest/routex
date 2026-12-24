#!/bin/sh
# Regression tests for Deep Audit B-01 (custom subnet rulesets -> nftables & signatures)
# and B-02 (Legiz IP-only lists -> subnet signatures & nftables, never dns.rules).
set -eu

if ! command -v jq >/dev/null 2>&1; then
	echo "[SKIP] jq not installed (host-only JSON assertion dependency; not required by RouteX runtime)"
	exit 0
fi

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode is required" >&2
	exit 1
fi

TMPDIR="$(mktemp -d /tmp/routex-b01-b02.XXXXXX)"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM

# 1. Verify B-02: legiz_rknasnblock & legiz_discord_voice in config/rule.uc & service/state.uc
ucode -L "$LIB" -e '
let rule = require("config.rule");
let rulesets = require("singbox.rulesets");
let connections = require("config.connections");

for (let name in ["legiz_rknasnblock", "legiz_discord_voice"]) {
	if (!rulesets.is_community_subnets_only(name)) {
		warn("FAIL: expected subnets-only for ", name, "\n");
		exit(1);
	}
	if (!rule.community_service_has_subnet_list(name)) {
		warn("FAIL: community_service_has_subnet_list false for ", name, "\n");
		exit(1);
	}
	if (!rule.has_community_subnet_list(name)) {
		warn("FAIL: has_community_subnet_list false for ", name, "\n");
		exit(1);
	}
	if (rule.filter_community_subnet_lists_value("legiz_ru_bundle " + name) != name) {
		warn("FAIL: filter_community_subnet_lists_value mismatch for ", name, "\n");
		exit(1);
	}
}
print("B02_RULE_SUBNET_RECOGNITION=PASS\n");

let selected = connections.community_lists({
	community_lists: [ "telegram", "meta" ],
	community_lists_disabled: [ "meta" ]
});
if (length(selected) != 1 || selected[0] != "telegram") {
	warn("FAIL: disabled built-in list remained active\n");
	exit(1);
}
print("COMMUNITY_LIST_DISABLE_FILTER=PASS\n");
'

# 2. Verify B-01 & B-02 in service/state.uc CLI: rule-has-nft-list-update-source
ucode -L "$LIB" "$LIB/service/state.uc" rule-has-nft-list-update-source 1 proxy "legiz_rknasnblock" "" "" "" ""
ucode -L "$LIB" "$LIB/service/state.uc" rule-has-nft-list-update-source 1 proxy "legiz_discord_voice" "" "" "" ""
ucode -L "$LIB" "$LIB/service/state.uc" rule-has-nft-list-update-source 1 proxy "" "" "" "" "https://example.org/custom.txt"
if ucode -L "$LIB" "$LIB/service/state.uc" rule-has-nft-list-update-source 1 dns "legiz_rknasnblock" "" "" "" "https://example.org/custom.txt"; then
	echo "FAIL: DNS section must not report nft list update source" >&2
	exit 1
fi
echo "B01_B02_NFT_UPDATE_SOURCE=PASS"

# 3. Verify nft_signature & list_signature change for custom_rulesets and Legiz IP-only lists
cat > "$TMPDIR/fix_base.json" <<'EOF'
{
  "settings": { ".name": "settings", "source_network_interfaces": "br-lan" },
  "section": [
    { ".name": "main", "enabled": "1", "action": "proxy", "community_lists": ["legiz_ru_bundle"] }
  ]
}
EOF
cat > "$TMPDIR/fix_custom1.json" <<'EOF'
{
  "settings": { ".name": "settings", "source_network_interfaces": "br-lan" },
  "section": [
    {
      ".name": "main", "enabled": "1", "action": "proxy",
      "community_lists": ["legiz_ru_bundle"],
      "custom_rulesets_enabled": "1",
      "custom_rulesets": ["https://example.org/custom-v1.txt"]
    }
  ]
}
EOF
cat > "$TMPDIR/fix_custom2.json" <<'EOF'
{
  "settings": { ".name": "settings", "source_network_interfaces": "br-lan" },
  "section": [
    {
      ".name": "main", "enabled": "1", "action": "proxy",
      "community_lists": ["legiz_ru_bundle"],
      "custom_rulesets_enabled": "1",
      "custom_rulesets": ["https://example.org/custom-v2.txt"]
    }
  ]
}
EOF
cat > "$TMPDIR/fix_legiz_ip.json" <<'EOF'
{
  "settings": { ".name": "settings", "source_network_interfaces": "br-lan" },
  "section": [
    {
      ".name": "main", "enabled": "1", "action": "proxy",
      "community_lists": ["legiz_ru_bundle", "legiz_rknasnblock", "legiz_discord_voice"]
    }
  ]
}
EOF

NFT_BASE="$(ucode -L "$LIB" "$LIB/nft/apply.uc" nft-runtime-signature-fixture "$TMPDIR/fix_base.json")"
NFT_C1="$(ucode -L "$LIB" "$LIB/nft/apply.uc" nft-runtime-signature-fixture "$TMPDIR/fix_custom1.json")"
NFT_C2="$(ucode -L "$LIB" "$LIB/nft/apply.uc" nft-runtime-signature-fixture "$TMPDIR/fix_custom2.json")"
NFT_LIP="$(ucode -L "$LIB" "$LIB/nft/apply.uc" nft-runtime-signature-fixture "$TMPDIR/fix_legiz_ip.json")"

STATE_NFT_BASE="$(ucode -L "$LIB" "$LIB/service/state.uc" nft-signature-fixture "$TMPDIR/fix_base.json")"
STATE_NFT_C1="$(ucode -L "$LIB" "$LIB/service/state.uc" nft-signature-fixture "$TMPDIR/fix_custom1.json")"
STATE_NFT_C2="$(ucode -L "$LIB" "$LIB/service/state.uc" nft-signature-fixture "$TMPDIR/fix_custom2.json")"
STATE_NFT_LIP="$(ucode -L "$LIB" "$LIB/service/state.uc" nft-signature-fixture "$TMPDIR/fix_legiz_ip.json")"

LIST_BASE="$(ucode -L "$LIB" "$LIB/service/state.uc" list-update-signature-fixture "$TMPDIR/fix_base.json")"
LIST_C1="$(ucode -L "$LIB" "$LIB/service/state.uc" list-update-signature-fixture "$TMPDIR/fix_custom1.json")"
LIST_C2="$(ucode -L "$LIB" "$LIB/service/state.uc" list-update-signature-fixture "$TMPDIR/fix_custom2.json")"
LIST_LIP="$(ucode -L "$LIB" "$LIB/service/state.uc" list-update-signature-fixture "$TMPDIR/fix_legiz_ip.json")"

[ "$NFT_BASE" != "$NFT_C1" ] && [ "$NFT_C1" != "$NFT_C2" ] && [ "$NFT_BASE" != "$NFT_LIP" ]
[ "$STATE_NFT_BASE" != "$STATE_NFT_C1" ] && [ "$STATE_NFT_C1" != "$STATE_NFT_C2" ] && [ "$STATE_NFT_BASE" != "$STATE_NFT_LIP" ]
[ "$LIST_BASE" != "$LIST_C1" ] && [ "$LIST_C1" != "$LIST_C2" ] && [ "$LIST_BASE" != "$LIST_LIP" ]
echo "B01_B02_SIGNATURES_CHANGE=PASS"

# 4. Verify custom domains + custom subnets split, update, cache preservation on failure,
#    IPv4/IPv6 nft streaming load + RouteXGuard mirror + rollback on nft error
MOCKBIN="$TMPDIR/mockbin"
mkdir -p "$MOCKBIN" "$TMPDIR/rulesets"
NFT_LOG="$TMPDIR/nft.log"
export NFT_LOG

cat > "$MOCKBIN/nft" <<'EOF'
#!/bin/sh
set -eu
if [ "${1:-}" = "list" ] && [ "${2:-}" = "table" ] && [ "${3:-}" = "inet" ] && [ "${4:-}" = "RouteXGuard" ]; then
	exit 0
fi
if [ "${1:-}" = "-f" ] && [ "${2:-}" = "-" ]; then
	if [ "${MOCK_NFT_FAIL:-0}" = "1" ]; then
		cat >/dev/null
		echo "Error: simulated nft failure" >&2
		exit 1
	fi
	cat >> "$NFT_LOG"
	exit 0
fi
exit 0
EOF
chmod +x "$MOCKBIN/nft"

# Produce mixed custom rulesets v1 and v2 and preserve previous on download failure
ucode -L "$LIB" -e '
let fs = require("fs");
let custom_rs = require("routing.custom_rulesets");
let folder = "'"$TMPDIR"'/rulesets";

let r1 = custom_rs.import_for_section("main", ["https://example.org/mixed.txt"], {
	ruleset_folder: folder,
	include_subnets: true,
	download_fn: function(url, dest) {
		fs.writefile(dest, "domain:v1.example.org\n198.51.100.0/24\n2001:db8:1::/48\n");
		return true;
	}
});
if (!r1.ok || !r1.published || r1.domains_count < 1 || r1.subnets_count < 1) {
	warn("FAIL: v1 import failed\n");
	exit(1);
}

// Simulate unavailable URL -> old files preserved
let r_fail = custom_rs.import_for_section("main", ["https://example.org/mixed.txt"], {
	ruleset_folder: folder,
	include_subnets: true,
	download_fn: function(url, dest) { return false; }
});
if (r_fail.ok || !r_fail.kept_previous) {
	warn("FAIL: failed download did not preserve previous\n");
	exit(1);
}
let kept = fs.readfile(r1.subnets_path) || "";
if (index(kept, "198.51.100.0/24") < 0 || index(kept, "2001:db8:1::/48") < 0) {
	warn("FAIL: previous subnets content lost on failure\n");
	exit(1);
}

// Update to v2 with new IPv4 & IPv6 CIDRs
let r2 = custom_rs.import_for_section("main", ["https://example.org/mixed.txt"], {
	ruleset_folder: folder,
	include_subnets: true,
	download_fn: function(url, dest) {
		fs.writefile(dest, "domain:v2.example.org\n203.0.113.0/24\n2001:db8:2::/48\n");
		return true;
	}
});
if (!r2.ok || !r2.published) {
	warn("FAIL: v2 update failed\n");
	exit(1);
}
print("B01_CUSTOM_SPLIT_CACHE_UPDATE=PASS\n");
'

# Load custom subnets JSON into IPv4 + IPv6 sets + RouteXGuard via nft/apply.uc
ROUTEX_LIB="$LIB" ROUTEX_BLOCK_LEAKS=1 PATH="$MOCKBIN:$PATH" \
	ucode -L "$LIB" "$LIB/nft/apply.uc" \
	nft-add-json-ruleset-subnets-for-section-fixture \
	"$TMPDIR/fix_custom2.json" main \
	"$TMPDIR/rulesets/main-custom-subnets-ruleset.json" \
	"custom_rulesets" \
	RouteXTable routex_subnets routex_ip_ports \
	"$TMPDIR/unscoped.txt" "$TMPDIR/scoped.txt" 1000 \
	routex_subnets6 routex_ip6_ports

grep -qE 'add element inet RouteXTable [A-Za-z0-9_]+ \{ 203\.0\.113\.0/24 \}' "$NFT_LOG"
grep -qE 'add element inet RouteXGuard [A-Za-z0-9_]+ \{ 203\.0\.113\.0/24 \}' "$NFT_LOG"
grep -qE 'add element inet RouteXTable [A-Za-z0-9_]+ \{ 2001:db8:2::/48 \}' "$NFT_LOG"
grep -qE 'add element inet RouteXGuard [A-Za-z0-9_]+ \{ 2001:db8:2::/48 \}' "$NFT_LOG"
echo "B01_NFT_IPV4_IPV6_GUARD_MIRROR=PASS"

# Rollback check when nft fails
if MOCK_NFT_FAIL=1 ROUTEX_LIB="$LIB" ROUTEX_BLOCK_LEAKS=1 PATH="$MOCKBIN:$PATH" \
	ucode -L "$LIB" "$LIB/nft/apply.uc" \
	nft-add-json-ruleset-subnets-for-section-fixture \
	"$TMPDIR/fix_custom2.json" main \
	"$TMPDIR/rulesets/main-custom-subnets-ruleset.json" \
	"custom_rulesets" \
	RouteXTable routex_subnets routex_ip_ports \
	"$TMPDIR/unscoped2.txt" "$TMPDIR/scoped2.txt" 1000 \
	routex_subnets6 routex_ip6_ports >/dev/null 2>&1; then
	echo "FAIL: expected non-zero exit on nft failure" >&2
	exit 1
fi
echo "B01_NFT_ERROR_ROLLBACK=PASS"

# 5. Verify Legiz IP-only lists & custom subnets never enter dns.rules
cat > "$TMPDIR/gen_fixture.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "source_network_interfaces": ["br-lan"]
  },
  "section": [
    {
      ".name": "main",
      "enabled": "1",
      "action": "proxy",
      "selector_proxy_links": ["vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443?encryption=none&security=reality&sni=example.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=01020304&type=tcp#test-reality"],
      "community_lists_enabled": "1",
      "community_lists": ["legiz_ru_bundle", "legiz_rknasnblock", "legiz_discord_voice"],
      "custom_rulesets_enabled": "1",
      "custom_rulesets": ["https://example.org/mixed.txt"]
    }
  ]
}
EOF
TMP_RULESET_FOLDER="$TMPDIR/rulesets" \
	ucode -L "$LIB" "$LIB/singbox/generator.uc" generate-config-fixture "$TMPDIR/gen_fixture.json" "$TMPDIR/generated.json" 127.0.0.1 0 1 "" "1.14.10-extended-2.7.6"

jq -e '
	([.dns.rules[]? | .rule_set[]?] | map(select(test("legiz_rknasnblock|legiz_discord_voice|custom-subnets"))) | length) == 0 and
	([.route.rules[]? | .rule_set[]?] | any(test("legiz_rknasnblock"))) and
	([.route.rules[]? | .rule_set[]?] | any(test("legiz_discord_voice"))) and
	([.route.rules[]? | .rule_set[]?] | any(test("main-custom-subnets-ruleset")))
' "$TMPDIR/generated.json" >/dev/null
echo "B01_B02_DNS_NO_IP_ONLY_LEAK=PASS"
echo "ALL_B01_B02_REGRESSION_TESTS=PASS"
