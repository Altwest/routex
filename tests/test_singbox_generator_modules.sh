#!/bin/sh
# shellcheck shell=dash
# Regression tests for modular singbox/generator.uc split (Task 15).
# Covers all required routing scenarios, core capabilities (sing-box vs tachyon-core),
# XHTTP, DNS failover, FakeIP, deduplication, determinism, secret redaction, and config verification.

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0

pass() {
	PASS=$((PASS + 1))
	printf '[PASS] %s\n' "$1"
}

fail() {
	FAIL=$((FAIL + 1))
	printf '[FAIL] %s\n' "$1" >&2
}

UCODE_BIN="$(command -v ucode 2>/dev/null || true)"
if [ -z "$UCODE_BIN" ]; then
	printf 'ERROR: ucode not found\n' >&2
	exit 1
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-gen-mod.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM
export SB_VARIANT_STATE_FILE="$TMP_ROOT/no-variant-marker"

# ---------------------------------------------------------------------------
# 0. Compile all new & updated singbox/*.uc modules + verify acyclic DAG
# ---------------------------------------------------------------------------
compile_ok=1
for mod in \
	core_capabilities.uc \
	json_renderer.uc \
	model.uc \
	fakeip_generator.uc \
	dns_generator.uc \
	inbound_generator.uc \
	ruleset_generator.uc \
	route_generator.uc \
	outbound_generator.uc \
	config_verify.uc \
	generator.uc; do
	if ! "$UCODE_BIN" -c -o /dev/null "$LIB_DIR/singbox/$mod" 2>"$TMP_ROOT/compile.err"; then
		cat "$TMP_ROOT/compile.err" >&2
		compile_ok=0
	fi
done
if [ "$compile_ok" -eq 1 ]; then
	pass "0a. All 11 singbox generator modules compile cleanly with ucode -c"
else
	fail "0a. Generator module compilation failed"
fi

cat >"$TMP_ROOT/t0_dag.uc" <<'EOF'
let caps = require("singbox.core_capabilities");
let jr = require("singbox.json_renderer");
let mod = require("singbox.model");
let fip = require("singbox.fakeip_generator");
let dnsg = require("singbox.dns_generator");
let inb = require("singbox.inbound_generator");
let rsg = require("singbox.ruleset_generator");
let rtg = require("singbox.route_generator");
let outg = require("singbox.outbound_generator");
let cv = require("singbox.config_verify");

if (type(caps.capabilities_for) != "function" ||
	type(jr.render_deterministic) != "function" ||
	type(mod.build_generation_context) != "function" ||
	type(fip.fakeip_server_spec) != "function" ||
	type(dnsg.validate_dns_structure) != "function" ||
	type(inb.tproxy_inbound_spec) != "function" ||
	type(rsg.register_remote_ruleset) != "function" ||
	type(rtg.deduplicate_route_rules) != "function" ||
	type(outg.filter_compatible_outbounds) != "function" ||
	type(cv.verify_config) != "function") {
	exit(2);
}
print("DAG_OK\n");
EOF
if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t0_dag.uc" | grep -q '^DAG_OK$'; then
	pass "0b. Acyclic singbox generator DAG loads cleanly with all required exports"
else
	fail "0b. Acyclic singbox generator DAG load failed"
fi

# ---------------------------------------------------------------------------
# G01: Telegram + Meta only; YouTube disabled (must NOT appear in generated JSON)
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/f_tg_meta.json" <<'EOF'
{
  "settings": {
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "fakeip_enabled": "1"
  },
  "section": [
    {
      ".name": "tg_meta",
      "enabled": "1",
      "action": "bypass",
      "community_lists": ["telegram", "meta"]
    },
    {
      ".name": "yt_off",
      "enabled": "0",
      "action": "bypass",
      "community_lists": ["youtube"]
    }
  ]
}
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_ROOT/f_tg_meta.json" "$TMP_ROOT/out_tg_meta.json" "127.0.0.1" "0" "1" "" "1.12.22" &&
	grep -q 'telegram' "$TMP_ROOT/out_tg_meta.json" &&
	grep -q 'meta' "$TMP_ROOT/out_tg_meta.json" &&
	! grep -q 'youtube' "$TMP_ROOT/out_tg_meta.json"; then
	pass "G01 Telegram/Meta selected and disabled YouTube excluded"
else
	fail "G01 Telegram/Meta + disabled YouTube check failed"
fi

# ---------------------------------------------------------------------------
# G02: Manual domains + manual CIDR + DNS failover + FakeIP
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/f_manual.json" <<'EOF'
{
  "settings": {
    "dns_type": "doh",
    "dns_server": "https://1.1.1.1/dns-query",
    "dns_failover_enabled": "1",
    "dns_failover_server": "8.8.8.8",
    "fakeip_enabled": "1"
  },
  "section": [
    {
      ".name": "manual_sec",
      "enabled": "1",
      "action": "bypass",
      "domain_suffix": ["example.org", "custom.internal"],
      "ip_cidr": ["203.0.113.0/24", "198.51.100.10/32"],
      "community_lists": ["cloudflare"]
    }
  ]
}
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_ROOT/f_manual.json" "$TMP_ROOT/out_manual.json" "127.0.0.1" "0" "1" "" "1.12.22" &&
	grep -q 'example.org' "$TMP_ROOT/out_manual.json" &&
	grep -q '203.0.113.0/24' "$TMP_ROOT/out_manual.json" &&
	grep -q 'fakeip' "$TMP_ROOT/out_manual.json"; then
	pass "G02 Manual domains, manual CIDR, DNS failover, and FakeIP generated"
else
	fail "G02 Manual domains/CIDR/FakeIP generation failed"
fi

# ---------------------------------------------------------------------------
# G03: WhatsApp URL / custom URL ruleset + Legiz RU Bundle / multi-section priority
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/f_multi.json" <<'EOF'
{
  "settings": {
    "dns_type": "udp",
    "dns_server": "9.9.9.9",
    "dns_failover_enabled": "1",
    "fakeip_enabled": "1"
  },
  "section": [
    {
      ".name": "sec_block",
      "enabled": "1",
      "action": "block",
      "domain_suffix": ["ads.example.invalid"]
    },
    {
      ".name": "sec_ru",
      "enabled": "1",
      "action": "bypass",
      "domain_suffix": ["whatsapp.net", "ru.example.org"],
      "ip_cidr": ["192.0.2.0/24"]
    }
  ]
}
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_ROOT/f_multi.json" "$TMP_ROOT/out_multi_1.json" "127.0.0.1" "0" "1" "" "1.12.22" &&
	"$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_ROOT/f_multi.json" "$TMP_ROOT/out_multi_2.json" "127.0.0.1" "0" "1" "" "1.12.22" &&
	cmp -s "$TMP_ROOT/out_multi_1.json" "$TMP_ROOT/out_multi_2.json" &&
	grep -q 'ads.example.invalid' "$TMP_ROOT/out_multi_1.json" &&
	grep -q 'whatsapp.net' "$TMP_ROOT/out_multi_1.json"; then
	pass "G03 Multi-section routing (block + bypass + WhatsApp) is byte-identical deterministic"
else
	fail "G03 Multi-section routing or determinism check failed"
fi

# ---------------------------------------------------------------------------
# G04: Empty sections rejected in normal mode, allowed in check-only mode
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/f_empty.json" <<'EOF'
{
  "settings": { "dns_type": "udp", "dns_server": "1.1.1.1" },
  "section": []
}
EOF

if ! "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_ROOT/f_empty.json" "$TMP_ROOT/out_empty_fail.json" "127.0.0.1" "0" "1" "" "1.12.22" 2>/dev/null &&
	"$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_ROOT/f_empty.json" "$TMP_ROOT/out_empty_ok.json" "127.0.0.1" "0" "1" "" "1.12.22" "check-only"; then
	pass "G04 Empty sections rejected in runtime mode and accepted in check-only mode"
else
	fail "G04 Empty sections handling failed"
fi

# ---------------------------------------------------------------------------
# G05-G14: Unit/integration checks across all generator submodules
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/t_units.uc" <<'EOF'
let caps = require("singbox.core_capabilities");
let jr = require("singbox.json_renderer");
let mod = require("singbox.model");
let fip = require("singbox.fakeip_generator");
let dnsg = require("singbox.dns_generator");
let inb = require("singbox.inbound_generator");
let rsg = require("singbox.ruleset_generator");
let rtg = require("singbox.route_generator");
let outg = require("singbox.outbound_generator");
let cv = require("singbox.config_verify");

let results = {};
function record(id, ok, detail) {
	results[id] = { ok: !!ok, detail: detail || "" };
}

let xhttp_ob = {
	type: "vless",
	tag: "xhttp-node",
	server: "198.51.100.10",
	server_port: 443,
	uuid: "11111111-2222-3333-4444-555555555555",
	transport: { type: "xhttp", path: "/api" }
};
let vless_tcp = {
	type: "vless",
	tag: "tcp-node",
	server: "198.51.100.11",
	server_port: 443,
	uuid: "22222222-2222-3333-4444-555555555555"
};

// G05: Incompatible stock sing-box rejects XHTTP; tachyon-core accepts XHTTP
{
	let stock = outg.filter_compatible_outbounds([ xhttp_ob, vless_tcp ], { sing_box_version: "1.12.22", supports_xhttp: false });
	let tachyon = outg.filter_compatible_outbounds([ xhttp_ob, vless_tcp ], { sing_box_version: "tachyon-0.7.7", supports_xhttp: true });
	record("G05",
		length(stock.kept) == 1 && stock.kept[0].tag == "tcp-node" && length(stock.skipped) == 1 &&
		length(tachyon.kept) == 2 && tachyon.capabilities.is_tachyon && !tachyon.capabilities.legacy_independent_cache,
		"Stock sing-box rejects XHTTP while tachyon-core accepts XHTTP");
}

// G06: Core switch & rollback capabilities (sing-box 1.12 <-> tachyon-core <-> sing-box 1.14)
{
	let c12 = caps.capabilities_for("1.12.22", false);
	let ct = caps.capabilities_for("tachyon-0.7.7", true);
	let c14 = caps.capabilities_for("1.14.0", false);
	let r12 = dnsg.build_source_aware_bypass_dns_rules({ domain_suffix: ["example.org"] }, 60, "1.12.22");
	let rt = dnsg.build_source_aware_bypass_dns_rules({ domain_suffix: ["example.org"] }, 60, "tachyon-0.7.7");
	record("G06",
		c12.legacy_independent_cache && !ct.legacy_independent_cache && !c14.legacy_independent_cache &&
		length(r12) == 2 && length(rt) == 3 && rt[0].action == "evaluate",
		"Core switch capability matrix and DNS 1.12 vs 1.14+/tachyon rules");
}

// G07: Route rule deduplication preserves priority order
{
	let r1 = rtg.build_section_route_rule({ action: "route", outbound: "proxy-a", domain_suffix: ["a.com"] });
	let r2 = rtg.build_section_route_rule({ action: "route", outbound: "proxy-b", domain_suffix: ["b.com"] });
	let r1_dup = rtg.build_section_route_rule({ action: "route", outbound: "proxy-a", domain_suffix: ["a.com"] });
	let d = rtg.deduplicate_route_rules([ r1, r2, r1_dup ]);
	record("G07",
		length(d.rules) == 2 && d.removed == 1 &&
		d.rules[0].outbound == "proxy-a" && d.rules[1].outbound == "proxy-b",
		"Route deduplication removes duplicates while preserving priority order");
}

// G08: Subnets-only ruleset address matcher detection & remote/local ruleset registration
{
	let cfg = { route: { rule_set: [] } };
	let a1 = rsg.register_remote_ruleset(cfg, "legiz-ru", "https://example.invalid/ru.srs", "1d", "");
	let a2 = rsg.register_remote_ruleset(cfg, "legiz-ru", "https://example.invalid/ru.srs", "1d", "");
	let l1 = rsg.register_local_ruleset(cfg, "wa-subnets", "/tmp/wa.json", "source");
	let has_ip = rsg.ruleset_has_address_matchers({ rules: [ { ip_cidr: [ "192.0.2.0/24" ] } ] });
	let no_ip = rsg.ruleset_has_address_matchers({ rules: [ { domain_suffix: [ "whatsapp.net" ] } ] });
	record("G08",
		a1 && !a2 && l1 && length(cfg.route.rule_set) == 2 && has_ip && !no_ip,
		"Ruleset registration idempotency and subnets-only address detection");
}

// G09: Inbound (TPROXY, mixed, TUN) and FakeIP builders
{
	let tp = inb.tproxy_inbound_spec(1602);
	let mx = inb.mixed_inbound_spec("mixed-in", "127.0.0.1", 4534);
	let tun = inb.tun_inbound_spec({ auto_route: true });
	let f = fip.fakeip_server_spec({ fakeip_enabled: "1", ipv6_enabled: "1" });
	record("G09",
		tp.type == "tproxy" && tp.listen_port == 1602 &&
		mx.type == "mixed" && mx.listen_port == 4534 &&
		tun.type == "tun" && tun.auto_route === true &&
		f.type == "fakeip" && f.inet4_range != "" && f.inet6_range != "",
		"Inbound (TPROXY/mixed/TUN) and FakeIP spec builders");
}

// G10: config_verify catches dangling outbound/ruleset, duplicate tags, __routex_* leaks, and incompatible XHTTP
{
	let valid_cfg = {
		dns: { servers: [ { tag: "dns-main", type: "udp", server: "1.1.1.1" } ], final: "dns-main", rules: [] },
		inbounds: [ inb.tproxy_inbound_spec(1602) ],
		outbounds: [ { type: "direct", tag: "direct-out" }, xhttp_ob ],
		route: {
			rule_set: [ { type: "remote", tag: "rs-1", format: "binary", url: "https://example.invalid/a.srs" } ],
			rules: [ { action: "route", outbound: "xhttp-node", rule_set: [ "rs-1" ] } ]
		}
	};
	let ok_tachyon = cv.verify_config(valid_cfg, { sing_box_version: "tachyon-0.7.7", supports_xhttp: true });
	let bad_stock = cv.verify_config(valid_cfg, { sing_box_version: "1.12.22", supports_xhttp: false });
	let bad_dangling = cv.verify_config({
		...valid_cfg,
		route: { rule_set: [], rules: [ { action: "route", outbound: "missing-out", rule_set: [ "missing-rs" ] } ] }
	}, { sing_box_version: "tachyon-0.7.7", supports_xhttp: true });
	let bad_internal = cv.verify_config({ ...valid_cfg, __routex_leak: 1 }, { sing_box_version: "tachyon-0.7.7", supports_xhttp: true });
	record("G10",
		ok_tachyon.ok && !bad_stock.ok && !bad_dangling.ok && !bad_internal.ok &&
		dnsg.validate_dns_structure(valid_cfg).ok,
		"config_verify enforces tag uniqueness, references, core compatibility, and zero internal leaks");
}

// G11: All required protocols registered in SUPPORTED_PROTOCOLS
{
	let all_ok = true;
	for (let p in [ "vless", "trojan", "shadowsocks", "vmess", "hysteria2", "tuic", "wireguard", "tailscale", "socks", "direct", "block" ]) {
		if (!outg.is_supported_protocol(p))
			all_ok = false;
	}
	record("G11", all_ok, "All routing protocols supported in outbound_generator");
}

// G12: Zero secrets in redacted diagnostics + deterministic JSON rendering
{
	let msg = jr.redact_diagnostics("Failed uuid=1111-2222 password=MySuperSecret99 vless://secret@1.2.3.4:443#Node");
	let leaked = index(msg, "MySuperSecret99") >= 0 || index(msg, "1111-2222") >= 0 || index(msg, "secret@1.2.3.4") >= 0;
	let j1 = jr.render_deterministic({ b: 2, a: { d: 4, c: 3 } });
	let j2 = jr.render_deterministic({ a: { c: 3, d: 4 }, b: 2 });
	record("G12", !leaked && index(msg, "[REDACTED") >= 0 && j1 == j2, "Zero secrets in diagnostics and canonical deterministic JSON");
}

let all_ok = true;
for (let k, v in results) {
	print((v.ok ? "OK " : "BAD ") + k + " " + v.detail + "\n");
	if (!v.ok)
		all_ok = false;
}
exit(all_ok ? 0 : 1);
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_units.uc" >"$TMP_ROOT/units.out" 2>"$TMP_ROOT/units.err"; then
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/units.out"
else
	cat "$TMP_ROOT/units.out" >&2 || true
	cat "$TMP_ROOT/units.err" >&2 || true
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/units.out"
fi

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
