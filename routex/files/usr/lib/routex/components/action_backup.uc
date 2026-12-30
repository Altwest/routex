// Backup integrity validation and atomic restore helpers for component actions.
// Leaf module: no dependencies on other components/* modules.

let fs = require("fs");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];
	for (let arg in (args || []))
		push(parts, shell_quote(arg));
	return join(" ", parts);
}

function command_status(command) {
	let status = int(system(command));
	return status > 255 ? int(status / 256) : status;
}

function command_success(command) {
	return command_status("(" + command + ") >/dev/null 2>&1") == 0;
}

function command_success_from_args(args) {
	return command_success(command_from_args(args));
}

function command_output(command) {
	let pipe = fs.popen(command, "r");
	if (!pipe)
		return "";
	let data = pipe.read("all");
	let status = pipe.close();
	if (status != 0 || data == null)
		return "";
	return as_string(data);
}

function file_exists(path) {
	return fs.stat(as_string(path)) != null;
}

function file_nonempty(path) {
	let st = fs.stat(as_string(path));
	return st != null && st.type == "file" && int(st.size || 0) > 0;
}

function remove_file(path) {
	path = as_string(path);
	if (path != "" && fs.lstat(path) != null)
		fs.unlink(path);
}

function sha256_file(path) {
	let out = command_output("sha256sum " + shell_quote(path) + " 2>/dev/null");
	let digest = trim(split(out, /[ \t]+/)[0] || "");
	return match(digest, /^[0-9a-f]{64}$/) != null ? digest : "";
}

function compressed_backup_digest(path) {
	path = as_string(path);
	if (!file_nonempty(path))
		return "";
	if (!command_success_from_args([ "gzip", "-t", path ]))
		return "";
	let digest = trim(split(command_output("gzip -dc " + shell_quote(path) + " 2>/dev/null | sha256sum"), /[ \t]+/)[0] || "");
	return match(digest, /^[0-9a-f]{64}$/) != null ? digest : "";
}

// Validate a backup file before restoring it.
// Rejects missing, empty, corrupt gzip, or digest-mismatched backups.
function validate_backup_file(path, expected_sha256, hash_fn) {
	path = as_string(path);
	if (path == "" || !file_exists(path))
		return { ok: false, error: "missing_backup", message: "Backup file does not exist: " + path };

	let st = fs.lstat(path);
	if (!st || st.type != "file" || int(st.size || 0) <= 0)
		return { ok: false, error: "corrupt_backup", message: "Backup file is empty or not a regular file: " + path };

	let is_gz = match(path, /\.gz$/) != null;
	if (is_gz) {
		let gz_digest = compressed_backup_digest(path);
		if (gz_digest == "")
			return { ok: false, error: "corrupt_backup", message: "Compressed backup failed gzip integrity check: " + path };
		if (as_string(expected_sha256) != "" && gz_digest != as_string(expected_sha256))
			return { ok: false, error: "digest_mismatch", message: "Compressed backup SHA256 mismatch: " + path };
		return { ok: true, digest: gz_digest, size: int(st.size) };
	}

	let actual_digest = type(hash_fn) == "function" ? as_string(hash_fn(path)) : sha256_file(path);
	if (as_string(expected_sha256) != "") {
		if (actual_digest == "" || actual_digest != as_string(expected_sha256))
			return { ok: false, error: "digest_mismatch", message: "Backup SHA256 mismatch: " + path };
	}
	return { ok: true, digest: actual_digest, size: int(st.size) };
}

function move_file_portable(source_path, target_path, pid_suffix) {
	if (fs.rename(source_path, target_path))
		return true;

	let staged_path = as_string(target_path) + ".routex-move." + as_string(pid_suffix || "0");
	remove_file(staged_path);
	if (!command_success_from_args([ "cp", "-p", source_path, staged_path ]) ||
		!fs.rename(staged_path, target_path)) {
		remove_file(staged_path);
		return false;
	}
	remove_file(source_path);
	return true;
}

function restore_ram_backup(target, backup, mode, pid_suffix, hash_fn) {
	let digest = compressed_backup_digest(backup);
	if (match(digest, /^[0-9a-f]{64}$/) == null)
		return false;
	let hasher = type(hash_fn) == "function" ? hash_fn : sha256_file;
	if (file_nonempty(target) && hasher(target) == digest)
		return true;
	let staged = as_string(target) + ".routex-restore." + as_string(pid_suffix || "0");
	remove_file(staged);
	if (!command_success("gzip -dc " + shell_quote(backup) + " >" + shell_quote(staged)) ||
		hasher(staged) != digest || !command_success_from_args([ "chmod", as_string(mode || "0644"), staged ]) ||
		!fs.rename(staged, target)) {
		remove_file(staged);
		return false;
	}
	return true;
}

function restore_file_backup(target_path, backup_path, opts) {
	opts = opts || {};
	let pid_suffix = as_string(opts.pid_suffix || "0");
	if (opts.ram_extended_update && opts.ram_backup_match && backup_path == opts.ram_backup_match)
		return restore_ram_backup(target_path, backup_path, opts.mode || "0644", pid_suffix, opts.hash_fn);
	if (as_string(backup_path) != "") {
		// A named backup that was not created (or was lost/corrupted) does not mean
		// the original was absent. Never delete the remaining target in that case.
		let check = validate_backup_file(backup_path, opts.expected_sha256 || "", opts.hash_fn);
		if (!check.ok)
			return false;
		return move_file_portable(backup_path, target_path, pid_suffix);
	}
	remove_file(target_path);
	return fs.lstat(target_path) == null;
}

function backup_config_atomic(config_file, dest_path) {
	if (!file_nonempty(config_file))
		return { ok: false, error: "missing_config", message: "Config file is missing or empty" };
	if (!command_success_from_args([ "cp", "-f", config_file, dest_path ]))
		return { ok: false, error: "copy_failed", message: "Failed to copy config backup" };
	command_success_from_args([ "chmod", "0600", dest_path ]);
	let check = validate_backup_file(dest_path);
	if (!check.ok)
		return check;
	return { ok: true, path: dest_path, digest: check.digest };
}

function restore_config_atomic(backup_path, config_file, pid_suffix, expected_sha256) {
	let check = validate_backup_file(backup_path, expected_sha256 || "");
	if (!check.ok)
		return check;
	let raw = fs.readfile(backup_path);
	if (raw == null || raw == "")
		return { ok: false, error: "corrupt_backup", message: "Backup config could not be read" };
	let staged = as_string(config_file) + ".routex-restore." + as_string(pid_suffix || "0");
	let f = fs.open(staged, "w", 384);
	if (!f)
		return { ok: false, error: "write_failed", message: "Cannot create staged config restore file" };
	let written = f.write(raw);
	f.close();
	if (written != length(raw) || fs.readfile(staged) != raw) {
		remove_file(staged);
		return { ok: false, error: "write_failed", message: "Staged config verification failed" };
	}
	command_success_from_args([ "chmod", "0600", staged ]);
	if (!fs.rename(staged, config_file)) {
		remove_file(staged);
		return { ok: false, error: "rename_failed", message: "Atomic rename failed during config restore" };
	}
	return { ok: true, digest: check.digest };
}

return {
	compressed_backup_digest,
	validate_backup_file,
	move_file_portable,
	restore_ram_backup,
	restore_file_backup,
	backup_config_atomic,
	restore_config_atomic
};
