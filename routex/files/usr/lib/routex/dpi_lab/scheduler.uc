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

function sanitize_settings(raw, base) {
	let cfg = {};
	let src_base = type(base) == "object" ? base : DEFAULT_SETTINGS;
	for (let k in DEFAULT_SETTINGS)
		cfg[k] = src_base[k] != null ? src_base[k] : DEFAULT_SETTINGS[k];

	if (type(raw) != "object")
		return cfg;

	if (raw.mode == "manual" || raw.mode == "automatic" || raw.mode == "observer")
		cfg.mode = raw.mode;
	if (type(raw.scheduler_enabled) == "bool")
		cfg.scheduler_enabled = raw.scheduler_enabled;
	else if (raw.scheduler_enabled === 0 || raw.scheduler_enabled === 1)
		cfg.scheduler_enabled = raw.scheduler_enabled === 1;

	if (type(raw.interval_hours) == "int" || (type(raw.interval_hours) == "string" && match(raw.interval_hours, /^[0-9]+$/))) {
		let h = int(raw.interval_hours);
		if (h >= 1 && h <= 168) cfg.interval_hours = h;
	}
	if (type(raw.start_hour) == "int" || (type(raw.start_hour) == "string" && match(raw.start_hour, /^[0-9]+$/))) {
		let sh = int(raw.start_hour);
		if (sh >= 0 && sh <= 23) cfg.start_hour = sh;
	}
	if (raw.test_mode == "quick" || raw.test_mode == "full" || raw.test_mode == "smart")
		cfg.test_mode = raw.test_mode;
	if (type(raw.components) == "array") {
		let comps = [];
		for (let c in raw.components) {
			if ((c == "zapret" || c == "zapret2") && index(comps, c) < 0)
				push(comps, c);
		}
		if (length(comps) > 0) cfg.components = comps;
	}
	if (type(raw.services) == "array") {
		let svcs = [];
		for (let s in raw.services) {
			if (type(s) == "string" && common.valid_id(s) && index(svcs, s) < 0)
				push(svcs, s);
		}
		if (length(svcs) > 0) cfg.services = svcs;
	}
	if (type(raw.max_cpu_pct) == "int" || (type(raw.max_cpu_pct) == "string" && match(raw.max_cpu_pct, /^[0-9]+$/))) {
		let cpu = int(raw.max_cpu_pct);
		if (cpu >= 30 && cpu <= 100) cfg.max_cpu_pct = cpu;
	}
	if (type(raw.min_free_ram_mb) == "int" || (type(raw.min_free_ram_mb) == "string" && match(raw.min_free_ram_mb, /^[0-9]+$/))) {
		let ram = int(raw.min_free_ram_mb);
		if (ram >= 8 && ram <= 256) cfg.min_free_ram_mb = ram;
	}
	if (type(raw.repeats) == "int" || (type(raw.repeats) == "string" && match(raw.repeats, /^[0-9]+$/))) {
		let rep = int(raw.repeats);
		if (rep >= 1 && rep <= 5) cfg.repeats = rep;
	}
	if (type(raw.auto_apply) == "bool")
		cfg.auto_apply = (cfg.mode == "automatic") ? raw.auto_apply : false;
	else if (raw.auto_apply === 0 || raw.auto_apply === 1)
		cfg.auto_apply = (cfg.mode == "automatic") ? (raw.auto_apply === 1) : false;
	else if (cfg.mode != "automatic")
		cfg.auto_apply = false;

	return cfg;
}

function load_settings() {
	let saved = common.read_json_file(common.SETTINGS_FILE);
	return sanitize_settings(saved, DEFAULT_SETTINGS);
}

function save_settings(input) {
	let cur = load_settings();
	if (type(input) != "object")
		return { ok: false, error: "invalid_settings" };

	let next = sanitize_settings(input, cur);

	common.ensure_lab_dirs();
	if (!common.write_json_atomic(common.SETTINGS_FILE, next))
		return { ok: false, error: "storage_write_failed" };
	return { ok: true, settings: next };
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
