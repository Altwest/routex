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
for tool in sh awk sed grep sha256sum openssl mktemp rm cp mv mkdir cat chmod tee tr sleep find head tail cut printf kill; do
	tool_path=$(command -v "$tool" 2>/dev/null || true)
	if [ -n "$tool_path" ] && [ -x "$tool_path" ]; then
		ln -sf "$tool_path" "$SYS_BIN/$tool"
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

	# Fake release artifacts + valid SHA256SUMS
	printf '{"version":"3.2.7"}\n' >"$SB_MIRROR/Altwest/routex/releases/latest/download/release.json"
	printf 'routex-3.2.7-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/routex_3.2.7.$SB_EXT"
	printf 'luci-app-routex-3.2.7-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/luci-app-routex_3.2.7.$SB_EXT"
	printf 'luci-i18n-routex-ru-3.2.7-payload\n' >"$SB_MIRROR/Altwest/routex/releases/download/3.2.7/luci-i18n-routex-ru_3.2.7.$SB_EXT"

	(
		cd "$SB_MIRROR/Altwest/routex/releases/download/3.2.7"
		sha256sum "routex_3.2.7.$SB_EXT" "luci-app-routex_3.2.7.$SB_EXT" "luci-i18n-routex-ru_3.2.7.$SB_EXT" >SHA256SUMS
	)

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
	exit 0
	;;
update)
	exit 0
	;;
add)
	if [ "${MOCK_PM_FAIL:-0}" = 1 ]; then
		echo "ERROR: simulated apk failure" >&2
		exit 1
	fi
	# Simulate OpenWrt apk requiring --allow-untrusted for local unsigned packages
	case "$*" in
	*--allow-untrusted*)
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
MOCK_ROUTEX_RESTART_FAIL=1 run_installer >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "4" "RouteX restart failure during Trafira migration returns exit code 4"
assert_file_contains "$SB_EVENTS" "trafira_init:enable" "Rollback re-enables Trafira autostart"
assert_file_contains "$SB_EVENTS" "trafira_init:start" "Rollback restarts Trafira service"
assert_file_not_contains "$SB_EVENTS" "opkg_remove:trafira" "Trafira packages are kept when RouteX restart fails"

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
# Test 12: Active lock PID blocks concurrent installer; stale lock PID is recovered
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

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
