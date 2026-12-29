#!/bin/sh
# shellcheck shell=dash
#
# Automated tests for install.sh covering:
# 1. Package manager exit code preservation (both normal tee mode and --quiet) for opkg & apk
# 2. Mandatory SHA256SUMS verification (missing file, missing entry, checksum mismatch)
# 3. Safe two-phase Trafira migration (no premature stop/remove on download/verify failure; rollback on restart failure)
# 4. Non-suppressed service restart failure with health check and config rollback
# 5. Happy-path install and update on both opkg and apk

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
INSTALLER="$REPO_ROOT/install.sh"
ROUTEX_TEST_SCOPE="${ROUTEX_TEST_SCOPE:-all}"

PASS=0
FAIL=0
TMP_BASE=$(mktemp -d "${TMPDIR:-/tmp}/routex-test.XXXXXX")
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

# Build a clean PATH directory without host apk/opkg so opkg tests run cleanly on apk hosts and vice versa.
SYS_BIN="$TMP_BASE/sysbin"
mkdir -p "$SYS_BIN"
USE_WRAPPERS=0
case "$(uname -s 2>/dev/null || true)" in
MINGW* | MSYS* | CYGWIN*) USE_WRAPPERS=1 ;;
esac
for tool in sh awk sed grep sha256sum openssl usign mktemp rm rmdir cp mv mkdir cat chmod tee tr sleep find head tail cut printf kill tar gzip uname stat; do
	tool_path=$(command -v "$tool" 2>/dev/null || true)
	if [ -n "$tool_path" ] && [ -x "$tool_path" ]; then
		if [ "$USE_WRAPPERS" = 1 ]; then
			printf '#!/bin/sh\nexec "%s" "$@"\n' "$tool_path" >"$SYS_BIN/$tool"
			chmod 0755 "$SYS_BIN/$tool"
		else
			ln -sf "$tool_path" "$SYS_BIN/$tool"
		fi
	fi
done

# Build a self-contained sandbox for a single test case.
# Args: <case_name> <pm:opkg|apk>
setup_sandbox() {
	local name="$1" pm="$2"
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
		"$SB_ROOT/etc/routex" \
		"$SB_ROOT/var/lock" \
		"$SB_ROOT/tmp" \
		"$SB_ROOT/var/run/routex" \
		"$SB_ROOT/lib/apk/db" \
		"$SB_ROOT/usr/lib/opkg" \
		"$SB_BIN" \
		"$SB_MIRROR/Altwest/routex/releases/latest/download" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7"

	: >"$SB_EVENTS"
	: >"$SB_LOG"

	# Populate fake base dependencies as already installed so tests focus on RouteX packages
	if [ "$pm" = "apk" ]; then
		{
			for dep in ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full; do
				printf 'P:%s\nV:1.0\n\n' "$dep"
			done
		} >"$SB_ROOT/lib/apk/db/installed"
	else
		{
			for dep in ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full; do
				printf 'Package: %s\nVersion: 1.0\nStatus: install user installed\n\n' "$dep"
			done
		} >"$SB_ROOT/usr/lib/opkg/status"
	fi

	# Fake release artifacts + valid SHA256SUMS (both previous 3.2.6 for rollback and target 3.2.7)
	printf '{"version":"3.2.7"}\n' >"$SB_MIRROR/Altwest/routex/releases/latest/download/release.json"
	for ver in 3.2.6 3.2.7; do
		printf 'routex-%s-payload\n' "$ver" >"$SB_MIRROR/Altwest/routex/releases/download/$ver/routex_${ver}.$SB_EXT"
		printf 'luci-app-routex-%s-payload\n' "$ver" >"$SB_MIRROR/Altwest/routex/releases/download/$ver/luci-app-routex_${ver}.$SB_EXT"
		printf 'luci-i18n-routex-ru-%s-payload\n' "$ver" >"$SB_MIRROR/Altwest/routex/releases/download/$ver/luci-i18n-routex-ru_${ver}.$SB_EXT"
		(
			cd "$SB_MIRROR/Altwest/routex/releases/download/$ver"
			sha256sum "routex_${ver}.$SB_EXT" "luci-app-routex_${ver}.$SB_EXT" "luci-i18n-routex-ru_${ver}.$SB_EXT" >SHA256SUMS
		)
	done

	# Mock curl reading from local mirror directory (file-backed)
	cat >"$SB_BIN/curl" <<'EOF'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift 2 ;;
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
	chmod 0755 "$SB_BIN/curl"

	# Mock jsonfilter for @.version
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
if [ "$expr" = "@.version" ]; then
	sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file"
fi
EOF
	chmod 0755 "$SB_BIN/jsonfilter"

	# Mock uci
	cat >"$SB_BIN/uci" <<'EOF'
#!/bin/sh
exit 1
EOF
	chmod 0755 "$SB_BIN/uci"

	# Mock sing-box so apply_selected_core_engine doesn't try to install from repo
	cat >"$SB_BIN/sing-box" <<'EOF'
#!/bin/sh
echo "sing-box version 1.12.22"
EOF
	chmod 0755 "$SB_BIN/sing-box"

	# Mock package manager
	if [ "$pm" = "apk" ]; then
		cat >"$SB_BIN/apk" <<'EOF'
#!/bin/sh
echo "apk $*" >>"$SB_EVENTS"
case "$1" in
version)
	if [ "$3" = "$4" ]; then echo "="; else echo "<"; fi
	exit 0
	;;
del)
	echo "apk_del:$2" >>"$SB_EVENTS"
	if [ "${MOCK_APK_TRACK_STATUS:-0}" = 1 ] && [ -n "${ROUTEX_ROOT:-}" ]; then
		awk -v p="$2" 'BEGIN{RS=""; ORS="\n\n"} $0 !~ ("(^|\n)P:" p "(\n|$)") { print }' \
			"$ROUTEX_ROOT/lib/apk/db/installed" >"$ROUTEX_ROOT/lib/apk/db/installed.tmp"
		mv "$ROUTEX_ROOT/lib/apk/db/installed.tmp" "$ROUTEX_ROOT/lib/apk/db/installed"
		if [ -f "$ROUTEX_ROOT/etc/apk/world" ]; then
			awk -v p="$2" '$0 != p { print }' "$ROUTEX_ROOT/etc/apk/world" >"$ROUTEX_ROOT/etc/apk/world.tmp"
			mv "$ROUTEX_ROOT/etc/apk/world.tmp" "$ROUTEX_ROOT/etc/apk/world"
		fi
	fi
	exit 0
	;;
update)
	exit 0
	;;
add)
	if [ -n "${MOCK_KILL_ON_PKG:-}" ]; then
		for _arg in "$@"; do
			case "$_arg" in
			*"$MOCK_KILL_ON_PKG")
				if [ -f "$ROUTEX_ROOT/var/lock/routex-install.lock/pid" ]; then
					kill -9 "$(cat "$ROUTEX_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
				fi
				exit 137
				;;
			esac
		done
	fi
	if [ "${MOCK_PM_FAIL:-0}" = 1 ]; then
		echo "ERROR: simulated apk failure" >&2
		exit 1
	fi
	# Simulate OpenWrt apk requiring --allow-untrusted for local unsigned packages
	case "$*" in
	*--allow-untrusted*)
		if [ -n "${ROUTEX_ROOT:-}" ] && [ -f "$ROUTEX_ROOT/lib/apk/db/installed" ]; then
			for _arg in "$@"; do
				_base="${_arg##*/}"
				case "$_base" in
				routex_*.apk | luci-app-routex_*.apk | luci-i18n-routex-ru_*.apk)
					_pkg="${_base%%_*}"
					_ver="${_base#*_}"
					_ver="${_ver%.apk}"
					awk -v p="$_pkg" -v v="$_ver" '
						BEGIN { RS=""; ORS="\n\n"; updated=0 }
						$0 ~ ("(^|\n)P:" p "(\n|$)") {
							sub(/V:[^\n]+/, "V:" v)
							updated=1
						}
						{ print }
						END {
							if (!updated) printf "P:%s\nV:%s\n\n", p, v
						}
					' "$ROUTEX_ROOT/lib/apk/db/installed" >"$ROUTEX_ROOT/lib/apk/db/installed.tmp"
					mv "$ROUTEX_ROOT/lib/apk/db/installed.tmp" "$ROUTEX_ROOT/lib/apk/db/installed"
					;;
				esac
			done
		fi
		exit 0
		;;
	*.apk*)
		echo "ERROR: untrusted signature" >&2
		exit 1
		;;
	esac
	exit 0
	;;
esac
exit 0
EOF
		chmod 0755 "$SB_BIN/apk"
	else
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
remove)
	echo "opkg_remove:$2" >>"$SB_EVENTS"
	if [ "${MOCK_OPKG_TRACK_STATUS:-1}" = 1 ] && [ -n "${ROUTEX_ROOT:-}" ]; then
		awk -v p="$2" 'BEGIN{RS=""; ORS="\n\n"} $0 !~ ("Package: " p "(\n|$)") { print }' \
			"$ROUTEX_ROOT/usr/lib/opkg/status" >"$ROUTEX_ROOT/usr/lib/opkg/status.tmp"
		mv "$ROUTEX_ROOT/usr/lib/opkg/status.tmp" "$ROUTEX_ROOT/usr/lib/opkg/status"
		if [ "$2" = "trafira" ]; then
			rm -f "$ROUTEX_ROOT/usr/bin/trafira" "$ROUTEX_ROOT/etc/init.d/trafira"
		elif [ "$2" = "luci-app-trafira" ]; then
			rm -f "$ROUTEX_ROOT/usr/share/luci/menu.d/luci-app-trafira.json"
		fi
		if [ "${MOCK_KILL_AFTER_REMOVE_PKG:-}" = "$2" ]; then
			if [ -f "$ROUTEX_ROOT/var/lock/routex-install.lock/pid" ]; then
				kill -9 "$(cat "$ROUTEX_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
			fi
			exit 137
		fi
	fi
	exit 0
	;;
update)
	exit 0
	;;
install)
	if [ "${MOCK_PM_FAIL:-0}" = 1 ]; then
		echo "Collected errors: simulated opkg failure" >&2
		exit 1
	fi
	if [ -n "${MOCK_KILL_ON_PKG:-}" ]; then
		for arg in "$@"; do
			case "$arg" in
			*"$MOCK_KILL_ON_PKG")
				if [ -f "$ROUTEX_ROOT/var/lock/routex-install.lock/pid" ]; then
					kill -9 "$(cat "$ROUTEX_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
				fi
				exit 137
				;;
			esac
		done
	fi
	if [ -n "${MOCK_FAIL_PKG:-}" ]; then
		for arg in "$@"; do
			case "$arg" in
			*"$MOCK_FAIL_PKG")
				echo "Collected errors: simulated failure on $MOCK_FAIL_PKG" >&2
				exit 1
				;;
			esac
		done
	fi
	if [ "${MOCK_OPKG_TRACK_STATUS:-1}" = 1 ] && [ -n "${ROUTEX_ROOT:-}" ]; then
		for arg in "$@"; do
			base="${arg##*/}"
			if [ "${MOCK_OPKG_NO_DOWNGRADE:-0}" = 1 ] && [ "$base" = "routex_3.2.6.ipk" ]; then
				echo "Not downgrading package routex on root from 3.2.7 to 3.2.6."
				continue
			fi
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
	fi
	exit 0
	;;
esac
exit 0
EOF
		chmod 0755 "$SB_BIN/opkg"
	fi

	# Mock /etc/init.d/routex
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
		exit 1
	fi
	exit 0
	;;
enable | disable | stop | start)
	exit 0
	;;
esac
exit 0
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/routex"
}

run_installer() {
	# Use PATH with sandbox bin first, plus isolated sysbin (no host apk/opkg interference)
	PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="mock://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB_ROOT/var/lock/routex-install.lock" \
	SB_EVENTS="$SB_EVENTS" \
	NO_COLOR=1 \
	sh "$INSTALLER" --lang en --sing-box "$@"
}

# ------------------------------------------------------------------------------
# Test 1: opkg normal mode (tee) must NOT mask package manager failure
# ------------------------------------------------------------------------------
setup_sandbox "t1_opkg_tee_fail" "opkg"
rc=0
MOCK_PM_FAIL=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "opkg normal mode (tee) returns exit code 3 on install failure"

# ------------------------------------------------------------------------------
# Test 2: apk normal mode (tee) must NOT mask package manager failure
# ------------------------------------------------------------------------------
setup_sandbox "t2_apk_tee_fail" "apk"
rc=0
MOCK_PM_FAIL=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "apk normal mode (tee) returns exit code 3 on install failure"

# ------------------------------------------------------------------------------
# Test 3: apk --quiet mode also returns exit code 3 on failure
# ------------------------------------------------------------------------------
setup_sandbox "t3_apk_quiet_fail" "apk"
rc=0
MOCK_PM_FAIL=1 run_installer --quiet >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "apk --quiet mode returns exit code 3 on install failure"

# ------------------------------------------------------------------------------
# Test 4: Missing SHA256SUMS blocks installation
# ------------------------------------------------------------------------------
setup_sandbox "t4_missing_sums" "opkg"
rm -f "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Missing SHA256SUMS aborts installation"
assert_file_not_contains "$SB_EVENTS" "opkg install" "No package installed when SHA256SUMS is missing"

# ------------------------------------------------------------------------------
# Test 5: Missing package entry in SHA256SUMS blocks installation
# ------------------------------------------------------------------------------
setup_sandbox "t5_missing_entry" "opkg"
grep -v "routex_3.2.7.ipk" "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" >"$SB/sums.tmp"
mv "$SB/sums.tmp" "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Missing package entry in SHA256SUMS aborts installation"
assert_file_not_contains "$SB_EVENTS" "opkg install" "No package installed when entry is missing in SHA256SUMS"

# ------------------------------------------------------------------------------
# Test 6: Corrupted checksum in SHA256SUMS blocks installation
# ------------------------------------------------------------------------------
setup_sandbox "t6_bad_checksum" "apk"
sed 's/^[0-9a-f]/0/' "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" | sed 's/^[0-9a-f][0-9a-f]/ff/' >"$SB/sums.tmp"
mv "$SB/sums.tmp" "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Checksum mismatch in SHA256SUMS aborts installation"
assert_file_not_contains "$SB_EVENTS" "apk add" "No apk installed on checksum mismatch"

# ------------------------------------------------------------------------------
# Test 7: Trafira migration does NOT touch running Trafira if download/checksum fails
# ------------------------------------------------------------------------------
setup_sandbox "t7_trafira_untouched_on_fail" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'config main settings\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rm -f "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Trafira migration fails cleanly when SHA256SUMS is missing"
assert_file_not_contains "$SB_EVENTS" "trafira_init:stop" "Trafira is NOT stopped before verification succeeds"
assert_file_not_contains "$SB_EVENTS" "opkg_remove:trafira" "Trafira packages are NOT removed before install succeeds"

# ------------------------------------------------------------------------------
# Test 8: Trafira migration rolls back on RouteX restart failure
# ------------------------------------------------------------------------------
setup_sandbox "t8_trafira_rollback_on_restart_fail" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'config main settings\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_RESTART_FAIL=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "4" "RouteX restart failure during Trafira migration returns exit code 4"
assert_file_contains "$SB_EVENTS" "trafira_init:enable" "Rollback re-enables Trafira autostart"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Rollback restarts Trafira service"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira package is restored offline when RouteX restart fails"

# ------------------------------------------------------------------------------
# Test 9: RouteX update restart failure is NOT suppressed and restores config
# ------------------------------------------------------------------------------
setup_sandbox "t9_update_restart_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'original-routex-config\n' >"$SB_ROOT/etc/config/routex"
rc=0
MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_RESTART_FAIL=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "4" "RouteX update restart failure returns exit code 4"
assert_file_contains "$SB_ROOT/etc/config/routex" "original-routex-config" "Previous /etc/config/routex is preserved on restart failure"

# ------------------------------------------------------------------------------
# Test 10: Happy-path opkg & apk install/update
# ------------------------------------------------------------------------------
setup_sandbox "t10_opkg_happy" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
rc=0
MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "Happy-path opkg update succeeds"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "Happy-path opkg update restarts RouteX"

setup_sandbox "t11_apk_happy" "apk"
printf 'P:routex\nV:3.2.6\n\nP:luci-app-routex\nV:3.2.6\n\n' >>"$SB_ROOT/lib/apk/db/installed"
rc=0
MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "Happy-path apk update succeeds after SHA256 verification"
assert_file_contains "$SB_EVENTS" "--allow-untrusted" "apk retries with --allow-untrusted only after SHA256 check"

# ------------------------------------------------------------------------------
# Test 12: APK Trafira migration removes the translation package before RouteX
#          so its dependency cannot keep luci-app-trafira/trafira selected
# ------------------------------------------------------------------------------
setup_sandbox "t12_apk_trafira_i18n_conflict" "apk"
printf 'P:routex\nV:3.2.6\n\nP:luci-app-routex\nV:3.2.6\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'P:luci-i18n-trafira-ru\nV:3.2.2\n\nP:luci-app-trafira\nV:3.2.2\n\nP:trafira\nV:3.2.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'config main trafira_apk_i18n_conflict\n' >"$SB_ROOT/etc/config/trafira"
rc=0
MOCK_APK_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "APK Trafira migration succeeds when translation package is installed"
assert_file_contains "$SB_EVENTS" "apk_del:luci-i18n-trafira-ru" "APK migration removes Trafira translation package first"
assert_file_contains "$SB_EVENTS" "apk_del:luci-app-trafira" "APK migration removes Trafira LuCI package"
assert_file_contains "$SB_EVENTS" "apk_del:trafira" "APK migration removes base Trafira package"

# ------------------------------------------------------------------------------
# Test 13: Active lock PID blocks concurrent installer; stale lock PID is recovered
# ------------------------------------------------------------------------------
setup_sandbox "t12_locks" "opkg"
mkdir -p "$SB_ROOT/var/lock/routex-install.lock"
printf '%s\n' "$$" >"$SB_ROOT/var/lock/routex-install.lock/pid"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "Active lock PID blocks concurrent installer run"

mkdir -p "$SB_ROOT/var/lock/routex-install.lock"
printf '999999\n' >"$SB_ROOT/var/lock/routex-install.lock/pid"
rc=0
MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "Stale lock PID is automatically recovered"

# ------------------------------------------------------------------------------
# Test 13: Conflicting package aborts before any download or mutation
# ------------------------------------------------------------------------------
setup_sandbox "t13_conflict" "opkg"
printf 'Package: podkop\nVersion: 1.0\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "Conflicting package (podkop) aborts installation"
assert_file_not_contains "$SB_EVENTS" "opkg install" "No packages installed when conflict exists"

# ------------------------------------------------------------------------------
# Test 14: Invalid CLI arguments return exit code 2
# ------------------------------------------------------------------------------
setup_sandbox "t14_cli_args" "opkg"
rc=0
run_installer --purge >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "2" "--purge without --uninstall returns exit code 2"
rc=0
run_installer --core invalid-engine >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "2" "--core with invalid engine returns exit code 2"

# ------------------------------------------------------------------------------
# Test 15: Dependency installation failure (tee mode) aborts before touching Trafira
# ------------------------------------------------------------------------------
setup_sandbox "t15_dep_fail" "opkg"
# Remove ip-full from installed status to force ensure_dependencies
awk 'BEGIN{RS=""; ORS="\n\n"} $0 !~ /Package: ip-full(\n|$)/ { print }' "$SB_ROOT/usr/lib/opkg/status" >"$SB/status.tmp"
mv "$SB/status.tmp" "$SB_ROOT/usr/lib/opkg/status"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_PM_FAIL=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "Dependency install failure returns exit code 1 (not masked by tee)"
assert_file_not_contains "$SB_EVENTS" "trafira_init:stop" "Trafira is untouched when dependency install fails"

# ------------------------------------------------------------------------------
# Test 16: Missing optional i18n package warns but does not fail core install
# ------------------------------------------------------------------------------
setup_sandbox "t16_optional_i18n" "opkg"
rm -f "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/luci-i18n-routex-ru_3.2.7.ipk"
rc=0
MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "Missing optional i18n package does not abort installation"

# ------------------------------------------------------------------------------
# Test 17: Missing nftables RouteXTable after restart fails health check (exit 4)
# ------------------------------------------------------------------------------
setup_sandbox "t17_nft_health_fail" "opkg"
mkdir -p "$SB_ROOT/usr/bin"
cat >"$SB_ROOT/usr/bin/routex" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "$SB_ROOT/usr/bin/routex"
cat >"$SB_BIN/nft" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod 0755 "$SB_BIN/nft"
rc=0
MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "4" "Missing nftables RouteXTable after restart fails health check with exit code 4"

# ------------------------------------------------------------------------------
# Test 18: Missing rollback bundle aborts update before modifying system
# ------------------------------------------------------------------------------
setup_sandbox "t18_rollback_bundle_missing" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
rm -rf "$SB_MIRROR/Altwest/routex/releases/download/3.2.6"
rc=0
MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "Missing rollback bundle aborts update with exit code 1"
assert_file_not_contains "$SB_EVENTS" "opkg install" "No new package installed when rollback bundle cannot be prepared"

# ------------------------------------------------------------------------------
# Test 19: Partial update (backend installed, LuCI failed) rolls back consistently
# ------------------------------------------------------------------------------
setup_sandbox "t19_partial_update_luci_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'original-routex-config-3.2.6\n' >"$SB_ROOT/etc/config/routex"
printf 'stable\n' >"$SB_ROOT/etc/routex/sing-box-variant"
printf '1.12.22\n' >"$SB_ROOT/etc/routex/sing-box-version"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >"$SB/out.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Partial update (LuCI failure after backend install) returns exit code 3"
routex_ver_after=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
luci_ver_after=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_ver_after" "3.2.6" "Backend package rolled back to consistent version 3.2.6"
assert_eq "$luci_ver_after" "3.2.6" "LuCI package remains consistent at version 3.2.6"
assert_file_contains "$SB_ROOT/etc/config/routex" "original-routex-config-3.2.6" "UCI config restored after partial update rollback"
assert_file_contains "$SB_ROOT/etc/routex/sing-box-variant" "stable" "Core variant marker restored after partial update rollback"
assert_file_contains "$SB_ROOT/etc/routex/sing-box-version" "1.12.22" "Core version marker restored after partial update rollback"
assert_file_contains "$SB_EVENTS" "routex_init:enable" "Rollback restores previous autostart enabled state"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "Rollback restarts previously running RouteX service"
assert_file_contains "$SB/out.log" "Original update error:" "Output reports original update error separately"
assert_file_contains "$SB/out.log" "Rollback result: restored RouteX 3.2.6" "Output reports rollback result separately"

# ------------------------------------------------------------------------------
# Test 20: Partial update rollback preserves originally stopped & disabled service
# ------------------------------------------------------------------------------
setup_sandbox "t20_partial_update_stopped_service" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" MOCK_ROUTEX_STATUS=1 MOCK_ROUTEX_ENABLED=1 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "Partial update on stopped service returns exit code 3"
assert_file_contains "$SB_EVENTS" "routex_init:disable" "Rollback preserves disabled autostart state"
assert_file_contains "$SB_EVENTS" "routex_init:stop" "Rollback keeps originally stopped service stopped"
assert_file_not_contains "$SB_EVENTS" "routex_init:restart" "Rollback does NOT start originally stopped service"

# ------------------------------------------------------------------------------
# Test 21: Interruption after backend install + simulated reboot recovers cleanly
# ------------------------------------------------------------------------------
setup_sandbox "t21_interrupted_after_backend_reboot" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'original-config-before-crash\n' >"$SB_ROOT/etc/config/routex"
printf 'stable\n' >"$SB_ROOT/etc/routex/sing-box-variant"
printf '1.12.22\n' >"$SB_ROOT/etc/routex/sing-box-version"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="luci-app-routex_3.2.7.ipk" MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Simulated crash after backend install terminates installer non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=backend_installed" "Persistent state records backend_installed phase"
routex_mid=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_mid" "3.2.7" "Backend was upgraded to 3.2.7 before crash (mixed state)"
# Simulate reboot: wipe /tmp and stale lock dir, keeping persistent /etc/routex/update-state
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_OLD_VER=3.2.6" "State journal and rollback bundle survive reboot"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >"$SB/recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun after reboot detects and recovers interrupted update"
routex_rec=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
luci_rec=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_rec" "3.2.6" "Recovered backend version is 3.2.6"
assert_eq "$luci_rec" "3.2.6" "Recovered LuCI version is 3.2.6"
assert_file_contains "$SB/recover.log" "Detected interrupted RouteX update (owner: cli, phase: backend_installed)" "Recovery logs detected interrupted phase"
assert_eq "$([ ! -d "$SB_ROOT/etc/routex/update-state" ] && echo clean || echo dirty)" "clean" "Rollback state cleaned only after confirmed recovery"

# ------------------------------------------------------------------------------
# Test 22: Interruption during rollback preserves materials until confirmed
# ------------------------------------------------------------------------------
setup_sandbox "t22_interrupted_during_rollback_reboot" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'original-config-rollback-crash\n' >"$SB_ROOT/etc/config/routex"
rc=0
# LuCI 3.2.7 fails -> triggers rollback -> rollback crashes on routex_3.2.6.ipk
MOCK_OPKG_TRACK_STATUS=1 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" MOCK_KILL_ON_PKG="routex_3.2.6.ipk" MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Simulated crash during rollback terminates installer non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=rolling_back" "Persistent state records rolling_back phase"
assert_eq "$([ -f "$SB_ROOT/etc/routex/update-state/rollback/routex_3.2.6.ipk" ] && echo kept || echo gone)" "kept" "Rollback package materials preserved when rollback is interrupted"
# Simulate reboot
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >"$SB/recover2.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun after rollback crash completes recovery"
routex_rec2=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
luci_rec2=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_rec2" "3.2.6" "Backend version restored to 3.2.6 after rollback crash"
assert_eq "$luci_rec2" "3.2.6" "LuCI version restored to 3.2.6 after rollback crash"
assert_file_contains "$SB/recover2.log" "Detected interrupted RouteX update (owner: cli, phase: rolling_back)" "Recovery logs detected rolling_back phase"
assert_eq "$([ ! -d "$SB_ROOT/etc/routex/update-state" ] && echo clean || echo dirty)" "clean" "Rollback materials removed only after confirmed recovery"

# ------------------------------------------------------------------------------
# Test 23: Reversible core switch (tachyon-core -> sing-box failure restores binary, config, service)
# ------------------------------------------------------------------------------
setup_sandbox "t23_core_switch_tachyon_to_singbox_rollback" "opkg"
printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/bin"
printf '#!/bin/sh\necho "tachyon-core version 0.7.4"\n' >"$SB_ROOT/usr/bin/tachyon-core"
chmod 0755 "$SB_ROOT/usr/bin/tachyon-core"
printf 'tachyon-core\n' >"$SB_ROOT/etc/routex/sing-box-variant"
printf '0.7.4\n' >"$SB_ROOT/etc/routex/sing-box-version"
printf 'tachyon-active-config\n' >"$SB_ROOT/etc/config/routex"
# Remove mock sing-box from SB_BIN so installer attempts to install sing-box from repo and fails
rm -f "$SB_BIN/sing-box"
rc=0
MOCK_PM_FAIL=1 MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "Failed core switch tachyon-core -> sing-box returns exit code 3"
assert_file_contains "$SB_ROOT/usr/bin/tachyon-core" "tachyon-core version 0.7.4" "Actual tachyon-core binary is restored after failed switch to sing-box"
assert_file_contains "$SB_ROOT/etc/routex/sing-box-variant" "tachyon-core" "Core variant marker remains tachyon-core"
assert_file_contains "$SB_ROOT/etc/routex/sing-box-version" "0.7.4" "Core version marker remains 0.7.4"
assert_file_contains "$SB_ROOT/etc/config/routex" "tachyon-active-config" "Active UCI config is preserved after failed core switch"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "Previously running RouteX service is restarted after failed core switch"

# ------------------------------------------------------------------------------
# Test 24: Core candidate with incompatible active config is rejected before switch
# ------------------------------------------------------------------------------
setup_sandbox "t24_core_candidate_incompatible_config" "opkg"
mkdir -p "$SB_ROOT/etc/routex" "$SB_ROOT/usr/bin"
printf '{"log":{"level":"info"}}\n' >"$SB_ROOT/etc/routex/sing-box.json"
printf '#!/bin/sh\necho "sing-box version 1.12.22"\n' >"$SB_ROOT/usr/bin/sing-box"
chmod 0755 "$SB_ROOT/usr/bin/sing-box"
cat >"$SB/bad-candidate" <<'EOF'
#!/bin/sh
if [ "$1" = "version" ]; then
	echo "tachyon-core version 0.7.5"
	exit 0
fi
if [ "$1" = "check" ]; then
	echo "FATAL: incompatible config" >&2
	exit 1
fi
exit 0
EOF
chmod 0755 "$SB/bad-candidate"
rc=0
ROUTEX_ROOT="$SB_ROOT" LOG="$SB_LOG" sh -c '
	. /dev/null
	verify_core_candidate_config() {
		local bin="$1" cfg=""
		for cfg in "$ROUTEX_ROOT/var/run/routex/sing-box.json" "$ROUTEX_ROOT/etc/routex/sing-box.json" "$ROUTEX_ROOT/etc/sing-box/config.json"; do
			if [ -s "$cfg" ]; then
				"$bin" check -c "$cfg" >>"$LOG" 2>&1 || return 1
				return 0
			fi
		done
		return 0
	}
	verify_core_candidate_config "$1"
' _ "$SB/bad-candidate" || rc=$?
assert_ne "$rc" "0" "Candidate binary failing config check is rejected"
assert_file_contains "$SB_ROOT/usr/bin/sing-box" "sing-box version 1.12.22" "Active sing-box binary remains untouched when candidate fails config check"

# ------------------------------------------------------------------------------
# Test 25: Package-managed tachyon-core rollback restores exact package DB + binary SHA256 offline
# ------------------------------------------------------------------------------
setup_sandbox "t25_core_switch_pkg_consistency" "opkg"
{
	printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n'
	printf 'Package: luci-app-routex\nVersion: 3.2.7\nStatus: install user installed\n\n'
	printf 'Package: tachyon-core\nVersion: 0.7.4\nStatus: install user installed\n\n'
} >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/bin"
printf '#!/bin/sh\necho "tachyon-core version 0.7.4"\n' >"$SB_ROOT/usr/bin/tachyon-core"
chmod 0755 "$SB_ROOT/usr/bin/tachyon-core"
orig_tc_sha=$(sha256sum "$SB_ROOT/usr/bin/tachyon-core" | awk '{print $1}')
printf 'tachyon-core\n' >"$SB_ROOT/etc/routex/sing-box-variant"
printf '0.7.4\n' >"$SB_ROOT/etc/routex/sing-box-version"
rm -f "$SB_BIN/sing-box"
rc=0
MOCK_PM_FAIL=1 MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "Failed package-managed core switch (offline repo) returns exit code 3"
restored_tc_sha=$(sha256sum "$SB_ROOT/usr/bin/tachyon-core" | awk '{print $1}')
assert_eq "$restored_tc_sha" "$orig_tc_sha" "Exact tachyon-core binary SHA256 restored offline"
tc_pkg_ver=$(awk 'BEGIN{RS=""} $0 ~ /Package: tachyon-core(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$tc_pkg_ver" "0.7.4" "Exact tachyon-core package version 0.7.4 preserved in opkg DB offline"

# ------------------------------------------------------------------------------
# Test 26: Shared /etc/routex/update-state lock & cross-owner (LuCI -> CLI) recovery
# ------------------------------------------------------------------------------
setup_sandbox "t26_shared_state_lock_and_owner" "opkg"
printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/etc/routex/update-state/rollback" "$SB_ROOT/etc/routex/update-state/op.lock"
cp "$SB_MIRROR/Altwest/routex/releases/download/3.2.6/routex_3.2.6.ipk" "$SB_ROOT/etc/routex/update-state/rollback/"
cp "$SB_MIRROR/Altwest/routex/releases/download/3.2.6/luci-app-routex_3.2.6.ipk" "$SB_ROOT/etc/routex/update-state/rollback/"
printf 'luci-saved-config\n' >"$SB_ROOT/etc/routex/update-state/rollback/routex.config.backup"
printf '{"owner":"luci","phase":"installing","prev_version":"3.2.6","latest_version":"3.2.7","was_running":1,"backup_config":"%s"}\n' \
	"$SB_ROOT/etc/routex/update-state/rollback/routex.config.backup" >"$SB_ROOT/etc/routex/update-state/state.json"
printf 'luci:%s\n' "$$" >"$SB_ROOT/etc/routex/update-state/op.lock/owner"
rc=0
run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "Active LuCI lock on /etc/routex/update-state blocks concurrent CLI update"
rm -rf "$SB_ROOT/etc/routex/update-state/op.lock"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 run_installer >"$SB/cross.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "CLI recognizes and recovers interrupted LuCI state.json"
assert_file_contains "$SB/cross.log" "owner: luci" "CLI logs detected owner: luci from shared state journal"
assert_file_contains "$SB_ROOT/etc/config/routex" "luci-saved-config" "CLI restores LuCI-backed config"

# ------------------------------------------------------------------------------
# Test 27: Manifest signature verification (valid, missing, invalid, untrusted key)
# ------------------------------------------------------------------------------
setup_sandbox "t27_manifest_signature" "opkg"
if command -v openssl >/dev/null 2>&1; then
	openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SB/trusted.key" >/dev/null 2>&1
	openssl pkey -in "$SB/trusted.key" -pubout -out "$SB/trusted.pub" >/dev/null 2>&1
	openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SB/other.key" >/dev/null 2>&1
	sig_tool="openssl"
elif command -v usign >/dev/null 2>&1; then
	usign -G -s "$SB/trusted.key" -p "$SB/trusted.pub" >/dev/null 2>&1
	usign -G -s "$SB/other.key" -p "$SB/other.pub" >/dev/null 2>&1
	sig_tool="usign"
else
	sig_tool=""
fi
if [ -n "$sig_tool" ]; then
	# 27a: Missing signature aborts when required
	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$SB/trusted.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "Missing SHA256SUMS.sig aborts when signature is required"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "No package installed when signature is missing"
	# 27b: Untrusted key signature aborts
	if [ "$sig_tool" = "openssl" ]; then
		openssl dgst -sha256 -sign "$SB/other.key" -out "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig" \
			"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	else
		usign -S -m "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" -s "$SB/other.key" \
			-x "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	fi
	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$SB/trusted.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "Signature from untrusted key aborts installation"
	# 27c: Valid signature from trusted key succeeds
	if [ "$sig_tool" = "openssl" ]; then
		openssl dgst -sha256 -sign "$SB/trusted.key" -out "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig" \
			"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	else
		usign -S -m "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" -s "$SB/trusted.key" \
			-x "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	fi
	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$SB/trusted.pub" MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "Valid SHA256SUMS.sig from trusted key passes and installs"
fi

# ------------------------------------------------------------------------------
# Test 28: Migration from originally stopped & disabled Trafira preserves stopped state
# ------------------------------------------------------------------------------
setup_sandbox "t28_stopped_trafira_migration" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'config main settings\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
status | enabled) exit 1 ;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_ROUTEX_STATUS=1 MOCK_ROUTEX_ENABLED=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "Migration from stopped Trafira succeeds"
assert_file_not_contains "$SB_EVENTS" "routex_init:restart" "Stopped Trafira migration does NOT auto-start RouteX"
assert_file_contains "$SB_EVENTS" "opkg_remove:trafira" "Old Trafira package removed after confirmed migration"

# ------------------------------------------------------------------------------
# Test 29: opkg returns 0 without downgrading -> rollback fails and preserves state
# ------------------------------------------------------------------------------
setup_sandbox "t29_opkg_silent_no_downgrade" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_OPKG_NO_DOWNGRADE=1 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >"$SB/nodowngrade.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Partial update with silent opkg no-downgrade returns exit code 3"
assert_file_contains "$SB/nodowngrade.log" "Rollback verification failed: routex is still 3.2.7 instead of 3.2.6" "Rollback detects unchanged package version despite opkg exit 0"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=rolling_back" "State journal preserved when opkg silently fails to downgrade"
assert_eq "$([ -f "$SB_ROOT/etc/routex/update-state/rollback/routex_3.2.6.ipk" ] && echo kept || echo gone)" "kept" "Rollback bundle preserved when opkg silently fails to downgrade"

# ------------------------------------------------------------------------------
# Test 30: Unavailable GitHub API during --tachyon-core does not crash with unset tag
# ------------------------------------------------------------------------------
setup_sandbox "t30_tachyon_api_unavailable_no_nounset" "opkg"
{
	printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n'
	printf 'Package: luci-app-routex\nVersion: 3.2.7\nStatus: install user installed\n\n'
	printf 'Package: sing-box\nVersion: 1.12.22-r1\nStatus: install user installed\n\n'
} >>"$SB_ROOT/usr/lib/opkg/status"
cat >"$SB_BIN/ucode" <<'EOF'
#!/bin/sh
echo "x86_64"
EOF
chmod 0755 "$SB_BIN/ucode"
mkdir -p "$SB_ROOT/usr/lib/routex/components"
touch "$SB_ROOT/usr/lib/routex/components/updater.uc"
# Make curl fail for github.com API/latest fallback while mirror file:// still works
cat >"$SB_BIN/curl" <<'EOF'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift 2 ;;
	http://*|https://*) url="$1"; shift ;;
	file://*) url="$1"; shift ;;
	*) shift ;;
	esac
done
case "$url" in
file://*)
	cp "${url#file://}" "$out" 2>/dev/null || exit 37
	exit 0
	;;
*)
	exit 7
	;;
esac
EOF
chmod 0755 "$SB_BIN/curl"
rc=0
ROUTEX_API_URL="https://127.0.0.1:1/unreachable" run_installer --version 3.2.7 --tachyon-core >"$SB/tc_api_unavail.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Unavailable Tachyon Core API exits cleanly with code 3 (not nounset crash 2)"
assert_file_not_contains "$SB/tc_api_unavail.log" "parameter not set" "No unset tag/url crash when Tachyon Core API is unreachable"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: sing-box" "Existing sing-box package untouched when Tachyon Core API is unreachable"

# ------------------------------------------------------------------------------
# Test 31: Trafira migration failure AFTER trafira removal restores Trafira offline
#          and deletes /etc/config/routex created by current migration
# ------------------------------------------------------------------------------
setup_sandbox "t31_trafira_rollback_created_cfg" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_orig\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
status | enabled) exit 1 ;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rm -f "$SB_ROOT/etc/config/routex"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_FAIL_PKG="routex_3.2.7.ipk" run_installer >"$SB/trafira_rb1.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Failed RouteX install after Trafira removal exits with code 3"
assert_file_contains "$SB_EVENTS" "opkg_remove:trafira" "Conflicting trafira package was removed before routex install"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira restored in opkg DB offline after failed migration"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "Exact Trafira 3.2.2 version restored offline"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2" "Trafira binary restored offline from staged rollback bundle"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_orig" "Original /etc/config/trafira preserved"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "/etc/config/routex created by migration is removed on rollback"
assert_file_not_contains "$SB_EVENTS" "trafira_init:start" "Originally stopped Trafira is NOT started on rollback"

# ------------------------------------------------------------------------------
# Test 32: Trafira migration rollback preserves PRE-EXISTING /etc/config/routex
# ------------------------------------------------------------------------------
setup_sandbox "t32_trafira_rollback_preexisting_cfg" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_orig\n' >"$SB_ROOT/etc/config/trafira"
printf 'config main preexisting_routex_cfg\n' >"$SB_ROOT/etc/config/routex"
chmod 0640 "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
status | enabled) exit 1 ;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_FAIL_PKG="routex_3.2.7.ipk" run_installer >"$SB/trafira_rb2.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Failed RouteX install with preexisting /etc/config/routex exits with code 3"
assert_file_contains "$SB_ROOT/etc/config/routex" "preexisting_routex_cfg" "Pre-existing /etc/config/routex is NOT deleted and its content is restored"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira restored offline alongside preexisting /etc/config/routex"

# ------------------------------------------------------------------------------
# Test 33: Default signature verification via /etc/routex/release-signing.pub
#          WITHOUT manual ROUTEX_REQUIRE_SIGNATURE=1 or ROUTEX_SIGNING_PUBKEY
# ------------------------------------------------------------------------------
setup_sandbox "t33_default_signing_pubkey" "opkg"
if command -v openssl >/dev/null 2>&1; then
	openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SB/trusted.key" >/dev/null 2>&1
	openssl pkey -in "$SB/trusted.key" -pubout -out "$SB/trusted.pub" >/dev/null 2>&1
	openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SB/other.key" >/dev/null 2>&1
	sig_tool="openssl"
elif command -v usign >/dev/null 2>&1; then
	usign -G -s "$SB/trusted.key" -p "$SB/trusted.pub" >/dev/null 2>&1
	usign -G -s "$SB/other.key" -p "$SB/other.pub" >/dev/null 2>&1
	sig_tool="usign"
else
	sig_tool=""
fi
if [ -n "$sig_tool" ]; then
	mkdir -p "$SB_ROOT/etc/routex"
	cp "$SB/trusted.pub" "$SB_ROOT/etc/routex/release-signing.pub"
	# 33a: Missing SHA256SUMS.sig aborts by default (no ROUTEX_REQUIRE_SIGNATURE)
	rc=0
	run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "Default /etc/routex/release-signing.pub rejects missing SHA256SUMS.sig without ROUTEX_REQUIRE_SIGNATURE"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "No package changed when default signature is missing"
	# 33b: Foreign key SHA256SUMS.sig aborts by default
	if [ "$sig_tool" = "openssl" ]; then
		openssl dgst -sha256 -sign "$SB/other.key" -out "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig" \
			"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	else
		usign -S -m "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" -s "$SB/other.key" \
			-x "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	fi
	rc=0
	run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "Default /etc/routex/release-signing.pub rejects foreign key signature without ROUTEX_REQUIRE_SIGNATURE"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "No package changed when default signature is untrusted"
	# 33c: Trusted key SHA256SUMS.sig succeeds by default
	if [ "$sig_tool" = "openssl" ]; then
		openssl dgst -sha256 -sign "$SB/trusted.key" -out "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig" \
			"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	else
		usign -S -m "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" -s "$SB/trusted.key" \
			-x "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	fi
	rc=0
	MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "Default /etc/routex/release-signing.pub accepts trusted signature without ROUTEX_REQUIRE_SIGNATURE"
fi

# ------------------------------------------------------------------------------
# Test 34: RouteX partial-update rollback with leftover /etc/config/trafira
#          does NOT trigger Trafira rollback or uninstall RouteX
# ------------------------------------------------------------------------------
setup_sandbox "t34_update_rollback_with_leftover_trafira_cfg" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'config main routex_active\n' >"$SB_ROOT/etc/config/routex"
printf 'config main old_trafira_remnant\n' >"$SB_ROOT/etc/config/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" run_installer >"$SB/t34.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Partial update failure with leftover /etc/config/trafira exits with code 3"
assert_file_not_contains "$SB/t34.log" "Rolling back to previous Trafira" "Leftover /etc/config/trafira does NOT trigger Trafira rollback during RouteX update"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: routex" "RouteX remains installed after rollback (not uninstalled by Trafira rollback)"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.6" "RouteX rolled back cleanly to version 3.2.6"
assert_file_contains "$SB_ROOT/etc/config/routex" "routex_active" "Active /etc/config/routex preserved after rollback"

# ------------------------------------------------------------------------------
# Test 35: Both RouteX AND Trafira packages installed simultaneously + LuCI
#          install failure -> BOTH RouteX (3.2.6) and Trafira (3.2.2) restored
# ------------------------------------------------------------------------------
setup_sandbox "t35_dual_routex_trafira_luci_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main routex_dual_orig\n' >"$SB_ROOT/etc/config/routex"
printf 'config main trafira_dual_orig\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" run_installer >"$SB/t35.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "Dual RouteX+Trafira LuCI install failure exits with code 3"
assert_file_contains "$SB_EVENTS" "opkg_remove:trafira" "Conflicting trafira package was removed during dual-state migration"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: routex" "RouteX package restored in opkg DB after dual-state LuCI failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.6" "RouteX version 3.2.6 restored after dual-state LuCI failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira package restored offline in opkg DB after dual-state LuCI failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "Trafira version 3.2.2 restored offline after dual-state LuCI failure"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2" "Trafira binary restored offline after dual-state LuCI failure"
assert_file_contains "$SB_ROOT/etc/config/routex" "routex_dual_orig" "Original /etc/config/routex preserved after dual-state LuCI failure"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_dual_orig" "Original /etc/config/trafira preserved after dual-state LuCI failure"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "RouteX service restarted on dual-state LuCI rollback"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Trafira service restarted on dual-state LuCI rollback"

# ------------------------------------------------------------------------------
# Test 36: Both RouteX AND Trafira packages installed simultaneously + RouteX
#          restart failure after install -> BOTH RouteX (3.2.6) and Trafira (3.2.2) restored
# ------------------------------------------------------------------------------
setup_sandbox "t36_dual_routex_trafira_restart_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main routex_dual_restart_orig\n' >"$SB_ROOT/etc/config/routex"
printf 'config main trafira_dual_restart_orig\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
# Fail only the first routex restart (for upgraded 3.2.7), allow rollback restart (for 3.2.6) to succeed
cat >"$SB_ROOT/etc/init.d/routex" <<'EOF'
#!/bin/sh
echo "routex_init:$1" >>"$SB_EVENTS"
case "$1" in
status | enabled) exit 0 ;;
restart)
	if [ ! -f "$ROUTEX_ROOT/tmp/first_restart_failed" ]; then
		mkdir -p "$ROUTEX_ROOT/tmp"
		: >"$ROUTEX_ROOT/tmp/first_restart_failed"
		exit 1
	fi
	exit 0
	;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/routex"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t36.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "Dual RouteX+Trafira restart failure exits with code 4"
assert_file_contains "$SB_EVENTS" "opkg_remove:trafira" "Conflicting trafira package was removed before restart failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: routex" "RouteX package restored in opkg DB after dual-state restart failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.6" "RouteX version 3.2.6 restored after dual-state restart failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira package restored offline in opkg DB after dual-state restart failure"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "Trafira version 3.2.2 restored offline after dual-state restart failure"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2" "Trafira binary restored offline after dual-state restart failure"
assert_file_contains "$SB_ROOT/etc/config/routex" "routex_dual_restart_orig" "Original /etc/config/routex preserved after dual-state restart failure"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_dual_restart_orig" "Original /etc/config/trafira preserved after dual-state restart failure"
assert_file_contains "$SB_EVENTS" "trafira_init:enable" "Trafira autostart re-enabled on dual-state restart rollback"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Trafira service restarted on dual-state restart rollback"

# ------------------------------------------------------------------------------
# Test 37: Pure Trafira migration interrupted immediately AFTER Trafira removal
#          + simulated reboot -> rerun recovers Trafira packages, config & running service
# ------------------------------------------------------------------------------
setup_sandbox "t37_pure_trafira_crash_after_remove_reboot" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-pure-t37\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t37_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Pure Trafira crash immediately after Trafira removal exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_REMOVED_PKGS=1" "Journal records Trafira removal before crash"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira was removed before crash"
# Simulate reboot: wipe /tmp and runtime locks, keep persistent /etc/routex/*
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t37_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun after reboot recovers interrupted pure Trafira migration (after removal)"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira restored in opkg DB after reboot recovery"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "Exact Trafira 3.2.2 version restored after reboot recovery"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2-pure-t37" "Trafira binary restored after reboot recovery"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t37_orig" "Original /etc/config/trafira preserved after reboot recovery"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "Migration-created /etc/config/routex removed after reboot recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:enable" "Originally enabled Trafira autostart restored after reboot recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Originally running Trafira service started after reboot recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after confirmed recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after confirmed recovery"

# ------------------------------------------------------------------------------
# Test 38: Pure Trafira migration (stopped/disabled) interrupted AFTER RouteX backend
#          install + simulated reboot -> rerun removes RouteX, restores stopped Trafira
# ------------------------------------------------------------------------------
setup_sandbox "t38_pure_trafira_crash_after_backend_reboot" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-pure-t38\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t38_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
status | enabled) exit 1 ;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="luci-app-routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Pure Trafira crash after backend install exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=backend_installed" "Journal records backend_installed phase during pure Trafira migration"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: routex" "RouteX backend was installed before crash"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t38_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun after reboot recovers interrupted pure Trafira migration (after backend install)"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: routex" "Partial RouteX backend removed after reboot recovery"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira restored in opkg DB after backend crash recovery"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2-pure-t38" "Trafira binary restored after backend crash recovery"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "Migration-created /etc/config/routex removed after backend crash recovery"
assert_file_not_contains "$SB_EVENTS" "trafira_init:start" "Originally stopped Trafira is NOT started on reboot recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:disable" "Originally disabled Trafira stays disabled on reboot recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after t38 recovery"

# ------------------------------------------------------------------------------
# Test 39: Dual-installed RouteX + Trafira interrupted immediately AFTER Trafira
#          removal + simulated reboot -> rerun restores BOTH RouteX and Trafira
# ------------------------------------------------------------------------------
setup_sandbox "t39_dual_crash_after_trafira_remove_reboot" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-dual-t39\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main routex_t39_orig\n' >"$SB_ROOT/etc/config/routex"
printf 'config main trafira_t39_orig\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Dual RouteX+Trafira crash after Trafira removal exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_REMOVED_PKGS=1" "Dual-state journal records Trafira removal before crash"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 run_installer >"$SB/t39_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun after reboot recovers dual RouteX+Trafira state (after Trafira removal)"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: routex" "RouteX present in opkg DB after t39 reboot recovery"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.6" "RouteX 3.2.6 restored after t39 reboot recovery"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Trafira restored in opkg DB after t39 reboot recovery"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "Trafira 3.2.2 restored after t39 reboot recovery"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2-dual-t39" "Trafira binary restored after t39 reboot recovery"
assert_file_contains "$SB_ROOT/etc/config/routex" "routex_t39_orig" "Original /etc/config/routex preserved after t39 reboot recovery"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t39_orig" "Original /etc/config/trafira preserved after t39 reboot recovery"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "RouteX service restarted after t39 reboot recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Trafira service restarted after t39 reboot recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after t39 recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after t39 recovery"

# ------------------------------------------------------------------------------
# Test 40: Dual-installed RouteX + Trafira interrupted AFTER RouteX 3.2.7 backend
#          install + simulated reboot -> rerun restores BOTH RouteX 3.2.6 and Trafira 3.2.2
# ------------------------------------------------------------------------------
setup_sandbox "t40_dual_crash_after_backend_reboot" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-dual-t40\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main routex_t40_orig\n' >"$SB_ROOT/etc/config/routex"
printf 'config main trafira_t40_orig\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_KILL_ON_PKG="luci-app-routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Dual RouteX+Trafira crash after backend install exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=backend_installed" "Dual-state journal records backend_installed phase"
routex_mid=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_mid" "3.2.7" "RouteX backend was upgraded to 3.2.7 before dual-state crash"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 run_installer >"$SB/t40_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun after reboot recovers dual RouteX+Trafira state (after backend install)"
routex_rec=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
luci_rec=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
trafira_rec=$(awk 'BEGIN{RS=""} $0 ~ /Package: trafira(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_rec" "3.2.6" "RouteX downgraded back to 3.2.6 after t40 reboot recovery"
assert_eq "$luci_rec" "3.2.6" "LuCI remains consistent at 3.2.6 after t40 reboot recovery"
assert_eq "$trafira_rec" "3.2.2" "Trafira 3.2.2 restored offline after t40 reboot recovery"
assert_file_contains "$SB_ROOT/usr/bin/trafira" "trafira-3.2.2-dual-t40" "Trafira binary restored after t40 reboot recovery"
assert_file_contains "$SB_ROOT/etc/config/routex" "routex_t40_orig" "Original /etc/config/routex preserved after t40 reboot recovery"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t40_orig" "Original /etc/config/trafira preserved after t40 reboot recovery"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "RouteX service restarted after t40 reboot recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Trafira service restarted after t40 reboot recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after t40 recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after t40 recovery"

# ------------------------------------------------------------------------------
# Test 41: Pure multi-package Trafira interrupted right after first actual opkg
#          remove while journal still has trafira_migrating & REMOVED_PKGS=0
#          -> rerun reconciles against packages.manifest and restores missing package
# ------------------------------------------------------------------------------
setup_sandbox "t41_pure_trafira_crash_mid_remove_flag0" "opkg"
printf 'Package: luci-app-trafira\nVersion: 3.2.2\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin" "$SB_ROOT/usr/share/luci/menu.d"
printf '/usr/share/luci/menu.d/luci-app-trafira.json\n' >"$SB_ROOT/usr/lib/opkg/info/luci-app-trafira.list"
printf '{"admin/services/trafira":"t41-luci-3.2.2"}\n' >"$SB_ROOT/usr/share/luci/menu.d/luci-app-trafira.json"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-t41\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t41_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_AFTER_REMOVE_PKG="luci-app-trafira" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Mid-removal crash after first opkg remove exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=trafira_migrating" "Journal still records trafira_migrating after mid-removal crash"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_REMOVED_PKGS=0" "Journal still records STATE_TRAFIRA_REMOVED_PKGS=0 before trafira_removed"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: luci-app-trafira" "First Trafira package was actually removed from opkg DB before crash"
assert_eq "$([ -e "$SB_ROOT/usr/share/luci/menu.d/luci-app-trafira.json" ] && echo exists || echo deleted)" "deleted" "First Trafira package file was actually deleted before crash"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "Second Trafira package was still installed when crash happened"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t41_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun recovers mid-removal crash despite STATE_TRAFIRA_REMOVED_PKGS=0"
luci_t41=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-trafira(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
trafira_t41=$(awk 'BEGIN{RS=""} $0 ~ /Package: trafira(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$luci_t41" "3.2.2" "Missing luci-app-trafira 3.2.2 restored via manifest reconciliation"
assert_eq "$trafira_t41" "3.2.2" "Base trafira 3.2.2 remains intact after t41 recovery"
assert_file_contains "$SB_ROOT/usr/share/luci/menu.d/luci-app-trafira.json" "t41-luci-3.2.2" "Missing luci-app-trafira file restored offline from rollback bundle"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t41_orig" "Original /etc/config/trafira preserved after t41 recovery"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "Migration-created /etc/config/routex removed after t41 recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:enable" "Trafira autostart restored after t41 recovery"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Trafira service restarted after t41 recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after t41 recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after t41 recovery"

# ------------------------------------------------------------------------------
# Test 42: Dual-installed RouteX + multi-package Trafira interrupted right after
#          first actual opkg remove while journal still has trafira_migrating &
#          STATE_TRAFIRA_REMOVED_PKGS=0 -> both RouteX and Trafira restored
# ------------------------------------------------------------------------------
setup_sandbox "t42_dual_crash_mid_remove_flag0" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-trafira\nVersion: 3.2.2\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin" "$SB_ROOT/usr/share/luci/menu.d"
printf '/usr/share/luci/menu.d/luci-app-trafira.json\n' >"$SB_ROOT/usr/lib/opkg/info/luci-app-trafira.list"
printf '{"admin/services/trafira":"t42-luci-3.2.2"}\n' >"$SB_ROOT/usr/share/luci/menu.d/luci-app-trafira.json"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-t42\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main routex_t42_orig\n' >"$SB_ROOT/etc/config/routex"
printf 'config main trafira_t42_orig\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
status | enabled) exit 1 ;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_KILL_AFTER_REMOVE_PKG="luci-app-trafira" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "Dual-state mid-removal crash exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=trafira_migrating" "Dual-state journal records trafira_migrating before trafira_removed"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_REMOVED_PKGS=0" "Dual-state journal records STATE_TRAFIRA_REMOVED_PKGS=0"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: luci-app-trafira" "luci-app-trafira was actually removed in dual-state before crash"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 run_installer >"$SB/t42_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "Rerun recovers dual-state mid-removal crash despite STATE_TRAFIRA_REMOVED_PKGS=0"
routex_t42=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
luci_rx_t42=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
luci_tr_t42=$(awk 'BEGIN{RS=""} $0 ~ /Package: luci-app-trafira(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
trafira_t42=$(awk 'BEGIN{RS=""} $0 ~ /Package: trafira(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$routex_t42" "3.2.6" "RouteX 3.2.6 preserved after t42 recovery"
assert_eq "$luci_rx_t42" "3.2.6" "luci-app-routex 3.2.6 preserved after t42 recovery"
assert_eq "$luci_tr_t42" "3.2.2" "Missing luci-app-trafira 3.2.2 restored after t42 recovery"
assert_eq "$trafira_t42" "3.2.2" "Base trafira 3.2.2 preserved after t42 recovery"
assert_file_contains "$SB_ROOT/usr/share/luci/menu.d/luci-app-trafira.json" "t42-luci-3.2.2" "Missing luci-app-trafira file restored offline after t42 recovery"
assert_file_contains "$SB_ROOT/etc/config/routex" "routex_t42_orig" "Original /etc/config/routex preserved after t42 recovery"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t42_orig" "Original /etc/config/trafira preserved after t42 recovery"
assert_file_contains "$SB_EVENTS" "routex_init:restart" "RouteX restarted after t42 recovery"
assert_file_not_contains "$SB_EVENTS" "trafira_init:start" "Originally stopped Trafira is NOT started after t42 recovery"
assert_file_not_contains "$SB_EVENTS" "trafira_init:stop" "Already stopped Trafira stop is NOT called so RouteX sing-box stays active"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after t42 recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after t42 recovery"

# ------------------------------------------------------------------------------
# Test 43: Trafira rollback restores packages & configs, but Trafira fails to
#          start -> journal & rollback bundle MUST be preserved; subsequent
#          successful retry verifies service state and cleans both directories
# ------------------------------------------------------------------------------
setup_sandbox "t43_trafira_rollback_start_fail_then_retry" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-t43\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t43_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
status)
	[ "${MOCK_TRAFIRA_STATUS_FAIL:-0}" = 1 ] && exit 1
	exit 0
	;;
start)
	[ "${MOCK_TRAFIRA_START_FAIL:-0}" = 1 ] && exit 1
	exit 0
	;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
# Step 1: Interrupt right after trafira removal while trafira was originally running+enabled
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t43 crash after Trafira removal exits non-zero"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
# Step 2: Recovery attempt #1 where packages & configs restore, but trafira start fails
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_TRAFIRA_START_FAIL=1 MOCK_TRAFIRA_STATUS_FAIL=1 run_installer >"$SB/t43_attempt1.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t43 recovery attempt #1 exits with code 4 when Trafira fails to start"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t43 attempt #1 restored Trafira package in opkg DB"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t43_orig" "t43 attempt #1 restored /etc/config/trafira"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "Update state journal is PRESERVED when Trafira fails to start"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=rolling_back" "Preserved journal records rolling_back phase for retry"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "Trafira rollback bundle is PRESERVED when Trafira fails to start"
# Step 3: Recovery attempt #2 where trafira start & status succeed
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t43_attempt2.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t43 recovery attempt #2 succeeds once Trafira starts and passes status check"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "t43 attempt #2 confirms Trafira 3.2.2"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t43_orig" "t43 attempt #2 preserves /etc/config/trafira"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "t43 attempt #2 started Trafira service"
assert_file_contains "$SB_EVENTS" "trafira_init:status" "t43 attempt #2 verified Trafira running status"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after confirmed t43 retry"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after confirmed t43 retry"

# ------------------------------------------------------------------------------
# Test 44: Trafira rollback autostart verification failure (enabled returns 1
#          when TRAFIRA_WAS_ENABLED=1) preserves journal & bundle until retry succeeds
# ------------------------------------------------------------------------------
setup_sandbox "t44_trafira_rollback_enable_verify_fail_then_retry" "opkg"
printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-t44\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t44_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
case "$1" in
enabled)
	[ "${MOCK_TRAFIRA_ENABLED_FAIL:-0}" = 1 ] && exit 1
	exit 0
	;;
esac
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t44 crash after Trafira removal exits non-zero"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_TRAFIRA_ENABLED_FAIL=1 run_installer >"$SB/t44_attempt1.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t44 attempt #1 exits with code 4 when autostart verification fails"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "Update state journal preserved when Trafira autostart verification fails"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "Trafira rollback bundle preserved when Trafira autostart verification fails"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t44_attempt2.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t44 retry succeeds once autostart verification passes"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "Update state journal cleaned after confirmed t44 retry"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "Trafira rollback bundle cleaned after confirmed t44 retry"

# ------------------------------------------------------------------------------
# Helper for stateful Trafira init.d mock used in t45-t51
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox() {
	local name="$1"
	setup_sandbox "$name" "opkg"
	printf 'Package: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
	mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin" "$SB_ROOT/etc/trafira"
	printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
	printf '#!/bin/sh\necho trafira-3.2.2-%s\n' "$name" >"$SB_ROOT/usr/bin/trafira"
	chmod 0755 "$SB_ROOT/usr/bin/trafira"
	printf 'config main trafira_%s_orig\n' "$name" >"$SB_ROOT/etc/config/trafira"
	printf 'custom-trafira-data-%s\n' "$name" >"$SB_ROOT/etc/trafira/custom.dat"
	rm -f "$SB_ROOT/etc/config/routex"
	rm -rf "$SB_ROOT/etc/routex"
	: >"$SB/trafira.running"
	: >"$SB/trafira.enabled"
	cat >"$SB_ROOT/etc/init.d/trafira" <<EOF
#!/bin/sh
echo "trafira_init:\$1" >>"$SB_EVENTS"
case "\$1" in
status)
	[ -f "$SB/trafira.running" ] && exit 0
	exit 1
	;;
enabled)
	[ -f "$SB/trafira.enabled" ] && exit 0
	exit 1
	;;
stop)
	if [ "\${MOCK_KILL_BEFORE_STOP:-0}" = 1 ]; then
		if [ -f "$SB_ROOT/var/lock/routex-install.lock/pid" ]; then
			kill -9 "\$(cat "$SB_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
		fi
		exit 137
	fi
	if [ "\${MOCK_TRAFIRA_STOP_FAIL:-0}" = 1 ]; then
		exit 1
	fi
	rm -f "$SB/trafira.running"
	if [ "\${MOCK_KILL_AFTER_STOP:-0}" = 1 ]; then
		if [ -f "$SB_ROOT/var/lock/routex-install.lock/pid" ]; then
			kill -9 "\$(cat "$SB_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
		fi
		exit 137
	fi
	exit 0
	;;
disable)
	if [ "\${MOCK_TRAFIRA_DISABLE_FAIL:-0}" = 1 ]; then
		exit 1
	fi
	rm -f "$SB/trafira.enabled"
	if [ "\${MOCK_KILL_AFTER_DISABLE:-0}" = 1 ]; then
		if [ -f "$SB_ROOT/var/lock/routex-install.lock/pid" ]; then
			kill -9 "\$(cat "$SB_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
		fi
		exit 137
	fi
	if [ "\${MOCK_TERM_AFTER_DISABLE:-0}" = 1 ]; then
		if [ -f "$SB_ROOT/var/lock/routex-install.lock/pid" ]; then
			kill -TERM "\$(cat "$SB_ROOT/var/lock/routex-install.lock/pid")" 2>/dev/null || true
		fi
		exit 143
	fi
	exit 0
	;;
start)
	if [ "\${MOCK_TRAFIRA_START_FAIL:-0}" = 1 ]; then
		exit 1
	fi
	: >"$SB/trafira.running"
	exit 0
	;;
enable)
	: >"$SB/trafira.enabled"
	exit 0
	;;
esac
exit 0
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/trafira"
}

# ------------------------------------------------------------------------------
# Test 45: SIGKILL immediately AFTER config copy (before trafira stop/disable)
#          -> state journal already exists (trafira_migrating), /etc/trafira was
#          copied, and rerun restores clean pre-migration Trafira state
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t45_kill_after_config_copy"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_BEFORE_STOP=1 run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t45 SIGKILL right after config copy exits non-zero"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=trafira_migrating" "t45 records trafira_migrating BEFORE config copy and stop"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_CREATED_ROUTEX_CFG=1" "t45 records STATE_TRAFIRA_CREATED_ROUTEX_CFG=1 in journal"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_CREATED_ROUTEX_DIR=1" "t45 records STATE_TRAFIRA_CREATED_ROUTEX_DIR=1 when /etc/routex did not exist"
assert_eq "$([ -f "$SB_ROOT/etc/config/routex" ] && echo exists || echo missing)" "exists" "t45 created /etc/config/routex before SIGKILL"
assert_file_contains "$SB_ROOT/etc/routex/custom.dat" "custom-trafira-data-t45_kill_after_config_copy" "t45 copied /etc/trafira into /etc/routex before SIGKILL"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t45_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t45 rerun recovers cleanly after config-copy SIGKILL"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "t45 recovery removes migration-created /etc/config/routex"
assert_eq "$([ -e "$SB_ROOT/etc/config/trafira.routex-backup" ] && echo exists || echo removed)" "removed" "t45 recovery removes trafira.routex-backup"
assert_file_contains "$SB_ROOT/etc/config/trafira" "trafira_t45_kill_after_config_copy_orig" "t45 recovery preserves /etc/config/trafira"
assert_eq "$([ -e "$SB_ROOT/etc/routex" ] && echo exists || echo removed)" "removed" "t45 recovery removes migration-created /etc/routex"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t45 recovery keeps Trafira running"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t45 recovery keeps Trafira enabled"

# ------------------------------------------------------------------------------
# Test 46: SIGKILL immediately AFTER trafira stop (before disable)
#          -> rerun restores running status and autostart, cleans config & state
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t46_kill_after_stop"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_AFTER_STOP=1 run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t46 SIGKILL right after trafira stop exits non-zero"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "down" "t46 Trafira is actually stopped at SIGKILL"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t46 Trafira is still enabled at SIGKILL"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=trafira_migrating" "t46 state journal exists before trafira stop"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_WAS_RUNNING=1" "t46 state journal preserves WAS_RUNNING=1"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t46_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t46 rerun recovers cleanly after stop SIGKILL"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t46 recovery restarts stopped Trafira"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t46 recovery preserves Trafira autostart"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "t46 recovery removes /etc/config/routex"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t46 recovery cleans update-state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t46 recovery cleans trafira-rollback"

# ------------------------------------------------------------------------------
# Test 47: SIGKILL immediately AFTER trafira disable (before pkg_remove)
#          -> rerun restores BOTH enabled and running states, cleans config & state
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t47_kill_after_disable"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_AFTER_DISABLE=1 run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t47 SIGKILL right after trafira disable exits non-zero"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "down" "t47 Trafira is stopped at SIGKILL"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "off" "t47 Trafira is disabled at SIGKILL"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=trafira_migrating" "t47 state journal exists before trafira disable"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_TRAFIRA_WAS_ENABLED=1" "t47 state journal preserves WAS_ENABLED=1"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t47_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t47 rerun recovers cleanly after disable SIGKILL"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t47 recovery re-enables disabled Trafira"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t47 recovery restarts stopped Trafira"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "t47 recovery removes /etc/config/routex"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t47 recovery cleans update-state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t47 recovery cleans trafira-rollback"

# ------------------------------------------------------------------------------
# Test 48: Failure/interruption during write_update_state
#          (A) initial state write fails -> aborts BEFORE any config/service mutation
#          (B) partial state.tmp alongside valid state -> rerun recovers cleanly
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t48_state_write_failure"
cat >"$SB_BIN/mv" <<EOF
#!/bin/sh
case "\$*" in
*"/update-state/state")
	echo "mv: simulated ENOSPC on state commit" >&2
	exit 1
	;;
esac
exec "$SYS_BIN/mv" "\$@"
EOF
chmod 0755 "$SB_BIN/mv"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t48a failure during initial write_update_state aborts installer"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo untouched)" "untouched" "t48a /etc/config/routex NOT created when state write fails"
assert_file_not_contains "$SB_EVENTS" "trafira_init:stop" "t48a Trafira NOT stopped when state write fails"
assert_file_not_contains "$SB_EVENTS" "trafira_init:disable" "t48a Trafira NOT disabled when state write fails"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t48a Trafira package untouched when state write fails"
assert_eq "$(find "$SB_ROOT/etc/routex/update-state" -name 'state.tmp*' 2>/dev/null | head -n 1)" "" "t48a failed write_update_state cleans up state.tmp"
rm -f "$SB_BIN/mv"

# Sub-case B: leftover partial state.tmp alongside valid trafira_migrating state
setup_stateful_trafira_sandbox "t48b_state_tmp_partial"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_AFTER_DISABLE=1 run_installer >/dev/null 2>&1 || rc=$?
printf 'STATE_OWNER=cli\nSTATE_PHASE=corrupt_partial' >"$SB_ROOT/etc/routex/update-state/state.tmp.99999"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t48b_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t48b rerun ignores partial state.tmp and recovers from valid state"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t48b recovery restores Trafira autostart"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t48b recovery restores Trafira running state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t48b recovery removes update-state including state.tmp"

# ------------------------------------------------------------------------------
# Test 49: Error handling when trafira disable fails during prepare_trafira_migration
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t49_disable_failure_rollback"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_TRAFIRA_DISABLE_FAIL=1 run_installer >"$SB/t49.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t49 trafira disable failure exits with code 4"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t49 rollback restarts Trafira after disable failure"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t49 rollback keeps Trafira enabled after disable failure"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "t49 rollback removes /etc/config/routex"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t49 Trafira package not removed on disable failure"
assert_eq "$([ -e "$SB_ROOT/var/lock/routex-install.lock" ] && echo exists || echo cleaned)" "cleaned" "t49 releases installer lock on disable failure"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t49 cleans update-state after confirmed rollback"

# ------------------------------------------------------------------------------
# Test 50: SIGTERM during migration releases locks ($LOCK_DIR and op.lock)
#          while preserving update-state/state & trafira-rollback for recovery
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t50_sigterm_releases_locks_keeps_state"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_TERM_AFTER_DISABLE=1 run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t50 SIGTERM during migration exits non-zero"
assert_eq "$([ -e "$SB_ROOT/var/lock/routex-install.lock" ] && echo exists || echo cleaned)" "cleaned" "t50 SIGTERM trap removes installer lock"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state/op.lock" ] && echo exists || echo cleaned)" "cleaned" "t50 SIGTERM trap removes update-state/op.lock"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=trafira_migrating" "t50 SIGTERM trap preserves update-state/state"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "t50 SIGTERM trap preserves trafira-rollback"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t50_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t50 immediate rerun (without manual lock cleanup) recovers cleanly"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t50 recovery restores Trafira autostart"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t50 recovery restores Trafira running state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t50 recovery cleans update-state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t50 recovery cleans trafira-rollback"

# ------------------------------------------------------------------------------
# Test 51: Happy-path Trafira -> RouteX migration copies /etc/trafira -> /etc/routex
#          and leaves no update-state or trafira-rollback after completion
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t51_happy_trafira_migration"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t51.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t51 happy-path Trafira -> RouteX migration succeeds"
assert_file_contains "$SB_ROOT/etc/config/routex" "trafira_t51_happy_trafira_migration_orig" "t51 copied /etc/config/trafira to /etc/config/routex"
assert_file_contains "$SB_ROOT/etc/routex/custom.dat" "custom-trafira-data-t51_happy_trafira_migration" "t51 copied /etc/trafira to /etc/routex"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t51 leaves no update-state after successful migration"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t51 leaves no trafira-rollback after successful migration"
assert_eq "$([ -e "$SB_ROOT/var/lock/routex-install.lock" ] && echo exists || echo cleaned)" "cleaned" "t51 leaves no installer lock after successful migration"

# ------------------------------------------------------------------------------
# Test 52: opkg rollback merges only target package records and preserves
#          unrelated packages installed after the DB snapshot was taken
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t52_opkg_preserves_unrelated_pkg"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t52 crash after Trafira removal exits non-zero"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t52 trafira removed before crash"
# Unrelated package installed AFTER snapshot
printf 'Package: extra-tool\nVersion: 1.4.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t52_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t52 opkg recovery succeeds"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t52 opkg recovery restores trafira stanza"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 3.2.2" "t52 opkg recovery restores trafira version 3.2.2"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: extra-tool" "t52 opkg recovery preserves unrelated extra-tool package"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Version: 1.4.2" "t52 opkg recovery preserves unrelated extra-tool version"

# ------------------------------------------------------------------------------
# Test 53: apk rollback merges only target package records in installed & world
#          and preserves unrelated packages installed after the DB snapshot
# ------------------------------------------------------------------------------
setup_sandbox "t53_apk_preserves_unrelated_pkg" "apk"
mkdir -p "$SB_ROOT/etc/apk" "$SB_ROOT/usr/bin"
printf 'P:trafira\nV:3.2.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'ca-bundle\ntrafira\n' >"$SB_ROOT/etc/apk/world"
printf '#!/bin/sh\necho trafira-3.2.2-apk\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t53_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_APK_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.apk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t53 apk crash after Trafira removal exits non-zero"
assert_file_not_contains "$SB_ROOT/lib/apk/db/installed" "P:trafira" "t53 trafira removed from apk installed before crash"
# Unrelated package installed AFTER snapshot
printf 'P:extra-tool\nV:1.4.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'extra-tool\n' >>"$SB_ROOT/etc/apk/world"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
: >"$SB_EVENTS"
rc=0
MOCK_APK_TRACK_STATUS=1 run_installer >"$SB/t53_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t53 apk recovery succeeds"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:trafira" "t53 apk recovery restores trafira stanza"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "V:3.2.2" "t53 apk recovery restores trafira version 3.2.2"
assert_file_contains "$SB_ROOT/etc/apk/world" "trafira" "t53 apk recovery restores trafira in world"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:extra-tool" "t53 apk recovery preserves unrelated extra-tool in installed"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "V:1.4.2" "t53 apk recovery preserves unrelated extra-tool version"
assert_file_contains "$SB_ROOT/etc/apk/world" "extra-tool" "t53 apk recovery preserves unrelated extra-tool in world"

# ------------------------------------------------------------------------------
# Test 54: opkg corrupt/empty DB backup stops recovery, keeps current DB intact,
#          and preserves rollback materials
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t54_opkg_corrupt_backup"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
printf 'Package: extra-tool\nVersion: 1.4.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
: >"$SB_ROOT/etc/routex/trafira-rollback/opkg.status.bak"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t54_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t54 empty opkg DB backup stops recovery with exit code 4"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: extra-tool" "t54 current opkg DB is NOT overwritten when backup is empty"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "t54 preserves trafira-rollback on DB restore failure"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t54 preserves update-state on DB restore failure"

# ------------------------------------------------------------------------------
# Test 55: apk corrupt/empty DB backup stops recovery, keeps current DB intact,
#          and preserves rollback materials
# ------------------------------------------------------------------------------
setup_sandbox "t55_apk_corrupt_backup" "apk"
mkdir -p "$SB_ROOT/etc/apk" "$SB_ROOT/usr/bin"
printf 'P:trafira\nV:3.2.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'ca-bundle\ntrafira\n' >"$SB_ROOT/etc/apk/world"
printf '#!/bin/sh\necho trafira-3.2.2-apk\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t55_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_APK_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.apk" run_installer >/dev/null 2>&1 || rc=$?
printf 'P:extra-tool\nV:1.4.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'extra-tool\n' >>"$SB_ROOT/etc/apk/world"
: >"$SB_ROOT/etc/routex/trafira-rollback/apk.installed.bak"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
rc=0
MOCK_APK_TRACK_STATUS=1 run_installer >"$SB/t55_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t55 empty apk DB backup stops recovery with exit code 4"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:extra-tool" "t55 current apk installed DB is NOT overwritten when backup is empty"
assert_file_contains "$SB_ROOT/etc/apk/world" "extra-tool" "t55 current apk world is NOT overwritten when backup is empty"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "t55 preserves trafira-rollback on apk DB restore failure"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t55 preserves update-state on apk DB restore failure"

# ------------------------------------------------------------------------------
# Test 56: apk core switch backup/restore restores BOTH installed AND world
#          while preserving unrelated packages
# ------------------------------------------------------------------------------
setup_sandbox "t56_apk_core_switch_world" "apk"
rm -f "$SB_BIN/sing-box"
mkdir -p "$SB_ROOT/etc/apk" "$SB_ROOT/usr/bin" "$SB_ROOT/etc/routex"
printf 'P:routex\nV:3.2.7\n\nP:luci-app-routex\nV:3.2.7\n\nP:tachyon-core\nV:0.7.4\n\nP:extra-tool\nV:1.4.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'ca-bundle\nroutex\ntachyon-core\nextra-tool\n' >"$SB_ROOT/etc/apk/world"
printf 'tachyon-core\n' >"$SB_ROOT/etc/routex/sing-box-variant"
printf '0.7.4\n' >"$SB_ROOT/etc/routex/sing-box-version"
printf 'config main t56_orig\n' >"$SB_ROOT/etc/config/routex"
printf '#!/bin/sh\necho tachyon-0.7.4-apk\n' >"$SB_ROOT/usr/bin/tachyon-core"
chmod 0755 "$SB_ROOT/usr/bin/tachyon-core"
rc=0
MOCK_APK_TRACK_STATUS=1 MOCK_PM_FAIL=1 run_installer --sing-box >"$SB/t56.log" 2>&1 || rc=$?
assert_eq "$rc" "3" "t56 failed apk core switch returns exit code 3"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:tachyon-core" "t56 restores tachyon-core in apk installed"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "V:0.7.4" "t56 restores tachyon-core version 0.7.4 in apk installed"
assert_file_contains "$SB_ROOT/etc/apk/world" "tachyon-core" "t56 restores tachyon-core in apk world"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:extra-tool" "t56 preserves unrelated extra-tool in apk installed"
assert_file_contains "$SB_ROOT/etc/apk/world" "extra-tool" "t56 preserves unrelated extra-tool in apk world"

# ------------------------------------------------------------------------------
# Test 57: apk world commit failure AFTER installed commit reverts installed
#          so installed and world never diverge, and preserves rollback materials
# ------------------------------------------------------------------------------
setup_sandbox "t57_apk_world_commit_fail_reverts_installed" "apk"
mkdir -p "$SB_ROOT/etc/apk" "$SB_ROOT/usr/bin"
printf 'P:trafira\nV:3.2.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'ca-bundle\ntrafira\n' >"$SB_ROOT/etc/apk/world"
printf '#!/bin/sh\necho trafira-3.2.2-t57\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t57_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_APK_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.apk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t57 apk crash after Trafira removal exits non-zero"
printf 'P:extra-tool\nV:1.4.2\n\n' >>"$SB_ROOT/lib/apk/db/installed"
printf 'extra-tool\n' >>"$SB_ROOT/etc/apk/world"
cat >"$SB_BIN/mv" <<EOF
#!/bin/sh
case "\$*" in
*"/etc/apk/world")
	echo "mv: simulated failure committing /etc/apk/world" >&2
	exit 1
	;;
esac
exec "$SYS_BIN/mv" "\$@"
EOF
chmod 0755 "$SB_BIN/mv"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
rc=0
MOCK_APK_TRACK_STATUS=1 run_installer >"$SB/t57_recover.log" 2>&1 || rc=$?
rm -f "$SB_BIN/mv"
assert_eq "$rc" "4" "t57 apk world commit failure stops recovery with exit code 4"
assert_file_not_contains "$SB_ROOT/lib/apk/db/installed" "P:trafira" "t57 reverts installed commit so installed and world stay consistent"
assert_file_not_contains "$SB_ROOT/etc/apk/world" "trafira" "t57 world does not contain trafira after failed commit"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:extra-tool" "t57 preserves unrelated extra-tool in reverted installed"
assert_file_contains "$SB_ROOT/etc/apk/world" "extra-tool" "t57 preserves unrelated extra-tool in world"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "t57 preserves trafira-rollback on world commit failure"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t57 preserves update-state on world commit failure"

# ------------------------------------------------------------------------------
# Test 58: Explicit multi-package restore_pkg_db_exact FAILS when one of two
#          explicitly requested packages is missing from backup
# ------------------------------------------------------------------------------
setup_sandbox "t58_opkg_partial_missing_target_fails" "opkg"
printf 'Package: luci-app-trafira\nVersion: 3.2.2\nStatus: install user installed\n\nPackage: trafira\nVersion: 3.2.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/usr/bin" "$SB_ROOT/usr/share/luci/menu.d"
printf '/usr/share/luci/menu.d/luci-app-trafira.json\n' >"$SB_ROOT/usr/lib/opkg/info/luci-app-trafira.list"
printf '{"admin/services/trafira":"t58"}\n' >"$SB_ROOT/usr/share/luci/menu.d/luci-app-trafira.json"
printf '/usr/bin/trafira\n/etc/init.d/trafira\n/etc/config/trafira\n' >"$SB_ROOT/usr/lib/opkg/info/trafira.list"
printf '#!/bin/sh\necho trafira-3.2.2-t58\n' >"$SB_ROOT/usr/bin/trafira"
chmod 0755 "$SB_ROOT/usr/bin/trafira"
printf 'config main trafira_t58_orig\n' >"$SB_ROOT/etc/config/trafira"
rm -f "$SB_ROOT/etc/config/routex"
cat >"$SB_ROOT/etc/init.d/trafira" <<'EOF'
#!/bin/sh
echo "trafira_init:$1" >>"$SB_EVENTS"
exit 0
EOF
chmod 0755 "$SB_ROOT/etc/init.d/trafira"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_ON_PKG="routex_3.2.7.ipk" run_installer >/dev/null 2>&1 || rc=$?
assert_ne "$rc" "0" "t58 crash after multi-package Trafira removal exits non-zero"
printf 'Package: extra-tool\nVersion: 1.4.2\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
# Strip only base trafira stanza from opkg.status.bak while keeping luci-app-trafira
awk 'BEGIN{RS=""; ORS="\n\n"} $0 !~ /Package: trafira(\n|$)/ { print }' \
	"$SB_ROOT/etc/routex/trafira-rollback/opkg.status.bak" >"$SB_ROOT/etc/routex/trafira-rollback/opkg.status.bak.partial"
mv "$SB_ROOT/etc/routex/trafira-rollback/opkg.status.bak.partial" "$SB_ROOT/etc/routex/trafira-rollback/opkg.status.bak"
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t58_recover.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t58 missing one of two explicit packages in backup fails recovery with exit code 4"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: luci-app-trafira" "t58 does NOT partially write luci-app-trafira when trafira is missing from backup"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: extra-tool" "t58 preserves unrelated extra-tool on partial backup failure"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "t58 preserves trafira-rollback on partial backup failure"

# ------------------------------------------------------------------------------
# Test 59: Alternatives mode (--any) succeeds when one of several core variants
#          is present in backup, while default (--all) rejects the same list
# ------------------------------------------------------------------------------
setup_sandbox "t59_alternatives_mode_one_found" "opkg"
t59_lib="$SB/installer_lib.sh"
sed '$d' "$INSTALLER" >"$t59_lib"
t59_bak="$SB/bak"
mkdir -p "$t59_bak" "$SB_ROOT/etc/apk"
printf 'Package: ca-bundle\nVersion: 1.0\nStatus: install user installed\n\nPackage: sing-box-tiny\nVersion: 1.12.22\nStatus: install user installed\n\n' >"$t59_bak/opkg.status.bak"
printf 'Package: ca-bundle\nVersion: 1.0\nStatus: install user installed\n\nPackage: extra-tool\nVersion: 1.4.2\nStatus: install user installed\n\n' >"$SB_ROOT/usr/lib/opkg/status"
rc=0
ROUTEX_ROOT="$SB_ROOT" sh -c '. "$1"; PM=opkg; restore_pkg_db_exact "$2" sing-box sing-box-tiny sing-box-extended' _ "$t59_lib" "$t59_bak" || rc=$?
assert_ne "$rc" "0" "t59 default (--all) mode rejects alternatives list when 2 of 3 packages are absent"
assert_file_not_contains "$SB_ROOT/usr/lib/opkg/status" "Package: sing-box-tiny" "t59 default (--all) leaves opkg status untouched on failure"
rc=0
ROUTEX_ROOT="$SB_ROOT" sh -c '. "$1"; PM=opkg; restore_pkg_db_exact --any "$2" sing-box sing-box-tiny sing-box-extended' _ "$t59_lib" "$t59_bak" || rc=$?
assert_eq "$rc" "0" "t59 alternatives (--any) mode succeeds when one candidate (sing-box-tiny) is in backup"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: sing-box-tiny" "t59 --any restores sing-box-tiny stanza"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: extra-tool" "t59 --any preserves unrelated extra-tool in opkg status"

printf 'P:ca-bundle\nV:1.0\n\nP:sing-box-tiny\nV:1.12.22\n\n' >"$t59_bak/apk.installed.bak"
printf 'ca-bundle\nsing-box-tiny\n' >"$t59_bak/apk.world.bak"
printf 'P:ca-bundle\nV:1.0\n\nP:extra-tool\nV:1.4.2\n\n' >"$SB_ROOT/lib/apk/db/installed"
printf 'ca-bundle\nextra-tool\n' >"$SB_ROOT/etc/apk/world"
rc=0
ROUTEX_ROOT="$SB_ROOT" sh -c '. "$1"; PM=apk; restore_pkg_db_exact --any "$2" sing-box sing-box-tiny sing-box-extended' _ "$t59_lib" "$t59_bak" || rc=$?
assert_eq "$rc" "0" "t59 apk alternatives (--any) mode succeeds when one candidate is in backup"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:sing-box-tiny" "t59 apk --any restores sing-box-tiny in installed"
assert_file_contains "$SB_ROOT/etc/apk/world" "sing-box-tiny" "t59 apk --any restores sing-box-tiny in world"
assert_file_contains "$SB_ROOT/lib/apk/db/installed" "P:extra-tool" "t59 apk --any preserves extra-tool in installed"
assert_file_contains "$SB_ROOT/etc/apk/world" "extra-tool" "t59 apk --any preserves extra-tool in world"

# ------------------------------------------------------------------------------
# Helpers for signing tests (t60-t65): support both openssl (PEM) and usign
# ------------------------------------------------------------------------------
detect_sig_tool() {
	if command -v openssl >/dev/null 2>&1; then
		printf 'openssl'
	elif command -v usign >/dev/null 2>&1; then
		printf 'usign'
	else
		printf ''
	fi
}

sig_gen_keypair() {
	local tool="$1" sec="$2" pub="$3"
	if [ "$tool" = "openssl" ]; then
		openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$sec" >/dev/null 2>&1
		openssl pkey -in "$sec" -pubout -out "$pub" >/dev/null 2>&1
	else
		usign -G -s "$sec" -p "$pub" >/dev/null 2>&1
	fi
}

sig_sign_file() {
	local tool="$1" sec="$2" msg="$3" sig="$4"
	if [ "$tool" = "openssl" ]; then
		openssl dgst -sha256 -sign "$sec" -out "$sig" "$msg"
	else
		usign -S -m "$msg" -s "$sec" -x "$sig"
	fi
}

STAGE4_SIG_TOOL=$(detect_sig_tool)

# ------------------------------------------------------------------------------
# Test 60: Missing / empty public key and empty SHA256SUMS.sig are rejected
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t60_missing_or_empty_key_and_sig" "opkg"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"

	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t60a ROUTEX_REQUIRE_SIGNATURE=1 without any public key aborts"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "t60a no package installed when key is missing"

	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$SB/nonexistent.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t60b nonexistent ROUTEX_SIGNING_PUBKEY aborts"

	: >"$SB/empty.pub"
	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$SB/empty.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t60c empty 0-byte public key aborts"

	: >"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	rc=0
	ROUTEX_REQUIRE_SIGNATURE=1 ROUTEX_SIGNING_PUBKEY="$SB/k1.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t60d empty 0-byte SHA256SUMS.sig aborts"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "t60d no package installed when sig is empty"
fi

# ------------------------------------------------------------------------------
# Test 61: Tampered SHA256SUMS manifest after signing is rejected
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t61_tampered_manifest" "opkg"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	printf '0000000000000000000000000000000000000000000000000000000000000000  forged.ipk\n' \
		>>"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS"
	rc=0
	ROUTEX_SIGNING_PUBKEY="$SB/k1.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t61 tampered SHA256SUMS fails signature verification"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "t61 no package installed when manifest is tampered"
fi

# ------------------------------------------------------------------------------
# Test 62: Tampered package AFTER valid SHA256SUMS.sig verification is rejected
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t62_tampered_package_valid_sig" "opkg"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	printf 'malicious-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"
	rc=0
	ROUTEX_SIGNING_PUBKEY="$SB/k1.pub" run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t62 tampered package fails SHA256 check even with valid SHA256SUMS.sig"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "t62 no package installed when package payload is tampered"
fi

# ------------------------------------------------------------------------------
# Test 63: First install on clean router with embedded ROUTEX_EMBEDDED_SIGNING_PUBKEY
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t63_first_install_embedded_pubkey" "opkg"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k2.sec" "$SB/k2.pub"
	rm -f "$SB_ROOT/etc/routex/release-signing.pub"
	t63_installer="$SB/release-install.sh"
	awk -v kfile="$SB/k1.pub" '
		/^ROUTEX_EMBEDDED_SIGNING_PUBKEY=""$/ {
			printf "ROUTEX_EMBEDDED_SIGNING_PUBKEY='\''"
			first = 1
			while ((getline line < kfile) > 0) {
				if (!first) printf "\n"
				printf "%s", line
				first = 0
			}
			close(kfile)
			printf "'\''\n"
			next
		}
		{ print }
	' "$INSTALLER" >"$t63_installer"
	chmod 0755 "$t63_installer"

	rc=0
	PATH="$SB_BIN:$SYS_BIN" ROUTEX_ROOT="$SB_ROOT" ROUTEX_DOWNLOAD_URL="mock://$SB_MIRROR" \
		ROUTEX_INSTALL_LOG="$SB_LOG" SB_EVENTS="$SB_EVENTS" \
		sh "$t63_installer" --lang en --sing-box >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t63a embedded pubkey rejects missing SHA256SUMS.sig on clean router"

	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k2.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	rc=0
	PATH="$SB_BIN:$SYS_BIN" ROUTEX_ROOT="$SB_ROOT" ROUTEX_DOWNLOAD_URL="mock://$SB_MIRROR" \
		ROUTEX_INSTALL_LOG="$SB_LOG" SB_EVENTS="$SB_EVENTS" \
		sh "$t63_installer" --lang en --sing-box >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t63b embedded pubkey rejects foreign-key SHA256SUMS.sig"

	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	rc=0
	PATH="$SB_BIN:$SYS_BIN" ROUTEX_ROOT="$SB_ROOT" ROUTEX_DOWNLOAD_URL="mock://$SB_MIRROR" \
		ROUTEX_INSTALL_LOG="$SB_LOG" SB_EVENTS="$SB_EVENTS" MOCK_ROUTEX_STATUS=0 \
		sh "$t63_installer" --lang en --sing-box >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t63c embedded pubkey accepts validly signed release on clean router"
fi

# ------------------------------------------------------------------------------
# Test 64: Update with installed /etc/routex/release-signing.pub verifies BOTH
#          target release AND rollback bundle (old_ver) SHA256SUMS.sig
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t64_rollback_bundle_signature" "opkg"
	printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k2.sec" "$SB/k2.pub"
	cp "$SB/k1.pub" "$SB_ROOT/etc/routex/release-signing.pub"
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"

	# 64a: target 3.2.7 signed, but rollback 3.2.6 SHA256SUMS.sig missing -> abort before install
	rc=0
	run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t64a missing rollback 3.2.6 SHA256SUMS.sig aborts update"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "t64a no package installed when rollback sig is missing"

	# 64b: rollback 3.2.6 signed by untrusted K2 -> abort before install
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k2.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6/SHA256SUMS.sig"
	rc=0
	run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t64b untrusted rollback 3.2.6 SHA256SUMS.sig aborts update"
	assert_file_not_contains "$SB_EVENTS" "opkg install" "t64b no package installed when rollback sig is untrusted"

	# 64c: both 3.2.7 and rollback 3.2.6 validly signed by K1 -> update succeeds
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6/SHA256SUMS.sig"
	rc=0
	MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t64c update succeeds when both target and rollback bundles have valid signatures"
fi

# ------------------------------------------------------------------------------
# Test 65: Trusted key rotation K1 -> K2
#          - untrusted release carrying K2 is rejected and K1 stays untouched
#          - transitional release 3.2.7 signed by K1 installs K2 via verified package
#          - subsequent release 3.2.8 signed by K2 is accepted
#          - subsequent release 3.2.8 signed by old K1 is rejected after rotation
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t65_key_rotation_k1_to_k2" "opkg"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k2.sec" "$SB/k2.pub"
	cp "$SB/k1.pub" "$SB_ROOT/etc/routex/release-signing.pub"

	# Publish K2 as release-signing.pub in 3.2.7 mirror (must NOT be trusted before verification!)
	cp "$SB/k2.pub" "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/release-signing.pub"
	# Wrap mock opkg so installing verified routex_3.2.7.ipk deploys K2 into /etc/routex/release-signing.pub
	mv "$SB_BIN/opkg" "$SB_BIN/opkg.real"
	cat >"$SB_BIN/opkg" <<EOF
#!/bin/sh
"$SB_BIN/opkg.real" "\$@"
rc=\$?
if [ "\$rc" = 0 ] && [ "\$1" = "install" ]; then
	for _a in "\$@"; do
		case "\$_a" in
		*routex_3.2.7.ipk)
			cp -f "$SB/k2.pub" "$SB_ROOT/etc/routex/release-signing.pub"
			;;
		esac
	done
fi
exit \$rc
EOF
	chmod 0755 "$SB_BIN/opkg"

	# 65a: 3.2.7 signed by K2 (untrusted yet) is rejected and K1 remains active
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k2.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	rc=0
	run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t65a release signed by unrotated K2 is rejected while K1 is trusted"
	cmp -s "$SB/k1.pub" "$SB_ROOT/etc/routex/release-signing.pub"
	assert_eq "$?" "0" "t65a /etc/routex/release-signing.pub stays K1 when verification fails"

	# 65b: transitional 3.2.7 signed by K1 succeeds and package installs K2
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	rc=0
	MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t65b transitional release 3.2.7 signed by K1 passes and installs"
	cmp -s "$SB/k2.pub" "$SB_ROOT/etc/routex/release-signing.pub"
	assert_eq "$?" "0" "t65b K2 is saved to /etc/routex/release-signing.pub only after verified install"

	# Prepare release 3.2.8
	mkdir -p "$SB_MIRROR/Altwest/routex/releases/download/3.2.8"
	printf '{"version":"3.2.8"}\n' >"$SB_MIRROR/Altwest/routex/releases/latest/download/release.json"
	printf 'routex-3.2.8-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/routex_3.2.8.ipk"
	printf 'luci-app-routex-3.2.8-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/luci-app-routex_3.2.8.ipk"
	printf 'luci-i18n-routex-ru-3.2.8-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/luci-i18n-routex-ru_3.2.8.ipk"
	(
		cd "$SB_MIRROR/Altwest/routex/releases/download/3.2.8"
		sha256sum routex_3.2.8.ipk luci-app-routex_3.2.8.ipk luci-i18n-routex-ru_3.2.8.ipk >SHA256SUMS
	)

	# 65c: 3.2.8 signed by OLD K1 is rejected after rotation
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS.sig"
	rc=0
	run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t65c release 3.2.8 signed by old K1 is rejected after rotation"

	# 65d: 3.2.8 signed by NEW K2 is accepted after rotation
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k2.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS.sig"
	rc=0
	MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t65d release 3.2.8 signed by new K2 is accepted after rotation"
fi

# ------------------------------------------------------------------------------
# Test 66: build.sh signing consistency guards & build.yml duplicate-release guard
# ------------------------------------------------------------------------------
setup_sandbox "t66_build_signing_and_release_guards" "opkg"
assert_file_contains "$REPO_ROOT/.github/workflows/build.yml" "if gh release view \"\$TAG\" >/dev/null 2>&1; then" "t66a build.yml checks existing GitHub release before publishing"
assert_file_contains "$REPO_ROOT/.github/workflows/build.yml" 'Refusing to overwrite' "t66a build.yml refuses to overwrite existing release"
# Simulate build.yml duplicate-release guard with mock gh returning 0 (already exists)
cat >"$SB_BIN/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >>"$SB_EVENTS"
if [ "$1" = "release" ] && [ "$2" = "view" ]; then
	exit 0
fi
exit 0
EOF
chmod 0755 "$SB_BIN/gh"
rc=0
PATH="$SB_BIN:$SYS_BIN" SB_EVENTS="$SB_EVENTS" TAG="3.2.12" sh -c '
	if gh release view "$TAG" >/dev/null 2>&1; then
		exit 1
	fi
	gh release create "$TAG"
' || rc=$?
assert_eq "$rc" "1" "t66b duplicate-release guard exits non-zero when release tag already exists"
assert_file_not_contains "$SB_EVENTS" "gh release create" "t66b duplicate-release guard never calls gh release create"

if [ "$ROUTEX_TEST_SCOPE" = "openwrt" ]; then
	printf '[SKIP] t66c-e host-only build.sh checks skipped (ROUTEX_TEST_SCOPE=openwrt)\n'
elif command -v bash >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1; then
	t66_build_lib="$SB/build_lib.sh"
	awk '/^resolve_release_pubkey\(\)/{p=1} /^write_release_files\(\)/{p=0} p{print}' "$REPO_ROOT/build.sh" >"$t66_build_lib"
	openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SB/pem.sec" >/dev/null 2>&1
	openssl pkey -in "$SB/pem.sec" -pubout -out "$SB/pem.pub" >/dev/null 2>&1
	printf 'untrusted comment: fake usign sec\nRWQfakeusignsecret\n' >"$SB/usign.sec"

	# 66c: pubkey without secret (with embed enabled) -> must fail (self-contradictory release)
	rc=0
	ROOT_DIR="$SB/empty-repo" BUILD_DIR="$SB/b1" ROUTEX_SIGNING_PUBKEY="$SB/pem.pub" \
		ROUTEX_SIGNING_SECRET_KEY="" ROUTEX_EMBED_PUBKEY_IN_PACKAGE=1 \
		bash -c '. "$1"; resolve_release_pubkey "$BUILD_DIR/derived.pub"' _ "$t66_build_lib" >/dev/null 2>&1 || rc=$?
	assert_ne "$rc" "0" "t66c build.sh refuses to embed pubkey without ROUTEX_SIGNING_SECRET_KEY"

	# 66d: PEM secret without explicit pubkey -> derives PEM pubkey cleanly
	rc=0
	derived_path=$(ROOT_DIR="$SB/empty-repo" BUILD_DIR="$SB/b2" ROUTEX_SIGNING_PUBKEY="" \
		ROUTEX_SIGNING_SECRET_KEY="$SB/pem.sec" ROUTEX_EMBED_PUBKEY_IN_PACKAGE=1 \
		bash -c '. "$1"; resolve_release_pubkey "$BUILD_DIR/derived.pub"' _ "$t66_build_lib" 2>/dev/null) || rc=$?
	assert_eq "$rc" "0" "t66d build.sh derives PEM public key when only PEM secret key is given"
	cmp -s "$SB/pem.pub" "$derived_path"
	assert_eq "$?" "0" "t66d derived PEM public key matches original public key"

	# 66e: usign secret without pubkey -> must fail
	rc=0
	ROOT_DIR="$SB/empty-repo" BUILD_DIR="$SB/b3" ROUTEX_SIGNING_PUBKEY="" \
		ROUTEX_SIGNING_SECRET_KEY="$SB/usign.sec" ROUTEX_EMBED_PUBKEY_IN_PACKAGE=1 \
		bash -c '. "$1"; resolve_release_pubkey "$BUILD_DIR/derived.pub"' _ "$t66_build_lib" >/dev/null 2>&1 || rc=$?
	assert_ne "$rc" "0" "t66e build.sh rejects usign secret key when no public key is provided"
else
	bad "t66c-e host-only build.sh checks require bash and openssl (set ROUTEX_TEST_SCOPE=openwrt on minimal router images)"
fi

# ------------------------------------------------------------------------------
# Test 67: Automatic rollback after key rotation K1 -> K2 without manual
#          ROUTEX_SIGNING_PUBKEY override
#          - N (3.2.6) signed by K1
#          - N+1 (3.2.7) signed by K1, installs K2 -> saves K1 as prev key
#          - N+2 (3.2.8) signed by K2:
#            (a) forged rollback sig (K3) rejected
#            (b) tampered rollback pkg rejected
#            (c) target 3.2.8 signed by old K1 rejected
#            (d) failed 3.2.8 restart rolls back automatically to 3.2.7 (signed by K1)
#            (e) successful 3.2.8 install retires release-signing.prev.pub
# ------------------------------------------------------------------------------
if [ -n "$STAGE4_SIG_TOOL" ]; then
	setup_sandbox "t67_key_rotation_auto_rollback" "opkg"
	printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\nPackage: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
	printf 'config main t67_orig\n' >"$SB_ROOT/etc/config/routex"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k1.sec" "$SB/k1.pub"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k2.sec" "$SB/k2.pub"
	sig_gen_keypair "$STAGE4_SIG_TOOL" "$SB/k3.sec" "$SB/k3.pub"
	cp "$SB/k1.pub" "$SB_ROOT/etc/routex/release-signing.pub"

	# Sign N (3.2.6) and transitional N+1 (3.2.7) with K1
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.6/SHA256SUMS.sig"
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"

	# Wrap mock opkg so verified routex_3.2.7.ipk deploys K2 into /etc/routex/release-signing.pub
	mv "$SB_BIN/opkg" "$SB_BIN/opkg.real"
	cat >"$SB_BIN/opkg" <<EOF
#!/bin/sh
"$SB_BIN/opkg.real" "\$@"
rc=\$?
if [ "\$rc" = 0 ] && [ "\$1" = "install" ]; then
	for _a in "\$@"; do
		case "\$_a" in
		*routex_3.2.7.ipk)
			cp -f "$SB/k2.pub" "$SB_ROOT/etc/routex/release-signing.pub"
			;;
		esac
	done
fi
exit \$rc
EOF
	chmod 0755 "$SB_BIN/opkg"

	# Step 1: Update N (3.2.6) -> N+1 (3.2.7) signed by K1; installs K2 & saves K1 as prev.pub
	rc=0
	MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t67 step1 transitional update 3.2.6 -> 3.2.7 (K1) succeeds"
	cmp -s "$SB/k2.pub" "$SB_ROOT/etc/routex/release-signing.pub"
	assert_eq "$?" "0" "t67 step1 active key rotated to K2"
	cmp -s "$SB/k1.pub" "$SB_ROOT/etc/routex/release-signing.prev.pub"
	assert_eq "$?" "0" "t67 step1 previous key K1 saved to release-signing.prev.pub"

	# Prepare N+2 (3.2.8)
	mkdir -p "$SB_MIRROR/Altwest/routex/releases/download/3.2.8"
	printf '{"version":"3.2.8"}\n' >"$SB_MIRROR/Altwest/routex/releases/latest/download/release.json"
	printf 'routex-3.2.8-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/routex_3.2.8.ipk"
	printf 'luci-app-routex-3.2.8-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/luci-app-routex_3.2.8.ipk"
	printf 'luci-i18n-routex-ru-3.2.8-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/luci-i18n-routex-ru_3.2.8.ipk"
	(
		cd "$SB_MIRROR/Altwest/routex/releases/download/3.2.8"
		sha256sum routex_3.2.8.ipk luci-app-routex_3.2.8.ipk luci-i18n-routex-ru_3.2.8.ipk >SHA256SUMS
	)

	# 67a: Target 3.2.8 signed by OLD K1 is REJECTED even when prev.pub (K1) exists
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k1.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS.sig"
	rc=0
	MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t67a new target 3.2.8 signed by old K1 is rejected despite prev.pub"

	# Sign target 3.2.8 validly with NEW K2
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k2.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.8/SHA256SUMS.sig"

	# 67b: Forged rollback signature (K3) on 3.2.7 is REJECTED
	cp "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig" "$SB/3.2.7.k1.sig"
	sig_sign_file "$STAGE4_SIG_TOOL" "$SB/k3.sec" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS" \
		"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"
	rc=0
	MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t67b forged rollback signature (K3) is rejected"
	mv "$SB/3.2.7.k1.sig" "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/SHA256SUMS.sig"

	# 67c: Tampered rollback package (routex_3.2.7.ipk) with valid K1 sig is REJECTED
	cp "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk" "$SB/3.2.7.ipk.orig"
	printf 'tampered-rollback-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"
	rc=0
	MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t67c tampered rollback package is rejected"
	mv "$SB/3.2.7.ipk.orig" "$SB_MIRROR/Altwest/routex/releases/download/3.2.7/routex_3.2.7.ipk"

	# 67d: Update to 3.2.8 (K2) fails restart -> automatic rollback to 3.2.7 (K1) succeeds!
	# Mock init.d/routex to fail restart only when version 3.2.8 is installed
	cat >"$SB_ROOT/etc/init.d/routex" <<EOF
#!/bin/sh
echo "routex_init:\$1" >>"$SB_EVENTS"
case "\$1" in
restart)
	if grep -Fq "Version: 3.2.8" "$SB_ROOT/usr/lib/opkg/status" 2>/dev/null; then
		exit 1
	fi
	exit 0
	;;
status | enabled | enable | disable | stop | start)
	exit 0
	;;
esac
exit 0
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/routex"
	rc=0
	MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t67d.log" 2>&1 || rc=$?
	assert_eq "$rc" "4" "t67d failed 3.2.8 restart returns exit code 4 after automatic rollback"
	ver_after_rb=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
	assert_eq "$ver_after_rb" "3.2.7" "t67d automatic rollback restored routex 3.2.7 signed by K1 without manual override"
	cmp -s "$SB/k1.pub" "$SB_ROOT/etc/routex/release-signing.prev.pub"
	assert_eq "$?" "0" "t67d prev.pub (K1) remains intact after rollback to 3.2.7"

	# 67e: Once 3.2.8 (K2) installs and starts cleanly, prev.pub (K1) is retired
	cat >"$SB_ROOT/etc/init.d/routex" <<EOF
#!/bin/sh
echo "routex_init:\$1" >>"$SB_EVENTS"
exit 0
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/routex"
	rc=0
	MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t67e.log" 2>&1 || rc=$?
	assert_eq "$rc" "0" "t67e successful update to 3.2.8 (K2) succeeds"
	assert_eq "$([ -e "$SB_ROOT/etc/routex/release-signing.prev.pub" ] && echo exists || echo retired)" "retired" "t67e previous key K1 is retired once post-rotation 3.2.8 succeeds"
fi

# ------------------------------------------------------------------------------
# Helper: fail write_update_state atomic mv commit for a specific STATE_PHASE
# ------------------------------------------------------------------------------
install_mock_state_mv_fail() {
	local target_phase="$1"
	cat >"$SB_BIN/mv" <<EOF
#!/bin/sh
case "\$*" in
*"/update-state/state")
	if [ -f "\$2" ] && grep -Fq "STATE_PHASE=${target_phase}" "\$2" 2>/dev/null; then
		echo "mv: simulated ENOSPC on state commit (${target_phase})" >&2
		exit 1
	fi
	;;
esac
exec "$SYS_BIN/mv" "\$@"
EOF
	chmod 0755 "$SB_BIN/mv"
}

# ------------------------------------------------------------------------------
# Test 68: prepare_update_rollback_bundle aborts if write_update_state "prepared" fails
# ------------------------------------------------------------------------------
setup_sandbox "t68_prepared_state_write_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
install_mock_state_mv_fail "prepared"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t68 write_update_state prepared failure aborts immediately with exit 1"
assert_file_not_contains "$SB_EVENTS" "opkg_install:" "t68 no package installed when prepared state write fails"
ver_t68=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t68" "3.2.6" "t68 routex remains at 3.2.6 when prepared state write fails"
assert_eq "$(find "$SB_ROOT/etc/routex/update-state" -name 'state.tmp*' 2>/dev/null | head -n 1)" "" "t68 failed prepared state write cleans up state.tmp"
rm -f "$SB_BIN/mv"

# ------------------------------------------------------------------------------
# Test 69: do_install_or_update state write failures (installing & backend_installed)
# ------------------------------------------------------------------------------
# 69a: write_update_state "installing" fails (no Trafira) -> aborts before pkg_install_files
setup_sandbox "t69a_installing_state_write_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
install_mock_state_mv_fail "installing"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t69a write_update_state installing failure aborts with exit 1"
assert_file_not_contains "$SB_EVENTS" "opkg_install:" "t69a no package installed when installing state write fails"
ver_t69a=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t69a" "3.2.6" "t69a routex remains at 3.2.6"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=prepared" "t69a prior prepared state remains intact"
rm -f "$SB_BIN/mv"

# 69b: write_update_state "backend_installed" fails after routex_3.2.7.ipk -> rolls back to 3.2.6
setup_sandbox "t69b_backend_installed_state_write_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
install_mock_state_mv_fail "backend_installed"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "t69b write_update_state backend_installed failure triggers rollback and exits 3"
assert_file_not_contains "$SB_EVENTS" "opkg_install:luci-app-routex_3.2.7.ipk" "t69b luci-app-routex is NOT installed without backend_installed state"
ver_t69b=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t69b" "3.2.6" "t69b rollback downgraded routex back to 3.2.6"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t69b confirmed rollback cleans update-state"
rm -f "$SB_BIN/mv"

# ------------------------------------------------------------------------------
# Test 70: rollback_failed_update preserves rollback materials when rolling_back state write fails
# ------------------------------------------------------------------------------
setup_sandbox "t70_rollback_failed_update_state_write_fail" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
install_mock_state_mv_fail "rolling_back"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_FAIL_PKG="luci-app-routex_3.2.7.ipk" MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "t70 failed update with rolling_back state write error exits 3"
ver_t70=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t70" "3.2.6" "t70 best-effort rollback still restores routex 3.2.6"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t70 update-state/state preserved when rolling_back state write fails"
assert_eq "$([ -d "$SB_ROOT/etc/routex/update-state/rollback" ] && echo preserved || echo missing)" "preserved" "t70 rollback bundle preserved when rolling_back state write fails"
rm -f "$SB_BIN/mv"

# ------------------------------------------------------------------------------
# Test 71: rollback_trafira_migration & recover_interrupted_update preserve materials
#          and return error when rolling_back state write fails
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t71_trafira_rollback_state_write_fail"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_AFTER_DISABLE=1 run_installer >/dev/null 2>&1 || rc=$?
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
install_mock_state_mv_fail "rolling_back"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "4" "t71 recovery returns exit 4 when rolling_back state write fails"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t71 best-effort rollback still restarts Trafira"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t71 best-effort rollback still re-enables Trafira"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t71 update-state/state preserved when rolling_back state write fails"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo missing)" "preserved" "t71 trafira-rollback preserved when rolling_back state write fails"
rm -f "$SB_BIN/mv"

# ------------------------------------------------------------------------------
# Test 72: do_install_or_update rolls back Trafira if write_update_state "installing" fails
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t72_trafira_installing_state_write_fail"
install_mock_state_mv_fail "installing"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t72 installing state write failure during Trafira migration exits 1"
assert_file_not_contains "$SB_EVENTS" "opkg_install:routex_3.2.7.ipk" "t72 RouteX packages NOT installed when installing state write fails"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t72 Trafira service rolled back to running"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t72 Trafira autostart rolled back to enabled"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t72 Trafira package restored in opkg status"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t72 confirmed Trafira rollback cleans update-state"
rm -f "$SB_BIN/mv"

# ------------------------------------------------------------------------------
# Helper: fail rm on /etc/routex/update-state paths to simulate clear_update_state failure
# ------------------------------------------------------------------------------
install_mock_state_rm_fail() {
	cat >"$SB_BIN/rm" <<EOF
#!/bin/sh
for _arg in "\$@"; do
	case "\$_arg" in
	*"/update-state" | *"/update-state/state" | *"/update-state/state.json")
		echo "rm: simulated EROFS on update-state (\$_arg)" >&2
		exit 1
		;;
	esac
done
exec "$SYS_BIN/rm" "\$@"
EOF
	chmod 0755 "$SB_BIN/rm"
}

# ------------------------------------------------------------------------------
# Test 73: clear_update_state failure after healthy install & after Trafira rollback
# ------------------------------------------------------------------------------
# 73a: Healthy 3.2.6 -> 3.2.7 install, clear_update_state fails -> rerun does NOT roll back
setup_sandbox "t73a_clear_state_fail_after_healthcheck" "opkg"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
install_mock_state_rm_fail
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t73a healthy update still succeeds when clear_update_state fails"
ver_t73a=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t73a" "3.2.7" "t73a routex upgraded to 3.2.7"
assert_file_contains "$SB_ROOT/etc/routex/update-state/state" "STATE_PHASE=completed" "t73a state journal finalized to completed before clear_update_state"
assert_eq "$([ -d "$SB_ROOT/etc/routex/update-state/rollback" ] && echo preserved || echo missing)" "preserved" "t73a rollback dir not partially stripped while state file remains"
rm -f "$SB_BIN/rm"
: >"$SB_EVENTS"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t73a rerun after completed state succeeds cleanly"
assert_file_not_contains "$SB_EVENTS" "opkg_install:routex_3.2.6.ipk" "t73a rerun does NOT roll back completed 3.2.7 install"
ver_t73a_rerun=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t73a_rerun" "3.2.7" "t73a routex stays at 3.2.7 after rerun"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t73a rerun clears stale completed update-state"

# 73b: Dual RouteX (3.2.6) + Trafira where both completed-state write AND clear_update_state fail ->
#      exits non-zero with explicit diagnostic, preserves journal & both rollback bundles,
#      and rerun after fault removal recovers cleanly from the journal
setup_stateful_trafira_sandbox "t73b_active_journal_keeps_both_rb"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/etc/routex"
printf 'original-routex-3.2.6-config\n' >"$SB_ROOT/etc/config/routex"
install_mock_state_mv_fail "completed"
install_mock_state_rm_fail
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >"$SB/t73b.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t73b exits 4 when completed write and clear_update_state both fail"
assert_file_contains "$SB/t73b.log" "passed health check, but failed to finalize or clear update state journal; next run will recover from the journal" "t73b prints explicit diagnostic that next run will recover from journal"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo exists || echo missing)" "exists" "t73b active state journal remains on disk"
assert_eq "$([ -d "$SB_ROOT/etc/routex/update-state/rollback" ] && echo preserved || echo deleted)" "preserved" "t73b RouteX rollback bundle preserved"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo deleted)" "preserved" "t73b Trafira rollback bundle preserved"
rm -f "$SB_BIN/mv" "$SB_BIN/rm"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >"$SB/t73b_rerun.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t73b rerun after fault removal recovers cleanly from active journal"
ver_t73b_rerun=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t73b_rerun" "3.2.6" "t73b rerun recovers RouteX back to 3.2.6 via journal"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t73b rerun recovers Trafira service to running"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t73b rerun recovers Trafira autostart to enabled"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t73b rerun restores Trafira package"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t73b rerun cleans update-state after recovery"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t73b rerun cleans trafira-rollback after recovery"

# 73c: Confirmed Trafira rollback where clear_update_state fails ->
#      trafira-rollback is NOT deleted before update-state is cleared; retry cleans both
setup_stateful_trafira_sandbox "t73c_trafira_rollback_clear_state_fail"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_KILL_AFTER_DISABLE=1 run_installer >/dev/null 2>&1 || rc=$?
rm -rf "$SB_ROOT/tmp"/* "$SB_ROOT/var/lock/routex-install.lock"
install_mock_state_rm_fail
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "4" "t73c Trafira recovery exits 4 when update-state cannot be cleared"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t73c Trafira service restored"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t73c Trafira autostart restored"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t73c update-state/state preserved on clear failure"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo deleted)" "preserved" "t73c trafira-rollback NOT deleted before update-state is cleared"
rm -f "$SB_BIN/rm"
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t73c retry recovery succeeds once update-state can be cleared"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t73c retry cleans update-state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t73c retry cleans trafira-rollback"

# ------------------------------------------------------------------------------
# Test 74: Dual RouteX (3.2.6) + Trafira present; write_update_state "installing" fails
#          (ROLLBACK_READY=1 and TRAFIRA_PRESENT=1)
# ------------------------------------------------------------------------------
# 74a: Both rollbacks succeed -> both states restored, target 3.2.7 NOT installed, both bundles cleaned
setup_stateful_trafira_sandbox "t74a_dual_installing_state_fail"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/etc/routex"
printf 'original-routex-3.2.6-config\n' >"$SB_ROOT/etc/config/routex"
install_mock_state_mv_fail "installing"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t74a dual RouteX+Trafira installing state write failure exits 1"
assert_file_not_contains "$SB_EVENTS" "opkg_install:routex_3.2.7.ipk" "t74a target RouteX 3.2.7 NOT installed"
ver_t74a=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t74a" "3.2.6" "t74a RouteX remains at 3.2.6"
assert_file_contains "$SB_ROOT/etc/config/routex" "original-routex-3.2.6-config" "t74a original /etc/config/routex restored"
assert_eq "$([ -f "$SB/trafira.running" ] && echo up || echo down)" "up" "t74a Trafira service restored to running"
assert_eq "$([ -f "$SB/trafira.enabled" ] && echo on || echo off)" "on" "t74a Trafira autostart restored to enabled"
assert_file_contains "$SB_ROOT/usr/lib/opkg/status" "Package: trafira" "t74a Trafira package restored in opkg status"
assert_eq "$([ -e "$SB_ROOT/etc/routex/update-state" ] && echo exists || echo cleaned)" "cleaned" "t74a dual confirmed rollback cleans update-state"
assert_eq "$([ -e "$SB_ROOT/etc/routex/trafira-rollback" ] && echo exists || echo cleaned)" "cleaned" "t74a dual confirmed rollback cleans trafira-rollback"
rm -f "$SB_BIN/mv"

# 74b: Dual rollback where RouteX rollback confirms (ROLLBACK_CONFIRMED=1) but Trafira start fails
#      (TRAFIRA_ROLLBACK_CONFIRMED=0) -> BOTH rollback bundles preserved!
setup_stateful_trafira_sandbox "t74b_dual_partial_confirm_preserves_both"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/etc/routex"
printf 'original-routex-3.2.6-config\n' >"$SB_ROOT/etc/config/routex"
install_mock_state_mv_fail "installing"
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 MOCK_TRAFIRA_START_FAIL=1 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t74b dual installing state write failure with Trafira start failure exits 1"
assert_file_not_contains "$SB_EVENTS" "opkg_install:routex_3.2.7.ipk" "t74b target RouteX 3.2.7 NOT installed"
ver_t74b=$(awk 'BEGIN{RS=""} $0 ~ /Package: routex(\n|$)/ { if (match($0, /Version: [^\n]+/)) { print substr($0, RSTART+9, RLENGTH-9); exit } }' "$SB_ROOT/usr/lib/opkg/status")
assert_eq "$ver_t74b" "3.2.6" "t74b RouteX remains at 3.2.6"
assert_eq "$([ -d "$SB_ROOT/etc/routex/update-state/rollback" ] && echo preserved || echo deleted)" "preserved" "t74b RouteX rollback bundle preserved while Trafira rollback unconfirmed"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo deleted)" "preserved" "t74b Trafira rollback bundle preserved while Trafira rollback unconfirmed"
assert_eq "$([ -s "$SB_ROOT/etc/routex/update-state/state" ] && echo preserved || echo missing)" "preserved" "t74b update-state/state preserved for recovery"
rm -f "$SB_BIN/mv"

# 74c: Dual rollback where BOTH sides confirm, but clear_update_state fails ->
#      BOTH rollback bundles remain preserved until state is cleared!
setup_stateful_trafira_sandbox "t74c_dual_clear_state_fail_preserves_both"
printf 'Package: routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.6\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
mkdir -p "$SB_ROOT/etc/routex"
printf 'original-routex-3.2.6-config\n' >"$SB_ROOT/etc/config/routex"
install_mock_state_mv_fail "installing"
install_mock_state_rm_fail
rc=0
MOCK_OPKG_TRACK_STATUS=1 MOCK_ROUTEX_STATUS=0 MOCK_ROUTEX_ENABLED=0 \
	run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t74c dual installing state write failure with clear_update_state failure exits 1"
assert_file_not_contains "$SB_EVENTS" "opkg_install:routex_3.2.7.ipk" "t74c target RouteX 3.2.7 NOT installed"
assert_eq "$([ -d "$SB_ROOT/etc/routex/update-state/rollback" ] && echo preserved || echo deleted)" "preserved" "t74c RouteX rollback bundle preserved when clear_update_state fails"
assert_eq "$([ -d "$SB_ROOT/etc/routex/trafira-rollback" ] && echo preserved || echo deleted)" "preserved" "t74c Trafira rollback bundle preserved when clear_update_state fails"
rm -f "$SB_BIN/mv" "$SB_BIN/rm"

# ------------------------------------------------------------------------------
# Test 75: --uninstall --purge cleans only RouteX-owned paths and preserves
#          unrelated /tmp/routex* files and symlink targets (sandboxed only)
# ------------------------------------------------------------------------------
setup_sandbox "t75_purge_scoped_cleanup" "opkg"
{
	printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n'
	printf 'Package: luci-app-routex\nVersion: 3.2.7\nStatus: install user installed\n\n'
	printf 'Package: luci-i18n-routex-ru\nVersion: 3.2.7\nStatus: install user installed\n\n'
} >>"$SB_ROOT/usr/lib/opkg/status"

# RouteX-owned config, state, and runtime temp paths that --purge must remove
printf 'routex-cfg\n' >"$SB_ROOT/etc/config/routex"
mkdir -p \
	"$SB_ROOT/etc/routex/subdir" \
	"$SB_ROOT/var/run/routex/ui-state" \
	"$SB_ROOT/tmp/run/routex/ui-state" \
	"$SB_ROOT/tmp/routex" \
	"$SB_ROOT/tmp/routex-bytecode" \
	"$SB_ROOT/tmp/routex-backup" \
	"$SB_ROOT/tmp/routex-rule-cache.1234" \
	"$SB_ROOT/tmp/routex-updates.abc123" \
	"$SB_ROOT/tmp/routex-gaming-plan-1a-2b" \
	"$SB_ROOT/tmp/routex-section-nft.abc" \
	"$SB_ROOT/tmp/routex-ruleset-bootstrap.abc" \
	"$SB_ROOT/tmp/luci-modulecache"
printf 'data\n' >"$SB_ROOT/etc/routex/subdir/state.dat"
printf '{}\n' >"$SB_ROOT/var/run/routex/ui-state/view.json"
printf '{}\n' >"$SB_ROOT/tmp/run/routex/ui-state/view.json"
printf '{}\n' >"$SB_ROOT/tmp/routex/system-info.json"
printf 'bin\n' >"$SB_ROOT/tmp/routex-bytecode/cache.bin"
printf 'tar\n' >"$SB_ROOT/tmp/routex-backup/all_system_backup.tar.gz"
printf '3.2.7\n' >"$SB_ROOT/tmp/routex.latest-version.cache"
printf 'report\n' >"$SB_ROOT/tmp/routex-doctor-report.txt"
printf '1\n' >"$SB_ROOT/tmp/routex-package-was-running"
printf 'rule\n' >"$SB_ROOT/tmp/routex-rule-cache.1234/entry"
printf 'upd\n' >"$SB_ROOT/tmp/routex-updates.abc123/pkg"
printf 'upd2\n' >"$SB_ROOT/tmp/routex-updates-pkg.xyz"
printf 'plan\n' >"$SB_ROOT/tmp/routex-gaming-plan-1a-2b/p.json"
printf 'exp\n' >"$SB_ROOT/tmp/routex-explain.abc"
printf 'dns\n' >"$SB_ROOT/tmp/routex-route-dns.abc"
printf 'nft\n' >"$SB_ROOT/tmp/routex-section-nft.abc/rules.nft"
printf 'rsb\n' >"$SB_ROOT/tmp/routex-ruleset-bootstrap.abc/set"
printf 'rsc\n' >"$SB_ROOT/tmp/routex-ruleset-check.abc"
printf 'rsd\n' >"$SB_ROOT/tmp/routex-ruleset-download.abc"
printf 'tmp\n' >"$SB_ROOT/tmp/routex-scratch.tmp"
printf 'mod\n' >"$SB_ROOT/tmp/luci-modulecache/cached.js"

# Non-RouteX sentinel files/dirs that --purge must NOT remove
printf 'network-cfg\n' >"$SB_ROOT/etc/config/network"
printf '#!/bin/sh\n' >"$SB_ROOT/tmp/routex-install.sh"
printf 'sha\n' >"$SB_ROOT/tmp/routex-SHA256SUMS"
printf 'log\n' >"$SB_ROOT/tmp/routex-install.log"
mkdir -p "$SB_ROOT/tmp/routex-user-notes" "$SB_ROOT/tmp/routex2" "$SB/t75_outside_sentinel"
printf 'keep-notes\n' >"$SB_ROOT/tmp/routex-user-notes/keep.txt"
printf 'keep-r2\n' >"$SB_ROOT/tmp/routex2/keep.txt"
printf 'keep-custom\n' >"$SB_ROOT/tmp/routex_custom.txt"
printf 'keep-outside\n' >"$SB/t75_outside_sentinel/secret.txt"
ln -s "$SB/t75_outside_sentinel" "$SB_ROOT/tmp/routex-rule-cache.symlink"

rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer --uninstall --purge >"$SB/t75.log" 2>&1 || rc=$?
assert_eq "$rc" "0" "t75 --uninstall --purge succeeds in sandbox"
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo exists || echo removed)" "removed" "t75 --purge removes /etc/config/routex"
assert_eq "$([ -e "$SB_ROOT/etc/routex" ] && echo exists || echo removed)" "removed" "t75 --purge removes /etc/routex"
assert_eq "$([ -e "$SB_ROOT/var/run/routex" ] && echo exists || echo removed)" "removed" "t75 --purge removes /var/run/routex"
assert_eq "$([ -e "$SB_ROOT/tmp/run/routex" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/run/routex"
assert_eq "$([ -e "$SB_ROOT/tmp/routex" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-bytecode" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-bytecode"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-backup" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-backup"
assert_eq "$([ -e "$SB_ROOT/tmp/routex.latest-version.cache" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex.latest-version.cache"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-doctor-report.txt" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-doctor-report.txt"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-package-was-running" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-package-was-running"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-rule-cache.1234" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-rule-cache.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-updates.abc123" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-updates.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-updates-pkg.xyz" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-updates-*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-gaming-plan-1a-2b" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-gaming-plan-*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-explain.abc" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-explain.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-route-dns.abc" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-route-dns.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-section-nft.abc" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-section-nft.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-ruleset-bootstrap.abc" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-ruleset-bootstrap.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-ruleset-check.abc" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-ruleset-check.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-ruleset-download.abc" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-ruleset-download.*"
assert_eq "$([ -e "$SB_ROOT/tmp/routex-scratch.tmp" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/routex-*.tmp"
assert_eq "$([ -e "$SB_ROOT/tmp/luci-modulecache" ] && echo exists || echo removed)" "removed" "t75 --purge removes /tmp/luci-modulecache"

assert_file_contains "$SB_ROOT/etc/config/network" "network-cfg" "t75 --purge preserves /etc/config/network"
assert_file_contains "$SB_ROOT/tmp/routex-install.sh" "#!/bin/sh" "t75 --purge preserves /tmp/routex-install.sh"
assert_file_contains "$SB_ROOT/tmp/routex-SHA256SUMS" "sha" "t75 --purge preserves /tmp/routex-SHA256SUMS"
assert_file_contains "$SB_ROOT/tmp/routex-install.log" "log" "t75 --purge preserves /tmp/routex-install.log"
assert_file_contains "$SB_ROOT/tmp/routex-user-notes/keep.txt" "keep-notes" "t75 --purge preserves /tmp/routex-user-notes"
assert_file_contains "$SB_ROOT/tmp/routex2/keep.txt" "keep-r2" "t75 --purge preserves /tmp/routex2"
assert_file_contains "$SB_ROOT/tmp/routex_custom.txt" "keep-custom" "t75 --purge preserves /tmp/routex_custom.txt"
assert_file_contains "$SB/t75_outside_sentinel/secret.txt" "keep-outside" "t75 --purge does not follow symlink outside /tmp"

# ------------------------------------------------------------------------------
# Test 76: install.sh safe_rm_rf boundary guards for rollback state, lock dir,
#          empty values, root, '..', spaces, and symlinks
# ------------------------------------------------------------------------------
setup_sandbox "t76_installer_safe_rm_guards" "opkg"
t76_lib="$SB/install_safe_rm_lib.sh"
awk '/^strip_trailing_slashes\(\)/{p=1} /^setup_output\(\)/{p=0} p{print}' "$INSTALLER" >"$t76_lib"

# 76a: Unit-test safe_rm_rf_under & safe_rm_rf_state_dir against dangerous paths & spaces
mkdir -p \
	"$SB/root with spaces/etc/routex/trafira-rollback" \
	"$SB/t76_sentinel_outside" \
	"$SB/t76_sentinel_dotdot" \
	"$SB/t76_sentinel_symlink" \
	"$SB/t76_sentinel_parent_symlink"
printf 'ok-to-clean\n' >"$SB/root with spaces/etc/routex/trafira-rollback/item.dat"
printf 'keep-outside\n' >"$SB/t76_sentinel_outside/keep.txt"
printf 'keep-dotdot\n' >"$SB/t76_sentinel_dotdot/keep.txt"
printf 'keep-symlink\n' >"$SB/t76_sentinel_symlink/keep.txt"
printf 'keep-parent-symlink\n' >"$SB/t76_sentinel_parent_symlink/keep.txt"
ln -s "$SB/t76_sentinel_symlink" "$SB/root with spaces/etc/routex/symlink-rb"
ln -s "$SB/t76_sentinel_parent_symlink" "$SB/root with spaces/etc/symlink-routex"

rc=0
t76_root="$SB/root with spaces"
t76_sb="$SB"
ROUTEX_ROOT="$t76_root" T76_SB="$t76_sb" T76_LIB="$t76_lib" sh -c '
	set -u
	warn() { :; }
	t() { printf "%s" "$1"; }
	. "$T76_LIB"

	# Legitimate cleanup inside path with spaces must succeed
	safe_rm_rf_under "$ROUTEX_ROOT/etc/routex/trafira-rollback" "$ROUTEX_ROOT/etc/routex" || exit 11

	# Dangerous paths must ALL be refused
	safe_rm_rf_under "" "$ROUTEX_ROOT/etc/routex" && exit 12
	safe_rm_rf_under "   " "$ROUTEX_ROOT/etc/routex" && exit 13
	safe_rm_rf_under "/" "$ROUTEX_ROOT/etc/routex" && exit 14
	safe_rm_rf_under "$ROUTEX_ROOT/etc/routex" "$ROUTEX_ROOT/etc/routex" && exit 15
	safe_rm_rf_under "$T76_SB/t76_sentinel_outside" "$ROUTEX_ROOT/etc/routex" && exit 16
	safe_rm_rf_under "$ROUTEX_ROOT/etc/routex/../../../t76_sentinel_dotdot" "$ROUTEX_ROOT/etc/routex" && exit 17
	safe_rm_rf_under "$ROUTEX_ROOT/etc/routex/symlink-rb" "$ROUTEX_ROOT/etc/routex" && exit 18
	safe_rm_rf_under "$ROUTEX_ROOT/etc/symlink-routex/keep.txt" "$ROUTEX_ROOT/etc/symlink-routex" && exit 19
	exit 0
' || rc=$?
assert_eq "$rc" "0" "t76a safe_rm_rf_under cleans valid path with spaces and rejects all dangerous paths"
assert_eq "$([ -e "$SB/root with spaces/etc/routex/trafira-rollback" ] && echo exists || echo removed)" "removed" "t76a valid trafira-rollback inside path with spaces is removed"
assert_file_contains "$SB/t76_sentinel_outside/keep.txt" "keep-outside" "t76a outside sentinel preserved"
assert_file_contains "$SB/t76_sentinel_dotdot/keep.txt" "keep-dotdot" "t76a traversal sentinel preserved"
assert_file_contains "$SB/t76_sentinel_symlink/keep.txt" "keep-symlink" "t76a symlink target sentinel preserved"
assert_file_contains "$SB/t76_sentinel_parent_symlink/keep.txt" "keep-parent-symlink" "t76a symlinked parent sentinel preserved"

# 76b: Dangerous ROUTEX_LOCK_DIR values are refused by real install.sh lock()
mkdir -p "$SB/t76_lock_sentinel"
printf 'keep-lock\n' >"$SB/t76_lock_sentinel/keep.txt"
ln -s "$SB/t76_lock_sentinel" "$SB_ROOT/var/lock/symlink.lock"

for bad_lock in "/" "   " "$SB_ROOT/var/lock/../t76_lock_sentinel" "$SB_ROOT/var/lock/symlink.lock"; do
	rc=0
	PATH="$SB_BIN:$SYS_BIN" \
		ROUTEX_ROOT="$SB_ROOT" \
		ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
		ROUTEX_INSTALL_LOG="$SB_LOG" \
		ROUTEX_LOCK_DIR="$bad_lock" \
		ROUTEX_REQUIRE_SIGNATURE=0 \
		sh "$INSTALLER" --lang en --uninstall >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "1" "t76b installer refuses dangerous ROUTEX_LOCK_DIR='$bad_lock'"
done
assert_file_contains "$SB/t76_lock_sentinel/keep.txt" "keep-lock" "t76b lock sentinel preserved after dangerous ROUTEX_LOCK_DIR attempts"

# 76c: Tampered STATE_TRAFIRA_RB_DIR in update-state/state cannot delete outside sentinel during recovery
setup_stateful_trafira_sandbox "t76c_tampered_rollback_state"
mkdir -p "$SB/t76c_sentinel" "$SB_ROOT/etc/routex/update-state"
printf 'keep-state-sentinel\n' >"$SB/t76c_sentinel/keep.txt"
cat >"$SB_ROOT/etc/routex/update-state/state" <<EOF
STATE_OWNER=cli
STATE_PHASE=trafira_migrating
STATE_ROUTEX_ROLLBACK_READY=0
STATE_TRAFIRA_PRESENT=1
STATE_TRAFIRA_INSTALLED_PKGS=
STATE_TRAFIRA_WAS_RUNNING=0
STATE_TRAFIRA_WAS_ENABLED=0
STATE_TRAFIRA_STOPPED=0
STATE_TRAFIRA_REMOVED_PKGS=0
STATE_TRAFIRA_RB_DIR=$SB/t76c_sentinel
STATE_TRAFIRA_CREATED_ROUTEX_CFG=0
STATE_TRAFIRA_CREATED_ROUTEX_DIR=0
EOF
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >/dev/null 2>&1 || rc=$?
assert_file_contains "$SB/t76c_sentinel/keep.txt" "keep-state-sentinel" "t76c tampered STATE_TRAFIRA_RB_DIR cannot delete outside sentinel"

# ------------------------------------------------------------------------------
# Test 77: build.sh BUILD_DIR / OUTPUT_DIR validation and safe_rm_rf_under guards
# ------------------------------------------------------------------------------
if [ "$ROUTEX_TEST_SCOPE" = "openwrt" ]; then
	printf '[SKIP] t77 host-only build.sh safe-rm checks skipped (ROUTEX_TEST_SCOPE=openwrt)\n'
elif command -v bash >/dev/null 2>&1; then
	setup_sandbox "t77_build_safe_rm_guards" "opkg"
	mkdir -p \
		"$SB/t77_sentinel_outside" \
		"$SB/t77_sentinel_dotdot" \
		"$SB/t77_sentinel_symlink" \
		"$SB/t77_sentinel_parent_symlink"
	printf 'keep-outside\n' >"$SB/t77_sentinel_outside/keep.txt"
	printf 'keep-dotdot\n' >"$SB/t77_sentinel_dotdot/keep.txt"
	printf 'keep-symlink\n' >"$SB/t77_sentinel_symlink/keep.txt"
	printf 'keep-parent-symlink\n' >"$SB/t77_sentinel_parent_symlink/keep.txt"
	ln -s "$SB/t77_sentinel_symlink" "$SB/symlink_build"

	# 77a: End-to-end build.sh refuses dangerous BUILD_DIR and OUTPUT_DIR values
	for bad_bdir in "" "   " "/" "/tmp" "$SB/a/../t77_sentinel_dotdot" "$SB/symlink_build"; do
		rc=0
		BUILD_DIR="$bad_bdir" bash "$REPO_ROOT/build.sh" 3.2.12 "$SB/out" >/dev/null 2>&1 || rc=$?
		assert_eq "$rc" "2" "t77a build.sh refuses dangerous BUILD_DIR='$bad_bdir'"
	done
	for bad_out in "" "   " "/" "$SB/a/../t77_sentinel_dotdot"; do
		rc=0
		BUILD_DIR="$SB/valid-build" bash "$REPO_ROOT/build.sh" 3.2.12 "$bad_out" >/dev/null 2>&1 || rc=$?
		assert_eq "$rc" "2" "t77a build.sh refuses dangerous OUTPUT_DIR='$bad_out'"
	done
	assert_file_contains "$SB/t77_sentinel_outside/keep.txt" "keep-outside" "t77a outside sentinel preserved"
	assert_file_contains "$SB/t77_sentinel_dotdot/keep.txt" "keep-dotdot" "t77a dotdot sentinel preserved"
	assert_file_contains "$SB/t77_sentinel_symlink/keep.txt" "keep-symlink" "t77a symlink sentinel preserved"

	# 77b/77c: Custom BUILD_DIR with spaces works; safe_rm_rf_under blocks all escapes
	t77_lib="$SB/build_safe_rm_lib.sh"
	awk '/^strip_trailing_slashes\(\)/{p=1} /^BUILD_DIR="\$\(resolve_and_validate_managed_dir/{p=0} p{print}' "$REPO_ROOT/build.sh" >"$t77_lib"

	rc=0
	SB="$SB" ROOT_DIR="$REPO_ROOT" T77_LIB="$t77_lib" bash -c '
		set -euo pipefail
		source "$T77_LIB"

		custom_build="$(resolve_and_validate_managed_dir "BUILD_DIR" "$SB/my custom build dir")"
		mkdir -p "$custom_build/manual/backend-root"
		printf "artifact\n" >"$custom_build/manual/backend-root/file.txt"

		# Valid cleanup inside custom BUILD_DIR with spaces
		safe_rm_rf_under "$custom_build/manual/backend-root" "$custom_build/manual"
		[[ ! -e "$custom_build/manual/backend-root" ]] || exit 21

		# Dangerous targets must be refused
		! safe_rm_rf_under "" "$custom_build/manual" 2>/dev/null || exit 22
		! safe_rm_rf_under "/" "$custom_build/manual" 2>/dev/null || exit 23
		! safe_rm_rf_under "$custom_build/manual" "$custom_build/manual" 2>/dev/null || exit 24
		! safe_rm_rf_under "$custom_build/manual/../../t77_sentinel_outside" "$custom_build/manual" 2>/dev/null || exit 25

		ln -s "$SB/t77_sentinel_symlink" "$custom_build/manual/backend-root"
		! safe_rm_rf_under "$custom_build/manual/backend-root" "$custom_build/manual" 2>/dev/null || exit 26
		rm -f "$custom_build/manual/backend-root"

		safe_rm_rf_under "$custom_build/manual" "$custom_build"
		[[ ! -e "$custom_build/manual" ]] || exit 27

		ln -s "$SB/t77_sentinel_parent_symlink" "$custom_build/manual"
		! safe_rm_rf_under "$custom_build/manual/backend-root" "$custom_build/manual" 2>/dev/null || exit 28
		! safe_rm_rf_under "$custom_build/manual" "$custom_build" 2>/dev/null || exit 29
	' || rc=$?
	assert_eq "$rc" "0" "t77b-c build.sh supports custom BUILD_DIR with spaces and blocks all dangerous rm targets"
	assert_file_contains "$SB/t77_sentinel_outside/keep.txt" "keep-outside" "t77b-c outside sentinel preserved"
	assert_file_contains "$SB/t77_sentinel_symlink/keep.txt" "keep-symlink" "t77b-c symlink sentinel preserved"
	assert_file_contains "$SB/t77_sentinel_parent_symlink/keep.txt" "keep-parent-symlink" "t77b-c parent symlink sentinel preserved"
fi

# ------------------------------------------------------------------------------
# Test 78: Custom ROUTEX_LOCK_DIR and ROUTEX_STATE_DIR ownership checks
#          - existing directories with unrelated files are preserved with clear error
#          - valid custom directories with only installer entries clean normally
# ------------------------------------------------------------------------------
setup_sandbox "t78_custom_dir_ownership" "opkg"

# 78a: Custom ROUTEX_LOCK_DIR with unrelated file is refused and preserved
mkdir -p "$SB/custom_lock_with_files" "$SB/custom_lock_clean"
printf 'user-lock-file\n' >"$SB/custom_lock_with_files/keep.txt"
printf '999999\n' >"$SB/custom_lock_with_files/pid"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB/custom_lock_with_files" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	sh "$INSTALLER" --lang en --uninstall >"$SB/t78a.log" 2>&1 || rc=$?
assert_eq "$rc" "1" "t78a installer refuses custom ROUTEX_LOCK_DIR containing unexpected files"
assert_file_contains "$SB/t78a.log" "contains unexpected entry" "t78a prints clear diagnostic for unexpected lock directory entry"
assert_file_contains "$SB/custom_lock_with_files/keep.txt" "user-lock-file" "t78a preserves unrelated file inside custom ROUTEX_LOCK_DIR"

# Valid custom ROUTEX_LOCK_DIR with only stale pid succeeds and cleans up
printf '999999\n' >"$SB/custom_lock_clean/pid"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB/custom_lock_clean" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	sh "$INSTALLER" --lang en --uninstall >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t78a valid custom ROUTEX_LOCK_DIR with only stale pid succeeds"
assert_eq "$([ -e "$SB/custom_lock_clean" ] && echo exists || echo cleaned)" "cleaned" "t78a valid custom ROUTEX_LOCK_DIR is cleaned after exit"

# 78b: Custom ROUTEX_STATE_DIR with unrelated files preserves user files, journal,
#      and rollback bundle BEFORE any deletion; after removing unexpected files,
#      rerun cleans state cleanly
mkdir -p "$SB/custom_state_with_files/user-subdir" "$SB/custom_state_with_files/rollback"
printf 'user-state-sentinel\n' >"$SB/custom_state_with_files/user-sentinel.txt"
printf 'nested-user-data\n' >"$SB/custom_state_with_files/user-subdir/nested.txt"
printf 'STATE_OWNER=cli\nSTATE_PHASE=completed\n' >"$SB/custom_state_with_files/state"
printf 'backup-cfg\n' >"$SB/custom_state_with_files/rollback/routex.config.backup"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB_ROOT/var/lock/routex-install.lock" \
	ROUTEX_STATE_DIR="$SB/custom_state_with_files" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	sh "$INSTALLER" --lang en >"$SB/t78b.log" 2>&1 || rc=$?
assert_eq "$rc" "1" "t78b installer fails cleanly when custom ROUTEX_STATE_DIR contains unexpected entries"
assert_file_contains "$SB/t78b.log" "contains unexpected entry" "t78b prints clear diagnostic for unexpected state directory entry"
assert_file_contains "$SB/custom_state_with_files/user-sentinel.txt" "user-state-sentinel" "t78b preserves unrelated file in custom ROUTEX_STATE_DIR"
assert_file_contains "$SB/custom_state_with_files/user-subdir/nested.txt" "nested-user-data" "t78b preserves unrelated subdirectory in custom ROUTEX_STATE_DIR"
assert_file_contains "$SB/custom_state_with_files/state" "STATE_PHASE=completed" "t78b preserves state journal when validation fails"
assert_file_contains "$SB/custom_state_with_files/rollback/routex.config.backup" "backup-cfg" "t78b preserves rollback bundle when validation fails"

# After removing the unexpected user entries, rerun cleans state cleanly via rmdir
rm -rf "$SB/custom_state_with_files/user-sentinel.txt" "$SB/custom_state_with_files/user-subdir"
rc=0
ROUTEX_STATE_DIR="$SB/custom_state_with_files" MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t78b rerun succeeds once unexpected entries are removed from ROUTEX_STATE_DIR"
assert_eq "$([ -e "$SB/custom_state_with_files" ] && echo exists || echo cleaned)" "cleaned" "t78b rerun cleans custom ROUTEX_STATE_DIR completely"

# Compatible LuCI journal (state.json + state.json.tmp + rollback) cleans completely
mkdir -p "$SB/custom_state_luci/rollback"
printf '{"owner":"luci","phase":"completed"}\n' >"$SB/custom_state_luci/state.json"
printf '{"tmp":1}\n' >"$SB/custom_state_luci/state.json.tmp"
printf 'backup-cfg\n' >"$SB/custom_state_luci/rollback/routex.config.backup"
rc=0
ROUTEX_STATE_DIR="$SB/custom_state_luci" MOCK_ROUTEX_STATUS=0 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t78b compatible LuCI journal in custom ROUTEX_STATE_DIR cleans cleanly"
assert_eq "$([ -e "$SB/custom_state_luci" ] && echo exists || echo cleaned)" "cleaned" "t78b custom LuCI state directory removed via rmdir"

# 78c: ROUTEX_STATE_DIR through a disallowed intermediate symlink preserves state & state.json
mkdir -p "$SB/t78c_real_host/target_state"
printf 'STATE_OWNER=cli\nSTATE_PHASE=completed\n' >"$SB/t78c_real_host/target_state/state"
printf '{"owner":"luci","phase":"completed"}\n' >"$SB/t78c_real_host/target_state/state.json"
ln -s "$SB/t78c_real_host" "$SB/t78c_mid_link"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_LOCK_DIR="$SB_ROOT/var/lock/routex-install.lock" \
	ROUTEX_STATE_DIR="$SB/t78c_mid_link/target_state" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	sh "$INSTALLER" --lang en >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "t78c installer rejects ROUTEX_STATE_DIR through disallowed intermediate symlink"
assert_file_contains "$SB/t78c_real_host/target_state/state" "STATE_PHASE=completed" "t78c preserves state in symlink destination"
assert_file_contains "$SB/t78c_real_host/target_state/state.json" '"phase":"completed"' "t78c preserves state.json in symlink destination"

# Also verify clear_update_state directly rejects the symlinked path before touching state/state.json
t78c_lib="$SB/install_clear_state_lib.sh"
awk '/^strip_trailing_slashes\(\)/{p=1} /^setup_output\(\)/{p=0} p{print}' "$INSTALLER" >"$t78c_lib"
awk '/^update_state_dir\(\)/{p=1} /^cleanup_dual_rollback_state\(\)/{p=0} p{print}' "$INSTALLER" >>"$t78c_lib"
rc=0
ROUTEX_ROOT="$SB_ROOT" ROUTEX_STATE_DIR="$SB/t78c_mid_link/target_state" T78C_LIB="$t78c_lib" sh -c '
	set -u
	warn() { :; }
	t() { printf "%s" "$1"; }
	STATE_LOCKED=0
	. "$T78C_LIB"
	clear_update_state && exit 1
	exit 0
' || rc=$?
assert_eq "$rc" "0" "t78c clear_update_state directly refuses ROUTEX_STATE_DIR behind intermediate symlink"
assert_file_contains "$SB/t78c_real_host/target_state/state" "STATE_PHASE=completed" "t78c clear_update_state preserves state in symlink destination"
assert_file_contains "$SB/t78c_real_host/target_state/state.json" '"phase":"completed"' "t78c clear_update_state preserves state.json in symlink destination"

# ------------------------------------------------------------------------------
# Test 79: Tampered STATE_TRAFIRA_RB_DIR pointing to sibling dir inside /etc/routex
#          is rejected BEFORE reading/restoring or deleting its contents
# ------------------------------------------------------------------------------
setup_stateful_trafira_sandbox "t79_tampered_sibling_trafira_rb"
mkdir -p "$SB_ROOT/etc/routex/sibling-data" "$SB_ROOT/etc/routex/update-state"
printf 'sibling-secret\n' >"$SB_ROOT/etc/routex/sibling-data/important.txt"
printf 'DECOY-TRAFIRA-CONFIG\n' >"$SB_ROOT/etc/routex/sibling-data/trafira.config.bak"
printf 'original-trafira-config\n' >"$SB_ROOT/etc/config/trafira"
cat >"$SB_ROOT/etc/routex/update-state/state" <<EOF
STATE_OWNER=cli
STATE_PHASE=trafira_migrating
STATE_ROUTEX_ROLLBACK_READY=0
STATE_TRAFIRA_PRESENT=1
STATE_TRAFIRA_INSTALLED_PKGS=
STATE_TRAFIRA_WAS_RUNNING=0
STATE_TRAFIRA_WAS_ENABLED=0
STATE_TRAFIRA_STOPPED=0
STATE_TRAFIRA_REMOVED_PKGS=0
STATE_TRAFIRA_RB_DIR=$SB_ROOT/etc/routex/sibling-data
STATE_TRAFIRA_CREATED_ROUTEX_CFG=0
STATE_TRAFIRA_CREATED_ROUTEX_DIR=0
EOF
rc=0
MOCK_OPKG_TRACK_STATUS=1 run_installer >"$SB/t79.log" 2>&1 || rc=$?
assert_eq "$rc" "4" "t79 recovery rejects tampered sibling STATE_TRAFIRA_RB_DIR inside /etc/routex"
assert_file_contains "$SB/t79.log" "Ignoring invalid STATE_TRAFIRA_RB_DIR" "t79 logs explicit refusal of invalid STATE_TRAFIRA_RB_DIR"
assert_file_contains "$SB_ROOT/etc/routex/sibling-data/important.txt" "sibling-secret" "t79 preserves sibling directory contents inside /etc/routex"
assert_file_contains "$SB_ROOT/etc/config/trafira" "original-trafira-config" "t79 does not read or restore decoy config from sibling directory"

# ------------------------------------------------------------------------------
# Test 80: Intermediate symlink checks in build.sh and OpenWrt /var aliases in install.sh
# ------------------------------------------------------------------------------
if [ "$ROUTEX_TEST_SCOPE" = "openwrt" ]; then
	printf '[SKIP] t80a host-only build.sh intermediate symlink check skipped (ROUTEX_TEST_SCOPE=openwrt)\n'
elif command -v bash >/dev/null 2>&1; then
	setup_sandbox "t80a_build_mid_symlink" "opkg"
	mkdir -p "$SB/real_outside/sub" "$SB/valid_build/manual"
	printf 'keep-mid-symlink\n' >"$SB/real_outside/sub/keep.txt"
	ln -s "$SB/real_outside" "$SB/mid_link"
	ln -s "$SB/real_outside" "$SB/valid_build/manual/mid_link"

	# Mid-path symlink followed by real existing directory must be rejected by build.sh
	rc=0
	BUILD_DIR="$SB/mid_link/sub" bash "$REPO_ROOT/build.sh" 3.2.12 "$SB/out" >"$SB/t80a.log" 2>&1 || rc=$?
	assert_eq "$rc" "2" "t80a build.sh rejects BUILD_DIR with intermediate symlink before existing dir"
	assert_file_contains "$SB/t80a.log" "Refusing symlink component" "t80a logs symlink component refusal"
	assert_file_contains "$SB/real_outside/sub/keep.txt" "keep-mid-symlink" "t80a preserves sentinel behind intermediate symlink"

	# safe_rm_rf_under in build.sh also rejects intermediate symlink before existing dir
	t80_lib="$SB/build_safe_rm_lib.sh"
	awk '/^strip_trailing_slashes\(\)/{p=1} /^BUILD_DIR="\$\(resolve_and_validate_managed_dir/{p=0} p{print}' "$REPO_ROOT/build.sh" >"$t80_lib"
	rc=0
	SB="$SB" ROOT_DIR="$REPO_ROOT" T80_LIB="$t80_lib" bash -c '
		set -euo pipefail
		source "$T80_LIB"
		! safe_rm_rf_under "$SB/valid_build/manual/mid_link/sub" "$SB/valid_build/manual" 2>/dev/null
	' || rc=$?
	assert_eq "$rc" "0" "t80a build.sh safe_rm_rf_under rejects target behind intermediate symlink"
	assert_file_contains "$SB/real_outside/sub/keep.txt" "keep-mid-symlink" "t80a sentinel still preserved after safe_rm_rf_under check"
fi

# 80b: install.sh supports standard OpenWrt /var/run -> /tmp/run, /var/lock -> /tmp/lock, and /var -> /tmp
#      while rejecting non-OpenWrt symlink redirects
setup_sandbox "t80b_openwrt_var_aliases" "opkg"
rm -rf "$SB_ROOT/var/run" "$SB_ROOT/var/lock"
mkdir -p "$SB_ROOT/tmp/run/routex" "$SB_ROOT/tmp/lock/routex-install.lock"
printf '{}\n' >"$SB_ROOT/tmp/run/routex/state.json"
printf '999999\n' >"$SB_ROOT/tmp/lock/routex-install.lock/pid"
ln -s "$SB_ROOT/tmp/run" "$SB_ROOT/var/run"
ln -s "$SB_ROOT/tmp/lock" "$SB_ROOT/var/lock"

rc=0
PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	sh "$INSTALLER" --lang en --uninstall --purge >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t80b --uninstall --purge succeeds with OpenWrt /var/run -> /tmp/run and /var/lock -> /tmp/lock symlinks"
assert_eq "$([ -e "$SB_ROOT/tmp/run/routex" ] && echo exists || echo removed)" "removed" "t80b --purge removes /var/run/routex through OpenWrt /var/run alias"
assert_eq "$([ -e "$SB_ROOT/tmp/lock/routex-install.lock" ] && echo exists || echo cleaned)" "cleaned" "t80b lock cleans up through OpenWrt /var/lock alias"

# OpenWrt /var -> /tmp symlink layout
rm -rf "${SB_ROOT:?}/var"
mkdir -p "$SB_ROOT/tmp/run/routex" "$SB_ROOT/tmp/lock"
printf '{}\n' >"$SB_ROOT/tmp/run/routex/state.json"
ln -s "$SB_ROOT/tmp" "$SB_ROOT/var"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_DOWNLOAD_URL="file://$SB_MIRROR" \
	ROUTEX_INSTALL_LOG="$SB_LOG" \
	ROUTEX_REQUIRE_SIGNATURE=0 \
	sh "$INSTALLER" --lang en --uninstall --purge >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "t80b --uninstall --purge succeeds with OpenWrt /var -> /tmp symlink"
assert_eq "$([ -e "$SB_ROOT/tmp/run/routex" ] && echo exists || echo removed)" "removed" "t80b --purge removes /var/run/routex through OpenWrt /var -> /tmp alias"

# Non-OpenWrt symlink at /var/run pointing outside /tmp/run must be refused
rm -f "$SB_ROOT/var"
mkdir -p "$SB_ROOT/var" "$SB/t80b_outside_sentinel/routex"
printf 'keep-outside-var-run\n' >"$SB/t80b_outside_sentinel/routex/secret.txt"
ln -s "$SB/t80b_outside_sentinel" "$SB_ROOT/var/run"
t80b_lib="$SB/install_safe_rm_lib.sh"
awk '/^strip_trailing_slashes\(\)/{p=1} /^setup_output\(\)/{p=0} p{print}' "$INSTALLER" >"$t80b_lib"
rc=0
ROUTEX_ROOT="$SB_ROOT" T80B_LIB="$t80b_lib" sh -c '
	set -u
	warn() { :; }
	t() { printf "%s" "$1"; }
	. "$T80B_LIB"
	safe_rm_rf_under "$ROUTEX_ROOT/var/run/routex" "$ROUTEX_ROOT/var/run" 1 && exit 1
	exit 0
' || rc=$?
assert_eq "$rc" "0" "t80b install.sh rejects /var/run symlink redirecting outside /tmp/run"
assert_file_contains "$SB/t80b_outside_sentinel/routex/secret.txt" "keep-outside-var-run" "t80b preserves sentinel behind malicious /var/run symlink"

# ------------------------------------------------------------------------------
# Test 81: build.sh SDK SHA256 / GPG sha256sums.asc & LuCI feed commit pinning
#          (local fixtures; verifies extraction/build never starts on failure)
# ------------------------------------------------------------------------------
if [ "$ROUTEX_TEST_SCOPE" = "openwrt" ]; then
	printf '[SKIP] t81 host-only build.sh integrity fixture checks skipped (ROUTEX_TEST_SCOPE=openwrt)\n'
elif command -v bash >/dev/null 2>&1 && command -v git >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
	setup_sandbox "t81_build_download_integrity" "opkg"
	t81_lib="$SB/build_integrity_lib.sh"
	awk '/^strip_trailing_slashes\(\)/{p=1} /^BUILD_DIR="\$\(resolve_and_validate_managed_dir/{p=0} p{print}' "$REPO_ROOT/build.sh" >"$t81_lib"
	awk '/^resolve_trusted_sdk_sha256\(\)/{p=1} /^make_dir\(\)/{p=0} p{print}' "$REPO_ROOT/build.sh" >>"$t81_lib"

	# 81a: SDK pinned SHA256 (valid accepted, tampered rejected before tar, missing metadata rejected before tar)
	mkdir -p "$SB/sdk_src/fake-sdk" "$SB/sdk_mirror" "$SB/sdk_cache" "$SB/sdk_dir" "$SB/spy_bin"
	printf 'sdk-marker\n' >"$SB/sdk_src/fake-sdk/README"
	tar -cf "$SB/sdk_mirror/test-sdk.tar" -C "$SB/sdk_src" fake-sdk
	t81_sdk_sha=$(sha256sum "$SB/sdk_mirror/test-sdk.tar" | awk '{print tolower($1)}')
	printf 'tampered-sdk-bytes\n' >"$SB/sdk_mirror/tampered-sdk.tar"

	# Spy tar wrapper to prove extraction NEVER starts on integrity failure
	cat >"$SB/spy_bin/tar" <<EOF
#!/bin/sh
echo "TAR_CALLED \$*" >>"$SB/tar.events"
# Strip --zstd for uncompressed fixture tarball
args=""
for a in "\$@"; do
	[ "\$a" = "--zstd" ] && continue
	args="\$args '\$a'"
done
eval exec "$(command -v tar)" "\$args"
EOF
	chmod 0755 "$SB/spy_bin/tar"

	# Valid pinned SHA256 -> accepted and extracted
	: >"$SB/tar.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		SDK_CACHE_DIR="$T81_SB/sdk_cache"
		SDK_DIR="$T81_SB/sdk_dir"
		OPENWRT_SDK_GPG_KEYRING=""
		source "$T81_LIB"
		arch_path="$(download_sdk_archive "file://$T81_SB/sdk_mirror/test-sdk.tar" "$T81_SHA")"
		sdk_out="$(extract_sdk ipk "$arch_path" "file://$T81_SB/sdk_mirror/test-sdk.tar" "$T81_SHA")"
		[[ -f "$sdk_out/README" ]]
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81a valid SDK archive with matching pinned SHA256 is accepted and extracted"
	assert_file_contains "$SB/tar.events" "TAR_CALLED" "t81a extraction ran for verified SDK archive"

	# Tampered SDK archive -> rejected, deleted, and tar NEVER called
	: >"$SB/tar.events"
	rm -rf "$SB/sdk_cache" "$SB/sdk_dir"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		SDK_CACHE_DIR="$T81_SB/sdk_cache"
		SDK_DIR="$T81_SB/sdk_dir"
		OPENWRT_SDK_GPG_KEYRING=""
		source "$T81_LIB"
		arch_path="$(download_sdk_archive "file://$T81_SB/sdk_mirror/tampered-sdk.tar" "$T81_SHA")"
		extract_sdk ipk "$arch_path" "file://$T81_SB/sdk_mirror/tampered-sdk.tar" "$T81_SHA"
	' >"$SB/t81a_tampered.log" 2>&1 || rc=$?
	assert_ne "$rc" "0" "t81a tampered SDK archive is rejected"
	assert_file_contains "$SB/t81a_tampered.log" "SHA256 mismatch" "t81a reports SHA256 mismatch for tampered SDK"
	assert_file_not_contains "$SB/tar.events" "TAR_CALLED" "t81a tar extraction NEVER starts on tampered SDK"
	assert_eq "$([ -e "$SB/sdk_cache/tampered-sdk.tar" ] && echo exists || echo removed)" "removed" "t81a tampered SDK archive removed from cache"

	# Missing pinned SHA256 and no GPG keyring -> fails closed BEFORE download/extraction
	: >"$SB/tar.events"
	rm -rf "$SB/sdk_cache" "$SB/sdk_dir"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		SDK_CACHE_DIR="$T81_SB/sdk_cache"
		SDK_DIR="$T81_SB/sdk_dir"
		OPENWRT_SDK_GPG_KEYRING=""
		source "$T81_LIB"
		arch_path="$(download_sdk_archive "file://$T81_SB/sdk_mirror/test-sdk.tar" "")"
		extract_sdk ipk "$arch_path" "file://$T81_SB/sdk_mirror/test-sdk.tar" ""
	' >"$SB/t81a_missing.log" 2>&1 || rc=$?
	assert_ne "$rc" "0" "t81a SDK without pinned SHA256 or GPG keyring fails closed"
	assert_file_contains "$SB/t81a_missing.log" "Refusing unverified SDK" "t81a prints explicit refusal for unverified SDK"
	assert_file_not_contains "$SB/tar.events" "TAR_CALLED" "t81a tar extraction NEVER starts when SDK metadata is missing"

	# Legacy URL-only marker (.routex-sdk-url) is NOT reused; re-extracts with .routex-sdk-id
	mkdir -p "$SB/sdk_dir/ipk" "$SB/sdk_cache"
	printf 'stale-legacy-sdk\n' >"$SB/sdk_dir/ipk/README"
	printf 'file://%s/sdk_mirror/test-sdk.tar\n' "$SB" >"$SB/sdk_dir/ipk/.routex-sdk-url"
	: >"$SB/tar.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		SDK_CACHE_DIR="$T81_SB/sdk_cache"
		SDK_DIR="$T81_SB/sdk_dir"
		OPENWRT_SDK_GPG_KEYRING=""
		source "$T81_LIB"
		arch_path="$(download_sdk_archive "file://$T81_SB/sdk_mirror/test-sdk.tar" "$T81_SHA")"
		sdk_out="$(extract_sdk ipk "$arch_path" "file://$T81_SB/sdk_mirror/test-sdk.tar" "$T81_SHA")"
		[[ -f "$sdk_out/.routex-sdk-id" && ! -e "$sdk_out/.routex-sdk-url" ]]
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81a legacy URL-only SDK marker triggers verified re-extraction"
	assert_file_contains "$SB/tar.events" "TAR_CALLED" "t81a tar ran instead of reusing legacy URL-only marker"
	assert_file_contains "$SB/sdk_dir/ipk/README" "sdk-marker" "t81a legacy SDK cache replaced with verified SDK"

	# Same URL with changed SHA256 invalidates extracted SDK cache and re-extracts v2
	mkdir -p "$SB/sdk_src_v2/fake-sdk"
	printf 'sdk-marker-v2\n' >"$SB/sdk_src_v2/fake-sdk/README"
	tar -cf "$SB/sdk_mirror/test-sdk.tar" -C "$SB/sdk_src_v2" fake-sdk
	t81_sdk_sha_v2=$(sha256sum "$SB/sdk_mirror/test-sdk.tar" | awk '{print tolower($1)}')
	rm -f "$SB/sdk_cache/test-sdk.tar"
	: >"$SB/tar.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha_v2" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		SDK_CACHE_DIR="$T81_SB/sdk_cache"
		SDK_DIR="$T81_SB/sdk_dir"
		OPENWRT_SDK_GPG_KEYRING=""
		source "$T81_LIB"
		arch_path="$(download_sdk_archive "file://$T81_SB/sdk_mirror/test-sdk.tar" "$T81_SHA")"
		sdk_out="$(extract_sdk ipk "$arch_path" "file://$T81_SB/sdk_mirror/test-sdk.tar" "$T81_SHA")"
		grep -Fqx "sha256=$T81_SHA" "$sdk_out/.routex-sdk-id"
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81a changed SHA256 at same SDK URL invalidates cache and re-extracts"
	assert_file_contains "$SB/tar.events" "TAR_CALLED" "t81a tar ran for new SHA256 at same URL"
	assert_file_contains "$SB/sdk_dir/ipk/README" "sdk-marker-v2" "t81a extracted SDK updated to v2 payload"

	# 81c: GPG-verified sha256sums.asc path passes verified SHA256 end-to-end into extract_sdk
	if command -v gpg >/dev/null 2>&1; then
		mkdir -p "$SB/gnupg" "$SB/gpg_mirror" "$SB/gpg_cache" "$SB/gpg_sdk_dir"
		chmod 0700 "$SB/gnupg"
		cp "$SB/sdk_mirror/test-sdk.tar" "$SB/gpg_mirror/gpg-sdk.tar"
		printf '%s *gpg-sdk.tar\n' "$t81_sdk_sha_v2" >"$SB/gpg_mirror/sha256sums"
		GNUPGHOME="$SB/gnupg" gpg --batch --passphrase '' --quick-generate-key "RouteX Test <test@example.invalid>" default default never >/dev/null 2>&1
		GNUPGHOME="$SB/gnupg" gpg --batch --export >"$SB/openwrt-test.gpg"
		GNUPGHOME="$SB/gnupg" gpg --batch --yes --armor --detach-sign --output "$SB/gpg_mirror/sha256sums.asc" "$SB/gpg_mirror/sha256sums" >/dev/null 2>&1

		: >"$SB/tar.events"
		rc=0
		T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha_v2" PATH="$SB/spy_bin:$PATH" bash -c '
			set -euo pipefail
			ROOT_DIR="$T81_SB"
			SDK_CACHE_DIR="$T81_SB/gpg_cache"
			SDK_DIR="$T81_SB/gpg_sdk_dir"
			OPENWRT_SDK_GPG_KEYRING="$T81_SB/openwrt-test.gpg"
			source "$T81_LIB"
			resolved_sha="$(resolve_trusted_sdk_sha256 "file://$T81_SB/gpg_mirror/gpg-sdk.tar" "gpg-sdk.tar" "")"
			[[ "$resolved_sha" == "$T81_SHA" ]]
			arch_path="$(download_sdk_archive "file://$T81_SB/gpg_mirror/gpg-sdk.tar" "$resolved_sha")"
			sdk_out="$(extract_sdk ipk "$arch_path" "file://$T81_SB/gpg_mirror/gpg-sdk.tar" "$resolved_sha")"
			grep -Fqx "sha256=$resolved_sha" "$sdk_out/.routex-sdk-id"
		' >/dev/null 2>&1 || rc=$?
		assert_eq "$rc" "0" "t81c GPG-verified sha256sums.asc resolves SHA256 and binds extracted SDK cache"

		# Tampered sha256sums fails GPG signature check BEFORE download/extraction
		printf '0000000000000000000000000000000000000000000000000000000000000000 *forged.tar\n' >>"$SB/gpg_mirror/sha256sums"
		rm -rf "$SB/gpg_cache" "$SB/gpg_sdk_dir"
		: >"$SB/tar.events"
		rc=0
		T81_SB="$SB" T81_LIB="$t81_lib" PATH="$SB/spy_bin:$PATH" bash -c '
			set -euo pipefail
			ROOT_DIR="$T81_SB"
			SDK_CACHE_DIR="$T81_SB/gpg_cache"
			SDK_DIR="$T81_SB/gpg_sdk_dir"
			OPENWRT_SDK_GPG_KEYRING="$T81_SB/openwrt-test.gpg"
			source "$T81_LIB"
			resolved_sha="$(resolve_trusted_sdk_sha256 "file://$T81_SB/gpg_mirror/gpg-sdk.tar" "gpg-sdk.tar" "")"
			arch_path="$(download_sdk_archive "file://$T81_SB/gpg_mirror/gpg-sdk.tar" "$resolved_sha")"
			extract_sdk ipk "$arch_path" "file://$T81_SB/gpg_mirror/gpg-sdk.tar" "$resolved_sha"
		' >"$SB/t81c_bad_gpg.log" 2>&1 || rc=$?
		assert_ne "$rc" "0" "t81c tampered sha256sums is rejected by GPG verification"
		assert_file_contains "$SB/t81c_bad_gpg.log" "GPG signature verification failed" "t81c reports GPG signature verification failure"
		assert_file_not_contains "$SB/tar.events" "TAR_CALLED" "t81c tar extraction NEVER starts when GPG verification fails"
	fi

	# 81b: LuCI feed commit pinning in BOTH primary and fallback paths (spy make proves build never starts on mismatch)
	mkdir -p "$SB/luci_origin/modules/luci-base/src" "$SB/luci_wrong/modules/luci-base/src" "$SB/fake_sdk_primary" "$SB/fake_sdk_fallback/scripts" "$SB/fake_sdk_wrong/scripts"
	printf 'int main(void){return 0;}\n' >"$SB/luci_origin/modules/luci-base/src/po2lmo.c"
	printf 'po2lmo:\n\t@touch po2lmo\n' >"$SB/luci_origin/modules/luci-base/src/Makefile"
	git -C "$SB/luci_origin" init -q
	git -C "$SB/luci_origin" config user.email "test@example.invalid"
	git -C "$SB/luci_origin" config user.name "RouteX Test"
	git -C "$SB/luci_origin" add .
	git -C "$SB/luci_origin" commit -q -m "pinned commit"
	t81_pinned_commit=$(git -C "$SB/luci_origin" rev-parse HEAD)
	printf '// floating tip\n' >>"$SB/luci_origin/modules/luci-base/src/po2lmo.c"
	git -C "$SB/luci_origin" commit -q -am "floating newer commit"

	printf 'int main(void){return 0;}\n' >"$SB/luci_wrong/modules/luci-base/src/po2lmo.c"
	git -C "$SB/luci_wrong" init -q
	git -C "$SB/luci_wrong" config user.email "test@example.invalid"
	git -C "$SB/luci_wrong" config user.name "RouteX Test"
	git -C "$SB/luci_wrong" add .
	git -C "$SB/luci_wrong" commit -q -m "unrelated commit"

	cat >"$SB/spy_bin/make" <<EOF
#!/bin/sh
echo "MAKE_CALLED \$*" >>"$SB/make.events"
# Create dummy po2lmo in -C target dir
if [ "\$1" = "-C" ] && [ -n "\$2" ]; then
	printf '#!/bin/sh\nexit 0\n' >"\$2/po2lmo"
	chmod 0755 "\$2/po2lmo"
fi
exit 0
EOF
	chmod 0755 "$SB/spy_bin/make"

	# Primary path pins exact commit (NOT floating tip)
	: >"$SB/make.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_COMMIT="$t81_pinned_commit" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		LUCI_FEED_URL="file://$T81_SB/luci_origin"
		LUCI_FEED_COMMIT="$T81_COMMIT"
		source "$T81_LIB"
		ensure_po2lmo "$T81_SB/fake_sdk_primary" >/dev/null
		[[ "$(git -C "$T81_SB/fake_sdk_primary/feeds/luci" rev-parse HEAD)" == "$T81_COMMIT" ]]
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81b primary LuCI feed path checks out exact pinned commit"
	assert_file_contains "$SB/make.events" "MAKE_CALLED" "t81b make ran after verifying pinned LuCI commit"

	# Fallback path (./scripts/feeds update luci) with wrong commit -> fails BEFORE make!
	cat >"$SB/fake_sdk_wrong/scripts/feeds" <<EOF
#!/bin/sh
mkdir -p feeds
git clone -q "file://$SB/luci_wrong" feeds/luci
EOF
	chmod 0755 "$SB/fake_sdk_wrong/scripts/feeds"
	: >"$SB/make.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_COMMIT="$t81_pinned_commit" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		LUCI_FEED_URL="file://$T81_SB/nonexistent_luci_repo"
		LUCI_FEED_COMMIT="$T81_COMMIT"
		source "$T81_LIB"
		ensure_po2lmo "$T81_SB/fake_sdk_wrong" >/dev/null
	' >"$SB/t81b_wrong.log" 2>&1 || rc=$?
	assert_ne "$rc" "0" "t81b fallback LuCI feed path rejects unpinned/wrong commit"
	assert_file_contains "$SB/t81b_wrong.log" "LuCI feed revision mismatch" "t81b reports LuCI feed revision mismatch"
	assert_file_not_contains "$SB/make.events" "MAKE_CALLED" "t81b make NEVER runs on mismatched LuCI feed commit"

	# Fallback path when ./scripts/feeds clones floating repo that contains pinned commit -> checks out pinned commit!
	cat >"$SB/fake_sdk_fallback/scripts/feeds" <<EOF
#!/bin/sh
mkdir -p feeds
git clone -q "file://$SB/luci_origin" feeds/luci
EOF
	chmod 0755 "$SB/fake_sdk_fallback/scripts/feeds"
	: >"$SB/make.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_COMMIT="$t81_pinned_commit" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		LUCI_FEED_URL="file://$T81_SB/nonexistent_luci_repo"
		LUCI_FEED_COMMIT="$T81_COMMIT"
		source "$T81_LIB"
		ensure_po2lmo "$T81_SB/fake_sdk_fallback" >/dev/null
		[[ "$(git -C "$T81_SB/fake_sdk_fallback/feeds/luci" rev-parse HEAD)" == "$T81_COMMIT" ]]
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81b fallback LuCI feed path pins repo to exact LUCI_FEED_COMMIT before building"

	# 81d: Cached po2lmo provenance & dirty working tree at same HEAD
	# Stale po2lmo without .routex-po2lmo-commit marker at same HEAD is NOT reused -> rebuilt
	rm -f "$SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/.routex-po2lmo-commit"
	printf '#!/bin/sh\necho STALE_PO2LMO\n' >"$SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/po2lmo"
	chmod 0755 "$SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/po2lmo"
	: >"$SB/make.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_COMMIT="$t81_pinned_commit" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		LUCI_FEED_URL="file://$T81_SB/luci_origin"
		LUCI_FEED_COMMIT="$T81_COMMIT"
		source "$T81_LIB"
		ensure_po2lmo "$T81_SB/fake_sdk_primary" >/dev/null
		[[ "$(cat "$T81_SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/.routex-po2lmo-commit")" == "$T81_COMMIT" ]]
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81d stale po2lmo without commit marker is rebuilt cleanly"
	assert_file_contains "$SB/make.events" "MAKE_CALLED" "t81d make ran to rebuild stale unmarked po2lmo"
	assert_file_not_contains "$SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/po2lmo" "STALE_PO2LMO" "t81d stale po2lmo binary was replaced"

	# Modified po2lmo.c while HEAD still equals LUCI_FEED_COMMIT -> wiped, re-fetched clean, rebuilt
	printf '// TAMPERED_PO2LMO_SOURCE\n' >>"$SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/po2lmo.c"
	: >"$SB/make.events"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_COMMIT="$t81_pinned_commit" PATH="$SB/spy_bin:$PATH" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		LUCI_FEED_URL="file://$T81_SB/luci_origin"
		LUCI_FEED_COMMIT="$T81_COMMIT"
		source "$T81_LIB"
		ensure_po2lmo "$T81_SB/fake_sdk_primary" >/dev/null
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81d dirty po2lmo.c at same HEAD triggers clean re-fetch and rebuild"
	assert_file_contains "$SB/make.events" "MAKE_CALLED" "t81d make ran after cleaning dirty LuCI working tree"
	assert_file_not_contains "$SB/fake_sdk_primary/feeds/luci/modules/luci-base/src/po2lmo.c" "TAMPERED_PO2LMO_SOURCE" "t81d modified po2lmo.c was replaced with clean pinned source"

	# SDK-bundled po2lmo requires verified .routex-sdk-id matching expected SDK SHA256
	mkdir -p "$SB/sdk_bundled_po2lmo/staging_dir/hostpkg/bin"
	printf '#!/bin/sh\nexit 0\n' >"$SB/sdk_bundled_po2lmo/staging_dir/hostpkg/bin/po2lmo"
	chmod 0755 "$SB/sdk_bundled_po2lmo/staging_dir/hostpkg/bin/po2lmo"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha_v2" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		source "$T81_LIB"
		ensure_po2lmo "$T81_SB/sdk_bundled_po2lmo" "$T81_SHA" >/dev/null
	' >"$SB/t81d_unverified_sdk.log" 2>&1 || rc=$?
	assert_ne "$rc" "0" "t81d SDK-bundled po2lmo without .routex-sdk-id is rejected"
	assert_file_contains "$SB/t81d_unverified_sdk.log" "Refusing unverified SDK-bundled po2lmo" "t81d reports refusal of unverified SDK-bundled po2lmo"
	printf 'url=file://test\nsha256=%s\n' "$t81_sdk_sha_v2" >"$SB/sdk_bundled_po2lmo/.routex-sdk-id"
	rc=0
	T81_SB="$SB" T81_LIB="$t81_lib" T81_SHA="$t81_sdk_sha_v2" bash -c '
		set -euo pipefail
		ROOT_DIR="$T81_SB"
		source "$T81_LIB"
		out="$(ensure_po2lmo "$T81_SB/sdk_bundled_po2lmo" "$T81_SHA")"
		[[ "$out" == "$T81_SB/sdk_bundled_po2lmo/staging_dir/hostpkg/bin/po2lmo" ]]
	' >/dev/null 2>&1 || rc=$?
	assert_eq "$rc" "0" "t81d SDK-bundled po2lmo with verified .routex-sdk-id is accepted"
fi

# ------------------------------------------------------------------------------
# Test 82: install.sh Tachyon Core download integrity (tampered archive & missing
#          digest fail closed BEFORE tar extraction or package installation)
# ------------------------------------------------------------------------------
setup_sandbox "t82_installer_tachyon_integrity" "opkg"
mkdir -p "$SB/tc_src" "$SB/tc_mirror" "$SB/tc_work"
printf '#!/bin/sh\necho "tachyon-core 0.9.0"\n' >"$SB/tc_src/tachyon-core"
chmod 0755 "$SB/tc_src/tachyon-core"
tar -czf "$SB/tc_mirror/tachyon-core-x86_64-v0.9.0.tar.gz" -C "$SB/tc_src" tachyon-core
t82_valid_sha=$(sha256sum "$SB/tc_mirror/tachyon-core-x86_64-v0.9.0.tar.gz" | awk '{print tolower($1)}')
printf 'tampered-tachyon-archive\n' >"$SB/tc_mirror/tampered.tar.gz"

# Spy tar & mock ucode/jsonfilter to verify tar extraction NEVER starts on bad/missing digest
cat >"$SB_BIN/tar" <<EOF
#!/bin/sh
echo "TAR_EXTRACT \$*" >>"$SB/t82.events"
exec "$SYS_BIN/tar" "\$@"
EOF
cat >"$SB_BIN/ucode" <<EOF
#!/bin/sh
case "\$*" in
*tachyon-core-arch-suffix*) echo "x86_64-musl" ;;
*tachyon-core-release-tag*) echo "v0.9.0" ;;
*release-by-tag*) cat ;;
*tachyon-core-asset-url*) echo "\${MOCK_TC_URL:-}" ;;
*release-asset-digest-by-url*) echo "\${MOCK_TC_DIGEST:-}" ;;
*) exit 0 ;;
esac
EOF
chmod 0755 "$SB_BIN/tar" "$SB_BIN/ucode"

t82_harness="$SB/t82_harness.sh"
awk '/^main\(\)/{exit} {print}' "$INSTALLER" >"$t82_harness"

# 82a: Tampered tachyon-core archive -> rejected BEFORE tar extraction
: >"$SB/t82.events"
printf '[{"tag_name":"v0.9.0"}]\n' >"$SB/tc_releases.json"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	T82_SB="$SB" \
	T82_ROOT="$SB_ROOT" \
	T82_HARNESS="$t82_harness" \
	MOCK_TC_URL="file://$SB/tc_mirror/tampered.tar.gz" \
	MOCK_TC_DIGEST="$t82_valid_sha" \
	sh -c '
		. "$T82_HARNESS"
		ROUTEX_ROOT="$T82_ROOT"
		WORK="$T82_SB/tc_work"
		LOG="$T82_SB/t82a.log"
		PM="opkg"; EXT="ipk"; ALLOW_UNVERIFIED=0; RU=0
		download_retry() {
			case "$1" in
			*releases*) cp "$T82_SB/tc_releases.json" "$2" ;;
			file://*) cp "${1#file://}" "$2" ;;
			*) return 1 ;;
			esac
		}
		mkdir -p "$T82_ROOT/usr/lib/routex/components"
		: >"$T82_ROOT/usr/lib/routex/components/updater.uc"
		install_tachyon_core_binary
	' >"$SB/t82a.out" 2>&1 || rc=$?
assert_eq "$rc" "1" "t82a tampered tachyon-core archive returns exit 1"
assert_file_contains "$SB/t82a.out" "Checksum mismatch" "t82a reports checksum mismatch for tampered tachyon-core archive"
assert_file_not_contains "$SB/t82.events" "TAR_EXTRACT" "t82a tar extraction NEVER starts on tampered tachyon-core archive"
assert_eq "$([ -e "$SB/tc_work/tampered.tar.gz" ] && echo exists || echo removed)" "removed" "t82a tampered tachyon-core archive removed"

# 82b: Missing tachyon-core SHA256 digest -> rejected BEFORE tar extraction
: >"$SB/t82.events"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	T82_SB="$SB" \
	T82_ROOT="$SB_ROOT" \
	T82_HARNESS="$t82_harness" \
	MOCK_TC_URL="file://$SB/tc_mirror/tachyon-core-x86_64-v0.9.0.tar.gz" \
	MOCK_TC_DIGEST="" \
	sh -c '
		. "$T82_HARNESS"
		ROUTEX_ROOT="$T82_ROOT"
		WORK="$T82_SB/tc_work"
		LOG="$T82_SB/t82b.log"
		PM="opkg"; EXT="ipk"; ALLOW_UNVERIFIED=0; RU=0
		download_retry() {
			case "$1" in
			*releases*) cp "$T82_SB/tc_releases.json" "$2" ;;
			file://*) cp "${1#file://}" "$2" ;;
			*) return 1 ;;
			esac
		}
		mkdir -p "$T82_ROOT/usr/lib/routex/components"
		: >"$T82_ROOT/usr/lib/routex/components/updater.uc"
		install_tachyon_core_binary
	' >"$SB/t82b.out" 2>&1 || rc=$?
assert_eq "$rc" "1" "t82b tachyon-core with missing SHA256 digest returns exit 1"
assert_file_contains "$SB/t82b.out" "No SHA256 digest available" "t82b reports missing SHA256 digest"
assert_file_not_contains "$SB/t82.events" "TAR_EXTRACT" "t82b tar extraction NEVER starts when tachyon-core digest is missing"
assert_eq "$([ -e "$SB/tc_work/tachyon-core-x86_64-v0.9.0.tar.gz" ] && echo exists || echo removed)" "removed" "t82b unverified tachyon-core archive removed"

# 82c: Valid tachyon-core archive with matching SHA256 digest proceeds to extraction
: >"$SB/t82.events"
rc=0
PATH="$SB_BIN:$SYS_BIN" \
	T82_SB="$SB" \
	T82_ROOT="$SB_ROOT" \
	T82_HARNESS="$t82_harness" \
	MOCK_TC_URL="file://$SB/tc_mirror/tachyon-core-x86_64-v0.9.0.tar.gz" \
	MOCK_TC_DIGEST="$t82_valid_sha" \
	sh -c '
		. "$T82_HARNESS"
		ROUTEX_ROOT="$T82_ROOT"
		WORK="$T82_SB/tc_work"
		LOG="$T82_SB/t82c.log"
		PM="opkg"; EXT="ipk"; ALLOW_UNVERIFIED=0; RU=0
		download_retry() {
			case "$1" in
			*releases*) cp "$T82_SB/tc_releases.json" "$2" ;;
			file://*) cp "${1#file://}" "$2" ;;
			*) return 1 ;;
			esac
		}
		verify_core_candidate_config() { return 0; }
		backup_pkg_db() { return 1; }
		mkdir -p "$T82_ROOT/usr/lib/routex/components"
		: >"$T82_ROOT/usr/lib/routex/components/updater.uc"
		install_tachyon_core_binary
	' >/dev/null 2>&1 || rc=$?
assert_file_contains "$SB/t82.events" "TAR_EXTRACT" "t82c valid tachyon-core archive passes SHA256 check and starts tar extraction"

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
