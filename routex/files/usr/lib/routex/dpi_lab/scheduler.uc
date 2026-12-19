#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Settings & Automatic Scheduler

let fs = require("fs");
let common = require("dpi_lab.common");

const DEFAULT_SETTINGS = {
	mode: "manual", // manual | automatic | observer
	scheduler_enabled: false,
	interval_hours: 24,
	start_hour: 3,
	test_mode: "smart", // quick | full | smart
	components: [ "zapret", "zapret2" ],
	services: [ "youtube", "discord", "telegram", "twitch" ],
	max_cpu_pct: 95,
	min_free_ram_mb: 24,
	repeats: 3,
	auto_apply: false
};

function load_settings() {
	let saved = common.read_json_file(common.SETTINGS_FILE);
	let cfg = {};
	for (let k in DEFAULT_SETTINGS)
		cfg[k] = DEFAULT_SETTINGS[k];
	if (type(saved) == "object") {
		for (let k in saved) {
			if (DEFAULT_SETTINGS[k] != null)
				cfg[k] = saved[k];
		}
	}
	return cfg;
}

function save_settings(input) {
	let cur = load_settings();
	if (type(input) != "object")
		return { ok: false, error: "invalid_settings" };

	if (input.mode == "manual" || input.mode == "automatic" || input.mode == "observer")
		cur.mode = input.mode;
	if (input.scheduler_enabled != null)
		cur.scheduler_enabled = !!input.scheduler_enabled;
	if (input.interval_hours != null) {
		let h = int(input.interval_hours);
		if (h >= 1 && h <= 168) cur.interval_hours = h;
	}
	if (input.start_hour != null) {
		let sh = int(input.start_hour);
		if (sh >= 0 && sh <= 23) cur.start_hour = sh;
	}
	if (input.test_mode == "quick" || input.test_mode == "full" || input.test_mode == "smart")
		cur.test_mode = input.test_mode;
	if (type(input.components) == "array") {
		let comps = [];
		for (let c in input.components) {
			if (c == "zapret" || c == "zapret2") push(comps, c);
		}
		if (length(comps) > 0) cur.components = comps;
	}
	if (type(input.services) == "array")
		cur.services = input.services;
	if (input.max_cpu_pct != null) {
		let cpu = int(input.max_cpu_pct);
		if (cpu >= 30 && cpu <= 100) cur.max_cpu_pct = cpu;
	}
	if (input.min_free_ram_mb != null) {
		let ram = int(input.min_free_ram_mb);
		if (ram >= 8 && ram <= 256) cur.min_free_ram_mb = ram;
	}
	if (input.repeats != null) {
		let rep = int(input.repeats);
		if (rep >= 1 && rep <= 5) cur.repeats = rep;
	}
	if (input.auto_apply != null)
		cur.auto_apply = (cur.mode == "automatic") ? !!input.auto_apply : false;

	common.ensure_lab_dirs();
	common.write_json_atomic(common.SETTINGS_FILE, cur);
	return { ok: true, settings: cur };
}

function load_scheduler_state() {
	let st = common.read_json_file(common.SCHEDULER_STATE_FILE);
	if (type(st) == "object")
		return st;
	return { last_run_ts: 0, last_run_iso: "", last_status: "never", last_reason: "" };
}

function save_scheduler_state(st) {
	common.ensure_lab_dirs();
	return common.write_json_atomic(common.SCHEDULER_STATE_FILE, st);
}

function is_valid_numeric_pid(value) {
	let s = common.trim_str(value);
	return match(s, /^[1-9][0-9]{0,19}$/) != null ? int(s) : 0;
}

function is_operation_owner_active(owner_path) {
	let info = fs.lstat(owner_path);
	if (!info || info.type != "file" || info.size <= 0 || info.size > 4096)
		return false;

	let owner = common.read_json_file(owner_path);
	if (type(owner) != "object")
		return false;

	let pid = is_valid_numeric_pid(owner.pid);
	if (pid <= 1 || !common.is_pid_alive(pid))
		return false;

	let expected_ticks = owner.ticks != null ? common.trim_str(owner.ticks)
		: (owner.starttime != null ? common.trim_str(owner.starttime) : "");
	if (expected_ticks != "") {
		let actual_ticks = common.get_pid_starttime(pid);
		return actual_ticks != null && actual_ticks == expected_ticks;
	}

	return common.is_routex_process_pid(pid);
}

function is_dir_lock_pid_active(pid_path) {
	let info = fs.lstat(pid_path);
	if (!info || info.type != "file" || info.size <= 0 || info.size > 128)
		return false;

	let raw = fs.readfile(pid_path);
	if (raw == null)
		return false;

	let first_line = split(raw, /\r?\n/)[0];
	let pid = is_valid_numeric_pid(first_line);
	if (pid <= 1 || !common.is_pid_alive(pid))
		return false;

	return common.is_routex_process_pid(pid);
}

// Check if another heavy RouteX operation is running (read-only; never kills or removes locks)
function is_routex_heavy_op_running() {
	let runtime_dir = getenv("ROUTEX_RUNTIME_STATE_DIR") || "/var/run/routex";
	let ui_state_dir = getenv("ROUTEX_UI_STATE_DIR") || (runtime_dir + "/ui-state");
	let ui_service_lock_dir = getenv("ROUTEX_UI_SERVICE_ACTION_LOCK_DIR") || (ui_state_dir + "/service-actions.lock");

	// 1. Check operation-owner.json (operation.lock itself is an empty flock file, never a PID file)
	if (is_operation_owner_active(runtime_dir + "/operation-owner.json"))
		return true;

	// 2. Check service-actions.lock/pid (both runtime root and ui-state locations)
	let pid_lock_paths = [
		runtime_dir + "/service-actions.lock/pid",
		ui_service_lock_dir + "/pid"
	];
	let seen = {};
	for (let p in pid_lock_paths) {
		if (seen[p])
			continue;
		seen[p] = true;
		if (is_dir_lock_pid_active(p))
			return true;
	}

	return false;
}

function should_run_now(settings, state) {
	if (!settings.scheduler_enabled)
		return { due: false, reason: "scheduler_disabled" };
	if (is_routex_heavy_op_running())
		return { due: false, reason: "routex_heavy_operation_active" };

	let guard = common.check_resource_guard(settings);
	if (!guard.ok)
		return { due: false, reason: guard.reason, message: guard.message };

	let now = time();
	let interval_sec = int(settings.interval_hours || 24) * 3600;
	let last_run = int(state.last_run_ts || 0);
	if (last_run > 0 && (now - last_run) < interval_sec)
		return { due: false, reason: "interval_not_elapsed" };

	// Respect configured start_hour window for daily+ schedules (unless overdue by > 24h)
	if (int(settings.interval_hours || 24) >= 24 && last_run > 0 && (now - last_run) < (interval_sec + 86400)) {
		let hr_res = common.capture_cmd("date +%H");
		let cur_hour = hr_res.code == 0 ? int(common.trim_str(hr_res.out)) : -1;
		let target_hour = int(settings.start_hour || 3);
		if (cur_hour >= 0 && cur_hour != target_hour)
			return { due: false, reason: "outside_start_hour_window" };
	}

	return { due: true, reason: "due" };
}

return {
	DEFAULT_SETTINGS,
	load_settings,
	save_settings,
	load_scheduler_state,
	save_scheduler_state,
	is_routex_heavy_op_running,
	should_run_now
};
