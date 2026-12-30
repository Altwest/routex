#!/bin/sh
# shellcheck shell=dash
# Shared POSIX sh / BusyBox ash test harness for RouteX shell test suites.
# Features:
#   - Unique test ID tracking, explicit SKIP reasons, PASS/FAIL/SKIP summary
#   - Isolated TMPDIR, stdout/stderr capture, log preservation on FAIL
#   - Child PID tracking, POSIX timeout watchdog (works without coreutils timeout)
#   - Guaranteed cleanup on EXIT, INT, TERM (tolerant of hook errors)
#   - Secret and private host-path redaction in output

TEST_SUITE_NAME=""
TEST_TMPDIR=""
TEST_LOG_DIR=""
TEST_FAIL_LOG_DIR=""
TEST_KEEP_LOGS_ON_FAIL="${TEST_KEEP_LOGS_ON_FAIL:-0}"
TEST_BG_PIDS=""
TEST_WATCHDOG_PID=""
TEST_CLEANUP_HOOKS=""
TEST_CLEANUP_RAN=0
TEST_SEEN_IDS=" "
TEST_CURRENT_ID=""
TEST_CURRENT_DESC=""
TEST_PASS_COUNT=0
TEST_FAIL_COUNT=0
TEST_SKIP_COUNT=0
TEST_LAST_STDOUT=""
TEST_LAST_STDERR=""
TEST_LAST_EXIT=0

harness_redact() {
	printf '%s' "${1:-}" | sed -E \
		-e 's#(vless|vmess|trojan|ss|hysteria2|tuic|wireguard)://[^[:space:]"'\'']+#[REDACTED_URI]#g' \
		-e 's#(https?://[^/[:space:]"'\'']+)/[^[:space:]"'\'']+#\1/[REDACTED]#g' \
		-e 's#((token|secret|password|passwd|key|auth)[[:space:]]*[=:][[:space:]]*)[^[:space:]&;,"'\'']+#\1[REDACTED]#gi' \
		-e 's#/mnt/[a-z]/Users/[^[:space:]"'\'']+#[REDACTED_PATH]#g' \
		-e 's#[A-Za-z]:/Users/[^[:space:]"'\'']+#[REDACTED_PATH]#g'
}

harness_register_bg_pid() {
	_pid="${1:-}"
	[ -n "$_pid" ] || return 0
	TEST_BG_PIDS="$TEST_BG_PIDS $_pid"
}

harness_add_cleanup() {
	_hook="${1:-}"
	[ -n "$_hook" ] || return 0
	if [ -z "$TEST_CLEANUP_HOOKS" ]; then
		TEST_CLEANUP_HOOKS="$_hook"
	else
		TEST_CLEANUP_HOOKS="$TEST_CLEANUP_HOOKS
$_hook"
	fi
}

harness_cleanup() {
	[ "$TEST_CLEANUP_RAN" -eq 0 ] || return 0
	TEST_CLEANUP_RAN=1

	if [ -n "$TEST_WATCHDOG_PID" ]; then
		kill "$TEST_WATCHDOG_PID" 2>/dev/null || true
		TEST_WATCHDOG_PID=""
	fi

	for _p in $TEST_BG_PIDS; do
		kill "$_p" 2>/dev/null || true
		kill -9 "$_p" 2>/dev/null || true
	done
	TEST_BG_PIDS=""

	if [ -n "$TEST_CLEANUP_HOOKS" ]; then
		_old_ifs="$IFS"
		IFS='
'
		for _hook in $TEST_CLEANUP_HOOKS; do
			[ -n "$_hook" ] || continue
			if ! eval "$_hook" 2>/dev/null; then
				printf 'WARN: cleanup hook failed: %s\n' "$(harness_redact "$_hook")" >&2
			fi
		done
		IFS="$_old_ifs"
	fi

	if [ "$TEST_FAIL_COUNT" -gt 0 ] && [ "$TEST_KEEP_LOGS_ON_FAIL" = "1" ] && [ -n "$TEST_FAIL_LOG_DIR" ] && [ -d "$TEST_LOG_DIR" ]; then
		mkdir -p "$TEST_FAIL_LOG_DIR" 2>/dev/null || true
		cp -f "$TEST_LOG_DIR"/* "$TEST_FAIL_LOG_DIR"/ 2>/dev/null || true
	fi

	if [ -n "$TEST_TMPDIR" ] && [ -d "$TEST_TMPDIR" ]; then
		rm -rf "$TEST_TMPDIR" 2>/dev/null || true
	fi
}

harness_init() {
	TEST_SUITE_NAME="${1:-suite}"
	_timeout_sec="${2:-0}"

	TEST_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/routex-test-${TEST_SUITE_NAME}.XXXXXX")"
	export TMPDIR="$TEST_TMPDIR"
	TEST_LOG_DIR="$TEST_TMPDIR/logs"
	mkdir -p "$TEST_LOG_DIR"
	TEST_LAST_STDOUT="$TEST_LOG_DIR/last.out"
	TEST_LAST_STDERR="$TEST_LOG_DIR/last.err"
	: >"$TEST_LAST_STDOUT"
	: >"$TEST_LAST_STDERR"

	TEST_CLEANUP_RAN=0
	TEST_SEEN_IDS=" "
	TEST_PASS_COUNT=0
	TEST_FAIL_COUNT=0
	TEST_SKIP_COUNT=0

	trap 'harness_cleanup' EXIT
	trap 'harness_cleanup; exit 130' INT
	trap 'harness_cleanup; exit 143' TERM

	if [ "$_timeout_sec" -gt 0 ] 2>/dev/null; then
		_self="$$"
		(
			sleep "$_timeout_sec"
			printf 'FAIL: [%s] suite exceeded timeout (%ss)\n' "$TEST_SUITE_NAME" "$_timeout_sec" >&2
			kill -TERM "$_self" 2>/dev/null || true
			sleep 1
			kill -KILL "$_self" 2>/dev/null || true
		) >/dev/null 2>&1 &
		TEST_WATCHDOG_PID="$!"
	fi
}

test_start() {
	_id="${1:-}"
	_desc="${2:-}"
	if [ -z "$_id" ]; then
		TEST_CURRENT_ID="UNNAMED"
		TEST_CURRENT_DESC=""
		test_fail "test_start called without unique test ID"
		return 1
	fi
	case "$TEST_SEEN_IDS" in
		*" $_id "*)
			TEST_CURRENT_ID="$_id"
			TEST_CURRENT_DESC="$_desc"
			test_fail "duplicate test ID '$_id'"
			return 1
			;;
	esac
	TEST_SEEN_IDS="${TEST_SEEN_IDS}${_id} "
	TEST_CURRENT_ID="$_id"
	TEST_CURRENT_DESC="$_desc"
	return 0
}

test_pass() {
	_msg="${1:-$TEST_CURRENT_DESC}"
	TEST_PASS_COUNT=$((TEST_PASS_COUNT + 1))
	if [ -n "$TEST_CURRENT_ID" ]; then
		printf 'PASS: [%s] %s\n' "$TEST_CURRENT_ID" "$(harness_redact "$_msg")"
	else
		printf 'PASS: %s\n' "$(harness_redact "$_msg")"
	fi
}

test_fail() {
	_msg="${1:-$TEST_CURRENT_DESC}"
	TEST_FAIL_COUNT=$((TEST_FAIL_COUNT + 1))
	_clean="$(harness_redact "$_msg")"
	if [ -n "$TEST_CURRENT_ID" ]; then
		printf 'FAIL: [%s] %s\n' "$TEST_CURRENT_ID" "$_clean" >&2
		if [ -d "$TEST_LOG_DIR" ]; then
			{
				printf 'FAIL: [%s] %s\n' "$TEST_CURRENT_ID" "$_clean"
				if [ -s "$TEST_LAST_STDOUT" ]; then
					printf -- '--- stdout ---\n'
					cat "$TEST_LAST_STDOUT"
				fi
				if [ -s "$TEST_LAST_STDERR" ]; then
					printf -- '--- stderr ---\n'
					cat "$TEST_LAST_STDERR"
				fi
			} >"$TEST_LOG_DIR/${TEST_CURRENT_ID}.fail.log" 2>/dev/null || true
		fi
	else
		printf 'FAIL: %s\n' "$_clean" >&2
	fi
}

test_skip() {
	_reason="${1:-}"
	if [ -z "$_reason" ]; then
		test_fail "test_skip called without explicit reason"
		return 1
	fi
	TEST_SKIP_COUNT=$((TEST_SKIP_COUNT + 1))
	if [ -n "$TEST_CURRENT_ID" ]; then
		printf 'SKIP: [%s] reason=%s\n' "$TEST_CURRENT_ID" "$(harness_redact "$_reason")"
	else
		printf 'SKIP: reason=%s\n' "$(harness_redact "$_reason")"
	fi
}

assert_eq() {
	_exp="${1:-}"
	_act="${2:-}"
	if [ -n "${3:-}" ]; then _msg="$3"; else _msg="expected '$_exp', got '$_act'"; fi
	if [ "$_exp" = "$_act" ]; then
		return 0
	fi
	test_fail "$_msg"
	return 1
}

assert_ne() {
	_unexp="${1:-}"
	_act="${2:-}"
	if [ -n "${3:-}" ]; then _msg="$3"; else _msg="unexpected value '$_act'"; fi
	if [ "$_unexp" != "$_act" ]; then
		return 0
	fi
	test_fail "$_msg"
	return 1
}

assert_contains() {
	_haystack="${1:-}"
	_needle="${2:-}"
	if [ -n "${3:-}" ]; then _msg="$3"; else _msg="output missing '$_needle'"; fi
	case "$_haystack" in
		*"$_needle"*) return 0 ;;
	esac
	test_fail "$_msg"
	return 1
}

assert_file_exists() {
	_path="${1:-}"
	_msg="${2:-file does not exist: $_path}"
	if [ -e "$_path" ]; then
		return 0
	fi
	test_fail "$_msg"
	return 1
}

assert_file_absent() {
	_path="${1:-}"
	_msg="${2:-file should not exist: $_path}"
	if [ ! -e "$_path" ]; then
		return 0
	fi
	test_fail "$_msg"
	return 1
}

_harness_run_capture() {
	: >"$TEST_LAST_STDOUT"
	: >"$TEST_LAST_STDERR"
	TEST_LAST_EXIT=0
	"$@" >"$TEST_LAST_STDOUT" 2>"$TEST_LAST_STDERR" || TEST_LAST_EXIT=$?
	return "$TEST_LAST_EXIT"
}

assert_command_success() {
	_msg="${1:-command failed}"
	shift
	[ "${1:-}" = "--" ] && shift
	if _harness_run_capture "$@"; then
		return 0
	fi
	test_fail "$_msg (exit=$TEST_LAST_EXIT)"
	return 1
}

assert_command_failure() {
	_msg="${1:-command unexpectedly succeeded}"
	shift
	[ "${1:-}" = "--" ] && shift
	if ! _harness_run_capture "$@"; then
		return 0
	fi
	test_fail "$_msg (exit=0)"
	return 1
}

# Run command with a hard timeout in seconds (works on dash & BusyBox ash without `timeout`).
# Succeeds when the command actually times out (returns 124/137/143).
assert_timeout() {
	_sec="${1:-1}"
	_msg="${2:-command did not time out within ${_sec}s}"
	shift 2
	[ "${1:-}" = "--" ] && shift
	: >"$TEST_LAST_STDOUT"
	: >"$TEST_LAST_STDERR"

	_rc=0
	if command -v timeout >/dev/null 2>&1; then
		timeout "$_sec" "$@" >"$TEST_LAST_STDOUT" 2>"$TEST_LAST_STDERR" || _rc=$?
	else
		(
			"$@" >"$TEST_LAST_STDOUT" 2>"$TEST_LAST_STDERR" &
			_cpid=$!
			(
				sleep "$_sec"
				kill -TERM "$_cpid" 2>/dev/null || true
				sleep 1
				kill -KILL "$_cpid" 2>/dev/null || true
			) >/dev/null 2>&1 &
			_wd=$!
			_wrc=0
			wait "$_cpid" || _wrc=$?
			kill "$_wd" 2>/dev/null || true
			wait "$_wd" 2>/dev/null || true
			if [ "$_wrc" -eq 143 ] || [ "$_wrc" -eq 137 ]; then
				exit 124
			fi
			exit "$_wrc"
		) || _rc=$?
	fi
	TEST_LAST_EXIT="$_rc"
	if [ "$_rc" -eq 124 ] || [ "$_rc" -eq 137 ] || [ "$_rc" -eq 143 ]; then
		return 0
	fi
	test_fail "$_msg (exit=$_rc)"
	return 1
}

harness_finish() {
	printf 'Summary [%s]: PASS=%d FAIL=%d SKIP=%d\n' \
		"$TEST_SUITE_NAME" "$TEST_PASS_COUNT" "$TEST_FAIL_COUNT" "$TEST_SKIP_COUNT"
	[ "$TEST_FAIL_COUNT" -eq 0 ]
}
