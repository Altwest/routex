#!/bin/sh
# Regression tests for Forkop -> RouteX migration fixes (P1, P2, P3):
# P1: Refuse repeat --migrate-forkop when RouteX is installed & /etc/config/routex exists;
#     allow explicit --force-migrate-forkop with warning + rollback backup.
# P2: Synchronized rollback backup (/etc/routex/forkop-migration-rollback) + legacy fallback
#     (/etc/routex/forkop-rollback), exit 0 + ok:true on success, non-zero on missing/corrupted backup.
# P3: Honor TMPDIR for temporary work directory and fail cleanly when TMPDIR is not writable.

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
MIG_UC="$REPO_ROOT/routex/files/usr/lib/routex/config/forkop_migration.uc"
ROUTEX_LIB="$REPO_ROOT/routex/files/usr/lib/routex"
TEST_TMP="$(mktemp -d)"
trap 'rm -rf "$TEST_TMP"' EXIT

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

assert_eq() {
	if [ "$1" = "$2" ]; then
		pass "$3"
	else
		fail "$3 (expected: '$2', got: '$1')"
	fi
}

assert_file_contains() {
	if grep -Fq -- "$2" "$1" 2>/dev/null; then
		pass "$3"
	else
		fail "$3 (missing '$2' in $1)"
	fi
}

setup_forkop_sandbox() {
	local name="$1"
	SB="$TEST_TMP/$name"
	SB_ROOT="$SB/root"
	SB_BIN="$SB/bin"
	SB_REL="$SB/rel"
	SB_LOG="$SB/install.log"
	mkdir -p "$SB_ROOT/etc/config" "$SB_ROOT/etc/init.d" "$SB_ROOT/etc/routex" \
		"$SB_ROOT/usr/bin" "$SB_ROOT/usr/lib/opkg/info" "$SB_ROOT/tmp" \
		"$SB_BIN" "$SB_REL"
	: >"$SB_ROOT/usr/lib/opkg/status"

	cat >"$SB_ROOT/etc/config/forkop" <<'EOF'
config settings 'settings'
	option config_version '2.0.0'
	list dns_server '77.88.8.8'
	list bootstrap_dns_server '77.88.8.8'
	option dns_rewrite_ttl '120'
	option dns_strategy 'prefer_ipv4'
	list source_network_interfaces 'br-lan'
	option list_update_enabled '0'
	option download_lists_via_proxy '0'
	option config_path '/etc/sing-box/config.json'
	option cache_path '/tmp/sing-box/cache.db'
	option log_level 'warn'

config section 'main_proxy'
	option label 'Main Proxy'
	option enabled '1'
	option action 'connection'
	list community_lists 'youtube'
	option destinations 'yt-manual.example.com
203.0.113.0/24'
	list outbound_jsons '{"type":"socks","tag":"Local SOCKS","server":"127.0.0.1","server_port":1080,"version":"5"}'
EOF

	cat >"$SB_ROOT/etc/init.d/forkop" <<'EOF'
#!/bin/sh
case "$1" in
status) exit 1 ;;
enabled) exit 1 ;;
*) exit 0 ;;
esac
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/forkop"

	cat >"$SB_ROOT/etc/init.d/routex" <<'EOF'
#!/bin/sh
case "$1" in
status) exit 1 ;;
enabled) exit 1 ;;
*) exit 0 ;;
esac
EOF
	chmod 0755 "$SB_ROOT/etc/init.d/routex"

	cat >"$SB_ROOT/etc/openwrt_release" <<'EOF'
DISTRIB_ID='OpenWrt'
DISTRIB_RELEASE='24.10.6'
DISTRIB_ARCH='x86_64'
EOF

	cat >"$SB_BIN/opkg" <<'MOCK'
#!/bin/sh
ROOT="$ROUTEX_ROOT"
case "${1:-}" in
--version) echo "opkg version 0.6.2" ;;
update) exit 0 ;;
list-installed)
	awk '
	/^Package:/ { p = $2 }
	/^Version:/ { v = $2 }
	/^$/ { if (p != "") print p " - " v; p = ""; v = "" }
	END { if (p != "") print p " - " v }
	' "$ROOT/usr/lib/opkg/status"
	;;
status)
	pkg="${2:-}"
	awk -v target="$pkg" '
	BEGIN { RS = ""; ORS = "\n\n" }
	$0 ~ ("^Package: " target "\n") { print; found = 1 }
	END { exit (found ? 0 : 1) }
	' "$ROOT/usr/lib/opkg/status"
	;;
remove)
	shift
	while [ $# -gt 0 ]; do
		case "$1" in -*) shift; continue ;; esac
		pkg="$1"; shift
		awk -v target="$pkg" '
		BEGIN { RS = ""; ORS = "\n\n" }
		$0 !~ ("^Package: " target "\n") { print }
		' "$ROOT/usr/lib/opkg/status" >"$ROOT/usr/lib/opkg/status.tmp"
		mv "$ROOT/usr/lib/opkg/status.tmp" "$ROOT/usr/lib/opkg/status"
	done
	;;
install)
	shift
	for arg in "$@"; do
		case "$arg" in -*) continue ;; esac
		base="$(basename "$arg")"
		pkg="${base%%_*}"
		rest="${base#*_}"
		ver="${rest%.ipk}"
		awk -v target="$pkg" '
		BEGIN { RS = ""; ORS = "\n\n" }
		$0 !~ ("^Package: " target "\n") { print }
		' "$ROOT/usr/lib/opkg/status" >"$ROOT/usr/lib/opkg/status.tmp"
		mv "$ROOT/usr/lib/opkg/status.tmp" "$ROOT/usr/lib/opkg/status"
		printf 'Package: %s\nVersion: %s\nStatus: install user installed\n\n' "$pkg" "$ver" >>"$ROOT/usr/lib/opkg/status"
	done
	;;
*) exit 0 ;;
esac
MOCK
	chmod 0755 "$SB_BIN/opkg"

	cat >"$SB_BIN/sing-box" <<'MOCK'
#!/bin/sh
case "${1:-}" in
version) echo "sing-box version 1.12.22" ;;
check) exit 0 ;;
*) exit 0 ;;
esac
MOCK
	chmod 0755 "$SB_BIN/sing-box"

	cat >"$SB_BIN/curl" <<MOCK
#!/bin/sh
out=""
url=""
while [ \$# -gt 0 ]; do
	case "\$1" in
	-o) out="\$2"; shift 2 ;;
	http://*|https://*) url="\$1"; shift ;;
	*) shift ;;
	esac
done
file="\$(basename "\$url")"
[ -f "$SB_REL/\$file" ] || exit 22
if [ -n "\$out" ]; then
	cp -f "$SB_REL/\$file" "\$out"
else
	cat "$SB_REL/\$file"
fi
MOCK
	chmod 0755 "$SB_BIN/curl"

	cat >"$SB_BIN/wget" <<'MOCK'
#!/bin/sh
exit 1
MOCK
	chmod 0755 "$SB_BIN/wget"

	for p in routex_3.2.24.ipk luci-app-routex_3.2.24.ipk; do
		printf 'pkg:%s\n' "$p" >"$SB_REL/$p"
	done
	(cd "$SB_REL" && sha256sum routex_3.2.24.ipk luci-app-routex_3.2.24.ipk >SHA256SUMS)
}

run_sb_installer() {
	PATH="$SB_BIN:/usr/local/bin:/usr/bin:/bin" \
	ROUTEX_ROOT="$SB_ROOT" \
	ROUTEX_MIGRATOR_LIB="$ROUTEX_LIB" \
	ROUTEX_SOURCE="mirror" \
	ROUTEX_MIRROR_URL="http://example.invalid" \
	ROUTEX_SKIP_DEPS=1 \
	ROUTEX_ALLOW_UNSIGNED=1 \
	ROUTEX_NONINTERACTIVE=1 \
	sh "$INSTALLER" "$@" --yes --lang en --version 3.2.24 --no-i18n >"$SB_LOG" 2>&1
}

# ---------------------------------------------------------------------------
# P1a: Clean primary migration succeeds and creates rollback snapshot
# ---------------------------------------------------------------------------
setup_forkop_sandbox "p1_primary_and_repeat"
forkop_orig_sha="$(sha256sum "$SB_ROOT/etc/config/forkop" | awk '{print $1}')"
rc=0
run_sb_installer --migrate-forkop --core sing-box || rc=$?
assert_eq "$rc" "0" "P1a: Primary --migrate-forkop on clean system succeeds"
assert_file_contains "$SB_ROOT/etc/config/routex" "option label 'Main Proxy'" "P1a: Converted /etc/config/routex written"
assert_file_contains "$SB_ROOT/etc/routex/forkop-migration-rollback/meta.json" '"had_forkop": true' "P2: Post-migration rollback meta.json persisted"

# ---------------------------------------------------------------------------
# P1b: Repeat --migrate-forkop after user edits refuses safely (exit 2)
# ---------------------------------------------------------------------------
printf "\tlist domain 'user-custom-p1.example.com'\n" >>"$SB_ROOT/etc/config/routex"
edited_sha="$(sha256sum "$SB_ROOT/etc/config/routex" | awk '{print $1}')"
rc=0
run_sb_installer --migrate-forkop --core sing-box || rc=$?
after_refuse_sha="$(sha256sum "$SB_ROOT/etc/config/routex" | awk '{print $1}')"
assert_eq "$rc" "2" "P1b: Repeat --migrate-forkop on existing RouteX returns exit 2"
assert_eq "$after_refuse_sha" "$edited_sha" "P1b: Existing /etc/config/routex is byte-for-byte preserved"
assert_file_contains "$SB_LOG" "refusing to overwrite existing RouteX configuration" "P1b: Clear refusal reason logged"

# ---------------------------------------------------------------------------
# P1c: Explicit --force-migrate-forkop warns, backs up edited config, and succeeds;
#      subsequent rollback restores the pre-force edited config byte-for-byte
# ---------------------------------------------------------------------------
rc=0
run_sb_installer --force-migrate-forkop --core sing-box || rc=$?
assert_eq "$rc" "0" "P1c: Explicit --force-migrate-forkop succeeds"
assert_file_contains "$SB_LOG" "Force re-migration enabled (--force-migrate-forkop)" "P1c: Explicit warning logged"
assert_file_contains "$SB_ROOT/etc/routex/forkop-migration-rollback/routex.prev" "user-custom-p1.example.com" "P1c: Previous edited RouteX config backed up before force overwrite"

rb_out="$(ROUTEX_ROOT="$SB_ROOT" ucode -L "$ROUTEX_LIB" "$MIG_UC" cli rollback --json --lang en 2>&1)"
rb_rc=$?
restored_sha="$(sha256sum "$SB_ROOT/etc/config/routex" | awk '{print $1}')"
restored_fk_sha="$(sha256sum "$SB_ROOT/etc/config/forkop" | awk '{print $1}')"
assert_eq "$rb_rc" "0" "P1c/P2: Rollback after force re-migration exits 0"
if printf '%s' "$rb_out" | grep -q '"ok": true'; then
	pass "P1c/P2: Rollback reports ok: true"
else
	fail "P1c/P2: Rollback did not report ok: true ($rb_out)"
fi
assert_eq "$restored_sha" "$edited_sha" "P1c/P2: Rollback restores pre-force /etc/config/routex byte-for-byte"
assert_eq "$restored_fk_sha" "$forkop_orig_sha" "P1c/P2: Rollback restores /etc/config/forkop byte-for-byte"

# ---------------------------------------------------------------------------
# P2a: Rollback after primary migration removes migration-created /etc/config/routex
# ---------------------------------------------------------------------------
setup_forkop_sandbox "p2_primary_rollback"
fk_sha2="$(sha256sum "$SB_ROOT/etc/config/forkop" | awk '{print $1}')"
rc=0
run_sb_installer --migrate-forkop --core sing-box || rc=$?
assert_eq "$rc" "0" "P2a: Primary migration succeeds"
rb_out2="$(ROUTEX_ROOT="$SB_ROOT" ucode -L "$ROUTEX_LIB" "$MIG_UC" cli rollback --json --lang en 2>&1)"
rb_rc2=$?
assert_eq "$rb_rc2" "0" "P2a: Rollback after primary migration exits 0"
if printf '%s' "$rb_out2" | grep -q '"ok": true'; then
	pass "P2a: Rollback after primary migration reports ok: true"
else
	fail "P2a: Rollback after primary migration missing ok: true ($rb_out2)"
fi
assert_eq "$([ -e "$SB_ROOT/etc/config/routex" ] && echo EXISTS || echo ABSENT)" "ABSENT" "P2a: Migration-created /etc/config/routex removed on rollback"
assert_eq "$(sha256sum "$SB_ROOT/etc/config/forkop" | awk '{print $1}')" "$fk_sha2" "P2a: /etc/config/forkop matches original SHA-256"

# ---------------------------------------------------------------------------
# P2b: Legacy /etc/routex/forkop-rollback fallback compatibility
# ---------------------------------------------------------------------------
LEGACY_ROOT="$TEST_TMP/p2_legacy"
mkdir -p "$LEGACY_ROOT/etc/config" "$LEGACY_ROOT/etc/routex/forkop-rollback"
printf "config settings 'legacy_fk'\n" >"$LEGACY_ROOT/etc/routex/forkop-rollback/forkop.config.bak"
printf "config settings 'legacy_rx_prev'\n" >"$LEGACY_ROOT/etc/routex/forkop-rollback/routex.preexisting.config"
printf "config settings 'overwritten'\n" >"$LEGACY_ROOT/etc/config/routex"
rb_leg_out="$(ROUTEX_ROOT="$LEGACY_ROOT" ucode -L "$ROUTEX_LIB" "$MIG_UC" cli rollback --json --lang en 2>&1)"
rb_leg_rc=$?
assert_eq "$rb_leg_rc" "0" "P2b: Legacy /etc/routex/forkop-rollback fallback succeeds (exit 0)"
if printf '%s' "$rb_leg_out" | grep -q '"ok": true'; then
	pass "P2b: Legacy fallback reports ok: true"
else
	fail "P2b: Legacy fallback missing ok: true ($rb_leg_out)"
fi
assert_file_contains "$LEGACY_ROOT/etc/config/routex" "legacy_rx_prev" "P2b: Legacy fallback restores routex.preexisting.config"
assert_file_contains "$LEGACY_ROOT/etc/config/forkop" "legacy_fk" "P2b: Legacy fallback restores forkop.config.bak"

# ---------------------------------------------------------------------------
# P2c & P2d & P2e: Missing backup, corrupted meta.json, missing routex.prev -> non-zero!
# ---------------------------------------------------------------------------
EMPTY_ROOT="$TEST_TMP/p2_missing"
mkdir -p "$EMPTY_ROOT/etc/config" "$EMPTY_ROOT/etc/routex"
rc=0
out_miss="$(ROUTEX_ROOT="$EMPTY_ROOT" ucode -L "$ROUTEX_LIB" "$MIG_UC" cli rollback --json --lang en 2>&1)" || rc=$?
assert_eq "$rc" "1" "P2c: Missing backup returns exit 1"
if printf '%s' "$out_miss" | grep -q '"ok": false'; then
	pass "P2c: Missing backup reports ok: false"
else
	fail "P2c: Missing backup missing ok: false"
fi

CORR_ROOT="$TEST_TMP/p2_corrupted"
mkdir -p "$CORR_ROOT/etc/config" "$CORR_ROOT/etc/routex/forkop-migration-rollback"
printf "{ invalid json" >"$CORR_ROOT/etc/routex/forkop-migration-rollback/meta.json"
printf "keep-me\n" >"$CORR_ROOT/etc/config/routex"
rc=0
out_corr="$(ROUTEX_ROOT="$CORR_ROOT" ucode -L "$ROUTEX_LIB" "$MIG_UC" cli rollback --json --lang en 2>&1)" || rc=$?
assert_eq "$rc" "1" "P2d: Corrupted meta.json returns exit 1"
if printf '%s' "$out_corr" | grep -q '"ok": false'; then
	pass "P2d: Corrupted meta.json reports ok: false"
else
	fail "P2d: Corrupted meta.json missing ok: false"
fi
assert_file_contains "$CORR_ROOT/etc/config/routex" "keep-me" "P2d: Corrupted backup does not touch /etc/config/routex"

INC_ROOT="$TEST_TMP/p2_incomplete"
mkdir -p "$INC_ROOT/etc/config" "$INC_ROOT/etc/routex/forkop-migration-rollback"
printf '{"had_target":true,"target_path":"/etc/config/routex","had_forkop":false}\n' >"$INC_ROOT/etc/routex/forkop-migration-rollback/meta.json"
printf "keep-me-inc\n" >"$INC_ROOT/etc/config/routex"
rc=0
out_inc="$(ROUTEX_ROOT="$INC_ROOT" ucode -L "$ROUTEX_LIB" "$MIG_UC" cli rollback --json --lang en 2>&1)" || rc=$?
assert_eq "$rc" "1" "P2e: Incomplete backup (missing routex.prev) returns exit 1"
if printf '%s' "$out_inc" | grep -q '"ok": false'; then
	pass "P2e: Incomplete backup reports ok: false"
else
	fail "P2e: Incomplete backup missing ok: false"
fi
assert_file_contains "$INC_ROOT/etc/config/routex" "keep-me-inc" "P2e: Incomplete backup does not touch /etc/config/routex"

# ---------------------------------------------------------------------------
# P3a & P3b: Custom writable TMPDIR honored & unwritable/missing TMPDIR fails cleanly
# ---------------------------------------------------------------------------
setup_forkop_sandbox "p3_tmpdir"
CUSTOM_TMP="$TEST_TMP/custom_writable_tmp"
mkdir -p "$CUSTOM_TMP"
rc=0
TMPDIR="$CUSTOM_TMP" run_sb_installer --preview-forkop || rc=$?
assert_eq "$rc" "0" "P3a: Installer succeeds with custom writable TMPDIR"
leftover_tmp="$(find "$CUSTOM_TMP" -maxdepth 1 -name 'routex-install.*' | wc -l | tr -d ' ')"
assert_eq "$leftover_tmp" "0" "P3a: Custom TMPDIR work directory cleaned up on exit"

rc=0
TMPDIR="$TEST_TMP/nonexistent_tmpdir_xyz" run_sb_installer --preview-forkop || rc=$?
assert_eq "$rc" "1" "P3b: Missing/unwritable TMPDIR fails with exit 1"
assert_file_contains "$SB_LOG" "Temporary directory" "P3b: Clear error logged for unwritable TMPDIR"

printf '\nPassed: %d  Failed: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
