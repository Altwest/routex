#!/bin/sh
# shellcheck shell=dash
# Behavioral test suite for RouteX list update locking, queueing, CLI/scheduler
# execution, reload contention, and atomic shadow-set nft publication.
# Compatible with Ubuntu dash and OpenWrt BusyBox ash.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
UPDATES_UC="$LIB_DIR/components/updates.uc"
APPLY_UC="$LIB_DIR/nft/apply.uc"
STATE_UC="$LIB_DIR/service/state.uc"
LIST_QUEUE_UC="$LIB_DIR/service/list_queue.uc"

# shellcheck source=/dev/null
. "$ROOT_DIR/tests/lib/test_harness.sh"
harness_init "list-update-lock" "${ROUTEX_LOCK_TEST_TIMEOUT:-90}"

fail() {
	test_fail "$*"
	exit 1
}

pass() {
	test_pass "$*"
}

test -f "$UPDATES_UC" || fail "updates.uc is missing"
test -f "$APPLY_UC" || fail "nft/apply.uc is missing"
test -f "$STATE_UC" || fail "service/state.uc is missing"
test -f "$LIST_QUEUE_UC" || fail "service/list_queue.uc is missing"

# --- Static contract guards (retained alongside full behavioral suite) ---

block=$(awk '
/^function finish_section_nft_collection\(/ { in_block=1 }
in_block { print }
in_block && /^function / && $0 !~ /^function finish_section_nft_collection\(/ { exit }
' "$UPDATES_UC")

case "$block" in
	*"acquire_runtime_lock(RELOAD_LOCK_DIR, true)"*) ;;
	*) fail "section list publication must wait for the reload lock" ;;
esac

case "$block" in
	*"acquire_runtime_lock(RELOAD_LOCK_DIR, false)"*)
		fail "section list publication must not fail immediately on a busy reload lock" ;;
esac

replace_block=$(awk '
/^function nft_replace_section_subnets\(/ { in_block=1 }
in_block { print }
in_block && /^function / && $0 !~ /^function nft_replace_section_subnets\(/ { exit }
' "$APPLY_UC")

case "$replace_block" in
	*'run_args([ "nft", "flush", "set"'*)
		fail "nft_replace_section_subnets must never flush live sets via run_args outside a transaction" ;;
esac

case "$replace_block" in
	*"shadow_sets"*"commit_live_switch"*) ;;
	*) fail "nft_replace_section_subnets must stage shadow sets and commit atomically" ;;
esac

printf '%s\n' "LIST_UPDATE_RELOAD_LOCK_REGRESSION=PASS"

if ! command -v ucode >/dev/null 2>&1; then
	test_start "PREFLIGHT" "ucode runtime"
	test_skip "ucode_not_installed"
	printf '%s\n' "LIST_UPDATE_BEHAVIORAL_SUITE=SKIP_NO_UCODE"
	harness_finish
	exit 0
fi

# --- Isolated TMPDIR, watchdog timeout, and guaranteed trap cleanup via test_harness.sh ---

TMP="$TEST_TMPDIR"
BG_PIDS=""
cleanup_bg_pids() {
	for _p in $BG_PIDS; do
		kill -9 "$_p" 2>/dev/null || true
	done
}
harness_add_cleanup cleanup_bg_pids

mkdir -p "$TMP/mockbin" "$TMP/state" "$TMP/work" "$TMP/locks" "$TMP/uci" "$TMP/uci_save" "$TMP/run" "$TMP/sing-box/rulesets" "$TMP/sing-box/subscriptions"

# Mock logger, nslookup, curl for fully offline isolated CLI/scheduler tests
cat >"$TMP/mockbin/logger" <<'EOF'
#!/bin/sh
if [ -n "${MOCK_NFT_STATE_DIR:-}" ]; then
	printf '%s\n' "$*" >>"$MOCK_NFT_STATE_DIR/logger.log"
fi
exit 0
EOF
chmod +x "$TMP/mockbin/logger"

cat >"$TMP/mockbin/nslookup" <<'EOF'
#!/bin/sh
printf 'Server: 127.0.0.1\nAddress: 127.0.0.1:53\nName: github.com\nAddress: 140.82.121.4\n'
exit 0
EOF
chmod +x "$TMP/mockbin/nslookup"

cat >"$TMP/mockbin/dig" <<'EOF'
#!/bin/sh
printf '140.82.121.4\n'
exit 0
EOF
chmod +x "$TMP/mockbin/dig"

cat >"$TMP/mockbin/curl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$TMP/mockbin/curl"

# Stateful transactional mock nft with kernel commit lock & fault injection
cat >"$TMP/mockbin/nft" <<'EOF'
#!/bin/sh
set -eu

STATE_DIR="${MOCK_NFT_STATE_DIR:?}"
SETS_DIR="$STATE_DIR/sets"
KLOCK="$STATE_DIR/kernel.lock"
mkdir -p "$SETS_DIR"

acquire_k() {
	i=0
	while ! mkdir "$KLOCK" 2>/dev/null; do
		i=$((i + 1))
		[ "$i" -gt 200 ] && exit 1
		sleep 0.05 2>/dev/null || sleep 1
	done
}

release_k() {
	rmdir "$KLOCK" 2>/dev/null || true
}

inc_counter() {
	f="$STATE_DIR/$1"
	v=0
	[ -f "$f" ] && v=$(cat "$f")
	printf '%s\n' "$((v + 1))" >"$f"
}

fail_mode=""
[ -f "$STATE_DIR/fail_mode" ] && fail_mode=$(cat "$STATE_DIR/fail_mode")

if [ "${1:-}" = "-j" ] && [ "${2:-}" = "list" ] && [ "${3:-}" = "tables" ]; then
	printf '{"nftables":[{"table":{"family":"inet","name":"RouteXTable"}}]}\n'
	exit 0
fi

if [ "${1:-}" = "list" ] && [ "${2:-}" = "set" ]; then
	set_name="${5:-}"
	if [ "$fail_mode" = "fail_shadow_verify" ]; then
		case "$set_name" in
			*_sh_*) exit 1 ;;
		esac
	fi
	acquire_k
	if [ -f "$SETS_DIR/$set_name" ]; then
		printf 'table inet %s {\n\tset %s {\n\t\telements = { %s }\n\t}\n}\n' \
			"${4:-RouteXTable}" "$set_name" "$(tr '\n' ' ' <"$SETS_DIR/$set_name")"
		release_k
		exit 0
	fi
	release_k
	exit 1
fi

if [ "${1:-}" = "flush" ] && [ "${2:-}" = "set" ]; then
	acquire_k
	inc_counter "direct_flush_count"
	set_name="${5:-}"
	[ -f "$SETS_DIR/$set_name" ] && : >"$SETS_DIR/$set_name"
	release_k
	exit 0
fi

if [ "${1:-}" = "delete" ] && [ "${2:-}" = "set" ]; then
	acquire_k
	set_name="${5:-}"
	rm -f "$SETS_DIR/$set_name"
	release_k
	exit 0
fi

if [ "${1:-}" = "-f" ] && [ "${2:-}" = "-" ]; then
	acquire_k
	inc_counter "tx_count"
	script="$STATE_DIR/tx_$$.nft"
	cat >"$script"

	has_flush=0
	grep -q '^flush set ' "$script" && has_flush=1
	has_shadow=0
	grep -q '_sh_' "$script" && has_shadow=1

	if [ "$fail_mode" = "slow_switch" ] && [ "$has_flush" -eq 1 ]; then
		: >"$STATE_DIR/in_slow_switch"
		release_k
		sleep 1
		acquire_k
	fi

	case "$fail_mode" in
		fail_shadow)
			if [ "$has_shadow" -eq 1 ] && [ "$has_flush" -eq 0 ]; then
				rm -f "$script"
				release_k
				exit 1
			fi ;;
		fail_switch_all)
			if [ "$has_flush" -eq 1 ]; then
				inc_counter "switch_fail_count"
				rm -f "$script"
				release_k
				exit 1
			fi ;;
		fail_switch_once)
			if [ "$has_flush" -eq 1 ]; then
				inc_counter "switch_fail_count"
				sf=$(cat "$STATE_DIR/switch_fail_count")
				if [ "$sf" -eq 1 ]; then
					rm -f "$script"
					release_k
					exit 1
				fi
			fi ;;
	esac

	STAGE="$STATE_DIR/stage_$$"
	rm -rf "$STAGE"
	mkdir -p "$STAGE"
	for f in "$SETS_DIR"/*; do
		[ -f "$f" ] || continue
		cp "$f" "$STAGE/"
	done

	while IFS= read -r line; do
		case "$line" in
			"add set inet "*)
				set -- $line
				: >"$STAGE/$5"
				;;
			"flush set inet "*)
				set -- $line
				if [ ! -f "$STAGE/$5" ]; then
					rm -rf "$STAGE" "$script"
					release_k
					exit 1
				fi
				: >"$STAGE/$5"
				;;
			"add element inet "*)
				set -- $line
				if [ ! -f "$STAGE/$5" ]; then
					rm -rf "$STAGE" "$script"
					release_k
					exit 1
				fi
				elems=${line#*\{ }
				elems=${elems% \}}
				printf '%s\n' "$elems" >>"$STAGE/$5"
				;;
			"delete set inet "*)
				set -- $line
				rm -f "$STAGE/$5"
				;;
			"add rule inet "*)
				inc_counter "rules_count"
				;;
		esac
	done <"$script"

	rm -rf "$SETS_DIR"
	mv "$STAGE" "$SETS_DIR"
	rm -f "$script"
	release_k
	exit 0
fi

exit 0
EOF
chmod +x "$TMP/mockbin/nft"

# Fixture with two sections: sec_main and sec_alt
FIXTURE="$TMP/work/fixture.json"
cat >"$FIXTURE" <<'EOF'
{
  "settings": {},
  "sections": [
    {
      ".name": "sec_main",
      ".type": "section",
      "enabled": "1",
      "action": "proxy",
      "ip_cidr": "192.0.2.10/32"
    },
    {
      ".name": "sec_alt",
      ".type": "section",
      "enabled": "1",
      "action": "proxy",
      "ip_cidr": "192.0.2.20/32"
    }
  ]
}
EOF

# Isolated UCI config for CLI/scheduler tests (T09, T10)
EMPTY_SB="$TMP/work/sing-box-empty.json"
printf '{"route":{"rule_set":[]}}\n' >"$EMPTY_SB"

cat >"$TMP/uci/routex" <<EOF
config settings 'settings'
	option update_interval '1h'
	option list_update_enabled '1'
	option config_path '$EMPTY_SB'
EOF

PLAIN_V1="$TMP/work/v1.txt"
printf '198.51.100.0/24\n2001:db8:2::/48\n' >"$PLAIN_V1"

PLAIN_V2="$TMP/work/v2.txt"
printf '203.0.113.0/24\n2001:db8:3::/48\n' >"$PLAIN_V2"

PLAIN_ALT="$TMP/work/alt.txt"
printf '198.18.42.0/24\n2001:db8:4::/48\n' >"$PLAIN_ALT"

make_manifest() {
	out="$1"
	sec="$2"
	ip="$3"
	path="$4"
	cat >"$out" <<EOF
{
  "section": {
    ".name": "$sec",
    ".type": "section",
    "enabled": "1",
    "action": "proxy",
    "ip_cidr": "$ip"
  },
  "inputs": [
    { "kind": "plain", "path": "$path", "label": "lock-test" }
  ]
}
EOF
}

M_V1="$TMP/work/m_v1.json"
M_V2="$TMP/work/m_v2.json"
M_ALT="$TMP/work/m_alt.json"
make_manifest "$M_V1" sec_main "192.0.2.10/32" "$PLAIN_V1"
make_manifest "$M_V2" sec_main "192.0.2.10/32" "$PLAIN_V2"
make_manifest "$M_ALT" sec_alt "192.0.2.20/32" "$PLAIN_ALT"

MAIN_V4="routex_rule_sec_main_subnets"
MAIN_V6="routex_rule_sec_main_subnets6"
MAIN_IP4="routex_rule_sec_main_ip_ports"
MAIN_IP6="routex_rule_sec_main_ip6_ports"
ALT_V4="routex_rule_sec_alt_subnets"
ALT_V6="routex_rule_sec_alt_subnets6"
ALT_IP4="routex_rule_sec_alt_ip_ports"
ALT_IP6="routex_rule_sec_alt_ip6_ports"

reset_state() {
	mode="$1"
	rm -rf "$TMP/state"
	mkdir -p "$TMP/state/sets"
	printf '10.10.0.0/16\n' >"$TMP/state/sets/$MAIN_V4"
	printf '2001:db8:1::/48\n' >"$TMP/state/sets/$MAIN_V6"
	printf '10.10.1.1 . 443\n' >"$TMP/state/sets/$MAIN_IP4"
	printf '2001:db8:1::1 . 443\n' >"$TMP/state/sets/$MAIN_IP6"
	printf '10.20.0.0/16\n' >"$TMP/state/sets/$ALT_V4"
	printf '2001:db8:9::/48\n' >"$TMP/state/sets/$ALT_V6"
	printf '10.20.2.2 . 80\n' >"$TMP/state/sets/$ALT_IP4"
	printf '2001:db8:9::2 . 80\n' >"$TMP/state/sets/$ALT_IP6"
	printf '1\n' >"$TMP/state/rules_count"
	printf '0\n' >"$TMP/state/direct_flush_count"
	printf '0\n' >"$TMP/state/tx_count"
	printf '%s\n' "$mode" >"$TMP/state/fail_mode"
	: >"$TMP/state/logger.log"
}

lock_acquire_wait() {
	dir="$1"
	pid="$2"
	timeout_s="$3"
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" acquire-runtime-dir-lock-wait "$dir" "$pid" "$timeout_s"
}

lock_acquire_nowait() {
	dir="$1"
	pid="$2"
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" acquire-runtime-dir-lock "$dir" "$pid"
}

lock_release() {
	dir="$1"
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" release-runtime-dir-lock "$dir"
}

run_replace() {
	sec="$1"
	man="$2"
	PATH="$TMP/mockbin:$PATH" \
	MOCK_NFT_STATE_DIR="$TMP/state" \
	ROUTEX_LIB="$LIB_DIR" \
	ucode -L "$LIB_DIR" "$APPLY_UC" nft-replace-section-subnets-fixture "$FIXTURE" "$sec" "$man" RouteXTable
}

publish_with_reload_lock() {
	lock_dir="$1"
	sec="$2"
	man="$3"
	wait_s="${4:-10}"
	lock_acquire_wait "$lock_dir" "$$" "$wait_s" || return 2
	rc=0
	run_replace "$sec" "$man" || rc=$?
	lock_release "$lock_dir" || true
	return "$rc"
}

assert_main_old_preserved() {
	lbl="$1"
	grep -qx '10.10.0.0/16' "$TMP/state/sets/$MAIN_V4" || fail "$lbl: old IPv4 lost"
	grep -qx '2001:db8:1::/48' "$TMP/state/sets/$MAIN_V6" || fail "$lbl: old IPv6 lost"
	grep -qx '10.10.1.1 . 443' "$TMP/state/sets/$MAIN_IP4" || fail "$lbl: old ip_ports lost"
	grep -qx '2001:db8:1::1 . 443' "$TMP/state/sets/$MAIN_IP6" || fail "$lbl: old ip6_ports lost"
	grep -q '198.51.100.0/24' "$TMP/state/sets/$MAIN_V4" && fail "$lbl: new IPv4 leaked into old set"
	return 0
}

assert_clean_nft() {
	lbl="$1"
	for f in "$TMP/state/sets"/*_sh_*; do
		[ -f "$f" ] && fail "$lbl: leftover shadow set $(basename "$f")"
	done
	[ "$(cat "$TMP/state/direct_flush_count")" = "0" ] || fail "$lbl: non-atomic direct flush detected"
	[ "$(cat "$TMP/state/rules_count")" = "1" ] || fail "$lbl: duplicate rules detected"
}

before_tmp_dirs=$(find /tmp -maxdepth 1 -name 'routex-section-nft.*' 2>/dev/null | wc -l)

# ---------------------------------------------------------------------------
# T01 & T02: Start update while reload-lock is held; wait for lock release
# ---------------------------------------------------------------------------
reset_state "none"
LOCK01="$TMP/locks/reload_t01.lock"
(
	lock_acquire_nowait "$LOCK01" "$$" || exit 1
	: >"$TMP/work/t01_locked"
	sleep 1
	: >"$TMP/work/t01_releasing"
	lock_release "$LOCK01"
) &
holder_pid=$!
BG_PIDS="$BG_PIDS $holder_pid"

w=0
while [ ! -f "$TMP/work/t01_locked" ] && [ "$w" -lt 50 ]; do
	w=$((w + 1))
	sleep 0.05 2>/dev/null || sleep 1
done
[ -f "$TMP/work/t01_locked" ] || fail "T01: holder failed to acquire reload lock"

# Non-waiting acquire must be rejected while held (proves lock is genuinely busy)
if lock_acquire_nowait "$LOCK01" "$$"; then
	fail "T01: reload lock was not busy"
fi

# Waiting publisher must block until holder releases, then publish cleanly
publish_with_reload_lock "$LOCK01" sec_main "$M_V1" 10 || fail "T02: waiting publisher failed"
wait "$holder_pid" || fail "T01: holder exited non-zero"
[ -f "$TMP/work/t01_releasing" ] || fail "T02: publisher ran before lock holder released"
grep -q '198.51.100.0/24' "$TMP/state/sets/$MAIN_V4" || fail "T02: new set not published after lock release"
test ! -d "$LOCK01" || fail "T02: reload lock left behind"
assert_clean_nft "T01/T02"
pass "[T01] start update while reload-lock is busy"
pass "[T02] wait for reload-lock release and complete publication"

# ---------------------------------------------------------------------------
# T03: Start second update while first is active (service/list_queue.uc)
# ---------------------------------------------------------------------------
Q_LOCK="$TMP/locks/list_update_t03.lock"
Q_PEND="$TMP/locks/list_update_t03.pending"
Q_OUT="$TMP/work/t03_queue.out"
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" -e "
let q1 = require('service.list_queue').create('$Q_LOCK', '$Q_PEND');
let q2 = require('service.list_queue').create('$Q_LOCK', '$Q_PEND');
let b1 = q1.begin(true);
let b2 = q2.begin(true);
let pending_exists = require('fs').lstat('$Q_PEND') != null;
let rescheduled = false;
let e1 = q1.end(function() { rescheduled = true; return true; });
let b3 = q2.begin(true);
let e3 = q2.end(function() { return true; });
print(sprintf('%d:%d:%d:%d:%d:%d:%d\n', b1?1:0, b2?1:0, pending_exists?1:0, rescheduled?1:0, e1?1:0, b3?1:0, e3?1:0));
" >"$Q_OUT"
[ "$(cat "$Q_OUT")" = "1:0:1:1:1:1:1" ] || fail "T03: list_queue coalescing failed ($(cat "$Q_OUT"))"
test ! -e "$Q_PEND" || fail "T03: pending marker not consumed by queued run"
pass "[T03] second update queued behind active worker and drained on completion"

# ---------------------------------------------------------------------------
# T04: No concurrent publication of the same section
# ---------------------------------------------------------------------------
reset_state "none"
LOCK04="$TMP/locks/reload_t04.lock"
publish_with_reload_lock "$LOCK04" sec_main "$M_V1" 10 &
p4a=$!
publish_with_reload_lock "$LOCK04" sec_main "$M_V2" 10 &
p4b=$!
BG_PIDS="$BG_PIDS $p4a $p4b"
wait "$p4a" || fail "T04: worker A failed"
wait "$p4b" || fail "T04: worker B failed"
has_v1=0; grep -q '198.51.100.0/24' "$TMP/state/sets/$MAIN_V4" && has_v1=1
has_v2=0; grep -q '203.0.113.0/24' "$TMP/state/sets/$MAIN_V4" && has_v2=1
[ "$((has_v1 + has_v2))" -eq 1 ] || fail "T04: mixed/empty generation (v1=$has_v1 v2=$has_v2)"
test ! -d "$LOCK04" || fail "T04: lock leaked"
assert_clean_nft "T04"
pass "[T04] serialized same-section publication leaves single coherent generation"

# ---------------------------------------------------------------------------
# T05: Simultaneous update of different sections
# ---------------------------------------------------------------------------
reset_state "none"
run_replace sec_main "$M_V1" &
p5a=$!
run_replace sec_alt "$M_ALT" &
p5b=$!
BG_PIDS="$BG_PIDS $p5a $p5b"
wait "$p5a" || fail "T05: sec_main failed"
wait "$p5b" || fail "T05: sec_alt failed"
grep -q '198.51.100.0/24' "$TMP/state/sets/$MAIN_V4" || fail "T05: sec_main IPv4 missing"
grep -q '198.18.42.0/24' "$TMP/state/sets/$ALT_V4" || fail "T05: sec_alt IPv4 missing"
grep -q '198.18.42.0/24' "$TMP/state/sets/$MAIN_V4" && fail "T05: cross-contamination alt->main"
grep -q '198.51.100.0/24' "$TMP/state/sets/$ALT_V4" && fail "T05: cross-contamination main->alt"
assert_clean_nft "T05"
pass "[T05] simultaneous update of different sections isolated cleanly"

# ---------------------------------------------------------------------------
# T06 & T07: Lock released after success AND after error
# ---------------------------------------------------------------------------
reset_state "none"
LOCK06="$TMP/locks/reload_t06.lock"
publish_with_reload_lock "$LOCK06" sec_main "$M_V1" 5 || fail "T06: expected success"
test ! -d "$LOCK06" || fail "T06: reload lock not released after success"
pass "[T06] reload-lock released after successful update"

reset_state "fail_switch_all"
LOCK07="$TMP/locks/reload_t07.lock"
if publish_with_reload_lock "$LOCK07" sec_main "$M_V1" 5; then
	fail "T07: expected failure on nft switch error"
fi
test ! -d "$LOCK07" || fail "T07: reload lock not released after failure"
assert_main_old_preserved "T07"
assert_clean_nft "T07"
pass "[T07] reload-lock released after error and old sets preserved"

# ---------------------------------------------------------------------------
# T08: Stale-lock recovery after dead owner PID
# ---------------------------------------------------------------------------
reset_state "none"
LOCK08="$TMP/locks/reload_t08.lock"
sh -c 'exit 0' &
dead_pid=$!
wait "$dead_pid"
mkdir -p "$LOCK08"
printf '%s\n' "$dead_pid" >"$LOCK08/pid"
publish_with_reload_lock "$LOCK08" sec_main "$M_V2" 5 || fail "T08: failed to recover stale lock"
test ! -d "$LOCK08" || fail "T08: lock remained after stale-lock recovery"
grep -q '203.0.113.0/24' "$TMP/state/sets/$MAIN_V4" || fail "T08: v2 not published after recovery"
assert_clean_nft "T08"
pass "[T08] stale-lock recovered automatically from dead PID"

# ---------------------------------------------------------------------------
# T09 & T10: Real CLI (list-update) and Scheduler (list-update-if-due)
# ---------------------------------------------------------------------------
run_updates_cli() {
	op="$1"
	PATH="$TMP/mockbin:$PATH" \
	MOCK_NFT_STATE_DIR="$TMP/state" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_UCI_CONFIG_DIR="$TMP/uci" \
	ROUTEX_UCI_SAVEDIR="$TMP/uci_save" \
	ROUTEX_RUNTIME_STATE_DIR="$TMP/run" \
	ROUTEX_LIST_UPDATE_PID_FILE="$TMP/run/list_update.pid" \
	ROUTEX_LIST_UPDATE_LOCK_FILE="$TMP/run/list_update.pid.lock" \
	ROUTEX_LIST_UPDATE_STATE_FILE="$TMP/run/list-update.timestamp" \
	ROUTEX_RELOAD_LOCK_DIR="$TMP/run/reload.lock" \
	TMP_SING_BOX_FOLDER="$TMP/sing-box" \
	ucode -L "$LIB_DIR" "$UPDATES_UC" "$op"
}

reset_state "none"
rm -f "$TMP/run/list-update.timestamp" "$TMP/run/list_update.pid" "$TMP/run/list_update.pid.pending"
run_updates_cli "list-update" || fail "T09: CLI list-update exited non-zero"
test -s "$TMP/run/list-update.timestamp" || fail "T09: CLI list-update did not write timestamp"
test ! -e "$TMP/run/list_update.pid" || fail "T09: stale list_update.pid left behind"
test ! -d "$TMP/run/reload.lock" || fail "T09: stale reload.lock left behind"
pass "[T09] CLI list-update executes cleanly and cleans up PID/lock state"

# T10a: Scheduler not due (fresh timestamp from T09) -> exits 0 without updating timestamp
ts_before=$(cat "$TMP/run/list-update.timestamp")
run_updates_cli "list-update-if-due" || fail "T10a: scheduler list-update-if-due (not due) exited non-zero"
ts_after_not_due=$(cat "$TMP/run/list-update.timestamp")
[ "$ts_before" = "$ts_after_not_due" ] || fail "T10a: scheduler ran list-update even though interval not elapsed"

# T10b: Scheduler due (old timestamp 1000) -> executes list-update and refreshes timestamp
printf '1000\n' >"$TMP/run/list-update.timestamp"
run_updates_cli "list-update-if-due" || fail "T10b: scheduler list-update-if-due (due) exited non-zero"
ts_after_due=$(cat "$TMP/run/list-update.timestamp")
[ "$ts_after_due" -gt 1000 ] || fail "T10b: scheduler did not run update when due (ts=$ts_after_due)"
test ! -e "$TMP/run/list_update.pid" || fail "T10b: stale list_update.pid after scheduler run"
pass "[T10] scheduler list-update-if-due respects interval (skip when fresh, run when due)"

# ---------------------------------------------------------------------------
# T11: Reload/restart triggered while list publication is active
# ---------------------------------------------------------------------------
reset_state "slow_switch"
LOCK11="$TMP/locks/reload_t11.lock"
publish_with_reload_lock "$LOCK11" sec_main "$M_V1" 10 &
pub11_pid=$!
BG_PIDS="$BG_PIDS $pub11_pid"

w=0
while [ ! -f "$TMP/state/in_slow_switch" ] && [ "$w" -lt 80 ]; do
	w=$((w + 1))
	sleep 0.05 2>/dev/null || sleep 1
done
[ -f "$TMP/state/in_slow_switch" ] || fail "T11: publisher did not enter slow switch"

# Concurrent reload must wait for reload-lock, then acquire and release cleanly
(
	lock_acquire_wait "$LOCK11" "$$" 10 || exit 1
	: >"$TMP/work/t11_reload_ran"
	lock_release "$LOCK11"
) &
reload11_pid=$!
BG_PIDS="$BG_PIDS $reload11_pid"

wait "$pub11_pid" || fail "T11: publisher failed during concurrent reload"
wait "$reload11_pid" || fail "T11: concurrent reload failed to acquire lock"
[ -f "$TMP/work/t11_reload_ran" ] || fail "T11: reload never ran"
grep -q '198.51.100.0/24' "$TMP/state/sets/$MAIN_V4" || fail "T11: v1 lost after reload contention"
test ! -d "$LOCK11" || fail "T11: lock leaked after reload contention"
assert_clean_nft "T11"
pass "[T11] concurrent reload/restart serialized cleanly with active list publication"

# ---------------------------------------------------------------------------
# T12, T13, T14: nft failure, atomic retry after transient failure, old sets preserved
# ---------------------------------------------------------------------------
reset_state "fail_shadow"
if run_replace sec_main "$M_V1"; then fail "T12a: expected failure on shadow phase"; fi
assert_main_old_preserved "T12a"
assert_clean_nft "T12a"

reset_state "fail_switch_all"
if run_replace sec_main "$M_V1"; then fail "T12b: expected failure on switch phase"; fi
assert_main_old_preserved "T12b"
assert_clean_nft "T12b"
pass "[T12] nft failure during publication handled cleanly"

reset_state "fail_switch_once"
run_replace sec_main "$M_V1" || fail "T13: expected atomic retry to succeed"
grep -q '198.51.100.0/24' "$TMP/state/sets/$MAIN_V4" || fail "T13: new IPv4 missing after retry"
grep -q '10.10.0.0/16' "$TMP/state/sets/$MAIN_V4" && fail "T13: stale IPv4 remained after retry"
assert_clean_nft "T13"
pass "[T13] atomic retry succeeds after transient nft failure without non-atomic flush"

reset_state "fail_shadow_verify"
if run_replace sec_main "$M_V1"; then fail "T14: expected failure on shadow verify"; fi
assert_main_old_preserved "T14"
assert_clean_nft "T14"
pass "[T14] previous nft sets preserved intact after failed update"

# Final hygiene check: zero leaked /tmp/routex-section-nft.* dirs
after_tmp_dirs=$(find /tmp -maxdepth 1 -name 'routex-section-nft.*' 2>/dev/null | wc -l)
[ "$after_tmp_dirs" -le "$before_tmp_dirs" ] || fail "Leaked /tmp/routex-section-nft.* directories"

printf '%s\n' "LIST_UPDATE_NFT_RETRY_REGRESSION=PASS"
printf '%s\n' "LIST_UPDATE_LOCK_BEHAVIORAL_SUITE=PASS (14/14)"
harness_finish
