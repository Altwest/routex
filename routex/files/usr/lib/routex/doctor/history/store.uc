#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");

const MAX_HISTORY_ENTRIES = 20;
const MAX_TOTAL_BYTES = 262144; // 256 KiB cap on router flash

function valid_id(id) {
	return type(id) == "string" && length(id) > 0 && length(id) <= 80 &&
		match(id, /^[A-Za-z0-9._-]+$/) != null;
}

function entry_path(id) {
	return lib.DOCTOR_HISTORY_DIR + "/" + id + ".json";
}

function scan_entries() {
	if (!lib.file_exists(lib.DOCTOR_HISTORY_DIR))
		return [];

	let entries = [];
	for (let p in fs.glob(lib.DOCTOR_HISTORY_DIR + "/run-*.json")) {
		let st = fs.stat(p);
		let doc = lib.read_json_file(p);
		if (type(doc) != "object" || !valid_id(doc.id))
			continue;
		push(entries, {
			path: p,
			size: st ? int(st.size || 0) : 0,
			id: doc.id,
			timestamp: int(doc.timestamp || 0),
			time_str: lib.as_string(doc.time_str),
			mode: lib.as_string(doc.mode || "quick"),
			overall_status: lib.as_string(doc.overall_status || "ok"),
			summary: type(doc.summary) == "object" ? doc.summary : {}
		});
	}
	sort(entries, function(a, b) {
		return b.timestamp - a.timestamp;
	});
	return entries;
}

function enforce_limits() {
	let entries = scan_entries();
	let total_bytes = 0;
	for (let e in entries)
		total_bytes += e.size;

	while (length(entries) > MAX_HISTORY_ENTRIES || (total_bytes > MAX_TOTAL_BYTES && length(entries) > 1)) {
		let victim = entries[length(entries) - 1];
		fs.unlink(victim.path);
		total_bytes -= victim.size;
		splice(entries, length(entries) - 1, 1);
	}
}

function save_run(run_data) {
	if (type(run_data) != "object")
		return { success: false, error: "invalid_run_data" };

	if (!lib.ensure_dir(lib.DOCTOR_HISTORY_DIR, 448))
		return { success: false, error: "history_dir_unavailable" };

	let stamp = clock();
	let id = valid_id(run_data.id) ? run_data.id : sprintf("run-%d-%06d", int(stamp[0]), int(stamp[1] / 1000));
	run_data.id = id;
	if (!run_data.timestamp)
		run_data.timestamp = int(stamp[0]);
	if (!run_data.time_str)
		run_data.time_str = lib.format_iso_time(run_data.timestamp);

	let dest = entry_path(id);
	if (!lib.write_json_file(dest, run_data))
		return { success: false, error: "history_write_failed" };

	enforce_limits();
	return { success: true, id };
}

function list_runs() {
	let entries = scan_entries();
	let out = [];
	for (let e in entries) {
		push(out, {
			id: e.id,
			timestamp: e.timestamp,
			time_str: e.time_str,
			mode: e.mode,
			overall_status: e.overall_status,
			summary: e.summary
		});
	}
	return out;
}

function get_run(id) {
	if (!valid_id(id))
		return null;
	return lib.read_json_file(entry_path(id));
}

function clear_history(keep_count) {
	let keep = int(keep_count || 0);
	if (keep < 0) keep = 0;
	let entries = scan_entries();
	let removed = 0;
	for (let i = keep; i < length(entries); i++) {
		if (fs.unlink(entries[i].path))
			removed++;
	}
	return { success: true, removed };
}

return {
	MAX_HISTORY_ENTRIES,
	save_run,
	list_runs,
	get_run,
	clear_history
};
