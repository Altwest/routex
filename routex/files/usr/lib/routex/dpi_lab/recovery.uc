#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Safe Apply & Automatic Rollback Manager
// Reuses RouteX doctor.backup.manager for verified MD5 config backups.

let fs = require("fs");
let uci = require("uci");
let common = require("dpi_lab.common");
let sandbox = require("dpi_lab.sandbox");
let measurement = require("dpi_lab.measurement");
let backup_mgr = require("doctor.backup.manager");

const ROUTEX_CONFIG_PATH = getenv("ROUTEX_CONFIG") || "/etc/config/routex";
const ROUTEX_BIN = getenv("ROUTEX_BIN") || "/usr/bin/routex";
const RESTORE_POINTS_FILE = common.BACKUP_DIR + "/restore_points.json";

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
function rollback_to_backup(backup_id, reason) {
	if (!common.valid_id(backup_id))
		return { ok: false, error: "invalid_backup_id", message: "Invalid or missing backup_id" };
	common.append_lab_log("recovery", "Starting rollback to backup " + backup_id + " (" + common.as_string(reason) + ")");
	let res = backup_mgr.rollback_backup(backup_id);
	if (!res || !res.success) {
		common.append_lab_log("recovery", "CRITICAL: Backup restore failed: " + common.as_string(res && res.error));
		return { ok: false, error: "restore_failed", detail: res };
	}

	let reload = common.capture_cmd(common.shell_quote(ROUTEX_BIN) + " reload");
	sleep(1000);
	let net = measurement.check_internet_connectivity();
	common.append_lab_log("recovery", sprintf("Rollback complete (reload_code=%d, internet_ok=%s)", reload.code, net.ok ? "true" : "false"));

	return {
		ok: true,
		backup_id,
		reason: common.as_string(reason),
		reload_code: reload.code,
		internet_restored: net.ok
	};
}

// Safe Apply: validate -> backup -> apply atomically -> verify -> auto-rollback on failure
function safe_apply(opts) {
	let component = common.as_string(opts.component);
	let strategy_opt = common.as_string(opts.strategy_opt);
	let strategy_id = common.as_string(opts.strategy_id);
	let service_obj = opts.service;
	let target_section = common.as_string(opts.section_name);

	// 1. Validate component & strategy
	let comp = sandbox.get_component_info(component);
	if (!comp || !comp.installed)
		return { ok: false, error: "component_not_installed", message: component + " is not installed" };

	if (comp.validator && type(comp.validator.validate_strategy) == "function") {
		let v = comp.validator.validate_strategy(comp.validator_kind, strategy_opt);
		if (v && v.valid === false)
			return { ok: false, error: "invalid_strategy", message: v.error || "Invalid strategy syntax" };
	}

	// 2. Create verified MD5 backup BEFORE any UCI modification (even per-service section creation!)
	let bak = backup_mgr.create_backup([ ROUTEX_CONFIG_PATH ], "dpi_lab_safe_apply:" + component + ":" + strategy_id);
	if (!bak || !bak.success) {
		return {
			ok: false,
			error: "backup_failed",
			message: "Failed to create restore point before applying: " + common.as_string(bak && bak.error)
		};
	}

	// 3. Find, create (per-service), or validate target UCI section
	if (length(target_section) == 0 && service_obj && opts.create_per_service === true)
		target_section = ensure_service_section(service_obj, component) || "";
	if (length(target_section) == 0)
		target_section = find_component_section(component) || "";
	if (length(target_section) == 0 || !match(target_section, /^[A-Za-z0-9_]+$/)) {
		return {
			ok: false,
			error: "no_target_section",
			message: "No RouteX section configured with action='" + component + "'. Create a section first."
		};
	}
	let verify_cur = uci.cursor();
	if (verify_cur.get("routex", target_section) != "section") {
		return {
			ok: false,
			error: "no_target_section",
			message: "Target UCI section '" + target_section + "' does not exist."
		};
	}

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
	save_restore_points(points);

	// 4. Apply new strategy to UCI atomically
	let opt_name = component == "zapret2" ? "nfqws2_opt" : "nfqws_opt";
	let cur = uci.cursor();
	cur.set("routex", target_section, opt_name, strategy_opt);
	let committed = cur.commit("routex");
	if (!committed) {
		let rb = rollback_to_backup(bak.id, "uci_commit_failed");
		return { ok: false, error: "uci_commit_failed", rolled_back: true, rollback: rb };
	}

	// 5. Reload RouteX
	let reload = common.capture_cmd(common.shell_quote(ROUTEX_BIN) + " reload");
	if (reload.code != 0) {
		let rb = rollback_to_backup(bak.id, "routex_reload_failed");
		return {
			ok: false,
			error: "reload_failed",
			message: "RouteX reload failed after apply; automatically rolled back.",
			rolled_back: true,
			rollback: rb
		};
	}

	sleep(1200);

	// 6. Post-apply verification: general internet + target service
	let net = measurement.check_internet_connectivity();
	if (!net.ok) {
		let rb = rollback_to_backup(bak.id, "internet_connectivity_lost");
		return {
			ok: false,
			error: "connectivity_lost",
			message: "Internet connectivity check failed after apply; automatically rolled back.",
			rolled_back: true,
			rollback: rb
		};
	}

	let svc_ok = true;
	let svc_check = null;
	if (service_obj) {
		svc_check = measurement.measure_service(service_obj, { repeats: 2 });
		svc_ok = svc_check.available === true;
	}

	if (!svc_ok) {
		let rb = rollback_to_backup(bak.id, "service_verification_failed:" + (service_obj ? service_obj.id : ""));
		return {
			ok: false,
			error: "service_check_failed",
			message: "Target service verification failed after apply; automatically rolled back.",
			rolled_back: true,
			rollback: rb,
			verification: svc_check
		};
	}

	common.append_lab_log("recovery", sprintf("Safe apply succeeded: component=%s section=%s strategy=%s backup=%s", component, target_section, strategy_id, bak.id));
	return {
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

return {
	load_restore_points,
	ensure_service_section,
	find_component_section,
	rollback_to_backup,
	safe_apply
};
