#!/usr/bin/env ucode
// Unified structured error diagnostics for RouteX list updates.
// Produces safe, secret-free structured records for logread, CLI, JSON, and LuCI.

let fs = require("fs");
let list_gen = require("service.list_generation");

const DIAG_SCHEMA_VERSION = 1;
const DIAG_FILE = getenv("ROUTEX_LIST_DIAGNOSTICS_FILE") || "/etc/routex/list-diagnostics.json";
const MAX_HISTORY = 10;

const VALID_STAGES = {
	download: true,
	checksum: true,
	parse: true,
	validate: true,
	stage: true,
	lock_wait: true,
	nft_publish: true,
	service_reload: true,
	rollback: true,
	cleanup: true
};

const VALID_REASONS = {
	source_unavailable: true,
	download_timeout: true,
	checksum_mismatch: true,
	parse_failed: true,
	validation_failed: true,
	lock_timeout: true,
	nft_command_failed: true,
	nft_timeout: true,
	reload_failed: true,
	rollback_failed: true,
	cleanup_failed: true,
	state_corrupted: true,
	insufficient_space: true,
	insufficient_memory: true,
	oversize: true
};

const REASON_MESSAGES = {
	source_unavailable: "Remote list source is unavailable",
	download_timeout: "Timed out while downloading list source",
	checksum_mismatch: "Downloaded ruleset checksum mismatch",
	parse_failed: "Failed to parse list or ruleset",
	validation_failed: "List or ruleset validation failed",
	lock_timeout: "Timed out waiting for update/reload lock",
	nft_command_failed: "nftables command failed during publication",
	nft_timeout: "Timed out waiting for nftables command",
	reload_failed: "Service reload failed after list update",
	rollback_failed: "Failed to roll back to previous working state",
	cleanup_failed: "Failed to clean up temporary update artifacts",
	state_corrupted: "List update diagnostics state file was corrupted and recovered",
	insufficient_space: "Insufficient free disk space for staging update artifacts",
	insufficient_memory: "Insufficient available memory to process update artifacts",
	oversize: "Downloaded payload exceeds configured resource size limit"
};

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

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function sanitize_stderr(text) {
	let s = list_gen.sanitize_text(as_string(text));
	// Flatten newlines/tabs and collapse whitespace
	s = replace(s, /[\r\n\t]+/g, " ");
	s = replace(s, /[ ]+/g, " ");
	s = trim(s);
	// Strip potential UCI / JSON config dumps
	s = replace(s, /option[ ]+[a-z0-9_]+[ ]+'[^']*'/gi, "option [REDACTED]");
	if (length(s) > 240)
		s = substr(s, 0, 240) + "...";
	return s;
}

function normalize_stage(stage) {
	stage = as_string(stage);
	return VALID_STAGES[stage] ? stage : "stage";
}

function normalize_reason(reason) {
	reason = as_string(reason);
	return VALID_REASONS[reason] ? reason : "validation_failed";
}

function normalize_rollback(value) {
	value = as_string(value);
	if (value == "success" || value == "ok")
		return "success";
	if (value == "failed")
		return "failed";
	if (value == "not_needed" || value == "none")
		return "not_needed";
	return "not_needed";
}

function make_operation_id(component) {
	component = as_string(component || "lists");
	let stamp = clock();
	let seq = int(stamp[1] % 10000);
	return sprintf("%s-%d-%04d", component, int(stamp[0]), seq);
}

function empty_store(corrupted) {
	let store = {
		schema_version: DIAG_SCHEMA_VERSION,
		recovered_from_corrupt: !!corrupted,
		last_error: null,
		last_success: null,
		history: []
	};
	if (corrupted) {
		store.last_error = {
			schema_version: DIAG_SCHEMA_VERSION,
			operation_id: make_operation_id("lists"),
			component: "lists",
			section: "global",
			stage: "validate",
			attempt: 1,
			exit_code: 1,
			reason: "state_corrupted",
			rollback: "not_needed",
			generation_id: "",
			stderr_excerpt: "",
			timestamp: now_epoch(),
			message: REASON_MESSAGES.state_corrupted
		};
	}
	return store;
}

function read_store() {
	let st = fs.stat(DIAG_FILE);
	if (!st || st.type != "file")
		return empty_store(false);
	if (st.size == 0 || st.size > 524288)
		return empty_store(true);
	let raw = fs.readfile(DIAG_FILE);
	if (raw == null || raw == "")
		return empty_store(true);
	try {
		let parsed = json(raw);
		if (type(parsed) != "object" || int(parsed.schema_version) != DIAG_SCHEMA_VERSION)
			return empty_store(true);
		return {
			schema_version: DIAG_SCHEMA_VERSION,
			recovered_from_corrupt: false,
			last_error: type(parsed.last_error) == "object" ? parsed.last_error : null,
			last_success: type(parsed.last_success) == "object" ? parsed.last_success : null,
			history: type(parsed.history) == "array" ? parsed.history : []
		};
	}
	catch (e) {
		return empty_store(true);
	}
}

function write_store(store) {
	let dir = parent_dir(DIAG_FILE);
	if (!ensure_dir(dir))
		return false;
	let stamp = clock();
	let tmp = DIAG_FILE + ".tmp." + self_pid() + "." + as_string(stamp[1] % 1000000);
	let payload = sprintf("%J\n", {
		schema_version: DIAG_SCHEMA_VERSION,
		last_error: store.last_error,
		last_success: store.last_success,
		history: store.history
	});
	let ok = fs.writefile(tmp, payload);
	if (ok == null || ok === false) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, DIAG_FILE)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function format_kv(rec) {
	if (type(rec) != "object")
		return "";
	let line = sprintf(
		"operation_id=%s component=%s section=%s stage=%s attempt=%d exit_code=%d reason=%s rollback=%s generation_id=%s",
		as_string(rec.operation_id),
		as_string(rec.component),
		as_string(rec.section),
		as_string(rec.stage),
		int(rec.attempt || 1),
		int(rec.exit_code || 1),
		as_string(rec.reason),
		as_string(rec.rollback),
		as_string(rec.generation_id || "none")
	);
	if (as_string(rec.stderr_excerpt) != "")
		line += " stderr=\"" + replace(as_string(rec.stderr_excerpt), /"/g, "'") + "\"";
	return line;
}

function emit_logread(rec) {
	let msg = "[error] " + format_kv(rec);
	system("logger -t routex " + shell_quote(msg) + " >/dev/null 2>&1");
}

function build_human_message(rec) {
	let base = REASON_MESSAGES[rec.reason] || rec.reason;
	let rb = rec.rollback == "success"
		? "; previous working state preserved (rollback=success)"
		: (rec.rollback == "failed" ? "; rollback failed (rollback=failed)" : "");
	return sprintf("[%s/%s] %s (stage=%s, attempt=%d, exit_code=%d)%s",
		rec.component, rec.section, base, rec.stage, int(rec.attempt || 1), int(rec.exit_code || 1), rb);
}

function record_error(opts) {
	opts = type(opts) == "object" ? opts : {};
	let store = read_store();
	let stage = normalize_stage(opts.stage);
	let reason = normalize_reason(opts.reason);
	let rollback = normalize_rollback(opts.rollback);
	let component = list_gen.sanitize_text(as_string(opts.component || "lists"));
	let section = list_gen.sanitize_text(as_string(opts.section || "global"));
	let operation_id = list_gen.sanitize_text(as_string(opts.operation_id || ""));
	if (operation_id == "")
		operation_id = make_operation_id(component);
	let attempt = int(opts.attempt || 1);
	if (attempt < 1)
		attempt = 1;
	let exit_code = int(opts.exit_code != null ? opts.exit_code : 1);
	if (exit_code == 0)
		exit_code = 1;
	let generation_id = list_gen.sanitize_text(as_string(opts.generation_id || ""));
	let stderr_excerpt = sanitize_stderr(opts.stderr || opts.stderr_excerpt || "");

	let rec = {
		schema_version: DIAG_SCHEMA_VERSION,
		operation_id,
		component,
		section,
		stage,
		attempt,
		exit_code,
		reason,
		rollback,
		generation_id,
		stderr_excerpt,
		timestamp: now_epoch(),
		message: ""
	};
	rec.message = build_human_message(rec);

	store.last_error = rec;
	let hist = store.history || [];
	push(hist, rec);
	if (length(hist) > MAX_HISTORY)
		hist = slice(hist, length(hist) - MAX_HISTORY);
	store.history = hist;
	write_store(store);

	if (opts.emit_log !== false)
		emit_logread(rec);

	return rec;
}

function record_success(opts) {
	opts = type(opts) == "object" ? opts : {};
	let store = read_store();
	let component = list_gen.sanitize_text(as_string(opts.component || "lists"));
	let operation_id = list_gen.sanitize_text(as_string(opts.operation_id || make_operation_id(component)));
	let generation_id = list_gen.sanitize_text(as_string(opts.generation_id || ""));
	let attempt = int(opts.attempt || 1);
	if (attempt < 1)
		attempt = 1;

	store.last_error = null;
	store.last_success = {
		operation_id,
		component,
		generation_id,
		attempt,
		timestamp: now_epoch()
	};
	write_store(store);
	return store.last_success;
}

function ui_summary() {
	let store = read_store();
	let gen_report = list_gen.status_report();
	return {
		schema_version: DIAG_SCHEMA_VERSION,
		status: store.last_error != null ? "error" : "ok",
		recovered_from_corrupt: !!store.recovered_from_corrupt || !!gen_report.recovered_from_corrupt,
		desired_matches_applied: !!gen_report.desired_matches_applied,
		applied_generation_id: gen_report.applied ? gen_report.applied.generation_id : null,
		last_error: store.last_error,
		last_success: store.last_success
	};
}

function print_last_error(as_json) {
	let store = read_store();
	if (as_json) {
		print(sprintf("%J\n", {
			schema_version: DIAG_SCHEMA_VERSION,
			status: store.last_error != null ? "error" : "ok",
			recovered_from_corrupt: !!store.recovered_from_corrupt,
			last_error: store.last_error,
			last_success: store.last_success,
			history_count: length(store.history || [])
		}));
		return;
	}
	if (store.last_error == null) {
		print("status=ok\n");
		if (store.last_success != null)
			print(sprintf("last_success operation_id=%s generation_id=%s attempt=%d\n",
				as_string(store.last_success.operation_id),
				as_string(store.last_success.generation_id),
				int(store.last_success.attempt || 1)));
		return;
	}
	print(format_kv(store.last_error), "\n");
	print("message=", as_string(store.last_error.message), "\n");
}

// CLI entrypoint
if (length(ARGV) > 0) {
	let cmd = ARGV[0];
	if (cmd == "last-error") {
		print_last_error(ARGV[1] == "--json" || ARGV[1] == "json");
		exit(0);
	}
	else if (cmd == "record-error") {
		let opts = ARGV[1] ? json(ARGV[1]) : {};
		let rec = record_error(opts);
		print(format_kv(rec), "\n");
		// Non-zero exit when rollback itself failed
		exit(rec.rollback == "failed" ? 2 : 0);
	}
	else if (cmd == "record-success") {
		let opts = ARGV[1] ? json(ARGV[1]) : {};
		let rec = record_success(opts);
		print(sprintf("%J\n", rec));
		exit(0);
	}
	else if (cmd == "ui-summary") {
		print(sprintf("%J\n", ui_summary()));
		exit(0);
	}
}

return {
	DIAG_SCHEMA_VERSION,
	VALID_STAGES,
	VALID_REASONS,
	make_operation_id,
	sanitize_stderr,
	format_kv,
	read_store,
	record_error,
	record_success,
	ui_summary,
	print_last_error
};
