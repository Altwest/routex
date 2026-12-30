#!/bin/sh
# shellcheck shell=dash
# Comprehensive 13-scenario concurrency, metadata, stale-lock, timeout, and
# deadlock-freedom test suite for RouteX lock mechanisms.
# Compatible with Ubuntu dash and OpenWrt BusyBox ash.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
STATE_UC="$LIB_DIR/service/state.uc"
APPLY_UC="$LIB_DIR/nft/apply.uc"
DIAG_UC="$LIB_DIR/service/list_diagnostics.uc"
GEN_UC="$LIB_DIR/service/list_generation.uc"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

pass() {
	printf 'PASS: %s\n' "$*"
}

if ! command -v ucode >/dev/null 2>&1; then
	printf '%s\n' "LOCK_CONCURRENCY_SUITE=SKIP_NO_UCODE"
	exit 0
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/routex-lock-conc.XXXXXX")
export TMPDIR="$TMP"

BG_PIDS=""
WATCHDOG_PID=""
SELF_PID="$$"

cleanup() {
	if [ -n "$WATCHDOG_PID" ]; then
		kill "$WATCHDOG_PID" 2>/dev/null || true
	fi
	for p in $BG_PIDS; do
		kill -9 "$p" 2>/dev/null || true
	done
	rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

(
	sleep 90
	printf 'FAIL: test_lock_concurrency.sh timed out (possible deadlock)\n' >&2
	kill -TERM "$SELF_PID" 2>/dev/null || true
	sleep 1
	kill -KILL "$SELF_PID" 2>/dev/null || true
) &
WATCHDOG_PID=$!

mkdir -p "$TMP/mockbin" "$TMP/locks" "$TMP/state" "$TMP/work" "$TMP/etc" "$TMP/run"

DIAG_FILE="$TMP/etc/list-diagnostics.json"
GEN_FILE="$TMP/etc/list-generation-state.json"
GEN_RT="$TMP/run/list-generation-state.json"
LOG_FILE="$TMP/run/lock.log"

cat >"$TMP/mockbin/logger" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$LOG_FILE"
exit 0
EOF
chmod +x "$TMP/mockbin/logger"

# Minimal transactional mock nft
cat >"$TMP/mockbin/nft" <<'EOF'
#!/bin/sh
set -eu
SDIR="${MOCK_NFT_STATE_DIR:?}"
SETS="$SDIR/sets"
KL="$SDIR/k.lock"
mkdir -p "$SETS"
ak() { i=0; while ! mkdir "$KL" 2>/dev/null; do i=$((i+1)); [ "$i" -gt 200 ] && exit 1; sleep 0.05 2>/dev/null || sleep 1; done; }
rk() { rmdir "$KL" 2>/dev/null || true; }
if [ "${1:-}" = "-j" ] && [ "${2:-}" = "list" ] && [ "${3:-}" = "tables" ]; then
	printf '{"nftables":[{"table":{"family":"inet","name":"RouteXTable"}}]}\n'; exit 0
fi
if [ "${1:-}" = "list" ] && [ "${2:-}" = "set" ]; then
	[ -f "$SETS/${5:-}" ] && exit 0 || exit 1
fi
if [ "${1:-}" = "delete" ] && [ "${2:-}" = "set" ]; then
	ak; rm -f "$SETS/${5:-}"; rk; exit 0
fi
if [ "${1:-}" = "-f" ] && [ "${2:-}" = "-" ]; then
	ak
	sc="$SDIR/tx_$$.nft"; cat >"$sc"
	st="$SDIR/st_$$"; rm -rf "$st"; mkdir -p "$st"
	for f in "$SETS"/*; do [ -f "$f" ] && cp "$f" "$st/"; done
	while IFS= read -r line; do
		case "$line" in
			"add set inet "*) set -- $line; : >"$st/$5" ;;
			"flush set inet "*) set -- $line; [ -f "$st/$5" ] || { rm -rf "$st" "$sc"; rk; exit 1; }; : >"$st/$5" ;;
			"add element inet "*) set -- $line; [ -f "$st/$5" ] || { rm -rf "$st" "$sc"; rk; exit 1; }; e=${line#*\{ }; e=${e% \}}; printf '%s\n' "$e" >>"$st/$5" ;;
			"delete set inet "*) set -- $line; rm -f "$st/$5" ;;
		esac
	done <"$sc"
	rm -rf "$SETS"; mv "$st" "$SETS"; rm -f "$sc"
	rk; exit 0
fi
exit 0
EOF
chmod +x "$TMP/mockbin/nft"

FIXTURE="$TMP/work/fixture.json"
cat >"$FIXTURE" <<'EOF'
{
  "settings": {},
  "sections": [
    { ".name": "sec_a", ".type": "section", "enabled": "1", "action": "proxy", "ip_cidr": "192.0.2.1/32" },
    { ".name": "sec_b", ".type": "section", "enabled": "1", "action": "proxy", "ip_cidr": "192.0.2.2/32" }
  ]
}
EOF

printf '198.51.100.0/24\n' >"$TMP/work/a1.txt"
printf '203.0.113.0/24\n' >"$TMP/work/a2.txt"
printf '198.18.50.0/24\n' >"$TMP/work/b1.txt"

cat >"$TMP/work/ma1.json" <<EOF
{"section":{".name":"sec_a",".type":"section","enabled":"1","action":"proxy","ip_cidr":"192.0.2.1/32"},"inputs":[{"kind":"plain","path":"$TMP/work/a1.txt","label":"a1"}]}
EOF
cat >"$TMP/work/ma2.json" <<EOF
{"section":{".name":"sec_a",".type":"section","enabled":"1","action":"proxy","ip_cidr":"192.0.2.1/32"},"inputs":[{"kind":"plain","path":"$TMP/work/a2.txt","label":"a2"}]}
EOF
cat >"$TMP/work/mb1.json" <<EOF
{"section":{".name":"sec_b",".type":"section","enabled":"1","action":"proxy","ip_cidr":"192.0.2.2/32"},"inputs":[{"kind":"plain","path":"$TMP/work/b1.txt","label":"b1"}]}
EOF

reset_nft() {
	rm -rf "$TMP/state"
	mkdir -p "$TMP/state/sets"
	for s in routex_rule_sec_a_subnets routex_rule_sec_a_subnets6 routex_rule_sec_a_ip_ports routex_rule_sec_a_ip6_ports \
	         routex_rule_sec_b_subnets routex_rule_sec_b_subnets6 routex_rule_sec_b_ip_ports routex_rule_sec_b_ip6_ports; do
		printf '10.0.0.0/24\n' >"$TMP/state/sets/$s"
	done
}

run_state() {
	PATH="$TMP/mockbin:$PATH" \
	ROUTEX_LIB="$LIB_DIR" \
	ROUTEX_LIST_DIAGNOSTICS_FILE="$DIAG_FILE" \
	ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" \
	ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$STATE_UC" "$@"
}

run_pub() {
	PATH="$TMP/mockbin:$PATH" \
	MOCK_NFT_STATE_DIR="$TMP/state" \
	ROUTEX_LIB="$LIB_DIR" \
	ucode -L "$LIB_DIR" "$APPLY_UC" nft-replace-section-subnets-fixture "$FIXTURE" "$1" "$2" RouteXTable
}

# L01: Two simultaneous updates of the same section
reset_nft
L01="$TMP/locks/l01.lock"
(
	run_state acquire-runtime-dir-lock-wait "$L01" "$$" 10 list_update worker_a nft_publish gen-a || exit 1
	run_pub sec_a "$TMP/work/ma1.json"
	run_state release-runtime-dir-lock "$L01" "$$"
) &
p1=$!
(
	run_state acquire-runtime-dir-lock-wait "$L01" "$$" 10 list_update worker_b nft_publish gen-b || exit 1
	run_pub sec_a "$TMP/work/ma2.json"
	run_state release-runtime-dir-lock "$L01" "$$"
) &
p2=$!
BG_PIDS="$BG_PIDS $p1 $p2"
wait "$p1" || fail "L01: worker_a failed"
wait "$p2" || fail "L01: worker_b failed"
h1=0; grep -q '198.51.100.0/24' "$TMP/state/sets/routex_rule_sec_a_subnets" && h1=1
h2=0; grep -q '203.0.113.0/24' "$TMP/state/sets/routex_rule_sec_a_subnets" && h2=1
[ "$((h1 + h2))" -eq 1 ] || fail "L01: mixed generation"
test ! -d "$L01" || fail "L01: lock leaked"
pass "[L01] two simultaneous same-section updates serialized cleanly"

# L02: Simultaneous update of different sections
reset_nft
run_pub sec_a "$TMP/work/ma1.json" &
pa=$!
run_pub sec_b "$TMP/work/mb1.json" &
pb=$!
BG_PIDS="$BG_PIDS $pa $pb"
wait "$pa" || fail "L02: sec_a failed"
wait "$pb" || fail "L02: sec_b failed"
grep -q '198.51.100.0/24' "$TMP/state/sets/routex_rule_sec_a_subnets" || fail "L02: sec_a missing"
grep -q '198.18.50.0/24' "$TMP/state/sets/routex_rule_sec_b_subnets" || fail "L02: sec_b missing"
pass "[L02] simultaneous different-section updates isolated cleanly"

# L03: CLI update parallel with LuCI Apply (L2 operation.lock -> L3 reload.lock vs L1 -> L3)
reset_nft
L03="$TMP/locks/l03.lock"
(
	# LuCI Apply holds L2 (operation.lock) then L3 (reload.lock)
	ROUTEX_LIB="$LIB_DIR" ROUTEX_RUNTIME_STATE_DIR="$TMP/run" ucode -L "$LIB_DIR" -e "
		let op = require('service.operation_lock');
		let h = op.acquire_wait('luci_apply', false, 5);
		if (!h) exit(1);
		let rl = require('service.runtime_dir_lock');
		if (!rl.acquire('$L03', '' + (require('fs').readlink('/proc/self') || '999'), {operation:'luci_apply', owner:'luci', stage:'reload'})) { op.release(h); exit(1); }
		system('sleep 1');
		rl.release('$L03');
		op.release(h);
	"
) &
p_luci=$!
sleep 0.2 2>/dev/null || sleep 1
(
	run_state acquire-runtime-dir-lock-wait "$L03" "$$" 10 list_update cli nft_publish gen-cli || exit 1
	run_pub sec_a "$TMP/work/ma1.json"
	run_state release-runtime-dir-lock "$L03" "$$"
) &
p_cli=$!
BG_PIDS="$BG_PIDS $p_luci $p_cli"
wait "$p_luci" || fail "L03: LuCI Apply failed"
wait "$p_cli" || fail "L03: CLI update failed"
test ! -d "$L03" || fail "L03: lock leaked"
pass "[L03] CLI update parallel with LuCI Apply serialized without conflict"

# L04 & L05: Cron update parallel with reload / restart during update
L04="$TMP/locks/l04.lock"
(
	run_state acquire-runtime-dir-lock-wait "$L04" "$$" 10 list_update cron nft_publish gen-cron || exit 1
	sleep 1
	run_state release-runtime-dir-lock "$L04" "$$"
) &
p_cron=$!
sleep 0.2 2>/dev/null || sleep 1
(
	run_state acquire-runtime-dir-lock-wait "$L04" "$$" 10 reload lifecycle reload "" || exit 1
	run_state release-runtime-dir-lock "$L04" "$$"
) &
p_rel=$!
(
	run_state acquire-runtime-dir-lock-wait "$L04" "$$" 10 restart lifecycle restart "" || exit 1
	run_state release-runtime-dir-lock "$L04" "$$"
) &
p_rst=$!
BG_PIDS="$BG_PIDS $p_cron $p_rel $p_rst"
wait "$p_cron" || fail "L04: cron failed"
wait "$p_rel" || fail "L04: reload failed"
wait "$p_rst" || fail "L05: restart failed"
test ! -d "$L04" || fail "L04/L05: lock leaked"
pass "[L04] cron update parallel with reload serialized cleanly"
pass "[L05] restart during active update serialized cleanly"

# L06: Reboot during update (runtime lock wiped, persistent generation remains intact)
rm -f "$GEN_FILE" "$GEN_RT"
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" begin-desired '{"generation_id":"gen-l06-good","sections":["sec_a"]}' >/dev/null
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" mark-staged 1 ""
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" mark-validated 1 ""
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" mark-nft-published 1 "" "none"
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" commit-applied
L06="$TMP/locks/l06.lock"
run_state acquire-runtime-dir-lock "$L06" "$$" list_update cli nft_publish gen-l06-mid || fail "L06: acquire failed"
# Simulate reboot wiping /var/run locks
rm -rf "$L06" "$GEN_RT"
run_state acquire-runtime-dir-lock "$L06" "$$" autostart initd boot "" || fail "L06: post-reboot acquire failed"
run_state release-runtime-dir-lock "$L06" "$$"
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_GENERATION_STATE_FILE="$GEN_FILE" ROUTEX_LIST_GENERATION_RUNTIME_FILE="$GEN_RT" \
	ucode -L "$LIB_DIR" "$GEN_UC" status-json | grep -Eq '"generation_id":[[:space:]]*"gen-l06-good"' || fail "L06: persistent generation lost"
pass "[L06] simulated reboot during update preserves persistent state and clean lock"

# L07: Crash (SIGKILL) of lock owner -> automatic stale recovery + log
L07="$TMP/locks/l07.lock"
PATH="$TMP/mockbin:$PATH" ROUTEX_LIB="$LIB_DIR" \
sh -c 'ucode -L "$1" "$2" acquire-runtime-dir-lock "$3" "$$" list_update crash_owner nft_publish gen-crash || exit 1; : >"$4"; exec sleep 30' \
	sh "$LIB_DIR" "$STATE_UC" "$L07" "$TMP/work/l07_held" &
crash_p=$!
w=0; while [ ! -f "$TMP/work/l07_held" ] && [ "$w" -lt 50 ]; do w=$((w+1)); sleep 0.05 2>/dev/null || sleep 1; done
kill -9 "$crash_p" 2>/dev/null || true
wait "$crash_p" 2>/dev/null || true
: >"$LOG_FILE"
run_state acquire-runtime-dir-lock "$L07" "$$" list_update recover_owner nft_publish gen-rec || fail "L07: failed to recover after SIGKILL"
grep -q 'reason=dead_pid' "$LOG_FILE" || fail "L07: missing recovery reason=dead_pid in log"
run_state release-runtime-dir-lock "$L07" "$$"
pass "[L07] SIGKILL of lock owner recovered cleanly with reason=dead_pid log"

# L08: Stale-looking lock with ALIVE PID (old started_at) must NEVER be stolen
L08="$TMP/locks/l08.lock"
mkdir -p "$L08"
printf '%s\n' "$$" >"$L08/pid"
printf '{"pid":"%s","operation":"live_op","owner":"live_owner","started_at":1000,"stage":"active","generation_id":"g1"}\n' "$$" >"$L08/metadata.json"
if run_state acquire-runtime-dir-lock "$L08" "999999" intruder_op intruder active ""; then
	fail "L08: active lock with alive PID was stolen!"
fi
# Release with wrong expected_pid must NOT remove active lock
run_state release-runtime-dir-lock "$L08" "999999"
test -d "$L08" || fail "L08: active lock was removed by non-owner!"
run_state release-runtime-dir-lock "$L08" "$$"
test ! -d "$L08" || fail "L08: owner could not release lock"
pass "[L08] active lock with alive PID protected from theft and non-owner release"

# L09: Stale-lock with dead PID respects age check (dead_min_age)
L09="$TMP/locks/l09.lock"
sh -c 'exit 0' &
dead_p=$!
wait "$dead_p"
mkdir -p "$L09"
printf '%s\n' "$dead_p" >"$L09/pid"
now_s=$(date +%s)
printf '{"pid":"%s","operation":"dead_op","owner":"dead_owner","started_at":%s,"stage":"nft_publish","generation_id":"g9"}\n' "$dead_p" "$now_s" >"$L09/metadata.json"
# With ROUTEX_LOCK_DEAD_MIN_AGE=60, fresh dead lock must NOT be stolen yet
if ROUTEX_LOCK_DEAD_MIN_AGE=60 run_state acquire-runtime-dir-lock "$L09" "$$" list_update cli active ""; then
	fail "L09: dead lock stolen before ROUTEX_LOCK_DEAD_MIN_AGE elapsed"
fi
# With old started_at (age > 60s), dead lock MUST be recovered
old_s=$((now_s - 120))
printf '{"pid":"%s","operation":"dead_op","owner":"dead_owner","started_at":%s,"stage":"nft_publish","generation_id":"g9"}\n' "$dead_p" "$old_s" >"$L09/metadata.json"
ROUTEX_LOCK_DEAD_MIN_AGE=60 run_state acquire-runtime-dir-lock "$L09" "$$" list_update cli active "" || fail "L09: aged dead lock was not recovered"
run_state release-runtime-dir-lock "$L09" "$$"
pass "[L09] stale-lock with missing PID checks both PID liveness and lock age"

# L10: Corrupted / incomplete metadata MUST NOT be treated as free while fresh
L10="$TMP/locks/l10.lock"
mkdir -p "$L10"
printf '{incomplete corrupt metadata' >"$L10/metadata.json"
if ROUTEX_LOCK_CORRUPT_MIN_AGE=30 run_state acquire-runtime-dir-lock "$L10" "$$" list_update cli active ""; then
	fail "L10: fresh corrupted metadata lock was erroneously treated as free!"
fi
# After age threshold (CORRUPT_MIN_AGE=0), emergency recovery succeeds
ROUTEX_LOCK_CORRUPT_MIN_AGE=0 run_state acquire-runtime-dir-lock "$L10" "$$" list_update cli active "" || fail "L10: expired corrupt lock not recovered"
run_state release-runtime-dir-lock "$L10" "$$"
pass "[L10] corrupted/incomplete lock metadata protected until age threshold"

# L11: Lock wait timeout produces structured error (reason=lock_timeout) + owner log
L11="$TMP/locks/l11.lock"
rm -f "$DIAG_FILE"
: >"$LOG_FILE"
run_state acquire-runtime-dir-lock "$L11" "$$" blocking_op owner_11 nft_publish gen-11 || fail "L11: holder acquire failed"
if run_state acquire-runtime-dir-lock-wait "$L11" "$$" 1 list_update waiter_11 lock_wait gen-wait; then
	fail "L11: waiter unexpectedly acquired busy lock"
fi
grep -q 'holder_owner=owner_11' "$LOG_FILE" || fail "L11: timeout log missing lock holder"
grep -q 'waited=' "$LOG_FILE" || fail "L11: timeout log missing wait duration"
ROUTEX_LIB="$LIB_DIR" ROUTEX_LIST_DIAGNOSTICS_FILE="$DIAG_FILE" ucode -L "$LIB_DIR" "$DIAG_UC" last-error --json | grep -Eq '"reason":[[:space:]]*"lock_timeout"' \
	|| fail "L11: structured lock_timeout diagnostic not recorded"
run_state release-runtime-dir-lock "$L11" "$$"
pass "[L11] lock timeout emits structured reason=lock_timeout and logs owner + wait time"

# L12: Unified 6-field metadata + lock release after error
L12="$TMP/locks/l12.lock"
run_state acquire-runtime-dir-lock "$L12" "$$" list_update cli_owner nft_publish gen-12 || fail "L12: acquire failed"
for field in pid operation owner started_at stage generation_id; do
	grep -q "\"$field\"" "$L12/metadata.json" || fail "L12: metadata.json missing field $field"
done
# Simulate error + cleanup release
(
	trap 'run_state release-runtime-dir-lock "$L12" "$$"' EXIT
	exit 1
) || true
test ! -d "$L12" || fail "L12: lock not released after error"
pass "[L12] unified 6-field metadata verified and lock released on error"

# L13: Deadlock-freedom stress test across L1 -> L3, L2 -> L3, L3 -> L4 ordering
L13_L1="$TMP/locks/l13_l1.lock"
L13_L1P="$TMP/locks/l13_l1.pending"
L13_L3="$TMP/locks/l13_l3.lock"
L13_L4="$TMP/locks/l13_l4.lock"

(
	# Path A: L1 (list_queue) -> L3 (reload.lock)
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" -e "
		let q = require('service.list_queue').create('$L13_L1', '$L13_L1P');
		if (!q.begin(true)) exit(1);
		let ok = system('ucode -L $LIB_DIR $STATE_UC acquire-runtime-dir-lock-wait $L13_L3 ' + (require('fs').readlink('/proc/self')||'10') + ' 10 list_update a') == 0;
		if (ok) { system('sleep 0.2 2>/dev/null || sleep 1'); require('service.runtime_dir_lock').release('$L13_L3'); }
		q.end(function() { return true; });
		exit(ok ? 0 : 1);
	"
) &
da=$!
(
	# Path B: L3 (reload.lock) -> L4 (subscription_update.lock)
	run_state acquire-runtime-dir-lock-wait "$L13_L3" "$$" 10 sub_update b || exit 1
	run_state acquire-runtime-dir-lock-wait "$L13_L4" "$$" 10 sub_update b || { run_state release-runtime-dir-lock "$L13_L3"; exit 1; }
	sleep 0.2 2>/dev/null || sleep 1
	run_state release-runtime-dir-lock "$L13_L4"
	run_state release-runtime-dir-lock "$L13_L3"
) &
db=$!
(
	# Path C: L2 (operation.lock) -> L3 (reload.lock)
	ROUTEX_LIB="$LIB_DIR" ROUTEX_RUNTIME_STATE_DIR="$TMP/run" ucode -L "$LIB_DIR" -e "
		let op = require('service.operation_lock');
		let h = op.acquire_wait('apply', false, 5);
		if (!h) exit(1);
		let ok = system('ucode -L $LIB_DIR $STATE_UC acquire-runtime-dir-lock-wait $L13_L3 ' + (require('fs').readlink('/proc/self')||'12') + ' 10 apply c') == 0;
		if (ok) require('service.runtime_dir_lock').release('$L13_L3');
		op.release(h);
		exit(ok ? 0 : 1);
	"
) &
dc=$!
BG_PIDS="$BG_PIDS $da $db $dc"
wait "$da" || fail "L13: path A (L1->L3) failed"
wait "$db" || fail "L13: path B (L3->L4) failed"
wait "$dc" || fail "L13: path C (L2->L3) failed"
test ! -d "$L13_L3" || fail "L13: L3 lock leaked after stress test"
test ! -d "$L13_L4" || fail "L13: L4 lock leaked after stress test"
pass "[L13] cross-operation DAG lock ordering (L1->L3, L2->L3, L3->L4) completed with zero deadlock"

printf '%s\n' "LOCK_CONCURRENCY_SUITE=PASS (13/13)"
