// RouteX Smart DPI Lab — Job Cancellation, Stop-All & Stale State Cleanup

let fs = require("fs");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");
let recovery = require("dpi_lab.recovery");
let jobs = require("dpi_lab.jobs");
let watchdog = require("dpi_lab.watchdog");

function cleanup_stale_data_tmp() {
	let removed = 0;
	let entries = fs.lsdir(common.DATA_DIR);
	if (!entries) return removed;
	for (let f in entries) {
		if (!match(f, /^(settings|history|services|scheduler_state|best_strategies|catalog|transport_last|media_probe_last|nodes_last)\.json\.tmp\.[0-9]+$/))
			continue;
		let full = common.DATA_DIR + "/" + f;
		let st = fs.lstat(full);
		if (st && st.type == "file" && fs.unlink(full))
			removed++;
	}
	return removed;
}

function cancel_job(job_id) {
	if (job_id != null && common.as_string(job_id) != "" && !common.valid_id(job_id)) {
		return {
			success: false,
			error: "invalid_job_id",
			message: "Invalid job_id format"
		};
	}
	let job = job_id ? jobs.read_job(job_id) : watchdog.find_active_job();
	if (!job)
		return { success: true, already_terminal: true, status: "none", message: "No active job to cancel" };

	// Never overwrite a job that already reached a terminal state (completed/failed/cancelled/timeout/etc.)
	if (jobs.is_terminal_job_status(job.status)) {
		return {
			success: true,
			already_terminal: true,
			job_id: job.job_id,
			status: job.status,
			message: "Job is already in terminal state: " + job.status
		};
	}

	job.cancel_requested = true;
	job.status = "cancelling";
	jobs.write_job(job, { preserve_heartbeat: true });

	let pid_file = jobs.job_pid_path(job.job_id);
	let pid_raw = fs.readfile(pid_file);
	let pid = pid_raw ? int(common.trim_str(pid_raw)) : int(job.worker_pid || 0);
	let term = watchdog.terminate_pid_tree(pid, { job_id: job.job_id, starttime: job.worker_starttime });
	if (term.stopped && fs.stat(pid_file) != null)
		fs.unlink(pid_file);

	let cleanup = sandbox.cleanup_all_stale();

	let latest = jobs.read_job(job.job_id) || job;
	if (jobs.is_terminal_job_status(latest.status) && latest.status != "cancelled") {
		// Worker finished naturally (e.g., completed/failed) before termination took effect; preserve true status
		jobs.prune_completed_jobs(20);
		return {
			success: true,
			already_terminal: true,
			job_id: latest.job_id,
			status: latest.status,
			worker_stopped: term.stopped,
			skipped_reused_pid: term.skipped_reused === true,
			cleanup
		};
	}

	latest.cancel_requested = true;
	latest.status = "cancelled";
	latest.current_step = "";
	latest.finished_at = latest.finished_at || time();
	jobs.write_job(latest, { preserve_heartbeat: true });
	jobs.prune_completed_jobs(20);

	return {
		success: true,
		already_terminal: false,
		job_id: latest.job_id,
		status: latest.status,
		worker_stopped: term.stopped,
		skipped_reused_pid: term.skipped_reused === true,
		cleanup
	};
}

function stop_all_jobs(reason) {
	let stop_reason = common.as_string(reason) || "routex_stop";
	let stopped_jobs = [];
	let skipped_reused_pids = 0;
	let all_stopped = true;
	let handled_pid_files = {};

	if (fs.stat(common.JOBS_DIR) != null) {
		let entries = fs.lsdir(common.JOBS_DIR) || [];
		for (let f in entries) {
			if (!match(f, /\.json$/)) continue;
			let j = common.read_json_file(common.JOBS_DIR + "/" + f);
			if (!j || !common.valid_id(j.job_id)) continue;
			if (j.status != "running" && j.status != "queued" && j.status != "cancelling")
				continue;

			j.cancel_requested = true;
			j.status = "cancelling";
			jobs.write_job(j);

			let pid_file = jobs.job_pid_path(j.job_id);
			handled_pid_files[j.job_id + ".pid"] = true;
			let pid_raw = fs.readfile(pid_file);
			let pid = pid_raw ? int(common.trim_str(pid_raw)) : int(j.worker_pid || 0);
			let term = watchdog.terminate_pid_tree(pid, { job_id: j.job_id, starttime: j.worker_starttime });
			if (term.skipped_reused)
				skipped_reused_pids++;
			if (term.stopped) {
				if (fs.stat(pid_file) != null)
					fs.unlink(pid_file);
			} else {
				all_stopped = false;
			}

			let latest = jobs.read_job(j.job_id) || j;
			latest.cancel_requested = true;
			latest.status = "cancelled";
			latest.stop_reason = stop_reason;
			latest.current_step = "";
			latest.finished_at = time();
			jobs.write_job(latest);
			push(stopped_jobs, latest.job_id);
		}

		// Clean up any orphan worker .pid files (e.g. completed/missing job JSON)
		for (let f in entries) {
			let m = match(f, /^([A-Za-z0-9._-]+)\.pid$/);
			if (!m || handled_pid_files[f]) continue;
			let jid = m[1];
			let pid_file = common.JOBS_DIR + "/" + f;
			let pid_raw = fs.readfile(pid_file);
			let pid = pid_raw ? int(common.trim_str(pid_raw)) : 0;
			let term = watchdog.terminate_pid_tree(pid, { job_id: jid });
			if (term.skipped_reused)
				skipped_reused_pids++;
			if (term.stopped) {
				if (fs.stat(pid_file) != null)
					fs.unlink(pid_file);
			} else {
				all_stopped = false;
			}
		}
	}

	let cleanup = sandbox.cleanup_all_stale();
	skipped_reused_pids += int(cleanup.skipped_reused_pids || 0);

	return {
		success: all_stopped && cleanup.ok,
		stopped_jobs,
		skipped_reused_pids,
		cleanup
	};
}

function run_cleanup() {
	jobs.invalidate_capabilities_cache();
	jobs.release_job_start_lock();
	watchdog.find_active_job();
	recovery.cleanup_stale_lock();
	jobs.prune_completed_jobs(20);
	let removed_tmp = cleanup_stale_data_tmp();
	return { success: true, removed_data_tmp: removed_tmp, cleanup: sandbox.cleanup_all_stale() };
}

function run_boot_cleanup() {
	jobs.release_job_start_lock();
	recovery.cleanup_stale_lock();
	watchdog.find_active_job();
	let removed_tmp = cleanup_stale_data_tmp();
	let r = sandbox.cleanup_all_stale();
	jobs.prune_completed_jobs(20);
	return { success: r.ok, removed_data_tmp: removed_tmp, cleanup: r };
}

return {
	cleanup_stale_data_tmp,
	cancel_job,
	stop_all_jobs,
	run_cleanup,
	run_boot_cleanup
};
