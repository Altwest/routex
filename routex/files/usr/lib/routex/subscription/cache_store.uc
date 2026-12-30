// Atomic generation-aware subscription cache store (active + previous rollback + state).
// Depends on: subscription.io, subscription.bundle.

let fs = require("fs");
let subscription_io = require("subscription.io");
let resource_mgr = require("service.resource_manager");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function safe_id(source_id) {
	source_id = as_string(source_id);
	return source_id != "" && match(source_id, /^[A-Za-z0-9._-]+$/) != null &&
		index(source_id, "..") < 0;
}

function ensure_dir(path) {
	if (fs.stat(path) != null)
		return true;
	system("mkdir -p " + shell_quote(path) + " >/dev/null 2>&1");
	return fs.stat(path) != null;
}

function sha256_file(path) {
	path = as_string(path);
	if (path == "" || fs.stat(path) == null)
		return "";
	let pipe = fs.popen("sha256sum " + shell_quote(path) + " 2>/dev/null", "r");
	if (!pipe)
		return "";
	let out = pipe.read("all");
	let st = pipe.close();
	if (st != 0 || out == null)
		return "";
	let digest = trim(split(as_string(out), /[ \t]+/)[0] || "");
	return match(digest, /^[0-9a-f]{64}$/) != null ? digest : "";
}

function active_path(store_dir, source_id) {
	return as_string(store_dir) + "/" + as_string(source_id) + ".json";
}

function previous_path(store_dir, source_id) {
	return as_string(store_dir) + "/" + as_string(source_id) + ".prev.json";
}

function state_path(store_dir, source_id) {
	return as_string(store_dir) + "/" + as_string(source_id) + ".state.json";
}

function stage_dir(store_dir) {
	return as_string(store_dir) + "/.stage";
}

function default_state(source_id) {
	return {
		version: 1,
		source_id: as_string(source_id),
		active_generation: "",
		active_checksum: "",
		previous_generation: "",
		previous_checksum: "",
		updated_at: 0,
		last_stage: "idle",
		corrupted_recovered: false
	};
}

// Read generation state safely. Never throws on corrupt JSON and never deletes active cache.
function load_state(store_dir, source_id) {
	let fallback = default_state(source_id);
	if (!safe_id(source_id))
		return fallback;
	let path = state_path(store_dir, source_id);
	if (fs.stat(path) == null)
		return fallback;
	let raw = subscription_io.read_file(path, subscription_io.HEADER_LIMIT);
	if (raw == null || raw == "") {
		fallback.corrupted_recovered = true;
		return fallback;
	}
	let parsed = null;
	try {
		parsed = json(raw);
	} catch (e) {
		parsed = null;
	}
	if (type(parsed) != "object" || parsed.version != 1) {
		fallback.corrupted_recovered = true;
		return fallback;
	}
	return {
		version: 1,
		source_id: as_string(parsed.source_id || source_id),
		active_generation: as_string(parsed.active_generation || ""),
		active_checksum: as_string(parsed.active_checksum || ""),
		previous_generation: as_string(parsed.previous_generation || ""),
		previous_checksum: as_string(parsed.previous_checksum || ""),
		updated_at: int(parsed.updated_at || 0),
		last_stage: as_string(parsed.last_stage || "idle"),
		corrupted_recovered: false
	};
}

function save_state(store_dir, source_id, state) {
	if (!safe_id(source_id))
		return false;
	ensure_dir(store_dir);
	let clean = {
		version: 1,
		source_id: as_string(source_id),
		active_generation: as_string(state.active_generation || ""),
		active_checksum: as_string(state.active_checksum || ""),
		previous_generation: as_string(state.previous_generation || ""),
		previous_checksum: as_string(state.previous_checksum || ""),
		updated_at: int(state.updated_at || clock()[0]),
		last_stage: as_string(state.last_stage || "ok")
	};
	return subscription_io.write_file(state_path(store_dir, source_id), sprintf("%J\n", clean));
}

function read_active_json(store_dir, source_id) {
	if (!safe_id(source_id))
		return null;
	let raw = subscription_io.read_file(active_path(store_dir, source_id), subscription_io.CACHE_LIMIT);
	if (raw == null)
		return null;
	try {
		return json(raw);
	} catch (e) {
		return null;
	}
}

function has_active(store_dir, source_id) {
	if (!safe_id(source_id))
		return false;
	let st = fs.stat(active_path(store_dir, source_id));
	return st != null && st.size > 0;
}

function has_previous(store_dir, source_id) {
	if (!safe_id(source_id))
		return false;
	let st = fs.stat(previous_path(store_dir, source_id));
	return st != null && st.size > 0;
}

// Cleanup orphaned staging/part files and unreferenced sources.
// NEVER removes active or rollback (.prev.json) files for kept sources.
function cleanup_stale(store_dir, keep_ids) {
	keep_ids = keep_ids || {};
	let removed = 0;

	// Clean orphaned .stage/* files (e.g. left after reboot between staging and publish)
	let sdir = stage_dir(store_dir);
	if (fs.stat(sdir) != null) {
		for (let name in (fs.lsdir(sdir) || [])) {
			if (name == "." || name == "..")
				continue;
			if (fs.unlink(sdir + "/" + name))
				removed++;
		}
	}

	// Clean stale files in store_dir while strictly protecting active + previous + state of kept IDs
	if (fs.stat(store_dir) != null) {
		for (let name in (fs.lsdir(store_dir) || [])) {
			if (name == "." || name == ".." || name == ".stage" || name == "cache-format")
				continue;
			if (substr(name, 0, 6) == ".lock.")
				continue;
			// Remove orphaned .tmp / .part.* files
			if (match(name, /\.(tmp|part\.[0-9]+\.[0-9]+)$/) != null) {
				if (fs.unlink(store_dir + "/" + name))
					removed++;
				continue;
			}
			let id = "";
			if (length(name) > 10 && substr(name, length(name) - 10) == ".prev.json")
				id = substr(name, 0, length(name) - 10);
			else if (length(name) > 11 && substr(name, length(name) - 11) == ".state.json")
				id = substr(name, 0, length(name) - 11);
			else if (length(name) > 5 && substr(name, length(name) - 5) == ".json")
				id = substr(name, 0, length(name) - 5);
			if (id != "") {
				if (keep_ids[id])
					continue;
				if (fs.unlink(store_dir + "/" + name))
					removed++;
			}
		}
	}

	return removed;
}

// Enforce cache size budget & orphan cleanup while strictly protecting
// active (<id>.json), rollback (<id>.prev.json), and state (<id>.state.json) for kept IDs.
function enforce_cache_budget(store_dir, keep_ids, opts) {
	opts = opts || {};
	keep_ids = keep_ids || {};
	let removed = cleanup_stale(store_dir, keep_ids);
	let lock_res = resource_mgr.cleanup_orphan_locks(store_dir, opts);
	let max_bytes = int(opts.cache_max_bytes || resource_mgr.DEFAULT_LIMITS.cache_max_bytes);

	// Measure remaining cache size; if over budget, never delete kept active/prev/state files.
	let total = 0;
	let unkept = [];
	if (fs.stat(store_dir) != null) {
		for (let name in (fs.lsdir(store_dir) || [])) {
			if (name == "." || name == ".." || name == ".stage" || name == "cache-format")
				continue;
			let full = store_dir + "/" + name;
			let st = fs.lstat(full);
			if (!st || st.type != "file")
				continue;
			total += int(st.size || 0);
			let id = replace(replace(replace(name, /\.prev\.json$/, ""), /\.state\.json$/, ""), /\.json$/, "");
			if (!keep_ids[id])
				push(unkept, { full, size: int(st.size || 0), mtime: int(st.mtime || 0) });
		}
	}
	if (total > max_bytes && length(unkept) > 0) {
		sort(unkept, function(a, b) {
			return a.mtime - b.mtime;
		});
		for (let item in unkept) {
			if (total <= max_bytes)
				break;
			let r = resource_mgr.safe_remove_path(item.full, store_dir);
			if (r.ok && r.removed > 0) {
				total -= item.size;
				removed++;
			}
		}
	}

	return {
		ok: lock_res.ok,
		removed,
		locks_removed: lock_res.removed,
		total_bytes: total,
		over_budget: total > max_bytes
	};
}

return {
	safe_id,
	ensure_dir,
	sha256_file,
	active_path,
	previous_path,
	state_path,
	stage_dir,
	load_state,
	save_state,
	read_active_json,
	has_active,
	has_previous,
	cleanup_stale,
	enforce_cache_budget
};
