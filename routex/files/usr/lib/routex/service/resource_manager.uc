// Unified resource limits, pre-staging space/memory guards, safe path-validated
// cleanup, orphan recovery, and runtime resource metrics for RouteX.
// Leaf module: depends only on fs and core.common.
// Never deletes active/previous rollback generations or user configurations.

let fs = require("fs");
let common = require("core.common");

let as_string = common.as_string;

function env_int(name, fallback) {
	let raw = getenv(name);
	if (raw == null || trim(as_string(raw)) == "")
		return fallback;
	let v = int(trim(as_string(raw)), 10);
	return v > 0 ? v : fallback;
}

const DEFAULT_LIMITS = {
	subscription_max_bytes: env_int("ROUTEX_SUBSCRIPTION_LIMIT_BYTES", 8388608),      // 8 MiB
	ruleset_max_bytes: env_int("ROUTEX_RULESET_LIMIT_BYTES", 16777216),             // 16 MiB
	cache_max_bytes: env_int("ROUTEX_CACHE_TOTAL_LIMIT_BYTES", 33554432),           // 32 MiB
	max_generations: env_int("ROUTEX_MAX_GENERATIONS", 3),                          // active + previous + at most 1 archived
	generation_ttl_sec: env_int("ROUTEX_GENERATION_TTL_SEC", 604800),               // 7 days
	min_free_space_bytes: env_int("ROUTEX_MIN_FREE_SPACE_BYTES", 2097152),          // 2 MiB reserve
	min_free_memory_bytes: env_int("ROUTEX_MIN_FREE_MEMORY_BYTES", 8388608),        // 8 MiB reserve
	diag_log_max_bytes: env_int("ROUTEX_DIAG_LOG_MAX_BYTES", 524288),               // 512 KiB
	diag_log_ttl_sec: env_int("ROUTEX_DIAG_LOG_TTL_SEC", 604800),                   // 7 days
	orphan_lock_ttl_sec: env_int("ROUTEX_ORPHAN_LOCK_TTL_SEC", 300)                 // 5 min
};

const FORBIDDEN_ROOTS = {
	"/": true,
	"/bin": true,
	"/dev": true,
	"/etc": true,
	"/etc/config": true,
	"/home": true,
	"/lib": true,
	"/overlay": true,
	"/proc": true,
	"/root": true,
	"/sbin": true,
	"/sys": true,
	"/tmp": true,
	"/usr": true,
	"/var": true,
	"/var/run": true,
	"/www": true
};

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function now_epoch() {
	return int(clock()[0]);
}

function self_pid() {
	let pid = as_string(fs.readlink("/proc/self") || "");
	return match(pid, /^[0-9]+$/) ? pid : "0";
}

function normalize_path(path) {
	path = trim(as_string(path));
	if (path == "")
		return "";
	path = replace(path, /\/+/g, "/");
	if (length(path) > 1 && substr(path, length(path) - 1) == "/")
		path = substr(path, 0, length(path) - 1);
	return path;
}

// Strict guard: prevents cleanup on overly broad paths, traversal, or user configs.
function is_safe_cleanup_path(path, allowed_root) {
	let p = normalize_path(path);
	let root = normalize_path(allowed_root);
	if (p == "" || root == "")
		return false;
	if (substr(p, 0, 1) != "/" || substr(root, 0, 1) != "/")
		return false;
	if (index(p, "..") >= 0 || index(root, "..") >= 0)
		return false;
	if (FORBIDDEN_ROOTS[p] || FORBIDDEN_ROOTS[root])
		return false;
	// Never touch OpenWrt UCI user config directory
	if (substr(p, 0, 12) == "/etc/config/" || p == "/etc/config")
		return false;
	// Target must be strictly inside allowed_root (not equal to root itself)
	let prefix = root + "/";
	return length(p) > length(prefix) && substr(p, 0, length(prefix)) == prefix;
}

function ensure_dir(path) {
	path = normalize_path(path);
	if (path == "")
		return false;
	if (fs.stat(path) != null)
		return true;
	system("mkdir -p " + shell_quote(path) + " >/dev/null 2>&1");
	return fs.stat(path) != null;
}

function create_op_temp_dir(base_dir, op_prefix) {
	let root = normalize_path(base_dir);
	if (root == "" || FORBIDDEN_ROOTS[root] || index(root, "..") >= 0)
		return { ok: false, path: "", reason: "unsafe_temp_root" };
	if (!ensure_dir(root))
		return { ok: false, path: "", reason: "temp_root_create_failed" };
	let safe_prefix = replace(as_string(op_prefix || "op"), /[^A-Za-z0-9_-]/g, "_");
	let stamp = clock();
	for (let i = 0; i < 16; i++) {
		let candidate = sprintf("%s/op-%s-%d-%s-%06d-%d",
			root, safe_prefix, int(stamp[0]), self_pid(), int(stamp[1] % 1000000), i);
		if (fs.mkdir(candidate, 0700))
			return { ok: true, path: candidate, reason: "" };
	}
	return { ok: false, path: "", reason: "temp_dir_create_failed" };
}

function safe_remove_path(path, allowed_root) {
	if (!is_safe_cleanup_path(path, allowed_root))
		return { ok: false, removed: 0, reason: "unsafe_cleanup_path" };
	let st = fs.lstat(path);
	if (!st)
		return { ok: true, removed: 0, reason: "" }; // idempotent
	if (st.type != "directory") {
		let ok = !!fs.unlink(path);
		return { ok, removed: ok ? 1 : 0, reason: ok ? "" : "unlink_failed" };
	}
	let removed = 0;
	let ok = true;
	for (let name in (fs.lsdir(path) || [])) {
		if (name == "." || name == "..")
			continue;
		let sub = safe_remove_path(path + "/" + name, allowed_root);
		removed += sub.removed;
		if (!sub.ok)
			ok = false;
	}
	if (ok) {
		if (fs.rmdir(path))
			removed++;
		else
			ok = false;
	}
	return { ok, removed, reason: ok ? "" : "rmdir_failed" };
}

function get_free_space_bytes(path, opts) {
	opts = opts || {};
	if (type(opts.free_space_fn) == "function")
		return int(opts.free_space_fn(path));
	let target = normalize_path(path);
	while (target != "" && target != "/" && fs.stat(target) == null) {
		let idx = rindex(target, "/");
		target = idx > 0 ? substr(target, 0, idx) : "/";
	}
	if (target == "")
		target = "/tmp";
	let p = fs.popen("df -k " + shell_quote(target) + " 2>/dev/null | tail -n 1", "r");
	if (!p)
		return -1;
	let out = p.read("all");
	let rc = p.close();
	if (rc != 0 || out == null)
		return -1;
	let fields = split(trim(as_string(out)), /[ \t\r\n]+/);
	// POSIX df -k columns: Filesystem 1K-blocks Used Available Use% Mounted
	if (length(fields) >= 4 && match(fields[3], /^[0-9]+$/))
		return int(fields[3], 10) * 1024;
	return -1;
}

function check_free_space(path, required_bytes, opts) {
	opts = opts || {};
	let reserve = int(opts.min_free_space_bytes != null ? opts.min_free_space_bytes : DEFAULT_LIMITS.min_free_space_bytes);
	let needed = int(required_bytes || 0) + reserve;
	let avail = get_free_space_bytes(path, opts);
	if (avail < 0)
		return { ok: true, available_bytes: -1, required_bytes: needed, reason: "" }; // unknown df: non-fatal
	if (avail < needed)
		return { ok: false, available_bytes: avail, required_bytes: needed, reason: "insufficient_space" };
	return { ok: true, available_bytes: avail, required_bytes: needed, reason: "" };
}

function get_available_memory_bytes(opts) {
	opts = opts || {};
	if (type(opts.avail_memory_fn) == "function")
		return int(opts.avail_memory_fn());
	let raw = fs.readfile("/proc/meminfo");
	if (raw == null)
		return -1;
	let mem_avail = -1, mem_free = 0, cached = 0;
	for (let line in split(as_string(raw), "\n")) {
		let m = match(line, /^MemAvailable:[ \t]+([0-9]+)[ \t]+kB/);
		if (m) {
			mem_avail = int(m[1], 10) * 1024;
			break;
		}
		let mf = match(line, /^MemFree:[ \t]+([0-9]+)[ \t]+kB/);
		if (mf)
			mem_free = int(mf[1], 10) * 1024;
		let mc = match(line, /^Cached:[ \t]+([0-9]+)[ \t]+kB/);
		if (mc)
			cached = int(mc[1], 10) * 1024;
	}
	if (mem_avail >= 0)
		return mem_avail;
	return (mem_free + cached) > 0 ? (mem_free + cached) : -1;
}

function check_available_memory(required_bytes, opts) {
	opts = opts || {};
	let reserve = int(opts.min_free_memory_bytes != null ? opts.min_free_memory_bytes : DEFAULT_LIMITS.min_free_memory_bytes);
	let needed = int(required_bytes || 0) + reserve;
	let avail = get_available_memory_bytes(opts);
	if (avail < 0)
		return { ok: true, available_bytes: -1, required_bytes: needed, reason: "" };
	if (avail < needed)
		return { ok: false, available_bytes: avail, required_bytes: needed, reason: "insufficient_memory" };
	return { ok: true, available_bytes: avail, required_bytes: needed, reason: "" };
}

function check_size_limit(kind, bytes, opts) {
	opts = opts || {};
	let limit = DEFAULT_LIMITS.subscription_max_bytes;
	if (kind == "ruleset")
		limit = int(opts.ruleset_max_bytes || DEFAULT_LIMITS.ruleset_max_bytes);
	else if (kind == "cache")
		limit = int(opts.cache_max_bytes || DEFAULT_LIMITS.cache_max_bytes);
	else if (kind == "diag_log")
		limit = int(opts.diag_log_max_bytes || DEFAULT_LIMITS.diag_log_max_bytes);
	else
		limit = int(opts.subscription_max_bytes || DEFAULT_LIMITS.subscription_max_bytes);

	let sz = int(bytes || 0);
	if (sz > limit)
		return { ok: false, bytes: sz, limit_bytes: limit, reason: "oversize" };
	return { ok: true, bytes: sz, limit_bytes: limit, reason: "" };
}

function pid_is_alive(pid) {
	pid = trim(as_string(pid));
	if (!match(pid, /^[1-9][0-9]*$/))
		return false;
	return fs.stat("/proc/" + pid) != null;
}

function dir_stats(dir) {
	let stats = { bytes: 0, files: 0, dirs: 0 };
	dir = normalize_path(dir);
	if (dir == "" || fs.stat(dir) == null)
		return stats;
	for (let name in (fs.lsdir(dir) || [])) {
		if (name == "." || name == "..")
			continue;
		let full = dir + "/" + name;
		let st = fs.lstat(full);
		if (!st)
			continue;
		if (st.type == "directory") {
			stats.dirs++;
			let sub = dir_stats(full);
			stats.bytes += sub.bytes;
			stats.files += sub.files;
			stats.dirs += sub.dirs;
		} else {
			stats.files++;
			stats.bytes += int(st.size || 0);
		}
	}
	return stats;
}

// Cleanup orphan lock files whose owner PID is no longer alive (or corrupt/expired).
function cleanup_orphan_locks(lock_dir, opts) {
	opts = opts || {};
	let dir = normalize_path(lock_dir);
	let ttl = int(opts.orphan_lock_ttl_sec || DEFAULT_LIMITS.orphan_lock_ttl_sec);
	let now = int(opts.now_sec || now_epoch());
	let removed = 0;
	let errors = 0;

	if (dir == "" || FORBIDDEN_ROOTS[dir] || fs.stat(dir) == null)
		return { ok: true, removed: 0, errors: 0 };

	for (let name in (fs.lsdir(dir) || [])) {
		if (name == "." || name == "..")
			continue;
		if (match(name, /(\.lock$|^lock\.|^\.lock\.)/) == null)
			continue;
		let full = dir + "/" + name;
		if (!is_safe_cleanup_path(full, dir))
			continue;
		let st = fs.lstat(full);
		if (!st)
			continue;

		let owner_pid = "";
		if (st.type == "directory") {
			let pf = fs.readfile(full + "/pid");
			owner_pid = trim(as_string(pf || ""));
		} else {
			let raw = fs.readfile(full);
			let m = match(as_string(raw || ""), /([1-9][0-9]*)/);
			if (m)
				owner_pid = m[1];
		}

		let alive = owner_pid != "" && pid_is_alive(owner_pid);
		let age = now - int(st.mtime || 0);
		if (!alive && (owner_pid != "" || age >= ttl)) {
			let r = safe_remove_path(full, dir);
			if (r.ok)
				removed += r.removed > 0 ? 1 : 0;
			else
				errors++;
		}
	}

	return { ok: errors == 0, removed, errors };
}

// Prune old archived generations in gen_dir while strictly protecting active_id and previous_id.
function prune_generations(gen_dir, opts) {
	opts = opts || {};
	let dir = normalize_path(gen_dir);
	let max_gens = int(opts.max_generations || DEFAULT_LIMITS.max_generations);
	let ttl = int(opts.generation_ttl_sec || DEFAULT_LIMITS.generation_ttl_sec);
	let now = int(opts.now_sec || now_epoch());
	let active_id = as_string(opts.active_generation_id || "");
	let prev_id = as_string(opts.previous_generation_id || "");
	let protected_map = {};
	if (active_id != "")
		protected_map[active_id] = true;
	if (prev_id != "")
		protected_map[prev_id] = true;

	let removed = 0;
	let kept = 0;
	let errors = 0;

	if (dir == "" || FORBIDDEN_ROOTS[dir] || fs.stat(dir) == null)
		return { ok: true, removed: 0, kept: 0, errors: 0 };

	let entries = [];
	for (let name in (fs.lsdir(dir) || [])) {
		if (name == "." || name == "..")
			continue;
		if (match(name, /^gen-[A-Za-z0-9._-]+$/) == null && match(name, /\.gen\.json$/) == null)
			continue;
		let full = dir + "/" + name;
		let st = fs.lstat(full);
		if (!st)
			continue;
		let gid = replace(name, /\.gen\.json$/, "");
		let is_prot = !!protected_map[gid] || !!protected_map[name];
		push(entries, { name, gid, full, mtime: int(st.mtime || 0), protected: is_prot });
	}

	// Sort protected generations first, then newest first
	sort(entries, function(a, b) {
		if (a.protected != b.protected)
			return a.protected ? -1 : 1;
		return b.mtime - a.mtime;
	});

	for (let i = 0; i < length(entries); i++) {
		let e = entries[i];
		if (e.protected) {
			kept++;
			continue;
		}
		let expired = ttl > 0 && (now - e.mtime) > ttl;
		let over_limit = kept >= max_gens;
		if (expired || over_limit) {
			let r = safe_remove_path(e.full, dir);
			if (r.ok)
				removed++;
			else
				errors++;
		} else {
			kept++;
		}
	}

	return { ok: errors == 0, removed, kept, errors };
}

// Cleanup old diagnostic logs exceeding TTL or total size budget.
function cleanup_diagnostic_logs(log_dir, opts) {
	opts = opts || {};
	let dir = normalize_path(log_dir);
	let max_bytes = int(opts.diag_log_max_bytes || DEFAULT_LIMITS.diag_log_max_bytes);
	let ttl = int(opts.diag_log_ttl_sec || DEFAULT_LIMITS.diag_log_ttl_sec);
	let now = int(opts.now_sec || now_epoch());
	let removed = 0;
	let errors = 0;

	if (dir == "" || FORBIDDEN_ROOTS[dir] || fs.stat(dir) == null)
		return { ok: true, removed: 0, remaining_bytes: 0, errors: 0 };

	let logs = [];
	for (let name in (fs.lsdir(dir) || [])) {
		if (name == "." || name == "..")
			continue;
		if (match(name, /\.(log|diag\.json|err\.log)(\.[0-9]+)?$/) == null)
			continue;
		let full = dir + "/" + name;
		let st = fs.lstat(full);
		if (!st || st.type != "file")
			continue;
		push(logs, { name, full, size: int(st.size || 0), mtime: int(st.mtime || 0) });
	}

	sort(logs, function(a, b) {
		return b.mtime - a.mtime;
	});

	let total = 0;
	for (let item in logs) {
		let expired = ttl > 0 && (now - item.mtime) > ttl;
		if (expired || (total + item.size) > max_bytes) {
			let r = safe_remove_path(item.full, dir);
			if (r.ok)
				removed++;
			else
				errors++;
		} else {
			total += item.size;
		}
	}

	return { ok: errors == 0, removed, remaining_bytes: total, errors };
}

// Clean orphan staging files, op-* temp dirs, and .tmp/.part.* artifacts inside allowed_root.
function cleanup_temp_dir(temp_dir, opts) {
	opts = opts || {};
	let dir = normalize_path(temp_dir);
	let removed = 0;
	let errors = 0;
	if (dir == "" || FORBIDDEN_ROOTS[dir] || fs.stat(dir) == null)
		return { ok: true, removed: 0, errors: 0 };

	for (let name in (fs.lsdir(dir) || [])) {
		if (name == "." || name == "..")
			continue;
		let is_temp = match(name, /^op-/) != null ||
			match(name, /\.(tmp|part\.[0-9]+\.[0-9]+|stage\.json)$/) != null;
		if (!is_temp)
			continue;
		let full = dir + "/" + name;
		let r = safe_remove_path(full, dir);
		if (r.ok)
			removed += r.removed > 0 ? 1 : 0;
		else
			errors++;
	}
	return { ok: errors == 0, removed, errors };
}

// Idempotent full cleanup + reboot recovery.
// Never deletes active/previous rollback generations or /etc/config/*.
function cleanup_all(opts) {
	opts = opts || {};
	let cache_dir = normalize_path(opts.cache_dir || "");
	let temp_dir = normalize_path(opts.temp_dir || "");
	let lock_dir = normalize_path(opts.lock_dir || "");
	let gen_dir = normalize_path(opts.gen_dir || "");
	let log_dir = normalize_path(opts.log_dir || "");

	let marker_path = temp_dir != "" && !FORBIDDEN_ROOTS[temp_dir]
		? (temp_dir + "/.cleanup-in-progress")
		: "";
	let recovered_interrupted = false;
	if (marker_path != "" && fs.stat(marker_path) != null)
		recovered_interrupted = true;
	if (marker_path != "" && fs.stat(temp_dir) != null)
		fs.writefile(marker_path, as_string(now_epoch()) + "\n");

	let res_temp = cleanup_temp_dir(temp_dir, opts);
	let res_locks = cleanup_orphan_locks(lock_dir, opts);
	let res_gens = prune_generations(gen_dir, opts);
	let res_logs = cleanup_diagnostic_logs(log_dir, opts);

	// Also clean orphan staging artifacts inside cache_dir/.stage if cache_dir provided
	let stage_removed = 0;
	let stage_errors = 0;
	if (cache_dir != "" && !FORBIDDEN_ROOTS[cache_dir]) {
		let sdir = cache_dir + "/.stage";
		if (fs.stat(sdir) != null) {
			for (let name in (fs.lsdir(sdir) || [])) {
				if (name == "." || name == "..")
					continue;
				let r = safe_remove_path(sdir + "/" + name, cache_dir);
				if (r.ok)
					stage_removed++;
				else
					stage_errors++;
			}
		}
	}

	if (marker_path != "" && fs.stat(marker_path) != null)
		fs.unlink(marker_path);

	let ok = res_temp.ok && res_locks.ok && res_gens.ok && res_logs.ok && stage_errors == 0;
	return {
		ok,
		recovered_interrupted,
		temp_removed: res_temp.removed + stage_removed,
		locks_removed: res_locks.removed,
		generations_removed: res_gens.removed,
		generations_kept: res_gens.kept,
		logs_removed: res_logs.removed,
		errors: res_temp.errors + res_locks.errors + res_gens.errors + res_logs.errors + stage_errors
	};
}

function count_routex_processes() {
	let p = fs.popen("ps w 2>/dev/null || ps aux 2>/dev/null", "r");
	if (!p)
		return 0;
	let out = p.read("all");
	p.close();
	let count = 0;
	for (let line in split(as_string(out || ""), "\n")) {
		if (index(line, "/usr/bin/routex") >= 0 || index(line, "/usr/lib/routex/") >= 0)
			count++;
	}
	return count;
}

function collect_metrics(opts) {
	opts = opts || {};
	let cache_dir = normalize_path(opts.cache_dir || "/etc/routex/subscription-cache");
	let temp_dir = normalize_path(opts.temp_dir || "/tmp/sing-box");
	let lock_dir = normalize_path(opts.lock_dir || "/var/run/routex");
	let gen_dir = normalize_path(opts.gen_dir || "/var/run/routex/generations");
	let log_dir = normalize_path(opts.log_dir || "/var/run/routex/logs");

	let cache_st = dir_stats(cache_dir);
	let temp_st = dir_stats(temp_dir);
	let gen_st = dir_stats(gen_dir);
	let log_st = dir_stats(log_dir);

	let lock_count = 0;
	if (fs.stat(lock_dir) != null) {
		for (let name in (fs.lsdir(lock_dir) || [])) {
			if (match(name, /(\.lock$|^lock\.|^\.lock\.)/) != null)
				lock_count++;
		}
	}

	return {
		timestamp: now_epoch(),
		free_space_bytes: get_free_space_bytes(temp_dir, opts),
		available_memory_bytes: get_available_memory_bytes(opts),
		cache_bytes: cache_st.bytes,
		cache_files: cache_st.files,
		generation_count: gen_st.files + gen_st.dirs,
		temp_file_count: temp_st.files + temp_st.dirs,
		lock_file_count: lock_count,
		log_bytes: log_st.bytes,
		routex_process_count: count_routex_processes()
	};
}

return {
	DEFAULT_LIMITS,
	normalize_path,
	is_safe_cleanup_path,
	create_op_temp_dir,
	safe_remove_path,
	get_free_space_bytes,
	check_free_space,
	get_available_memory_bytes,
	check_available_memory,
	check_size_limit,
	cleanup_orphan_locks,
	prune_generations,
	cleanup_diagnostic_logs,
	cleanup_temp_dir,
	cleanup_all,
	collect_metrics
};
