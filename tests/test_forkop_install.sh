#!/bin/sh
# shellcheck shell=dash
#
# Automated tests for Forkop 2.0.0 -> RouteX migration in install.sh:
# 1. --preview-forkop: zero system changes, extracts migrator from verified .ipk
# 2. 1.x and unknown config_version rejected BEFORE stopping/modifying Forkop
# 3. Non-interactive run without --migrate-forkop refuses to apply and preserves Forkop
# 4. Happy-path Forkop -> RouteX migration (opkg & apk) with side-effect certs & service cutover
# 5. Failure rollback on RouteX restart / health-check failure restores Forkop packages,
#    sing-box-forkop, /etc/config/forkop, /etc/forkop, forkop.nft, /etc/sing-box/config.json,
#    /etc/config/dhcp, forkop-state, and running Forkop service offline
# 6. Interrupted migration crash recovery at forkop_removed phase restores Forkop offline

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
INSTALLER="$REPO_ROOT/install.sh"

PASS=0
FAIL=0
TMP_BASE=$(mktemp -d "${TMPDIR:-/tmp}/routex-forkop-inst-test.XXXXXX")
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

assert_file_contains() {
	local file="$1" needle="$2" label="$3"
	if [ -f "$file" ] && grep -Fq -- "$needle" "$file"; then
		ok "$label"
	else
		bad "$label (missing '$needle' in $file)"
	fi
}

assert_file_not_exists() {
	local file="$1" label="$2"
	if [ ! -e "$file" ]; then
		ok "$label"
	else
		bad "$label (unexpectedly exists: $file)"
	fi
}

SYS_BIN="$TMP_BASE/sysbin"
mkdir -p "$SYS_BIN"
for tool in sh awk sed grep sha256sum openssl mktemp rm rmdir cp mv mkdir cat chmod tee tr sleep find head tail cut printf kill tar gzip uname stat cmp; do
	tool_path=$(command -v "$tool" 2>/dev/null || true)
	[ -n "$tool_path" ] && [ -x "$tool_path" ] && ln -sf "$tool_path" "$SYS_BIN/$tool"
done

# Build a real .ipk archive containing /usr/lib/routex/config/forkop_migration.uc
build_fake_ipk() {
	local out_ipk="$1" stage="$TMP_BASE/ipk-stage"
	rm -rf "$stage"
	mkdir -p "$stage/data/usr/lib/routex/config" "$stage/data/usr/lib/routex/singbox" "$stage/data/usr/lib/routex/components" "$stage/pkg"
	cp -f "$REPO_ROOT/routex/files/usr/lib/routex/config/forkop_migration.uc" "$stage/data/usr/lib/routex/config/forkop_migration.uc"
	printf '// mock validator\n' >"$stage/data/usr/lib/routex/config/validator.uc"
	printf '// mock generator\n' >"$stage/data/usr/lib/routex/singbox/generator.uc"
	printf '// mock updater\n' >"$stage/data/usr/lib/routex/components/updater.uc"
	(cd "$stage/data" && tar -czf "$stage/pkg/data.tar.gz" .)
	printf '2.0\n' >"$stage/pkg/debian-binary"
	(cd "$stage/pkg" && tar -czf "$out_ipk" debian-binary data.tar.gz)
}

setup_forkop_sandbox() {
	local name="$1" pm="$2" cfg_ver="${3:-2.0.0}"
	SB="$TMP_BASE/$name"
	SB_ROOT="$SB/root"
	SB_BIN="$SB/bin"
	SB_MIRROR="$SB/mirror"
	SB_EVENTS="$SB/events.log"
	SB_LOG="$SB/install.log"
	SB_EXT="ipk"
	[ "$pm" = "apk" ] && SB_EXT="apk"

	mkdir -p \
		"$SB_ROOT/etc/init.d" \
		"$SB_ROOT/etc/config" \
		"$SB_ROOT/etc/forkop/tailscale/srv_ts" \
		"$SB_ROOT/etc/sing-box" \
		"$SB_ROOT/usr/bin" \
		"$SB_ROOT/usr/share/nftables.d/chain-pre/input" \
		"$SB_ROOT/var/lock" \
		"$SB_ROOT/tmp" \
		"$SB_ROOT/lib/apk/db" \
		"$SB_ROOT/etc/apk" \
		"$SB_ROOT/usr/lib/opkg/info" \
		"$SB_BIN" \
		"$SB_MIRROR/Altwest/routex/releases/latest/download" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.13"

	: >"$SB_EVENTS"
	: >"$SB_LOG"

	# Populate Forkop files
	cat >"$SB_ROOT/etc/config/forkop" <<EOF
config settings 'settings'
	option config_version '${cfg_ver}'
	list dns_server '77.88.8.8'
	list bootstrap_dns_server '77.88.8.8'
	list source_network_interfaces 'br-lan'
	option log_level 'warn'

config section 'main'
	option label 'Main'
	option enabled '1'
	option action 'connection'
	list community_lists 'youtube'

config connection_link 'lnk1'
	option section 'main'
	option uri 'vless://3f2b8c1e-6a4d-4e2b-9f1a-7c5d8e9f0a1b@203.0.113.10:443?security=reality#Node1'
	option name 'Node1'
	option order '0'
EOF
	printf 'ts-state-data\n' >"$SB_ROOT/etc/forkop/tailscale/srv_ts/tailscaled.state"
	printf 'forkop-nft-rule\n' >"$SB_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft"
	printf '{"forkop_original":true}\n' >"$SB_ROOT/etc/sing-box/config.json"
	printf "config sing-box 'main'\n\toption enabled '1'\n" >"$SB_ROOT/etc/config/sing-box"
	printf "config dnsmasq\n\toption domain 'lan'\n" >"$SB_ROOT/etc/config/dhcp"
	printf '#!/bin/sh\necho "sing-box version 1.14.4-r1"\n' >"$SB_ROOT/usr/bin/sing-box"
	chmod 0755 "$SB_ROOT/usr/bin/sing-box"
	ln -sf "$SB_ROOT/usr/bin/sing-box" "$SB_BIN/sing-box"
	printf '#!/bin/sh\necho forkop-bin\n' >"$SB_ROOT/usr/bin/forkop"
	chmod 0755 "$SB_ROOT/usr/bin/forkop"

	# Stateful mock init scripts for forkop, forkop-state, routex, dnsmasq, firewall, rpcd
	printf '1\n' >"$SB/forkop.running"
	printf '1\n' >"$SB/forkop.enabled"
	cat >"$SB_ROOT/etc/init.d/forkop" <<EOF
#!/bin/sh
echo "forkop:\$1" >>"$SB_EVENTS"
case "\$1" in
start) echo 1 >"$SB/forkop.running"; exit 0 ;;
stop) echo 0 >"$SB/forkop.running"; exit 0 ;;
enable) echo 1 >"$SB/forkop.enabled"; exit 0 ;;
disable) echo 0 >"$SB/forkop.enabled"; exit 0 ;;
status) [ "\$(cat "$SB/forkop.running" 2>/dev/null)" = 1 ] ;;
enabled) [ "\$(cat "$SB/forkop.enabled" 2>/dev/null)" = 1 ] ;;
esac
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/forkop"

	printf '1\n' >"$SB/forkop-state.running"
	printf '1\n' >"$SB/forkop-state.enabled"
	cat >"$SB_ROOT/etc/init.d/forkop-state" <<EOF
#!/bin/sh
echo "forkop-state:\$1" >>"$SB_EVENTS"
case "\$1" in
start) echo 1 >"$SB/forkop-state.running"; exit 0 ;;
stop) echo 0 >"$SB/forkop-state.running"; exit 0 ;;
enable) echo 1 >"$SB/forkop-state.enabled"; exit 0 ;;
disable) echo 0 >"$SB/forkop-state.enabled"; exit 0 ;;
status) [ "\$(cat "$SB/forkop-state.running" 2>/dev/null)" = 1 ] ;;
enabled) [ "\$(cat "$SB/forkop-state.enabled" 2>/dev/null)" = 1 ] ;;
esac
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/forkop-state"

	for svc in dnsmasq firewall rpcd; do
		cat >"$SB_ROOT/etc/init.d/$svc" <<EOF
#!/bin/sh
echo "${svc}:\$1" >>"$SB_EVENTS"
exit 0
EOF
		chmod 0755 "$SB_ROOT/etc/init.d/$svc"
	done

	# Populate package DB with base deps + forkop + luci-app-forkop + sing-box-forkop
	if [ "$pm" = "opkg" ]; then
		{
			for dep in ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full; do
				printf 'Package: %s\nVersion: 1.0\nStatus: install user installed\n\n' "$dep"
			done
			printf 'Package: forkop\nVersion: 2.0.0\nStatus: install user installed\n\n'
			printf 'Package: luci-app-forkop\nVersion: 2.0.0\nStatus: install user installed\n\n'
			printf 'Package: sing-box-forkop\nVersion: 1.14.4-r1\nStatus: install user installed\n\n'
		} >"$SB_ROOT/usr/lib/opkg/status"
		printf '/usr/bin/forkop\n/etc/init.d/forkop\n/etc/init.d/forkop-state\n/usr/share/nftables.d/chain-pre/input/forkop.nft\n' >"$SB_ROOT/usr/lib/opkg/info/forkop.list"
		printf '/usr/bin/sing-box\n' >"$SB_ROOT/usr/lib/opkg/info/sing-box-forkop.list"
		: >"$SB_ROOT/usr/lib/opkg/info/luci-app-forkop.list"
	else
		{
			for dep in ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full; do
				printf 'P:%s\nV:1.0\n\n' "$dep"
			done
			printf 'P:forkop\nV:2.0.0\n\n'
			printf 'P:luci-app-forkop\nV:2.0.0\n\n'
			printf 'P:sing-box-forkop\nV:1.14.4-r1\n\n'
		} >"$SB_ROOT/lib/apk/db/installed"
		printf 'forkop\nluci-app-forkop\nsing-box-forkop\n' >"$SB_ROOT/etc/apk/world"
	fi

	# Build mirror artifacts
	printf '{"version":"3.2.13"}\n' >"$SB_MIRROR/Altwest/routex/releases/latest/download/release.json"
	if [ "$SB_EXT" = "ipk" ]; then
		build_fake_ipk "$SB_MIRROR/Altwest/routex/releases/download/3.2.13/routex_3.2.13.ipk"
	else
		(cd "$REPO_ROOT/routex/files" && tar -czf "$SB_MIRROR/Altwest/routex/releases/download/3.2.13/routex_3.2.13.apk" usr/lib/routex/config/forkop_migration.uc usr/lib/routex/config/validator.uc usr/lib/routex/singbox/generator.uc)
	fi
	printf 'app-pkg\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.13/luci-app-routex_3.2.13.${SB_EXT}"
	printf 'i18n-pkg\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.13/luci-i18n-routex-ru_3.2.13.${SB_EXT}"
	(
		cd "$SB_MIRROR/Altwest/routex/releases/download/3.2.13"
		sha256sum "routex_3.2.13.${SB_EXT}" "luci-app-routex_3.2.13.${SB_EXT}" "luci-i18n-routex-ru_3.2.13.${SB_EXT}" >SHA256SUMS
	)

	# Mock curl, jsonfilter, uci, nft
	cat >"$SB_BIN/curl" <<EOF
#!/bin/sh
out=""
url=""
while [ \$# -gt 0 ]; do
	case "\$1" in
	-o) out="\$2"; shift 2 ;;
	-m | --connect-timeout | --max-time) shift 2 ;;
	-*) shift ;;
	*) url="\$1"; shift ;;
	esac
done
src="\${url#mock://}"
case "\$url" in
*tachyon-core/releases*)
	echo "tc-api:releases" >>"$SB_EVENTS"
	cur_ver="v1"
	[ -f "$SB/tc-cur-ver" ] && cur_ver=\$(cat "$SB/tc-cur-ver")
	if [ -f "$SB/tc-releases-\${cur_ver}.json" ]; then
		cp "$SB/tc-releases-\${cur_ver}.json" "\$out"
		if [ -f "$SB/tc-flip-after-first" ] && [ "\$cur_ver" = "v1" ]; then
			printf 'v2\n' >"$SB/tc-cur-ver"
		fi
		exit 0
	fi
	exit 22
	;;
esac
if [ -f "\$src" ]; then
	cp "\$src" "\$out"
	exit 0
fi
exit 22
EOF
	chmod 0755 "$SB_BIN/curl"

	cat >"$SB_BIN/jsonfilter" <<'EOF'
#!/bin/sh
file=""
while [ $# -gt 0 ]; do
	case "$1" in
	-i) file="$2"; shift 2 ;;
	-e) shift 2 ;;
	*) shift ;;
	esac
done
sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1
EOF
	chmod 0755 "$SB_BIN/jsonfilter"

	cat >"$SB_BIN/uci" <<'EOF'
#!/bin/sh
exit 0
EOF
	chmod 0755 "$SB_BIN/uci"

	cat >"$SB_BIN/nft" <<EOF
#!/bin/sh
if [ -f "$SB/nft.fail" ]; then
	exit 1
fi
exit 0
EOF
	chmod 0755 "$SB_BIN/nft"

	# Mock ucode (handles forkop_migration.uc, validator.uc, generator.uc)
	cat >"$SB_BIN/ucode" <<'EOF'
#!/bin/sh
script=""
while [ $# -gt 0 ]; do
	case "$1" in
	-L) shift 2 ;;
	*.uc) script="$1"; shift; break ;;
	*) shift ;;
	esac
done
case "$script" in
*updater.uc)
	op="${1:-}"; shift || true
	case "$op" in
	tachyon-core-arch-suffix)
		printf 'x86_64-musl\n'
		exit 0
		;;
	tachyon-core-release-tag)
		sed -n 's/.*"tag_name":"\([^"]*\)".*/\1/p' | head -n 1
		exit 0
		;;
	release-by-tag)
		cat
		exit 0
		;;
	tachyon-core-asset-url)
		sed -n 's/.*"browser_download_url":"\([^"]*\)".*/\1/p' | head -n 1
		exit 0
		;;
	release-asset-digest-by-url)
		sed -n 's/.*"digest":"sha256:\([0-9a-fA-F]*\)".*/\1/p' | head -n 1
		exit 0
		;;
	esac
	exit 1
	;;
*validator.uc)
	if [ -f "$SB_DIR/preflight.validator.fail" ]; then
		echo "Mock validator failed on https://sub.example.com/feed/CTRL_SUB_TOKEN_5519/sub with plain secret CTRL_PLAIN_SECRET_8899" >&2
		exit 1
	fi
	exit 0
	;;
*generator.uc)
	shift || true
	out_json="${2:-}"
	if [ -f "$SB_DIR/preflight.generator.fail" ]; then
		echo "Mock generator failed" >&2
		exit 1
	fi
	[ -n "$out_json" ] && printf '{"inbounds":[],"outbounds":[]}\n' >"$out_json"
	exit 0
	;;
esac
mode="${1:-}"; shift || true
src="${1:-}"; shift || true
out=""
model_out=""
rep=""
stage=""
while [ $# -gt 0 ]; do
	case "$1" in
	--output) out="$2"; shift 2 ;;
	--model-out) model_out="$2"; shift 2 ;;
	--report-json) rep="$2"; shift 2 ;;
	--staging-root) stage="$2"; shift 2 ;;
	--lang) shift 2 ;;
	*) shift ;;
	esac
done
ver=$(sed -n "s/^[[:space:]]*option[[:space:]]*config_version[[:space:]]*'\([^']*\)'.*/\1/p" "$src" 2>/dev/null | head -n 1)
case "$ver" in
2.0.0)
	cat >"$out" <<'UCI'
config settings 'settings'
	option config_version '1.0.6'
	option dns_type 'udp'
	list dns_server '77.88.8.8'
	list bootstrap_dns_server '77.88.8.8'
	option clash_api_secret 'CTRL_CLASH_SECRET_7742'

config section 'main'
	option label 'Main'
	option enabled '1'
	option action 'connection'
	list community_lists 'youtube'
	list selector_proxy_links 'http://CTRL_PROXY_USER_1128:CTRL_PROXY_PASS_2239@198.51.100.10:8080#CorpHTTP'
UCI
	[ -n "$model_out" ] && printf '{"settings":{"config_version":"1.0.6"}}\n' >"$model_out"
	if [ -n "$stage" ]; then
		mkdir -p "$stage/etc/routex/server-certs"
		printf 'MIGRATED-CERT\n' >"$stage/etc/routex/server-certs/srv1.crt"
	fi
	printf '{"ok":true,"source_version":"2.0.0","target_version":"1.0.6","redacted_uci_text":"<REDACTED>"}\n' >"${rep:-/dev/null}"
	printf '=== Forkop (UCI 2.0.0) -> RouteX (UCI 1.0.6) Migration Preview ===\n'
	printf -- '--- Resulting /etc/config/routex (secrets redacted) ---\n'
	printf "config settings 'settings'\n\toption clash_api_secret '<REDACTED>'\n"
	exit 0
	;;
1.*)
	printf 'ERROR [unsupported_version_1x]: Forkop UCI version %s (1.x) is not supported directly.\nNext step: Upgrade Forkop to 2.0.0 first.\n' "$ver" >&2
	exit 2
	;;
*)
	printf 'ERROR [unknown_version]: Unsupported Forkop UCI version %s (only 2.0.0 is supported).\nNext step: Upgrade Forkop to 2.0.0.\n' "${ver:-missing}" >&2
	exit 2
	;;
esac
EOF
	chmod 0755 "$SB_BIN/ucode"

	# Mock sing-box supporting version and check -c
	rm -f "$SB_BIN/sing-box" "$SB_ROOT/usr/bin/sing-box"
	cat >"$SB_BIN/sing-box" <<EOF
#!/bin/sh
echo "sing-box:\$*" >>"$SB_EVENTS"
case "\$1" in
version)
	printf 'sing-box version 1.14.4-r1\n'
	exit 0
	;;
check)
	if [ -f "$SB/preflight.core.fail" ]; then
		echo "FATAL[0000] decode config: invalid outbound https://sub.example.com/feed/CTRL_SUB_TOKEN_5519 plain CTRL_PLAIN_SECRET_8899 http://CTRL_PROXY_USER_1128:CTRL_PROXY_PASS_2239@198.51.100.10:8080" >&2
		exit 1
	fi
	exit 0
	;;
esac
exit 0
EOF
	chmod 0755 "$SB_BIN/sing-box"
	rm -f "$SB_ROOT/usr/bin/sing-box"
	cp -f "$SB_BIN/sing-box" "$SB_ROOT/usr/bin/sing-box"

	# Mock package manager
	if [ "$pm" = "opkg" ]; then
		cat >"$SB_BIN/opkg" <<EOF
#!/bin/sh
echo "opkg:\$*" >>"$SB_EVENTS"
cmd="\$1"; shift
case "\$cmd" in
remove)
	pkg="\$1"
	awk -v p="\$pkg" 'BEGIN{RS="";ORS="\\n\\n"} !(\$0 ~ ("Package: " p "\\n")) {print}' "$SB_ROOT/usr/lib/opkg/status" >"$SB_ROOT/usr/lib/opkg/status.tmp"
	mv "$SB_ROOT/usr/lib/opkg/status.tmp" "$SB_ROOT/usr/lib/opkg/status"
	if [ "\$pkg" = "forkop" ]; then
		rm -f "$SB_ROOT/usr/bin/forkop" "$SB_ROOT/etc/init.d/forkop" "$SB_ROOT/etc/init.d/forkop-state" "$SB_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft"
	fi
	exit 0
	;;
install)
	[ ! -f "$SB/opkg.install.fail" ] || exit 1
	for f in "\$@"; do
		base="\${f##*/}"
		pkg="\${base%%_*}"
		ver="\${base#*_}"; ver="\${ver%.ipk}"
		printf 'Package: %s\nVersion: %s\nStatus: install user installed\n\n' "\$pkg" "\$ver" >>"$SB_ROOT/usr/lib/opkg/status"
		if [ "\$pkg" = "routex" ]; then
			printf '#!/bin/sh\necho routex\n' >"$SB_ROOT/usr/bin/routex"
			chmod 0755 "$SB_ROOT/usr/bin/routex"
			cat >"$SB_ROOT/etc/init.d/routex" <<'RINIT'
#!/bin/sh
echo "routex:\$1" >>"$SB_EVENTS"
case "\$1" in
restart|start)
	# Simulate RouteX touching dhcp before failing if restart.fail is set
	printf "config dnsmasq\n\toption routex_touched '1'\n" >"$SB_ROOT/etc/config/dhcp"
	if [ -f "$SB/routex.restart.fail" ]; then
		echo "routex restart failed: bad token https://sub.example.com/feed/CTRL_SUB_TOKEN_5519 plain CTRL_PLAIN_SECRET_8899" >&2
		exit 1
	fi
	echo 1 >"$SB/routex.running"
	exit 0
	;;
stop) echo 0 >"$SB/routex.running"; exit 0 ;;
enable) echo 1 >"$SB/routex.enabled"; exit 0 ;;
disable) echo 0 >"$SB/routex.enabled"; exit 0 ;;
status) [ "\$(cat "$SB/routex.running" 2>/dev/null)" = 1 ] ;;
enabled) [ "\$(cat "$SB/routex.enabled" 2>/dev/null)" = 1 ] ;;
esac
RINIT
			chmod 0755 "$SB_ROOT/etc/init.d/routex"
		fi
	done
	exit 0
	;;
compare-versions)
	[ "\$2" = "=" ] && [ "\$1" = "\$3" ] && exit 0
	exit 1
	;;
esac
exit 0
EOF
		chmod 0755 "$SB_BIN/opkg"
	else
		cat >"$SB_BIN/apk" <<EOF
#!/bin/sh
echo "apk:\$*" >>"$SB_EVENTS"
cmd="\$1"; shift
case "\$cmd" in
info)
	if [ "\$1" = "-L" ]; then
		case "\$2" in
		forkop) printf 'forkop-2.0.0 contains:\nusr/bin/forkop\netc/init.d/forkop\netc/init.d/forkop-state\nusr/share/nftables.d/chain-pre/input/forkop.nft\n' ;;
		sing-box-forkop) printf 'sing-box-forkop-1.14.4-r1 contains:\nusr/bin/sing-box\n' ;;
		*) printf '%s contains:\n' "\$2" ;;
		esac
	fi
	exit 0
	;;
del)
	pkg="\$1"
	awk -v p="\$pkg" 'BEGIN{RS="";ORS="\\n\\n"} !(\$0 ~ ("P:" p "\\n")) {print}' "$SB_ROOT/lib/apk/db/installed" >"$SB_ROOT/lib/apk/db/installed.tmp"
	mv "$SB_ROOT/lib/apk/db/installed.tmp" "$SB_ROOT/lib/apk/db/installed"
	grep -vx "\$pkg" "$SB_ROOT/etc/apk/world" >"$SB_ROOT/etc/apk/world.tmp" 2>/dev/null || true
	mv "$SB_ROOT/etc/apk/world.tmp" "$SB_ROOT/etc/apk/world"
	if [ "\$pkg" = "forkop" ]; then
		rm -f "$SB_ROOT/usr/bin/forkop" "$SB_ROOT/etc/init.d/forkop" "$SB_ROOT/etc/init.d/forkop-state" "$SB_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft"
	fi
	exit 0
	;;
add)
	[ ! -f "$SB/apk.add.fail" ] || exit 1
	for f in "\$@"; do
		case "\$f" in -*) continue ;; esac
		base="\${f##*/}"
		pkg="\${base%%_*}"
		ver="\${base#*_}"; ver="\${ver%.apk}"
		printf 'P:%s\nV:%s\n\n' "\$pkg" "\$ver" >>"$SB_ROOT/lib/apk/db/installed"
		printf '%s\n' "\$pkg" >>"$SB_ROOT/etc/apk/world"
		if [ "\$pkg" = "routex" ]; then
			printf '#!/bin/sh\necho routex\n' >"$SB_ROOT/usr/bin/routex"
			chmod 0755 "$SB_ROOT/usr/bin/routex"
			cat >"$SB_ROOT/etc/init.d/routex" <<'RINIT'
#!/bin/sh
echo "routex:\$1" >>"$SB_EVENTS"
case "\$1" in
restart|start)
	if [ -f "$SB/routex.restart.fail" ]; then
		echo "routex restart failed: bad token https://sub.example.com/feed/CTRL_SUB_TOKEN_5519 plain CTRL_PLAIN_SECRET_8899" >&2
		exit 1
	fi
	echo 1 >"$SB/routex.running"
	exit 0
	;;
stop) echo 0 >"$SB/routex.running"; exit 0 ;;
enable) echo 1 >"$SB/routex.enabled"; exit 0 ;;
disable) echo 0 >"$SB/routex.enabled"; exit 0 ;;
status) [ "\$(cat "$SB/routex.running" 2>/dev/null)" = 1 ] ;;
enabled) [ "\$(cat "$SB/routex.enabled" 2>/dev/null)" = 1 ] ;;
esac
RINIT
			chmod 0755 "$SB_ROOT/etc/init.d/routex"
		fi
	done
	exit 0
	;;
version)
	echo "="
	exit 0
	;;
esac
exit 0
EOF
		chmod 0755 "$SB_BIN/apk"
	fi
}

run_installer() {
	PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="mock://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB_ROOT/var/lock/routex-install.lock" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	NO_COLOR=1 \
		sh "$INSTALLER" "$@"
}

# ---- Test 1: --preview-forkop extracts migrator from .ipk, shows preview, changes NOTHING
setup_forkop_sandbox "preview_ok" "opkg" "2.0.0"
OUT=$(run_installer --preview-forkop --lang en 2>&1)
RC=$?
assert_eq "$RC" "0" "Preview mode succeeds on Forkop 2.0.0"
if printf '%s\n' "$OUT" | grep -q "Migration Preview"; then ok "Preview prints migration preview header"; else bad "Missing preview header"; fi
assert_file_not_exists "$SB_ROOT/etc/config/routex" "Preview does NOT create /etc/config/routex"
assert_eq "$(cat "$SB/forkop.running")" "1" "Preview does NOT stop Forkop"
if grep -q "opkg:remove" "$SB_EVENTS"; then bad "Preview must not remove packages"; else ok "Preview does NOT modify packages"; fi

# ---- Test 2: 1.x version rejected before any system change
setup_forkop_sandbox "reject_1x" "opkg" "1.0.5"
set +e
OUT=$(run_installer --migrate-forkop --yes --lang en 2>&1)
RC=$?
set -e
assert_eq "$RC" "1" "Forkop 1.0.5 is rejected before migration"
if printf '%s\n' "$OUT" | grep -q "unsupported_version_1x"; then ok "1.x rejection prints unsupported_version_1x"; else bad "Missing unsupported_version_1x"; fi
if printf '%s\n' "$OUT" | grep -q "2.0.0"; then ok "1.x rejection explains upgrading to 2.0.0"; else bad "Missing 2.0.0 next step"; fi
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop 1.0.5 remains running after rejection"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "No /etc/config/routex created on 1.x rejection"

# ---- Test 3: Unknown version rejected cleanly
setup_forkop_sandbox "reject_unknown" "opkg" "2.9.0"
set +e
OUT=$(run_installer --preview-forkop --lang en 2>&1)
RC=$?
set -e
assert_eq "$RC" "1" "Unknown Forkop version 2.9.0 is rejected"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running on unknown version"

# ---- Test 4: Non-interactive run without --migrate-forkop refuses to apply
setup_forkop_sandbox "non_interactive_guard" "opkg" "2.0.0"
set +e
OUT=$(run_installer --lang en </dev/null 2>&1)
RC=$?
set -e
assert_eq "$RC" "2" "Non-interactive run without --migrate-forkop returns exit 2"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop untouched when non-interactive guard triggers"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "No /etc/config/routex created without consent"

# ---- Test 5: Happy-path opkg migration
setup_forkop_sandbox "happy_opkg" "opkg" "2.0.0"
run_installer --migrate-forkop --yes --lang en >/dev/null 2>&1
assert_eq "$?" "0" "Happy-path opkg Forkop -> RouteX migration succeeds"
assert_file_contains "$SB_ROOT/etc/config/routex" "option config_version '1.0.6'" "Converted /etc/config/routex written"
assert_file_contains "$SB_ROOT/etc/routex/server-certs/srv1.crt" "MIGRATED-CERT" "Migrated side-effect certs applied"
assert_eq "$(cat "$SB/routex.running")" "1" "RouteX service started after Forkop migration"
assert_eq "$(cat "$SB/routex.enabled")" "1" "RouteX autostart enabled after Forkop migration"
assert_eq "$(cat "$SB/forkop.running")" "0" "Forkop service stopped after migration"
assert_file_not_exists "$SB_ROOT/etc/routex/forkop-rollback" "Rollback bundle cleaned up after confirmed migration"

# ---- Test 6: Happy-path apk migration
setup_forkop_sandbox "happy_apk" "apk" "2.0.0"
run_installer --migrate-forkop --yes --lang en >/dev/null 2>&1
assert_eq "$?" "0" "Happy-path apk Forkop -> RouteX migration succeeds"
assert_file_contains "$SB_ROOT/etc/config/routex" "option config_version '1.0.6'" "apk: converted /etc/config/routex written"
assert_eq "$(cat "$SB/routex.running")" "1" "apk: RouteX service started"

# ---- Test 7: RouteX restart failure triggers FULL offline Forkop rollback (opkg)
setup_forkop_sandbox "rollback_restart" "opkg" "2.0.0"
: >"$SB/routex.restart.fail"
set +e
run_installer --migrate-forkop --yes --lang en >/dev/null 2>&1
RC=$?
set -e
assert_eq "$RC" "4" "RouteX restart failure returns exit 4"
assert_eq "$(cat "$SB/forkop.running")" "1" "Rollback restarts Forkop service"
assert_eq "$(cat "$SB/forkop.enabled")" "1" "Rollback re-enables Forkop autostart"
assert_eq "$(cat "$SB/forkop-state.running")" "1" "Rollback restarts forkop-state service"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: forkop" "Rollback restores forkop package in opkg DB"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: sing-box-forkop" "Rollback preserves sing-box-forkop in opkg DB"
assert_file_contains "$SB_ROOT/usr/bin/forkop" "forkop-bin" "Rollback restores /usr/bin/forkop offline"
assert_file_contains "$SB_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" "forkop-nft-rule" "Rollback restores forkop.nft"
assert_file_contains "$SB_ROOT/etc/sing-box/config.json" "forkop_original" "Rollback restores Forkop sing-box config.json"
assert_file_contains "$SB_ROOT/etc/config/dhcp" "option domain 'lan'" "Rollback restores original /etc/config/dhcp"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "Rollback removes newly created /etc/config/routex"
assert_file_contains "$SB_EVENTS" "dnsmasq:restart" "Rollback restarts dnsmasq after restoring dhcp"
assert_file_contains "$SB_EVENTS" "firewall:reload" "Rollback reloads firewall after restoring forkop.nft"

# ---- Test 8: Health check failure (missing RouteXTable) triggers full Forkop rollback
setup_forkop_sandbox "rollback_nft" "opkg" "2.0.0"
: >"$SB/nft.fail"
set +e
run_installer --migrate-forkop --yes --lang en >/dev/null 2>&1
RC=$?
set -e
assert_eq "$RC" "4" "Missing RouteXTable fails health check with exit 4"
assert_eq "$(cat "$SB/forkop.running")" "1" "Health check failure rolls back and restarts Forkop"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "Health check rollback removes /etc/config/routex"

# ---- Test 9: Interrupted migration recovery after simulated crash at forkop_removed
setup_forkop_sandbox "recover_crash" "opkg" "2.0.0"
mkdir -p "$SB_ROOT/etc/routex/update-state" "$SB_ROOT/etc/routex/forkop-rollback/files" "$SB_ROOT/etc/routex/forkop-rollback/opkg-info"
cp "$SB_ROOT/usr/lib/opkg/status" "$SB_ROOT/etc/routex/forkop-rollback/opkg.status.bak"
cp "$SB_ROOT/etc/config/forkop" "$SB_ROOT/etc/routex/forkop-rollback/forkop.config.bak"
cp "$SB_ROOT/etc/init.d/forkop" "$SB_ROOT/etc/routex/forkop-rollback/forkop.init.bak"
cp "$SB_ROOT/etc/init.d/forkop-state" "$SB_ROOT/etc/routex/forkop-rollback/forkop-state.init.bak"
cp "$SB_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" "$SB_ROOT/etc/routex/forkop-rollback/forkop.nft.bak"
printf 'forkop 2.0.0\n' >"$SB_ROOT/etc/routex/forkop-rollback/packages.manifest"
printf 'usr/bin/forkop\netc/init.d/forkop\netc/init.d/forkop-state\nusr/share/nftables.d/chain-pre/input/forkop.nft\n' >"$SB_ROOT/etc/routex/forkop-rollback/forkop.list"
(cd "$SB_ROOT" && tar -cf "$SB_ROOT/etc/routex/forkop-rollback/files/forkop.tar" usr/bin/forkop etc/init.d/forkop etc/init.d/forkop-state usr/share/nftables.d/chain-pre/input/forkop.nft)
# Simulate half-removed Forkop state after crash
rm -f "$SB_ROOT/usr/bin/forkop" "$SB_ROOT/etc/init.d/forkop" "$SB_ROOT/etc/init.d/forkop-state" "$SB_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft"
echo 0 >"$SB/forkop.running"
echo 0 >"$SB/forkop-state.running"
printf "config settings 'settings'\n" >"$SB_ROOT/etc/config/routex"
awk 'BEGIN{RS="";ORS="\n\n"} !/Package: forkop\n/ {print}' "$SB_ROOT/usr/lib/opkg/status" >"$SB_ROOT/usr/lib/opkg/status.tmp"
mv "$SB_ROOT/usr/lib/opkg/status.tmp" "$SB_ROOT/usr/lib/opkg/status"
cat >"$SB_ROOT/etc/routex/update-state/state" <<EOF
STATE_OWNER=cli
STATE_PHASE=forkop_removed
STATE_ROUTEX_ROLLBACK_READY=0
STATE_FORKOP_PRESENT=1
STATE_FORKOP_INSTALLED_PKGS= forkop
STATE_FORKOP_CORE_INSTALLED=1
STATE_FORKOP_WAS_RUNNING=1
STATE_FORKOP_WAS_ENABLED=1
STATE_FORKOP_STATE_WAS_RUNNING=1
STATE_FORKOP_STATE_WAS_ENABLED=1
STATE_FORKOP_STOPPED=1
STATE_FORKOP_REMOVED_PKGS=1
STATE_FORKOP_RB_DIR=$SB_ROOT/etc/routex/forkop-rollback
STATE_FORKOP_CREATED_ROUTEX_CFG=1
STATE_FORKOP_CREATED_ROUTEX_DIR=1
EOF
run_installer --lang en >/dev/null 2>&1
assert_eq "$?" "0" "Next installer run recovers interrupted forkop_removed state"
assert_eq "$(cat "$SB/forkop.running")" "1" "Interrupted recovery restarts Forkop"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: forkop" "Interrupted recovery restores forkop in opkg DB"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "Interrupted recovery cleans newly created /etc/config/routex"
assert_file_not_exists "$SB_ROOT/etc/routex/update-state" "Interrupted recovery clears state journal after confirmation"

# ---- Test 10: Secrets retained in applied /etc/config/routex and absent from stdout, stderr, and install log
setup_forkop_sandbox "secret_redaction" "opkg" "2.0.0"
run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
assert_eq "$?" "0" "Secret redaction migration succeeds"
assert_file_contains "$SB_ROOT/etc/config/routex" "CTRL_CLASH_SECRET_7742" "Applied config retains Clash API secret"
assert_file_contains "$SB_ROOT/etc/config/routex" "CTRL_PROXY_USER_1128:CTRL_PROXY_PASS_2239" "Applied config retains proxy link credentials"
for leak_file in "$SB/out.txt" "$SB/err.txt" "$SB_LOG"; do
	for secret in CTRL_CLASH_SECRET_7742 CTRL_PROXY_USER_1128 CTRL_PROXY_PASS_2239; do
		if grep -q "$secret" "$leak_file" 2>/dev/null; then
			bad "Secret $secret leaked into $leak_file"
		else
			ok "Secret $secret absent from $(basename "$leak_file")"
		fi
	done
done

# ---- Test 11: Pre-flight core check failure aborts BEFORE stopping Forkop and emits only safe summary
setup_forkop_sandbox "preflight_core_fail" "opkg" "2.0.0"
: >"$SB/preflight.core.fail"
set +e
run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "1" "Pre-flight core check failure returns exit 1"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running when pre-flight core check fails"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "No /etc/config/routex written when pre-flight core check fails"
if grep -q "forkop:stop" "$SB_EVENTS" 2>/dev/null; then
	bad "Forkop was stopped despite pre-flight core check failure"
else
	ok "Forkop was NEVER stopped on pre-flight core check failure"
fi
if grep -q "stage=preflight_core_check" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
	ok "Pre-flight core failure logs safe stage summary"
else
	bad "Missing safe stage=preflight_core_check summary"
fi
for secret in CTRL_SUB_TOKEN_5519 CTRL_PLAIN_SECRET_8899 CTRL_PROXY_PASS_2239; do
	if grep -q "$secret" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
		bad "Secret $secret leaked in pre-flight core error output/log"
	else
		ok "Secret $secret absent from pre-flight core error output/log"
	fi
done

# ---- Test 12: Missing core binary aborts pre-flight BEFORE stopping Forkop
setup_forkop_sandbox "preflight_no_core" "opkg" "2.0.0"
rm -f "$SB_BIN/sing-box" "$SB_ROOT/usr/bin/sing-box"
set +e
run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "1" "Missing core binary aborts pre-flight with exit 1"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running when core binary is missing"
assert_file_not_exists "$SB_ROOT/etc/config/routex" "No /etc/config/routex written when core binary is missing"
if grep -q "stage=preflight_core_missing" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
	ok "Missing core reports stage=preflight_core_missing"
else
	bad "Missing stage=preflight_core_missing diagnostic"
fi

# ---- Test 13: Requested tachyon-core missing while sing-box is present MUST NOT fall back to sing-box
setup_forkop_sandbox "preflight_tachyon_missing" "opkg" "2.0.0"
set +e
run_installer --migrate-forkop --core tachyon-core --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "1" "Missing requested tachyon-core aborts pre-flight with exit 1"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running when tachyon-core is missing"
if grep -q "sing-box:check" "$SB_EVENTS" 2>/dev/null; then
	bad "Pre-flight fell back to sing-box when tachyon-core was requested"
else
	ok "Pre-flight did NOT fall back to sing-box when tachyon-core was requested"
fi
if grep -q "core=tachyon-core" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
	ok "Missing tachyon-core reports core=tachyon-core"
else
	bad "Missing core=tachyon-core reason"
fi

# ---- Test 14: Missing validator.uc aborts pre-flight BEFORE stopping Forkop
setup_forkop_sandbox "preflight_no_validator" "opkg" "2.0.0"
mkdir -p "$SB/custom-lib/config" "$SB/custom-lib/singbox"
cp -f "$REPO_ROOT/routex/files/usr/lib/routex/config/forkop_migration.uc" "$SB/custom-lib/config/forkop_migration.uc"
printf '// mock generator\n' >"$SB/custom-lib/singbox/generator.uc"
set +e
ROUTEX_MIGRATOR_LIB="$SB/custom-lib" run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "1" "Missing validator.uc aborts pre-flight with exit 1"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running when validator.uc is missing"
if grep -q "stage=preflight_validator_missing" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
	ok "Missing validator.uc reports stage=preflight_validator_missing"
else
	bad "Missing stage=preflight_validator_missing diagnostic"
fi

# ---- Test 15: Missing generator.uc aborts pre-flight BEFORE stopping Forkop
setup_forkop_sandbox "preflight_no_generator" "opkg" "2.0.0"
mkdir -p "$SB/custom-lib/config"
cp -f "$REPO_ROOT/routex/files/usr/lib/routex/config/forkop_migration.uc" "$SB/custom-lib/config/forkop_migration.uc"
printf '// mock validator\n' >"$SB/custom-lib/config/validator.uc"
set +e
ROUTEX_MIGRATOR_LIB="$SB/custom-lib" run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "1" "Missing generator.uc aborts pre-flight with exit 1"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running when generator.uc is missing"
if grep -q "stage=preflight_generator_missing" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
	ok "Missing generator.uc reports stage=preflight_generator_missing"
else
	bad "Missing stage=preflight_generator_missing diagnostic"
fi

# ---- Test 16: Pre-flight validator failure emits safe summary with zero secret leaks (URL path + plain text)
setup_forkop_sandbox "preflight_validator_fail" "opkg" "2.0.0"
: >"$SB/preflight.validator.fail"
set +e
SB_DIR="$SB" run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "1" "Pre-flight validator failure returns exit 1"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop remains running when validator fails"
if grep -q "stage=preflight_validate" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
	ok "Validator failure logs safe stage=preflight_validate summary"
else
	bad "Missing safe stage=preflight_validate summary"
fi
for secret in CTRL_SUB_TOKEN_5519 CTRL_PLAIN_SECRET_8899; do
	if grep -q "$secret" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
		bad "Secret $secret leaked from validator failure"
	else
		ok "Secret $secret absent from validator failure output/log"
	fi
done

# ---- Test 17: RouteX service restart failure with secrets in service output leaks 0 secrets to stdout/stderr/install.log
setup_forkop_sandbox "service_restart_secret_safe" "opkg" "2.0.0"
: >"$SB/routex.restart.fail"
set +e
run_installer --migrate-forkop --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "4" "RouteX service restart failure returns exit 4 after rollback"
assert_eq "$(cat "$SB/forkop.running")" "1" "Forkop restored after service restart failure"
if grep -q "stage=routex_restart exit_code=1" "$SB_LOG" 2>/dev/null; then
	ok "Service restart failure logs safe stage=routex_restart summary"
else
	bad "Missing safe stage=routex_restart summary in install log"
fi
for secret in CTRL_SUB_TOKEN_5519 CTRL_PLAIN_SECRET_8899 CTRL_CLASH_SECRET_7742 CTRL_PROXY_PASS_2239; do
	if grep -q "$secret" "$SB/out.txt" "$SB/err.txt" "$SB_LOG" 2>/dev/null; then
		bad "Secret $secret leaked from service restart failure"
	else
		ok "Secret $secret absent from service restart failure output/log"
	fi
done

# ---- Test 18: Staged tachyon-core binary is pinned by SHA-256 even if release feed flips between pre-flight and install
setup_forkop_sandbox "tachyon_staged_pin" "opkg" "2.0.0"
mkdir -p "$SB/tc-v1" "$SB/tc-v2"
cat >"$SB/tc-v1/tachyon-core" <<'TCEOF'
#!/bin/sh
case "$1" in
version) echo "tachyon-core version 1.0.0" ;;
check) exit 0 ;;
esac
exit 0
TCEOF
cat >"$SB/tc-v2/tachyon-core" <<'TCEOF'
#!/bin/sh
case "$1" in
version) echo "tachyon-core version 2.0.0" ;;
check) exit 0 ;;
esac
exit 0
TCEOF
chmod 0755 "$SB/tc-v1/tachyon-core" "$SB/tc-v2/tachyon-core"
TC_V1_BIN_SHA=$(sha256sum "$SB/tc-v1/tachyon-core" | awk '{print $1}')
TC_V2_BIN_SHA=$(sha256sum "$SB/tc-v2/tachyon-core" | awk '{print $1}')
(cd "$SB/tc-v1" && tar -czf "$SB/tachyon-core-v1.tar.gz" tachyon-core)
(cd "$SB/tc-v2" && tar -czf "$SB/tachyon-core-v2.tar.gz" tachyon-core)
TC_V1_TAR_SHA=$(sha256sum "$SB/tachyon-core-v1.tar.gz" | awk '{print $1}')
TC_V2_TAR_SHA=$(sha256sum "$SB/tachyon-core-v2.tar.gz" | awk '{print $1}')
printf '[{"tag_name":"v1.0.0","assets":[{"name":"tachyon-core-v1.tar.gz","browser_download_url":"mock://%s/tachyon-core-v1.tar.gz","digest":"sha256:%s"}]}]\n' "$SB" "$TC_V1_TAR_SHA" >"$SB/tc-releases-v1.json"
printf '[{"tag_name":"v2.0.0","assets":[{"name":"tachyon-core-v2.tar.gz","browser_download_url":"mock://%s/tachyon-core-v2.tar.gz","digest":"sha256:%s"}]}]\n' "$SB" "$TC_V2_TAR_SHA" >"$SB/tc-releases-v2.json"
printf 'v1\n' >"$SB/tc-cur-ver"
: >"$SB/tc-flip-after-first"
set +e
run_installer --migrate-forkop --core tachyon-core --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "0" "Staged tachyon-core migration succeeds when release feed flips mid-migration"
assert_eq "$(cat "$SB/routex.running")" "1" "RouteX started with staged tachyon-core"
INSTALLED_TC_SHA=$(sha256sum "$SB_ROOT/usr/bin/tachyon-core" | awk '{print $1}')
assert_eq "$INSTALLED_TC_SHA" "$TC_V1_BIN_SHA" "Installed tachyon-core SHA-256 matches pre-flight verified v1 binary"
if [ "$INSTALLED_TC_SHA" = "$TC_V2_BIN_SHA" ]; then
	bad "Installed tachyon-core unexpectedly switched to unverified v2 binary"
else
	ok "Installed tachyon-core did NOT switch to unverified v2 binary"
fi
assert_eq "$(cat "$SB/tc-cur-ver")" "v2" "Release feed indeed flipped to v2 after pre-flight"
TC_API_CALLS=$(grep -c '^tc-api:releases$' "$SB_EVENTS" 2>/dev/null || true)
assert_eq "$TC_API_CALLS" "1" "Tachyon release API was resolved ONCE (no re-resolution during install)"
assert_eq "$(cat "$SB_ROOT/etc/routex/sing-box-variant")" "tachyon-core" "Core variant marker set to tachyon-core"
assert_eq "$(cat "$SB_ROOT/etc/routex/sing-box-version")" "1.0.0" "Core version marker matches pre-flight verified 1.0.0"

# ---- Test 19: Already-installed tachyon-core is reused by SHA-256 with ZERO release API calls
setup_forkop_sandbox "tachyon_installed_pin" "opkg" "2.0.0"
cat >"$SB_ROOT/usr/bin/tachyon-core" <<'TCEOF'
#!/bin/sh
case "$1" in
version) echo "tachyon-core version 0.9.0" ;;
check) exit 0 ;;
esac
exit 0
TCEOF
chmod 0755 "$SB_ROOT/usr/bin/tachyon-core"
INSTALLED_ORIG_SHA=$(sha256sum "$SB_ROOT/usr/bin/tachyon-core" | awk '{print $1}')
printf '[{"tag_name":"v2.0.0","assets":[{"name":"tachyon-core-v2.tar.gz","browser_download_url":"mock://%s/nonexistent.tar.gz","digest":"sha256:%s"}]}]\n' "$SB" "$INSTALLED_ORIG_SHA" >"$SB/tc-releases-v1.json"
printf 'v1\n' >"$SB/tc-cur-ver"
set +e
run_installer --migrate-forkop --core tachyon-core --yes --lang en >"$SB/out.txt" 2>"$SB/err.txt"
RC=$?
set -e
assert_eq "$RC" "0" "Migration with already-installed tachyon-core succeeds"
assert_eq "$(sha256sum "$SB_ROOT/usr/bin/tachyon-core" | awk '{print $1}')" "$INSTALLED_ORIG_SHA" "Already-installed tachyon-core binary SHA-256 preserved verbatim"
TC_API_CALLS_INST=$(grep -c '^tc-api:releases$' "$SB_EVENTS" 2>/dev/null || true)
assert_eq "$TC_API_CALLS_INST" "0" "Zero tachyon release API calls when installed tachyon-core passed pre-flight"
assert_eq "$(cat "$SB_ROOT/etc/routex/sing-box-version")" "0.9.0" "Version marker matches reused installed tachyon-core 0.9.0"

printf '\n=== Summary: %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
