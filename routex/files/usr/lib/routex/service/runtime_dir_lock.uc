// PID ownership outlives the short CLI helper. Serialize its publication and
// recovery separately so an empty, newly created directory is never stolen.
// Stores unified metadata (pid, operation, owner, started_at, stage, generation_id)
// and requires both PID liveness and age verification before stale recovery.
let fs = require("fs");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function now_epoch() {
	return int(clock()[0]);
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function log_lock(level, message) {
	system("logger -t routex " + shell_quote("[" + as_string(level) + "] " + as_string(message)) + " >/dev/null 2>&1");
}

function guard(directory, wait) {
	let path = directory + ".guard", info = fs.lstat(path);
	if (info && info.type != "file")
		return null;
	let file = fs.open(path, "ae", 384);
	if (!file)
		return null;
	if (file.lock(wait ? "x" : "xn"))
		return file;
	file.close();
	return null;
}

function first_line(path) {
	let input = fs.open(path, "re");
	if (!input)
		return "";
	let value = input.read(64) || "";
	input.close();
	return split(value, "\n")[0];
}

function alive(pid) {
	if (!match(pid || "", /^[1-9][0-9]*$/))
		return false;
	let stat_raw = fs.readfile("/proc/" + pid + "/stat");
	if (stat_raw == null)
		return false;
	let end = rindex(stat_raw, ")");
	if (end >= 0) {
		let state = substr(trim(substr(stat_raw, end + 1)), 0, 1);
		if (state == "Z")
			return false;
	}
	return true;
}

function inspect(directory) {
	let st = fs.lstat(directory);
	if (!st || st.type != "directory")
		return null;
	let pid_text = trim(first_line(directory + "/pid"));
	let meta_raw = fs.readfile(directory + "/metadata.json");
	let meta = null;
	let corrupt = false;

	if (meta_raw != null) {
		try {
			let parsed = json(meta_raw);
			if (type(parsed) == "object" && match(as_string(parsed.pid), /^[1-9][0-9]*$/) && int(parsed.started_at || 0) > 0)
				meta = parsed;
			else
				corrupt = true;
		}
		catch (e) {
			corrupt = true;
		}
	}

	if (meta == null && !corrupt && match(pid_text, /^[1-9][0-9]*$/)) {
		// Backward-compatible legacy lock directory with pid file only
		meta = {
			pid: pid_text,
			operation: "unknown",
			owner: "legacy",
			started_at: int(st.mtime || 0),
			stage: "unknown",
			generation_id: ""
		};
	}

	if (meta == null)
		corrupt = true;

	let age = now_epoch() - int((meta && meta.started_at) ? meta.started_at : (st.mtime || now_epoch()));
	if (age < 0)
		age = 0;

	return {
		exists: true,
		corrupt,
		age,
		meta: meta || { pid: pid_text, operation: "unknown", owner: "unknown", started_at: int(st.mtime || 0), stage: "unknown", generation_id: "" }
	};
}

function remove(directory) {
	fs.unlink(directory + "/metadata.json.tmp");
	fs.unlink(directory + "/metadata.json");
	fs.unlink(directory + "/pid");
	return fs.rmdir(directory);
}

function write_metadata(directory, pid, opts) {
	opts = type(opts) == "object" ? opts : {};
	let meta = {
		pid: as_string(pid),
		operation: as_string(opts.operation || "runtime"),
		owner: as_string(opts.owner || "routex"),
		started_at: now_epoch(),
		stage: as_string(opts.stage || "active"),
		generation_id: as_string(opts.generation_id || "")
	};
	let meta_text = sprintf("%J\n", meta);
	let meta_tmp = directory + "/metadata.json.tmp";
	let out_meta = fs.open(meta_tmp, "we", 384);
	let mw = out_meta ? out_meta.write(meta_text) : null;
	if (out_meta)
		out_meta.close();
	if (mw != length(meta_text) || !fs.rename(meta_tmp, directory + "/metadata.json")) {
		fs.unlink(meta_tmp);
		return false;
	}

	let pid_text = as_string(pid) + "\n";
	let out_pid = fs.open(directory + "/pid", "we", 384);
	let pw = out_pid ? out_pid.write(pid_text) : null;
	if (out_pid)
		out_pid.close();
	// Old ucode may ignore a buffered fclose failure. Read after close.
	return pw == length(pid_text) && fs.readfile(directory + "/pid") == pid_text;
}

function acquire_locked(directory, pid, opts) {
	let dead_min_age = int(getenv("ROUTEX_LOCK_DEAD_MIN_AGE") || "0");
	let corrupt_min_age = int(getenv("ROUTEX_LOCK_CORRUPT_MIN_AGE") || "30");

	if (!fs.mkdir(directory, 448)) {
		let info = inspect(directory);
		if (!info)
			return false;
		if (info.corrupt) {
			// Never treat incomplete or corrupted metadata as free while fresh
			if (info.age < corrupt_min_age)
				return false;
			log_lock("warn", sprintf("Recovered stale lock: dir=%s owner_pid=%s age=%ds reason=corrupt_metadata_expired",
				directory, as_string(info.meta.pid || "none"), info.age));
		}
		else {
			if (alive(info.meta.pid))
				return false;
			if (info.age < dead_min_age)
				return false;
			log_lock("warn", sprintf("Recovered stale lock: dir=%s owner_pid=%s owner=%s operation=%s age=%ds reason=dead_pid",
				directory, as_string(info.meta.pid), as_string(info.meta.owner), as_string(info.meta.operation), info.age));
		}
		if (!remove(directory) || !fs.mkdir(directory, 448))
			return false;
	}

	if (write_metadata(directory, pid, opts))
		return true;
	remove(directory);
	return false;
}

function acquire(directory, pid, opts) {
	if (type(directory) != "string" || directory == "" ||
		!match("" + (pid || ""), /^[1-9][0-9]{0,19}$/))
		return false;
	let held = guard(directory, false);
	if (!held)
		return false;
	let result = false;
	try { result = acquire_locked(directory, "" + pid, opts); } catch (e) {}
	held.close();
	return result;
}

function release(directory, expected_pid) {
	if (type(directory) != "string" || directory == "")
		return;
	let held = guard(directory, true);
	if (!held)
		return;
	try {
		if (expected_pid != null && as_string(expected_pid) != "") {
			let info = inspect(directory);
			if (info && !info.corrupt && as_string(info.meta.pid) != as_string(expected_pid) && alive(info.meta.pid)) {
				held.close();
				return;
			}
		}
		remove(directory);
	}
	catch (e) {}
	held.close();
	// Never unlink the stable guard inode: another helper may already hold it.
}

return { acquire, release, inspect, alive };
