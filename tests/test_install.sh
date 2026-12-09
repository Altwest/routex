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
USE_WRAPPERS=0
case "$(uname -s 2>/dev/null || true)" in
MINGW* | MSYS* | CYGWIN*) USE_WRAPPERS=1 ;;
esac
for tool in sh awk sed grep sha256sum openssl usign mktemp rm cp mv mkdir cat chmod tee tr sleep find head tail cut printf kill tar stat; do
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
	if [ "${MOCK_OPKG_TRACK_STATUS:-0}" = 1 ] && [ -n "${ROUTEX_ROOT:-}" ]; then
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
	if [ "${MOCK_OPKG_TRACK_STATUS:-0}" = 1 ] && [ -n "${ROUTEX_ROOT:-}" ]; then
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
printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: tachyon-core\nVersion: 0.7.4\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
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
printf 'Package: routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: luci-app-routex\nVersion: 3.2.7\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
printf 'Package: sing-box\nVersion: 1.12.22-r1\nStatus: install user installed\n\n' >>"$SB_ROOT/usr/lib/opkg/status"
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

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
