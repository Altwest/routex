// RouteX Smart DPI Lab — Overview Builder & JSON Action Dispatcher

let common = require("dpi_lab.common");
let transport = require("dpi_lab.transport");
let media_probe = require("dpi_lab.media_probe");
let nodes_mod = require("dpi_lab.nodes");
let sandbox = require("dpi_lab.sandbox");
let services_mod = require("dpi_lab.services");
let intel = require("dpi_lab.intelligence");
let best_mgr = require("dpi_lab.best_strategy");
let history = require("dpi_lab.history");
let scheduler = require("dpi_lab.scheduler");
let recovery = require("dpi_lab.recovery");
let jobs = require("dpi_lab.jobs");
let watchdog = require("dpi_lab.watchdog");
let cleanup = require("dpi_lab.cleanup");
let job_handlers = require("dpi_lab.job_handlers");
let redact = require("dpi_lab.redact");

const SCHEMA_VERSION = 1;

function with_schema(res) {
	if (type(res) != "object")
		return { schema_version: SCHEMA_VERSION, success: false, error: "invalid_response" };
	if (res.schema_version == null)
		res.schema_version = SCHEMA_VERSION;
	return res;
}

function build_overview(opts) {
	let o = type(opts) == "object" ? opts : {};
	let sbx = sandbox.get_sandbox_status();
	let active_job = watchdog.find_active_job();
	let last_job = active_job || jobs.find_latest_job();
	let cap_bundle = jobs.get_cached_capabilities(o.refresh === true);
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
		schema_version: SCHEMA_VERSION,
		success: true,
		status: active_job ? "running" : (sbx.cleanup_dirty ? "cleanup_required" : "idle"),
		active_job,
		last_job,
		sandbox: sbx,
		ipv6: cap_bundle.ipv6,
		utls: cap_bundle.utls,
		capabilities: cap_bundle.capabilities,
		capabilities_cached: cap_bundle.cached === true,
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
function handle_action_inner(raw_json) {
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
		return build_overview({ refresh: req.refresh === true });

	if (action == "job_status") {
		if (req.job_id != null && common.as_string(req.job_id) != "" && !common.valid_id(req.job_id))
			return { success: false, error: "invalid_job_id", message: "Invalid job_id format" };
		let j = req.job_id ? jobs.read_job(req.job_id) : watchdog.find_active_job();
		return { success: true, job: j };
	}

	if (action == "start_test")
		return job_handlers.start_job_async(req);

	if (action == "cancel_test")
		return cleanup.cancel_job(req.job_id);

	if (action == "transport_start") {
		let treq = {};
		for (let k in req) treq[k] = req[k];
		treq.job_kind = "transport_diagnostic";
		return job_handlers.start_job_async(treq);
	}

	if (action == "transport_status") {
		if (req.job_id != null && common.as_string(req.job_id) != "" && !common.valid_id(req.job_id))
			return { success: false, error: "invalid_job_id", message: "Invalid job_id format" };
		let active = watchdog.find_active_job();
		let j = req.job_id ? jobs.read_job(req.job_id) : ((active && active.job_kind == "transport_diagnostic") ? active : jobs.find_latest_job("transport_diagnostic"));
		if (j && j.job_kind != "transport_diagnostic")
			j = null;
		return { success: true, job: j };
	}

	if (action == "transport_result") {
		if (req.job_id) {
			let j = jobs.read_job(req.job_id);
			if (!j || j.job_kind != "transport_diagnostic")
				return { success: false, error: "transport_job_not_found" };
			return { success: true, job_id: j.job_id, status: j.status, result: j.transport_result || null };
		}
		return { success: true, result: transport.load_last_result() };
	}

	if (action == "transport_cancel")
		return cleanup.cancel_job(req.job_id);

	if (action == "media_probe_start") {
		let mreq = {};
		for (let k in req) mreq[k] = req[k];
		mreq.job_kind = "media_probe";
		return job_handlers.start_job_async(mreq);
	}

	if (action == "media_probe_status") {
		if (req.job_id != null && common.as_string(req.job_id) != "" && !common.valid_id(req.job_id))
			return { success: false, error: "invalid_job_id", message: "Invalid job_id format" };
		let active = watchdog.find_active_job();
		let j = req.job_id ? jobs.read_job(req.job_id) : ((active && active.job_kind == "media_probe") ? active : jobs.find_latest_job("media_probe"));
		if (j && j.job_kind != "media_probe")
			j = null;
		return { success: true, job: j };
	}

	if (action == "media_probe_result") {
		if (req.job_id) {
			let j = jobs.read_job(req.job_id);
			if (!j || j.job_kind != "media_probe")
				return { success: false, error: "media_probe_job_not_found" };
			return { success: true, job_id: j.job_id, status: j.status, result: j.media_probe_result || null };
		}
		return { success: true, result: media_probe.load_last_result() };
	}

	if (action == "media_probe_cancel")
		return cleanup.cancel_job(req.job_id);

	if (action == "node_discovery_start") {
		let nreq = {};
		for (let k in req) nreq[k] = req[k];
		nreq.job_kind = "node_discovery";
		return job_handlers.start_job_async(nreq);
	}

	if (action == "node_discovery_status") {
		if (req.job_id != null && common.as_string(req.job_id) != "" && !common.valid_id(req.job_id))
			return { success: false, error: "invalid_job_id", message: "Invalid job_id format" };
		let active = watchdog.find_active_job();
		let j = req.job_id ? jobs.read_job(req.job_id) : ((active && active.job_kind == "node_discovery") ? active : jobs.find_latest_job("node_discovery"));
		if (j && j.job_kind != "node_discovery")
			j = null;
		return { success: true, job: j };
	}

	if (action == "node_discovery_result") {
		if (req.job_id) {
			let j = jobs.read_job(req.job_id);
			if (!j || j.job_kind != "node_discovery")
				return { success: false, error: "node_discovery_job_not_found" };
			return { success: true, job_id: j.job_id, status: j.status, result: j.node_discovery_result || null };
		}
		return { success: true, result: nodes_mod.load_last_result() };
	}

	if (action == "node_discovery_cancel")
		return cleanup.cancel_job(req.job_id);

	if (action == "stop_all")
		return cleanup.stop_all_jobs(req.reason || "api_stop");

	if (action == "cleanup")
		return cleanup.run_cleanup();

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
		let ok = history.clear_history();
		return { success: ok, error: ok ? null : "storage_write_failed" };
	}

	if (action == "settings_get")
		return { success: true, settings: scheduler.load_settings(), scheduler_state: scheduler.load_scheduler_state() };

	if (action == "settings_save") {
		let r = scheduler.save_settings(req.settings);
		return { success: r.ok, error: r.error, settings: r.settings };
	}

	if (action == "safe_apply") {
		if (watchdog.find_active_job() != null)
			return { success: false, error: "job_already_running", message: "Cannot perform safe_apply while a DPI Lab job is active" };
		let svc = req.service_id ? services_mod.get_service(req.service_id) : null;
		let r = recovery.safe_apply({
			component: req.component,
			strategy_id: req.strategy_id,
			strategy_opt: req.strategy_opt,
			section_name: req.section_name,
			create_per_service: req.create_per_service !== false && svc != null,
			service: svc
		});
		return { success: r.ok, error: r.ok ? null : (r.error || "safe_apply_failed"), result: r };
	}

	if (action == "rollback") {
		if (watchdog.find_active_job() != null)
			return { success: false, error: "job_already_running", message: "Cannot perform rollback while a DPI Lab job is active" };
		let r = recovery.rollback_to_backup(req.backup_id, req.reason || "manual_rollback", { component: req.component });
		return { success: r.ok, error: r.ok ? null : (r.error || "rollback_failed"), result: r };
	}

	if (action == "restore_points")
		return { success: true, restore_points: recovery.load_restore_points() };

	if (action == "diagnostics_export") {
		let kind = common.as_string(req.kind) || "all";
		let payload = null;
		if (type(req.data) == "object") {
			payload = req.data;
		} else if (kind == "transport") {
			payload = transport.load_last_result();
		} else if (kind == "media_probe") {
			payload = media_probe.load_last_result();
		} else if (kind == "node_discovery") {
			payload = nodes_mod.load_last_result();
		} else if (kind == "overview") {
			payload = build_overview({ refresh: false });
		} else if (kind == "all") {
			payload = {
				overview: build_overview({ refresh: false }),
				transport: transport.load_last_result(),
				media_probe: media_probe.load_last_result(),
				node_discovery: nodes_mod.load_last_result()
			};
		}
		return redact.build_safe_export(kind, payload);
	}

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
		return job_handlers.start_job_async({
			mode: settings.test_mode,
			services: settings.services,
			components: settings.components
		});
	}

	return { success: false, error: "unknown_action", action };
}

function handle_action(raw_json) {
	return with_schema(handle_action_inner(raw_json));
}

return {
	SCHEMA_VERSION,
	with_schema,
	build_overview,
	handle_action
};
