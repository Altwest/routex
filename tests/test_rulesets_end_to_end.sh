#!/bin/sh
# End-to-end integration test combining:
# 1. Built-in Legiz community lists
# 2. Regional list switching & deduplication
# 3. Custom rule-set URLs (.srs, .json, .txt, mixed extensionless)
# 4. Streaming nftables batch loading (IPv4 + IPv6 via `nft -f -`)
# 5. Kill switch (`block_leaks`) & `RouteXGuard` mirroring + release
# 6. Legacy RouteX section compatibility, unreachable URLs, and atomic rollback
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
TMP=$(mktemp -d /tmp/routex-e2e-rulesets.XXXXXX)
trap 'rm -rf "$TMP"' EXIT INT TERM

mkdir -p "$TMP/uci_cfg" "$TMP/rulesets" "$TMP/subs" "$TMP/cache" "$TMP/mockbin" "$TMP/state/sets"

# ------------------------------------------------------------------------------
# Mock binaries: stateful `nft` (stdin-only), `sing-box`, `curl`, `df`
# ------------------------------------------------------------------------------
cat >"$TMP/mockbin/df" <<'EOF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'tmpfs 65536 1024 64512 2%% /tmp\n'
EOF
chmod +x "$TMP/mockbin/df"

cat >"$TMP/mockbin/sing-box" <<'EOF'
#!/bin/sh
if [ "$1" = "rule-set" ] && [ "$2" = "decompile" ]; then
	src="$3"
	out=""
	shift 3
	while [ $# -gt 0 ]; do
		if [ "$1" = "-o" ]; then out="$2"; shift 2; continue; fi
		shift
	done
	[ -s "$src" ] || exit 1
	head -c 3 "$src" | grep -q '^SRS$' || exit 1
	ver="v1"
	grep -q 'SRS-v2' "$src" && ver="v2"
	cat >"$out" <<JSON
{"version":3,"rules":[{"domain_suffix":["srs-${ver}.e2e.example"],"ip_cidr":["198.51.100.0/24","2001:db8:e2e::/48"]}]}
JSON
	exit 0
fi
if [ "$1" = "rule-set" ] && [ "$2" = "match" ]; then
	shift 2
	[ "$1" = "-f" ] && shift 2
	[ -s "$1" ] || exit 1
	exit 0
fi
exit 0
EOF
chmod +x "$TMP/mockbin/sing-box"

cat >"$TMP/mockbin/curl" <<'EOF'
#!/bin/sh
out=""
url=""
write_out=""
while [ $# -gt 0 ]; do
	case "$1" in
		--output|-o) out="$2"; shift 2 ;;
		--write-out|-w) write_out="$2"; shift 2 ;;
		--connect-timeout|--max-time|--max-filesize|--proxy|--noproxy) shift 2 ;;
		http://*|https://*) url="$1"; shift ;;
		*) shift ;;
	esac
done
state="$MOCK_E2E_STATE"
if [ -f "$state/all_fail" ]; then
	[ -n "$write_out" ] && printf '000'
	exit 28
fi
ver="v1"
[ -f "$state/version" ] && ver=$(cat "$state/version")
printf 'SRS-%s-%s\n' "$ver" "$url" >"$out"
[ -n "$write_out" ] && printf '200'
exit 0
EOF
chmod +x "$TMP/mockbin/curl"

cat >"$TMP/mockbin/nft" <<'EOF'
#!/bin/sh
state="$MOCK_E2E_STATE"
printf '%s\n' "$*" >>"$state/nft_invocations.log"

if [ "$1" = "list" ] && [ "$2" = "table" ] && [ "$3" = "inet" ]; then
	[ -f "$state/table_$4" ] && exit 0
	exit 1
fi
if [ "$1" = "add" ] && [ "$2" = "table" ] && [ "$3" = "inet" ]; then
	touch "$state/table_$4"
	exit 0
fi
if [ "$1" = "delete" ] && [ "$2" = "table" ] && [ "$3" = "inet" ]; then
	rm -f "$state/table_$4" "$state/sets/${4}_"*
	exit 0
fi
if [ "$1" != "-f" ] || [ "$2" != "-" ]; then
	printf '%s\n' "MOCK_NFT_ERROR: unexpected non-stdin call: $*" >&2
	exit 99
fi

tx="$state/tx.$$"
cat >"$tx"
if [ -f "$state/nft_fail_next" ]; then
	rm -f "$tx"
	exit 1
fi

awk -v sdir="$state/sets" '
	/^flush set inet / {
		key = $4 "_" $5
		flushed[key] = 1
		next
	}
	/^add element inet / {
		key = $4 "_" $5
		l = index($0, "{")
		r = index($0, "}")
		if (l > 0 && r > l) {
			body = substr($0, l + 1, r - l - 1)
			n = split(body, arr, ",")
			for (i = 1; i <= n; i++) {
				gsub(/^[ \t]+|[ \t]+$/, "", arr[i])
				if (arr[i] != "") elems[key, arr[i]] = 1
			}
			touched[key] = 1
		}
	}
	END {
		for (k in flushed) {
			f = sdir "/" k
			printf "" > f
			close(f)
		}
		for (k in touched) {
			f = sdir "/" k
			for (ke in elems) {
				split(ke, parts, SUBSEP)
				if (parts[1] == k) print parts[2] >> f
			}
			close(f)
		}
	}
' "$tx"
rm -f "$tx"
exit 0
EOF
chmod +x "$TMP/mockbin/nft"

export PATH="$TMP/mockbin:$PATH"
export SB_VARIANT_STATE_FILE="$TMP/state/sing-box-variant"
export MOCK_E2E_STATE="$TMP/state"
export ROUTEX_UCI_CONFIG_DIR="$TMP/uci_cfg"
export ROUTEX_RULESET_CACHE_DIR="$TMP/cache"
export ROUTEX_LIB="$LIB_DIR"
export ROUTEX_GUARD_TABLE="RouteXGuard"
export ROUTEX_GUARD_SET4="guard_subnets"
export ROUTEX_GUARD_SET6="guard_subnets6"

# ------------------------------------------------------------------------------
# Step 1: Create initial UCI configuration
# ------------------------------------------------------------------------------
echo "[*] Step 1: Creating test UCI configuration..."
cat >"$TMP/uci_cfg/routex" <<'EOF'
config settings 'settings'
	option config_version '1.0.6'
	option dns_type 'udp'
	option dns_server '8.8.8.8'
	option bootstrap_dns_server '8.8.8.8'
	option dns_rewrite_ttl '60'
	option update_interval '1d'
	option block_leaks '1'
	option config_path '/tmp/sing-box-e2e.json'
	option cache_path '/tmp/sing-box-e2e-cache.db'
	option log_level 'warn'
	list source_network_interfaces 'br-lan'

config section 'main'
	option enabled '1'
	option action 'bypass'
	list community_lists 'legiz_ru_bundle'
	list community_lists 'legiz_no_russia_hosts'
	list community_lists 'legiz_rknasnblock'
	list community_lists 'legiz_discord_voice'
	option custom_rulesets_enabled '1'
	list custom_rulesets 'https://e2e.example/custom.srs'
	list custom_rulesets 'https://e2e.example/custom.json'
	list custom_rulesets 'https://e2e.example/custom.txt'
	list custom_rulesets 'https://e2e.example/mixed-noext'

config section 'sec_dns'
	option enabled '1'
	option action 'dns'
	option dns_type 'udp'
	option dns_server '1.1.1.1'
	list community_lists 'legiz_no_russia_hosts'
	option custom_rulesets_enabled '1'
	list custom_rulesets 'https://e2e.example/mixed-noext'

config section 'legacy_section'
	option enabled '1'
	option action 'bypass'
	list community_lists 'russia_inside'
	list domain_suffix 'legacy.example'
EOF

# ------------------------------------------------------------------------------
# Step 2: Run migration & validation (deduplicates legiz_no_russia_hosts)
# ------------------------------------------------------------------------------
echo "[*] Step 2: Running UCI migration and validator..."
ucode -L "$LIB_DIR" "$LIB_DIR/config/migration.uc" migrate
ucode -L "$LIB_DIR" "$LIB_DIR/config/validator.uc" validate-runtime

# ------------------------------------------------------------------------------
# Steps 3-18: Full ucode + streaming nftables + guard + switching + rollback E2E
# ------------------------------------------------------------------------------
cat >"$TMP/run_e2e.uc" <<'EOF'
let fs = require("fs");
let uci_core = require("core.uci");
let connections = require("config.connections");
let custom_rs = require("routing.custom_rulesets");
let cache = require("singbox.ruleset_cache");
let rule = require("config.rule");

function assert(cond, msg) {
	if (!cond) {
		warn("E2E ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}
function has(arr, val) {
	return type(arr) == "array" && index(arr, val) >= 0;
}
function run_ok(cmd) {
	return system(cmd) == 0;
}
function collect_rs_tags(rules) {
	let out = {};
	for (let r in rules || []) {
		let rs = r.rule_set;
		if (type(rs) == "string") out[rs] = true;
		else if (type(rs) == "array") for (let t in rs) out[t] = true;
	}
	return out;
}

let tmp = getenv("TMP_E2E");
let lib = getenv("ROUTEX_LIB");
let state = getenv("MOCK_E2E_STATE");
let rs_dir = tmp + "/rulesets";
let sub_dir = tmp + "/subs";
let cfg_path = tmp + "/sing-box.json";

// Verify migration deduplicated legiz_no_russia_hosts into community_lists_disabled without deleting it
assert(uci_core.load("routex"), "load uci");
let m = uci_core.get_all("routex", "main");
assert(has(m.community_lists, "legiz_ru_bundle") && has(m.community_lists, "legiz_rknasnblock") && has(m.community_lists, "legiz_discord_voice"), "main active community_lists");
assert(!has(m.community_lists, "legiz_no_russia_hosts"), "legiz_no_russia_hosts must be deduplicated from active");
assert(has(m.community_lists_disabled, "legiz_no_russia_hosts"), "legiz_no_russia_hosts must be preserved in UCI disabled");
assert(length(m.custom_rulesets) == 4, "custom_rulesets URLs preserved");

// Step 3: Download & split custom rulesets (v1)
let ver = "v1";
let dl_custom = function(url, dest) {
	if (fs.stat(state + "/all_fail") != null)
		return false;
	let payloads = {
		"https://e2e.example/custom.srs": "SRS-" + ver + "-custom",
		"https://e2e.example/custom.json": '{"version":3,"rules":[{"domain":["json-' + ver + '.e2e.example"],"ip_cidr":["10.99.0.0/16"]}]}',
		"https://e2e.example/custom.txt": "full:txt-" + ver + ".e2e.example\nkeyword:e2ekw\n192.0.2.0/24\n",
		"https://e2e.example/mixed-noext": "domain:mixed-" + ver + ".e2e.example\n203.0.113.0/24\n2001:db8:99::/48\n"
	};
	if (payloads[url] == null)
		return false;
	return fs.writefile(dest, payloads[url]) != null;
};

let cr_main = custom_rs.import_for_section("main", connections.active_custom_rulesets(m), {
	ruleset_folder: rs_dir, include_subnets: true, download_fn: dl_custom
});
assert(cr_main.ok === true && cr_main.succeeded == 4, "main custom_rulesets v1 failed");

let s_dns = uci_core.get_all("routex", "sec_dns");
let cr_dns = custom_rs.import_for_section("sec_dns", connections.active_custom_rulesets(s_dns), {
	ruleset_folder: rs_dir, include_subnets: false, download_fn: dl_custom
});
assert(cr_dns.ok === true && fs.stat(rs_dir + "/sec_dns-custom-subnets-ruleset.json") == null, "sec_dns must not create subnets file");

// Step 4-6: Generate sing-box config & verify DNS rules + route rules + no duplicate tags
assert(run_ok("ucode -L " + lib + " " + lib + "/singbox/generator.uc generate-config " + cfg_path + " " + rs_dir + " " + sub_dir + " '' 1 1.14.0"), "generate-config v1");
let cfg = json(fs.readfile(cfg_path));
let seen_tags = {};
for (let rs in cfg.route.rule_set || []) {
	assert(!seen_tags[rs.tag], "duplicate rule_set tag: " + rs.tag);
	seen_tags[rs.tag] = true;
}
let dns_tags = collect_rs_tags(cfg.dns.rules);
let route_tags = collect_rs_tags(cfg.route.rules);

// Mandatory DNS & route checks
assert(dns_tags["main-legiz_ru_bundle-community-ruleset"] === true, "dns missing legiz_ru_bundle");
assert(dns_tags["main-custom-domains-ruleset"] === true, "dns missing main custom domains");
assert(dns_tags["sec_dns-legiz_no_russia_hosts-community-ruleset"] === true, "dns missing sec_dns legiz_no_russia_hosts");
assert(dns_tags["sec_dns-custom-domains-ruleset"] === true, "dns missing sec_dns custom domains");
assert(dns_tags["legacy_section-russia_inside-community-ruleset"] === true, "dns missing legacy russia_inside");

for (let forbidden in ["main-legiz_rknasnblock-community-ruleset", "main-legiz_discord_voice-community-ruleset", "main-custom-subnets-ruleset", "sec_dns-custom-subnets-ruleset", "main-legiz_no_russia_hosts-community-ruleset"])
	assert(dns_tags[forbidden] == null, "forbidden tag in dns.rules: " + forbidden);

for (let expected in ["main-legiz_ru_bundle-community-ruleset", "main-legiz_rknasnblock-community-ruleset", "main-legiz_discord_voice-community-ruleset", "main-custom-domains-ruleset", "main-custom-subnets-ruleset", "legacy_section-russia_inside-community-ruleset"])
	assert(route_tags[expected] === true, "route.rules missing: " + expected);
assert(route_tags["main-legiz_no_russia_hosts-community-ruleset"] == null, "deduplicated list leaked into route.rules");

// Remote community ruleset cache refresh (v1)
assert(cache.refresh(cfg, null, () => {}) === true, "remote cache refresh v1");
cache.apply(cfg, "1.14.0");
let rkn_snap = null;
for (let rs in cfg.route.rule_set)
	if (rs.tag == "main-legiz_rknasnblock-community-ruleset") rkn_snap = rs.initial_path;
assert(rkn_snap != null && fs.stat(rkn_snap) != null, "rknasnblock cache snapshot missing");

// Step 7-8: Streaming nftables load + RouteXGuard mirroring (with block_leaks=1)
assert(run_ok("nft add table inet RouteXTable && nft add table inet RouteXGuard"), "create tables");
let sub_cidrs = [];
let sub_doc = json(fs.readfile(rs_dir + "/main-custom-subnets-ruleset.json"));
for (let r in sub_doc.rules || [])
	for (let c in r.ip_cidr || [])
		push(sub_cidrs, c);
// Add 10,000 extra IPv4 CIDRs to verify large streaming load in E2E
for (let i = 0; i < 10000; i++)
	push(sub_cidrs, sprintf("172.%d.%d.0/24", 16 + int(i / 256) % 16, i % 256));
let nft_file = tmp + "/e2e_subnets.lst";
fs.writefile(nft_file, join("\n", sub_cidrs) + "\n");

assert(run_ok("ROUTEX_BLOCK_LEAKS=1 ucode -L " + lib + " " + lib + "/nft/apply.uc nft-add-file-chunks-to-family-sets " + nft_file + " RouteXTable routex_subnets routex_subnets6 ips '' 1000"), "streaming nft load + guard mirror");

let rt_v4 = split(trim(fs.readfile(state + "/sets/RouteXTable_routex_subnets") || ""), "\n");
let gd_v4 = split(trim(fs.readfile(state + "/sets/RouteXGuard_guard_subnets") || ""), "\n");
let rt_v6 = split(trim(fs.readfile(state + "/sets/RouteXTable_routex_subnets6") || ""), "\n");
let gd_v6 = split(trim(fs.readfile(state + "/sets/RouteXGuard_guard_subnets6") || ""), "\n");
assert(length(rt_v4) > 4000 && length(rt_v4) == length(gd_v4), "RouteXGuard IPv4 count must match RouteXTable: " + length(rt_v4) + " vs " + length(gd_v4));
assert(length(rt_v6) == 2 && length(rt_v6) == length(gd_v6), "RouteXGuard IPv6 count must match RouteXTable: " + length(rt_v6) + " vs " + length(gd_v6));

// Step 9-10: Update lists to v2
ver = "v2";
fs.writefile(state + "/version", "v2");
let cr_v2 = custom_rs.import_for_section("main", connections.active_custom_rulesets(m), {
	ruleset_folder: rs_dir, include_subnets: true, download_fn: dl_custom
});
assert(cr_v2.ok === true, "custom_rulesets v2 update");
assert(cache.refresh(cfg, null, () => {}) === true, "remote cache refresh v2");
let v2_dom_bytes = fs.readfile(rs_dir + "/main-custom-domains-ruleset.json");
let v2_sub_bytes = fs.readfile(rs_dir + "/main-custom-subnets-ruleset.json");
let v2_rkn_bytes = fs.readfile(rkn_snap);
assert(index(v2_dom_bytes, "json-v2.e2e.example") >= 0, "v2 custom domains content missing");
assert(index(v2_rkn_bytes, "SRS-v2-") == 0, "v2 remote cache content missing");

// Step 11: Switch main from legiz_ru_bundle -> russia_inside
let sw1 = rule.switch_regional_community_list("main", "russia_inside", "routex");
assert(sw1.ok === true && has(sw1.active, "russia_inside") && has(sw1.active, "legiz_no_russia_hosts") && !has(sw1.active, "legiz_ru_bundle"), "switch to russia_inside failed");
assert(run_ok("ucode -L " + lib + " " + lib + "/config/validator.uc validate-runtime"), "validator after switch to russia_inside");
assert(run_ok("ucode -L " + lib + " " + lib + "/singbox/generator.uc generate-config " + cfg_path + " " + rs_dir + " " + sub_dir + " '' 1 1.14.0"), "generate-config russia_inside");

// Step 12-13: Return switch russia_inside -> legiz_ru_bundle + restart config check (no duplicate tags)
let sw2 = rule.switch_regional_community_list("main", "legiz_ru_bundle", "routex");
assert(sw2.ok === true && has(sw2.active, "legiz_ru_bundle") && !has(sw2.active, "russia_inside") && !has(sw2.active, "legiz_no_russia_hosts"), "return switch to legiz_ru_bundle failed");
assert(run_ok("ucode -L " + lib + " " + lib + "/singbox/generator.uc generate-config " + cfg_path + " " + rs_dir + " " + sub_dir + " '' 1 1.14.0"), "generate-config after restart");
let cfg_restart = json(fs.readfile(cfg_path));
let seen_restart = {};
for (let rs in cfg_restart.route.rule_set || []) {
	assert(!seen_restart[rs.tag], "duplicate rule_set tag after restart: " + rs.tag);
	seen_restart[rs.tag] = true;
}

// Step 14-15: Simulate unreachable URLs + nft failure -> verify rollback & cache preservation
fs.writefile(state + "/all_fail", "1");
let cr_fail = custom_rs.import_for_section("main", connections.active_custom_rulesets(m), {
	ruleset_folder: rs_dir, include_subnets: true, download_fn: dl_custom
});
assert(cr_fail.ok === false && cr_fail.kept_previous === true, "all-fail must preserve previous custom files");
assert(fs.readfile(rs_dir + "/main-custom-domains-ruleset.json") == v2_dom_bytes, "v2 custom domains altered on failure");
assert(fs.readfile(rs_dir + "/main-custom-subnets-ruleset.json") == v2_sub_bytes, "v2 custom subnets altered on failure");

let fail_events = [];
assert(cache.refresh(cfg_restart, null, (e) => push(fail_events, e)) === false, "remote cache refresh should fail when URLs unreachable");
assert(fs.readfile(rkn_snap) == v2_rkn_bytes, "v2 remote snapshot altered on failure");
fs.unlink(state + "/all_fail");

let prev_nft_v4 = fs.readfile(state + "/sets/RouteXTable_routex_subnets");
fs.writefile(state + "/nft_fail_next", "1");
assert(!run_ok("ROUTEX_BLOCK_LEAKS=1 ucode -L " + lib + " " + lib + "/nft/apply.uc nft-add-file-chunks-to-family-sets " + nft_file + " RouteXTable routex_subnets routex_subnets6 ips '' 1000"), "expected nft load failure");
fs.unlink(state + "/nft_fail_next");
assert(fs.readfile(state + "/sets/RouteXTable_routex_subnets") == prev_nft_v4, "nft set modified after failed transaction");

// Step 16-18: Stop service, verify kill switch release, and clean restart
assert(run_ok("nft delete table inet RouteXTable && nft delete table inet RouteXGuard"), "stop & release kill switch");
assert(!run_ok("nft list table inet RouteXGuard"), "RouteXGuard must be absent after kill switch release");
assert(run_ok("nft add table inet RouteXTable && nft add table inet RouteXGuard"), "re-arm on restart");
assert(run_ok("ROUTEX_BLOCK_LEAKS=1 ucode -L " + lib + " " + lib + "/nft/apply.uc nft-add-file-chunks-to-family-sets " + nft_file + " RouteXTable routex_subnets routex_subnets6 ips '' 1000"), "reload nft on restart");
assert(run_ok("ucode -L " + lib + " " + lib + "/singbox/generator.uc generate-config " + cfg_path + " " + rs_dir + " " + sub_dir + " '' 1 1.14.0"), "final restart config generation");

print("E2E_RULESETS_OK\n");
EOF

TMP_E2E="$TMP" ucode -L "$LIB_DIR" "$TMP/run_e2e.uc" | grep -q '^E2E_RULESETS_OK$'

# Verify no long CLI args were ever passed to nft
if grep -E '^add element' "$TMP/state/nft_invocations.log" >/dev/null 2>&1; then
	echo "[FAIL] Direct argv add element call detected in nft_invocations.log" >&2
	exit 1
fi

echo "[PASS] End-to-end integration test (Legiz + regional switching + custom rule-sets + streaming nftables + RouteXGuard + rollback + restart) passed"
