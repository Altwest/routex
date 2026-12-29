#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Sandbox Engine (Isolated Testing Environment)
// Guarantees read-only protection of main RouteX config, isolated nftables table,
// isolated temporary nfqws/nfqws2 instances, lifecycle state machine, and guaranteed cleanup.

let fs = require("fs");
let common = require("dpi_lab.common");
let ipv6 = require("dpi_lab.ipv6");
let zapret_common = require("providers.zapret.common");
let zapret2_common = require("providers.zapret2.common");

const ACTIVE_LOCK_FILE = common.RUN_DIR + "/sandbox_active.json";
const DEFAULT_TIMEOUT_SEC = 25;

// Allowed lifecycle transitions (per spec 2.4)
const TRANSITIONS = {
	created: [ "validating", "cleaning" ],
	validating: [ "prepared", "rejected", "cleaning" ],
	prepared: [ "running", "failed", "cancelled", "cleaning" ],
	running: [ "measuring", "failed", "cancelled", "cleaning" ],
	measuring: [ "completed", "failed", "cancelled", "cleaning" ],
	completed: [ "cleaning" ],
	failed: [ "cleaning" ],
	cancelled: [ "cleaning" ],
	rejected: [ "cleaning" ],
	cleaning: [ "archived" ],
	archived: []
};

let _host_arch_cache = null;

function get_host_arch() {
	if (_host_arch_cache != null)
		return _host_arch_cache;
	let r = common.capture_cmd("uname -m");
	_host_arch_cache = common.trim_str(r.out || "");
	return _host_arch_cache;
}

function expected_elf_machine(arch) {
	if (arch == "x86_64" || arch == "amd64") return 62;       // EM_X86_64
	if (arch == "aarch64" || arch == "arm64") return 183;     // EM_AARCH64
	if (match(arch, /^arm/)) return 40;                       // EM_ARM
	if (match(arch, /^mips/)) return 8;                       // EM_MIPS
	if (arch == "riscv64" || arch == "riscv32") return 243;   // EM_RISCV
	if (arch == "i386" || arch == "i686") return 3;           // EM_386
	return null;
}

function check_binary_runnable(bin) {
	if (!bin || fs.stat(bin) == null)
		return { ok: false, incompatible: false, reason: "Binary not installed" };
	let st = fs.stat(bin);
	if (!st || st.type != "file")
		return { ok: false, incompatible: true, reason: "Binary path is not a regular file" };
	if ((st.perm && (st.perm.user_exec || st.perm.group_exec || st.perm.other_exec)) == false)
		return { ok: false, incompatible: true, reason: "Binary is not executable" };

	// Inspect ELF header without executing the binary (zero fork overhead, prevents running wrong-arch ELF)
	let f = fs.open(bin, "r");
	if (f) {
		let hdr = f.read(20);
		f.close();
		if (hdr && length(hdr) >= 20 &&
		    ord(hdr, 0) == 0x7f && ord(hdr, 1) == 0x45 && ord(hdr, 2) == 0x4c && ord(hdr, 3) == 0x46) {
			let ei_data = ord(hdr, 5); // 1 = little-endian, 2 = big-endian
			let e_machine = ei_data == 2
				? ((ord(hdr, 18) << 8) | ord(hdr, 19))
				: (ord(hdr, 18) | (ord(hdr, 19) << 8));
			let host_arch = get_host_arch();
			let exp = expected_elf_machine(host_arch);
			if (exp != null && e_machine != exp) {
				return {
					ok: false,
					incompatible: true,
					reason: sprintf("Incompatible ELF architecture (e_machine=%d, expected %d for %s)", e_machine, exp, host_arch)
				};
			}
		}
	}
	return { ok: true, incompatible: false, reason: null };
}

function get_component_info(component) {
	if (component == "zapret") {
		let cfg = zapret_common.config();
		let bin = fs.stat(cfg.binary) != null ? cfg.binary : (fs.stat(cfg.provider_bin) != null ? cfg.provider_bin : null);
		let chk = check_binary_runnable(bin);
		return {
			component: "zapret",
			binary_name: "nfqws",
			validator_kind: "nfqws",
			binary: bin || cfg.binary,
			installed: chk.ok,
			runnable: chk.ok,
			arch_incompatible: chk.incompatible,
			reason: chk.reason,
			queue_num: common.SANDBOX_QUEUE_ZAPRET,
			fwmark: common.SANDBOX_FWMARK_ZAPRET,
			base_args: cfg.base_args || [ "--dpi-desync-fwmark=" + common.SANDBOX_FWMARK_ZAPRET ],
			validator: zapret_common.validator()
		};
	}
	if (component == "zapret2") {
		let cfg = zapret2_common.config();
		let bin = fs.stat(cfg.binary) != null ? cfg.binary : (fs.stat(cfg.provider_bin) != null ? cfg.provider_bin : null);
		let chk = check_binary_runnable(bin);
		return {
			component: "zapret2",
			binary_name: "nfqws2",
			validator_kind: "nfqws2",
			binary: bin || cfg.binary,
			installed: chk.ok,
			runnable: chk.ok,
			arch_incompatible: chk.incompatible,
			reason: chk.reason,
			queue_num: common.SANDBOX_QUEUE_ZAPRET2,
			fwmark: common.SANDBOX_FWMARK_ZAPRET2,
			base_args: cfg.base_args || [ "--fwmark=" + common.SANDBOX_FWMARK_ZAPRET2 ],
			validator: zapret2_common.validator()
		};
	}
	return null;
}

function session_dir(session_id) {
	return common.SANDBOX_ROOT + "/" + session_id;
}

function session_state_path(session_id) {
	return session_dir(session_id) + "/state.json";
}

function is_valid_session(session) {
	return type(session) == "object" && common.valid_id(session.id) && type(session.state) == "string";
}

function transition(session, next_state, reason) {
	if (!is_valid_session(session))
		return false;
	let allowed = TRANSITIONS[session.state] || [];
	if (index(allowed, next_state) < 0 && next_state != "cleaning") {
		common.append_lab_log(session.id, sprintf("Invalid state transition %s -> %s", session.state, next_state));
		return false;
	}
	session.state = next_state;
	session.updated_at = time();
	if (reason)
		session.reason = common.as_string(reason);
	push(session.history, { state: next_state, ts: time(), reason: reason || "" });
	common.write_json_atomic(session_state_path(session.id), session);
	return true;
}

function is_cleanup_dirty() {
	return fs.stat(common.CLEANUP_LOCK_FILE) != null;
}

function mark_cleanup_dirty(reason) {
	common.ensure_lab_dirs();
	fs.writefile(common.CLEANUP_LOCK_FILE, common.now_iso() + " " + common.as_string(reason) + "\n");
}

function clear_cleanup_dirty() {
	if (fs.stat(common.CLEANUP_LOCK_FILE) != null)
		fs.unlink(common.CLEANUP_LOCK_FILE);
}

// Check if another sandbox session is currently running
function get_active_session() {
	let active = common.read_json_file(ACTIVE_LOCK_FILE);
	if (!active || !common.valid_id(active.id))
		return null;
	if (active.owner_pid && common.is_pid_alive(active.owner_pid)) {
		if (active.owner_starttime != null && common.as_string(active.owner_starttime) != "") {
			let actual_st = common.get_pid_starttime(active.owner_pid);
			if (!actual_st || actual_st != common.as_string(active.owner_starttime))
				return null;
		}
		return active;
	}
	// Stale lock
	return null;
}

// Safe nftables sandbox teardown — NEVER touches RouteXTable!
function teardown_nft_sandbox() {
	if (!common.cmd_exists("nft"))
		return { ok: true, skipped: true };
	let chk = common.capture_cmd("nft list table inet " + common.NFT_SANDBOX_TABLE);
	if (chk.code != 0)
		return { ok: true, existed: false };
	let del = common.capture_cmd("nft delete table inet " + common.NFT_SANDBOX_TABLE);
	return { ok: del.code == 0, error: del.code == 0 ? null : common.trim_str(del.out) };
}

// Install isolated nftables table targeting ONLY specific test IPs (separate IPv4 and IPv6 sets)
function setup_nft_sandbox(target_ips, queue_num, fwmark, opts) {
	if (!common.cmd_exists("nft"))
		return { ok: false, error: "nftables (nft) is not available" };

	teardown_nft_sandbox();

	let o = type(opts) == "object" ? opts : {};
	let all_input = [];
	for (let ip in (target_ips || []))
		push(all_input, ip);
	for (let ip in (o.target_ipv6_ips || []))
		push(all_input, ip);

	let split_res = ipv6.split_ips_by_family(all_input);
	let valid_v4 = split_res.ipv4;
	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();
	let valid_v6 = (ipv6_cap && ipv6_cap.supported === true) ? split_res.ipv6 : [];

	if (length(valid_v4) == 0 && length(valid_v6) == 0)
		return { ok: false, error: "No valid target addresses for isolated sandbox" };

	let rules = [ "table inet " + common.NFT_SANDBOX_TABLE + " {" ];
	if (length(valid_v4) > 0) {
		push(rules, "\tset lab_targets_v4 {");
		push(rules, "\t\ttype ipv4_addr");
		push(rules, "\t\telements = { " + join(", ", valid_v4) + " }");
		push(rules, "\t}");
	}
	if (length(valid_v6) > 0) {
		push(rules, "\tset lab_targets_v6 {");
		push(rules, "\t\ttype ipv6_addr");
		push(rules, "\t\telements = { " + join(", ", valid_v6) + " }");
		push(rules, "\t}");
	}
	push(rules, "\tchain output {");
	push(rules, "\t\ttype filter hook output priority mangle - 5; policy accept;");
	push(rules, "\t\tmark and " + fwmark + " == " + fwmark + " return");
	if (length(valid_v4) > 0) {
		push(rules, "\t\tip daddr @lab_targets_v4 tcp dport { 80, 443, 2053, 2083, 2087, 2096, 8443 } meta mark set mark or " + common.SANDBOX_BYPASS_MARK + " queue num " + queue_num + " bypass");
		push(rules, "\t\tip daddr @lab_targets_v4 udp dport 443 meta mark set mark or " + common.SANDBOX_BYPASS_MARK + " queue num " + queue_num + " bypass");
	}
	if (length(valid_v6) > 0) {
		push(rules, "\t\tip6 daddr @lab_targets_v6 tcp dport { 80, 443, 2053, 2083, 2087, 2096, 8443 } meta mark set mark or " + common.SANDBOX_BYPASS_MARK + " queue num " + queue_num + " bypass");
		push(rules, "\t\tip6 daddr @lab_targets_v6 udp dport 443 meta mark set mark or " + common.SANDBOX_BYPASS_MARK + " queue num " + queue_num + " bypass");
	}
	push(rules, "\t}");
	push(rules, "}");

	let script_path = common.SANDBOX_ROOT + "/nft_sandbox." + common.current_pid() + ".nft";
	fs.writefile(script_path, join("\n", rules) + "\n");
	let res = common.capture_cmd("nft -f " + common.shell_quote(script_path));
	fs.unlink(script_path);
	if (res.code != 0) {
		teardown_nft_sandbox();
		return { ok: false, error: "Failed to apply isolated nftables sandbox: " + common.trim_str(res.out) };
	}
	return {
		ok: true,
		table: common.NFT_SANDBOX_TABLE,
		queue_num,
		targets: valid_v4,
		targets_v4: valid_v4,
		targets_v6: valid_v6,
		ipv4_active: length(valid_v4) > 0,
		ipv6_active: length(valid_v6) > 0
	};
}

function kill_process_safe(pid, expected) {
	let p = int(pid || 0);
	if (p <= 1 || !common.is_pid_alive(p))
		return true;
	if (!common.is_dpi_lab_sandbox_child_pid(p, expected))
		return true;
	common.capture_cmd("kill -TERM " + p);
	for (let i = 0; i < 10; i++) {
		if (!common.is_dpi_lab_sandbox_child_pid(p, expected))
			return true;
		sleep(100);
	}
	if (common.is_dpi_lab_sandbox_child_pid(p, expected))
		common.capture_cmd("kill -KILL " + p);
	for (let i = 0; i < 10; i++) {
		if (!common.is_dpi_lab_sandbox_child_pid(p, expected))
			return true;
		sleep(50);
	}
	return !common.is_dpi_lab_sandbox_child_pid(p, expected);
}

// Create a new isolated sandbox session
function create_session(opts) {
	common.ensure_lab_dirs();

	if (is_cleanup_dirty()) {
		return {
			ok: false,
			error: "sandbox_cleanup_dirty",
			message: "Previous sandbox cleanup did not complete cleanly. Run cleanup before starting a new test."
		};
	}

	let active = get_active_session();
	if (active) {
		return {
			ok: false,
			error: "sandbox_busy",
			message: "Another sandbox session (" + active.id + ") is already running."
		};
	}

	let guard = common.check_resource_guard(opts.settings);
	if (!guard.ok) {
		return {
			ok: false,
			error: guard.reason,
			message: guard.message,
			resources: guard.resources
		};
	}

	let stamp = clock();
	let sid = sprintf("sbx_%d_%04d", int(stamp[0]), int(stamp[1] / 100000));
	let sdir = session_dir(sid);
	common.ensure_dir(sdir);

	let owner_pid = common.current_pid();
	let owner_starttime = common.get_pid_starttime(owner_pid);

	let all_targets = [];
	for (let ip in (opts.target_ips || []))
		push(all_targets, ip);
	for (let ip in (opts.target_ipv6_ips || []))
		push(all_targets, ip);
	let split_targets = ipv6.split_ips_by_family(all_targets);

	let session = {
		id: sid,
		component: common.as_string(opts.component),
		service: common.as_string(opts.service),
		strategy_id: common.as_string(opts.strategy_id),
		strategy_opt: common.as_string(opts.strategy_opt),
		target_ips: split_targets.ipv4,
		target_ipv4_ips: split_targets.ipv4,
		target_ipv6_ips: split_targets.ipv6,
		timeout_sec: int(opts.timeout_sec || DEFAULT_TIMEOUT_SEC),
		state: "created",
		owner_pid,
		owner_starttime,
		child_pid: 0,
		child_starttime: null,
		queue_num: 0,
		nft_active: false,
		ipv4_active: false,
		ipv6_active: false,
		created_at: time(),
		updated_at: time(),
		reason: "",
		history: [ { state: "created", ts: time(), reason: "" } ]
	};

	if (!common.write_json_atomic(session_state_path(sid), session) ||
		!common.write_json_atomic(ACTIVE_LOCK_FILE, {
			id: sid,
			owner_pid,
			owner_starttime,
			component: session.component,
			started_at: time()
		})) {
		return {
			ok: false,
			error: "storage_write_failed",
			message: "Failed to persist sandbox state (filesystem full or read-only)."
		};
	}
	common.append_lab_log(sid, sprintf("Session created: component=%s service=%s strategy=%s", session.component, session.service, session.strategy_id));
	return { ok: true, session };
}

function strategy_words(value) {
	value = replace(common.as_string(value), /[\t\r\n]/g, " ");
	value = replace(value, / +/g, " ");
	value = replace(value, /^ /, "");
	value = replace(value, / $/, "");
	return value == "" ? [] : split(value, " ");
}

function validate_strategy_opt_input(opt) {
	let s = common.trim_str(opt);
	if (s == "")
		return { ok: true, value: "" };
	if (length(s) > 512)
		return { ok: false, error: "invalid_strategy", message: "Strategy options exceed maximum length (512)" };
	if (match(s, /[;&|`$<>()#"'\\\n\r]/))
		return { ok: false, error: "invalid_strategy", message: "Strategy options contain disallowed shell characters" };
	return { ok: true, value: s };
}

// Validate component availability and strategy syntax
function validate_session(session) {
	if (!is_valid_session(session))
		return { ok: false, error: "invalid_session", message: "Invalid or missing sandbox session" };
	transition(session, "validating");

	let comp = get_component_info(session.component);
	if (!comp) {
		transition(session, "rejected", "Unsupported component: " + session.component);
		return { ok: false, error: "unsupported_component", message: session.reason };
	}

	if (!comp.installed) {
		transition(session, "rejected", comp.component + " binary (" + comp.binary + ") is not installed");
		return { ok: false, error: "component_not_installed", message: session.reason };
	}

	// Defense-in-depth: reject oversized strategy options and shell metacharacters before command line
	let sopt_chk = validate_strategy_opt_input(session.strategy_opt);
	if (!sopt_chk.ok) {
		transition(session, "rejected", sopt_chk.message);
		return { ok: false, error: sopt_chk.error, message: sopt_chk.message };
	}

	// Validate strategy using existing RouteX validator (no duplication!)
	if (comp.validator && type(comp.validator.validate_strategy) == "function") {
		let vres = comp.validator.validate_strategy(comp.validator_kind, session.strategy_opt);
		if (vres && vres.valid === false) {
			let msg = vres.error || vres.message || "Invalid strategy parameters";
			transition(session, "rejected", msg);
			return { ok: false, error: "invalid_strategy", message: msg };
		}
	}

	transition(session, "prepared");
	return { ok: true, comp };
}

// Start isolated nfqws / nfqws2 instance + isolated nftables rules
function start_session(session, comp) {
	if (!is_valid_session(session))
		return { ok: false, error: "invalid_session", message: "Invalid or missing sandbox session" };
	if (session.state != "prepared")
		return { ok: false, error: "invalid_state", message: "Session must be prepared before starting" };

	let nft_res = setup_nft_sandbox(session.target_ips, comp.queue_num, comp.fwmark, {
		target_ipv6_ips: session.target_ipv6_ips
	});
	if (!nft_res.ok) {
		transition(session, "failed", nft_res.error);
		return { ok: false, error: "nft_setup_failed", message: nft_res.error };
	}
	session.nft_active = true;
	session.ipv4_active = nft_res.ipv4_active === true;
	session.ipv6_active = nft_res.ipv6_active === true;

	let sdir = session_dir(session.id);
	let pid_file = sdir + "/child.pid";
	let log_file = sdir + "/child.log";
	let opt_file = sdir + "/strategy.opt";
	fs.writefile(opt_file, session.strategy_opt + "\n");

	let args = [ common.shell_quote(comp.binary), common.shell_quote("--qnum=" + comp.queue_num) ];
	for (let ba in comp.base_args)
		push(args, common.shell_quote(ba));
	for (let word in strategy_words(session.strategy_opt))
		push(args, common.shell_quote(word));
	// Append strategy options safely (each token individually shell-quoted)
	let cmd = join(" ", args) + " >" + common.shell_quote(log_file) + " 2>&1 & echo $! > " + common.shell_quote(pid_file);

	let launch = common.capture_cmd(cmd);
	if (launch.code != 0) {
		teardown_nft_sandbox();
		session.nft_active = false;
		transition(session, "failed", "Failed to launch isolated " + comp.binary_name);
		return { ok: false, error: "launch_failed", message: session.reason };
	}

	sleep(200);
	let pid_raw = fs.readfile(pid_file);
	let child_pid = pid_raw ? int(common.trim_str(pid_raw)) : 0;
	if (child_pid <= 1 || !common.is_pid_alive(child_pid)) {
		let err_log = common.trim_str(fs.readfile(log_file) || "");
		teardown_nft_sandbox();
		session.nft_active = false;
		transition(session, "failed", comp.binary_name + " exited immediately: " + substr(err_log, 0, 200));
		return { ok: false, error: "process_exited", message: session.reason };
	}

	session.child_pid = child_pid;
	session.child_starttime = common.get_pid_starttime(child_pid);
	session.queue_num = comp.queue_num;
	transition(session, "running");
	common.append_lab_log(session.id, sprintf("Isolated %s started (pid=%d, qnum=%d)", comp.binary_name, child_pid, comp.queue_num));
	return { ok: true, child_pid };
}

function mark_measuring(session) {
	return transition(session, "measuring");
}

function mark_completed(session) {
	return transition(session, "completed");
}

function mark_failed(session, reason) {
	return transition(session, "failed", reason);
}

function mark_cancelled(session, reason) {
	return transition(session, "cancelled", reason || "Cancelled by user");
}

// Guaranteed cleanup of a single sandbox session
function cleanup_session(session) {
	if (!is_valid_session(session))
		return { ok: false, error: "invalid_session", message: "Invalid or missing sandbox session" };
	transition(session, "cleaning");
	let clean_ok = true;

	if (session.child_pid > 1) {
		let child_opts = {
			starttime: session.child_starttime,
			queue_num: session.queue_num
		};
		if (!kill_process_safe(session.child_pid, child_opts)) {
			clean_ok = false;
			common.append_lab_log(session.id, "Failed to kill child pid " + session.child_pid);
		}
		session.child_pid = 0;
		session.child_starttime = null;
	}

	let nft_res = teardown_nft_sandbox();
	if (!nft_res.ok) {
		clean_ok = false;
		common.append_lab_log(session.id, "Failed to remove nft sandbox table: " + common.as_string(nft_res.error));
	}
	session.nft_active = false;

	// Remove active lock if it belongs to this session
	let active = common.read_json_file(ACTIVE_LOCK_FILE);
	if (active && active.id == session.id)
		fs.unlink(ACTIVE_LOCK_FILE);

	// Remove temporary session files except archived state
	let sdir = session_dir(session.id);
	for (let f in [ "child.pid", "child.log", "strategy.opt" ]) {
		let p = sdir + "/" + f;
		if (fs.stat(p) != null)
			fs.unlink(p);
	}

	if (!clean_ok) {
		mark_cleanup_dirty("Session " + session.id + " cleanup incomplete");
		return { ok: false, error: "cleanup_failed" };
	}

	clear_cleanup_dirty();
	transition(session, "archived");
	common.append_lab_log(session.id, "Sandbox session cleaned and archived");

	// Prune archived sandbox dirs (keep last 10 and remove older than 1 hour) to keep /var/run tmpfs O(1)
	let old_cutoff = time() - 3600;
	let archived_dirs = [];
	for (let name in (fs.lsdir(common.SANDBOX_ROOT) || [])) {
		if (!match(name, /^sbx_/) || name == session.id) continue;
		let dpath = common.SANDBOX_ROOT + "/" + name;
		let dst = fs.stat(dpath);
		push(archived_dirs, { path: dpath, mtime: dst && dst.mtime ? int(dst.mtime) : 0 });
	}
	sort(archived_dirs, function(a, b) { return b.mtime - a.mtime; });
	for (let i = 0; i < length(archived_dirs); i++) {
		if (i >= 9 || (archived_dirs[i].mtime > 0 && archived_dirs[i].mtime < old_cutoff))
			common.capture_cmd("rm -rf " + common.shell_quote(archived_dirs[i].path));
	}

	// Prune archived sandbox logs (keep last 20) to prevent unbounded /var/run/routex/dpi-lab/logs growth
	let log_files = [];
	for (let name in (fs.lsdir(common.LOG_DIR) || [])) {
		if (!match(name, /^sbx_.*\.log$/)) continue;
		let lpath = common.LOG_DIR + "/" + name;
		let lst = fs.stat(lpath);
		push(log_files, { path: lpath, mtime: lst && lst.mtime ? int(lst.mtime) : 0 });
	}
	sort(log_files, function(a, b) { return b.mtime - a.mtime; });
	for (let i = 20; i < length(log_files); i++)
		fs.unlink(log_files[i].path);

	return { ok: true };
}

// Safe cleanup of DPI Lab diagnostic temp files (tr_err_*.tmp, mp_hdr_*.tmp, mp_err_*.tmp)
// Strictly limited to regular files inside common.RUN_DIR matching exact DPI Lab naming pattern.
function cleanup_diagnostic_temp_files() {
	let removed = 0;
	if (fs.stat(common.RUN_DIR) == null)
		return removed;
	let entries = fs.lsdir(common.RUN_DIR);
	if (!entries)
		return removed;
	for (let name in entries) {
		if (!match(name, /^(tr_err|mp_hdr|mp_err)_[0-9]+_[0-9]+\.tmp$/))
			continue;
		let full = common.RUN_DIR + "/" + name;
		let st = fs.lstat(full);
		if (st && st.type == "file") {
			if (fs.unlink(full))
				removed++;
		}
	}
	return removed;
}

// Emergency stop & stale resource cleanup (also called on router boot and RouteX stop)
function cleanup_all_stale() {
	let cleaned_pids = 0;
	let skipped_reused_pids = 0;
	let cleaned_dirs = 0;
	let cleaned_tmp_files = cleanup_diagnostic_temp_files();
	let all_killed = true;

	let entries = fs.stat(common.SANDBOX_ROOT) != null ? fs.lsdir(common.SANDBOX_ROOT) : null;
	if (entries) {
		for (let name in entries) {
			let sdir = common.SANDBOX_ROOT + "/" + name;
			if (match(name, /^nft_sandbox\..*\.nft$/)) {
				fs.unlink(sdir);
				continue;
			}
			let st = common.read_json_file(sdir + "/state.json");
			let seen_pids = {};
			if (st && st.child_pid > 1) {
				let p = int(st.child_pid);
				seen_pids["" + p] = true;
				let child_opts = {
					starttime: st.child_starttime,
					queue_num: st.queue_num
				};
				if (common.is_dpi_lab_sandbox_child_pid(p, child_opts)) {
					if (kill_process_safe(p, child_opts))
						cleaned_pids++;
					else
						all_killed = false;
				} else if (common.is_pid_alive(p)) {
					skipped_reused_pids++;
				}
			}
			let pid_raw = fs.readfile(sdir + "/child.pid");
			if (pid_raw) {
				let p = int(common.trim_str(pid_raw));
				if (p > 1 && !seen_pids["" + p]) {
					let child_opts = st ? { queue_num: st.queue_num } : {};
					if (common.is_dpi_lab_sandbox_child_pid(p, child_opts)) {
						if (kill_process_safe(p, child_opts))
							cleaned_pids++;
						else
							all_killed = false;
					} else if (common.is_pid_alive(p)) {
						skipped_reused_pids++;
					}
				}
			}
			if (match(name, /^sbx_/)) {
				common.capture_cmd("rm -rf " + common.shell_quote(sdir));
				cleaned_dirs++;
			}
		}
	}

	let nft_res = teardown_nft_sandbox();
	if (fs.stat(ACTIVE_LOCK_FILE) != null)
		fs.unlink(ACTIVE_LOCK_FILE);

	if (nft_res.ok && all_killed)
		clear_cleanup_dirty();
	else
		mark_cleanup_dirty(!nft_res.ok
			? "Failed to delete nft table during global cleanup"
			: "Failed to terminate one or more sandbox child processes during global cleanup");

	return {
		ok: nft_res.ok && all_killed,
		cleaned_pids,
		skipped_reused_pids,
		cleaned_dirs,
		cleaned_tmp_files,
		nft_cleaned: nft_res.ok
	};
}

function get_sandbox_status() {
	let active = get_active_session();
	let zapret = get_component_info("zapret");
	let zapret2 = get_component_info("zapret2");
	return {
		active: active != null,
		active_session: active,
		cleanup_dirty: is_cleanup_dirty(),
		resources: common.get_system_resources(),
		components: {
			zapret: { installed: zapret.installed, binary: zapret.binary, arch_incompatible: zapret.arch_incompatible, reason: zapret.reason },
			zapret2: { installed: zapret2.installed, binary: zapret2.binary, arch_incompatible: zapret2.arch_incompatible, reason: zapret2.reason }
		}
	};
}

return {
	check_binary_runnable,
	validate_strategy_opt_input,
	get_component_info,
	get_active_session,
	is_cleanup_dirty,
	create_session,
	validate_session,
	start_session,
	mark_measuring,
	mark_completed,
	mark_failed,
	mark_cancelled,
	cleanup_session,
	cleanup_diagnostic_temp_files,
	cleanup_all_stale,
	get_sandbox_status
};
