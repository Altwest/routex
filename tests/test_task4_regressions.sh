#!/bin/sh
# shellcheck shell=dash
# Regression tests for Task 4 fixes:
# 1. install.sh select_core_engine() respects ROUTEX_ROOT and does not read host /etc/routex/sing-box-variant.
# 2. lifecycle.uc stop handles missing /etc/init.d/sing-box idempotently (exit 0, not 127),
#    executes full cleanup, handles repeated stop, and preserves real errors from existing init script.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/routex-task4-reg.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

ok() {
	PASS=$((PASS + 1))
	printf '[PASS] %s\n' "$1"
}

bad() {
	FAIL=$((FAIL + 1))
	printf '[FAIL] %s\n' "$1" >&2
}

assert_eq() {
	if [ "$1" = "$2" ]; then
		ok "$3"
	else
		bad "$3 (expected '$2', got '$1')"
	fi
}

echo "[*] 1. Testing install.sh ROUTEX_ROOT isolation for select_core_engine()..."
SB_EMPTY="$TMP_DIR/sb-empty"
SB_TACHYON="$TMP_DIR/sb-tachyon"
mkdir -p "$SB_EMPTY/etc/routex" "$SB_TACHYON/etc/routex"
printf 'tachyon-core\n' > "$SB_TACHYON/etc/routex/sing-box-variant"

# Extract select_core_engine() from install.sh and run it in isolated subshells
# with stubbed uci/fail/warn/t so we directly test ROUTEX_ROOT isolation.
SEL_SNIPPET="$TMP_DIR/select_core_engine.sh"
awk '/^select_core_engine\(\)/ { p=1 } p { print } p && /^\}$/ { exit }' "$REPO_ROOT/install.sh" > "$SEL_SNIPPET"

# shellcheck disable=SC2016
RES_EMPTY=$(ROUTEX_ROOT="$SB_EMPTY" sh -c '
	CORE_ENGINE=""
	CORE_ENGINE_EXPLICIT=0
	uci() { return 1; }
	fail() { exit "$1"; }
	warn() { :; }
	t() { printf "%s" "$1"; }
	. "$1"
	select_core_engine </dev/null
	printf "%s" "$CORE_ENGINE"
' _ "$SEL_SNIPPET")
assert_eq "$RES_EMPTY" "sing-box" "select_core_engine defaults to sing-box in empty ROUTEX_ROOT (ignores host /etc/routex)"

# shellcheck disable=SC2016
RES_TACHYON=$(ROUTEX_ROOT="$SB_TACHYON" sh -c '
	CORE_ENGINE=""
	CORE_ENGINE_EXPLICIT=0
	uci() { return 1; }
	fail() { exit "$1"; }
	warn() { :; }
	t() { printf "%s" "$1"; }
	. "$1"
	select_core_engine </dev/null
	printf "%s" "$CORE_ENGINE"
' _ "$SEL_SNIPPET")
assert_eq "$RES_TACHYON" "tachyon-core" "select_core_engine reads ROUTEX_ROOT/etc/routex/sing-box-variant when present"

echo "[*] 2. Testing lifecycle.uc stop with missing, working, failing, and repeated sing-box init..."
MOCK_BIN="$TMP_DIR/mockbin"
mkdir -p "$MOCK_BIN"
cat > "$MOCK_BIN/logger" <<'MOCK'
#!/bin/sh
exit 0
MOCK
cat > "$MOCK_BIN/nft" <<'MOCK'
#!/bin/sh
exit 1
MOCK
cat > "$MOCK_BIN/ip" <<'MOCK'
#!/bin/sh
exit 0
MOCK
cat > "$MOCK_BIN/crontab" <<'MOCK'
#!/bin/sh
exit 0
MOCK
chmod +x "$MOCK_BIN/logger" "$MOCK_BIN/nft" "$MOCK_BIN/ip" "$MOCK_BIN/crontab"

TMP_SB_DIR="$TMP_DIR/tmp-sing-box"
TMP_UCI_DIR="$TMP_DIR/uci-cfg"
TMP_UCI_SAVE="$TMP_DIR/uci-save"
TMP_STATE_DIR="$TMP_DIR/runtime-state"
mkdir -p "$TMP_SB_DIR/rulesets" "$TMP_SB_DIR/subscriptions" "$TMP_UCI_DIR" "$TMP_UCI_SAVE" "$TMP_STATE_DIR"
cat > "$TMP_UCI_DIR/routex" <<'UCIEOF'
config settings 'settings'
	option config_version '1.0.6'
	option dont_touch_dhcp '1'
	option shutdown_correctly '0'
UCIEOF
: > "$TMP_SB_DIR/rulesets/stale.srs"

# 2a. Missing /etc/init.d/sing-box -> exit 0 (not 127) and cleanup runs
set +e
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_UCI_DIR" ROUTEX_UCI_SAVEDIR="$TMP_UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_STATE_DIR" \
TMP_SING_BOX_FOLDER="$TMP_SB_DIR" \
ROUTEX_SING_BOX_INIT="$TMP_DIR/no-such-sing-box-init" \
  ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1
RC_MISSING=$?
set -e
assert_eq "$RC_MISSING" "0" "lifecycle.uc stop returns 0 when sing-box init script is missing"
if [ ! -e "$TMP_SB_DIR/rulesets/stale.srs" ]; then
	ok "lifecycle.uc stop still cleans TMP_RULESET_FOLDER when sing-box init is missing"
else
	bad "lifecycle.uc stop did not clean TMP_RULESET_FOLDER"
fi

# 2b. Repeated stop with missing init script -> still exit 0
set +e
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_UCI_DIR" ROUTEX_UCI_SAVEDIR="$TMP_UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_STATE_DIR" \
TMP_SING_BOX_FOLDER="$TMP_SB_DIR" \
ROUTEX_SING_BOX_INIT="$TMP_DIR/no-such-sing-box-init" \
  ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1
RC_REPEAT=$?
set -e
assert_eq "$RC_REPEAT" "0" "lifecycle.uc repeated stop returns 0 when sing-box init is missing"

# 2c. Existing sing-box init script returning 0 -> invoked and returns 0
SB_OK="$TMP_DIR/sing-box-ok"
SB_OK_LOG="$TMP_DIR/sing-box-ok.log"
cat > "$SB_OK" <<MOCK
#!/bin/sh
printf '%s\n' "\$*" >> "$SB_OK_LOG"
exit 0
MOCK
chmod +x "$SB_OK"

set +e
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_UCI_DIR" ROUTEX_UCI_SAVEDIR="$TMP_UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_STATE_DIR" \
TMP_SING_BOX_FOLDER="$TMP_SB_DIR" \
ROUTEX_SING_BOX_INIT="$SB_OK" \
  ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1
RC_EXIST_OK=$?
set -e
assert_eq "$RC_EXIST_OK" "0" "lifecycle.uc stop returns 0 when existing sing-box init stops cleanly"
assert_eq "$(cat "$SB_OK_LOG" 2>/dev/null || true)" "stop" "lifecycle.uc stop invokes existing sing-box init with 'stop'"

# 2d. Existing sing-box init script returning real error (7) -> error is NOT hidden
SB_FAIL="$TMP_DIR/sing-box-fail"
cat > "$SB_FAIL" <<'MOCK'
#!/bin/sh
exit 7
MOCK
chmod +x "$SB_FAIL"

set +e
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_UCI_DIR" ROUTEX_UCI_SAVEDIR="$TMP_UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_STATE_DIR" \
TMP_SING_BOX_FOLDER="$TMP_SB_DIR" \
ROUTEX_SING_BOX_INIT="$SB_FAIL" \
  ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1
RC_EXIST_FAIL=$?
set -e
assert_eq "$RC_EXIST_FAIL" "7" "lifecycle.uc stop propagates real non-zero exit code (7) from existing sing-box init"

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
