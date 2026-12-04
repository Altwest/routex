#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");
let history_store = require("doctor.history.store");
let check_res = require("doctor.checks.resources");

function read_openwrt_release() {
	let raw = fs.readfile("/etc/openwrt_release") || "";
	let desc = "";
	for (let line in split(raw, "\n")) {
		let m = match(line, /^DISTRIB_DESCRIPTION=['"]?([^'"]+)['"]?/);
		if (m)
			desc = m[1];
	}
	return desc != "" ? desc : lib.trim_str(lib.run_cmd("uname -a", 3).output);
}

function read_router_model() {
	let model = lib.trim_str(fs.readfile("/tmp/sysinfo/model") || "");
	if (model == "") {
		let board = lib.run_args([ "ubus", "call", "system", "board" ], 3);
		if (board.status == 0) {
			try {
				let b = json(board.output);
				model = lib.as_string(b.model || b.board_name || "");
			} catch (e) {}
		}
	}
	return model != "" ? model : "Unknown";
}

function generate_report(run_id) {
	let core = lib.detect_active_core();
	let arch = lib.trim_str(lib.run_args([ "uname", "-m" ], 3).output) || "unknown";
	let kernel = lib.trim_str(lib.run_args([ "uname", "-r" ], 3).output) || "unknown";
	let model = read_router_model();
	let openwrt_ver = read_openwrt_release();
	let routex_ver = lib.constants.ROUTEX_VERSION || "unknown";
	let core_ver = "";
	if (core.installed && core.executable) {
		let vr = lib.run_args([ core.path, "version" ], 5);
		core_ver = split(lib.trim_str(vr.output), "\n")[0] || "";
	}

	let mem = check_res.read_meminfo();
	let loadavg = check_res.read_loadavg();
	let df_out = lib.trim_str(lib.run_cmd("df -h /overlay / /tmp 2>/dev/null || df -h / 2>/dev/null", 4).output);
	let iface_out = lib.trim_str(lib.run_cmd("ip -br addr show 2>/dev/null || ip addr show 2>/dev/null | head -n 40", 4).output);
	let route_out = lib.trim_str(lib.run_cmd("ip -4 route show 2>/dev/null | head -n 20", 4).output);
	let nft_out = lib.trim_str(lib.run_cmd("nft list tables 2>/dev/null", 4).output);
	let dns_out = lib.trim_str(lib.run_cmd("uci show dhcp.@dnsmasq[0] 2>/dev/null", 4).output);
	let ps_out = lib.trim_str(lib.run_cmd("ps w 2>/dev/null | grep -E '(sing-box|tachyon-core|dnsmasq|routex|uhttpd)' | grep -v grep", 4).output);

	let run = null;
	if (run_id && run_id != "")
		run = history_store.get_run(run_id);
	if (!run) {
		let runs = history_store.list_runs();
		if (length(runs) > 0)
			run = history_store.get_run(runs[0].id);
	}

	let lines = [
		"============================================================",
		"RouteX Doctor — Diagnostic Report",
		"Generated: " + lib.format_iso_time(lib.now_epoch()),
		"============================================================",
		"",
		"[1. SYSTEM INFORMATION]",
		"Router Model:    " + model,
		"Architecture:    " + arch,
		"Kernel:          " + kernel,
		"OpenWrt Version: " + openwrt_ver,
		"RouteX Version:  " + routex_ver,
		"Active Core:     " + core.name + " (" + (core.path || "not installed") + ")",
		"Core Version:    " + (core_ver || "unknown"),
		"",
		"[2. MEMORY & STORAGE]",
		"RAM Total:       " + int(mem.total_kb / 1024) + " MiB",
		"RAM Available:   " + int(mem.available_kb / 1024) + " MiB",
		"CPU LoadAvg:     " + loadavg,
		"Disk Usage:",
		df_out,
		"",
		"[3. SERVICES]",
		ps_out || "(no matching processes)",
		"",
		"[4. DNS STATE]",
		dns_out || "(unavailable)",
		"",
		"[5. FIREWALL TABLES]",
		nft_out || "(unavailable)",
		"",
		"[6. NETWORK INTERFACES & ROUTES]",
		iface_out || "(unavailable)",
		"--- IPv4 Routes ---",
		route_out || "(unavailable)",
		""
	];

	if (run) {
		push(lines, "[7. LATEST DIAGNOSTIC RUN (" + run.id + " @ " + run.time_str + ")]");
		push(lines, "Mode: " + run.mode + " | Status: " + run.overall_status);
		if (type(run.summary) == "object") {
			push(lines, "Found: " + int(run.summary.total || 0) +
				" | Auto-fixed: " + int(run.summary.auto_fixed || 0) +
				" | Manual required: " + int(run.summary.manual_required || 0));
		}
		push(lines, "");
		push(lines, "--- Detected Issues ---");
		if (type(run.issues) == "array" && length(run.issues) > 0) {
			for (let iss in run.issues) {
				push(lines, sprintf("- [%s] %s (%s, level=%d, status=%s)",
					lib.as_string(iss.severity), lib.as_string(iss.code),
					lib.as_string(iss.title), int(iss.safety_level || 4), lib.as_string(iss.status)));
				if (iss.cause) push(lines, "  Cause: " + iss.cause);
				if (iss.details) push(lines, "  Details: " + replace(lib.as_string(iss.details), /\n/g, " | "));
			}
		} else {
			push(lines, "(no issues detected)");
		}

		push(lines, "");
		push(lines, "--- Fix History ---");
		if (type(run.fixes) == "array" && length(run.fixes) > 0) {
			for (let fx in run.fixes) {
				push(lines, sprintf("- %s [%s]: %s",
					lib.as_string(fx.code), lib.as_string(fx.status), lib.as_string(fx.message)));
			}
		} else {
			push(lines, "(no fixes performed)");
		}
	} else {
		push(lines, "[7. DIAGNOSTIC RUN]");
		push(lines, "(no diagnostic runs recorded yet)");
	}

	let raw_report = join("\n", lines) + "\n";
	let sanitized = lib.redact_secrets(raw_report);

	fs.writefile(lib.DOCTOR_REPORT_FILE, sanitized);

	return {
		success: true,
		path: lib.DOCTOR_REPORT_FILE,
		size: length(sanitized),
		report: sanitized
	};
}

return { generate_report };
