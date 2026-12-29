#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Safe Apply & Automatic Rollback Manager
// Reuses RouteX doctor.backup.manager for verified MD5 config backups.

let fs = require("fs");
let uci = require("uci");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");
let measurement = require("dpi_lab.measurement");
let backup_mgr = require("doctor.backup.manager");
let doctor_common = require("doctor.lib.common");

const ROUTEX_CONFIG_PATH = getenv("ROUTEX_CONFIG") || "/etc/config/routex";
const ROUTEX_BIN = getenv("ROUTEX_BIN") || "/usr/bin/routex";
const RESTORE_POINTS_FILE = common.BACKUP_DIR + "/restore_points.json";
const RECOVERY_LOCK_DIR = common.RUN_DIR + "/recovery_op.lock";
const DOCTOR_BACKUP_DIR = doctor_common.DOCTOR_BACKUP_DIR;

function load_restore_points() {
	let data = common.read_json_file(RESTORE_POINTS_FILE);
	return type(data) == "array" ? data : [];
}

function save_restore_points(list) {
	common.ensure_lab_dirs();
	let items = type(list) == "array" ? list : [];
	if (length(items) > 20)
		items = slice(items, 0, 20);
	return common.write_json_atomic(RESTORE_POINTS_FILE, items);
}

function acquire_recovery_lock(op_name) {
	common.ensure_lab_dirs();
	let rc = common.capture_cmd("mkdir " + common.shell_quote(RECOVERY_LOCK_DIR) + " 2>/dev/null");
	if (rc.code != 0) {
		let info = common.read_json_file(RECOVERY_LOCK_DIR + "/owner.json");
		let alive = false;
		if (info && info.pid && common.is_pid_alive(info.pid)) {
			if (!info.starttime || common.get_pid_starttime(info.pid) == common.as_string(info.starttime))
				alive = true;
		}
		if (alive)
			return { ok: false, error: "recovery_busy", message: "Another safe_apply or rollback operation is already in progress" };
		// Stale lock recovery
		common.capture_cmd("rm -rf " + common.shell_quote(RECOVERY_LOCK_DIR));
		rc = common.capture_cmd("mkdir " + common.shell_quote(RECOVERY_LOCK_DIR) + " 2>/dev/null");
		if (rc.code != 0)
			return { ok: false, error: "recovery_busy", message: "Another safe_apply or rollback operation is already in progress" };
	}
	let pid = int(fs.readlink("/proc/self") || 0);
	common.write_json_atomic(RECOVERY_LOCK_DIR + "/owner.json", {
		pid,
		starttime: common.get_pid_starttime(pid),
		op: common.as_string(op_name || "recovery"),
		ts: time()
	});
	return { ok: true };
}

function release_recovery_lock() {
	if (fs.stat(RECOVERY_LOCK_DIR) != null)
		common.capture_cmd("rm -rf " + common.shell_quote(RECOVERY_LOCK_DIR));
}

function cleanup_stale_lock() {
	if (fs.stat(RECOVERY_LOCK_DIR) == null)
		return true;
	let info = common.read_json_file(RECOVERY_LOCK_DIR + "/owner.json");
	if (info && info.pid && common.is_pid_alive(info.pid)) {
		if (!info.starttime || common.get_pid_starttime(info.pid) == common.as_string(info.starttime))
			return false;
	}
	release_recovery_lock();
	return true;
}

function verify_backup_integrity(backup_id, expected_component) {
	if (!common.valid_id(backup_id) || index(backup_id, "..") >= 0 || index(backup_id, "/") >= 0)
		return { ok: false, error: "invalid_backup_id", message: "Invalid or missing backup_id" };

	if (expected_component && length(expected_component) > 0) {
		let pts = load_restore_points();
		for (let i = 0; i < length(pts); i++) {
			if (pts[i].backup_id == backup_id && pts[i].component && pts[i].component != expected_component) {
				return {
					ok: false,
					error: "component_mismatch",
					message: "Backup belongs to component '" + pts[i].component + "', not '" + expected_component + "'"
				};
			}
		}
	}

	let dir = DOCTOR_BACKUP_DIR + "/" + backup_id;
	let manifest = common.read_json_file(dir + "/manifest.json");
	if (type(manifest) != "object" || type(manifest.files) != "array" || length(manifest.files) == 0)
		return { ok: false, error: "backup_not_found", message: "Backup manifest not found or corrupted" };
	if (manifest.schema != null && int(manifest.schema) != 1)
		return { ok: false, error: "incompatible_backup_version", message: "Unsupported backup schema version" };

	for (let entry in manifest.files) {
		if (type(entry) != "object" || entry.path != ROUTEX_CONFIG_PATH) {
			return {
				ok: false,
				error: "forbidden_restore_target",
				message: "Backup targets disallowed file path"
			};
		}
		if (entry.existed) {
			let bf = common.as_string(entry.backup_file);
			if (!bf || index(bf, "..") >= 0 || index(bf, "/") >= 0)
				return { ok: false, error: "backup_corrupted", message: "Invalid backup payload filename" };
			let payload = fs.readfile(dir + "/" + bf);
			if (payload == null)
				return { ok: false, error: "backup_corrupted", message: "Missing backup payload file" };
			if (entry.size != null && length(payload) != int(entry.size))
				return { ok: false, error: "backup_corrupted", message: "Backup payload size mismatch" };
			if (entry.md5 && length(entry.md5) == 32) {
				let md = common.capture_cmd("md5sum " + common.shell_quote(dir + "/" + bf));
				let actual = md.code == 0 ? substr(common.trim_str(md.out), 0, 32) : "";
				if (actual != "" && actual != entry.md5)
					return { ok: false, error: "backup_corrupted", message: "Backup MD5 checksum mismatch" };
			}
		}
	}
	return { ok: true, manifest };
}

const SERVICE_COMMUNITY_LISTS = {
	youtube: [ "youtube" ],
	discord: [ "discord" ],
	telegram: [ "telegram" ],
	instagram: [ "meta" ],
	facebook: [ "meta" ],
	x: [ "twitter" ]
};

// Find or create a dedicated per-service UCI section in /etc/config/routex
function ensure_service_section(service_obj, component) {
	if (!service_obj || !common.valid_id(service_obj.id))
		return null;
	let sec_name = "dpi_lab_" + replace(service_obj.id, /[^A-Za-z0-9_]/g, "_");
	let cur = uci.cursor();
	if (cur.get("routex", sec_name) != "section") {
		cur.set("routex", sec_name, "section");
		cur.set("routex", sec_name, "label", "DPI Lab: " + (service_obj.name || service_obj.id));
		cur.set("routex", sec_name, "enabled", "1");
		let cl = SERVICE_COMMUNITY_LISTS[service_obj.id];
		if (type(cl) == "array" && length(cl) > 0)
			cur.set("routex", sec_name, "community_lists", cl);
		else if (type(service_obj.domains) == "array" && length(service_obj.domains) > 0)
			cur.set("routex", sec_name, "user_domains", service_obj.domains);
	}
	cur.set("routex", sec_name, "action", component);
	cur.commit("routex");
	return sec_name;
}

// Find target UCI section in /etc/config/routex for a given component (zapret or zapret2)
function find_component_section(component) {
	let cur = uci.cursor();
	let found = null;
	cur.foreach("routex", "section", function(s) {
		if (found) return;
		if (s.action == component)
			found = s[".name"];
	});
	return found;
}

// Perform automatic or manual rollback to a backup ID
function rollback_to_backup(backup_id, reason, opts) {
	let o = type(opts) == "object" ? opts : {};
	let expected_component = o.component ? common.as_string(o.component) : "";
	let is_internal = o._internal === true;

	let chk = verify_backup_integrity(backup_id, expected_component);
	if (!chk.ok)
		return chk;

	if (!is_internal) {
		let lk = acquire_recovery_lock("rollback:" + backup_id);
		if (!lk.ok)
			return lk;
	}

	let res_out;
	try {
		common.append_lab_log("recovery", "Starting rollback to backup " + backup_id + " (" + common.as_string(reason) + ")");
		let res = backup_mgr.rollback_backup(backup_id);
		if (!res || !res.success) {
			common.append_lab_log("recovery", "CRITICAL: Backup restore failed: " + common.as_string(res && res.error));
			res_out = { ok: false, error: "restore_failed", detail: res };
		} else {
			let reload = common.capture_cmd(common.shell_quote(ROUTEX_BIN) + " reload");
			sleep(1000);
			let net = measurement.check_internet_connectivity();
			common.append_lab_log("recovery", sprintf("Rollback complete (reload_code=%d, internet_ok=%s)", reload.code, net.ok ? "true" : "false"));
			res_out = {
				ok: true,
				backup_id,
				reason: common.as_string(reason),
				reload_code: reload.code,
				internet_restored: net.ok
			};
		}
	} catch (e) {
		common.append_lab_log("recovery", "Rollback exception: " + common.as_string(e));
		res_out = { ok: false, error: "rollback_exception", message: common.as_string(e) };
	}
	if (!is_internal)
		release_recovery_lock();
	return res_out;
}

function validate_component_strategy_compat(component, strategy_opt) {
	let s = common.trim_str(strategy_opt);
	if (length(s) == 0)
		return { ok: false, error: "invalid_strategy", message: "Strategy options cannot be empty" };
	if (match(s, /[;&|`$<>()\\\n\r]/) != null)
		return { ok: false, error: "invalid_strategy", message: "Strategy contains disallowed shell characters" };
	if (component == "zapret" && (index(s, "--lua-desync") >= 0 || index(s, "--payload=") >= 0))
		return { ok: false, error: "incompatible_strategy", message: "Zapret2 (--lua-desync/--payload) options are incompatible with zapret (nfqws)" };
	if (component == "zapret2" && index(s, "--dpi-desync") >= 0)
		return { ok: false, error: "incompatible_strategy", message: "Zapret1 (--dpi-desync) options are incompatible with zapret2 (nfqws2)" };
	return { ok: true };
}

// Safe Apply: validate -> lock -> backup -> apply atomically -> verify -> auto-rollback on failure
function safe_apply(opts) {
	let component = common.as_string(opts.component);
	let strategy_opt = common.as_string(opts.strategy_opt);
	let strategy_id = common.as_string(opts.strategy_id);
	let service_obj = opts.service;
	let target_section = common.as_string(opts.section_name);

	// 1. Validate component & strategy before acquiring lock or mutating anything
	let comp = sandbox.get_component_info(component);
	if (!comp || !comp.installed)
		return { ok: false, error: "component_not_installed", message: (comp && comp.reason) || (component + " is not installed") };

	let compat = validate_component_strategy_compat(component, strategy_opt);
	if (!compat.ok)
		return compat;

	if (comp.validator && type(comp.validator.validate_strategy) == "function") {
		let v = comp.validator.validate_strategy(comp.validator_kind, strategy_opt);
		if (v && v.valid === false)
			return { ok: false, error: "invalid_strategy", message: v.error || "Invalid strategy syntax" };
	}

	let lk = acquire_recovery_lock("safe_apply:" + component + ":" + strategy_id);
	if (!lk.ok)
		return lk;

	let result_obj;
	try {
		// 2. Create verified MD5 backup BEFORE any UCI modification (even per-service section creation!)
		let bak = backup_mgr.create_backup([ ROUTEX_CONFIG_PATH ], "dpi_lab_safe_apply:" + component + ":" + strategy_id);
		if (!bak || !bak.success) {
			result_obj = {
				ok: false,
				error: bak && bak.error == "insufficient_space" ? "insufficient_space" : "backup_failed",
				rolled_back: false,
				message: "Failed to create restore point before applying: " + common.as_string(bak && bak.error)
			};
		} else {
			// 3. Find, create (per-service), or validate target UCI section
			let section_created = false;
			if (length(target_section) == 0 && service_obj && opts.create_per_service === true) {
				target_section = ensure_service_section(service_obj, component) || "";
				section_created = length(target_section) > 0;
			}
			if (length(target_section) == 0)
				target_section = find_component_section(component) || "";
			if (length(target_section) == 0 || !match(target_section, /^[A-Za-z0-9_]+$/)) {
				if (section_created)
					rollback_to_backup(bak.id, "no_target_section", { _internal: true });
				result_obj = {
					ok: false,
					error: "no_target_section",
					rolled_back: section_created,
					message: "No RouteX section configured with action='" + component + "'. Create a section first."
				};
			} else {
				let verify_cur = uci.cursor();
				if (verify_cur.get("routex", target_section) != "section") {
					if (section_created)
						rollback_to_backup(bak.id, "no_target_section", { _internal: true });
					result_obj = {
						ok: false,
						error: "no_target_section",
						rolled_back: section_created,
						message: "Target UCI section '" + target_section + "' does not exist."
					};
				} else {
					let rp = {
						backup_id: bak.id,
						created_at: time(),
						created_at_iso: common.now_iso(),
						component,
						section: target_section,
						strategy_id,
						service_id: service_obj ? service_obj.id : ""
					};
					let points = load_restore_points();
					unshift(points, rp);
					if (!save_restore_points(points)) {
						let rb = rollback_to_backup(bak.id, "restore_point_write_failed", { _internal: true });
						result_obj = { ok: false, error: "storage_write_failed", rolled_back: true, rollback: rb };
					} else {
						// 4. Apply new strategy to UCI atomically
						let opt_name = component == "zapret2" ? "nfqws2_opt" : "nfqws_opt";
						let cur = uci.cursor();
						cur.set("routex", target_section, opt_name, strategy_opt);
						let committed = cur.commit("routex");
						if (!committed) {
							let rb = rollback_to_backup(bak.id, "uci_commit_failed", { _internal: true });
							result_obj = { ok: false, error: "uci_commit_failed", rolled_back: true, rollback: rb };
						} else {
							// 5. Reload RouteX
							let reload = common.capture_cmd(common.shell_quote(ROUTEX_BIN) + " reload");
							if (reload.code != 0) {
								let rb = rollback_to_backup(bak.id, "routex_reload_failed", { _internal: true });
								result_obj = {
									ok: false,
									error: "reload_failed",
									message: "RouteX reload failed after apply; automatically rolled back.",
									rolled_back: true,
									rollback: rb
								};
							} else {
								sleep(1200);
								// 6. Post-apply verification: general internet + target service
								let net = measurement.check_internet_connectivity();
								if (!net.ok) {
									let rb = rollback_to_backup(bak.id, "internet_connectivity_lost", { _internal: true });
									result_obj = {
										ok: false,
										error: "connectivity_lost",
										message: "Internet connectivity check failed after apply; automatically rolled back.",
										rolled_back: true,
										rollback: rb
									};
								} else {
									let svc_ok = true;
									let svc_check = null;
									if (service_obj) {
										svc_check = measurement.measure_service(service_obj, { repeats: 2 });
										svc_ok = svc_check.available === true;
									}
									if (!svc_ok) {
										let rb = rollback_to_backup(bak.id, "service_verification_failed:" + (service_obj ? service_obj.id : ""), { _internal: true });
										result_obj = {
											ok: false,
											error: "service_check_failed",
											message: "Target service verification failed after apply; automatically rolled back.",
											rolled_back: true,
											rollback: rb,
											verification: svc_check
										};
									} else {
										common.append_lab_log("recovery", sprintf("Safe apply succeeded: component=%s section=%s strategy=%s backup=%s", component, target_section, strategy_id, bak.id));
										result_obj = {
											ok: true,
											applied: true,
											rolled_back: false,
											backup_id: bak.id,
											component,
											section: target_section,
											strategy_id,
											verification: svc_check
										};
									}
								}
							}
						}
					}
				}
			}
		}
	} catch (e) {
		common.append_lab_log("recovery", "Safe apply exception: " + common.as_string(e));
		result_obj = { ok: false, error: "safe_apply_exception", message: common.as_string(e), rolled_back: false };
	}
	release_recovery_lock();
	return result_obj;
}

return {
	load_restore_points,
	ensure_service_section,
	find_component_section,
	verify_backup_integrity,
	cleanup_stale_lock,
	rollback_to_backup,
	safe_apply
};
