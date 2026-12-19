// RouteX Service Check — History Storage & Diff Engine
// Stores last 10 runs in /var/run/routex/service-check/history.json (RAM/tmpfs, never flash).

let fs = require("fs");

const RUN_DIR = getenv("ROUTEX_SERVICE_CHECK_RUN_DIR") || "/var/run/routex/service-check";
const HISTORY_PATH = RUN_DIR + "/history.json";
const MAX_HISTORY = 10;

function ensure_dir() {
	fs.mkdir("/var/run/routex");
	fs.mkdir(RUN_DIR);
}

function load_history() {
	let raw = fs.readfile(HISTORY_PATH);
	if (!raw) return [];
	try {
		let data = json(raw);
		if (type(data) == "array") return data;
	} catch (e) {}
	return [];
}

function save_history_list(list) {
	ensure_dir();
	let tmp = HISTORY_PATH + ".tmp." + int(clock()[1]);
	let payload = sprintf("%.2J\n", list);
	let written = fs.writefile(tmp, payload);
	if (written == null || written != length(payload)) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, HISTORY_PATH)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function compact_entry(run_result) {
	let services = [];
	if (type(run_result.services) == "array") {
		for (let s in run_result.services) {
			let items = [];
			if (type(s.items) == "array") {
				for (let it in s.items) {
					push(items, {
						host: it.host,
						kind: it.kind,
						status: it.status,
						dns_ms: it.dns_ms,
						tcp_ms: it.tcp_ms,
						tls_ms: it.tls_ms,
						http_ms: it.http_ms,
						total_ms: it.total_ms,
						http_code: it.http_code,
						outbound: it.outbound,
						route_status: it.route_status,
						error_code: it.error_code
					});
				}
			}
			push(services, {
				id: s.id,
				name: s.name,
				status: s.status,
				expected_route: s.expected_route,
				route_status: s.route_status,
				outbound: s.outbound,
				avg_ms: s.avg_ms,
				items: items
			});
		}
	}
	return {
		id: run_result.id || ("run_" + time()),
		timestamp: run_result.timestamp || time(),
		date: run_result.date || "",
		mode: run_result.mode || "router",
		overall_status: run_result.overall_status || "unknown",
		summary: run_result.summary || {},
		core: run_result.core || "unknown",
		services: services
	};
}

function append_history(run_result) {
	let list = load_history();
	let entry = compact_entry(run_result);
	unshift(list, entry);
	if (length(list) > MAX_HISTORY)
		list = slice(list, 0, MAX_HISTORY);
	save_history_list(list);
	return entry;
}

function compute_diff(current, previous) {
	if (!current || !previous) return null;
	let prev_map = {};
	for (let s in (previous.services || []))
		prev_map[s.id] = s;

	let new_errors = [];
	let resolved_errors = [];
	let availability_changes = [];
	let latency_changes = [];
	let outbound_changes = [];

	for (let s in (current.services || [])) {
		let p = prev_map[s.id];
		if (!p) continue;
		if (s.status == "error" && p.status != "error")
			push(new_errors, { id: s.id, name: s.name, from: p.status, to: s.status });
		else if (s.status != "error" && p.status == "error")
			push(resolved_errors, { id: s.id, name: s.name, from: p.status, to: s.status });

		if (s.status != p.status)
			push(availability_changes, { id: s.id, name: s.name, from: p.status, to: s.status });

		if (s.avg_ms != null && p.avg_ms != null) {
			let delta = s.avg_ms - p.avg_ms;
			if (delta >= 50 || delta <= -50)
				push(latency_changes, { id: s.id, name: s.name, prev_ms: p.avg_ms, curr_ms: s.avg_ms, delta_ms: delta });
		}

		if ((s.outbound || "") != (p.outbound || ""))
			push(outbound_changes, { id: s.id, name: s.name, from: p.outbound || "unknown", to: s.outbound || "unknown" });
	}

	return {
		previous_id: previous.id,
		previous_date: previous.date,
		new_errors: new_errors,
		resolved_errors: resolved_errors,
		availability_changes: availability_changes,
		latency_changes: latency_changes,
		outbound_changes: outbound_changes
	};
}

function clear_history() {
	fs.unlink(HISTORY_PATH);
	return { ok: true };
}

return {
	RUN_DIR: RUN_DIR,
	load_history: load_history,
	append_history: append_history,
	compute_diff: compute_diff,
	clear_history: clear_history
};
