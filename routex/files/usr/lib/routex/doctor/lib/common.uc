#!/usr/bin/env ucode

let fs = require("fs");
let constants = require("core.constants");
let uci_core = require("core.uci");

const CONFIG_NAME = getenv("ROUTEX_CONFIG_NAME") || constants.ROUTEX_CONFIG_NAME || "routex";
const CONFIG_FILE = getenv("ROUTEX_CONFIG_FILE") || "/etc/config/" + CONFIG_NAME;
const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const RUNTIME_STATE_DIR = getenv("ROUTEX_RUNTIME_STATE_DIR") || "/var/run/routex";
const DOCTOR_LOCK_FILE = getenv("ROUTEX_DOCTOR_LOCK_FILE") || RUNTIME_STATE_DIR + "/doctor.lock";
const DOCTOR_BACKUP_DIR = getenv("ROUTEX_DOCTOR_BACKUP_DIR") || "/etc/routex/doctor-backups";
const DOCTOR_HISTORY_DIR = getenv("ROUTEX_DOCTOR_HISTORY_DIR") || "/etc/routex/doctor-history";
const DOCTOR_REPORT_FILE = getenv("ROUTEX_DOCTOR_REPORT_FILE") || "/tmp/routex-doctor-report.txt";
const SB_VARIANT_STATE_FILE = getenv("SB_VARIANT_STATE_FILE") || constants.SB_VARIANT_STATE_FILE || "/etc/routex/sing-box-variant";
const SB_VERSION_STATE_FILE = getenv("SB_VERSION_STATE_FILE") || constants.SB_VERSION_STATE_FILE || "/etc/routex/sing-box-version";

const DEFAULT_CMD_TIMEOUT = 10;

function as_string(value) {
	return value == null ? "" : "" + value;
}

function trim_str(value) {
	return replace(as_string(value), /^[ \t\r\n]+|[ \t\r\n]+$/g, "");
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

function normalize_status(status) {
	status = int(status);
	return status > 255 ? int(status / 256) : status;
}

function ensure_dir(path, mode) {
	path = as_string(path);
	if (path == "")
		return false;
	if (fs.stat(path) != null)
		return true;
	let parts = split(path, "/");
	let cur = "";
	for (let i = 0; i < length(parts); i++) {
		let p = parts[i];
		if (p == "")
			continue;
		cur += "/" + p;
		if (fs.stat(cur) == null)
			fs.mkdir(cur, mode || 493);
	}
	return fs.stat(path) != null;
}

function file_exists(path) {
	return fs.stat(as_string(path)) != null;
}

function file_readable(path) {
	let st = fs.stat(as_string(path));
	if (!st || st.type != "file")
		return false;
	let f = fs.open(as_string(path), "r");
	if (!f)
		return false;
	f.close();
	return true;
}

function file_executable(path) {
	let st = fs.stat(as_string(path));
	if (!st || st.type != "file" || st.mode == null)
		return false;
	return (int(st.mode) & 73) != 0;
}

function file_first_line(path) {
	let data = fs.readfile(as_string(path));
	if (data == null)
		return "";
	let nl = index(data, "\n");
	return trim_str(nl >= 0 ? substr(data, 0, nl) : data);
}

function read_json_file(path) {
	let data = fs.readfile(as_string(path));
	if (data == null)
		return null;
	try {
		return json(data);
	} catch (e) {
		return null;
	}
}

function write_json_file(path, value) {
	let dst = as_string(path);
	let text = sprintf("%J\n", value);
	let stamp = clock();
	let tmp = dst + ".tmp." + int(stamp[0]) + "." + int(stamp[1]);
	let written = fs.writefile(tmp, text);
	if (written == null || written != length(text)) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, dst)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

// Run a shell command with a bounded timeout (supports BusyBox timeout or fallback)
function run_cmd(command, timeout_sec) {
	let sec = int(timeout_sec || DEFAULT_CMD_TIMEOUT);
	if (sec < 1) sec = 1;
	if (sec > 60) sec = 60;

	// Use timeout if available; BusyBox timeout syntax: timeout -t N cmd OR timeout N cmd
	let wrapped = "if command -v timeout >/dev/null 2>&1; then " +
		"if timeout 1 true 2>/dev/null; then timeout " + sec + " sh -c " + shell_quote(command) + "; " +
		"else timeout -t " + sec + " sh -c " + shell_quote(command) + "; fi; " +
		"else sh -c " + shell_quote(command) + "; fi";

	let pipe = fs.popen(wrapped + " 2>&1", "r");
	if (!pipe)
		return { status: 1, output: "", timed_out: false };

	let data = pipe.read(65536);
	let status = normalize_status(pipe.close());
	let timed_out = (status == 124 || status == 143 || status == 137);
	return {
		status,
		output: data == null ? "" : as_string(data),
		timed_out
	};
}

function run_args(args, timeout_sec) {
	return run_cmd(command_from_args(args), timeout_sec);
}

function command_exists(name) {
	return system("command -v " + shell_quote(name) + " >/dev/null 2>&1") == 0;
}

function command_path(name) {
	let res = run_cmd("command -v " + shell_quote(name), 3);
	if (res.status != 0)
		return "";
	return trim_str(res.output);
}

function log_doctor(message, level) {
	level = as_string(level || "info");
	system("logger -t routex-doctor " + shell_quote("[" + level + "] " + as_string(message)) + " >/dev/null 2>&1");
}

function now_epoch() {
	return int(clock()[0]);
}

function format_iso_time(epoch) {
	let res = run_cmd("date -u -d @" + int(epoch || now_epoch()) + " '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || date -u '+%Y-%m-%d %H:%M:%S UTC'", 3);
	return trim_str(res.output) || ("" + int(epoch || now_epoch()));
}

// Doctor exclusive lock to prevent concurrent runs
function pid_alive(pid) {
	if (!match(as_string(pid), /^[1-9][0-9]*$/))
		return false;
	return fs.stat("/proc/" + pid) != null;
}

function self_pid() {
	let raw = fs.readfile("/proc/self/stat");
	if (raw) {
		let sp = index(raw, " ");
		if (sp > 0)
			return substr(raw, 0, sp);
	}
	return trim_str(run_cmd("echo $$", 2).output) || "0";
}

function lock_status() {
	let st = fs.stat(DOCTOR_LOCK_FILE);
	if (!st)
		return { locked: false };
	let doc = read_json_file(DOCTOR_LOCK_FILE);
	if (type(doc) != "object" || !pid_alive(doc.pid)) {
		return { locked: false, stale: true };
	}
	return {
		locked: true,
		pid: doc.pid,
		operation: as_string(doc.operation),
		started_at: int(doc.started_at || 0)
	};
}

function acquire_lock(operation) {
	ensure_dir(RUNTIME_STATE_DIR, 493);
	let current = lock_status();
	if (current.locked)
		return null;
	if (current.stale)
		fs.unlink(DOCTOR_LOCK_FILE);

	let pid = self_pid();
	let payload = {
		pid,
		operation: as_string(operation || "diagnose"),
		started_at: now_epoch()
	};
	let tmp = DOCTOR_LOCK_FILE + "." + pid + ".tmp";
	let f = fs.open(tmp, "wex", 384);
	if (!f)
		return null;
	let text = sprintf("%J\n", payload);
	let ok = f.write(text) == length(text);
	f.close();
	if (!ok) {
		fs.unlink(tmp);
		return null;
	}
	// Atomic link or rename; check if another process beat us
	let f_lock = fs.open(DOCTOR_LOCK_FILE, "wex", 384);
	if (!f_lock) {
		fs.unlink(tmp);
		return null;
	}
	ok = f_lock.write(text) == length(text);
	f_lock.close();
	fs.unlink(tmp);
	if (!ok) {
		fs.unlink(DOCTOR_LOCK_FILE);
		return null;
	}
	return { pid, path: DOCTOR_LOCK_FILE };
}

function release_lock(handle) {
	if (!handle || !handle.path)
		return;
	let doc = read_json_file(handle.path);
	if (type(doc) == "object" && as_string(doc.pid) == as_string(handle.pid))
		fs.unlink(handle.path);
}

// Active core detection (supports sing-box and tachyon-core dynamically)
function get_uci_settings() {
	let s = uci_core.get_all(CONFIG_NAME, "settings");
	return type(s) == "object" ? s : {};
}

function detect_active_core() {
	let settings = get_uci_settings();
	let configured_engine = trim_str(settings.core_engine || "");
	let marker = file_first_line(SB_VARIANT_STATE_FILE);
	let singbox_path = command_path("sing-box");
	let tachyon_path = command_path("tachyon-core");

	let expected_core = "sing-box";
	if (configured_engine == "tachyon-core")
		expected_core = "tachyon-core";
	else if (configured_engine == "" && (marker == "tachyon-core" || (tachyon_path != "" && singbox_path == "")))
		expected_core = "tachyon-core";
	else if (configured_engine == "sing-box")
		expected_core = "sing-box";

	let active_name = expected_core;
	let active_path = active_name == "tachyon-core" ? tachyon_path : singbox_path;

	// If expected is missing, check if alternate core is installed
	let alt_name = active_name == "tachyon-core" ? "sing-box" : "tachyon-core";
	let alt_path = active_name == "tachyon-core" ? singbox_path : tachyon_path;

	return {
		configured_engine,
		marker,
		expected_core,
		name: active_name,
		path: active_path,
		installed: active_path != "",
		executable: active_path != "" && file_executable(active_path),
		alt_name,
		alt_path,
		config_path: trim_str(settings.config_path || "/etc/sing-box/config.json") || "/etc/sing-box/config.json",
		cache_path: trim_str(settings.cache_path || "/tmp/sing-box/cache.db")
	};
}

// Issue builder helper (standardized schema per TZ section 4)
function make_issue(spec) {
	return {
		id: as_string(spec.id),
		code: as_string(spec.code),
		category: as_string(spec.category),
		title: as_string(spec.title),
		description: as_string(spec.description),
		severity: as_string(spec.severity || "warning"), // critical | error | warning
		cause: as_string(spec.cause || ""),
		proposed_fix: as_string(spec.proposed_fix || ""),
		safety_level: int(spec.safety_level || 4), // 1=safe auto, 2=auto+backup, 3=confirm, 4=manual
		fix_action: as_string(spec.fix_action || ""),
		fix_params: type(spec.fix_params) == "object" ? spec.fix_params : {},
		confirm_summary: as_string(spec.confirm_summary || ""),
		details: as_string(spec.details || ""),
		status: as_string(spec.status || (spec.severity == "warning" ? "warning" : "error")),
		recheck_result: spec.recheck_result || null
	};
}

// Secret redaction engine (POSIX ERE compatible for ucode)
function redact_secrets(text) {
	let s = as_string(text);
	if (s == "")
		return "";

	// Redact PEM private keys
	s = replace(s, /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[^-]*-----END [A-Z0-9 ]*PRIVATE KEY-----/g, "[REDACTED_PRIVATE_KEY]");

	// Redact proxy share links credentials (vless://, vmess://, trojan://, ss://, hysteria2://, tuic://)
	s = replace(s, /(vless|vmess|trojan|ss|ssr|hysteria|hysteria2|hy2|tuic|socks|socks5|http|https):\/\/([^@ \t\r\n'"<>]+)@/gi, "$1://[REDACTED]@");
	s = replace(s, /vmess:\/\/[A-Za-z0-9+\/=_-]{12,}/gi, "vmess://[REDACTED]");

	// Redact UUIDs (standard 8-4-4-4-12)
	s = replace(s, /[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/g, "[REDACTED_UUID]");

	// Redact Tailscale / bearer / API tokens
	s = replace(s, /tskey-[A-Za-z0-9_-]{8,}/g, "[REDACTED_TOKEN]");
	s = replace(s, /(Bearer|Basic)[ \t]+[A-Za-z0-9._~+\/-]{8,}=*/gi, "$1 [REDACTED_TOKEN]");

	// Redact JSON sensitive key-value pairs
	s = replace(s, /("(password|passwd|secret|token|uuid|private_key|public_key|short_id|auth_key|pre_shared_key|preshared_key|access_key|api_key|mtproto_secret|reality_private_key|server_uuid|tailscale_auth_key|subscription_url|url)"[ \t]*:[ \t]*")([^"]+)(")/gi, "$1[REDACTED]$4");

	// Redact UCI sensitive options
	s = replace(s, /(option[ \t]+(password|passwd|secret|token|uuid|private_key|reality_private_key|mtproto_secret|server_uuid|tailscale_auth_key|auth_key|api_key|url)[ \t]+['"])([^'"]+)(['"])/gi, "$1[REDACTED]$4");
	s = replace(s, /(list[ \t]+(selector_proxy_links|url)[ \t]+['"])([^'"]+)(['"])/gi, "$1[REDACTED]$4");

	// Redact URL query parameters with sensitive names
	s = replace(s, /([?&](token|key|secret|password|pass|auth|uuid|sub|id)=)([^& \t\r\n'"]+)/gi, "$1[REDACTED]");

	// Redact generic key=value secrets
	s = replace(s, /((password|passwd|secret|token|api_key|private_key|auth_key)[ \t]*[=:][ \t]*)([^ \t\r\n,'";\]]+)/gi, "$1[REDACTED]");

	return s;
}

return {
	CONFIG_NAME,
	CONFIG_FILE,
	LIB_DIR,
	RUNTIME_STATE_DIR,
	DOCTOR_LOCK_FILE,
	DOCTOR_BACKUP_DIR,
	DOCTOR_HISTORY_DIR,
	DOCTOR_REPORT_FILE,
	SB_VARIANT_STATE_FILE,
	SB_VERSION_STATE_FILE,
	constants,
	as_string,
	trim_str,
	shell_quote,
	command_from_args,
	normalize_status,
	ensure_dir,
	file_exists,
	file_readable,
	file_executable,
	file_first_line,
	read_json_file,
	write_json_file,
	run_cmd,
	run_args,
	command_exists,
	command_path,
	log_doctor,
	now_epoch,
	format_iso_time,
	pid_alive,
	self_pid,
	lock_status,
	acquire_lock,
	release_lock,
	get_uci_settings,
	detect_active_core,
	make_issue,
	redact_secrets
};
