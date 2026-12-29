// RouteX Smart DPI Lab — Job Launch & Execution Handlers (strategy_test, transport, media_probe, node_discovery)

let fs = require("fs");
let common = require("dpi_lab.common");
let utls = require("dpi_lab.utls");
let transport = require("dpi_lab.transport");
let media_probe = require("dpi_lab.media_probe");
let nodes_mod = require("dpi_lab.nodes");
let sandbox = require("dpi_lab.sandbox");
let services_mod = require("dpi_lab.services");
let measurement = require("dpi_lab.measurement");
let intel = require("dpi_lab.intelligence");
let best_mgr = require("dpi_lab.best_strategy");
let history = require("dpi_lab.history");
let scheduler = require("dpi_lab.scheduler");
let recovery = require("dpi_lab.recovery");
let jobs = require("dpi_lab.jobs");
let watchdog = require("dpi_lab.watchdog");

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

	// Create and run isolated sandbox session (separate IPv4 and IPv6 targets)
	let sbx = sandbox.create_session({
		component,
		service: service.id,
		strategy_id: candidate.id,
		strategy_opt: candidate.opt,
		target_ips: resolved.ipv4_ips,
		target_ipv6_ips: resolved.ipv6_ips,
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
		meas = measurement.measure_service(service, {
			repeats: settings.repeats || 3,
			ipv6_capability: resolved.ipv6_capability,
			sandbox_ipv6_active: session.ipv6_active === true,
			target_ipv6_ips: resolved.ipv6_ips
		});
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
		family: meas.family || "ipv4",
		families: meas.families,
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

// Execute a read-only transport diagnostic job (never modifies UCI or restarts live services)
function execute_transport_job(job) {
	let settings = scheduler.load_settings();
	let guard = common.check_resource_guard(settings);
	if (!guard.ok) {
		job.status = "stopped_resource_limit";
		job.error = guard.message;
		job.resource_guard_reason = guard.reason;
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		return 0;
	}

	let opts = type(job.transport_opts) == "object" ? job.transport_opts : {};
	job.total_steps = 4;
	job.completed_steps = 0;
	job.current_step = "transport:" + common.as_string(opts.domain);
	jobs.write_job(job);

	let fresh = jobs.read_job(job.job_id);
	if (fresh && fresh.cancel_requested) {
		job.status = "cancelled";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		sandbox.cleanup_all_stale();
		return 0;
	}

	let res = transport.run_diagnostic({
		domain: opts.domain,
		ip: opts.ip,
		component: opts.component,
		strategy_id: opts.strategy_id,
		strategy_opt: opts.strategy_opt,
		utls_profile: opts.utls_profile,
		volume_url: opts.volume_url,
		force_volume_probe: opts.force_volume_probe === true,
		settings,
		on_progress: function(step_name, done, total) {
			job.current_step = step_name;
			job.completed_steps = int(done || 0);
			job.total_steps = int(total || 4);
			jobs.write_job(job);
		}
	});

	let post_fresh = jobs.read_job(job.job_id);
	if (post_fresh && post_fresh.cancel_requested) {
		job.cancel_requested = true;
		job.status = "cancelled";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		sandbox.cleanup_all_stale();
		return 0;
	}

	res.job_id = job.job_id;
	job.completed_steps = job.total_steps;
	job.transport_result = res;
	job.status = res.success ? "completed" : "failed";
	if (!res.success)
		job.error = res.message || res.error || "transport_diagnostic_failed";
	job.current_step = "";
	job.finished_at = time();
	jobs.write_job(job, { preserve_heartbeat: true });
	sandbox.cleanup_diagnostic_temp_files();

	if (res.success)
		transport.save_last_result(res);
	return 0;
}

// Execute a read-only media probe job (never modifies UCI or restarts live services)
function execute_media_probe_job(job) {
	let settings = scheduler.load_settings();
	let guard = common.check_resource_guard(settings);
	if (!guard.ok) {
		job.status = "stopped_resource_limit";
		job.error = guard.message;
		job.resource_guard_reason = guard.reason;
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		return 0;
	}

	let opts = type(job.media_opts) == "object" ? job.media_opts : {};
	job.total_steps = 3;
	job.completed_steps = 0;
	job.current_step = "media_probe";
	jobs.write_job(job);

	let fresh = jobs.read_job(job.job_id);
	if (fresh && fresh.cancel_requested) {
		job.status = "cancelled";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		sandbox.cleanup_all_stale();
		return 0;
	}

	let res = media_probe.run_media_probe({
		url: opts.url,
		bytes: opts.bytes,
		family: opts.family,
		component: opts.component,
		strategy_id: opts.strategy_id,
		strategy_opt: opts.strategy_opt,
		utls_profile: opts.utls_profile,
		timeout_sec: opts.timeout_sec,
		settings,
		on_progress: function(step_name, done, total) {
			job.current_step = step_name;
			job.completed_steps = int(done || 0);
			job.total_steps = int(total || 3);
			jobs.write_job(job);
		}
	});

	let post_fresh = jobs.read_job(job.job_id);
	if (post_fresh && post_fresh.cancel_requested) {
		job.cancel_requested = true;
		job.status = "cancelled";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		sandbox.cleanup_all_stale();
		return 0;
	}

	res.job_id = job.job_id;
	job.completed_steps = job.total_steps;
	job.media_probe_result = res;
	job.status = res.success ? "completed" : "failed";
	if (!res.success)
		job.error = res.message || res.error || "media_probe_failed";
	job.current_step = "";
	job.finished_at = time();
	jobs.write_job(job, { preserve_heartbeat: true });
	sandbox.cleanup_diagnostic_temp_files();

	if (res.success)
		media_probe.save_last_result(res);
	return 0;
}

// Execute a read-only node discovery job (never modifies DNS/UCI)
function execute_node_discovery_job(job) {
	let settings = scheduler.load_settings();
	let guard = common.check_resource_guard(settings);
	if (!guard.ok) {
		job.status = "stopped_resource_limit";
		job.error = guard.message;
		job.resource_guard_reason = guard.reason;
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		return 0;
	}

	let opts = type(job.node_opts) == "object" ? job.node_opts : {};
	job.total_steps = 3;
	job.completed_steps = 0;
	job.current_step = "node_discovery";
	jobs.write_job(job);

	let fresh = jobs.read_job(job.job_id);
	if (fresh && fresh.cancel_requested) {
		job.status = "cancelled";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		return 0;
	}

	let res = nodes_mod.discover_nodes({
		manual_nodes: opts.manual_nodes,
		import_text: opts.import_text,
		use_dns: opts.use_dns !== false,
		use_conntrack: opts.use_conntrack,
		check_tcp443: opts.check_tcp443,
		max_nodes: opts.max_nodes,
		on_progress: function(step_name, done, total) {
			job.current_step = step_name;
			job.completed_steps = int(done || 0);
			job.total_steps = int(total || 3);
			jobs.write_job(job);
		}
	});

	let post_fresh = jobs.read_job(job.job_id);
	if (post_fresh && post_fresh.cancel_requested) {
		job.cancel_requested = true;
		job.status = "cancelled";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		return 0;
	}

	res.job_id = job.job_id;
	job.completed_steps = job.total_steps;
	job.node_discovery_result = res;
	job.status = res.success ? "completed" : "failed";
	job.current_step = "";
	job.finished_at = time();
	jobs.write_job(job, { preserve_heartbeat: true });

	if (res.success)
		nodes_mod.save_last_result(res);
	return 0;
}

// Execute a strategy_test batch job
function execute_strategy_job(job) {
	let job_id = job.job_id;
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
	jobs.write_job(job);

	for (let step in plan) {
		// Check if cancelled
		let fresh = jobs.read_job(job_id);
		if (fresh && fresh.cancel_requested) {
			job.status = "cancelled";
			job.finished_at = time();
			jobs.write_job(job);
			sandbox.cleanup_all_stale();
			return 0;
		}

		// Reload settings before each trial so dynamic limit changes take effect immediately
		settings = scheduler.load_settings();
		let guard = common.check_resource_guard(settings);
		if (!guard.ok) {
			job.status = "stopped_resource_limit";
			job.error = guard.message;
			job.resource_guard_reason = guard.reason;
			job.current_step = "";
			job.finished_at = time();
			jobs.write_job(job, { preserve_heartbeat: true });
			sandbox.cleanup_all_stale();
			let pf = jobs.job_pid_path(job_id);
			if (fs.stat(pf) != null) fs.unlink(pf);
			jobs.prune_completed_jobs(20);
			return 0;
		}

		job.current_step = sprintf("%s / %s / %s", step.service.name, step.component, step.candidate.name);
		jobs.write_job(job);

		let r = run_single_trial(step.service, step.component, step.candidate, settings);
		let post_fresh = jobs.read_job(job_id);
		if (post_fresh && post_fresh.cancel_requested) {
			job.cancel_requested = true;
			job.status = "cancelled";
			job.current_step = "";
			job.finished_at = time();
			jobs.write_job(job);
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
		jobs.write_job(job);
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

	jobs.write_job(job);
	let pf = jobs.job_pid_path(job_id);
	if (fs.stat(pf) != null) fs.unlink(pf);
	jobs.prune_completed_jobs(20);
	return 0;
}

// Execute a lab batch job (called by background worker)
function execute_job(job_id) {
	let job = jobs.read_job(job_id);
	if (!job) return 1;

	job.status = "running";
	job.worker_pid = common.current_pid();
	job.worker_starttime = common.get_pid_starttime(job.worker_pid);
	job.started_at = time();
	jobs.write_job(job);

	let rc = 0;
	if (job.job_kind == "transport_diagnostic") {
		rc = execute_transport_job(job);
		let pf = jobs.job_pid_path(job_id);
		if (fs.stat(pf) != null) fs.unlink(pf);
		jobs.prune_completed_jobs(20);
		return rc;
	}
	if (job.job_kind == "media_probe") {
		rc = execute_media_probe_job(job);
		let pf = jobs.job_pid_path(job_id);
		if (fs.stat(pf) != null) fs.unlink(pf);
		jobs.prune_completed_jobs(20);
		return rc;
	}
	if (job.job_kind == "node_discovery") {
		rc = execute_node_discovery_job(job);
		let pf = jobs.job_pid_path(job_id);
		if (fs.stat(pf) != null) fs.unlink(pf);
		jobs.prune_completed_jobs(20);
		return rc;
	}

	return execute_strategy_job(job);
}

// Launch an async background lab job (protected by atomic mkdir lock against TOCTOU races)
function start_job_async_locked(req) {
	let active = watchdog.find_active_job();
	if (active) {
		return {
			success: false,
			error: "job_already_running",
			message: "A Smart DPI Lab job (" + active.job_id + ") is already running.",
			job: active
		};
	}

	let job_kind = common.as_string(req.job_kind) || jobs.DEFAULT_JOB_KIND;
	if (index(jobs.SUPPORTED_JOB_KINDS, job_kind) < 0) {
		return {
			success: false,
			error: "invalid_job_kind",
			message: "Unsupported job_kind: " + job_kind
		};
	}
	let transport_opts = null;
	let media_opts = null;
	let node_opts = null;

	if (job_kind == "transport_diagnostic") {
		let dom = lc(common.trim_str(req.domain));
		if (!transport.is_valid_domain(dom)) {
			return {
				success: false,
				error: "invalid_domain",
				message: "Invalid or disallowed target domain: " + common.as_string(req.domain)
			};
		}
		if (req.ip != null && common.trim_str(req.ip) != "" && !transport.is_public_routable_ip(req.ip)) {
			return {
				success: false,
				error: "ssrf_blocked_ip",
				message: "Target IP is private, loopback, link-local, or fake-IP"
			};
		}
		if (req.utls_profile != null && req.utls_profile != "") {
			let uv = utls.validate_profile(req.utls_profile);
			if (!uv.ok)
				return { success: false, error: uv.error, message: uv.message };
		}
		if (req.strategy_opt != null && common.trim_str(req.strategy_opt) != "") {
			let sv = sandbox.validate_strategy_opt_input(req.strategy_opt);
			if (!sv.ok)
				return { success: false, error: sv.error, message: sv.message };
		}
		if (req.volume_url != null && common.trim_str(req.volume_url) != "") {
			let vv = transport.validate_volume_url(req.volume_url);
			if (!vv.ok)
				return { success: false, error: vv.error, message: vv.message };
		}
		transport_opts = {
			domain: dom,
			ip: req.ip ? common.trim_str(req.ip) : null,
			component: req.component ? common.as_string(req.component) : null,
			strategy_id: req.strategy_id ? common.as_string(req.strategy_id) : null,
			strategy_opt: req.strategy_opt ? common.as_string(req.strategy_opt) : null,
			utls_profile: req.utls_profile ? common.as_string(req.utls_profile) : null,
			volume_url: req.volume_url ? common.trim_str(req.volume_url) : null,
			force_volume_probe: req.force_volume_probe === true
		};
	} else if (job_kind == "media_probe") {
		let mv = media_probe.validate_media_url(req.url);
		if (!mv.ok)
			return { success: false, error: mv.error, message: mv.message };
		if (req.utls_profile != null && req.utls_profile != "") {
			let uv = utls.validate_profile(req.utls_profile);
			if (!uv.ok)
				return { success: false, error: uv.error, message: uv.message };
		}
		if (req.strategy_opt != null && common.trim_str(req.strategy_opt) != "") {
			let sv = sandbox.validate_strategy_opt_input(req.strategy_opt);
			if (!sv.ok)
				return { success: false, error: sv.error, message: sv.message };
		}
		media_opts = {
			url: mv.url,
			bytes: req.bytes ? int(req.bytes) : 262144,
			family: req.family == "ipv6" ? "ipv6" : "ipv4",
			component: req.component ? common.as_string(req.component) : "zapret2",
			strategy_id: req.strategy_id ? common.as_string(req.strategy_id) : null,
			strategy_opt: req.strategy_opt ? common.as_string(req.strategy_opt) : "",
			utls_profile: req.utls_profile ? common.as_string(req.utls_profile) : null,
			timeout_sec: req.timeout_sec ? int(req.timeout_sec) : 20
		};
	} else if (job_kind == "node_discovery") {
		node_opts = {
			manual_nodes: type(req.manual_nodes) == "array" ? req.manual_nodes : [],
			import_text: type(req.import_text) == "string" ? req.import_text : "",
			use_dns: req.use_dns !== false,
			use_conntrack: req.use_conntrack !== false,
			check_tcp443: req.check_tcp443 !== false,
			max_nodes: req.max_nodes ? int(req.max_nodes) : 12
		};
	}

	jobs.invalidate_capabilities_cache();

	let stamp = clock();
	let now = time();
	let job_id = sprintf("lab_%d_%04d", int(stamp[0]), int(stamp[1] / 100000));
	let job = {
		job_id,
		job_kind,
		mode: job_kind == "strategy_test" ? (req.mode || "quick") : job_kind,
		services: type(req.services) == "array" ? req.services : [],
		components: type(req.components) == "array" ? req.components : [ "zapret", "zapret2" ],
		transport_opts,
		media_opts,
		node_opts,
		status: "queued",
		cancel_requested: false,
		watchdog_timeout_sec: watchdog.get_watchdog_timeout_sec(),
		watchdog_triggered: false,
		total_steps: 0,
		completed_steps: 0,
		current_step: "",
		created_at: now,
		updated_at: now,
		heartbeat_at: now,
		results: []
	};
	if (!jobs.write_job(job)) {
		return {
			success: false,
			error: "storage_write_failed",
			message: "Failed to persist job state (filesystem full or read-only)."
		};
	}

	let pid_file = jobs.job_pid_path(job_id);
	let cmd = "ucode -L " + common.shell_quote(jobs.LIB_DIR) + " " + common.shell_quote(jobs.SELF_SCRIPT) +
		" run-job " + common.shell_quote(job_id) + " </dev/null >/dev/null 2>&1 & echo $! > " + common.shell_quote(pid_file);
	let launch = common.capture_cmd(cmd);
	if (launch.code != 0) {
		if (fs.stat(pid_file) != null) fs.unlink(pid_file);
		job.status = "failed";
		job.error = "Failed to spawn background worker";
		job.current_step = "";
		job.finished_at = time();
		jobs.write_job(job, { preserve_heartbeat: true });
		return {
			success: false,
			error: "worker_spawn_failed",
			message: "Failed to launch DPI Lab background worker."
		};
	}

	let pid_raw = fs.readfile(pid_file);
	let wpid = pid_raw ? int(common.trim_str(pid_raw)) : 0;
	if (wpid > 1) {
		let cur = jobs.read_job(job_id);
		if (cur && cur.status == "queued") {
			cur.worker_pid = wpid;
			let wst = common.get_pid_starttime(wpid);
			if (wst)
				cur.worker_starttime = wst;
			jobs.write_job(cur, { preserve_heartbeat: true });
			job = cur;
		}
	}

	return { success: true, job_id, job };
}

function start_job_async(req) {
	if (!jobs.acquire_job_start_lock()) {
		return {
			success: false,
			error: "job_start_in_progress",
			message: "Another DPI Lab job start is currently in progress. Please retry shortly."
		};
	}
	let result;
	try {
		result = start_job_async_locked(req);
	} catch (e) {
		jobs.release_job_start_lock();
		return {
			success: false,
			error: "job_start_exception",
			message: "Unexpected error starting DPI Lab job: " + common.as_string(e)
		};
	}
	jobs.release_job_start_lock();
	return result;
}

return {
	execute_job,
	start_job_async
};
