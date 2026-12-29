#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Trial History Storage & Candidate Statistics

let common = require("dpi_lab.common");

const MAX_HISTORY_ENTRIES = 200;

function load_history() {
	let data = common.read_json_file(common.HISTORY_FILE);
	if (type(data) != "array")
		return [];
	let out = [];
	for (let item in data) {
		if (type(item) == "object")
			push(out, item);
	}
	return out;
}

function save_history(entries) {
	common.ensure_lab_dirs();
	let list = [];
	if (type(entries) == "array") {
		for (let item in entries) {
			if (type(item) == "object")
				push(list, item);
		}
	}
	if (length(list) > MAX_HISTORY_ENTRIES)
		list = slice(list, 0, MAX_HISTORY_ENTRIES);
	return common.write_json_atomic(common.HISTORY_FILE, list);
}

function append_entry(entry) {
	if (type(entry) != "object")
		return { ok: false, error: "invalid_history_entry" };
	let list = load_history();
	let clean = common.scrub_object(entry);
	if (!clean.id) {
		let stamp = clock();
		clean.id = sprintf("run_%d_%04d", int(stamp[0]), int(stamp[1] / 100000));
	}
	// Prevent duplicate entry IDs
	for (let existing in list) {
		if (existing.id == clean.id)
			return { ok: true, deduplicated: true, id: clean.id };
	}
	unshift(list, clean);
	if (!save_history(list))
		return { ok: false, error: "storage_write_failed", id: clean.id };
	return { ok: true, id: clean.id };
}

function list_history(filter) {
	let list = load_history();
	let f = filter || {};
	let limit = int(f.limit || 50);
	if (limit < 1) limit = 1;
	if (limit > MAX_HISTORY_ENTRIES) limit = MAX_HISTORY_ENTRIES;

	let out = [];
	for (let item in list) {
		if (f.service_id && item.service_id != f.service_id) continue;
		if (f.component && item.component != f.component) continue;
		push(out, item);
		if (length(out) >= limit) break;
	}
	return out;
}

function get_entry(id) {
	let list = load_history();
	for (let item in list) {
		if (item.id == id)
			return item;
	}
	return null;
}

function clear_history() {
	return save_history([]);
}

// Aggregate stats per strategy_id for a given (service_id, component)
function get_candidate_stats(service_id, component) {
	let list = load_history();
	let stats = {};
	for (let item in list) {
		if (item.service_id != service_id || item.component != component)
			continue;
		if (item.indeterminate)
			continue;
		let sid = item.strategy_id;
		if (!sid) continue;
		if (!stats[sid]) {
			stats[sid] = {
				trials: 0,
				successes: 0,
				total_score: 0,
				avg_score: 0,
				last_tested: 0
			};
		}
		let st = stats[sid];
		st.trials++;
		if (item.recommended) st.successes++;
		st.total_score += int(item.score || 0);
		st.avg_score = int(st.total_score / st.trials);
		if (int(item.timestamp || 0) > st.last_tested)
			st.last_tested = int(item.timestamp || 0);
	}
	return stats;
}

function get_summary_counts() {
	let list = load_history();
	let total = length(list);
	let successful = 0;
	for (let item in list) {
		if (item.recommended)
			successful++;
	}
	return { total, successful };
}

return {
	load_history,
	append_entry,
	list_history,
	get_entry,
	clear_history,
	get_candidate_stats,
	get_summary_counts
};
