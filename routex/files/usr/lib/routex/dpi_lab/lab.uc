#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Main Orchestrator, Async Job Runner & CLI/RPC Dispatcher

let fs = require("fs");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");
let services_mod = require("dpi_lab.services");
let measurement = require("dpi_lab.measurement");
let intel = require("dpi_lab.intelligence");
let best_mgr = require("dpi_lab.best_strategy");
let history = require("dpi_lab.history");
let scheduler = require("dpi_lab.scheduler");
let recovery = require("dpi_lab.recovery");

const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const SELF_SCRIPT = LIB_DIR + "/dpi_lab/lab.uc";

function job_path(job_id) {
	return common.JOBS_DIR + "/" + job_id + ".json";
}

function job_pid_path(job_id) {
	return common.JOBS_DIR + "/" + job_id + ".pid";
}

function write_job(job) {
	common.ensure_lab_dirs();
	job.updated_at = time();
	return common.write_json_atomic(job_path(job.job_id), job);
}

function read_job(job_id) {
	if (!common.valid_id(job_id)) return null;
	return common.read_json_file(job_path(job_id));
}

function find_active_job() {
	if (fs.stat(common.JOBS_DIR) == null)
		return null;
	let entries = fs.lsdir(common.JOBS_DIR);
	if (!entries) return null;
	for (let f in entries) {
		if (!match(f, /\.json$/)) continue;
		let j = common.read_json_file(common.JOBS_DIR + "/" + f);
		if (!j || (j.status != "running" && j.status != "queued" && j.status != "cancelling")) continue;
		let pid_file = job_pid_path(j.job_id);
		let pid_raw = fs.readfile(pid_file);
		let pid = pid_raw ? int(common.trim_str(pid_raw)) : int(j.worker_pid || 0);
		if (pid > 1 && common.is_dpi_lab_worker_pid(pid, j.job_id, j.worker_starttime))
			return j;
		if (fs.stat(pid_file) != null)
			fs.unlink(pid_file);
		j.status = j.status == "cancelling" ? "cancelled" : "failed";
		if (j.status == "failed")
			j.error = "Worker process exited unexpectedly";
		j.current_step = "";
		j.finished_at = time();
		write_job(j);
	}
	return null;
}

// Run a single isolated trial for (service, component, candidate)
function run_single_trial(service, component, candidate, settings) {
	let t0 = common.now_ms();
	let comp_info = sandbox.get_component_info(component);
	let compat = intel.check_compatibility(candidate, comp_info);
	if (!compat.ok) {
		return {
			ok: false,
			skipped: true,
			reason: compat.reason
		};
	}

	// Pre-check general internet connectivity
	let net = measurement.check_internet_connectivity();
	if (!net.ok) {
		let entry = {
			timestamp: time(),
			timestamp_iso: common.now_iso(),
			service_id: service.id,
			service_name: service.name,
			component,
			strategy_id: candidate.id,
			strategy_name: candidate.name,
			strategy_opt: candidate.opt,
			indeterminate: true,
			available: false,
			score: 0,
			recommended: false,
			duration_ms: common.now_ms() - t0,
			failure_reason: "No internet connectivity during test (marked indeterminate)"
		};
		history.append_entry(entry);
		return { ok: false, indeterminate: true, entry };
	}

	// Resolve target IPs for isolated nftables scoping
	let resolved = measurement.resolve_service_ips(service);
	if (!resolved.ok) {
		let entry = {
			timestamp: time(),
			timestamp_iso: common.now_iso(),
			service_id: service.id,
			service_name: service.name,
			component,
			strategy_id: candidate.id,
			strategy_name: candidate.name,
			strategy_opt: candidate.opt,
			indeterminate: false,
			available: false,
			score: 0,
			recommended: false,
			duration_ms: common.now_ms() - t0,
			failure_reason: "DNS resolution failed for target service"
		};
		history.append_entry(entry);
		return { ok: false, entry };
	}

	// Create and run isolated sandbox session
	let sbx = sandbox.create_session({
		component,
		service: service.id,
		strategy_id: candidate.id,
		strategy_opt: candidate.opt,
		target_ips: resolved.ips,
		settings
	});
	if (!sbx.ok)
		return { ok: false, error: sbx.error, message: sbx.message };

	let session = sbx.session;
	let val = sandbox.validate_session(session);
	if (!val.ok) {
		sandbox.cleanup_session(session);
		return { ok: false, error: val.error, message: val.message };
	}

	let started = sandbox.start_session(session, val.comp);
	if (!started.ok) {
		sandbox.cleanup_session(session);
		return { ok: false, error: started.error, message: started.message };
	}

	sandbox.mark_measuring(session);
	let meas;
	try {
		meas = measurement.measure_service(service, { repeats: settings.repeats || 3 });
		sandbox.mark_completed(session);
	} catch (e) {
		sandbox.mark_failed(session, "Measurement exception: " + e);
		sandbox.cleanup_session(session);
		return { ok: false, error: "measurement_exception", message: "" + e };
	}
	sandbox.cleanup_session(session);

	let scored = intel.score_measurement(meas);
	let duration_ms = common.now_ms() - t0;

	let entry = {
		timestamp: time(),
		timestamp_iso: common.now_iso(),
		service_id: service.id,
		service_name: service.name,
		component,
		strategy_id: candidate.id,
		strategy_name: candidate.name,
		strategy_opt: candidate.opt,
		indeterminate: meas.indeterminate === true,
		available: meas.available === true,
		score: scored.score,
		recommended: scored.recommended,
		breakdown: scored.breakdown,
		warnings: scored.warnings,
		avg_latency_ms: meas.metrics.avg_latency_ms,
		avg_speed_kbps: meas.metrics.avg_speed_kbps,
		cpu_pct: meas.metrics.cpu_pct,
		mem_used_pct: meas.metrics.mem_used_pct,
		dns_ok: meas.dns.ok,
		tcp_ok: meas.tcp.ok,
		tls_ok: meas.tls.ok,
		http_passed: meas.http.passed,
		http_total: meas.http.total,
		duration_ms,
		failure_reason: meas.failure_reason
	};

	history.append_entry(entry);
	best_mgr.record_result(service.id, service.name, component, entry);
	return { ok: true, entry };
}

// Execute a lab batch job (called by background worker)
function execute_job(job_id) {
	let job = read_job(job_id);
	if (!job) return 1;

	job.status = "running";
	job.worker_pid = common.current_pid();
	job.worker_starttime = common.get_pid_starttime(job.worker_pid);
	job.started_at = time();
	write_job(job);

	let settings = scheduler.load_settings();
	let all_services = services_mod.load_services();
	let target_services = [];
	for (let s in all_services) {
		if (!s.enabled) continue;
		if (type(job.services) == "array" && length(job.services) > 0) {
			if (index(job.services, s.id) >= 0) push(target_services, s);
		} else {
			push(target_services, s);
		}
	}

	let components = type(job.components) == "array" && length(job.components) > 0
		? job.components
		: [ "zapret", "zapret2" ];

	let plan = [];
	for (let svc in target_services) {
		let best_rec = best_mgr.get_service_best(svc.id);
		for (let comp in components) {
			let cinfo = sandbox.get_component_info(comp);
			if (!cinfo || !cinfo.installed) continue;
			let slot = best_rec ? best_rec[comp] : null;
			let stats = history.get_candidate_stats(svc.id, comp);
			let cands = intel.select_candidates(comp, job.mode || "quick", slot ? slot.best : null, stats);
			for (let c in cands)
				push(plan, { service: svc, component: comp, candidate: c });
		}
	}

	job.total_steps = length(plan);
	job.completed_steps = 0;
	job.results = [];
	write_job(job);

	for (let step in plan) {
		// Check if cancelled
		let fresh = read_job(job_id);
		if (fresh && fresh.cancel_requested) {
			job.status = "cancelled";
			job.finished_at = time();
			write_job(job);
			sandbox.cleanup_all_stale();
			return 0;
		}

		// Resource guard check before each trial
		let guard = common.check_resource_guard(settings);
		if (!guard.ok) {
			job.status = "stopped_resource_limit";
			job.error = guard.message;
			job.finished_at = time();
			write_job(job);
			return 0;
		}

		job.current_step = sprintf("%s / %s / %s", step.service.name, step.component, step.candidate.name);
		write_job(job);

		let r = run_single_trial(step.service, step.component, step.candidate, settings);
		let post_fresh = read_job(job_id);
		if (post_fresh && post_fresh.cancel_requested) {
			job.cancel_requested = true;
			job.status = "cancelled";
			job.current_step = "";
			job.finished_at = time();
			write_job(job);
			sandbox.cleanup_all_stale();
			return 0;
		}
		job.completed_steps++;
		if (r.entry) {
			push(job.results, {
				service_id: r.entry.service_id,
				component: r.entry.component,
				strategy_id: r.entry.strategy_id,
				score: r.entry.score,
				recommended: r.entry.recommended
			});
		}
		write_job(job);
	}

	job.status = "completed";
	job.current_step = "";
	job.finished_at = time();

	// Automatic mode with auto_apply: apply verified winners per service with backup + rollback protection
	if (settings.mode == "automatic" && settings.auto_apply === true) {
		job.auto_apply_results = [];
		let comp_rows = best_mgr.build_comparison(target_services);
		for (let row in comp_rows) {
			let b = row.best_overall;
			if (!b || !row.recommendation || !row.recommendation.should_replace) continue;
			let svc_obj = services_mod.get_service(row.service_id);
			if (!svc_obj) continue;
			let ar = recovery.safe_apply({
				component: b.component,
				strategy_id: b.strategy_id,
				strategy_opt: b.strategy_opt,
				create_per_service: true,
				service: svc_obj
			});
			push(job.auto_apply_results, { service_id: row.service_id, component: b.component, strategy_id: b.strategy_id, ok: ar.ok, rolled_back: ar.rolled_back === true });
		}
	}

	// Prune old completed job files in /var/run tmpfs (keep last 20)
	let jfiles = fs.lsdir(common.JOBS_DIR) || [];
	let cutoff = time() - 86400;
	for (let f in jfiles) {
		if (!match(f, /^lab_.*\.(json|pid)$/)) continue;
		let fp = common.JOBS_DIR + "/" + f;
		let st = fs.stat(fp);
		if (st && st.mtime && st.mtime < cutoff)
			fs.unlink(fp);
	}

	write_job(job);
	return 0;
}

// Launch an async background lab job
function start_job_async(req) {
	let active = find_active_job();
	if (active) {
		return {
			success: false,
			error: "job_already_running",
			message: "A Smart DPI Lab job (" + active.job_id + ") is already running.",
			job: active
		};
	}

	let stamp = clock();
	let job_id = sprintf("lab_%d_%04d", int(stamp[0]), int(stamp[1] / 100000));
	let job = {
		job_id,
		mode: req.mode || "quick",
		services: type(req.services) == "array" ? req.services : [],
		components: type(req.components) == "array" ? req.components : [ "zapret", "zapret2" ],
		status: "queued",
		cancel_requested: false,
		total_steps: 0,
		completed_steps: 0,
		current_step: "",
		created_at: time(),
		updated_at: time(),
		results: []
	};
	write_job(job);

	let cmd = "ucode -L " + common.shell_quote(LIB_DIR) + " " + common.shell_quote(SELF_SCRIPT) +
		" run-job " + common.shell_quote(job_id) + " >/dev/null 2>&1 & echo $! > " + common.shell_quote(job_pid_path(job_id));
	common.capture_cmd(cmd);

	return { success: true, job_id, job };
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

function cancel_job(job_id) {
	let job = job_id ? read_job(job_id) : find_active_job();
	if (!job)
		return { success: true, message: "No active job to cancel" };
	job.cancel_requested = true;
	job.status = "cancelling";
	write_job(job);

	let pid_file = job_pid_path(job.job_id);
	let pid_raw = fs.readfile(pid_file);
	let pid = pid_raw ? int(common.trim_str(pid_raw)) : int(job.worker_pid || 0);
	let term = terminate_pid_tree(pid, { job_id: job.job_id, starttime: job.worker_starttime });
	if (term.stopped && fs.stat(pid_file) != null)
		fs.unlink(pid_file);

	let cleanup = sandbox.cleanup_all_stale();

	let latest = read_job(job.job_id) || job;
	latest.cancel_requested = true;
	latest.status = "cancelled";
	latest.current_step = "";
	latest.finished_at = time();
	write_job(latest);

	return {
		success: true,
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
			write_job(j);

			let pid_file = job_pid_path(j.job_id);
			handled_pid_files[j.job_id + ".pid"] = true;
			let pid_raw = fs.readfile(pid_file);
			let pid = pid_raw ? int(common.trim_str(pid_raw)) : int(j.worker_pid || 0);
			let term = terminate_pid_tree(pid, { job_id: j.job_id, starttime: j.worker_starttime });
			if (term.skipped_reused)
				skipped_reused_pids++;
			if (term.stopped) {
				if (fs.stat(pid_file) != null)
					fs.unlink(pid_file);
			} else {
				all_stopped = false;
			}

			let latest = read_job(j.job_id) || j;
			latest.cancel_requested = true;
			latest.status = "cancelled";
			latest.stop_reason = stop_reason;
			latest.current_step = "";
			latest.finished_at = time();
			write_job(latest);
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
			let term = terminate_pid_tree(pid, { job_id: jid });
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

function find_latest_job() {
	let entries = fs.lsdir(common.JOBS_DIR);
	if (!entries) return null;
	let latest = null;
	for (let f in entries) {
		if (!match(f, /\.json$/)) continue;
		let j = common.read_json_file(common.JOBS_DIR + "/" + f);
		if (!j) continue;
		if (!latest || int(j.updated_at || 0) > int(latest.updated_at || 0))
			latest = j;
	}
	return latest;
}

function build_overview() {
	let sbx = sandbox.get_sandbox_status();
	let active_job = find_active_job();
	let last_job = active_job || find_latest_job();
	let settings = scheduler.load_settings();
	let sched_state = scheduler.load_scheduler_state();
	let services = services_mod.load_services();
	let comparison = best_mgr.build_comparison(services);
	let counts = history.get_summary_counts();

	let top_score = 0;
	let top_strategy = null;
	for (let row in comparison) {
		if (row.best_overall && int(row.best_overall.score || 0) > top_score) {
			top_score = int(row.best_overall.score);
			top_strategy = {
				service_name: row.service_name,
				component: row.best_overall.component,
				strategy_name: row.best_overall.strategy_name,
				score: top_score
			};
		}
	}

	return {
		success: true,
		status: active_job ? "running" : (sbx.cleanup_dirty ? "cleanup_required" : "idle"),
		active_job,
		last_job,
		sandbox: sbx,
		settings,
		scheduler_state: sched_state,
		counts,
		top_strategy,
		overall_score: top_score,
		services_count: length(services),
		comparison,
		restore_points: recovery.load_restore_points()
	};
}

// Main JSON action dispatcher (called via routex-config / routex-read)
function handle_action(raw_json) {
	let req;
	try {
		req = json(raw_json || "{}");
	} catch (e) {
		return { success: false, error: "invalid_json" };
	}
	if (type(req) != "object")
		return { success: false, error: "invalid_request" };

	let action = common.as_string(req.action);

	if (action == "overview" || action == "status")
		return build_overview();

	if (action == "job_status") {
		let j = req.job_id ? read_job(req.job_id) : find_active_job();
		return { success: true, job: j };
	}

	if (action == "start_test")
		return start_job_async(req);

	if (action == "cancel_test")
		return cancel_job(req.job_id);

	if (action == "stop_all")
		return stop_all_jobs(req.reason || "api_stop");

	if (action == "cleanup")
		return { success: true, cleanup: sandbox.cleanup_all_stale() };

	if (action == "services_list")
		return { success: true, services: services_mod.load_services() };

	if (action == "catalog_list")
		return {
			success: true,
			catalog: {
				zapret: intel.ZAPRET_CANDIDATES,
				zapret2: intel.ZAPRET2_CANDIDATES
			}
		};

	if (action == "service_upsert") {
		let r = services_mod.upsert_service(req.service);
		return { success: r.ok, error: r.error, services: r.services };
	}

	if (action == "service_remove") {
		let r = services_mod.remove_service(req.service_id);
		return { success: r.ok, error: r.error, services: r.services };
	}

	if (action == "comparison")
		return { success: true, comparison: best_mgr.build_comparison(services_mod.load_services()) };

	if (action == "history_list")
		return { success: true, history: history.list_history(req) };

	if (action == "history_get")
		return { success: true, entry: history.get_entry(req.id) };

	if (action == "history_clear") {
		history.clear_history();
		return { success: true };
	}

	if (action == "settings_get")
		return { success: true, settings: scheduler.load_settings(), scheduler_state: scheduler.load_scheduler_state() };

	if (action == "settings_save") {
		let r = scheduler.save_settings(req.settings);
		return { success: r.ok, error: r.error, settings: r.settings };
	}

	if (action == "safe_apply") {
		let svc = req.service_id ? services_mod.get_service(req.service_id) : null;
		let r = recovery.safe_apply({
			component: req.component,
			strategy_id: req.strategy_id,
			strategy_opt: req.strategy_opt,
			section_name: req.section_name,
			create_per_service: req.create_per_service !== false && svc != null,
			service: svc
		});
		return { success: r.ok, result: r };
	}

	if (action == "rollback") {
		let r = recovery.rollback_to_backup(req.backup_id, req.reason || "manual_rollback");
		return { success: r.ok, result: r };
	}

	if (action == "restore_points")
		return { success: true, restore_points: recovery.load_restore_points() };

	if (action == "scheduler_tick") {
		let settings = scheduler.load_settings();
		let st = scheduler.load_scheduler_state();
		let chk = scheduler.should_run_now(settings, st);
		if (!chk.due)
			return { success: true, ran: false, reason: chk.reason };
		st.last_run_ts = time();
		st.last_run_iso = common.now_iso();
		st.last_status = "started";
		scheduler.save_scheduler_state(st);
		return start_job_async({
			mode: settings.test_mode,
			services: settings.services,
			components: settings.components
		});
	}

	return { success: false, error: "unknown_action", action };
}

// CLI Entrypoint
let cmd = ARGV[0] || "overview";
if (cmd == "action") {
	let res = handle_action(ARGV[1] || "{}");
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "run-job") {
	exit(execute_job(ARGV[1] || ""));
} else if (cmd == "stop") {
	let r = stop_all_jobs(ARGV[1] || "routex_stop");
	print(sprintf("%.2J\n", r));
	exit(r.success ? 0 : 1);
} else if (cmd == "boot-cleanup" || cmd == "cleanup") {
	let r = sandbox.cleanup_all_stale();
	print(sprintf("%.2J\n", { success: r.ok, cleanup: r }));
	exit(r.ok ? 0 : 1);
} else if (cmd == "scheduler-tick") {
	let res = handle_action('{"action":"scheduler_tick"}');
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "quick" || cmd == "full" || cmd == "smart") {
	let res = handle_action(sprintf('{"action":"start_test","mode":"%s"}', cmd));
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else {
	let res = build_overview();
	print(sprintf("%.2J\n", res));
	exit(0);
}
