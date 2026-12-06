#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Common Utilities, Paths, Resource Monitor & Secret Scrubbing

let fs = require("fs");

const RUN_DIR = getenv("ROUTEX_DPI_LAB_RUN_DIR") || "/var/run/routex/dpi-lab";
const DATA_DIR = getenv("ROUTEX_DPI_LAB_DATA_DIR") || "/etc/routex/dpi-lab";
const SANDBOX_ROOT = RUN_DIR + "/sandbox";
const JOBS_DIR = RUN_DIR + "/jobs";
const LOG_DIR = RUN_DIR + "/logs";
const BACKUP_DIR = DATA_DIR + "/backups";

const SETTINGS_FILE = DATA_DIR + "/settings.json";
const SERVICES_FILE = DATA_DIR + "/services.json";
const CATALOG_FILE = DATA_DIR + "/catalog.json";
const BEST_STRATEGIES_FILE = DATA_DIR + "/best_strategies.json";
const HISTORY_FILE = DATA_DIR + "/history.json";
const SCHEDULER_STATE_FILE = DATA_DIR + "/scheduler_state.json";
const CLEANUP_LOCK_FILE = RUN_DIR + "/cleanup_dirty.flag";

const NFT_SANDBOX_TABLE = "RouteXLabSandbox";
const SANDBOX_QUEUE_ZAPRET = 4900;
const SANDBOX_QUEUE_ZAPRET2 = 4950;
const SANDBOX_FWMARK_ZAPRET = "0x40000000";
const SANDBOX_FWMARK_ZAPRET2 = "0x40000000";

function as_string(v) {
	return v == null ? "" : "" + v;
}

function trim_str(s) {
	return replace(replace(as_string(s), /^\s+/, ""), /\s+$/, "");
}

function shell_quote(v) {
	return "'" + replace(as_string(v), /'/g, "'\\''") + "'";
}

function now_ms() {
	let t = clock(true);
	if (type(t) == "array" && length(t) >= 2)
		return int(t[0] * 1000 + t[1] / 1000000);
	return time() * 1000;
}

function capture_cmd(cmd) {
	let proc = fs.popen(cmd + " 2>&1", "r");
	if (!proc)
		return { code: -1, out: "" };
	let out = proc.read("all") || "";
	let rc = proc.close();
	let code = rc == null ? -1 : (rc > 255 ? (rc >> 8) : rc);
	return { code, out };
}

function now_iso() {
	let r = capture_cmd("date -u '+%Y-%m-%d %H:%M:%S UTC'");
	return r.code == 0 && length(trim_str(r.out)) > 0 ? trim_str(r.out) : ("" + time());
}

function ensure_dir(path) {
	if (!path || path == "/") return false;
	if (fs.stat(path) != null) return true;
	let parts = split(path, "/");
	let cur = "";
	for (let p in parts) {
		if (p == "") continue;
		cur += "/" + p;
		if (fs.stat(cur) == null)
			fs.mkdir(cur);
	}
	return fs.stat(path) != null;
}

function ensure_lab_dirs() {
	ensure_dir(RUN_DIR);
	ensure_dir(SANDBOX_ROOT);
	ensure_dir(JOBS_DIR);
	ensure_dir(LOG_DIR);
	ensure_dir(DATA_DIR);
	ensure_dir(BACKUP_DIR);
}

function read_json_file(path) {
	let raw = fs.readfile(path);
	if (raw == null || length(raw) == 0)
		return null;
	try {
		return json(raw);
	} catch (e) {
		return null;
	}
}

function current_pid() {
	let raw = fs.readfile("/proc/self/stat");
	if (raw) {
		let m = match(raw, /^(\d+)/);
		if (m) return int(m[1]);
	}
	let c = clock();
	return int(c[1] || time());
}

function write_json_atomic(path, data) {
	let dir = replace(as_string(path), /\/[^\/]+$/, "");
	if (dir != "" && dir != path)
		ensure_dir(dir);
	let tmp = path + ".tmp." + current_pid();
	let encoded = sprintf("%.2J\n", data);
	if (fs.writefile(tmp, encoded) == null)
		return false;
	if (!fs.rename(tmp, path)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function cmd_exists(name) {
	let r = capture_cmd("command -v " + shell_quote(name));
	return r.code == 0 && length(trim_str(r.out)) > 0;
}

function is_pid_alive(pid) {
	let p = int(pid || 0);
	if (p <= 1) return false;
	return fs.stat("/proc/" + p) != null;
}

function valid_id(id) {
	return type(id) == "string" && match(id, /^[A-Za-z0-9._-]{2,64}$/) != null;
}

// Scrub potential secrets (tokens, passwords, keys) before persisting logs/history
function scrub_secrets(text) {
	let s = as_string(text);
	s = replace(s, /(password|passwd|token|secret|api[_-]?key|auth[_-]?key|bearer)\s*[:=]\s*[^\s,'";]+/gi, "$1=[REDACTED]");
	s = replace(s, /(vless|vmess|trojan|ss|ssr|hy2|tuic):\/\/[^\s,'"]+/gi, "$1://[REDACTED]");
	return s;
}

function scrub_object(obj) {
	if (type(obj) == "string")
		return scrub_secrets(obj);
	if (type(obj) == "array") {
		let out = [];
		for (let item in obj)
			push(out, scrub_object(item));
		return out;
	}
	if (type(obj) == "object") {
		let out = {};
		for (let k in obj) {
			if (match(lc(k), /(password|passwd|token|secret|private_key|auth_key|api_key)/))
				out[k] = "[REDACTED]";
			else
				out[k] = scrub_object(obj[k]);
		}
		return out;
	}
	return obj;
}

// Resource monitor: CPU load & RAM availability
function get_system_resources() {
	let cpu_load_1m = 0.0;
	let cpu_cores = 1;
	let mem_total_kb = 0;
	let mem_avail_kb = 0;

	let load_raw = fs.readfile("/proc/loadavg");
	if (load_raw) {
		let parts = split(trim_str(load_raw), /\s+/);
		if (length(parts) >= 1)
			cpu_load_1m = +parts[0] || 0.0;
	}

	let cpuinfo = fs.readfile("/proc/cpuinfo");
	if (cpuinfo) {
		let cores = 0;
		for (let line in split(cpuinfo, /\r?\n/)) {
			if (match(line, /^processor\s*:/))
				cores++;
		}
		if (cores > 0) cpu_cores = cores;
	}

	let meminfo = fs.readfile("/proc/meminfo");
	if (meminfo) {
		for (let line in split(meminfo, /\r?\n/)) {
			let m1 = match(line, /^MemTotal:\s+(\d+)\s+kB/);
			if (m1) mem_total_kb = int(m1[1]);
			let m2 = match(line, /^MemAvailable:\s+(\d+)\s+kB/);
			if (m2) mem_avail_kb = int(m2[1]);
			let m3 = match(line, /^MemFree:\s+(\d+)\s+kB/);
			if (m3 && mem_avail_kb == 0) mem_avail_kb = int(m3[1]);
		}
	}

	let cpu_pct = cpu_cores > 0 ? int((cpu_load_1m / cpu_cores) * 100) : 0;
	if (cpu_pct > 100) cpu_pct = 100;
	let mem_free_mb = int(mem_avail_kb / 1024);
	let mem_total_mb = int(mem_total_kb / 1024);
	let mem_used_pct = mem_total_kb > 0 ? int(((mem_total_kb - mem_avail_kb) * 100) / mem_total_kb) : 0;

	return {
		cpu_load_1m,
		cpu_cores,
		cpu_pct,
		mem_total_mb,
		mem_free_mb,
		mem_used_pct
	};
}

function check_resource_guard(settings) {
	let cfg = settings || {};
	let max_cpu = int(cfg.max_cpu_pct || 85);
	let min_ram_mb = int(cfg.min_free_ram_mb || 24);
	let res = get_system_resources();

	if (res.mem_total_mb > 0 && res.mem_free_mb < min_ram_mb) {
		return {
			ok: false,
			reason: "low_memory",
			message: sprintf("Insufficient free RAM (%d MB < %d MB limit)", res.mem_free_mb, min_ram_mb),
			resources: res
		};
	}
	if (res.cpu_pct > max_cpu) {
		return {
			ok: false,
			reason: "high_cpu",
			message: sprintf("CPU load too high (%d%% > %d%% limit)", res.cpu_pct, max_cpu),
			resources: res
		};
	}
	return { ok: true, resources: res };
}

function append_lab_log(session_id, message) {
	ensure_lab_dirs();
	let fname = valid_id(session_id) ? (LOG_DIR + "/" + session_id + ".log") : (LOG_DIR + "/lab.log");
	let st = fs.stat(fname);
	if (st && st.size > 262144)
		fs.unlink(fname);
	let line = "[" + now_iso() + "] " + scrub_secrets(message) + "\n";
	let f = fs.open(fname, "a");
	if (f) {
		f.write(line);
		f.close();
	}
}

return {
	RUN_DIR,
	DATA_DIR,
	SANDBOX_ROOT,
	JOBS_DIR,
	LOG_DIR,
	BACKUP_DIR,
	SETTINGS_FILE,
	SERVICES_FILE,
	CATALOG_FILE,
	BEST_STRATEGIES_FILE,
	HISTORY_FILE,
	SCHEDULER_STATE_FILE,
	CLEANUP_LOCK_FILE,
	NFT_SANDBOX_TABLE,
	SANDBOX_QUEUE_ZAPRET,
	SANDBOX_QUEUE_ZAPRET2,
	SANDBOX_FWMARK_ZAPRET,
	SANDBOX_FWMARK_ZAPRET2,
	as_string,
	trim_str,
	shell_quote,
	now_ms,
	now_iso,
	current_pid,
	ensure_dir,
	ensure_lab_dirs,
	read_json_file,
	write_json_atomic,
	capture_cmd,
	cmd_exists,
	is_pid_alive,
	valid_id,
	scrub_secrets,
	scrub_object,
	get_system_resources,
	check_resource_guard,
	append_lab_log
};
