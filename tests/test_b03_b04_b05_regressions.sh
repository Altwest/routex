#!/bin/sh
# Regression tests for Deep Audit B-03 (port & port_range validation),
# B-04 (has_dns_matchers with subnet-only lists), and B-05 (invalid regional target rejection).
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode is required" >&2
	exit 1
fi

TMPDIR="$(mktemp -d /tmp/routex-b03-b04-b05.XXXXXX)"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM
mkdir -p "$TMPDIR/rulesets" "$TMPDIR/etc/config"

# 1. B-03: scalar & array port validation + port_range validation
ucode -L "$LIB" -e '
let custom_rs = require("routing.custom_rulesets");
function assert(cond, msg) { if (!cond) { warn("FAIL: ", msg, "\n"); exit(1); } }

let cases = [
	{ port: 0, expect: null },
	{ port: 1, expect: [1] },
	{ port: 65535, expect: [65535] },
	{ port: 65536, expect: null },
	{ port: 99999, expect: null },
	{ port: [0, 1, 443, 65535, 65536, -5], expect: [1, 443, 65535] }
];
for (let c in cases) {
	let sp = custom_rs.extract_split({ version: 3, rules: [{ ip_cidr: ["198.51.100.0/24"], port: c.port }] }, true);
	assert(length(sp.subnet_rules) == 1, "expected 1 subnet rule");
	assert(sprintf("%J", sp.subnet_rules[0].port) == sprintf("%J", c.expect),
		"port mismatch for " + sprintf("%J", c.port) + ": got " + sprintf("%J", sp.subnet_rules[0].port));
}

let sp_range = custom_rs.extract_split({
	version: 3,
	rules: [{
		ip_cidr: ["203.0.113.0/24"],
		port_range: ["443:8443", "8443:443", "0:443", "1:65536", ":", "abc:def", "1000:1000", "1024:"]
	}]
}, true);
assert(sprintf("%J", sp_range.subnet_rules[0].port_range) == sprintf("%J", ["443:8443", "1000:1000", "1024:"]),
	"port_range mismatch: " + sprintf("%J", sp_range.subnet_rules[0].port_range));

print("B03_PORT_AND_PORT_RANGE=PASS\n");
'

# 2. B-04: has_dns_matchers() on DNS sections
TMP_RULESET_FOLDER="$TMPDIR/rulesets" ucode -L "$LIB" -e '
let fs = require("fs");
let conn = require("config.connections");
function assert(cond, msg) { if (!cond) { warn("FAIL: ", msg, "\n"); exit(1); } }

// Pre-materialize a custom subnet-only ruleset (empty domains rules) and a custom domain ruleset
fs.writefile("'"$TMPDIR"'/rulesets/dns_custom_sub-custom-domains-ruleset.json", "{\"version\":3,\"rules\":[]}\n");
fs.writefile("'"$TMPDIR"'/rulesets/dns_custom_dom-custom-domains-ruleset.json", "{\"version\":3,\"rules\":[{\"domain_suffix\":[\"example.org\"]}]}\n");

assert(conn.has_dns_matchers({ ".name": "dns_rkn", action: "dns", community_lists: ["legiz_rknasnblock"] }) === false, "rkn only must be false");
assert(conn.has_dns_matchers({ ".name": "dns_dv", action: "dns", community_lists: ["legiz_discord_voice"] }) === false, "discord_voice only must be false");
assert(conn.has_dns_matchers({ ".name": "dns_both", action: "dns", community_lists: ["legiz_rknasnblock", "legiz_discord_voice"] }) === false, "both subnet-only must be false");
assert(conn.has_dns_matchers({ ".name": "dns_dom", action: "dns", community_lists: ["legiz_ru_bundle"] }) === true, "domain community list must be true");
assert(conn.has_dns_matchers({ ".name": "dns_mixed", action: "dns", community_lists: ["legiz_rknasnblock", "legiz_ru_bundle"] }) === true, "mixed domain+subnet must be true");
assert(conn.has_dns_matchers({ ".name": "dns_custom_dom", action: "dns", custom_rulesets_enabled: "1", custom_rulesets: ["https://example.org/dom.txt"] }) === true, "custom domains must be true");
assert(conn.has_dns_matchers({ ".name": "dns_custom_sub", action: "dns", custom_rulesets_enabled: "1", custom_rulesets: ["https://example.org/sub.txt"] }) === false, "custom subnets-only without domains must be false");
assert(conn.has_dns_matchers({ ".name": "dns_empty", action: "dns" }) === false, "empty DNS section must be false");

print("B04_HAS_DNS_MATCHERS=PASS\n");
'

# 3. B-05: invalid regional target rejection + UCI preservation + all valid transitions
cat > "$TMPDIR/etc/config/routex" <<'EOF'
config settings 'settings'
	option config_version '1.0.6'

config section 'main'
	option enabled '1'
	option action 'proxy'
	list community_lists 'russia_inside'
	list community_lists 'discord'
EOF

ROUTEX_UCI_CONFIG_DIR="$TMPDIR/etc/config" ucode -L "$LIB" -e '
let fs = require("fs");
let rulesets = require("singbox.rulesets");
let rule = require("config.rule");
let uci_core = require("core.uci");
function assert(cond, msg) { if (!cond) { warn("FAIL: ", msg, "\n"); exit(1); } }

let bad_targets = ["", "   ", "unknown_region", "../evil", "main;id"];
for (let bad in bad_targets) {
	let rec = rulesets.reconcile_community_lists(["russia_inside", "discord"], [], bad);
	assert(rec.ok === false && rec.error == "invalid_regional_target", "reconcile must reject: " + bad);
	assert(index(rec.active, "russia_inside") >= 0, "reconcile must preserve current regional for: " + bad);

	let before = fs.readfile("'"$TMPDIR"'/etc/config/routex");
	let sw = rule.switch_regional_community_list("main", bad, "routex");
	assert(sw.ok === false && sw.error == "invalid_regional_target" && type(sw.message) == "string", "switch must reject: " + bad);
	let after = fs.readfile("'"$TMPDIR"'/etc/config/routex");
	assert(before == after, "UCI file must remain unchanged on invalid target: " + bad);
}

// Re-selecting current regional (idempotent)
let same = rule.switch_regional_community_list("main", "russia_inside", "routex");
assert(same.ok === true && same.regional == "russia_inside", "re-selecting russia_inside failed");

// All valid transitions
let seq = ["legiz_ru_bundle", "russia_inside", "russia_outside", "legiz_ru_bundle", "ukraine_inside", "legiz_ru_bundle"];
for (let target in seq) {
	let sw = rule.switch_regional_community_list("main", target, "routex");
	assert(sw.ok === true && sw.regional == target && index(sw.active, target) >= 0, "transition failed for: " + target);
}

print("B05_REGIONAL_TARGET_VALIDATION=PASS\n");
'

echo "ALL_B03_B04_B05_REGRESSION_TESTS=PASS"
