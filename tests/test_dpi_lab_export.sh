#!/bin/sh
# Safe Diagnostic Export & Redaction Tests for RouteX Smart DPI Lab
set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
READ_BIN="$REPO_ROOT/routex/files/usr/bin/routex-read"
CONFIG_BIN="$REPO_ROOT/routex/files/usr/bin/routex-config"
SCHEMA_FILE="$REPO_ROOT/docs/schemas/dpi-lab/diagnostics-export.schema.json"

TMP_ROOT="$(mktemp -d /tmp/routex-dpi-export.XXXXXX)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

export ROUTEX_DPI_LAB_RUN_DIR="$TMP_ROOT/run"
export ROUTEX_DPI_LAB_DATA_DIR="$TMP_ROOT/data"
export ROUTEX_LIB="$LIB_DIR"
mkdir -p "$ROUTEX_DPI_LAB_RUN_DIR" "$ROUTEX_DPI_LAB_DATA_DIR"

echo "=== DPI Lab Safe Diagnostic Export & Redaction Tests ==="

# 1. Syntax check & schema validation
ucode -c -o /dev/null "$LIB_DIR/dpi_lab/redact.uc"
ucode -c -o /dev/null "$LIB_DIR/dpi_lab/dispatch.uc"
[ -f "$SCHEMA_FILE" ] || { echo "FAIL: missing $SCHEMA_FILE" >&2; exit 1; }
echo "  [PASS] redact.uc & dispatch.uc syntax OK and schema exists"

# 2. Comprehensive redaction, stability, public-field preservation, and schema_version checks
EXPORT_OUT=$(ucode -L "$LIB_DIR" -e '
let d = require("dpi_lab.dispatch");

function assert_true(cond, msg) {
	if (!cond) {
		warn("FAIL: " + msg + "\n");
		exit(1);
	}
}

let raw_sample = {
	type: "transport_result",
	domain: "www.youtube.com",
	ip: "74.125.103.71",
	family: "ipv4",
	class: ["sni", "freeze"],
	confidence: 88,
	recommendation: "strategy",
	password: "SuperSecretPassword123",
	token: "tok_live_abc999",
	subscription_url: "https://sub.example.org/sub/my-secret-id?token=xyz987&key=k123",
	evidence: [
		"Subscription link: vless://11111111-2222-3333-4444-555555555555@edge.example.com:443?security=reality#my-node",
		"HTTPS URL with userinfo: https://alice:hunter2@panel.example.org/profile?auth=secret99&sig=deadbeef",
		"Header Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secretpayload",
		"Header Cookie: session_id=s3cr3t_cookie_val; theme=dark",
		"Client 192.168.1.50 (MAC AA:BB:CC:DD:EE:FF) talked to router.lan and 10.0.0.15",
		"Repeat event from 192.168.1.50 (MAC aa-bb-cc-dd-ee-ff) via fe80::1234:5678 and fd00:abcd::1",
		"Local file /home/alexey/keys/id_rsa and C:\\Users\\Admin\\secret.txt",
		"PEM: -----BEGIN PRIVATE KEY-----MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcw-----END PRIVATE KEY-----",
		"Public probe target 203.0.113.10 and DNS 1.1.1.1 remained reachable"
	]
};

let exp = d.handle_action(sprintf("{\"action\":\"diagnostics_export\",\"kind\":\"transport\",\"data\":%J}", raw_sample));
assert_true(exp.schema_version === 1, "schema_version === 1");
assert_true(exp.success === true, "success === true");
assert_true(exp.redacted === true, "redacted === true");
assert_true(exp.kind == "transport", "kind == transport");
assert_true(type(exp.json_report) == "string" && type(exp.text_report) == "string", "json_report & text_report strings");

let combined = exp.json_report + "\n" + exp.text_report;

// Verify NO original secrets or private data leaked anywhere in JSON or text output
let forbidden = [
	"SuperSecretPassword123",
	"tok_live_abc999",
	"my-secret-id",
	"xyz987",
	"11111111-2222-3333-4444-555555555555",
	"alice:hunter2",
	"secret99",
	"deadbeef",
	"eyJhbGciOiJIUzI1NiJ9",
	"s3cr3t_cookie_val",
	"192.168.1.50",
	"10.0.0.15",
	"AA:BB:CC:DD:EE:FF",
	"aa-bb-cc-dd-ee-ff",
	"router.lan",
	"fe80::1234:5678",
	"fd00:abcd::1",
	"/home/alexey",
	"C:\\Users\\Admin",
	"MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcw"
];
for (let secret in forbidden) {
	assert_true(index(combined, secret) < 0, "LEAKED sensitive value: " + secret);
}

// Verify useful public diagnostic fields are preserved intact
assert_true(exp.data.domain == "www.youtube.com", "public domain preserved");
assert_true(exp.data.ip == "74.125.103.71", "public IP preserved");
assert_true(exp.data.confidence === 88, "confidence preserved");
assert_true(index(exp.json_report, "203.0.113.10") >= 0, "public IP 203.0.113.10 preserved");
assert_true(index(exp.json_report, "1.1.1.1") >= 0, "public DNS 1.1.1.1 preserved");
assert_true(index(exp.json_report, "https://panel.example.org/... [redacted]") >= 0, "safe redacted URL form");

// Verify stable IP and MAC mapping within one report (same private IP & MAC map identically on repeat)
let ev4 = exp.data.evidence[4];
let ev5 = exp.data.evidence[5];
assert_true(index(ev4, "192.0.2.1") >= 0 && index(ev5, "192.0.2.1") >= 0, "stable private IP mapping (192.168.1.50 -> 192.0.2.1)");
assert_true(index(ev4, "192.0.2.2") >= 0, "distinct private IP mapping (10.0.0.15 -> 192.0.2.2)");
assert_true(index(ev4, "02:00:00:00:00:01") >= 0 && index(ev5, "02:00:00:00:00:01") >= 0, "stable MAC mapping (AA:BB:CC:DD:EE:FF -> 02:00:00:00:00:01)");

// Verify invalid export kind fails cleanly with schema_version=1
let bad = d.handle_action("{\"action\":\"diagnostics_export\",\"kind\":\"invalid_kind\"}");
assert_true(bad.schema_version === 1 && bad.success === false && bad.error == "invalid_export_kind", "invalid_export_kind rejected");

print("EXPORT_REDACTION_OK");
')
[ "$EXPORT_OUT" = "EXPORT_REDACTION_OK" ] || { echo "FAIL: export redaction ($EXPORT_OUT)" >&2; exit 1; }
echo "  [PASS] Redaction, stable IP/MAC mapping, URL masking, and public-field preservation verified"

# 3. Verify read/write ACL separation: allowed in routex-read, FORBIDDEN in routex-config
ro_out=$(ucode "$READ_BIN" dpi_lab_action '{"action":"diagnostics_export","kind":"overview"}')
printf '%s\n' "$ro_out" | grep -q '"schema_version": 1'
printf '%s\n' "$ro_out" | grep -q '"redacted": true'
echo "  [PASS] /usr/bin/routex-read allows diagnostics_export and returns redacted schema_version=1"

set +e
rw_out=$(ucode "$CONFIG_BIN" dpi_lab_action '{"action":"diagnostics_export","kind":"overview"}' 2>&1)
rw_rc=$?
set -e
[ "$rw_rc" -ne 0 ] || { echo "FAIL: /usr/bin/routex-config must reject diagnostics_export" >&2; exit 1; }
printf '%s\n' "$rw_out" | grep -q '"read_only_action"'
echo "  [PASS] /usr/bin/routex-config rejects diagnostics_export with read_only_action"

echo ""
echo "=== All DPI Lab Safe Diagnostic Export Tests PASSED ==="
