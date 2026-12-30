// Lock and worker PID helpers for RouteX update orchestration.
// Leaf module: no dependencies on other components/* modules.
let fs = require("fs");
let list_queue = require("service.list_queue");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];
	for (let arg in args)
		push(parts, shell_quote(arg));
	return join(" ", parts);
}

function runtime_pid_running(pid) {
	pid = trim(as_string(pid));
	if (!match(pid, /^[1-9][0-9]*$/))
		return false;
	let stat_raw = fs.readfile("/proc/" + pid + "/stat");
	if (stat_raw == null)
		return false;
	let end = rindex(stat_raw, ")");
	if (end >= 0) {
		let state = substr(trim(substr(stat_raw, end + 1)), 0, 1);
		if (state == "Z")
			return false;
	}
	return true;
}

function acquire_runtime_lock(lib_dir, lock_dir, wait, pid, timeout_sec) {
	let state_uc = as_string(lib_dir) + "/service/state.uc";
	let args = wait
		? [ "ucode", "-L", as_string(lib_dir), state_uc, "acquire-runtime-dir-lock-wait", as_string(lock_dir), as_string(pid), as_string(timeout_sec || "300") ]
		: [ "ucode", "-L", as_string(lib_dir), state_uc, "acquire-runtime-dir-lock", as_string(lock_dir), as_string(pid) ];
	return system(command_from_args(args) + " >/dev/null 2>&1") == 0;
}

function release_runtime_lock(lib_dir, lock_dir) {
	let state_uc = as_string(lib_dir) + "/service/state.uc";
	let args = [ "ucode", "-L", as_string(lib_dir), state_uc, "release-runtime-dir-lock", as_string(lock_dir) ];
	return system(command_from_args(args) + " >/dev/null 2>&1") == 0;
}

function create_list_queue(lock_file, pending_file) {
	return list_queue.create(as_string(lock_file), as_string(pending_file));
}

function snapshot_file_lock(path) {
	let file = fs.open(as_string(path), "ae", 384);
	if (!file)
		return null;
	if (file.lock("xn"))
		return file;
	file.close();
	return null;
}

function snapshot_unlock(file) {
	if (file) {
		file.lock("u");
		file.close();
	}
}

return {
	runtime_pid_running,
	acquire_runtime_lock,
	release_runtime_lock,
	create_list_queue,
	snapshot_file_lock,
	snapshot_unlock
};
