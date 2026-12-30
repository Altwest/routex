#!/bin/sh
# shellcheck shell=dash
# Regression tests for modular subscription/parser.uc split (Task 14).
# Covers all required protocols, transports, negative cases, deduplication,
# determinism, secret redaction, and CLI/module API compatibility.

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

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-parser-mod.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

# ---------------------------------------------------------------------------
# 0. Compile all parser*.uc modules & verify acyclic DAG
# ---------------------------------------------------------------------------
compile_ok=1
for mod in \
	parser_result.uc \
	parser_base64.uc \
	parser_validate.uc \
	parser_normalize.uc \
	parser_vless.uc \
	parser_trojan.uc \
	parser_ss.uc \
	parser_hysteria.uc \
	parser_wireguard.uc \
	parser_uri.uc \
	parser.uc; do
	if ! "$UCODE_BIN" -c -o /dev/null "$LIB_DIR/subscription/$mod" 2>"$TMP_ROOT/compile.err"; then
		cat "$TMP_ROOT/compile.err" >&2
		compile_ok=0
	fi
done
if [ "$compile_ok" -eq 1 ]; then
	pass "0a. All 11 subscription/parser*.uc modules compile cleanly with ucode -c"
else
	fail "0a. Parser module compilation failed"
fi

cat >"$TMP_ROOT/t0_dag.uc" <<'EOF'
let pres = require("subscription.parser_result");
let pb64 = require("subscription.parser_base64");
let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");
let pvless = require("subscription.parser_vless");
let ptrojan = require("subscription.parser_trojan");
let pss = require("subscription.parser_ss");
let phy = require("subscription.parser_hysteria");
let pwg = require("subscription.parser_wireguard");
let puri = require("subscription.parser_uri");
let parser = require("subscription.parser");

if (type(pres.redact_uri_secret) != "function" ||
	type(pb64.base64_decode) != "function" ||
	type(pval.outbound_validation_reason) != "function" ||
	type(pnorm.deduplicate_outbounds) != "function" ||
	type(pvless.parse_vless) != "function" ||
	type(ptrojan.parse_trojan) != "function" ||
	type(pss.parse_shadowsocks) != "function" ||
	type(phy.parse_hysteria2) != "function" ||
	type(phy.parse_tuic) != "function" ||
	type(pwg.parse_wireguard) != "function" ||
	type(puri.parse_subscription_text) != "function" ||
	type(parser.normalize_content_validated) != "function") {
	exit(2);
}
print("DAG_OK\n");
EOF
if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t0_dag.uc" | grep -q '^DAG_OK$'; then
	pass "0b. Acyclic parser module DAG loads cleanly with all required exports"
else
	fail "0b. Acyclic parser module DAG load failed"
fi

# ---------------------------------------------------------------------------
# Run all protocol, transport, negative, dedup, determinism & secret tests
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/t_parser_cases.uc" <<'EOF'
let pb64 = require("subscription.parser_base64");
let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");
let puri = require("subscription.parser_uri");
let pres = require("subscription.parser_result");

let results = {};
function record(id, ok, detail) {
	results[id] = { ok: !!ok, detail: detail || "" };
}

let PBK = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG";

let uri_vless_reality = "vless://11111111-2222-3333-4444-555555555555@198.51.100.10:2053?encryption=none&security=reality&sni=example.com&fp=chrome&pbk=" + PBK + "&sid=a1b2&flow=xtls-rprx-vision&type=tcp#VLESS%20IPv4";
let uri_vless_xhttp = "vless://22222222-2222-3333-4444-555555555555@[2001:db8::1]:8443?security=tls&sni=x.example.com&type=xhttp&mode=stream-up&path=%2Fapi%2Fv1&host=cdn.example.com#VLESS%20IPv6%20XHTTP";
let uri_vless_grpc = "vless://33333333-2222-3333-4444-555555555555@grpc.example.com:443?security=tls&sni=grpc.example.com&type=grpc&serviceName=mygrpc#VLESS%20gRPC";
let uri_trojan_ws = "trojan://SuperSecretTrojanPass@ws.example.com:443?security=tls&sni=ws.example.com&type=ws&path=%2Fws%3Fed%3D2048&host=ws.example.com#Trojan%20WS%20%F0%9F%87%A9%F0%9F%87%AA";
let uri_ss_sip002 = "ss://" + b64enc("aes-256-gcm:SecretSSPass") + "@198.51.100.20:8388#SS%20Node";
let uri_hy2 = "hysteria2://SecretHy2Pass@hy2.example.com:443?sni=hy2.example.com&mport=20000-20010,30000&upmbps=50&downmbps=100&obfs=salamander&obfs-password=ObfsSecret#Hy2%20Node";
let uri_tuic = "tuic://44444444-2222-3333-4444-555555555555:TuicSecretPass@tuic.example.com:443?sni=tuic.example.com&alpn=h3&congestion_control=bbr&udp_relay_mode=native&zero_rtt_handshake=1#TUIC%20Node";
let uri_wg = "wireguard://PrivKeySecret123456789012345678901234567890=@198.51.100.30:51820?publickey=PeerPubKey123456789012345678901234567890123=&address=10.7.0.2/32,fd00::2/128&mtu=1280&reserved=1,2,3&jc=4&jmin=40&jmax=70#AWG%20Node";

// P01: Valid Base64 subscription
{
	let plain = join("\n", [ uri_vless_reality, uri_trojan_ws, uri_ss_sip002 ]);
	let encoded = b64enc(plain);
	let res = puri.parse_subscription_text(encoded);
	record("P01", res.ok && res.format == "base64" && res.count == 3 && res.skipped == 0, "Valid Base64 subscription");
}

// P02: Plain-text URI list
{
	let res = puri.parse_subscription_text(join("\n", [ uri_vless_reality, uri_ss_sip002 ]));
	record("P02", res.ok && res.format == "uri-list" && res.count == 2, "Plain-text URI subscription");
}

// P03: Mixed subscription with blank lines & comments
{
	let mixed = "\n  # Leading comment\n\n" + uri_vless_reality + "\r\n# Middle comment\n" + uri_trojan_ws + "\n   \n";
	let res = puri.parse_subscription_text(mixed);
	record("P03", res.ok && res.count == 2 && res.skipped == 0, "Mixed subscription with blank lines and comments");
}

// P04: Broken Base64 rejected cleanly
{
	let dec1 = pb64.base64_decode("!!!not_base64!!!");
	let dec2 = pb64.base64_decode("abcde"); // length % 4 == 1
	let res = puri.parse_subscription_text("!!!not_base64!!!");
	record("P04", dec1 == null && dec2 == null && !res.ok && res.count == 0, "Broken Base64 rejected cleanly");
}

// P05: Unknown protocol & incomplete URI do not break valid lines; per-line error reported
{
	let text = join("\n", [
		uri_vless_reality,
		"unknownproto://secretuser@bad.example.com:443#BadProto",
		"vless://only-uuid-no-host",
		uri_ss_sip002
	]);
	let res = puri.parse_subscription_text(text);
	record("P05",
		res.ok && res.count == 2 && res.skipped == 2 && length(res.errors) == 2 &&
		res.errors[0].line == 2 && res.errors[0].reason == "unsupported_protocol" &&
		res.errors[1].line == 3 && res.errors[1].reason == "invalid_uri_fields",
		"Unknown protocol and incomplete URI isolated with per-line diagnostics");
}

// P06: URL-encoded parameters + Unicode & special characters
{
	let res = puri.parse_uri(uri_trojan_ws);
	record("P06",
		res.ok && res.outbound.transport.path == "/ws?ed=2048" &&
		index(res.outbound.tag, "Trojan WS ") == 0,
		"URL-encoded parameters and Unicode tags decoded properly");
}

// P07: IPv4, IPv6, domain name, non-standard port
{
	let r4 = puri.parse_uri(uri_vless_reality);
	let r6 = puri.parse_uri(uri_vless_xhttp);
	let rd = puri.parse_uri(uri_vless_grpc);
	record("P07",
		r4.ok && r4.outbound.server == "198.51.100.10" && r4.outbound.server_port == 2053 &&
		r6.ok && r6.outbound.server == "2001:db8::1" && r6.outbound.server_port == 8443 &&
		rd.ok && rd.outbound.server == "grpc.example.com" && rd.outbound.server_port == 443,
		"IPv4, IPv6, domain name, and non-standard port");
}

// P08: TLS / Reality / SNI
{
	let r = puri.parse_uri(uri_vless_reality);
	let ob = r.outbound;
	record("P08",
		r.ok && ob.tls.enabled === true && ob.tls.server_name == "example.com" &&
		ob.tls.reality.enabled === true && ob.tls.reality.public_key == PBK &&
		ob.tls.reality.short_id == "a1b2" && ob.tls.utls.fingerprint == "chrome",
		"TLS, Reality, uTLS, and SNI");
}

// P09: XHTTP transport preserved
{
	let r = puri.parse_uri(uri_vless_xhttp);
	let ob = r.outbound;
	record("P09",
		r.ok && ob.transport.type == "xhttp" && ob.transport.mode == "stream-up" &&
		ob.transport.path == "/api/v1" && ob.transport.host == "cdn.example.com" &&
		length(ob.tls.alpn) == 2 && ob.tls.alpn[0] == "h2",
		"XHTTP transport parameters and ALPN preserved");
}

// P10: gRPC and WebSocket transports preserved
{
	let rg = puri.parse_uri(uri_vless_grpc);
	let rw = puri.parse_uri(uri_trojan_ws);
	record("P10",
		rg.ok && rg.outbound.transport.type == "grpc" && rg.outbound.transport.service_name == "mygrpc" &&
		rw.ok && rw.outbound.transport.type == "ws" && rw.outbound.transport.headers.Host == "ws.example.com",
		"gRPC and WebSocket transports preserved");
}

// P11-P16: All protocols (VLESS, Trojan, SS, Hysteria2, TUIC, WireGuard/AmneziaWG)
{
	let r_vless = puri.parse_uri(uri_vless_reality);
	let r_trojan = puri.parse_uri(uri_trojan_ws);
	let r_ss = puri.parse_uri(uri_ss_sip002);
	let r_hy2 = puri.parse_uri(uri_hy2);
	let r_tuic = puri.parse_uri(uri_tuic);
	let r_wg = puri.parse_uri(uri_wg);
	record("P11", r_vless.ok && r_vless.outbound.type == "vless" && r_vless.outbound.flow == "xtls-rprx-vision", "VLESS protocol");
	record("P12", r_trojan.ok && r_trojan.outbound.type == "trojan" && r_trojan.outbound.password == "SuperSecretTrojanPass", "Trojan protocol");
	record("P13", r_ss.ok && r_ss.outbound.type == "shadowsocks" && r_ss.outbound.method == "aes-256-gcm", "Shadowsocks protocol");
	record("P14",
		r_hy2.ok && r_hy2.outbound.type == "hysteria2" &&
		length(r_hy2.outbound.server_ports) == 2 && r_hy2.outbound.obfs.type == "salamander" &&
		r_hy2.outbound.up_mbps == 50 && r_hy2.outbound.down_mbps == 100,
		"Hysteria2 protocol (mport, obfs, bandwidth)");
	record("P15",
		r_tuic.ok && r_tuic.outbound.type == "tuic" &&
		r_tuic.outbound.congestion_control == "bbr" && r_tuic.outbound.udp_relay_mode == "native" &&
		r_tuic.outbound.zero_rtt_handshake === true,
		"TUIC protocol");
	record("P16",
		r_wg.ok && r_wg.outbound.type == "wireguard" &&
		r_wg.outbound.mtu == 1280 && length(r_wg.outbound.reserved) == 3 &&
		r_wg.outbound.amnezia.jc == 4 && r_wg.outbound.amnezia.jmax == 70,
		"WireGuard / AmneziaWG protocol");
}

// P17: Deduplication keeps different servers with SAME display name, drops true duplicates, preserves order
{
	let s1 = "vless://11111111-1111-1111-1111-111111111111@198.51.100.1:443?security=tls&sni=a.example.com#SameName";
	let s2 = "vless://22222222-2222-2222-2222-222222222222@198.51.100.2:443?security=tls&sni=b.example.com#SameName";
	let s1_dup = "vless://11111111-1111-1111-1111-111111111111@198.51.100.1:443?security=tls&sni=a.example.com#DifferentTagSameServer";
	let res = puri.parse_subscription_text(join("\n", [ s1, s2, s1_dup ]));
	record("P17",
		res.ok && res.count == 2 && res.skipped_reasons.duplicate_server == 1 &&
		res.outbounds[0].server == "198.51.100.1" && res.outbounds[1].server == "198.51.100.2" &&
		res.outbounds[0].tag == "SameName" && res.outbounds[1].tag == "SameName",
		"Deduplication preserves distinct servers with same display name and drops true duplicates");
}

// P18 & P19: Partially broken vs completely invalid subscription
{
	let partial = puri.parse_subscription_text(join("\n", [ "not-a-uri", uri_vless_reality, "trojan://badport@1.2.3.4:99999#Bad" ]));
	let invalid = puri.parse_subscription_text(join("\n", [ "not-a-uri", "foo://bar:123", "trojan://p@1.2.3.4:99999" ]));
	record("P18", partial.ok && partial.count == 1 && partial.skipped == 2, "Partially broken subscription preserves valid entries");
	record("P19", !invalid.ok && invalid.count == 0 && invalid.skipped == 3, "Completely invalid subscription returns ok=false");
}

// P20: Corrupted or excessively long fields rejected
{
	let long_tag = "";
	for (let i = 0; i < 300; i++)
		long_tag += "A";
	let bad_long = puri.parse_uri("vless://11111111-1111-1111-1111-111111111111@198.51.100.1:443?security=tls#" + long_tag);
	let bad_port = puri.parse_uri("trojan://pass@198.51.100.1:70000#BadPort");
	record("P20",
		!bad_long.ok && bad_long.error.reason == "tag_too_long" &&
		!bad_port.ok && bad_port.error.reason == "invalid_uri_fields",
		"Excessively long tag and invalid port rejected");
}

// P21: Determinism (two independent runs produce byte-identical output)
{
	let input = join("\n", [ uri_vless_reality, uri_vless_xhttp, uri_trojan_ws, uri_ss_sip002, uri_hy2, uri_tuic, uri_wg ]);
	let run1 = sprintf("%J", pnorm.canonical_runtime_value(puri.parse_subscription_text(input)));
	let run2 = sprintf("%J", pnorm.canonical_runtime_value(puri.parse_subscription_text(input)));
	record("P21", run1 == run2 && length(run1) > 200, "Deterministic byte-identical parsing output");
}

// P22: Zero secret leakage in errors and redacted URIs
{
	let bad_with_secret = "unknownproto://ULTRA_SECRET_TOKEN_777@host.example.com:443?password=LEAK_ME_NOT#SecretTag";
	let bad_vless_secret = "vless://SECRET_UUID_9999@198.51.100.1:99999?pbk=SHORT#BadPort";
	let res = puri.parse_subscription_text(join("\n", [ bad_with_secret, bad_vless_secret ]));
	let dump = sprintf("%J", res);
	let leaked = (
		index(dump, "ULTRA_SECRET_TOKEN_777") >= 0 ||
		index(dump, "LEAK_ME_NOT") >= 0 ||
		index(dump, "SECRET_UUID_9999") >= 0
	);
	record("P22", !leaked && index(dump, "[REDACTED]") >= 0, "Zero secrets or credentials leaked in parser errors");
}

let all_ok = true;
for (let k, v in results) {
	print((v.ok ? "OK " : "BAD ") + k + " " + v.detail + "\n");
	if (!v.ok)
		all_ok = false;
}
exit(all_ok ? 0 : 1);
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_parser_cases.uc" >"$TMP_ROOT/cases.out" 2>"$TMP_ROOT/cases.err"; then
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/cases.out"
else
	cat "$TMP_ROOT/cases.out" >&2 || true
	cat "$TMP_ROOT/cases.err" >&2 || true
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/cases.out"
fi

# ---------------------------------------------------------------------------
# P23: CLI entrypoint modes of subscription/parser.uc
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/sub_in.txt" <<'EOF'
# Test subscription
vless://11111111-2222-3333-4444-555555555555@198.51.100.10:443?security=tls&sni=example.com&type=xhttp&path=%2Fapi#Node1
trojan://PassWord123@198.51.100.11:443?security=tls&sni=t.example.com&type=ws&path=%2Fws#Node2
tuic://44444444-2222-3333-4444-555555555555:TuicPass@198.51.100.12:443?sni=tuic.example.com#Node3
wireguard://PrivKey123456789012345678901234567890123456=@198.51.100.13:51820?publickey=PubKey1234567890123456789012345678901234567=#Node4
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/subscription/parser.uc" normalize-content-validated "$TMP_ROOT/sub_in.txt" "$TMP_ROOT/sub_out.json" &&
	"$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/subscription/parser.uc" validate-subscription "$TMP_ROOT/sub_out.json" &&
	grep -Eq '"type":[[:space:]]*"xhttp"' "$TMP_ROOT/sub_out.json" &&
	grep -Eq '"type":[[:space:]]*"tuic"' "$TMP_ROOT/sub_out.json" &&
	grep -Eq '"type":[[:space:]]*"wireguard"' "$TMP_ROOT/sub_out.json"; then
	pass "P23a. parser.uc CLI normalize-content-validated & validate-subscription work"
else
	fail "P23a. parser.uc CLI normalize-content-validated failed"
fi

if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/subscription/parser.uc" parse-source-entry-tsv "https://sub.example.invalid/feed" | grep -q '^https://sub\.example\.invalid/feed'; then
	pass "P23b. parser.uc CLI parse-source-entry-tsv works"
else
	fail "P23b. parser.uc CLI parse-source-entry-tsv failed"
fi

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
