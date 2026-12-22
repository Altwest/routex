#!/usr/bin/env ucode

let fs = require("fs");
let constants = require("core.constants");
let uci_core = require("core.uci");

const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const BIN_PATH = getenv("ROUTEX_BIN") || constants.ROUTEX_BIN || "/usr/bin/routex";
const SERVICE_INIT = getenv("ROUTEX_SERVICE_INIT") || constants.ROUTEX_SERVICE_INIT || "/etc/init.d/routex";
const ROUTEX_VERSION = getenv("ROUTEX_VERSION") || constants.ROUTEX_VERSION || "";
const ROUTEX_RELEASE_REPO = getenv("ROUTEX_RELEASE_REPO") || constants.ROUTEX_RELEASE_REPO || "Altwest/routex";
const ROUTEX_API_URL = getenv("ROUTEX_API_URL") || "https://api.github.com";
const ROUTEX_DOWNLOAD_URL = getenv("ROUTEX_DOWNLOAD_URL") || "https://github.com";
const RUNTIME_STATE_DIR = getenv("ROUTEX_RUNTIME_STATE_DIR") || "/var/run/routex";
const SYSTEM_INFO_CACHE_FILE = getenv("ROUTEX_SYSTEM_INFO_CACHE_FILE") || RUNTIME_STATE_DIR + "/system-info.json";
const COMPONENT_LOCK_DIR = getenv("UPDATES_LOCK_DIR") || RUNTIME_STATE_DIR + "/component-action.lock";
const TMP_STALE_TTL_MINUTES = getenv("UPDATES_TMP_STALE_TTL_MINUTES") || "30";
const TMP_FILE_STALE_TTL_MINUTES = getenv("UPDATES_TMP_FILE_STALE_TTL_MINUTES") || "10";
const TMP_DOWNLOAD_RESERVE_BYTES = int(getenv("UPDATES_TMP_DOWNLOAD_RESERVE_BYTES") || "33554432");
const SB_MANAGED_SERVICE_MARKER = getenv("SB_MANAGED_SERVICE_MARKER") || constants.SB_MANAGED_SERVICE_MARKER || "RouteX managed sing-box service for binary variants";

let tmp_dir = "";
let lock_held = false;
let routex_was_running = false;
let routex_stopped_for_sing_box_change = false;
let install_failure_detail = "";
let rollback_package = null;
let rollback_package_files = [];
let rollback_packages = [];
let rollback_apk_world = null;
let retain_rollback_files = false;
let ram_extended_update = false;
let isolated_extended_apk_update = false;
let selected_request = null, selected_core = null, selected_hooks = null;
let selected_error = "", selected_original_config = null, selected_result = {};
let selected_release = null;
let github_error = null;
let core_selection = null;
const CONFIG_FILE = getenv("ROUTEX_CONFIG_FILE") || "/etc/config/routex";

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

function command_env(assignments) {
	let parts = [];
	for (let name, value in assignments)
		push(parts, name + "=" + shell_quote(value));
	return join(" ", parts);
}

function command_status(command) {
	let status = int(system(command));
	return status > 255 ? int(status / 256) : status;
}

function command_success(command) {
	return command_status("(" + command + ") >/dev/null 2>&1") == 0;
}

function command_success_from_args(args) {
	return command_success(command_from_args(args));
}

function command_output(command) {
	let pipe = fs.popen(command, "r");
	if (!pipe)
		return "";

	let data = pipe.read("all");
	let status = pipe.close();
	if (status != 0 || data == null)
		return "";
	return as_string(data);
}

function command_output_from_args(args) {
	return command_output(command_from_args(args));
}

function capture_command_from_args(args) {
	let pipe = fs.popen(command_from_args(args) + " 2>&1", "r");
	if (!pipe)
		return { code: 1, output: "" };
	let data = pipe.read("all");
	let status = pipe.close();
	let code = int(status);
	if (code > 255)
		code = int(code / 256);
	return { code: code, output: data == null ? "" : as_string(data) };
}

function command_capture(command) {
	let pipe = fs.popen(as_string(command), "r");
	if (!pipe)
		return { status: 1, output: "" };
	let data = pipe.read("all");
	let status = pipe.close();
	let code = int(status);
	if (code > 255)
		code = int(code / 256);
	return { status: code, output: data == null ? "" : as_string(data) };
}

function command_exists(name) {
	return command_success_from_args([ "command", "-v", name ]);
}

function write_json(value) {
	print(sprintf("%J", value), "\n");
}

function write_file(path, value) {
	return fs.writefile(as_string(path), as_string(value)) != null;
}

function read_file(path) {
	let data = fs.readfile(as_string(path));
	return data == null ? "" : as_string(data);
}

function remove_file(path) {
	try {
		fs.unlink(as_string(path));
	}
	catch (e) {
	}
}

function ensure_dir(path) {
	return command_success_from_args([ "mkdir", "-p", as_string(path) ]);
}

function file_exists(path) {
	return fs.stat(as_string(path)) != null;
}

function file_nonempty(path) {
	let stat = fs.stat(as_string(path));
	return stat != null && int(stat.size || 0) > 0;
}

function filesystem_available_bytes(path) {
	let output = command_output_from_args([ "df", "-P", "-k", as_string(path) ]);
	let last = "";
	for (let line in split(as_string(output), "\n")) {
		line = trim(as_string(line));
		if (line != "")
			last = line;
	}

	if (last == "")
		return -1;

	let fields = split(last, /[ \t]+/);
	if (length(fields) < 4 || match(as_string(fields[3]), /^[0-9]+$/) == null)
		return -1;
	return int(fields[3], 10) * 1024;
}

function mem_available_bytes() {
	for (let line in split(read_file("/proc/meminfo"), "\n")) {
		let matched = match(as_string(line), /^MemAvailable:[ \t]+([0-9]+)[ \t]+kB/);
		if (matched != null)
			return int(matched[1], 10) * 1024;
	}
	return -1;
}

// Minimum free-space guard, not an estimate of expanded packages or dependencies.
// Never credit bytes from removing the previous variant: rollback must retain it.
function install_storage_required_bytes(component, staged_bytes, action) {
	let minimum = 8388608;
	if (component == "sing_box") {
		if (action == "install_tachyon_core")
			minimum = 12582912;
		else if (action != "install_tiny")
			minimum = 33554432;
	}
	let staged = int(staged_bytes || 0) + 4194304;
	return staged > minimum ? staged : minimum;
}

function install_storage_error(path, available, required) {
	if (available < 0)
		return "Cannot determine free disk space on " + path + "; installation stopped before proceeding";
	if (available >= required)
		return "";
	return "Insufficient free disk space on " + path + ": " + int(available / 1048576) +
		" MiB available; at least " + int((required + 1048575) / 1048576) +
		" MiB required as a safety minimum. Free disk space and retry; installation stopped before proceeding";
}

function staged_install_bytes(binary, library) {
	let binary_stat = fs.stat(binary);
	let library_stat = library != "" ? fs.stat(library) : null;
	return int(binary_stat != null ? binary_stat.size : 0) +
		int(library_stat != null ? library_stat.size : 0);
}

// Return fixed, bounded diagnostics only; command output can contain credentials.
function package_install_error_detail(output) {
	output = as_string(output);
	if (match(output, /[Nn]o space left on device|ENOSPC|[Nn]ot enough space|[Ii]nsufficient space/) != null)
		return "No space left on device (ENOSPC). Free space on the installation filesystem and retry";
	if (match(output, /unable to select packages|unresolved dependencies|unsatisfiable|breaks: world|[Cc]annot satisfy|[Cc]onflicts with|[Cc]onflicting dependencies/) != null)
		return "Package dependencies or the package manager world state could not be resolved; check the package manager log";
	return "";
}

function package_failure_message(message) {
	return install_failure_detail == "" ? message : message + ": " + install_failure_detail;
}

function tmp_download_capacity_ok(asset_size, filesystem_available, memory_available, reserve_bytes) {
	asset_size = int(asset_size || 0);
	filesystem_available = int(filesystem_available);
	memory_available = int(memory_available);
	reserve_bytes = int(reserve_bytes || 0);

	if (asset_size <= 0)
		return true;
	if (reserve_bytes < 0)
		reserve_bytes = 0;

	let required = asset_size + reserve_bytes;
	if (filesystem_available >= 0 && filesystem_available < required)
		return false;
	if (memory_available >= 0 && memory_available < required)
		return false;
	return true;
}

function bytes_to_mib_ceil(value) {
	value = int(value || 0);
	return value <= 0 ? 0 : int((value + 1048575) / 1048576);
}

function log_message(message, level) {
	level = as_string(level || "info");
	command_success_from_args([ "logger", "-t", "routex", "[" + level + "] " + as_string(message) ]);
}

function updates_log(message, level) {
	log_message("Updates: " + as_string(message), level || "info");
}

function ensure_tmp_download_capacity(asset_size, label) {
	asset_size = int(asset_size || 0);
	if (asset_size <= 0) {
		updates_log("Release asset size is unavailable for " + as_string(label) + "; skipping tmpfs capacity preflight", "warn");
		return true;
	}

	let target = tmp_dir != "" ? tmp_dir : "/tmp";
	let filesystem_available = filesystem_available_bytes(target);
	let memory_available = mem_available_bytes();
	let reserve = TMP_DOWNLOAD_RESERVE_BYTES > 0 ? TMP_DOWNLOAD_RESERVE_BYTES : 0;

	if (tmp_download_capacity_ok(asset_size, filesystem_available, memory_available, reserve))
		return true;

	let required = asset_size + reserve;
	let fs_text = filesystem_available >= 0 ? as_string(bytes_to_mib_ceil(filesystem_available)) + " MiB" : "unknown";
	let mem_text = memory_available >= 0 ? as_string(bytes_to_mib_ceil(memory_available)) + " MiB" : "unknown";
	updates_log(
		"Insufficient memory-backed /tmp capacity for " + as_string(label) +
		": need at least " + bytes_to_mib_ceil(required) + " MiB (" +
		bytes_to_mib_ceil(asset_size) + " MiB asset + " +
		bytes_to_mib_ceil(reserve) + " MiB reserve), /tmp available " +
		fs_text + ", MemAvailable " + mem_text,
		"error"
	);
	return false;
}

function path_basename(path) {
	let parts = split(as_string(path), "/");
	return length(parts) > 0 ? as_string(parts[length(parts) - 1]) : "";
}

function now_seconds() {
	return int(clock()[0]);
}

function owner_pid() {
	let pid = trim(command_output_from_args([ "sh", "-c", "echo $PPID" ]));
	return match(pid, /^[0-9]+$/) != null ? pid : "0";
}

const LOCK_GRACE_SECONDS = 5;

function pid_state(pid) {
	pid = as_string(pid);
	if (match(pid, /^[1-9][0-9]*$/) == null)
		return null;
	let raw = fs.readfile("/proc/" + pid + "/status");
	if (!raw)
		return null;
	for (let line in split(raw, /\r?\n/)) {
		let m = match(line, /^State:\s+([A-Za-z])/);
		if (m)
			return m[1];
	}
	return null;
}

function pid_starttime(pid) {
	pid = as_string(pid);
	if (match(pid, /^[1-9][0-9]*$/) == null)
		return "";
	let raw = fs.readfile("/proc/" + pid + "/stat");
	if (!raw)
		return "";
	let rp = rindex(raw, ")");
	if (rp < 0)
		return "";
	let fields = split(substr(raw, rp + 2), " ");
	return (length(fields) > 19 && match(fields[19], /^[0-9]+$/)) ? fields[19] : "";
}

function pid_running(pid) {
	pid = as_string(pid);
	if (match(pid, /^[1-9][0-9]*$/) == null)
		return false;
	let st = pid_state(pid);
	if (st != null)
		return st != "Z" && st != "X";
	return command_success_from_args([ "kill", "-0", pid ]);
}

function pid_incarnation_running(pid, expected_ticks) {
	if (!pid_running(pid))
		return false;
	expected_ticks = trim(as_string(expected_ticks));
	if (expected_ticks != "" && match(expected_ticks, /^[0-9]+$/)) {
		let actual = pid_starttime(pid);
		return actual != "" && actual == expected_ticks;
	}
	return true;
}

function open_dir_lock_guard(lock_dir) {
	let guard_path = lock_dir + ".guard";
	let info = fs.lstat(guard_path);
	if (info && info.type != "file")
		return null;
	let f = fs.open(guard_path, "ae", 384);
	if (!f)
		return null;
	if (f.lock("x"))
		return f;
	f.close();
	return null;
}

function safe_remove_dir_lock(lock_dir, marker_name) {
	let info = fs.lstat(lock_dir);
	if (!info)
		return true;
	if (info.type != "directory")
		return false;
	for (let entry in (fs.lsdir(lock_dir) || [])) {
		if (entry != marker_name && entry != "ticks")
			return false;
		let epath = lock_dir + "/" + entry;
		let einfo = fs.lstat(epath);
		if (!einfo || einfo.type != "file")
			return false;
	}
	fs.unlink(lock_dir + "/" + marker_name);
	fs.unlink(lock_dir + "/ticks");
	return fs.rmdir(lock_dir) != false;
}

function module_command(args) {
	let command_args = [ "ucode", "-L", LIB_DIR ];
	for (let arg in args)
		push(command_args, arg);
	return command_from_args(command_args);
}

function module_output(args) {
	return command_output(module_command(args));
}

function module_success(args) {
	return command_success(module_command(args));
}

function helper_output(mode, args) {
	let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
	for (let arg in (type(args) == "array" ? args : []))
		push(command_args, arg);
	return module_output(command_args);
}

function helper_success(mode, args) {
	let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
	for (let arg in (type(args) == "array" ? args : []))
		push(command_args, arg);
	return module_success(command_args);
}

function cleanup_stale_tmp_files() {
	command_success_from_args([ "find", "/tmp", "-maxdepth", "1", "-type", "d", "-name", "routex-updates.*", "-mmin", "+" + as_string(TMP_STALE_TTL_MINUTES), "-exec", "test", "!", "-e", "{}/.keep-rollback", ";", "-exec", "rm", "-rf", "{}", "+" ]);
	command_success_from_args([ "find", "/tmp", "-maxdepth", "1", "-type", "f", "(", "-name", "routex-updates-command.*", "-o", "-name", "routex-updates-http.*", ")", "-mmin", "+" + as_string(TMP_FILE_STALE_TTL_MINUTES), "-exec", "rm", "-f", "{}", "+" ]);
}

function init_tmp_dir() {
	if (tmp_dir != "")
		return true;

	cleanup_stale_tmp_files();
	tmp_dir = trim(command_output_from_args([ "mktemp", "-d", "/tmp/routex-updates.XXXXXX" ]));
	if (tmp_dir == "") {
		tmp_dir = "/tmp/routex-updates." + owner_pid();
		if (!ensure_dir(tmp_dir)) {
			tmp_dir = "";
			return false;
		}
	}
	return true;
}

function make_tmp_file(prefix) {
	init_tmp_dir();
	let base = tmp_dir != "" ? tmp_dir + "/" + as_string(prefix) + ".XXXXXX" : "/tmp/routex-updates-" + as_string(prefix) + ".XXXXXX";
	let path = trim(command_output_from_args([ "mktemp", base ]));
	if (path == "") {
		path = (tmp_dir != "" ? tmp_dir : "/tmp") + "/" + as_string(prefix) + "." + owner_pid() + "." + now_seconds();
		if (!write_file(path, ""))
			return "";
	}
	return path;
}

function helper_output_input(input, mode, args) {
	let input_path = make_tmp_file("helper-input");
	if (input_path == "")
		return "";
	write_file(input_path, as_string(input));

	let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
	for (let arg in (type(args) == "array" ? args : []))
		push(command_args, arg);
	let output = command_output(command_from_args([ "cat", input_path ]) + " | " + module_command(command_args));
	remove_file(input_path);
	return output;
}

function helper_success_input(input, mode, args) {
	let input_path = make_tmp_file("helper-input");
	if (input_path == "")
		return false;
	write_file(input_path, as_string(input));

	let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
	for (let arg in (type(args) == "array" ? args : []))
		push(command_args, arg);
	let ok = command_success(command_from_args([ "cat", input_path ]) + " | " + module_command(command_args));
	remove_file(input_path);
	return ok;
}

function cleanup_tmp_dir() {
	if (tmp_dir != "") {
		if (retain_rollback_files) {
			// The marker also protects recovery if the same-filesystem rename
			// fails. Normal stale cleanup never matches the recovery prefix.
			write_file(tmp_dir + "/.keep-rollback", "1\n");
			let recovery_path = replace(tmp_dir, /\/routex-updates[.]/, "/routex-recovery.");
			if (fs.rename(tmp_dir, recovery_path))
				tmp_dir = recovery_path;
			updates_log("Sing-box package rollback was incomplete; recovery files retained at " + tmp_dir +
				" (temporary storage, lost on reboot)", "error");
			tmp_dir = "";
			return;
		}
		command_success_from_args([ "rm", "-rf", tmp_dir ]);
		tmp_dir = "";
	}
	cleanup_stale_tmp_files();
}

function acquire_component_lock() {
	ensure_dir(RUNTIME_STATE_DIR);
	let me = as_string(owner_pid());
	let my_ticks = pid_starttime(me);
	let guard = open_dir_lock_guard(COMPONENT_LOCK_DIR);
	if (!guard)
		return false;
	let ok = false;
	try {
		if (!fs.mkdir(COMPONENT_LOCK_DIR, 448)) {
			let st = fs.lstat(COMPONENT_LOCK_DIR);
			if (st && st.type == "directory") {
				let current_owner = trim(split(as_string(read_file(COMPONENT_LOCK_DIR + "/pid")), /\r?\n/)[0]);
				let current_ticks = trim(split(as_string(read_file(COMPONENT_LOCK_DIR + "/ticks")), /\r?\n/)[0]);
				let valid_pid = match(current_owner, /^[1-9][0-9]*$/) != null;
				if (valid_pid && current_owner == me && (current_ticks == "" || current_ticks == my_ticks)) {
					lock_held = true;
					ok = true;
				} else if (valid_pid && pid_incarnation_running(current_owner, current_ticks)) {
					ok = false;
				} else if (!valid_pid && (now_seconds() - int(st.mtime || 0)) < LOCK_GRACE_SECONDS) {
					ok = false;
				} else if (safe_remove_dir_lock(COMPONENT_LOCK_DIR, "pid") && fs.mkdir(COMPONENT_LOCK_DIR, 448)) {
					write_file(COMPONENT_LOCK_DIR + "/pid", me + "\n");
					if (my_ticks != "")
						write_file(COMPONENT_LOCK_DIR + "/ticks", my_ticks + "\n");
					lock_held = true;
					ok = true;
				}
			}
		} else {
			write_file(COMPONENT_LOCK_DIR + "/pid", me + "\n");
			if (my_ticks != "")
				write_file(COMPONENT_LOCK_DIR + "/ticks", my_ticks + "\n");
			lock_held = true;
			ok = true;
		}
	} catch (e) {
		ok = false;
	}
	guard.close();
	return ok;
}

function release_component_lock() {
	if (!lock_held)
		return;
	let me = as_string(owner_pid());
	let my_ticks = pid_starttime(me);
	let guard = open_dir_lock_guard(COMPONENT_LOCK_DIR);
	if (guard) {
		try {
			let current_owner = trim(split(as_string(read_file(COMPONENT_LOCK_DIR + "/pid")), /\r?\n/)[0]);
			let current_ticks = trim(split(as_string(read_file(COMPONENT_LOCK_DIR + "/ticks")), /\r?\n/)[0]);
			if (current_owner == me && (current_ticks == "" || current_ticks == my_ticks))
				safe_remove_dir_lock(COMPONENT_LOCK_DIR, "pid");
		} catch (e) {}
		guard.close();
	}
	lock_held = false;
}

function cleanup_action() {
	cleanup_tmp_dir();
	release_component_lock();
}

function updates_response(success, component, action, message, current_version, latest_version, changed, status, release_url) {
	write_json({
		...selected_result,
		success: !!success,
		kind: "component",
		component: as_string(component),
		action: as_string(action),
		message: as_string(message),
		current_version: as_string(current_version),
		latest_version: as_string(latest_version),
		changed: int(changed || 0),
		status: as_string(status),
		release_url: as_string(release_url)
	});
}

function restart_routex_after_failed_sing_box_change() {
	if (!routex_stopped_for_sing_box_change || !routex_was_running || !file_exists(SERVICE_INIT))
		return;
	updates_log("Restarting RouteX after failed sing-box component change");
	if (!command_success_from_args([ SERVICE_INIT, "start" ]))
		command_success_from_args([ SERVICE_INIT, "restart" ]);
}

function action_success(component, action, message, current_version, latest_version, changed, status, release_url) {
	updates_response(true, component, action, message, current_version, latest_version, changed || 0, status || "", release_url || "");
	cleanup_action();
	exit(0);
}

function selected_core_unchanged() {
	if (!selected_core) return true;
	if (selected_hooks.digest() == selected_core.expected_digest && selected_hooks.current() == selected_core.original_version) return true;
	selected_error = "conflict";
	return false;
}

function finish_selected_core() {
	if (!selected_core) return true;
	let result = core_selection.finish(selected_core, selected_hooks);
	if (!result.success) selected_error = result.error || "pin_write_failed";
	return result.success;
}

function restore_selected_config() {
	if (selected_original_config == null) return false;
	let path = CONFIG_FILE + ".core-restore." + owner_pid();
	let f = fs.open(path, "wex", 384);
	if (!f) return false;
	let ok = f.write(selected_original_config) == length(selected_original_config);
	f.close();
	if (!ok || fs.readfile(path) != selected_original_config || system("sync") != 0) { fs.unlink(path); return false; }
	if (!fs.rename(path, CONFIG_FILE)) { fs.unlink(path); return false; }
	return system("sync") == 0;
}

function action_fail(component, action, message, current_version, latest_version, status, release_url) {
	if(github_error && github_error.error=="github_rate_limited") {
		message="GitHub request limit reached. Try again later.";
	}
	updates_log(message, "error");
	if (selected_core && routex_stopped_for_sing_box_change) {
		selected_result.error = selected_error || "install_failed";
		selected_result.restored = restore_selected_config();
	} else if (selected_request) selected_result.error = selected_error || "install_failed";
	restart_routex_after_failed_sing_box_change();
	if (selected_core && routex_stopped_for_sing_box_change) {
		// Lifecycle can update internal UCI hints. Restore the saved bytes after
		// restarting as well, so failed installs never leave a new pin/config.
		selected_result.restored = selected_result.restored && restore_selected_config() &&
			selected_hooks.current() == selected_core.original_version && !retain_rollback_files &&
			selected_hooks.restored();
		if (!selected_result.restored) selected_result.rollback_error = "restore_failed";
		if (!selected_result.restored) retain_rollback_files = true;
	}
	if(github_error && github_error.error=="github_rate_limited") {
		selected_result.error=github_error.error;
		selected_result.retry_at=github_error.retry_at;
	}
	updates_response(false, component, action, message, current_version || "", latest_version || "", 0, status || "", release_url || "");
	cleanup_action();
	exit(1);
}

function sing_box_runtime_output(mode, args) {
	let command_args = [ LIB_DIR + "/singbox/runtime.uc", mode ];
	for (let arg in (type(args) == "array" ? args : []))
		push(command_args, arg);
	return trim(module_output(command_args));
}

function sing_box_runtime_success(mode, args) {
	let command_args = [ LIB_DIR + "/singbox/runtime.uc", mode ];
	for (let arg in (type(args) == "array" ? args : []))
		push(command_args, arg);
	return module_success(command_args);
}

// ucode resolves function references in declaration order. Keep this guard after
// the runtime variant reader and action_fail(), including the failure path.

function run_logged(description, command, capture_install_error) {
	init_tmp_dir();
	let output_file = make_tmp_file("command");
	if (output_file == "")
		output_file = "/tmp/routex-updates-command." + owner_pid();

	updates_log(description);
	let status = command_status(as_string(command) + " >" + shell_quote(output_file) + " 2>&1");
	if (status == 0 && capture_install_error)
		install_failure_detail = "";
	if (status != 0 && capture_install_error && install_failure_detail == "")
		install_failure_detail = package_install_error_detail(read_file(output_file));
	for (let line in split(read_file(output_file), "\n"))
		if (trim(as_string(line)) != "")
			updates_log(line);
	remove_file(output_file);
	if (status != 0)
		updates_log(description + " failed with exit code " + status, "warn");
	return status == 0;
}

function is_apk() {
	return command_exists("apk");
}

function prune_broken_apk_world_entries() {
	if (!is_apk())
		return;
	let world = fs.readfile("/etc/apk/world");
	if (world == null || world == "")
		return;
	let kept = [];
	let changed = false;
	for (let raw in split(world, "\n")) {
		let line = trim(as_string(raw));
		if (line == "")
			continue;
		let m = match(line, /^([A-Za-z0-9._+-]+)><.+$/);
		if (m && !command_success_from_args([ "apk", "info", "-e", m[1] ])) {
			updates_log("Removing stale uninstalled local package pin from /etc/apk/world: " + line, "warn");
			changed = true;
			continue;
		}
		push(kept, line);
	}
	if (!changed)
		return;
	let staged = "/etc/apk/world.routex-clean." + owner_pid();
	let next_world = length(kept) > 0 ? join("\n", kept) + "\n" : "";
	if (write_file(staged, next_world))
		fs.rename(staged, "/etc/apk/world");
	else
		remove_file(staged);
}

function run_logged_install(description, command, post_check_fn) {
	let before_world = is_apk() ? fs.readfile("/etc/apk/world") : null;
	if (is_apk())
		prune_broken_apk_world_entries();
	let ok = run_logged(description, command, true);
	if (!ok && post_check_fn && post_check_fn()) {
		if (is_apk())
			prune_broken_apk_world_entries();
		return true;
	}
	if (!ok && is_apk()) {
		prune_broken_apk_world_entries();
		if (before_world != null && fs.readfile("/etc/apk/world") != before_world) {
			let staged = "/etc/apk/world.routex-revert." + owner_pid();
			if (write_file(staged, before_world))
				fs.rename(staged, "/etc/apk/world");
			else
				remove_file(staged);
		}
	}
	return ok;
}

function pkg_is_installed(package_name) {
	package_name = as_string(package_name);
	if (is_apk())
		return command_success_from_args([ "apk", "info", "-e", package_name ]);
	return module_success([ LIB_DIR + "/core/packages.uc", "opkg-installed", package_name ]);
}

// Limit the smaller flash reserve to an existing regular, package-owned core.
// Fresh installs, variant changes and compressed binaries keep their old guard.
function ram_extended_update_eligible(component, action) {
	if (component != "sing_box" || (action != "install" && action != "install_extended") ||
		sing_box_runtime_output("variant", []) != "extended" || !pkg_is_installed("sing-box-extended"))
		return false;
	let stat = fs.lstat("/usr/bin/sing-box");
	return stat != null && stat.type == "file";
}

function core_swap_reclaimable_bytes(component, action, current_variant) {
	if (component != "sing_box")
		return 0;
	if (action == "install_tachyon_core" && current_variant != "tachyon-core" && current_variant != "not-installed") {
		let bytes = staged_install_bytes("/usr/bin/sing-box", "/usr/lib/libcronet.so");
		return bytes > 0 ? bytes : 0;
	}
	if ((action == "install_stable" || action == "install_tiny" ||
		action == "install_extended" || action == "install_extended_compressed") &&
		current_variant == "tachyon-core") {
		let bytes = staged_install_bytes("/usr/bin/tachyon-core", "");
		return bytes > 0 ? bytes : 0;
	}
	return 0;
}

function ensure_install_storage(component, action, staged_bytes) {
	let path = file_exists("/overlay") ? "/overlay" : "/";
	let storage_action = action;
	let current_variant = component == "sing_box" ? sing_box_runtime_output("variant", []) : "";
	if (component == "sing_box" && action == "install") {
		if (current_variant == "tiny")
			storage_action = "install_tiny";
		else if (current_variant == "tachyon-core")
			storage_action = "install_tachyon_core";
	}
	// Only the verified same-variant RAM transaction may avoid duplicate flash
	// payloads. Rollback archives are in /tmp, not installation bytes.
	if (ram_extended_update_eligible(component, action)) {
		storage_action = "install_tiny";
		staged_bytes = 0;
	}
	let required = install_storage_required_bytes(component, staged_bytes, storage_action);
	let reclaimable = core_swap_reclaimable_bytes(component, storage_action, current_variant);
	let available_root = filesystem_available_bytes(path);
	let effective_root = available_root >= 0 ? available_root + reclaimable : available_root;
	let message = install_storage_error(path, effective_root, required);
	if (message != "")
		action_fail(component, action, message);
	// Component destinations can be separate filesystems.
	for (let target in [ "/usr/bin", "/usr/lib", "/etc", "/opt" ]) {
		if (target == "/opt" && ((component != "zapret" && component != "zapret2" && component != "byedpi") || !file_exists(target)))
			continue;
		let avail = filesystem_available_bytes(target);
		let eff = avail >= 0 && (target == "/usr/bin" || target == "/usr/lib") ? avail + reclaimable : avail;
		message = install_storage_error(target, eff, required);
		if (message != "")
			action_fail(component, action, message);
	}
}


function installed_package_version(package_name) {
	package_name = as_string(package_name);
	if (is_apk()) {
		if (!pkg_is_installed(package_name))
			return "";
		return trim(module_output([ LIB_DIR + "/core/packages.uc", "apk-version", package_name ]));
	}
	return trim(module_output([ LIB_DIR + "/core/packages.uc", "opkg-version", package_name ]));
}

function opkg_package_version_from_list(package_name, output) {
	return trim(helper_output_input(output, "updates-opkg-package-version", [ package_name ]));
}

function available_package_version(package_name) {
	package_name = as_string(package_name);
	if (is_apk())
		return trim(module_output([ LIB_DIR + "/core/packages.uc", "apk-available-version", package_name ]));
	return opkg_package_version_from_list(package_name, command_output_from_args([ "opkg", "list", package_name ]));
}

function pkg_list_update_command() {
	return is_apk() ? "apk update </dev/null" : "opkg update </dev/null";
}

function pkg_install_name_command(package_name) {
	return is_apk() ? command_from_args([ "apk", "add", package_name ]) + " </dev/null" :
		command_from_args([ "opkg", "install", package_name ]) + " </dev/null";
}

function pkg_install_name_downgrade(package_name, package_version) {
	package_name = as_string(package_name);
	if (selected_core && selected_core.candidate.repository_package == package_name) {
		if (package_version != selected_core.candidate.version) return false;
		let args = is_apk() ? [ "apk", "add", "--allow-untrusted", selected_core.archive ] :
			[ "opkg", "install", "--force-overwrite", "--force-reinstall", "--force-downgrade", selected_core.archive ];
		return run_logged_install("Installing selected " + package_name, command_from_args(args) + " </dev/null");
	}
	if (is_apk()) {
		package_version = as_string(package_version);
		if (package_version == "")
			return false;
		let package_spec = package_name + "=" + package_version;
		if (pkg_is_installed(package_name))
			return run_logged_install("Reinstalling " + package_name, command_from_args([ "apk", "fix", "--reinstall", "--upgrade", package_spec ]) + " </dev/null");
		return run_logged_install("Installing " + package_name, command_from_args([ "apk", "add", package_spec ]) + " </dev/null");
	}

	return run_logged_install("Installing " + package_name, command_from_args([ "opkg", "install", "--force-overwrite", "--force-reinstall", "--force-downgrade", package_name ]) + " </dev/null") ||
		run_logged_install("Retrying installation of " + package_name, command_from_args([ "opkg", "install", "--force-downgrade", package_name ]) + " </dev/null");
}

function pkg_install_files_command(files) {
	let args = is_apk() ? [ "apk", "add", "--allow-untrusted" ] : [ "opkg", "install", "--force-overwrite", "--force-downgrade" ];
	for (let file in files)
		push(args, file);
	return command_from_args(args) + " </dev/null";
}

function isolated_apk_core_command(files, simulate) {
	// No repository candidates: the solver can use only installed dependencies
	// and the explicitly supplied, verified local core archive.
	let args = [ "apk", "--no-network", "--repositories-file", "/dev/null", "add",
		"--allow-untrusted", "--force-reinstall" ];
	if (simulate)
		push(args, "--simulate");
	for (let file in files)
		push(args, file);
	return command_from_args(args) + " </dev/null";
}

function isolated_apk_plan_is_core_only(output) {
	let changed = 0, complete = 0;
	for (let raw in split(output, "\n")) {
		let line = trim(raw);
		if (line == "")
			continue;
		if (match(line, /^\(1\/1\) (Upgrading|Downgrading|Reinstalling|Installing) sing-box-extended \([^()\r\n]+\)$/))
			changed++;
		else if (match(line, /^OK: [0-9]+([.][0-9]+)? (B|KiB|MiB|GiB) in [0-9]+ packages$/))
			complete++;
		else
			return false;
	}
	return changed == 1 && complete == 1;
}

function pkg_install_files(files) {
	return command_success(pkg_install_files_command(files));
}

function pkg_remove_sing_box_conflict(package_name) {
	if (rollback_package && rollback_package.apk_transition)
		return true;
	package_name = as_string(package_name);
	if (!pkg_is_installed(package_name))
		return true;
	if (is_apk())
		return command_success(command_from_args([ "apk", "del", "--force-broken-world", package_name ]) + " </dev/null");
	return command_success(command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null");
}

function run_logged_pkg_remove_sing_box_conflict(package_name, description) {
	if (rollback_package && rollback_package.apk_transition) {
		let transition = rollback_package.apk_transition;
		return transition.target_name != "" || !pkg_is_installed(package_name) ||
			apply_apk_core_transition(transition, "", "", "");
	}
	if (!pkg_is_installed(package_name)) {
		updates_log(description);
		return true;
	}

	let command = is_apk() ?
		command_from_args([ "apk", "del", "--force-broken-world", package_name ]) + " </dev/null" :
		command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null";
	return run_logged(description, command);
}

function compare_versions(lhs, rhs) {
	lhs = as_string(lhs);
	rhs = as_string(rhs);
	if (lhs == "" || rhs == "")
		return null;
	if (lhs == rhs)
		return 0;

	if (is_apk()) {
		let apk_result = trim(command_output_from_args([ "apk", "version", "-t", lhs, rhs ]));
		if (apk_result == ">")
			return 1;
		if (apk_result == "<")
			return -1;
		if (apk_result == "=")
			return 0;
	}

	if (command_exists("opkg")) {
		if (command_success_from_args([ "opkg", "compare-versions", lhs, ">", rhs ]))
			return 1;
		if (command_success_from_args([ "opkg", "compare-versions", lhs, "<", rhs ]))
			return -1;
		if (command_success_from_args([ "opkg", "compare-versions", lhs, "=", rhs ]))
			return 0;
	}

	return module_success([ LIB_DIR + "/core/helpers.uc", "version-at-least", lhs, rhs ]) ? 1 : -1;
}

function status_from_compare(compare_result) {
	if (compare_result == -1)
		return "outdated";
	if (compare_result == 0)
		return "latest";
	if (compare_result == 1)
		return "dev";
	return "";
}

function check_success_compared(component, current_version, latest_version, compare_current_version, compare_latest_version, release_url) {
	let compare_result = compare_versions(compare_current_version, compare_latest_version);
	if (compare_result == null)
		action_fail(component, "check_update", "Failed to compare versions", current_version, latest_version);

	let status = status_from_compare(compare_result);
	if (status == "")
		action_fail(component, "check_update", "Failed to compare versions", current_version, latest_version);

	let result_row = trim(helper_output("updates-check-result-row", [ component, current_version, latest_version, status ]));
	if (result_row == "")
		action_fail(component, "check_update", "Failed to compare versions", current_version, latest_version);

	let fields = split(result_row, "\t");
	let message = as_string(fields[0] || "");
	let log_line = length(fields) > 1 ? as_string(fields[1]) : message;
	updates_log(log_line);
	action_success(component, "check_update", message, current_version, latest_version, 0, status, release_url || "");
}

function check_success(component, current_version, latest_version, release_url) {
	check_success_compared(component, current_version, latest_version, current_version, latest_version, release_url || "");
}

function read_openwrt_release_value(key) {
	return trim(helper_output("openwrt-release-value", [ "/etc/openwrt_release", key ]));
}

function service_proxy_address() {
	if (!file_exists(LIB_DIR + "/singbox/runtime.uc"))
		return "";
	if (file_exists(LIB_DIR + "/service/state.uc") &&
		!module_success([ LIB_DIR + "/service/state.uc", "sing-box-service-running" ]))
		return "";
	return trim(module_output([ LIB_DIR + "/singbox/runtime.uc", "service-proxy-address", "components" ]));
}

function http_get_once(url, output_path, proxy_address, timeout) {
	url = as_string(url);
	output_path = as_string(output_path);
	proxy_address = as_string(proxy_address);
	timeout = as_string(timeout || "30");

	if (command_exists("curl")) {
		let args = [ "curl", "--connect-timeout", "5", "--speed-limit", "1024", "--speed-time", "30", "-m", timeout, "-fsSL" ];
		if (proxy_address != "") {
			push(args, "-x");
			push(args, "http://" + proxy_address);
		}
		push(args, url);
		push(args, "-o");
		push(args, output_path);
		return command_success_from_args(args);
	}

	if (command_exists("wget")) {
		let command = command_from_args([ "wget", "-T", timeout, "-q", "-O", output_path, url ]);
		if (proxy_address != "")
			command = command_env({ http_proxy: "http://" + proxy_address, https_proxy: "http://" + proxy_address }) + " " + command;
		return command_success(command);
	}

	return false;
}

function http_get(url) {
	if(index(as_string(url),"https://api.github.com/repos/")==0) {
		let response=require("components.github_api").request(url,service_proxy_address(),8388608,25);
		if(!response.success && response.error!="github_rate_limited" && service_proxy_address()!="")
			response=require("components.github_api").request(url,"",8388608,25);
		if(!response.success){github_error=response;return "";}
		github_error=null;return response.body;
	}
	init_tmp_dir();
	let output_path = make_tmp_file("http");
	if (output_path == "")
		return "";

	let proxy_address = service_proxy_address();
	if (proxy_address != "") {
		if (http_get_once(url, output_path, proxy_address, "30")) {
			let data = read_file(output_path);
			remove_file(output_path);
			return data;
		}
		remove_file(output_path);
		updates_log("HTTP request via service proxy failed for " + as_string(url) + "; retrying directly", "warn");
	}

	if (http_get_once(url, output_path, "", "30")) {
		let data = read_file(output_path);
		remove_file(output_path);
		return data;
	}

	remove_file(output_path);
	return "";
}

function download_file_once(url, output_path) {
	let proxy_address = service_proxy_address();
	if (proxy_address != "") {
		if (http_get_once(url, output_path, proxy_address, "600"))
			return true;
		remove_file(output_path);
		updates_log("Download via service proxy failed for " + as_string(url) + "; retrying directly", "warn");
	}
	return http_get_once(url, output_path, "", "600");
}

function download_with_retry(url, output_path, label) {
	for (let attempt = 1; attempt <= 3; attempt++) {
		updates_log("Downloading " + as_string(label) + " (" + attempt + "/3)");
		if (download_file_once(url, output_path) && file_nonempty(output_path))
			return true;
		remove_file(output_path);
		updates_log("Retrying " + as_string(label), "warn");
	}
	return false;
}

function verify_downloaded_asset_sha256(file_path, expected_sha256, label) {
	let expected = lc(trim(as_string(expected_sha256 || "")));
	if (!match(expected, /^[0-9a-f]{64}$/)) {
		updates_log("Missing expected SHA256 digest for " + as_string(label || file_path) + "; refusing unverified artifact", "error");
		remove_file(file_path);
		return false;
	}
	let actual = lc(trim(split(command_output_from_args([ "sha256sum", file_path ]), /\s+/)[0] || ""));
	if (!match(actual, /^[0-9a-f]{64}$/) || actual != expected) {
		updates_log("SHA256 mismatch for " + as_string(label || file_path) + " (expected " + expected + ", got " + (actual || "empty") + ")", "error");
		remove_file(file_path);
		return false;
	}
	return true;
}

function fetch_github_release_json(owner, repo) {
	let response = http_get(ROUTEX_API_URL + "/repos/" + as_string(owner) + "/" + as_string(repo) + "/releases/latest");
	if (response == "" || !helper_success_input(response, "github-response-ok", []))
		return "";
	return response;
}

function fetch_github_release_tag_json(owner, repo, tag) {
	let response = http_get(ROUTEX_API_URL + "/repos/" + as_string(owner) + "/" + as_string(repo) + "/releases/tags/" + as_string(tag));
	if (response == "" || !helper_success_input(response, "github-response-ok", []))
		return "";
	return response;
}

function fetch_github_releases_json(owner, repo, per_page) {
	let response = http_get(ROUTEX_API_URL + "/repos/" + as_string(owner) + "/" + as_string(repo) + "/releases?per_page=" + as_string(per_page || "30"));
	if (response == "" || !helper_success_input(response, "github-response-ok", []))
		return "";
	return response;
}

function latest_routex_release_json() {
	let parts = split(ROUTEX_RELEASE_REPO, "/");
	if (length(parts) != 2 || as_string(parts[0]) == "" || as_string(parts[1]) == "")
		return "";
	return fetch_github_release_json(parts[0], parts[1]);
}

function latest_routex_version() {
	let response = latest_routex_release_json();
	if (response == "")
		return "";
	return trim(helper_output_input(response, "object-get-default", [ "tag_name", "" ]));
}

function fetch_routex_latest_release_metadata() {
	let response = latest_routex_release_json();
	if (response == "")
		return "";
	return trim(helper_output_input(response, "release-metadata-tsv", []));
}

function write_routex_latest_version_cache(value, timestamp) {
	if (as_string(value) == "")
		return;
	write_file("/tmp/routex.latest-version.cache", as_string(value) + "\n" + as_string(timestamp) + "\n");
}

function retry_resolve(description, fn) {
	for (let attempt = 1; attempt <= 3; attempt++) {
		if (fn())
			return true;
		updates_log(as_string(description) + " failed (" + attempt + "/3)", "warn");
		command_success_from_args([ "sleep", "2" ]);
	}
	return false;
}

function ensure_package_tool(tool_name, package_name, component, action) {
	if (command_exists(tool_name))
		return true;
	if (!run_logged("Updating package lists before installing " + as_string(package_name), pkg_list_update_command()))
		return false;
	return run_logged_install("Installing bootstrap package " + as_string(package_name), pkg_install_name_command(package_name));
}

function clear_version_caches() {
	remove_file("/tmp/routex.latest-version.cache");
	remove_file(SYSTEM_INFO_CACHE_FILE);
	remove_file("/tmp/routex/system-info.json");
}

function managed_sing_box_service_installed() {
	return file_exists("/etc/init.d/sing-box") && index(read_file("/etc/init.d/sing-box"), SB_MANAGED_SERVICE_MARKER) >= 0;
}

function managed_sing_box_service_text(is_tachyon) {
	if (is_tachyon == null)
		is_tachyon = sing_box_runtime_output("variant", []) == "tachyon-core";
	let prog = is_tachyon ? "/usr/bin/tachyon-core" : "/usr/bin/sing-box";
	let env_line = is_tachyon ? "    procd_set_param env TACHYON_RULESET_SOFT_START=\"1\"\n" : "";

	return "#!/bin/sh /etc/rc.common\n" +
		"# " + SB_MANAGED_SERVICE_MARKER + "\n\n" +
		"USE_PROCD=1\n" +
		"START=99\n" +
		"PROG=\"" + prog + "\"\n\n" +
		"start_service() {\n" +
		"    config_load \"sing-box\"\n" +
		"    local enabled config_file working_directory\n" +
		"    local log_stderr\n\n" +
		"    config_get_bool enabled \"main\" \"enabled\" \"0\"\n" +
		"    [ \"$enabled\" -eq \"1\" ] || return 0\n\n" +
		"    config_get config_file \"main\" \"conffile\" \"/etc/sing-box/config.json\"\n" +
		"    config_get working_directory \"main\" \"workdir\" \"/usr/share/sing-box\"\n" +
		"    config_get_bool log_stderr \"main\" \"log_stderr\" \"1\"\n" +
		"    [ -d \"$working_directory\" ] || mkdir -p \"$working_directory\"\n\n" +
		"    procd_open_instance\n" +
		"    procd_set_param command \"$PROG\" run -c \"$config_file\" -D \"$working_directory\"\n" +
		env_line +
		"    procd_set_param file \"$config_file\"\n" +
		"    procd_set_param stderr \"$log_stderr\"\n" +
		"    procd_set_param limits core=\"unlimited\"\n" +
		"    procd_set_param limits nofile=\"1000000 1000000\"\n" +
		"    procd_set_param respawn\n" +
		"    procd_close_instance\n" +
		"}\n\n" +
		"service_triggers() {\n" +
		"    procd_add_reload_trigger \"sing-box\"\n" +
		"}\n";
}

function install_managed_sing_box_service_script(is_tachyon) {
	let tmp = "/etc/init.d/sing-box.routex." + owner_pid();
	if (!write_file(tmp, managed_sing_box_service_text(is_tachyon)))
		return false;
	if (!command_success_from_args([ "chmod", "0755", tmp ])) {
		remove_file(tmp);
		return false;
	}
	return fs.rename(tmp, "/etc/init.d/sing-box");
}

function remove_managed_sing_box_service_script() {
	if (!managed_sing_box_service_installed())
		return true;
	command_success_from_args([ "/etc/init.d/sing-box", "stop" ]);
	command_success_from_args([ "/etc/init.d/sing-box", "disable" ]);
	remove_file("/etc/init.d/sing-box");
	return true;
}

function disable_sing_box_service_config() {
	if (!uci_core.available())
		return true;
	if (!uci_core.exists("sing-box.main") && !uci_core.set_section("sing-box.main", "sing-box"))
		return false;
	if (!uci_core.set("sing-box.main.enabled", "0"))
		return false;
	return uci_core.commit("sing-box");
}

function prepare_sing_box_service_disabled() {
	disable_sing_box_service_config();
	if (file_exists("/etc/init.d/sing-box")) {
		command_success_from_args([ "/etc/init.d/sing-box", "stop" ]);
		command_success_from_args([ "/etc/init.d/sing-box", "disable" ]);
	}
}

function prepare_sing_box_package_service_install() {
	prepare_sing_box_service_disabled();
	remove_managed_sing_box_service_script();
}

function routex_status_running_with_timeout() {
	init_tmp_dir();
	let output_file = make_tmp_file("routex-status");
	if (output_file == "")
		return false;

	let command = command_from_args([ BIN_PATH, "get_status" ]) + " >" + shell_quote(output_file) + " 2>/dev/null & pid=$!; " +
		"( sleep 6; kill $pid 2>/dev/null || true ) & watcher=$!; " +
		"wait $pid 2>/dev/null; rc=$?; kill $watcher 2>/dev/null || true; wait $watcher 2>/dev/null || true; exit $rc";
	let ok = command_status("sh -c " + shell_quote(command)) == 0 &&
		match(read_file(output_file), /"running"[ \t]*:[ \t]*1/) != null;
	remove_file(output_file);
	return ok;
}

function capture_routex_running_state() {
	// Capture presence, not full routing health: an incomplete live runtime
	// still has to be restarted and verified after replacing its core.
	routex_was_running = file_exists(BIN_PATH) && command_success_from_args([
		"ucode", "-L", LIB_DIR, LIB_DIR + "/service/state.uc", "sing-box-service-running"
	]);
}

function restart_routex_after_successful_change() {
	if (!file_exists(SERVICE_INIT))
		return;
	if (!routex_was_running) {
		updates_log("RouteX was not running before component change; restart skipped");
		prepare_sing_box_service_disabled();
		return;
	}
	run_logged("Restarting RouteX after successful component change", command_from_args([ SERVICE_INIT, "restart" ]));
}

function routex_runtime_cleanup_needed() {
	if (routex_was_running)
		return true;
	if (command_success_from_args([ "nft", "list", "table", "inet", "RouteXTable" ]))
		return true;
	if (uci_core.available() && as_string(uci_core.get("dhcp.@dnsmasq[0].routex_applied_server")) != "")
		return true;
	return false;
}

function stop_routex_before_sing_box_change() {
	if (routex_stopped_for_sing_box_change)
		return;
	if (!selected_core_unchanged())
		action_fail("sing_box", "install", "Configuration or installed core changed during preparation");
	routex_stopped_for_sing_box_change = true;

	let needs_stop = routex_runtime_cleanup_needed();
	if (needs_stop && file_exists(SERVICE_INIT))
		run_logged("Stopping RouteX before sing-box package change", command_from_args([ SERVICE_INIT, "stop" ]));

	if (needs_stop && file_exists(BIN_PATH))
		command_success_from_args([ BIN_PATH, "restore_dnsmasq" ]);

	prepare_sing_box_service_disabled();
}

function wait_routex_running_after_sing_box_change() {
	if (!routex_was_running)
		return true;
	if (!file_exists(BIN_PATH))
		return false;

	let waited = 0;
	while (waited < 60) {
		if (routex_status_running_with_timeout()) {
			command_success_from_args([ "sleep", "8" ]);
			if (routex_status_running_with_timeout())
				return true;
		}
		command_success_from_args([ "sleep", "4" ]);
		waited += 4;
	}
	return false;
}

function opkg_arch_list() {
	return trim(helper_output_input(command_output_from_args([ "opkg", "print-architecture" ]), "updates-opkg-arch-list", []));
}

function resolve_arch_candidates() {
	let arch_list = "";
	if (is_apk()) {
		if (file_exists("/etc/apk/arch"))
			arch_list += " " + trim(helper_output("file-whitespace-list", [ "/etc/apk/arch" ]));
		arch_list += " " + trim(command_output_from_args([ "apk", "--print-arch" ]));
	}
	else {
		arch_list = opkg_arch_list();
	}

	let release_arch = read_openwrt_release_value("DISTRIB_ARCH");
	if (release_arch != "")
		arch_list += " " + release_arch;
	if (!helper_success("string-has-whitespace-field", [ arch_list ]))
		arch_list = trim(command_output_from_args([ "uname", "-m" ]));

	let resolved = trim(helper_output("updates-arch-candidates", [ arch_list ]));
	let fields = split(resolved, "\t");
	if (length(fields) < 2 || as_string(fields[0]) == "" || as_string(fields[1]) == "")
		return null;

	updates_log("Detected package architecture candidates: " + fields[1]);
	return {
		target: as_string(fields[0]),
		candidates: as_string(fields[1])
	};
}

function select_inner_package_path(bundle_file, component, arch, ext) {
	return trim(helper_output_input(command_output_from_args([ "unzip", "-l", bundle_file ]), "updates-zip-inner-package-path", [ component, arch, ext ]));
}

function select_archive_member_path(archive_file, member_name) {
	return trim(helper_output_input(command_output_from_args([ "tar", "-tzf", archive_file ]), "updates-archive-member-path", [ member_name ]));
}

function extract_arch_package_version(package_name, package_arch) {
	return trim(helper_output("updates-arch-package-version", [ package_name, package_arch ]));
}

function extract_zapret_bundle_version(bundle_name) {
	return trim(helper_output("updates-zapret-bundle-version", [ bundle_name ]));
}

function normalize_zapret_version(value) {
	return trim(helper_output("updates-normalize-zapret-version", [ value ]));
}

function normalize_sing_box_version(value) {
	return trim(helper_output("updates-normalize-sing-box-version", [ value ]));
}

let THIRD_PARTY_PINS_FILE = getenv("ROUTEX_THIRD_PARTY_PINS_FILE") || "/etc/routex/third-party-pins";

function pinned_third_party_digest(asset_url) {
	let pin_file = THIRD_PARTY_PINS_FILE;
	if (!file_nonempty(pin_file))
		return "";
	let name = path_basename(asset_url);
	let raw = read_file(pin_file);
	for (let line in split(raw, "\n")) {
		let m = match(trim(line), /^([0-9a-fA-F]{64})[ \t]+\*?(.+)$/);
		if (m && (trim(m[2]) == name || trim(m[2]) == asset_url))
			return lc(m[1]);
	}
	return "";
}

function save_third_party_pin(asset_url, sha256) {
	let digest = lc(trim(as_string(sha256 || "")));
	let name = path_basename(asset_url);
	if (!match(digest, /^[0-9a-f]{64}$/) || name == "" || match(name, /[\r\n\t ]/))
		return false;

	let pin_file = THIRD_PARTY_PINS_FILE;
	let parent = replace(pin_file, /\/[^\/]+$/, "");
	if (parent != "" && parent != pin_file)
		ensure_dir(parent);

	let lines = [];
	let updated = false;
	if (file_nonempty(pin_file)) {
		for (let raw_line in split(read_file(pin_file), "\n")) {
			let line = trim(raw_line);
			if (line == "")
				continue;
			let m = match(line, /^([0-9a-fA-F]{64})[ \t]+\*?(.+)$/);
			if (m && (trim(m[2]) == name || trim(m[2]) == asset_url)) {
				if (!updated) {
					push(lines, digest + "  " + name);
					updated = true;
				}
			} else {
				push(lines, line);
			}
		}
	}
	if (!updated)
		push(lines, digest + "  " + name);

	let tmp_pin = pin_file + ".tmp." + owner_pid();
	let content = join("\n", lines) + "\n";
	if (!write_file(tmp_pin, content)) {
		remove_file(tmp_pin);
		return false;
	}
	command_success_from_args([ "chmod", "0644", tmp_pin ]);
	if (!fs.rename(tmp_pin, pin_file)) {
		if (!command_success_from_args([ "mv", "-f", tmp_pin, pin_file ])) {
			remove_file(tmp_pin);
			return false;
		}
	}
	updates_log("Saved verified SHA256 pin for " + name + " in " + pin_file);
	return true;
}

function text_sha256_via_tmp(text) {
	let base_dir = (tmp_dir != "" && file_exists(tmp_dir)) ? tmp_dir : "/tmp";
	let tmp_file = base_dir + "/routex-sha256-check." + owner_pid();
	if (!write_file(tmp_file, as_string(text))) {
		remove_file(tmp_file);
		return "";
	}
	let actual = lc(trim(split(command_output_from_args([ "sha256sum", tmp_file ]), /\s+/)[0] || ""));
	remove_file(tmp_file);
	return match(actual, /^[0-9a-f]{64}$/) ? actual : "";
}

function validate_tachyon_core_asset_identity(asset_url, expected_tag, expected_arch, expected_ext) {
	let url = as_string(asset_url || "");
	let m = match(url, /^https:\/\/github\.com\/Dushnilin\/tachyon-core\/releases\/download\/(v?[0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9._-]*)\/([A-Za-z0-9._-]+)$/);
	if (!m)
		return { ok: false, error: "Untrusted Tachyon Core asset URL: " + url };

	let url_tag = m[1];
	let asset_name = m[2];
	if (expected_tag != "" && url_tag != expected_tag)
		return { ok: false, error: "Tachyon Core release tag mismatch (" + url_tag + " != " + expected_tag + ")" };

	let nm = match(asset_name, /^tachyon-core-([a-z0-9_]+)-(v?[0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9._-]*)\.(apk|ipk|tar\.gz)$/);
	if (!nm)
		return { ok: false, error: "Unexpected Tachyon Core asset filename format: " + asset_name };

	let name_arch = nm[1];
	let name_tag = nm[2];
	let name_ext = nm[3];
	if (name_tag != url_tag)
		return { ok: false, error: "Tachyon Core filename version mismatch (" + name_tag + " != " + url_tag + ")" };

	if (expected_arch != "") {
		let base_arch = replace(as_string(expected_arch), "-musl", "");
		if (name_arch != base_arch)
			return { ok: false, error: "Tachyon Core architecture mismatch (" + name_arch + " != " + base_arch + ")" };
	}

	if (expected_ext != "" && name_ext != expected_ext && name_ext != "tar.gz")
		return { ok: false, error: "Tachyon Core package format mismatch (" + name_ext + " != " + expected_ext + ")" };

	return {
		ok: true,
		tag: url_tag,
		arch: name_arch,
		ext: name_ext,
		asset_name: asset_name,
		error: ""
	};
}

function resolve_tachyon_core_trusted_digest(release_json, asset_url, expected_tag, expected_arch, expected_ext) {
	let id = validate_tachyon_core_asset_identity(asset_url, expected_tag, expected_arch, expected_ext);
	if (!id.ok) {
		updates_log(id.error, "error");
		return { digest: "", source: "", error: id.error };
	}

	let pin = pinned_third_party_digest(asset_url);
	if (pin != "") {
		updates_log("Using verified local SHA256 pin for " + id.asset_name);
		return { digest: pin, source: "pin", error: "" };
	}

	let api_digest = "";
	if (as_string(release_json || "") != "") {
		let raw_api = lc(trim(helper_output_input(release_json, "release-asset-digest-by-url", [ asset_url ])));
		if (match(raw_api, /^[0-9a-f]{64}$/))
			api_digest = raw_api;
	}

	let manifest_url = replace(asset_url, /\/[^\/]+$/, "/SHA256SUMS");
	let manifest_digest = "";
	let manifest_text = http_get(manifest_url);
	if (as_string(manifest_text) != "") {
		if (as_string(release_json || "") != "") {
			let manifest_api_digest = lc(trim(helper_output_input(release_json, "release-asset-digest-by-url", [ manifest_url ])));
			if (match(manifest_api_digest, /^[0-9a-f]{64}$/)) {
				let actual_manifest_sha = text_sha256_via_tmp(manifest_text);
				if (actual_manifest_sha != manifest_api_digest) {
					let err = "Tachyon Core SHA256SUMS manifest digest mismatch (expected " + manifest_api_digest + ", got " + (actual_manifest_sha || "empty") + ")";
					updates_log(err, "error");
					return { digest: "", source: "", error: err };
				}
			}
		}
		let raw_manifest = lc(trim(helper_output_input(manifest_text, "checksum-manifest-digest", [ id.asset_name ])));
		if (match(raw_manifest, /^[0-9a-f]{64}$/))
			manifest_digest = raw_manifest;
	}

	if (api_digest != "" && manifest_digest != "" && api_digest != manifest_digest) {
		let err = "Conflicting SHA256 digests between GitHub Release API and SHA256SUMS for " + id.asset_name;
		updates_log(err, "error");
		return { digest: "", source: "", error: err };
	}

	if (manifest_digest != "") {
		let src = api_digest != "" ? "github_api+sha256sums" : "sha256sums";
		updates_log("Resolved official Tachyon Core SHA256 digest for " + id.asset_name + " from " + src);
		return { digest: manifest_digest, source: src, error: "" };
	}

	if (api_digest != "") {
		updates_log("Resolved official Tachyon Core SHA256 digest for " + id.asset_name + " from github_api");
		return { digest: api_digest, source: "github_api", error: "" };
	}

	let err = "Missing trusted SHA256 digest for Tachyon Core " + id.asset_name + " (not found in local pins, GitHub Release API, or release SHA256SUMS)";
	updates_log(err, "error");
	return { digest: "", source: "", error: err };
}

function trusted_third_party_digest(asset_url, untrusted_digest) {
	let pin = pinned_third_party_digest(asset_url);
	if (pin != "")
		return pin;
	if (getenv("ROUTEX_ALLOW_UNVERIFIED") == "1") {
		updates_log("No trusted pin for " + path_basename(asset_url) + "; using upstream digest (ROUTEX_ALLOW_UNVERIFIED=1)", "warn");
		return untrusted_digest;
	}
	updates_log("No trusted pin for " + path_basename(asset_url) + "; refusing unverified third-party component", "error");
	return "";
}

function validate_official_component_asset_identity(component, asset_url, expected_version, expected_arch, expected_ext) {
	let comp = as_string(component || "");
	let url = as_string(asset_url || "");
	let exp_ver = as_string(expected_version || "");
	let exp_arch = as_string(expected_arch || "");
	let exp_ext = as_string(expected_ext || "");
	let repo_re = null;
	if (comp == "zapret")
		repo_re = /^https:\/\/github\.com\/remittor\/zapret-openwrt\/releases\/download\/([A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)$/;
	else if (comp == "zapret2")
		repo_re = /^https:\/\/github\.com\/1andrevich\/zapret2-openwrt\/releases\/download\/([A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)$/;
	else if (comp == "byedpi")
		repo_re = /^https:\/\/github\.com\/DPITrickster\/ByeDPI-OpenWrt\/releases\/download\/([A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)$/;
	else
		return { ok: false, error: "Unsupported official component: " + comp };

	let m = match(url, repo_re);
	if (!m)
		return { ok: false, error: "Untrusted " + comp + " asset URL: " + url };

	let url_tag = m[1];
	let asset_name = m[2];
	let norm_tag = replace(url_tag, /^v/, "");
	let norm_exp_ver = replace(exp_ver, /^v/, "");

	if (comp == "zapret") {
		let ext_ok = exp_ext == "" ? "zip" : exp_ext;
		if (ext_ok != "zip" || !match(asset_name, /\.zip$/))
			return { ok: false, error: "Unexpected zapret package format: " + asset_name };
		let zm = match(asset_name, /^zapret_(v?[0-9][A-Za-z0-9.-]*)_([a-z0-9_-]+)\.zip$/);
		if (!zm)
			return { ok: false, error: "Unexpected zapret asset filename format: " + asset_name };
		let name_ver = replace(zm[1], /^v/, "");
		let name_arch = zm[2];
		if (name_ver != norm_tag)
			return { ok: false, error: "zapret filename version mismatch (" + zm[1] + " != " + url_tag + ")" };
		if (norm_exp_ver != "" && name_ver != norm_exp_ver)
			return { ok: false, error: "zapret release version mismatch (" + zm[1] + " != " + exp_ver + ")" };
		if (exp_arch != "" && name_arch != exp_arch)
			return { ok: false, error: "zapret architecture mismatch (" + name_arch + " != " + exp_arch + ")" };
		return { ok: true, tag: url_tag, version: name_ver, arch: name_arch, ext: "zip", asset_name, error: "" };
	}

	if (comp == "zapret2") {
		let z2m = match(asset_name, /^zapret2_([a-z0-9_-]+)\.(apk|ipk)$/);
		if (!z2m)
			return { ok: false, error: "Unexpected zapret2 asset filename format: " + asset_name };
		let name_arch = z2m[1];
		let name_ext = z2m[2];
		if (exp_ext != "" && name_ext != exp_ext)
			return { ok: false, error: "zapret2 package format mismatch (" + name_ext + " != " + exp_ext + ")" };
		if (exp_arch != "" && name_arch != exp_arch)
			return { ok: false, error: "zapret2 architecture mismatch (" + name_arch + " != " + exp_arch + ")" };
		if (norm_exp_ver != "" && norm_tag != norm_exp_ver)
			return { ok: false, error: "zapret2 release version mismatch (" + url_tag + " != " + exp_ver + ")" };
		return { ok: true, tag: url_tag, version: norm_tag, arch: name_arch, ext: name_ext, asset_name, error: "" };
	}

	// byedpi
	let bm = match(asset_name, /^byedpi_([0-9][A-Za-z0-9.-]*)_([a-z0-9_-]+)\.(apk|ipk)$/);
	if (!bm)
		return { ok: false, error: "Unexpected byedpi asset filename format: " + asset_name };
	let name_ver = replace(bm[1], /^v/, "");
	let name_arch = bm[2];
	let name_ext = bm[3];
	if (exp_ext != "" && name_ext != exp_ext)
		return { ok: false, error: "byedpi package format mismatch (" + name_ext + " != " + exp_ext + ")" };
	if (exp_arch != "" && name_arch != exp_arch)
		return { ok: false, error: "byedpi architecture mismatch (" + name_arch + " != " + exp_arch + ")" };
	let tag_base_ver = replace(norm_tag, /-.*$/, "");
	let name_base_ver = replace(name_ver, /-r?[0-9]+$/, "");
	if (name_ver != norm_tag && name_ver != tag_base_ver && name_base_ver != tag_base_ver)
		return { ok: false, error: "byedpi filename version mismatch (" + bm[1] + " != " + url_tag + ")" };
	if (norm_exp_ver != "" && name_ver != norm_exp_ver)
		return { ok: false, error: "byedpi release version mismatch (" + bm[1] + " != " + exp_ver + ")" };
	return { ok: true, tag: url_tag, version: name_ver, arch: name_arch, ext: name_ext, asset_name, error: "" };
}

function resolve_official_component_trusted_digest(component, release_json, asset_url, expected_version, expected_arch, expected_ext) {
	let id = validate_official_component_asset_identity(component, asset_url, expected_version, expected_arch, expected_ext);
	if (!id.ok) {
		updates_log(id.error, "error");
		return { digest: "", source: "", error: id.error };
	}

	let pin = pinned_third_party_digest(asset_url);
	if (pin != "") {
		updates_log("Using verified local SHA256 pin for " + id.asset_name);
		return { digest: pin, source: "pin", error: "" };
	}

	let api_digest = "";
	if (as_string(release_json || "") != "") {
		let raw_api = lc(trim(helper_output_input(release_json, "release-asset-digest-by-url", [ asset_url ])));
		if (match(raw_api, /^[0-9a-f]{64}$/))
			api_digest = raw_api;
	}

	let manifest_url = replace(asset_url, /\/[^\/]+$/, "/SHA256SUMS");
	let manifest_api_digest = "";
	if (as_string(release_json || "") != "") {
		let raw_m_api = lc(trim(helper_output_input(release_json, "release-asset-digest-by-url", [ manifest_url ])));
		if (match(raw_m_api, /^[0-9a-f]{64}$/))
			manifest_api_digest = raw_m_api;
	}

	let manifest_digest = "";
	let manifest_api_verified = false;
	if (manifest_api_digest != "") {
		let manifest_text = http_get(manifest_url);
		if (as_string(manifest_text) == "") {
			let err = "Failed to download " + component + " SHA256SUMS manifest for " + id.asset_name;
			updates_log(err, "error");
			return { digest: "", source: "", error: err };
		}
		let actual_manifest_sha = text_sha256_via_tmp(manifest_text);
		if (actual_manifest_sha != manifest_api_digest) {
			let err = component + " SHA256SUMS manifest digest mismatch (expected " + manifest_api_digest + ", got " + (actual_manifest_sha || "empty") + ")";
			updates_log(err, "error");
			return { digest: "", source: "", error: err };
		}
		manifest_api_verified = true;
		let raw_manifest = lc(trim(helper_output_input(manifest_text, "checksum-manifest-digest", [ id.asset_name ])));
		if (match(raw_manifest, /^[0-9a-f]{64}$/))
			manifest_digest = raw_manifest;
	}

	if (api_digest != "" && manifest_digest != "" && api_digest != manifest_digest) {
		let err = "Conflicting SHA256 digests between GitHub Release API and SHA256SUMS for " + id.asset_name;
		updates_log(err, "error");
		return { digest: "", source: "", error: err };
	}

	if (api_digest != "") {
		let src = manifest_digest != "" ? "github_api+sha256sums" : "github_api";
		updates_log("Resolved official " + component + " SHA256 digest for " + id.asset_name + " from " + src);
		return { digest: api_digest, source: src, error: "" };
	}

	if (manifest_digest != "" && manifest_api_verified) {
		updates_log("Resolved official " + component + " SHA256 digest for " + id.asset_name + " from sha256sums");
		return { digest: manifest_digest, source: "sha256sums", error: "" };
	}

	let err = "Missing trusted SHA256 digest for " + component + " " + id.asset_name + " (not found in local pins, GitHub Release API, or verified release SHA256SUMS)";
	updates_log(err, "error");
	return { digest: "", source: "", error: err };
}

function resolve_zapret_release(arch) {
	let release_json = fetch_github_release_json("remittor", "zapret-openwrt");
	if (release_json == "")
		return null;
	let resolved = trim(helper_output_input(release_json, "release-select-arch-suffix-asset", [ "zip", arch.candidates ]));
	let fields = split(resolved, "\t");
	if (length(fields) < 4)
		return null;
	let version = extract_zapret_bundle_version(fields[1]);
	if (version == "")
		version = trim(helper_output("string-remove-suffix", [ fields[1], ".zip" ]));
	let digest_info = resolve_official_component_trusted_digest("zapret", release_json, fields[2], version, fields[0], "zip");
	return {
		arch: fields[0],
		bundle_name: fields[1],
		bundle_url: fields[2],
		release_url: fields[3],
		version,
		asset_sha256: digest_info.digest,
		asset_digest_source: digest_info.source,
		asset_digest_error: digest_info.error
	};
}

function resolve_zapret2_release(arch) {
	let release_json = fetch_github_release_json("1andrevich", "zapret2-openwrt");
	if (release_json == "")
		return null;
	let asset_ext = is_apk() ? "apk" : "ipk";
	let resolved = trim(helper_output_input(release_json, "release-select-arch-suffix-asset", [ asset_ext, arch.candidates ]));
	let fields = split(resolved, "\t");
	if (length(fields) < 5)
		return null;
	// The assets carry no version, only the release tag does.
	let version = normalize_zapret_version(fields[4]);
	if (version == "")
		return null;
	let digest_info = resolve_official_component_trusted_digest("zapret2", release_json, fields[2], fields[4], fields[0], asset_ext);
	return {
		arch: fields[0],
		package_name: fields[1],
		package_url: fields[2],
		release_url: fields[3],
		version,
		asset_sha256: digest_info.digest,
		asset_digest_source: digest_info.source,
		asset_digest_error: digest_info.error
	};
}

function download_and_extract_zip_package(release, component) {
	let bundle_file = tmp_dir + "/" + release.bundle_name;
	if (!download_with_retry(release.bundle_url, bundle_file, release.bundle_name))
		return null;
	if (!verify_downloaded_asset_sha256(bundle_file, release.asset_sha256, release.bundle_name))
		return null;
	if (match(as_string(release.bundle_url || ""), /^https:\/\/github\.com\//))
		save_third_party_pin(release.bundle_url, release.asset_sha256);

	let inner_package_path = is_apk() ?
		select_inner_package_path(bundle_file, component, "", "apk") :
		select_inner_package_path(bundle_file, component, release.arch, "ipk");
	if (inner_package_path == "")
		return null;

	let package_name = path_basename(inner_package_path);
	let package_file = tmp_dir + "/" + package_name;
	if (!command_success(command_from_args([ "unzip", "-p", bundle_file, inner_package_path ]) + " >" + shell_quote(package_file)) ||
		!file_nonempty(package_file))
		return null;

	let version = as_string(release.version || "");
	if (version == "")
		version = extract_zapret_bundle_version(release.bundle_name);
	if (version == "")
		version = extract_arch_package_version(package_name, release.arch);

	return {
		name: package_name,
		file: package_file,
		version
	};
}

function download_zapret_bundle_package(release, component, action) {
	if (!ensure_package_tool("unzip", "unzip", component, action))
		action_fail(component, action, package_failure_message("Failed to install unzip"));
	return download_and_extract_zip_package(release, component);
}

function resolve_byedpi_release(arch) {
	let asset_ext = is_apk() ? "apk" : "ipk";
	let release_series = trim(helper_output("openwrt-release-series", [ "/etc/openwrt_release" ]));
	let releases_json = fetch_github_releases_json("DPITrickster", "ByeDPI-OpenWrt", "30");
	if (releases_json == "")
		return null;
	let resolved = trim(helper_output_input(releases_json, "byedpi-select-asset", [ release_series, asset_ext, arch.candidates ]));
	let fields = split(resolved, "\t");
	if (length(fields) < 4)
		return null;
	let version = extract_arch_package_version(fields[1], fields[0]);
	let digest_info = resolve_official_component_trusted_digest("byedpi", releases_json, fields[2], version, fields[0], asset_ext);
	return {
		arch: fields[0],
		package_name: fields[1],
		package_url: fields[2],
		release_url: fields[3],
		version,
		asset_sha256: digest_info.digest,
		asset_digest_source: digest_info.source,
		asset_digest_error: digest_info.error
	};
}

function download_release_package(release) {
	let package_file = tmp_dir + "/" + release.package_name;
	if (!download_with_retry(release.package_url, package_file, release.package_name) || !file_nonempty(package_file))
		return null;
	if (!verify_downloaded_asset_sha256(package_file, release.asset_sha256, release.package_name))
		return null;
	if (match(as_string(release.package_url || ""), /^https:\/\/github\.com\//))
		save_third_party_pin(release.package_url, release.asset_sha256);
	let version = as_string(release.version || "");
	if (version == "")
		version = extract_arch_package_version(release.package_name, release.arch);
	return {
		name: release.package_name,
		file: package_file,
		version
	};
}

function disable_standalone_service(name) {
	let init = "/etc/init.d/" + as_string(name);
	if (!file_exists(init))
		return;
	run_logged("Stopping standalone " + as_string(name) + " service", command_from_args([ init, "stop" ]));
	run_logged("Disabling standalone " + as_string(name) + " autostart", command_from_args([ init, "disable" ]));
}

function provider_installed(runtime_module) {
	return module_success([ runtime_module, "installed" ]);
}

function provider_package_version(runtime_module) {
	return trim(module_output([ runtime_module, "package-version" ]));
}

function install_zapret_like(component, action, runtime_module, resolve_fn, download_fn, label) {
	init_tmp_dir() || action_fail(component, action, "Failed to create temporary directory");
	let arch = resolve_arch_candidates();
	if (arch == null)
		action_fail(component, action, "Failed to detect package architecture");
	let release = null;
	retry_resolve("Resolving " + label + " package", function() {
		release = resolve_fn(arch);
		return release != null;
	});
	if (release == null)
		action_fail(component, action, "Failed to resolve " + label + " package for this router architecture");

	let installed = provider_installed(runtime_module);
	let current_version = provider_package_version(runtime_module);
	if (action == "check_update") {
		if (!installed)
			action_fail(component, action, label + " is not installed", current_version, release.version, "", release.release_url || "");
		check_success_compared(component, current_version, release.version, normalize_zapret_version(current_version), normalize_zapret_version(release.version), release.release_url || "");
	}

	if (as_string(release.asset_sha256 || "") == "")
		action_fail(component, action, release.asset_digest_error || ("Missing trusted SHA256 digest for " + label + " package"), current_version, release.version, "", release.release_url || "");

	let pkg = download_fn(release, component, action);
	if (pkg == null)
		action_fail(component, action, "Failed to download or verify " + label + " package", current_version, release.version, "", release.release_url || "");

	let expected_version = normalize_zapret_version(pkg.version || release.version || "");
	let prev_norm_version = normalize_zapret_version(current_version);
	let post_install_ok = function() {
		if (!pkg_is_installed(component) || !provider_installed(runtime_module))
			return false;
		let installed_ver = provider_package_version(runtime_module);
		if (installed_ver == "")
			return false;
		let installed_norm = normalize_zapret_version(installed_ver);
		if (installed && prev_norm_version != "" && expected_version != "" &&
			prev_norm_version != expected_version && installed_norm != expected_version)
			return false;
		updates_log("Package " + label + " (" + installed_ver + ") is installed despite package manager post-install script failure; continuing with RouteX setup", "warn");
		return true;
	};
	if (!run_logged_install("Installing " + label + " package " + pkg.name, pkg_install_files_command([ pkg.file ]), post_install_ok))
		action_fail(component, action, package_failure_message("Failed to install " + label + " package"), current_version, pkg.version, "", release.release_url || "");

	disable_standalone_service(component);
	restart_routex_after_successful_change();
	clear_version_caches();
	current_version = provider_package_version(runtime_module);
	if (current_version == "")
		current_version = "unknown";
	action_success(component, action, label + " package has been installed", current_version, pkg.version, 1, "latest", release.release_url || "");
}

function install_zapret(action) {
	install_zapret_like("zapret", action, LIB_DIR + "/providers/zapret/runtime.uc", resolve_zapret_release, download_zapret_bundle_package, "zapret");
}

function install_zapret2(action) {
	install_zapret_like("zapret2", action, LIB_DIR + "/providers/zapret2/runtime.uc", resolve_zapret2_release, download_release_package, "zapret2");
}

function install_byedpi(action) {
	init_tmp_dir() || action_fail("byedpi", action, "Failed to create temporary directory");
	let arch = resolve_arch_candidates();
	if (arch == null)
		action_fail("byedpi", action, "Failed to detect package architecture");
	let release = null;
	retry_resolve("Resolving ByeDPI package", function() {
		release = resolve_byedpi_release(arch);
		return release != null;
	});
	if (release == null)
		action_fail("byedpi", action, "Failed to resolve ByeDPI package for this router architecture");

	let runtime_module = LIB_DIR + "/providers/byedpi/runtime.uc";
	let installed = provider_installed(runtime_module);
	let current_version = provider_package_version(runtime_module);
	if (action == "check_update") {
		if (!installed)
			action_fail("byedpi", action, "ByeDPI is not installed", current_version, release.version);
		check_success("byedpi", current_version, release.version, release.release_url || "");
	}

	if (as_string(release.asset_sha256 || "") == "")
		action_fail("byedpi", action, release.asset_digest_error || "Missing trusted SHA256 digest for ByeDPI package", current_version, release.version);

	let pkg = download_release_package(release);
	if (pkg == null)
		action_fail("byedpi", action, "Failed to download or verify ByeDPI package", current_version, release.version);
	if (!run_logged_install("Installing ByeDPI package " + pkg.name, pkg_install_files_command([ pkg.file ])))
		action_fail("byedpi", action, package_failure_message("Failed to install ByeDPI package"), current_version, pkg.version);

	disable_standalone_service("byedpi");
	restart_routex_after_successful_change();
	clear_version_caches();
	current_version = provider_package_version(runtime_module);
	if (current_version == "")
		current_version = "unknown";
	action_success("byedpi", action, "ByeDPI package has been installed", current_version, pkg.version, 1, "latest", release.release_url || "");
}

function remove_optional_component(component, package_name, label, runtime_module) {
	if (!pkg_is_installed(package_name)) {
		if (provider_installed(runtime_module))
			action_fail(component, "remove", label + " exists outside the package manager and was not removed automatically");
		action_success(component, "remove", label + " is already removed", "", "", 0);
	}

	let current_version = provider_package_version(runtime_module);
	let command = is_apk() ?
		command_from_args([ "apk", "del", package_name ]) + " </dev/null" :
		command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null";
	if (!run_logged("Removing " + label + " package", command)) {
		if (pkg_is_installed(package_name) || provider_installed(runtime_module))
			action_fail(component, "remove", "Failed to remove " + label + " package", current_version);
		updates_log("Package " + label + " was removed despite package manager deinstall script failure; continuing", "warn");
	}

	clear_version_caches();
	if (provider_installed(runtime_module))
		action_fail(component, "remove", label + " package was removed, but provider files are still present", current_version);
	restart_routex_after_successful_change();
	action_success(component, "remove", label + " package has been removed", current_version, "", 1);
}

function read_sing_box_binary_version(binary, library_dir) {
	binary = as_string(binary);
	if (binary == "" || !file_exists(binary))
		return "";

	let command = command_from_args([ binary, "version" ]);
	if (as_string(library_dir || "") != "")
		command = command_env({ LD_LIBRARY_PATH: as_string(library_dir) }) + " " + command;

	return trim(helper_output_input(command_output(command), "stdin-first-line-last-field", []));
}

function validate_sing_box_extended_binary(binary, library_dir) {
	let version = read_sing_box_binary_version(binary, library_dir || "");
	return index(version, "extended") >= 0 ? version : "";
}

function move_file_portable(source_path, target_path) {
	if (fs.rename(source_path, target_path))
		return true;

	let staged_path = as_string(target_path) + ".routex-move." + owner_pid();
	remove_file(staged_path);
	if (!command_success_from_args([ "cp", "-p", source_path, staged_path ]) ||
		!fs.rename(staged_path, target_path)) {
		remove_file(staged_path);
		return false;
	}
	remove_file(source_path);
	return true;
}

function install_staged_file(source_path, target_path, mode) {
	let staged_path = as_string(target_path) + ".routex-new." + owner_pid();
	remove_file(staged_path);
	if (!command_success_from_args([ "cp", "-f", source_path, staged_path ]) ||
		!command_success_from_args([ "chmod", mode, staged_path ]) ||
		!fs.rename(staged_path, target_path)) {
		remove_file(staged_path);
		return false;
	}
	remove_file(source_path);
	return true;
}

function move_file_to_backup(target_path, backup_path) {
	if (!file_exists(target_path))
		return true;
	remove_file(backup_path);
	return move_file_portable(target_path, backup_path);
}

function compressed_backup_digest(path) {
	if (!command_success_from_args([ "gzip", "-t", path ]))
		return "";
	return trim(split(command_output("gzip -dc " + shell_quote(path) + " 2>/dev/null | sha256sum"), /[ \t]+/)[0] || "");
}

function restore_ram_backup(target, backup, mode) {
	let hash = require("singbox.provenance").hash_file;
	let digest = compressed_backup_digest(backup);
	if (match(digest, /^[0-9a-f]{64}$/) == null)
		return false;
	if (hash(target) == digest)
		return true;
	let staged = target + ".routex-restore." + owner_pid();
	remove_file(staged);
	if (!command_success("gzip -dc " + shell_quote(backup) + " >" + shell_quote(staged)) ||
		hash(staged) != digest || !command_success_from_args([ "chmod", mode, staged ]) ||
		!fs.rename(staged, target)) {
		remove_file(staged);
		return false;
	}
	return true;
}

function restore_sing_box_backup(backup_binary) {
	if (ram_extended_update && backup_binary == tmp_dir + "/ram-core/sing-box.gz")
		return restore_ram_backup("/usr/bin/sing-box", backup_binary, "0755");
	if (as_string(backup_binary) != "" && file_nonempty(backup_binary)) {
		if (!move_file_portable(backup_binary, "/usr/bin/sing-box"))
			return false;
		return command_success_from_args([ "chmod", "0755", "/usr/bin/sing-box" ]);
	}
	remove_file("/usr/bin/sing-box");
	return true;
}

function restore_file_backup(target_path, backup_path) {
	if (ram_extended_update && backup_path == tmp_dir + "/ram-core/libcronet.so.gz")
		return restore_ram_backup(target_path, backup_path, "0644");
	if (as_string(backup_path) != "") {
		// A named backup that was not created (or was lost) does not mean the
		// original was absent. Never delete the remaining target in that case.
		return file_nonempty(backup_path) && move_file_portable(backup_path, target_path);
	}
	remove_file(target_path);
	return fs.lstat(target_path) == null;
}

function restore_sing_box_service_from_marker(marker) {
	if (as_string(marker) == "tachyon-core" && file_nonempty("/usr/bin/tachyon-core"))
		return install_managed_sing_box_service_script(true);
	if (as_string(marker) == "extended-compressed" ||
		(!file_exists("/etc/init.d/sing-box") && file_nonempty("/usr/bin/sing-box")))
		return install_managed_sing_box_service_script(false);
	remove_managed_sing_box_service_script();
	return true;
}

function validate_sing_box_extended_asset_identity(asset_url, expected_tag, expected_arch, expected_ext, compressed) {
	let url = as_string(asset_url || "");
	let m = match(url, /^https:\/\/github\.com\/shtorm-7\/sing-box-extended\/releases\/download\/(v?[0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9._-]*)\/([A-Za-z0-9._-]+)$/);
	if (!m)
		return { ok: false, error: "Untrusted sing-box-extended asset URL: " + url };

	let url_tag = m[1];
	let asset_name = m[2];
	let norm_tag = replace(url_tag, /^v/, "");
	if (expected_tag != "" && url_tag != expected_tag && norm_tag != replace(as_string(expected_tag), /^v/, ""))
		return { ok: false, error: "sing-box-extended release tag mismatch (" + url_tag + " != " + expected_tag + ")" };

	if (compressed) {
		let cm = match(asset_name, /^sing-box-([0-9][A-Za-z0-9.-]*)-linux-([a-z0-9_-]+)-compressed\.tar\.gz$/);
		if (!cm)
			return { ok: false, error: "Unexpected sing-box-extended compressed filename format: " + asset_name };
		let name_ver = cm[1];
		let name_arch = cm[2];
		if (name_ver != norm_tag)
			return { ok: false, error: "sing-box-extended compressed version mismatch (" + name_ver + " != " + norm_tag + ")" };
		if (expected_arch != "" && name_arch != expected_arch)
			return { ok: false, error: "sing-box-extended compressed architecture mismatch (" + name_arch + " != " + expected_arch + ")" };
		return { ok: true, tag: url_tag, version: name_ver, arch: name_arch, ext: "tar.gz", asset_name, error: "" };
	}

	let pm = match(asset_name, /^sing-box-extended_([0-9][A-Za-z0-9.-]*)_openwrt_([a-z0-9_-]+)\.(apk|ipk)$/);
	if (!pm)
		return { ok: false, error: "Unexpected sing-box-extended package filename format: " + asset_name };
	let name_ver = pm[1];
	let name_arch = pm[2];
	let name_ext = pm[3];
	if (name_ver != norm_tag)
		return { ok: false, error: "sing-box-extended package version mismatch (" + name_ver + " != " + norm_tag + ")" };
	if (expected_arch != "" && name_arch != expected_arch)
		return { ok: false, error: "sing-box-extended package architecture mismatch (" + name_arch + " != " + expected_arch + ")" };
	if (expected_ext != "" && name_ext != expected_ext)
		return { ok: false, error: "sing-box-extended package format mismatch (" + name_ext + " != " + expected_ext + ")" };
	return { ok: true, tag: url_tag, version: name_ver, arch: name_arch, ext: name_ext, asset_name, error: "" };
}

function resolve_sing_box_extended_trusted_digest(release_json, asset_url, expected_tag, expected_arch, expected_ext, compressed) {
	let id = validate_sing_box_extended_asset_identity(asset_url, expected_tag, expected_arch, expected_ext, compressed);
	if (!id.ok) {
		updates_log(id.error, "error");
		return { digest: "", source: "", error: id.error };
	}

	let pin = pinned_third_party_digest(asset_url);
	if (pin != "") {
		updates_log("Using verified local SHA256 pin for " + id.asset_name);
		return { digest: pin, source: "pin", error: "" };
	}

	let api_digest = "";
	if (as_string(release_json || "") != "") {
		let raw_api = lc(trim(helper_output_input(release_json, "release-asset-digest-by-url", [ asset_url ])));
		if (match(raw_api, /^[0-9a-f]{64}$/))
			api_digest = raw_api;
	}

	let manifest_url = replace(asset_url, /\/[^\/]+$/, "/SHA256SUMS");
	let manifest_api_digest = "";
	if (as_string(release_json || "") != "") {
		let raw_m_api = lc(trim(helper_output_input(release_json, "release-asset-digest-by-url", [ manifest_url ])));
		if (match(raw_m_api, /^[0-9a-f]{64}$/))
			manifest_api_digest = raw_m_api;
	}

	let manifest_digest = "";
	let manifest_api_verified = false;
	if (manifest_api_digest != "") {
		let manifest_text = http_get(manifest_url);
		if (as_string(manifest_text) == "") {
			let err = "Failed to download sing-box-extended SHA256SUMS manifest for " + id.asset_name;
			updates_log(err, "error");
			return { digest: "", source: "", error: err };
		}
		let actual_manifest_sha = text_sha256_via_tmp(manifest_text);
		if (actual_manifest_sha != manifest_api_digest) {
			let err = "sing-box-extended SHA256SUMS manifest digest mismatch (expected " + manifest_api_digest + ", got " + (actual_manifest_sha || "empty") + ")";
			updates_log(err, "error");
			return { digest: "", source: "", error: err };
		}
		manifest_api_verified = true;
		let raw_manifest = lc(trim(helper_output_input(manifest_text, "checksum-manifest-digest", [ id.asset_name ])));
		if (match(raw_manifest, /^[0-9a-f]{64}$/))
			manifest_digest = raw_manifest;
	}

	if (api_digest != "" && manifest_digest != "" && api_digest != manifest_digest) {
		let err = "Conflicting SHA256 digests between GitHub Release API and SHA256SUMS for " + id.asset_name;
		updates_log(err, "error");
		return { digest: "", source: "", error: err };
	}

	if (api_digest != "") {
		let src = manifest_digest != "" ? "github_api+sha256sums" : "github_api";
		updates_log("Resolved official sing-box-extended SHA256 digest for " + id.asset_name + " from " + src);
		return { digest: api_digest, source: src, error: "" };
	}

	if (manifest_digest != "" && manifest_api_verified) {
		updates_log("Resolved official sing-box-extended SHA256 digest for " + id.asset_name + " from sha256sums");
		return { digest: manifest_digest, source: "sha256sums", error: "" };
	}

	let err = "Missing trusted SHA256 digest for sing-box-extended " + id.asset_name + " (not found in local pins, GitHub Release API, or verified release SHA256SUMS)";
	updates_log(err, "error");
	return { digest: "", source: "", error: err };
}

function core_release_asset_digest(release_json, asset_url) {
	if (match(as_string(asset_url || ""), /^https:\/\/github\.com\/shtorm-7\/sing-box-extended\/releases\/download\//)) {
		let is_comp = match(as_string(asset_url), /-compressed\.tar\.gz$/) != null;
		let info = resolve_sing_box_extended_trusted_digest(release_json, asset_url, "", "", "", is_comp);
		return info.digest;
	}
	let untrusted = trim(helper_output_input(release_json, "release-asset-digest-by-url", [ asset_url ]));
	if (untrusted == "" && match(asset_url, /^https:\/\/github\.com\/(Dushnilin\/tachyon-core|shtorm-7\/sing-box-extended)\/releases\/download\/[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/)) {
		let manifest_url = replace(asset_url, /\/[^\/]+$/, "/SHA256SUMS");
		untrusted = trim(helper_output_input(http_get(manifest_url), "checksum-manifest-digest", [ path_basename(asset_url) ]));
	}
	return trusted_third_party_digest(asset_url, untrusted);
}

function resolve_sing_box_extended_arch_suffix() {
	let host_arch = trim(command_output_from_args([ "uname", "-m" ]));
	let distrib_arch = read_openwrt_release_value("DISTRIB_ARCH");
	return trim(helper_output("sing-box-extended-arch-suffix", [ host_arch, distrib_arch ]));
}

function sing_box_extended_tag_is_stable(tag) {
	tag = lc(as_string(tag));
	return tag != "" && index(tag, "alpha") < 0 && index(tag, "beta") < 0 && index(tag, "rc") < 0;
}

function set_sing_box_extended_release_from_json(release_json, compressed) {
	if (as_string(release_json) == "")
		return null;
	let tag = trim(helper_output_input(release_json, "object-get-default", [ "tag_name", "" ]));
	if (!sing_box_extended_tag_is_stable(tag))
		return null;

	let asset_url = "";
	let expected_arch = "";
	let expected_ext = "";
	if (compressed) {
		let arch_suffix = resolve_sing_box_extended_arch_suffix();
		if (arch_suffix == "")
			return null;
		expected_arch = arch_suffix;
		expected_ext = "tar.gz";
		asset_url = trim(helper_output_input(release_json, "sing-box-extended-asset-url", [ arch_suffix, "0", "1" ]));
	}
	else {
		let distrib_arch = read_openwrt_release_value("DISTRIB_ARCH");
		if (distrib_arch == "")
			return null;
		let asset_ext = is_apk() ? "apk" : "ipk";
		expected_arch = distrib_arch;
		expected_ext = asset_ext;
		asset_url = trim(helper_output_input(release_json, "sing-box-extended-package-asset-url", [ distrib_arch, asset_ext ]));
	}

	if (asset_url == "")
		return null;

	let asset_size = int(trim(helper_output_input(
		release_json,
		"release-asset-size-by-url",
		[ asset_url ]
	)) || "0");
	let digest_info = resolve_sing_box_extended_trusted_digest(release_json, asset_url, tag, expected_arch, expected_ext, compressed);

	return {
		tag,
		release_url: trim(helper_output_input(release_json, "object-get-default", [ "html_url", "" ])),
		asset_url,
		asset_name: path_basename(asset_url),
		asset_size,
		asset_sha256: digest_info.digest,
		asset_digest_source: digest_info.source,
		asset_digest_error: digest_info.error
	};
}

function resolve_sing_box_extended_release(compressed) {
	if (selected_release) return selected_release;
	let release_json = fetch_github_release_json("shtorm-7", "sing-box-extended");
	let resolved = set_sing_box_extended_release_from_json(release_json, compressed);
	if (resolved != null)
		return resolved;

	let releases_json = fetch_github_releases_json("shtorm-7", "sing-box-extended", "30");
	if (releases_json == "")
		return null;
	let tag = trim(helper_output_input(releases_json, "sing-box-extended-release-tag", []));
	if (tag == "")
		return null;
	release_json = helper_output_input(releases_json, "release-by-tag", [ tag ]);
	return set_sing_box_extended_release_from_json(release_json, compressed);
}

function capture_checked_two_stage_pipe(stage1, stage2) {
	let rc_file = "/tmp/.rx_tar_pipe_" + owner_pid() + "_" + clock()[0] + "_" + clock()[1] + ".rc";
	let cmd = "( ( " + stage1 + " ); _rc=$?; [ $_rc -eq 0 ] || printf '%s\\n' $_rc > " + shell_quote(rc_file) + " ) | " + stage2;
	let res = command_capture(cmd);
	let s1_raw = fs.readfile(rc_file);
	fs.unlink(rc_file);
	let s1_rc = (s1_raw != null && trim(s1_raw) != "") ? int(trim(s1_raw)) : 0;
	if (res.status != 0 || s1_rc != 0)
		return { status: res.status != 0 ? res.status : s1_rc, output: "" };
	return res;
}

function rollback_archive_field(path, field) {
	let metadata = "";
	if (is_apk()) {
		metadata = command_output_from_args([ "apk", "--allow-untrusted", "adbdump", path ]);
	} else {
		let res = capture_checked_two_stage_pipe(
			"(tar -xzOf " + shell_quote(path) + " control.tar.gz 2>/dev/null || tar -xzOf " +
				shell_quote(path) + " ./control.tar.gz 2>/dev/null)",
			"tar -xzOf - ./control 2>/dev/null"
		);
		metadata = res.status == 0 ? res.output : "";
	}
	let key = (is_apk() ? field : field == "name" ? "Package" : field == "version" ? "Version" :
		field == "arch" ? "Architecture" : "Installed-Size") + ":";
	for (let line in split(metadata, "\n")) {
		line = trim(line);
		if (substr(line, 0, length(key)) == key)
			return trim(substr(line, length(key)));
	}
	return "";
}

function rollback_archive_digest(path) {
	let value = split(trim(command_output_from_args([ "sha256sum", path ])), /\s+/)[0];
	return match(as_string(value), /^[0-9a-f]{64}$/) != null ? value : "";
}

function rollback_ipk_unpacked_bytes(path) {
	// OpenWrt producers have used both bytes and KiB for Installed-Size.
	// Measure the actual archive as a lower bound instead of trusting that unit.
	let res = capture_checked_two_stage_pipe(
		"(tar -xzOf " + shell_quote(path) + " data.tar.gz 2>/dev/null || tar -xzOf " +
			shell_quote(path) + " ./data.tar.gz 2>/dev/null)",
		"tar -tvzf - 2>/dev/null"
	);
	if (res.status != 0)
		return -1;
	let total = 0;
	for (let line in split(res.output, "\n")) {
		let fields = split(trim(line), /\s+/);
		if (length(fields) >= 3 && match(fields[2], /^[0-9]+$/) != null)
			total += int(fields[2]);
	}
	return total;
}

function rollback_archive_info(path, name, version) {
	if (!file_nonempty(path) || rollback_archive_field(path, "name") != name ||
		version == "" || rollback_archive_field(path, "version") != version)
		return null;
	let arch = rollback_archive_field(path, "arch");
	let supported = arch == "all" || arch == "noarch";
	if (is_apk()) {
		supported = supported || arch == trim(command_output_from_args([ "apk", "--print-arch" ])) ||
			arch == read_openwrt_release_value("DISTRIB_ARCH");
		if (!command_success_from_args([ "apk", "verify", "--allow-untrusted", path ]))
			return null;
	}
	else {
		for (let line in split(command_output_from_args([ "opkg", "print-architecture" ]), "\n")) {
			let fields = split(trim(line), /\s+/);
			if (length(fields) > 1 && fields[1] == arch)
				supported = true;
		}
		let verify_res = capture_checked_two_stage_pipe(
			"(tar -xzOf " + shell_quote(path) + " data.tar.gz 2>/dev/null || tar -xzOf " +
				shell_quote(path) + " ./data.tar.gz 2>/dev/null)",
			"tar -tzf - >/dev/null 2>&1"
		);
		if (verify_res.status != 0)
			return null;
	}
	let size_text = as_string(rollback_archive_field(path, "installed-size"));
	if (match(size_text, /^[0-9]+$/) == null)
		return null;
	let size = int(size_text);
	if (!is_apk()) {
		let unpacked = rollback_ipk_unpacked_bytes(path);
		if (unpacked < 0)
			return null;
		if (unpacked > size)
			size = unpacked;
	}
	let digest = rollback_archive_digest(path);
	// Empty musl compatibility packages (libpthread/librt) are valid members
	// of the dependency closure. Missing or malformed sizes were rejected above.
	if (arch == "" || !supported || size < 0 || digest == "")
		return null;
	return { path, name, version, size, digest };
}

// Resolve the installed dependency closure, including providers selected by apk.
// Unknown formats or unresolved dependencies abort before any service is stopped.
function rollback_installed_packages(name, version) {
	if (is_apk()) {
		let output = command_output_from_args([ "apk", "query", "--from", "installed", "--recursive",
			"--format", "json", "--fields", "name,version", name + "=" + version ]);
		let packages = null;
		try { packages = json(output); } catch (e) { return null; }
		if (type(packages) != "array" || length(packages) == 0)
			return null;
		let found = false;
		for (let item in packages) {
			if (as_string(item.name) == "" || as_string(item.version) == "" ||
				installed_package_version(item.name) != item.version)
				return null;
			if (item.name == name && item.version == version)
				found = true;
		}
		return found ? packages : null;
	}
	let installed = {};
	let providers = {};
	for (let record in split(read_file("/usr/lib/opkg/status"), "\n\n")) {
		let fields = {};
		for (let line in split(record, "\n")) {
			let pos = index(line, ":");
			if (pos > 0)
				fields[substr(line, 0, pos)] = trim(substr(line, pos + 1));
		}
		if (!fields.Package || !fields.Version || !match(as_string(fields.Status), / installed$/))
			continue;
		installed[fields.Package] = { name: fields.Package, version: fields.Version,
			depends: as_string(fields.Depends) + "," + as_string(fields["Pre-Depends"]) };
		for (let provided in split(as_string(fields.Provides), ",")) {
			let alias = replace(trim(provided), /[ (=<>].*$/, "");
			if (alias != "")
				providers[alias] = fields.Package;
		}
	}
	if (!installed[name] || installed[name].version != version)
		return null;
	let queue = [ name ];
	let seen = {};
	let packages = [];
	for (let i = 0; i < length(queue); i++) {
		let current = queue[i];
		if (seen[current])
			continue;
		seen[current] = true;
		let item = installed[current];
		if (!item || length(packages) >= 128)
			return null;
		push(packages, item);
		for (let dependency in split(item.depends, ",")) {
			if (trim(dependency) == "")
				continue;
			let resolved = "";
			for (let alternative in split(dependency, "|")) {
				let candidate = replace(trim(alternative), /[ (=<>].*$/, "");
				if (installed[candidate] || providers[candidate]) {
					resolved = installed[candidate] ? candidate : providers[candidate];
					break;
				}
			}
			if (resolved == "")
				return null;
			push(queue, resolved);
		}
	}
	return packages;
}

function rollback_repository_size(name, version) {
	if (is_apk()) {
		let output = command_output_from_args([ "apk", "query", "--from", "repositories", "--format", "json",
			"--fields", "name,version,file-size", name + "=" + version ]);
		try {
			let packages = json(output);
			if (type(packages) == "array")
				for (let item in packages)
					if (item.name == name && item.version == version)
						return int(item["file-size"]);
		} catch (e) { return 0; }
		return 0;
	}
	for (let record in split(command_output_from_args([ "opkg", "info", name ]), "\n\n")) {
		let fields = {};
		for (let line in split(record, "\n")) {
			let pos = index(line, ":");
			if (pos > 0)
				fields[substr(line, 0, pos)] = trim(substr(line, pos + 1));
		}
		if (fields.Package == name && fields.Version == version && int(fields.Size) > 0)
			return int(fields.Size);
	}
	return 0;
}

function stage_rollback_archive(name, version, directory) {
	let download_size = rollback_repository_size(name, version);
	if (download_size > 0 && !ensure_tmp_download_capacity(download_size, "rollback " + name))
		return null;
	let command = is_apk() ? command_from_args([ "apk", "fetch", "-o", directory, name + "=" + version ]) :
		"cd " + shell_quote(directory) + " && " + command_from_args([ "opkg", "download", name ]);
	// opkg cannot select an old version with download: metadata below MUST match.
	if (download_size > 0 && run_logged("Staging exact rollback package " + name + " " + version, command)) {
		for (let file in (fs.glob(directory + (is_apk() ? "/*.apk" : "/*.ipk")) || [])) {
			let info = rollback_archive_info(file, name, version);
			if (info != null)
				return info;
		}
	}
	if (name != "sing-box-extended")
		return null;
	let upstream_version = replace(version, /-r?[0-9]+$/, "");
	// The executable identifies the release unambiguously; only trust it if
	// its numeric APK representation exactly matches the installed package.
	if (is_apk()) {
		let executable_version = normalize_sing_box_version(sing_box_runtime_output("version", []));
		if (require("components.core_candidate").extended_apk_version_matches(version, executable_version))
			upstream_version = executable_version;
	}
	for (let tag in [ "v" + upstream_version, upstream_version ]) {
		let metadata = http_get("https://api.github.com/repos/shtorm-7/sing-box-extended/releases/tags/" + tag);
		let release = set_sing_box_extended_release_from_json(metadata, false);
		if (release == null || !ensure_tmp_download_capacity(release.asset_size, release.asset_name))
			continue;
		let expected_digest = "";
		try {
			let document = json(metadata);
			for (let asset in (document.assets || []))
				if (asset.browser_download_url == release.asset_url &&
					match(as_string(asset.digest), /^sha256:[0-9a-f]{64}$/))
					expected_digest = substr(asset.digest, 7);
		} catch (e) { continue; }
		if (expected_digest == "")
			continue;
		let file = directory + "/" + release.asset_name;
		if (download_with_retry(release.asset_url, file, "previous sing-box-extended package")) {
			let info = rollback_archive_info(file, name, version);
			if (info != null && info.digest == expected_digest)
				return info;
		}
	}
	return null;
}

function stage_previous_sing_box_package(variant, action, verified_core_only) {
	rollback_package = null;
	rollback_package_files = [];
	rollback_packages = [];
	rollback_apk_world = null;
	retain_rollback_files = false;
	let name = variant == "tiny" ? "sing-box-tiny" : variant == "stable" ? "sing-box" :
		variant == "extended" ? "sing-box-extended" : "";
	if (name == "")
		return true;
	if (!init_tmp_dir())
		return false;
	if (is_apk()) {
		rollback_apk_world = fs.readfile("/etc/apk/world");
		if (rollback_apk_world == null)
			return false;
	}
	// Verified isolated APK transactions cannot replace dependencies. Do
	// not require obsolete archives for packages that will remain installed.
	let packages = (isolated_extended_apk_update || (is_apk() && (variant == "extended" || variant == "stable" || variant == "tiny") && verified_core_only)) ?
		[ { name, version: installed_package_version(name) } ] :
		rollback_installed_packages(name, installed_package_version(name));
	if (packages == null)
		return false;
	let directory = tmp_dir + "/rollback";
	if (!ensure_dir(directory) || !ensure_dir(directory + "/empty"))
		return false;
	if (is_apk() && !write_file(directory + "/apk.world", rollback_apk_world))
		return false;
	if (!is_apk() && !write_file(directory + "/offline.conf", "dest root /\nlists_dir ext " + directory +
		"/empty\n" + command_output_from_args([ "opkg", "print-architecture" ])))
		return false;
	let total_size = 0;
	for (let item in packages) {
		let info = stage_rollback_archive(item.name, item.version, directory);
		if (info == null) {
			updates_log("Cannot stage exact rollback package " + item.name + " " + item.version, "err");
			return false;
		}
		total_size += info.size;
		push(rollback_packages, info);
		push(rollback_package_files, info.path);
		if (info.name == name)
			rollback_package = info;
	}
	if (!write_file(directory + "/packages.json", sprintf("%J\n", rollback_packages)))
		return false;
	ensure_install_storage("sing_box", action, total_size);
	return rollback_package != null;
}

function rollback_files_valid() {
	if (length(rollback_packages) == 0)
		return false;
	for (let info in rollback_packages)
		if (!file_nonempty(info.path) || rollback_archive_digest(info.path) != info.digest)
			return false;
	return true;
}

function restore_rollback_apk_world() {
	if (!is_apk() || rollback_apk_world == null)
		return true;
	if (rollback_package && rollback_package.apk_transition)
		return write_apk_transition_world(rollback_apk_world, rollback_package.apk_transition);
	// Local apk add installs the exact archives but adds their identity pins to
	// world. Packages have already been restored; restore only original intent,
	// leaving the package manager's installed database untouched.
	let staged = "/etc/apk/world.routex-rollback." + owner_pid();
	if (!write_file(staged, rollback_apk_world) || !fs.rename(staged, "/etc/apk/world")) {
		remove_file(staged);
		return false;
	}
	return true;
}

function pkg_install_rollback_files(files) {
	if (!rollback_files_valid())
		return false;
	let directory = tmp_dir + "/rollback";
	let args = is_apk() ? [ "apk", "add", "--no-network", "--allow-untrusted" ] :
		[ "opkg", "-f", directory + "/offline.conf", "install", "--force-overwrite", "--force-reinstall", "--force-downgrade" ];
	for (let file in files)
		push(args, file);
	let command = (is_apk() ? "" : "OPKG_CONF_DIR=" + shell_quote(directory + "/empty") + " ") + command_from_args(args);
	if (rollback_package && rollback_package.apk_transition)
		return apply_apk_core_transition(rollback_package.apk_transition, rollback_package.name,
			rollback_package.path, rollback_package.version);
	if (isolated_extended_apk_update) {
		if (!isolated_apk_plan_is_core_only(command_output(isolated_apk_core_command(files, true) + " 2>/dev/null")))
			return false;
		command = isolated_apk_core_command(files, false);
	}
	let installed = run_logged_install("Restoring staged sing-box packages without network", command + " </dev/null");
	// A failed transaction can also have changed world; do not leave dependency
	// pins behind even when the caller must fall back to the binary backup.
	let world_restored = restore_rollback_apk_world();
	if (!installed || !world_restored)
		return false;
	for (let info in rollback_packages)
		if (installed_package_version(info.name) != info.version)
			return false;
	return true;
}

function sync_routex_core_engine(marker) {
	let engine = as_string(marker) == "tachyon-core" ? "tachyon-core" : "sing-box";
	if (uci_core.available() && uci_core.exists("routex.settings")) {
		uci_core.set("routex.settings.core_engine", engine);
		uci_core.commit("routex");
	}
}

function write_sing_box_variant_state(marker, version) {
	sync_routex_core_engine(marker);
	if (!sing_box_runtime_success("write-variant-marker", [ marker ]))
		updates_log("Failed to write sing-box variant marker", "warn");
	if (!sing_box_runtime_success("write-version-state", [ version ]))
		updates_log("Failed to write sing-box version state", "warn");
}

function restore_sing_box_variant_state(previous_marker, previous_version_state) {
	sync_routex_core_engine(previous_marker);
	sing_box_runtime_success("restore-variant-marker", [ previous_marker ]);
	sing_box_runtime_success("restore-version-state", [ previous_version_state ]);
}

function replace_sing_box_package_variant(target_package, conflict_package, target_version) {
	prepare_sing_box_package_service_install();
	if (rollback_package && rollback_package.apk_transition) {
		let transition = rollback_package.apk_transition;
		return target_package == transition.target_name && target_version == transition.target_version &&
			apply_apk_core_transition(transition, transition.target_name, transition.target_file, transition.target_version);
	}
	if ((as_string(conflict_package) == "" || !pkg_is_installed(conflict_package)) &&
		(target_package == "sing-box-extended" || !pkg_is_installed("sing-box-extended")))
		return pkg_install_name_downgrade(target_package, target_version);

	if (target_package != "sing-box-extended" && !pkg_remove_sing_box_conflict("sing-box-extended"))
		return false;
	if (as_string(conflict_package) != "" && !pkg_remove_sing_box_conflict(conflict_package))
		return false;
	return pkg_install_name_downgrade(target_package, target_version);
}

function sing_box_variant_is_package_managed(variant) {
	return variant == "stable" || variant == "tiny" || variant == "extended";
}

function restore_sing_box_package_variant(previous_variant) {
	if (sing_box_variant_is_package_managed(previous_variant)) {
		let name = previous_variant == "tiny" ? "sing-box-tiny" : previous_variant == "stable" ? "sing-box" : "sing-box-extended";
		if (rollback_package == null || rollback_package.name != name || length(rollback_package_files) == 0)
			return false;
		for (let file in rollback_package_files)
			if (!file_nonempty(file))
				return false;
		if (!rollback_files_valid())
			return false;
		prepare_sing_box_package_service_install();
		if (isolated_extended_apk_update || rollback_package.apk_transition)
			return pkg_install_rollback_files(rollback_package_files) &&
				installed_package_version(name) == rollback_package.version;
		// Removing even the same package ensures apk restores missing payload
		// files after a failure that happened before the old package was removed.
		for (let other in [ "sing-box-tiny", "sing-box", "sing-box-extended" ])
			if (!pkg_remove_sing_box_conflict(other))
				return false;
		return pkg_install_rollback_files(rollback_package_files) &&
			installed_package_version(name) == rollback_package.version;
	}
	if (previous_variant == "not-installed") {
		pkg_remove_sing_box_conflict("sing-box-extended");
		pkg_remove_sing_box_conflict("sing-box-tiny");
		pkg_remove_sing_box_conflict("sing-box");
		remove_managed_sing_box_service_script();
		remove_file("/usr/bin/sing-box");
		return true;
	}
	return false;
}


function preserve_core_migration_settings(previous_core, target_core) {
	ensure_dir("/etc/routex");
	let preserved = false;
	if (file_nonempty(CONFIG_FILE)) {
		if (command_success_from_args([ "cp", "-f", CONFIG_FILE, "/etc/routex/core-migration.uci" ]))
			preserved = true;
	}
	let meta = sprintf("%J\n", {
		previous_core: as_string(previous_core),
		target_core: as_string(target_core),
		saved_at: now_seconds(),
		config_file: CONFIG_FILE,
		migration_file: "/etc/routex/core-migration.uci",
		preserved
	});
	write_file("/etc/routex/core-migration.json", meta);
	return preserved;
}

function restore_core_migration_settings_if_needed() {
	if (!file_nonempty(CONFIG_FILE) && file_nonempty("/etc/routex/core-migration.uci"))
		command_success_from_args([ "cp", "-f", "/etc/routex/core-migration.uci", CONFIG_FILE ]);
}

function remove_tachyon_core_packages_and_files() {
	disable_standalone_service("tachyon-core");
	if (pkg_is_installed("tachyon-core"))
		run_logged_pkg_remove_sing_box_conflict("tachyon-core", "Removing tachyon-core package");
	remove_file("/usr/bin/tachyon-core");
	remove_file("/etc/init.d/tachyon-core");
	remove_file("/etc/config/tachyon-core");
	command_success_from_args([ "rm", "-rf", "/etc/tachyon-core" ]);
	return true;
}

function remove_sing_box_packages_and_files() {
	for (let item in [
		[ "sing-box-extended", "Removing sing-box-extended package" ],
		[ "sing-box-tiny", "Removing sing-box-tiny package" ],
		[ "sing-box", "Removing sing-box package" ]
	]) {
		if (!run_logged_pkg_remove_sing_box_conflict(item[0], item[1]))
			return false;
	}
	remove_managed_sing_box_service_script();
	remove_file("/usr/bin/sing-box");
	remove_file("/usr/lib/libcronet.so");
	if (file_exists("/etc/init.d/sing-box")) {
		command_success_from_args([ "/etc/init.d/sing-box", "stop" ]);
		command_success_from_args([ "/etc/init.d/sing-box", "disable" ]);
		remove_file("/etc/init.d/sing-box");
	}
	return true;
}

function remove_active_core() {
	init_tmp_dir() || action_fail("sing_box", "remove", "Failed to create temporary directory");
	let current_variant = sing_box_runtime_output("variant", []);
	let current_version = sing_box_runtime_output("version", []);

	if (!file_exists("/usr/bin/sing-box") && !file_exists("/usr/bin/tachyon-core")) {
		sing_box_runtime_success("clear-variant-marker", []);
		sing_box_runtime_success("clear-version-state", []);
		clear_version_caches();
		action_success("sing_box", "remove", "Core is already removed", "", "", 0);
	}

	preserve_core_migration_settings(current_variant, "removed");
	stop_routex_before_sing_box_change();

	let removed_ok = false;
	let label = "sing-box";
	if (current_variant == "tachyon-core") {
		label = "Tachyon Core";
		removed_ok = remove_tachyon_core_packages_and_files();
		remove_managed_sing_box_service_script();
		if (file_exists("/etc/init.d/sing-box") && !file_exists("/usr/bin/sing-box"))
			remove_file("/etc/init.d/sing-box");
	}
	else {
		removed_ok = remove_sing_box_packages_and_files();
	}

	if (!removed_ok)
		action_fail("sing_box", "remove", "Failed to remove " + label + "; RouteX settings are preserved in /etc/config/routex", current_version);

	if (file_exists("/usr/bin/tachyon-core") && !file_exists("/usr/bin/sing-box")) {
		let tc_ver = trim(command_output_from_args([ "sh", "-c", "tachyon-core version 2>/dev/null | head -n 1 | awk '{print $NF}'" ]));
		write_sing_box_variant_state("tachyon-core", tc_ver);
		install_managed_sing_box_service_script(true);
		clear_version_caches();
		action_success("sing_box", "remove", label + " has been removed; switched state to remaining Tachyon Core and preserved RouteX settings for migration", current_version, "", 1);
	}
	if (file_exists("/usr/bin/sing-box") && !file_exists("/usr/bin/tachyon-core")) {
		let sb_ver = read_sing_box_binary_version("/usr/bin/sing-box", "/usr/lib");
		let next_variant = sing_box_runtime_success("is-extended", [ sb_ver ]) ? "extended" :
			(pkg_is_installed("sing-box-tiny") ? "tiny" : "stable");
		write_sing_box_variant_state(next_variant, sb_ver);
		clear_version_caches();
		action_success("sing_box", "remove", label + " has been removed; switched state to remaining sing-box and preserved RouteX settings for migration", current_version, "", 1);
	}

	sing_box_runtime_success("clear-variant-marker", []);
	sing_box_runtime_success("clear-version-state", []);
	if (uci_core.available() && uci_core.exists("routex.settings")) {
		uci_core.set("routex.settings.core_engine", "sing-box");
		uci_core.commit("routex");
	}
	clear_version_caches();
	updates_log("Removed " + label + "; preserved " + CONFIG_FILE + " and /etc/routex/core-migration.uci for core migration");
	action_success("sing_box", "remove", label + " has been removed; RouteX settings preserved for core migration", current_version, "", 1);
}

function restore_sing_box_install_backup(previous_variant, backup_binary) {
	if (previous_variant == "tachyon-core") {
		if (as_string(backup_binary) != "" && file_nonempty(backup_binary)) {
			if (!install_staged_file(backup_binary, "/usr/bin/tachyon-core", "0755"))
				return false;
		}
		return file_nonempty("/usr/bin/tachyon-core");
	}
	if (sing_box_variant_is_package_managed(previous_variant)) {
		if (restore_sing_box_package_variant(previous_variant))
			return true;
		retain_rollback_files = true;
		// A failed install may have left a new payload. Release it before the
		// RAM fallback, otherwise restoration itself would require two cores.
		if (ram_extended_update)
			remove_file("/usr/bin/sing-box");
		if (as_string(backup_binary) != "" && restore_sing_box_backup(backup_binary)) {
			updates_log("Package rollback failed; restored the previous sing-box binary backup", "warn");
			return restore_rollback_apk_world();
		}
		return false;
	}

	if (as_string(backup_binary) != "")
		return restore_sing_box_backup(backup_binary);
	return restore_sing_box_package_variant(previous_variant);
}

function restore_sing_box_after_failed_extended_install(previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched) {
	if (as_string(archive_file) != "")
		remove_file(archive_file);
	let restore_status = true;
	if (cronet_touched && !restore_file_backup("/usr/lib/libcronet.so", backup_cronet))
		restore_status = false;
	if (!restore_sing_box_install_backup(previous_variant, backup_binary))
		restore_status = false;
	restore_sing_box_variant_state(previous_marker, previous_version_state);
	restore_sing_box_service_from_marker(previous_marker);
	clear_version_caches();
	if (!restore_status)
		retain_rollback_files = true;
	return restore_status;
}

function restore_sing_box_after_failed_extended_package_install(previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched) {
	if (as_string(package_file) != "")
		remove_file(package_file);
	if (!isolated_extended_apk_update)
		pkg_remove_sing_box_conflict("sing-box-extended");
	let restore_status = restore_sing_box_install_backup(previous_variant, backup_binary);
	if (cronet_touched) {
		if (!restore_file_backup("/usr/lib/libcronet.so", backup_cronet))
			restore_status = false;
		if (file_nonempty("/usr/lib/libcronet.so"))
			command_success_from_args([ "chmod", "0644", "/usr/lib/libcronet.so" ]);
	}
	restore_sing_box_variant_state(previous_marker, previous_version_state);
	restore_sing_box_service_from_marker(previous_marker);
	clear_version_caches();
	if (!restore_status)
		retain_rollback_files = true;
	return restore_status;
}

function restore_sing_box_after_failed_package_install(target_package, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched) {
	pkg_remove_sing_box_conflict(target_package);
	let restore_status = restore_sing_box_install_backup(previous_variant, backup_binary);
	if (cronet_touched) {
		if (!restore_file_backup("/usr/lib/libcronet.so", backup_cronet))
			restore_status = false;
		if (file_nonempty("/usr/lib/libcronet.so") && !command_success_from_args([ "chmod", "0644", "/usr/lib/libcronet.so" ]))
			restore_status = false;
	}
	restore_sing_box_variant_state(previous_marker, previous_version_state);
	if (!restore_sing_box_service_from_marker(previous_marker))
		restore_status = false;
	if (restore_status) {
		remove_file(backup_binary);
		remove_file(backup_cronet);
	}
	clear_version_caches();
	if (!restore_status)
		retain_rollback_files = true;
	return restore_status;
}

function core_db_stanza_pkg(stanza, apk_mode) {
	for (let line in split(as_string(stanza), "\n")) {
		if (apk_mode && substr(line, 0, 2) == "P:")
			return substr(line, 2);
		if (!apk_mode && substr(line, 0, 9) == "Package: ")
			return substr(line, 9);
	}
	return "";
}

function core_db_prepare_stanzas_merge(cur_path, bak_path, target_packages, apk_mode, match_mode) {
	if (!file_nonempty(bak_path))
		return null;
	let bak_raw = read_file(bak_path);
	if (bak_raw == "")
		return null;
	let targets = {};
	let need_count = 0;
	for (let pkg in target_packages) {
		let p = as_string(pkg);
		if (p != "" && !targets[p]) {
			targets[p] = true;
			need_count++;
		}
	}
	let bak_records = {};
	let found_count = 0;
	for (let rec in split(bak_raw, "\n\n")) {
		let trimmed = trim(rec);
		if (trimmed == "")
			continue;
		let name = core_db_stanza_pkg(trimmed, apk_mode);
		if (name != "" && targets[name]) {
			if (!bak_records[name])
				found_count++;
			bak_records[name] = trimmed;
		}
	}
	if (match_mode == "any") {
		if (found_count == 0)
			return null;
	} else {
		if (need_count == 0 || found_count < need_count)
			return null;
	}
	let cur_raw = file_exists(cur_path) ? read_file(cur_path) : "";
	let out_records = [];
	for (let rec in split(cur_raw, "\n\n")) {
		let trimmed = trim(rec);
		if (trimmed == "")
			continue;
		let name = core_db_stanza_pkg(trimmed, apk_mode);
		if (name != "" && targets[name])
			continue;
		push(out_records, trimmed);
	}
	let printed = {};
	for (let pkg in target_packages) {
		let p = as_string(pkg);
		if (p != "" && bak_records[p] && !printed[p]) {
			push(out_records, bak_records[p]);
			printed[p] = true;
		}
	}
	let merged = join("\n\n", out_records) + "\n\n";
	return {
		changed: cur_raw != merged,
		content: merged,
		cur_raw: cur_raw
	};
}

function core_db_merge_stanzas(cur_path, bak_path, target_packages, apk_mode, match_mode) {
	let prep = core_db_prepare_stanzas_merge(cur_path, bak_path, target_packages, apk_mode, match_mode || "all");
	if (!prep)
		return false;
	if (!prep.changed)
		return true;
	let tmp_path = cur_path + ".routex-restore." + owner_pid();
	if (!write_file(tmp_path, prep.content)) {
		remove_file(tmp_path);
		return false;
	}
	if (!command_success_from_args([ "mv", "-f", tmp_path, cur_path ])) {
		remove_file(tmp_path);
		return false;
	}
	return true;
}

function core_db_prepare_apk_world_merge(cur_path, bak_path, target_packages) {
	if (!file_nonempty(bak_path))
		return null;
	let bak_raw = read_file(bak_path);
	let targets = {};
	for (let pkg in target_packages) {
		if (as_string(pkg) != "")
			targets[pkg] = true;
	}
	let bak_lines = {};
	for (let line in split(bak_raw, "\n")) {
		let trimmed = trim(line);
		if (trimmed == "")
			continue;
		let name = replace(trimmed, /[=<>~].*$/, "");
		if (targets[name])
			bak_lines[name] = trimmed;
	}
	let cur_raw = file_exists(cur_path) ? read_file(cur_path) : "";
	let out_lines = [];
	for (let line in split(cur_raw, "\n")) {
		let trimmed = trim(line);
		if (trimmed == "")
			continue;
		let name = replace(trimmed, /[=<>~].*$/, "");
		if (targets[name])
			continue;
		push(out_lines, trimmed);
	}
	let printed = {};
	for (let pkg in target_packages) {
		let p = as_string(pkg);
		if (p != "" && bak_lines[p] && !printed[p]) {
			push(out_lines, bak_lines[p]);
			printed[p] = true;
		}
	}
	let merged = length(out_lines) > 0 ? join("\n", out_lines) + "\n" : "";
	return {
		changed: cur_raw != merged,
		content: merged
	};
}

function core_db_merge_apk_world(cur_path, bak_path, target_packages) {
	let prep = core_db_prepare_apk_world_merge(cur_path, bak_path, target_packages);
	if (!prep)
		return false;
	if (!prep.changed)
		return true;
	let tmp_path = cur_path + ".routex-restore." + owner_pid();
	if (!write_file(tmp_path, prep.content)) {
		remove_file(tmp_path);
		return false;
	}
	if (!command_success_from_args([ "mv", "-f", tmp_path, cur_path ])) {
		remove_file(tmp_path);
		return false;
	}
	return true;
}

function backup_core_pkg_db(dir) {
	if (as_string(dir) == "")
		return false;
	ensure_dir(dir);
	if (is_apk()) {
		if (file_exists("/lib/apk/db/installed")) {
			if (!command_success_from_args([ "cp", "-f", "/lib/apk/db/installed", dir + "/apk.installed.bak" ]) ||
				(file_nonempty("/lib/apk/db/installed") && !file_nonempty(dir + "/apk.installed.bak")))
				return false;
		}
		if (file_exists("/etc/apk/world")) {
			if (!command_success_from_args([ "cp", "-f", "/etc/apk/world", dir + "/apk.world.bak" ]) ||
				(file_nonempty("/etc/apk/world") && !file_nonempty(dir + "/apk.world.bak")))
				return false;
		}
		return true;
	}
	if (file_exists("/usr/lib/opkg/status")) {
		if (!command_success_from_args([ "cp", "-f", "/usr/lib/opkg/status", dir + "/opkg.status.bak" ]) ||
			(file_nonempty("/usr/lib/opkg/status") && !file_nonempty(dir + "/opkg.status.bak")))
			return false;
	}
	ensure_dir(dir + "/opkg-info");
	command_success("cp -a /usr/lib/opkg/info/sing-box* /usr/lib/opkg/info/tachyon-core* " + shell_quote(dir + "/opkg-info/") + " 2>/dev/null || true");
	return true;
}

function restore_core_pkg_db(dir, target_packages, match_mode) {
	if (as_string(dir) == "" || !file_exists(dir))
		return false;
	let explicit = type(target_packages) == "array" && length(target_packages) > 0;
	let pkgs = explicit ? target_packages : [ "sing-box", "sing-box-tiny", "sing-box-extended", "tachyon-core" ];
	let mode = as_string(match_mode) != "" ? match_mode : (explicit ? "all" : "any");
	if (is_apk()) {
		let inst_path = "/lib/apk/db/installed";
		let world_path = "/etc/apk/world";
		let inst_prep = core_db_prepare_stanzas_merge(inst_path, dir + "/apk.installed.bak", pkgs, true, mode);
		if (!inst_prep)
			return false;
		let has_world = file_exists(dir + "/apk.world.bak") || file_exists(world_path);
		let world_prep = null;
		if (has_world) {
			world_prep = core_db_prepare_apk_world_merge(world_path, dir + "/apk.world.bak", pkgs);
			if (!world_prep)
				return false;
		}
		if (!inst_prep.changed && (!world_prep || !world_prep.changed))
			return true;
		let inst_tmp = inst_path + ".routex-restore." + owner_pid();
		let inst_prev = inst_path + ".routex-prev." + owner_pid();
		let world_tmp = world_path + ".routex-restore." + owner_pid();
		let saved_prev = false;
		if (inst_prep.changed && !write_file(inst_tmp, inst_prep.content)) {
			remove_file(inst_tmp);
			return false;
		}
		if (world_prep && world_prep.changed && !write_file(world_tmp, world_prep.content)) {
			remove_file(inst_tmp);
			remove_file(world_tmp);
			return false;
		}
		if (inst_prep.changed && world_prep && world_prep.changed && file_exists(inst_path)) {
			if (!command_success_from_args([ "cp", "-f", inst_path, inst_prev ])) {
				remove_file(inst_tmp);
				remove_file(world_tmp);
				remove_file(inst_prev);
				return false;
			}
			saved_prev = true;
		}
		if (inst_prep.changed && !command_success_from_args([ "mv", "-f", inst_tmp, inst_path ])) {
			remove_file(inst_tmp);
			remove_file(world_tmp);
			remove_file(inst_prev);
			return false;
		}
		if (world_prep && world_prep.changed && !command_success_from_args([ "mv", "-f", world_tmp, world_path ])) {
			remove_file(world_tmp);
			if (inst_prep.changed) {
				if (saved_prev && file_exists(inst_prev))
					command_success_from_args([ "mv", "-f", inst_prev, inst_path ]);
				else
					remove_file(inst_path);
			}
			remove_file(inst_prev);
			return false;
		}
		remove_file(inst_prev);
		return true;
	}
	if (file_exists(dir + "/opkg-info"))
		command_success("cp -a " + shell_quote(dir + "/opkg-info/.") + " /usr/lib/opkg/info/ 2>/dev/null || true");
	return core_db_merge_stanzas("/usr/lib/opkg/status", dir + "/opkg.status.bak", pkgs, false, mode);
}

function fail_package_sing_box_install(action, tiny, reason, current_version, latest_version,
	target_package, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched) {
	reason = package_failure_message(reason);
	let restored = false;
	if (previous_variant == "tachyon-core") {
		pkg_remove_sing_box_conflict(target_package);
		remove_file("/usr/bin/sing-box");
		restored = as_string(backup_binary) != "" && restore_file_backup("/usr/bin/tachyon-core", backup_binary);
		if (restored)
			command_success_from_args([ "chmod", "0755", "/usr/bin/tachyon-core" ]);
		if (!restore_core_pkg_db(tmp_dir + "/core-db-bak", [ "tachyon-core" ])) {
			retain_rollback_files = true;
			restored = false;
		}
		restore_sing_box_variant_state(previous_marker, previous_version_state);
		if (file_exists(tmp_dir + "/core-cfg-bak")) {
			command_success_from_args([ "cp", "-f", tmp_dir + "/core-cfg-bak", CONFIG_FILE ]);
			command_success_from_args([ "chmod", "0600", CONFIG_FILE ]);
		}
		install_managed_sing_box_service_script(true);
		restart_routex_after_successful_change();
		clear_version_caches();
	} else {
		restored = restore_sing_box_after_failed_package_install(
			target_package,
			previous_variant,
			backup_binary,
			backup_cronet,
			previous_marker,
			previous_version_state,
			cronet_touched
		);
		let prev_sb_pkg = previous_variant == "tiny" ? "sing-box-tiny" : previous_variant == "extended" ? "sing-box-extended" : "sing-box";
		if (restored && !pkg_is_installed(prev_sb_pkg)) {
			if (!restore_core_pkg_db(tmp_dir + "/core-db-bak", [ prev_sb_pkg ])) {
				retain_rollback_files = true;
				restored = false;
			}
		}
		restart_routex_after_successful_change();
	}

	let prefix = tiny ? "sing-box-tiny" : "Stable sing-box";
	if (restored)
		action_fail("sing_box", action, prefix + " " + reason + "; previous sing-box variant was restored", current_version, latest_version);
	action_fail("sing_box", action, prefix + " " + reason + " and previous sing-box variant could not be restored", current_version, latest_version);
}

function ram_prepare_failure(stage, error) {
	install_failure_detail = stage + "/" + error;
	return null;
}

// Package-core transitions must not expose unchanged dependencies to apk del's
// orphan cleanup. Exact installed pins and core conflicts go into ONE offline
// add transaction. Keep the pins until any same-version core reinstall finishes.
function apk_transition_command(transition, name, file, simulate, reinstall) {
	let args = [ "apk", "--no-network", "--repositories-file", "/dev/null", "add", "--allow-untrusted" ];
	if (simulate)
		push(args, "--simulate");
	if (reinstall)
		push(args, "--force-reinstall");
	else {
		for (let item in transition.packages)
			push(args, item.name + "=" + item.version);
		for (let core in [ "sing-box", "sing-box-tiny", "sing-box-extended" ])
			// Extended/Tiny may provide virtual sing-box. A world conflict
			// against that alias would also reject the desired provider.
			if (core != name && (core != "sing-box" || name == ""))
				push(args, "!" + core);
		// Replace a concrete Stable identity pin with the virtual alias when
		// the selected fork provides sing-box. The solver must purge Stable.
		if (name != "" && name != "sing-box" && transition.source_name == "sing-box")
			push(args, "sing-box");
	}
	if (file != "")
		push(args, file);
	return command_from_args(args) + " </dev/null";
}

function apk_transition_plan_safe(output, name, allow_unchanged, required_removals) {
	let changes = 0, installed = 0, complete = 0, total = 0, seen = {}, purged = {};
	for (let raw in split(output, "\n")) {
		let line = trim(raw);
		if (line == "")
			continue;
		let operation = match(line, /^\(([1-3])\/([1-3])\) (Installing|Upgrading|Downgrading|Replacing|Reinstalling|Purging) (sing-box|sing-box-tiny|sing-box-extended) \([^()\r\n]+\)$/);
		if (operation) {
			if (complete || int(operation[1]) != changes + 1 || (total && total != int(operation[2])) || seen[operation[4]])
				return false;
			total = int(operation[2]);
			seen[operation[4]] = true;
			if (operation[3] == "Purging") {
				if (operation[4] == name)
					return false;
				purged[operation[4]] = true;
			}
			else {
				if (name == "" || operation[4] != name)
					return false;
				installed++;
			}
			changes++;
		}
		else if (match(line, /^OK: [0-9]+([.][0-9]+)? (B|KiB|MiB|GiB) in [0-9]+ packages$/))
			complete++;
		else
			return false;
	}
	for (let core in (required_removals || []))
		if (!purged[core])
			return false;
	return complete == 1 && total == changes && (name == "" ? changes > 0 :
		installed == 1 || (allow_unchanged && installed == 0));
}

function apk_transition_dependencies_unchanged(transition) {
	for (let item in transition.packages)
		if (installed_package_version(item.name) != item.version)
			return false;
	return true;
}

function apk_transition_world(transition, name) {
	let lines = [];
	for (let line in split(transition.world, "\n"))
		if (trim(line) != "" && !match(trim(line), /^!?(sing-box|sing-box-tiny|sing-box-extended)([@<>=~].*)?$/))
			push(lines, line);
	if (name != "")
		push(lines, name);
	return join("\n", lines) + "\n";
}

function apk_transition_world_unchanged(transition) {
	return transition.expected_world != null && fs.readfile("/etc/apk/world") == transition.expected_world;
}

function write_apk_transition_world(world, transition) {
	if (!apk_transition_world_unchanged(transition))
		return false;
	let staged = "/etc/apk/world.routex-transition." + owner_pid();
	if (!write_file(staged, world) || !apk_transition_world_unchanged(transition) || !fs.rename(staged, "/etc/apk/world")) {
		remove_file(staged);
		return false;
	}
	transition.expected_world = world;
	return true;
}

function apk_transition_ready(transition, name, file, allow_unchanged) {
	if (!apk_transition_world_unchanged(transition))
		return false;
	let repositories;
	try {
		repositories = json(command_output_from_args([ "apk", "--no-network", "--repositories-file", "/dev/null",
			"query", "--from", "repositories", "--format", "json", "--fields", "name", "*" ]));
	} catch (e) { return false; }
	let required_removals = [];
	for (let core in [ "sing-box", "sing-box-tiny", "sing-box-extended" ])
		if (core != name && installed_package_version(core) != "")
			push(required_removals, core);
	return type(repositories) == "array" && length(repositories) == 0 &&
		apk_transition_dependencies_unchanged(transition) &&
		apk_transition_plan_safe(command_output(apk_transition_command(transition, name, file, true, false) + " 2>/dev/null"), name, allow_unchanged, required_removals) && apk_transition_world_unchanged(transition);
}

function apply_apk_core_transition(transition, name, file, version) {
	let restoring = name == rollback_package.name && file == rollback_package.path;
	if (!rollback_files_valid() || !apk_transition_ready(transition, name, file, name != "") ||
		(file != "" && rollback_archive_digest(file) != (restoring ? rollback_package.digest : transition.target_digest)))
		return false;
	let reinstall = name != "" && installed_package_version(name) == version;
	if (!apk_transition_world_unchanged(transition))
		return false;
	let installed = run_logged_install("Changing only sing-box APK packages without network",
		apk_transition_command(transition, name, file, false, false));
	// apk itself rewrites world. Track that committed state separately from
	// original user intent, so cleanup and rollback can reject later edits.
	transition.expected_world = fs.readfile("/etc/apk/world");
	if (transition.expected_world == null)
		return false;
	if (installed && reinstall) {
		// OpenWrt's --force-reinstall applies to every named argument: NEVER
		// pass the dependency pins here. They are already present in world.
		installed = apk_transition_plan_safe(command_output(apk_transition_command(transition, name, file, true, true) + " 2>/dev/null"), name, false) && apk_transition_world_unchanged(transition) &&
			run_logged_install("Reinstalling exact staged sing-box APK", apk_transition_command(transition, name, file, false, true));
		if (installed)
			transition.expected_world = fs.readfile("/etc/apk/world");
	}
	installed = installed && apk_transition_dependencies_unchanged(transition) &&
		(name == "" || installed_package_version(name) == version);
	for (let core in [ "sing-box", "sing-box-tiny", "sing-box-extended" ])
		if (core != name && installed_package_version(core) != "")
			installed = false;
	// On failure the existing rollback path still restores exact core bytes.
	// Always remove temporary world pins, including after a partial apk failure.
	let world = restoring || !installed ? transition.world : apk_transition_world(transition, name);
	return write_apk_transition_world(world, transition) && installed;
}

function prepare_apk_package_transition(source_name, target_name, target_file, target_version) {
	let packages;
	try {
		packages = json(command_output_from_args([ "apk", "query", "--from", "installed", "--format", "json",
			"--fields", "name,version", "*" ]));
	} catch (e) { return null; }
	if (type(packages) != "array" || length(packages) == 0)
		return null;
	let transition = { packages: [], world: fs.readfile("/etc/apk/world"), source_name, target_name, target_file, target_version }, seen = {}, core_found = false;
	if (transition.world == null)
		return null;
	transition.expected_world = transition.world;
	for (let item in packages) {
		if (!match(as_string(item.name), /^[A-Za-z0-9_.+][A-Za-z0-9_.+-]*$/) ||
			!match(as_string(item.version), /^[A-Za-z0-9][A-Za-z0-9._+~:-]*$/) || seen[item.name] ||
			installed_package_version(item.name) != item.version)
			return null;
		seen[item.name] = true;
		if (item.name == source_name)
			core_found = true;
		else if (item.name == "sing-box" || item.name == "sing-box-tiny" || item.name == "sing-box-extended")
			return null;
		else
			push(transition.packages, item);
	}
	if (!core_found || !apk_transition_ready(transition, target_name, target_file,
		target_name == source_name && installed_package_version(source_name) == target_version))
		return null;
	transition.target_digest = target_file == "" ? "" : rollback_archive_digest(target_file);
	if (target_file != "" && transition.target_digest == "")
		return null;
	return transition;
}

function isolated_apk_update_ready(package_file) {
	let available;
	try {
		available = json(command_output_from_args([ "apk", "--no-network", "--repositories-file", "/dev/null",
			"query", "--from", "repositories", "--format", "json", "--fields", "name", "*" ]));
	} catch (e) { return ram_prepare_failure("dependency_check", "repository_isolation_failed"); }
	if (type(available) != "array" || length(available) != 0)
		return ram_prepare_failure("dependency_check", "repository_isolation_failed");
	let plan = command_output(isolated_apk_core_command([ package_file ], true) + " 2>/dev/null");
	if (!isolated_apk_plan_is_core_only(plan))
		return ram_prepare_failure("dependency_check", "unsafe_or_incompatible_transaction");
	updates_log("Isolated APK plan verified: only sing-box-extended changes");
	return true;
}

function prepare_ram_extended_update(package_file, release) {
	let hash = require("singbox.provenance").hash_file;
	let config_digest = hash(CONFIG_FILE);
	if (!config_digest)
		return ram_prepare_failure("configuration_digest", "read_failed");
	let directory = tmp_dir + "/ram-core";
	if (!fs.mkdir(directory, 448))
		return ram_prepare_failure("private_directory", "create_failed");
	// Selected-version actions already validated this exact private archive.
	if (!selected_core) {
		let binary_dir = directory + "/candidate", config_dir = directory + "/config";
		if (!fs.mkdir(binary_dir, 448) || !fs.mkdir(config_dir, 448))
			return ram_prepare_failure("candidate_directory", "create_failed");
		let candidate = {
			variant: "extended", architecture: read_openwrt_release_value("DISTRIB_ARCH"),
			package_type: is_apk() ? "apk" : "ipk", version: normalize_sing_box_version(release.tag),
			asset_size: release.asset_size
		};
		let core = require("components.core_candidate").stage(package_file, candidate, binary_dir);
		if (!core.success)
			return ram_prepare_failure("candidate", core.error || "unknown_error");
		let profile = require("config.profile_runtime");
		let read = profile.read_document(CONFIG_FILE, config_dir, "Core preflight");
		if (!read.success)
			return ram_prepare_failure("configuration_read", read.error || "read_failed");
		let prepared = profile.prepare(read.document, config_dir);
		if (!prepared.success)
			return ram_prepare_failure("configuration_prepare", prepared.error || "prepare_failed");
		if (!profile.hooks(read.document, config_dir, core).validate(prepared.path))
			return ram_prepare_failure("configuration_check", "check_failed");
		if (!command_success_from_args([ "rm", "-rf", binary_dir, config_dir ]))
			return ram_prepare_failure("candidate_cleanup", "remove_failed");
	}
	return { files: [], directory, config_digest };
}

function stage_ram_extended_backup(saved) {
	let hash = require("singbox.provenance").hash_file;
	for (let path in [ "/usr/bin/sing-box", "/usr/lib/libcronet.so" ]) {
		let stat = fs.lstat(path);
		if (stat == null && path != "/usr/bin/sing-box")
			continue;
		if (stat == null || stat.type != "file" || stat.size <= 0)
			return false;
		// Stream compressed recovery files instead of retaining another 100 MiB
		// expanded binary. Bound output by BOTH available tmpfs and RAM, keeping
		// a reserve even for an incompressible input; no flash writes here.
		let available = filesystem_available_bytes(tmp_dir), memory = mem_available_bytes();
		if (memory < available)
			available = memory;
		let limit = int((available - 33554432) / 1024);
		if (limit <= 0)
			return false;
		let item = { path, backup: saved.directory + "/" + path_basename(path) + ".gz", digest: hash(path) };
		let command = command_from_args([ "sh", "-c", 'ulimit -f "$1" && exec gzip -c "$2"', "sh", limit, path ]);
		if (!item.digest || !command_success(command + " >" + shell_quote(item.backup)) ||
			compressed_backup_digest(item.backup) != item.digest ||
			!ensure_tmp_download_capacity(1, "Extended RAM rollback reserve"))
			return false;
		push(saved.files, item);
	}
	return length(saved.files) > 0;
}

function ram_extended_update_unchanged(saved) {
	let hash = require("singbox.provenance").hash_file;
	if (hash(CONFIG_FILE) != saved.config_digest)
		return false;
	for (let item in saved.files)
		if (hash(item.path) != item.digest || compressed_backup_digest(item.backup) != item.digest)
			return false;
	return true;
}

function wait_ram_core_stopped() {
	if (!command_exists("pidof"))
		return false;
	for (let n = 0; n < 10; n++) {
		if (trim(command_output_from_args([ "pidof", "sing-box" ])) == "")
			return true;
		command_success_from_args([ "sleep", "1" ]);
	}
	return false;
}

function ram_extended_flash_reserve() {
	for (let path in [ "/usr/bin", "/usr/lib", "/etc" ])
		if (filesystem_available_bytes(path) < 8388608)
			return false;
	return true;
}

function install_sing_box_extended_package(action) {
	init_tmp_dir() || action_fail("sing_box", action, "Failed to create temporary directory");
	let current_version = sing_box_runtime_output("version", []);
	let current_variant = sing_box_runtime_output("variant", []);
	let previous_marker = sing_box_runtime_output("read-variant-marker", []);
	let previous_version_state = sing_box_runtime_output("read-version-state", []);
	let release = resolve_sing_box_extended_release(false);
	if (release == null)
		action_fail("sing_box", action, "Failed to resolve sing-box-extended package release", current_version);
	let latest_version = normalize_sing_box_version(release.tag);

	if (action == "check_update") {
		if (!sing_box_runtime_success("is-extended", [ current_version ]))
			action_fail("sing_box", action, "sing-box-extended is not installed", current_version, latest_version);
		check_success("sing_box", normalize_sing_box_version(current_version), normalize_sing_box_version(latest_version), release.release_url);
	}

	if (!ensure_tmp_download_capacity(release.asset_size, release.asset_name))
		action_fail("sing_box", action, "Not enough available RAM/tmpfs to safely download sing-box-extended package", current_version, latest_version);

	let package_file = selected_core ? selected_core.archive : tmp_dir + "/" + release.asset_name;
	if (!selected_core && as_string(release.asset_sha256 || release.sha256 || "") == "")
		action_fail("sing_box", action, release.asset_digest_error || ("Missing trusted SHA256 digest for sing-box-extended package " + release.asset_name), current_version, latest_version);
	if (!selected_core && !download_with_retry(release.asset_url, package_file, release.asset_name))
		action_fail("sing_box", action, "Failed to download sing-box-extended package", current_version, latest_version);
	if (!selected_core && !verify_downloaded_asset_sha256(package_file, release.asset_sha256 || release.sha256, release.asset_name))
		action_fail("sing_box", action, "SHA256 verification failed for sing-box-extended package", current_version, latest_version);
	if (!selected_core)
		save_third_party_pin(release.asset_url, release.asset_sha256 || release.sha256);

	// apk add / opkg install may skip unpacking an identical installed package.
	// Finish pin changes without removing a valid, already-current payload.
	let package_version = rollback_archive_field(package_file, "version");
	if (current_variant == "extended" && package_version != "" &&
		installed_package_version("sing-box-extended") == package_version &&
		normalize_sing_box_version(current_version) == latest_version &&
		validate_sing_box_extended_binary("/usr/bin/sing-box", "/usr/lib") == current_version) {
		if (!selected_core_unchanged() || !finish_selected_core())
			action_fail("sing_box", action, "Cannot finish already installed core selection", current_version, latest_version);
		clear_version_caches();
		action_success("sing_box", action, "sing-box-extended has been installed", current_version, latest_version, 0, "latest", release.release_url);
	}

	if (!run_logged("Updating package lists before sing-box-extended package installation", pkg_list_update_command()))
		action_fail("sing_box", action, "Failed to update package lists", current_version, latest_version);

	let ram_backup = null;
	if (ram_extended_update_eligible("sing_box", action)) {
		ram_backup = prepare_ram_extended_update(package_file, release);
		if (!ram_backup)
			action_fail("sing_box", action, package_failure_message("Cannot prepare verified Extended rollback in RAM; running service was not changed"), current_version, latest_version);
	}
	if (ram_backup && is_apk()) {
		if (!isolated_apk_update_ready(package_file))
			action_fail("sing_box", action, package_failure_message("Cannot prepare verified Extended rollback in RAM; running service was not changed"), current_version, latest_version);
		isolated_extended_apk_update = true;
	}
	let transition = null;
	if (!isolated_extended_apk_update && is_apk() && sing_box_variant_is_package_managed(current_variant)) {
		let source_name = current_variant == "stable" ? "sing-box" : current_variant == "tiny" ? "sing-box-tiny" : "sing-box-extended";
		transition = prepare_apk_package_transition(source_name, "sing-box-extended", package_file, package_version);
		if (!transition)
			action_fail("sing_box", action, "Cannot verify a dependency-preserving APK transition; running service was not changed", current_version, latest_version);
	}
	if (!stage_previous_sing_box_package(current_variant, action, transition != null))
		action_fail("sing_box", action, "Cannot stage exact previous sing-box packages for offline rollback; running service was not changed", current_version, latest_version);
	if (transition) {
		rollback_package.apk_transition = transition;
		if (transition.world != rollback_apk_world || !apk_transition_ready(transition, rollback_package.name, rollback_package.path, true))
			action_fail("sing_box", action, "Cannot verify exact offline core rollback; running service was not changed", current_version, latest_version);
	}
	if (ram_backup) {
		if (!stage_ram_extended_backup(ram_backup) || !ram_extended_update_unchanged(ram_backup))
			action_fail("sing_box", action, "Cannot preserve verified Extended rollback in RAM; running service was not changed", current_version, latest_version);
		ram_extended_update = true;
		updates_log("Updating Extended using temporary RAM rollback; the old payload will not be duplicated in flash");
	}
	if (isolated_extended_apk_update && !isolated_apk_update_ready(package_file))
		action_fail("sing_box", action, package_failure_message("Cannot prepare verified Extended rollback in RAM; running service was not changed"), current_version, latest_version);
	stop_routex_before_sing_box_change();
	backup_core_pkg_db(tmp_dir + "/core-db-bak");
	if (file_exists(CONFIG_FILE))
		command_success_from_args([ "cp", "-f", CONFIG_FILE, tmp_dir + "/core-cfg-bak" ]);
	if (ram_backup && !wait_ram_core_stopped())
		action_fail("sing_box", action, "Previous sing-box process did not stop; existing package files were not removed", current_version, latest_version);
	prepare_sing_box_package_service_install();

	let backup_binary = "";
	let backup_cronet = "";
	let cronet_touched = false;
	if (ram_backup) {
		for (let item in ram_backup.files) {
			if (item.path == "/usr/bin/sing-box")
				backup_binary = item.backup;
			else {
				backup_cronet = item.backup;
				cronet_touched = true;
			}
		}
		// Stop released executable mappings; now the old flash blocks can be
		// reclaimed. Keep package ownership intact for the normal upgrade.
		for (let item in ram_backup.files)
			remove_file(item.path);
		command_success_from_args([ "sync" ]);
	}
	// Other variant transitions retain their original rollback path.
	else if (current_variant == "tachyon-core") {
		preserve_core_migration_settings("tachyon-core", "extended");
		restore_core_migration_settings_if_needed();
		if (file_exists("/usr/bin/tachyon-core")) {
			backup_binary = tmp_dir + "/tachyon-core.routex-backup." + owner_pid();
			if (!move_file_to_backup("/usr/bin/tachyon-core", backup_binary))
				action_fail("sing_box", action, "Failed to backup current tachyon-core binary", current_version, latest_version);
		}
		remove_tachyon_core_packages_and_files();
	}
	else if (current_variant != "not-installed") {
		if (file_exists("/usr/bin/sing-box")) {
			backup_binary = "/usr/bin/sing-box.routex-backup." + owner_pid();
			if (!move_file_to_backup("/usr/bin/sing-box", backup_binary))
				action_fail("sing_box", action, "Failed to backup current sing-box binary", current_version, latest_version);
		}
		if (file_exists("/usr/lib/libcronet.so")) {
			backup_cronet = "/usr/lib/libcronet.so.routex-backup." + owner_pid();
			if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
				restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
				action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
			}
			cronet_touched = true;
		}
	}

	if (!run_logged_pkg_remove_sing_box_conflict("sing-box-tiny", "Removing sing-box-tiny before sing-box-extended package installation")) {
		restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
		action_fail("sing_box", action, "Failed to remove sing-box-tiny before sing-box-extended package installation", current_version, latest_version);
	}
	if (!run_logged_pkg_remove_sing_box_conflict("sing-box", "Removing sing-box before sing-box-extended package installation")) {
		restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
		action_fail("sing_box", action, "Failed to remove sing-box before sing-box-extended package installation", current_version, latest_version);
	}

	if (backup_binary == "" && file_exists("/usr/bin/sing-box")) {
		backup_binary = "/usr/bin/sing-box.routex-backup." + owner_pid();
		if (!move_file_to_backup("/usr/bin/sing-box", backup_binary)) {
			restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
			action_fail("sing_box", action, "Failed to backup existing sing-box binary", current_version, latest_version);
		}
	}
	if (!cronet_touched && file_exists("/usr/lib/libcronet.so")) {
		backup_cronet = "/usr/lib/libcronet.so.routex-backup." + owner_pid();
		if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
			restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
			action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
		}
		cronet_touched = true;
	}

	// The package may create a library even when no original existed.
	cronet_touched = true;
	if (!(transition ? apply_apk_core_transition(transition, "sing-box-extended", package_file, package_version) :
		run_logged_install("Installing sing-box-extended package " + release.asset_name, (isolated_extended_apk_update ? isolated_apk_core_command([ package_file ], false) : pkg_install_files_command([ package_file ]))))) {
		let install_error = package_failure_message("Failed to install sing-box-extended package");
		restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
		action_fail("sing_box", action, install_error, current_version, latest_version);
	}
	remove_file(package_file);

	let new_version = validate_sing_box_extended_binary("/usr/bin/sing-box", "/usr/lib");
	if (ram_backup && !ram_extended_flash_reserve()) {
		updates_log("Extended installation left less than the 8 MiB flash reserve; restoring previous version", "error");
		new_version = "";
	}
	if (new_version == "") {
		if (restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched))
			action_fail("sing_box", action, "Installed sing-box-extended package failed validation; previous sing-box variant was restored", current_version, latest_version);
		action_fail("sing_box", action, "Installed sing-box-extended package failed validation and previous sing-box variant could not be restored", current_version, latest_version);
	}

	write_sing_box_variant_state("extended", new_version);
	restart_routex_after_successful_change();
	if (!wait_routex_running_after_sing_box_change() || !finish_selected_core()) {
		updates_log("sing-box-extended package did not start cleanly; restoring previous sing-box variant", "error");
		if (file_exists(SERVICE_INIT))
			command_success_from_args([ SERVICE_INIT, "stop" ]);
		if (restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched)) {
			remove_file(backup_binary);
			remove_file(backup_cronet);
			action_fail("sing_box", action, "sing-box-extended package was installed but RouteX did not start cleanly; previous sing-box variant was restored", current_version, latest_version);
		}
		action_fail("sing_box", action, "sing-box-extended package was installed but RouteX did not start cleanly and previous sing-box variant could not be restored", current_version, latest_version);
	}

	remove_file(backup_binary);
	remove_file(backup_cronet);
	clear_version_caches();
	updates_log("Installed sing-box-extended " + (new_version != "" ? new_version : "unknown") + " from package");
	action_success("sing_box", action, "sing-box-extended has been installed", new_version, latest_version, new_version == current_version ? 0 : 1, "latest", release.release_url);
}

function install_sing_box_extended(action, compressed) {
	if (!compressed) {
		install_sing_box_extended_package(action);
		return;
	}

	init_tmp_dir() || action_fail("sing_box", action, "Failed to create temporary directory");
	let label = "sing-box-extended compressed";
	let current_version = sing_box_runtime_output("version", []);
	let current_variant = sing_box_runtime_output("variant", []);
	let previous_marker = sing_box_runtime_output("read-variant-marker", []);
	let previous_version_state = sing_box_runtime_output("read-version-state", []);
	let release = resolve_sing_box_extended_release(true);
	if (release == null)
		action_fail("sing_box", action, "Failed to resolve " + label + " release", current_version);
	let latest_version = normalize_sing_box_version(release.tag);

	if (action == "check_update") {
		if (!sing_box_runtime_success("is-extended", [ current_version ]))
			action_fail("sing_box", action, "sing-box-extended is not installed", current_version, latest_version);
		if (!sing_box_runtime_success("marker-is", [ "extended-compressed" ]))
			action_fail("sing_box", action, "sing-box-extended compressed is not installed", current_version, latest_version);
		check_success("sing_box", normalize_sing_box_version(current_version), normalize_sing_box_version(latest_version), release.release_url);
	}

	let archive_file = selected_core ? selected_core.archive : tmp_dir + "/" + release.asset_name;
	if (!selected_core && as_string(release.asset_sha256 || release.sha256 || "") == "")
		action_fail("sing_box", action, release.asset_digest_error || ("Missing trusted SHA256 digest for " + label + " " + release.asset_name), current_version, latest_version);
	if (!selected_core && !download_with_retry(release.asset_url, archive_file, release.asset_name))
		action_fail("sing_box", action, "Failed to download " + label, current_version, latest_version);
	if (!selected_core && !verify_downloaded_asset_sha256(archive_file, release.asset_sha256 || release.sha256, release.asset_name))
		action_fail("sing_box", action, "SHA256 verification failed for " + label, current_version, latest_version);
	if (!selected_core)
		save_third_party_pin(release.asset_url, release.asset_sha256 || release.sha256);

	let binary_path = select_archive_member_path(archive_file, "sing-box");
	if (binary_path == "") {
		remove_file(archive_file);
		action_fail("sing_box", action, "sing-box binary was not found in the downloaded archive", current_version, latest_version);
	}
	let cronet_path = select_archive_member_path(archive_file, "libcronet.so");
	let extract_error = tmp_dir + "/sing-box-extract.err";
	let tmp_binary = tmp_dir + "/sing-box.compressed." + owner_pid();
	let tmp_cronet = "";
	if (!command_success(command_from_args([ "tar", "-xzf", archive_file, "-O", binary_path ]) + " >" + shell_quote(tmp_binary) + " 2>" + shell_quote(extract_error)) ||
		!file_nonempty(tmp_binary) ||
		!command_success_from_args([ "chmod", "0755", tmp_binary ])) {
		for (let line in split(read_file(extract_error), "\n"))
			if (trim(as_string(line)) != "")
				updates_log(line);
		remove_file(tmp_binary);
		remove_file(archive_file);
		action_fail("sing_box", action, "Failed to extract " + label, current_version, latest_version);
	}

	if (cronet_path != "") {
		tmp_cronet = tmp_dir + "/libcronet.so";
		if (!command_success(command_from_args([ "tar", "-xzf", archive_file, "-O", cronet_path ]) + " >" + shell_quote(tmp_cronet) + " 2>" + shell_quote(extract_error)) ||
			!file_nonempty(tmp_cronet) ||
			!command_success_from_args([ "chmod", "0644", tmp_cronet ])) {
			for (let line in split(read_file(extract_error), "\n"))
				if (trim(as_string(line)) != "")
					updates_log(line);
			remove_file(tmp_binary);
			remove_file(tmp_cronet);
			remove_file(archive_file);
			action_fail("sing_box", action, "Failed to extract libcronet.so from sing-box-extended archive", current_version, latest_version);
		}
	}

	remove_file(archive_file);
	ensure_install_storage("sing_box", action, staged_install_bytes(tmp_binary, tmp_cronet));
	let transition = null;
	if (is_apk() && sing_box_variant_is_package_managed(current_variant)) {
		let source_name = current_variant == "stable" ? "sing-box" : current_variant == "tiny" ? "sing-box-tiny" : "sing-box-extended";
		transition = prepare_apk_package_transition(source_name, "", "", "");
		if (!transition)
			action_fail("sing_box", action, "Cannot verify a dependency-preserving APK transition; running service was not changed", current_version, latest_version);
	}
	if (!stage_previous_sing_box_package(current_variant, action, transition != null))
		action_fail("sing_box", action, "Cannot stage exact previous sing-box packages for offline rollback; running service was not changed", current_version, latest_version);
	if (transition) {
		rollback_package.apk_transition = transition;
		if (transition.world != rollback_apk_world || !apk_transition_ready(transition, rollback_package.name, rollback_package.path, true))
			action_fail("sing_box", action, "Cannot verify exact offline core rollback; running service was not changed", current_version, latest_version);
	}
	stop_routex_before_sing_box_change();
	backup_core_pkg_db(tmp_dir + "/core-db-bak");
	if (file_exists(CONFIG_FILE))
		command_success_from_args([ "cp", "-f", CONFIG_FILE, tmp_dir + "/core-cfg-bak" ]);
	let new_version = validate_sing_box_extended_binary(tmp_binary, tmp_dir);
	if (new_version == "") {
		remove_file(tmp_binary);
		remove_file(tmp_cronet);
		action_fail("sing_box", action, "Downloaded " + label + " failed validation", current_version, latest_version);
	}
	let backup_binary = "";
	let backup_cronet = "";
	let cronet_touched = false;
	if (current_variant == "tachyon-core") {
		preserve_core_migration_settings("tachyon-core", "extended-compressed");
		restore_core_migration_settings_if_needed();
		if (file_exists("/usr/bin/tachyon-core")) {
			backup_binary = tmp_dir + "/tachyon-core.routex-backup." + owner_pid();
			if (!move_file_to_backup("/usr/bin/tachyon-core", backup_binary)) {
				remove_file(backup_binary);
				remove_file(tmp_binary);
				remove_file(tmp_cronet);
				remove_file(archive_file);
				action_fail("sing_box", action, "Failed to backup current tachyon-core binary", current_version, latest_version);
			}
		}
		remove_tachyon_core_packages_and_files();
	}
	else if (file_exists("/usr/bin/sing-box")) {
		backup_binary = "/usr/bin/sing-box.routex-backup." + owner_pid();
		if (!move_file_to_backup("/usr/bin/sing-box", backup_binary)) {
			remove_file(backup_binary);
			remove_file(tmp_binary);
			remove_file(tmp_cronet);
			remove_file(archive_file);
			action_fail("sing_box", action, "Failed to backup current sing-box binary", current_version, latest_version);
		}
	}
	if (cronet_path != "") {
		if (file_exists("/usr/lib/libcronet.so")) {
			backup_cronet = "/usr/lib/libcronet.so.routex-backup." + owner_pid();
			if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
				restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
				remove_file(tmp_binary);
				remove_file(tmp_cronet);
				action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
			}
		}
		// move_file_to_backup() leaves the source intact on failure. Only a
		// successful backup (or a previously absent library) needs rollback.
		cronet_touched = true;
	}

	for (let item in [
		[ "sing-box-extended", "Removing sing-box-extended package before " + label + " installation" ],
		[ "sing-box-tiny", "Removing sing-box-tiny package before " + label + " installation" ],
		[ "sing-box", "Removing sing-box package before " + label + " installation" ]
	]) {
		if (!run_logged_pkg_remove_sing_box_conflict(item[0], item[1])) {
			restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
			remove_file(tmp_binary);
			remove_file(tmp_cronet);
			action_fail("sing_box", action, "Failed to remove " + item[0] + " before " + label + " installation", current_version, latest_version);
		}
	}

	remove_managed_sing_box_service_script();
	if (!install_managed_sing_box_service_script(false)) {
		restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
		remove_file(tmp_binary);
		remove_file(tmp_cronet);
		action_fail("sing_box", action, "Failed to install managed sing-box service for " + label, current_version, latest_version);
	}

	remove_file("/usr/bin/sing-box");
	if (!install_staged_file(tmp_binary, "/usr/bin/sing-box", "0755")) {
		remove_file("/usr/bin/sing-box");
		restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
		action_fail("sing_box", action, "Failed to install " + label + " binary", current_version, latest_version);
	}
	if (tmp_cronet != "") {
		remove_file("/usr/lib/libcronet.so");
		if (!install_staged_file(tmp_cronet, "/usr/lib/libcronet.so", "0644")) {
			remove_file("/usr/lib/libcronet.so");
			restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
			action_fail("sing_box", action, "Failed to install libcronet.so for " + label, current_version, latest_version);
		}
	}
	remove_file(archive_file);

	new_version = validate_sing_box_extended_binary("/usr/bin/sing-box", "/usr/lib");
	if (new_version == "") {
		if (restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched))
			action_fail("sing_box", action, "Installed " + label + " failed validation; previous sing-box variant was restored", current_version, latest_version);
		action_fail("sing_box", action, "Installed " + label + " failed validation and previous sing-box variant could not be restored", current_version, latest_version);
	}

	write_sing_box_variant_state("extended-compressed", new_version);
	restart_routex_after_successful_change();
	if (!wait_routex_running_after_sing_box_change() || !finish_selected_core()) {
		updates_log(label + " did not start cleanly; restoring previous sing-box binary", "error");
		if (file_exists(SERVICE_INIT))
			command_success_from_args([ SERVICE_INIT, "stop" ]);
		if (restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched)) {
			remove_file(backup_binary);
			remove_file(backup_cronet);
			action_fail("sing_box", action, label + " was installed but RouteX did not start cleanly; previous sing-box variant was restored", current_version, latest_version);
		}
		action_fail("sing_box", action, label + " was installed but RouteX did not start cleanly and previous sing-box variant could not be restored", current_version, latest_version);
	}

	remove_file(backup_binary);
	remove_file(backup_cronet);
	clear_version_caches();
	updates_log("Installed " + label + " " + (new_version != "" ? new_version : "unknown"));
	action_success("sing_box", action, label + " has been installed", new_version, latest_version, 1, "latest", release.release_url);
}

function install_package_sing_box(action, tiny) {
	let package_name = tiny ? "sing-box-tiny" : "sing-box";
	let conflict = tiny ? "sing-box" : "sing-box-tiny";
	let label = tiny ? "tiny sing-box" : "stable sing-box";
	let package_version = installed_package_version(package_name);
	let binary_version = sing_box_runtime_output("version", []);
	let current_version = package_version;
	if (sing_box_runtime_success("is-extended", [ binary_version ]))
		current_version = binary_version;
	if (current_version == "")
		current_version = binary_version;
	let latest_version = selected_release ? selected_release.version : available_package_version(package_name);
	if (latest_version == "")
		latest_version = installed_package_version(package_name);

	if (action == "check_update") {
		if (latest_version == "")
			action_fail("sing_box", action, "Failed to resolve " + (tiny ? "tiny" : "stable") + " sing-box package version", current_version);
		if (tiny && !sing_box_runtime_success("is-tiny", [ binary_version ]))
			action_fail("sing_box", action, "sing-box-tiny is not installed", current_version, latest_version);
		check_success("sing_box", current_version, latest_version, "");
	}

	if (!run_logged("Updating package lists before " + package_name + " installation", pkg_list_update_command()))
		action_fail("sing_box", action, "Failed to update package lists", current_version, latest_version);
	latest_version = selected_release ? selected_release.version : available_package_version(package_name);
	if (latest_version == "")
		latest_version = installed_package_version(package_name);
	if (latest_version == "")
		action_fail("sing_box", action, "Failed to resolve " + (tiny ? "tiny" : "stable") + " sing-box package version", current_version);

	let previous_variant = sing_box_runtime_output("variant", []);
	let previous_marker = sing_box_runtime_output("read-variant-marker", []);
	let previous_version_state = sing_box_runtime_output("read-version-state", []);
	let transition = null;
	if (is_apk() && sing_box_variant_is_package_managed(previous_variant)) {
		if (!init_tmp_dir() || !ensure_dir(tmp_dir + "/target"))
			action_fail("sing_box", action, "Cannot prepare target APK archive", current_version, latest_version);
		let target = selected_core ? rollback_archive_info(selected_core.archive, package_name, latest_version) :
			stage_rollback_archive(package_name, latest_version, tmp_dir + "/target");
		let source_name = previous_variant == "stable" ? "sing-box" : previous_variant == "tiny" ? "sing-box-tiny" : "sing-box-extended";
		transition = target ? prepare_apk_package_transition(source_name, package_name, target.path, latest_version) : null;
		if (!transition)
			action_fail("sing_box", action, "Cannot verify a dependency-preserving APK transition; running service was not changed", current_version, latest_version);
	}
	if (!stage_previous_sing_box_package(previous_variant, action, transition != null))
		action_fail("sing_box", action, "Cannot stage exact previous sing-box packages for offline rollback; running service was not changed", current_version, latest_version);
	if (transition) {
		rollback_package.apk_transition = transition;
		if (transition.world != rollback_apk_world || !apk_transition_ready(transition, rollback_package.name, rollback_package.path, true))
			action_fail("sing_box", action, "Cannot verify exact offline core rollback; running service was not changed", current_version, latest_version);
	}
	stop_routex_before_sing_box_change();
	backup_core_pkg_db(tmp_dir + "/core-db-bak");
	if (file_exists(CONFIG_FILE))
		command_success_from_args([ "cp", "-f", CONFIG_FILE, tmp_dir + "/core-cfg-bak" ]);

	let backup_binary = "";
	let backup_cronet = "";
	let cronet_touched = false;
	let backup_on_tmpfs = previous_variant == "extended-compressed";
	if (previous_variant == "tachyon-core") {
		preserve_core_migration_settings("tachyon-core", tiny ? "tiny" : "stable");
		restore_core_migration_settings_if_needed();
		if (file_exists("/usr/bin/tachyon-core")) {
			backup_binary = tmp_dir + "/tachyon-core.routex-backup." + owner_pid();
			if (!move_file_to_backup("/usr/bin/tachyon-core", backup_binary))
				action_fail("sing_box", action, "Failed to backup current tachyon-core binary", current_version, latest_version);
		}
		remove_tachyon_core_packages_and_files();
	}
	else if (file_exists("/usr/bin/sing-box")) {
		backup_binary = backup_on_tmpfs ? tmp_dir + "/sing-box.routex-backup" :
			"/usr/bin/sing-box.routex-backup." + owner_pid();
		if (!move_file_to_backup("/usr/bin/sing-box", backup_binary))
			action_fail("sing_box", action, "Failed to backup current sing-box binary", current_version, latest_version);
	}
	if (file_exists("/usr/lib/libcronet.so")) {
		cronet_touched = true;
		backup_cronet = backup_on_tmpfs ? tmp_dir + "/libcronet.so.routex-backup" :
			"/usr/lib/libcronet.so.routex-backup." + owner_pid();
		if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
			restore_sing_box_backup(backup_binary);
			action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
		}
	}

	if (!run_logged("Installing " + label + " package", "sh -c " + shell_quote("exit 0")) ||
		!replace_sing_box_package_variant(package_name, conflict, latest_version))
		fail_package_sing_box_install(action, tiny, "package installation failed", current_version, latest_version,
			package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);

	let new_version = read_sing_box_binary_version("/usr/bin/sing-box", "");
	if (new_version == "")
		fail_package_sing_box_install(action, tiny, "package was installed, but sing-box binary is not available", current_version, latest_version,
			package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
	if (sing_box_runtime_success("is-extended", [ new_version ]))
		fail_package_sing_box_install(action, tiny, "package was installed, but the active binary is still sing-box-extended", new_version, latest_version,
			package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
	write_sing_box_variant_state(tiny ? "tiny" : "stable", new_version);
	restart_routex_after_successful_change();
	if (!wait_routex_running_after_sing_box_change() || !finish_selected_core())
		fail_package_sing_box_install(action, tiny, "was installed, but RouteX did not start cleanly", new_version, latest_version,
			package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
	remove_file(backup_binary);
	remove_file(backup_cronet);
	clear_version_caches();
	action_success("sing_box", action, label + " has been installed", new_version, latest_version, new_version == current_version ? 0 : 1, "latest");
}

function check_routex() {
	let metadata = fetch_routex_latest_release_metadata();
	let fields = split(metadata, "\t");
	let latest_version = length(fields) > 0 && as_string(fields[0]) != "" ? as_string(fields[0]) : "unknown";
	let release_url = length(fields) > 1 ? as_string(fields[1]) : "";
	if (latest_version == "unknown")
		action_fail("routex", "check_update", "Failed to check RouteX updates", ROUTEX_VERSION, latest_version);

	write_routex_latest_version_cache(latest_version, now_seconds());
	if (!helper_success("routex-release-version-valid", [ ROUTEX_VERSION ])) {
		updates_log("RouteX current version is not a release version (" + ROUTEX_VERSION + ")");
		action_success("routex", "check_update", "Installed version is newer than release", ROUTEX_VERSION, latest_version, 0, "dev", release_url);
	}

	let compare = trim(helper_output("routex-release-version-compare", [ ROUTEX_VERSION, latest_version ]));
	if (compare == "")
		action_fail("routex", "check_update", "Failed to compare RouteX versions", ROUTEX_VERSION, latest_version);
	let status = status_from_compare(int(compare));
	if (status == "")
		action_fail("routex", "check_update", "Failed to compare RouteX versions", ROUTEX_VERSION, latest_version);
	if (status == "latest") {
		updates_log("RouteX is already up to date (" + ROUTEX_VERSION + ")");
		action_success("routex", "check_update", "Latest version is installed", ROUTEX_VERSION, latest_version, 0, status, release_url);
	}
	if (status == "outdated") {
		updates_log("RouteX update found: " + ROUTEX_VERSION + " -> " + latest_version);
		action_success("routex", "check_update", "Update is available", ROUTEX_VERSION, latest_version, 0, status, release_url);
	}
	updates_log("RouteX installed version is newer than upstream release: " + ROUTEX_VERSION + " -> " + latest_version);
	action_success("routex", "check_update", "Installed version is newer than release", ROUTEX_VERSION, latest_version, 0, status, release_url);
}

function resolve_routex_release(target_version) {
	let release_json = "";
	let parts = split(ROUTEX_RELEASE_REPO, "/");
	if (length(parts) == 2 && as_string(target_version) != "")
		release_json = fetch_github_release_tag_json(parts[0], parts[1], target_version);
	if (release_json == "")
		release_json = latest_routex_release_json();
	if (release_json == "")
		return null;
	let asset_ext = is_apk() ? "apk" : "ipk";
	let i18n_required = pkg_is_installed("luci-i18n-routex-ru") ? "1" : "0";
	// The final two TSV columns are deliberately empty without the optional
	// translation. Strip the line ending, preserving their tab separators.
	let plan = replace(helper_output_input(release_json, "routex-release-plan", [ target_version, asset_ext, i18n_required ]), /[\r\n]+$/, "");
	let fields = split(plan, "\t");
	if (length(fields) < 7 || as_string(fields[1]) == "" || as_string(fields[2]) == "" || as_string(fields[3]) == "" || as_string(fields[4]) == "")
		return null;
	return {
		release_url: fields[0],
		backend_name: fields[1],
		backend_url: fields[2],
		app_name: fields[3],
		app_url: fields[4],
		i18n_name: fields[5],
		i18n_url: fields[6]
	};
}

const DEFAULT_SIGNING_PUBKEY = getenv("ROUTEX_DEFAULT_PUBKEY_PATH") || "/etc/routex/release-signing.pub";
const PREV_SIGNING_PUBKEY = getenv("ROUTEX_PREV_PUBKEY_PATH") || "/etc/routex/release-signing.prev.pub";

function resolve_routex_signing_pubkey() {
	let pubkey = getenv("ROUTEX_SIGNING_PUBKEY") || "";
	if (pubkey != "")
		return pubkey;
	if (file_nonempty(DEFAULT_SIGNING_PUBKEY))
		return DEFAULT_SIGNING_PUBKEY;
	return "";
}

function verify_sig_with_pubkey(sums_file, sig_file, pubkey) {
	if (pubkey == "" || !file_nonempty(pubkey))
		return false;
	let key_text = read_file(pubkey);
	let is_pem = index(key_text, "BEGIN PUBLIC KEY") >= 0;
	if (is_pem) {
		if (command_exists("openssl"))
			return command_success_from_args([ "openssl", "dgst", "-sha256", "-verify", pubkey, "-signature", sig_file, sums_file ]);
		return false;
	}
	if (command_exists("usign"))
		return command_success_from_args([ "usign", "-V", "-m", sums_file, "-x", sig_file, "-p", pubkey ]);
	if (command_exists("openssl"))
		return command_success_from_args([ "openssl", "dgst", "-sha256", "-verify", pubkey, "-signature", sig_file, sums_file ]);
	return false;
}

function verify_routex_manifest_signature(latest_version, sums_file, allow_prev_key) {
	let pubkey = resolve_routex_signing_pubkey();
	let req_sig = getenv("ROUTEX_REQUIRE_SIGNATURE") || "auto";
	if (req_sig == "0" && (getenv("ROUTEX_SIGNING_PUBKEY") || "") == "")
		return true;
	if (req_sig != "1" && pubkey == "")
		return true;
	if (pubkey == "" || !file_nonempty(pubkey)) {
		updates_log("Trusted signing public key is missing or empty; refusing LuCI self-update", "error");
		return false;
	}
	let sig_url = ROUTEX_DOWNLOAD_URL + "/" + ROUTEX_RELEASE_REPO + "/releases/download/" + latest_version + "/SHA256SUMS.sig";
	let sig_file = tmp_dir + "/SHA256SUMS." + latest_version + ".sig";
	if (!download_with_retry(sig_url, sig_file, "SHA256SUMS.sig") || !file_nonempty(sig_file)) {
		remove_file(sig_file);
		updates_log("SHA256SUMS.sig is missing or empty; refusing LuCI self-update", "error");
		return false;
	}
	let ok = verify_sig_with_pubkey(sums_file, sig_file, pubkey);
	if (!ok && allow_prev_key && (getenv("ROUTEX_SIGNING_PUBKEY") || "") == "" && file_nonempty(PREV_SIGNING_PUBKEY)) {
		ok = verify_sig_with_pubkey(sums_file, sig_file, PREV_SIGNING_PUBKEY);
		if (ok)
			updates_log("Rollback manifest signature for " + latest_version + " verified using previous rotated signing key");
	}
	remove_file(sig_file);
	if (!ok)
		updates_log("Manifest signature verification failed for " + latest_version, "error");
	return ok;
}

function verify_routex_sha256sums(latest_version, files, allow_prev_key) {
	let hash = require("singbox.provenance").hash_file;
	let sums_url = ROUTEX_DOWNLOAD_URL + "/" + ROUTEX_RELEASE_REPO + "/releases/download/" + latest_version + "/SHA256SUMS";
	let sums_file = tmp_dir + "/SHA256SUMS." + latest_version;
	if (!download_with_retry(sums_url, sums_file, "SHA256SUMS") || !file_nonempty(sums_file)) {
		remove_file(sums_file);
		return false;
	}
	if (!verify_routex_manifest_signature(latest_version, sums_file, allow_prev_key == true)) {
		remove_file(sums_file);
		return false;
	}
	let raw = read_file(sums_file);
	remove_file(sums_file);
	if (raw == "")
		return false;
	let expected_map = {};
	for (let line in split(raw, "\n")) {
		let m = match(trim(line), /^([0-9a-fA-F]{64})[ \t]+\*?(.+)$/);
		if (m)
			expected_map[trim(m[2])] = lc(m[1]);
	}
	for (let file in files) {
		let name = path_basename(file);
		let expected = expected_map[name] || "";
		if (expected == "") {
			updates_log("SHA256SUMS missing entry for " + name);
			remove_file(file);
			return false;
		}
		let actual = lc(as_string(hash(file) || ""));
		if (actual == "" || actual != expected) {
			updates_log("SHA256 mismatch for " + name);
			remove_file(file);
			return false;
		}
	}
	return true;
}

const UPDATE_STATE_DIR = getenv("ROUTEX_STATE_DIR") || "/etc/routex/update-state";

function acquire_routex_state_lock() {
	ensure_dir(UPDATE_STATE_DIR);
	let lock_dir = UPDATE_STATE_DIR + "/op.lock";
	let me = as_string(owner_pid());
	let my_ticks = pid_starttime(me);
	let owner_line = my_ticks != "" ? ("luci:" + me + ":" + my_ticks + "\n") : ("luci:" + me + "\n");
	let guard = open_dir_lock_guard(lock_dir);
	if (!guard)
		return false;
	let ok = false;
	try {
		if (fs.mkdir(lock_dir, 448)) {
			write_file(lock_dir + "/owner", owner_line);
			ok = true;
		} else {
			let st = fs.lstat(lock_dir);
			if (st && st.type == "directory") {
				let owner_info = trim(split(as_string(read_file(lock_dir + "/owner")), /\r?\n/)[0]);
				let parts = split(owner_info, ":");
				let role = length(parts) >= 1 ? parts[0] : "";
				let pid = length(parts) >= 2 ? parts[1] : "";
				let ticks = length(parts) >= 3 ? parts[2] : "";
				let valid_pid = match(pid, /^[1-9][0-9]*$/) != null;
				if (valid_pid && role == "luci" && pid == me && (ticks == "" || ticks == my_ticks)) {
					ok = true;
				} else if (valid_pid && pid_incarnation_running(pid, ticks)) {
					ok = false;
				} else if (!valid_pid && (now_seconds() - int(st.mtime || 0)) < LOCK_GRACE_SECONDS) {
					ok = false;
				} else if (safe_remove_dir_lock(lock_dir, "owner") && fs.mkdir(lock_dir, 448)) {
					write_file(lock_dir + "/owner", owner_line);
					ok = true;
				}
			}
		}
	} catch (e) {
		ok = false;
	}
	guard.close();
	return ok;
}

function release_routex_state_lock() {
	let lock_dir = UPDATE_STATE_DIR + "/op.lock";
	let me = as_string(owner_pid());
	let my_ticks = pid_starttime(me);
	let guard = open_dir_lock_guard(lock_dir);
	if (!guard)
		return;
	try {
		let owner_info = trim(split(as_string(read_file(lock_dir + "/owner")), /\r?\n/)[0]);
		let parts = split(owner_info, ":");
		let role = length(parts) >= 1 ? parts[0] : "";
		let pid = length(parts) >= 2 ? parts[1] : "";
		let ticks = length(parts) >= 3 ? parts[2] : "";
		if (role == "luci" && pid == me && (ticks == "" || ticks == my_ticks))
			safe_remove_dir_lock(lock_dir, "owner");
	} catch (e) {}
	guard.close();
}

function write_routex_update_state(phase, prev_version, latest_version, was_running, backup_config, rb_files, extra) {
	ensure_dir(UPDATE_STATE_DIR);
	let state_obj = {
		owner: "luci",
		phase: phase,
		prev_version: prev_version,
		latest_version: latest_version,
		was_running: was_running ? 1 : 0,
		backup_config: backup_config || "",
		rb_files: rb_files || []
	};
	if (type(extra) == "object") {
		if (extra.packages_restored != null)
			state_obj.packages_restored = extra.packages_restored ? true : false;
		if (extra.config_restored != null)
			state_obj.config_restored = extra.config_restored ? true : false;
		if (extra.service_started != null)
			state_obj.service_started = extra.service_started ? true : false;
		if (extra.health_check != null)
			state_obj.health_check = extra.health_check ? true : false;
		if (extra.failure_class != null)
			state_obj.failure_class = as_string(extra.failure_class);
		if (extra.root_cause != null)
			state_obj.root_cause = as_string(extra.root_cause);
		if (extra.diag_file != null)
			state_obj.diag_file = as_string(extra.diag_file);
		if (extra.recovery_cmd != null)
			state_obj.recovery_cmd = as_string(extra.recovery_cmd);
	}
	let tmp_state = UPDATE_STATE_DIR + "/state.json.tmp";
	if (write_file(tmp_state, sprintf("%J\n", state_obj)))
		command_success_from_args([ "mv", "-f", tmp_state, UPDATE_STATE_DIR + "/state.json" ]);
}

function clear_routex_update_state() {
	command_success_from_args([ "rm", "-rf", UPDATE_STATE_DIR + "/state", UPDATE_STATE_DIR + "/state.json", UPDATE_STATE_DIR + "/rollback-diagnostics.log", UPDATE_STATE_DIR + "/rollback" ]);
	release_routex_state_lock();
}

function is_routex_service_noise_line(line) {
	let s = trim(as_string(line));
	if (s == "")
		return true;
	if (match(s, /ubus.*Not found/i) ||
		match(s, /Command failed:\s*Not found/i) ||
		match(s, /udhcpc:\s*(no lease|sending discover|started|broadcasting)/i))
		return true;
	return false;
}

function classify_routex_service_failure(output, default_class) {
	let cls = default_class || "service_start";
	let config_cause = "";
	let generic_cause = "";
	let saw_noise = false;
	for (let raw_line in split(as_string(output), "\n")) {
		let line = trim(replace(as_string(raw_line), /[\r\t]+/g, " "));
		if (line == "")
			continue;
		if (is_routex_service_noise_line(line)) {
			saw_noise = true;
			continue;
		}
		if (config_cause == "" && match(line, /(validation|invalid|config|configuration|subscription|own section|own rule|circular|detour|uci|parse error|syntax error|section |cannot download|self-referen|oversecure|duplicate|missing required|schema)/i)) {
			config_cause = substr(line, 0, 240);
			break;
		}
		if (generic_cause == "" && match(line, /(error|failed|fatal|denied|cannot|unable|not running|not applied|missing|refus)/i))
			generic_cause = substr(line, 0, 240);
	}
	if (config_cause != "")
		return { failure_class: "config_validation", root_cause: config_cause };
	if (generic_cause != "")
		return { failure_class: cls, root_cause: generic_cause };
	if (saw_noise)
		return {
			failure_class: cls,
			root_cause: "Service did not become healthy (unclassified runtime failure; background ubus/udhcpc notices excluded)"
		};
	if (cls == "health_check")
		return { failure_class: "health_check", root_cause: "RouteX service failed post-rollback health check" };
	return { failure_class: "service_start", root_cause: "RouteX service failed to start after rollback" };
}

function save_routex_rollback_diagnostics(phase, prev_version, latest_version, reason, res, raw_output) {
	ensure_dir(UPDATE_STATE_DIR);
	let diag_path = UPDATE_STATE_DIR + "/rollback-diagnostics.log";
	let text = sprintf(
		"phase=%s\nold_version=%s\ntarget_version=%s\norig_reason=%s\npackages_restored=%d\nconfig_restored=%d\nservice_started=%d\nhealth_check=%d\nfailure_class=%s\nroot_cause=%s\nrecovery_command=sh install.sh --recover-rollback\n\n--- service output ---\n%s\n",
		phase,
		as_string(prev_version),
		as_string(latest_version),
		as_string(reason),
		res.packages_restored ? 1 : 0,
		res.config_restored ? 1 : 0,
		res.service_started ? 1 : 0,
		res.health_check ? 1 : 0,
		as_string(res.failure_class),
		as_string(res.root_cause),
		as_string(raw_output) != "" ? as_string(raw_output) : "(no service output captured)"
	);
	if (write_file(diag_path, text)) {
		command_success_from_args([ "chmod", "0600", diag_path ]);
		return diag_path;
	}
	return "";
}

function rollback_routex_self_update(prev_version, rb_files, backup_config, was_running, reason, preserve_user_config, latest_version) {
	updates_log("Original RouteX self-update error: " + reason, "error");
	updates_log("Rolling back RouteX to previous version " + prev_version, "warn");
	let res = {
		ok: false,
		phase: "rolling_back",
		packages_restored: false,
		config_restored: false,
		service_started: false,
		health_check: false,
		failure_class: "",
		root_cause: "",
		diag_file: "",
		recovery_cmd: "sh install.sh --recover-rollback"
	};

	let pkgs_already_match = false;
	if (prev_version != "" && installed_package_version("routex") == prev_version && file_exists(SERVICE_INIT)) {
		let need_app = false;
		for (let f in (rb_files || [])) {
			if (match(as_string(f), /luci-app-routex_/))
				need_app = true;
		}
		if (!need_app || installed_package_version("luci-app-routex") == prev_version)
			pkgs_already_match = true;
	}

	let pkgs_ok = true;
	if (pkgs_already_match) {
		updates_log("RouteX packages already match previous version " + prev_version + "; skipping reinstall");
	} else if (length(rb_files) > 0) {
		let rb_cmd = is_apk() ? pkg_install_files_command(rb_files) : command_from_args([ "opkg", "install", "--force-downgrade", "--force-reinstall", ...rb_files ]);
		if (!run_logged_install("Rolling back RouteX to " + prev_version, rb_cmd))
			pkgs_ok = false;
	}
	if (prev_version != "" && installed_package_version("routex") != prev_version)
		pkgs_ok = false;
	res.packages_restored = pkgs_ok;

	let cfg_ok = true;
	if (preserve_user_config) {
		updates_log("Preserving user-modified " + CONFIG_FILE + " during recovery retry");
	} else if (backup_config != "" && file_exists(backup_config)) {
		if (!command_success_from_args([ "cp", "-f", backup_config, CONFIG_FILE ]))
			cfg_ok = false;
		command_success_from_args([ "chmod", "0600", CONFIG_FILE ]);
	}
	res.config_restored = cfg_ok;

	remove_file("/var/luci-indexcache");
	command_success("rm -f /var/luci-indexcache* /tmp/luci-indexcache* 2>/dev/null");
	command_success("rm -rf /tmp/luci-modulecache/ 2>/dev/null");
	if (file_exists("/etc/init.d/rpcd") && !command_success_from_args([ "/etc/init.d/rpcd", "reload" ]))
		command_success_from_args([ "/etc/init.d/rpcd", "restart" ]);
	command_success_from_args([ "killall", "-HUP", "rpcd" ]);

	let svc_output = "";
	if (was_running) {
		routex_was_running = true;
		if (file_exists(SERVICE_INIT)) {
			command_success_from_args([ SERVICE_INIT, "enable" ]);
			let restart_res = capture_command_from_args([ SERVICE_INIT, "restart" ]);
			svc_output = restart_res.output;
			if (restart_res.code == 0) {
				res.service_started = true;
				if (wait_routex_running_after_sing_box_change()) {
					res.health_check = true;
				} else {
					let classified = classify_routex_service_failure(svc_output, "health_check");
					res.failure_class = classified.failure_class;
					res.root_cause = classified.root_cause;
				}
			} else {
				let classified = classify_routex_service_failure(svc_output, "service_start");
				res.failure_class = classified.failure_class;
				res.root_cause = classified.root_cause;
			}
		} else {
			res.failure_class = "service_start";
			res.root_cause = SERVICE_INIT + " is missing after rollback";
		}
	} else {
		if (file_exists(SERVICE_INIT))
			command_success_from_args([ SERVICE_INIT, "stop" ]);
		res.service_started = true;
		res.health_check = true;
	}

	clear_version_caches();
	res.ok = res.packages_restored && res.config_restored && res.service_started && res.health_check;
	if (res.ok) {
		res.phase = "completed";
		updates_log(sprintf("Rollback result: restored RouteX %s and verified previous state (packages_restored=1 config_restored=1 service_started=1 health_check=1)", prev_version));
		return res;
	}

	if (res.packages_restored && (!res.service_started || !res.health_check)) {
		res.phase = res.failure_class == "config_validation" ? "rollback_failed_config" : "rollback_failed_service";
		res.diag_file = save_routex_rollback_diagnostics(res.phase, prev_version, latest_version || "", reason, res, svc_output);
		write_routex_update_state(res.phase, prev_version, latest_version || "", was_running, backup_config, rb_files, res);
		updates_log(sprintf(
			"Rollback status (%s): packages_restored=%d config_restored=%d service_started=%d health_check=%d; RouteX %s packages are already installed (no factory reset required); root cause (%s): %s; fix /etc/config/routex and retry recovery (%s)",
			res.phase,
			res.packages_restored ? 1 : 0,
			res.config_restored ? 1 : 0,
			res.service_started ? 1 : 0,
			res.health_check ? 1 : 0,
			prev_version,
			res.failure_class,
			res.root_cause,
			res.recovery_cmd
		), "error");
	} else {
		res.phase = "rolling_back";
		if (res.failure_class == "")
			res.failure_class = "package_restore";
		if (res.root_cause == "")
			res.root_cause = "Failed to restore RouteX " + prev_version + " packages";
		res.diag_file = save_routex_rollback_diagnostics(res.phase, prev_version, latest_version || "", reason, res, svc_output);
		updates_log("Rollback result: failed to fully restore RouteX " + prev_version + " (" + res.root_cause + ")", "error");
	}
	return res;
}

function rollback_failure_summary(prev_version, res, fallback_prefix) {
	if (res && res.packages_restored && (!res.service_started || !res.health_check)) {
		return sprintf(
			"RouteX %s packages are restored (packages_restored=1, config_restored=%d, service_started=%d, health_check=%d), but service failed to start (%s): %s. No factory reset required; fix /etc/config/routex and run %s or retry in LuCI. Diagnostics: %s",
			prev_version,
			res.config_restored ? 1 : 0,
			res.service_started ? 1 : 0,
			res.health_check ? 1 : 0,
			res.phase,
			res.root_cause || "unknown error",
			res.recovery_cmd || "sh install.sh --recover-rollback",
			res.diag_file || (UPDATE_STATE_DIR + "/rollback-diagnostics.log")
		);
	}
	return fallback_prefix + "; rollback materials preserved in " + UPDATE_STATE_DIR;
}

function recover_interrupted_routex_self_update() {
	let state_path = UPDATE_STATE_DIR + "/state.json";
	let cli_state_path = UPDATE_STATE_DIR + "/state";
	if (!file_exists(state_path) && !file_exists(cli_state_path))
		return false;
	if (!acquire_routex_state_lock())
		action_fail("routex", "install", "Another update operation is already holding " + UPDATE_STATE_DIR);
	if (file_exists(cli_state_path) && !file_exists(state_path)) {
		let lines = split(read_file(cli_state_path), "\n");
		let phase = "", old_ver = "", target_ver = "", was_run = 0, cfg_bak = "";
		let rb_files = [];
		for (let line in lines) {
			let m = match(line, /^([A-Z0-9_]+)=(.*)$/);
			if (!m) continue;
			if (m[1] == "STATE_PHASE") phase = m[2];
			else if (m[1] == "STATE_OLD_VER") old_ver = m[2];
			else if (m[1] == "STATE_TARGET_VER") target_ver = m[2];
			else if (m[1] == "STATE_WAS_RUNNING") was_run = int(m[2]);
			else if (m[1] == "STATE_CFG_BACKUP") cfg_bak = m[2];
			else if ((m[1] == "STATE_PKG_BACKEND" || m[1] == "STATE_PKG_APP" || m[1] == "STATE_PKG_I18N") && m[2] != "")
				push(rb_files, m[2]);
		}
		if (phase == "" || phase == "prepared" || phase == "completed") {
			clear_routex_update_state();
			return false;
		}
		let preserve_cfg = (phase == "rollback_failed_config" || phase == "rollback_failed_service");
		updates_log("Detected interrupted CLI RouteX update (owner: cli, phase: " + phase + "); recovering previous version " + old_ver, "warn");
		let rb_res = rollback_routex_self_update(old_ver, rb_files, cfg_bak, was_run == 1, "Recovered interrupted CLI update from phase " + phase, preserve_cfg, target_ver);
		if (rb_res.ok) {
			clear_routex_update_state();
			action_success("routex", "install", "Recovered interrupted CLI RouteX update and restored " + old_ver, old_ver, target_ver, 0, "recovered");
		}
		release_routex_state_lock();
		action_fail("routex", "install", rollback_failure_summary(old_ver, rb_res, "Failed to recover interrupted CLI RouteX update"), old_ver, target_ver);
		return true;
	}
	let raw = read_file(state_path);
	let st = null;
	try {
		st = json(raw);
	} catch (e) {
		st = null;
	}
	if (st == null || !st.phase) {
		clear_routex_update_state();
		return false;
	}
	if (st.phase == "prepared" || st.phase == "completed") {
		clear_routex_update_state();
		return false;
	}
	let st_owner = st.owner || "luci";
	let preserve_cfg = (st.phase == "rollback_failed_config" || st.phase == "rollback_failed_service");
	updates_log("Detected interrupted RouteX self-update (owner: " + st_owner + ", phase: " + st.phase + "); recovering previous version " + st.prev_version, "warn");
	if (!preserve_cfg)
		write_routex_update_state("rolling_back", st.prev_version, st.latest_version, st.was_running == 1, st.backup_config, st.rb_files);
	let rb_res = rollback_routex_self_update(st.prev_version, st.rb_files || [], st.backup_config || "", st.was_running == 1, "Recovered interrupted LuCI self-update from phase " + st.phase, preserve_cfg, st.latest_version);
	if (rb_res.ok) {
		clear_routex_update_state();
		action_success("routex", "install", "Recovered interrupted RouteX self-update and restored " + st.prev_version, st.prev_version, st.latest_version, 0, "recovered");
	}
	release_routex_state_lock();
	action_fail("routex", "install", rollback_failure_summary(st.prev_version, rb_res, "Failed to recover interrupted RouteX self-update"), st.prev_version, st.latest_version);
	return true;
}

function install_routex() {
	recover_interrupted_routex_self_update();
	let latest_version = latest_routex_version();
	if (latest_version == "")
		latest_version = "unknown";
	if (latest_version == "unknown")
		action_fail("routex", "install", "Failed to resolve RouteX release", ROUTEX_VERSION, latest_version);

	let prev_version = installed_package_version("routex") || ROUTEX_VERSION;
	let was_running = routex_status_running_with_timeout();

	write_routex_latest_version_cache(latest_version, now_seconds());
	init_tmp_dir() || action_fail("routex", "install", "Failed to create temporary directory", ROUTEX_VERSION, latest_version);
	updates_log("Resolving RouteX release " + latest_version + " packages");
	let release = resolve_routex_release(latest_version);
	if (release == null)
		action_fail("routex", "install", "Failed to resolve RouteX release packages", ROUTEX_VERSION, latest_version);

	let backend_file = tmp_dir + "/" + release.backend_name;
	let app_file = tmp_dir + "/" + release.app_name;
	let i18n_file = release.i18n_url != "" ? tmp_dir + "/" + release.i18n_name : "";
	if (!download_with_retry(release.backend_url, backend_file, release.backend_name) ||
		!download_with_retry(release.app_url, app_file, release.app_name) ||
		(release.i18n_url != "" && !download_with_retry(release.i18n_url, i18n_file, release.i18n_name)))
		action_fail("routex", "install", "Failed to download RouteX release packages", ROUTEX_VERSION, latest_version);

	let verify_files = [ backend_file, app_file ];
	if (i18n_file != "")
		push(verify_files, i18n_file);
	if (!verify_routex_sha256sums(latest_version, verify_files))
		action_fail("routex", "install", "SHA256 verification failed for RouteX release packages", ROUTEX_VERSION, latest_version);

	let backup_config = "";
	let rb_dir = UPDATE_STATE_DIR + "/rollback";
	ensure_dir(rb_dir);
	if (file_exists(CONFIG_FILE)) {
		backup_config = rb_dir + "/routex.config.backup";
		if (!command_success_from_args([ "cp", "-f", CONFIG_FILE, backup_config ]))
			action_fail("routex", "install", "Failed to back up /etc/config/routex before self-update", prev_version, latest_version);
	}

	let rb_files = [];
	if (prev_version != "" && prev_version != "unknown" && prev_version != latest_version) {
		updates_log("Preparing rollback bundle for RouteX " + prev_version);
		let prev_release = resolve_routex_release(prev_version);
		if (prev_release == null)
			action_fail("routex", "install", "Cannot prepare rollback bundle for RouteX " + prev_version + "; aborting before modifying system", prev_version, latest_version);
		let rb_backend = rb_dir + "/" + prev_release.backend_name;
		let rb_app = rb_dir + "/" + prev_release.app_name;
		let rb_i18n = (installed_package_version("luci-i18n-routex-ru") != "" && prev_release.i18n_url != "") ? rb_dir + "/" + prev_release.i18n_name : "";
		if (!download_with_retry(prev_release.backend_url, rb_backend, prev_release.backend_name) ||
			!download_with_retry(prev_release.app_url, rb_app, prev_release.app_name) ||
			(rb_i18n != "" && !download_with_retry(prev_release.i18n_url, rb_i18n, prev_release.i18n_name)))
			action_fail("routex", "install", "Cannot download rollback bundle for RouteX " + prev_version + "; aborting before modifying system", prev_version, latest_version);
		push(rb_files, rb_backend);
		push(rb_files, rb_app);
		if (rb_i18n != "")
			push(rb_files, rb_i18n);
		if (!verify_routex_sha256sums(prev_version, rb_files, true))
			action_fail("routex", "install", "SHA256 verification failed for RouteX " + prev_version + " rollback bundle; aborting before modifying system", prev_version, latest_version);
		write_routex_update_state("prepared", prev_version, latest_version, was_running, backup_config, rb_files);
	}

	let pre_install_pubkey_raw = file_nonempty(DEFAULT_SIGNING_PUBKEY) ? read_file(DEFAULT_SIGNING_PUBKEY) : "";
	write_routex_update_state("installing", prev_version, latest_version, was_running, backup_config, rb_files);
	if (is_apk()) {
		let files = [ backend_file, app_file ];
		if (i18n_file != "")
			push(files, i18n_file);
		if (!run_logged_install("Installing RouteX release " + latest_version + " packages", pkg_install_files_command(files))) {
			write_routex_update_state("rolling_back", prev_version, latest_version, was_running, backup_config, rb_files);
			let rb_res = rollback_routex_self_update(prev_version, rb_files, backup_config, was_running, "APK package installation failed", false, latest_version);
			if (rb_res.ok)
				clear_routex_update_state();
			action_fail("routex", "install", rb_res.ok ? package_failure_message("Failed to install RouteX release packages") : rollback_failure_summary(prev_version, rb_res, package_failure_message("Failed to install RouteX release packages")), prev_version, latest_version);
		}
	} else {
		if (!run_logged_install("Installing LuCI app package " + release.app_name, pkg_install_files_command([ app_file ]))) {
			write_routex_update_state("rolling_back", prev_version, latest_version, was_running, backup_config, rb_files);
			let rb_res = rollback_routex_self_update(prev_version, rb_files, backup_config, was_running, "Failed to install LuCI app package", false, latest_version);
			if (rb_res.ok)
				clear_routex_update_state();
			action_fail("routex", "install", rb_res.ok ? package_failure_message("Failed to install LuCI app package") : rollback_failure_summary(prev_version, rb_res, package_failure_message("Failed to install LuCI app package")), prev_version, latest_version);
		}
		if (i18n_file != "" && !run_logged_install("Installing LuCI Russian i18n package " + release.i18n_name, pkg_install_files_command([ i18n_file ]))) {
			write_routex_update_state("rolling_back", prev_version, latest_version, was_running, backup_config, rb_files);
			let rb_res = rollback_routex_self_update(prev_version, rb_files, backup_config, was_running, "Failed to install LuCI Russian i18n package", false, latest_version);
			if (rb_res.ok)
				clear_routex_update_state();
			action_fail("routex", "install", rb_res.ok ? package_failure_message("Failed to install LuCI Russian i18n package") : rollback_failure_summary(prev_version, rb_res, package_failure_message("Failed to install LuCI Russian i18n package")), prev_version, latest_version);
		}
		if (!run_logged_install("Installing RouteX package " + release.backend_name, pkg_install_files_command([ backend_file ]))) {
			write_routex_update_state("rolling_back", prev_version, latest_version, was_running, backup_config, rb_files);
			let rb_res = rollback_routex_self_update(prev_version, rb_files, backup_config, was_running, "Failed to install RouteX backend package", false, latest_version);
			if (rb_res.ok)
				clear_routex_update_state();
			action_fail("routex", "install", rb_res.ok ? package_failure_message("Failed to install RouteX package") : rollback_failure_summary(prev_version, rb_res, package_failure_message("Failed to install RouteX package")), prev_version, latest_version);
		}
	}

	remove_file("/var/luci-indexcache");
	command_success("rm -f /var/luci-indexcache* /tmp/luci-indexcache* 2>/dev/null");
	command_success("rm -rf /tmp/luci-modulecache/ 2>/dev/null");
	if (file_exists("/etc/init.d/rpcd") && !command_success_from_args([ "/etc/init.d/rpcd", "reload" ]))
		command_success_from_args([ "/etc/init.d/rpcd", "restart" ]);
	command_success_from_args([ "killall", "-HUP", "rpcd" ]);

	if (was_running) {
		restart_routex_after_successful_change();
		if (!wait_routex_running_after_sing_box_change()) {
			write_routex_update_state("rolling_back", prev_version, latest_version, was_running, backup_config, rb_files);
			let rb_res = rollback_routex_self_update(prev_version, rb_files, backup_config, was_running, "RouteX service failed health check after self-update", false, latest_version);
			if (rb_res.ok)
				clear_routex_update_state();
			action_fail("routex", "install", rb_res.ok ? "RouteX self-update failed health check; previous version restored" : rollback_failure_summary(prev_version, rb_res, "RouteX self-update failed health check"), prev_version, latest_version);
		}
	}
	if (pre_install_pubkey_raw != "" && file_nonempty(DEFAULT_SIGNING_PUBKEY)) {
		let cur_pubkey_raw = read_file(DEFAULT_SIGNING_PUBKEY);
		if (cur_pubkey_raw != "" && cur_pubkey_raw != pre_install_pubkey_raw)
			write_file(PREV_SIGNING_PUBKEY, pre_install_pubkey_raw);
		else
			remove_file(PREV_SIGNING_PUBKEY);
	}
	clear_routex_update_state();
	clear_version_caches();
	let new_version = installed_package_version("routex");
	if (new_version == "")
		new_version = latest_version;
	updates_log("RouteX updated to " + new_version);
	action_success("routex", "install", "RouteX has been installed", new_version, latest_version, 1, "latest", release.release_url);
}

function prepare_selected_core(action) {
	// Ordinary unpinned installs keep their established resolver and API.
	if (!selected_request && !uci_core.get("routex.settings.sing_box_pinned_version") && !uci_core.get("routex.settings.sing_box_pinned_variant")) return;
	let sources=require("components.core_sources"),pins=require("components.core_pin"),versions=require("components.core_versions");
	core_selection=require("components.core_selection");
	let pin=pins.read(),env=sources.environment();
	if (!selected_request && !pin) return;
	if (!selected_request) {
		if (action != "install" && action != "check_update") {
			selected_error="pinned_variant_mismatch";
			action_fail("sing_box",action,"Unpin the core before changing its variant");
		}
		let resolved=versions.select(sources.fetch(env),env,pin);
		if (!resolved.candidate) {
			if (resolved.error=="github_rate_limited") github_error=resolved;
			selected_error=resolved.error;
			action_fail("sing_box",action,"Pinned core is unavailable from its configured source");
		}
		selected_release=resolved.candidate;
		if (action=="check_update") return;
		selected_request={action:"install",candidate_id:pin.variant+"~"+env.architecture+"~"+env.package_type+"~"+pin.version,
			expected_current_version:sources.current_version(),pin:true};
	}
	let profile=require("config.profile_runtime"),candidate=require("components.core_candidate"),hash=require("singbox.provenance").hash_file;
	let directory=tmp_dir+"/selected",staged=directory+"/binary",configuration=directory+"/config",downloads=directory+"/downloads";
	if (!fs.mkdir(directory,448) || !fs.mkdir(downloads,448) || !fs.mkdir(configuration,448) || !fs.mkdir(staged,448)) {
		selected_error="storage_unavailable";action_fail("sing_box",action,"Cannot create private core staging directory");
	}
	let stat=fs.lstat(CONFIG_FILE);
	if (!stat || stat.type!="file" || stat.size>1048576) {
		selected_error="invalid_config_file";action_fail("sing_box",action,"Cannot read saved RouteX configuration");
	}
	selected_original_config=fs.readfile(CONFIG_FILE);
	if (selected_original_config==null) action_fail("sing_box",action,"Cannot preserve saved configuration");
	// Keep the exact original configuration alongside the existing offline
	// rollback material if restoration later requires administrator attention.
	let saved=fs.open(directory+"/original.uci","wex",384);
	if (!saved) action_fail("sing_box",action,"Cannot preserve saved configuration");
	let saved_ok=saved.write(selected_original_config)==length(selected_original_config);saved.close();
	if (!saved_ok || fs.readfile(directory+"/original.uci")!=selected_original_config)
		action_fail("sing_box",action,"Cannot preserve saved configuration");
	let previous_package=env.variant=="stable"?"sing-box":env.variant=="tiny"?"sing-box-tiny":env.variant=="extended"?"sing-box-extended":"";
	let previous_package_version=previous_package?installed_package_version(previous_package):"";
	selected_hooks={
		current:sources.current_version,digest:()=>hash(CONFIG_FILE),environment:()=>env,fetch:sources.fetch,
		download:function(release) {
			if (!ensure_tmp_download_capacity(release.asset_size||67108864,"selected core")) return null;
			if (release.repository_package) return sources.download_repository(release,downloads);
			let file=downloads+"/"+release.asset_name;
			return sources.download(release.asset_url,file,release.asset_size,120)?file:null;
		},
		stage:function(archive, release) {
			if (!release.repository_package && !release.sha256)
				release.sha256 = core_release_asset_digest("", release.asset_url);
			return candidate.stage(archive, release, staged);
		},
		check:function(core) {
			let read=profile.read_document(CONFIG_FILE,configuration,"Core preflight");
			if (!read.success) return false;
			let prepared=profile.prepare(read.document,configuration);
			return prepared.success && profile.hooks(read.document,configuration,core).validate(prepared.path);
		},
		pin_read:pins.read,pin_write:pins.write,package_version:installed_package_version,
		restored:()=> (!previous_package || installed_package_version(previous_package)==previous_package_version) &&
			(!routex_was_running || routex_status_running_with_timeout())
	};
	let prepared=core_selection.prepare(selected_request,selected_hooks);
	if (!prepared.success) {
		if (prepared.error=="github_rate_limited") github_error=prepared;
		selected_error=prepared.error;action_fail("sing_box",action,"Selected core preflight failed");
	}
	if (hash(directory+"/original.uci")!=prepared.expected_digest) {
		selected_error="conflict";action_fail("sing_box",action,"Configuration changed while preserving rollback settings");
	}
	selected_core=prepared;selected_release=prepared.candidate;
	// Release the expanded candidate before staging rollback packages. The
	// already verified, private archive remains the installer's sole input.
	command_success_from_args(["rm","-rf",staged,configuration]);
}

function resolve_tachyon_core_arch_suffix() {
	let host_arch = trim(command_output_from_args([ "uname", "-m" ]));
	let distrib_arch = read_openwrt_release_value("DISTRIB_ARCH");
	return trim(helper_output("tachyon-core-arch-suffix", [ host_arch, distrib_arch ]));
}

function read_tachyon_core_binary_version() {
	if (!command_exists("tachyon-core"))
		return "";
	return trim(command_output_from_args([ "sh", "-c", "tachyon-core version 2>/dev/null | head -n 1 | awk '{print $NF}'" ]));
}

function resolve_tachyon_core_latest_tag_fallback() {
	let url = "https://github.com/Dushnilin/tachyon-core/releases/latest";
	let proxy_address = service_proxy_address();
	let args = [ "curl", "--connect-timeout", "5", "-m", "15", "-fsSLI", "-o", "/dev/null", "-w", "%{url_effective}" ];
	if (proxy_address != "") {
		push(args, "-x");
		push(args, "http://" + proxy_address);
	}
	push(args, url);
	let effective = trim(command_output_from_args(args));
	if (effective == "" && proxy_address != "") {
		args = [ "curl", "--connect-timeout", "5", "-m", "15", "-fsSLI", "-o", "/dev/null", "-w", "%{url_effective}", url ];
		effective = trim(command_output_from_args(args));
	}
	let matched = match(effective, /\/releases\/tag\/([^\/?#\s]+)$/);
	return matched != null ? as_string(matched[1]) : "";
}

function resolve_tachyon_core_release() {
	let arch_suffix = resolve_tachyon_core_arch_suffix();
	if (arch_suffix == "")
		return null;

	let pkg_ext = is_apk() ? "apk" : "ipk";
	let releases_json = fetch_github_releases_json("Dushnilin", "tachyon-core", 10);
	if (releases_json != "") {
		let tag = trim(helper_output_input(releases_json, "tachyon-core-release-tag", []));
		if (tag != "") {
			let release_json = helper_output_input(releases_json, "release-by-tag", [ tag ]);
			if (release_json != "") {
				let asset_url = trim(helper_output_input(release_json, "tachyon-core-asset-url", [ arch_suffix, pkg_ext ]));
				if (asset_url != "") {
					let asset_name = path_basename(asset_url);
					let asset_size = int(trim(helper_output_input(release_json, "release-asset-size-by-url", [ asset_url ])) || "0", 10) || 0;
					let digest_info = resolve_tachyon_core_trusted_digest(release_json, asset_url, tag, arch_suffix, pkg_ext);
					let release_url = trim(helper_output_input(release_json, "json-file-field", [ "-", "html_url", "" ]));
					if (release_url == "")
						release_url = "https://github.com/Dushnilin/tachyon-core/releases/tag/" + tag;
					return {
						tag,
						version: replace(tag, /^v/, ""),
						release_url,
						asset_name,
						asset_url,
						asset_size,
						asset_sha256: digest_info.digest,
						asset_digest_source: digest_info.source,
						asset_digest_error: digest_info.error
					};
				}
			}
		}
	}

	let fallback_tag = resolve_tachyon_core_latest_tag_fallback();
	if (fallback_tag == "")
		return null;
	github_error = null;
	let base_arch = replace(arch_suffix, "-musl", "");
	let asset_name = "tachyon-core-" + base_arch + "-" + fallback_tag + "." + pkg_ext;
	let asset_url = "https://github.com/Dushnilin/tachyon-core/releases/download/" + fallback_tag + "/" + asset_name;
	let fallback_release_json = fetch_github_release_tag_json("Dushnilin", "tachyon-core", fallback_tag);
	let fallback_digest = resolve_tachyon_core_trusted_digest(fallback_release_json, asset_url, fallback_tag, arch_suffix, pkg_ext);
	return {
		tag: fallback_tag,
		version: replace(fallback_tag, /^v/, ""),
		release_url: "https://github.com/Dushnilin/tachyon-core/releases/tag/" + fallback_tag,
		asset_name,
		asset_url,
		asset_size: 8388608,
		asset_sha256: fallback_digest.digest,
		asset_digest_source: fallback_digest.source,
		asset_digest_error: fallback_digest.error
	};
}

function extract_tachyon_core_tarball(archive_file) {
	let extract_dir = tmp_dir + "/tachyon-core-extract";
	command_success_from_args([ "rm", "-rf", extract_dir ]);
	if (!ensure_dir(extract_dir))
		return false;
	if (!run_logged("Extracting Tachyon Core archive", command_from_args([ "tar", "-xzf", archive_file, "-C", extract_dir ])))
		return false;

	let candidate = trim(command_output_from_args([ "find", extract_dir, "-type", "f", "-name", "tachyon-core" ]));
	if (candidate == "")
		return false;

	return install_staged_file(candidate, "/usr/bin/tachyon-core", "0755");
}

function install_tachyon_core(action) {
	init_tmp_dir() || action_fail("sing_box", action, "Failed to create temporary directory");
	let current_variant = sing_box_runtime_output("variant", []);
	let current_version = sing_box_runtime_output("version", []);
	let previous_marker = sing_box_runtime_output("read-variant-marker", []);
	let previous_version_state = sing_box_runtime_output("read-version-state", []);

	let release = resolve_tachyon_core_release();
	if (release == null)
		action_fail("sing_box", action, "Failed to resolve Tachyon Core release from Dushnilin/tachyon-core", current_version);

	let latest_version = release.version;
	if (action == "check_update") {
		if (current_variant != "tachyon-core")
			action_fail("sing_box", action, "Tachyon Core is not currently active", current_version, latest_version);
		check_success("sing_box", normalize_sing_box_version(current_version), normalize_sing_box_version(latest_version), release.release_url);
	}

	if (current_variant == "tachyon-core" &&
		command_exists("tachyon-core") &&
		normalize_sing_box_version(current_version) != "" &&
		normalize_sing_box_version(current_version) == normalize_sing_box_version(latest_version)) {
		write_sing_box_variant_state("tachyon-core", current_version);
		install_managed_sing_box_service_script(true);
		disable_standalone_service("tachyon-core");
		clear_version_caches();
		action_success("sing_box", action, "Tachyon Core is already at the latest version", current_version, latest_version, 0, "latest", release.release_url);
	}

	if (!ensure_tmp_download_capacity(release.asset_size || 16777216, release.asset_name))
		action_fail("sing_box", action, "Not enough available RAM/tmpfs to download Tachyon Core", current_version, latest_version);

	if (as_string(release.asset_sha256 || "") == "")
		action_fail("sing_box", action, release.asset_digest_error || ("Missing trusted SHA256 digest for Tachyon Core " + release.asset_name), current_version, latest_version);

	let package_file = tmp_dir + "/" + release.asset_name;
	if (!download_with_retry(release.asset_url, package_file, release.asset_name))
		action_fail("sing_box", action, "Failed to download Tachyon Core package", current_version, latest_version);
	if (!verify_downloaded_asset_sha256(package_file, release.asset_sha256, release.asset_name))
		action_fail("sing_box", action, "SHA256 verification failed for Tachyon Core package", current_version, latest_version);
	save_third_party_pin(release.asset_url, release.asset_sha256);

	let is_tarball = match(release.asset_name, /\.tar\.gz$/) != null;
	if (!is_tarball && !run_logged("Updating package lists before Tachyon Core installation", pkg_list_update_command()))
		action_fail("sing_box", action, "Failed to update package lists", current_version, latest_version);

	preserve_core_migration_settings(current_variant, "tachyon-core");
	restore_core_migration_settings_if_needed();

	let had_sing_box = current_variant != "tachyon-core" &&
		(file_exists("/usr/bin/sing-box") || pkg_is_installed("sing-box") ||
		pkg_is_installed("sing-box-tiny") || pkg_is_installed("sing-box-extended"));
	if (had_sing_box && sing_box_variant_is_package_managed(current_variant))
		stage_previous_sing_box_package(current_variant, action, false);

	stop_routex_before_sing_box_change();
	backup_core_pkg_db(tmp_dir + "/core-db-bak");
	if (file_exists(CONFIG_FILE))
		command_success_from_args([ "cp", "-f", CONFIG_FILE, tmp_dir + "/core-cfg-bak" ]);

	let backup_binary = "";
	let backup_sb = "";
	let backup_cronet = "";
	let backup_config = "";
	let cronet_touched = false;
	if (file_exists(CONFIG_FILE)) {
		backup_config = tmp_dir + "/routex.config.backup." + owner_pid();
		command_success_from_args([ "cp", "-f", CONFIG_FILE, backup_config ]);
	}
	if (current_variant == "tachyon-core" && file_exists("/usr/bin/tachyon-core")) {
		backup_binary = tmp_dir + "/tachyon-core.routex-backup." + owner_pid();
		move_file_to_backup("/usr/bin/tachyon-core", backup_binary);
	}
	if (had_sing_box) {
		if (file_exists("/usr/bin/sing-box")) {
			backup_sb = tmp_dir + "/sing-box.routex-backup." + owner_pid();
			move_file_to_backup("/usr/bin/sing-box", backup_sb);
		}
		if (file_exists("/usr/lib/libcronet.so")) {
			cronet_touched = true;
			backup_cronet = tmp_dir + "/libcronet.so.routex-backup." + owner_pid();
			move_file_to_backup("/usr/lib/libcronet.so", backup_cronet);
		}
		updates_log("Removing sing-box core before installing Tachyon Core; RouteX settings are preserved for migration");
		remove_sing_box_packages_and_files();
	}

	let installed_ok = false;
	if (is_tarball)
		installed_ok = extract_tachyon_core_tarball(package_file);
	else
		installed_ok = run_logged_install("Installing Tachyon Core package", pkg_install_files_command([ package_file ]));
	remove_file(package_file);

	if (!installed_ok || read_tachyon_core_binary_version() == "") {
		if (backup_binary != "" && file_exists(backup_binary))
			restore_file_backup("/usr/bin/tachyon-core", backup_binary);
		if (had_sing_box) {
			restore_sing_box_after_failed_package_install(is_tarball ? "" : "tachyon-core", current_variant, backup_sb, backup_cronet, previous_marker, previous_version_state, cronet_touched);
			if (!pkg_is_installed("sing-box") && !pkg_is_installed("sing-box-tiny") && !pkg_is_installed("sing-box-extended")) {
				if (!restore_core_pkg_db(tmp_dir + "/core-db-bak", [ "sing-box", "sing-box-tiny", "sing-box-extended" ], "any"))
					retain_rollback_files = true;
			}
		}
		else {
			restore_sing_box_variant_state(previous_marker, previous_version_state);
			restore_sing_box_service_from_marker(previous_marker);
		}
		if (backup_config != "" && file_exists(backup_config)) {
			command_success_from_args([ "cp", "-f", backup_config, CONFIG_FILE ]);
			command_success_from_args([ "chmod", "0600", CONFIG_FILE ]);
		}
		restart_routex_after_successful_change();
		clear_version_caches();
		action_fail("sing_box", action, package_failure_message("Failed to install Tachyon Core"), current_version, latest_version);
	}

	let new_version = read_tachyon_core_binary_version();
	write_sing_box_variant_state("tachyon-core", new_version);
	install_managed_sing_box_service_script(true);
	disable_standalone_service("tachyon-core");

	restart_routex_after_successful_change();
	if (!wait_routex_running_after_sing_box_change() || !finish_selected_core()) {
		updates_log("Tachyon Core did not start cleanly; restoring previous core", "error");
		if (file_exists(SERVICE_INIT))
			command_success_from_args([ SERVICE_INIT, "stop" ]);
		if (backup_binary != "" && file_exists(backup_binary))
			restore_file_backup("/usr/bin/tachyon-core", backup_binary);
		if (had_sing_box) {
			remove_tachyon_core_packages_and_files();
			restore_sing_box_after_failed_package_install(is_tarball ? "" : "tachyon-core", current_variant, backup_sb, backup_cronet, previous_marker, previous_version_state, cronet_touched);
			if (!pkg_is_installed("sing-box") && !pkg_is_installed("sing-box-tiny") && !pkg_is_installed("sing-box-extended")) {
				if (!restore_core_pkg_db(tmp_dir + "/core-db-bak", [ "sing-box", "sing-box-tiny", "sing-box-extended" ], "any"))
					retain_rollback_files = true;
			}
		}
		else {
			restore_sing_box_variant_state(previous_marker, previous_version_state);
			restore_sing_box_service_from_marker(previous_marker);
		}
		if (backup_config != "" && file_exists(backup_config)) {
			command_success_from_args([ "cp", "-f", backup_config, CONFIG_FILE ]);
			command_success_from_args([ "chmod", "0600", CONFIG_FILE ]);
		}
		restart_routex_after_successful_change();
		clear_version_caches();
		action_fail("sing_box", action, "Tachyon Core was installed but RouteX did not start cleanly; previous core was restored", current_version, latest_version);
	}

	remove_file(backup_binary);
	remove_file(backup_sb);
	remove_file(backup_cronet);
	clear_version_caches();
	updates_log("Installed Tachyon Core " + new_version);
	action_success("sing_box", action, "Tachyon Core has been installed", new_version, latest_version, 1, "latest", release.release_url);
}

function dispatch_sing_box(action) {
	if (action == "remove") {
		remove_active_core();
		return;
	}
	prepare_selected_core(action);
	if (action == "install_tachyon_core") {
		install_tachyon_core(action);
		return;
	}
	if (action == "install_extended") {
		install_sing_box_extended(action, false);
		return;
	}
	if (action == "install_extended_compressed") {
		install_sing_box_extended(action, true);
		return;
	}
	if (action == "install_tiny") {
		install_package_sing_box(action, true);
		return;
	}
	if (action == "install_stable") {
		install_package_sing_box(action, false);
		return;
	}

	let variant = sing_box_runtime_output("variant", []);
	if (variant == "tachyon-core")
		install_tachyon_core(action);
	else if (variant == "extended-compressed")
		install_sing_box_extended(action, true);
	else if (variant == "extended")
		install_sing_box_extended(action, false);
	else if (variant == "tiny")
		install_package_sing_box(action, true);
	else
		install_package_sing_box(action, false);
}

function normalize_component_name(component) {
	component = as_string(component);
	if (component == "sing-box" || component == "singbox")
		return "sing_box";
	if (component == "routex")
		return "routex";
	return component;
}

function component_action(component, action) {
	component = normalize_component_name(component);
	action = as_string(action);
	if (!acquire_component_lock())
		action_fail(component != "" ? component : "unknown", action != "" ? action : "unknown", "Another component action is already running");
	if (!init_tmp_dir())
		action_fail(component != "" ? component : "unknown", action != "" ? action : "unknown", "Failed to create temporary directory");
	if ((component == "routex" || component == "sing_box" || component == "zapret" ||
		component == "zapret2" || component == "byedpi") &&
		(action == "install" || (component == "sing_box" &&
		(action == "install_extended" || action == "install_extended_compressed" ||
		action == "install_tiny" || action == "install_stable" ||
		action == "install_tachyon_core"))))
		ensure_install_storage(component, action, 0);
	capture_routex_running_state();

	if (component == "routex" && action == "check_update")
		check_routex();
	else if (component == "routex" && action == "install")
		install_routex();
	else if (component == "sing_box" && (action == "check_update" || action == "install" ||
		action == "remove" ||
		action == "install_extended" || action == "install_extended_compressed" ||
		action == "install_tiny" || action == "install_stable" ||
		action == "install_tachyon_core"))
		dispatch_sing_box(action);
	else if (component == "zapret" && (action == "check_update" || action == "install"))
		install_zapret(action);
	else if (component == "zapret" && action == "remove")
		remove_optional_component("zapret", "zapret", "zapret", LIB_DIR + "/providers/zapret/runtime.uc");
	else if (component == "zapret2" && (action == "check_update" || action == "install"))
		install_zapret2(action);
	else if (component == "zapret2" && action == "remove")
		remove_optional_component("zapret2", "zapret2", "zapret2", LIB_DIR + "/providers/zapret2/runtime.uc");
	else if (component == "byedpi" && (action == "check_update" || action == "install"))
		install_byedpi(action);
	else if (component == "byedpi" && action == "remove")
		remove_optional_component("byedpi", "byedpi", "ByeDPI", LIB_DIR + "/providers/byedpi/runtime.uc");
	else
		action_fail(component != "" ? component : "unknown", action != "" ? action : "unknown", "Unknown component action");
}

let mode = ARGV[0] || "";
let operation_lock=null;
if((mode=="component-action" && ARGV[2]!="check_update") || mode=="component-version-action") {
	operation_lock=require("service.operation_lock").acquire_wait("component",true,2);
	if(!operation_lock) {
		write_json({success:false,message:"Another configuration operation is already running",error:"busy"});
		exit(1);
	}
}

if (mode == "component-version-action") {
	let info=fs.lstat(ARGV[1]||"");
	if (!info || info.type!="file" || info.size>8192 || (info.mode & 63)!=0) {
		write_json({success:false,error:"invalid_request"});exit(1);
	}
	try {selected_request=json(fs.readfile(ARGV[1]));}catch(e){selected_request=null;}
	if (!require("components.core_pin").request_valid(selected_request) || selected_request.action!="install") {
		write_json({success:false,error:"invalid_request"});exit(1);
	}
	component_action("sing_box","install");
} else if (mode == "component-action")
	component_action(ARGV[1], ARGV[2]);
else if (mode == "latest-routex-release-json")
	print(latest_routex_release_json());
else if (mode == "latest-routex-version")
	print(latest_routex_version(), "\n");
else if (mode == "routex-release-metadata")
	print(fetch_routex_latest_release_metadata(), "\n");
else if (mode == "tmp-download-capacity-fixture")
	exit(tmp_download_capacity_ok(ARGV[1], ARGV[2], ARGV[3], ARGV[4]) ? 0 : 1);
else {
	warn("Usage: components/action.uc <component-action|latest-routex-version|routex-release-metadata|tmp-download-capacity-fixture> ...\n");
	exit(1);
}
