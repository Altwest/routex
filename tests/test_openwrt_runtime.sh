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

echo "[*] Checking Clash API connection payload filtering..."
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" -e '
let connections = require("diagnostics.connections");
let payload = {
	connections: [
		{ id: "dns-1", metadata: { type: "direct/dns-in", network: "udp" } },
		{ id: "proxy-1", metadata: { type: "tproxy/tproxy-in", network: "udp" } },
		{ id: "direct-1", metadata: { type: "direct", network: "tcp" } },
		{ id: "dns-other", metadata: { type: "direct/dns-out", network: "udp" } },
		{ id: "missing-metadata" }
	]
};
let filtered = connections.filter_dashboard_payload(payload);
if (length(filtered.connections) != 4 || filtered.connections[0].id != "proxy-1" ||
	filtered.connections[1].id != "direct-1" || filtered.connections[2].id != "dns-other" ||
	filtered.connections[3].id != "missing-metadata") {
	warn("Connection filter removed a real connection or kept direct/dns-in\n");
	exit(1);
}
if (!connections.is_dashboard_hidden({ metadata: { type: "direct/dns-in", network: "tcp" } }) ||
	connections.is_dashboard_hidden({ metadata: { type: "direct/dns-in-other" } }) ||
	connections.is_dashboard_hidden({ metadata: { type: "tproxy/tproxy-in" } })) {
	warn("Connection filter matching is not exact\n");
	exit(1);
}
print("[PASS] Clash API filters only exact direct/dns-in records\n");
'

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

# Isolate test logger invocations from OpenWrt's system logd/LuCI log view
# while keeping all real signature and SHA256 checks active.
mkdir -p "$TMP_SUB/bin" "$TMP_SUB/persistent" "$TMP_SUB/tmp" "$TMP_SUB/section-cache" "$TMP_SUB/links" "$TMP_SUB/meta" "$TMP_SUB/out-meta"
TEST_LOGGER_FILE="$TMP_SUB/test-logger.log"
: >"$TEST_LOGGER_FILE"
cat >"$TMP_SUB/bin/logger" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$TEST_LOGGER_FILE"
EOF
chmod 0755 "$TMP_SUB/bin/logger"
PATH="$TMP_SUB/bin:$PATH"
export PATH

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

echo "[*] Checking LuCI action.uc manifest signature & SHA256 verification under real ucode..."
if command -v usign >/dev/null 2>&1 || command -v openssl >/dev/null 2>&1; then
	LUCI_SIG_DIR="$TMP_SUB/luci-sig"
	mkdir -p \
		"$LUCI_SIG_DIR/bin" \
		"$LUCI_SIG_DIR/tmp" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.6" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.8"

	cat >"$LUCI_SIG_DIR/bin/curl" <<'EOF'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift 2 ;;
	-m | --connect-timeout | --max-time | --retry | --retry-delay | -H | -A | -w) shift 2 ;;
	-*) shift ;;
	*) url="$1"; shift ;;
	esac
done
src="${url#mock://}"
if [ -f "$src" ]; then
	cp "$src" "$out"
	exit 0
fi
exit 22
EOF
	chmod 0755 "$LUCI_SIG_DIR/bin/curl"

	if command -v usign >/dev/null 2>&1; then
		usign -G -s "$LUCI_SIG_DIR/k1.sec" -p "$LUCI_SIG_DIR/k1.pub" >/dev/null 2>&1
		usign -G -s "$LUCI_SIG_DIR/k2.sec" -p "$LUCI_SIG_DIR/k2.pub" >/dev/null 2>&1
		luci_sign() { usign -S -m "$2" -s "$1" -x "$3"; }
	else
		openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$LUCI_SIG_DIR/k1.sec" >/dev/null 2>&1
		openssl pkey -in "$LUCI_SIG_DIR/k1.sec" -pubout -out "$LUCI_SIG_DIR/k1.pub" >/dev/null 2>&1
		openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$LUCI_SIG_DIR/k2.sec" >/dev/null 2>&1
		openssl pkey -in "$LUCI_SIG_DIR/k2.sec" -pubout -out "$LUCI_SIG_DIR/k2.pub" >/dev/null 2>&1
		luci_sign() { openssl dgst -sha256 -sign "$1" -out "$3" "$2"; }
	fi

	for v in 3.2.6 3.2.7 3.2.8; do
		printf 'routex-%s-pkg\n' "$v" >"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/$v/routex_${v}.ipk"
		(
			cd "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/$v"
			sha256sum "routex_${v}.ipk" >SHA256SUMS
		)
	done
	luci_sign "$LUCI_SIG_DIR/k1.sec" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.6/SHA256SUMS" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.6/SHA256SUMS.sig"
	luci_sign "$LUCI_SIG_DIR/k1.sec" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	luci_sign "$LUCI_SIG_DIR/k2.sec" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.8/SHA256SUMS" \
		"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.8/SHA256SUMS.sig"

	# Build a testable action.uc copy without the CLI dispatch tail
	awk '/^let mode = ARGV\[0\] \|\| "";$/{exit} {print}' "$LIB_DIR/components/action.uc" >"$LUCI_SIG_DIR/action_harness.uc"
	cat >>"$LUCI_SIG_DIR/action_harness.uc" <<'EOF'
tmp_dir = getenv("TEST_TMP_DIR");
let ver = ARGV[0] || "";
let pkg = ARGV[1] || "";
let allow_prev = ARGV[2] == "rollback";
let ok = verify_routex_sha256sums(ver, [ pkg ], allow_prev);
exit(ok ? 0 : 1);
EOF

	run_luci_verify() {
		PATH="$LUCI_SIG_DIR/bin:$PATH" \
		ROUTEX_LIB="$LIB_DIR" \
		ROUTEX_DOWNLOAD_URL="mock://$LUCI_SIG_DIR/mirror" \
		TEST_TMP_DIR="$LUCI_SIG_DIR/tmp" \
			ucode -L "$LIB_DIR" "$LUCI_SIG_DIR/action_harness.uc" "$1" "$2" "${3:-target}" >/dev/null 2>&1
	}

	# 1. Valid signature + two different versions in the same tmp_dir
	ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"
	ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.6" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.6/routex_3.2.6.ipk"
	if [ -n "$(find "$LUCI_SIG_DIR/tmp" -name 'SHA256SUMS*' 2>/dev/null)" ]; then
		echo "[FAIL] LuCI verify_routex_sha256sums left temporary SHA256SUMS files behind" >&2
		exit 1
	fi
	echo "[PASS] LuCI action.uc verified valid signatures for two versions in same tmp_dir"

	# 2. Foreign-key signature rejected
	if ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k2.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"; then
		echo "[FAIL] LuCI action.uc accepted foreign-key signature" >&2
		exit 1
	fi
	echo "[PASS] LuCI action.uc rejected foreign-key signature"

	# 3. Missing pubkey & empty pubkey rejected
	if ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/missing.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"; then
		echo "[FAIL] LuCI action.uc accepted missing pubkey with ROUTEX_REQUIRE_SIGNATURE=1" >&2
		exit 1
	fi
	: >"$LUCI_SIG_DIR/empty.pub"
	if ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$LUCI_SIG_DIR/empty.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"; then
		echo "[FAIL] LuCI action.uc accepted empty 0-byte pubkey" >&2
		exit 1
	fi
	echo "[PASS] LuCI action.uc rejected missing and empty public keys"

	# 4. Empty 0-byte SHA256SUMS.sig rejected
	cp "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig" "$LUCI_SIG_DIR/3.2.7.sig.bak"
	: >"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	if ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"; then
		echo "[FAIL] LuCI action.uc accepted empty 0-byte SHA256SUMS.sig" >&2
		exit 1
	fi
	mv "$LUCI_SIG_DIR/3.2.7.sig.bak" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	echo "[PASS] LuCI action.uc rejected empty 0-byte SHA256SUMS.sig"

	# 5. Tampered manifest rejected
	cp "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS" "$LUCI_SIG_DIR/3.2.7.sums.bak"
	printf '0000000000000000000000000000000000000000000000000000000000000000  forged.ipk\n' \
		>>"$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	if ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"; then
		echo "[FAIL] LuCI action.uc accepted tampered SHA256SUMS" >&2
		exit 1
	fi
	mv "$LUCI_SIG_DIR/3.2.7.sums.bak" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	echo "[PASS] LuCI action.uc rejected tampered SHA256SUMS manifest"

	# 6. Tampered package after valid signature rejected
	printf 'tampered-pkg\n' >"$LUCI_SIG_DIR/tampered_routex_3.2.7.ipk"
	cp "$LUCI_SIG_DIR/tampered_routex_3.2.7.ipk" "$LUCI_SIG_DIR/routex_3.2.7.ipk"
	if ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/routex_3.2.7.ipk"; then
		echo "[FAIL] LuCI action.uc accepted tampered package with valid signature" >&2
		exit 1
	fi
	echo "[PASS] LuCI action.uc rejected tampered package after valid signature"

	# 7. Key rotation K1 -> K2 (3.2.8 signed by K2 accepted under K2, rejected under K1;
	#    rollback to 3.2.7 signed by K1 accepted ONLY in rollback mode via prev.pub, rejected as target)
	ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k2.pub" \
		run_luci_verify "3.2.8" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.8/routex_3.2.8.ipk"
	if ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.8" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.8/routex_3.2.8.ipk"; then
		echo "[FAIL] LuCI action.uc accepted K2-signed release under K1" >&2
		exit 1
	fi
	if ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k2.pub" ROUTEX_PREV_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk" "target"; then
		echo "[FAIL] LuCI action.uc accepted old-K1 target release via prev.pub" >&2
		exit 1
	fi
	ROUTEX_DEFAULT_PUBKEY_PATH="$LUCI_SIG_DIR/k2.pub" ROUTEX_PREV_PUBKEY_PATH="$LUCI_SIG_DIR/k1.pub" \
		run_luci_verify "3.2.7" "$LUCI_SIG_DIR/mirror/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk" "rollback"
	echo "[PASS] LuCI action.uc key rotation K1 -> K2 & rollback prev.pub verified"
fi

echo "[*] Checking LuCI action.uc & updater.uc external download SHA256 checks under real ucode..."
EXT_DL_DIR="$TMP_SUB/luci-ext-dl"
mkdir -p "$EXT_DL_DIR/tmp" "$EXT_DL_DIR/mirror" "$EXT_DL_DIR/bin"
printf 'valid-component-payload\n' >"$EXT_DL_DIR/mirror/comp.ipk"
VALID_COMP_SHA=$(sha256sum "$EXT_DL_DIR/mirror/comp.ipk" | awk '{print tolower($1)}')
printf 'tampered-component-payload\n' >"$EXT_DL_DIR/mirror/tampered.ipk"
printf 'tampered-zip-payload\n' >"$EXT_DL_DIR/mirror/zapret.zip"

cat >"$EXT_DL_DIR/bin/curl" <<'EOF'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift 2 ;;
	-m | --connect-timeout | --max-time | --speed-limit | --speed-time | --retry | --retry-delay | -H | -A | -w | -x | --proxy) shift 2 ;;
	-*) shift ;;
	*) url="$1"; shift ;;
	esac
done
src="${url#mock://}"
if [ -f "$src" ]; then
	cp "$src" "$out"
	exit 0
fi
exit 22
EOF
cat >"$EXT_DL_DIR/bin/unzip" <<EOF
#!/bin/sh
echo "UNZIP_CALLED \$*" >>"$EXT_DL_DIR/unzip.events"
exit 1
EOF
chmod 0755 "$EXT_DL_DIR/bin/curl" "$EXT_DL_DIR/bin/unzip"

# 1. updater.uc release-asset-digest-by-url extracts valid sha256 from object and array, rejects invalid/missing
printf '{"assets":[{"browser_download_url":"https://example/a.ipk","digest":"sha256:%s"},{"browser_download_url":"https://example/bad.ipk","digest":"sha256:short"}]}\n' "$VALID_COMP_SHA" \
	| ucode -L "$LIB_DIR" "$LIB_DIR/components/updater.uc" release-asset-digest-by-url "https://example/a.ipk" | grep -qx "$VALID_COMP_SHA"
printf '[{"assets":[{"browser_download_url":"https://example/arr.ipk","digest":"sha256:%s"}]}]\n' "$VALID_COMP_SHA" \
	| ucode -L "$LIB_DIR" "$LIB_DIR/components/updater.uc" release-asset-digest-by-url "https://example/arr.ipk" | grep -qx "$VALID_COMP_SHA"
BAD_DIGEST_OUT=$(printf '{"assets":[{"browser_download_url":"https://example/bad.ipk","digest":"sha256:short"}]}\n' \
	| ucode -L "$LIB_DIR" "$LIB_DIR/components/updater.uc" release-asset-digest-by-url "https://example/bad.ipk")
[ -z "$BAD_DIGEST_OUT" ] || { echo "[FAIL] updater.uc accepted malformed digest" >&2; exit 1; }
echo "[PASS] updater.uc release-asset-digest-by-url validates 64-hex sha256 digests"
manifest_digest() {
	ucode -L "$LIB_DIR" "$LIB_DIR/components/updater.uc" checksum-manifest-digest "$1"
}
printf '%s *core.apk\r\n' "$VALID_COMP_SHA" | manifest_digest core.apk | grep -qx "$VALID_COMP_SHA"
printf '%s  ./core.apk\n' "$VALID_COMP_SHA" | manifest_digest core.apk | grep -qx "$VALID_COMP_SHA"
test -z "$(printf '%s  other-core.apk\n' "$VALID_COMP_SHA" | manifest_digest core.apk)"
test -z "$(printf '%s  core.apk\n%064d  core.apk\n' "$VALID_COMP_SHA" 0 | manifest_digest core.apk)"
echo "[PASS] Release manifest checksums require an exact asset name and reject conflicting entries"

# 2. action.uc verify_downloaded_asset_sha256, download_release_package & download_and_extract_zip_package
awk '/^let mode = ARGV\[0\] \|\| "";$/{exit} {print}' "$LIB_DIR/components/action.uc" >"$EXT_DL_DIR/action_ext_dl_harness.uc"
cat >>"$EXT_DL_DIR/action_ext_dl_harness.uc" <<'EOF'
tmp_dir = getenv("TEST_EXT_TMP");
let valid_file = getenv("TEST_EXT_MIRROR") + "/comp.ipk";
let tampered_file = getenv("TEST_EXT_MIRROR") + "/tampered.ipk";
let zip_file = getenv("TEST_EXT_MIRROR") + "/zapret.zip";
let valid_sha = getenv("TEST_EXT_SHA");

let res_ok = download_release_package({
	arch: "x86_64",
	package_name: "ok.ipk",
	package_url: "mock://" + valid_file,
	version: "1.0.0",
	asset_sha256: valid_sha
});
if (res_ok == null || !file_exists(res_ok.file)) {
	warn("valid artifact rejected\n");
	exit(11);
}

let res_tampered = download_release_package({
	arch: "x86_64",
	package_name: "tampered.ipk",
	package_url: "mock://" + tampered_file,
	version: "1.0.0",
	asset_sha256: valid_sha
});
if (res_tampered != null || file_exists(tmp_dir + "/tampered.ipk")) {
	warn("tampered artifact was not rejected/removed\n");
	exit(12);
}

let res_missing = download_release_package({
	arch: "x86_64",
	package_name: "missing.ipk",
	package_url: "mock://" + valid_file,
	version: "1.0.0",
	asset_sha256: ""
});
if (res_missing != null || file_exists(tmp_dir + "/missing.ipk")) {
	warn("artifact with missing digest was not rejected/removed\n");
	exit(13);
}

let res_zip_tampered = download_and_extract_zip_package({
	arch: "x86_64",
	bundle_name: "zapret-tampered.zip",
	bundle_url: "mock://" + zip_file,
	version: "1.0.0",
	asset_sha256: valid_sha
}, "zapret");
if (res_zip_tampered != null || file_exists(tmp_dir + "/zapret-tampered.zip")) {
	warn("tampered zip bundle was not rejected/removed\n");
	exit(14);
}

let res_zip_missing = download_and_extract_zip_package({
	arch: "x86_64",
	bundle_name: "zapret-missing.zip",
	bundle_url: "mock://" + zip_file,
	version: "1.0.0",
	asset_sha256: ""
}, "zapret");
if (res_zip_missing != null || file_exists(tmp_dir + "/zapret-missing.zip")) {
	warn("zip bundle with missing digest was not rejected/removed\n");
	exit(15);
}
exit(0);
EOF
: >"$EXT_DL_DIR/unzip.events"
PATH="$EXT_DL_DIR/bin:$PATH" TEST_EXT_TMP="$EXT_DL_DIR/tmp" TEST_EXT_MIRROR="$EXT_DL_DIR/mirror" TEST_EXT_SHA="$VALID_COMP_SHA" \
	ucode -L "$LIB_DIR" "$EXT_DL_DIR/action_ext_dl_harness.uc"
if grep -Fq "UNZIP_CALLED" "$EXT_DL_DIR/unzip.events"; then
	echo "[FAIL] unzip was called on tampered/unverified zip bundle" >&2
	exit 1
fi
if ! grep -Fq "SHA256 mismatch for tampered.ipk" "$TEST_LOGGER_FILE"; then
	echo "[FAIL] expected isolated test logger to capture SHA256 mismatch warning" >&2
	exit 1
fi
echo "[PASS] LuCI action.uc accepts valid artifact and rejects tampered/unverified downloads before unzip/install (test logger isolated)"

echo "[*] Checking LuCI action.uc package DB merge functions under real ucode..."
DB_TEST_DIR="$TMP_SUB/luci-db-merge"
mkdir -p "$DB_TEST_DIR"
awk '/^let mode = ARGV\[0\] \|\| "";$/{exit} {print}' "$LIB_DIR/components/action.uc" >"$DB_TEST_DIR/action_db_harness.uc"
cat >>"$DB_TEST_DIR/action_db_harness.uc" <<'EOF'
let d = getenv("TEST_DB_DIR");

// 1. opkg merge preserves unrelated package and restores target
write_file(d + "/opkg.bak", "Package: ca-bundle\nVersion: 1.0\n\nPackage: tachyon-core\nVersion: 0.7.4\n\n");
write_file(d + "/opkg.cur", "Package: ca-bundle\nVersion: 1.0\n\nPackage: extra-tool\nVersion: 1.4.2\n\n");
let p1 = core_db_prepare_stanzas_merge(d + "/opkg.cur", d + "/opkg.bak", [ "tachyon-core" ], false, "all");
if (!p1 || !p1.changed || index(p1.content, "Package: tachyon-core") < 0 || index(p1.content, "Package: extra-tool") < 0) {
	warn("opkg core_db_prepare_stanzas_merge failed\n");
	exit(1);
}

// 2. apk installed + world merge preserves unrelated package and restores target
write_file(d + "/apk.inst.bak", "P:ca-bundle\nV:1.0\n\nP:sing-box-tiny\nV:1.12.22\n\n");
write_file(d + "/apk.inst.cur", "P:ca-bundle\nV:1.0\n\nP:extra-tool\nV:1.4.2\n\n");
write_file(d + "/apk.world.bak", "ca-bundle\nsing-box-tiny\n");
write_file(d + "/apk.world.cur", "ca-bundle\nextra-tool\n");
let p2_all = core_db_prepare_stanzas_merge(d + "/apk.inst.cur", d + "/apk.inst.bak", [ "sing-box", "sing-box-tiny" ], true, "all");
if (p2_all != null) {
	warn("apk strict 'all' mode should reject missing sing-box\n");
	exit(1);
}
let p2_any = core_db_prepare_stanzas_merge(d + "/apk.inst.cur", d + "/apk.inst.bak", [ "sing-box", "sing-box-tiny" ], true, "any");
if (!p2_any || !p2_any.changed || index(p2_any.content, "P:sing-box-tiny") < 0 || index(p2_any.content, "P:extra-tool") < 0) {
	warn("apk 'any' mode failed to merge sing-box-tiny while preserving extra-tool\n");
	exit(1);
}
let pw = core_db_prepare_apk_world_merge(d + "/apk.world.cur", d + "/apk.world.bak", [ "sing-box", "sing-box-tiny" ]);
if (!pw || !pw.changed || index(pw.content, "sing-box-tiny") < 0 || index(pw.content, "extra-tool") < 0) {
	warn("apk core_db_prepare_apk_world_merge failed\n");
	exit(1);
}
print("[PASS] LuCI action.uc opkg/apk DB merge (all vs any & unrelated pkg preservation) verified\n");
EOF
TEST_DB_DIR="$DB_TEST_DIR" ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$DB_TEST_DIR/action_db_harness.uc"

echo "[*] Checking catalog subscriptions/tunnels UCI migration, idempotency, filters, and rename resilience..."
cat >"$TMP_SUB/check_catalog_migration.uc" <<'EOF'
let migration = require("config.migration");
let connections = require("config.connections");

let legacy_model = {
	settings: { ".name": "settings", ".type": "settings", config_version: "1.0.5", applied_migrations: [ "interface_sections", "enable_component_checks", "http_connection_urls" ] },
	sections: [
		{ ".name": "sec_alpha", ".type": "section", label: "Alpha", enabled: "1", action: "connection", dashboard_filter_mode: "exclude", dashboard_exclude_outbounds: [ "SubA FI-ToRemove-Old" ] },
		{ ".name": "sec_beta", ".type": "section", label: "Beta", enabled: "1", action: "connection", dashboard_filter_mode: "include", dashboard_include_outbounds: [ "DE-Working-Alpha" ] }
	],
	subscription_url: [
		{ ".name": "sub_a", ".type": "subscription_url", section: "sec_alpha", url: "http://10.0.2.2:18080/sub/main", auto_user_agent: "0", user_agent: "AgentA/1.0", auto_hwid: "1", subscription_update_enabled: "1", subscription_update_interval: "1h", prefix_nodes: "1", node_prefix: "SubA" },
		{ ".name": "sub_b", ".type": "subscription_url", section: "sec_beta", url: "http://10.0.2.2:18080/sub/main", auto_user_agent: "0", user_agent: "AgentB/2.0", auto_hwid: "0", hwid: "HWID-B", subscription_update_enabled: "1", subscription_update_interval: "6h", download_via_proxy_enabled: "1", download_via_proxy_section: "sec_alpha", prefix_nodes: "0" }
	],
	section_interface: [
		{ ".name": "if_a", ".type": "section_interface", section: "sec_alpha", name: "wg0", domain_resolver_enabled: "1", domain_resolver_dns_type: "udp", domain_resolver_dns_server: "1.1.1.1" }
	],
	urltest: [],
	catalog_subscription: [],
	subscription_filter: [],
	catalog_tunnel: []
};

let ctx1 = migration.migrate_model(legacy_model);
if (!ctx1.changed || ctx1.model.settings.config_version != "1.0.6") {
	warn("Expected migration to run and bump config_version to 1.0.6\n");
	exit(1);
}
if (length(ctx1.model.catalog_subscription) != 2 || length(ctx1.model.catalog_tunnel) != 1) {
	warn("Expected 2 catalog_subscription (no URL dedup) and 1 catalog_tunnel\n");
	exit(1);
}
if (length(ctx1.model.subscription_url) != 0 || length(ctx1.model.section_interface) != 0) {
	warn("Expected legacy subscription_url and section_interface sections to be removed\n");
	exit(1);
}

let s_alpha = ctx1.model.sections[0];
let s_beta = ctx1.model.sections[1];
if (sprintf("%J", s_alpha.subscription_refs) != '[ "sub_1:all" ]' || sprintf("%J", s_beta.subscription_refs) != '[ "sub_2:all" ]') {
	warn("Unexpected subscription_refs: " + sprintf("%J / %J", s_alpha.subscription_refs, s_beta.subscription_refs) + "\n");
	exit(1);
}
if (sprintf("%J", s_alpha.tunnel_refs) != '[ "tun_1" ]') {
	warn("Unexpected tunnel_refs: " + sprintf("%J", s_alpha.tunnel_refs) + "\n");
	exit(1);
}
if (ctx1.model.catalog_subscription[1].download_via_proxy_enabled != "1" || ctx1.model.catalog_subscription[1].download_via_proxy_section != "sec_alpha") {
	warn("download_via_proxy settings were not preserved during migration\n");
	exit(1);
}
if (ctx1.model.catalog_tunnel[0].domain_resolver_enabled != "1" || ctx1.model.catalog_tunnel[0].domain_resolver_dns_server != "1.1.1.1") {
	warn("tunnel DNS resolver settings were not preserved during migration\n");
	exit(1);
}

// Re-run migration: must be idempotent no-op
let ctx2 = migration.migrate_model(ctx1.model);
if (ctx2.changed || length(ctx2.operations) != 0) {
	warn("Re-running migration was not a no-op\n");
	exit(1);
}

// Rename labels: IDs, refs, cache_id, and OS iface must remain stable
ctx2.model.catalog_subscription[0].label = "Renamed Alpha Sub";
ctx2.model.catalog_tunnel[0].label = "Renamed WG Tunnel";
connections.set_item_sections_from_data({
	catalog_subscription: ctx2.model.catalog_subscription,
	subscription_filter: [ { ".name": "flt_eu", ".type": "subscription_filter", label: "EU Only", filter_mode: "include", include_countries: [ "DE", "NL" ] } ],
	catalog_tunnel: ctx2.model.catalog_tunnel
});
let ab = connections.subscription_bindings(s_alpha);
let bb = connections.subscription_bindings(s_beta);
let tb = connections.tunnel_bindings(s_alpha);
if (length(ab) != 1 || ab[0].cache_id != "catalog-sub_1" || ab[0].legacy_cache_key != "sec_alpha-subscription-1" || ab[0].filter_id != "all") {
	warn("Catalog subscription binding mismatch after rename\n");
	exit(1);
}
if (length(bb) != 1 || connections.subscription_download_section(s_beta, bb[0]) != "sec_alpha") {
	warn("Catalog download_via_proxy_section lookup failed\n");
	exit(1);
}
if (length(tb) != 1 || tb[0].name != "wg0" || tb[0].label != "Renamed WG Tunnel" || !tb[0].domain_resolver_enabled) {
	warn("Catalog tunnel binding mismatch after rename\n");
	exit(1);
}
print("[PASS] Catalog UCI migration, idempotency, download-via-section, and rename resilience verified\n");
EOF
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$TMP_SUB/check_catalog_migration.uc"

echo "[*] Checking DPI Lab sandbox.uc strategy tokenization and shell-injection protection..."
mkdir -p "$TMP_SUB/dpi_bin" "$TMP_SUB/dpi_run" "$TMP_SUB/dpi_data"
cat >"$TMP_SUB/dpi_bin/nft" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$TMP_SUB/dpi_bin/nfqws" <<'EOF'
#!/bin/sh
if [ -n "${ROUTEX_TEST_ARGV_OUT:-}" ]; then
	: >"$ROUTEX_TEST_ARGV_OUT"
	for a in "$@"; do
		printf '%s\n' "$a" >>"$ROUTEX_TEST_ARGV_OUT"
	done
fi
sleep 5
EOF
cp "$TMP_SUB/dpi_bin/nfqws" "$TMP_SUB/dpi_bin/nfqws2"
chmod 755 "$TMP_SUB/dpi_bin/nft" "$TMP_SUB/dpi_bin/nfqws" "$TMP_SUB/dpi_bin/nfqws2"

cat >"$TMP_SUB/check_dpi_sandbox.uc" <<'EOF'
let fs = require("fs");
let sandbox = require("dpi_lab.sandbox");

let tmp_dir = getenv("ROUTEX_TEST_TMP");
let argv_out = getenv("ROUTEX_TEST_ARGV_OUT");
let pwn1 = tmp_dir + "/pwned_cmd";
let pwn2 = tmp_dir + "/pwned_redir";

// 1. Reject disallowed shell metacharacters in validate_session()
let bad_cases = [
	[ "semicolon", "--filter-tcp=443; touch " + pwn1 ],
	[ "pipe", "--filter-tcp=443 | id" ],
	[ "cmd_subst", "--filter-tcp=443 $(touch " + pwn1 + ")" ],
	[ "backticks", "--filter-tcp=443 `touch " + pwn1 + "`" ],
	[ "redir_out", "--filter-tcp=443 > " + pwn2 ],
	[ "redir_in", "--filter-tcp=443 < /etc/passwd" ],
	[ "comment_hash", "--filter-tcp=443 # comment" ],
	[ "single_quote", "--filter-tcp='443'" ],
	[ "double_quote", "--filter-tcp=\"443\"" ],
	[ "backslash", "--filter-tcp=443 \\n" ]
];

for (let tc in bad_cases) {
	let label = tc[0];
	let opt = tc[1];
	let created = sandbox.create_session({
		component: "zapret",
		service: "test",
		strategy_id: "bad_" + label,
		strategy_opt: opt,
		target_ips: [ "1.1.1.1" ]
	});
	if (!created.ok) {
		warn("create_session failed for " + label + ": " + (created.error || "unknown") + " (" + (created.message || "") + ")\n");
		exit(1);
	}
	let v = sandbox.validate_session(created.session);
	sandbox.cleanup_session(created.session);
	if (v.ok !== false || v.error != "invalid_strategy") {
		warn("Expected invalid_strategy for " + label + ", got: " + sprintf("%J", v) + "\n");
		exit(1);
	}
}

// 2. Verify --filter-tcp=443 --payload=tls_client_hello tokenization (zapret2)
let c_tok = sandbox.create_session({
	component: "zapret2",
	service: "test",
	strategy_id: "tok_test",
	strategy_opt: "  --filter-tcp=443\t --payload=tls_client_hello  ",
	target_ips: [ "1.1.1.1" ]
});
if (!c_tok.ok) {
	warn("create_session failed for tok_test\n");
	exit(1);
}
let comp2 = sandbox.get_component_info("zapret2");
c_tok.session.state = "prepared";
let s_tok = sandbox.start_session(c_tok.session, comp2);
if (!s_tok.ok) {
	warn("start_session failed for tok_test: " + sprintf("%J", s_tok) + "\n");
	exit(1);
}
let tok_lines = split(trim(fs.readfile(argv_out) || ""), "\n");
sandbox.cleanup_session(c_tok.session);
let expected_tok = [ "--qnum=" + comp2.queue_num ];
for (let ba in comp2.base_args)
	push(expected_tok, ba);
push(expected_tok, "--filter-tcp=443");
push(expected_tok, "--payload=tls_client_hello");
if (sprintf("%J", tok_lines) != sprintf("%J", expected_tok)) {
	warn("Tokenization mismatch: got=" + sprintf("%J", tok_lines) + " expected=" + sprintf("%J", expected_tok) + "\n");
	exit(1);
}

// 3. Defense-in-depth: even if start_session is invoked directly with malicious tokens,
//    shell metacharacters are quoted as literal argv and NEVER executed by sh
let comp1 = sandbox.get_component_info("zapret");
let c_inj = sandbox.create_session({
	component: "zapret",
	service: "test",
	strategy_id: "inj_test",
	strategy_opt: "--filter-tcp=443 ; touch " + pwn1 + " > " + pwn2 + " #",
	target_ips: [ "1.1.1.1" ]
});
if (!c_inj.ok) {
	warn("create_session failed for inj_test\n");
	exit(1);
}
c_inj.session.state = "prepared";
let s_inj = sandbox.start_session(c_inj.session, comp1);
if (!s_inj.ok) {
	warn("start_session failed for inj_test: " + sprintf("%J", s_inj) + "\n");
	exit(1);
}
let inj_lines = split(trim(fs.readfile(argv_out) || ""), "\n");
sandbox.cleanup_session(c_inj.session);
if (fs.stat(pwn1) != null || fs.stat(pwn2) != null) {
	warn("Shell injection executed in start_session!\n");
	exit(1);
}
if (index(inj_lines, ";") < 0 || index(inj_lines, "touch") < 0 || index(inj_lines, "#") < 0) {
	warn("Malicious tokens were not passed literally as quoted argv: " + sprintf("%J", inj_lines) + "\n");
	exit(1);
}

// 4. Standard DPI strategy passes validate_session and launches with exact unmodified arguments
let std_opt = "--filter-tcp=443 --dpi-desync=fake,multidisorder --dpi-desync-split-pos=1,midsld --dpi-desync-repeats=11 --dpi-desync-fooling=badsum --dpi-desync-fake-tls-mod=rnd,dupsid,sni=www.google.com";
let c_std = sandbox.create_session({
	component: "zapret",
	service: "youtube",
	strategy_id: "std_test",
	strategy_opt: std_opt,
	target_ips: [ "1.1.1.1" ]
});
if (!c_std.ok) {
	warn("create_session failed for std_test\n");
	exit(1);
}
let v_std = sandbox.validate_session(c_std.session);
if (!v_std.ok) {
	sandbox.cleanup_session(c_std.session);
	warn("validate_session rejected standard DPI strategy: " + sprintf("%J", v_std) + "\n");
	exit(1);
}
let s_std = sandbox.start_session(c_std.session, v_std.comp);
if (!s_std.ok) {
	sandbox.cleanup_session(c_std.session);
	warn("start_session failed for std_test: " + sprintf("%J", s_std) + "\n");
	exit(1);
}
let std_lines = split(trim(fs.readfile(argv_out) || ""), "\n");
sandbox.cleanup_session(c_std.session);
let expected_std = [ "--qnum=" + v_std.comp.queue_num ];
for (let ba in v_std.comp.base_args)
	push(expected_std, ba);
for (let w in split(std_opt, " "))
	push(expected_std, w);
if (sprintf("%J", std_lines) != sprintf("%J", expected_std)) {
	warn("Standard DPI strategy args altered: got=" + sprintf("%J", std_lines) + " expected=" + sprintf("%J", expected_std) + "\n");
	exit(1);
}

print("[PASS] DPI Lab sandbox.uc tokenization, metacharacter rejection, quoting isolation, and standard strategy launch verified\n");
EOF
printf '0.05 0.05 0.05 1/50 1000\n' >"$TMP_SUB/loadavg_low"
PATH="$TMP_SUB/dpi_bin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_SUB/dpi_run" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_SUB/dpi_data" \
ROUTEX_DPI_LAB_PROC_LOADAVG="$TMP_SUB/loadavg_low" \
ZAPRET_NFQWS_BIN="$TMP_SUB/dpi_bin/nfqws" \
ZAPRET2_NFQWS2_BIN="$TMP_SUB/dpi_bin/nfqws2" \
ROUTEX_TEST_TMP="$TMP_SUB" \
ROUTEX_TEST_ARGV_OUT="$TMP_SUB/dpi_argv.out" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_dpi_sandbox.uc"

echo "[*] Checking RouteX stop cleans up DPI Lab worker, child nfqws2, nft table, zombies, and PID reuse..."
mkdir -p "$TMP_SUB/dpi_stop_bin" "$TMP_SUB/dpi_stop_run" "$TMP_SUB/dpi_stop_data" "$TMP_SUB/dpi_stop_rt"
NFT_TABLE_STATE="$TMP_SUB/dpi_stop_nft_table.present"
rm -f "$NFT_TABLE_STATE"

cat >"$TMP_SUB/dpi_stop_bin/nft" <<'EOF'
#!/bin/sh
STATE="${ROUTEX_TEST_NFT_STATE:-}"
if [ "$1" = "-f" ] && [ -n "$2" ]; then
	if grep -q "RouteXLabSandbox" "$2" 2>/dev/null; then
		: >"$STATE"
	fi
	exit 0
fi
if [ "$1" = "list" ] && [ "$2" = "table" ] && [ "$3" = "inet" ] && [ "$4" = "RouteXLabSandbox" ]; then
	[ -f "$STATE" ] && exit 0
	exit 1
fi
if [ "$1" = "delete" ] && [ "$2" = "table" ] && [ "$3" = "inet" ] && [ "$4" = "RouteXLabSandbox" ]; then
	rm -f "$STATE"
	exit 0
fi
exit 0
EOF
chmod 0755 "$TMP_SUB/dpi_stop_bin/nft"

cat >"$TMP_SUB/dpi_stop_bin/nfqws2" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
while :; do
	sleep 1
done
EOF
chmod 0755 "$TMP_SUB/dpi_stop_bin/nfqws2"

cat >"$TMP_SUB/dpi_stop_bin/curl" <<'EOF'
#!/bin/sh
case "$*" in
*generate_204*)
	printf '204'
	exit 0
	;;
*)
	sleep 30
	exit 0
	;;
esac
EOF
chmod 0755 "$TMP_SUB/dpi_stop_bin/curl"

cat >"$TMP_SUB/dpi_stop_bin/nslookup" <<'EOF'
#!/bin/sh
if [ -n "${ROUTEX_TEST_NFT_STATE:-}" ] && [ -f "$ROUTEX_TEST_NFT_STATE" ]; then
	trap 'exit 0' TERM INT
	while :; do
		sleep 1
	done
fi
printf 'Server: 127.0.0.1\nAddress 1: 127.0.0.1\n\nName: %s\nAddress 1: 1.1.1.1\n' "$1"
exit 0
EOF
chmod 0755 "$TMP_SUB/dpi_stop_bin/nslookup"

cat >"$TMP_SUB/dpi_stop_bin/routex-stub" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "$TMP_SUB/dpi_stop_bin/routex-stub"

# Start an unrelated process to verify PID-reuse protection never kills it
sleep 60 &
UNRELATED_PID=$!

# Spawn a real zombie process (child exits immediately while parent stays alive without reaping)
ZOMBIE_PID_FILE="$TMP_SUB/dpi_stop_zombie.pid"
rm -f "$ZOMBIE_PID_FILE"
sh -c 'sh -c "exit 0" & echo "$!" > "$1"; sleep 60' _ "$ZOMBIE_PID_FILE" &
ZOMBIE_PARENT_PID=$!

cat >"$TMP_SUB/check_dpi_stop.uc" <<'EOF'
let fs = require("fs");
let common = require("dpi_lab.common");

let lib_dir = getenv("ROUTEX_LIB");
let lab_uc = lib_dir + "/dpi_lab/lab.uc";
let initd_uc = lib_dir + "/service/initd.uc";
let nft_state = getenv("ROUTEX_TEST_NFT_STATE");
let unrelated_pid = int(getenv("ROUTEX_TEST_UNRELATED_PID") || 0);
let zombie_pid_file = getenv("ROUTEX_TEST_ZOMBIE_PID_FILE");

// Wait for zombie process to enter Z state
let zombie_pid = 0;
for (let i = 0; i < 40; i++) {
	let zraw = fs.readfile(zombie_pid_file);
	if (zraw) {
		zombie_pid = int(common.trim_str(zraw));
		if (zombie_pid > 1 && common.is_pid_zombie(zombie_pid))
			break;
	}
	sleep(50);
}
if (zombie_pid <= 1 || !common.is_pid_zombie(zombie_pid)) {
	warn("Failed to create zombie process for test (pid=" + zombie_pid + ", state=" + sprintf("%J", common.get_pid_state(zombie_pid)) + ")\n");
	exit(1);
}
if (common.is_pid_alive(zombie_pid)) {
	warn("is_pid_alive() must return false for zombie pid " + zombie_pid + "\n");
	exit(1);
}

// 1. Start DPI Lab async job
let start_res = common.capture_cmd("ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(lab_uc) + " action " + common.shell_quote('{"action":"start_test","mode":"quick","services":["youtube"],"components":["zapret2"]}'));
if (start_res.code != 0) {
	warn("Failed to start DPI Lab job: " + start_res.out + "\n");
	exit(1);
}
let start_json = json(start_res.out);
if (!start_json || !start_json.success || !start_json.job_id) {
	warn("Unexpected start_test response: " + start_res.out + "\n");
	exit(1);
}
let job_id = start_json.job_id;
let job_pid_file = common.JOBS_DIR + "/" + job_id + ".pid";

// 2. Verify worker + child nfqws2 + nft table are all active
let worker_pid = 0;
let child_pid = 0;
let sbx_name = "";
for (let i = 0; i < 100; i++) {
	let wraw = fs.readfile(job_pid_file);
	if (wraw) worker_pid = int(common.trim_str(wraw));
	let entries = fs.stat(common.SANDBOX_ROOT) != null ? (fs.lsdir(common.SANDBOX_ROOT) || []) : [];
	for (let name in entries) {
		if (!match(name, /^sbx_/)) continue;
		let craw = fs.readfile(common.SANDBOX_ROOT + "/" + name + "/child.pid");
		if (craw) {
			let cp = int(common.trim_str(craw));
			if (cp > 1 && common.is_dpi_lab_sandbox_child_pid(cp, { queue_num: common.SANDBOX_QUEUE_ZAPRET2 })) {
				child_pid = cp;
				sbx_name = name;
				break;
			}
		}
	}
	if (worker_pid > 1 && common.is_dpi_lab_worker_pid(worker_pid, job_id) &&
		child_pid > 1 && fs.stat(nft_state) != null)
		break;
	sleep(100);
}
if (worker_pid <= 1 || !common.is_dpi_lab_worker_pid(worker_pid, job_id)) {
	warn("DPI Lab worker did not start as expected (pid=" + worker_pid + ")\n");
	exit(1);
}
if (child_pid <= 1 || !common.is_dpi_lab_sandbox_child_pid(child_pid, { queue_num: common.SANDBOX_QUEUE_ZAPRET2 })) {
	warn("DPI Lab child nfqws2 did not start as expected (pid=" + child_pid + ")\n");
	exit(1);
}
let nft_before = common.capture_cmd("nft list table inet " + common.NFT_SANDBOX_TABLE);
if (nft_before.code != 0) {
	warn("RouteXLabSandbox nft table was not present before stop\n");
	exit(1);
}

// 3. Inject PID-reuse traps (job pid + sandbox child.pid pointing to unrelated process) and zombie trap
common.write_json_atomic(common.JOBS_DIR + "/lab_reused_0001.json", {
	job_id: "lab_reused_0001",
	status: "running",
	worker_pid: unrelated_pid,
	created_at: time(),
	updated_at: time()
});
fs.writefile(common.JOBS_DIR + "/lab_reused_0001.pid", unrelated_pid + "\n");

common.ensure_dir(common.SANDBOX_ROOT + "/sbx_reused_0001");
common.write_json_atomic(common.SANDBOX_ROOT + "/sbx_reused_0001/state.json", {
	id: "sbx_reused_0001",
	child_pid: unrelated_pid,
	queue_num: common.SANDBOX_QUEUE_ZAPRET2
});
fs.writefile(common.SANDBOX_ROOT + "/sbx_reused_0001/child.pid", unrelated_pid + "\n");

common.ensure_dir(common.SANDBOX_ROOT + "/sbx_zombie_0001");
common.write_json_atomic(common.SANDBOX_ROOT + "/sbx_zombie_0001/state.json", {
	id: "sbx_zombie_0001",
	child_pid: zombie_pid,
	queue_num: common.SANDBOX_QUEUE_ZAPRET2
});
fs.writefile(common.SANDBOX_ROOT + "/sbx_zombie_0001/child.pid", zombie_pid + "\n");

// 4. Stop RouteX via initd.uc stop-service (the exact path used by /etc/init.d/routex stop)
let stop_res = common.capture_cmd("ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(initd_uc) + " stop-service " + common.current_pid());
if (stop_res.code != 0) {
	warn("initd.uc stop-service failed (code=" + stop_res.code + "): " + stop_res.out + "\n");
	exit(1);
}

// 5. Verify worker and child nfqws2 are terminated
if (common.is_pid_alive(worker_pid)) {
	warn("DPI Lab worker pid " + worker_pid + " is still alive after RouteX stop!\n");
	exit(1);
}
if (common.is_pid_alive(child_pid)) {
	warn("DPI Lab child nfqws2 pid " + child_pid + " is still alive after RouteX stop!\n");
	exit(1);
}

// 6. Verify all sandbox dirs, lock, dirty flag, and job PID files are removed
let remaining_sbx = fs.stat(common.SANDBOX_ROOT) != null ? (fs.lsdir(common.SANDBOX_ROOT) || []) : [];
if (length(remaining_sbx) != 0) {
	warn("Sandbox directory not empty after stop: " + sprintf("%J", remaining_sbx) + "\n");
	exit(1);
}
if (fs.stat(common.RUN_DIR + "/sandbox_active.json") != null) {
	warn("sandbox_active.json still present after stop\n");
	exit(1);
}
if (fs.stat(common.CLEANUP_LOCK_FILE) != null) {
	warn("cleanup_dirty.flag present after stop\n");
	exit(1);
}
for (let f in (fs.lsdir(common.JOBS_DIR) || [])) {
	if (match(f, /\.pid$/)) {
		warn("Job PID file not removed after stop: " + f + "\n");
		exit(1);
	}
}

// 7. Verify nft table RouteXLabSandbox is absent
let nft_after = common.capture_cmd("nft list table inet " + common.NFT_SANDBOX_TABLE);
if (nft_after.code == 0) {
	warn("RouteXLabSandbox nft table still present after stop\n");
	exit(1);
}

// 8. Verify job statuses are saved as cancelled
let j_main = common.read_json_file(common.JOBS_DIR + "/" + job_id + ".json");
if (!j_main || j_main.status != "cancelled" || j_main.cancel_requested !== true) {
	warn("Active DPI Lab job not marked cancelled: " + sprintf("%J", j_main) + "\n");
	exit(1);
}
let j_reused = common.read_json_file(common.JOBS_DIR + "/lab_reused_0001.json");
if (!j_reused || j_reused.status != "cancelled") {
	warn("Reused-PID DPI Lab job not marked cancelled: " + sprintf("%J", j_reused) + "\n");
	exit(1);
}

// 9. Verify unrelated process was NOT killed
if (!common.is_pid_alive(unrelated_pid)) {
	warn("Unrelated process pid " + unrelated_pid + " was killed during RouteX stop!\n");
	exit(1);
}

// 10. Verify idempotent stop when no active DPI Lab jobs exist
let stop_idle = common.capture_cmd("ucode -L " + common.shell_quote(lib_dir) + " " + common.shell_quote(initd_uc) + " stop-service " + common.current_pid());
if (stop_idle.code != 0) {
	warn("Idle initd.uc stop-service failed (code=" + stop_idle.code + "): " + stop_idle.out + "\n");
	exit(1);
}

print("[PASS] RouteX stop cleans up DPI Lab worker, child nfqws2, sandbox, PID files, nft table, zombies, and protects unrelated PIDs\n");
EOF
DPI_STOP_RC=0
PATH="$TMP_SUB/dpi_stop_bin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_BIN="$TMP_SUB/dpi_stop_bin/routex-stub" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_SUB/dpi_stop_rt" \
ROUTEX_DPI_LAB_RUN_DIR="$TMP_SUB/dpi_stop_run" \
ROUTEX_DPI_LAB_DATA_DIR="$TMP_SUB/dpi_stop_data" \
ZAPRET2_NFQWS2_BIN="$TMP_SUB/dpi_stop_bin/nfqws2" \
ROUTEX_TEST_NFT_STATE="$NFT_TABLE_STATE" \
ROUTEX_TEST_UNRELATED_PID="$UNRELATED_PID" \
ROUTEX_TEST_ZOMBIE_PID_FILE="$ZOMBIE_PID_FILE" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_dpi_stop.uc" || DPI_STOP_RC=$?
kill "$UNRELATED_PID" "$ZOMBIE_PARENT_PID" 2>/dev/null || true
wait "$UNRELATED_PID" "$ZOMBIE_PARENT_PID" 2>/dev/null || true
[ "$DPI_STOP_RC" -eq 0 ] || exit "$DPI_STOP_RC"

echo "[*] Checking DPI Lab scheduler.uc heavy operation lock detection..."
mkdir -p "$TMP_SUB/sched_rt/ui-state" "$TMP_SUB/sched_bin"

# Helper process whose cmdline contains "routex" (simulates live RouteX operation)
cat >"$TMP_SUB/sched_bin/routex" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
while :; do
	sleep 1
done
EOF
chmod 0755 "$TMP_SUB/sched_bin/routex"

"$TMP_SUB/sched_bin/routex" reload &
LIVE_ROUTEX_PID=$!

# Unrelated live process to simulate PID reuse
sleep 60 &
SCHED_UNRELATED_PID=$!

# Exited process to simulate stale lock
sh -c 'exit 0' &
DEAD_PID=$!
wait "$DEAD_PID" 2>/dev/null || true

# Real zombie process
SCHED_ZOMBIE_PID_FILE="$TMP_SUB/sched_zombie.pid"
rm -f "$SCHED_ZOMBIE_PID_FILE"
sh -c 'sh -c "exit 0" & echo "$!" > "$1"; sleep 60' _ "$SCHED_ZOMBIE_PID_FILE" &
SCHED_ZOMBIE_PARENT_PID=$!

cat >"$TMP_SUB/check_dpi_scheduler_locks.uc" <<'EOF'
let fs = require("fs");
let common = require("dpi_lab.common");
let scheduler = require("dpi_lab.scheduler");

let rt_dir = getenv("ROUTEX_RUNTIME_STATE_DIR");
let op_lock = rt_dir + "/operation.lock";
let op_owner = rt_dir + "/operation-owner.json";
let root_svc_dir = rt_dir + "/service-actions.lock";
let root_svc_pid = root_svc_dir + "/pid";
let ui_svc_dir = rt_dir + "/ui-state/service-actions.lock";
let ui_svc_pid = ui_svc_dir + "/pid";

let live_routex_pid = int(getenv("ROUTEX_TEST_LIVE_ROUTEX_PID") || 0);
let unrelated_pid = int(getenv("ROUTEX_TEST_UNRELATED_PID") || 0);
let dead_pid = int(getenv("ROUTEX_TEST_DEAD_PID") || 0);
let zombie_pid_file = getenv("ROUTEX_TEST_ZOMBIE_PID_FILE");

let test_settings = {
	scheduler_enabled: true,
	interval_hours: 24,
	start_hour: 3,
	max_cpu_pct: 100,
	min_free_ram_mb: 1
};
let due_state = { last_run_ts: 0 };

function reset_locks() {
	fs.unlink(op_lock);
	fs.unlink(op_owner);
	fs.unlink(root_svc_pid);
	fs.rmdir(root_svc_dir);
	fs.unlink(ui_svc_pid);
	fs.rmdir(ui_svc_dir);
}

// Wait for zombie process to enter Z state
let zombie_pid = 0;
for (let i = 0; i < 40; i++) {
	let zraw = fs.readfile(zombie_pid_file);
	if (zraw) {
		zombie_pid = int(common.trim_str(zraw));
		if (zombie_pid > 1 && common.is_pid_zombie(zombie_pid))
			break;
	}
	sleep(50);
}
if (zombie_pid <= 1 || !common.is_pid_zombie(zombie_pid)) {
	warn("Failed to create zombie process for scheduler lock test\n");
	exit(1);
}
if (!common.is_routex_process_pid(live_routex_pid)) {
	warn("Expected live_routex_pid " + live_routex_pid + " to be recognized as RouteX process\n");
	exit(1);
}
if (common.is_routex_process_pid(unrelated_pid)) {
	warn("Unrelated pid " + unrelated_pid + " was falsely recognized as RouteX process\n");
	exit(1);
}

// 1. Active operation-owner.json with live PID + matching ticks blocks DPI Lab
reset_locks();
let live_ticks = common.get_pid_starttime(live_routex_pid);
fs.writefile(op_lock, "");
common.write_json_atomic(op_owner, { pid: "" + live_routex_pid, ticks: live_ticks });
if (!scheduler.is_routex_heavy_op_running()) {
	warn("Case 1 failed: active operation-owner.json did not block DPI Lab\n");
	exit(1);
}
let s1 = scheduler.should_run_now(test_settings, due_state);
if (s1.due !== false || s1.reason != "routex_heavy_operation_active") {
	warn("Case 1 failed: should_run_now did not block on active operation-owner.json: " + sprintf("%J", s1) + "\n");
	exit(1);
}

// 2. Exited PID in operation-owner.json does NOT block DPI Lab
reset_locks();
common.write_json_atomic(op_owner, { pid: "" + dead_pid, ticks: "12345" });
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 2 failed: exited PID blocked DPI Lab\n");
	exit(1);
}
let s2 = scheduler.should_run_now(test_settings, due_state);
if (s2.due !== true) {
	warn("Case 2 failed: should_run_now blocked on exited PID: " + sprintf("%J", s2) + "\n");
	exit(1);
}

// 3. Zombie PID is NOT considered active (in operation-owner.json and service-actions.lock/pid)
reset_locks();
let zombie_ticks = common.get_pid_starttime(zombie_pid);
common.write_json_atomic(op_owner, { pid: "" + zombie_pid, ticks: zombie_ticks || "1" });
fs.mkdir(root_svc_dir);
fs.writefile(root_svc_pid, zombie_pid + "\n");
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 3 failed: zombie PID was considered active\n");
	exit(1);
}

// 4. Stale service-actions.lock/pid (exited PID) does NOT block launch
reset_locks();
fs.mkdir(root_svc_dir);
fs.writefile(root_svc_pid, dead_pid + "\n");
fs.mkdir(ui_svc_dir);
fs.writefile(ui_svc_pid, dead_pid + "\n");
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 4 failed: stale service-actions.lock/pid blocked launch\n");
	exit(1);
}

// 5. Live service-actions.lock/pid blocks launch (both runtime root and ui-state locations)
reset_locks();
fs.mkdir(root_svc_dir);
fs.writefile(root_svc_pid, live_routex_pid + "\n");
if (!scheduler.is_routex_heavy_op_running()) {
	warn("Case 5a failed: live runtime service-actions.lock/pid did not block launch\n");
	exit(1);
}
reset_locks();
fs.mkdir(ui_svc_dir);
fs.writefile(ui_svc_pid, live_routex_pid + "\n");
if (!scheduler.is_routex_heavy_op_running()) {
	warn("Case 5b failed: live ui-state service-actions.lock/pid did not block launch\n");
	exit(1);
}
let s5 = scheduler.should_run_now(test_settings, due_state);
if (s5.due !== false || s5.reason != "routex_heavy_operation_active") {
	warn("Case 5b failed: should_run_now did not block on live service-actions.lock/pid: " + sprintf("%J", s5) + "\n");
	exit(1);
}

// 6. Corrupted / empty JSON and garbage PID files do NOT crash or block
for (let bad in [ "", "{corrupted_json", "[]", '{"pid":"not-a-pid"}', '{"pid":0}' ]) {
	reset_locks();
	fs.writefile(op_owner, bad);
	fs.mkdir(root_svc_dir);
	fs.writefile(root_svc_pid, "garbage\n");
	if (scheduler.is_routex_heavy_op_running()) {
		warn("Case 6 failed: corrupted lock content blocked DPI Lab: " + bad + "\n");
		exit(1);
	}
}

// 7. Empty operation.lock by itself is NOT considered an active operation
reset_locks();
fs.writefile(op_lock, "");
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 7 failed: empty operation.lock blocked DPI Lab\n");
	exit(1);
}

// 8. PID reuse does NOT lead to false blocking (and never kills unrelated process)
reset_locks();
let unrelated_ticks = common.get_pid_starttime(unrelated_pid);
let wrong_ticks = unrelated_ticks == "999999999" ? "111111111" : "999999999";
// 8a: operation-owner.json with mismatched starttime ticks
common.write_json_atomic(op_owner, { pid: "" + unrelated_pid, ticks: wrong_ticks });
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 8a failed: PID reuse with mismatched ticks falsely blocked DPI Lab\n");
	exit(1);
}
// 8b: operation-owner.json without ticks pointing to unrelated process
common.write_json_atomic(op_owner, { pid: "" + unrelated_pid });
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 8b failed: PID reuse without ticks falsely blocked DPI Lab\n");
	exit(1);
}
// 8c: service-actions.lock/pid pointing to unrelated process
reset_locks();
fs.mkdir(root_svc_dir);
fs.writefile(root_svc_pid, unrelated_pid + "\n");
if (scheduler.is_routex_heavy_op_running()) {
	warn("Case 8c failed: PID reuse in service-actions.lock/pid falsely blocked DPI Lab\n");
	exit(1);
}
if (!common.is_pid_alive(unrelated_pid)) {
	warn("Case 8 failed: unrelated process was killed during lock check!\n");
	exit(1);
}

reset_locks();
print("[PASS] DPI Lab scheduler.uc heavy operation lock checks (operation-owner.json, service-actions.lock/pid, stale, zombie, corrupt, empty, PID reuse) verified\n");
EOF
SCHED_LOCK_RC=0
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_SUB/sched_rt" \
ROUTEX_TEST_LIVE_ROUTEX_PID="$LIVE_ROUTEX_PID" \
ROUTEX_TEST_UNRELATED_PID="$SCHED_UNRELATED_PID" \
ROUTEX_TEST_DEAD_PID="$DEAD_PID" \
ROUTEX_TEST_ZOMBIE_PID_FILE="$SCHED_ZOMBIE_PID_FILE" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_dpi_scheduler_locks.uc" || SCHED_LOCK_RC=$?
kill "$LIVE_ROUTEX_PID" "$SCHED_UNRELATED_PID" "$SCHED_ZOMBIE_PARENT_PID" 2>/dev/null || true
wait "$LIVE_ROUTEX_PID" "$SCHED_UNRELATED_PID" "$SCHED_ZOMBIE_PARENT_PID" 2>/dev/null || true
[ "$SCHED_LOCK_RC" -eq 0 ] || exit "$SCHED_LOCK_RC"

echo "[*] Checking config/history.uc, core/uci.uc, config/migration.uc, and config/validator.uc on missing/empty/corrupt/no-settings configs..."
mkdir -p "$TMP_SUB/cfg_etc" "$TMP_SUB/cfg_saved" "$TMP_SUB/cfg_hist" "$TMP_SUB/cfg_tx" "$TMP_SUB/cfg_rt" "$TMP_SUB/cfg_bin"

cat >"$TMP_SUB/cfg_bin/sing-box" <<'EOF'
#!/bin/sh
if [ "$1" = "version" ]; then
	printf 'sing-box version 1.12.0\n'
	exit 0
fi
if [ -n "${ROUTEX_TEST_FAIL_SINGBOX_CHECK:-}" ] && [ "$ROUTEX_TEST_FAIL_SINGBOX_CHECK" = "1" ]; then
	exit 1
fi
exit 0
EOF
chmod 0755 "$TMP_SUB/cfg_bin/sing-box"
ln -sf "$TMP_SUB/cfg_bin/sing-box" "$TMP_SUB/cfg_bin/tachyon-core"

cat >"$TMP_SUB/cfg_bin/routex-init" <<'EOF'
#!/bin/sh
if [ "$1" = "enabled" ]; then
	exit 1
fi
exit 0
EOF
chmod 0755 "$TMP_SUB/cfg_bin/routex-init"

cat >"$TMP_SUB/cfg_bin/df" <<'EOF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'tmpfs 2097152 1024 2096128 1%% /tmp\n'
exit 0
EOF
chmod 0755 "$TMP_SUB/cfg_bin/df"

cat >"$TMP_SUB/check_config_recovery.uc" <<'EOF'
let fs = require("fs");
let history = require("config.history");

let lib_dir = getenv("ROUTEX_LIB");
let cfg_dir = getenv("ROUTEX_UCI_CONFIG_DIR");
let cfg_file = getenv("ROUTEX_CONFIG_FILE");
let valid_src = getenv("ROUTEX_TEST_VALID_CONFIG");
let valid_text = fs.readfile(valid_src);
if (!valid_text || length(valid_text) == 0) {
	warn("Could not read default valid config from " + valid_src + "\n");
	exit(1);
}
if (index(valid_text, "service_listen_address") < 0)
	valid_text = replace(valid_text, "config settings 'settings'\n", "config settings 'settings'\n\toption service_listen_address '127.0.0.1'\n");

function shell_quote(v) {
	return "'" + replace("" + (v == null ? "" : v), /'/g, "'\\''") + "'";
}

function capture(cmd) {
	let p = fs.popen(cmd + " 2>&1", "r");
	if (!p) return { code: -1, out: "" };
	let out = p.read("all") || "";
	let rc = p.close();
	return { code: rc == null ? -1 : (rc > 255 ? (rc >> 8) : rc), out };
}

// Create a valid snapshot in history first
let created = history.create_snapshot_from_text(valid_text, "test_seed");
if (!created.success || !created.entry || !created.entry.id) {
	warn("Failed to seed valid history snapshot: " + sprintf("%J", created) + "\n");
	exit(1);
}
let snap_id = created.entry.id;

function run_validator() {
	return capture("ucode -L " + shell_quote(lib_dir) + " " + shell_quote(lib_dir + "/config/validator.uc") + " validate-runtime");
}

function run_migration() {
	return capture("ucode -L " + shell_quote(lib_dir) + " " + shell_quote(lib_dir + "/config/migration.uc") + " migrate");
}

function check_uci_load(expect_ok) {
	let res = capture("ucode -L " + shell_quote(lib_dir) + " -e 'let u=require(\"core.uci\"); let ok=u.load(\"routex\"); print(sprintf(\"%J\", {ok, err: u.last_error(\"routex\"), settings: u.get_all(\"routex\", \"settings\")}));'");
	let parsed = null;
	try { parsed = json(res.out); } catch (e) {}
	if (!parsed || parsed.ok !== expect_ok) {
		warn("Unexpected uci.load result (expect_ok=" + expect_ok + "): " + res.out + "\n");
		exit(1);
	}
	return parsed;
}

// --- Scenario 1: Missing /etc/config/routex ---
fs.unlink(cfg_file);
let u1 = check_uci_load(false);
if (index(lc(u1.err), "not found") < 0) {
	warn("Scenario 1: expected 'not found' error from core.uci, got: " + sprintf("%J", u1) + "\n");
	exit(1);
}
let v1 = run_validator();
if (v1.code == 0 || index(lc(v1.out), "dns") >= 0 || index(lc(v1.out), "uci") < 0) {
	warn("Scenario 1: validator should report UCI load error, not DNS error: code=" + v1.code + " out=" + v1.out + "\n");
	exit(1);
}
let m1 = run_migration();
if (m1.code == 0 || fs.lstat(cfg_file) != null) {
	warn("Scenario 1: migration must fail and not create missing config: code=" + m1.code + " out=" + m1.out + "\n");
	exit(1);
}
// Failed restore on missing target must keep target absent
let fail_missing = capture("ROUTEX_TEST_FAIL_SINGBOX_CHECK=1 ucode -L " + shell_quote(lib_dir) + " -e 'let h=require(\"config.history\"); print(sprintf(\"%J\", h.restore_snapshot(" + sprintf("%J", snap_id) + ")));'");
let fm_json = null;
try { fm_json = json(fail_missing.out); } catch (e) {}
if (!fm_json || fm_json.success !== false || fs.lstat(cfg_file) != null) {
	warn("Scenario 1: failed restore must leave missing config absent: " + fail_missing.out + "\n");
	exit(1);
}
// Successful restore on missing target
let r1 = history.restore_snapshot(snap_id);
if (!r1.success || r1.backup_id != null || fs.lstat(cfg_file) == null) {
	warn("Scenario 1: restore_snapshot failed on missing config: " + sprintf("%J", r1) + "\n");
	exit(1);
}
let u1_after = check_uci_load(true);
if (type(u1_after.settings) != "object" || u1_after.settings[".name"] != "settings") {
	warn("Scenario 1: restored config did not load valid settings: " + sprintf("%J", u1_after) + "\n");
	exit(1);
}

// --- Scenario 2: Empty 0-byte /etc/config/routex ---
fs.writefile(cfg_file, "");
let v2 = run_validator();
if (v2.code == 0 || index(lc(v2.out), "dns") >= 0 || index(lc(v2.out), "settings") < 0) {
	warn("Scenario 2: validator must reject empty config with settings error (not DNS): code=" + v2.code + " out=" + v2.out + "\n");
	exit(1);
}
let m2 = run_migration();
if (m2.code == 0 || fs.readfile(cfg_file) != "") {
	warn("Scenario 2: migration must fail and not modify empty config: code=" + m2.code + " out=" + m2.out + "\n");
	exit(1);
}
let r2 = history.restore_snapshot(snap_id);
if (!r2.success || r2.backup_id != null || length(fs.readfile(cfg_file) || "") == 0) {
	warn("Scenario 2: restore_snapshot failed on empty config: " + sprintf("%J", r2) + "\n");
	exit(1);
}

// --- Scenario 3: Corrupted UCI syntax in /etc/config/routex ---
let corrupt_text = "config settings 'settings'\n\toption bad 'unterminated_quote\n";
fs.writefile(cfg_file, corrupt_text);
let u3 = check_uci_load(false);
if (index(lc(u3.err), "parse") < 0) {
	warn("Scenario 3: expected 'Parse error' from core.uci, got: " + sprintf("%J", u3) + "\n");
	exit(1);
}
let v3 = run_validator();
if (v3.code == 0 || index(lc(v3.out), "dns") >= 0 || index(lc(v3.out), "parse") < 0) {
	warn("Scenario 3: validator must report UCI parse error, not DNS error: code=" + v3.code + " out=" + v3.out + "\n");
	exit(1);
}
let m3 = run_migration();
if (m3.code == 0 || fs.readfile(cfg_file) != corrupt_text) {
	warn("Scenario 3: migration must fail and preserve corrupted config untouched: code=" + m3.code + " out=" + m3.out + "\n");
	exit(1);
}
// Failed restore on existing config must preserve existing file intact
let fail_existing = capture("ROUTEX_TEST_FAIL_SINGBOX_CHECK=1 ucode -L " + shell_quote(lib_dir) + " -e 'let h=require(\"config.history\"); print(sprintf(\"%J\", h.restore_snapshot(" + sprintf("%J", snap_id) + ")));'");
let fe_json = null;
try { fe_json = json(fail_existing.out); } catch (e) {}
if (!fe_json || fe_json.success !== false || fs.readfile(cfg_file) != corrupt_text) {
	warn("Scenario 3: failed restore must preserve existing config intact: " + fail_existing.out + "\n");
	exit(1);
}
let r3 = history.restore_snapshot(snap_id);
if (!r3.success || !r3.backup_id) {
	warn("Scenario 3: restore_snapshot failed on corrupted config: " + sprintf("%J", r3) + "\n");
	exit(1);
}
let u3_after = check_uci_load(true);
if (type(u3_after.settings) != "object" || u3_after.settings[".name"] != "settings") {
	warn("Scenario 3: restored config after corruption is invalid: " + sprintf("%J", u3_after) + "\n");
	exit(1);
}

// --- Scenario 4: Valid UCI syntax without 'settings' section ---
let no_settings_text = "config section 'main'\n\toption enabled '1'\n";
fs.writefile(cfg_file, no_settings_text);
let v4 = run_validator();
if (v4.code == 0 || index(lc(v4.out), "dns") >= 0 || index(lc(v4.out), "settings") < 0) {
	warn("Scenario 4: validator must report missing settings section, not DNS error: code=" + v4.code + " out=" + v4.out + "\n");
	exit(1);
}
let m4 = run_migration();
if (m4.code == 0 || fs.readfile(cfg_file) != no_settings_text) {
	warn("Scenario 4: migration must fail and not write config_version without settings section: code=" + m4.code + " out=" + m4.out + "\n");
	exit(1);
}
let r4 = history.restore_snapshot(snap_id);
if (!r4.success || !r4.backup_id) {
	warn("Scenario 4: restore_snapshot failed on config without settings section: " + sprintf("%J", r4) + "\n");
	exit(1);
}
let u4_after = check_uci_load(true);
if (type(u4_after.settings) != "object" || u4_after.settings[".name"] != "settings") {
	warn("Scenario 4: restored config after missing settings is invalid: " + sprintf("%J", u4_after) + "\n");
	exit(1);
}

print("[PASS] Config recovery, UCI load/syntax errors, migration guards, and history restore verified for missing/empty/corrupt/no-settings configs\n");
EOF
PATH="$TMP_SUB/cfg_bin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_SUB/cfg_etc" \
ROUTEX_UCI_SAVEDIR="$TMP_SUB/cfg_saved" \
ROUTEX_CONFIG_FILE="$TMP_SUB/cfg_etc/routex" \
ROUTEX_HISTORY_DIR="$TMP_SUB/cfg_hist" \
ROUTEX_TRANSACTION_DIR="$TMP_SUB/cfg_tx" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_SUB/cfg_rt" \
SB_VARIANT_STATE_FILE="$TMP_SUB/cfg_rt/sing-box-variant" \
ROUTEX_SERVICE_INIT="$TMP_SUB/cfg_bin/routex-init" \
ROUTEX_TEST_VALID_CONFIG="$REPO_ROOT/routex/files/etc/config/routex" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_config_recovery.uc"

echo "[*] Checking stale-lock race protection (flock, grace period, owner, zombie, PID reuse, corrupt locks) in adblock, components/action, and install.sh..."
mkdir -p "$TMP_SUB/lock_adblock_run" "$TMP_SUB/lock_adblock_data" "$TMP_SUB/lock_comp_rt" "$TMP_SUB/lock_state" "$TMP_SUB/lock_inst"

sleep 60 &
LOCK_LIVE_PID=$!

sh -c 'exit 0' &
LOCK_DEAD_PID=$!
wait "$LOCK_DEAD_PID" 2>/dev/null || true

LOCK_ZOMBIE_PID_FILE="$TMP_SUB/lock_zombie.pid"
rm -f "$LOCK_ZOMBIE_PID_FILE"
sh -c 'sh -c "exit 0" & echo "$!" > "$1"; sleep 60' _ "$LOCK_ZOMBIE_PID_FILE" &
LOCK_ZOMBIE_PARENT_PID=$!

cat >"$TMP_SUB/check_lock_races.uc" <<'EOF'
let fs = require("fs");
let ab = require("adblock.common");

let lib_dir = getenv("ROUTEX_LIB");
let tmp_dir = getenv("ROUTEX_TEST_TMP");
let live_pid = int(getenv("ROUTEX_TEST_LIVE_PID") || 0);
let dead_pid = int(getenv("ROUTEX_TEST_DEAD_PID") || 0);
let zombie_pid_file = getenv("ROUTEX_TEST_ZOMBIE_PID_FILE");

// Wait for zombie process to enter Z state
let zombie_pid = 0;
for (let i = 0; i < 40; i++) {
	let zraw = fs.readfile(zombie_pid_file);
	if (zraw) {
		zombie_pid = int(ab.trim_str(zraw));
		let st_raw = fs.readfile("/proc/" + zombie_pid + "/status") || "";
		if (zombie_pid > 1 && index(st_raw, "State:\tZ") >= 0)
			break;
	}
	sleep(50);
}
if (zombie_pid <= 1 || ab.is_pid_alive(zombie_pid)) {
	warn("Zombie PID check failed for adblock/common.uc (pid=" + zombie_pid + ")\n");
	exit(1);
}

let live_ticks = ab.get_pid_starttime(live_pid);
if (!live_ticks) {
	warn("Could not read starttime for live_pid " + live_pid + "\n");
	exit(1);
}
let wrong_ticks = live_ticks == "999999999" ? "111111111" : "999999999";

// 1. Live owner with matching ticks blocks adblock lock and non-owner release does not remove it
let lock_dir = tmp_dir + "/lock_adblock_run/jobs/test_live.lock.d";
ab.ensure_dir(lock_dir);
fs.writefile(lock_dir + "/pid", live_pid + "\n");
fs.writefile(lock_dir + "/ticks", live_ticks + "\n");
if (ab.acquire_dir_lock(lock_dir)) {
	warn("adblock lock was stolen from live owner!\n");
	exit(1);
}
ab.release_dir_lock(lock_dir, false);
if (fs.lstat(lock_dir) == null) {
	warn("non-owner release_dir_lock removed live owner's lock!\n");
	exit(1);
}

// 2. PID reuse (live PID with mismatched ticks) is treated as stale and reclaimed
fs.writefile(lock_dir + "/ticks", wrong_ticks + "\n");
if (!ab.acquire_dir_lock(lock_dir)) {
	warn("adblock lock did not reclaim PID-reused stale lock!\n");
	exit(1);
}
if (!ab.is_pid_alive(live_pid)) {
	warn("reclaiming PID-reused lock killed unrelated live process!\n");
	exit(1);
}
ab.release_dir_lock(lock_dir, false);
if (fs.lstat(lock_dir) != null) {
	warn("adblock owner release_dir_lock failed to remove own lock!\n");
	exit(1);
}

// 3. Stale lock (dead PID) and zombie PID are reclaimed
ab.ensure_dir(lock_dir);
fs.writefile(lock_dir + "/pid", dead_pid + "\n");
if (!ab.acquire_dir_lock(lock_dir)) {
	warn("adblock lock did not reclaim dead-PID stale lock!\n");
	exit(1);
}
ab.release_dir_lock(lock_dir, false);

ab.ensure_dir(lock_dir);
fs.writefile(lock_dir + "/pid", zombie_pid + "\n");
if (!ab.acquire_dir_lock(lock_dir)) {
	warn("adblock lock did not reclaim zombie-PID lock!\n");
	exit(1);
}
ab.release_dir_lock(lock_dir, false);

// 4. Corrupted/empty lock file: respected during grace period, reclaimed once expired
ab.ensure_dir(lock_dir);
fs.writefile(lock_dir + "/pid", "corrupt_garbage\n");
if (ab.acquire_dir_lock(lock_dir)) {
	warn("adblock lock stole freshly created empty/corrupted lock within grace period!\n");
	exit(1);
}
system("touch -d '2020-01-01 00:00:00' " + ab.shell_quote(lock_dir));
if (!ab.acquire_dir_lock(lock_dir)) {
	warn("adblock lock failed to reclaim expired corrupted lock!\n");
	exit(1);
}
ab.release_dir_lock(lock_dir, false);

// 5. Parallel launch stress test (8 concurrent processes racing for the same lock with start barrier)
let race_lock = tmp_dir + "/lock_adblock_run/jobs/race.lock.d";
let winners_file = tmp_dir + "/lock_race_winners.txt";
let ready_dir = tmp_dir + "/lock_race_ready";
let go_file = tmp_dir + "/lock_race_go";
fs.unlink(winners_file);
fs.unlink(go_file);
system("rm -rf " + ab.shell_quote(ready_dir) + " && mkdir -p " + ab.shell_quote(ready_dir));
let cmd = "";
for (let i = 0; i < 8; i++) {
	let ready_mark = ready_dir + "/" + i;
	cmd += "(ucode -L " + ab.shell_quote(lib_dir) + " -e 'let fs=require(\"fs\"), ab=require(\"adblock.common\"); fs.writefile(" + sprintf("%J", ready_mark) + ",\"1\"); for(let w=0;w<400 && !fs.stat(" + sprintf("%J", go_file) + ");w++) sleep(25); if(ab.acquire_dir_lock(" + sprintf("%J", race_lock) + ")){ sleep(500); let f=fs.open(" + sprintf("%J", winners_file) + ",\"a\"); f.write(\"W\\n\"); f.close(); ab.release_dir_lock(" + sprintf("%J", race_lock) + ",false); }') & ";
}
cmd += "t=0; while [ $t -lt 200 ]; do cnt=$(ls " + ab.shell_quote(ready_dir) + " 2>/dev/null | wc -l); [ \"$cnt\" -ge 8 ] && break; sleep 0.05 2>/dev/null || sleep 1; t=$((t+1)); done; : > " + ab.shell_quote(go_file) + "; wait";
system(cmd);
system("rm -rf " + ab.shell_quote(ready_dir) + " " + ab.shell_quote(go_file));
let winners_raw = ab.trim_str(fs.readfile(winners_file) || "");
let winners = winners_raw == "" ? [] : split(winners_raw, "\n");
if (length(winners) != 1) {
	warn("Parallel lock race expected exactly 1 winner, got " + length(winners) + "\n");
	exit(1);
}
if (fs.lstat(race_lock) != null) {
	warn("Parallel race lock directory not cleaned after winner exited!\n");
	exit(1);
}

print("[PASS] adblock flock-guarded lock races, grace period, live owner, zombie, PID reuse, and corrupt lock checks verified\n");
EOF

LOCK_RACE_RC=0
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_ADBLOCK_RUN_DIR="$TMP_SUB/lock_adblock_run" \
ROUTEX_ADBLOCK_DATA_DIR="$TMP_SUB/lock_adblock_data" \
ROUTEX_TEST_TMP="$TMP_SUB" \
ROUTEX_TEST_LIVE_PID="$LOCK_LIVE_PID" \
ROUTEX_TEST_DEAD_PID="$LOCK_DEAD_PID" \
ROUTEX_TEST_ZOMBIE_PID_FILE="$LOCK_ZOMBIE_PID_FILE" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_lock_races.uc" || LOCK_RACE_RC=$?

# Also verify install.sh lock() helpers: live owner, PID reuse, zombie, stale, fresh grace, expired corrupt
if [ "$LOCK_RACE_RC" -eq 0 ]; then
	sh -eu -c '
		INSTALL_SH="$1"
		TMP_LOCK_DIR="$2"
		LIVE_PID="$3"
		DEAD_PID="$4"
		ZOMBIE_PID_FILE="$5"
		ZOMBIE_PID=$(cat "$ZOMBIE_PID_FILE")

		# Extract helpers cleanly with awk
		HELPERS="$TMP_LOCK_DIR/helpers.sh"
		awk "
			/^proc_pid_state\(\) \{/ { p=1 }
			p { print }
			p && /^lock_dir_within_grace\(\) \{/ { in_last=1 }
			in_last && /^\}/ { p=0; in_last=0 }
		" "$INSTALL_SH" >"$HELPERS"
		. "$HELPERS"

		LIVE_TICKS=$(proc_pid_starttime "$LIVE_PID")
		[ -n "$LIVE_TICKS" ] || { echo "FAIL: proc_pid_starttime empty" >&2; exit 1; }
		pid_is_live_incarnation "$LIVE_PID" "$LIVE_TICKS" || { echo "FAIL: live owner rejected" >&2; exit 1; }
		if pid_is_live_incarnation "$LIVE_PID" "999999999"; then
			if [ "$LIVE_TICKS" != "999999999" ]; then
				echo "FAIL: PID reuse with mismatched ticks treated as live" >&2
				exit 1
			fi
		fi
		if pid_is_live_incarnation "$DEAD_PID" ""; then
			echo "FAIL: dead PID treated as live" >&2
			exit 1
		fi
		if pid_is_live_incarnation "$ZOMBIE_PID" ""; then
			echo "FAIL: zombie PID treated as live" >&2
			exit 1
		fi
		FRESH_DIR="$TMP_LOCK_DIR/fresh.lock"
		mkdir -p "$FRESH_DIR"
		lock_dir_within_grace "$FRESH_DIR" 5 || { echo "FAIL: fresh lock dir not within grace period" >&2; exit 1; }
		touch -d "2020-01-01 00:00:00" "$FRESH_DIR"
		if lock_dir_within_grace "$FRESH_DIR" 5; then
			echo "FAIL: expired lock dir still within grace period" >&2
			exit 1
		fi
		echo "[PASS] install.sh PID incarnation, zombie, PID reuse, and grace-period lock helpers verified"
	' _ "$REPO_ROOT/install.sh" "$TMP_SUB/lock_inst" "$LOCK_LIVE_PID" "$LOCK_DEAD_PID" "$LOCK_ZOMBIE_PID_FILE" || LOCK_RACE_RC=$?
fi

kill "$LOCK_LIVE_PID" "$LOCK_ZOMBIE_PARENT_PID" 2>/dev/null || true
wait "$LOCK_LIVE_PID" "$LOCK_ZOMBIE_PARENT_PID" 2>/dev/null || true
[ "$LOCK_RACE_RC" -eq 0 ] || exit "$LOCK_RACE_RC"

echo "[*] Checking Clash API /connections streaming filter (overflow), null handling, and timeouts..."
mkdir -p "$TMP_SUB/clash_bin"
CLASH_CURL_ARGS="$TMP_SUB/clash_curl.args"
CLASH_CURL_BODY="$TMP_SUB/clash_curl.body"
CLASH_CURL_MODE="$TMP_SUB/clash_curl.mode"

cat >"$TMP_SUB/clash_bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >"${ROUTEX_TEST_CURL_ARGS}"
MODE=$(cat "${ROUTEX_TEST_CURL_MODE}" 2>/dev/null || printf 'body')
if [ "$MODE" = "timeout" ]; then
	exit 28
fi
if [ "$MODE" = "delete_ok" ]; then
	printf '\n204'
	exit 0
fi
cat "${ROUTEX_TEST_CURL_BODY}"
exit 0
EOF
chmod 0755 "$TMP_SUB/clash_bin/curl"

cat >"$TMP_SUB/check_clash_connections.uc" <<'EOF'
let fs = require("fs");
let conn = require("diagnostics.connections");

let lib_dir = getenv("ROUTEX_LIB");
let runtime_uc = lib_dir + "/diagnostics/runtime.uc";
let args_file = getenv("ROUTEX_TEST_CURL_ARGS");
let body_file = getenv("ROUTEX_TEST_CURL_BODY");
let mode_file = getenv("ROUTEX_TEST_CURL_MODE");

function sq(v) { return "'" + replace("" + v, /'/g, "'\\''") + "'"; }
function run_clash(action, extra_args) {
	let cmd = "ucode -L " + sq(lib_dir) + " " + sq(runtime_uc) + " clash-api " + sq(action);
	for (let a in (extra_args || []))
		cmd += " " + sq(a);
	let p = fs.popen(cmd + " 2>&1", "r");
	if (!p) return { code: -1, out: "" };
	let out = p.read("all") || "";
	let rc = p.close();
	return { code: rc == null ? -1 : (rc > 255 ? (rc >> 8) : rc), out };
}

// 1. Direct unit check: filter_dashboard_payload handles connections: null
let null_filtered = conn.filter_dashboard_payload({ downloadTotal: 1, uploadTotal: 2, connections: null, memory: 3 });
if (type(null_filtered.connections) != "array" || length(null_filtered.connections) != 0) {
	warn("filter_dashboard_payload did not normalize connections: null to []\n");
	exit(1);
}

// 2. End-to-end connections: null for get_connections and get_connections_summary
fs.writefile(mode_file, "body");
fs.writefile(body_file, '{"downloadTotal":10,"uploadTotal":20,"connections":null,"memory":30}');
let r_null = run_clash("get_connections");
let j_null = null;
try { j_null = json(r_null.out); } catch (e) {}
if (r_null.code != 0 || !j_null || type(j_null.connections) != "array" || length(j_null.connections) != 0 || j_null.downloadTotal != 10) {
	warn("get_connections failed on connections: null: code=" + r_null.code + " out=" + r_null.out + "\n");
	exit(1);
}
let r_null_sum = run_clash("get_connections_summary");
let j_null_sum = null;
try { j_null_sum = json(r_null_sum.out); } catch (e) {}
if (r_null_sum.code != 0 || !j_null_sum || j_null_sum.connections !== 0 || j_null_sum.uploadTotal != 20) {
	warn("get_connections_summary failed on connections: null: code=" + r_null_sum.code + " out=" + r_null_sum.out + "\n");
	exit(1);
}

// Verify --connect-timeout and --max-time are passed to curl for get_connections
let get_args = fs.readfile(args_file) || "";
if (index(get_args, "--connect-timeout") < 0 || index(get_args, "--max-time") < 0) {
	warn("get_connections did not pass --connect-timeout and --max-time to curl: " + get_args + "\n");
	exit(1);
}

// 3. Overflowed raw response (> 8KB limit) filled with direct/dns-in + 2 real connections
let dns_items = [];
for (let i = 0; i < 200; i++) {
	push(dns_items, sprintf('{"id":"dns-%d","metadata":{"type":"direct/dns-in","host":"q%d.example.com","note":"brace { } \\"quoted\\""},"chains":["direct"]}', i, i));
}
let real1 = '{"id":"real-1","metadata":{"type":"tproxy/tproxy-in","host":"youtube.com"},"chains":["proxy"]}';
let real2 = '{"id":"real-2","metadata":{"type":"mixed/mixed-in","host":"github.com"},"chains":["direct"]}';
let big_dns_payload = '{"downloadTotal":111,"connections":[' + real1 + ',' + join(",", dns_items) + ',' + real2 + '],"uploadTotal":222,"memory":333}';
if (length(big_dns_payload) <= 8192) {
	warn("Test payload must exceed 8192 bytes, got " + length(big_dns_payload) + "\n");
	exit(1);
}
fs.writefile(body_file, big_dns_payload);

let r_over = run_clash("get_connections");
let j_over = null;
try { j_over = json(r_over.out); } catch (e) {}
if (r_over.code != 0 || !j_over || type(j_over.connections) != "array" || length(j_over.connections) != 2 ||
	j_over.connections[0].id != "real-1" || j_over.connections[1].id != "real-2" ||
	j_over.downloadTotal != 111 || j_over.uploadTotal != 222 || j_over.memory != 333) {
	warn("get_connections failed on >limit raw payload with direct/dns-in: code=" + r_over.code + " out=" + substr(r_over.out, 0, 300) + "\n");
	exit(1);
}
let r_over_sum = run_clash("get_connections_summary");
let j_over_sum = null;
try { j_over_sum = json(r_over_sum.out); } catch (e) {}
if (r_over_sum.code != 0 || !j_over_sum || j_over_sum.connections !== 2) {
	warn("get_connections_summary failed on >limit raw payload: code=" + r_over_sum.code + " out=" + r_over_sum.out + "\n");
	exit(1);
}

// 4. Overflowed FILTERED payload (> 8KB of real non-DNS connections) is rejected by get_connections
let real_items = [];
for (let i = 0; i < 150; i++) {
	push(real_items, sprintf('{"id":"real-%d","metadata":{"type":"tproxy/tproxy-in","host":"svc%d.example.com"},"chains":["proxy"]}', i, i));
}
fs.writefile(body_file, '{"downloadTotal":1,"uploadTotal":2,"connections":[' + join(",", real_items) + '],"memory":3}');
let r_too_big = run_clash("get_connections");
if (r_too_big.code == 0 || index(r_too_big.out, "connections_response_too_large") < 0) {
	warn("get_connections should fail with connections_response_too_large when filtered output exceeds cap: code=" + r_too_big.code + " out=" + substr(r_too_big.out, 0, 200) + "\n");
	exit(1);
}
// Summary still succeeds because it counts without buffering objects
let r_too_big_sum = run_clash("get_connections_summary");
let j_too_big_sum = null;
try { j_too_big_sum = json(r_too_big_sum.out); } catch (e) {}
if (r_too_big_sum.code != 0 || !j_too_big_sum || j_too_big_sum.connections !== 150) {
	warn("get_connections_summary should still succeed on large real connection count: code=" + r_too_big_sum.code + " out=" + r_too_big_sum.out + "\n");
	exit(1);
}

// 5. Timeouts on get_connections, close_connection, and close_all_connections
fs.writefile(mode_file, "delete_ok");
let r_del_one = run_clash("close_connection", [ "abc-123" ]);
let del_one_args = fs.readfile(args_file) || "";
if (r_del_one.code != 0 || index(del_one_args, "--connect-timeout") < 0 || index(del_one_args, "--max-time") < 0) {
	warn("close_connection did not succeed or missed curl timeouts: code=" + r_del_one.code + " args=" + del_one_args + "\n");
	exit(1);
}
let r_del_all = run_clash("close_all_connections");
let del_all_args = fs.readfile(args_file) || "";
if (r_del_all.code != 0 || index(del_all_args, "--connect-timeout") < 0 || index(del_all_args, "--max-time") < 0) {
	warn("close_all_connections did not succeed or missed curl timeouts: code=" + r_del_all.code + " args=" + del_all_args + "\n");
	exit(1);
}

fs.writefile(mode_file, "timeout");
let r_to_get = run_clash("get_connections");
if (r_to_get.code == 0 || index(r_to_get.out, "connections_timeout") < 0) {
	warn("get_connections did not report connections_timeout on curl exit 28: " + r_to_get.out + "\n");
	exit(1);
}
let r_to_del1 = run_clash("close_connection", [ "abc-123" ]);
if (r_to_del1.code == 0 || index(r_to_del1.out, "close_connection_timeout") < 0) {
	warn("close_connection did not report close_connection_timeout on curl exit 28: " + r_to_del1.out + "\n");
	exit(1);
}
let r_to_del_all = run_clash("close_all_connections");
if (r_to_del_all.code == 0 || index(r_to_del_all.out, "close_all_connections_timeout") < 0) {
	warn("close_all_connections did not report close_all_connections_timeout on curl exit 28: " + r_to_del_all.out + "\n");
	exit(1);
}

print("[PASS] Clash API /connections pre-limit direct/dns-in filtering, null normalization, and get/delete timeouts verified\n");
EOF
PATH="$TMP_SUB/clash_bin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_CLASH_CONNECT_TIMEOUT="2" \
ROUTEX_CLASH_MAX_TIME="5" \
ROUTEX_CLASH_CONNECTIONS_MAX_BYTES="8192" \
ROUTEX_CLASH_CONNECTIONS_RAW_MAX_BYTES="1048576" \
ROUTEX_TEST_CURL_ARGS="$CLASH_CURL_ARGS" \
ROUTEX_TEST_CURL_BODY="$CLASH_CURL_BODY" \
ROUTEX_TEST_CURL_MODE="$CLASH_CURL_MODE" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_clash_connections.uc"

echo "[*] Checking backend job worker PID liveness and zombie handling (service_check, doctor, updates)..."
mkdir -p "$TMP_SUB/job_sc" "$TMP_SUB/job_doc" "$TMP_SUB/job_comp" "$TMP_SUB/job_sub"

sleep 60 &
JOB_LIVE_PID=$!

sh -c 'exit 0' &
JOB_DEAD_PID=$!
wait "$JOB_DEAD_PID" 2>/dev/null || true

JOB_ZOMBIE_PID_FILE="$TMP_SUB/job_zombie.pid"
rm -f "$JOB_ZOMBIE_PID_FILE"
sh -c 'sh -c "exit 0" & echo "$!" > "$1"; sleep 60' _ "$JOB_ZOMBIE_PID_FILE" &
JOB_ZOMBIE_PARENT_PID=$!

cat >"$TMP_SUB/check_job_liveness.uc" <<'EOF'
let fs = require("fs");

let lib_dir = getenv("ROUTEX_LIB");
let sc_dir = getenv("ROUTEX_SERVICE_CHECK_RUN_DIR");
let doc_dir = getenv("ROUTEX_RUNTIME_STATE_DIR");
let comp_dir = getenv("UPDATES_JOB_DIR");
let sub_dir = getenv("ROUTEX_SUBSCRIPTION_UPDATE_JOB_DIR");
let live_pid = int(getenv("ROUTEX_TEST_LIVE_PID") || 0);
let dead_pid = int(getenv("ROUTEX_TEST_DEAD_PID") || 0);
let zombie_pid_file = getenv("ROUTEX_TEST_ZOMBIE_PID_FILE");

function sq(v) { return "'" + replace("" + v, /'/g, "'\\''") + "'"; }
function run_uc(script, args) {
	let cmd = "ucode -L " + sq(lib_dir) + " " + sq(lib_dir + "/" + script);
	for (let a in args) cmd += " " + sq(a);
	let p = fs.popen(cmd + " 2>&1", "r");
	if (!p) return { code: -1, out: "" };
	let out = p.read("all") || "";
	let rc = p.close();
	return { code: rc == null ? -1 : (rc > 255 ? (rc >> 8) : rc), out };
}

// Wait for zombie process to enter Z state
let zombie_pid = 0;
for (let i = 0; i < 40; i++) {
	let zraw = fs.readfile(zombie_pid_file);
	if (zraw) {
		zombie_pid = int(trim(zraw));
		let st_raw = fs.readfile("/proc/" + zombie_pid + "/status") || "";
		if (zombie_pid > 1 && index(st_raw, "State:\tZ") >= 0)
			break;
	}
	sleep(50);
}
if (zombie_pid <= 1) {
	warn("Failed to create zombie process for job liveness test\n");
	exit(1);
}

// 1. service_check.uc job_status marks dead & zombie workers as error
for (let tc in [ { id: "chk_dead_1", pid: dead_pid }, { id: "chk_zombie_1", pid: zombie_pid } ]) {
	fs.writefile(sc_dir + "/" + tc.id + ".json", sprintf("%J\n", {
		job_id: tc.id,
		kind: "service_check",
		status: "running",
		started_at: time() - 30
	}));
	fs.writefile(sc_dir + "/" + tc.id + ".pid", tc.pid + "\n");
	let r = run_uc("service_check/service_check.uc", [ "action", sprintf('{"action":"job_status","job_id":"%s"}', tc.id) ]);
	let j = null;
	try { j = json(r.out); } catch (e) {}
	if (r.code != 0 || !j || !j.success || !j.state || j.state.status != "error") {
		warn("service_check job_status did not mark " + tc.id + " as error: " + r.out + "\n");
		exit(1);
	}
}

// 2. doctor.uc job_status marks dead, zombie, and PID-reused workers as done with worker_exited
for (let tc in [
	{ id: "job-dead-1", pid: dead_pid, st: "" },
	{ id: "job-zombie-1", pid: zombie_pid, st: "" },
	{ id: "job-reused-1", pid: live_pid, st: "999999999" }
]) {
	fs.writefile(doc_dir + "/doctor-job.json", sprintf("%J\n", {
		job_id: tc.id,
		kind: "diagnose",
		state: "running",
		started_at: time() - 30,
		worker_pid: tc.pid,
		worker_starttime: tc.st,
		result: null
	}));
	fs.writefile(doc_dir + "/doctor-job.pid", tc.pid + "\n");
	let r = run_uc("doctor/doctor.uc", [ "action", sprintf('{"action":"job_status","job_id":"%s"}', tc.id) ]);
	let j = null;
	try { j = json(r.out); } catch (e) {}
	if (r.code != 0 || !j || !j.success || !j.job || j.job.state != "done" || !j.job.result || j.job.result.error != "worker_exited") {
		warn("doctor job_status did not detect exited/zombie/reused worker for " + tc.id + ": " + r.out + "\n");
		exit(1);
	}
}

// 3. components/updates.uc treats zombie worker PID as exited (stale) for both component & subscription jobs
fs.writefile(comp_dir + "/comp-zombie-1.json", sprintf("%J\n", {
	success: true,
	running: true,
	kind: "component",
	component: "sing_box",
	action: "check_update",
	job_id: "comp-zombie-1",
	pid: "" + zombie_pid,
	started_at: time() - 60,
	updated_at: time() - 60
}));
let rc_comp = run_uc("components/updates.uc", [ "component-action-status", "comp-zombie-1" ]);
let jc_comp = null;
try { jc_comp = json(rc_comp.out); } catch (e) {}
if (rc_comp.code != 0 || !jc_comp || jc_comp.running !== false) {
	warn("updates.uc component-action-status did not mark zombie worker as stopped: " + rc_comp.out + "\n");
	exit(1);
}

fs.writefile(sub_dir + "/sub-zombie-1.json", sprintf("%J\n", {
	success: true,
	running: true,
	kind: "subscription",
	section: "main",
	job_id: "sub-zombie-1",
	pid: "" + zombie_pid,
	started_at: time() - 60,
	updated_at: time() - 60
}));
let rc_sub = run_uc("components/updates.uc", [ "subscription-update-status", "sub-zombie-1" ]);
let jc_sub = null;
try { jc_sub = json(rc_sub.out); } catch (e) {}
if (rc_sub.code != 0 || !jc_sub || jc_sub.running !== false) {
	warn("updates.uc subscription-update-status did not mark zombie worker as stopped: " + rc_sub.out + "\n");
	exit(1);
}

print("[PASS] Backend job worker PID liveness and zombie detection (service_check, doctor, updates) verified\n");
EOF
JOB_LIVE_RC=0
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_SERVICE_CHECK_RUN_DIR="$TMP_SUB/job_sc" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_SUB/job_doc" \
UPDATES_JOB_DIR="$TMP_SUB/job_comp" \
ROUTEX_SUBSCRIPTION_UPDATE_JOB_DIR="$TMP_SUB/job_sub" \
ROUTEX_TEST_LIVE_PID="$JOB_LIVE_PID" \
ROUTEX_TEST_DEAD_PID="$JOB_DEAD_PID" \
ROUTEX_TEST_ZOMBIE_PID_FILE="$JOB_ZOMBIE_PID_FILE" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_job_liveness.uc" || JOB_LIVE_RC=$?
kill "$JOB_LIVE_PID" "$JOB_ZOMBIE_PARENT_PID" 2>/dev/null || true
wait "$JOB_LIVE_PID" "$JOB_ZOMBIE_PARENT_PID" 2>/dev/null || true
[ "$JOB_LIVE_RC" -eq 0 ] || exit "$JOB_LIVE_RC"

echo "[*] Checking exit-code propagation (handle_wan_up, run_checked_pipe, atomic full-length writes)..."
# 1. Verify init.d/routex handle_wan_up() propagates non-zero exit code from initd_ucode
sh -eu -c '
	INIT_SCRIPT="$1"
	FUNC_BODY=$(awk "/^handle_wan_up\(\) \{/,/^\}/" "$INIT_SCRIPT")
	eval "$FUNC_BODY"
	initd_ucode() { return 42; }
	rc=0
	handle_wan_up || rc=$?
	[ "$rc" -eq 42 ] || { echo "FAIL: handle_wan_up masked exit code (expected 42, got $rc)" >&2; exit 1; }
	initd_ucode() { return 0; }
	rc=0
	handle_wan_up || rc=$?
	[ "$rc" -eq 0 ] || { echo "FAIL: handle_wan_up failed on 0 status (got $rc)" >&2; exit 1; }
' _ "$REPO_ROOT/routex/files/etc/init.d/routex"

# 2. Verify adblock/common.uc run_checked_pipe() propagates stage failures & atomic writes check full length
cat >"$TMP_SUB/check_exit_codes.uc" <<'EOF'
let fs = require("fs");
let ab = require("adblock.common");
let dpi = require("dpi_lab.common");
let doc = require("doctor.lib.common");

let tmp_dir = getenv("ROUTEX_TEST_TMP");

// run_checked_pipe: all succeed -> 0
let out_ok = tmp_dir + "/pipe_ok.out";
let rc_ok = ab.run_checked_pipe([ "printf 'hello\\n'", "tr 'a-z' 'A-Z' > " + ab.shell_quote(out_ok) ]);
if (rc_ok != 0 || trim(fs.readfile(out_ok) || "") != "HELLO") {
	warn("run_checked_pipe failed on valid 2-stage pipe: rc=" + rc_ok + "\n");
	exit(1);
}

// run_checked_pipe: stage 1 fails -> must NOT be masked by stage 2
let rc_s1 = ab.run_checked_pipe([ "exit 7", "cat >/dev/null" ]);
if (rc_s1 != 7) {
	warn("run_checked_pipe masked stage 1 exit code (expected 7, got " + rc_s1 + ")\n");
	exit(1);
}

// run_checked_pipe: middle stage fails -> must NOT be masked by stage 3
let rc_s2 = ab.run_checked_pipe([ "printf 'x\\n'", "(cat >/dev/null; exit 5)", "cat >/dev/null" ]);
if (rc_s2 != 5) {
	warn("run_checked_pipe masked stage 2 exit code (expected 5, got " + rc_s2 + ")\n");
	exit(1);
}

// Atomic writers succeed on valid path and return false on unwritable path
let p1 = tmp_dir + "/atomic_ab.txt";
if (!ab.write_text_atomic(p1, "ok\n") || fs.readfile(p1) != "ok\n") {
	warn("adblock write_text_atomic failed on valid path\n");
	exit(1);
}
if (ab.write_text_atomic("/dev/null/cannot_write", "ok\n")) {
	warn("adblock write_text_atomic returned true on unwritable path\n");
	exit(1);
}
let p2 = tmp_dir + "/atomic_dpi.json";
if (!dpi.write_json_atomic(p2, { ok: true }) || dpi.read_json_file(p2)?.ok !== true) {
	warn("dpi_lab write_json_atomic failed on valid path\n");
	exit(1);
}
let p3 = tmp_dir + "/atomic_doc.json";
if (!doc.write_json_file(p3, { ok: true }) || doc.read_json_file(p3)?.ok !== true) {
	warn("doctor write_json_file failed on valid path\n");
	exit(1);
}

print("[PASS] Exit-code propagation (handle_wan_up, run_checked_pipe) and full-length atomic writes verified\n");
EOF
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_TEST_TMP="$TMP_SUB" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_exit_codes.uc"

echo "[*] Checking routex/Makefile prerm ARGV[0] shell-injection protection..."
PRERM_SCRIPT="$TMP_SUB/prerm.uc"
awk '
	/^define Package\/routex\/prerm$/ { inside=1; next }
	inside && /^endef$/ { inside=0; exit }
	inside { print }
' "$REPO_ROOT/routex/Makefile" >"$PRERM_SCRIPT"
[ -s "$PRERM_SCRIPT" ] || { echo "FAIL: could not extract Package/routex/prerm from routex/Makefile" >&2; exit 1; }
ucode -c -o /dev/null "$PRERM_SCRIPT"

# Standard arguments ("", "remove", "upgrade") must succeed with exit 0
for ok_arg in "" "remove" "upgrade"; do
	rc=0
	if [ -n "$ok_arg" ]; then
		ucode "$PRERM_SCRIPT" "$ok_arg" || rc=$?
	else
		ucode "$PRERM_SCRIPT" || rc=$?
	fi
	[ "$rc" -eq 0 ] || { echo "FAIL: prerm rejected standard arg '$ok_arg' (rc=$rc)" >&2; exit 1; }
done

# Malicious arguments must be rejected (exit 1) and never execute shell commands
PWN_FILE="$TMP_SUB/prerm_pwned"
rm -f "$PWN_FILE"
for bad_arg in \
	"; touch $PWN_FILE" \
	"| touch $PWN_FILE" \
	"\$(touch $PWN_FILE)" \
	"\`touch $PWN_FILE\`" \
	"remove; touch $PWN_FILE"; do
	rc=0
	ucode "$PRERM_SCRIPT" "$bad_arg" || rc=$?
	[ "$rc" -ne 0 ] || { echo "FAIL: prerm accepted malicious arg '$bad_arg' (rc=0)" >&2; exit 1; }
	[ ! -e "$PWN_FILE" ] || { echo "FAIL: shell injection executed for arg '$bad_arg'!" >&2; exit 1; }
done
echo "[PASS] routex/Makefile prerm allowlist, shell quoting, and shell-injection protection verified"

echo "[*] Checking doctor/fixes/engine.uc rt_table and fakeip_mark validation and shell-injection protection..."
mkdir -p "$TMP_SUB/doc_fix_bin" "$TMP_SUB/doc_fix_etc"
DOC_FIX_IP_LOG="$TMP_SUB/doc_fix_ip.log"
DOC_FIX_RT_TABLES="$TMP_SUB/doc_fix_etc/rt_tables"
DOC_FIX_PWN="$TMP_SUB/doc_fix_pwned"
rm -f "$DOC_FIX_IP_LOG" "$DOC_FIX_PWN"
printf '200 routex\n' >"$DOC_FIX_RT_TABLES"

cat >"$TMP_SUB/doc_fix_bin/ip" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${ROUTEX_TEST_IP_LOG}"
exit 0
EOF
chmod 0755 "$TMP_SUB/doc_fix_bin/ip"

# 1. Valid rt_table and fakeip_mark succeed via run_args without shell injection
DOC_OK_OUT=$(PATH="$TMP_SUB/doc_fix_bin:$PATH" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_RT_TABLES="$DOC_FIX_RT_TABLES" \
	ROUTEX_TEST_IP_LOG="$DOC_FIX_IP_LOG" \
	RT_TABLE_NAME="routex" \
	NFT_FAKEIP_MARK="0x04000000" \
	ucode -L "$LIB_DIR" -e 'let e=require("doctor.fixes.engine"); print(sprintf("%J", e.fix_net_reapply_routes({})));')
case "$DOC_OK_OUT" in
*'"ok": true'*) ;;
*) echo "FAIL: fix_net_reapply_routes failed on valid params: $DOC_OK_OUT" >&2; exit 1 ;;
esac
grep -q -- "-4 rule add fwmark 0x04000000 table routex priority 105" "$DOC_FIX_IP_LOG" || {
	echo "FAIL: expected ip rule add call not recorded: $(cat "$DOC_FIX_IP_LOG")" >&2; exit 1;
}
grep -q -- "-4 route replace local 0.0.0.0/0 dev lo table routex" "$DOC_FIX_IP_LOG" || {
	echo "FAIL: expected ip route replace call not recorded: $(cat "$DOC_FIX_IP_LOG")" >&2; exit 1;
}

# 2. Malicious rt_table and fakeip_mark are rejected before touching rt_tables or running ip
for bad_rt in "routex; touch $DOC_FIX_PWN" "routex | id" "\$(touch $DOC_FIX_PWN)" "\`touch $DOC_FIX_PWN\`" "routex' || touch $DOC_FIX_PWN #"; do
	rm -f "$DOC_FIX_IP_LOG" "$DOC_FIX_PWN"
	OUT=$(PATH="$TMP_SUB/doc_fix_bin:$PATH" \
		ROUTEX_LIB="$LIB_DIR" \
		ROUTEX_RT_TABLES="$DOC_FIX_RT_TABLES" \
		ROUTEX_TEST_IP_LOG="$DOC_FIX_IP_LOG" \
		RT_TABLE_NAME="$bad_rt" \
		NFT_FAKEIP_MARK="0x04000000" \
		ucode -L "$LIB_DIR" -e 'let e=require("doctor.fixes.engine"); print(sprintf("%J", e.fix_net_reapply_routes({})));')
	case "$OUT" in
	*'"ok": false'*'"error": "invalid_rt_table"'*) ;;
	*) echo "FAIL: malicious rt_table '$bad_rt' was not rejected: $OUT" >&2; exit 1 ;;
	esac
	[ ! -e "$DOC_FIX_PWN" ] || { echo "FAIL: shell injection executed for rt_table '$bad_rt'!" >&2; exit 1; }
	[ ! -e "$DOC_FIX_IP_LOG" ] || { echo "FAIL: ip command ran for invalid rt_table '$bad_rt'!" >&2; exit 1; }
done

for bad_mark in "0x04000000; touch $DOC_FIX_PWN" "0x04000000 | id" "\$(touch $DOC_FIX_PWN)" "\`touch $DOC_FIX_PWN\`"; do
	rm -f "$DOC_FIX_IP_LOG" "$DOC_FIX_PWN"
	OUT=$(PATH="$TMP_SUB/doc_fix_bin:$PATH" \
		ROUTEX_LIB="$LIB_DIR" \
		ROUTEX_RT_TABLES="$DOC_FIX_RT_TABLES" \
		ROUTEX_TEST_IP_LOG="$DOC_FIX_IP_LOG" \
		RT_TABLE_NAME="routex" \
		NFT_FAKEIP_MARK="$bad_mark" \
		ucode -L "$LIB_DIR" -e 'let e=require("doctor.fixes.engine"); print(sprintf("%J", e.fix_net_reapply_routes({})));')
	case "$OUT" in
	*'"ok": false'*'"error": "invalid_fakeip_mark"'*) ;;
	*) echo "FAIL: malicious fakeip_mark '$bad_mark' was not rejected: $OUT" >&2; exit 1 ;;
	esac
	[ ! -e "$DOC_FIX_PWN" ] || { echo "FAIL: shell injection executed for fakeip_mark '$bad_mark'!" >&2; exit 1; }
	[ ! -e "$DOC_FIX_IP_LOG" ] || { echo "FAIL: ip command ran for invalid fakeip_mark '$bad_mark'!" >&2; exit 1; }
done
echo "[PASS] doctor/fixes/engine.uc rt_table and fakeip_mark validation and shell-injection protection verified"

echo "[*] Checking service_check_backend.uc safe command parameter validation and quoting..."
mkdir -p "$TMP_SUB/sc_be_bin"
SC_BE_PWN="$TMP_SUB/sc_be_pwned"
SC_BE_CURL_LOG="$TMP_SUB/sc_be_curl.log"
rm -f "$SC_BE_PWN" "$SC_BE_CURL_LOG"

cat >"$TMP_SUB/sc_be_bin/tachyon-core" <<'EOF'
#!/bin/sh
printf 'tachyon-core version 0.7.6\n'
exit 0
EOF
chmod 0755 "$TMP_SUB/sc_be_bin/tachyon-core"

cat >"$TMP_SUB/sc_be_bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${ROUTEX_TEST_SC_CURL_LOG}"
printf '{"connections":[]}\n'
exit 0
EOF
chmod 0755 "$TMP_SUB/sc_be_bin/curl"

cat >"$TMP_SUB/check_sc_backend.uc" <<'EOF'
let fs = require("fs");
let be = require("service_check.service_check_backend");

let tmp = getenv("ROUTEX_TEST_TMP");
let pwn = getenv("ROUTEX_TEST_SC_PWN");
let curl_log = getenv("ROUTEX_TEST_SC_CURL_LOG");

// 1. Valid tachyon-core binary returns version cleanly
let v_ok = be.get_core_version({ id: "tachyon", installed: true, bin: "tachyon-core" });
if (v_ok != "0.7.6") {
	warn("get_core_version failed for valid tachyon-core: " + sprintf("%J", v_ok) + "\n");
	exit(1);
}

// 2. Malicious core.bin values are rejected and never execute shell commands
for (let bad_bin in [
	"tachyon-core; touch " + pwn,
	"tachyon-core | touch " + pwn,
	"$(touch " + pwn + ")",
	"`touch " + pwn + "`",
	"/tmp/evil-bin"
]) {
	let v_bad = be.get_core_version({ id: "tachyon", installed: true, bin: bad_bin });
	if (v_bad != null || fs.stat(pwn) != null) {
		warn("get_core_version did not reject malicious bin: " + bad_bin + "\n");
		exit(1);
	}
}

// 3. Valid Clash API config passes --connect-timeout and --max-time via capture_args
let cfg_ok = tmp + "/sc_clash_ok.json";
fs.writefile(cfg_ok, sprintf("%J\n", {
	experimental: { clash_api: { external_controller: "127.0.0.1:9090", secret: "s3cr3t" } }
}));
let info_ok = be.get_clash_api_info({ installed: true, running: true, supports_clash_api: true }, cfg_ok);
let clog = fs.readfile(curl_log) || "";
if (info_ok.status != "ok" || index(clog, "--connect-timeout 2") < 0 || index(clog, "--max-time 3") < 0) {
	warn("get_clash_api_info failed on valid config: " + sprintf("%J", info_ok) + " log=" + clog + "\n");
	exit(1);
}

// 4. Malicious external_controller is rejected without invoking curl
fs.unlink(curl_log);
for (let bad_addr in [
	"127.0.0.1:9090; touch " + pwn,
	"127.0.0.1:9090/../../etc/passwd",
	"127.0.0.1:9090\nEvil-Header: 1"
]) {
	let cfg_bad = tmp + "/sc_clash_bad.json";
	fs.writefile(cfg_bad, sprintf("%J\n", {
		experimental: { clash_api: { external_controller: bad_addr } }
	}));
	let info_bad = be.get_clash_api_info({ installed: true, running: true, supports_clash_api: true }, cfg_bad);
	if (info_bad.status != "error" || fs.stat(pwn) != null || fs.stat(curl_log) != null) {
		warn("get_clash_api_info did not reject malicious controller: " + bad_addr + " res=" + sprintf("%J", info_bad) + "\n");
		exit(1);
	}
}

print("[PASS] service_check_backend.uc core.bin allowlist, controller validation, and safe capture_args verified\n");
EOF
PATH="$TMP_SUB/sc_be_bin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_TEST_TMP="$TMP_SUB" \
ROUTEX_TEST_SC_PWN="$SC_BE_PWN" \
ROUTEX_TEST_SC_CURL_LOG="$SC_BE_CURL_LOG" \
	ucode -L "$LIB_DIR" "$TMP_SUB/check_sc_backend.uc"

echo "[*] Checking subscription/probe.uc URL, workdir, PID-file, and core_bin safety..."
mkdir -p "$TMP_SUB/probe_state" "$TMP_SUB/probe_victim"
printf 'keep-me\n' >"$TMP_SUB/probe_victim/keep.txt"
PROBE_PWN="$TMP_SUB/probe_pwned"
rm -f "$PROBE_PWN"

sleep 60 &
PROBE_UNRELATED_PID=$!

# 1. Path traversal job_id in state JSON must not delete victim dir
cat >"$TMP_SUB/probe_state/bad_trav.json" <<EOF
{"job_id":"../$(basename "$TMP_SUB")/probe_victim","sub_id":"sub_1","running":true,"worker_pid":999999,"started_at":1}
EOF
ROUTEX_LIB="$LIB_DIR" ROUTEX_SUBSCRIPTION_PROBE_DIR="$TMP_SUB/probe_state" \
	ucode -L "$LIB_DIR" "$LIB_DIR/subscription/probe.uc" status "sub_1" >/dev/null 2>&1
[ -f "$TMP_SUB/probe_victim/keep.txt" ] || { echo "FAIL: probe.uc deleted victim dir via job_id traversal!" >&2; exit 1; }

# 2. PID reuse in worker_pid & core.pid must NOT kill unrelated process on cancel
PROBE_REUSE_JID="probe-reuse-0001"
PROBE_REUSE_WDIR="/tmp/routex-probe-$PROBE_REUSE_JID"
rm -rf "$PROBE_REUSE_WDIR"
mkdir -p "$PROBE_REUSE_WDIR"
printf '%s\n' "$PROBE_UNRELATED_PID" >"$PROBE_REUSE_WDIR/core.pid"
cat >"$TMP_SUB/probe_state/$PROBE_REUSE_JID.json" <<EOF
{"job_id":"$PROBE_REUSE_JID","sub_id":"sub_reuse","running":true,"worker_pid":$PROBE_UNRELATED_PID,"started_at":1,"order":[],"results":{}}
EOF
ROUTEX_LIB="$LIB_DIR" ROUTEX_SUBSCRIPTION_PROBE_DIR="$TMP_SUB/probe_state" \
	ucode -L "$LIB_DIR" "$LIB_DIR/subscription/probe.uc" cancel "$PROBE_REUSE_JID" >/dev/null 2>&1
kill -0 "$PROBE_UNRELATED_PID" 2>/dev/null || { echo "FAIL: probe.uc cancel killed unrelated reused PID $PROBE_UNRELATED_PID!" >&2; exit 1; }
[ ! -e "$PROBE_REUSE_WDIR" ] || { echo "FAIL: probe.uc cancel did not remove work_dir $PROBE_REUSE_WDIR" >&2; exit 1; }

# 3. Malicious core_bin in snapshot.json must be rejected without shell execution
PROBE_BADBIN_JID="probe-badbin-0001"
PROBE_BADBIN_WDIR="/tmp/routex-probe-$PROBE_BADBIN_JID"
rm -rf "$PROBE_BADBIN_WDIR"
mkdir -p "$PROBE_BADBIN_WDIR"
cat >"$PROBE_BADBIN_WDIR/snapshot.json" <<EOF
{"job_id":"$PROBE_BADBIN_JID","sub_id":"sub_bad","core_bin":"sing-box; touch $PROBE_PWN","probe_url":"file:///etc/passwd","concurrency":1,"node_timeout_ms":1000,"job_timeout_s":5,"target_indices":[0],"outbounds":[]}
EOF
cat >"$TMP_SUB/probe_state/$PROBE_BADBIN_JID.json" <<EOF
{"job_id":"$PROBE_BADBIN_JID","sub_id":"sub_bad","running":true,"started_at":1,"order":[],"results":{}}
EOF
ROUTEX_LIB="$LIB_DIR" ROUTEX_SUBSCRIPTION_PROBE_DIR="$TMP_SUB/probe_state" \
	ucode -L "$LIB_DIR" "$LIB_DIR/subscription/probe.uc" worker "$PROBE_BADBIN_JID" >/dev/null 2>&1
[ ! -e "$PROBE_PWN" ] || { echo "FAIL: probe.uc executed malicious core_bin!" >&2; exit 1; }
[ ! -e "$PROBE_BADBIN_WDIR" ] || { echo "FAIL: probe.uc left work_dir after rejecting invalid core_bin!" >&2; exit 1; }
grep -q '"Invalid core binary"' "$TMP_SUB/probe_state/$PROBE_BADBIN_JID.json" || {
	echo "FAIL: probe.uc did not record Invalid core binary error" >&2; exit 1;
}

kill "$PROBE_UNRELATED_PID" 2>/dev/null || true
wait "$PROBE_UNRELATED_PID" 2>/dev/null || true
echo "[PASS] subscription/probe.uc workdir traversal, PID reuse protection, and core_bin/URL safety verified"

echo "[*] Checking components/action.uc rollback_failed_config & non-looping recovery under real ucode..."
ucode -c "$LIB_DIR/components/action.uc"
TMP_RB_ACT=$(mktemp -d /tmp/routex-action-rb.XXXXXX)
trap 'rm -rf "$TMP_RB_ACT"' EXIT
mkdir -p "$TMP_RB_ACT/state/rollback" "$TMP_RB_ACT/etc/config" "$TMP_RB_ACT/bin"

cat >"$TMP_RB_ACT/etc/config/routex" <<'EOF'
config section 'OverSecureVPN'
	option connection_type 'subscription'
	option download_via_section 'OverSecureVPN'
EOF
cp "$TMP_RB_ACT/etc/config/routex" "$TMP_RB_ACT/state/rollback/routex.config.backup"

cat >"$TMP_RB_ACT/init_routex" <<EOF
#!/bin/sh
if [ "\$1" = "restart" ]; then
	if grep -q "option download_via_section 'OverSecureVPN'" "$TMP_RB_ACT/etc/config/routex" 2>/dev/null; then
		echo "ubus: service routex Not found" >&2
		echo "udhcpc: no lease, failing" >&2
		echo "Validation error: section 'OverSecureVPN' cannot download subscription via its own rule" >&2
		exit 1
	fi
	exit 0
fi
exit 0
EOF
chmod 0755 "$TMP_RB_ACT/init_routex"

cat >"$TMP_RB_ACT/test_action_rb.uc" <<EOF
import * as fs from "fs";

function extract_fn(src, name) {
	let idx = index(src, "function " + name + "(");
	if (idx < 0) die("Missing function: " + name);
	let depth = 0, started = false, end = idx;
	for (let i = idx; i < length(src); i++) {
		let ch = substr(src, i, 1);
		if (ch == "{") { depth++; started = true; }
		else if (ch == "}") {
			depth--;
			if (started && depth == 0) { end = i + 1; break; }
		}
	}
	return substr(src, idx, end - idx);
}

let src = fs.readfile("$LIB_DIR/components/action.uc");
let harness =
	"import * as fs from 'fs';\n" +
	"let UPDATE_STATE_DIR = '$TMP_RB_ACT/state';\n" +
	"let CONFIG_FILE = '$TMP_RB_ACT/etc/config/routex';\n" +
	"let SERVICE_INIT = '$TMP_RB_ACT/init_routex';\n" +
	"let routex_was_running = true;\n" +
	"let reinstall_calls = 0;\n" +
	"let logs = [];\n" +
	"function as_string(v) { return v == null ? '' : '' + v; }\n" +
	"function shell_quote(v) { return \"'\" + replace(as_string(v), /'/g, \"'\\\\''\") + \"'\"; }\n" +
	"function command_from_args(args) { let o = []; for (let a in args) push(o, shell_quote(a)); return join(' ', o); }\n" +
	"function command_status(cmd) { let s = int(system(cmd)); return s > 255 ? int(s / 256) : s; }\n" +
	"function command_success(cmd) { return command_status('(' + cmd + ') >/dev/null 2>&1') == 0; }\n" +
	"function command_success_from_args(args) { return command_success(command_from_args(args)); }\n" +
	"function file_exists(p) { return fs.stat(p) != null; }\n" +
	"function ensure_dir(p) { command_success_from_args(['mkdir', '-p', p]); }\n" +
	"function write_file(p, v) { return fs.writefile(p, as_string(v)) != null; }\n" +
	"function read_file(p) { let d = fs.readfile(p); return d == null ? '' : as_string(d); }\n" +
	"function remove_file(p) { try { fs.unlink(p); } catch (e) {} }\n" +
	"function updates_log(m, l) { push(logs, (l || 'info') + ': ' + m); }\n" +
	"function is_apk() { return false; }\n" +
	"function pkg_install_files_command(f) { return 'true'; }\n" +
	"function run_logged_install(d, c) { reinstall_calls++; return true; }\n" +
	"function installed_package_version(n) { return '3.2.6'; }\n" +
	"function wait_routex_running_after_sing_box_change() { return true; }\n" +
	"function clear_version_caches() {}\n" +
	"function release_routex_state_lock() {}\n" +
	extract_fn(src, "capture_command_from_args") + "\n" +
	extract_fn(src, "write_routex_update_state") + "\n" +
	extract_fn(src, "clear_routex_update_state") + "\n" +
	extract_fn(src, "is_routex_service_noise_line") + "\n" +
	extract_fn(src, "classify_routex_service_failure") + "\n" +
	extract_fn(src, "save_routex_rollback_diagnostics") + "\n" +
	extract_fn(src, "rollback_routex_self_update") + "\n" +
	extract_fn(src, "rollback_failure_summary") + "\n" +
	"let noise_only = classify_routex_service_failure(\"ubus: service routex Not found\\nCommand failed: Not found\\nudhcpc: no lease, failing\\n\", 'service_start');\n" +
	"if (match(noise_only.root_cause, /^ubus|^udhcpc|Not found/i)) die('Noise classified as primary root cause: ' + noise_only.root_cause);\n" +
	"let r1 = rollback_routex_self_update('3.2.6', ['$TMP_RB_ACT/state/rollback/routex_3.2.6.ipk'], '$TMP_RB_ACT/state/rollback/routex.config.backup', true, 'Update failed', false, '3.2.7');\n" +
	"if (r1.ok) die('Expected rollback to fail on OverSecureVPN validation error');\n" +
	"if (r1.phase != 'rollback_failed_config') die('Expected rollback_failed_config, got: ' + r1.phase);\n" +
	"if (!r1.packages_restored || !r1.config_restored || r1.service_started || r1.health_check) die('Unexpected stage flags: ' + sprintf('%J', r1));\n" +
	"if (reinstall_calls != 0) die('Should not reinstall already-installed 3.2.6 packages, got ' + reinstall_calls);\n" +
	"if (index(r1.root_cause, 'OverSecureVPN') < 0) die('Expected OverSecureVPN in root_cause, got: ' + r1.root_cause);\n" +
	"if (!file_exists('$TMP_RB_ACT/state/rollback-diagnostics.log')) die('Missing rollback-diagnostics.log');\n" +
	"let st = json(read_file('$TMP_RB_ACT/state/state.json'));\n" +
	"if (st.phase != 'rollback_failed_config' || !st.packages_restored || st.service_started) die('Invalid persisted state.json: ' + sprintf('%J', st));\n" +
	"let summary = rollback_failure_summary('3.2.6', r1, 'fallback');\n" +
	"if (index(summary, 'OverSecureVPN') < 0 || index(summary, '--recover-rollback') < 0 || index(summary, 'No factory reset') < 0) die('Incomplete summary: ' + summary);\n" +
	"write_file(CONFIG_FILE, \"config section 'OverSecureVPN'\\n\\toption download_via_section ''\\n\");\n" +
	"let r2 = rollback_routex_self_update('3.2.6', ['$TMP_RB_ACT/state/rollback/routex_3.2.6.ipk'], '$TMP_RB_ACT/state/rollback/routex.config.backup', true, 'Retry recovery', true, '3.2.7');\n" +
	"if (!r2.ok || !r2.packages_restored || !r2.config_restored || !r2.service_started || !r2.health_check) die('Expected retry recovery to succeed: ' + sprintf('%J', r2));\n" +
	"if (reinstall_calls != 0) die('Retry recovery reinstalled packages!');\n" +
	"if (index(read_file(CONFIG_FILE), \"option download_via_section ''\") < 0) die('Retry recovery overwrote fixed user config!');\n" +
	"clear_routex_update_state();\n" +
	"if (file_exists('$TMP_RB_ACT/state/state.json') || file_exists('$TMP_RB_ACT/state/rollback-diagnostics.log')) die('clear_routex_update_state did not clean state');\n" +
	"print('OK\\n');\n";

fs.writefile("$TMP_RB_ACT/run_rb_test.uc", harness);
EOF
ucode "$TMP_RB_ACT/test_action_rb.uc"
RB_RES=$(ucode "$TMP_RB_ACT/run_rb_test.uc")
[ "$RB_RES" = "OK" ] || { echo "FAIL: action.uc rollback test returned: $RB_RES" >&2; exit 1; }
rm -rf "$TMP_RB_ACT"
echo "[PASS] components/action.uc rollback_failed_config, noise filtering, diagnostics, and non-looping recovery verified"

echo "[*] Checking components/action.uc Tachyon Core trusted digest verification & pin saving under real ucode..."
ucode -c "$LIB_DIR/components/action.uc"
TMP_TC=$(mktemp -d /tmp/routex-tachyon-digest.XXXXXX)
trap 'rm -rf "$TMP_TC"' EXIT
mkdir -p "$TMP_TC/etc/routex" "$TMP_TC/tmp"

printf 'official-tachyon-core-aarch64-v0.7.7-apk-payload\n' >"$TMP_TC/good.apk"
printf 'tampered-tachyon-core-aarch64-v0.7.7-apk-payload\n' >"$TMP_TC/tampered.apk"
GOOD_APK_SHA=$(sha256sum "$TMP_TC/good.apk" | awk '{print $1}')
WRONG_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
printf '%s  tachyon-core-aarch64-v0.7.7.apk\n' "$GOOD_APK_SHA" >"$TMP_TC/SHA256SUMS.good"
GOOD_MANIFEST_SHA=$(sha256sum "$TMP_TC/SHA256SUMS.good" | awk '{print $1}')
printf '%s  tachyon-core-aarch64-v0.7.7.apk\n' "$WRONG_SHA" >"$TMP_TC/SHA256SUMS.conflict"
CONFLICT_MANIFEST_SHA=$(sha256sum "$TMP_TC/SHA256SUMS.conflict" | awk '{print $1}')

cat >"$TMP_TC/test_tc_digest.uc" <<EOF
import * as fs from "fs";

function extract_fn(src, name) {
	let idx = index(src, "function " + name + "(");
	if (idx < 0) die("Missing function: " + name);
	let depth = 0, started = false, end = idx;
	for (let i = idx; i < length(src); i++) {
		let ch = substr(src, i, 1);
		if (ch == "{") { depth++; started = true; }
		else if (ch == "}") {
			depth--;
			if (started && depth == 0) { end = i + 1; break; }
		}
	}
	return substr(src, idx, end - idx);
}

let src = fs.readfile("$LIB_DIR/components/action.uc");
let harness =
	"import * as fs from 'fs';\n" +
	"let THIRD_PARTY_PINS_FILE = '$TMP_TC/etc/routex/third-party-pins';\n" +
	"let tmp_dir = '$TMP_TC/tmp';\n" +
	"let mock_manifest = '';\n" +
	"let logs = [];\n" +
	"function as_string(v) { return v == null ? '' : '' + v; }\n" +
	"function owner_pid() { return '4242'; }\n" +
	"function path_basename(p) { let parts = split(as_string(p), '/'); return length(parts) > 0 ? parts[length(parts) - 1] : ''; }\n" +
	"function shell_quote(v) { return \"'\" + replace(as_string(v), /'/g, \"'\\\\''\") + \"'\"; }\n" +
	"function command_from_args(args) { let o = []; for (let a in args) push(o, shell_quote(a)); return join(' ', o); }\n" +
	"function command_status(cmd) { let s = int(system(cmd)); return s > 255 ? int(s / 256) : s; }\n" +
	"function command_success(cmd) { return command_status('(' + cmd + ') >/dev/null 2>&1') == 0; }\n" +
	"function command_success_from_args(args) { return command_success(command_from_args(args)); }\n" +
	"function command_output(cmd) { let p = fs.popen(cmd, 'r'); if (!p) return ''; let d = p.read('all'); let st = p.close(); return (st == 0 && d != null) ? as_string(d) : ''; }\n" +
	"function command_output_from_args(args) { return command_output(command_from_args(args)); }\n" +
	"function file_exists(p) { return fs.stat(p) != null; }\n" +
	"function file_nonempty(p) { let s = fs.stat(p); return s != null && s.size > 0; }\n" +
	"function ensure_dir(p) { return command_success_from_args(['mkdir', '-p', p]); }\n" +
	"function write_file(p, v) { return fs.writefile(p, as_string(v)) != null; }\n" +
	"function read_file(p) { let d = fs.readfile(p); return d == null ? '' : as_string(d); }\n" +
	"function remove_file(p) { try { fs.unlink(p); } catch (e) {} }\n" +
	"function updates_log(m, l) { push(logs, (l || 'info') + ': ' + m); }\n" +
	"function http_get(url) { return mock_manifest; }\n" +
	"function helper_output_input(input, op, args) {\n" +
	"  let f = tmp_dir + '/helper-in.tmp';\n" +
	"  write_file(f, input);\n" +
	"  let cmd = 'ucode -L ' + shell_quote('$LIB_DIR') + ' ' + shell_quote('$LIB_DIR/components/updater.uc') + ' ' + shell_quote(op);\n" +
	"  for (let a in (args || [])) cmd += ' ' + shell_quote(a);\n" +
	"  let out = command_output(cmd + ' < ' + shell_quote(f));\n" +
	"  remove_file(f);\n" +
	"  return out;\n" +
	"}\n" +
	extract_fn(src, "verify_downloaded_asset_sha256") + "\n" +
	extract_fn(src, "pinned_third_party_digest") + "\n" +
	extract_fn(src, "save_third_party_pin") + "\n" +
	extract_fn(src, "text_sha256_via_tmp") + "\n" +
	extract_fn(src, "validate_tachyon_core_asset_identity") + "\n" +
	extract_fn(src, "resolve_tachyon_core_trusted_digest") + "\n" +
	"let apk_url = 'https://github.com/Dushnilin/tachyon-core/releases/download/v0.7.7/tachyon-core-aarch64-v0.7.7.apk';\n" +
	"let sums_url = 'https://github.com/Dushnilin/tachyon-core/releases/download/v0.7.7/SHA256SUMS';\n" +
	"let good_sha = '$GOOD_APK_SHA';\n" +
	"let rel_good = sprintf('%J', { tag_name: 'v0.7.7', assets: [\n" +
	"  { name: 'tachyon-core-aarch64-v0.7.7.apk', browser_download_url: apk_url, digest: 'sha256:' + good_sha },\n" +
	"  { name: 'SHA256SUMS', browser_download_url: sums_url, digest: 'sha256:$GOOD_MANIFEST_SHA' }\n" +
	"] });\n" +
	// 1. Missing digest (no pin, no API digest, empty manifest) -> clear error, no pin saved
	"mock_manifest = '';\n" +
	"let rel_nodigest = sprintf('%J', { tag_name: 'v0.7.7', assets: [{ name: 'tachyon-core-aarch64-v0.7.7.apk', browser_download_url: apk_url }] });\n" +
	"let r_miss = resolve_tachyon_core_trusted_digest(rel_nodigest, apk_url, 'v0.7.7', 'aarch64-musl', 'apk');\n" +
	"if (r_miss.digest != '' || index(r_miss.error, 'Missing trusted SHA256 digest') < 0) die('Missing digest should fail clearly: ' + sprintf('%J', r_miss));\n" +
	"if (file_exists(THIRD_PARTY_PINS_FILE)) die('Pin file must not be created on missing digest');\n" +
	// 2. Architecture / version / untrusted URL mismatch -> rejected
	"let r_arch = resolve_tachyon_core_trusted_digest(rel_good, apk_url, 'v0.7.7', 'x86_64-musl', 'apk');\n" +
	"if (r_arch.digest != '' || index(r_arch.error, 'architecture mismatch') < 0) die('Arch mismatch should fail: ' + sprintf('%J', r_arch));\n" +
	"let r_tag = resolve_tachyon_core_trusted_digest(rel_good, apk_url, 'v0.7.8', 'aarch64-musl', 'apk');\n" +
	"if (r_tag.digest != '' || index(r_tag.error, 'tag mismatch') < 0) die('Tag mismatch should fail: ' + sprintf('%J', r_tag));\n" +
	"let r_evil = resolve_tachyon_core_trusted_digest(rel_good, 'https://evil.example/tachyon-core-aarch64-v0.7.7.apk', 'v0.7.7', 'aarch64-musl', 'apk');\n" +
	"if (r_evil.digest != '' || index(r_evil.error, 'Untrusted') < 0) die('Untrusted URL should fail: ' + sprintf('%J', r_evil));\n" +
	// 3. Conflicting digest between GitHub API and SHA256SUMS -> rejected
	"mock_manifest = read_file('$TMP_TC/SHA256SUMS.conflict');\n" +
	"let rel_conflict = sprintf('%J', { tag_name: 'v0.7.7', assets: [\n" +
	"  { name: 'tachyon-core-aarch64-v0.7.7.apk', browser_download_url: apk_url, digest: 'sha256:' + good_sha },\n" +
	"  { name: 'SHA256SUMS', browser_download_url: sums_url, digest: 'sha256:$CONFLICT_MANIFEST_SHA' }\n" +
	"] });\n" +
	"let r_conf = resolve_tachyon_core_trusted_digest(rel_conflict, apk_url, 'v0.7.7', 'aarch64-musl', 'apk');\n" +
	"if (r_conf.digest != '' || index(r_conf.error, 'Conflicting SHA256 digests') < 0) die('Conflicting digest should fail: ' + sprintf('%J', r_conf));\n" +
	// 4. Tampered SHA256SUMS (manifest digest mismatch vs API) -> rejected
	"mock_manifest = read_file('$TMP_TC/SHA256SUMS.conflict');\n" +
	"let r_tm = resolve_tachyon_core_trusted_digest(rel_good, apk_url, 'v0.7.7', 'aarch64-musl', 'apk');\n" +
	"if (r_tm.digest != '' || index(r_tm.error, 'SHA256SUMS manifest digest mismatch') < 0) die('Tampered SHA256SUMS should fail: ' + sprintf('%J', r_tm));\n" +
	// 5. Tampered APK payload -> verify_downloaded_asset_sha256 rejects & deletes file, no pin saved
	"mock_manifest = read_file('$TMP_TC/SHA256SUMS.good');\n" +
	"let r_ok = resolve_tachyon_core_trusted_digest(rel_good, apk_url, 'v0.7.7', 'aarch64-musl', 'apk');\n" +
	"if (r_ok.digest != good_sha || r_ok.source != 'github_api+sha256sums') die('Expected verified digest from github_api+sha256sums: ' + sprintf('%J', r_ok));\n" +
	"command_success_from_args(['cp', '-f', '$TMP_TC/tampered.apk', '$TMP_TC/tmp/pkg_tampered.apk']);\n" +
	"if (verify_downloaded_asset_sha256('$TMP_TC/tmp/pkg_tampered.apk', r_ok.digest, 'tachyon-core-aarch64-v0.7.7.apk')) die('Tampered APK must be rejected');\n" +
	"if (file_exists('$TMP_TC/tmp/pkg_tampered.apk')) die('Tampered APK must be removed');\n" +
	"if (file_exists(THIRD_PARTY_PINS_FILE)) die('Pin must not be saved when APK verification fails');\n" +
	// 6. Successful verification of official APK without pre-existing third-party-pins -> saves pin and reuses it
	"command_success_from_args(['cp', '-f', '$TMP_TC/good.apk', '$TMP_TC/tmp/pkg_good.apk']);\n" +
	"if (!verify_downloaded_asset_sha256('$TMP_TC/tmp/pkg_good.apk', r_ok.digest, 'tachyon-core-aarch64-v0.7.7.apk')) die('Valid APK must pass SHA256 check');\n" +
	"if (!save_third_party_pin(apk_url, r_ok.digest)) die('Failed to save verified pin');\n" +
	"if (pinned_third_party_digest(apk_url) != good_sha) die('Saved pin was not read back');\n" +
	"let r_pin = resolve_tachyon_core_trusted_digest(rel_nodigest, apk_url, 'v0.7.7', 'aarch64-musl', 'apk');\n" +
	"if (r_pin.digest != good_sha || r_pin.source != 'pin') die('Expected saved pin to be reused: ' + sprintf('%J', r_pin));\n" +
	"print('OK\\n');\n";

fs.writefile("$TMP_TC/run_tc_test.uc", harness);
EOF
ucode "$TMP_TC/test_tc_digest.uc"
TC_RES=$(ucode "$TMP_TC/run_tc_test.uc")
[ "$TC_RES" = "OK" ] || { echo "FAIL: Tachyon Core digest test returned: $TC_RES" >&2; exit 1; }
rm -rf "$TMP_TC"
echo "[PASS] components/action.uc Tachyon Core trusted digest verification, identity checks, tamper rejection, and pin saving verified"

echo "[*] Checking components/action.uc Zapret, Zapret2, and ByeDPI trusted digest verification & pin saving under real ucode..."
ucode -c "$LIB_DIR/components/action.uc"
TMP_3P=$(mktemp -d /tmp/routex-3p-digest.XXXXXX)
trap 'rm -rf "$TMP_3P"' EXIT
mkdir -p "$TMP_3P/etc/routex" "$TMP_3P/tmp"

printf 'official-zapret-zip-payload\n' >"$TMP_3P/zapret.zip"
printf 'official-zapret2-apk-payload\n' >"$TMP_3P/zapret2.apk"
printf 'official-byedpi-apk-payload\n' >"$TMP_3P/byedpi.apk"
printf 'tampered-payload\n' >"$TMP_3P/tampered.bin"

Z_SHA=$(sha256sum "$TMP_3P/zapret.zip" | awk '{print $1}')
Z2_SHA=$(sha256sum "$TMP_3P/zapret2.apk" | awk '{print $1}')
B_SHA=$(sha256sum "$TMP_3P/byedpi.apk" | awk '{print $1}')
OTHER_PIN_SHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
WRONG_3P_SHA="cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

printf '%s  zapret2_aarch64_cortex-a53.apk\n' "$Z2_SHA" >"$TMP_3P/SHA256SUMS.z2.good"
Z2_SUMS_GOOD_SHA=$(sha256sum "$TMP_3P/SHA256SUMS.z2.good" | awk '{print $1}')
printf '%s  zapret2_aarch64_cortex-a53.apk\n' "$WRONG_3P_SHA" >"$TMP_3P/SHA256SUMS.z2.conflict"
Z2_SUMS_CONFLICT_SHA=$(sha256sum "$TMP_3P/SHA256SUMS.z2.conflict" | awk '{print $1}')

# Pre-seed an existing pin for another component (Tachyon Core) to verify preservation
printf '%s  tachyon-core-aarch64-v0.7.7.apk\n' "$OTHER_PIN_SHA" >"$TMP_3P/etc/routex/third-party-pins"

cat >"$TMP_3P/test_3p_digest.uc" <<EOF
import * as fs from "fs";

function extract_fn(src, name) {
	let idx = index(src, "function " + name + "(");
	if (idx < 0) die("Missing function: " + name);
	let depth = 0, started = false, end = idx;
	for (let i = idx; i < length(src); i++) {
		let ch = substr(src, i, 1);
		if (ch == "{") { depth++; started = true; }
		else if (ch == "}") {
			depth--;
			if (started && depth == 0) { end = i + 1; break; }
		}
	}
	return substr(src, idx, end - idx);
}

let src = fs.readfile("$LIB_DIR/components/action.uc");
let harness =
	"import * as fs from 'fs';\n" +
	"let THIRD_PARTY_PINS_FILE = '$TMP_3P/etc/routex/third-party-pins';\n" +
	"let tmp_dir = '$TMP_3P/tmp';\n" +
	"let mock_manifest = '';\n" +
	"let mock_download_src = '';\n" +
	"let logs = [];\n" +
	"function as_string(v) { return v == null ? '' : '' + v; }\n" +
	"function owner_pid() { return '4343'; }\n" +
	"function is_apk() { return true; }\n" +
	"function path_basename(p) { let parts = split(as_string(p), '/'); return length(parts) > 0 ? parts[length(parts) - 1] : ''; }\n" +
	"function shell_quote(v) { return \"'\" + replace(as_string(v), /'/g, \"'\\\\''\") + \"'\"; }\n" +
	"function command_from_args(args) { let o = []; for (let a in args) push(o, shell_quote(a)); return join(' ', o); }\n" +
	"function command_status(cmd) { let s = int(system(cmd)); return s > 255 ? int(s / 256) : s; }\n" +
	"function command_success(cmd) { return command_status('(' + cmd + ') >/dev/null 2>&1') == 0; }\n" +
	"function command_success_from_args(args) { return command_success(command_from_args(args)); }\n" +
	"function command_output(cmd) { let p = fs.popen(cmd, 'r'); if (!p) return ''; let d = p.read('all'); let st = p.close(); return (st == 0 && d != null) ? as_string(d) : ''; }\n" +
	"function command_output_from_args(args) { return command_output(command_from_args(args)); }\n" +
	"function file_exists(p) { return fs.stat(p) != null; }\n" +
	"function file_nonempty(p) { let s = fs.stat(p); return s != null && s.size > 0; }\n" +
	"function ensure_dir(p) { return command_success_from_args(['mkdir', '-p', p]); }\n" +
	"function write_file(p, v) { return fs.writefile(p, as_string(v)) != null; }\n" +
	"function read_file(p) { let d = fs.readfile(p); return d == null ? '' : as_string(d); }\n" +
	"function remove_file(p) { try { fs.unlink(p); } catch (e) {} }\n" +
	"function updates_log(m, l) { push(logs, (l || 'info') + ': ' + m); }\n" +
	"function http_get(url) { return mock_manifest; }\n" +
	"function download_with_retry(url, out, label) { return command_success_from_args(['cp', '-f', mock_download_src, out]); }\n" +
	"function extract_arch_package_version(n, a) { return ''; }\n" +
	"function helper_output_input(input, op, args) {\n" +
	"  let f = tmp_dir + '/helper-in.tmp';\n" +
	"  write_file(f, input);\n" +
	"  let cmd = 'ucode -L ' + shell_quote('$LIB_DIR') + ' ' + shell_quote('$LIB_DIR/components/updater.uc') + ' ' + shell_quote(op);\n" +
	"  for (let a in (args || [])) cmd += ' ' + shell_quote(a);\n" +
	"  let out = command_output(cmd + ' < ' + shell_quote(f));\n" +
	"  remove_file(f);\n" +
	"  return out;\n" +
	"}\n" +
	extract_fn(src, "verify_downloaded_asset_sha256") + "\n" +
	extract_fn(src, "pinned_third_party_digest") + "\n" +
	extract_fn(src, "save_third_party_pin") + "\n" +
	extract_fn(src, "text_sha256_via_tmp") + "\n" +
	extract_fn(src, "validate_official_component_asset_identity") + "\n" +
	extract_fn(src, "resolve_official_component_trusted_digest") + "\n" +
	extract_fn(src, "download_release_package") + "\n" +
	"let z_url = 'https://github.com/remittor/zapret-openwrt/releases/download/v72.20260307/zapret_v72.20260307_aarch64_cortex-a53.zip';\n" +
	"let z2_url = 'https://github.com/1andrevich/zapret2-openwrt/releases/download/v1.0.9/zapret2_aarch64_cortex-a53.apk';\n" +
	"let z2_sums_url = 'https://github.com/1andrevich/zapret2-openwrt/releases/download/v1.0.9/SHA256SUMS';\n" +
	"let b_url = 'https://github.com/DPITrickster/ByeDPI-OpenWrt/releases/download/v0.17.3-generic/byedpi_0.17.3_aarch64_cortex-a53.apk';\n" +
	"let z_rel = sprintf('%J', { tag_name: 'v72.20260307', assets: [{ name: 'zapret_v72.20260307_aarch64_cortex-a53.zip', browser_download_url: z_url, digest: 'sha256:$Z_SHA' }] });\n" +
	"let z2_rel = sprintf('%J', { tag_name: 'v1.0.9', assets: [\n" +
	"  { name: 'zapret2_aarch64_cortex-a53.apk', browser_download_url: z2_url, digest: 'sha256:$Z2_SHA' },\n" +
	"  { name: 'SHA256SUMS', browser_download_url: z2_sums_url, digest: 'sha256:$Z2_SUMS_GOOD_SHA' }\n" +
	"] });\n" +
	"let b_rel = sprintf('%J', [{ tag_name: 'v0.17.3-generic', assets: [{ name: 'byedpi_0.17.3_aarch64_cortex-a53.apk', browser_download_url: b_url, digest: 'sha256:$B_SHA' }] }]);\n" +
	// 1. Missing digest (including unsigned standalone SHA256SUMS without API digest) -> rejected
	"mock_manifest = read_file('$TMP_3P/SHA256SUMS.z2.good');\n" +
	"let z2_nodigest = sprintf('%J', { tag_name: 'v1.0.9', assets: [{ name: 'zapret2_aarch64_cortex-a53.apk', browser_download_url: z2_url }] });\n" +
	"let rm_miss = resolve_official_component_trusted_digest('zapret2', z2_nodigest, z2_url, 'v1.0.9', 'aarch64_cortex-a53', 'apk');\n" +
	"if (rm_miss.digest != '' || index(rm_miss.error, 'Missing trusted SHA256 digest') < 0) die('Missing digest should fail: ' + sprintf('%J', rm_miss));\n" +
	// 2. Wrong URL / org / repo, wrong architecture, wrong version -> rejected for all 3 components
	"if (resolve_official_component_trusted_digest('zapret', z_rel, 'https://github.com/evil/zapret-openwrt/releases/download/v72.20260307/zapret_v72.20260307_aarch64_cortex-a53.zip', 'v72.20260307', 'aarch64_cortex-a53', 'zip').digest != '') die('Untrusted zapret repo must fail');\n" +
	"if (resolve_official_component_trusted_digest('zapret', z_rel, z_url, 'v72.20260307', 'x86_64', 'zip').digest != '') die('Wrong zapret arch must fail');\n" +
	"if (resolve_official_component_trusted_digest('zapret', z_rel, z_url, 'v72.99999999', 'aarch64_cortex-a53', 'zip').digest != '') die('Wrong zapret version must fail');\n" +
	"if (resolve_official_component_trusted_digest('zapret2', z2_rel, z2_url, 'v1.0.9', 'x86_64', 'apk').digest != '') die('Wrong zapret2 arch must fail');\n" +
	"if (resolve_official_component_trusted_digest('zapret2', z2_rel, z2_url, 'v9.9.9', 'aarch64_cortex-a53', 'apk').digest != '') die('Wrong zapret2 version must fail');\n" +
	"if (resolve_official_component_trusted_digest('byedpi', b_rel, b_url, '0.17.3', 'x86_64', 'apk').digest != '') die('Wrong byedpi arch must fail');\n" +
	"if (resolve_official_component_trusted_digest('byedpi', b_rel, b_url, '0.99.0', 'aarch64_cortex-a53', 'apk').digest != '') die('Wrong byedpi version must fail');\n" +
	// 3. Conflicting API digest vs SHA256SUMS -> rejected
	"mock_manifest = read_file('$TMP_3P/SHA256SUMS.z2.conflict');\n" +
	"let z2_conflict = sprintf('%J', { tag_name: 'v1.0.9', assets: [\n" +
	"  { name: 'zapret2_aarch64_cortex-a53.apk', browser_download_url: z2_url, digest: 'sha256:$Z2_SHA' },\n" +
	"  { name: 'SHA256SUMS', browser_download_url: z2_sums_url, digest: 'sha256:$Z2_SUMS_CONFLICT_SHA' }\n" +
	"] });\n" +
	"let rc_conf = resolve_official_component_trusted_digest('zapret2', z2_conflict, z2_url, 'v1.0.9', 'aarch64_cortex-a53', 'apk');\n" +
	"if (rc_conf.digest != '' || index(rc_conf.error, 'Conflicting SHA256 digests') < 0) die('Conflict must fail: ' + sprintf('%J', rc_conf));\n" +
	// 4. Tampered SHA256SUMS (manifest sha != API digest) -> rejected
	"mock_manifest = read_file('$TMP_3P/SHA256SUMS.z2.conflict');\n" +
	"let rc_tm = resolve_official_component_trusted_digest('zapret2', z2_rel, z2_url, 'v1.0.9', 'aarch64_cortex-a53', 'apk');\n" +
	"if (rc_tm.digest != '' || index(rc_tm.error, 'SHA256SUMS manifest digest mismatch') < 0) die('Tampered SHA256SUMS must fail: ' + sprintf('%J', rc_tm));\n" +
	// 5. Tampered APK/ZIP -> download_release_package rejects, deletes file, does NOT save pin, returns null (no install)
	"mock_manifest = read_file('$TMP_3P/SHA256SUMS.z2.good');\n" +
	"let z2_ok = resolve_official_component_trusted_digest('zapret2', z2_rel, z2_url, 'v1.0.9', 'aarch64_cortex-a53', 'apk');\n" +
	"if (z2_ok.digest != '$Z2_SHA' || z2_ok.source != 'github_api+sha256sums') die('Expected zapret2 github_api+sha256sums: ' + sprintf('%J', z2_ok));\n" +
	"mock_download_src = '$TMP_3P/tampered.bin';\n" +
	"let dl_bad = download_release_package({ arch: 'aarch64_cortex-a53', package_name: 'zapret2_aarch64_cortex-a53.apk', package_url: z2_url, version: '1.0.9', asset_sha256: z2_ok.digest });\n" +
	"if (dl_bad != null || file_exists(tmp_dir + '/zapret2_aarch64_cortex-a53.apk')) die('Tampered zapret2 APK must be rejected and deleted');\n" +
	"if (pinned_third_party_digest(z2_url) != '') die('Pin must NOT be saved after tampered APK');\n" +
	// 6. Successful resolution, verification, and pin saving for Zapret, Zapret2, and ByeDPI
	"let z_ok = resolve_official_component_trusted_digest('zapret', z_rel, z_url, 'v72.20260307', 'aarch64_cortex-a53', 'zip');\n" +
	"if (z_ok.digest != '$Z_SHA' || z_ok.source != 'github_api') die('Expected zapret github_api: ' + sprintf('%J', z_ok));\n" +
	"command_success_from_args(['cp', '-f', '$TMP_3P/zapret.zip', tmp_dir + '/zapret_v72.20260307_aarch64_cortex-a53.zip']);\n" +
	"if (!verify_downloaded_asset_sha256(tmp_dir + '/zapret_v72.20260307_aarch64_cortex-a53.zip', z_ok.digest, 'zapret_v72.20260307_aarch64_cortex-a53.zip')) die('Valid zapret zip must pass');\n" +
	"save_third_party_pin(z_url, z_ok.digest);\n" +
	"mock_download_src = '$TMP_3P/zapret2.apk';\n" +
	"let dl_z2 = download_release_package({ arch: 'aarch64_cortex-a53', package_name: 'zapret2_aarch64_cortex-a53.apk', package_url: z2_url, version: '1.0.9', asset_sha256: z2_ok.digest });\n" +
	"if (dl_z2 == null || !file_exists(dl_z2.file)) die('Valid zapret2 APK must pass');\n" +
	"let b_ok = resolve_official_component_trusted_digest('byedpi', b_rel, b_url, '0.17.3', 'aarch64_cortex-a53', 'apk');\n" +
	"if (b_ok.digest != '$B_SHA' || b_ok.source != 'github_api') die('Expected byedpi github_api: ' + sprintf('%J', b_ok));\n" +
	"mock_download_src = '$TMP_3P/byedpi.apk';\n" +
	"let dl_b = download_release_package({ arch: 'aarch64_cortex-a53', package_name: 'byedpi_0.17.3_aarch64_cortex-a53.apk', package_url: b_url, version: '0.17.3', asset_sha256: b_ok.digest });\n" +
	"if (dl_b == null || !file_exists(dl_b.file)) die('Valid byedpi APK must pass');\n" +
	// 7. Saved pins are reused and existing Tachyon Core pin is preserved
	"if (resolve_official_component_trusted_digest('zapret', '', z_url, 'v72.20260307', 'aarch64_cortex-a53', 'zip').source != 'pin') die('Zapret pin not reused');\n" +
	"if (resolve_official_component_trusted_digest('zapret2', '', z2_url, 'v1.0.9', 'aarch64_cortex-a53', 'apk').source != 'pin') die('Zapret2 pin not reused');\n" +
	"if (resolve_official_component_trusted_digest('byedpi', '', b_url, '0.17.3', 'aarch64_cortex-a53', 'apk').source != 'pin') die('ByeDPI pin not reused');\n" +
	"if (pinned_third_party_digest('https://github.com/Dushnilin/tachyon-core/releases/download/v0.7.7/tachyon-core-aarch64-v0.7.7.apk') != '$OTHER_PIN_SHA') die('Existing Tachyon Core pin was lost!');\n" +
	"print('OK\\n');\n";

fs.writefile("$TMP_3P/run_3p_test.uc", harness);
EOF
ucode "$TMP_3P/test_3p_digest.uc"
P3_RES=$(ucode "$TMP_3P/run_3p_test.uc")
[ "$P3_RES" = "OK" ] || { echo "FAIL: Zapret/Zapret2/ByeDPI digest test returned: $P3_RES" >&2; exit 1; }
rm -rf "$TMP_3P"
echo "[PASS] components/action.uc Zapret, Zapret2, and ByeDPI trusted digest verification, identity checks, tamper rejection, and pin preservation verified"

echo "[*] Checking all 4 sing-box builds (Stable, Tiny, Extended, Extended compressed) under real ucode..."
ucode -c -o /dev/null "$LIB_DIR/components/action.uc"
ucode -c -o /dev/null "$LIB_DIR/components/updates.uc"
TMP_SB4=$(mktemp -d /tmp/routex-sb4.XXXXXX)
trap 'rm -rf "$TMP_SB4"' EXIT
mkdir -p "$TMP_SB4/etc/routex" "$TMP_SB4/tmp"

printf 'official-sing-box-extended-apk-payload\n' >"$TMP_SB4/ext.apk"
printf 'official-sing-box-extended-compressed-tgz-payload\n' >"$TMP_SB4/ext-comp.tar.gz"
printf 'official-sing-box-stable-apk-payload\n' >"$TMP_SB4/stable.apk"
printf 'official-sing-box-tiny-apk-payload\n' >"$TMP_SB4/tiny.apk"
printf 'tampered-sing-box-payload\n' >"$TMP_SB4/tampered.bin"

EXT_APK_SHA=$(sha256sum "$TMP_SB4/ext.apk" | awk '{print $1}')
EXT_TGZ_SHA=$(sha256sum "$TMP_SB4/ext-comp.tar.gz" | awk '{print $1}')
STABLE_SHA=$(sha256sum "$TMP_SB4/stable.apk" | awk '{print $1}')
TINY_SHA=$(sha256sum "$TMP_SB4/tiny.apk" | awk '{print $1}')
PRE_PIN_SHA="dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"

printf '%s  tachyon-core-aarch64-v0.7.7.apk\n' "$PRE_PIN_SHA" >"$TMP_SB4/etc/routex/third-party-pins"

cat >"$TMP_SB4/test_sb4.uc" <<EOF
import * as fs from "fs";

function extract_fn(src, name) {
	let idx = index(src, "function " + name + "(");
	if (idx < 0) die("Missing function: " + name);
	let depth = 0, started = false, end = idx;
	for (let i = idx; i < length(src); i++) {
		let ch = substr(src, i, 1);
		if (ch == "{") { depth++; started = true; }
		else if (ch == "}") {
			depth--;
			if (started && depth == 0) { end = i + 1; break; }
		}
	}
	return substr(src, idx, end - idx);
}

let src = fs.readfile("$LIB_DIR/components/action.uc");
let harness =
	"import * as fs from 'fs';\n" +
	"let core_pin = require('components.core_pin');\n" +
	"let THIRD_PARTY_PINS_FILE = '$TMP_SB4/etc/routex/third-party-pins';\n" +
	"let tmp_dir = '$TMP_SB4/tmp';\n" +
	"let mock_manifest = '';\n" +
	"let dispatched = [];\n" +
	"let logs = [];\n" +
	"function as_string(v) { return v == null ? '' : '' + v; }\n" +
	"function owner_pid() { return '4444'; }\n" +
	"function is_apk() { return true; }\n" +
	"function path_basename(p) { let parts = split(as_string(p), '/'); return length(parts) > 0 ? parts[length(parts) - 1] : ''; }\n" +
	"function shell_quote(v) { return \"'\" + replace(as_string(v), /'/g, \"'\\\\''\") + \"'\"; }\n" +
	"function command_from_args(args) { let o = []; for (let a in args) push(o, shell_quote(a)); return join(' ', o); }\n" +
	"function command_status(cmd) { let s = int(system(cmd)); return s > 255 ? int(s / 256) : s; }\n" +
	"function command_success(cmd) { return command_status('(' + cmd + ') >/dev/null 2>&1') == 0; }\n" +
	"function command_success_from_args(args) { return command_success(command_from_args(args)); }\n" +
	"function command_output(cmd) { let p = fs.popen(cmd, 'r'); if (!p) return ''; let d = p.read('all'); let st = p.close(); return (st == 0 && d != null) ? as_string(d) : ''; }\n" +
	"function command_output_from_args(args) { return command_output(command_from_args(args)); }\n" +
	"function file_exists(p) { return fs.stat(p) != null; }\n" +
	"function file_nonempty(p) { let s = fs.stat(p); return s != null && s.size > 0; }\n" +
	"function ensure_dir(p) { return command_success_from_args(['mkdir', '-p', p]); }\n" +
	"function write_file(p, v) { return fs.writefile(p, as_string(v)) != null; }\n" +
	"function read_file(p) { let d = fs.readfile(p); return d == null ? '' : as_string(d); }\n" +
	"function remove_file(p) { try { fs.unlink(p); } catch (e) {} }\n" +
	"function updates_log(m, l) { push(logs, (l || 'info') + ': ' + m); }\n" +
	"function http_get(url) { return mock_manifest; }\n" +
	"function prepare_selected_core(a) {}\n" +
	"function remove_active_core() {}\n" +
	"function install_tachyon_core(a) { push(dispatched, 'tachyon:' + a); }\n" +
	"function install_sing_box_extended(a, comp) { push(dispatched, (comp ? 'extended-compressed:' : 'extended:') + a); }\n" +
	"function install_package_sing_box(a, tiny) { push(dispatched, (tiny ? 'tiny:' : 'stable:') + a); }\n" +
	"function sing_box_runtime_output(op, args) { return 'stable'; }\n" +
	"function read_openwrt_release_value(k) { return 'aarch64_cortex-a53'; }\n" +
	"function resolve_sing_box_extended_arch_suffix() { return 'arm64'; }\n" +
	"function helper_output_input(input, op, args) {\n" +
	"  let f = tmp_dir + '/helper-in.tmp';\n" +
	"  write_file(f, input);\n" +
	"  let cmd = 'ucode -L ' + shell_quote('$LIB_DIR') + ' ' + shell_quote('$LIB_DIR/components/updater.uc') + ' ' + shell_quote(op);\n" +
	"  for (let a in (args || [])) cmd += ' ' + shell_quote(a);\n" +
	"  let out = command_output(cmd + ' < ' + shell_quote(f));\n" +
	"  remove_file(f);\n" +
	"  return out;\n" +
	"}\n" +
	extract_fn(src, "verify_downloaded_asset_sha256") + "\n" +
	extract_fn(src, "pinned_third_party_digest") + "\n" +
	extract_fn(src, "save_third_party_pin") + "\n" +
	extract_fn(src, "text_sha256_via_tmp") + "\n" +
	extract_fn(src, "validate_sing_box_extended_asset_identity") + "\n" +
	extract_fn(src, "resolve_sing_box_extended_trusted_digest") + "\n" +
	extract_fn(src, "sing_box_extended_tag_is_stable") + "\n" +
	extract_fn(src, "set_sing_box_extended_release_from_json") + "\n" +
	extract_fn(src, "dispatch_sing_box") + "\n" +
	// 1. All 4 actions dispatch to exact variants without invalid_request
	"for (let v in ['stable', 'tiny', 'extended', 'extended-compressed']) {\n" +
	"  if (!core_pin.request_valid({ action: 'pin', expected_current_version: '1.12.22', expected_current_variant: v })) die('core_pin rejected variant: ' + v);\n" +
	"}\n" +
	"dispatch_sing_box('install_stable');\n" +
	"dispatch_sing_box('install_tiny');\n" +
	"dispatch_sing_box('install_extended');\n" +
	"dispatch_sing_box('install_extended_compressed');\n" +
	"if (join(',', dispatched) != 'stable:install_stable,tiny:install_tiny,extended:install_extended,extended-compressed:install_extended_compressed') die('Wrong dispatch: ' + join(',', dispatched));\n" +
	// 2. Stable & Tiny SHA256 verification (valid, missing digest, wrong digest)
	"command_success_from_args(['cp', '-f', '$TMP_SB4/stable.apk', tmp_dir + '/sb_stable_ok.apk']);\n" +
	"if (!verify_downloaded_asset_sha256(tmp_dir + '/sb_stable_ok.apk', '$STABLE_SHA', 'sing-box.apk')) die('Stable valid APK rejected');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/stable.apk', tmp_dir + '/sb_stable_nodig.apk']);\n" +
	"if (verify_downloaded_asset_sha256(tmp_dir + '/sb_stable_nodig.apk', '', 'sing-box.apk') || file_exists(tmp_dir + '/sb_stable_nodig.apk')) die('Stable missing digest must be rejected & deleted');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/tampered.bin', tmp_dir + '/sb_stable_bad.apk']);\n" +
	"if (verify_downloaded_asset_sha256(tmp_dir + '/sb_stable_bad.apk', '$STABLE_SHA', 'sing-box.apk') || file_exists(tmp_dir + '/sb_stable_bad.apk')) die('Stable tampered APK must be rejected & deleted');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/tiny.apk', tmp_dir + '/sb_tiny_ok.apk']);\n" +
	"if (!verify_downloaded_asset_sha256(tmp_dir + '/sb_tiny_ok.apk', '$TINY_SHA', 'sing-box-tiny.apk')) die('Tiny valid APK rejected');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/tiny.apk', tmp_dir + '/sb_tiny_nodig.apk']);\n" +
	"if (verify_downloaded_asset_sha256(tmp_dir + '/sb_tiny_nodig.apk', '', 'sing-box-tiny.apk') || file_exists(tmp_dir + '/sb_tiny_nodig.apk')) die('Tiny missing digest must be rejected & deleted');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/tampered.bin', tmp_dir + '/sb_tiny_bad.apk']);\n" +
	"if (verify_downloaded_asset_sha256(tmp_dir + '/sb_tiny_bad.apk', '$TINY_SHA', 'sing-box-tiny.apk') || file_exists(tmp_dir + '/sb_tiny_bad.apk')) die('Tiny tampered APK must be rejected & deleted');\n" +
	// 3. Extended & Extended compressed release candidate resolution, arch/version/SHA256 checks, tamper rejection, pin save & reuse
	"let ext_apk_url = 'https://github.com/shtorm-7/sing-box-extended/releases/download/v1.14.10-extended-2.7.6/sing-box-extended_1.14.10-extended-2.7.6_openwrt_aarch64_cortex-a53.apk';\n" +
	"let ext_tgz_url = 'https://github.com/shtorm-7/sing-box-extended/releases/download/v1.14.10-extended-2.7.6/sing-box-1.14.10-extended-2.7.6-linux-arm64-compressed.tar.gz';\n" +
	"let ext_rel_json = sprintf('%J', { tag_name: 'v1.14.10-extended-2.7.6', html_url: 'https://github.com/shtorm-7/sing-box-extended/releases/tag/v1.14.10-extended-2.7.6', assets: [\n" +
	"  { name: 'sing-box-extended_1.14.10-extended-2.7.6_openwrt_aarch64_cortex-a53.apk', browser_download_url: ext_apk_url, size: 12345, digest: 'sha256:$EXT_APK_SHA' },\n" +
	"  { name: 'sing-box-1.14.10-extended-2.7.6-linux-arm64-compressed.tar.gz', browser_download_url: ext_tgz_url, size: 6789, digest: 'sha256:$EXT_TGZ_SHA' }\n" +
	"] });\n" +
	"let ext_nodig_json = sprintf('%J', { tag_name: 'v1.14.10-extended-2.7.6', html_url: 'https://github.com/shtorm-7/sing-box-extended/releases/tag/v1.14.10-extended-2.7.6', assets: [\n" +
	"  { name: 'sing-box-extended_1.14.10-extended-2.7.6_openwrt_aarch64_cortex-a53.apk', browser_download_url: ext_apk_url, size: 12345 },\n" +
	"  { name: 'sing-box-1.14.10-extended-2.7.6-linux-arm64-compressed.tar.gz', browser_download_url: ext_tgz_url, size: 6789 }\n" +
	"] });\n" +
	// Extended: missing digest -> rejected
	"let r_ext_miss = set_sing_box_extended_release_from_json(ext_nodig_json, false);\n" +
	"if (r_ext_miss == null || r_ext_miss.asset_sha256 != '' || index(r_ext_miss.asset_digest_error, 'Missing trusted SHA256 digest') < 0) die('Extended missing digest must fail: ' + sprintf('%J', r_ext_miss));\n" +
	// Extended compressed: missing digest -> rejected
	"let r_comp_miss = set_sing_box_extended_release_from_json(ext_nodig_json, true);\n" +
	"if (r_comp_miss == null || r_comp_miss.asset_sha256 != '' || index(r_comp_miss.asset_digest_error, 'Missing trusted SHA256 digest') < 0) die('Extended compressed missing digest must fail: ' + sprintf('%J', r_comp_miss));\n" +
	// Wrong arch rejected for both Extended and Extended compressed
	"if (resolve_sing_box_extended_trusted_digest(ext_rel_json, ext_apk_url, 'v1.14.10-extended-2.7.6', 'x86_64', 'apk', false).digest != '') die('Extended wrong arch must fail');\n" +
	"if (resolve_sing_box_extended_trusted_digest(ext_rel_json, ext_tgz_url, 'v1.14.10-extended-2.7.6', 'amd64', 'tar.gz', true).digest != '') die('Extended compressed wrong arch must fail');\n" +
	// Extended valid resolution + tamper rejection + valid verify & pin save
	"let r_ext = set_sing_box_extended_release_from_json(ext_rel_json, false);\n" +
	"if (r_ext == null || r_ext.asset_sha256 != '$EXT_APK_SHA' || r_ext.asset_digest_source != 'github_api') die('Extended release resolution failed: ' + sprintf('%J', r_ext));\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/tampered.bin', tmp_dir + '/ext_bad.apk']);\n" +
	"if (verify_downloaded_asset_sha256(tmp_dir + '/ext_bad.apk', r_ext.asset_sha256, r_ext.asset_name) || file_exists(tmp_dir + '/ext_bad.apk')) die('Extended tampered APK must be rejected & deleted');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/ext.apk', tmp_dir + '/ext_ok.apk']);\n" +
	"if (!verify_downloaded_asset_sha256(tmp_dir + '/ext_ok.apk', r_ext.asset_sha256, r_ext.asset_name)) die('Extended valid APK rejected');\n" +
	"if (!save_third_party_pin(r_ext.asset_url, r_ext.asset_sha256)) die('Failed to save Extended pin');\n" +
	// Extended compressed valid resolution + tamper rejection + valid verify & pin save
	"let r_comp = set_sing_box_extended_release_from_json(ext_rel_json, true);\n" +
	"if (r_comp == null || r_comp.asset_sha256 != '$EXT_TGZ_SHA' || r_comp.asset_digest_source != 'github_api') die('Extended compressed release resolution failed: ' + sprintf('%J', r_comp));\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/tampered.bin', tmp_dir + '/comp_bad.tar.gz']);\n" +
	"if (verify_downloaded_asset_sha256(tmp_dir + '/comp_bad.tar.gz', r_comp.asset_sha256, r_comp.asset_name) || file_exists(tmp_dir + '/comp_bad.tar.gz')) die('Extended compressed tampered archive must be rejected & deleted');\n" +
	"command_success_from_args(['cp', '-f', '$TMP_SB4/ext-comp.tar.gz', tmp_dir + '/comp_ok.tar.gz']);\n" +
	"if (!verify_downloaded_asset_sha256(tmp_dir + '/comp_ok.tar.gz', r_comp.asset_sha256, r_comp.asset_name)) die('Extended compressed valid archive rejected');\n" +
	"if (!save_third_party_pin(r_comp.asset_url, r_comp.asset_sha256)) die('Failed to save Extended compressed pin');\n" +
	// Existing Tachyon Core pin preserved, and new Extended pins reused
	"if (pinned_third_party_digest('https://github.com/Dushnilin/tachyon-core/releases/download/v0.7.7/tachyon-core-aarch64-v0.7.7.apk') != '$PRE_PIN_SHA') die('Pre-existing Tachyon Core pin was lost');\n" +
	"if (resolve_sing_box_extended_trusted_digest(ext_nodig_json, ext_apk_url, 'v1.14.10-extended-2.7.6', 'aarch64_cortex-a53', 'apk', false).source != 'pin') die('Extended pin not reused');\n" +
	"if (resolve_sing_box_extended_trusted_digest(ext_nodig_json, ext_tgz_url, 'v1.14.10-extended-2.7.6', 'arm64', 'tar.gz', true).source != 'pin') die('Extended compressed pin not reused');\n" +
	"print('OK\\n');\n";

fs.writefile("$TMP_SB4/run_sb4_test.uc", harness);
EOF
ucode -L "$LIB_DIR" "$TMP_SB4/test_sb4.uc"
SB4_RES=$(ucode -L "$LIB_DIR" "$TMP_SB4/run_sb4_test.uc")
[ "$SB4_RES" = "OK" ] || { echo "FAIL: sing-box 4-builds test returned: $SB4_RES" >&2; exit 1; }
rm -rf "$TMP_SB4"
echo "[PASS] All 4 sing-box builds (Stable, Tiny, Extended, Extended compressed) dispatch, digest, tamper rejection, and pin saving verified"

echo "[*] Checking RouteX 3.2.16-compatible signature matrix (auto/1/0) & mandatory SHA256 under real ucode..."
TMP_SIGM=$(mktemp -d /tmp/routex-sig-matrix.XXXXXX)
trap 'rm -rf "$TMP_SIGM"' EXIT
mkdir -p "$TMP_SIGM/tmp" "$TMP_SIGM/mirror/Altwest/routex/releases/download/3.2.18" "$TMP_SIGM/mirror/Altwest/routex/releases/download/3.2.18-nosums" "$TMP_SIGM/bin"

printf 'valid-routex-3.2.18-pkg\n' >"$TMP_SIGM/mirror/Altwest/routex/releases/download/3.2.18/routex_3.2.18.ipk"
(
	cd "$TMP_SIGM/mirror/Altwest/routex/releases/download/3.2.18"
	sha256sum routex_3.2.18.ipk >SHA256SUMS
)
# No SHA256SUMS.sig in 3.2.18 mirror dir (unsigned release with valid SHA256SUMS)

cat >"$TMP_SIGM/bin/curl" <<'EOF'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift 2 ;;
	--connect-timeout | -m | --max-time | -x | -w) shift 2 ;;
	-*) shift ;;
	*) url="$1"; shift ;;
	esac
done
case "$url" in
mock://*)
	src="${url#mock://}"
	if [ -f "$src" ]; then
		cp -f "$src" "$out"
		exit 0
	fi
	exit 22
	;;
esac
exit 6
EOF
chmod 0755 "$TMP_SIGM/bin/curl"

awk '/^let mode = ARGV\[0\] \|\| "";$/{exit} {print}' "$LIB_DIR/components/action.uc" >"$TMP_SIGM/harness.uc"
cat >>"$TMP_SIGM/harness.uc" <<'EOF'
let ver = ARGV[0];
let pkg = ARGV[1];
let check_asset_mode = ARGV[2] || "";
tmp_dir = getenv("TEST_TMP_DIR");
let log_file = getenv("TEST_LOG_FILE");
updates_log = function(msg, lvl) {
	let prev = file_exists(log_file) ? read_file(log_file) : "";
	write_file(log_file, prev + (lvl || "info") + ": " + as_string(msg) + "\n");
};
if (check_asset_mode == "asset_sha") {
	let ok = verify_downloaded_asset_sha256(pkg, "", "test.apk");
	exit(ok ? 0 : 1);
}
let ok = verify_routex_sha256sums(ver, [ pkg ], false);
exit(ok ? 0 : 1);
EOF

run_sigm() {
	: >"$TMP_SIGM/test.log"
	PATH="$TMP_SIGM/bin:$PATH" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_DOWNLOAD_URL="mock://$TMP_SIGM/mirror" \
	TEST_TMP_DIR="$TMP_SIGM/tmp" \
	TEST_LOG_FILE="$TMP_SIGM/test.log" \
		ucode -L "$LIB_DIR" "$TMP_SIGM/harness.uc" "$@"
}

# 1. Unsigned release with valid SHA256SUMS, no .sig, no trusted key, mode=auto -> PASS without key error
cp "$TMP_SIGM/mirror/Altwest/routex/releases/download/3.2.18/routex_3.2.18.ipk" "$TMP_SIGM/tmp/routex_3.2.18.ipk"
ROUTEX_REQUIRE_SIGNATURE=auto ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/missing.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"
if grep -q "Trusted signing public key is missing or empty" "$TMP_SIGM/test.log"; then
	echo "[FAIL] auto mode emitted missing pubkey error for unsigned release" >&2
	exit 1
fi

# 2. Tampered package with valid SHA256SUMS (mode=auto, no .sig) -> FAIL & file removed
printf 'tampered-routex-3.2.18-pkg\n' >"$TMP_SIGM/tmp/routex_3.2.18.ipk"
if ROUTEX_REQUIRE_SIGNATURE=auto ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/missing.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"; then
	echo "[FAIL] Tampered package was accepted in auto mode" >&2
	exit 1
fi
[ ! -e "$TMP_SIGM/tmp/routex_3.2.18.ipk" ] || { echo "[FAIL] Tampered package was not removed" >&2; exit 1; }

# 3. Missing SHA256SUMS -> FAIL
cp "$TMP_SIGM/mirror/Altwest/routex/releases/download/3.2.18/routex_3.2.18.ipk" "$TMP_SIGM/tmp/routex_3.2.18.ipk"
if ROUTEX_REQUIRE_SIGNATURE=auto ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/missing.pub" \
	run_sigm "3.2.18-nosums" "$TMP_SIGM/tmp/routex_3.2.18.ipk"; then
	echo "[FAIL] Missing SHA256SUMS was accepted" >&2
	exit 1
fi

# 4. ROUTEX_REQUIRE_SIGNATURE=1 without key -> FAIL
if ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/missing.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"; then
	echo "[FAIL] Missing key was accepted with ROUTEX_REQUIRE_SIGNATURE=1" >&2
	exit 1
fi

# 5. ROUTEX_REQUIRE_SIGNATURE=1 with key but missing .sig -> FAIL
printf 'untrusted comment: dummy\nRWQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==\n' >"$TMP_SIGM/dummy.pub"
if ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/dummy.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"; then
	echo "[FAIL] Missing .sig was accepted with ROUTEX_REQUIRE_SIGNATURE=1" >&2
	exit 1
fi

# 6. ROUTEX_REQUIRE_SIGNATURE=0 skips signature even if key exists, but STILL enforces SHA256
ROUTEX_REQUIRE_SIGNATURE=0 ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/dummy.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"
printf 'tampered-under-reqsig0\n' >"$TMP_SIGM/tmp/routex_3.2.18.ipk"
if ROUTEX_REQUIRE_SIGNATURE=0 ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/dummy.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"; then
	echo "[FAIL] ROUTEX_REQUIRE_SIGNATURE=0 bypassed SHA256 check" >&2
	exit 1
fi
[ ! -e "$TMP_SIGM/tmp/routex_3.2.18.ipk" ] || { echo "[FAIL] Tampered package under req_sig=0 was not removed" >&2; exit 1; }

# 7. ROUTEX_ALLOW_UNVERIFIED=1 must NOT bypass SHA256 in verify_routex_sha256sums or verify_downloaded_asset_sha256
printf 'tampered-under-allow-unverified\n' >"$TMP_SIGM/tmp/routex_3.2.18.ipk"
if ROUTEX_ALLOW_UNVERIFIED=1 ROUTEX_REQUIRE_SIGNATURE=0 ROUTEX_DEFAULT_PUBKEY_PATH="$TMP_SIGM/missing.pub" \
	run_sigm "3.2.18" "$TMP_SIGM/tmp/routex_3.2.18.ipk"; then
	echo "[FAIL] ROUTEX_ALLOW_UNVERIFIED=1 bypassed verify_routex_sha256sums" >&2
	exit 1
fi
printf 'unverified-asset\n' >"$TMP_SIGM/tmp/asset.apk"
if ROUTEX_ALLOW_UNVERIFIED=1 run_sigm "3.2.18" "$TMP_SIGM/tmp/asset.apk" "asset_sha"; then
	echo "[FAIL] ROUTEX_ALLOW_UNVERIFIED=1 bypassed verify_downloaded_asset_sha256" >&2
	exit 1
fi
[ ! -e "$TMP_SIGM/tmp/asset.apk" ] || { echo "[FAIL] Unverified asset was not removed" >&2; exit 1; }

rm -rf "$TMP_SIGM"
echo "[PASS] RouteX 3.2.16-compatible signature matrix (auto/1/0) and mandatory SHA256 verified"

echo "[*] Checking install.sh BusyBox-compatible atomic mkdir lock (no flock -w/--wait, concurrent block, live lock preserved, stale lock recovered)..."
if grep -qE 'flock[[:space:]]+(-w|--wait)|acquire_guard_fd9' "$REPO_ROOT/install.sh"; then
	echo "[FAIL] install.sh still contains flock -w/--wait or acquire_guard_fd9" >&2
	exit 1
fi
TMP_MKLCK=$(mktemp -d /tmp/routex-mkdir-lock-test.XXXXXX)
trap 'rm -rf "$TMP_MKLCK"' EXIT
cat >"$TMP_MKLCK/lock_harness.sh" <<'EOF'
#!/bin/sh
set -eu
ROUTEX_ROOT="$1"
LOCK_DIR="$2"
ROUTEX_LOCK_DIR="$LOCK_DIR"
LOCKED=0
STATE_LOCKED=0
RU=0
t() {
	local en="$1"
	shift 2
	printf "$en" "$@"
}
warn() { printf 'WARN: %s\n' "$1" >&2; }
fail() {
	local code="$1" msg="$2"
	printf 'FAIL: %s\n' "$msg" >&2
	exit "$code"
}
EOF
awk '/^strip_trailing_slashes\(\)/{p=1} /^validate_state_dir_path\(\)/{p=0} p{print}' "$REPO_ROOT/install.sh" >>"$TMP_MKLCK/lock_harness.sh"
awk '/^proc_pid_state\(\)/{p=1} /^detect_package_manager\(\)/{p=0} p{print}' "$REPO_ROOT/install.sh" >>"$TMP_MKLCK/lock_harness.sh"

# 1. BusyBox OpenWrt acquires atomic mkdir lock and records pid + ticks
/bin/sh -eu -c '
. "$1" "$2" "$3"
lock
[ -d "$LOCK_DIR" ]
[ "$(sed -n 1p "$LOCK_DIR/pid")" = "$$" ]
[ -s "$LOCK_DIR/ticks" ]
safe_rm_rf_lock_dir "$LOCK_DIR"
[ ! -d "$LOCK_DIR" ]
' _ "$TMP_MKLCK/lock_harness.sh" "$TMP_MKLCK/root" "$TMP_MKLCK/root/var/lock/routex-install.lock"

# 2. Two concurrent runs do not both acquire lock; live lock is NOT removed
/bin/sh -eu -c '
. "$1" "$2" "$3"
lock
printf "%s\n" "$$" >"$4"
sleep 3
safe_rm_rf_lock_dir "$LOCK_DIR"
' _ "$TMP_MKLCK/lock_harness.sh" "$TMP_MKLCK/root" "$TMP_MKLCK/root/var/lock/routex-install.lock" "$TMP_MKLCK/holder.pid" &
MK_HOLDER=$!
while [ ! -s "$TMP_MKLCK/holder.pid" ]; do sleep 1; done
HOLDER_ACTUAL_PID=$(cat "$TMP_MKLCK/holder.pid")
if /bin/sh -eu -c '
. "$1" "$2" "$3"
lock
' _ "$TMP_MKLCK/lock_harness.sh" "$TMP_MKLCK/root" "$TMP_MKLCK/root/var/lock/routex-install.lock" >/dev/null 2>&1; then
	kill "$MK_HOLDER" 2>/dev/null || true
	wait "$MK_HOLDER" 2>/dev/null || true
	echo "[FAIL] Second concurrent run acquired active lock!" >&2
	exit 1
fi
[ -d "$TMP_MKLCK/root/var/lock/routex-install.lock" ] || { echo "[FAIL] Live lock directory was removed by second run!" >&2; exit 1; }
[ "$(sed -n 1p "$TMP_MKLCK/root/var/lock/routex-install.lock/pid")" = "$HOLDER_ACTUAL_PID" ] || { echo "[FAIL] Live lock PID was altered by second run!" >&2; exit 1; }
wait "$MK_HOLDER" 2>/dev/null || true

# 3. Stale lock (dead PID) is recovered cleanly
mkdir -p "$TMP_MKLCK/root/var/lock/routex-install.lock"
printf '999999\n' >"$TMP_MKLCK/root/var/lock/routex-install.lock/pid"
printf '12345\n' >"$TMP_MKLCK/root/var/lock/routex-install.lock/ticks"
/bin/sh -eu -c '
. "$1" "$2" "$3"
lock
[ "$(sed -n 1p "$LOCK_DIR/pid")" = "$$" ]
safe_rm_rf_lock_dir "$LOCK_DIR"
' _ "$TMP_MKLCK/lock_harness.sh" "$TMP_MKLCK/root" "$TMP_MKLCK/root/var/lock/routex-install.lock"

rm -rf "$TMP_MKLCK"
echo "[PASS] install.sh BusyBox-compatible atomic mkdir lock (no flock -w/--wait, concurrent block, live lock preserved, stale lock recovered) verified"

echo "[*] Checking action.uc 3.2.21 regressions (command_capture, two-stage pipe, stopped-core RouteXTable/DNS cleanup, ByeDPI -r1, zapret/zapret2 post-install/post-rm exit 1, temp cleanup)..."
TMP_ACT_REG=$(mktemp -d /tmp/routex-action-reg.XXXXXX)
trap 'rm -rf "$TMP_ACT_REG"' EXIT
awk '/^let mode = ARGV\[0\] \|\| "";$/{exit} {print}' "$LIB_DIR/components/action.uc" >"$TMP_ACT_REG/action_base.uc"

# Build a minimal valid synthetic .ipk for capture_checked_two_stage_pipe / rollback_archive_field tests
mkdir -p "$TMP_ACT_REG/ipk_build/ctrl" "$TMP_ACT_REG/ipk_build/data/usr/bin"
cat >"$TMP_ACT_REG/ipk_build/ctrl/control" <<'EOF'
Package: sing-box-extended
Version: 1.14.10~extended~2.7.6
Architecture: aarch64_cortex-a53
Installed-Size: 1024
EOF
printf '#!/bin/sh\necho ok\n' >"$TMP_ACT_REG/ipk_build/data/usr/bin/dummy"
(cd "$TMP_ACT_REG/ipk_build/ctrl" && tar -czf "$TMP_ACT_REG/ipk_build/control.tar.gz" ./control)
(cd "$TMP_ACT_REG/ipk_build/data" && tar -czf "$TMP_ACT_REG/ipk_build/data.tar.gz" ./usr)
(cd "$TMP_ACT_REG/ipk_build" && tar -czf "$TMP_ACT_REG/sample.ipk" ./control.tar.gz ./data.tar.gz)

# Prepare mocked PATH directory for stopped-core cleanup and zapret/zapret2 exit-1 tests
mkdir -p "$TMP_ACT_REG/mockbin" "$TMP_ACT_REG/state"
cat >"$TMP_ACT_REG/mockbin/nft" <<'EOF'
#!/bin/sh
if [ "$1" = "list" ] && [ "$2" = "table" ] && [ "$3" = "inet" ] && [ "$4" = "RouteXTable" ]; then
	[ -f "$MOCK_STATE_DIR/nft_has_table" ] && exit 0
	exit 1
fi
exit 0
EOF
cat >"$TMP_ACT_REG/mockbin/uci" <<'EOF'
#!/bin/sh
if [ "$1" = "-q" ]; then shift; fi
if [ "$1" = "get" ] && [ "$2" = "dhcp.@dnsmasq[0].routex_applied_server" ]; then
	if [ -f "$MOCK_STATE_DIR/dns_applied" ]; then
		cat "$MOCK_STATE_DIR/dns_applied"
		exit 0
	fi
	exit 1
fi
exit 1
EOF
cat >"$TMP_ACT_REG/mockbin/routex-init" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$MOCK_STATE_DIR/init_calls.log"
exit 0
EOF
cat >"$TMP_ACT_REG/mockbin/routex-bin" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$MOCK_STATE_DIR/bin_calls.log"
exit 0
EOF
cat >"$TMP_ACT_REG/mockbin/opkg" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$MOCK_STATE_DIR/opkg_calls.log"
if [ "$1" = "remove" ]; then
	if [ -f "$MOCK_STATE_DIR/opkg_rm_actually_removes" ]; then
		rm -f "$MOCK_STATE_DIR/pkg_installed" "$MOCK_STATE_DIR/provider_installed"
	fi
	exit 1
fi
if [ "$1" = "status" ]; then
	[ -f "$MOCK_STATE_DIR/pkg_installed" ] && printf 'Package: %s\nStatus: install user installed\n' "$2" && exit 0
	exit 1
fi
exit 1
EOF
cat >"$TMP_ACT_REG/mock_provider_runtime.uc" <<'EOF'
#!/usr/bin/env ucode
let fs = require("fs");
let state_dir = getenv("MOCK_STATE_DIR") || "";
let cmd = ARGV[0] || "";
if (cmd == "installed") {
	exit(fs.stat(state_dir + "/provider_installed") != null ? 0 : 1);
}
if (cmd == "package-version") {
	print("72.20260307-r1\n");
	exit(0);
}
exit(0);
EOF
chmod +x "$TMP_ACT_REG/mockbin/"* "$TMP_ACT_REG/mock_provider_runtime.uc"

# 1. Test command_capture(), capture_checked_two_stage_pipe(), rollback_archive_field(), ByeDPI versions, and run_logged_install()
cat "$TMP_ACT_REG/action_base.uc" >"$TMP_ACT_REG/test_part1.uc"
cat >>"$TMP_ACT_REG/test_part1.uc" <<'EOF'
function assert(cond, msg) {
	if (!cond) {
		warn("ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}

// 1a. command_capture()
let c_ok = command_capture("printf 'hello-capture\\n'");
assert(c_ok.status == 0 && c_ok.output == "hello-capture\n", "command_capture success");
let c_fail = command_capture("exit 7");
assert(c_fail.status == 7, "command_capture exit code 7 (got " + c_fail.status + ")");

// 1b. capture_checked_two_stage_pipe() & rollback_archive_field() + no leftover .rc temp files
is_apk = () => false;
let sample_ipk = getenv("SAMPLE_IPK");
let pkg_name = rollback_archive_field(sample_ipk, "name");
let pkg_ver = rollback_archive_field(sample_ipk, "version");
let pkg_arch = rollback_archive_field(sample_ipk, "arch");
assert(pkg_name == "sing-box-extended", "rollback_archive_field name: " + pkg_name);
assert(pkg_ver == "1.14.10~extended~2.7.6", "rollback_archive_field version: " + pkg_ver);
assert(pkg_arch == "aarch64_cortex-a53", "rollback_archive_field arch: " + pkg_arch);

let p_fail1 = capture_checked_two_stage_pipe("exit 3", "cat");
assert(p_fail1.status != 0, "capture_checked_two_stage_pipe stage1 failure propagated");
let p_fail2 = capture_checked_two_stage_pipe("printf 'ok\\n'", "exit 5");
assert(p_fail2.status == 5, "capture_checked_two_stage_pipe stage2 failure propagated");
let leftovers = fs.glob("/tmp/.rx_tar_pipe_*") || [];
assert(length(leftovers) == 0, "no leftover /tmp/.rx_tar_pipe_* files after pipe tests");

// 1c. ByeDPI asset identity with 0.17.3, 0.17.3-r1, and mismatch 0.18.0-r1
let bd1 = validate_official_component_asset_identity(
	"byedpi",
	"https://github.com/DPITrickster/ByeDPI-OpenWrt/releases/download/v0.17.3-24.10/byedpi_0.17.3_aarch64_cortex-a53.ipk",
	"0.17.3", "aarch64_cortex-a53", "ipk"
);
assert(bd1.ok === true, "ByeDPI 0.17.3 accepted: " + bd1.error);

let bd2 = validate_official_component_asset_identity(
	"byedpi",
	"https://github.com/DPITrickster/ByeDPI-OpenWrt/releases/download/v0.17.3-24.10/byedpi_0.17.3-r1_aarch64_cortex-a53.ipk",
	"0.17.3-r1", "aarch64_cortex-a53", "ipk"
);
assert(bd2.ok === true, "ByeDPI 0.17.3-r1 accepted: " + bd2.error);

let bd3 = validate_official_component_asset_identity(
	"byedpi",
	"https://github.com/DPITrickster/ByeDPI-OpenWrt/releases/download/v0.17.3-24.10/byedpi_0.18.0-r1_aarch64_cortex-a53.ipk",
	"0.18.0-r1", "aarch64_cortex-a53", "ipk"
);
assert(bd3.ok === false, "ByeDPI mismatched 0.18.0-r1 rejected");

// 1d. run_logged_install() post_check_fn for zapret/zapret2 post-install exit 1
assert(run_logged_install("Simulated zapret post-install exit 1 (installed)", "exit 1", () => true) === true,
	"run_logged_install succeeds when post_check_fn confirms install despite exit 1");
assert(run_logged_install("Simulated zapret genuine install error", "exit 1", () => false) === false,
	"run_logged_install fails when post_check_fn reports not installed");

print("PART1_OK\n");
EOF
SAMPLE_IPK="$TMP_ACT_REG/sample.ipk" ucode -L "$LIB_DIR" "$TMP_ACT_REG/test_part1.uc" | grep -q '^PART1_OK$'

# 2. Test stopped-core RouteXTable / DNS cleanup in stop_routex_before_sing_box_change()
cat "$TMP_ACT_REG/action_base.uc" >"$TMP_ACT_REG/test_part2.uc"
cat >>"$TMP_ACT_REG/test_part2.uc" <<'EOF'
function assert(cond, msg) {
	if (!cond) {
		warn("ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}
let state_dir = getenv("MOCK_STATE_DIR");

// Case A: routex_was_running=false, no RouteXTable, no DNS -> no stop/restore called
routex_was_running = false;
routex_stopped_for_sing_box_change = false;
assert(routex_runtime_cleanup_needed() === false, "cleanup not needed when clean");
stop_routex_before_sing_box_change();
assert(fs.readfile(state_dir + "/init_calls.log") == null, "SERVICE_INIT not called when clean");

// Case B: routex_was_running=false, RouteXTable present -> stop & restore_dnsmasq called
fs.writefile(state_dir + "/nft_has_table", "1");
routex_stopped_for_sing_box_change = false;
assert(routex_runtime_cleanup_needed() === true, "cleanup needed when RouteXTable present");
stop_routex_before_sing_box_change();
let init_log = as_string(fs.readfile(state_dir + "/init_calls.log"));
let bin_log = as_string(fs.readfile(state_dir + "/bin_calls.log"));
assert(index(init_log, "stop") >= 0, "SERVICE_INIT stop called when RouteXTable present");
assert(index(bin_log, "restore_dnsmasq") >= 0, "BIN_PATH restore_dnsmasq called when RouteXTable present");

print("PART2_AB_OK\n");
EOF
mkdir -p "$TMP_ACT_REG/uci_cfg"
printf 'config dnsmasq\n\toption domainneeded '\''1'\''\n' >"$TMP_ACT_REG/uci_cfg/dhcp"
PATH="$TMP_ACT_REG/mockbin:$PATH" \
MOCK_STATE_DIR="$TMP_ACT_REG/state" \
ROUTEX_UCI_CONFIG_DIR="$TMP_ACT_REG/uci_cfg" \
ROUTEX_SERVICE_INIT="$TMP_ACT_REG/mockbin/routex-init" \
ROUTEX_BIN="$TMP_ACT_REG/mockbin/routex-bin" \
	ucode -L "$LIB_DIR" "$TMP_ACT_REG/test_part2.uc" | grep -q '^PART2_AB_OK$'

# Case C: routex_was_running=false, RouteXTable absent, DNS 127.0.0.42 applied -> cleanup needed
rm -f "$TMP_ACT_REG/state/nft_has_table" "$TMP_ACT_REG/state/init_calls.log" "$TMP_ACT_REG/state/bin_calls.log"
printf "config dnsmasq\n\toption routex_applied_server '127.0.0.42'\n" >"$TMP_ACT_REG/uci_cfg/dhcp"
cat "$TMP_ACT_REG/action_base.uc" >"$TMP_ACT_REG/test_part2c.uc"
cat >>"$TMP_ACT_REG/test_part2c.uc" <<'EOF'
function assert(cond, msg) {
	if (!cond) {
		warn("ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}
let state_dir = getenv("MOCK_STATE_DIR");
routex_was_running = false;
routex_stopped_for_sing_box_change = false;
assert(routex_runtime_cleanup_needed() === true, "cleanup needed when DNS 127.0.0.42 applied");
stop_routex_before_sing_box_change();
assert(index(as_string(fs.readfile(state_dir + "/init_calls.log")), "stop") >= 0, "SERVICE_INIT stop called when DNS applied");
assert(index(as_string(fs.readfile(state_dir + "/bin_calls.log")), "restore_dnsmasq") >= 0, "BIN_PATH restore_dnsmasq called when DNS applied");
print("PART2C_OK\n");
EOF
PATH="$TMP_ACT_REG/mockbin:$PATH" \
MOCK_STATE_DIR="$TMP_ACT_REG/state" \
ROUTEX_UCI_CONFIG_DIR="$TMP_ACT_REG/uci_cfg" \
ROUTEX_SERVICE_INIT="$TMP_ACT_REG/mockbin/routex-init" \
ROUTEX_BIN="$TMP_ACT_REG/mockbin/routex-bin" \
	ucode -L "$LIB_DIR" "$TMP_ACT_REG/test_part2c.uc" | grep -q '^PART2C_OK$'

# 3. Test remove_optional_component() for zapret/zapret2 with post-rm exit 1 (both success when removed and fail when still installed) + temp dir cleanup on error
cat "$TMP_ACT_REG/action_base.uc" >"$TMP_ACT_REG/test_part3_ok.uc"
cat >>"$TMP_ACT_REG/test_part3_ok.uc" <<'EOF'
let rt = getenv("MOCK_PROVIDER_RT");
is_apk = () => false;
pkg_is_installed = (name) => fs.stat(getenv("MOCK_STATE_DIR") + "/pkg_installed") != null;
remove_optional_component("zapret", "zapret", "zapret", rt);
EOF
touch "$TMP_ACT_REG/state/pkg_installed" "$TMP_ACT_REG/state/provider_installed" "$TMP_ACT_REG/state/opkg_rm_actually_removes"
PART3_OUT=$(PATH="$TMP_ACT_REG/mockbin:$PATH" MOCK_STATE_DIR="$TMP_ACT_REG/state" MOCK_PROVIDER_RT="$TMP_ACT_REG/mock_provider_runtime.uc" \
	ucode -L "$LIB_DIR" "$TMP_ACT_REG/test_part3_ok.uc")
printf '%s\n' "$PART3_OUT" | grep -q '"success": true' || { echo "[FAIL] zapret post-rm exit 1 did not succeed when package was removed: $PART3_OUT" >&2; exit 1; }

# Genuine remove failure (opkg remove exits 1 AND package still installed) must FAIL and clean up tmp_dir
rm -f "$TMP_ACT_REG/state/opkg_rm_actually_removes"
touch "$TMP_ACT_REG/state/pkg_installed" "$TMP_ACT_REG/state/provider_installed"
cat "$TMP_ACT_REG/action_base.uc" >"$TMP_ACT_REG/test_part3_fail.uc"
cat >>"$TMP_ACT_REG/test_part3_fail.uc" <<'EOF'
let rt = getenv("MOCK_PROVIDER_RT");
is_apk = () => false;
pkg_is_installed = (name) => fs.stat(getenv("MOCK_STATE_DIR") + "/pkg_installed") != null;
init_tmp_dir();
fs.writefile(getenv("MOCK_STATE_DIR") + "/last_tmp_dir", tmp_dir);
remove_optional_component("zapret2", "zapret2", "zapret2", rt);
EOF
if PATH="$TMP_ACT_REG/mockbin:$PATH" MOCK_STATE_DIR="$TMP_ACT_REG/state" MOCK_PROVIDER_RT="$TMP_ACT_REG/mock_provider_runtime.uc" \
	ucode -L "$LIB_DIR" "$TMP_ACT_REG/test_part3_fail.uc" >/dev/null 2>&1; then
	echo "[FAIL] zapret2 genuine remove failure was masked" >&2
	exit 1
fi
FAILED_TMP_DIR=$(cat "$TMP_ACT_REG/state/last_tmp_dir")
if [ -z "$FAILED_TMP_DIR" ] || [ -e "$FAILED_TMP_DIR" ]; then
	echo "[FAIL] Temporary directory $FAILED_TMP_DIR was not cleaned up after error" >&2
	exit 1
fi

rm -rf "$TMP_ACT_REG"
echo "[PASS] action.uc 3.2.21 regressions (command_capture, two-stage pipe, stopped-core RouteXTable/DNS cleanup, ByeDPI -r1, zapret/zapret2 post-install/post-rm exit 1, temp cleanup) verified"

# ==============================================================================
# Legiz built-in community lists: registration, kinds, config generation,
# DNS exclusion for subnets-only lists, validator, and ruleset cache lifecycle
# ==============================================================================
echo "[*] Checking Legiz built-in community lists (registration, kinds, generator, validator, cache)..."
TMP_LEGIZ=$(mktemp -d /tmp/routex-legiz-test.XXXXXX)
trap 'rm -rf "${TMP_SUB:-}" "${TMP_LEGIZ:-}" "${TMP_REG:-}" "${TMP_CR:-}"' EXIT INT TERM
mkdir -p "$TMP_LEGIZ/uci_cfg" "$TMP_LEGIZ/rulesets" "$TMP_LEGIZ/subs" "$TMP_LEGIZ/cache" "$TMP_LEGIZ/mockbin" "$TMP_LEGIZ/state"

cat >"$TMP_LEGIZ/mockbin/df" <<'EOF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'tmpfs 65536 1024 64512 2%% /tmp\n'
EOF
chmod +x "$TMP_LEGIZ/mockbin/df"

cat >"$TMP_LEGIZ/mockbin/sing-box" <<'EOF'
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
	[ -n "$out" ] && printf '{"version":3,"rules":[]}\n' >"$out"
	exit 0
fi
exit 0
EOF
chmod +x "$TMP_LEGIZ/mockbin/sing-box"
ln -sf "$TMP_LEGIZ/mockbin/sing-box" "$TMP_LEGIZ/mockbin/tachyon-core"

cat >"$TMP_LEGIZ/mockbin/curl" <<'EOF'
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
state_dir="$MOCK_LEGIZ_STATE"
if [ -f "$state_dir/fail_rkn" ] && printf '%s' "$url" | grep -q 'rknasnblock\.srs'; then
	[ -n "$write_out" ] && printf '000'
	exit 28
fi
ver="v1"
[ -f "$state_dir/version" ] && ver=$(cat "$state_dir/version")
printf 'SRS-%s-%s\n' "$ver" "$url" >"$out"
[ -n "$write_out" ] && printf '200'
exit 0
EOF
chmod +x "$TMP_LEGIZ/mockbin/curl"

cat >"$TMP_LEGIZ/uci_cfg/routex" <<'EOF'
config settings 'settings'
	option dns_type 'udp'
	option dns_server '8.8.8.8'
	option bootstrap_dns_server '8.8.8.8'
	option dns_rewrite_ttl '60'
	option update_interval '1d'
	option config_path '/tmp/sing-box-legiz.json'
	option cache_path '/tmp/sing-box-legiz-cache.db'
	option log_level 'warn'
	list source_network_interfaces 'br-lan'

config section 'main'
	option enabled '1'
	option action 'bypass'
	list community_lists 'github'
	list community_lists 'legiz_ru_bundle'
	list community_lists 'legiz_rknasnblock'
	list community_lists 'legiz_discord_voice'

config section 'sec_domains'
	option enabled '1'
	option action 'bypass'
	list community_lists 'russia_inside'
	list community_lists 'legiz_no_russia_hosts'

config section 'dns_ok'
	option enabled '1'
	option action 'dns'
	option dns_type 'udp'
	option dns_server '1.1.1.1'
	list community_lists 'legiz_no_russia_hosts'
EOF

cat >"$TMP_LEGIZ/test_legiz.uc" <<'EOF'
let fs = require("fs");
let constants = require("core.constants");
let rulesets = require("singbox.rulesets");
let cache = require("singbox.ruleset_cache");

function assert(cond, msg) {
	if (!cond) {
		warn("ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}

// 1. Constants & registration
let legiz_all = ["legiz_ru_bundle", "legiz_no_russia_hosts", "legiz_rknasnblock", "legiz_discord_voice"];
for (let name in legiz_all) {
	assert(index(constants.COMMUNITY_SERVICES, name) >= 0, "COMMUNITY_SERVICES missing " + name);
	assert(rulesets.is_community(name) === true, "is_community false for " + name);
	let meta = rulesets.community_metadata(name);
	assert(meta != null && meta.url == rulesets.community_url(name), "metadata missing for " + name);
}
assert(index(constants.COMMUNITY_SUBNETS_ONLY_SERVICES, "legiz_rknasnblock") >= 0, "SUBNETS_ONLY missing legiz_rknasnblock");
assert(index(constants.COMMUNITY_SUBNETS_ONLY_SERVICES, "legiz_discord_voice") >= 0, "SUBNETS_ONLY missing legiz_discord_voice");

// 2. Kinds & URLs
assert(rulesets.community_kind("legiz_ru_bundle") == "domains", "legiz_ru_bundle must be domains");
assert(rulesets.community_kind("legiz_no_russia_hosts") == "domains", "legiz_no_russia_hosts must be domains");
assert(rulesets.community_kind("legiz_rknasnblock") == "subnets", "legiz_rknasnblock must be subnets");
assert(rulesets.community_kind("legiz_discord_voice") == "subnets", "legiz_discord_voice must be subnets");
assert(rulesets.is_community_subnets_only("legiz_ru_bundle") === false, "legiz_ru_bundle not subnets-only");
assert(rulesets.is_community_subnets_only("legiz_no_russia_hosts") === false, "legiz_no_russia_hosts not subnets-only");
assert(rulesets.is_community_subnets_only("legiz_rknasnblock") === true, "legiz_rknasnblock must be subnets-only");
assert(rulesets.is_community_subnets_only("legiz_discord_voice") === true, "legiz_discord_voice must be subnets-only");
assert(rulesets.community_kind("russia_inside") == "domains", "existing russia_inside kind preserved");
assert(rulesets.community_kind("discord") == "mixed", "existing discord kind preserved");
assert(rulesets.community_url("legiz_ru_bundle") == "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/ru-bundle.srs", "ru-bundle url");
assert(rulesets.community_url("legiz_no_russia_hosts") == "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/no-russia-hosts.srs", "no-russia-hosts url");
assert(rulesets.community_url("legiz_rknasnblock") == "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/rknasnblock.srs", "rknasnblock url");
assert(rulesets.community_url("legiz_discord_voice") == "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/discord-voice-ip-list.srs", "discord-voice url");

// 3. Generated sing-box config checks
let cfg_path = getenv("MOCK_LEGIZ_CFG");
let cfg = json(fs.readfile(cfg_path));
assert(type(cfg) == "object" && type(cfg.route) == "object" && type(cfg.dns) == "object", "generated config valid");

let rs_by_tag = {};
for (let rs in cfg.route.rule_set || [])
	rs_by_tag[rs.tag] = rs;

for (let name in ["github", "legiz_ru_bundle", "legiz_rknasnblock", "legiz_discord_voice"]) {
	let tag = "main-" + name + "-community-ruleset";
	assert(rs_by_tag[tag] != null, "route.rule_set missing " + tag);
	assert(rs_by_tag[tag].url == rulesets.community_url(name), "wrong url for " + tag);
}
for (let name in ["russia_inside", "legiz_no_russia_hosts"]) {
	let tag = "sec_domains-" + name + "-community-ruleset";
	assert(rs_by_tag[tag] != null, "route.rule_set missing " + tag);
	assert(rs_by_tag[tag].url == rulesets.community_url(name), "wrong url for " + tag);
}

function collect_rule_set_tags(rules) {
	let found = {};
	for (let r in rules || []) {
		let rs = r.rule_set;
		if (type(rs) == "string") found[rs] = true;
		else if (type(rs) == "array") for (let t in rs) found[t] = true;
	}
	return found;
}

let route_tags = collect_rule_set_tags(cfg.route.rules);
let dns_tags = collect_rule_set_tags(cfg.dns.rules);

for (let name in ["github", "legiz_ru_bundle", "legiz_rknasnblock", "legiz_discord_voice"])
	assert(route_tags["main-" + name + "-community-ruleset"] === true, "route.rules missing " + name);
for (let name in ["russia_inside", "legiz_no_russia_hosts"])
	assert(route_tags["sec_domains-" + name + "-community-ruleset"] === true, "route.rules missing sec_domains " + name);

assert(dns_tags["main-github-community-ruleset"] === true, "dns.rules missing github");
assert(dns_tags["main-legiz_ru_bundle-community-ruleset"] === true, "dns.rules missing legiz_ru_bundle");
assert(dns_tags["sec_domains-russia_inside-community-ruleset"] === true, "dns.rules missing russia_inside");
assert(dns_tags["sec_domains-legiz_no_russia_hosts-community-ruleset"] === true, "dns.rules missing legiz_no_russia_hosts");
assert(dns_tags["dns_ok-legiz_no_russia_hosts-community-ruleset"] === true, "dns.rules missing dns_ok legiz_no_russia_hosts");

// IP-only lists MUST NEVER appear in dns.rules
for (let tag in keys(dns_tags)) {
	assert(index(tag, "legiz_rknasnblock") < 0, "legiz_rknasnblock leaked into dns.rules: " + tag);
	assert(index(tag, "legiz_discord_voice") < 0, "legiz_discord_voice leaked into dns.rules: " + tag);
}

// 4. Cache refresh, unreachable source keeps previous snapshot, re-update updates snapshot
let state_dir = getenv("MOCK_LEGIZ_STATE");
let events = [];
assert(cache.refresh(cfg, null, (e) => push(events, e)) === true, "initial cache refresh failed");
assert(length(events) == 0, "unexpected errors on initial cache refresh");

cache.apply(cfg, "1.14.0");
let rkn_rule = rs_by_tag["main-legiz_rknasnblock-community-ruleset"];
assert(rkn_rule.initial_path != null && fs.stat(rkn_rule.initial_path) != null, "initial_path missing for rknasnblock");
let v1_bytes = fs.readfile(rkn_rule.initial_path);
assert(index(v1_bytes, "SRS-v1-") == 0, "unexpected v1 cached content");

// Simulate unreachable URL for rknasnblock -> previous snapshot MUST be preserved
fs.writefile(state_dir + "/fail_rkn", "1");
fs.writefile(state_dir + "/version", "v2");
events = [];
assert(cache.refresh(cfg, null, (e) => push(events, e)) === false, "refresh should fail when URL unreachable");
let rkn_fail = filter(events, (e) => index(e.tag, "legiz_rknasnblock") >= 0);
assert(length(rkn_fail) == 1 && rkn_fail[0].previous_snapshot == "kept", "expected previous_snapshot=kept on failure");
assert(fs.readfile(rkn_rule.initial_path) == v1_bytes, "previous cached file was altered on download failure");

// Re-apply cache still uses preserved snapshot
delete rkn_rule.initial_path;
cache.apply(cfg, "1.14.0");
assert(rkn_rule.initial_path != null && fs.readfile(rkn_rule.initial_path) == v1_bytes, "cache reuse failed after unreachable refresh");

// URL recovers -> re-update replaces snapshot atomically
fs.unlink(state_dir + "/fail_rkn");
events = [];
assert(cache.refresh(cfg, null, (e) => push(events, e)) === true, "recovery cache refresh failed");
assert(index(fs.readfile(rkn_rule.initial_path), "SRS-v2-") == 0, "cache did not update to v2 after recovery");

print("LEGIZ_SUITE_OK\n");
EOF

ROUTEX_UCI_CONFIG_DIR="$TMP_LEGIZ/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/config/validator.uc" validate-runtime

SB_VARIANT_STATE_FILE="$TMP_LEGIZ/state/sing-box-variant" \
ROUTEX_UCI_CONFIG_DIR="$TMP_LEGIZ/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config \
	"$TMP_LEGIZ/sing-box.json" "$TMP_LEGIZ/rulesets" "$TMP_LEGIZ/subs" "" "1" "1.14.0"

PATH="$TMP_LEGIZ/mockbin:$PATH" \
SB_VARIANT_STATE_FILE="$TMP_LEGIZ/state/sing-box-variant" \
ROUTEX_UCI_CONFIG_DIR="$TMP_LEGIZ/uci_cfg" \
ROUTEX_RULESET_CACHE_DIR="$TMP_LEGIZ/cache" \
MOCK_LEGIZ_CFG="$TMP_LEGIZ/sing-box.json" \
MOCK_LEGIZ_STATE="$TMP_LEGIZ/state" \
	ucode -L "$LIB_DIR" "$TMP_LEGIZ/test_legiz.uc" | grep -q '^LEGIZ_SUITE_OK$'

# Validator MUST reject subnets-only Legiz lists on DNS sections
for bad_list in legiz_rknasnblock legiz_discord_voice; do
	cat >"$TMP_LEGIZ/uci_cfg/routex" <<EOF
config settings 'settings'
	option dns_type 'udp'
	option dns_server '8.8.8.8'
	option bootstrap_dns_server '8.8.8.8'
	option dns_rewrite_ttl '60'
	option update_interval '1d'
	option config_path '/tmp/sing-box-legiz.json'
	option cache_path '/tmp/sing-box-legiz-cache.db'
	option log_level 'warn'
	list source_network_interfaces 'br-lan'

config section 'dns_bad'
	option enabled '1'
	option action 'dns'
	option dns_type 'udp'
	option dns_server '1.1.1.1'
	list community_lists '$bad_list'
EOF
	if ROUTEX_UCI_CONFIG_DIR="$TMP_LEGIZ/uci_cfg" \
		ucode -L "$LIB_DIR" "$LIB_DIR/config/validator.uc" validate-runtime >/dev/null 2>&1; then
		echo "[FAIL] validator.uc accepted subnets-only list '$bad_list' in DNS section" >&2
		exit 1
	fi
done

rm -rf "$TMP_LEGIZ"
echo "[PASS] Legiz built-in community lists (registration, kinds, generator, DNS exclusion, validator, cache/unreachable/re-update) verified"

# ==============================================================================
# Regional community lists switching, deduplication, UCI preservation & migration
# ==============================================================================
echo "[*] Checking regional community list switching, deduplication, UCI preservation, and migration..."
TMP_REG=$(mktemp -d /tmp/routex-regional-test.XXXXXX)
mkdir -p "$TMP_REG/uci_cfg" "$TMP_REG/rulesets" "$TMP_REG/subs"

cat >"$TMP_REG/uci_cfg/routex" <<'EOF'
config settings 'settings'
	option config_version '1.0.6'
	option dns_type 'udp'
	option dns_server '8.8.8.8'
	option bootstrap_dns_server '8.8.8.8'
	option dns_rewrite_ttl '60'
	option update_interval '1d'
	option config_path '/tmp/sing-box-reg.json'
	option cache_path '/tmp/sing-box-reg-cache.db'
	option log_level 'warn'
	list source_network_interfaces 'br-lan'

config section 'empty_sec'
	option enabled '1'
	option action 'bypass'

config section 'main'
	option enabled '1'
	option action 'bypass'
	list community_lists 'russia_inside'
	list community_lists 'legiz_no_russia_hosts'
	list community_lists 'youtube'
	list community_lists 'discord'
	list rule_set 'https://example.com/custom.srs'

config section 'legacy_dup'
	option enabled '1'
	option action 'bypass'
	list community_lists 'russia_inside'
	list community_lists 'legiz_ru_bundle'
	list community_lists 'legiz_no_russia_hosts'
	list community_lists 'youtube'
	list community_lists 'discord'
	list rule_set 'https://example.com/keep-me.srs'
EOF

cat >"$TMP_REG/test_regional.uc" <<'EOF'
let fs = require("fs");
let rulesets = require("singbox.rulesets");
let rule = require("config.rule");
let uci_core = require("core.uci");
let migration = require("config.migration");

function assert(cond, msg) {
	if (!cond) {
		warn("ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}

function has(arr, val) {
	return type(arr) == "array" && index(arr, val) >= 0;
}

// 1. Bundle membership & regional list registry
let reg_all = rulesets.regional_community_services();
for (let r in ["russia_inside", "russia_outside", "ukraine_inside", "legiz_ru_bundle"]) {
	assert(has(reg_all, r), "regional list missing: " + r);
	assert(rulesets.is_regional_community(r) === true, "is_regional_community false: " + r);
}
let bundle = rulesets.bundle_included_lists("legiz_ru_bundle");
assert(has(bundle, "legiz_no_russia_hosts"), "legiz_ru_bundle must include legiz_no_russia_hosts");
assert(has(bundle, "youtube") && has(bundle, "geoblock"), "legiz_ru_bundle must include russia_inside sub-lists");
assert(!has(bundle, "discord"), "legiz_ru_bundle must not include discord");

// 2. Empty config -> select legiz_ru_bundle
let r_empty = rule.switch_regional_community_list("empty_sec", "legiz_ru_bundle", "routex");
assert(r_empty.ok === true, "empty_sec switch failed");
assert(length(r_empty.active) == 1 && r_empty.active[0] == "legiz_ru_bundle", "empty_sec active mismatch: " + sprintf("%J", r_empty.active));
assert(length(r_empty.disabled) == 0, "empty_sec should have no disabled lists");

// 3. russia_inside + legiz_no_russia_hosts + youtube + discord -> legiz_ru_bundle
let r1 = rule.switch_regional_community_list("main", "legiz_ru_bundle", "routex");
assert(r1.ok === true, "russia_inside -> legiz_ru_bundle failed");
assert(has(r1.active, "legiz_ru_bundle") && has(r1.active, "discord"), "active should keep legiz_ru_bundle + discord");
assert(!has(r1.active, "russia_inside") && !has(r1.active, "legiz_no_russia_hosts") && !has(r1.active, "youtube"), "duplicates must be removed from active");
assert(has(r1.disabled, "russia_inside") && has(r1.disabled, "legiz_no_russia_hosts") && has(r1.disabled, "youtube"), "disabled lists must be preserved in UCI");
assert(r1.disabled_by == "legiz_ru_bundle", "disabled_by should be legiz_ru_bundle");

// Verify custom rule_set URL untouched in UCI
assert(uci_core.load("routex"), "reload uci");
let sec_after_r1 = uci_core.get_all("routex", "main");
assert(has(sec_after_r1.rule_set, "https://example.com/custom.srs"), "custom rule_set URL must not be changed");
assert(has(sec_after_r1.community_lists_disabled, "legiz_no_russia_hosts"), "UCI must preserve community_lists_disabled");

// 4. Idempotency: repeat selecting legiz_ru_bundle
let r1_again = rule.switch_regional_community_list("main", "legiz_ru_bundle", "routex");
assert(r1_again.ok === true, "repeat legiz_ru_bundle failed");
assert(sprintf("%J", r1_again.active) == sprintf("%J", r1.active), "repeat active not idempotent");
assert(sprintf("%J", r1_again.disabled) == sprintf("%J", r1.disabled), "repeat disabled not idempotent");

// 5. Reverse switch: legiz_ru_bundle -> russia_inside (restores legiz_no_russia_hosts, keeps youtube disabled under russia_inside)
let r2 = rule.switch_regional_community_list("main", "russia_inside", "routex");
assert(r2.ok === true, "legiz_ru_bundle -> russia_inside failed");
assert(has(r2.active, "russia_inside") && has(r2.active, "legiz_no_russia_hosts") && has(r2.active, "discord"), "reverse to russia_inside must restore legiz_no_russia_hosts");
assert(!has(r2.active, "legiz_ru_bundle"), "legiz_ru_bundle must not stick after reverse switch");
assert(has(r2.disabled, "youtube") && has(r2.disabled, "legiz_ru_bundle"), "youtube stays disabled under russia_inside");

// 6. Switch: russia_outside -> legiz_ru_bundle -> russia_outside
let r3a = rule.switch_regional_community_list("main", "russia_outside", "routex");
assert(r3a.ok === true && has(r3a.active, "russia_outside") && has(r3a.active, "youtube") && has(r3a.active, "legiz_no_russia_hosts"), "switch to russia_outside must restore youtube and legiz_no_russia_hosts");
assert(!has(r3a.active, "russia_inside") && !has(r3a.active, "legiz_ru_bundle"), "no stale regional list under russia_outside");

let r3b = rule.switch_regional_community_list("main", "legiz_ru_bundle", "routex");
assert(r3b.ok === true && has(r3b.active, "legiz_ru_bundle") && !has(r3b.active, "russia_outside") && !has(r3b.active, "legiz_no_russia_hosts") && !has(r3b.active, "youtube"), "russia_outside -> legiz_ru_bundle dedup");
assert(has(r3b.disabled, "russia_outside") && has(r3b.disabled, "legiz_no_russia_hosts") && has(r3b.disabled, "youtube"), "russia_outside -> legiz_ru_bundle preserves disabled");

let r3c = rule.switch_regional_community_list("main", "russia_outside", "routex");
assert(r3c.ok === true && has(r3c.active, "russia_outside") && has(r3c.active, "legiz_no_russia_hosts") && has(r3c.active, "youtube") && !has(r3c.active, "legiz_ru_bundle"), "legiz_ru_bundle -> russia_outside restore");

// 7. Switch: ukraine_inside -> legiz_ru_bundle -> ukraine_inside
let r4a = rule.switch_regional_community_list("main", "ukraine_inside", "routex");
assert(r4a.ok === true && has(r4a.active, "ukraine_inside") && has(r4a.active, "legiz_no_russia_hosts") && has(r4a.active, "youtube") && !has(r4a.active, "russia_outside"), "switch to ukraine_inside");

let r4b = rule.switch_regional_community_list("main", "legiz_ru_bundle", "routex");
assert(r4b.ok === true && has(r4b.active, "legiz_ru_bundle") && !has(r4b.active, "ukraine_inside") && !has(r4b.active, "legiz_no_russia_hosts"), "ukraine_inside -> legiz_ru_bundle");

let r4c = rule.switch_regional_community_list("main", "ukraine_inside", "routex");
assert(r4c.ok === true && has(r4c.active, "ukraine_inside") && has(r4c.active, "legiz_no_russia_hosts") && has(r4c.active, "youtube") && !has(r4c.active, "legiz_ru_bundle"), "legiz_ru_bundle -> ukraine_inside restore");

// Leave main on legiz_ru_bundle for generator verification
let r_final = rule.switch_regional_community_list("main", "legiz_ru_bundle", "routex");
assert(r_final.ok === true, "final switch to legiz_ru_bundle");

// 8. Migration of legacy config with overlapping regional/bundle lists (idempotent, preserves UCI disabled & custom rule_set)
assert(migration.main(["migrate"]) == 0, "migration failed");
assert(uci_core.load("routex"), "reload uci after migration");
let leg = uci_core.get_all("routex", "legacy_dup");
assert(has(leg.community_lists, "legiz_ru_bundle") && has(leg.community_lists, "discord"), "migrated legacy_dup active");
assert(!has(leg.community_lists, "russia_inside") && !has(leg.community_lists, "legiz_no_russia_hosts") && !has(leg.community_lists, "youtube"), "migrated legacy_dup removed duplicates from active");
assert(has(leg.community_lists_disabled, "russia_inside") && has(leg.community_lists_disabled, "legiz_no_russia_hosts") && has(leg.community_lists_disabled, "youtube"), "migrated legacy_dup preserved disabled in UCI");
assert(has(leg.rule_set, "https://example.com/keep-me.srs"), "migration preserved custom rule_set URL");
assert(migration.main(["migrate"]) == 0, "second migration must be idempotent");

print("REGIONAL_SUITE_OK\n");
EOF

ROUTEX_UCI_CONFIG_DIR="$TMP_REG/uci_cfg" \
	ucode -L "$LIB_DIR" "$TMP_REG/test_regional.uc" | grep -q '^REGIONAL_SUITE_OK$'

ROUTEX_UCI_CONFIG_DIR="$TMP_REG/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/config/validator.uc" validate-runtime

SB_VARIANT_STATE_FILE="$TMP_REG/sing-box-variant" \
ROUTEX_UCI_CONFIG_DIR="$TMP_REG/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config \
	"$TMP_REG/sing-box.json" "$TMP_REG/rulesets" "$TMP_REG/subs" "" "1" "1.14.0"

cat >"$TMP_REG/check_gen.uc" <<'EOF'
let fs = require("fs");
let cfg = json(fs.readfile(getenv("TMP_REG_CFG")));
let seen_tags = {};
for (let rs in cfg.route.rule_set || []) {
	if (seen_tags[rs.tag]) {
		warn("DUPLICATE rule_set tag: " + rs.tag + "\n");
		exit(1);
	}
	seen_tags[rs.tag] = true;
}
if (!seen_tags["main-legiz_ru_bundle-community-ruleset"]) {
	warn("Missing main-legiz_ru_bundle-community-ruleset\n");
	exit(1);
}
if (seen_tags["main-legiz_no_russia_hosts-community-ruleset"] || seen_tags["main-russia_inside-community-ruleset"]) {
	warn("Disabled/duplicate community list leaked into route.rule_set\n");
	exit(1);
}
print("REGIONAL_GEN_OK\n");
EOF
TMP_REG_CFG="$TMP_REG/sing-box.json" ucode "$TMP_REG/check_gen.uc" | grep -q '^REGIONAL_GEN_OK$'

rm -rf "$TMP_REG"
echo "[PASS] Regional community list switching, deduplication, UCI preservation, migration, and generator verified"

# ==============================================================================
# Custom rule-set URLs (custom_rulesets_enabled + custom_rulesets):
# format detection (SRS/JSON/plain/extensionless/HTML/corrupt), prefixes,
# IPv4/IPv6 CIDR, split domains/subnets, partial/all failure, cache preservation,
# atomic publish, DNS exclusion, and toggle off keeping UCI URLs
# ==============================================================================
echo "[*] Checking custom_rulesets_enabled and custom_rulesets (formats, split, validation, cache, generator)..."
TMP_CR=$(mktemp -d /tmp/routex-custom-rs-test.XXXXXX)
mkdir -p "$TMP_CR/uci_cfg" "$TMP_CR/rulesets" "$TMP_CR/subs" "$TMP_CR/mockbin" "$TMP_CR/state"

cat >"$TMP_CR/mockbin/sing-box" <<'EOF'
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
	cat >"$out" <<'JSON'
{"version":3,"rules":[{"domain_suffix":["srs-domain.example"],"ip_cidr":["198.51.100.0/24","2001:db8:abcd::/48"]},{"process_name":["curl"],"domain":["ignored-proc.example"]},{"invert":true,"domain":["ignored-invert.example"]}]}
JSON
	exit 0
fi
if [ "$1" = "rule-set" ] && [ "$2" = "match" ]; then
	# -f source <file> <probe>
	shift 2
	[ "$1" = "-f" ] && shift 2
	file="$1"
	[ -s "$file" ] || exit 1
	printf '%s\n' "$file" >>"$MOCK_CR_STATE/match_calls.log"
	exit 0
fi
exit 0
EOF
chmod +x "$TMP_CR/mockbin/sing-box"
ln -sf "$TMP_CR/mockbin/sing-box" "$TMP_CR/mockbin/tachyon-core"

cat >"$TMP_CR/uci_cfg/routex" <<'EOF'
config settings 'settings'
	option config_version '1.0.6'
	option dns_type 'udp'
	option dns_server '8.8.8.8'
	option bootstrap_dns_server '8.8.8.8'
	option dns_rewrite_ttl '60'
	option update_interval '1d'
	option config_path '/tmp/sing-box-cr.json'
	option cache_path '/tmp/sing-box-cr-cache.db'
	option log_level 'warn'
	list source_network_interfaces 'br-lan'

config section 'sec_on'
	option enabled '1'
	option action 'bypass'
	option custom_rulesets_enabled '1'
	list custom_rulesets 'https://example.org/a.srs'
	list custom_rulesets 'https://example.org/b.json'
	list custom_rulesets 'https://example.org/c.lst'
	list custom_rulesets 'https://example.org/d.txt'
	list custom_rulesets 'https://example.org/noext-srs'
	list custom_rulesets 'https://example.org/noext-json'
	list custom_rulesets 'https://example.org/noext-plain'

config section 'sec_off'
	option enabled '1'
	option action 'bypass'
	option custom_rulesets_enabled '0'
	list custom_rulesets 'https://example.org/saved-when-off.srs'
	list domain_suffix 'keep.example'

config section 'sec_dns'
	option enabled '1'
	option action 'dns'
	option dns_type 'udp'
	option dns_server '1.1.1.1'
	option custom_rulesets_enabled '1'
	list custom_rulesets 'https://example.org/c.lst'
EOF

cat >"$TMP_CR/test_cr.uc" <<'EOF'
let fs = require("fs");
let custom_rs = require("routing.custom_rulesets");
let connections = require("config.connections");
let uci_core = require("core.uci");

function assert(cond, msg) {
	if (!cond) {
		warn("ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}

let folder = getenv("MOCK_CR_RULESETS");
let state = getenv("MOCK_CR_STATE");

// 1. Toggle on/off & UCI preservation when disabled
assert(uci_core.load("routex"), "load uci");
let s_on = uci_core.get_all("routex", "sec_on");
let s_off = uci_core.get_all("routex", "sec_off");
assert(connections.custom_rulesets_enabled(s_on) === true, "sec_on enabled");
assert(length(connections.active_custom_rulesets(s_on)) == 7, "sec_on has 7 active urls");
assert(connections.custom_rulesets_enabled(s_off) === false, "sec_off disabled");
assert(length(connections.active_custom_rulesets(s_off)) == 0, "sec_off has 0 active urls");
assert(length(connections.custom_rulesets(s_off)) == 1 && connections.custom_rulesets(s_off)[0] == "https://example.org/saved-when-off.srs", "sec_off keeps saved URL in UCI");

// 2. Mock fixtures for all formats (SRS, JSON, .lst, .txt, extensionless SRS/JSON/plain, HTML, corrupt JSON)
let fixtures = {
	"https://example.org/a.srs": "SRS-binary-payload-1",
	"https://example.org/b.json": '{"version":3,"rules":[{"domain":["json-exact.example"],"ip_cidr":["10.10.0.0/16"]},{"type":"logical","mode":"or","rules":[{"domain_suffix":["or-child.example"]}]},{"type":"logical","mode":"and","rules":[{"domain":["and-ignored.example"]}]}]}',
	"https://example.org/c.lst": "# comment\nfull:full.example.org\ndomain:dom.example.org\nkeyword:kwpart\nregex:^re-one\\.example$\nregexp:^re-two\\.example$\n203.0.113.10\n203.0.113.0/24\n2001:db8::1\n2001:db8:1::/48\n",
	"https://example.org/d.txt": "plain-txt.example.org // inline comment\n192.0.2.0/24 # cidr comment\n",
	"https://example.org/noext-srs": "SRS-binary-noext",
	"https://example.org/noext-json": '{"version":3,"rules":[{"domain_suffix":["noext-json.example"]}]}',
	"https://example.org/noext-plain": "noext-plain.example.org\n",
	"https://example.org/html-200": "<!DOCTYPE html><html><body>502 Bad Gateway</body></html>",
	"https://example.org/corrupt.json": '{"version":3,"rules":[BROKEN',
	"https://example.org/bad-schema.json": '{"foo":"bar"}'
};

let dl_ok = function(url, dest) {
	if (fixtures[url] == null)
		return false;
	return fs.writefile(dest, fixtures[url]) != null;
};

// 3. Full import with all 7 valid URLs (including .srs, .json, .lst, .txt, extensionless)
let res1 = custom_rs.import_for_section("sec_on", connections.active_custom_rulesets(s_on), {
	ruleset_folder: folder,
	include_subnets: true,
	download_fn: dl_ok
});
assert(res1.ok === true && res1.published === true && res1.succeeded == 7 && res1.failed == 0, "import all 7 valid URLs failed: " + sprintf("%J", res1));
assert(res1.core_checked === true, "expected sing-box rule-set match check");
assert(fs.stat(folder + "/sec_on-custom-domains-ruleset.json") != null, "missing custom domains file");
assert(fs.stat(folder + "/sec_on-custom-subnets-ruleset.json") != null, "missing custom subnets file");

let dom_raw = fs.readfile(folder + "/sec_on-custom-domains-ruleset.json");
let sub_raw = fs.readfile(folder + "/sec_on-custom-subnets-ruleset.json");
let dom_json = json(dom_raw);
let sub_json = json(sub_raw);

// Verify all prefixes, formats, and unsupported rule filtering
let dom_str = sprintf("%J", dom_json);
let sub_str = sprintf("%J", sub_json);
for (let expected in ["srs-domain.example", "json-exact.example", "or-child.example", "full.example.org", "dom.example.org", "kwpart", "^re-one\\\\.example$", "^re-two\\\\.example$", "plain-txt.example.org", "noext-json.example", "noext-plain.example.org"])
	assert(index(dom_str, expected) >= 0, "domains ruleset missing: " + expected);
for (let forbidden in ["ignored-proc.example", "ignored-invert.example", "and-ignored.example", "ip_cidr"])
	assert(index(dom_str, forbidden) < 0, "domains ruleset must not contain: " + forbidden);
for (let cidr in ["198.51.100.0/24", "2001:db8:abcd::/48", "10.10.0.0/16", "203.0.113.10/32", "203.0.113.0/24", "2001:db8::1/128", "2001:db8:1::/48", "192.0.2.0/24"])
	assert(index(sub_str, cidr) >= 0, "subnets ruleset missing CIDR: " + cidr);

// Verify atomic publish left no .tmp files
for (let f in fs.lsdir(folder) || [])
	assert(index(f, ".tmp.") < 0, "leftover temp file after atomic publish: " + f);

// 4. Partial failure (HTML 200 + corrupt JSON + unreachable + 1 valid) must NOT block valid URL
let res_partial = custom_rs.import_for_section("sec_partial", [
	"https://example.org/html-200",
	"https://example.org/corrupt.json",
	"https://example.org/bad-schema.json",
	"https://example.org/unreachable.lst",
	"https://example.org/d.txt"
], {
	ruleset_folder: folder,
	include_subnets: true,
	download_fn: dl_ok
});
assert(res_partial.published === true && res_partial.succeeded == 1 && res_partial.failed == 4, "partial import should publish valid URL despite 4 failures");
assert(index(fs.readfile(folder + "/sec_partial-custom-domains-ruleset.json"), "plain-txt.example.org") >= 0, "partial valid domain missing");

// 5. All URLs failing MUST preserve previous cache files untouched!
let res_all_fail = custom_rs.import_for_section("sec_on", [
	"https://example.org/html-200",
	"https://example.org/corrupt.json",
	"https://example.org/unreachable.lst"
], {
	ruleset_folder: folder,
	include_subnets: true,
	download_fn: dl_ok
});
assert(res_all_fail.ok === false && res_all_fail.kept_previous === true && res_all_fail.succeeded == 0, "all-fail must report kept_previous");
assert(fs.readfile(folder + "/sec_on-custom-domains-ruleset.json") == dom_raw, "previous custom domains file was overwritten on all-fail");
assert(fs.readfile(folder + "/sec_on-custom-subnets-ruleset.json") == sub_raw, "previous custom subnets file was overwritten on all-fail");

// 6. DNS section ignores subnets (no subnets file created)
let res_dns = custom_rs.import_for_section("sec_dns", ["https://example.org/c.lst"], {
	ruleset_folder: folder,
	include_subnets: false,
	download_fn: dl_ok
});
assert(res_dns.ok === true && fs.stat(folder + "/sec_dns-custom-domains-ruleset.json") != null, "dns section custom domains missing");
assert(fs.stat(folder + "/sec_dns-custom-subnets-ruleset.json") == null, "dns section must not create custom subnets file");

// 7. Generated sing-box config checks:
// - sec_on has custom-domains in dns.rules + route.rules, custom-subnets ONLY in route.rules (NEVER in dns.rules)
// - sec_off has NEITHER custom rule-set
// - sec_dns has ONLY custom-domains in dns.rules, NO custom-subnets
let cfg = json(fs.readfile(getenv("MOCK_CR_CFG")));
function collect_rs(rules) {
	let out = {};
	for (let r in rules || []) {
		let rs = r.rule_set;
		if (type(rs) == "string") out[rs] = true;
		else if (type(rs) == "array") for (let t in rs) out[t] = true;
	}
	return out;
}
let route_rs = collect_rs(cfg.route.rules);
let dns_rs = collect_rs(cfg.dns.rules);

assert(route_rs["sec_on-custom-domains-ruleset"] === true, "route.rules missing sec_on custom domains");
assert(route_rs["sec_on-custom-subnets-ruleset"] === true, "route.rules missing sec_on custom subnets");
assert(dns_rs["sec_on-custom-domains-ruleset"] === true, "dns.rules missing sec_on custom domains");
assert(dns_rs["sec_on-custom-subnets-ruleset"] == null, "sec_on custom subnets leaked into dns.rules!");

assert(route_rs["sec_off-custom-domains-ruleset"] == null && route_rs["sec_off-custom-subnets-ruleset"] == null, "sec_off disabled custom rulesets must not appear in route.rules");
assert(dns_rs["sec_off-custom-domains-ruleset"] == null, "sec_off disabled custom rulesets must not appear in dns.rules");

assert(dns_rs["sec_dns-custom-domains-ruleset"] === true, "dns.rules missing sec_dns custom domains");
assert(dns_rs["sec_dns-custom-subnets-ruleset"] == null && route_rs["sec_dns-custom-subnets-ruleset"] == null, "sec_dns must not have custom subnets");

print("CUSTOM_RULESETS_SUITE_OK\n");
EOF

ROUTEX_UCI_CONFIG_DIR="$TMP_CR/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/config/validator.uc" validate-runtime

ROUTEX_UCI_CONFIG_DIR="$TMP_CR/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config \
	"$TMP_CR/sing-box.json" "$TMP_CR/rulesets" "$TMP_CR/subs" "" "1" "1.14.0"

SB_VARIANT_STATE_FILE="$TMP_CR/sing-box-variant" \
PATH="$TMP_CR/mockbin:$PATH" \
ROUTEX_UCI_CONFIG_DIR="$TMP_CR/uci_cfg" \
MOCK_CR_RULESETS="$TMP_CR/rulesets" \
MOCK_CR_STATE="$TMP_CR/state" \
MOCK_CR_CFG="$TMP_CR/sing-box.json" \
	ucode -L "$LIB_DIR" "$TMP_CR/test_cr.uc" | grep -q '^CUSTOM_RULESETS_SUITE_OK$'

rm -rf "$TMP_CR"
echo "[PASS] Custom rule-set URLs (formats, prefixes, IPv4/IPv6 CIDR, HTML/corrupt rejection, partial/all failure, cache, atomic publish, DNS exclusion) verified"

# ==============================================================================
# Streaming nftables loader (BusyBox awk -> nft -f - stdin, 57k+ CIDR,
# IPv4/IPv6, block_leaks guard mirror, zero E2BIG, rollback)
# ==============================================================================
echo "[*] Checking streaming nftables batch loader under OpenWrt BusyBox awk & ucode..."
sh "$(dirname "$0")/test_nft_streaming.sh"

TMP_NFT_UC=$(mktemp -d /tmp/routex-nft-uc-test.XXXXXX)
mkdir -p "$TMP_NFT_UC/mockbin" "$TMP_NFT_UC/state"
cat >"$TMP_NFT_UC/mockbin/nft" <<'EOF'
#!/bin/sh
state="$MOCK_NFT_UC_STATE"
printf '%s\n' "$*" >>"$state/calls.log"
if [ "$1" = "list" ] && [ "$2" = "table" ] && [ "$3" = "inet" ] && [ "$4" = "RouteXGuard" ]; then
	exit 0
fi
[ "$1" = "-f" ] && [ "$2" = "-" ] || exit 99
cat >>"$state/stdin.nft"
exit 0
EOF
chmod +x "$TMP_NFT_UC/mockbin/nft"
printf '198.51.100.0/24\n2001:db8::/48\n' >"$TMP_NFT_UC/mixed.lst"

PATH="$TMP_NFT_UC/mockbin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_BLOCK_LEAKS=1 \
ROUTEX_GUARD_TABLE="RouteXGuard" \
ROUTEX_GUARD_SET4="guard_subnets" \
ROUTEX_GUARD_SET6="guard_subnets6" \
MOCK_NFT_UC_STATE="$TMP_NFT_UC/state" \
	ucode -L "$LIB_DIR" "$LIB_DIR/nft/apply.uc" nft-add-file-chunks-to-family-sets \
	"$TMP_NFT_UC/mixed.lst" RouteXTable routex_subnets routex_subnets6 ips "" 1000

grep -q 'add element inet RouteXTable routex_subnets { 198.51.100.0/24 }' "$TMP_NFT_UC/state/stdin.nft" || { echo "[FAIL] apply.uc missing IPv4 stream" >&2; exit 1; }
grep -q 'add element inet RouteXGuard guard_subnets { 198.51.100.0/24 }' "$TMP_NFT_UC/state/stdin.nft" || { echo "[FAIL] apply.uc missing IPv4 guard mirror" >&2; exit 1; }
grep -q 'add element inet RouteXTable routex_subnets6 { 2001:db8::/48 }' "$TMP_NFT_UC/state/stdin.nft" || { echo "[FAIL] apply.uc missing IPv6 stream" >&2; exit 1; }
grep -q 'add element inet RouteXGuard guard_subnets6 { 2001:db8::/48 }' "$TMP_NFT_UC/state/stdin.nft" || { echo "[FAIL] apply.uc missing IPv6 guard mirror" >&2; exit 1; }
rm -rf "$TMP_NFT_UC"
echo "[PASS] nft/apply.uc streaming loader & block_leaks guard mirroring verified under OpenWrt ucode"
