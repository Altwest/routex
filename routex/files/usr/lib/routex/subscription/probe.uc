#!/usr/bin/env ucode

let fs = require("fs");
let common = require("core.common");
let uci_core = require("core.uci");
let connections = require("config.connections");
let urltest_mod = require("singbox.urltest");

const CONFIG_NAME = getenv("ROUTEX_CONFIG_NAME") || "routex";
const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const TMP_SING_BOX_FOLDER = getenv("TMP_SING_BOX_FOLDER") || "/tmp/sing-box";
const TMP_SUBSCRIPTION_FOLDER = getenv("TMP_SUBSCRIPTION_FOLDER") || TMP_SING_BOX_FOLDER + "/subscriptions";
const ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR = getenv("ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR") || "/etc/routex/subscription-cache";
const ROUTEX_RUNTIME_STATE_DIR = getenv("ROUTEX_RUNTIME_STATE_DIR") || "/var/run/routex";
const PROBE_STATE_DIR = getenv("ROUTEX_SUBSCRIPTION_PROBE_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/subscription-probe";
const PROBE_WORK_PREFIX = "/tmp/routex-probe-";
const SB_VARIANT_STATE_FILE = getenv("SB_VARIANT_STATE_FILE") || "/etc/routex/sing-box-variant";
const DEFAULT_LATENCY_TEST_URL = getenv("DEFAULT_LATENCY_TEST_URL") || "https://www.gstatic.com/generate_204";

const DEFAULT_CONCURRENCY = 4;
const MAX_CONCURRENCY = 6;
const DEFAULT_NODE_TIMEOUT_MS = 5000;
const MIN_NODE_TIMEOUT_MS = 1000;
const MAX_NODE_TIMEOUT_MS = 15000;
const DEFAULT_JOB_TIMEOUT_S = 60;
const MIN_JOB_TIMEOUT_S = 3;
const MAX_JOB_TIMEOUT_S = 180;
const JOB_TTL_SECONDS = 3600;

function as_string(value) {
	return value == null ? "" : "" + value;
}

function object_or_empty(value) {
	return type(value) == "object" ? value : {};
}

function array_or_empty(value) {
	return type(value) == "array" ? value : [];
}

function option(section, key, fallback) {
	if (fallback == null) fallback = "";
	let value = object_or_empty(section)[key];
	if (value == null) return fallback;
	if (type(value) == "array") return join(" ", value);
	return as_string(value);
}

function now_seconds() {
	return int(clock()[0]);
}

function now_ms() {
	let c = clock(true);
	return c[0] * 1000 + int(c[1] / 1000000);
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

function safe_id(value) {
	value = as_string(value);
	return value != "" && length(value) <= 96 && match(value, /^[A-Za-z0-9_.-]+$/) != null && index(value, "..") < 0;
}

function valid_probe_url(value) {
	value = trim(as_string(value));
	if (value == "" || length(value) > 512)
		return false;
	if (match(value, /[\s\r\n]/) != null)
		return false;
	return match(value, /^https?:\/\/[A-Za-z0-9._:\[\]-]+(\/[^ \t\r\n]*)?$/) != null;
}

function valid_core_bin(value) {
	value = trim(as_string(value));
	return value == "/usr/bin/sing-box" || value == "/usr/bin/tachyon-core" ||
		value == "sing-box" || value == "tachyon-core";
}

function ensure_dir(path, mode) {
	if (fs.stat(path) != null)
		return true;
	let parts = split(path, "/");
	let cur = "";
	for (let part in parts) {
		if (part == "") continue;
		cur = cur + "/" + part;
		if (fs.stat(cur) == null)
			fs.mkdir(cur, mode != null ? mode : 0755);
	}
	return fs.stat(path) != null;
}

function read_json(path) {
	let data = fs.readfile(path);
	if (data == null)
		return null;
	try {
		return json(data);
	}
	catch (e) {
		return null;
	}
}

function write_json_atomic(path, value, mode) {
	let stamp = clock();
	let tmp = sprintf("%s.%d.%d.tmp", path, stamp[0], stamp[1]);
	let f = fs.open(tmp, "w", mode != null ? mode : 0644);
	if (!f)
		return false;
	let payload = sprintf("%J\n", value);
	let ok = f.write(payload) == length(payload);
	f.close();
	if (!ok || !fs.rename(tmp, path)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function write_stdout_json(value) {
	print(sprintf("%J\n", value));
}

function remove_tree(dir) {
	dir = as_string(dir);
	if (dir == "" || substr(dir, 0, length(PROBE_WORK_PREFIX)) != PROBE_WORK_PREFIX ||
		index(dir, "..") >= 0 || index(dir, "//") >= 0)
		return;
	let info = fs.lstat(dir);
	if (!info || info.type == "link")
		return;
	if (info.type == "directory") {
		for (let entry in fs.lsdir(dir) || []) {
			if (entry == "." || entry == "..") continue;
			let full = dir + "/" + entry;
			let einfo = fs.lstat(full);
			if (einfo && einfo.type == "directory")
				remove_tree(full);
			else
				fs.unlink(full);
		}
		fs.rmdir(dir);
	}
	else {
		fs.unlink(dir);
	}
}

function current_pid() {
	let raw = fs.readfile("/proc/self/stat");
	if (raw) {
		let m = match(raw, /^(\d+)/);
		if (m) return int(m[1]);
	}
	return int(fs.readlink("/proc/self") || 0);
}

function pid_state(pid) {
	pid = int(pid || 0);
	if (pid <= 1)
		return null;
	let raw = fs.readfile("/proc/" + pid + "/status");
	if (!raw)
		return null;
	for (let line in split(raw, /\r?\n/)) {
		let m = match(line, /^State:\s+([A-Za-z])/);
		if (m) return m[1];
	}
	return null;
}

function pid_alive(pid) {
	let st = pid_state(pid);
	return st != null && st != "Z" && st != "X";
}

function pid_starttime(pid) {
	pid = int(pid || 0);
	if (pid <= 1)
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

function read_pid_cmdline(pid) {
	pid = int(pid || 0);
	if (pid <= 1)
		return null;
	let raw = fs.readfile("/proc/" + pid + "/cmdline");
	if (raw == null || length(raw) == 0)
		return null;
	let parts = split(raw, "\x00");
	while (length(parts) > 0 && parts[length(parts) - 1] == "")
		pop(parts);
	return length(parts) > 0 ? parts : null;
}

function is_probe_process_pid(pid, job_id, expected_starttime) {
	if (!pid_alive(pid))
		return false;
	let exp_st = trim(as_string(expected_starttime || ""));
	if (exp_st != "" && match(exp_st, /^[0-9]+$/) != null) {
		let actual_st = pid_starttime(pid);
		if (actual_st == "" || actual_st != exp_st)
			return false;
	}
	let argv = read_pid_cmdline(pid);
	if (!argv)
		return false;
	let jid = as_string(job_id || "");
	let wdir = jid != "" ? (PROBE_WORK_PREFIX + jid) : PROBE_WORK_PREFIX;
	for (let arg in argv) {
		if (index(arg, wdir) >= 0)
			return true;
		if (jid != "" && arg == jid)
			return true;
	}
	return false;
}

function kill_pid(pid, sig) {
	pid = int(pid || 0);
	if (pid <= 1)
		return;
	let safe_sig = as_string(sig) == "KILL" ? "KILL" : "TERM";
	system("kill -" + safe_sig + " " + pid + " 2>/dev/null");
}

function kill_probe_pid_safe(pid, job_id, sig, expected_starttime) {
	if (!is_probe_process_pid(pid, job_id, expected_starttime))
		return false;
	kill_pid(pid, sig);
	return true;
}

function fnv1a_32_update(h, str) {
	str = as_string(str);
	for (let i = 0; i < length(str); i++) {
		h = ((h ^ ord(str, i)) * 16777619) & 0xffffffff;
	}
	return h;
}

function fnv1a_32(str, seed) {
	let h = seed != null ? seed : 2166136261;
	return sprintf("%08x", fnv1a_32_update(h, str));
}

function catalog_outbounds_snapshot_id(outbounds) {
	if (type(outbounds) != "array" || length(outbounds) == 0)
		return "empty";
	let h1 = 2166136261;
	let h2 = 2166136261 ^ 0x5bd1e995;
	let header = "" + length(outbounds);
	h1 = fnv1a_32_update(h1, header);
	h2 = fnv1a_32_update(h2, header);
	for (let i = 0; i < length(outbounds); i++) {
		let ob = outbounds[i];
		if (type(ob) != "object")
			continue;
		let line = "\n" + join("|", [
			"n" + i,
			as_string(ob.remark || ob.tag || ""),
			lc(as_string(ob.type || "")),
			as_string(ob.server || ""),
			as_string(ob.server_port || ""),
			as_string(ob.detour || "")
		]);
		h1 = fnv1a_32_update(h1, line);
		h2 = fnv1a_32_update(h2, line);
	}
	return sprintf("%08x%08x", h1, h2);
}

function random_hex(bytes) {
	let f = fs.open("/dev/urandom", "r");
	if (f) {
		let raw = f.read(bytes);
		f.close();
		if (raw != null && length(raw) > 0) {
			let out = "";
			for (let i = 0; i < length(raw); i++)
				out = out + sprintf("%02x", ord(raw, i));
			return out;
		}
	}
	let c = clock();
	return fnv1a_32(sprintf("%d-%d-%d", c[0], c[1], current_pid()), 2166136261);
}

function detect_core_binary() {
	let engine = lc(trim(as_string(uci_core.get(CONFIG_NAME + ".settings.proxy_engine") || "")));
	let marker = trim(as_string(fs.readfile(SB_VARIANT_STATE_FILE) || ""));
	let has_tachyon = fs.stat("/usr/bin/tachyon-core") != null;
	let has_singbox = fs.stat("/usr/bin/sing-box") != null;

	if (has_tachyon && (engine == "tachyon-core" || (engine == "" && (marker == "tachyon-core" || !has_singbox))))
		return { bin: "/usr/bin/tachyon-core", name: "tachyon-core" };
	if (has_singbox)
		return { bin: "/usr/bin/sing-box", name: "sing-box" };
	if (has_tachyon)
		return { bin: "/usr/bin/tachyon-core", name: "tachyon-core" };
	return { bin: "", name: "" };
}

function get_probe_url() {
	let value = trim(as_string(uci_core.get(CONFIG_NAME + ".settings.latency_test_url") || DEFAULT_LATENCY_TEST_URL));
	return valid_probe_url(value) ? value : DEFAULT_LATENCY_TEST_URL;
}

function read_catalog_cached_outbounds(sub_id, sub_section) {
	let source_section = "catalog-" + as_string(sub_id);
	let candidates = [
		TMP_SUBSCRIPTION_FOLDER + "/" + source_section + ".json",
		ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR + "/" + source_section + ".json"
	];
	let legacy_key = option(sub_section, "legacy_cache_key", "");
	if (legacy_key != "" && legacy_key != source_section && safe_id(legacy_key)) {
		push(candidates, TMP_SUBSCRIPTION_FOLDER + "/" + legacy_key + ".json");
		push(candidates, ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR + "/" + legacy_key + ".json");
	}
	for (let p in candidates) {
		let data = read_json(p);
		if (type(data) == "object" && type(data.outbounds) == "array")
			return data.outbounds;
	}
	return [];
}

function job_state_path(job_id) {
	return PROBE_STATE_DIR + "/" + as_string(job_id) + ".json";
}

function job_work_dir(job_id) {
	return PROBE_WORK_PREFIX + as_string(job_id);
}

function curl_error_info(rc) {
	rc = int(rc || 1);
	if (rc == 6) return { code: "dns_error", msg: "Could not resolve host" };
	if (rc == 7) return { code: "connect_failed", msg: "Failed to connect to proxy" };
	if (rc == 28) return { code: "timeout", msg: "Connection timed out" };
	if (rc == 35) return { code: "tls_error", msg: "TLS handshake failed" };
	if (rc == 52) return { code: "empty_reply", msg: "Empty reply from server" };
	if (rc == 56) return { code: "recv_error", msg: "Connection reset or receive error" };
	if (rc == 97) return { code: "proxy_error", msg: "Proxy connection failed" };
	return { code: "proxy_error", msg: "Proxy probe failed (code " + rc + ")" };
}

function sanitize_error_text(text, port, password) {
	text = trim(as_string(text || ""));
	if (text == "")
		return "";
	if (password != null && password != "")
		text = replace(text, password, "***");
	if (port != null && port > 0)
		text = replace(text, "127.0.0.1:" + port, "local-probe");
	text = replace(text, /[\r\n\t]+/g, " ");
	text = replace(text, /  +/g, " ");
	if (length(text) > 160)
		text = substr(text, 0, 157) + "...";
	return text;
}

function cleanup_stale_jobs() {
	ensure_dir(PROBE_STATE_DIR, 0755);
	let now = now_seconds();
	let active = null;

	for (let entry in fs.lsdir(PROBE_STATE_DIR) || []) {
		if (substr(entry, -5) != ".json")
			continue;
		let path = PROBE_STATE_DIR + "/" + entry;
		let st = read_json(path);
		if (type(st) != "object") {
			fs.unlink(path);
			continue;
		}
		let jid = as_string(st.job_id || substr(entry, 0, length(entry) - 5));
		if (!safe_id(jid)) {
			fs.unlink(path);
			continue;
		}
		if (st.running === true) {
			let wpid = int(st.worker_pid || 0);
			let started = int(st.started_at || 0);
			if (wpid > 1 && is_probe_process_pid(wpid, jid, st.worker_starttime)) {
				active = st;
				continue;
			}
			// Grace period of 2 seconds for newly spawned worker
			if (wpid <= 1 && started > 0 && now - started < 3) {
				active = st;
				continue;
			}
			st.running = false;
			st.status = st.cancelled ? "cancelled" : "error";
			if (!st.error) st.error = "Worker process exited unexpectedly";
			st.finished_at = now;
			write_json_atomic(path, st, 0644);
			remove_tree(job_work_dir(jid));
		}
		else {
			let finished = int(st.finished_at || st.updated_at || st.started_at || 0);
			if (finished > 0 && now - finished > JOB_TTL_SECONDS) {
				fs.unlink(path);
				remove_tree(job_work_dir(jid));
			}
		}
	}

	// Clean any orphaned /tmp/routex-probe-* dirs without an active running job
	let active_id = active ? as_string(active.job_id || "") : "";
	for (let entry in fs.lsdir("/tmp") || []) {
		if (substr(entry, 0, 13) != "routex-probe-")
			continue;
		let jid = substr(entry, 13);
		if (jid != "" && jid != active_id) {
			let st = read_json(job_state_path(jid));
			if (type(st) != "object" || st.running !== true)
				remove_tree("/tmp/" + entry);
		}
	}

	return active;
}

function clean_outbound_for_probe(outbound, new_tag) {
	let copy = {};
	for (let key, value in outbound) {
		if (key != "tag" && key != "remark" && key != "share_link" &&
			key != "__routex_hidden" && key != "__routex_allow_group" && value != null)
			copy[key] = common.strip_null_fields(value);
	}
	if (lc(as_string(copy.type || "")) == "vless" && ("encryption" in copy)) {
		let enc = lc(trim(as_string(copy.encryption)));
		if (enc == "" || enc == "none")
			delete copy.encryption;
	}
	if ("routing_mark" in copy) {
		let parsed_mark = common.parse_routing_mark(copy.routing_mark);
		if (parsed_mark != null)
			copy.routing_mark = parsed_mark;
		else
			delete copy.routing_mark;
	}
	if (as_string(copy.type || "") == "hysteria2" &&
		type(copy.tls) == "object" &&
		copy.tls.utls != null) {
		let tls = {};
		for (let key, value in copy.tls) {
			if (key != "utls")
				tls[key] = value;
		}
		copy.tls = tls;
	}
	copy.tag = new_tag;
	return copy;
}

function pick_free_port() {
	let base = 29100 + (int("0x" + random_hex(2)) % 800);
	for (let offset = 0; offset < 100; offset++) {
		let port = base + offset;
		let cmd = "sh -c 'if command -v ss >/dev/null 2>&1; then ss -ltn | grep -q \":" + port + " \"; else netstat -ltn 2>/dev/null | grep -q \":" + port + " \"; fi'";
		if (normalize_status(system(cmd)) != 0)
			return port;
	}
	return base;
}

function build_probe_config(all_outbounds, target_indices, port, password) {
	let by_tag = {};
	for (let i = 0; i < length(all_outbounds); i++) {
		let ob = all_outbounds[i];
		if (type(ob) == "object") {
			let t = as_string(ob.tag || "");
			if (t != "" && by_tag[t] == null)
				by_tag[t] = i;
		}
	}

	let needed_map = {};
	let needed_order = [];
	let valid_targets = [];
	let pre_errors = {};

	function resolve_deps(idx, visiting) {
		if (visiting[idx])
			return { ok: false, code: "detour_cycle", msg: "Detour dependency cycle" };
		if (needed_map[idx])
			return { ok: true };
		let ob = all_outbounds[idx];
		if (type(ob) != "object")
			return { ok: false, code: "invalid_node", msg: "Invalid outbound entry" };

		visiting[idx] = true;
		let detour = as_string(ob.detour || "");
		if (detour != "" && detour != "direct" && detour != "block") {
			let dep_idx = by_tag[detour];
			if (dep_idx == null) {
				delete visiting[idx];
				return { ok: false, code: "missing_detour", msg: "Missing detour dependency: " + detour };
			}
			let dep_res = resolve_deps(dep_idx, visiting);
			if (!dep_res.ok) {
				delete visiting[idx];
				return dep_res;
			}
		}
		if (type(ob.outbounds) == "array") {
			for (let member_tag in ob.outbounds) {
				member_tag = as_string(member_tag);
				if (member_tag == "" || member_tag == "direct" || member_tag == "block")
					continue;
				let m_idx = by_tag[member_tag];
				if (m_idx != null) {
					let m_res = resolve_deps(m_idx, visiting);
					if (!m_res.ok) {
						delete visiting[idx];
						return m_res;
					}
				}
			}
		}
		delete visiting[idx];
		needed_map[idx] = true;
		push(needed_order, idx);
		return { ok: true };
	}

	for (let idx in target_indices) {
		let res = resolve_deps(idx, {});
		if (res.ok) {
			push(valid_targets, idx);
		}
		else {
			pre_errors["n" + idx] = res;
		}
	}

	let orig_to_probe_tag = {};
	for (let idx in needed_order) {
		let ob = all_outbounds[idx];
		let orig = as_string(ob.tag || "");
		let ptag = "probe-n" + idx;
		if (orig != "" && orig_to_probe_tag[orig] == null)
			orig_to_probe_tag[orig] = ptag;
	}

	let outbounds_cfg = [
		{ type: "direct", tag: "direct" },
		{ type: "block", tag: "block" }
	];

	for (let idx in needed_order) {
		let ob = clean_outbound_for_probe(all_outbounds[idx], "probe-n" + idx);
		let detour = as_string(ob.detour || "");
		if (detour != "" && detour != "direct" && detour != "block") {
			if (orig_to_probe_tag[detour])
				ob.detour = orig_to_probe_tag[detour];
			else
				delete ob.detour;
		}
		if (type(ob.outbounds) == "array") {
			let rewritten = [];
			for (let m in ob.outbounds) {
				m = as_string(m);
				if (orig_to_probe_tag[m])
					push(rewritten, orig_to_probe_tag[m]);
				else if (m == "direct" || m == "block")
					push(rewritten, m);
			}
			ob.outbounds = rewritten;
			if (as_string(ob.type || "") == "urltest") {
				delete ob.default;
			}
			else if (ob.default != null) {
				let def = as_string(ob.default);
				if (orig_to_probe_tag[def])
					ob.default = orig_to_probe_tag[def];
				else if (length(rewritten) > 0)
					ob.default = rewritten[0];
				else
					delete ob.default;
			}
		}
		push(outbounds_cfg, ob);
	}

	let users = [];
	let rules = [];
	for (let idx in valid_targets) {
		let uname = "n" + idx;
		push(users, { username: uname, password: password });
		push(rules, { auth_user: [ uname ], outbound: "probe-n" + idx });
	}

	let cfg = {
		log: { level: "error" },
		inbounds: [
			{
				type: "socks",
				tag: "probe-in",
				listen: "127.0.0.1",
				listen_port: port,
				users: users
			}
		],
		outbounds: outbounds_cfg,
		route: {
			final: "direct",
			rules: rules
		}
	};

	return {
		config: cfg,
		valid_targets,
		pre_errors
	};
}

function check_core_config(core_bin, cfg_path) {
	let pipe = fs.popen(command_from_args([ core_bin, "check", "-c", cfg_path ]) + " 2>&1", "r");
	if (!pipe)
		return { ok: false, output: "Unable to execute core check" };
	let out = as_string(pipe.read("all") || "");
	let rc = normalize_status(pipe.close());
	return { ok: rc == 0, output: out };
}

function wait_port_ready(port, core_pid, timeout_ms) {
	port = int(port || 0);
	if (port < 1024 || port > 65535)
		return false;
	let deadline = now_ms() + timeout_ms;
	while (now_ms() < deadline) {
		if (!pid_alive(core_pid))
			return false;
		let cmd = "sh -c 'if command -v ss >/dev/null 2>&1; then ss -ltn | grep -q \"127.0.0.1:" + port + " \"; else netstat -ltn 2>/dev/null | grep -q \"127.0.0.1:" + port + " \"; fi'";
		if (normalize_status(system(cmd)) == 0)
			return true;
		sleep(100);
	}
	return false;
}

function kill_all_job_procs(work_dir, active_slots, job_id) {
	let jid = as_string(job_id || "");
	if (jid == "" && substr(as_string(work_dir), 0, length(PROBE_WORK_PREFIX)) == PROBE_WORK_PREFIX)
		jid = substr(as_string(work_dir), length(PROBE_WORK_PREFIX));
	let pids = [];
	if (type(active_slots) == "array") {
		for (let slot in active_slots) {
			if (slot && slot.pid > 1)
				push(pids, slot.pid);
			if (slot && slot.pid_file) {
				let cpid = int(trim(as_string(fs.readfile(slot.pid_file) || "0")));
				if (cpid > 1) push(pids, cpid);
			}
		}
	}
	for (let entry in fs.lsdir(work_dir) || []) {
		if (substr(entry, -4) == ".pid") {
			let p = int(trim(as_string(fs.readfile(work_dir + "/" + entry) || "0")));
			if (p > 1) push(pids, p);
		}
	}

	let verified = [];
	for (let p in pids) {
		if (kill_probe_pid_safe(p, jid, "TERM", ""))
			push(verified, p);
	}

	if (length(verified) > 0) {
		sleep(150);
		for (let p in verified)
			kill_probe_pid_safe(p, jid, "KILL", "");
	}
}

function start_probe_job(req_arg) {
	let req = null;
	try { req = json(as_string(req_arg || "{}")); } catch (e) { req = null; }
	if (type(req) != "object") {
		write_stdout_json({ success: false, error: "invalid_request" });
		return;
	}

	let sub_id = trim(as_string(req.sub_id || ""));
	if (!safe_id(sub_id)) {
		write_stdout_json({ success: false, error: "invalid_sub_id" });
		return;
	}

	let sub = connections.catalog_subscription(sub_id);
	if (type(sub) != "object") {
		write_stdout_json({ success: false, error: "not_found" });
		return;
	}

	let active = cleanup_stale_jobs();
	if (active != null) {
		write_stdout_json({
			success: false,
			error: "probe_busy",
			active_job_id: as_string(active.job_id || ""),
			active_sub_id: as_string(active.sub_id || "")
		});
		return;
	}

	let core = detect_core_binary();
	if (core.bin == "") {
		write_stdout_json({ success: false, error: "core_unavailable" });
		return;
	}

	let outbounds = read_catalog_cached_outbounds(sub_id, sub);
	if (length(outbounds) == 0) {
		write_stdout_json({ success: false, error: "empty_cache" });
		return;
	}

	let snapshot_id = catalog_outbounds_snapshot_id(outbounds);
	let expected_snap = trim(as_string(req.snapshot_id || ""));
	if (expected_snap != "" && expected_snap != snapshot_id) {
		write_stdout_json({
			success: false,
			error: "snapshot_mismatch",
			snapshot_id
		});
		return;
	}

	let prefix = trim(as_string(connections.subscription_node_prefix({}, sub)));
	let selection_mod = require("singbox.selection");
	let names_map = {};
	let all_meta = {};
	for (let i = 0; i < length(outbounds); i++) {
		let ob = outbounds[i];
		if (type(ob) != "object") continue;
		let key = "n" + i;
		let raw_name = as_string(ob.remark || ob.tag || ("server-" + (i + 1)));
		let disp_name = selection_mod.catalog_format_display_name(raw_name, prefix);
		names_map[key] = disp_name;
		all_meta[key] = {
			idx: i,
			key,
			tag: as_string(ob.tag || raw_name),
			display_name: disp_name,
			protocol: lc(as_string(ob.type || "")),
			country: ""
		};
	}
	let countries = urltest_mod.countries_from_flag_names(names_map);
	for (let k, m in all_meta)
		m.country = as_string(countries[k] || "");

	let req_keys = array_or_empty(req.node_keys);
	let target_indices = [];
	let seen_idx = {};
	if (length(req_keys) > 0) {
		for (let k in req_keys) {
			k = as_string(k);
			let m = all_meta[k];
			if (m != null && !seen_idx[m.idx]) {
				seen_idx[m.idx] = true;
				push(target_indices, m.idx);
			}
		}
	}
	else {
		for (let i = 0; i < length(outbounds); i++) {
			if (all_meta["n" + i] != null)
				push(target_indices, i);
		}
	}

	if (length(target_indices) == 0) {
		write_stdout_json({ success: false, error: "no_nodes_selected" });
		return;
	}

	let concurrency = int(req.concurrency || DEFAULT_CONCURRENCY);
	if (concurrency < 1) concurrency = 1;
	if (concurrency > MAX_CONCURRENCY) concurrency = MAX_CONCURRENCY;

	let node_timeout_ms = int(req.node_timeout_ms || DEFAULT_NODE_TIMEOUT_MS);
	if (node_timeout_ms < MIN_NODE_TIMEOUT_MS) node_timeout_ms = MIN_NODE_TIMEOUT_MS;
	if (node_timeout_ms > MAX_NODE_TIMEOUT_MS) node_timeout_ms = MAX_NODE_TIMEOUT_MS;

	let job_timeout_s = int(req.job_timeout_s || DEFAULT_JOB_TIMEOUT_S);
	if (job_timeout_s < MIN_JOB_TIMEOUT_S) job_timeout_s = MIN_JOB_TIMEOUT_S;
	if (job_timeout_s > MAX_JOB_TIMEOUT_S) job_timeout_s = MAX_JOB_TIMEOUT_S;

	let job_id = "probe-" + now_seconds() + "-" + random_hex(4);
	let work_dir = job_work_dir(job_id);
	if (fs.lstat(work_dir) != null || !fs.mkdir(work_dir, 0700)) {
		write_stdout_json({ success: false, error: "workdir_failed" });
		return;
	}

	let results = {};
	let order = [];
	for (let idx in target_indices) {
		let k = "n" + idx;
		let m = all_meta[k];
		push(order, k);
		results[k] = {
			key: k,
			tag: m.tag,
			display_name: m.display_name,
			protocol: m.protocol,
			country: m.country,
			status: "pending",
			delay_ms: null,
			error_code: "",
			error: ""
		};
	}

	let now = now_seconds();
	let initial_state = {
		success: true,
		job_id,
		sub_id,
		snapshot_id,
		core: core.name,
		running: true,
		cancelled: false,
		timed_out: false,
		status: "running",
		total: length(target_indices),
		done: 0,
		ok_count: 0,
		error_count: 0,
		started_at: now,
		updated_at: now,
		finished_at: null,
		worker_pid: null,
		error: "",
		order,
		results
	};

	let snapshot_payload = {
		job_id,
		sub_id,
		snapshot_id,
		core_bin: core.bin,
		core_name: core.name,
		probe_url: get_probe_url(),
		concurrency,
		node_timeout_ms,
		job_timeout_s,
		target_indices,
		outbounds
	};

	if (!write_json_atomic(work_dir + "/snapshot.json", snapshot_payload, 0600)) {
		remove_tree(work_dir);
		write_stdout_json({ success: false, error: "snapshot_write_failed" });
		return;
	}

	ensure_dir(PROBE_STATE_DIR, 0755);
	if (!write_json_atomic(job_state_path(job_id), initial_state, 0644)) {
		remove_tree(work_dir);
		write_stdout_json({ success: false, error: "state_write_failed" });
		return;
	}

	let worker_cmd = command_from_args([ "ucode", "-L", LIB_DIR, LIB_DIR + "/subscription/probe.uc", "worker", job_id ]);
	let launch = "sh -c " + shell_quote(worker_cmd + " </dev/null >/dev/null 2>&1 & echo $!");
	let pipe = fs.popen(launch, "r");
	let wpid = 0;
	if (pipe) {
		wpid = int(trim(as_string(pipe.read("all") || "0")));
		pipe.close();
	}
	if (wpid <= 1) {
		initial_state.running = false;
		initial_state.status = "error";
		initial_state.error = "Failed to spawn probe worker";
		initial_state.finished_at = now_seconds();
		write_json_atomic(job_state_path(job_id), initial_state, 0644);
		remove_tree(work_dir);
		write_stdout_json({ success: false, error: "spawn_failed" });
		return;
	}

	// Only write worker_pid if worker has not already finished/updated
	let cur = read_json(job_state_path(job_id));
	if (type(cur) == "object" && cur.running === true && cur.worker_pid == null) {
		cur.worker_pid = wpid;
		write_json_atomic(job_state_path(job_id), cur, 0644);
	}

	write_stdout_json({
		success: true,
		job_id,
		sub_id,
		snapshot_id,
		core: core.name,
		total: length(target_indices),
		status: "running"
	});
}

function run_probe_worker(job_id) {
	if (!safe_id(job_id))
		return;
	let work_dir = job_work_dir(job_id);
	let state_path = job_state_path(job_id);
	let snap = read_json(work_dir + "/snapshot.json");
	let state = read_json(state_path);
	if (type(snap) != "object" || type(state) != "object") {
		remove_tree(work_dir);
		return;
	}

	state.worker_pid = current_pid();
	state.worker_starttime = pid_starttime(state.worker_pid);
	write_json_atomic(state_path, state, 0644);

	if (!valid_core_bin(snap.core_bin)) {
		state.running = false;
		state.status = "error";
		state.error = "Invalid core binary";
		state.finished_at = now_seconds();
		write_json_atomic(state_path, state, 0644);
		remove_tree(work_dir);
		return;
	}
	let probe_url = valid_probe_url(snap.probe_url) ? trim(as_string(snap.probe_url)) : DEFAULT_LATENCY_TEST_URL;

	let active_slots = [];
	let password = random_hex(12);
	let port = pick_free_port();
	let deadline_ms = now_ms() + int(snap.job_timeout_s || DEFAULT_JOB_TIMEOUT_S) * 1000;
	let node_timeout_s = sprintf("%.3f", int(snap.node_timeout_ms || DEFAULT_NODE_TIMEOUT_MS) / 1000.0);
	let concurrency = int(snap.concurrency || DEFAULT_CONCURRENCY);

	function is_cancelled() {
		return fs.stat(work_dir + "/cancel") != null;
	}

	function recount_and_save() {
		let done = 0;
		let ok_c = 0;
		let err_c = 0;
		for (let k in state.order) {
			let r = state.results[k];
			if (!r) continue;
			if (r.status != "pending" && r.status != "running") {
				done++;
				if (r.status == "ok") ok_c++;
				else err_c++;
			}
		}
		state.done = done;
		state.ok_count = ok_c;
		state.error_count = err_c;
		state.updated_at = now_seconds();
		write_json_atomic(state_path, state, 0644);
	}

	try {
		let built = build_probe_config(snap.outbounds, snap.target_indices, port, password);
		for (let k, err in built.pre_errors) {
			if (state.results[k]) {
				state.results[k].status = "error";
				state.results[k].error_code = err.code;
				state.results[k].error = err.msg;
			}
		}

		let valid_targets = built.valid_targets;
		if (length(valid_targets) == 0) {
			state.running = false;
			state.status = "done";
			state.finished_at = now_seconds();
			recount_and_save();
			remove_tree(work_dir);
			return;
		}

		let cfg_path = work_dir + "/config.json";
		write_json_atomic(cfg_path, built.config, 0600);

		let chk = check_core_config(snap.core_bin, cfg_path);
		if (!chk.ok && length(valid_targets) > 1) {
			// Isolate bad node configs so valid nodes can still be probed
			let filtered = [];
			for (let idx in valid_targets) {
				let single = build_probe_config(snap.outbounds, [ idx ], port, password);
				let tmp_cfg = work_dir + "/check-" + idx + ".json";
				write_json_atomic(tmp_cfg, single.config, 0600);
				let sc = check_core_config(snap.core_bin, tmp_cfg);
				fs.unlink(tmp_cfg);
				if (sc.ok) {
					push(filtered, idx);
				}
				else {
					let k = "n" + idx;
					if (state.results[k]) {
						state.results[k].status = "error";
						state.results[k].error_code = "invalid_node_config";
						state.results[k].error = "Invalid node configuration";
					}
				}
			}
			valid_targets = filtered;
			if (length(valid_targets) == 0) {
				state.running = false;
				state.status = "done";
				state.finished_at = now_seconds();
				recount_and_save();
				remove_tree(work_dir);
				return;
			}
			built = build_probe_config(snap.outbounds, valid_targets, port, password);
			write_json_atomic(cfg_path, built.config, 0600);
			chk = check_core_config(snap.core_bin, cfg_path);
		}

		if (!chk.ok) {
			let msg = "Core configuration check failed";
			for (let idx in valid_targets) {
				let k = "n" + idx;
				if (state.results[k]) {
					state.results[k].status = "error";
					state.results[k].error_code = "core_check_failed";
					state.results[k].error = msg;
				}
			}
			state.running = false;
			state.status = "error";
			state.error = msg;
			state.finished_at = now_seconds();
			recount_and_save();
			remove_tree(work_dir);
			return;
		}

		if (is_cancelled()) {
			for (let idx in valid_targets) {
				let k = "n" + idx;
				if (state.results[k] && state.results[k].status == "pending") {
					state.results[k].status = "cancelled";
					state.results[k].error_code = "cancelled";
					state.results[k].error = "Cancelled";
				}
			}
			state.running = false;
			state.cancelled = true;
			state.status = "cancelled";
			state.finished_at = now_seconds();
			recount_and_save();
			remove_tree(work_dir);
			return;
		}

		// Launch temporary core instance
		let core_cmd = command_from_args([ snap.core_bin, "run", "-c", cfg_path ]);
		let core_launch = "sh -c " + shell_quote(core_cmd + " </dev/null >" + shell_quote(work_dir + "/core.log") + " 2>&1 & echo $!");
		let cpipe = fs.popen(core_launch, "r");
		let core_pid = 0;
		if (cpipe) {
			core_pid = int(trim(as_string(cpipe.read("all") || "0")));
			cpipe.close();
		}
		if (core_pid > 1)
			fs.writefile(work_dir + "/core.pid", "" + core_pid + "\n");

		if (core_pid <= 1 || !wait_port_ready(port, core_pid, 3500)) {
			let msg = "Temporary proxy core failed to start";
			kill_all_job_procs(work_dir, []);
			for (let idx in valid_targets) {
				let k = "n" + idx;
				if (state.results[k]) {
					state.results[k].status = "error";
					state.results[k].error_code = "core_start_failed";
					state.results[k].error = msg;
				}
			}
			state.running = false;
			state.status = "error";
			state.error = msg;
			state.finished_at = now_seconds();
			recount_and_save();
			remove_tree(work_dir);
			return;
		}

		// Run bounded concurrent curl probes
		let queue = [];
		for (let idx in valid_targets)
			push(queue, idx);
		let qpos = 0;
		let cancelled_flag = false;
		let timed_out_flag = false;

		while (qpos < length(queue) || length(active_slots) > 0) {
			if (is_cancelled()) {
				cancelled_flag = true;
				break;
			}
			if (now_ms() >= deadline_ms) {
				timed_out_flag = true;
				break;
			}
			if (!pid_alive(core_pid)) {
				for (let slot in active_slots)
					if (slot.pid > 1) kill_pid(slot.pid, "KILL");
				active_slots = [];
				for (let k in state.order) {
					let r = state.results[k];
					if (r && (r.status == "pending" || r.status == "running")) {
						r.status = "error";
						r.error_code = "core_crashed";
						r.error = "Temporary proxy core exited";
					}
				}
				break;
			}

			// Spawn new curl probes up to concurrency limit
			let state_dirty = false;
			while (length(active_slots) < concurrency && qpos < length(queue)) {
				let idx = queue[qpos++];
				let k = "n" + idx;
				let out_file = work_dir + "/r-" + k + ".out";
				let err_file = work_dir + "/r-" + k + ".err";
				let rc_file = work_dir + "/r-" + k + ".rc";
				let pid_file = work_dir + "/curl-" + k + ".pid";
				let proxy_arg = k + ":" + password + "@127.0.0.1:" + port;
				let inner = command_from_args([
					"curl", "-sS",
					"-m", node_timeout_s,
					"--connect-timeout", node_timeout_s,
					"--socks5-hostname", proxy_arg,
					"-o", "/dev/null",
					"-w", "%{http_code}\t%{time_total}",
					"--",
					probe_url
				]) + " >" + shell_quote(out_file) + " 2>" + shell_quote(err_file) + " & CPID=$!; echo $CPID >" + shell_quote(pid_file) + "; wait $CPID; echo $? >" + shell_quote(rc_file);

				let sp = fs.popen("sh -c " + shell_quote("(" + inner + ") </dev/null >/dev/null 2>&1 & echo $!"), "r");
				let spid = 0;
				if (sp) {
					spid = int(trim(as_string(sp.read("all") || "0")));
					sp.close();
				}
				if (state.results[k])
					state.results[k].status = "running";
				state_dirty = true;
				push(active_slots, {
					idx,
					key: k,
					pid: spid,
					pid_file,
					out_file,
					err_file,
					rc_file,
					started_ms: now_ms()
				});
			}

			// Poll active slots
			let still_active = [];
			for (let slot in active_slots) {
				let rc_raw = fs.readfile(slot.rc_file);
				let finished = rc_raw != null && trim(rc_raw) != "";
				if (!finished && (slot.pid <= 1 || !pid_alive(slot.pid))) {
					// Give brief grace for rc file flush
					sleep(20);
					rc_raw = fs.readfile(slot.rc_file);
					finished = true;
				}
				if (!finished) {
					push(still_active, slot);
					continue;
				}

				let rc = rc_raw != null && trim(rc_raw) != "" ? int(trim(rc_raw)) : 1;
				let out_raw = trim(as_string(fs.readfile(slot.out_file) || ""));
				let parts = split(out_raw, "\t");
				let http_code = length(parts) >= 1 ? int(parts[0] || 0) : 0;
				let time_sec = length(parts) >= 2 ? (parts[1] * 1.0) : 0.0;
				let delay_ms = int(time_sec * 1000.0 + 0.5);
				if (delay_ms < 1) delay_ms = 1;

				let r = state.results[slot.key];
				if (r) {
					if (rc == 0 && http_code >= 200 && http_code < 400) {
						r.status = "ok";
						r.delay_ms = delay_ms;
						r.error_code = "";
						r.error = "";
					}
					else if (rc == 28) {
						r.status = "timeout";
						r.delay_ms = null;
						r.error_code = "timeout";
						r.error = "Connection timed out";
					}
					else if (http_code >= 400) {
						r.status = "error";
						r.delay_ms = delay_ms;
						r.error_code = "http_" + http_code;
						r.error = "HTTP " + http_code;
					}
					else {
						let err_info = curl_error_info(rc);
						r.status = "error";
						r.delay_ms = null;
						r.error_code = err_info.code;
						r.error = err_info.msg;
					}
				}
				fs.unlink(slot.out_file);
				fs.unlink(slot.err_file);
				fs.unlink(slot.rc_file);
				fs.unlink(slot.pid_file);
				state_dirty = true;
			}
			active_slots = still_active;

			if (state_dirty)
				recount_and_save();

			if (length(active_slots) > 0 || qpos < length(queue))
				sleep(100);
		}

		kill_all_job_procs(work_dir, active_slots);

		if (cancelled_flag) {
			for (let k in state.order) {
				let r = state.results[k];
				if (r && (r.status == "pending" || r.status == "running")) {
					r.status = "cancelled";
					r.error_code = "cancelled";
					r.error = "Cancelled";
				}
			}
			state.cancelled = true;
			state.status = "cancelled";
		}
		else if (timed_out_flag) {
			for (let k in state.order) {
				let r = state.results[k];
				if (r && (r.status == "pending" || r.status == "running")) {
					r.status = "timeout";
					r.error_code = "job_timeout";
					r.error = "Job timed out";
				}
			}
			state.timed_out = true;
			state.status = "timeout";
		}
		else {
			state.status = "done";
		}

		state.running = false;
		state.finished_at = now_seconds();
		recount_and_save();
	}
	catch (e) {
		kill_all_job_procs(work_dir, active_slots);
		state.running = false;
		state.status = "error";
		state.error = "Internal probe error";
		state.finished_at = now_seconds();
		write_json_atomic(state_path, state, 0644);
	}

	remove_tree(work_dir);
}

function find_job_by_target(target) {
	target = trim(as_string(target || ""));
	ensure_dir(PROBE_STATE_DIR, 0755);

	if (target != "" && safe_id(target)) {
		let direct = read_json(job_state_path(target));
		if (type(direct) == "object")
			return direct;
	}

	// Search latest job matching sub_id (or overall latest if target == "")
	let best = null;
	for (let entry in fs.lsdir(PROBE_STATE_DIR) || []) {
		if (substr(entry, -5) != ".json") continue;
		let st = read_json(PROBE_STATE_DIR + "/" + entry);
		if (type(st) != "object") continue;
		if (target != "" && as_string(st.sub_id || "") != target)
			continue;
		if (best == null ||
			(st.running === true && best.running !== true) ||
			int(st.started_at || 0) > int(best.started_at || 0))
			best = st;
	}
	return best;
}

function get_probe_status(target) {
	cleanup_stale_jobs();
	let st = find_job_by_target(target);
	if (type(st) != "object") {
		write_stdout_json({ success: true, found: false, running: false, status: "idle" });
		return;
	}
	// Never expose internal worker_pid or secrets to readers
	let out = {
		success: true,
		found: true,
		job_id: as_string(st.job_id || ""),
		sub_id: as_string(st.sub_id || ""),
		snapshot_id: as_string(st.snapshot_id || ""),
		core: as_string(st.core || ""),
		running: st.running === true,
		cancelled: st.cancelled === true,
		timed_out: st.timed_out === true,
		status: as_string(st.status || ""),
		total: int(st.total || 0),
		done: int(st.done || 0),
		ok_count: int(st.ok_count || 0),
		error_count: int(st.error_count || 0),
		started_at: st.started_at,
		updated_at: st.updated_at,
		finished_at: st.finished_at,
		error: as_string(st.error || ""),
		order: array_or_empty(st.order),
		results: object_or_empty(st.results)
	};
	write_stdout_json(out);
}

function cancel_probe_job(target) {
	cleanup_stale_jobs();
	let st = find_job_by_target(target);
	if (type(st) != "object") {
		write_stdout_json({ success: true, found: false, cancelled: false });
		return;
	}
	let jid = as_string(st.job_id || "");
	if (!safe_id(jid)) {
		write_stdout_json({ success: false, error: "invalid_job_id" });
		return;
	}
	let work_dir = job_work_dir(jid);
	let winfo = fs.lstat(work_dir);
	if (winfo && winfo.type == "directory") {
		fs.writefile(work_dir + "/cancel", "1\n");
		let cpid = int(trim(as_string(fs.readfile(work_dir + "/core.pid") || "0")));
		if (cpid > 1)
			kill_probe_pid_safe(cpid, jid, "TERM", "");
	}

	// Wait briefly for worker to clean up gracefully
	for (let i = 0; i < 15; i++) {
		let cur = read_json(job_state_path(jid));
		if (type(cur) != "object" || cur.running !== true) {
			remove_tree(work_dir);
			write_stdout_json({ success: true, found: true, job_id: jid, cancelled: true, status: cur ? cur.status : "cancelled" });
			return;
		}
		sleep(100);
	}

	// Force-terminate only verified probe worker / children (never kill reused PIDs)
	let wpid = int(st.worker_pid || 0);
	if (wpid > 1 && kill_probe_pid_safe(wpid, jid, "TERM", st.worker_starttime)) {
		sleep(150);
		kill_probe_pid_safe(wpid, jid, "KILL", st.worker_starttime);
	}
	kill_all_job_procs(work_dir, [], jid);
	remove_tree(work_dir);

	let cur = read_json(job_state_path(jid));
	if (type(cur) == "object" && cur.running === true) {
		for (let k in array_or_empty(cur.order)) {
			let r = cur.results && cur.results[k];
			if (r && (r.status == "pending" || r.status == "running")) {
				r.status = "cancelled";
				r.error_code = "cancelled";
				r.error = "Cancelled";
			}
		}
		cur.running = false;
		cur.cancelled = true;
		cur.status = "cancelled";
		cur.finished_at = now_seconds();
		cur.updated_at = cur.finished_at;
		write_json_atomic(job_state_path(jid), cur, 0644);
	}

	write_stdout_json({ success: true, found: true, job_id: jid, cancelled: true, status: "cancelled" });
}

let mode = ARGV[0] || "";
if (mode == "start") {
	start_probe_job(ARGV[1] || "{}");
}
else if (mode == "worker") {
	run_probe_worker(ARGV[1] || "");
}
else if (mode == "status") {
	get_probe_status(ARGV[1] || "");
}
else if (mode == "cancel") {
	cancel_probe_job(ARGV[1] || "");
}
else {
	warn("Usage: subscription/probe.uc <start|worker|status|cancel> [arg]\n");
	exit(1);
}
