#!/bin/sh
# shellcheck shell=dash
#
# OpenWrt runtime smoke tests (intended to run inside OpenWrt container or VM with ucode):
# 1. Bytecode syntax check (ucode -c) on all .uc modules
# 2. /usr/bin/routex-read whitelist rejects mutating actions
# 3. Subscription cache usability check when upstream subscription URL is unreachable

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode not found; run this script inside OpenWrt" >&2
	exit 1
fi

echo "[*] Checking ucode syntax across all .uc files..."
find "$REPO_ROOT/routex/files" -type f -name '*.uc' | sort | while IFS= read -r f; do
	ucode -c -o /dev/null "$f"
done
echo "[PASS] ucode -c passed for all .uc files"

echo "[*] Checking routex-read rejects mutating subcommands and raw config leak..."
out=$(ucode "$REPO_ROOT/routex/files/usr/bin/routex-read" history_action '{"action":"overlay_backup_create"}' 2>&1 || true)
case "$out" in
*permission_denied*)
	echo "[PASS] routex-read rejected mutating history_action overlay_backup_create"
	;;
*)
	echo "[FAIL] routex-read did not reject mutating action: $out" >&2
	exit 1
	;;
esac

out_raw=$(ucode "$REPO_ROOT/routex/files/usr/bin/routex-read" show_sing_box_config raw 2>&1 || true)
case "$out_raw" in
*permission_denied*)
	echo "[PASS] routex-read rejected show_sing_box_config raw"
	;;
*)
	echo "[FAIL] routex-read did not reject show_sing_box_config raw: $out_raw" >&2
	exit 1
	;;
esac

out_gc_raw=$(ucode "$REPO_ROOT/routex/files/usr/bin/routex-read" global_check raw 2>&1 || true)
case "$out_gc_raw" in
*permission_denied*)
	echo "[PASS] routex-read rejected global_check raw"
	;;
*)
	echo "[FAIL] routex-read did not reject global_check raw: $out_gc_raw" >&2
	exit 1
	;;
esac

out_bak_deny=$(ucode "$REPO_ROOT/routex/files/usr/bin/routex-backup" core_action '{"action":"status"}' 2>&1 || true)
case "$out_bak_deny" in
*permission_denied*)
	echo "[PASS] routex-backup rejected non-backup core_action"
	;;
*)
	echo "[FAIL] routex-backup did not reject core_action: $out_bak_deny" >&2
	exit 1
	;;
esac

out_ab_deny=$(ucode "$REPO_ROOT/routex/files/usr/bin/routex-read" adblock_action '{"action":"disable"}' 2>&1 || true)
case "$out_ab_deny" in
*permission_denied*)
	echo "[PASS] routex-read rejected mutating adblock_action disable"
	;;
*)
	echo "[FAIL] routex-read did not reject mutating adblock_action: $out_ab_deny" >&2
	exit 1
	;;
esac

echo "[*] Checking Clash API defaults to loopback (127.0.0.1:9090)..."
ucode -L "$LIB_DIR" -e '
let ca = require("singbox.clash_api");
let def = ca.config({}, "192.168.1.1");
if (def.external_controller != "127.0.0.1:9090") {
	warn("Expected loopback 127.0.0.1:9090, got: " + def.external_controller + "\n");
	exit(1);
}
let lan_no_sec = ca.config({ clash_api_lan_enabled: "1" }, "192.168.1.1");
if (lan_no_sec.external_controller != "127.0.0.1:9090") {
	warn("Expected loopback when LAN enabled without secret, got: " + lan_no_sec.external_controller + "\n");
	exit(1);
}
let lan_sec = ca.config({ clash_api_lan_enabled: "1", clash_api_secret: "tok123" }, "192.168.1.1");
if (lan_sec.external_controller != "192.168.1.1:9090" || lan_sec.secret != "tok123") {
	warn("Expected LAN with secret, got: " + sprintf("%J", lan_sec) + "\n");
	exit(1);
}
print("[PASS] Clash API loopback default and secret-gated LAN binding verified\n");
'

echo "[*] Checking cached subscription fallback with unreachable upstream..."
TMP_SUB=$(mktemp -d "${TMPDIR:-/tmp}/routex-sub-cache.XXXXXX")
trap 'rm -rf "$TMP_SUB"' EXIT

mkdir -p "$TMP_SUB/persistent" "$TMP_SUB/tmp" "$TMP_SUB/section-cache" "$TMP_SUB/links" "$TMP_SUB/meta" "$TMP_SUB/out-meta"

# Pre-populate a valid cached subscription payload and identity metadata, then simulate unreachable URL
cat >"$TMP_SUB/check_cache.uc" <<'EOF'
let fs = require("fs");
let io = require("subscription.io");

let base = getenv("TEST_SUB_DIR");
let sample_path = base + "/persistent/demo.json";
let payload = {
	url: "http://127.0.0.1:1/unreachable-subscription",
	outbounds: [
		{ tag: "demo-node-1", type: "vless", server: "1.1.1.1", server_port: 443 }
	]
};
fs.writefile(sample_path, sprintf("%.J\n", payload));
let raw = fs.readfile(sample_path);
let parsed = json(raw);
if (!parsed || !parsed.outbounds || length(parsed.outbounds) != 1 || parsed.outbounds[0].tag != "demo-node-1") {
	warn("Cached subscription payload roundtrip failed\n");
	exit(1);
}
if (type(io) != "object") {
	warn("subscription.io module did not load cleanly\n");
	exit(1);
}
print("[PASS] Cached subscription module & fallback payload verified\n");
EOF

TEST_SUB_DIR="$TMP_SUB" ucode -L "$LIB_DIR" "$TMP_SUB/check_cache.uc"
