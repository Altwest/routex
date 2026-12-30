// Atomic staging, encoding/size check, parsing/normalization, and checksum computation.
// Uses existing subscription/parser.uc without duplicating parsing logic.
// Depends on: subscription.io, subscription.cache_store, subscription.subscription_result.

let fs = require("fs");
let subscription_io = require("subscription.io");
let cache_store = require("subscription.cache_store");
let sub_result = require("subscription.subscription_result");
let resource_mgr = require("service.resource_manager");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function unlink_path(path) {
	try {
		fs.unlink(as_string(path));
	} catch (e) {}
}

// Reject binary garbage / NUL bytes / invalid UTF-8 sequences before parsing.
function check_text_encoding(raw) {
	if (raw == null || raw == "")
		return { ok: false, reason: "empty_body" };
	if (index(raw, "\x00") >= 0)
		return { ok: false, reason: "invalid_encoding" };
	// Reject invalid UTF-8 high bytes when byte sequences are broken (check BOM/control garbage)
	let len = length(raw);
	let i = 0;
	while (i < len) {
		let b = ord(raw, i);
		if (b < 0x80) {
			i++;
			continue;
		}
		let need = 0;
		if ((b & 0xE0) == 0xC0 && b >= 0xC2) need = 1;
		else if ((b & 0xF0) == 0xE0) need = 2;
		else if ((b & 0xF8) == 0xF0 && b <= 0xF4) need = 3;
		else return { ok: false, reason: "invalid_encoding" };
		if (i + need >= len)
			return { ok: false, reason: "invalid_encoding" };
		for (let j = 1; j <= need; j++) {
			let c = ord(raw, i + j);
			if ((c & 0xC0) != 0x80)
				return { ok: false, reason: "invalid_encoding" };
		}
		i += need + 1;
	}
	return { ok: true };
}

// Validate normalized outbounds array and filter out invalid server entries.
function validate_normalized_outbounds(doc) {
	if (type(doc) != "object" || type(doc.outbounds) != "array")
		return { ok: false, reason: "parse_failed", usable: 0, skipped: 0, valid_outbounds: [] };

	let valid = [];
	let skipped = int(doc.skipped || 0);
	for (let ob in doc.outbounds) {
		if (type(ob) != "object") {
			skipped++;
			continue;
		}
		let t = lc(trim(as_string(ob.type || "")));
		let tag = trim(as_string(ob.tag || ""));
		if (t == "" || tag == "") {
			skipped++;
			continue;
		}
		if (t == "direct" || t == "block" || t == "dns" || t == "selector" || t == "urltest") {
			push(valid, ob);
			continue;
		}
		let server = trim(as_string(ob.server || ""));
		let port = int(ob.server_port || 0);
		if (server == "" || port <= 0 || port > 65535) {
			skipped++;
			continue;
		}
		push(valid, ob);
	}

	let usable = 0;
	for (let ob in valid) {
		let t = lc(as_string(ob.type || ""));
		if (t != "direct" && t != "block" && t != "dns" && t != "selector" && t != "urltest")
			usable++;
	}

	if (usable == 0)
		return { ok: false, reason: "no_valid_servers", usable: 0, skipped, valid_outbounds: [] };

	return { ok: true, reason: "", usable, skipped, valid_outbounds: valid };
}

// Stage a downloaded raw subscription file into an isolated staging path.
// Never modifies active or previous cache files.
function stage_source(opts) {
	opts = opts || {};
	let store_dir = as_string(opts.store_dir);
	let source_id = as_string(opts.source_id);
	let raw_path = as_string(opts.raw_path);
	let max_bytes = int(opts.max_bytes || resource_mgr.DEFAULT_LIMITS.subscription_max_bytes || subscription_io.SOURCE_LIMIT);

	if (!cache_store.safe_id(source_id))
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "invalid_source_id" });

	let st = fs.stat(raw_path);
	if (!st || st.size <= 0)
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "empty_body" });
	if (st.size > max_bytes)
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "oversize" });

	// Pre-staging resource guards: reject cleanly before allocating memory or writing stage files
	let space_chk = resource_mgr.check_free_space(store_dir, st.size * 2, opts);
	if (!space_chk.ok)
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "insufficient_space" });
	let mem_chk = resource_mgr.check_available_memory(st.size * 2, opts);
	if (!mem_chk.ok)
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "insufficient_memory" });

	let raw = subscription_io.read_file(raw_path, max_bytes);
	if (raw == null)
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "oversize" });

	let enc = check_text_encoding(raw);
	if (!enc.ok)
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: enc.reason });

	let doc = null;
	if (type(opts.parse_fn) == "function") {
		doc = opts.parse_fn(raw_path, raw);
	} else {
		try {
			doc = json(raw);
		} catch (e) {
			doc = null;
		}
	}

	if (type(doc) != "object")
		return sub_result.build_result({ ok: false, source_id, stage: "parse", reason: "parse_failed" });

	let check = validate_normalized_outbounds(doc);
	if (!check.ok)
		return sub_result.build_result({ ok: false, source_id, stage: "validate", reason: check.reason, skipped: check.skipped });

	let normalized = {
		...doc,
		outbounds: check.valid_outbounds,
		skipped: check.skipped
	};

	let sdir = cache_store.stage_dir(store_dir);
	cache_store.ensure_dir(sdir);
	let stamp = clock();
	let gen_id = sprintf("sub-%d-%d", stamp[0], stamp[1]);
	let staged_path = sdir + "/" + source_id + "." + gen_id + ".stage.json";
	let payload = sprintf("%J\n", normalized);

	if (!subscription_io.write_file(staged_path, payload)) {
		unlink_path(staged_path);
		return sub_result.build_result({ ok: false, source_id, stage: "stage", reason: "stage_write_failed" });
	}

	let checksum = cache_store.sha256_file(staged_path);
	let current_state = cache_store.load_state(store_dir, source_id);
	let active_file = cache_store.active_path(store_dir, source_id);
	let active_checksum = current_state.active_checksum != "" ? current_state.active_checksum : cache_store.sha256_file(active_file);

	if (checksum != "" && active_checksum != "" && checksum == active_checksum && cache_store.has_active(store_dir, source_id)) {
		unlink_path(staged_path);
		return {
			...sub_result.build_result({
				ok: true,
				source_id,
				stage: "unchanged",
				changed: false,
				unchanged: true,
				generation_id: current_state.active_generation || gen_id,
				usable: check.usable,
				skipped: check.skipped
			}),
			checksum,
			staged_path: "",
			outbounds: check.valid_outbounds
		};
	}

	return {
		...sub_result.build_result({
			ok: true,
			source_id,
			stage: "staged",
			changed: true,
			unchanged: false,
			generation_id: gen_id,
			usable: check.usable,
			skipped: check.skipped
		}),
		checksum,
		staged_path,
		outbounds: check.valid_outbounds
	};
}

return {
	check_text_encoding,
	validate_normalized_outbounds,
	stage_source
};
