#!/bin/sh
# shellcheck shell=dash
# Comprehensive 13-scenario test suite for RouteX unified list generation
# state model (desired -> staged -> validated -> nft_published -> service_reloaded -> applied / failed).
# Compatible with Ubuntu dash and OpenWrt BusyBox ash.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
GEN_UC="$LIB_DIR/service/list_generation.uc"
UPDATES_UC="$LIB_DIR/components/updates.uc"
STATE_UC="$LIB_DIR/service/state.uc"
ROUTEX_BIN="$ROOT_DIR/routex/files/usr/bin/routex"

# shellcheck source=/dev/null
. "$ROOT_DIR/tests/lib/test_harness.sh"
harness_init "list-generation-state" 120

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
	printf '%s\n' "LIST_GENERATION_STATE_SUITE=SKIP_NO_UCODE"
	harness_finish
	exit 0
fi

TMP="$TEST_TMPDIR"

mkdir -p "$TMP/etc" "$TMP/run" "$TMP/uci" "$TMP/uci_save" "$TMP/mockbin" "$TMP/sing-box/rulesets" "$TMP/sing-box/subscriptions"

PSTATE="$TMP/etc/list-generation-state.json"
RSTATE="$TMP/run/list-generation-state.json"

run_gen() {
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_LIST_GENERATION_STATE_FILE="$PSTATE" \
	ROUTEX_LIST_GENERATION_RUNTIME_FILE="$RSTATE" \
	ucode -L "$LIB_DIR" "$GEN_UC" "$@"
}

json_field() {
	expr="$1"
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_LIST_GENERATION_STATE_FILE="$PSTATE" \
	ROUTEX_LIST_GENERATION_RUNTIME_FILE="$RSTATE" \
	ucode -L "$LIB_DIR" -e "let r = require('service.list_generation').status_report(); print($expr, '\n');"
}

# G01: Full successful lifecycle + CLI text & JSON output
rm -f "$PSTATE" "$RSTATE"
run_gen begin-desired '{"generation_id":"gen-1","sections":["sec_main"],"sources":["community:rkn"],"rulesets":["rkn-list"]}' >/dev/null
run_gen mark-staged 1 ""
run_gen mark-validated 1 ""
run_gen mark-nft-published 1 "" "none"
run_gen mark-service-reloaded 1 "" "none"
run_gen commit-applied

[ "$(json_field 'r.applied.generation_id')" = "gen-1" ] || fail "G01: applied generation_id != gen-1"
[ "$(json_field 'r.applied.stage')" = "applied" ] || fail "G01: applied stage != applied"
[ "$(json_field 'r.applied.validation_result')" = "ok" ] || fail "G01: validation_result != ok"
[ "$(json_field 'r.applied.nft_result')" = "ok" ] || fail "G01: nft_result != ok"
[ "$(json_field 'r.applied.reload_result')" = "ok" ] || fail "G01: reload_result != ok"
[ "$(json_field 'r.desired_matches_applied ? 1 : 0')" = "1" ] || fail "G01: desired_matches_applied should be true"
test -f "$PSTATE" || fail "G01: persistent state file missing"

# Verify CLI text & JSON via routex binary
text_out=$(ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$PSTATE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$RSTATE" ucode -L "$LIB_DIR" "$ROUTEX_BIN" list_generation_status)
printf '%s\n' "$text_out" | grep -q 'in_sync   : yes' || fail "G01: CLI text missing in_sync: yes"
printf '%s\n' "$text_out" | grep -q 'id=gen-1' || fail "G01: CLI text missing id=gen-1"

json_out=$(ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$PSTATE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$RSTATE" ucode -L "$LIB_DIR" "$ROUTEX_BIN" list_generation_status --json)
printf '%s\n' "$json_out" | grep -Eq '"desired_matches_applied":[[:space:]]*true' || fail "G01: CLI JSON missing desired_matches_applied: true"
pass "[G01] full successful lifecycle + CLI text & JSON output"

# G02: Download / stage failure preserves previous applied generation
run_gen begin-desired '{"generation_id":"gen-2-dl","sections":["sec_main"],"sources":["https://example.com/list.txt"],"rulesets":["rkn-list"]}' >/dev/null
run_gen mark-staged 0 "http_503_download_failed"
[ "$(json_field 'r.applied.generation_id')" = "gen-1" ] || fail "G02: previous applied lost"
[ "$(json_field 'r.failed.generation_id')" = "gen-2-dl" ] || fail "G02: failed generation not recorded"
[ "$(json_field 'r.failed.previous_generation_id')" = "gen-1" ] || fail "G02: previous_generation_id mismatch"
pass "[G02] ruleset download failure preserves previous applied generation"

# G03: Parse error during validation preserves previous applied generation
run_gen begin-desired '{"generation_id":"gen-3-parse","sections":["sec_main"],"sources":["https://example.com/bad.json"]}' >/dev/null
run_gen mark-staged 1 ""
run_gen mark-validated 0 "json_parse_error"
[ "$(json_field 'r.applied.generation_id')" = "gen-1" ] || fail "G03: previous applied lost"
[ "$(json_field 'r.failed.validation_result')" = "failed" ] || fail "G03: validation_result != failed"
pass "[G03] parse error recorded as failed while keeping previous applied"

# G04: Validation failure blocks commit_applied invariant
run_gen begin-desired '{"generation_id":"gen-4-val","sections":["sec_main"]}' >/dev/null
run_gen mark-staged 1 ""
if run_gen commit-applied; then
	fail "G04: commit-applied must fail when validation_result != ok"
fi
run_gen mark-validated 0 "invalid_cidr"
[ "$(json_field 'r.applied.generation_id')" = "gen-1" ] || fail "G04: previous applied overwritten"
pass "[G04] validation invariant blocks premature applied promotion"

# G05: nft publication failure triggers failed + rollback_status=ok + keeps gen-1
run_gen begin-desired '{"generation_id":"gen-5-nft","sections":["sec_main"]}' >/dev/null
run_gen mark-staged 1 ""
run_gen mark-validated 1 ""
run_gen mark-nft-published 0 "nft_atomic_switch_failed" "ok"
[ "$(json_field 'r.applied.generation_id')" = "gen-1" ] || fail "G05: previous applied lost on nft failure"
[ "$(json_field 'r.failed.nft_result')" = "failed" ] || fail "G05: nft_result != failed"
[ "$(json_field 'r.failed.rollback_status')" = "ok" ] || fail "G05: rollback_status != ok"
pass "[G05] nft failure preserves previous applied with rollback_status=ok"

# G06 & G07: Reload failure + successful rollback preserves gen-1
run_gen begin-desired '{"generation_id":"gen-6-reload","sections":["sec_main"]}' >/dev/null
run_gen mark-staged 1 ""
run_gen mark-validated 1 ""
run_gen mark-nft-published 1 "" "none"
run_gen mark-service-reloaded 0 "service_reload_timeout" "ok"
[ "$(json_field 'r.applied.generation_id')" = "gen-1" ] || fail "G06: previous applied lost on reload failure"
[ "$(json_field 'r.failed.reload_result')" = "failed" ] || fail "G06: reload_result != failed"
[ "$(json_field 'r.failed.rollback_status')" = "ok" ] || fail "G07: rollback_status != ok"
[ "$(json_field 'r.failed.previous_generation_id')" = "gen-1" ] || fail "G07: previous_generation_id != gen-1"
pass "[G06] service reload failure preserves previous applied"
pass "[G07] rollback metadata tracks previous active generation cleanly"

# G08: Corrupt state file does not break startup or status, and recovers cleanly
printf '{corrupt truncated json' >"$PSTATE"
rm -f "$RSTATE"
[ "$(json_field 'r.recovered_from_corrupt ? 1 : 0')" = "1" ] || fail "G08: corrupt file not flagged as recovered"
[ "$(json_field 'r.applied == null ? 1 : 0')" = "1" ] || fail "G08: corrupt file should yield null applied"
run_gen begin-desired '{"generation_id":"gen-8-rec","sections":["sec_main"],"sources":["community:rkn"]}' >/dev/null
run_gen mark-staged 1 ""
run_gen mark-validated 1 ""
run_gen mark-nft-published 1 "" "none"
run_gen commit-applied
[ "$(json_field 'r.applied.generation_id')" = "gen-8-rec" ] || fail "G08: recovery write failed"
[ "$(json_field 'r.recovered_from_corrupt ? 1 : 0')" = "0" ] || fail "G08: recovered flag should clear after valid write"
pass "[G08] corrupt state file never breaks startup and recovers atomically"

# G09: Idempotent repeat run with identical config_hash
h1=$(json_field 'r.applied.config_hash')
run_gen begin-desired '{"generation_id":"gen-9-rep","sections":["sec_main"],"sources":["community:rkn"]}' >/dev/null
run_gen mark-staged 1 ""
run_gen mark-validated 1 ""
run_gen mark-nft-published 1 "" "none"
run_gen commit-applied
h2=$(json_field 'r.applied.config_hash')
[ "$h1" = "$h2" ] || fail "G09: config_hash changed on identical repeat ($h1 vs $h2)"
[ "$(json_field 'r.desired_matches_applied ? 1 : 0')" = "1" ] || fail "G09: in_sync should remain true"
pass "[G09] repeat run is idempotent with identical config_hash"

# G10: Reboot between stages (runtime dir wiped while staged in progress)
run_gen begin-desired '{"generation_id":"gen-10-mid","sections":["sec_main"],"sources":["community:rkn","community:youtube"]}' >/dev/null
run_gen mark-staged 1 ""
# Simulate reboot: /var/run/routex wiped completely
rm -f "$RSTATE"
[ "$(json_field 'r.applied.generation_id')" = "gen-9-rep" ] || fail "G10: active generation lost across simulated reboot"
[ "$(json_field 'r.staged.generation_id')" = "gen-10-mid" ] || fail "G10: staged state not preserved across reboot"
[ "$(json_field 'r.desired_matches_applied ? 1 : 0')" = "0" ] || fail "G10: desired should differ from applied after mid-stage reboot"
pass "[G10] simulated reboot preserves persistent active generation"

# G11: Concurrent updates serialized under reload lock produce valid atomic JSON
LOCK11="$TMP/run/gen11.lock"
gen_worker() {
	gid="$1"
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" acquire-runtime-dir-lock-wait "$LOCK11" "$$" "10" || exit 1
	run_gen begin-desired "{\"generation_id\":\"$gid\",\"sections\":[\"sec_main\"]}" >/dev/null
	run_gen mark-staged 1 ""
	run_gen mark-validated 1 ""
	run_gen mark-nft-published 1 "" "none"
	run_gen commit-applied
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" release-runtime-dir-lock "$LOCK11" || true
}
gen_worker "gen-11-a" &
pa=$!
gen_worker "gen-11-b" &
pb=$!
wait "$pa" || fail "G11: worker A failed"
wait "$pb" || fail "G11: worker B failed"
[ "$(json_field 'r.recovered_from_corrupt ? 1 : 0')" = "0" ] || fail "G11: concurrent writes corrupted JSON"
applied11=$(json_field 'r.applied.generation_id')
case "$applied11" in
	gen-11-a|gen-11-b) ;;
	*) fail "G11: unexpected applied generation '$applied11'" ;;
esac
test ! -d "$LOCK11" || fail "G11: lock leaked"
pass "[G11] concurrent updates preserve valid atomic JSON state"

# G12: Secret redaction in state file and CLI output
run_gen begin-desired '{"generation_id":"gen-12-sec","sections":["sec_main"],"sources":["https://alice:SuperSecretPass@vpn.example/sub/SECRET_SUB_TOKEN_999?api_key=MY_API_SECRET_777","vless://11111111-2222-3333-4444-555555555555@1.2.3.4:443"],"rulesets":["token=LEAKED_TOKEN_888"]}' >/dev/null
run_gen mark-failed "staged" "Authorization: Bearer TOP_SECRET_JWT_666 password=MY_DB_PASS_555" "ok"
cli_sec=$(run_gen status --json)
for secret in SuperSecretPass SECRET_SUB_TOKEN_999 MY_API_SECRET_777 11111111-2222-3333-4444-555555555555 LEAKED_TOKEN_888 TOP_SECRET_JWT_666 MY_DB_PASS_555; do
	if grep -Fq "$secret" "$PSTATE"; then
		fail "G12: secret '$secret' leaked into persistent state file"
	fi
	if printf '%s\n' "$cli_sec" | grep -Fq "$secret"; then
		fail "G12: secret '$secret' leaked into CLI JSON output"
	fi
done
pass "[G12] zero secrets, tokens, or share links in state file or CLI output"

# G13: desired vs applied tracking + real updates.uc list-update integration
cat >"$TMP/mockbin/logger" <<'EOF'
#!/bin/sh
exit 0
EOF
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
cat >"$TMP/mockbin/curl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$TMP/mockbin/logger" "$TMP/mockbin/dig" "$TMP/mockbin/nslookup" "$TMP/mockbin/curl"

EMPTY_SB="$TMP/etc/sb.json"
printf '{"route":{"rule_set":[]}}\n' >"$EMPTY_SB"
cat >"$TMP/uci/routex" <<EOF
config settings 'settings'
	option update_interval '1h'
	option list_update_enabled '1'
	option config_path '$EMPTY_SB'
EOF

rm -f "$PSTATE" "$RSTATE"
PATH="$TMP/mockbin:$PATH" \
ROUTEX_LIB="$LIB_DIR" \
ROUTEX_UCI_CONFIG_DIR="$TMP/uci" \
ROUTEX_UCI_SAVEDIR="$TMP/uci_save" \
ROUTEX_RUNTIME_STATE_DIR="$TMP/run" \
ROUTEX_LIST_UPDATE_PID_FILE="$TMP/run/list_update.pid" \
ROUTEX_LIST_UPDATE_LOCK_FILE="$TMP/run/list_update.pid.lock" \
ROUTEX_LIST_UPDATE_STATE_FILE="$TMP/run/list-update.timestamp" \
ROUTEX_RELOAD_LOCK_DIR="$TMP/run/reload.lock" \
ROUTEX_LIST_GENERATION_STATE_FILE="$PSTATE" \
ROUTEX_LIST_GENERATION_RUNTIME_FILE="$RSTATE" \
TMP_SING_BOX_FOLDER="$TMP/sing-box" \
ucode -L "$LIB_DIR" "$UPDATES_UC" list-update || fail "G13: updates.uc list-update failed"

[ "$(json_field 'r.desired_matches_applied ? 1 : 0')" = "1" ] || fail "G13: desired != applied after real list-update"
[ "$(json_field 'r.applied.stage')" = "applied" ] || fail "G13: real list-update did not reach applied stage"
pass "[G13] desired matches applied after real updates.uc list-update"

printf '%s\n' "LIST_GENERATION_STATE_SUITE=PASS (13/13)"
harness_finish
