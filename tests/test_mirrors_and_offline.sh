#!/bin/sh
# shellcheck shell=dash
#
# Automated tests for RouteX mirror failover, GitHub proxies, jsDelivr,
# official HTTPS mirror, offline-dir, signature/SHA-256 enforcement,
# secret masking, rollback, and scripts/prepare-mirror.sh.

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
INSTALLER="$REPO_ROOT/install.sh"
PREPARE_MIRROR="$REPO_ROOT/scripts/prepare-mirror.sh"

PASS=0
FAIL=0
TMP_BASE=$(mktemp -d "${TMPDIR:-/tmp}/routex-mirror-test.XXXXXX")
trap 'rm -rf "$TMP_BASE"' EXIT

ok() {
	PASS=$((PASS + 1))
	printf '[PASS] %s\n' "$1"
}

bad() {
	FAIL=$((FAIL + 1))
	printf '[FAIL] %s\n' "$1" >&2
}

assert_eq() {
	local actual="$1" expected="$2" label="$3"
	if [ "$actual" = "$expected" ]; then
		ok "$label"
	else
		bad "$label (expected '$expected', got '$actual')"
	fi
}

assert_ne() {
	local actual="$1" unexpected="$2" label="$3"
	if [ "$actual" != "$unexpected" ]; then
		ok "$label"
	else
		bad "$label (unexpected '$unexpected')"
	fi
}

assert_file_contains() {
	local file="$1" needle="$2" label="$3"
	if [ -f "$file" ] && grep -Fq -- "$needle" "$file"; then
		ok "$label"
	else
		bad "$label (missing '$needle' in $file)"
	fi
}

assert_file_not_contains() {
	local file="$1" needle="$2" label="$3"
	if [ ! -f "$file" ] || ! grep -Fq -- "$needle" "$file"; then
		ok "$label"
	else
		bad "$label (unexpected '$needle' in $file)"
	fi
}

# Clean SYS_BIN without host opkg/apk
SYS_BIN="$TMP_BASE/sysbin"
mkdir -p "$SYS_BIN"
for tool in sh awk sed grep sha256sum openssl usign mktemp rm rmdir cp mv mkdir cat chmod tee tr sleep find head tail cut printf kill tar gzip uname stat; do
	tool_path=$(command -v "$tool" 2>/dev/null || true)
	if [ -n "$tool_path" ] && [ -x "$tool_path" ]; then
		ln -sf "$tool_path" "$SYS_BIN/$tool"
	fi
done

# Generate trusted and untrusted signing key pairs (OpenSSL PEM works everywhere)
KEY_DIR="$TMP_BASE/keys"
mkdir -p "$KEY_DIR"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$KEY_DIR/trusted.sec" >/dev/null 2>&1
openssl pkey -in "$KEY_DIR/trusted.sec" -pubout -out "$KEY_DIR/trusted.pub" >/dev/null 2>&1
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$KEY_DIR/untrusted.sec" >/dev/null 2>&1
openssl pkey -in "$KEY_DIR/untrusted.sec" -pubout -out "$KEY_DIR/untrusted.pub" >/dev/null 2>&1

sign_manifest() {
	local sec="$1" sums="$2" sig="$3"
	openssl dgst -sha256 -sign "$sec" -out "$sig" "$sums"
}

# Create a signed release directory with both ipk and apk packages
create_signed_release() {
	local dir="$1" ver="$2" sec="${3:-$KEY_DIR/trusted.sec}"
	mkdir -p "$dir"
	printf '{"schema":1,"name":"routex","version":"%s","tag":"%s"}\n' "$ver" "$ver" >"$dir/release.json"
	printf '#!/bin/sh\necho routex-installer-%s\n' "$ver" >"$dir/install.sh"
	for ext in ipk apk; do
		printf 'routex-%s-%s-payload\n' "$ver" "$ext" >"$dir/routex_${ver}.${ext}"
		printf 'luci-app-routex-%s-%s-payload\n' "$ver" "$ext" >"$dir/luci-app-routex_${ver}.${ext}"
		printf 'luci-i18n-routex-ru-%s-%s-payload\n' "$ver" "$ext" >"$dir/luci-i18n-routex-ru_${ver}.${ext}"
	done
	(
		cd "$dir"
		sha256sum \
			release.json \
			install.sh \
			"routex_${ver}.ipk" "routex_${ver}.apk" \
			"luci-app-routex_${ver}.ipk" "luci-app-routex_${ver}.apk" \
			"luci-i18n-routex-ru_${ver}.ipk" "luci-i18n-routex-ru_${ver}.apk" \
			>SHA256SUMS
	)
	sign_manifest "$sec" "$dir/SHA256SUMS" "$dir/SHA256SUMS.sig"
}

# Populate a source root with 3.2.6 (rollback) and 3.2.7 (target)
populate_mirror_layout() {
	local root="$1"
	mkdir -p "$root/latest" "$root/releases/3.2.6" "$root/releases/3.2.7"
	create_signed_release "$root/releases/3.2.6" "3.2.6"
	create_signed_release "$root/releases/3.2.7" "3.2.7"
	cp -f "$root/releases/3.2.7/release.json" "$root/latest/release.json"
}

populate_github_layout() {
	local root="$1"
	mkdir -p "$root/Altwest/routex/releases/latest/download" \
		"$root/Altwest/routex/releases/download/3.2.6" \
		"$root/Altwest/routex/releases/download/3.2.7"
	create_signed_release "$root/Altwest/routex/releases/download/3.2.6" "3.2.6"
	create_signed_release "$root/Altwest/routex/releases/download/3.2.7" "3.2.7"
	cp -f "$root/Altwest/routex/releases/download/3.2.7/release.json" "$root/Altwest/routex/releases/latest/download/release.json"
}

populate_jsdelivr_layout() {
	local root="$1"
	mkdir -p "$root/Altwest/routex@releases/latest" \
		"$root/Altwest/routex@releases/releases/3.2.6" \
		"$root/Altwest/routex@releases/releases/3.2.7" \
		"$root/Altwest/routex@3.2.6" \
		"$root/Altwest/routex@3.2.7"
	create_signed_release "$root/Altwest/routex@releases/releases/3.2.6" "3.2.6"
	create_signed_release "$root/Altwest/routex@releases/releases/3.2.7" "3.2.7"
	cp -f "$root/Altwest/routex@releases/releases/3.2.7/release.json" "$root/Altwest/routex@releases/latest/release.json"
	create_signed_release "$root/Altwest/routex@3.2.6" "3.2.6"
	create_signed_release "$root/Altwest/routex@3.2.7" "3.2.7"
}

# Sandbox setup for a single test case
setup_case() {
	local name="$1"
	SB="$TMP_BASE/$name"
	SB_ROOT="$SB/root"
	SB_BIN="$SB/bin"
	SB_LOG="$SB/install.log"
	SB_OUT="$SB/out.log"
	SB_EVENTS="$SB/events.log"
	SB_CURL_CALLS="$SB/curl.calls"
	SB_NET="$SB/net"

	mkdir -p \
		"$SB_ROOT/etc/init.d" \
		"$SB_ROOT/etc/config" \
		"$SB_ROOT/etc/routex" \
		"$SB_ROOT/var/lock" \
		"$SB_ROOT/tmp" \
		"$SB_ROOT/var/run/routex" \
		"$SB_ROOT/usr/lib/opkg" \
		"$SB_BIN" \
		"$SB_NET/mirror" \
		"$SB_NET/jsdelivr" \
		"$SB_NET/gh-proxy" \
		"$SB_NET/ghfast" \
		"$SB_NET/github"

	: >"$SB_LOG"
	: >"$SB_OUT"
	: >"$SB_EVENTS"
	: >"$SB_CURL_CALLS"

	# Install trusted public key on router
	cp -f "$KEY_DIR/trusted.pub" "$SB_ROOT/etc/routex/release-signing.pub"

	# Populate base dependencies in opkg status
	{
		for dep in ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full; do
			printf 'Package: %s\nVersion: 1.0\nStatus: install user installed\n\n' "$dep"
		done
	} >"$SB_ROOT/usr/lib/opkg/status"

	# Populate all mock sources by default
	populate_mirror_layout "$SB_NET/mirror"
	populate_jsdelivr_layout "$SB_NET/jsdelivr"
	populate_github_layout "$SB_NET/gh-proxy"
	populate_github_layout "$SB_NET/ghfast"
	populate_github_layout "$SB_NET/github"

	# Default source modes: ok
	printf 'ok\n' >"$SB_NET/mirror.mode"
	printf 'ok\n' >"$SB_NET/jsdelivr.mode"
	printf 'ok\n' >"$SB_NET/gh-proxy.mode"
	printf 'ok\n' >"$SB_NET/ghfast.mode"
	printf 'ok\n' >"$SB_NET/github.mode"

	# Mock curl with full URL logging, HTTP code reporting, and failure simulation
	cat >"$SB_BIN/curl" <<'EOF'
#!/bin/sh
out=""
url=""
write_out=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift 2 ;;
	--write-out=*) write_out="${1#--write-out=}"; shift ;;
	--connect-timeout | --max-time) shift 2 ;;
	-*) shift ;;
	*) url="$1"; shift ;;
	esac
done

printf '%s\n' "$url" >>"$SB_CURL_CALLS"

if [ -f "$SB_NET/block_all" ]; then
	echo "curl: (6) Network calls are blocked in offline test for $url" >&2
	[ -z "$write_out" ] || printf '000'
	exit 6
fi

src_key=""
rel_path=""
case "$url" in
https://mirror.routex.test/*)
	src_key="mirror"
	rel_path="${url#https://mirror.routex.test/}"
	;;
https://*@mirror.routex.test/*)
	src_key="mirror"
	rel_path="${url#*@mirror.routex.test/}"
	rel_path="${rel_path%%\?*}"
	;;
https://cdn.jsdelivr.net/gh/*)
	src_key="jsdelivr"
	rel_path="${url#https://cdn.jsdelivr.net/gh/}"
	;;
https://gh-proxy.com/https://github.com/*)
	src_key="gh-proxy"
	rel_path="${url#https://gh-proxy.com/https://github.com/}"
	;;
https://ghfast.top/https://github.com/*)
	src_key="ghfast"
	rel_path="${url#https://ghfast.top/https://github.com/}"
	;;
https://github.com/*)
	src_key="github"
	rel_path="${url#https://github.com/}"
	;;
https://api.github.com/*)
	src_key="github"
	rel_path="__api_not_found__"
	;;
*)
	echo "curl: (6) Unknown host for $url" >&2
	[ -z "$write_out" ] || printf '000'
	exit 6
	;;
esac

mode=$(cat "$SB_NET/${src_key}.mode" 2>/dev/null || echo "dns")
case "$mode" in
dns)
	echo "curl: (6) Could not resolve host: $url" >&2
	[ -z "$write_out" ] || printf '000'
	exit 6
	;;
timeout)
	echo "curl: (28) Operation timed out: $url" >&2
	[ -z "$write_out" ] || printf '000'
	exit 28
	;;
502)
	echo "curl: (22) The requested URL returned error: 502 Bad Gateway ($url)" >&2
	[ -z "$write_out" ] || printf '502'
	exit 22
	;;
503)
	echo "curl: (22) The requested URL returned error: 503 Service Unavailable ($url)" >&2
	[ -z "$write_out" ] || printf '503'
	exit 22
	;;
redirect_fail)
	echo "curl: (47) Maximum (50) redirects followed ($url)" >&2
	[ -z "$write_out" ] || printf '302'
	exit 47
	;;
redirect_html)
	case "$rel_path" in
	*.ipk | *.apk)
		printf '<!DOCTYPE html><html><body>302 Redirected to proxy interstitial</body></html>\n' >"$out"
		[ -z "$write_out" ] || printf '200'
		exit 0
		;;
	*)
		local_file="$SB_NET/$src_key/$rel_path"
		if [ -f "$local_file" ]; then
			cp -f "$local_file" "$out"
			[ -z "$write_out" ] || printf '200'
			exit 0
		fi
		[ -z "$write_out" ] || printf '404'
		exit 22
		;;
	esac
	;;
html_pkg)
	case "$rel_path" in
	*.ipk | *.apk)
		printf '<!DOCTYPE html><html><head><title>Proxy Error</title></head><body>Blocked or rate limited</body></html>\n' >"$out"
		[ -z "$write_out" ] || printf '200'
		exit 0
		;;
	*)
		local_file="$SB_NET/$src_key/$rel_path"
		if [ -f "$local_file" ]; then
			cp -f "$local_file" "$out"
			[ -z "$write_out" ] || printf '200'
			exit 0
		fi
		[ -z "$write_out" ] || printf '404'
		exit 22
		;;
	esac
	;;
ok)
	local_file="$SB_NET/$src_key/$rel_path"
	if [ -f "$local_file" ]; then
		cp -f "$local_file" "$out"
		[ -z "$write_out" ] || printf '200'
		exit 0
	fi
	echo "curl: (22) The requested URL returned error: 404 Not Found ($url)" >&2
	[ -z "$write_out" ] || printf '404'
	exit 22
	;;
esac
EOF
	chmod 0755 "$SB_BIN/curl"

	# Mock jsonfilter
	cat >"$SB_BIN/jsonfilter" <<'EOF'
#!/bin/sh
file=""
expr=""
while [ $# -gt 0 ]; do
	case "$1" in
	-i) file="$2"; shift 2 ;;
	-e) expr="$2"; shift 2 ;;
	*) shift ;;
	esac
done
case "$expr" in
@.version) sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1 ;;
@.tag) sed -n 's/.*"tag"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1 ;;
@.tag_name) sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1 ;;
esac
EOF
	chmod 0755 "$SB_BIN/jsonfilter"

	cat >"$SB_BIN/uci" <<'EOF'
#!/bin/sh
exit 1
EOF
	chmod 0755 "$SB_BIN/uci"

	cat >"$SB_BIN/sing-box" <<'EOF'
#!/bin/sh
echo "sing-box version 1.12.22"
EOF
	chmod 0755 "$SB_BIN/sing-box"

	cat >"$SB_BIN/opkg" <<'EOF'
#!/bin/sh
echo "opkg $*" >>"$SB_EVENTS"
case "$1" in
compare-versions)
	if [ "$3" = "=" ]; then
		[ "$2" = "$4" ]
		exit $?
	elif [ "$3" = "<<" ]; then
		[ "$2" != "$4" ]
		exit $?
	fi
	exit 1
	;;
update)
	echo "opkg_net_update" >>"$SB_CURL_CALLS"
	exit 0
	;;
install)
	for arg in "$@"; do
		base="${arg##*/}"
		case "$base" in
		routex_*.ipk | luci-app-routex_*.ipk | luci-i18n-routex-ru_*.ipk)
			pkg_name="${base%%_*}"
			pkg_ver="${base#*_}"
			pkg_ver="${pkg_ver%.ipk}"
			awk -v p="$pkg_name" -v v="$pkg_ver" '
				BEGIN { RS=""; ORS="\n\n"; updated=0 }
				$0 ~ ("Package: " p "(\n|$)") {
					sub(/Version: [^\n]+/, "Version: " v)
					updated=1
				}
				{ print }
				END {
					if (!updated) printf "Package: %s\nVersion: %s\nStatus: install user installed\n\n", p, v
				}
			' "$ROUTEX_ROOT/usr/lib/opkg/status" >"$ROUTEX_ROOT/usr/lib/opkg/status.tmp"
			mv "$ROUTEX_ROOT/usr/lib/opkg/status.tmp" "$ROUTEX_ROOT/usr/lib/opkg/status"
			;;
		esac
	done
	exit 0
	;;
esac
exit 0
EOF
	chmod 0755 "$SB_BIN/opkg"

	cat >"$SB_ROOT/etc/init.d/routex" <<'EOF'
#!/bin/sh
echo "routex_init:$1" >>"$SB_EVENTS"
case "$1" in
status)
	[ "${MOCK_ROUTEX_STATUS:-0}" = 0 ]
	exit $?
	;;
enabled)
	[ "${MOCK_ROUTEX_ENABLED:-0}" = 0 ]
	exit $?
	;;
restart)
	if [ "${MOCK_ROUTEX_RESTART_FAIL:-0}" = 1 ]; then
		if [ -f "$ROUTEX_ROOT/usr/lib/opkg/status" ] && grep -q 'Version: 3.2.6' "$ROUTEX_ROOT/usr/lib/opkg/status"; then
			# Rollback restart succeeds when restored to 3.2.6
			exit 0
		fi
		exit 1
	fi
	exit 0
	;;
esac
exit 0
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/routex"
}

run_inst() {
	PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB_ROOT/var/lock/routex-install.lock" \
	ROUTEX_DOWNLOAD_RETRIES=1 \
	SB_EVENTS="$SB_EVENTS" \
	SB_CURL_CALLS="$SB_CURL_CALLS" \
	SB_NET="$SB_NET" \
	NO_COLOR=1 \
	sh "$INSTALLER" --lang en --sing-box "$@" >"$SB_OUT" 2>&1
}

# ==============================================================================
# Test 1: Default auto mode does NOT silently fall back to third-party proxies
# ==============================================================================
setup_case "t01_auto_skips_third_party_proxies"
printf 'dns\n' >"$SB_NET/github.mode"
rc=0
run_inst || rc=$?
assert_ne "$rc" "0" "T01: Auto mode fails when GitHub is unavailable and no mirror/proxy is configured"
assert_file_not_contains "$SB_CURL_CALLS" "https://cdn.jsdelivr.net/" "T01: Auto mode does NOT call jsDelivr"
assert_file_not_contains "$SB_CURL_CALLS" "https://gh-proxy.com/" "T01: Auto mode does NOT call gh-proxy"
assert_file_not_contains "$SB_CURL_CALLS" "https://ghfast.top/" "T01: Auto mode does NOT call ghfast"

# ==============================================================================
# Test 2: Explicit --source jsdelivr works when GitHub is unavailable
# ==============================================================================
setup_case "t02_jsdelivr_explicit"
printf 'dns\n' >"$SB_NET/github.mode"
rc=0
run_inst --source jsdelivr || rc=$?
assert_eq "$rc" "0" "T02: GitHub unavailable, explicit --source jsdelivr works"
assert_file_contains "$SB_LOG" "source=jsdelivr stage=signature file=SHA256SUMS.sig result=verified" "T02: jsDelivr signature verified"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.7" "T02: RouteX 3.2.7 installed via jsDelivr"

# ==============================================================================
# Test 3: Explicit --source gh-proxy and ghfast work when GitHub is unavailable
# ==============================================================================
setup_case "t03_proxies_explicit"
printf 'dns\n' >"$SB_NET/github.mode"
rc=0
run_inst --source gh-proxy || rc=$?
assert_eq "$rc" "0" "T03a: GitHub unavailable, explicit --source gh-proxy works"
assert_file_contains "$SB_LOG" "source=gh-proxy stage=signature file=SHA256SUMS.sig result=verified" "T03a: gh-proxy signature verified"

setup_case "t03_ghfast_explicit"
printf 'dns\n' >"$SB_NET/github.mode"
rc=0
run_inst --source ghfast || rc=$?
assert_eq "$rc" "0" "T03b: GitHub unavailable, explicit --source ghfast works"
assert_file_contains "$SB_LOG" "source=ghfast stage=signature file=SHA256SUMS.sig result=verified" "T03b: ghfast signature verified"

# ==============================================================================
# Test 4: All proxies & GitHub unavailable, official mirror works
# ==============================================================================
setup_case "t04_mirror_works"
printf 'dns\n' >"$SB_NET/github.mode"
printf 'dns\n' >"$SB_NET/jsdelivr.mode"
printf 'dns\n' >"$SB_NET/gh-proxy.mode"
printf 'dns\n' >"$SB_NET/ghfast.mode"
rc=0
run_inst --mirror https://mirror.routex.test || rc=$?
assert_eq "$rc" "0" "T04: All proxies unavailable, official mirror works"
assert_file_contains "$SB_LOG" "source=mirror stage=signature file=SHA256SUMS.sig result=verified" "T04: Official mirror signature verified"

# ==============================================================================
# Test 5: Official mirror & proxies unavailable, GitHub works
# ==============================================================================
setup_case "t05_mirror_down_github_works"
printf 'dns\n' >"$SB_NET/mirror.mode"
printf 'dns\n' >"$SB_NET/jsdelivr.mode"
printf 'dns\n' >"$SB_NET/gh-proxy.mode"
printf 'dns\n' >"$SB_NET/ghfast.mode"
rc=0
run_inst --mirror https://mirror.routex.test || rc=$?
assert_eq "$rc" "0" "T05: Mirror unavailable, falls back to GitHub"
assert_file_contains "$SB_LOG" "source=github stage=signature file=SHA256SUMS.sig result=verified" "T05: GitHub signature verified after mirror failure"

# ==============================================================================
# Test 6: First source returns HTTP 502 -> diagnostic + failover to GitHub
# ==============================================================================
setup_case "t06_http_502_failover"
printf '502\n' >"$SB_NET/mirror.mode"
rc=0
run_inst --mirror https://mirror.routex.test --version 3.2.7 || rc=$?
assert_eq "$rc" "0" "T06: HTTP 502 on mirror fails over to GitHub"
assert_file_contains "$SB_LOG" "source=mirror stage=download file=SHA256SUMS error=http_502" "T06: Diagnostic records http_502 on mirror"
assert_file_not_contains "$SB_CURL_CALLS" "https://gh-proxy.com/" "T06: Does NOT try gh-proxy in auto mode"
assert_file_not_contains "$SB_CURL_CALLS" "https://ghfast.top/" "T06: Does NOT try ghfast in auto mode"
assert_file_contains "$SB_LOG" "source=github stage=signature file=SHA256SUMS.sig result=verified" "T06: Succeeds on GitHub"

# ==============================================================================
# Test 7: Mirror serves corrupted package -> hard abort, NO failover
# ==============================================================================
setup_case "t07_corrupted_pkg_no_failover"
printf 'CORRUPTED-PAYLOAD\n' >"$SB_NET/mirror/releases/3.2.7/routex_3.2.7.ipk"
rc=0
run_inst --mirror https://mirror.routex.test --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T07: Corrupted package from mirror aborts installation"
assert_file_contains "$SB_LOG" "source=mirror stage=checksum file=routex_3.2.7.ipk error=sha256_mismatch" "T07: Diagnostic reports sha256_mismatch"
assert_file_not_contains "$SB_CURL_CALLS" "https://ghfast.top/" "T07: Does NOT failover to ghfast after SHA-256 mismatch"
if grep -q '^https://github\.com/' "$SB_CURL_CALLS"; then
	bad "T07: Does NOT failover to GitHub after SHA-256 mismatch"
else
	ok "T07: Does NOT failover to GitHub after SHA-256 mismatch"
fi
assert_file_not_contains "$SB_EVENTS" "opkg install" "T07: No package installed on SHA-256 mismatch"

# ==============================================================================
# Test 8: Missing entry in SHA256SUMS -> hard abort, NO failover
# ==============================================================================
setup_case "t08_missing_sha_entry_no_failover"
grep -v "routex_3.2.7.ipk" "$SB_NET/mirror/releases/3.2.7/SHA256SUMS" >"$SB/sums.tmp"
mv "$SB/sums.tmp" "$SB_NET/mirror/releases/3.2.7/SHA256SUMS"
sign_manifest "$KEY_DIR/trusted.sec" \
	"$SB_NET/mirror/releases/3.2.7/SHA256SUMS" \
	"$SB_NET/mirror/releases/3.2.7/SHA256SUMS.sig"
rc=0
run_inst --mirror https://mirror.routex.test --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T08: Missing entry in SHA256SUMS aborts installation"
assert_file_contains "$SB_LOG" "source=mirror stage=checksum file=routex_3.2.7.ipk error=missing_entry" "T08: Diagnostic reports missing_entry"
if grep -q '^https://github\.com/' "$SB_CURL_CALLS"; then
	bad "T08: Does NOT failover to GitHub after missing SHA256SUMS entry"
else
	ok "T08: Does NOT failover to GitHub after missing SHA256SUMS entry"
fi
assert_file_not_contains "$SB_EVENTS" "opkg install" "T08: No package installed on missing SHA256SUMS entry"

# ==============================================================================
# Test 9: Invalid signature SHA256SUMS.sig -> hard abort, NO failover
# ==============================================================================
setup_case "t09_invalid_sig_no_failover"
sign_manifest "$KEY_DIR/untrusted.sec" \
	"$SB_NET/mirror/releases/3.2.7/SHA256SUMS" \
	"$SB_NET/mirror/releases/3.2.7/SHA256SUMS.sig"
rc=0
run_inst --mirror https://mirror.routex.test --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T09: Invalid SHA256SUMS.sig aborts installation"
assert_file_contains "$SB_LOG" "source=mirror stage=signature file=SHA256SUMS.sig error=invalid_signature" "T09: Diagnostic reports invalid_signature"
assert_file_not_contains "$SB_CURL_CALLS" "https://ghfast.top/" "T09: Does NOT failover to ghfast after invalid signature"
if grep -q '^https://github\.com/' "$SB_CURL_CALLS"; then
	bad "T09: Does NOT failover to GitHub after invalid signature"
else
	ok "T09: Does NOT failover to GitHub after invalid signature"
fi
assert_file_not_contains "$SB_EVENTS" "opkg install" "T09: No package installed on invalid signature"

# ==============================================================================
# Test 10 & 11: Offline mode with ZERO network calls & spaces in path
# ==============================================================================
setup_case "t10_11_offline_spaces"
: >"$SB_NET/block_all"
OFFLINE_SPACED="$SB/path with spaces/routex-3.2.7"
create_signed_release "$OFFLINE_SPACED" "3.2.7"
rc=0
run_inst --offline-dir "$OFFLINE_SPACED" --version 3.2.7 || rc=$?
assert_eq "$rc" "0" "T10/T11: Offline install from path with spaces succeeds"
assert_eq "$(wc -l <"$SB_CURL_CALLS" | tr -d ' ')" "0" "T10: Zero network/curl calls in offline mode"
assert_file_contains "$SB_LOG" "source=offline stage=signature file=SHA256SUMS.sig result=verified" "T10: Offline mode verifies SHA256SUMS.sig"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.7" "T11: RouteX 3.2.7 installed from spaced offline-dir"

# ==============================================================================
# Test 12: Missing rollback package in offline mode aborts before system change
# ==============================================================================
setup_case "t12_missing_rollback_pkg"
: >"$SB_NET/block_all"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
OFFLINE_ONLY_NEW="$SB/offline only 3.2.7/routex-3.2.7"
create_signed_release "$OFFLINE_ONLY_NEW" "3.2.7"
rc=0
run_inst --offline-dir "$OFFLINE_ONLY_NEW" --version 3.2.7 || rc=$?
assert_eq "$rc" "1" "T12: Missing rollback package aborts with exit code 1"
assert_eq "$(wc -l <"$SB_CURL_CALLS" | tr -d ' ')" "0" "T12: Zero network calls when rollback package is missing in offline mode"
assert_file_not_contains "$SB_EVENTS" "opkg install" "T12: System not modified when rollback package is missing"

# ==============================================================================
# Test 13: RouteX startup failure triggers automatic rollback (offline-dir)
# ==============================================================================
setup_case "t13_startup_fail_rollback"
: >"$SB_NET/block_all"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'config-3.2.6-safe\n' >"$SB_ROOT/etc/config/routex"
OFFLINE_MULTI="$SB/offline with spaces"
create_signed_release "$OFFLINE_MULTI/releases/3.2.6" "3.2.6"
create_signed_release "$OFFLINE_MULTI/releases/3.2.7" "3.2.7"
cp -f "$OFFLINE_MULTI/releases/3.2.7/release.json" "$OFFLINE_MULTI/release.json"
rc=0
MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_ROUTEX_RESTART_FAIL=1 \
	run_inst --offline-dir "$OFFLINE_MULTI" --version 3.2.7 || rc=$?
assert_eq "$rc" "4" "T13: RouteX startup failure returns exit code 4"
assert_eq "$(wc -l <"$SB_CURL_CALLS" | tr -d ' ')" "0" "T13: Zero network calls during offline rollback"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.6" "T13: Packages automatically rolled back to 3.2.6"
assert_file_contains "$SB_ROOT/etc/config/routex" "config-3.2.6-safe" "T13: Config restored after automatic rollback"

# ==============================================================================
# Test 14: Successful installation via EVERY individual source
# ==============================================================================
for src in mirror jsdelivr gh-proxy ghfast github offline; do
	setup_case "t14_each_${src}"
	rc=0
	case "$src" in
	mirror)
		run_inst --source mirror --mirror https://mirror.routex.test || rc=$?
		;;
	offline)
		: >"$SB_NET/block_all"
		create_signed_release "$SB/offline-dir" "3.2.7"
		run_inst --source offline --offline-dir "$SB/offline-dir" || rc=$?
		;;
	*)
		run_inst --source "$src" || rc=$?
		;;
	esac
	assert_eq "$rc" "0" "T14: Successful installation via --source $src"
	assert_file_contains "$SB_LOG" "source=$src stage=signature file=SHA256SUMS.sig result=verified" "T14: Signature verified for --source $src"
	assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.7" "T14: RouteX 3.2.7 installed via --source $src"
done

# ==============================================================================
# Test 15: No secret leakage in stdout, stderr, or /tmp/routex-install.log
# ==============================================================================
setup_case "t15_secret_masking"
printf '502\n' >"$SB_NET/mirror.mode"
rc=0
run_inst --source mirror --mirror "https://admin:SUPER_SECRET_PASS_999@mirror.routex.test/?token=TOP_SECRET_TOK_777&api_key=SECRET_API_888" --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T15: Failing mirror with credentials returns non-zero"
assert_file_not_contains "$SB_OUT" "SUPER_SECRET_PASS_999" "T15: Password masked in stdout/stderr"
assert_file_not_contains "$SB_OUT" "TOP_SECRET_TOK_777" "T15: Token masked in stdout/stderr"
assert_file_not_contains "$SB_OUT" "SECRET_API_888" "T15: API key masked in stdout/stderr"
assert_file_not_contains "$SB_LOG" "SUPER_SECRET_PASS_999" "T15: Password masked in install log"
assert_file_not_contains "$SB_LOG" "TOP_SECRET_TOK_777" "T15: Token masked in install log"
assert_file_not_contains "$SB_LOG" "SECRET_API_888" "T15: API key masked in install log"

# ==============================================================================
# Test 16: Forced --source does NOT try any other source on failure
# ==============================================================================
setup_case "t16_forced_source_no_failover"
printf '502\n' >"$SB_NET/gh-proxy.mode"
# All other sources (ghfast, github, jsdelivr, mirror) are healthy
rc=0
run_inst --source gh-proxy --mirror https://mirror.routex.test --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T16: Forced --source gh-proxy fails when gh-proxy returns 502"
assert_file_contains "$SB_CURL_CALLS" "https://gh-proxy.com/" "T16: Forced --source gh-proxy called gh-proxy"
assert_file_not_contains "$SB_CURL_CALLS" "https://ghfast.top/" "T16: Forced --source gh-proxy did NOT call ghfast"
assert_file_not_contains "$SB_CURL_CALLS" "https://cdn.jsdelivr.net/" "T16: Forced --source gh-proxy did NOT call jsDelivr"
assert_file_not_contains "$SB_CURL_CALLS" "https://mirror.routex.test/" "T16: Forced --source gh-proxy did NOT call mirror"
assert_file_not_contains "$SB_CURL_CALLS" "^https://github.com/" "T16: Forced --source gh-proxy did NOT call GitHub directly"
if grep -q '^https://github\.com/' "$SB_CURL_CALLS"; then
	bad "T16: Forced --source gh-proxy contacted github.com directly"
else
	ok "T16: Forced --source gh-proxy never contacted github.com directly"
fi

# ==============================================================================
# Test 17: scripts/prepare-mirror.sh validation
# ==============================================================================
PM_TMP="$TMP_BASE/prepare_mirror"
mkdir -p "$PM_TMP/dist_ok" "$PM_TMP/mirror_out"
create_signed_release "$PM_TMP/dist_ok" "3.2.9"

rc=0
ROUTEX_SIGNING_PUBKEY="$KEY_DIR/trusted.pub" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_ok" "$PM_TMP/mirror_out" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "T17a: prepare-mirror.sh succeeds for complete signed release"
assert_file_contains "$PM_TMP/mirror_out/latest/release.json" '"version":"3.2.9"' "T17a: latest/release.json updated"
assert_eq "$([ -f "$PM_TMP/mirror_out/releases/3.2.9/SHA256SUMS.sig" ] && echo yes || echo no)" "yes" "T17a: releases/3.2.9/SHA256SUMS.sig copied"

# Unsigned release must fail
mkdir -p "$PM_TMP/dist_unsigned"
cp -r "$PM_TMP/dist_ok"/* "$PM_TMP/dist_unsigned/"
rm -f "$PM_TMP/dist_unsigned/SHA256SUMS.sig"
rc=0
ROUTEX_SIGNING_PUBKEY="$KEY_DIR/trusted.pub" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_unsigned" "$PM_TMP/mirror_unsigned" >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "T17b: prepare-mirror.sh rejects unsigned release"
assert_eq "$([ ! -d "$PM_TMP/mirror_unsigned/releases/3.2.9" ] && echo clean || echo dirty)" "clean" "T17b: No partial mirror created on unsigned release"

# Incomplete release must fail
mkdir -p "$PM_TMP/dist_incomplete"
cp -r "$PM_TMP/dist_ok"/* "$PM_TMP/dist_incomplete/"
rm -f "$PM_TMP/dist_incomplete/routex_3.2.9.apk"
rc=0
ROUTEX_SIGNING_PUBKEY="$KEY_DIR/trusted.pub" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_incomplete" "$PM_TMP/mirror_incomplete" >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "T17c: prepare-mirror.sh rejects incomplete release (missing .apk)"

# Wrong signature must fail
mkdir -p "$PM_TMP/dist_badsig"
cp -r "$PM_TMP/dist_ok"/* "$PM_TMP/dist_badsig/"
sign_manifest "$KEY_DIR/untrusted.sec" "$PM_TMP/dist_badsig/SHA256SUMS" "$PM_TMP/dist_badsig/SHA256SUMS.sig"
rc=0
ROUTEX_SIGNING_PUBKEY="$KEY_DIR/trusted.pub" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_badsig" "$PM_TMP/mirror_badsig" >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "T17d: prepare-mirror.sh rejects invalid signature"

# Corrupted file must fail
mkdir -p "$PM_TMP/dist_corrupt"
cp -r "$PM_TMP/dist_ok"/* "$PM_TMP/dist_corrupt/"
printf 'TAMPERED\n' >"$PM_TMP/dist_corrupt/routex_3.2.9.ipk"
rc=0
ROUTEX_SIGNING_PUBKEY="$KEY_DIR/trusted.pub" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_corrupt" "$PM_TMP/mirror_corrupt" >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "T17e: prepare-mirror.sh rejects corrupted artifact (SHA-256 mismatch)"

# Self-signed release with untrusted key placed inside DIST_DIR must fail
mkdir -p "$PM_TMP/dist_selfsigned"
create_signed_release "$PM_TMP/dist_selfsigned" "3.2.9" "$KEY_DIR/untrusted.sec"
cp "$KEY_DIR/untrusted.pub" "$PM_TMP/dist_selfsigned/release-signing.pub"
rc=0
ROUTEX_SIGNING_PUBKEY="" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_selfsigned" "$PM_TMP/mirror_selfsigned" >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "T17f: prepare-mirror.sh refuses DIST_DIR/release-signing.pub as trust anchor"
assert_eq "$([ ! -d "$PM_TMP/mirror_selfsigned/releases/3.2.9" ] && echo clean || echo dirty)" "clean" "T17f: No partial mirror created on self-signed DIST_DIR key"

# Explicitly pointing ROUTEX_SIGNING_PUBKEY inside DIST_DIR must also fail
rc=0
ROUTEX_SIGNING_PUBKEY="$PM_TMP/dist_selfsigned/release-signing.pub" sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_selfsigned" "$PM_TMP/mirror_selfsigned_env" >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "T17g: prepare-mirror.sh refuses ROUTEX_SIGNING_PUBKEY located inside DIST_DIR"
assert_eq "$([ ! -d "$PM_TMP/mirror_selfsigned_env/releases/3.2.9" ] && echo clean || echo dirty)" "clean" "T17g: No partial mirror created when ROUTEX_SIGNING_PUBKEY is inside DIST_DIR"

# T17h: No staging or latest tmp leaks on success or SIGTERM interruption
leftovers=$(find "$PM_TMP/mirror_ok" \( -name '.staging-*' -o -name 'release.json.tmp.*' \) 2>/dev/null | wc -l | tr -d ' ')
assert_eq "$leftovers" "0" "T17h: prepare-mirror.sh leaves no staging/tmp files after success"
mkdir -p "$PM_TMP/mirror_term_bin"
cat >"$PM_TMP/mirror_term_bin/cp" <<'EOF'
#!/bin/sh
for a in "$@"; do
	case "$a" in
	*/.staging-*) sleep 5 ;;
	esac
done
exec /bin/cp "$@"
EOF
chmod 0755 "$PM_TMP/mirror_term_bin/cp"
PATH="$PM_TMP/mirror_term_bin:$PATH" ROUTEX_SIGNING_PUBKEY="$KEY_DIR/trusted.pub" \
	sh "$PREPARE_MIRROR" "3.2.9" "$PM_TMP/dist_ok" "$PM_TMP/mirror_term" >/dev/null 2>&1 &
PM_TERM_PID=$!
sleep 1
kill -TERM "$PM_TERM_PID" 2>/dev/null || true
wait "$PM_TERM_PID" 2>/dev/null || true
term_leftovers=$(find "$PM_TMP/mirror_term" \( -name '.staging-*' -o -name 'release.json.tmp.*' \) 2>/dev/null | wc -l | tr -d ' ')
assert_eq "$term_leftovers" "0" "T17h: prepare-mirror.sh cleans up mktemp staging dir on SIGTERM"

# ==============================================================================
# Test 18: gh-proxy & ghfast returning HTML page instead of binary package
# ==============================================================================
for proxy_src in gh-proxy ghfast; do
	setup_case "t18_html_${proxy_src}"
	printf 'html_pkg\n' >"$SB_NET/${proxy_src}.mode"
	rc=0
	run_inst --source "$proxy_src" --version 3.2.7 || rc=$?
	assert_ne "$rc" "0" "T18 ($proxy_src): HTML page instead of binary package aborts installation"
	assert_file_contains "$SB_LOG" "source=$proxy_src stage=checksum file=routex_3.2.7.ipk error=sha256_mismatch" "T18 ($proxy_src): HTML response rejected at SHA-256 check"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "T18 ($proxy_src): No package installed when proxy returns HTML"
	if grep -q '^https://github\.com/' "$SB_CURL_CALLS"; then
		bad "T18 ($proxy_src): Did NOT failover to GitHub after HTML SHA-256 mismatch"
	else
		ok "T18 ($proxy_src): Did NOT failover to GitHub after HTML SHA-256 mismatch"
	fi
done

# ==============================================================================
# Test 19: gh-proxy & ghfast returning redirect (to HTML interstitial or redirect loop)
# ==============================================================================
for proxy_src in gh-proxy ghfast; do
	setup_case "t19_redirect_html_${proxy_src}"
	printf 'redirect_html\n' >"$SB_NET/${proxy_src}.mode"
	rc=0
	run_inst --source "$proxy_src" --version 3.2.7 || rc=$?
	assert_ne "$rc" "0" "T19a ($proxy_src): Redirect to HTML interstitial aborts installation"
	assert_file_contains "$SB_LOG" "source=$proxy_src stage=checksum file=routex_3.2.7.ipk error=sha256_mismatch" "T19a ($proxy_src): Redirected HTML rejected at SHA-256"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "T19a ($proxy_src): No package installed on redirected HTML"

	setup_case "t19_redirect_loop_${proxy_src}"
	printf 'redirect_fail\n' >"$SB_NET/${proxy_src}.mode"
	rc=0
	run_inst --source "$proxy_src" --version 3.2.7 || rc=$?
	assert_ne "$rc" "0" "T19b ($proxy_src): Failed redirect loop aborts installation"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "T19b ($proxy_src): No package installed on redirect failure"
done

# ==============================================================================
# Test 20: gh-proxy & ghfast returning HTTP 503 error response
# ==============================================================================
for proxy_src in gh-proxy ghfast; do
	setup_case "t20_err503_${proxy_src}"
	printf '503\n' >"$SB_NET/${proxy_src}.mode"
	rc=0
	run_inst --source "$proxy_src" --version 3.2.7 || rc=$?
	assert_ne "$rc" "0" "T20 ($proxy_src): HTTP 503 error response aborts forced source"
	assert_file_contains "$SB_LOG" "source=$proxy_src stage=download file=SHA256SUMS error=http_503" "T20 ($proxy_src): Diagnostic reports http_503"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "T20 ($proxy_src): No package installed on HTTP 503"
done

# ==============================================================================
# Test 21: Unsigned public release (e.g. 3.2.13 without SHA256SUMS.sig) is blocked
# ==============================================================================
setup_case "t21_unsigned_public_release"
for d in \
	"$SB_NET/github/Altwest/routex/releases/download/3.2.7" \
	"$SB_NET/gh-proxy/Altwest/routex/releases/download/3.2.7" \
	"$SB_NET/ghfast/Altwest/routex/releases/download/3.2.7" \
	"$SB_NET/jsdelivr/Altwest/routex@3.2.7" \
	"$SB_NET/jsdelivr/Altwest/routex@releases/releases/3.2.7"; do
	rm -f "$d/SHA256SUMS.sig"
done
rc=0
run_inst --source github --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T21a: Unsigned public release (no SHA256SUMS.sig) is blocked on --source github"
assert_file_contains "$SB_OUT" "SHA256SUMS.sig" "T21a: Clear CLI message explains missing SHA256SUMS.sig"
assert_file_not_contains "$SB_EVENTS" "opkg install" "T21a: No package installed for unsigned public release"

rc=0
run_inst --version 3.2.7 || rc=$?
assert_ne "$rc" "0" "T21b: Unsigned public release (no SHA256SUMS.sig) is blocked in auto mode"
assert_file_contains "$SB_OUT" "SHA256SUMS.sig" "T21b: Auto mode prints clear hint about missing SHA256SUMS.sig"
assert_file_not_contains "$SB_EVENTS" "opkg install" "T21b: No package installed in auto mode for unsigned public release"

# ==============================================================================
# Test 22: wget / uclient-fetch HTTP status parsing (ERROR <code> & HTTP error <code>)
# ==============================================================================
for http_code in 404 429 500 502 503; do
	for fmt in wget_error uclient_http_error; do
		setup_case "t22_${fmt}_${http_code}"
		rm -f "$SB_BIN/curl"
		cat >"$SB_BIN/wget" <<EOF
#!/bin/sh
out=""
while [ \$# -gt 0 ]; do
	case "\$1" in
	-O) out="\$2"; shift 2 ;;
	-T) shift 2 ;;
	*) shift ;;
	esac
done
if [ "$fmt" = "wget_error" ]; then
	echo "2026-01-01 00:00:00 ERROR $http_code: Mock Error." >&2
else
	echo "Downloading 'https://github.com/Altwest/routex/releases/download/3.2.7/SHA256SUMS'" >&2
	echo "HTTP error $http_code" >&2
fi
rm -f "\$out" 2>/dev/null || true
exit 1
EOF
		chmod 0755 "$SB_BIN/wget"
		rc=0
		run_inst --source github --version 3.2.7 || rc=$?
		assert_ne "$rc" "0" "T22 ($fmt $http_code): installer fails cleanly on HTTP $http_code"
		assert_file_contains "$SB_LOG" "source=github stage=download file=SHA256SUMS error=http_${http_code}" "T22 ($fmt $http_code): parses error=http_${http_code} from stderr"
		assert_file_not_contains "$SB_EVENTS" "opkg install" "T22 ($fmt $http_code): no package installed on HTTP $http_code"
	done
done

# ==============================================================================
# Test 23: Rollback with user config validation error (OverSecureVPN self-download)
# ==============================================================================
setup_case "t23_rollback_config_validation_error"
cat >>"$SB_ROOT/usr/lib/opkg/status" <<'EOF'
Package: routex
Version: 3.2.6
Status: install user installed

Package: luci-app-routex
Version: 3.2.6
Status: install user installed

EOF
cat >"$SB_ROOT/etc/config/routex" <<'EOF'
config section 'OverSecureVPN'
	option connection_type 'subscription'
	option download_via_section 'OverSecureVPN'
EOF
cat >"$SB_ROOT/etc/init.d/routex" <<'EOF'
#!/bin/sh
echo "routex_init:$1" >>"$SB_EVENTS"
case "$1" in
status)
	[ "${MOCK_ROUTEX_STATUS:-0}" = 0 ]
	exit $?
	;;
enabled)
	exit 0
	;;
restart)
	if grep -q "option download_via_section 'OverSecureVPN'" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
		echo "ubus: service routex Not found" >&2
		echo "udhcpc: no lease, failing" >&2
		echo "Validation error: section 'OverSecureVPN' cannot download subscription via its own rule" >&2
		exit 1
	fi
	exit 0
	;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/routex"

rc=0
run_inst --source github --version 3.2.7 || rc=$?
assert_eq "$rc" "4" "T23.1: Update fails and enters recoverable rollback state with exit code 4"
t23_ver=$(awk '/^Package: routex$/{f=1;next} f&&/^Version:/{print $2;exit} f&&/^$/{f=0}' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$t23_ver" "3.2.6" "T23.2: Previous package version 3.2.6 is restored and confirmed"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=rollback_failed_config" "T23.3: State transitions from rolling_back to rollback_failed_config"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PACKAGES_RESTORED=1" "T23.4a: State records packages_restored=1"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_CONFIG_RESTORED=1" "T23.4b: State records config_restored=1"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_SERVICE_STARTED=0" "T23.4c: State records service_started=0"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_HEALTH_CHECK=0" "T23.4d: State records health_check=0"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "OverSecureVPN" "T23.5a: State preserves exact OverSecureVPN root cause"
assert_file_not_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_ROOT_CAUSE=ubus" "T23.5b: ubus Not found is NOT classified as primary root cause"
assert_file_not_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_ROOT_CAUSE=udhcpc" "T23.5c: udhcpc no lease is NOT classified as primary root cause"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/rollback-diagnostics.log" ] && echo saved || echo missing)" "saved" "T23.5d: Rollback diagnostics file is saved"
assert_file_contains "$SB_OUT" "OverSecureVPN" "T23.5e: User output displays exact OverSecureVPN root cause"
assert_file_contains "$SB_OUT" "sh install.sh --recover-rollback" "T23.5f: User output prints recovery command"
assert_file_contains "$SB_OUT" "no factory reset is required" "T23.5g: User output confirms no factory reset is required"

# Step 5: Plain rerun without --recover-rollback must NOT loop rollback or reinstall packages
t23_installs_before=$(grep -c 'opkg install' "$SB_EVENTS" || true)
rc=0
run_inst --source github --version 3.2.7 || rc=$?
t23_installs_after=$(grep -c 'opkg install' "$SB_EVENTS" || true)
assert_eq "$rc" "4" "T23.6a: Plain rerun exits 4 without looping rollback"
assert_eq "$t23_installs_after" "$t23_installs_before" "T23.6b: Plain rerun does NOT reinstall packages or loop rollback"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=rollback_failed_config" "T23.6c: State remains rollback_failed_config"

# Step 6: Retry with --recover-rollback before fixing config does NOT damage 3.2.6 or reinstall packages
rc=0
run_inst --recover-rollback || rc=$?
t23_installs_retry1=$(grep -c 'opkg install' "$SB_EVENTS" || true)
t23_ver_retry1=$(awk '/^Package: routex$/{f=1;next} f&&/^Version:/{print $2;exit} f&&/^$/{f=0}' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$rc" "4" "T23.7a: --recover-rollback before config fix still fails safely with exit 4"
assert_eq "$t23_installs_retry1" "$t23_installs_before" "T23.7b: --recover-rollback does NOT reinstall already-installed 3.2.6 packages"
assert_eq "$t23_ver_retry1" "3.2.6" "T23.7c: Installed 3.2.6 version is preserved intact"

# Step 7: Fix user config (remove circular download_via_section) and run --recover-rollback
cat >"$SB_ROOT/etc/config/routex" <<'EOF'
config section 'OverSecureVPN'
	option connection_type 'subscription'
	option download_via_section ''
EOF
rc=0
run_inst --recover-rollback || rc=$?
t23_installs_retry2=$(grep -c 'opkg install' "$SB_EVENTS" || true)
t23_ver_retry2=$(awk '/^Package: routex$/{f=1;next} f&&/^Version:/{print $2;exit} f&&/^$/{f=0}' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$rc" "0" "T23.8a: --recover-rollback succeeds after user fixes configuration"
assert_eq "$t23_installs_retry2" "$t23_installs_before" "T23.8b: Recovery does NOT reinstall packages when 3.2.6 is already installed"
assert_eq "$t23_ver_retry2" "3.2.6" "T23.8c: Previous version 3.2.6 remains installed after recovery"
assert_file_contains "$SB_ROOT/etc/config/routex" "option download_via_section ''" "T23.8d: Fixed user configuration is preserved (not overwritten by broken backup)"
assert_eq "$([ ! -d "$SB_ROOT/etc/routex/update-state" ] && echo clean || echo dirty)" "clean" "T23.8e: Update state and diagnostics cleaned after confirmed recovery"

# Step 8: Noise-only output (ubus Not found + udhcpc no lease) must NOT be classified as root cause
setup_case "t23_rollback_noise_only"
cat >>"$SB_ROOT/usr/lib/opkg/status" <<'EOF'
Package: routex
Version: 3.2.6
Status: install user installed

Package: luci-app-routex
Version: 3.2.6
Status: install user installed

EOF
cat >"$SB_ROOT/etc/init.d/routex" <<'EOF'
#!/bin/sh
echo "routex_init:$1" >>"$SB_EVENTS"
case "$1" in
status) exit 0 ;;
enabled) exit 0 ;;
restart)
	echo "ubus: service routex Not found" >&2
	echo "Command failed: Not found" >&2
	echo "udhcpc: no lease, failing" >&2
	exit 1
	;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/routex"
rc=0
run_inst --source github --version 3.2.7 || rc=$?
assert_eq "$rc" "4" "T23.9a: Noise-only startup failure exits 4 cleanly"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=rollback_failed_service" "T23.9b: Noise-only failure transitions to rollback_failed_service (not rolling_back)"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "background ubus/udhcpc notices excluded" "T23.9c: ubus Not found and udhcpc no lease are excluded from primary root cause"

printf '\n=== Mirror & Offline Test Summary: %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
