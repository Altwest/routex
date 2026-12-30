// Subscription update queue helpers (key normalization, queue paths, pending scan).
// Uses: fs, components.update_lock.
let fs = require("fs");
let update_lock = require("components.update_lock");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function sanitize_queue_part(value) {
	let s = replace(as_string(value), /[^A-Za-z0-9_.-]/g, "_");
	return s == "" ? "all" : s;
}

function subscription_queue_key(target_section, target_source_index) {
	let sec = as_string(target_section);
	let idx = as_string(target_source_index);
	if (sec == "")
		return "all";
	if (idx == "")
		return "sec_" + sanitize_queue_part(sec);
	return "sec_" + sanitize_queue_part(sec) + "_src_" + sanitize_queue_part(idx);
}

function subscription_queue_req_path(queue_dir, key) {
	return as_string(queue_dir) + "/" + as_string(key) + ".req.json";
}

function subscription_queue_done_path(queue_dir, key) {
	return as_string(queue_dir) + "/" + as_string(key) + ".done.json";
}

function list_pending_subscription_queue_keys(queue_dir) {
	let keys_list = [];
	if (fs.stat(queue_dir) == null)
		return keys_list;
	for (let name in sort(fs.lsdir(queue_dir) || [])) {
		if (length(name) > 9 && substr(name, length(name) - 9) == ".req.json")
			push(keys_list, substr(name, 0, length(name) - 9));
	}
	return keys_list;
}

return {
	sanitize_queue_part,
	subscription_queue_key,
	subscription_queue_req_path,
	subscription_queue_done_path,
	list_pending_subscription_queue_keys,
	runtime_pid_running: update_lock.runtime_pid_running
};
