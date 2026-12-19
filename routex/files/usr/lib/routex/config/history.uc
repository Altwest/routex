let fs = require("fs");
let storage = require("core.storage");
let hash_file = require("singbox.provenance").hash_file;
let transaction = require("service.config_transaction");
let runtime = require("config.profile_runtime");
let locks = require("service.operation_lock");

const DIRECTORY = getenv("ROUTEX_HISTORY_DIR") || "/etc/routex/history";
const TARGET = getenv("ROUTEX_CONFIG_FILE") || "/etc/config/routex";
const MAX_VERSIONS = 5;
const MAX_FILE = 1048576;
const MIN_FREE_MARGIN = 65536;

function failure(error, extra) {
	let result = { success: false, error };
	if (type(extra) == "object")
		for (let k, v in extra)
			result[k] = v;
	return result;
}

function valid_id(id) {
	return type(id) == "string" && length(id) > 0 && length(id) <= 96 &&
		id != "." && id != ".." && match(id, /^[A-Za-z0-9._-]+$/) != null;
}

function sanitize_source(source) {
	if (type(source) != "string")
		return "manual";
	source = trim(source);
	if (source == "" || length(source) > 64 || match(source, /^[A-Za-z0-9._-]+$/) == null)
		return "manual";
	return source;
}

function ensure_dir() {
	let slash = rindex(DIRECTORY, "/");
	if (slash > 0) {
		let parent = substr(DIRECTORY, 0, slash);
		if (!fs.stat(parent) && !fs.mkdir(parent, 448))
			return false;
	}
	let info = fs.lstat(DIRECTORY);
	if (info && info.type != "directory")
		return false;
	if (!info && !fs.mkdir(DIRECTORY, 448))
		return false;
	return fs.chmod(DIRECTORY, 448) != false;
}

function read_limited(path, maximum) {
	let info = fs.lstat(path);
	if (!info || info.type != "file" || info.size > maximum)
		return null;
	let f = fs.open(path, "re");
	if (!f)
		return null;
	let text = f.read(maximum + 1);
	f.close();
	return text != null && length(text) <= maximum ? text : null;
}

function durable_write(path, text) {
	let info = fs.lstat(path);
	if (info && info.type != "file")
		return false;
	let stamp = clock();
	let tmp = sprintf("%s.%d.%d.tmp", path, stamp[0], stamp[1]);
	let staged = fs.lstat(tmp);
	if (staged) {
		if (staged.type != "file" || !fs.unlink(tmp))
			return false;
	}
	let f = fs.open(tmp, "wex", 384);
	if (!f)
		return false;
	let ok = f.write(text) == length(text);
	f.flush();
	f.close();
	if (!ok || read_limited(tmp, MAX_FILE * 2) != text || system("sync") != 0) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, path)) {
		fs.unlink(tmp);
		return false;
	}
	return system("sync") == 0;
}

function hash_text(text) {
	if (!ensure_dir())
		return null;
	let stamp = clock();
	let tmp = sprintf("%s/.hash-%d-%d.tmp", DIRECTORY, stamp[0], stamp[1]);
	let f = fs.open(tmp, "wex", 384);
	if (!f)
		return null;
	let ok = f.write(text) == length(text);
	f.flush();
	f.close();
	let digest = ok ? hash_file(tmp) : null;
	fs.unlink(tmp);
	return digest;
}

function snapshot_path(id) {
	return DIRECTORY + "/" + id + ".json";
}

function parse_snapshot_file(path) {
	let raw = read_limited(path, MAX_FILE * 2);
	if (raw == null)
		return null;
	let doc;
	try {
		doc = json(raw);
	}
	catch (e) {
		return null;
	}
	if (type(doc) != "object" || doc.schema != 1 || !valid_id(doc.id))
		return null;
	if (type(doc.version) != "int" || doc.version < 1)
		return null;
	if (type(doc.created_at) != "int" || doc.created_at < 0)
		return null;
	if (type(doc.config_text) != "string" || type(doc.sha256) != "string" || type(doc.size) != "int")
		return null;
	return doc;
}

function scan_entries() {
	if (!fs.stat(DIRECTORY))
		return [];
	let entries = [];
	for (let path in fs.glob(DIRECTORY + "/*.json")) {
		let doc = parse_snapshot_file(path);
		if (!doc)
			continue;
		push(entries, {
			path,
			id: doc.id,
			version: doc.version,
			created_at: doc.created_at,
			source: sanitize_source(doc.source),
			sha256: doc.sha256,
			size: doc.size
		});
	}
	sort(entries, function(a, b) {
		if (b.version != a.version)
			return b.version - a.version;
		if (b.created_at != a.created_at)
			return b.created_at - a.created_at;
		return a.id < b.id ? 1 : (a.id > b.id ? -1 : 0);
	});
	return entries;
}

function next_version(entries) {
	let highest = 0;
	for (let item in entries)
		if (item.version > highest)
			highest = item.version;
	return highest + 1;
}

function rotate_locked(protect_id) {
	let entries = scan_entries();
	while (length(entries) > MAX_VERSIONS) {
		let victim_index = length(entries) - 1;
		if (protect_id && entries[victim_index].id == protect_id && victim_index > 0)
			victim_index--;
		let victim = entries[victim_index];
		fs.unlink(victim.path);
		splice(entries, victim_index, 1);
	}
}

function make_unique_id(now_sec, version, now_nsec) {
	let base = sprintf("%d-%04d-%x", now_sec, version, now_nsec);
	let candidate = base;
	let suffix = 1;
	while (fs.lstat(snapshot_path(candidate)) != null) {
		candidate = sprintf("%s-%d", base, suffix);
		suffix++;
	}
	return candidate;
}

function create_snapshot_from_text(config_text, source, protect_id) {
	if (type(config_text) != "string" || length(config_text) == 0 || length(config_text) > MAX_FILE)
		return failure("invalid_config_file");
	if (!ensure_dir())
		return failure("storage_unavailable");

	let digest = hash_text(config_text);
	if (!digest)
		return failure("hash_failed");

	let entries = scan_entries();
	let version = next_version(entries);
	let stamp = clock();
	let created_at = int(stamp[0]);
	let id = make_unique_id(created_at, version, int(stamp[1]));
	let doc = {
		schema: 1,
		id,
		version,
		created_at,
		source: sanitize_source(source),
		sha256: digest,
		size: length(config_text),
		config_text
	};
	let payload = sprintf("%J\n", doc);
	let required = length(payload) + MIN_FREE_MARGIN;
	let avail = storage.available_bytes(DIRECTORY);
	if (avail >= 0 && avail < required)
		return failure("insufficient_space");

	let dest = snapshot_path(id);
	if (!durable_write(dest, payload))
		return failure("write_failed");

	rotate_locked(protect_id);

	return {
		success: true,
		entry: {
			id: doc.id,
			version: doc.version,
			created_at: doc.created_at,
			source: doc.source,
			sha256: doc.sha256,
			size: doc.size
		}
	};
}

function snapshot_current(source, protect_id) {
	let text = read_limited(TARGET, MAX_FILE);
	if (text == null)
		return failure("read_failed");
	return create_snapshot_from_text(text, source, protect_id);
}

function list_snapshots() {
	let entries = scan_entries();
	let items = [];
	for (let item in entries) {
		if (length(items) >= MAX_VERSIONS)
			break;
		push(items, {
			id: item.id,
			version: item.version,
			created_at: item.created_at,
			source: item.source,
			sha256: item.sha256,
			size: item.size
		});
	}
	return {
		success: true,
		max_versions: MAX_VERSIONS,
		items
	};
}

function new_work_dir() {
	if (!ensure_dir())
		return null;
	let stamp = clock();
	let dir = sprintf("%s/.work-%d-%d", DIRECTORY, stamp[0], stamp[1]);
	if (!fs.mkdir(dir, 448))
		return null;
	return dir;
}

function cleanup_dir(dir) {
	if (!dir)
		return;
	for (let path in fs.glob(dir + "/*")) {
		let info = fs.lstat(path);
		if (info && info.type == "directory")
			cleanup_dir(path);
		else
			fs.unlink(path);
	}
	fs.rmdir(dir);
}

function verify_snapshot(id, work_dir) {
	if (!valid_id(id))
		return failure("invalid_id");
	let path = snapshot_path(id);
	let info = fs.lstat(path);
	if (!info)
		return failure("not_found");
	if (info.type != "file")
		return failure("corrupted_snapshot");

	let raw = read_limited(path, MAX_FILE * 2);
	if (raw == null)
		return failure("read_failed");

	let doc;
	try {
		doc = json(raw);
	}
	catch (e) {
		return failure("corrupted_snapshot");
	}

	if (type(doc) != "object" || doc.schema != 1 || doc.id != id ||
		type(doc.config_text) != "string" || length(doc.config_text) == 0 ||
		type(doc.size) != "int" || length(doc.config_text) != doc.size ||
		type(doc.sha256) != "string" || match(doc.sha256, /^[a-f0-9]{64}$/) == null)
		return failure("corrupted_snapshot");

	let actual_hash = hash_text(doc.config_text);
	if (!actual_hash || actual_hash != doc.sha256)
		return failure("corrupted_snapshot");

	let own_work = work_dir == null;
	let dir = own_work ? new_work_dir() : work_dir;
	if (!dir)
		return failure("storage_unavailable");

	let candidate_uci = dir + "/snapshot.uci";
	let f = fs.open(candidate_uci, "wex", 384);
	if (!f || f.write(doc.config_text) != length(doc.config_text)) {
		if (f) f.close();
		if (own_work) cleanup_dir(dir);
		return failure("write_failed");
	}
	f.flush();
	f.close();

	let parsed = runtime.read_document(candidate_uci, dir, "History #" + doc.version);
	if (own_work)
		cleanup_dir(dir);

	if (!parsed.success)
		return failure("incompatible_config", { detail: parsed.error, errors: parsed.errors });

	return {
		success: true,
		snapshot: doc,
		document: parsed.document
	};
}

function restore_into_missing_target(id, verified, prepared, hooks) {
	let candidate = read_limited(prepared.path, MAX_FILE);
	if (candidate == null || length(candidate) == 0)
		return failure("invalid_config_file");

	let slash = rindex(TARGET, "/");
	let target_parent = slash > 0 ? substr(TARGET, 0, slash) : ".";
	let parent_info = fs.lstat(target_parent);
	if (!parent_info || parent_info.type != "directory")
		return failure("storage_unavailable");

	if (!hooks.validate(prepared.path))
		return failure("candidate_check_failed");
	if (read_limited(prepared.path, MAX_FILE) != candidate)
		return failure("candidate_changed");

	let avail = storage.available_bytes(target_parent);
	if (avail >= 0 && avail < length(candidate) + MIN_FREE_MARGIN)
		return failure("insufficient_space");

	let service = hooks.capture();
	if (type(service) != "object" || type(service.running) != "bool" || type(service.enabled) != "bool")
		return failure("service_state_unavailable");

	if (fs.lstat(TARGET) != null)
		return failure("conflict");

	let stamp = clock();
	let job_id = sprintf("h-%x-%x", stamp[0], stamp[1]);
	if (!durable_write(TARGET, candidate)) {
		if (fs.lstat(TARGET) != null) {
			fs.unlink(TARGET);
			system("sync");
		}
		return failure("replace_failed", { restored: true, rollback_error: null, backup_id: null });
	}

	if (service.running && !hooks.activate(service)) {
		let unlinked = fs.unlink(TARGET) != false && system("sync") == 0;
		let svc_restored = hooks.restore(service);
		let restored = unlinked && svc_restored === true;
		return failure("activation_failed", {
			restored,
			rollback_error: restored ? null : (unlinked ? "restore_service_failed" : "restore_unlink_failed"),
			backup_id: null
		});
	}

	return {
		success: true,
		restored_id: id,
		restored_version: verified.snapshot.version,
		backup_id: null,
		backup_version: null,
		job_id
	};
}

function restore_snapshot(id) {
	let lock = locks.acquire("history-restore");
	if (!lock)
		return failure("busy");

	let work_dir = null;
	let result;
	try {
		work_dir = new_work_dir();
		if (!work_dir) {
			result = failure("storage_unavailable");
		} else {
			let verified = verify_snapshot(id, work_dir);
			if (!verified.success) {
				result = verified;
			} else {
				let target_info = fs.lstat(TARGET);
				if (target_info != null && target_info.type != "file") {
					result = failure("invalid_config_file");
				} else {
					let prepared = runtime.prepare(verified.document, work_dir);
					if (!prepared.success) {
						result = failure(prepared.error || "prepare_failed");
					} else {
						let hooks = runtime.hooks(verified.document, work_dir);
						if (target_info == null) {
							result = restore_into_missing_target(id, verified, prepared, hooks);
						} else {
							let current_text = read_limited(TARGET, MAX_FILE);
							let expected_digest = hash_file(TARGET);
							if (current_text == null || !expected_digest) {
								result = failure("read_failed");
							} else {
								let pre = null;
								if (length(current_text) > 0) {
									pre = snapshot_current("pre_restore", id);
									if (!pre.success) {
										result = failure(pre.error || "backup_failed");
									}
								}
								if (result == null) {
									let tx = transaction.apply(prepared.path, expected_digest, "history-restore", hooks);
									if (tx.success) {
										result = {
											success: true,
											restored_id: id,
											restored_version: verified.snapshot.version,
											backup_id: pre ? pre.entry.id : null,
											backup_version: pre ? pre.entry.version : null,
											job_id: tx.job_id
										};
									} else {
										result = failure(tx.error || "apply_failed", {
											restored: tx.restored === true,
											rollback_error: tx.rollback_error || null,
											backup_id: pre ? pre.entry.id : null
										});
									}
								}
							}
						}
					}
				}
			}
		}
	}
	catch (e) {
		result = failure("restore_failed");
	}

	cleanup_dir(work_dir);
	locks.release(lock);
	return result;
}

const OVERLAY_DIR = getenv("ROUTEX_OVERLAY_DIR") || "/overlay";
const OVERLAY_BACKUP_DIR = getenv("ROUTEX_OVERLAY_BACKUP_DIR") || "/tmp/routex-backup";
const OVERLAY_BACKUP_PATH = getenv("ROUTEX_OVERLAY_BACKUP_PATH") || (OVERLAY_BACKUP_DIR + "/all_system_backup.tar.gz");

function backup_dir_is_safe(create_if_missing) {
	let st = fs.lstat(OVERLAY_BACKUP_DIR);
	if (!st) {
		if (!create_if_missing)
			return false;
		if (!fs.mkdir(OVERLAY_BACKUP_DIR, 0700))
			return false;
		st = fs.lstat(OVERLAY_BACKUP_DIR);
	}
	if (!st || st.type != "directory" || int(st.uid) != 0)
		return false;
	let p = st.perm;
	if (!p || p.group_read || p.group_write || p.group_exec || p.other_read || p.other_write || p.other_exec)
		return false;
	return true;
}

function overlay_backup_info() {
	let ov = fs.lstat(OVERLAY_DIR);
	let dir_ok = backup_dir_is_safe(false);
	let info = dir_ok ? fs.lstat(OVERLAY_BACKUP_PATH) : null;
	let file_ok = info != null && info.type == "file" && int(info.uid) == 0;
	return {
		success: true,
		overlay_available: ov != null && ov.type == "directory",
		exists: file_ok,
		path: OVERLAY_BACKUP_PATH,
		size: file_ok ? info.size : 0,
		mtime: file_ok ? int(info.mtime || 0) : 0
	};
}

function overlay_backup_create() {
	let lock = locks.acquire("history-overlay");
	if (!lock)
		return failure("busy");

	let result;
	try {
		let ov = fs.lstat(OVERLAY_DIR);
		if (!ov || ov.type != "directory") {
			result = failure("overlay_unavailable");
		} else if (!backup_dir_is_safe(true)) {
			result = failure("untrusted_backup_dir");
		} else {
			let tmp_path = OVERLAY_BACKUP_PATH + ".tmp";
			fs.unlink(tmp_path);
			let quoted_tmp = "'" + replace(tmp_path, /'/g, "'\\''") + "'";
			let quoted_ov = "'" + replace(OVERLAY_DIR, /'/g, "'\\''") + "/'";
			let cmd = "(umask 077 && tar -czf " + quoted_tmp + " -C " + quoted_ov + " . && chmod 0600 " + quoted_tmp + ") >/dev/null 2>&1";
			let status = int(system(cmd));
			if (status != 0) {
				fs.unlink(tmp_path);
				result = failure("overlay_backup_failed");
			} else if (!fs.rename(tmp_path, OVERLAY_BACKUP_PATH)) {
				fs.unlink(tmp_path);
				result = failure("write_failed");
			} else {
				let info = fs.lstat(OVERLAY_BACKUP_PATH);
				result = {
					success: true,
					path: OVERLAY_BACKUP_PATH,
					size: info ? info.size : 0,
					mtime: info ? int(info.mtime || 0) : int(clock()[0])
				};
			}
		}
	}
	catch (e) {
		result = failure("overlay_backup_failed");
	}
	locks.release(lock);
	return result;
}

function overlay_backup_restore() {
	let lock = locks.acquire("history-overlay");
	if (!lock)
		return failure("busy");

	let result;
	try {
		let ov = fs.lstat(OVERLAY_DIR);
		let dir_ok = backup_dir_is_safe(false);
		let info = dir_ok ? fs.lstat(OVERLAY_BACKUP_PATH) : null;
		if (!ov || ov.type != "directory") {
			result = failure("overlay_unavailable");
		} else if (!dir_ok) {
			result = failure("untrusted_backup_dir");
		} else if (!info || info.type != "file" || info.size <= 0) {
			result = failure("overlay_backup_not_found");
		} else if (int(info.uid) != 0) {
			result = failure("untrusted_backup_owner");
		} else {
			let quoted_arc = "'" + replace(OVERLAY_BACKUP_PATH, /'/g, "'\\''") + "'";
			let quoted_ov = "'" + replace(OVERLAY_DIR, /'/g, "'\\''") + "/'";
			if (int(system("tar -tzf " + quoted_arc + " >/dev/null 2>&1")) != 0) {
				result = failure("corrupted_snapshot");
			} else if (int(system("tar -xzf " + quoted_arc + " -C " + quoted_ov + " >/dev/null 2>&1")) != 0) {
				result = failure("overlay_restore_failed");
			} else {
				system("sync");
				result = {
					success: true,
					restored: true,
					path: OVERLAY_BACKUP_PATH,
					reboot_recommended: true
				};
			}
		}
	}
	catch (e) {
		result = failure("overlay_restore_failed");
	}
	locks.release(lock);
	return result;
}

return {
	DIRECTORY,
	TARGET,
	MAX_VERSIONS,
	create_snapshot_from_text,
	snapshot_current,
	list_snapshots,
	verify_snapshot,
	restore_snapshot,
	overlay_backup_info,
	overlay_backup_create,
	overlay_backup_restore
};
