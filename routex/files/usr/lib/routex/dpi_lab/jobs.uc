// RouteX Smart DPI Lab — Job State Persistence, Start Lock & Capabilities Cache

let fs = require("fs");
let common = require("dpi_lab.common");
let ipv6 = require("dpi_lab.ipv6");
let utls = require("dpi_lab.utls");

const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const SELF_SCRIPT = LIB_DIR + "/dpi_lab/lab.uc";

const DEFAULT_JOB_KIND = "strategy_test";
const SUPPORTED_JOB_KINDS = [ "strategy_test", "transport_diagnostic", "media_probe", "node_discovery" ];
const CAP_CACHE_FILE = common.RUN_DIR + "/capabilities_cache.json";
const CAP_CACHE_TTL_SEC = 30;
const JOB_START_LOCK_DIR = common.RUN_DIR + "/job_start.lock";
const JOB_START_LOCK_STALE_SEC = 15;

function acquire_job_start_lock() {
	common.ensure_lab_dirs();
	if (fs.mkdir(JOB_START_LOCK_DIR))
		return true;
	let st = fs.stat(JOB_START_LOCK_DIR);
	if (st && st.mtime && (time() - int(st.mtime)) >= JOB_START_LOCK_STALE_SEC) {
		fs.rmdir(JOB_START_LOCK_DIR);
		if (fs.mkdir(JOB_START_LOCK_DIR))
			return true;
	}
	return false;
}

function release_job_start_lock() {
	if (fs.stat(JOB_START_LOCK_DIR) != null)
		fs.rmdir(JOB_START_LOCK_DIR);
}

function get_cached_capabilities(force_refresh) {
	let now = time();
	if (!force_refresh) {
		let cached = common.read_json_file(CAP_CACHE_FILE);
		if (type(cached) == "object" && int(cached.ts || 0) > 0 && (now - int(cached.ts)) < CAP_CACHE_TTL_SEC &&
			type(cached.ipv6) == "object" && type(cached.utls) == "object" && type(cached.capabilities) == "object") {
			return {
				ipv6: cached.ipv6,
				utls: cached.utls,
				capabilities: cached.capabilities,
				cached: true
			};
		}
	}
	let ipv6_cap = ipv6.detect_capability();
	let utls_cap = utls.get_capability();
	let caps = {
		nft: common.cmd_exists("nft"),
		nf_conntrack: fs.stat("/proc/net/nf_conntrack") != null
	};
	common.write_json_atomic(CAP_CACHE_FILE, {
		ts: now,
		ipv6: ipv6_cap,
		utls: utls_cap,
		capabilities: caps
	});
	return {
		ipv6: ipv6_cap,
		utls: utls_cap,
		capabilities: caps,
		cached: false
	};
}

function invalidate_capabilities_cache() {
	if (fs.stat(CAP_CACHE_FILE) != null)
		fs.unlink(CAP_CACHE_FILE);
}

function job_path(job_id) {
	return common.JOBS_DIR + "/" + job_id + ".json";
}

function job_pid_path(job_id) {
	return common.JOBS_DIR + "/" + job_id + ".pid";
}

function is_terminal_job_status(st) {
	return st == "completed" || st == "failed" || st == "cancelled" || st == "timeout" || st == "stopped_resource_limit";
}

function write_job(job, opts) {
	common.ensure_lab_dirs();
	let o = type(opts) == "object" ? opts : {};
	let now = time();
	if (!job.job_kind)
		job.job_kind = DEFAULT_JOB_KIND;
	job.updated_at = now;
	if (!o.preserve_heartbeat && (job.status == "running" || job.status == "queued"))
		job.heartbeat_at = now;
	return common.write_json_atomic(job_path(job.job_id), job);
}

function read_job(job_id) {
	if (!common.valid_id(job_id)) return null;
	let j = common.read_json_file(job_path(job_id));
	if (j && !j.job_kind)
		j.job_kind = DEFAULT_JOB_KIND;
	return j;
}

function find_latest_job(kind_filter) {
	let entries = fs.lsdir(common.JOBS_DIR);
	if (!entries) return null;
	let latest = null;
	for (let f in entries) {
		if (!match(f, /\.json$/)) continue;
		let j = common.read_json_file(common.JOBS_DIR + "/" + f);
		if (!j) continue;
		if (!j.job_kind) j.job_kind = DEFAULT_JOB_KIND;
		if (kind_filter && j.job_kind != kind_filter) continue;
		if (!latest || int(j.updated_at || 0) > int(latest.updated_at || 0))
			latest = j;
	}
	return latest;
}

function prune_completed_jobs(keep_last) {
	let limit = int(keep_last || 20);
	if (fs.stat(common.JOBS_DIR) == null)
		return 0;
	let entries = fs.lsdir(common.JOBS_DIR) || [];
	let cutoff = time() - 86400;
	let completed = [];
	let active_ids = {};
	let removed = 0;

	for (let f in entries) {
		let m = match(f, /^(lab_[A-Za-z0-9_.-]+)\.json$/);
		if (!m) continue;
		let jid = m[1];
		let fp = common.JOBS_DIR + "/" + f;
		let j = common.read_json_file(fp);
		if (j && (j.status == "running" || j.status == "queued" || j.status == "cancelling")) {
			active_ids[jid] = true;
			continue;
		}
		let st = fs.stat(fp);
		push(completed, {
			id: jid,
			path: fp,
			mtime: st && st.mtime ? int(st.mtime) : 0
		});
	}

	sort(completed, function(a, b) {
		return b.mtime - a.mtime;
	});

	for (let i = 0; i < length(completed); i++) {
		let rec = completed[i];
		if (i >= limit || (rec.mtime > 0 && rec.mtime < cutoff)) {
			if (fs.unlink(rec.path))
				removed++;
			let pf = job_pid_path(rec.id);
			if (fs.stat(pf) != null)
				fs.unlink(pf);
		}
	}

	// Always remove stale .pid files for non-active jobs
	for (let f in entries) {
		let m = match(f, /^(lab_[A-Za-z0-9_.-]+)\.pid$/);
		if (!m) continue;
		let jid = m[1];
		if (!active_ids[jid]) {
			if (fs.unlink(common.JOBS_DIR + "/" + f))
				removed++;
		}
	}
	return removed;
}

return {
	LIB_DIR,
	SELF_SCRIPT,
	DEFAULT_JOB_KIND,
	SUPPORTED_JOB_KINDS,
	CAP_CACHE_FILE,
	CAP_CACHE_TTL_SEC,
	JOB_START_LOCK_DIR,
	JOB_START_LOCK_STALE_SEC,
	acquire_job_start_lock,
	release_job_start_lock,
	get_cached_capabilities,
	invalidate_capabilities_cache,
	job_path,
	job_pid_path,
	is_terminal_job_status,
	write_job,
	read_job,
	find_latest_job,
	prune_completed_jobs
};
