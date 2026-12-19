// RouteX Service Check — Backend & Core Adapter Module
// Supports sing-box and Tachyon Core without mutating any system configuration.

let fs = require("fs");

function as_string(v) {
	return v == null ? "" : "" + v;
}

function trim_str(s) {
	return replace(as_string(s), /^\s+|\s+$/g, "");
}

function shell_quote(v) {
	return "'" + replace(as_string(v), /'/g, "'\\''") + "'";
}

function capture_cmd(cmd) {
	let p = fs.popen(cmd + " 2>&1", "r");
	if (!p)
		return { code: -1, out: "" };
	let out = p.read("all") || "";
	let st = p.close();
	let code = st == null ? -1 : (st > 255 ? int(st / 256) : int(st));
	return { code: code, out: out };
}

function capture_args(args) {
	if (type(args) != "array" || length(args) == 0)
		return { code: -1, out: "" };
	let parts = [];
	for (let a in args)
		push(parts, shell_quote(a));
	return capture_cmd(join(" ", parts));
}

function valid_core_bin(bin) {
	let s = trim_str(bin);
	return s == "sing-box" || s == "/usr/bin/sing-box" ||
		s == "tachyon-core" || s == "/usr/bin/tachyon-core" ||
		s == "tachyon" || s == "/usr/bin/tachyon";
}

function valid_controller_addr(addr) {
	let s = trim_str(addr);
	if (s == "" || length(s) > 256)
		return false;
	if (match(s, /[\s\r\n\/?#\\'"]/) != null)
		return false;
	return match(s, /^(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]*):[0-9]{1,5}$/) != null;
}

function cmd_exists(name) {
	let r = capture_cmd("command -v " + shell_quote(name));
	return r.code == 0 && length(trim_str(r.out)) > 0;
}

function read_json_file(path) {
	let raw = fs.readfile(path);
	if (!raw) return null;
	try {
		return json(raw);
	} catch (e) {
		return null;
	}
}

function read_routex_version() {
	let lib = getenv("ROUTEX_LIB") || "/usr/lib/routex";
	let const_path = lib + "/core/constants.uc";
	let raw = fs.readfile(const_path);
	if (raw) {
		let m = match(raw, /ROUTEX_COMPILED_VERSION\s*=\s*["']([^"']+)["']/);
		if (m && m[1]) return m[1];
	}
	let r = capture_cmd("/usr/bin/routex show_version");
	if (r.code == 0 && length(trim_str(r.out)) > 0)
		return trim_str(r.out);
	return "unknown";
}

function detect_core_adapter() {
	// Detect active core: tachyon-core / tachyon or sing-box
	let tachyon_bin = cmd_exists("tachyon-core") || fs.stat("/usr/bin/tachyon-core") != null || cmd_exists("tachyon") || fs.stat("/usr/bin/tachyon") != null;
	let tachyon_cmd = (cmd_exists("tachyon-core") || fs.stat("/usr/bin/tachyon-core") != null) ? "tachyon-core" : "tachyon";
	let singbox_bin = cmd_exists("sing-box") || fs.stat("/usr/bin/sing-box") != null;

	let tachyon_running = false;
	if (tachyon_bin) {
		let ps = capture_cmd("pidof tachyon-core || pidof tachyon");
		tachyon_running = (ps.code == 0 && length(trim_str(ps.out)) > 0);
	}

	let singbox_running = false;
	if (singbox_bin) {
		let ps = capture_cmd("pidof sing-box");
		singbox_running = (ps.code == 0 && length(trim_str(ps.out)) > 0);
	}

	if (tachyon_running || (tachyon_bin && !singbox_running)) {
		return {
			id: "tachyon",
			bin: tachyon_cmd,
			name: "Tachyon Core",
			installed: tachyon_bin,
			running: tachyon_running,
			supports_clash_api: true,
			supports_fakeip: true,
			supports_route_explain: true
		};
	}

	if (singbox_bin) {
		return {
			id: "sing-box",
			bin: "sing-box",
			name: "sing-box",
			installed: true,
			running: singbox_running,
			supports_clash_api: true,
			supports_fakeip: true,
			supports_route_explain: true
		};
	}

	return {
		id: "none",
		bin: null,
		name: "none",
		installed: false,
		running: false,
		supports_clash_api: false,
		supports_fakeip: false,
		supports_route_explain: false
	};
}

function get_core_version(core) {
	if (!core || !core.installed)
		return null;
	if (core.id == "sing-box") {
		let r = capture_args([ "sing-box", "version" ]);
		if (r.code == 0) {
			let m = match(r.out, /sing-box version\s+([^\s\r\n]+)/);
			if (m && m[1]) return m[1];
			let lines = split(trim_str(r.out), /\r?\n/);
			return length(lines) > 0 ? trim_str(lines[0]) : null;
		}
	} else if (core.id == "tachyon") {
		let bin = trim_str(core.bin || "tachyon-core");
		if (!valid_core_bin(bin))
			return null;
		let r = capture_args([ bin, "version" ]);
		if (r.code != 0) r = capture_args([ bin, "--version" ]);
		if (r.code == 0 && length(trim_str(r.out)) > 0) {
			let m = match(r.out, /version\s+([^\s\r\n]+)/);
			if (m && m[1]) return m[1];
			let lines = split(trim_str(r.out), /\r?\n/);
			return trim_str(lines[0]);
		}
	}
	return null;
}

function find_core_config_path(core) {
	let candidates = [];
	if (core.id == "tachyon") {
		candidates = [ "/etc/sing-box/config.json", "/etc/tachyon/config.json", "/var/run/tachyon/config.json" ];
	} else {
		candidates = [ "/etc/sing-box/config.json", "/var/run/routex/sing-box.json", "/tmp/routex/sing-box.json" ];
	}
	for (let p in candidates) {
		if (fs.stat(p) != null)
			return p;
	}
	return null;
}

function check_core_config(core, config_path) {
	if (!core || !core.installed)
		return { status: "unsupported", detail: "Core binary not installed" };
	if (!config_path)
		return { status: "error", detail: "Configuration file not found" };
	if (core.id == "sing-box") {
		let r = capture_args([ "sing-box", "check", "-c", config_path ]);
		if (r.code == 0)
			return { status: "ok", detail: config_path };
		let clean_err = trim_str(replace(as_string(r.out), /\x1b\[[0-9;]*m/g, ""));
		return { status: "error", detail: clean_err || "Config validation failed" };
	}
	if (core.id == "tachyon") {
		let parsed = read_json_file(config_path);
		if (parsed != null)
			return { status: "ok", detail: config_path };
		return { status: "error", detail: "Invalid JSON in " + config_path };
	}
	return { status: "unverifiable", detail: "Cannot verify config for active core" };
}

function get_clash_api_info(core, config_path) {
	if (!core || !core.installed || !core.supports_clash_api)
		return { status: "unsupported", url: null, secret: null, connections: null, detail: "Not supported by active core" };

	let addr = "127.0.0.1:9090";
	let secret = "";
	if (config_path) {
		let cfg = read_json_file(config_path);
		if (cfg && cfg.experimental && cfg.experimental.clash_api) {
			if (cfg.experimental.clash_api.external_controller)
				addr = trim_str(cfg.experimental.clash_api.external_controller);
			if (cfg.experimental.clash_api.secret)
				secret = as_string(cfg.experimental.clash_api.secret);
		}
	}
	if (!valid_controller_addr(addr)) {
		return {
			status: "error",
			url: null,
			has_secret: length(secret) > 0,
			connections: null,
			detail: "Invalid Clash API controller address"
		};
	}
	if (index(addr, ":") == 0)
		addr = "127.0.0.1" + addr;
	let url = "http://" + addr;

	if (!cmd_exists("curl"))
		return { status: "unverifiable", url: url, has_secret: length(secret) > 0, connections: null, detail: "curl not available" };

	let curl_args = [ "curl", "-sS", "--connect-timeout", "2", "--max-time", "3" ];
	if (length(secret) > 0 && match(secret, /[\r\n]/) == null) {
		push(curl_args, "-H");
		push(curl_args, "Authorization: Bearer " + secret);
	}
	push(curl_args, url + "/connections");
	let r = capture_args(curl_args);
	if (r.code != 0) {
		return {
			status: core.running ? "error" : "warning",
			url: url,
			has_secret: length(secret) > 0,
			connections: null,
			detail: core.running ? ("Clash API unreachable at " + addr) : "Core is not running"
		};
	}

	let parsed = null;
	try { parsed = json(r.out); } catch (e) { parsed = null; }
	if (!parsed || type(parsed) != "object") {
		return {
			status: "warning",
			url: url,
			has_secret: length(secret) > 0,
			connections: null,
			detail: "Invalid response from Clash API"
		};
	}
	let count = type(parsed.connections) == "array" ? length(parsed.connections) : 0;
	return {
		status: "ok",
		url: url,
		has_secret: length(secret) > 0,
		connections: count,
		detail: addr + " (" + count + " connections)"
	};
}

function get_clash_api_secret(config_path) {
	if (!config_path) return "";
	let cfg = read_json_file(config_path);
	if (cfg && cfg.experimental && cfg.experimental.clash_api && cfg.experimental.clash_api.secret)
		return as_string(cfg.experimental.clash_api.secret);
	return "";
}

function check_routex_service() {
	if (fs.stat("/etc/init.d/routex") == null)
		return { status: "error", detail: "/etc/init.d/routex not found" };
	let r = capture_cmd("/usr/bin/routex get_status");
	if (r.code == 0 && length(trim_str(r.out)) > 0) {
		try {
			let data = json(r.out);
			if (data && (data.running == true || data.status == "running" || data.enabled == true))
				return { status: data.running ? "ok" : "warning", detail: data.running ? "Running" : "Stopped" };
		} catch (e) {}
		if (index(lc(r.out), "running") >= 0)
			return { status: "ok", detail: "Running" };
	}
	let ps = capture_cmd("pidof sing-box");
	if (ps.code == 0 && length(trim_str(ps.out)) > 0)
		return { status: "ok", detail: "Active" };
	return { status: "warning", detail: "Stopped or idle" };
}

function check_dns_status(config_path) {
	let servers = [];
	let fakeip_enabled = false;
	let fakeip_ranges = [];
	if (config_path) {
		let cfg = read_json_file(config_path);
		if (cfg && cfg.dns) {
			if (type(cfg.dns.servers) == "array") {
				for (let s in cfg.dns.servers) {
					if (s && s.tag) push(servers, as_string(s.tag));
					if (s && (s.type == "fakeip" || s.address == "fakeip"))
						fakeip_enabled = true;
				}
			}
			if (cfg.dns.fakeip && cfg.dns.fakeip.enabled) {
				fakeip_enabled = true;
				if (cfg.dns.fakeip.inet4_range) push(fakeip_ranges, as_string(cfg.dns.fakeip.inet4_range));
				if (cfg.dns.fakeip.inet6_range) push(fakeip_ranges, as_string(cfg.dns.fakeip.inet6_range));
			}
		}
	}
	if (length(fakeip_ranges) == 0 && fakeip_enabled)
		fakeip_ranges = [ "198.18.0.0/15" ];

	let dns_ok = false;
	if (cmd_exists("dig")) {
		let r = capture_cmd("dig @127.0.0.1 cloudflare.com A +short +time=2 +tries=1");
		dns_ok = (r.code == 0 && length(trim_str(r.out)) > 0);
	} else if (cmd_exists("nslookup")) {
		let r = capture_cmd("nslookup cloudflare.com 127.0.0.1");
		dns_ok = (r.code == 0);
	} else {
		return {
			dns: { status: "unverifiable", detail: "dig/nslookup not available", server_count: length(servers) },
			fakeip: { status: fakeip_enabled ? "ok" : "warning", enabled: fakeip_enabled, ranges: fakeip_ranges, detail: fakeip_enabled ? join(", ", fakeip_ranges) : "Disabled" }
		};
	}

	return {
		dns: {
			status: dns_ok ? "ok" : "error",
			detail: dns_ok ? ("Resolving via 127.0.0.1 (" + length(servers) + " configured)") : "Local DNS resolution failed",
			server_count: length(servers)
		},
		fakeip: {
			status: fakeip_enabled ? "ok" : "warning",
			enabled: fakeip_enabled,
			ranges: fakeip_ranges,
			detail: fakeip_enabled ? ("Enabled: " + join(", ", fakeip_ranges)) : "Disabled in config"
		}
	};
}

function check_dnsmasq() {
	let ps = capture_cmd("pidof dnsmasq");
	if (ps.code == 0 && length(trim_str(ps.out)) > 0)
		return { status: "ok", detail: "Running (PID " + trim_str(ps.out) + ")" };
	return { status: "error", detail: "dnsmasq is not running" };
}

function check_nftables() {
	if (!cmd_exists("nft"))
		return { status: "unverifiable", detail: "nft binary not found" };
	let r = capture_cmd("nft list tables");
	if (r.code != 0)
		return { status: "error", detail: "Failed to query nftables" };
	let has_routex = index(lc(r.out), "routex") >= 0 || index(lc(r.out), "singbox") >= 0 || index(lc(r.out), "tproxy") >= 0;
	return {
		status: has_routex ? "ok" : "warning",
		detail: has_routex ? "Active RouteX/TProxy tables present" : "No RouteX nftables tables found"
	};
}

function check_tproxy(config_path) {
	let has_tproxy_inbound = false;
	if (config_path) {
		let cfg = read_json_file(config_path);
		if (cfg && type(cfg.inbounds) == "array") {
			for (let inb in cfg.inbounds) {
				if (inb && inb.type == "tproxy")
					has_tproxy_inbound = true;
			}
		}
	}
	let nft_tproxy = false;
	if (cmd_exists("nft")) {
		let r = capture_cmd("nft list ruleset");
		if (r.code == 0 && index(r.out, "tproxy") >= 0)
			nft_tproxy = true;
	}
	if (has_tproxy_inbound && nft_tproxy)
		return { status: "ok", detail: "TProxy inbound and nftables rules active" };
	if (has_tproxy_inbound || nft_tproxy)
		return { status: "warning", detail: has_tproxy_inbound ? "TProxy inbound configured, nftables rule not detected" : "nftables TProxy rule present, inbound not in config" };
	return { status: "warning", detail: "TProxy not active" };
}

function check_interfaces() {
	if (!cmd_exists("ip"))
		return { status: "unverifiable", detail: "ip command not available", interfaces: [] };
	let r = capture_cmd("ip -o link show up");
	if (r.code != 0)
		return { status: "error", detail: "Failed to query network interfaces", interfaces: [] };
	let ifaces = [];
	for (let line in split(trim_str(r.out), /\r?\n/)) {
		let m = match(line, /^\d+:\s+([^:@]+)/);
		if (m && m[1] && m[1] != "lo")
			push(ifaces, m[1]);
	}
	return {
		status: length(ifaces) > 0 ? "ok" : "error",
		detail: length(ifaces) > 0 ? join(", ", ifaces) : "No active network interfaces",
		interfaces: ifaces
	};
}

function get_overview() {
	let core = detect_core_adapter();
	let config_path = find_core_config_path(core);
	let core_version = get_core_version(core);
	let config_check = check_core_config(core, config_path);
	let clash_api = get_clash_api_info(core, config_path);
	let dns_info = check_dns_status(config_path);
	let routex_svc = check_routex_service();
	let dnsmasq = check_dnsmasq();
	let nftables = check_nftables();
	let tproxy = check_tproxy(config_path);
	let interfaces = check_interfaces();

	return {
		routex_version: read_routex_version(),
		active_core: {
			id: core.id,
			name: core.name,
			version: core_version || "unknown",
			status: !core.installed ? "error" : (core.running ? "ok" : "warning"),
			detail: !core.installed ? "Not installed" : (core.running ? "Running" : "Stopped"),
			supports_clash_api: core.supports_clash_api,
			supports_route_explain: core.supports_route_explain
		},
		routex_service: routex_svc,
		config_check: config_check,
		clash_api: clash_api,
		dns: dns_info.dns,
		fakeip: dns_info.fakeip,
		dnsmasq: dnsmasq,
		nftables: nftables,
		tproxy: tproxy,
		interfaces: interfaces,
		tools: {
			curl: cmd_exists("curl"),
			dig: cmd_exists("dig"),
			nslookup: cmd_exists("nslookup"),
			nc: cmd_exists("nc"),
			ip: cmd_exists("ip"),
			nft: cmd_exists("nft")
		}
	};
}

return {
	as_string: as_string,
	trim_str: trim_str,
	shell_quote: shell_quote,
	capture_cmd: capture_cmd,
	capture_args: capture_args,
	cmd_exists: cmd_exists,
	read_json_file: read_json_file,
	detect_core_adapter: detect_core_adapter,
	get_core_version: get_core_version,
	find_core_config_path: find_core_config_path,
	get_clash_api_info: get_clash_api_info,
	get_clash_api_secret: get_clash_api_secret,
	get_overview: get_overview
};
