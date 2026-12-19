#!/bin/sh
# shellcheck shell=dash
#
# Unit & schema verification tests for Forkop UCI 2.0.0 -> RouteX UCI 1.0.6 migration.
# Intended to run under real OpenWrt ucode (with ucode-mod-uci) inside OpenWrt VM/container.

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode not found; run this script inside OpenWrt" >&2
	exit 1
fi

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/routex-forkop-unit.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[*] Checking ucode syntax of forkop_migration.uc..."
ucode -c -o /dev/null "$LIB_DIR/config/forkop_migration.uc"
ucode -c -o /dev/null "$REPO_ROOT/routex/files/usr/bin/routex"
echo "[PASS] ucode -c passed for forkop_migration.uc and /usr/bin/routex"

echo "[*] Running comprehensive Forkop UCI 2.0.0 conversion, version rejection, and validator/generator checks..."
cat >"$TMP_DIR/run_tests.uc" <<'EOF'
let fs = require("fs");
let fm = require("config.forkop_migration");

function assert(cond, msg) {
	if (!cond) {
		warn("[FAIL] " + msg + "\n");
		exit(1);
	}
}

let tmp = getenv("TEST_TMP_DIR");

// 1. Version gating: 1.x versions rejected with actionable next step
for (let v1 in [ "1.0.2", "1.0.5", "1.2.0" ]) {
	let r_en = fm.convert_model({ sections: [ { ".name": "settings", ".type": "settings", config_version: v1 } ] }, { lang: "en" });
	assert(!r_en.ok && r_en.code == "unsupported_version_1x", "Expected unsupported_version_1x for " + v1);
	assert(index(r_en.action, "2.0.0") >= 0, "Expected actionable upgrade hint to 2.0.0 (en) for " + v1);

	let r_ru = fm.convert_model({ sections: [ { ".name": "settings", ".type": "settings", config_version: v1 } ] }, { lang: "ru" });
	assert(!r_ru.ok && r_ru.code == "unsupported_version_1x", "Expected unsupported_version_1x (ru) for " + v1);
	assert(index(r_ru.action, "2.0.0") >= 0, "Expected actionable upgrade hint to 2.0.0 (ru) for " + v1);
}
print("[PASS] 1.x versions rejected with clear RU/EN actionable message\n");

// 2. Unknown / missing / invalid / newer versions rejected with actionable messages
let r_no_sec = fm.convert_model({ sections: [] }, { lang: "en" });
assert(!r_no_sec.ok && r_no_sec.code == "missing_settings" && r_no_sec.action != "", "Missing settings check failed");

let r_missing = fm.convert_model({ sections: [ { ".name": "settings", ".type": "settings" } ] }, { lang: "en" });
assert(!r_missing.ok && r_missing.code == "missing_version" && r_missing.action != "", "Missing version check failed");

let r_invalid = fm.convert_model({ sections: [ { ".name": "settings", ".type": "settings", config_version: "beta" } ] }, { lang: "en" });
assert(!r_invalid.ok && r_invalid.code == "invalid_version" && r_invalid.action != "", "Invalid version check failed");

let r_newer = fm.convert_model({ sections: [ { ".name": "settings", ".type": "settings", config_version: "2.1.0" } ] }, { lang: "en" });
assert(!r_newer.ok && r_newer.code == "newer_version" && r_newer.action != "", "Newer version check failed");

let r_old0 = fm.convert_model({ sections: [ { ".name": "settings", ".type": "settings", config_version: "0.9.5" } ] }, { lang: "en" });
assert(!r_old0.ok && r_old0.code == "unknown_version" && r_old0.action != "", "Unknown 0.x version check failed");
print("[PASS] Missing, invalid, newer, and unknown versions rejected with actionable guidance\n");

// 3. Full Forkop 2.0.0 config exercising all 12 UCI section types
let full_uci = `config settings 'settings'
	option config_version '2.0.0'
	list dns_server 'https://dns.google/dns-query'
	list dns_server 'https://1.1.1.1/dns-query'
	list dns_server 'quic://dns.adguard-dns.com'
	list bootstrap_dns_server '77.88.8.8'
	list bootstrap_dns_server 'udp://1.1.1.1:5353'
	option dns_rewrite_ttl '120'
	option dns_strategy 'ipv4_only'
	option dns_detour_enabled '1'
	option dns_detour_section 'main_proxy'
	option dns_timeout '15s'
	option unmatched_dns_mode 'router'
	option static_hosts_text '192.168.1.50 nas.lan'
	list source_network_interfaces 'br-lan'
	option routing_excluded_ips '@system 192.168.1.99 10.0.5.0/24'
	option disable_quic '1'
	option bittorrent_direct '1'
	option enable_yacd '1'
	option enable_yacd_wan_access '1'
	option yacd_secret_key 'CTRL_CLASH_SECRET_7742'
	option list_update_enabled '1'
	option update_interval '12h'
	option latency_test_url 'https://www.gstatic.com/generate_204'
	option download_lists_via_proxy '1'
	option download_lists_via_proxy_section 'main_proxy'
	option config_path '/etc/sing-box/config.json'
	option cache_path '/tmp/sing-box/cache.db'
	option log_level 'info'

config section 'main_proxy'
	option label 'Main Proxy'
	option enabled '1'
	option action 'connection'
	list community_lists 'ru_blocked_geo'
	list community_lists 'ru_blocked_all'
	list community_lists 'x'
	list community_lists 'youtube'
	list rule_set 'https://example.com/custom.srs'
	list rule_set '/etc/forkop/plain.lst'
	option destinations 'example.com
full:exact.example.org
keyword:stream
regex:^cdn\\.example\\.net$
203.0.113.0/24 # doc net'
	list ports '443'
	list ports '8000-8080'
	list fully_routed_ips '@system'
	list fully_routed_ips '192.168.1.20'
	list outbound_jsons '{"type":"socks","tag":"Local SOCKS","server":"127.0.0.1","server_port":1080,"version":"5"}'

config connection_link 'lnk1'
	option section 'main_proxy'
	option uri 'vless://CTRL_VLESS_UUID_6601@203.0.113.10:443?security=reality&sni=www.microsoft.com&pbk=SSw7I859PPdN4DQ7fxV9fobXM61Ms3mqZRlIY1aJvHQ&sid=5a&fp=chrome#OldName'
	option name 'DE Node 1'
	option order '0'

config connection_link 'lnk2'
	option section 'main_proxy'
	option uri 'http://CTRL_PROXY_USER_1128:CTRL_PROXY_PASS_2239@198.51.100.10:8080#CorpHTTP'
	option name 'Corp HTTP'
	option order '1'

config connection_link 'lnk3'
	option section 'main_proxy'
	option uri 'tuic://u:p@198.51.100.20:443#UnsupportedTUIC'
	option name 'TUIC Node'
	option order '2'

config subscription_url 'sub_fk_1'
	option section 'main_proxy'
	option tag 'Provider A'
	option url 'https://sub.example.com/feed/CTRL_SUB_TOKEN_5519?key=CTRL_SUB_QUERY_6610'
	option subscription_update_enabled '1'
	option subscription_update_interval '6h'
	list header 'User-Agent: CustomUA/2.0'
	list header 'x-hwid: HWID-12345'
	list header 'x-device-os: iOS'
	list header 'X-Custom-Header: ignored'
	option override_prefix 'ProvA '
	option override_suffix ' EU'
	list exclude_types 'vmess'
	list exclude_types 'mieru'

config section_interface 'if_wg'
	option section 'main_proxy'
	option name 'wg0'
	option display_name 'Home WG'
	option domain_resolver_enabled '1'
	list domain_resolver_dns_server 'tls://1.1.1.1'
	option domain_resolver_dns_detour_enabled '1'
	option domain_resolver_dns_detour_section 'main_proxy'

config urltest 'ut_fast'
	option section 'main_proxy'
	option name 'Fastest EU'
	option check_interval '5m'
	option tolerance '80'
	option testing_url 'https://www.gstatic.com/generate_204'
	option idle_timeout '20m'
	option interrupt_exist_connections '0'
	option server_filter_mode 'all'
	option exclude_regex '(?i)backup'
	list exclude_types 'socks'

config fallback_group 'fb_main'
	option section 'main_proxy'
	option name 'Primary Fallback'
	option health_check_url 'https://www.gstatic.com/generate_204'
	option health_check_interval '3m'
	option health_check_timeout '4s'
	option interrupt_exist_connections '1'

config fallback_level 'fb_lvl_1'
	option group 'fb_main'
	option name 'Primary'
	option order '0'
	option server_filter_mode 'include'
	list include_outbounds 'DE Node 1'
	list include_groups 'Fastest EU'

config fallback_level 'fb_lvl_2'
	option group 'fb_main'
	option name 'Direct Fallback'
	option order '1'
	option server_filter_mode 'direct'

config section 'warp_only'
	option label 'WARP Only'
	option enabled '1'
	option action 'connection'
	option destinations 'blocked.example.test'

config tunnel 'tun_warp'
	option section 'warp_only'
	option kind 'warp'
	option name 'CF WARP'
	option order '0'
	option warp_address '162.159.192.1'
	option warp_port '2408'

config section 'dns_custom'
	option label 'Custom DNS'
	option enabled '1'
	option action 'dns'
	list dns_server 'tls://dns.quad9.net'
	option destinations 'internal.example.org'

config section 'bypass_ru'
	option label 'RU Direct'
	option enabled '1'
	option action 'bypass'
	list community_lists 'ru_only'

config server 'srv_vless'
	option label 'VLESS Reality'
	option enabled '1'
	option protocol 'vless'
	option listen '::'
	option listen_port '8443'
	option public_host 'vpn.example.com'
	option routing_mode 'rules'
	option security 'reality'
	option tls_server_name 'www.microsoft.com'
	option reality_handshake_server 'www.microsoft.com'
	option reality_handshake_server_port '443'
	option reality_private_key 'CTRL_REALITY_PRIVKEY_3364'
	option reality_public_key 'SSw7I859PPdN4DQ7fxV9fobXM61Ms3mqZRlIY1aJvHQ'
	list reality_short_id '5a'
	option open_firewall '1'

config server_client 'cli_vless_1'
	option server 'srv_vless'
	option name 'phone'
	option uuid '8d2c5f3a-1b4e-4c6d-8e9f-0a1b2c3d4e5f'
	option flow 'xtls-rprx-vision'

config server 'srv_mixed'
	option label 'LAN Mixed'
	option enabled '1'
	option protocol 'mixed'
	option listen '::'
	option listen_port '1088'
	option routing_mode 'section'
	option routing_section 'main_proxy'
	option mixed_auth_enabled '1'

config server_client 'cli_mixed_1'
	option server 'srv_mixed'
	option name 'lanuser'
	option password 'CTRL_MIXED_PASS_9981'

config server 'srv_trojan_multi'
	option label 'Multi Trojan'
	option enabled '1'
	option protocol 'trojan'
	option listen '::'
	option listen_port '9443'
	option routing_mode 'rules'
	option security 'tls'
	option tls_certificate_source 'self_signed'
	option tls_self_signed_certificate '-----BEGIN CERTIFICATE-----
MIIBTEST
-----END CERTIFICATE-----'
	option tls_self_signed_key '-----BEGIN PRIVATE KEY-----
CTRL_PEM_PRIVKEY_4412
-----END PRIVATE KEY-----'

config server_client 'cli_tr_1'
	option server 'srv_trojan_multi'
	option name 'u1'
	option password 'p1'

config server_client 'cli_tr_2'
	option server 'srv_trojan_multi'
	option name 'u2'
	option password 'p2'

config server 'srv_ts'
	option label 'TS Node'
	option enabled '0'
	option protocol 'tailscale'
	option routing_mode 'rules'
	option tailscale_hostname 'my-router'
	option tailscale_auth_key 'CTRL_TS_AUTHKEY_7721'

config server 'srv_wg_unsupported'
	option label 'WG Server'
	option enabled '1'
	option protocol 'wireguard'
	option listen_port '51820'
`;

let fk_path = tmp + "/forkop.conf";
assert(fs.writefile(fk_path, full_uci), "Failed to write test forkop.conf");

let loaded = fm.read_forkop_file(fk_path);
assert(loaded.error == null, "read_forkop_file failed: " + (loaded.error || ""));

let res = fm.convert_model(loaded.model, { lang: "en" });
assert(res.ok, "convert_model failed: " + (res.message || ""));
assert(res.source_version == "2.0.0" && res.target_version == "1.0.6", "Version mismatch");

let st = res.model.settings;
assert(st.config_version == "1.0.6", "config_version must be 1.0.6");
assert(st.dns_type == "doh", "Expected doh dns_type, got " + st.dns_type);
assert(length(st.dns_server) == 2 && st.dns_server[0] == "https://dns.google/dns-query", "Expected 2 DoH servers");
assert(st.bootstrap_dns_server[0] == "77.88.8.8" && st.bootstrap_dns_server[1] == "1.1.1.1:5353", "Bootstrap DNS mismatch");
assert(st.dont_touch_dhcp == "1", "unmatched_dns_mode=router must map to dont_touch_dhcp=1");
assert(st.exclude_bittorrent == "1", "bittorrent_direct must map to exclude_bittorrent");
assert(st.dns_detour_enabled == "1" && st.dns_detour_section == "main_proxy", "dns_detour_section must be sanitized to main_proxy");
assert(st.alice_mode_enabled == "1" && st.alice_list_mode == "deny" && length(st.alice_ips) == 2, "routing_excluded_ips must map to Alice Mode deny");
assert(st.router_origin_enabled == "1" && st.router_origin_section == "main_proxy", "@system must map to router_origin_section");
assert(st.clash_api_lan_enabled == "1" && st.clash_api_secret == "CTRL_CLASH_SECRET_7742", "YACD secret must map to clash_api_*");

// Check sections
let sec_by_name = {};
for (let s in res.model.section) sec_by_name[s[".name"]] = s;
let main_sec = sec_by_name.main_proxy;
assert(main_sec != null && main_sec.enabled == "1", "main_proxy section missing or disabled");
assert("geoblock" in main_sec.community_lists && "twitter" in main_sec.community_lists && "youtube" in main_sec.community_lists, "Community list direct mapping failed");
assert("https://github.com/ushan0v/forkop-lists/releases/latest/download/ru-blocked-all.srs" in main_sec.rule_set_with_subnets, "Forkop-only ru_blocked_all must map to rule_set_with_subnets URL");
assert("/etc/forkop/plain.lst" in main_sec.domain_ip_lists, "Local .lst must move to domain_ip_lists");
assert(index(main_sec.domain, "full:exact.example.org") >= 0 && index(main_sec.domain, "keyword:stream") >= 0, "Destinations domain split failed");
assert("203.0.113.0/24" in main_sec.ip_cidr, "Destinations IP split failed");
assert(length(main_sec.selector_proxy_links) == 1 && index(main_sec.selector_proxy_links[0], "#DE%20Node%201") >= 0, "connection_link fragment preservation failed");
assert(length(main_sec.outbound_jsons) == 2, "Expected 2 outbound_jsons (original SOCKS + converted HTTP link)");
assert(length(main_sec.subscription_refs) == 1 && substr(main_sec.subscription_refs[0], 0, 6) == "sub_1:", "Expected catalog subscription ref with filter");
assert(length(main_sec.tunnel_refs) == 1 && main_sec.tunnel_refs[0] == "tun_1", "Expected catalog tunnel ref");

// Check auto-disabled warp_only section
assert(sec_by_name.warp_only != null && sec_by_name.warp_only.enabled == "0", "warp_only section with only unsupported tunnel must be disabled");

// Check DNS section
assert(sec_by_name.dns_custom.dns_type == "dot" && sec_by_name.dns_custom.dns_server == "dns.quad9.net", "DNS section conversion failed");

// Check bypass_ru Forkop-only list (no subnets)
assert("https://github.com/ushan0v/forkop-lists/releases/latest/download/ru-only.srs" in sec_by_name.bypass_ru.rule_set, "ru_only must map to rule_set URL");

// Check catalog subscription & filter & tunnel
let cat_sub = res.model.catalog_subscription[0];
assert(cat_sub.auto_user_agent == "0" && cat_sub.user_agent == "CustomUA/2.0", "Header User-Agent failed");
assert(cat_sub.auto_hwid == "0" && cat_sub.hwid == "HWID-12345", "Header x-hwid failed");
assert(cat_sub.custom_device_headers == "1" && cat_sub.device_os == "iOS", "Header x-device-os failed");
assert(cat_sub.prefix_nodes == "1" && cat_sub.node_prefix == "ProvA", "override_prefix failed");
assert(length(res.model.subscription_filter) == 1 && "vmess" in res.model.subscription_filter[0].exclude_protocols, "Subscription exclude_types filter failed");
let cat_tun = res.model.catalog_tunnel[0];
assert(cat_tun.name == "wg0" && cat_tun.label == "Home WG" && cat_tun.domain_resolver_dns_type == "dot" && cat_tun.domain_resolver_dns_server == "1.1.1.1", "Interface tunnel conversion failed");

// Check URLTest & Priority Group
assert(length(res.model.urltest) == 1 && res.model.urltest[0][".name"] == "ut_fast" && res.model.urltest[0].interrupt_exist_connections == "0", "URLTest conversion failed");
assert(res.model.urltest[0].filter_mode == "exclude" && "socks" in res.model.urltest[0].exclude_protocols, "URLTest exclude_types failed");
assert(length(res.model.priority_group) == 1 && res.model.priority_group[0][".name"] == "fb_main" && res.model.priority_group[0].implementation == "watchdog", "Fallback group conversion failed");
assert(length(res.model.priority_level) == 2 && res.model.priority_level[1].direct == "1", "Fallback direct level conversion failed");

// Check Servers
let srv_by_name = {};
for (let s in res.model.server) srv_by_name[s[".name"]] = s;
assert(srv_by_name.srv_vless.protocol == "vless" && srv_by_name.srv_vless.server_uuid == "8d2c5f3a-1b4e-4c6d-8e9f-0a1b2c3d4e5f" && srv_by_name.srv_vless.vless_flow == "xtls-rprx-vision", "Single-client VLESS conversion failed");
assert(srv_by_name.srv_mixed.protocol == "json_inbound" && srv_by_name.srv_mixed.routing_section == "main_proxy", "Mixed server conversion failed");
assert(srv_by_name.srv_trojan_multi.protocol == "json_inbound" && index(srv_by_name.srv_trojan_multi.inbound_json, "p2") >= 0, "Multi-client Trojan conversion failed");
assert(srv_by_name.srv_ts.protocol == "tailscale", "Tailscale server conversion failed");
assert(srv_by_name.srv_wg_unsupported == null, "Unsupported WireGuard server must be skipped");
assert(length(res.side_effects) == 2, "Expected 2 side effects (inline cert + tailscale state)");
assert(length(res.warnings) > 0 && length(res.unsupported) >= 3, "Expected warnings and unsupported items");

// 4. Write rendered UCI back to disk and re-parse with libuci to guarantee syntactically valid UCI!
let out_uci_path = tmp + "/routex.uci";
assert(fs.writefile(out_uci_path, res.uci_text), "Failed to write rendered UCI");
let reparsed = fm.read_forkop_file(out_uci_path);
assert(reparsed.error == null, "Rendered RouteX UCI failed libuci parse: " + (reparsed.error || ""));

// 5. Write JSON fixture for RouteX validator.uc & singbox/generator.uc
let fixture_path = tmp + "/routex-fixture.json";
assert(fs.writefile(fixture_path, sprintf("%J\n", res.model)), "Failed to write fixture JSON");

// 6. Verify preview report & JSON report redact ALL control secrets while applied UCI retains them
let control_secrets = [
	"CTRL_CLASH_SECRET_7742",
	"CTRL_VLESS_UUID_6601",
	"CTRL_PROXY_USER_1128",
	"CTRL_PROXY_PASS_2239",
	"CTRL_SUB_TOKEN_5519",
	"CTRL_SUB_QUERY_6610",
	"CTRL_REALITY_PRIVKEY_3364",
	"CTRL_MIXED_PASS_9981",
	"CTRL_PEM_PRIVKEY_4412",
	"CTRL_TS_AUTHKEY_7721",
	"HWID-12345",
	"8d2c5f3a-1b4e-4c6d-8e9f-0a1b2c3d4e5f"
];
// Applied UCI must retain all UCI secrets (PEM key lives in side_effects cert/key file)
for (let sec_val in [
	"CTRL_CLASH_SECRET_7742",
	"CTRL_VLESS_UUID_6601",
	"CTRL_PROXY_USER_1128",
	"CTRL_PROXY_PASS_2239",
	"CTRL_SUB_TOKEN_5519",
	"CTRL_SUB_QUERY_6610",
	"CTRL_REALITY_PRIVKEY_3364",
	"CTRL_MIXED_PASS_9981",
	"CTRL_TS_AUTHKEY_7721"
]) {
	assert(index(res.uci_text, sec_val) >= 0, "Applied UCI lost required secret: " + sec_val);
}

let report_ru = fm.format_report(res, "ru", true);
assert(index(report_ru, "Предпросмотр миграции") >= 0 && index(report_ru, "config settings 'settings'") >= 0, "RU preview formatting check failed");
assert(index(report_ru, "<REDACTED>") >= 0, "RU preview must include <REDACTED> placeholders");

let safe_json = sprintf("%J", fm.sanitize_report_result(res));
for (let secret in control_secrets) {
	assert(index(report_ru, secret) < 0, "Secret leaked in format_report(ru): " + secret);
	assert(index(res.redacted_uci_text, secret) < 0, "Secret leaked in redacted_uci_text: " + secret);
	assert(index(safe_json, secret) < 0, "Secret leaked in sanitize_report_result JSON: " + secret);
}

print("[PASS] Comprehensive Forkop 2.0.0 -> RouteX 1.0.6 model, UCI conversion & secret redaction verified\n");
EOF

TEST_TMP_DIR="$TMP_DIR" ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$TMP_DIR/run_tests.uc"

echo "[*] Validating migrated RouteX fixture with RouteX config/validator.uc..."
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$LIB_DIR/config/validator.uc" validate-runtime-fixture "$TMP_DIR/routex-fixture.json" '{}'
echo "[PASS] RouteX validator.uc accepted the migrated configuration"

echo "[*] Generating sing-box config from migrated RouteX fixture (offline/check-only)..."
# Remove subscription ref & local plain list file reference for offline generator fixture check (no network fetch)
cat >"$TMP_DIR/prep_gen_fixture.uc" <<'EOF'
let fs = require("fs");
let data = json(fs.readfile(getenv("TEST_TMP_DIR") + "/routex-fixture.json"));
for (let s in data.section) {
	delete s.subscription_refs;
	delete s.domain_ip_lists;
}
fs.writefile(getenv("TEST_TMP_DIR") + "/routex-gen-fixture.json", sprintf("%J\n", data));
EOF
TEST_TMP_DIR="$TMP_DIR" ucode "$TMP_DIR/prep_gen_fixture.uc"
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_DIR/routex-gen-fixture.json" \
	"$TMP_DIR/sing-box.json" \
	"192.168.1.1" "0" "0" "" "1.14.4-r1" "check-only"
test -s "$TMP_DIR/sing-box.json"
echo "[PASS] RouteX singbox/generator.uc generated sing-box 1.14 config from migrated UCI"

echo "[*] Checking empty migrated configuration in validation-only mode..."
cat >"$TMP_DIR/empty-routex-fixture.json" <<'EOF'
{"settings":{"config_version":"1.0.6"},"section":[],"server":[]}
EOF
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config-fixture \
	"$TMP_DIR/empty-routex-fixture.json" \
	"$TMP_DIR/empty-sing-box.json" \
	"192.168.1.1" "0" "0" "" "1.14.4-r1" "check-only"
test -s "$TMP_DIR/empty-sing-box.json"
echo "[PASS] Empty migration fixture generates a minimal validation config"

echo "[*] Testing standalone CLI preview / convert / JSON report secret redaction..."
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$LIB_DIR/config/forkop_migration.uc" preview "$TMP_DIR/forkop.conf" --lang ru >"$TMP_DIR/preview.txt" 2>"$TMP_DIR/preview.err"
grep -q "Предпросмотр миграции" "$TMP_DIR/preview.txt"
grep -q "config settings 'settings'" "$TMP_DIR/preview.txt"
grep -q "<REDACTED>" "$TMP_DIR/preview.txt"

ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$LIB_DIR/config/forkop_migration.uc" convert "$TMP_DIR/forkop.conf" \
	--output "$TMP_DIR/applied.uci" \
	--model-out "$TMP_DIR/applied-model.json" \
	--report-json "$TMP_DIR/report.json" \
	--staging-root "$TMP_DIR/staged" \
	--json --lang ru >"$TMP_DIR/convert.json" 2>"$TMP_DIR/convert.err"

for secret in \
	CTRL_CLASH_SECRET_7742 \
	CTRL_VLESS_UUID_6601 \
	CTRL_PROXY_USER_1128 \
	CTRL_PROXY_PASS_2239 \
	CTRL_SUB_TOKEN_5519 \
	CTRL_SUB_QUERY_6610 \
	CTRL_REALITY_PRIVKEY_3364 \
	CTRL_MIXED_PASS_9981 \
	CTRL_TS_AUTHKEY_7721; do
	grep -q "$secret" "$TMP_DIR/applied.uci" || { echo "[FAIL] Applied UCI missing secret $secret" >&2; exit 1; }
done
grep -q "CTRL_PEM_PRIVKEY_4412" "$TMP_DIR/staged/etc/routex/server-certs/srv_trojan_multi.key" || { echo "[FAIL] Staged PEM key missing secret" >&2; exit 1; }

for secret in \
	CTRL_CLASH_SECRET_7742 \
	CTRL_VLESS_UUID_6601 \
	CTRL_PROXY_USER_1128 \
	CTRL_PROXY_PASS_2239 \
	CTRL_SUB_TOKEN_5519 \
	CTRL_SUB_QUERY_6610 \
	CTRL_REALITY_PRIVKEY_3364 \
	CTRL_MIXED_PASS_9981 \
	CTRL_PEM_PRIVKEY_4412 \
	CTRL_TS_AUTHKEY_7721; do
	for outf in "$TMP_DIR/preview.txt" "$TMP_DIR/preview.err" "$TMP_DIR/convert.json" "$TMP_DIR/convert.err" "$TMP_DIR/report.json"; do
		if grep -q "$secret" "$outf"; then
			echo "[FAIL] Secret $secret leaked into $outf" >&2
			exit 1
		fi
	done
done
echo "[PASS] CLI preview, convert, --json, --report-json and stderr leaked 0 control secrets"

cat >"$TMP_DIR/forkop-105.conf" <<'EOF'
config settings 'settings'
	option config_version '1.0.5'
EOF
if ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$LIB_DIR/config/forkop_migration.uc" preview "$TMP_DIR/forkop-105.conf" --lang ru >"$TMP_DIR/err105.txt" 2>&1; then
	echo "[FAIL] CLI preview unexpectedly succeeded on 1.0.5 config" >&2
	exit 1
fi
grep -q "unsupported_version_1x" "$TMP_DIR/err105.txt"
grep -q "2.0.0" "$TMP_DIR/err105.txt"
echo "[PASS] Standalone CLI preview and 1.x rejection verified"
