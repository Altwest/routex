#!/usr/bin/env ucode

let fs = require("fs");
let uci_core = require("core.uci");
let common = require("core.common");

const CONFIG_NAME = getenv("ROUTEX_CONFIG_NAME") || "routex";
const SECTION_CACHE_DIR = getenv("ROUTEX_SECTION_CACHE_DIR") || "/var/run/routex/section-cache";
const DEFAULT_IP_URLS = [
	"https://api.ipify.org",
	"https://ifconfig.me/ip",
	"https://icanhazip.com"
];

let as_string = common.as_string;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;

function write_stdout_json(obj) {
	print(sprintf("%J", obj), "\n");
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];
	for (let a in args)
		push(parts, shell_quote(a));
	return join(" ", parts);
}

function read_json(path) {
	let raw = fs.readfile(path);
	if (raw == null)
		return null;
	try {
		return json(raw);
	}
	catch (e) {
		return null;
	}
}

function safe_id(value) {
	value = as_string(value);
	return value != "" && match(value, /^[A-Za-z0-9_-]+$/) != null;
}

function now_ms() {
	let c = clock();
	return int(c[0]) * 1000 + int(c[1] / 1000000);
}

function random_hex(nbytes) {
	let f = fs.open("/dev/urandom", "r");
	if (f) {
		let b = f.read(nbytes);
		f.close();
		if (b != null && length(b) > 0) {
			let out = "";
			for (let i = 0; i < length(b); i++)
				out += sprintf("%02x", ord(b, i));
			return out;
		}
	}
	let c = clock();
	return sprintf("%08x%08x", int(c[0]), int(c[1]));
}

function cmd_exists(name) {
	return system("command -v " + shell_quote(name) + " >/dev/null 2>&1") == 0;
}

function uci_get(opt) {
	return trim(as_string(uci_core.get(CONFIG_NAME + ".settings." + opt) || ""));
}

function active_core() {
	let engine = lc(uci_get("core_engine"));
	if (engine == "tachyon-core" && cmd_exists("tachyon-core"))
		return { name: "tachyon-core", bin: "/usr/bin/tachyon-core" };
	if (cmd_exists("sing-box"))
		return { name: "sing-box", bin: "/usr/bin/sing-box" };
	if (cmd_exists("tachyon-core"))
		return { name: "tachyon-core", bin: "/usr/bin/tachyon-core" };
	return null;
}

function read_clash_proxies(cfg) {
	let clash = object_or_empty(object_or_empty(cfg.experimental).clash_api);
	let ctrl = trim(as_string(clash.external_controller || "127.0.0.1:9090"));
	if (ctrl == "")
		ctrl = "127.0.0.1:9090";
	if (substr(ctrl, 0, 1) == ":")
		ctrl = "127.0.0.1" + ctrl;
	let secret = as_string(clash.secret || "");

	let args = [ "curl", "-sS", "--max-time", "3", "--connect-timeout", "2" ];
	if (secret != "") {
		push(args, "-H", "Authorization: Bearer " + secret);
	}
	push(args, "http://" + ctrl + "/proxies");
	let p = fs.popen(command_from_args(args) + " 2>/dev/null", "r");
	if (!p)
		return {};
	let raw = p.read("all");
	let rc = p.close();
	if (rc != 0 || raw == null || trim(raw) == "")
		return {};
	try {
		let parsed = json(raw);
		return object_or_empty(parsed && parsed.proxies);
	}
	catch (e) {
		return {};
	}
}

function is_group_proxy(p) {
	if (type(p) != "object")
		return false;
	let t = lc(as_string(p.type || ""));
	return t == "selector" || t == "urltest" || t == "fallback" || type(p.all) == "array";
}

function resolve_active_outbound(section_name, cfg, proxies) {
	let root_tag = section_name + "-out";
	let ob_by_tag = {};
	for (let ob in array_or_empty(cfg.outbounds)) {
		if (type(ob) == "object" && as_string(ob.tag || "") != "")
			ob_by_tag[as_string(ob.tag)] = ob;
	}

	let cur = root_tag;
	let seen = {};
	for (let depth = 0; depth < 16; depth++) {
		if (cur == "" || seen[cur])
			break;
		seen[cur] = true;
		let p = proxies[cur];
		if (p != null && is_group_proxy(p)) {
			let next = as_string(p.now || "");
			if (next != "" && !seen[next]) {
				cur = next;
				continue;
			}
		}
		let ob = ob_by_tag[cur];
		if (ob != null) {
			let ot = lc(as_string(ob.type || ""));
			if (ot == "selector" || ot == "urltest" || ot == "fallback") {
				let def = as_string(ob.default || "");
				let list = array_or_empty(ob.outbounds);
				let next = def != "" ? def : (length(list) > 0 ? as_string(list[0]) : "");
				if (next != "" && !seen[next]) {
					cur = next;
					continue;
				}
			}
		}
		break;
	}
	return { root_tag, resolved_tag: cur, ob_by_tag };
}

function display_name_for_tag(section_name, tag) {
	let cache = read_json(SECTION_CACHE_DIR + "/" + section_name + ".json");
	if (type(cache) == "object") {
		let names = object_or_empty(object_or_empty(cache.outboundMetadata).names);
		if (as_string(names[tag] || "") != "")
			return as_string(names[tag]);
	}
	return as_string(tag);
}

function extract_valid_ip(raw) {
	let text = trim(as_string(raw || ""));
	if (text == "")
		return "";
	if (substr(text, 0, 1) == "{") {
		try {
			let j = json(text);
			if (type(j) == "object")
				text = trim(as_string(j.ip || j.query || j.origin || ""));
		}
		catch (e) {
		}
	}
	// Take first line only
	let nl = index(text, "\n");
	if (nl >= 0)
		text = trim(substr(text, 0, nl));

	// Validate IPv4
	let m4 = match(text, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
	if (m4) {
		for (let i = 1; i <= 4; i++) {
			let oct = int(m4[i], 10);
			if (oct < 0 || oct > 255)
				return "";
		}
		return text;
	}
	// Validate IPv6
	if (index(text, ":") >= 0 && match(text, /^[0-9a-fA-F:]{2,45}$/) != null)
		return text;
	return "";
}

function curl_error_info(rc, http_code) {
	if (http_code >= 400)
		return { code: "http_" + http_code, msg: "External IP service returned HTTP " + http_code };
	if (rc == 28)
		return { code: "timeout", msg: "Connection timed out through the selected exit" };
	if (rc == 6)
		return { code: "dns_failed", msg: "DNS resolution failed through the selected exit" };
	if (rc == 7 || rc == 97)
		return { code: "connect_failed", msg: "Could not connect through the selected exit" };
	if (rc == 35 || rc == 60 || rc == 51)
		return { code: "tls_error", msg: "TLS handshake failed through the selected exit" };
	if (rc == 52)
		return { code: "empty_reply", msg: "Empty reply from the selected exit" };
	if (rc == 56)
		return { code: "recv_error", msg: "Connection reset through the selected exit" };
	return { code: "proxy_error", msg: "Request failed through the selected exit (code " + rc + ")" };
}

function find_live_section_proxy(cfg, root_tag) {
	let rules = array_or_empty(object_or_empty(cfg.route).rules);
	let inbound_to_root = {};
	for (let r in rules) {
		if (type(r) == "object" && r.action == "route" && as_string(r.outbound || "") == root_tag && type(r.inbound) == "string")
			inbound_to_root[r.inbound] = true;
	}
	for (let inb in array_or_empty(cfg.inbounds)) {
		if (type(inb) != "object")
			continue;
		let t = lc(as_string(inb.type || ""));
		let tag = as_string(inb.tag || "");
		if ((t != "mixed" && t != "socks") || !inbound_to_root[tag])
			continue;
		if (length(array_or_empty(inb.users)) > 0)
			continue;
		let listen = as_string(inb.listen || "");
		let port = int(inb.listen_port || 0);
		if (port >= 1 && port <= 65535 && (listen == "127.0.0.1" || listen == "0.0.0.0" || match(listen, /^192\.168\./) != null || match(listen, /^10\./) != null)) {
			let host = listen == "0.0.0.0" ? "127.0.0.1" : listen;
			return { host, port };
		}
	}
	return null;
}

function port_is_free(port) {
	let p = fs.popen("ss -ltn 2>/dev/null || netstat -ltn 2>/dev/null", "r");
	if (!p) return true;
	let out = as_string(p.read("all") || "");
	p.close();
	return index(out, ":" + port + " ") < 0 && index(out, ":" + port + "\t") < 0 && index(out, ":" + port + "\n") < 0;
}

function pick_free_port() {
	let base = 24000 + (int(clock()[1]) % 12000);
	for (let i = 0; i < 64; i++) {
		let p = base + i;
		if (p > 60000) p = 24000 + (p % 12000);
		if (port_is_free(p))
			return p;
	}
	return 28432;
}

function port_listening(port) {
	let p = fs.popen("ss -ltn 2>/dev/null || netstat -ltn 2>/dev/null", "r");
	if (!p) return false;
	let out = as_string(p.read("all") || "");
	p.close();
	return index(out, ":" + port + " ") >= 0 || index(out, ":" + port + "\t") >= 0 || index(out, ":" + port + "\n") >= 0;
}

function collect_required_outbounds(cfg, target_tag, ob_by_tag) {
	let needed = {};
	let queue = [ target_tag, "direct-out", "bypass-out", "direct", "block" ];
	while (length(queue) > 0) {
		let tag = shift(queue);
		if (tag == "" || needed[tag])
			continue;
		let ob = ob_by_tag[tag];
		if (type(ob) != "object")
			continue;
		needed[tag] = true;
		let detour = as_string(ob.detour || "");
		if (detour != "" && !needed[detour])
			push(queue, detour);
		if (type(ob.outbounds) == "array") {
			for (let m in ob.outbounds) {
				m = as_string(m);
				if (m != "" && !needed[m])
					push(queue, m);
			}
		}
	}
	let result = [];
	for (let ob in array_or_empty(cfg.outbounds)) {
		if (type(ob) == "object" && needed[as_string(ob.tag || "")])
			push(result, ob);
	}
	return result;
}

function clean_dns_for_ephemeral(cfg) {
	let dns_cfg = object_or_empty(cfg.dns);
	let servers = [];
	let kept_tags = {};
	for (let srv in array_or_empty(dns_cfg.servers)) {
		if (type(srv) != "object")
			continue;
		if (lc(as_string(srv.type || "")) == "fakeip")
			continue;
		push(servers, srv);
		if (as_string(srv.tag || "") != "")
			kept_tags[as_string(srv.tag)] = true;
	}
	let final_srv = as_string(dns_cfg.final || "");
	if (final_srv == "" || !kept_tags[final_srv]) {
		final_srv = length(servers) > 0 ? as_string(servers[0].tag || "") : "";
	}
	let out = {
		servers,
		strategy: as_string(dns_cfg.strategy || "prefer_ipv4")
	};
	if (final_srv != "")
		out.final = final_srv;
	return { dns: out, default_resolver: final_srv };
}

function run_curl_ip(proxy_host, proxy_port, username, password, url) {
	let t0 = now_ms();
	let args = [
		"curl", "-sS", "-L", "--max-redirs", "3",
		"--connect-timeout", "6", "--max-time", "9",
		"--socks5-hostname", proxy_host + ":" + proxy_port
	];
	if (username != "" && password != "")
		push(args, "--proxy-user", username + ":" + password);
	push(args, "-w", "\n__HTTP_CODE__:%{http_code}", url);

	let p = fs.popen(command_from_args(args) + " 2>/dev/null", "r");
	if (!p)
		return { ok: false, rc: 1, http_code: 0, ip: "", latency_ms: now_ms() - t0 };
	let raw = as_string(p.read("all") || "");
	let status = p.close();
	let rc = status > 255 ? int(status / 256) : int(status);
	let latency_ms = now_ms() - t0;
	if (latency_ms < 1) latency_ms = 1;

	let http_code = 0;
	let body = raw;
	let marker = "\n__HTTP_CODE__:";
	let idx = rindex(raw, marker);
	if (idx >= 0) {
		body = substr(raw, 0, idx);
		http_code = int(trim(substr(raw, idx + length(marker))), 10);
	}
	let ip = (rc == 0 && http_code >= 200 && http_code < 400) ? extract_valid_ip(body) : "";
	return { ok: ip != "", rc, http_code, ip, latency_ms };
}

function check_section_ip(section_name) {
	if (!safe_id(section_name)) {
		write_stdout_json({
			success: false,
			section: as_string(section_name),
			outbound: "",
			display_name: "",
			ip: "",
			latency_ms: null,
			error_code: "invalid_section",
			error: "Invalid section identifier"
		});
		return 1;
	}

	let cfg_path = uci_get("config_path") || "/etc/sing-box/config.json";
	let cfg = read_json(cfg_path);
	if (type(cfg) != "object") {
		write_stdout_json({
			success: false,
			section: section_name,
			outbound: "",
			display_name: "",
			ip: "",
			latency_ms: null,
			error_code: "config_missing",
			error: "Active core configuration not found (start RouteX first)"
		});
		return 1;
	}

	let proxies = read_clash_proxies(cfg);
	let resolved = resolve_active_outbound(section_name, cfg, proxies);
	let target_tag = resolved.resolved_tag;
	let display_name = display_name_for_tag(section_name, target_tag);

	if (resolved.ob_by_tag[target_tag] == null) {
		write_stdout_json({
			success: false,
			section: section_name,
			outbound: target_tag,
			display_name,
			ip: "",
			latency_ms: null,
			error_code: "outbound_not_found",
			error: "Active exit for section '" + section_name + "' was not found in running configuration"
		});
		return 1;
	}

	let custom_url = uci_get("external_ip_check_url");
	let urls = (custom_url != "" && match(custom_url, /^https?:\/\//i) != null) ? [ custom_url ] : DEFAULT_IP_URLS;

	let live_proxy = find_live_section_proxy(cfg, resolved.root_tag);
	if (live_proxy != null && length(keys(proxies)) > 0) {
		let last = null;
		for (let url in urls) {
			let res = run_curl_ip(live_proxy.host, live_proxy.port, "", "", url);
			last = res;
			if (res.ok) {
				write_stdout_json({
					success: true,
					section: section_name,
					outbound: target_tag,
					display_name,
					ip: res.ip,
					latency_ms: res.latency_ms,
					error_code: "",
					error: ""
				});
				return 0;
			}
		}
		let err = last && last.rc == 0 && last.http_code >= 200 && last.http_code < 400
			? { code: "invalid_ip_response", msg: "External IP service returned an unrecognized response" }
			: curl_error_info(last ? last.rc : 1, last ? last.http_code : 0);
		write_stdout_json({
			success: false,
			section: section_name,
			outbound: target_tag,
			display_name,
			ip: "",
			latency_ms: null,
			error_code: err.code,
			error: err.msg
		});
		return 0;
	}

	// Ephemeral loopback core path: works for every section on both tachyon-core and sing-box.
	let core = active_core();
	if (core == null) {
		write_stdout_json({
			success: false,
			section: section_name,
			outbound: target_tag,
			display_name,
			ip: "",
			latency_ms: null,
			error_code: "core_missing",
			error: "Proxy core binary is not installed"
		});
		return 1;
	}

	let work_dir = "/tmp/routex-ipcheck-" + int(clock()[0]) + "-" + random_hex(4);
	fs.mkdir(work_dir, 0700);
	let port = pick_free_port();
	let username = "ipcheck";
	let password = random_hex(12);
	let core_pid = 0;

	function cleanup_ephemeral() {
		if (core_pid > 1) {
			system("kill -TERM " + core_pid + " 2>/dev/null");
			for (let i = 0; i < 10; i++) {
				if (system("kill -0 " + core_pid + " 2>/dev/null") != 0)
					break;
				sleep(50);
			}
			system("kill -KILL " + core_pid + " 2>/dev/null");
			core_pid = 0;
		}
		system("rm -rf " + shell_quote(work_dir) + " 2>/dev/null");
	}

	try {
		let dns_info = clean_dns_for_ephemeral(cfg);
		let req_obs = collect_required_outbounds(cfg, target_tag, resolved.ob_by_tag);
		let eph_cfg = {
			log: { disabled: true, level: "error" },
			dns: dns_info.dns,
			endpoints: array_or_empty(cfg.endpoints),
			inbounds: [
				{
					type: "socks",
					tag: "ipcheck-in",
					listen: "127.0.0.1",
					listen_port: port,
					users: [ { username, password } ]
				}
			],
			outbounds: req_obs,
			route: {
				rules: [
					{ action: "route", inbound: "ipcheck-in", outbound: target_tag }
				],
				final: target_tag,
				auto_detect_interface: true
			}
		};
		if (dns_info.default_resolver != "")
			eph_cfg.route.default_domain_resolver = dns_info.default_resolver;

		let cfg_file = work_dir + "/config.json";
		fs.writefile(cfg_file, sprintf("%J\n", eph_cfg));
		fs.chmod(cfg_file, 0600);

		let launch = command_from_args([ core.bin, "run", "-c", cfg_file, "-D", work_dir ]) + " </dev/null >/dev/null 2>&1 & echo $!";
		let sp = fs.popen("sh -c " + shell_quote(launch), "r");
		if (sp) {
			core_pid = int(trim(as_string(sp.read("all") || "0")));
			sp.close();
		}
		if (core_pid <= 1) {
			cleanup_ephemeral();
			write_stdout_json({
				success: false,
				section: section_name,
				outbound: target_tag,
				display_name,
				ip: "",
				latency_ms: null,
				error_code: "core_start_failed",
				error: "Could not start temporary check process"
			});
			return 0;
		}

		let ready = false;
		for (let i = 0; i < 40; i++) {
			if (port_listening(port)) {
				ready = true;
				break;
			}
			if (system("kill -0 " + core_pid + " 2>/dev/null") != 0)
				break;
			sleep(100);
		}
		if (!ready) {
			cleanup_ephemeral();
			write_stdout_json({
				success: false,
				section: section_name,
				outbound: target_tag,
				display_name,
				ip: "",
				latency_ms: null,
				error_code: "core_start_failed",
				error: "Selected exit could not be initialized for IP check"
			});
			return 0;
		}

		let last = null;
		for (let url in urls) {
			let res = run_curl_ip("127.0.0.1", port, username, password, url);
			last = res;
			if (res.ok) {
				cleanup_ephemeral();
				write_stdout_json({
					success: true,
					section: section_name,
					outbound: target_tag,
					display_name,
					ip: res.ip,
					latency_ms: res.latency_ms,
					error_code: "",
					error: ""
				});
				return 0;
			}
		}

		let err = last && last.rc == 0 && last.http_code >= 200 && last.http_code < 400
			? { code: "invalid_ip_response", msg: "External IP service returned an unrecognized response" }
			: curl_error_info(last ? last.rc : 1, last ? last.http_code : 0);
		cleanup_ephemeral();
		write_stdout_json({
			success: false,
			section: section_name,
			outbound: target_tag,
			display_name,
			ip: "",
			latency_ms: null,
			error_code: err.code,
			error: err.msg
		});
		return 0;
	}
	catch (e) {
		cleanup_ephemeral();
		write_stdout_json({
			success: false,
			section: section_name,
			outbound: target_tag,
			display_name,
			ip: "",
			latency_ms: null,
			error_code: "internal_error",
			error: "External IP check failed unexpectedly"
		});
		return 0;
	}
}

let mode = ARGV[0] || "";
if (mode == "check") {
	exit(check_section_ip(ARGV[1] || ""));
}
else {
	warn("Usage: diagnostics/section_ip.uc check <section_name>\n");
	exit(1);
}
