#!/bin/sh
# Regression tests for Chaos / Interoperability Audit findings (CHAOS-01..04)
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
LAB_UC="$LIB_DIR/dpi_lab/lab.uc"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

export ROUTEX_DPI_LAB_RUN_DIR="$TMP_ROOT/run"
export ROUTEX_DPI_LAB_DATA_DIR="$TMP_ROOT/data"
export ROUTEX_LIB="$LIB_DIR"
printf '0.05 0.05 0.05 1/50 1000\n' > "$TMP_ROOT/loadavg_low"
export ROUTEX_DPI_LAB_PROC_LOADAVG="$TMP_ROOT/loadavg_low"
mkdir -p "$ROUTEX_DPI_LAB_RUN_DIR" "$ROUTEX_DPI_LAB_DATA_DIR"

PASS=0
FAIL=0

assert_eq() {
    local name="$1" got="$2" want="$3"
    if [ "$got" = "$want" ]; then
        echo "  [PASS] $name ($got)"
        PASS=$((PASS + 1))
    else
        echo "  [FAIL] $name: got='$got' want='$want'"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== Chaos Fixes Regression Tests (CHAOS-01..04) ==="

# 1. CHAOS-01: Concurrent job start must never launch >1 worker
echo "[1] CHAOS-01: Atomic job start lock prevents concurrent TOCTOU race"
r1="$TMP_ROOT/r1.json"; r2="$TMP_ROOT/r2.json"; r3="$TMP_ROOT/r3.json"; r4="$TMP_ROOT/r4.json"
ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"transport_start","domain":"example.com","ip":"198.51.100.1"}' >"$r1" 2>&1 &
ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}' >"$r2" 2>&1 &
ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"transport_start","domain":"example.org","ip":"198.51.100.2"}' >"$r3" 2>&1 &
ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["8.8.8.8"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}' >"$r4" 2>&1 &
wait || true

ok_count=0
for f in "$r1" "$r2" "$r3" "$r4"; do
    if grep -q '"success": true' "$f"; then
        ok_count=$((ok_count + 1))
    fi
done
assert_eq "concurrent_4_starts_max_1_succeeds" "$ok_count" "1"
ucode -L "$LIB_DIR" "$LAB_UC" stop "chaos_test" >/dev/null 2>&1 || true
ucode -L "$LIB_DIR" "$LAB_UC" cleanup >/dev/null 2>&1 || true

# 2. CHAOS-02: Read-only / full storage fails cleanly without spawning worker
echo "[2] CHAOS-02: Storage write failure returns storage_write_failed"
RO_RUN="$TMP_ROOT/ro_run"
mkdir -p "$RO_RUN/jobs" "$RO_RUN/sandbox" "$RO_RUN/logs"
chmod 555 "$RO_RUN/jobs"
# Note: root bypasses chmod 555 in Linux, so verify via read-only check when non-root or check code path via invalid target
if [ "$(id -u)" -ne 0 ]; then
    ro_out=$(ROUTEX_DPI_LAB_RUN_DIR="$RO_RUN" ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}' 2>&1 || true)
    assert_eq "ro_storage_rejected" "$(echo "$ro_out" | grep -c '"storage_write_failed"' || true)" "1"
else
    # As root, simulate by replacing jobs/ with a regular file so write_json_atomic fails with ENOTDIR
    rm -rf "$RO_RUN/jobs"
    touch "$RO_RUN/jobs"
    ro_out=$(ROUTEX_DPI_LAB_RUN_DIR="$RO_RUN" ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}' 2>&1 || true)
    assert_eq "unwritable_jobs_dir_rejected" "$(echo "$ro_out" | grep -c '"storage_write_failed"' || true)" "1"
fi
chmod 755 "$RO_RUN" 2>/dev/null || true

# 3. CHAOS-03: Media URL > 4096 chars rejected on backend
echo "[3] CHAOS-03: Media URL > 4096 bytes rejected"
HUGE_URL="https://rr1---sn.googlevideo.com/videoplayback?x=$(head -c 4200 /dev/zero | tr '\0' 'a')"
huge_out=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"media_probe_start\",\"url\":\"$HUGE_URL\"}" 2>&1 || true)
assert_eq "media_url_4200_rejected" "$(echo "$huge_out" | grep -c '"url_too_long"' || true)" "1"

# 4. CHAOS-04: Invalid job_id path traversal explicitly rejected with invalid_job_id
echo "[4] CHAOS-04: Path traversal job_id returns invalid_job_id"
for act in job_status transport_status media_probe_status node_discovery_status; do
    tr_out=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"$act\",\"job_id\":\"../../../../etc/passwd\"}" 2>&1 || true)
    assert_eq "${act}_traversal_rejected" "$(echo "$tr_out" | grep -c '"invalid_job_id"' || true)" "1"
done

# 5. SOAK-01: Completed jobs & stale .pid files are pruned to O(1) cap (<= 20) after job completion
echo "[5] SOAK-01: Runtime job files and .pid files pruned to O(1) cap (<=20)"
mkdir -p "$ROUTEX_DPI_LAB_RUN_DIR/jobs"
for i in $(seq 1 30); do
    printf '{"job_id":"lab_old_%02d","job_kind":"node_discovery","status":"completed"}\n' "$i" > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/lab_old_$(printf '%02d' "$i").json"
    printf '99999\n' > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/lab_old_$(printf '%02d' "$i").pid"
done
nd_start=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}')
comp_jid=$(ND_START="$nd_start" ucode -e 'let d = json(getenv("ND_START")); print(d && d.job_id ? d.job_id : "");')
for _w in $(seq 1 40); do
    st_poll=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_status\",\"job_id\":\"$comp_jid\"}")
    if echo "$st_poll" | grep -qE '"status": "(completed|failed|cancelled|stopped_resource_limit)"'; then
        break
    fi
    sleep 1
done
json_cnt=$(find "$ROUTEX_DPI_LAB_RUN_DIR/jobs" -maxdepth 1 -name 'lab_*.json' | wc -l)
pid_cnt=$(find "$ROUTEX_DPI_LAB_RUN_DIR/jobs" -maxdepth 1 -name 'lab_*.pid' | wc -l)
assert_eq "soak_jobs_pruned_to_20" "$([ "$json_cnt" -le 20 ] && echo OK || echo "$json_cnt")" "OK"
assert_eq "soak_stale_pids_removed" "$pid_cnt" "0"

# 6. SOAK-CANCEL-01: Cancelling an already-completed job must NOT overwrite status to cancelled
echo "[6] SOAK-CANCEL-01: Cancel on completed job preserves terminal status (already_terminal=true)"
c_out=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_cancel\",\"job_id\":\"$comp_jid\"}")
st_after=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_status\",\"job_id\":\"$comp_jid\"}")
res_after=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_result\",\"job_id\":\"$comp_jid\"}")
assert_eq "cancel_completed_already_terminal" "$(echo "$c_out" | grep -c '"already_terminal": true' || true)" "1"
assert_eq "cancel_completed_status_preserved" "$(echo "$st_after" | grep -c '"status": "completed"' || true)" "1"
assert_eq "cancel_completed_result_preserved" "$(echo "$res_after" | grep -c '"status": "completed"' || true)" "1"
bad_c=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_cancel","job_id":"../../etc/passwd"}' 2>&1 || true)
assert_eq "cancel_traversal_rejected" "$(echo "$bad_c" | grep -c '"invalid_job_id"' || true)" "1"

# 6b. Running -> cancel -> cancelled, then subsequent job start succeeds
echo "[6b] SOAK-CANCEL-02: Cancel on running job transitions to cancelled and allows restart"
run_jid="lab_cancel_running_1"
ucode -e 'sleep(20000)' -- /usr/lib/routex/dpi_lab/lab.uc run-job "$run_jid" >/dev/null 2>&1 &
run_pid=$!
printf '%s\n' "$run_pid" > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/${run_jid}.pid"
printf '{"job_id":"%s","job_kind":"node_discovery","status":"running","worker_pid":%s}\n' "$run_jid" "$run_pid" > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/${run_jid}.json"
c_run=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_cancel\",\"job_id\":\"$run_jid\"}")
st_run=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_status\",\"job_id\":\"$run_jid\"}")
assert_eq "cancel_running_not_terminal" "$(echo "$c_run" | grep -c '"already_terminal": false' || true)" "1"
assert_eq "cancel_running_status_cancelled" "$(echo "$st_run" | grep -c '"status": "cancelled"' || true)" "1"
restart_out=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}')
assert_eq "restart_after_cancel_succeeds" "$(echo "$restart_out" | grep -c '"success": true' || true)" "1"
restart_jid=$(R_OUT="$restart_out" ucode -e 'let d = json(getenv("R_OUT")); print(d && d.job_id ? d.job_id : "");')
for _w in $(seq 1 20); do
    st_r=$(ucode -L "$LIB_DIR" "$LAB_UC" action "{\"action\":\"node_discovery_status\",\"job_id\":\"$restart_jid\"}")
    if echo "$st_r" | grep -qE '"status": "(completed|failed|cancelled)"'; then break; fi
    sleep 1
done

# 7. REBOOT-01: boot-cleanup reconciles stale running jobs (dead worker_pid) to failed/worker_exited
echo "[7] REBOOT-01: boot-cleanup transitions stale running job to failed (worker_exited)"
printf '{"job_id":"lab_reboot_stale_1","job_kind":"transport_diagnostic","status":"running","worker_pid":99998,"worker_starttime":"12345","current_step":"transport:sni"}\n' > "$ROUTEX_DPI_LAB_RUN_DIR/jobs/lab_reboot_stale_1.json"
ucode -L "$LIB_DIR" "$LAB_UC" boot-cleanup >/dev/null
rb_st=$(ucode -L "$LIB_DIR" "$LAB_UC" action '{"action":"transport_status","job_id":"lab_reboot_stale_1"}')
assert_eq "reboot_stale_marked_failed" "$(echo "$rb_st" | grep -c '"status": "failed"' || true)" "1"
assert_eq "reboot_stale_watchdog_reason" "$(echo "$rb_st" | grep -c '"watchdog_reason": "worker_exited"' || true)" "1"
assert_eq "reboot_stale_step_cleared" "$(echo "$rb_st" | grep -c '"current_step": ""' || true)" "1"

echo ""
echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
