#!/bin/sh
# shellcheck shell=dash
# Comprehensive 15-scenario negative + 8-step UX test suite for RouteX
# structured list update error diagnostics (logread, CLI, JSON, LuCI).
# Compatible with Ubuntu dash and OpenWrt BusyBox ash.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
DIAG_UC="$LIB_DIR/service/list_diagnostics.uc"
GEN_UC="$LIB_DIR/service/list_generation.uc"
UPDATES_UC="$LIB_DIR/components/updates.uc"
ROUTEX_BIN="$ROOT_DIR/routex/files/usr/bin/routex"

# shellcheck source=/dev/null
. "$ROOT_DIR/tests/lib/test_harness.sh"
harness_init "list-diagnostics" 120

fail() {
	test_fail "$*"
	exit 1
}

pass() {
	test_pass "$*"
}

if ! command -v ucode >/dev/null 2>&1; then
	test_start "PREFLIGHT" "ucode runtime"
	test_skip "ucode_not_installed"
	printf '%s\n' "LIST_DIAGNOSTICS_SUITE=SKIP_NO_UCODE"
	harness_finish
	exit 0
fi

TMP="$TEST_TMPDIR"

mkdir -p "$TMP/etc" "$TMP/run" "$TMP/uci" "$TMP/uci_save" "$TMP/mockbin" "$TMP/sing-box/rulesets" "$TMP/sing-box/subscriptions"

DIAG_FILE="$TMP/etc/list-diagnostics.json"
GEN_FILE="$TMP/etc/list-generation-state.json"
GEN_RT="$TMP/run/list-generation-state.json"
LOG_FILE="$TMP/run/logread.log"

cat >"$TMP/mockbin/logger" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$LOG_FILE"
exit 0
EOF
chmod +x "$TMP/mockbin/logger"

run_diag() {
	PATH="$TMP/mockbin:$PATH" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_LIST_DIAGNOSTICS_FILE="$DIAG_FILE" \
	ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" \
	ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$DIAG_UC" "$@"
}

run_cli() {
	PATH="$TMP/mockbin:$PATH" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_LIST_DIAGNOSTICS_FILE="$DIAG_FILE" \
	ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" \
	ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$ROUTEX_BIN" "$@"
}

assert_error_record() {
	lbl="$1"
	stage="$2"
	reason="$3"
	code="$4"
	rb="$5"
	cli_txt=$(run_cli list_last_error)
	printf '%s\n' "$cli_txt" | grep -q "stage=$stage" || fail "$lbl: CLI missing stage=$stage"
	printf '%s\n' "$cli_txt" | grep -q "reason=$reason" || fail "$lbl: CLI missing reason=$reason"
	printf '%s\n' "$cli_txt" | grep -q "exit_code=$code" || fail "$lbl: CLI missing exit_code=$code"
	printf '%s\n' "$cli_txt" | grep -q "rollback=$rb" || fail "$lbl: CLI missing rollback=$rb"
	printf '%s\n' "$cli_txt" | grep -q "operation_id=" || fail "$lbl: CLI missing operation_id"
	printf '%s\n' "$cli_txt" | grep -q "generation_id=" || fail "$lbl: CLI missing generation_id"
	if printf '%s\n' "$cli_txt" | grep -qi 'operation failed'; then
		fail "$lbl: generic 'operation failed' must not replace specific reason"
	fi
	tail -n 1 "$LOG_FILE" | grep -q "reason=$reason" || fail "$lbl: logread missing reason=$reason"
}

# 1. Download error
run_diag record-error '{"operation_id":"lists-20261230-0001","component":"lists","section":"youtube","stage":"download","attempt":1,"exit_code":7,"reason":"source_unavailable","rollback":"not_needed","generation_id":"gen-101","stderr":"curl: (7) Failed to connect"}' >/dev/null
assert_error_record "D01" download source_unavailable 7 not_needed
pass "[D01] download error (source_unavailable, exit_code=7)"

# 2. Source timeout
run_diag record-error '{"operation_id":"lists-20261230-0002","component":"lists","section":"youtube","stage":"download","attempt":1,"exit_code":28,"reason":"download_timeout","rollback":"not_needed","generation_id":"gen-102","stderr":"curl: (28) Operation timed out"}' >/dev/null
assert_error_record "D02" download download_timeout 28 not_needed
pass "[D02] download timeout (download_timeout, exit_code=28)"

# 3. Checksum mismatch
run_diag record-error '{"operation_id":"lists-20261230-0003","component":"lists","section":"rkn","stage":"checksum","attempt":1,"exit_code":1,"reason":"checksum_mismatch","rollback":"not_needed","generation_id":"gen-103"}' >/dev/null
assert_error_record "D03" checksum checksum_mismatch 1 not_needed
pass "[D03] checksum mismatch (checksum_mismatch)"

# 4. Parse error
run_diag record-error '{"operation_id":"lists-20261230-0004","component":"lists","section":"rkn","stage":"parse","attempt":1,"exit_code":1,"reason":"parse_failed","rollback":"not_needed","generation_id":"gen-104","stderr":"unexpected token in ruleset.json"}' >/dev/null
assert_error_record "D04" parse parse_failed 1 not_needed
pass "[D04] parse error (parse_failed)"

# 5. Validation error
run_diag record-error '{"operation_id":"lists-20261230-0005","component":"lists","section":"rkn","stage":"validate","attempt":1,"exit_code":1,"reason":"validation_failed","rollback":"not_needed","generation_id":"gen-105"}' >/dev/null
assert_error_record "D05" validate validation_failed 1 not_needed
pass "[D05] validation error (validation_failed)"

# 6. Busy lock / lock timeout
run_diag record-error '{"operation_id":"lists-20261230-0006","component":"lists","section":"global","stage":"lock_wait","attempt":1,"exit_code":2,"reason":"lock_timeout","rollback":"not_needed","generation_id":"gen-106"}' >/dev/null
assert_error_record "D06" lock_wait lock_timeout 2 not_needed
pass "[D06] busy lock timeout (lock_timeout, exit_code=2)"

# 7. nft command error + rollback=success
run_diag record-error '{"operation_id":"lists-20261230-0007","component":"lists","section":"youtube","stage":"nft_publish","attempt":1,"exit_code":1,"reason":"nft_command_failed","rollback":"success","generation_id":"gen-107","stderr":"Error: Could not process rule"}' >/dev/null
assert_error_record "D07" nft_publish nft_command_failed 1 success
pass "[D07] nft command failure with rollback=success"

# 8. nft timeout (attempt=2 with shared operation_id)
run_diag record-error '{"operation_id":"lists-20261230-0007","component":"lists","section":"youtube","stage":"nft_publish","attempt":2,"exit_code":124,"reason":"nft_timeout","rollback":"success","generation_id":"gen-107","stderr":"nft timed out"}' >/dev/null
assert_error_record "D08" nft_publish nft_timeout 124 success
run_cli list_last_error | grep -q 'operation_id=lists-20261230-0007' || fail "D08: retry lost operation_id"
run_cli list_last_error | grep -q 'attempt=2' || fail "D08: retry missing attempt=2"
pass "[D08] nft timeout retry keeps operation_id and increments attempt=2"

# 9. Service reload error
run_diag record-error '{"operation_id":"lists-20261230-0009","component":"lists","section":"global","stage":"service_reload","attempt":1,"exit_code":1,"reason":"reload_failed","rollback":"success","generation_id":"gen-109"}' >/dev/null
assert_error_record "D09" service_reload reload_failed 1 success
pass "[D09] service reload failure (reload_failed, rollback=success)"

# 10. Successful rollback explicit check
run_cli list_last_error | grep -q 'rollback=success' || fail "D10: rollback=success missing"
pass "[D10] successful rollback explicitly reported as rollback=success"

# 11. Failed rollback MUST exit non-zero and report rollback=failed
if run_diag record-error '{"operation_id":"lists-20261230-0011","component":"lists","section":"youtube","stage":"rollback","attempt":1,"exit_code":1,"reason":"rollback_failed","rollback":"failed","generation_id":"gen-111"}' >/dev/null; then
	fail "D11: rollback=failed must return non-zero exit code"
fi
assert_error_record "D11" rollback rollback_failed 1 failed
pass "[D11] failed rollback reports rollback=failed and exits non-zero"

# 12. Corrupted state file recovery -> reason=state_corrupted
printf '{broken state' >"$DIAG_FILE"
corrupt_json=$(run_cli list_last_error --json)
printf '%s\n' "$corrupt_json" | grep -Eq '"reason":[[:space:]]*"state_corrupted"' || fail "D12: corrupted file did not report state_corrupted"
printf '%s\n' "$corrupt_json" | grep -Eq '"recovered_from_corrupt":[[:space:]]*true' || fail "D12: recovered_from_corrupt missing"
pass "[D12] corrupted diagnostics state file reports state_corrupted safely"

# 13. Cleanup error
run_diag record-error '{"operation_id":"lists-20261230-0013","component":"lists","section":"global","stage":"cleanup","attempt":1,"exit_code":1,"reason":"cleanup_failed","rollback":"not_needed","generation_id":"gen-113"}' >/dev/null
assert_error_record "D13" cleanup cleanup_failed 1 not_needed
pass "[D13] cleanup failure (cleanup_failed)"

# 14. JSON format & LuCI ui_summary verification
json_out=$(run_cli list_last_error --json)
for field in operation_id component section stage attempt exit_code reason rollback generation_id message; do
	printf '%s\n' "$json_out" | grep -q "\"$field\"" || fail "D14: JSON missing field $field"
done
ui_out=$(run_diag ui-summary)
printf '%s\n' "$ui_out" | grep -Eq '"status":[[:space:]]*"error"' || fail "D14: LuCI ui_summary missing status=error"
printf '%s\n' "$ui_out" | grep -Eq '"reason":[[:space:]]*"cleanup_failed"' || fail "D14: LuCI ui_summary missing reason"
pass "[D14] JSON format and LuCI ui_summary expose complete structured error"

# 15. Secret redaction across logread, state file, CLI, JSON, and LuCI
: >"$LOG_FILE"
run_diag record-error '{"operation_id":"lists-20261230-0015","component":"lists","section":"sec_priv","stage":"download","attempt":1,"exit_code":22,"reason":"source_unavailable","rollback":"not_needed","generation_id":"gen-115","stderr":"curl failed https://bob:TopSecret99@sub.example/sub/PRIVATE_SUB_TOKEN_XYZ?token=API_KEY_555 Authorization: Bearer JWT_SECRET_777 option password '\''RouterPass888'\''"}' >/dev/null
cli_sec=$(run_cli list_last_error)
json_sec=$(run_cli list_last_error --json)
ui_sec=$(run_diag ui-summary)
for secret in TopSecret99 PRIVATE_SUB_TOKEN_XYZ API_KEY_555 JWT_SECRET_777 RouterPass888; do
	grep -Fq "$secret" "$DIAG_FILE" && fail "D15: secret '$secret' leaked in diag file"
	grep -Fq "$secret" "$LOG_FILE" && fail "D15: secret '$secret' leaked in logread"
	printf '%s\n' "$cli_sec" | grep -Fq "$secret" && fail "D15: secret '$secret' leaked in CLI"
	printf '%s\n' "$json_sec" | grep -Fq "$secret" && fail "D15: secret '$secret' leaked in JSON"
	printf '%s\n' "$ui_sec" | grep -Fq "$secret" && fail "D15: secret '$secret' leaked in LuCI summary"
done
pass "[D15] zero secrets or config values in logread, state, CLI, JSON, or LuCI"

# --- Full 8-step User Experience Scenario ---
# 1. Establish prior working applied generation
rm -f "$DIAG_FILE" "$GEN_FILE" "$GEN_RT"
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" begin-desired '{"generation_id":"gen-ux-good","sections":["sec_main"],"sources":["community:rkn"]}' >/dev/null
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" mark-staged 1 ""
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" mark-validated 1 ""
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" mark-nft-published 1 "" "none"
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" commit-applied

# 2. Trigger artificial error during real updates.uc list-update (DNS unavailable -> source_unavailable)
cat >"$TMP/mockbin/dig" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$TMP/mockbin/nslookup" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$TMP/mockbin/curl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$TMP/mockbin/dig" "$TMP/mockbin/nslookup" "$TMP/mockbin/curl"

EMPTY_SB="$TMP/etc/sb.json"
printf '{"route":{"rule_set":[]}}\n' >"$EMPTY_SB"
cat >"$TMP/uci/routex" <<EOF
config settings 'settings'
	option update_interval '1h'
	option list_update_enabled '1'
	option config_path '$EMPTY_SB'
EOF

run_ux_update() {
	op_id="$1"
	att="$2"
	PATH="$TMP/mockbin:$PATH" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_UCI_CONFIG_DIR="$TMP/uci" \
	ROUTEX_UCI_SAVEDIR="$TMP/uci_save" \
	ROUTEX_RUNTIME_STATE_DIR="$TMP/run" \
	ROUTEX_LIST_UPDATE_PID_FILE="$TMP/run/list_update.pid" \
	ROUTEX_LIST_UPDATE_LOCK_FILE="$TMP/run/list_update.pid.lock" \
	ROUTEX_LIST_UPDATE_STATE_FILE="$TMP/run/list-update.timestamp" \
	ROUTEX_RELOAD_LOCK_DIR="$TMP/run/reload.lock" \
	ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" \
	ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ROUTEX_LIST_DIAGNOSTICS_FILE="$DIAG_FILE" \
	ROUTEX_LIST_OPERATION_ID="$op_id" \
	ROUTEX_LIST_ATTEMPT="$att" \
	TMP_SING_BOX_FOLDER="$TMP/sing-box" \
	ucode -L "$LIB_DIR" "$UPDATES_UC" list-update
}

if run_ux_update "lists-ux-0001" 1; then
	fail "UX step 2: expected failure when DNS is unavailable"
fi

# 3-6. Inspect via CLI, JSON, LuCI ui_summary, and verify old applied generation intact
run_cli list_last_error | grep -q 'operation_id=lists-ux-0001' || fail "UX step 3: CLI missing operation_id"
run_cli list_last_error --json | grep -Eq '"reason":[[:space:]]*"source_unavailable"' || fail "UX step 4: JSON missing source_unavailable"
run_diag ui-summary | grep -Eq '"applied_generation_id":[[:space:]]*"gen-ux-good"' || fail "UX step 5-6: old applied generation not preserved in LuCI summary"

# 7-8. Fix DNS, retry with same operation_id and attempt=2 -> status=ok, desired_matches_applied=true
cat >"$TMP/mockbin/dig" <<'EOF'
#!/bin/sh
printf '140.82.121.4\n'
exit 0
EOF
cat >"$TMP/mockbin/nslookup" <<'EOF'
#!/bin/sh
printf 'Address: 140.82.121.4\n'
exit 0
EOF
chmod +x "$TMP/mockbin/dig" "$TMP/mockbin/nslookup"

run_ux_update "lists-ux-0001" 2 || fail "UX step 7: retry attempt=2 failed"
run_cli list_last_error | grep -q 'status=ok' || fail "UX step 8: CLI status not ok after retry"
run_cli list_last_error | grep -q 'operation_id=lists-ux-0001' || fail "UX step 8: operation_id not preserved on retry success"
run_cli list_last_error | grep -q 'attempt=2' || fail "UX step 8: attempt=2 not recorded on retry success"
run_diag ui-summary | grep -Eq '"status":[[:space:]]*"ok"' || fail "UX step 8: LuCI summary not ok"
run_diag ui-summary | grep -Eq '"desired_matches_applied":[[:space:]]*true' || fail "UX step 8: desired != applied after retry"
pass "[UX] full 8-step user scenario (error -> CLI/JSON/LuCI -> old state intact -> retry -> ok)"

printf '%s\n' "LIST_DIAGNOSTICS_SUITE=PASS (15/15 + UX)"
harness_finish
