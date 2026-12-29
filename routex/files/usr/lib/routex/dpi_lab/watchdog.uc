// RouteX Smart DPI Lab — Worker Watchdog, Process-Tree Termination & Active Job Reconciliation

let fs = require("fs");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");
let jobs = require("dpi_lab.jobs");

const DEFAULT_WATCHDOG_TIMEOUT_SEC = 600;

function get_watchdog_timeout_sec() {
	let env_val = getenv("ROUTEX_DPI_LAB_WATCHDOG_SEC");
	if (env_val != null && match(common.trim_str(env_val), /^\d+$/)) {
		let n = int(common.trim_str(env_val));
		if (n >= 1 && n <= 86400)
			return n;
	}
	return DEFAULT_WATCHDOG_TIMEOUT_SEC;
}

function collect_descendant_pids(root_pid) {
	let target = int(root_pid || 0);
	if (target <= 1)
		return [];
	let entries = fs.lsdir("/proc");
	if (!entries)
		return [];
	let children_map = {};
	for (let name in entries) {
		if (!match(name, /^\d+$/))
			continue;
		let p = int(name);
		if (p <= 1)
			continue;
		let status_raw = fs.readfile("/proc/" + p + "/status");
		if (!status_raw)
			continue;
		let ppid = 0;
		for (let line in split(status_raw, /\r?\n/)) {
			let m = match(line, /^PPid:\s+(\d+)/);
			if (m) {
				ppid = int(m[1]);
				break;
			}
		}
		if (ppid <= 0)
			continue;
		let key = "" + ppid;
		if (!children_map[key])
			children_map[key] = [];
		push(children_map[key], p);
	}
	let result = [];
	let queue = [ target ];
	let seen = {};
	seen["" + target] = true;
	while (length(queue) > 0) {
		let cur = shift(queue);
		let kids = children_map["" + cur] || [];
		for (let k in kids) {
			let ks = "" + k;
			if (seen[ks])
				continue;
			seen[ks] = true;
			push(result, k);
			push(queue, k);
		}
	}
	return result;
}

function pid_matches_incarnation(pid, expected_starttime) {
	if (!common.is_pid_alive(pid))
		return false;
	if (expected_starttime == null || common.as_string(expected_starttime) == "")
		return true;
	let actual = common.get_pid_starttime(pid);
	return actual != null && actual == common.as_string(expected_starttime);
}

function terminate_pid_tree(root_pid, expected) {
	let pid = int(root_pid || 0);
	if (pid <= 1)
		return { stopped: true, skipped_reused: false };

	let exp = type(expected) == "object" ? expected : {};
	if (!common.is_dpi_lab_worker_pid(pid, exp.job_id, exp.starttime)) {
		return {
			stopped: true,
			skipped_reused: common.is_pid_alive(pid)
		};
	}

	let root_starttime = common.get_pid_starttime(pid);
	let descendants = collect_descendant_pids(pid);
	let tracked = {};
	tracked["" + pid] = { pid, starttime: root_starttime };
	let targets = [ pid ];
	for (let i = length(descendants) - 1; i >= 0; i--) {
		let d = descendants[i];
		if (common.is_pid_alive(d)) {
			let dst = common.get_pid_starttime(d);
			if (dst) {
				tracked["" + d] = { pid: d, starttime: dst };
				push(targets, d);
			}
		}
	}
	if (length(targets) > 0)
		common.capture_cmd("kill -TERM " + join(" ", targets));

	for (let i = 0; i < 15; i++) {
		let any_alive = false;
		for (let k in tracked) {
			let rec = tracked[k];
			if (pid_matches_incarnation(rec.pid, rec.starttime)) {
				any_alive = true;
				break;
			}
		}
		if (!any_alive)
			return { stopped: true, skipped_reused: false };
		sleep(100);
	}

	if (pid_matches_incarnation(pid, root_starttime)) {
		for (let d in collect_descendant_pids(pid)) {
			let dk = "" + d;
			if (!tracked[dk] && common.is_pid_alive(d)) {
				let dst = common.get_pid_starttime(d);
				if (dst)
					tracked[dk] = { pid: d, starttime: dst };
			}
		}
	}

	let survivors = [];
	for (let k in tracked) {
		let rec = tracked[k];
		if (pid_matches_incarnation(rec.pid, rec.starttime))
			push(survivors, rec.pid);
	}
	if (length(survivors) > 0) {
		common.capture_cmd("kill -KILL " + join(" ", survivors));
		for (let i = 0; i < 10; i++) {
			let still_alive = false;
			for (let s in survivors) {
				let rec = tracked["" + s];
				if (rec && pid_matches_incarnation(rec.pid, rec.starttime)) {
					still_alive = true;
					break;
				}
			}
			if (!still_alive)
				break;
			sleep(50);
		}
	}

	for (let k in tracked) {
		let rec = tracked[k];
		if (pid_matches_incarnation(rec.pid, rec.starttime))
			return { stopped: false, skipped_reused: false };
	}
	return { stopped: true, skipped_reused: false };
}

function find_active_job() {
	if (fs.stat(common.JOBS_DIR) == null)
		return null;
	let entries = fs.lsdir(common.JOBS_DIR);
	if (!entries) return null;
	let now = time();
	for (let f in entries) {
		if (!match(f, /\.json$/)) continue;
		let j = common.read_json_file(common.JOBS_DIR + "/" + f);
		if (!j || (j.status != "running" && j.status != "queued" && j.status != "cancelling")) continue;
		if (!j.job_kind)
			j.job_kind = jobs.DEFAULT_JOB_KIND;

		let pid_file = jobs.job_pid_path(j.job_id);
		let pid_raw = fs.readfile(pid_file);
		let pid = pid_raw ? int(common.trim_str(pid_raw)) : int(j.worker_pid || 0);
		let alive = pid > 1 && common.is_dpi_lab_worker_pid(pid, j.job_id, j.worker_starttime);

		// Brief startup grace for a freshly queued worker whose subshell has not finished exec() yet
		if (!alive && j.status == "queued" && pid > 1 && common.is_pid_alive(pid) &&
			(now - int(j.created_at || 0)) < 3) {
			return j;
		}

		if (alive) {
			let wd_limit = int(j.watchdog_timeout_sec || get_watchdog_timeout_sec());
			let last_beat = int(j.heartbeat_at || j.updated_at || j.started_at || j.created_at || 0);
			if (wd_limit > 0 && last_beat > 0 && (now - last_beat) >= wd_limit) {
				let term = terminate_pid_tree(pid, { job_id: j.job_id, starttime: j.worker_starttime });
				if (term.stopped && fs.stat(pid_file) != null)
					fs.unlink(pid_file);
				let cleanup = sandbox.cleanup_all_stale();
				j.status = "failed";
				j.error = sprintf("Watchdog timeout: worker stalled for %ds (limit %ds)", now - last_beat, wd_limit);
				j.watchdog_triggered = true;
				j.watchdog_reason = "worker_stalled";
				j.watchdog_cleanup_ok = cleanup.ok === true;
				j.current_step = "";
				j.finished_at = now;
				jobs.write_job(j, { preserve_heartbeat: true });
				common.append_lab_log("watchdog", sprintf("Job %s terminated by watchdog (stalled %ds, cleanup_ok=%s)", j.job_id, now - last_beat, cleanup.ok ? "true" : "false"));
				continue;
			}
			return j;
		}

		// Worker process exited unexpectedly or PID was reused -> clean up orphaned sandbox resources
		if (fs.stat(pid_file) != null)
			fs.unlink(pid_file);
		let cleanup = sandbox.cleanup_all_stale();
		j.status = j.status == "cancelling" ? "cancelled" : "failed";
		if (j.status == "failed") {
			j.error = "Worker process exited unexpectedly";
			j.watchdog_triggered = true;
			j.watchdog_reason = "worker_exited";
			j.watchdog_cleanup_ok = cleanup.ok === true;
		}
		j.current_step = "";
		j.finished_at = now;
		jobs.write_job(j, { preserve_heartbeat: true });
		common.append_lab_log("watchdog", sprintf("Job %s marked %s after worker exit (cleanup_ok=%s)", j.job_id, j.status, cleanup.ok ? "true" : "false"));
	}
	return null;
}

return {
	DEFAULT_WATCHDOG_TIMEOUT_SEC,
	get_watchdog_timeout_sec,
	terminate_pid_tree,
	find_active_job
};
