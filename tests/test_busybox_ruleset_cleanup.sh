#!/bin/sh
# shellcheck shell=dash
# Regression test for BusyBox-compatible stale ruleset cleanup on RouteX stop.
# Portable across Ubuntu (dash/sh) and OpenWrt 24.10.6 / 25.12.3 (BusyBox ash).
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/routex-bb-cleanup.XXXXXX")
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

echo "[*] 1. Verifying zero GNU find -delete usages remain in routex/files/usr/lib/routex/..."
if grep -rn '"-delete"' "$LIB_DIR" >/dev/null 2>&1; then
	bad "Found leftover GNU find -delete in $LIB_DIR"
else
	ok "No leftover find -delete calls in $LIB_DIR"
fi

echo "[*] 2. Preparing isolated ruleset/non-ruleset fixtures..."
MOCK_BIN="$TMP_DIR/mockbin"
TMP_SB_DIR="$TMP_DIR/tmp-sing-box"
TMP_UCI_DIR="$TMP_DIR/uci-cfg"
TMP_UCI_SAVE="$TMP_DIR/uci-save"
TMP_STATE_DIR="$TMP_DIR/runtime-state"
mkdir -p "$MOCK_BIN" "$TMP_SB_DIR/rulesets/keep-subdir" "$TMP_SB_DIR/subscriptions" "$TMP_UCI_DIR" "$TMP_UCI_SAVE" "$TMP_STATE_DIR"

for b in logger ip crontab; do
	printf '#!/bin/sh\nexit 0\n' > "$MOCK_BIN/$b"
	chmod +x "$MOCK_BIN/$b"
done
printf '#!/bin/sh\nexit 1\n' > "$MOCK_BIN/nft"
chmod +x "$MOCK_BIN/nft"

cat > "$TMP_UCI_DIR/routex" <<'UCIEOF'
config settings 'settings'
	option config_version '1.0.6'
	option dont_touch_dhcp '1'
	option shutdown_correctly '0'
UCIEOF

printf 'stale-binary-ruleset\n' > "$TMP_SB_DIR/rulesets/stale.srs"
printf '{"version":2}\n' > "$TMP_SB_DIR/rulesets/stale.json"
printf 'nested-file\n' > "$TMP_SB_DIR/rulesets/keep-subdir/nested.srs"
printf 'keep-subscription\n' > "$TMP_SB_DIR/subscriptions/keep-sub.json"
printf 'keep-root\n' > "$TMP_SB_DIR/keep-root.txt"

echo "[*] 3. Running standard RouteX stop cleanup (1st call)..."
set +e
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_UCI_DIR" \
ROUTEX_UCI_SAVEDIR="$TMP_UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_STATE_DIR" \
TMP_SING_BOX_FOLDER="$TMP_SB_DIR" \
ROUTEX_SING_BOX_INIT="$TMP_DIR/no-such-sing-box" \
  ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1
RC1=$?
set -e
assert_eq "$RC1" "0" "1st RouteX stop cleanup returns 0"

if [ ! -e "$TMP_SB_DIR/rulesets/stale.srs" ]; then ok "stale.srs removed after stop"; else bad "stale.srs still exists after stop"; fi
if [ ! -e "$TMP_SB_DIR/rulesets/stale.json" ]; then ok "stale.json removed after stop"; else bad "stale.json still exists after stop"; fi
if [ -d "$TMP_SB_DIR/rulesets/keep-subdir" ]; then ok "subdirectory keep-subdir preserved"; else bad "keep-subdir was removed"; fi
if [ -f "$TMP_SB_DIR/rulesets/keep-subdir/nested.srs" ]; then ok "nested file inside keep-subdir preserved"; else bad "nested.srs was removed"; fi
if [ -f "$TMP_SB_DIR/subscriptions/keep-sub.json" ]; then ok "non-ruleset subscriptions/keep-sub.json preserved"; else bad "keep-sub.json was removed"; fi
if [ -f "$TMP_SB_DIR/keep-root.txt" ]; then ok "non-ruleset keep-root.txt preserved"; else bad "keep-root.txt was removed"; fi

echo "[*] 4. Running repeated RouteX stop cleanup (2nd call on clean rulesets dir)..."
set +e
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP_UCI_DIR" \
ROUTEX_UCI_SAVEDIR="$TMP_UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$TMP_STATE_DIR" \
TMP_SING_BOX_FOLDER="$TMP_SB_DIR" \
ROUTEX_SING_BOX_INIT="$TMP_DIR/no-such-sing-box" \
  ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1
RC2=$?
set -e
assert_eq "$RC2" "0" "2nd repeated RouteX stop cleanup returns 0"
if [ -f "$TMP_SB_DIR/subscriptions/keep-sub.json" ]; then ok "non-ruleset files remain intact after repeated stop"; else bad "keep-sub.json lost on repeated stop"; fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
