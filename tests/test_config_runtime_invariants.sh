#!/bin/sh
# shellcheck shell=dash
# Regression test for /etc/config/routex runtime invariants:
# Verifies that on a migrated RouteX config, repeated migration and lifecycle
# stop ONLY toggle the allowlisted service marker (routex.settings.shutdown_correctly)
# while ALL user settings remain byte-for-byte identical.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/routex-cfg-inv.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1" >&2; }

strip_allowed_runtime_fields() {
	grep -v "^[[:space:]]*option shutdown_correctly " "$1" | sed '/^[[:space:]]*$/d'
}

MOCK_BIN="$TMP_DIR/mockbin"
UCI_DIR="$TMP_DIR/uci_cfg"
UCI_SAVE="$TMP_DIR/uci_save"
STATE_DIR="$TMP_DIR/state"
SB_DIR="$TMP_DIR/sing-box"
mkdir -p "$MOCK_BIN" "$UCI_DIR" "$UCI_SAVE" "$STATE_DIR" "$SB_DIR/rulesets" "$SB_DIR/subscriptions"

for b in logger ip crontab; do
	printf '#!/bin/sh\nexit 0\n' > "$MOCK_BIN/$b"
	chmod +x "$MOCK_BIN/$b"
done
printf '#!/bin/sh\nexit 1\n' > "$MOCK_BIN/nft"
chmod +x "$MOCK_BIN/nft"

# Seed from real default RouteX config + custom user section & option
cp "$REPO_ROOT/routex/files/etc/config/routex" "$UCI_DIR/routex"
cat >> "$UCI_DIR/routex" <<'UCIEOF'

config section 'user_sec'
	option enabled '1'
	option action 'block'
	option user_domain_list_type 'text'
	option user_domains 'example.invalid'
UCIEOF

# Initial migration + set shutdown_correctly='0' (simulating active running state)
ROUTEX_LIB="$LIB_DIR" ROUTEX_UCI_CONFIG_DIR="$UCI_DIR" ROUTEX_UCI_SAVEDIR="$UCI_SAVE" \
	ucode -L "$LIB_DIR" "$LIB_DIR/config/migration.uc" migrate >/dev/null 2>&1
ROUTEX_LIB="$LIB_DIR" ROUTEX_UCI_CONFIG_DIR="$UCI_DIR" ROUTEX_UCI_SAVEDIR="$UCI_SAVE" \
	ucode -L "$LIB_DIR" -e 'let u=require("core.uci"); u.set("routex.settings.dont_touch_dhcp","1"); u.set("routex.settings.dns_rewrite_ttl","123"); u.set("routex.settings.shutdown_correctly","0"); u.commit("routex");'

strip_allowed_runtime_fields "$UCI_DIR/routex" > "$TMP_DIR/user_before.txt"

# 1. Repeated migration.uc migrate -> user fields must remain identical
ROUTEX_LIB="$LIB_DIR" ROUTEX_UCI_CONFIG_DIR="$UCI_DIR" ROUTEX_UCI_SAVEDIR="$UCI_SAVE" \
	ucode -L "$LIB_DIR" "$LIB_DIR/config/migration.uc" migrate >/dev/null 2>&1
strip_allowed_runtime_fields "$UCI_DIR/routex" > "$TMP_DIR/user_after_migrate.txt"
if cmp -s "$TMP_DIR/user_before.txt" "$TMP_DIR/user_after_migrate.txt"; then
	ok "repeated migration.uc migrate preserves all user settings identically"
else
	bad "repeated migration.uc migrate altered user settings"
fi

# 2. lifecycle.uc stop -> shutdown_correctly must transition 0 -> 1, all user fields identical
PATH="$MOCK_BIN:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$UCI_DIR" \
ROUTEX_UCI_SAVEDIR="$UCI_SAVE" \
ROUTEX_RUNTIME_STATE_DIR="$STATE_DIR" \
TMP_SING_BOX_FOLDER="$SB_DIR" \
ROUTEX_SING_BOX_INIT="$TMP_DIR/no-such-sing-box" \
	ucode -L "$LIB_DIR" "$LIB_DIR/service/lifecycle.uc" stop >/dev/null 2>&1

if grep -q "option shutdown_correctly '1'" "$UCI_DIR/routex"; then
	ok "lifecycle.uc stop toggles allowlisted shutdown_correctly '0' -> '1'"
else
	bad "lifecycle.uc stop did not set shutdown_correctly '1'"
fi

strip_allowed_runtime_fields "$UCI_DIR/routex" > "$TMP_DIR/user_after_stop.txt"
if cmp -s "$TMP_DIR/user_before.txt" "$TMP_DIR/user_after_stop.txt"; then
	ok "lifecycle.uc stop leaves all user settings byte-for-byte identical"
else
	bad "lifecycle.uc stop modified user settings outside shutdown_correctly"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
