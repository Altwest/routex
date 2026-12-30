#!/bin/sh
# shellcheck shell=dash
# Regression tests for modular install/*.sh library & install.sh (Task 16).
# Covers all 20 required installer scenarios on host (dash) and OpenWrt (BusyBox ash).

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
MOD_DIR="${ROUTEX_INSTALL_MODULES_DIR:-$REPO_ROOT/install}"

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

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-inst-mod.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

# ---------------------------------------------------------------------------
# 0. Syntax check & load all 13 install/*.sh modules
# ---------------------------------------------------------------------------
syntax_ok=1
for mod in \
	output.sh \
	cli.sh \
	checksum.sh \
	release.sh \
	opkg_backend.sh \
	apk_backend.sh \
	package_backend.sh \
	backup.sh \
	verify.sh \
	rollback.sh \
	migration.sh \
	core.sh \
	components.sh; do
	if [ ! -f "$MOD_DIR/$mod" ] || ! sh -n "$MOD_DIR/$mod"; then
		syntax_ok=0
	fi
done
if [ "$syntax_ok" -eq 1 ]; then
	pass "0a. All 13 install/*.sh modules exist and pass sh -n"
else
	fail "0a. Module syntax check failed"
fi

# Source all modules in order
for mod in \
	output.sh \
	cli.sh \
	checksum.sh \
	release.sh \
	opkg_backend.sh \
	apk_backend.sh \
	package_backend.sh \
	backup.sh \
	verify.sh \
	rollback.sh \
	migration.sh \
	core.sh \
	components.sh; do
	# shellcheck source=/dev/null
	. "$MOD_DIR/$mod"
done
pass "0b. All 13 install/*.sh modules sourced cleanly"

# ---------------------------------------------------------------------------
# Mock opkg / apk environment for deterministic scenario verification
# ---------------------------------------------------------------------------
MOCK_BIN="$TMP_ROOT/bin"
MOCK_STATE="$TMP_ROOT/state"
mkdir -p "$MOCK_BIN" "$MOCK_STATE"
export ROUTEX_OPKG_STATUS_FILE="$MOCK_STATE/opkg.status"
: >"$ROUTEX_OPKG_STATUS_FILE"

cat >"$MOCK_BIN/opkg" <<'EOF'
#!/bin/sh
set -eu
STATE="${MOCK_STATE:?}"
STATUS="${ROUTEX_OPKG_STATUS_FILE:?}"
LOG="$STATE/opkg.log"
printf '%s\n' "$*" >>"$LOG"
if [ -f "$STATE/opkg.fail" ]; then
	printf 'Collected errors:\n * opkg_install_cmd: Failed\n' >&2
	exit 255
fi
cmd="${1:-}"
shift || true
case "$cmd" in
	install)
		file=""
		for arg in "$@"; do
			case "$arg" in
				-*) ;;
				*) file="$arg" ;;
			esac
		done
		base="$(basename "$file")"
		pkg="${base%%_*}"
		rest="${base#*_}"
		ver="${rest%.ipk}"
		if [ -f "$STATE/postinst.fail" ]; then
			printf 'postinst script failed for %s\n' "$pkg" >&2
			exit 1
		fi
		awk -v p="$pkg" '
			BEGIN { skip = 0 }
			$1 == "Package:" { skip = ($2 == p) }
			!skip { print }
		' "$STATUS" >"$STATUS.new"
		printf 'Package: %s\nVersion: %s\nStatus: install user installed\n\n' "$pkg" "$ver" >>"$STATUS.new"
		mv "$STATUS.new" "$STATUS"
		exit 0
		;;
	remove)
		pkg=""
		for arg in "$@"; do
			case "$arg" in
				-*) ;;
				*) pkg="$arg" ;;
			esac
		done
		awk -v p="$pkg" '
			BEGIN { skip = 0 }
			$1 == "Package:" { skip = ($2 == p) }
			!skip { print }
		' "$STATUS" >"$STATUS.new"
		mv "$STATUS.new" "$STATUS"
		exit 0
		;;
esac
exit 0
EOF
chmod +x "$MOCK_BIN/opkg"

cat >"$MOCK_BIN/apk" <<'EOF'
#!/bin/sh
set -eu
STATE="${MOCK_STATE:?}"
DB="$STATE/apk.db"
touch "$DB"
printf '%s\n' "$*" >>"$STATE/apk.log"
if [ -f "$STATE/apk.fail" ]; then
	printf 'ERROR: unable to select packages (breaks: world)\n' >&2
	exit 1
fi
cmd="${1:-}"
shift || true
case "$cmd" in
	info)
		if [ "${1:-}" = "-e" ]; then
			grep -q "^${2:-} " "$DB"
			exit $?
		fi
		;;
	list)
		if [ "${1:-}" = "--installed" ]; then
			awk -v p="${2:-}" '$1 == p { print $1 "-" $2 }' "$DB"
			exit 0
		fi
		;;
	add)
		file=""
		for arg in "$@"; do
			case "$arg" in
				-*) ;;
				*) file="$arg" ;;
			esac
		done
		base="$(basename "$file")"
		pkg="${base%%_*}"
		rest="${base#*_}"
		ver="${rest%.apk}"
		grep -v "^${pkg} " "$DB" >"$DB.new" || true
		printf '%s %s\n' "$pkg" "$ver" >>"$DB.new"
		mv "$DB.new" "$DB"
		exit 0
		;;
	del)
		pkg="${1:-}"
		grep -v "^${pkg} " "$DB" >"$DB.new" || true
		mv "$DB.new" "$DB"
		exit 0
		;;
esac
exit 0
EOF
chmod +x "$MOCK_BIN/apk"

export MOCK_STATE
export PATH="$MOCK_BIN:$PATH"

# Prepare dummy package files
PKGS="$TMP_ROOT/pkgs"
mkdir -p "$PKGS"
for v in 3.2.23 3.2.24; do
	printf 'pkg-routex-%s\n' "$v" >"$PKGS/routex_${v}.ipk"
	printf 'pkg-app-%s\n' "$v" >"$PKGS/luci-app-routex_${v}.ipk"
	printf 'pkg-routex-%s\n' "$v" >"$PKGS/routex_${v}.apk"
	printf 'pkg-app-%s\n' "$v" >"$PKGS/luci-app-routex_${v}.apk"
done
printf 'zapret\n' >"$PKGS/zapret_72.20260307-r1.ipk"
printf 'zapret2\n' >"$PKGS/zapret2_1.0.9.ipk"
printf 'byedpi\n' >"$PKGS/byedpi_0.17.3-r1.ipk"

# I01: Clean install (opkg + apk)
if pm_backend_install_file opkg "$PKGS/routex_3.2.23.ipk" &&
	pm_backend_install_file opkg "$PKGS/luci-app-routex_3.2.23.ipk" &&
	routex_verify_all_packages opkg "3.2.23" routex luci-app-routex &&
	pm_backend_install_file apk "$PKGS/routex_3.2.23.apk" &&
	pm_backend_install_file apk "$PKGS/luci-app-routex_3.2.23.apk" &&
	routex_verify_all_packages apk "3.2.23" routex luci-app-routex; then
	pass "I01 Clean install verified on opkg and apk"
else
	fail "I01 Clean install failed"
fi

# I02: Upgrade (3.2.23 -> 3.2.24)
if pm_backend_install_file opkg "$PKGS/routex_3.2.24.ipk" &&
	pm_backend_install_file opkg "$PKGS/luci-app-routex_3.2.24.ipk" &&
	routex_verify_all_packages opkg "3.2.24" routex luci-app-routex; then
	pass "I02 Upgrade 3.2.23 -> 3.2.24 verified"
else
	fail "I02 Upgrade failed"
fi

# I03: Downgrade (3.2.24 -> 3.2.23 with opkg --force-downgrade + apk)
if pm_backend_install_file opkg "$PKGS/routex_3.2.23.ipk" &&
	pm_backend_install_file opkg "$PKGS/luci-app-routex_3.2.23.ipk" &&
	grep -q -- '--force-downgrade' "$MOCK_STATE/opkg.log" &&
	routex_verify_all_packages opkg "3.2.23" routex luci-app-routex &&
	pm_backend_install_file apk "$PKGS/routex_3.2.24.apk" &&
	pm_backend_install_file apk "$PKGS/routex_3.2.23.apk" &&
	routex_verify_pkg_version apk routex "3.2.23"; then
	pass "I03 Downgrade 3.2.24 -> 3.2.23 with opkg --force-downgrade and apk verified"
else
	fail "I03 Downgrade failed"
fi

# I04: Repeat install (idempotent)
if pm_backend_install_file opkg "$PKGS/routex_3.2.23.ipk" &&
	routex_verify_pkg_version opkg routex "3.2.23"; then
	pass "I04 Repeat install is idempotent"
else
	fail "I04 Repeat install failed"
fi

# I05: Partial package version mismatch MUST fail (never return 0)
pm_backend_install_file opkg "$PKGS/routex_3.2.24.ipk"
if ! routex_verify_all_packages opkg "3.2.24" routex luci-app-routex; then
	pass "I05 Partial package version mismatch detected and rejected"
else
	fail "I05 Partial mismatch falsely returned 0"
fi

# I06 & I07: Offline bundle checksum error & missing file
OFFLINE="$TMP_ROOT/offline"
mkdir -p "$OFFLINE"
cp "$PKGS/routex_3.2.24.ipk" "$OFFLINE/"
cp "$PKGS/luci-app-routex_3.2.24.ipk" "$OFFLINE/"
(cd "$OFFLINE" && sha256sum routex_3.2.24.ipk luci-app-routex_3.2.24.ipk >SHA256SUMS)
if routex_verify_offline_bundle "$OFFLINE" "3.2.24" "ipk"; then
	printf 'TAMPERED\n' >>"$OFFLINE/routex_3.2.24.ipk"
	if ! routex_verify_offline_bundle "$OFFLINE" "3.2.24" "ipk"; then
		pass "I06 Checksum mismatch in offline bundle rejected"
	else
		fail "I06 Tampered offline bundle was accepted"
	fi
else
	fail "I06 Valid offline bundle failed verification"
fi

rm -f "$OFFLINE/luci-app-routex_3.2.24.ipk"
if ! routex_verify_offline_bundle "$OFFLINE" "3.2.24" "ipk"; then
	pass "I07 Missing file in offline bundle rejected"
else
	fail "I07 Incomplete offline bundle was accepted"
fi

# I08: opkg failure
: >"$MOCK_STATE/opkg.fail"
if ! pm_backend_install_file opkg "$PKGS/routex_3.2.24.ipk" 2>/dev/null; then
	pass "I08 opkg failure propagates non-zero exit code"
else
	fail "I08 opkg failure was masked"
fi
rm -f "$MOCK_STATE/opkg.fail"

# I09: apk failure
: >"$MOCK_STATE/apk.fail"
if ! pm_backend_install_file apk "$PKGS/routex_3.2.24.apk" 2>/dev/null; then
	pass "I09 apk failure propagates non-zero exit code"
else
	fail "I09 apk failure was masked"
fi
rm -f "$MOCK_STATE/apk.fail"

# I10: postinst failure
: >"$MOCK_STATE/postinst.fail"
if ! pm_backend_install_file opkg "$PKGS/routex_3.2.24.ipk" 2>/dev/null; then
	pass "I10 postinst failure propagates non-zero exit code"
else
	fail "I10 postinst failure was masked"
fi
rm -f "$MOCK_STATE/postinst.fail"

# I11: Actual version verification failure
if ! routex_verify_pkg_version opkg routex "9.9.9"; then
	pass "I11 Actual version mismatch rejected"
else
	fail "I11 Wrong version passed verification"
fi

# I12: Rollback after partial installation restores packages and config
CFG="$TMP_ROOT/routex.cfg"
BAK="$TMP_ROOT/routex.cfg.bak"
printf "config main 'settings'\n\toption mode 'tproxy'\n" >"$CFG"
routex_backup_create "$CFG" "$BAK"
BAK_SHA="$(routex_sha256_file "$BAK")"
printf "BROKEN_AFTER_PARTIAL\n" >"$CFG"
if routex_rollback_packages opkg "3.2.23" "$BAK" "$CFG" "$BAK_SHA" "$PKGS/routex_3.2.23.ipk" "$PKGS/luci-app-routex_3.2.23.ipk" &&
	routex_verify_all_packages opkg "3.2.23" routex luci-app-routex &&
	grep -q "option mode 'tproxy'" "$CFG"; then
	pass "I12 Rollback after partial install restored packages and config"
else
	fail "I12 Rollback failed"
fi

# I13: Corrupt backup rejected without deleting target config
CORRUPT_BAK="$TMP_ROOT/corrupt.bak"
: >"$CORRUPT_BAK"
if ! routex_backup_restore "$CORRUPT_BAK" "$CFG" &&
	! routex_backup_restore "$BAK" "$CFG" "0000000000000000000000000000000000000000000000000000000000000000" &&
	grep -q "option mode 'tproxy'" "$CFG"; then
	pass "I13 Corrupt/empty/mismatched backup rejected without destroying config"
else
	fail "I13 Corrupt backup handling failed"
fi

# I14 & I15: Uninstall & idempotent repeat uninstall
if pm_backend_remove opkg routex && ! pm_backend_installed opkg routex; then
	pass "I14 Uninstall removes package cleanly"
else
	fail "I14 Uninstall failed"
fi
if pm_backend_remove opkg routex; then
	pass "I15 Repeat uninstall is idempotent (exit 0)"
else
	fail "I15 Repeat uninstall failed"
fi

# I16: Forkop preview / migrate / existing-routex guard
FORKOP_CFG="$TMP_ROOT/forkop.cfg"
printf "config main 'settings'\n" >"$FORKOP_CFG"
if routex_forkop_detect "$FORKOP_CFG" &&
	! routex_forkop_guard_existing_routex "$CFG" "0" &&
	routex_forkop_guard_existing_routex "$CFG" "1" &&
	[ "$(routex_forkop_plan_mode 1 0)" = "preview" ] &&
	[ "$(routex_forkop_plan_mode 0 1)" = "migrate" ]; then
	pass "I16 Forkop detection, preview/migrate modes, and overwrite guard verified"
else
	fail "I16 Forkop helpers failed"
fi

# I17 & I18: Routing core selection & incompatible core rejection
if routex_core_validate_choice "sing-box" &&
	routex_core_validate_choice "tachyon-core" &&
	routex_core_check_compat "tachyon-core" "aarch64_cortex-a53" "aarch64_cortex-a53" "ipk" "tar.gz" &&
	! routex_core_validate_choice "unknown-core" &&
	! routex_core_check_compat "sing-box" "aarch64_cortex-a53" "mipsel_24kc" "ipk" "ipk" &&
	! routex_core_check_compat "sing-box" "aarch64_cortex-a53" "aarch64_cortex-a53" "ipk" "apk"; then
	pass "I17-I18 Core selection accepts valid cores and rejects incompatible arch/format/engine"
else
	fail "I17-I18 Core selection/compatibility failed"
fi

# I19: Install and idempotent remove of DPI components (zapret, zapret2, byedpi)
if routex_component_install_file opkg zapret "$PKGS/zapret_72.20260307-r1.ipk" "72.20260307-r1" &&
	routex_component_install_file opkg zapret2 "$PKGS/zapret2_1.0.9.ipk" "1.0.9" &&
	routex_component_install_file opkg byedpi "$PKGS/byedpi_0.17.3-r1.ipk" "0.17.3-r1" &&
	routex_component_remove opkg zapret && routex_component_remove opkg zapret &&
	routex_component_remove opkg zapret2 && routex_component_remove opkg byedpi; then
	pass "I19 DPI components (zapret, zapret2, byedpi) install and idempotent remove verified"
else
	fail "I19 DPI component lifecycle failed"
fi

# I20: Autostart verification, CLI flags, release.json parsing, and secret redaction
MOCK_INIT="$TMP_ROOT/init.routex"
cat >"$MOCK_INIT" <<'EOF'
#!/bin/sh
[ "${1:-}" = "enabled" ] && exit 0
exit 1
EOF
chmod +x "$MOCK_INIT"
printf '{"version":"3.2.24"}\n' >"$TMP_ROOT/release.json"
REDACTED="$(routex_install_result_line "error" "3" "Failed https://vip.secret.invalid/sub/TOKEN999 vless://uuid@1.2.3.4:443 password=TOPSECRET")"
if routex_verify_autostart_enabled "$MOCK_INIT" &&
	[ "$(routex_release_version_from_json "$TMP_ROOT/release.json")" = "3.2.24" ] &&
	routex_cli_is_supported_flag "--version" &&
	routex_cli_is_supported_flag "--offline-dir" &&
	routex_cli_is_supported_flag "--uninstall" &&
	routex_cli_is_supported_flag "--preview-forkop" &&
	routex_cli_is_supported_flag "--migrate-forkop" &&
	routex_cli_is_supported_flag "--force-migrate-forkop" &&
	routex_cli_is_supported_flag "--tachyon-core" &&
	! printf '%s' "$REDACTED" | grep -Eq 'TOKEN999|TOPSECRET|uuid@1\.2\.3\.4'; then
	pass "I20 Autostart, CLI flags, release.json, and secret redaction verified"
else
	fail "I20 Autostart/CLI/redaction check failed"
fi

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
