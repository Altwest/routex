#!/usr/bin/env ucode

let fs = require("fs");
let storage = require("core.storage");
let lib = require("doctor.lib.common");

const MAX_BACKUPS = 10;
const MIN_FREE_BYTES = 131072; // 128 KiB safety margin

function valid_id(id) {
	return type(id) == "string" && length(id) > 0 && length(id) <= 80 &&
		match(id, /^[A-Za-z0-9._-]+$/) != null;
}

function file_md5(path) {
	let res = lib.run_args([ "md5sum", path ], 5);
	if (res.status != 0)
		return "";
	let out = lib.trim_str(res.output);
	return length(out) >= 32 ? substr(out, 0, 32) : "";
}

function safe_rel_name(index_num, path) {
	let clean = replace(lib.as_string(path), /[^A-Za-z0-9._-]/g, "_");
	if (length(clean) > 80)
		clean = substr(clean, length(clean) - 80);
	return sprintf("%02d_%s", index_num, clean);
}

function list_backups() {
	if (!lib.file_exists(lib.DOCTOR_BACKUP_DIR))
		return [];

	let entries = [];
	for (let dir in fs.glob(lib.DOCTOR_BACKUP_DIR + "/bak-*")) {
		let manifest = lib.read_json_file(dir + "/manifest.json");
		if (type(manifest) != "object" || !valid_id(manifest.id))
			continue;
		push(entries, {
			id: manifest.id,
			dir,
			created_at: int(manifest.created_at || 0),
			reason: lib.as_string(manifest.reason),
			files: type(manifest.files) == "array" ? manifest.files : []
		});
	}
	sort(entries, function(a, b) {
		return b.created_at - a.created_at;
	});
	return entries;
}

function remove_dir_recursive(path) {
	if (!path || path == "/" || index(path, lib.DOCTOR_BACKUP_DIR + "/") != 0)
		return false;
	return lib.run_args([ "rm", "-rf", path ], 10).status == 0;
}

function prune_old_backups(limit) {
	let keep = int(limit || MAX_BACKUPS);
	if (keep < 1) keep = 1;
	let entries = list_backups();
	let removed = 0;
	for (let i = keep; i < length(entries); i++) {
		if (remove_dir_recursive(entries[i].dir))
			removed++;
	}
	return removed;
}

// Create a verified backup of one or more file paths before any modification
function create_backup(paths, reason) {
	if (type(paths) != "array" || length(paths) == 0)
		return { success: false, error: "no_paths_specified" };

	if (!lib.ensure_dir(lib.DOCTOR_BACKUP_DIR, 448))
		return { success: false, error: "backup_dir_unavailable" };

	let avail = storage.available_bytes(lib.DOCTOR_BACKUP_DIR);
	if (avail >= 0 && avail < MIN_FREE_BYTES)
		return { success: false, error: "insufficient_space" };

	let stamp = clock();
	let id = sprintf("bak-%d-%06d", int(stamp[0]), int(stamp[1] / 1000));
	let dir = lib.DOCTOR_BACKUP_DIR + "/" + id;
	if (!lib.ensure_dir(dir, 448))
		return { success: false, error: "backup_dir_create_failed" };

	let backed_files = [];
	let idx = 0;
	for (let p in paths) {
		p = lib.as_string(p);
		if (p == "")
			continue;
		idx++;
		let st = fs.stat(p);
		if (!st) {
			push(backed_files, {
				path: p,
				existed: false,
				backup_file: "",
				size: 0,
				md5: ""
			});
			continue;
		}
		if (st.type != "file") {
			remove_dir_recursive(dir);
			return { success: false, error: "non_file_target", path: p };
		}

		let content = fs.readfile(p);
		if (content == null) {
			remove_dir_recursive(dir);
			return { success: false, error: "source_read_failed", path: p };
		}

		let rel = safe_rel_name(idx, p);
		let dest = dir + "/" + rel;
		if (fs.writefile(dest, content) == null) {
			remove_dir_recursive(dir);
			return { success: false, error: "backup_write_failed", path: p };
		}

		// Verify backup integrity
		let verify_content = fs.readfile(dest);
		let src_md5 = file_md5(p);
		let dst_md5 = file_md5(dest);
		if (verify_content == null || length(verify_content) != length(content) ||
			(src_md5 != "" && dst_md5 != "" && src_md5 != dst_md5)) {
			remove_dir_recursive(dir);
			return { success: false, error: "backup_verify_failed", path: p };
		}

		push(backed_files, {
			path: p,
			existed: true,
			backup_file: rel,
			size: length(content),
			md5: dst_md5
		});
	}

	let manifest = {
		schema: 1,
		id,
		created_at: int(stamp[0]),
		reason: lib.as_string(reason || "doctor_fix"),
		files: backed_files
	};

	if (!lib.write_json_file(dir + "/manifest.json", manifest)) {
		remove_dir_recursive(dir);
		return { success: false, error: "manifest_write_failed" };
	}

	// Verify manifest is readable
	if (lib.read_json_file(dir + "/manifest.json") == null) {
		remove_dir_recursive(dir);
		return { success: false, error: "manifest_verify_failed" };
	}

	prune_old_backups(MAX_BACKUPS);
	lib.log_doctor("Created backup " + id + " (" + length(backed_files) + " files) for " + manifest.reason, "info");

	return {
		success: true,
		id,
		dir,
		files: backed_files
	};
}

// Rollback files from a verified backup
function rollback_backup(id) {
	if (!valid_id(id))
		return { success: false, error: "invalid_backup_id" };

	let dir = lib.DOCTOR_BACKUP_DIR + "/" + id;
	let manifest = lib.read_json_file(dir + "/manifest.json");
	if (type(manifest) != "object" || type(manifest.files) != "array")
		return { success: false, error: "backup_not_found" };

	let restored = [];
	let errors = [];

	for (let entry in manifest.files) {
		if (!entry.existed) {
			if (lib.file_exists(entry.path)) {
				if (!fs.unlink(entry.path))
					push(errors, "Failed to remove newly created file " + entry.path);
				else
					push(restored, entry.path);
			}
			continue;
		}

		let src = dir + "/" + entry.backup_file;
		let content = fs.readfile(src);
		if (content == null) {
			push(errors, "Missing backup payload for " + entry.path);
			continue;
		}

		// Atomic write via temp file
		let tmp = entry.path + ".doctor-rollback.tmp";
		if (fs.writefile(tmp, content) == null || !fs.rename(tmp, entry.path)) {
			fs.unlink(tmp);
			push(errors, "Failed to restore " + entry.path);
			continue;
		}
		push(restored, entry.path);
	}

	lib.log_doctor("Rollback " + id + ": restored=" + length(restored) + " errors=" + length(errors), length(errors) > 0 ? "warn" : "info");

	return {
		success: length(errors) == 0,
		id,
		restored,
		errors
	};
}

// Find latest backup containing a specific target file (for restoring missing files)
function find_latest_backup_for_file(target_path) {
	let entries = list_backups();
	for (let bak in entries) {
		for (let f in bak.files) {
			if (f.path == target_path && f.existed && f.backup_file != "") {
				let payload = bak.dir + "/" + f.backup_file;
				if (lib.file_readable(payload))
					return { backup_id: bak.id, payload_path: payload, created_at: bak.created_at, size: f.size };
			}
		}
	}
	return null;
}

return {
	MAX_BACKUPS,
	list_backups,
	create_backup,
	rollback_backup,
	prune_old_backups,
	find_latest_backup_for_file
};
