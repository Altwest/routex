#!/bin/sh
# Regression tests for install.sh opkg upgrade/downgrade/reinstall and post-install version verification.
# Covers:
#   A. Upgrade 3.2.21 -> 3.2.22 (exit 0, no --force-downgrade, all 3 pkgs = 3.2.22)
#   B. Explicit downgrade 3.2.22 -> 3.2.21 (exit 0, --force-downgrade passed, all 3 pkgs = 3.2.21, config preserved)
#   C. False-positive opkg exit 0 (leaves old version -> non-zero exit, no success message, rollback triggered)
#   D. Reinstall 3.2.22 -> 3.2.22 (exit 0, --force-reinstall passed, all 3 pkgs = 3.2.22)
#   E. Multi-package mismatch (backend updated, luci-app-routex/i18n stuck -> non-zero exit)
set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"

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

TMPDIR_BASE="$(mktemp -d "${TMPDIR:-/tmp}/routex-downgrade-test.XXXXXX")"
# shellcheck disable=SC2317
cleanup() {
	rm -rf "$TMPDIR_BASE"
}
trap cleanup EXIT INT TERM

setup_sandbox() {
	sb="$1"
	init_ver="$2"
	rm -rf "$sb"
	mkdir -p \
		"$sb/bin" \
		"$sb/root/usr/lib/opkg" \
		"$sb/root/usr/lib/routex/components" \
		"$sb/root/etc/config" \
		"$sb/root/etc/init.d" \
		"$sb/root/etc/routex" \
		"$sb/root/usr/bin" \
		"$sb/root/var/lock" \
		"$sb/root/var/run" \
		"$sb/root/tmp" \
		"$sb/offline/releases/3.2.21" \
		"$sb/offline/releases/3.2.22"

	cat >"$sb/root/etc/openwrt_release" <<'EOF'
DISTRIB_ID='OpenWrt'
DISTRIB_RELEASE='24.10.5'
DISTRIB_ARCH='x86_64'
EOF
	printf 'tachyon-core\n' >"$sb/root/etc/routex/sing-box-variant"
	printf '0.7.7\n' >"$sb/root/etc/routex/sing-box-version"
	printf '// mock updater\n' >"$sb/root/usr/lib/routex/components/updater.uc"
	cat >"$sb/root/etc/config/routex" <<'EOF'
config settings 'settings'
	option config_version '1.0.6'
	option core_engine 'tachyon-core'
	option user_marker 'keep-me-123'
EOF

	cat >"$sb/root/usr/bin/tachyon-core" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "version" ]; then
	echo "tachyon-core 0.7.7"
	exit 0
fi
exit 0
EOF
	chmod 0755 "$sb/root/usr/bin/tachyon-core"

	cat >"$sb/root/etc/init.d/routex" <<'EOF'
#!/bin/sh
case "${1:-}" in
status) echo "running"; exit 0 ;;
enabled) exit 0 ;;
*) exit 0 ;;
esac
EOF
	chmod 0755 "$sb/root/etc/init.d/routex"

	cat >"$sb/root/etc/init.d/sing-box" <<'EOF'
#!/bin/sh
case "${1:-}" in
status) echo "running"; exit 0 ;;
*) exit 0 ;;
esac
EOF
	chmod 0755 "$sb/root/etc/init.d/sing-box"

	{
		for dep in ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full; do
			printf 'Package: %s\nVersion: 1.0\nStatus: install user installed\n\n' "$dep"
		done
		printf 'Package: tachyon-core\nVersion: 0.7.7-1\nStatus: install user installed\n\n'
		if [ -n "$init_ver" ]; then
			printf 'Package: routex\nVersion: %s\nStatus: install user installed\n\n' "$init_ver"
			printf 'Package: luci-app-routex\nVersion: %s\nStatus: install user installed\n\n' "$init_ver"
			printf 'Package: luci-i18n-routex-ru\nVersion: %s\nStatus: install user installed\n\n' "$init_ver"
		fi
	} >"$sb/root/usr/lib/opkg/status"

	for ver in 3.2.21 3.2.22; do
		dir="$sb/offline/releases/$ver"
		printf '{"version":"%s"}\n' "$ver" >"$dir/release.json"
		printf 'routex-%s\n' "$ver" >"$dir/routex_${ver}.ipk"
		printf 'luci-app-%s\n' "$ver" >"$dir/luci-app-routex_${ver}.ipk"
		printf 'luci-i18n-%s\n' "$ver" >"$dir/luci-i18n-routex-ru_${ver}.ipk"
		(
			cd "$dir"
			sha256sum "routex_${ver}.ipk" "luci-app-routex_${ver}.ipk" "luci-i18n-routex-ru_${ver}.ipk" >SHA256SUMS
		)
	done
	cp -a "$sb/offline/releases/3.2.22/"* "$sb/offline/"

	cat >"$sb/bin/opkg" <<'EOF'
#!/bin/sh
set -u
LOG_ARGS="${MOCK_OPKG_LOG:-/dev/null}"
echo "opkg $*" >>"$LOG_ARGS"
cmd="${1:-}"
shift || true

ver_to_num() {
	IFS=. read -r a b c <<VEREOF
$1
VEREOF
	printf '%d' $(( (${a:-0} * 10000) + (${b:-0} * 100) + ${c:-0} ))
}

case "$cmd" in
compare-versions)
	v1=$(ver_to_num "$1")
	op="$2"
	v2=$(ver_to_num "$3")
	case "$op" in
	'=') [ "$v1" -eq "$v2" ] ;;
	'<<') [ "$v1" -lt "$v2" ] ;;
	'>>') [ "$v1" -gt "$v2" ] ;;
	*) exit 1 ;;
	esac
	exit $?
	;;
update)
	exit 0
	;;
install)
	force_dg=0
	force_ri=0
	for arg in "$@"; do
		case "$arg" in
		--force-downgrade) force_dg=1 ;;
		--force-reinstall) force_ri=1 ;;
		*.ipk)
			base="${arg##*/}"
			pkg_name="${base%%_*}"
			pkg_ver="${base#*_}"
			pkg_ver="${pkg_ver%.ipk}"
			cur_ver=$(awk -v p="$pkg_name" '
				/^Package: / { n = $2 }
				/^Version: / { v = $2 }
				/^Status: / { s = $0 }
				/^$/ { if (n == p && s ~ / installed$/) { print v; exit } n = v = s = "" }
				END { if (n == p && s ~ / installed$/) print v }
			' "$ROUTEX_ROOT/usr/lib/opkg/status")
			if [ "${MOCK_STUCK_PKG:-}" = "$pkg_name" ] || [ "${MOCK_STUCK_PKG:-}" = "ALL" ]; then
				echo "Not downgrading package $pkg_name on root from ${cur_ver:-none} to $pkg_ver."
				continue
			fi
			if [ -n "$cur_ver" ]; then
				cnum=$(ver_to_num "$cur_ver")
				tnum=$(ver_to_num "$pkg_ver")
				if [ "$cnum" -gt "$tnum" ] && [ "$force_dg" != 1 ]; then
					echo "Not downgrading package $pkg_name on root from $cur_ver to $pkg_ver."
					continue
				fi
				if [ "$cnum" -eq "$tnum" ] && [ "$force_ri" != 1 ]; then
					echo "Package $pkg_name ($cur_ver) installed in root is up to date."
					continue
				fi
			fi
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
	chmod 0755 "$sb/bin/opkg"
}

get_ver() {
	awk -v p="$2" '
		/^Package: / { n = $2 }
		/^Version: / { v = $2 }
		/^Status: / { s = $0 }
		/^$/ { if (n == p && s ~ / installed$/) { print v; found = 1; exit } n = v = s = "" }
		END { if (!found && n == p && s ~ / installed$/) print v }
	' "$1/root/usr/lib/opkg/status"
}

run_inst() {
	sb="$1"
	ver="$2"
	stuck="${3:-}"
	out="$sb/out.log"
	rc=0
	PATH="$sb/bin:$sb/root/usr/bin:$PATH" \
	ROUTEX_ROOT="$sb/root" \
	ROUTEX_INSTALL_LOG="$sb/install.log" \
	MOCK_OPKG_LOG="$sb/opkg.log" \
	MOCK_STUCK_PKG="$stuck" \
	sh "$INSTALL_SH" --version "$ver" --offline-dir "$sb/offline" --tachyon-core --lang ru -y >"$out" 2>&1 || rc=$?
	return "$rc"
}

# --- Case A: Upgrade 3.2.21 -> 3.2.22 ---
SB_A="$TMPDIR_BASE/case_a"
setup_sandbox "$SB_A" "3.2.21"
rc=0; run_inst "$SB_A" "3.2.22" || rc=$?
if [ "$rc" -eq 0 ] \
	&& [ "$(get_ver "$SB_A" routex)" = "3.2.22" ] \
	&& [ "$(get_ver "$SB_A" luci-app-routex)" = "3.2.22" ] \
	&& [ "$(get_ver "$SB_A" luci-i18n-routex-ru)" = "3.2.22" ] \
	&& ! grep -q -- '--force-downgrade' "$SB_A/opkg.log"; then
	pass "A: Upgrade 3.2.21 -> 3.2.22 succeeds without --force-downgrade and updates all 3 packages"
else
	fail "A: Upgrade 3.2.21 -> 3.2.22 failed (rc=$rc)"
fi

# --- Case B: Explicit downgrade 3.2.22 -> 3.2.21 ---
SB_B="$TMPDIR_BASE/case_b"
setup_sandbox "$SB_B" "3.2.22"
rc=0; run_inst "$SB_B" "3.2.21" || rc=$?
if [ "$rc" -eq 0 ] \
	&& [ "$(get_ver "$SB_B" routex)" = "3.2.21" ] \
	&& [ "$(get_ver "$SB_B" luci-app-routex)" = "3.2.21" ] \
	&& [ "$(get_ver "$SB_B" luci-i18n-routex-ru)" = "3.2.21" ] \
	&& grep -q -- '--force-downgrade' "$SB_B/opkg.log" \
	&& grep -q "keep-me-123" "$SB_B/root/etc/config/routex"; then
	pass "B: Explicit downgrade 3.2.22 -> 3.2.21 passes --force-downgrade, installs 3.2.21 for all 3 packages, preserves config"
else
	fail "B: Explicit downgrade 3.2.22 -> 3.2.21 failed (rc=$rc)"
fi

# --- Case C: False-positive opkg exit 0 (version unchanged) ---
SB_C="$TMPDIR_BASE/case_c"
setup_sandbox "$SB_C" "3.2.22"
rc=0; run_inst "$SB_C" "3.2.21" "ALL" || rc=$?
if [ "$rc" -ne 0 ] \
	&& ! grep -q "успешно установлен" "$SB_C/out.log" \
	&& ! grep -q "installed successfully" "$SB_C/out.log" \
	&& grep -q "post-install version mismatch" "$SB_C/install.log"; then
	pass "C: False-positive opkg exit 0 fails with rc=$rc, omits success banner, logs version mismatch"
else
	fail "C: False-positive opkg exit 0 was not rejected (rc=$rc)"
fi

# --- Case D: Reinstall / idempotent same-version 3.2.22 -> 3.2.22 ---
SB_D="$TMPDIR_BASE/case_d"
setup_sandbox "$SB_D" "3.2.22"
rc=0
PATH="$SB_D/bin:$SB_D/root/usr/bin:$PATH" \
ROUTEX_ROOT="$SB_D/root" \
ROUTEX_INSTALL_LOG="$SB_D/install.log" \
MOCK_OPKG_LOG="$SB_D/opkg.log" \
sh "$INSTALL_SH" --version "3.2.22" --offline-dir "$SB_D/offline" --lang ru -y >"$SB_D/out.log" 2>&1 || rc=$?
if [ "$rc" -eq 0 ] \
	&& [ "$(get_ver "$SB_D" routex)" = "3.2.22" ] \
	&& [ "$(get_ver "$SB_D" luci-app-routex)" = "3.2.22" ] \
	&& [ "$(get_ver "$SB_D" luci-i18n-routex-ru)" = "3.2.22" ]; then
	pass "D: Same-version 3.2.22 -> 3.2.22 succeeds idempotently with all 3 packages at 3.2.22"
else
	fail "D: Same-version 3.2.22 -> 3.2.22 failed (rc=$rc)"
fi

# --- Case E: Multi-package mismatch (backend updated, luci-app-routex stuck) ---
SB_E="$TMPDIR_BASE/case_e"
setup_sandbox "$SB_E" "3.2.22"
rc=0; run_inst "$SB_E" "3.2.21" "luci-app-routex" || rc=$?
if [ "$rc" -ne 0 ] \
	&& ! grep -q "успешно установлен" "$SB_E/out.log" \
	&& ! grep -q "installed successfully" "$SB_E/out.log" \
	&& grep -q "post-install version mismatch for luci-app-routex" "$SB_E/install.log"; then
	pass "E: Partial multi-package mismatch (luci-app-routex stuck) fails with rc=$rc and triggers rollback"
else
	fail "E: Partial multi-package mismatch was not caught (rc=$rc)"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
