#!/usr/bin/env ucode
// Unified atomic generation state model for RouteX list updates.
// Tracks desired, staged, validated, applied, and failed generations across
// reboots without ever exposing secrets or breaking startup on corrupt state.

let fs = require("fs");

const STATE_SCHEMA_VERSION = 1;
const PERSISTENT_STATE_FILE = getenv("ROUTEX_LIST_GENERATION_STATE_FILE") || "/etc/routex/list-generation-state.json";
const RUNTIME_STATE_FILE = getenv("ROUTEX_LIST_GENERATION_RUNTIME_FILE") || "/var/run/routex/list-generation-state.json";

function as_string(value) {
	return value == null ? "" : "" + value;
}

function now_epoch() {
	return int(clock()[0]);
}

function self_pid() {
	let pid = as_string(fs.readlink("/proc/self") || "");
	return match(pid, /^[0-9]+$/) ? pid : "0";
}

function parent_dir(path) {
	let idx = rindex(path, "/");
	return idx > 0 ? substr(path, 0, idx) : "";
}

function ensure_dir(dir) {
	if (dir == "" || fs.stat(dir) != null)
		return true;
	let parts = split(dir, "/");
	let cur = substr(dir, 0, 1) == "/" ? "" : ".";
	for (let p in parts) {
		if (p == "")
			continue;
		cur = cur + "/" + p;
		if (fs.stat(cur) == null)
			fs.mkdir(cur, 0755);
	}
	return fs.stat(dir) != null;
}

// Strip credentials, query strings, fragments, share links, and token patterns.
function sanitize_text(value) {
	let s = as_string(value);
	if (s == "")
		return "";
	// Redact proxy share links completely
	if (match(s, /^(vless|vmess|trojan|ss|ssr|hysteria2|hy2|tuic|wireguard|socks[45]?):\/\//i))
		return "[REDACTED_LINK]";
	// Redact URL userinfo, query params, fragments, and /sub/<token> paths
	s = replace(s, /(https?:\/\/)[^\/@ \t\r\n]+@/gi, "$1[REDACTED]@");
	s = replace(s, /(\/sub\/)[^\/ \t\r\n?#]+/gi, "$1[REDACTED]");
	s = replace(s, /\?[^ \t\r\n#]*/g, "?[REDACTED]");
	s = replace(s, /#[^ \t\r\n]*/g, "");
	// Redact key=value / Authorization / Bearer / PEM secret patterns
	s = replace(s, /(Bearer|Basic)[ \t]+[A-Za-z0-9._~+\/=-]+/gi, "$1 [REDACTED]");
	s = replace(s, /((token|secret|password|passwd|apikey|api_key|auth|uuid|private_key|hwid)[ \t]*[=:][ \t]*)[^ \t\r\n,;\"']+/gi, "$1[REDACTED]");
	s = replace(s, /-----BEGIN [^-]+-----.*-----END [^-]+-----/g, "[REDACTED_KEY]");
	return s;
}

function sanitize_list(items) {
	if (type(items) != "array")
		return [];
	let out = [], seen = {};
	for (let item in items) {
		let clean = sanitize_text(item);
		if (clean != "" && !seen[clean]) {
			seen[clean] = true;
			push(out, clean);
		}
	}
	sort(out);
	return out;
}

// Pure-ucode deterministic FNV-1a 64-bit-like hex digest (2x32-bit) so no external
// binary or temp file is needed to hash sanitized configuration descriptors.
function deterministic_hash(text) {
	text = as_string(text);
	let h1 = 0x811c9dc5;
	let h2 = 0x01000193;
	for (let i = 0; i < length(text); i++) {
		let c = ord(text, i);
		h1 = ((h1 ^ c) * 16777619) & 0xffffffff;
		h2 = ((h2 ^ (c + i)) * 2246822519) & 0xffffffff;
	}
	return sprintf("%08x%08x", h1, h2);
}

function empty_state(recovered) {
	return {
		schema_version: STATE_SCHEMA_VERSION,
		desired: null,
		staged: null,
		validated: null,
		applied: null,
		failed: null,
		recovered_from_corrupt: !!recovered
	};
}

function is_valid_generation(gen) {
	return type(gen) == "object" &&
		type(gen.generation_id) == "string" &&
		gen.generation_id != "" &&
		type(gen.stage) == "string";
}

function read_state_file(path) {
	let st = fs.stat(path);
	if (!st || st.type != "file")
		return { exists: false, data: null };
	if (st.size == 0 || st.size > 524288)
		return { exists: true, data: null };
	let raw = fs.readfile(path);
	if (raw == null || raw == "")
		return { exists: true, data: null };
	try {
		let parsed = json(raw);
		if (type(parsed) != "object" || int(parsed.schema_version) != STATE_SCHEMA_VERSION)
			return { exists: true, data: null };
		let out = empty_state(false);
		for (let key in [ "desired", "staged", "validated", "applied", "failed" ]) {
			if (parsed[key] != null) {
				if (!is_valid_generation(parsed[key]))
					return { exists: true, data: null };
				out[key] = parsed[key];
			}
		}
		return { exists: true, data: out };
	}
	catch (e) {
		return { exists: true, data: null };
	}
}

function read_state() {
	let res = read_state_file(PERSISTENT_STATE_FILE);
	if (res.data != null)
		return res.data;
	if (res.exists)
		return empty_state(true);
	let rt = read_state_file(RUNTIME_STATE_FILE);
	if (rt.data != null)
		return rt.data;
	return empty_state(rt.exists);
}

function write_atomic_json(path, obj) {
	let dir = parent_dir(path);
	if (!ensure_dir(dir))
		return false;
	let stamp = clock();
	let tmp = path + ".tmp." + self_pid() + "." + as_string(stamp[1] % 1000000);
	let payload = sprintf("%J\n", obj);
	let ok = fs.writefile(tmp, payload);
	if (ok == null || ok === false) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, path)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function persist_state(state) {
	let clean = {
		schema_version: STATE_SCHEMA_VERSION,
		desired: state.desired,
		staged: state.staged,
		validated: state.validated,
		applied: state.applied,
		failed: state.failed
	};
	let ok = write_atomic_json(PERSISTENT_STATE_FILE, clean);
	// Best-effort runtime mirror (non-fatal if /var/run/routex is unavailable)
	if (RUNTIME_STATE_FILE != "" && RUNTIME_STATE_FILE != PERSISTENT_STATE_FILE)
		write_atomic_json(RUNTIME_STATE_FILE, clean);
	return ok;
}

function make_generation_id() {
	let stamp = clock();
	return sprintf("gen-%d-%s-%06d", int(stamp[0]), self_pid(), int(stamp[1] % 1000000));
}

function build_config_hash(sections, sources, rulesets, extra) {
	let payload = sprintf("%J", {
		sections: sanitize_list(sections),
		sources: sanitize_list(sources),
		rulesets: sanitize_list(rulesets),
		extra: sanitize_text(extra || "")
	});
	return deterministic_hash(payload);
}

function begin_desired(meta) {
	meta = type(meta) == "object" ? meta : {};
	let state = read_state();
	let sections = sanitize_list(meta.sections || []);
	let sources = sanitize_list(meta.sources || []);
	let rulesets = sanitize_list(meta.rulesets || []);
	let config_hash = as_string(meta.config_hash || "") != ""
		? sanitize_text(meta.config_hash)
		: build_config_hash(sections, sources, rulesets, meta.extra || "");
	let prev_id = (state.applied != null && state.applied.generation_id)
		? as_string(state.applied.generation_id)
		: "";

	let gen = {
		generation_id: as_string(meta.generation_id || "") != ""
			? sanitize_text(meta.generation_id)
			: make_generation_id(),
		config_hash,
		sources,
		sections,
		rulesets,
		started_at: now_epoch(),
		finished_at: 0,
		stage: "desired",
		validation_result: "pending",
		nft_result: "pending",
		reload_result: "pending",
		error_reason: "",
		rollback_status: "none",
		previous_generation_id: prev_id
	};

	state.desired = gen;
	state.staged = null;
	state.validated = null;
	persist_state(state);
	return gen;
}

function mark_failed(gen, failed_stage, reason, rollback_status) {
	let state = read_state();
	if (type(gen) != "object")
		gen = state.validated || state.staged || state.desired;
	if (type(gen) != "object")
		return null;
	gen.stage = "failed";
	gen.finished_at = now_epoch();
	gen.error_reason = sanitize_text(as_string(failed_stage || "unknown") + ": " + as_string(reason || "error"));
	gen.rollback_status = as_string(rollback_status || "not_needed");
	state.failed = gen;
	state.staged = null;
	state.validated = null;
	// Never overwrite state.applied on failure: previous active generation stays active.
	persist_state(state);
	return gen;
}

function mark_staged(gen, ok, reason) {
	let state = read_state();
	if (type(gen) != "object")
		gen = state.desired;
	if (type(gen) != "object")
		return null;
	if (!ok)
		return mark_failed(gen, "staged", reason || "download_or_stage_failed", "not_needed");
	gen.stage = "staged";
	state.staged = gen;
	persist_state(state);
	return gen;
}

function mark_validated(gen, ok, reason) {
	let state = read_state();
	if (type(gen) != "object")
		gen = state.staged || state.desired;
	if (type(gen) != "object")
		return null;
	if (!ok) {
		gen.validation_result = "failed";
		return mark_failed(gen, "validated", reason || "validation_failed", "not_needed");
	}
	gen.validation_result = "ok";
	gen.stage = "validated";
	state.validated = gen;
	persist_state(state);
	return gen;
}

function mark_nft_published(gen, ok, reason, rollback_status) {
	let state = read_state();
	if (type(gen) != "object")
		gen = state.validated || state.staged || state.desired;
	if (type(gen) != "object")
		return null;
	if (!ok) {
		gen.nft_result = "failed";
		return mark_failed(gen, "nft_published", reason || "nft_publish_failed", rollback_status || "ok");
	}
	gen.nft_result = "ok";
	gen.stage = "nft_published";
	state.validated = gen;
	persist_state(state);
	return gen;
}

function mark_service_reloaded(gen, ok, reason, rollback_status) {
	let state = read_state();
	if (type(gen) != "object")
		gen = state.validated || state.staged || state.desired;
	if (type(gen) != "object")
		return null;
	if (!ok) {
		gen.reload_result = "failed";
		return mark_failed(gen, "service_reloaded", reason || "service_reload_failed", rollback_status || "ok");
	}
	gen.reload_result = "ok";
	gen.stage = "service_reloaded";
	state.validated = gen;
	persist_state(state);
	return gen;
}

function commit_applied(gen) {
	let state = read_state();
	if (type(gen) != "object")
		gen = state.validated;
	if (type(gen) != "object")
		return false;
	// Invariant: cannot become applied without passing validation, nft publish, and service check
	if (gen.validation_result != "ok" || gen.nft_result != "ok")
		return false;
	if (gen.reload_result == "pending")
		gen.reload_result = "skipped";
	if (gen.reload_result != "ok" && gen.reload_result != "skipped")
		return false;

	gen.stage = "applied";
	gen.finished_at = now_epoch();
	gen.error_reason = "";
	gen.rollback_status = "none";
	state.applied = gen;
	state.staged = null;
	state.validated = null;
	return persist_state(state);
}

function status_report() {
	let state = read_state();
	let desired_matches_applied = false;
	if (state.desired != null && state.applied != null) {
		desired_matches_applied = (state.desired.generation_id == state.applied.generation_id) ||
			(state.desired.config_hash != "" && state.desired.config_hash == state.applied.config_hash);
	}
	return {
		schema_version: STATE_SCHEMA_VERSION,
		persistent_state_file: PERSISTENT_STATE_FILE,
		recovered_from_corrupt: !!state.recovered_from_corrupt,
		desired_matches_applied,
		desired: state.desired,
		staged: state.staged,
		validated: state.validated,
		applied: state.applied,
		failed: state.failed
	};
}

function format_gen_line(label, gen) {
	if (gen == null)
		return sprintf("%-10s: none\n", label);
	let line = sprintf("%-10s: id=%s stage=%s hash=%s validation=%s nft=%s reload=%s",
		label,
		as_string(gen.generation_id),
		as_string(gen.stage),
		as_string(gen.config_hash),
		as_string(gen.validation_result),
		as_string(gen.nft_result),
		as_string(gen.reload_result)
	);
	if (as_string(gen.previous_generation_id) != "")
		line += " prev=" + as_string(gen.previous_generation_id);
	if (as_string(gen.error_reason) != "")
		line += " error=\"" + as_string(gen.error_reason) + "\" rollback=" + as_string(gen.rollback_status);
	return line + "\n";
}

function print_status(as_json) {
	let report = status_report();
	if (as_json) {
		print(sprintf("%J\n", report));
		return;
	}
	print("RouteX List Generation State\n");
	print("in_sync   : ", report.desired_matches_applied ? "yes" : "no", "\n");
	if (report.recovered_from_corrupt)
		print("warning   : recovered from corrupt state file\n");
	print(format_gen_line("desired", report.desired));
	print(format_gen_line("staged", report.staged));
	print(format_gen_line("validated", report.validated));
	print(format_gen_line("applied", report.applied));
	print(format_gen_line("failed", report.failed));
}

// CLI entrypoint when executed directly via ucode
if (length(ARGV) > 0) {
	let cmd = ARGV[0];
	if (cmd == "status") {
		print_status(ARGV[1] == "--json" || ARGV[1] == "json");
		exit(0);
	}
	else if (cmd == "status-json") {
		print_status(true);
		exit(0);
	}
	else if (cmd == "begin-desired") {
		let meta = ARGV[1] ? json(ARGV[1]) : {};
		let gen = begin_desired(meta);
		print(sprintf("%J\n", gen));
		exit(gen != null ? 0 : 1);
	}
	else if (cmd == "mark-staged") {
		let gen = mark_staged(null, ARGV[1] == "1" || ARGV[1] == "true", ARGV[2] || "");
		exit(gen != null ? 0 : 1);
	}
	else if (cmd == "mark-validated") {
		let gen = mark_validated(null, ARGV[1] == "1" || ARGV[1] == "true", ARGV[2] || "");
		exit(gen != null ? 0 : 1);
	}
	else if (cmd == "mark-nft-published") {
		let gen = mark_nft_published(null, ARGV[1] == "1" || ARGV[1] == "true", ARGV[2] || "", ARGV[3] || "");
		exit(gen != null ? 0 : 1);
	}
	else if (cmd == "mark-service-reloaded") {
		let gen = mark_service_reloaded(null, ARGV[1] == "1" || ARGV[1] == "true", ARGV[2] || "", ARGV[3] || "");
		exit(gen != null ? 0 : 1);
	}
	else if (cmd == "commit-applied") {
		exit(commit_applied(null) ? 0 : 1);
	}
	else if (cmd == "mark-failed") {
		let gen = mark_failed(null, ARGV[1] || "unknown", ARGV[2] || "failed", ARGV[3] || "ok");
		exit(gen != null ? 0 : 1);
	}
}

return {
	STATE_SCHEMA_VERSION,
	sanitize_text,
	sanitize_list,
	build_config_hash,
	read_state,
	status_report,
	begin_desired,
	mark_staged,
	mark_validated,
	mark_nft_published,
	mark_service_reloaded,
	commit_applied,
	mark_failed,
	print_status
};
