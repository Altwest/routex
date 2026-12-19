#!/usr/bin/ucode
// RouteX Service Check — Main Dispatcher & Async Job Manager

let fs = require("fs");
let backend = require("service_check.service_check_backend");
let probe = require("service_check.service_check_probe");
let route = require("service_check.service_check_route");
let dns_mod = require("service_check.service_check_dns");
let history = require("service_check.service_check_history");
let report = require("service_check.service_check_report");
let profiles = require("service_check.service_check_profiles");

const RUN_DIR = history.RUN_DIR;
const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const SELF_SCRIPT = LIB_DIR + "/service_check/service_check.uc";
const JOB_MAX_AGE = 1800;

function ensure_run_dir() {
	fs.mkdir("/var/run/routex");
	fs.mkdir(RUN_DIR);
}

function now_iso() {
	let r = backend.capture_cmd("date -u '+%Y-%m-%d %H:%M:%S UTC'");
	return r.code == 0 ? backend.trim_str(r.out) : ("" + time());
}

function valid_job_id(id) {
	return type(id) == "string" && match(id, /^[a-z0-9_]{4,48}$/) != null;
}

function job_json_path(id) { return RUN_DIR + "/" + id + ".json"; }
function job_pid_path(id) { return RUN_DIR + "/" + id + ".pid"; }

function write_job_state(id, state) {
	ensure_run_dir();
	let p = job_json_path(id);
	let tmp = p + ".tmp." + int(clock()[1]);
	let payload = sprintf("%.2J\n", state);
	let written = fs.writefile(tmp, payload);
	if (written == null || written != length(payload)) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, p)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function read_job_state(id) {
	if (!valid_job_id(id)) return null;
	return backend.read_json_file(job_json_path(id));
}

function is_pid_alive(pid) {
	let p = int(pid || 0);
	if (p <= 1) return false;
	let raw = fs.readfile("/proc/" + p + "/status");
	if (!raw) return false;
	for (let line in split(raw, /\r?\n/)) {
		let m = match(line, /^State:\s+([A-Za-z])/);
		if (m)
			return m[1] != "Z" && m[1] != "X";
	}
	return false;
}

function find_active_job(kind) {
	let entries = fs.lsdir(RUN_DIR);
	if (!entries) return null;
	for (let f in entries) {
		if (!match(f, /\.json$/)) continue;
		if (f == "history.json" || f == "last_dns.json") continue;
		let st = backend.read_json_file(RUN_DIR + "/" + f);
		if (!st || st.kind != kind) continue;
		if (st.status == "running" || st.status == "queued") {
			let pid_raw = fs.readfile(job_pid_path(st.job_id));
			let pid = pid_raw ? int(backend.trim_str(pid_raw)) : 0;
			if (pid > 1 && is_pid_alive(pid))
				return st;
			// Stale job
			st.status = "failed";
			st.error = "Worker process exited unexpectedly";
			write_job_state(st.job_id, st);
		}
	}
	return null;
}

function cleanup_old_jobs() {
	let entries = fs.lsdir(RUN_DIR);
	if (!entries) return { cleaned: 0 };
	let now = time();
	let cleaned = 0;
	for (let f in entries) {
		if (f == "history.json" || f == "last_dns.json") continue;
		let full = RUN_DIR + "/" + f;
		let st = fs.stat(full);
		if (st && (now - st.mtime) > JOB_MAX_AGE) {
			fs.unlink(full);
			cleaned++;
		}
	}
	return { cleaned: cleaned };
}

function aggregate_service(prof, items) {
	let ok_count = 0;
	let warn_count = 0;
	let err_count = 0;
	let total_req = 0;
	let sum_ms = 0;
	let ms_count = 0;
	let first_outbound = null;
	let route_status = "unconfirmed";

	for (let it in items) {
		if (it.outbound && !first_outbound) first_outbound = it.outbound;
		if (it.route_status == "mismatch") route_status = "mismatch";
		else if (it.route_status == "matched" && route_status != "mismatch") route_status = "matched";

		if (it.total_ms != null && it.status != "error") {
			sum_ms += it.total_ms;
			ms_count++;
		}
		if (it.optional) continue;
		total_req++;
		if (it.status == "ok") ok_count++;
		else if (it.status == "warning") warn_count++;
		else if (it.status == "error") err_count++;
	}

	let status = "ok";
	if (route_status == "mismatch") status = "error";
	else if (total_req > 0 && ok_count == 0 && warn_count == 0) status = "error";
	else if (err_count > 0 || warn_count > 0) status = "warning";

	return {
		id: prof.id,
		name: prof.name,
		category: prof.category || "custom",
		expected_route: prof.expected_route || "any",
		status: status,
		route_status: route_status,
		outbound: first_outbound,
		avg_ms: ms_count > 0 ? int(sum_ms / ms_count) : null,
		items: items
	};
}

function run_service_worker(job_id, mode, service_ids) {
	let state = read_job_state(job_id) || {
		job_id: job_id,
		kind: "service_check",
		status: "running",
		mode: mode || "router",
		started_at: time(),
		progress: 0,
		total: 0,
		current_service: "",
		services: []
	};

	let core = backend.detect_core_adapter();
	let cfg_path = backend.find_core_config_path(core);
	let clash_info = backend.get_clash_api_info(core, cfg_path);
	let clash_secret = backend.get_clash_api_secret(cfg_path);

	let prof_data = profiles.load_profiles();
	let list = prof_data.profiles || [];
	if (type(service_ids) == "array" && length(service_ids) > 0) {
		let filtered = [];
		for (let p in list) {
			if (index(service_ids, p.id) >= 0) push(filtered, p);
		}
		list = filtered;
	}

	let use_netns = (mode == "lan_client");
	if (use_netns) {
		let ns = probe.netns_setup();
		if (!ns.ok) {
			state.status = "failed";
			state.error = ns.error;
			state.finished_at = time();
			write_job_state(job_id, state);
			return;
		}
	}

	state.status = "running";
	state.total = length(list);
	state.progress = 0;
	state.services = [];
	write_job_state(job_id, state);

	let ok_svc = 0, warn_svc = 0, err_svc = 0;

	for (let i = 0; i < length(list); i++) {
		let latest = read_job_state(job_id);
		if (latest && latest.cancel_requested) {
			if (use_netns) probe.netns_teardown();
			state.status = "cancelled";
			state.finished_at = time();
			write_job_state(job_id, state);
			return;
		}

		let prof = list[i];
		state.current_service = prof.name || prof.id;
		write_job_state(job_id, state);

		let items = [];
		for (let t in (prof.targets || [])) {
			let res = probe.probe_target(t, mode);
			res.optional = (t.optional == true);
			let conns = (clash_info.status == "ok") ? route.fetch_clash_connections(clash_info.url, clash_secret) : null;
			let rt = route.verify_route(prof.expected_route || "any", res, conns, core, clash_info.status == "ok" ? clash_info.url : null, clash_secret);
			res.expected_route = rt.expected_route;
			res.actual_route = rt.actual_route;
			res.outbound = rt.outbound;
			res.route_status = rt.route_status;
			res.route_detail = rt.route_detail;
			if (rt.route_status == "mismatch") {
				res.status = "error";
				res.error_code = "route_mismatch";
				res.error_detail = rt.route_detail;
			}
			push(items, res);
		}

		let agg = aggregate_service(prof, items);
		if (agg.status == "ok") ok_svc++;
		else if (agg.status == "warning") warn_svc++;
		else err_svc++;

		push(state.services, agg);
		state.progress = i + 1;
		write_job_state(job_id, state);
	}

	if (use_netns) probe.netns_teardown();

	let overall = err_svc > 0 ? "error" : (warn_svc > 0 ? "warning" : "ok");
	state.status = "done";
	state.overall_status = overall;
	state.date = now_iso();
	state.finished_at = time();
	state.core = core.name;
	state.summary = { total: length(list), ok: ok_svc, warning: warn_svc, error: err_svc };
	write_job_state(job_id, state);

	history.append_history({
		id: job_id,
		timestamp: state.finished_at,
		date: state.date,
		mode: mode || "router",
		overall_status: overall,
		summary: state.summary,
		core: core.name,
		services: state.services
	});
}

function run_dns_worker(job_id, domain) {
	let state = read_job_state(job_id) || {
		job_id: job_id,
		kind: "dns_test",
		status: "running",
		domain: domain || "cloudflare.com",
		started_at: time(),
		progress: 0,
		total: 26,
		result: null
	};
	state.status = "running";
	write_job_state(job_id, state);

	let res = dns_mod.run_dns_matrix(domain, function(done, total, proto, item, partial) {
		let latest = read_job_state(job_id);
		if (latest && latest.cancel_requested) {
			state.status = "cancelled";
			state.finished_at = time();
			write_job_state(job_id, state);
			return true;
		}
		state.progress = done;
		state.total = total;
		state.current = item.name + " (" + item.protocol + ")";
		state.result = partial;
		write_job_state(job_id, state);
		return false;
	});

	let latest = read_job_state(job_id);
	if (latest && latest.cancel_requested) return;

	state.status = "done";
	state.result = res;
	state.finished_at = time();
	write_job_state(job_id, state);
	fs.writefile(RUN_DIR + "/last_dns.json", sprintf("%.2J\n", res));
}

function spawn_worker(kind, job_id, extra_args) {
	ensure_run_dir();
	let pid_file = job_pid_path(job_id);
	let cmd_parts = [
		"ucode", "-L", LIB_DIR, SELF_SCRIPT, kind, job_id
	];
	for (let a in extra_args) push(cmd_parts, a);
	let quoted = [ backend.shell_quote(pid_file) ];
	for (let p in cmd_parts) push(quoted, backend.shell_quote(p));
	let sh_cmd = "sh -c 'pid=\"$1\"; shift; echo $$ > \"$pid\"; exec \"$@\"' _ " + join(" ", quoted) + " >/dev/null 2>&1 &";
	system(sh_cmd);
}

function handle_custom_check(req) {
	let host = backend.trim_str(req.host || "");
	if (length(host) == 0 || length(host) > 253 || !match(host, /^[A-Za-z0-9.:-]+$/))
		return { success: false, error: "Invalid host or IP address" };
	let port = int(req.port || 443);
	if (port < 1 || port > 65535)
		return { success: false, error: "Port must be between 1 and 65535" };
	let mode = (req.mode == "lan_client") ? "lan_client" : "router";
	let kind = (req.kind == "tcp" || req.kind == "udp" || req.kind == "quic") ? req.kind : ((port == 80 || port == 443) ? "http" : "tcp");
	let expected_route = (req.expected_route == "proxy" || req.expected_route == "direct") ? req.expected_route : "any";

	let use_netns = (mode == "lan_client");
	if (use_netns) {
		let ns = probe.netns_setup();
		if (!ns.ok) return { success: false, error: ns.error };
	}

	let target = {
		kind: kind,
		host: host,
		port: port,
		url: (kind == "http" || kind == "quic") ? ((port == 80 ? "http://" : "https://") + host + (port != 80 && port != 443 ? (":" + port) : "") + "/") : null
	};
	let res = probe.probe_target(target, mode);
	if (use_netns) probe.netns_teardown();

	let core = backend.detect_core_adapter();
	let cfg_path = backend.find_core_config_path(core);
	let clash_info = backend.get_clash_api_info(core, cfg_path);
	let clash_secret = backend.get_clash_api_secret(cfg_path);
	let conns = (clash_info.status == "ok") ? route.fetch_clash_connections(clash_info.url, clash_secret) : null;
	let rt = route.verify_route(expected_route, res, conns, core, clash_info.status == "ok" ? clash_info.url : null, clash_secret);
	res.expected_route = rt.expected_route;
	res.actual_route = rt.actual_route;
	res.outbound = rt.outbound;
	res.route_status = rt.route_status;
	res.route_detail = rt.route_detail;
	res.mode = mode;

	return { success: true, result: res };
}

function handle_action(raw_json) {
	let req = {};
	if (raw_json && length(raw_json) > 0) {
		try { req = json(raw_json); } catch (e) {
			return { success: false, error: "Invalid JSON request" };
		}
	}
	if (type(req) != "object")
		return { success: false, error: "Request must be an object" };

	let action = req.action || "overview";

	if (action == "overview") {
		return { success: true, overview: backend.get_overview() };
	}
	if (action == "doctor_handoff") {
		let ov = backend.get_overview();
		let list = history.load_history();
		let latest = length(list) > 0 ? list[0] : null;
		let findings = [];

		if (ov.active_core && ov.active_core.status != "ok")
			push(findings, { code: "sc_core_stopped", severity: "error", component: "core", detail: ov.active_core.name + ": " + (ov.active_core.detail || "stopped") });
		if (ov.config_check && ov.config_check.status == "error")
			push(findings, { code: "sc_config_invalid", severity: "error", component: "config", detail: ov.config_check.detail || "invalid config" });
		if (ov.dnsmasq && ov.dnsmasq.status == "error")
			push(findings, { code: "sc_dnsmasq_down", severity: "error", component: "dns", detail: ov.dnsmasq.detail || "dnsmasq down" });
		if (ov.dns && ov.dns.status == "error")
			push(findings, { code: "sc_dns_failure", severity: "error", component: "dns", detail: ov.dns.detail || "DNS resolution failed" });
		if (ov.clash_api && ov.clash_api.status == "error")
			push(findings, { code: "sc_clash_api_unreachable", severity: "warning", component: "clash_api", detail: ov.clash_api.detail || "Clash API unreachable" });
		if (ov.tproxy && ov.tproxy.status != "ok")
			push(findings, { code: "sc_tproxy_inactive", severity: "warning", component: "tproxy", detail: ov.tproxy.detail || "TProxy inactive" });

		if (latest && type(latest.services) == "array") {
			let mismatch_svcs = [];
			let failed_svcs = [];
			let tls_svcs = [];
			for (let s in latest.services) {
				if (s.route_status == "mismatch") push(mismatch_svcs, s.name || s.id);
				if (s.status == "error") push(failed_svcs, s.name || s.id);
				for (let it in (s.items || [])) {
					if (it.error_code == "tls_handshake_failure" || it.error_code == "tls_reset")
						push(tls_svcs, s.name || s.id);
				}
			}
			if (length(mismatch_svcs) > 0)
				push(findings, { code: "sc_route_mismatch", severity: "error", component: "routing", detail: "Route mismatch: " + join(", ", mismatch_svcs) });
			if (length(tls_svcs) > 0)
				push(findings, { code: "sc_tls_dpi_or_reset", severity: "warning", component: "network", detail: "TLS handshake/reset issues on: " + join(", ", tls_svcs) });
			if (length(failed_svcs) > 0)
				push(findings, { code: "sc_service_unreachable", severity: "error", component: "services", detail: "Unreachable services: " + join(", ", failed_svcs) });
		}

		return {
			success: true,
			schema: "routex-service-check-handoff/v1",
			core: ov.active_core ? ov.active_core.name : "none",
			findings: findings
		};
	}
	if (action == "dns_chain") {
		return { success: true, chain: dns_mod.check_local_dns_chain() };
	}
	if (action == "start_check") {
		cleanup_old_jobs();
		let active = find_active_job("service_check");
		if (active)
			return { success: true, job_id: active.job_id, already_running: true, state: active };
		let mode = (req.mode == "lan_client") ? "lan_client" : "router";
		let job_id = "sc_" + time() + "_" + (time() % 997);
		let init_state = {
			job_id: job_id,
			kind: "service_check",
			status: "queued",
			mode: mode,
			started_at: time(),
			progress: 0,
			total: 0,
			services: []
		};
		write_job_state(job_id, init_state);
		let sids = type(req.service_ids) == "array" ? sprintf("%J", req.service_ids) : "";
		spawn_worker("worker", job_id, [ mode, sids ]);
		return { success: true, job_id: job_id, state: init_state };
	}
	if (action == "start_dns") {
		cleanup_old_jobs();
		let active = find_active_job("dns_test");
		if (active)
			return { success: true, job_id: active.job_id, already_running: true, state: active };
		let domain = backend.trim_str(req.domain || "cloudflare.com");
		if (!match(domain, /^[A-Za-z0-9.-]{1,253}$/))
			return { success: false, error: "Invalid domain" };
		let job_id = "dns_" + time() + "_" + (time() % 997);
		let init_state = {
			job_id: job_id,
			kind: "dns_test",
			status: "queued",
			domain: domain,
			started_at: time(),
			progress: 0,
			total: 26,
			result: null
		};
		write_job_state(job_id, init_state);
		spawn_worker("dns_worker", job_id, [ domain ]);
		return { success: true, job_id: job_id, state: init_state };
	}
	if (action == "job_status") {
		let id = req.job_id;
		if (!valid_job_id(id)) return { success: false, error: "Invalid job_id" };
		let st = read_job_state(id);
		if (!st) return { success: false, error: "Job not found" };
		if (st.status == "running" || st.status == "queued") {
			let pid_raw = fs.readfile(job_pid_path(id));
			let pid = pid_raw ? int(backend.trim_str(pid_raw)) : 0;
			let age = time() - int(st.started_at || 0);
			let within_grace = (st.status == "queued" && pid <= 1 && age >= 0 && age < 5);
			let timed_out = age > 600;
			if (timed_out || (!within_grace && (pid <= 1 || !is_pid_alive(pid)))) {
				st.status = "error";
				st.error = timed_out ? "Job timed out" : "Worker process exited unexpectedly";
				st.finished_at = time();
				write_job_state(id, st);
				fs.unlink(job_pid_path(id));
			}
		}
		return { success: true, state: st };
	}
	if (action == "cancel_job") {
		let id = req.job_id;
		if (!valid_job_id(id)) return { success: false, error: "Invalid job_id" };
		let st = read_job_state(id);
		if (!st) return { success: false, error: "Job not found" };
		st.cancel_requested = true;
		st.status = "cancelled";
		st.finished_at = time();
		write_job_state(id, st);
		let pid_raw = fs.readfile(job_pid_path(id));
		let pid = pid_raw ? int(backend.trim_str(pid_raw)) : 0;
		if (pid > 1 && is_pid_alive(pid))
			system("kill -TERM " + pid + " >/dev/null 2>&1");
		probe.netns_teardown();
		return { success: true, state: st };
	}
	if (action == "cleanup_jobs") {
		return { success: true, result: cleanup_old_jobs() };
	}
	if (action == "custom_check") {
		return handle_custom_check(req);
	}
	if (action == "history_list") {
		let list = history.load_history();
		let diff = length(list) >= 2 ? history.compute_diff(list[0], list[1]) : null;
		return { success: true, history: list, diff: diff };
	}
	if (action == "history_get") {
		let list = history.load_history();
		let id = req.id;
		for (let i = 0; i < length(list); i++) {
			if (list[i].id == id) {
				let diff = (i + 1 < length(list)) ? history.compute_diff(list[i], list[i + 1]) : null;
				return { success: true, entry: list[i], diff: diff };
			}
		}
		return { success: false, error: "History entry not found" };
	}
	if (action == "history_clear") {
		history.clear_history();
		return { success: true };
	}
	if (action == "report_export") {
		let ov = backend.get_overview();
		let list = history.load_history();
		let latest = length(list) > 0 ? list[0] : null;
		let dns_res = backend.read_json_file(RUN_DIR + "/last_dns.json");
		let rep = report.build_report(ov, latest, dns_res);
		return {
			success: true,
			report: rep,
			text: report.format_text_report(rep)
		};
	}
	if (action == "profiles_get") {
		return { success: true, data: profiles.load_profiles() };
	}
	if (action == "profiles_validate") {
		return { success: true, validation: profiles.validate_profiles(req.data) };
	}
	if (action == "profiles_save") {
		let res = profiles.save_profiles(req.data);
		return { success: res.ok == true, result: res, errors: res.errors || null };
	}
	if (action == "profiles_reset") {
		let res = profiles.reset_profiles();
		return { success: true, data: res.data };
	}

	return { success: false, error: "Unknown action: " + action };
}

// CLI Entrypoint
let mode_arg = ARGV[0] || "action";
if (mode_arg == "worker") {
	let sids = null;
	if (ARGV[3] && length(ARGV[3]) > 0) {
		try { sids = json(ARGV[3]); } catch (e) {}
	}
	run_service_worker(ARGV[1], ARGV[2] || "router", sids);
	exit(0);
}
if (mode_arg == "dns_worker") {
	run_dns_worker(ARGV[1], ARGV[2] || "cloudflare.com");
	exit(0);
}
if (mode_arg == "action") {
	let out = handle_action(ARGV[1] || "{}");
	print(sprintf("%J\n", out));
	exit(out.success ? 0 : 1);
}

print('{"success":false,"error":"invalid_invocation"}\n');
exit(1);
