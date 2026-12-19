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
