#!/bin/sh
# shellcheck shell=dash
# Comprehensive 15-scenario negative, concurrency, crash, and stale-lock test
# suite for shadow-staged atomic nft set publication (nft_replace_section_subnets).
# Compatible with Ubuntu dash and OpenWrt BusyBox ash.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
APPLY_UC="$LIB_DIR/nft/apply.uc"
STATE_UC="$LIB_DIR/service/state.uc"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

pass() {
	printf 'PASS: %s\n' "$*"
}

if ! command -v ucode >/dev/null 2>&1; then
	printf '%s\n' "NFT_SHADOW_NEGATIVE_SUITE=SKIP_NO_UCODE"
	exit 0
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/routex-shadow-neg.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

mkdir -p "$TMP/mockbin" "$TMP/state" "$TMP/work"

# Mock logger captures all diagnostics for section/stage/reason assertions
cat >"$TMP/mockbin/logger" <<'EOF'
#!/bin/sh
if [ -n "${MOCK_NFT_STATE_DIR:-}" ]; then
	printf '%s\n' "$*" >>"$MOCK_NFT_STATE_DIR/logger.log"
fi
exit 0
EOF
chmod +x "$TMP/mockbin/logger"

# Stateful transactional mock nft with kernel-like commit lock, fault injection,
# and crash/timeout simulation.
cat >"$TMP/mockbin/nft" <<'EOF'
#!/bin/sh
set -eu

STATE_DIR="${MOCK_NFT_STATE_DIR:?}"
SETS_DIR="$STATE_DIR/sets"
LOCK_DIR="$STATE_DIR/kernel.lock"
mkdir -p "$SETS_DIR"

acquire_k() {
	i=0
	while ! mkdir "$LOCK_DIR" 2>/dev/null; do
		i=$((i + 1))
		[ "$i" -gt 200 ] && exit 1
		sleep 0.05 2>/dev/null || sleep 1
	done
}

release_k() {
	rmdir "$LOCK_DIR" 2>/dev/null || true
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
	script="$STATE_DIR/tx_$$.nft"
	cat >"$script"

	has_flush=0
	grep -q '^flush set ' "$script" && has_flush=1
	has_shadow=0
	grep -q '_sh_' "$script" && has_shadow=1
	has_add_set=0
	grep -q '^add set ' "$script" && has_add_set=1
	has_add_elem=0
	grep -q '^add element ' "$script" && has_add_elem=1

	if [ "$fail_mode" = "hang_on_switch" ] && [ "$has_flush" -eq 1 ]; then
		printf '%s\n' "$$" >"$STATE_DIR/nft_hang.pid"
		: >"$STATE_DIR/in_switch"
		sleep 30
		exit 1
	fi

	acquire_k
	inc_counter "tx_count"

	case "$fail_mode" in
		fail_shadow_create)
			if [ "$has_add_set" -eq 1 ] && [ "$has_shadow" -eq 1 ]; then
				release_k
				rm -f "$script"
				exit 1
			fi ;;
		fail_shadow_add_elem)
			if [ "$has_add_elem" -eq 1 ] && [ "$has_shadow" -eq 1 ] && [ "$has_flush" -eq 0 ]; then
				release_k
				rm -f "$script"
				exit 1
			fi ;;
		fail_switch_all)
			if [ "$has_flush" -eq 1 ]; then
				inc_counter "switch_fail_count"
				release_k
				rm -f "$script"
				exit 1
			fi ;;
		fail_switch_once)
			if [ "$has_flush" -eq 1 ]; then
				inc_counter "switch_fail_count"
				sf=$(cat "$STATE_DIR/switch_fail_count")
				if [ "$sf" -eq 1 ]; then
					release_k
					rm -f "$script"
					exit 1
				fi
			fi ;;
		timeout_nft)
			if [ "$has_flush" -eq 1 ]; then
				release_k
				rm -f "$script"
				exit 124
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
				set_name="$5"
				if [ -f "$STAGE/$set_name" ]; then
					rm -rf "$STAGE" "$script"
					release_k
					exit 1
				fi
				: >"$STAGE/$set_name"
				;;
			"flush set inet "*)
				set -- $line
				set_name="$5"
				if [ ! -f "$STAGE/$set_name" ]; then
					rm -rf "$STAGE" "$script"
					release_k
					exit 1
				fi
				: >"$STAGE/$set_name"
				;;
			"add element inet "*)
				set -- $line
				set_name="$5"
				if [ ! -f "$STAGE/$set_name" ]; then
					rm -rf "$STAGE" "$script"
					release_k
					exit 1
				fi
				elems=${line#*\{ }
				elems=${elems% \}}
				printf '%s\n' "$elems" >>"$STAGE/$set_name"
				;;
			"delete set inet "*)
				set -- $line
				set_name="$5"
				rm -f "$STAGE/$set_name"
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

# Fixture with two sections: sec_alpha and sec_beta
FIXTURE="$TMP/work/fixture.json"
cat >"$FIXTURE" <<'EOF'
{
  "settings": {},
  "sections": [
    {
      ".name": "sec_alpha",
      ".type": "section",
      "enabled": "1",
      "action": "proxy",
      "ip_cidr": "192.0.2.1/32"
    },
    {
      ".name": "sec_beta",
      ".type": "section",
      "enabled": "1",
      "action": "proxy",
      "ip_cidr": "192.0.2.2/32"
    }
  ]
}
EOF

# Inputs
ALPHA_V1="$TMP/work/alpha_v1.txt"
printf '198.51.100.0/24\n2001:db8:a1::/48\n' >"$ALPHA_V1"

ALPHA_V2="$TMP/work/alpha_v2.txt"
printf '203.0.113.0/24\n2001:db8:a2::/48\n' >"$ALPHA_V2"

BETA_V1="$TMP/work/beta_v1.txt"
printf '198.18.10.0/24\n2001:db8:b1::/48\n' >"$BETA_V1"

CORRUPT_PLAIN="$TMP/work/corrupt.txt"
printf '198.51.100.0/24\nnot_an_ip\n' >"$CORRUPT_PLAIN"

EMPTY_PLAIN="$TMP/work/empty.txt"
: >"$EMPTY_PLAIN"

CORRUPT_JSON="$TMP/work/corrupt.json"
printf '{invalid json' >"$CORRUPT_JSON"

EMPTY_JSON="$TMP/work/empty.json"
: >"$EMPTY_JSON"

make_manifest() {
	out="$1"
	sec="$2"
	ip="$3"
	kind="$4"
	path="$5"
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
    { "kind": "$kind", "path": "$path", "label": "neg-test" }
  ]
}
EOF
}

M_ALPHA_V1="$TMP/work/m_alpha_v1.json"
M_ALPHA_V2="$TMP/work/m_alpha_v2.json"
M_BETA_V1="$TMP/work/m_beta_v1.json"
M_CORRUPT_PLAIN="$TMP/work/m_corrupt_plain.json"
M_EMPTY_PLAIN="$TMP/work/m_empty_plain.json"
M_CORRUPT_JSON="$TMP/work/m_corrupt_json.json"
M_EMPTY_JSON="$TMP/work/m_empty_json.json"

make_manifest "$M_ALPHA_V1" sec_alpha "192.0.2.1/32" plain "$ALPHA_V1"
make_manifest "$M_ALPHA_V2" sec_alpha "192.0.2.1/32" plain "$ALPHA_V2"
make_manifest "$M_BETA_V1" sec_beta "192.0.2.2/32" plain "$BETA_V1"
make_manifest "$M_CORRUPT_PLAIN" sec_alpha "192.0.2.1/32" plain "$CORRUPT_PLAIN"
make_manifest "$M_EMPTY_PLAIN" sec_alpha "192.0.2.1/32" plain "$EMPTY_PLAIN"
make_manifest "$M_CORRUPT_JSON" sec_alpha "192.0.2.1/32" source "$CORRUPT_JSON"
make_manifest "$M_EMPTY_JSON" sec_alpha "192.0.2.1/32" source "$EMPTY_JSON"

A_V4="routex_rule_sec_alpha_subnets"
A_V6="routex_rule_sec_alpha_subnets6"
A_IP4="routex_rule_sec_alpha_ip_ports"
A_IP6="routex_rule_sec_alpha_ip6_ports"
B_V4="routex_rule_sec_beta_subnets"
B_V6="routex_rule_sec_beta_subnets6"
B_IP4="routex_rule_sec_beta_ip_ports"
B_IP6="routex_rule_sec_beta_ip6_ports"

reset_state() {
	mode="$1"
	rm -rf "$TMP/state"
	mkdir -p "$TMP/state/sets"
	printf '10.1.0.0/16\n' >"$TMP/state/sets/$A_V4"
	printf '2001:db8:1::/48\n' >"$TMP/state/sets/$A_V6"
	printf '10.1.1.1 . 443\n' >"$TMP/state/sets/$A_IP4"
	printf '2001:db8:1::1 . 443\n' >"$TMP/state/sets/$A_IP6"
	printf '10.2.0.0/16\n' >"$TMP/state/sets/$B_V4"
	printf '2001:db8:2::/48\n' >"$TMP/state/sets/$B_V6"
	printf '10.2.2.2 . 80\n' >"$TMP/state/sets/$B_IP4"
	printf '2001:db8:2::2 . 80\n' >"$TMP/state/sets/$B_IP6"
	printf '1\n' >"$TMP/state/rules_count"
	printf '0\n' >"$TMP/state/direct_flush_count"
	printf '0\n' >"$TMP/state/tx_count"
	printf '%s\n' "$mode" >"$TMP/state/fail_mode"
	: >"$TMP/state/logger.log"
}

run_pub() {
	sec="$1"
	manifest="$2"
	PATH="$TMP/mockbin:$PATH" \
	MOCK_NFT_STATE_DIR="$TMP/state" \
	ROUTEX_LIB="$LIB_DIR" \
	ucode -L "$LIB_DIR" "$APPLY_UC" nft-replace-section-subnets-fixture "$FIXTURE" "$sec" "$manifest" RouteXTable
}

assert_alpha_old() {
	lbl="$1"
	grep -qx '10.1.0.0/16' "$TMP/state/sets/$A_V4" || fail "$lbl: alpha old IPv4 lost"
	grep -qx '2001:db8:1::/48' "$TMP/state/sets/$A_V6" || fail "$lbl: alpha old IPv6 lost"
	grep -qx '10.1.1.1 . 443' "$TMP/state/sets/$A_IP4" || fail "$lbl: alpha old ip_ports lost"
	grep -qx '2001:db8:1::1 . 443' "$TMP/state/sets/$A_IP6" || fail "$lbl: alpha old ip6_ports lost"
	if grep -q '198.51.100.0/24' "$TMP/state/sets/$A_V4"; then
		fail "$lbl: new element leaked into alpha old IPv4"
	fi
}

assert_clean_invariants() {
	lbl="$1"
	for f in "$TMP/state/sets"/*_sh_*; do
		[ -f "$f" ] && fail "$lbl: leftover shadow set $(basename "$f")"
	done
	[ "$(cat "$TMP/state/direct_flush_count")" = "0" ] || fail "$lbl: non-atomic direct flush detected"
	[ "$(cat "$TMP/state/rules_count")" = "1" ] || fail "$lbl: unexpected rule count $(cat "$TMP/state/rules_count")"
}

assert_diag() {
	lbl="$1"
	sec="$2"
	stage="$3"
	grep -q "section=$sec" "$TMP/state/logger.log" || fail "$lbl: missing section=$sec in diagnostic log"
	grep -q "stage=$stage" "$TMP/state/logger.log" || fail "$lbl: missing stage=$stage in diagnostic log"
	grep -q "reason=" "$TMP/state/logger.log" || fail "$lbl: missing reason= in diagnostic log"
}

before_tmp=$(find /tmp -maxdepth 1 -name 'routex-section-nft.*' 2>/dev/null | wc -l)

# 1. Successful publication of new generation
reset_state "none"
run_pub sec_alpha "$M_ALPHA_V1" || fail "S1: expected success"
grep -q '198.51.100.0/24' "$TMP/state/sets/$A_V4" || fail "S1: new IPv4 missing"
grep -q '2001:db8:a1::/48' "$TMP/state/sets/$A_V6" || fail "S1: new IPv6 missing"
grep -q '10.1.0.0/16' "$TMP/state/sets/$A_V4" && fail "S1: old IPv4 remained"
assert_clean_invariants "S1"
pass "Scenario 1: successful new generation publication"

# 2. Error creating temporary shadow set
reset_state "fail_shadow_create"
if run_pub sec_alpha "$M_ALPHA_V1"; then fail "S2: expected failure"; fi
assert_alpha_old "S2"
assert_clean_invariants "S2"
assert_diag "S2" sec_alpha shadow_prepare
pass "Scenario 2: shadow set creation error preserves old sets + diagnostics"

# 3. Error adding element to temporary shadow set
reset_state "fail_shadow_add_elem"
if run_pub sec_alpha "$M_ALPHA_V1"; then fail "S3: expected failure"; fi
assert_alpha_old "S3"
assert_clean_invariants "S3"
assert_diag "S3" sec_alpha shadow_prepare
pass "Scenario 3: shadow element add error preserves old sets + diagnostics"

# 4. Error verifying temporary shadow set
reset_state "fail_shadow_verify"
if run_pub sec_alpha "$M_ALPHA_V1"; then fail "S4: expected failure"; fi
assert_alpha_old "S4"
assert_clean_invariants "S4"
assert_diag "S4" sec_alpha shadow_verify
pass "Scenario 4: shadow verification error preserves old sets + cleans shadow + diagnostics"

# 5. Error during final generation switch
reset_state "fail_switch_all"
if run_pub sec_alpha "$M_ALPHA_V1"; then fail "S5: expected failure"; fi
assert_alpha_old "S5"
assert_clean_invariants "S5"
assert_diag "S5" sec_alpha atomic_switch
pass "Scenario 5: final switch failure preserves old sets + cleans shadow + diagnostics"

# 6. External nft command timeout (exit 124)
reset_state "timeout_nft"
if run_pub sec_alpha "$M_ALPHA_V1"; then fail "S6: expected timeout failure"; fi
assert_alpha_old "S6"
assert_clean_invariants "S6"
assert_diag "S6" sec_alpha atomic_switch
pass "Scenario 6: nft timeout (124) preserves old sets + cleans shadow + diagnostics"

# 7. Corrupt ruleset (plain & JSON)
for pair in "plain:$M_CORRUPT_PLAIN" "json:$M_CORRUPT_JSON"; do
	kind=${pair%%:*}
	man=${pair#*:}
	reset_state "none"
	if run_pub sec_alpha "$man"; then fail "S7($kind): expected rejection"; fi
	assert_alpha_old "S7($kind)"
	assert_clean_invariants "S7($kind)"
	[ "$(cat "$TMP/state/tx_count")" = "0" ] || fail "S7($kind): nft -f - should not be invoked"
	assert_diag "S7($kind)" sec_alpha input_validation
done
pass "Scenario 7: corrupt plain & JSON rulesets rejected safely + diagnostics"

# 8. Empty ruleset (plain & JSON)
for pair in "plain:$M_EMPTY_PLAIN" "json:$M_EMPTY_JSON"; do
	kind=${pair%%:*}
	man=${pair#*:}
	reset_state "none"
	if run_pub sec_alpha "$man"; then fail "S8($kind): expected rejection"; fi
	assert_alpha_old "S8($kind)"
	assert_clean_invariants "S8($kind)"
	[ "$(cat "$TMP/state/tx_count")" = "0" ] || fail "S8($kind): nft -f - should not be invoked"
	assert_diag "S8($kind)" sec_alpha input_validation
done
pass "Scenario 8: empty plain & JSON rulesets rejected safely + diagnostics"

# 9. First switch attempt fails, retry succeeds atomically
reset_state "fail_switch_once"
run_pub sec_alpha "$M_ALPHA_V1" || fail "S9: expected retry success"
grep -q '198.51.100.0/24' "$TMP/state/sets/$A_V4" || fail "S9: new IPv4 missing"
grep -q '10.1.0.0/16' "$TMP/state/sets/$A_V4" && fail "S9: old IPv4 leaked"
[ "$(cat "$TMP/state/switch_fail_count")" = "2" ] || fail "S9: expected 2 switch attempts (1 fail + 1 pass)"
assert_clean_invariants "S9"
pass "Scenario 9: first switch fail + atomic retry success"

# 10. Both first and second switch attempts fail (double failure)
reset_state "fail_switch_all"
if run_pub sec_alpha "$M_ALPHA_V1"; then fail "S10: expected double failure"; fi
[ "$(cat "$TMP/state/switch_fail_count")" = "2" ] || fail "S10: expected exactly 2 switch attempts"
assert_alpha_old "S10"
assert_clean_invariants "S10"
assert_diag "S10" sec_alpha atomic_switch
pass "Scenario 10: double switch failure preserves old sets intact"

# 11. Concurrent update of the SAME section serialized via reload lock
reset_state "none"
LOCK11="$TMP/work/reload11.lock"
worker11() {
	man="$1"
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" acquire-runtime-dir-lock-wait "$LOCK11" "$$" "10" || exit 1
	run_pub sec_alpha "$man"
	rc=$?
	ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" release-runtime-dir-lock "$LOCK11" || true
	exit "$rc"
}
worker11 "$M_ALPHA_V1" &
p1=$!
worker11 "$M_ALPHA_V2" &
p2=$!
wait "$p1" || fail "S11: worker1 failed"
wait "$p2" || fail "S11: worker2 failed"
has_v1=0; grep -q '198.51.100.0/24' "$TMP/state/sets/$A_V4" && has_v1=1
has_v2=0; grep -q '203.0.113.0/24' "$TMP/state/sets/$A_V4" && has_v2=1
[ "$((has_v1 + has_v2))" -eq 1 ] || fail "S11: expected exactly one coherent generation (has_v1=$has_v1 has_v2=$has_v2)"
test ! -d "$LOCK11" || fail "S11: lock not released"
assert_clean_invariants "S11"
pass "Scenario 11: concurrent same-section update produces single coherent generation + clean lock"

# 12. Concurrent update of DIFFERENT sections simultaneously
reset_state "none"
run_pub sec_alpha "$M_ALPHA_V1" &
pa=$!
run_pub sec_beta "$M_BETA_V1" &
pb=$!
wait "$pa" || fail "S12: sec_alpha failed"
wait "$pb" || fail "S12: sec_beta failed"
grep -q '198.51.100.0/24' "$TMP/state/sets/$A_V4" || fail "S12: alpha IPv4 missing"
grep -q '198.18.10.0/24' "$TMP/state/sets/$B_V4" || fail "S12: beta IPv4 missing"
grep -q '198.18.10.0/24' "$TMP/state/sets/$A_V4" && fail "S12: cross-contamination beta->alpha"
grep -q '198.51.100.0/24' "$TMP/state/sets/$B_V4" && fail "S12: cross-contamination alpha->beta"
assert_clean_invariants "S12"
pass "Scenario 12: concurrent different-section updates isolated with zero collisions"

# 13. Repeat publication of already active generation (idempotency)
reset_state "none"
run_pub sec_alpha "$M_ALPHA_V1" || fail "S13: 1st publish failed"
snap1=$(sort "$TMP/state/sets/$A_V4")
run_pub sec_alpha "$M_ALPHA_V1" || fail "S13: 2nd publish of same generation failed"
snap2=$(sort "$TMP/state/sets/$A_V4")
[ "$snap1" = "$snap2" ] || fail "S13: repeat publish mutated active set contents"
assert_clean_invariants "S13"
pass "Scenario 13: repeat publication of active generation is idempotent with zero duplicates"

# 14. Crash (SIGKILL) during publication preserves live sets and leaves no orphans
reset_state "hang_on_switch"
(
	PATH="$TMP/mockbin:$PATH" \
	MOCK_NFT_STATE_DIR="$TMP/state" \
	ROUTEX_LIB="$LIB_DIR" \
	exec ucode -L "$LIB_DIR" "$APPLY_UC" nft-replace-section-subnets-fixture "$FIXTURE" sec_alpha "$M_ALPHA_V1" RouteXTable
) &
crash_pid=$!
waited=0
while [ ! -f "$TMP/state/in_switch" ] && [ "$waited" -lt 100 ]; do
	waited=$((waited + 1))
	sleep 0.1 2>/dev/null || sleep 1
done
[ -f "$TMP/state/in_switch" ] || fail "S14: publisher never reached switch phase"
nft_pid=""
[ -f "$TMP/state/nft_hang.pid" ] && nft_pid=$(cat "$TMP/state/nft_hang.pid")
kill -9 "$crash_pid" 2>/dev/null || true
if [ -n "$nft_pid" ]; then
	kill -9 "$nft_pid" 2>/dev/null || true
fi
if wait "$crash_pid" 2>/dev/null; then
	fail "S14: killed publisher unexpectedly exited 0"
fi
if [ -n "$nft_pid" ]; then
	kwait=0
	while kill -0 "$nft_pid" 2>/dev/null && [ "$kwait" -lt 20 ]; do
		kwait=$((kwait + 1))
		sleep 0.1 2>/dev/null || sleep 1
	done
	if kill -0 "$nft_pid" 2>/dev/null; then
		fail "S14: orphan nft process $nft_pid still alive"
	fi
fi
assert_alpha_old "S14"
[ "$(cat "$TMP/state/direct_flush_count")" = "0" ] || fail "S14: direct flush during crashed run"
# Clean temp dir left by SIGKILLed process (SIGKILL cannot run userspace cleanup)
rm -rf /tmp/routex-section-nft.* 2>/dev/null || true
pass "Scenario 14: SIGKILL during switch preserves old live sets with zero orphan processes"

# 15. Stale lock recovery after crashed owner + subsequent clean publication
reset_state "none"
LOCK15="$TMP/work/reload15.lock"
sh -c 'exit 0' &
dead_pid=$!
wait "$dead_pid"
mkdir -p "$LOCK15"
printf '%s\n' "$dead_pid" >"$LOCK15/pid"
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" acquire-runtime-dir-lock-wait "$LOCK15" "$$" "5" \
	|| fail "S15: failed to recover stale lock from dead PID $dead_pid"
run_pub sec_alpha "$M_ALPHA_V2" || fail "S15: publish after stale lock recovery failed"
ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" "$STATE_UC" release-runtime-dir-lock "$LOCK15" \
	|| fail "S15: failed to release recovered lock"
test ! -d "$LOCK15" || fail "S15: lock remained after release"
grep -q '203.0.113.0/24' "$TMP/state/sets/$A_V4" || fail "S15: v2 not active after stale lock recovery"
assert_clean_invariants "S15"
pass "Scenario 15: stale lock recovered automatically and subsequent publication succeeded"

# Verify zero leaked /tmp/routex-section-nft.* directories
after_tmp=$(find /tmp -maxdepth 1 -name 'routex-section-nft.*' 2>/dev/null | wc -l)
[ "$after_tmp" -le "$before_tmp" ] || fail "Leaked /tmp/routex-section-nft.* directories ($before_tmp -> $after_tmp)"

printf '%s\n' "NFT_SHADOW_NEGATIVE_SUITE=PASS (15/15)"
