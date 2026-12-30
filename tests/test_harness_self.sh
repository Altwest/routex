#!/bin/sh
# shellcheck shell=dash
# Self-test suite for tests/lib/test_harness.sh (Task 17).
# Verifies PASS, intentional FAIL, explicit SKIP, timeout, SIGTERM cleanup,
# cleanup hook failure tolerance, parallel suites, zero leftover temp dirs,
# and secret/private-path redaction on Ubuntu dash and OpenWrt BusyBox ash.

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
HARNESS="$REPO_ROOT/tests/lib/test_harness.sh"

# shellcheck source=/dev/null
. "$HARNESS"
harness_init "harness-self" 60

# H01: Passing assertions (eq, ne, contains, file_exists, file_absent, command_success/failure)
test_start "H01" "Core assertion primitives pass"
printf 'hello-world\n' >"$TEST_TMPDIR/sample.txt"
assert_eq "abc" "abc" "eq failed"
assert_ne "abc" "xyz" "ne failed"
assert_contains "hello-world" "world" "contains failed"
assert_file_exists "$TEST_TMPDIR/sample.txt" "file_exists failed"
assert_file_absent "$TEST_TMPDIR/no-such-file" "file_absent failed"
assert_command_success "true failed" -- true
assert_command_failure "false succeeded" -- false
test_pass

# H02: Intentional FAIL returns non-zero and preserves fail log when requested
test_start "H02" "Intentional FAIL exits non-zero and preserves log"
FAIL_LOGS="$TEST_TMPDIR/saved_fail_logs"
cat >"$TEST_TMPDIR/sub_fail.sh" <<EOF
#!/bin/sh
set -eu
. "$HARNESS"
TEST_KEEP_LOGS_ON_FAIL=1
TEST_FAIL_LOG_DIR="$FAIL_LOGS"
harness_init "sub-fail" 15
test_start "F01" "Intentional failure"
assert_eq "expected" "actual" "mismatch check" || true
test_start "F02" "Subsequent pass must NOT hide earlier failure"
test_pass
harness_finish
EOF
if sh "$TEST_TMPDIR/sub_fail.sh" >"$TEST_TMPDIR/h02.out" 2>"$TEST_TMPDIR/h02.err"; then
	test_fail "Intentional FAIL suite returned 0"
else
	assert_contains "$(cat "$TEST_TMPDIR/h02.out")" "FAIL=1" "H02 missing FAIL=1"
	assert_file_exists "$FAIL_LOGS/F01.fail.log" "H02 fail log not saved"
	test_pass
fi

# H03: Explicit SKIP prints reason and exits 0
test_start "H03" "Expected SKIP reports explicit reason and exits 0"
cat >"$TEST_TMPDIR/sub_skip.sh" <<EOF
#!/bin/sh
set -eu
. "$HARNESS"
harness_init "sub-skip" 15
test_start "SK01" "Optional feature"
test_skip "optional_binary_missing"
harness_finish
EOF
if sh "$TEST_TMPDIR/sub_skip.sh" >"$TEST_TMPDIR/h03.out" 2>"$TEST_TMPDIR/h03.err"; then
	assert_contains "$(cat "$TEST_TMPDIR/h03.out")" "SKIP: [SK01] reason=optional_binary_missing" "H03 missing skip reason"
	assert_contains "$(cat "$TEST_TMPDIR/h03.out")" "SKIP=1" "H03 missing SKIP=1"
	test_pass
else
	test_fail "Expected SKIP suite failed"
fi

# H04: Timeout catches hung command (POSIX watchdog compatible with BusyBox ash)
test_start "H04" "assert_timeout terminates hung command"
if assert_timeout 1 "sleep 5 did not time out" -- sh -c "sleep 5"; then
	test_pass
fi

# H05: SIGTERM triggers cleanup and removes isolated TMPDIR + child process
test_start "H05" "SIGTERM cleans up TMPDIR and background child"
TMP_MARKER="$TEST_TMPDIR/h05_tmpdir.path"
CHILD_MARKER="$TEST_TMPDIR/h05_child.pid"
cat >"$TEST_TMPDIR/sub_sig.sh" <<EOF
#!/bin/sh
set -eu
. "$HARNESS"
harness_init "sub-sig" 30
printf '%s\n' "\$TEST_TMPDIR" >"$TMP_MARKER"
sleep 30 &
_cp=\$!
harness_register_bg_pid "\$_cp"
printf '%s\n' "\$_cp" >"$CHILD_MARKER"
sleep 30
EOF
sh "$TEST_TMPDIR/sub_sig.sh" >/dev/null 2>&1 &
SIG_PID=$!
sleep 1
kill -TERM "$SIG_PID" 2>/dev/null || true
wait "$SIG_PID" 2>/dev/null || true
SUB_TMP="$(cat "$TMP_MARKER" 2>/dev/null || true)"
SUB_CHILD="$(cat "$CHILD_MARKER" 2>/dev/null || true)"
if [ -n "$SUB_TMP" ] && [ ! -d "$SUB_TMP" ] && [ -n "$SUB_CHILD" ] && ! kill -0 "$SUB_CHILD" 2>/dev/null; then
	test_pass
else
	test_fail "SIGTERM cleanup left TMPDIR ($SUB_TMP) or child ($SUB_CHILD)"
fi

# H06: Failing cleanup hook does NOT block TMPDIR removal
test_start "H06" "Cleanup hook error still removes TMPDIR"
H06_TMP_MARKER="$TEST_TMPDIR/h06_tmpdir.path"
cat >"$TEST_TMPDIR/sub_cleanup_err.sh" <<EOF
#!/bin/sh
set -eu
. "$HARNESS"
harness_init "sub-cleanerr" 15
printf '%s\n' "\$TEST_TMPDIR" >"$H06_TMP_MARKER"
harness_add_cleanup "false"
test_start "C01" "Pass with failing cleanup hook"
test_pass
harness_finish
EOF
sh "$TEST_TMPDIR/sub_cleanup_err.sh" >/dev/null 2>"$TEST_TMPDIR/h06.err"
H06_SUB_TMP="$(cat "$H06_TMP_MARKER")"
if [ ! -d "$H06_SUB_TMP" ] && grep -q "cleanup hook failed" "$TEST_TMPDIR/h06.err"; then
	test_pass
else
	test_fail "Failing cleanup hook prevented TMPDIR cleanup"
fi

# H07: Parallel execution of two independent suites with zero temp collisions
test_start "H07" "Parallel test suites run cleanly with isolated TMPDIRs"
cat >"$TEST_TMPDIR/sub_par.sh" <<EOF
#!/bin/sh
set -eu
. "$HARNESS"
harness_init "sub-par" 15
test_start "P01" "Parallel work"
printf '%s\n' "\$TEST_TMPDIR" >"\$TEST_TMPDIR/me"
sleep 1
assert_file_exists "\$TEST_TMPDIR/me"
test_pass
harness_finish
EOF
sh "$TEST_TMPDIR/sub_par.sh" >"$TEST_TMPDIR/par1.out" 2>&1 &
P1=$!
sh "$TEST_TMPDIR/sub_par.sh" >"$TEST_TMPDIR/par2.out" 2>&1 &
P2=$!
RC1=0; wait "$P1" || RC1=$?
RC2=0; wait "$P2" || RC2=$?
if [ "$RC1" -eq 0 ] && [ "$RC2" -eq 0 ]; then
	test_pass
else
	test_fail "Parallel suites failed (RC1=$RC1 RC2=$RC2)"
fi

# H08: Secret & private host-path redaction
test_start "H08" "Secrets and private host paths redacted from output"
RED="$(harness_redact "Failed https://vip.secret.invalid/sub/TOKEN888 vless://uuid@1.2.3.4:443 password=PASS99 /mnt/c/Users/Admin/file")"
case "$RED" in
	*TOKEN888*|*PASS99*|*uuid@1.2.3.4*|*/mnt/c/Users/Admin*)
		test_fail "Redaction leaked secret or private path: $RED"
		;;
	*)
		test_pass
		;;
esac

harness_finish
