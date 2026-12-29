#!/usr/bin/env ucode
// RouteX Smart DPI Lab — googlevideo / Media Node Discovery & Conntrack Inspector
// Read-only: reads /proc/net/nf_conntrack directly (no conntrack CLI required), never modifies DNS/UCI.

let fs = require("fs");
let common = require("dpi_lab.common");
let ipv6 = require("dpi_lab.ipv6");
let transport = require("dpi_lab.transport");

const SCHEMA_VERSION = 1;
const RESULT_TYPE = "node_discovery_result";
const NODES_LAST_FILE = common.DATA_DIR + "/nodes_last.json";
const PROC_CONNTRACK = "/proc/net/nf_conntrack";

const DEFAULT_MAX_NODES = 12;
const HARD_MAX_NODES = 32;

// Confirmed Google / YouTube IPv4 & IPv6 prefixes (from tspu-class-test ggc/google.awk)
function is_google_ip(ip) {
	let s = lc(common.trim_str(ip));
	if (ipv6.is_ipv4(s)) {
		return match(s, /^(74\.125|173\.194|209\.85|142\.25[01]|172\.217|172\.253|216\.58|216\.239|108\.177|64\.233|66\.102|66\.249|72\.14|192\.178)\./) != null;
	}
	if (ipv6.is_ipv6(s)) {
		return match(s, /^(2a00:1450|2607:f8b0|2404:6800|2800:3f0):/) != null;
	}
	return false;
}

function is_googlevideo_host(host) {
	let h = lc(common.trim_str(host));
	return h == "googlevideo.com" || (length(h) > 16 && substr(h, length(h) - 16) == ".googlevideo.com");
}

// Honest IP classification: never claims "google" or "ggc" without supporting evidence.
function classify_ip_kind(ip, hostname) {
	let s = common.trim_str(ip);
	if (ipv6.is_fakeip_v4(s) || ipv6.is_fakeip_v6(s))
		return { kind: "fake_ip", fake_ip: true, forbidden: false };
	if (!transport.is_public_routable_ip(s))
		return { kind: "local_forbidden", fake_ip: false, forbidden: true };
	if (is_google_ip(s))
		return { kind: "google", fake_ip: false, forbidden: false };
	if (hostname != "" && is_googlevideo_host(hostname))
		return { kind: "ggc", fake_ip: false, forbidden: false };
	return { kind: "unknown", fake_ip: false, forbidden: false };
}

// Parse /proc/net/nf_conntrack directly in ucode for TCP/443 flows (no CLI conntrack required)
function read_conntrack_flows(opts) {
	let o = type(opts) == "object" ? opts : {};
	let path = o.proc_conntrack || getenv("ROUTEX_DPI_LAB_PROC_CONNTRACK") || PROC_CONNTRACK;

	if (o.conntrack_content == null && fs.stat(path) == null)
		return { available: false, flows: {}, reason: "conntrack_unavailable" };

	let raw = o.conntrack_content != null ? common.as_string(o.conntrack_content) : fs.readfile(path);
	if (raw == null)
		return { available: false, flows: {}, reason: "conntrack_unreadable" };

	let by_ip = {};
	for (let line in split(raw, /\r?\n/)) {
		if (index(line, "dport=443") < 0) continue;
		if (index(line, "tcp") < 0) continue;

		// Extract first dst= (original tuple destination IP) and sum all bytes= on the line
		let m_dst = match(line, /\bdst=([0-9A-Fa-f.:]+)/);
		if (!m_dst) continue;
		let ip = m_dst[1];
		if (!ipv6.is_ipv4(ip) && !ipv6.is_ipv6(ip)) continue;

		let bytes = 0;
		let rest = line;
		while (true) {
			let mb = match(rest, /\bbytes=([0-9]+)/);
			if (!mb) break;
			bytes += int(mb[1]);
			let pos = index(rest, mb[0]);
			rest = substr(rest, pos + length(mb[0]));
		}

		if (!by_ip[ip]) {
			by_ip[ip] = {
				ip,
				family: ipv6.is_ipv6(ip) ? "ipv6" : "ipv4",
				connections: 0,
				bytes_seen: 0
			};
		}
		by_ip[ip].connections++;
		by_ip[ip].bytes_seen += bytes;
	}

	return { available: true, flows: by_ip, reason: null };
}

// Lightweight TCP 443 reachability check via curl --connect-timeout
function probe_tcp443(hostname, ip, family, ipv6_cap) {
	if (family == "ipv6" && (!ipv6_cap || ipv6_cap.supported !== true))
		return "not_tested";
	if (!transport.is_public_routable_ip(ip))
		return "not_tested";
	if (!common.cmd_exists("curl"))
		return "not_tested";

	let fam_flag = (family == "ipv6") ? "-6" : "-4";
	let host = (hostname != "" && transport.is_valid_domain(hostname)) ? hostname : "www.google.com";
	let res_ip = (family == "ipv6") ? ("[" + ip + "]") : ip;
	let cmd = "curl " + fam_flag + " -sk --noproxy '*' --connect-timeout 3 --max-time 5 " +
		"--resolve " + common.shell_quote(host + ":443:" + res_ip) +
		" -o /dev/null -w '%{time_connect}' " + common.shell_quote("https://" + host + "/");
	let r = common.capture_cmd(cmd);
	let tc = +common.trim_str(r.out) || 0;
	return tc > 0 ? "reachable" : "unreachable";
}

function parse_input_entries(opts) {
	let o = type(opts) == "object" ? opts : {};
	let raw_items = [];
	if (type(o.manual_nodes) == "array") {
		for (let item in o.manual_nodes)
			push(raw_items, common.trim_str(item));
	}
	if (type(o.import_text) == "string" && length(common.trim_str(o.import_text)) > 0) {
		for (let tok in split(o.import_text, /[\r\n,;\s]+/)) {
			let t = common.trim_str(tok);
			if (t != "" && substr(t, 0, 1) != "#")
				push(raw_items, t);
		}
	}
	return raw_items;
}

function discover_nodes(opts) {
	let o = type(opts) == "object" ? opts : {};
	let max_nodes = int(o.max_nodes || DEFAULT_MAX_NODES);
	if (max_nodes < 1) max_nodes = 1;
	if (max_nodes > HARD_MAX_NODES) max_nodes = HARD_MAX_NODES;
	let use_dns = o.use_dns !== false;
	let do_tcp = o.check_tcp443 !== false;
	let use_ct = o.use_conntrack !== false;
	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();
	let emit_progress = type(o.on_progress) == "function" ? o.on_progress : null;

	let sources = [];
	let sources_seen = {};
	let add_source = function(s) {
		if (!sources_seen[s]) { sources_seen[s] = true; push(sources, s); }
	};

	let warnings = [];
	let filtered = [];
	let nodes = [];
	let dedup = {}; // key: family + "|" + (hostname || ip)

	// 1. Read /proc/net/nf_conntrack if enabled
	if (emit_progress) emit_progress("node_discovery:conntrack", 1, 3);
	let ct = use_ct ? read_conntrack_flows(o) : { available: false, flows: {}, reason: "disabled" };
	if (use_ct && !ct.available)
		push(warnings, "nf_conntrack not available (" + common.as_string(ct.reason) + "); continuing without conntrack");
	else if (ct.available)
		add_source("nf_conntrack");

	let add_node = function(hostname, ips, family, kind_info, bytes_seen) {
		let key = family + "|" + (hostname != "" ? lc(hostname) : ips[0]);
		if (dedup[key]) {
			// Merge IPs & bytes into existing deduplicated node
			let existing = dedup[key];
			for (let ip in ips) {
				if (index(existing.ips, ip) < 0) push(existing.ips, ip);
			}
			if (bytes_seen > existing.bytes_seen) existing.bytes_seen = bytes_seen;
			return;
		}
		if (length(nodes) >= max_nodes) {
			push(filtered, { entry: hostname || ips[0], family, reason: "max_nodes_limit" });
			return;
		}
		let tcp_state = "not_tested";
		if (do_tcp && !kind_info.fake_ip && !kind_info.forbidden && length(ips) > 0)
			tcp_state = probe_tcp443(hostname, ips[0], family, ipv6_cap);

		let rec = {
			hostname,
			ips,
			family,
			kind: kind_info.kind,
			fake_ip: kind_info.fake_ip,
			tcp443: tcp_state,
			bytes_seen: int(bytes_seen || 0)
		};
		dedup[key] = rec;
		push(nodes, rec);
	};

	// 2. Process manual / imported hostnames and IPs
	if (emit_progress) emit_progress("node_discovery:manual_dns", 2, 3);
	let inputs = parse_input_entries(o);
	if (length(inputs) > 0)
		add_source("manual");

	let seen_inputs = {};
	for (let entry in inputs) {
		let e = lc(common.trim_str(entry));
		if (e == "" || seen_inputs[e]) continue;
		seen_inputs[e] = true;

		if (ipv6.is_ipv4(e) || ipv6.is_ipv6(e)) {
			let fam = ipv6.is_ipv6(e) ? "ipv6" : "ipv4";
			let ki = classify_ip_kind(e, "");
			if (ki.forbidden) {
				push(filtered, { entry: e, family: fam, kind: ki.kind, reason: "local_or_forbidden_ip" });
				continue;
			}
			let b = (ct.flows[e] && ct.flows[e].bytes_seen) ? ct.flows[e].bytes_seen : 0;
			add_node("", [ e ], fam, ki, b);
			continue;
		}

		if (!transport.is_valid_domain(e)) {
			push(filtered, { entry: e, reason: "invalid_hostname" });
			continue;
		}

		if (!use_dns) {
			push(filtered, { entry: e, reason: "dns_disabled" });
			continue;
		}

		// DNS A + AAAA resolution
		add_source("dns");
		let bypass = transport.probe_dns_bypass(e, true);
		let rtx = transport.probe_dns_routex(e);

		let v4_list = length(bypass.ipv4_ips || []) > 0 ? bypass.ipv4_ips : (rtx.ipv4_ips || []);
		let v6_list = length(bypass.ipv6_ips || []) > 0 ? bypass.ipv6_ips : (rtx.ipv6_ips || []);

		let valid_v4 = [];
		let fake_v4 = [];
		for (let ip in v4_list) {
			let ki = classify_ip_kind(ip, e);
			if (ki.forbidden)
				push(filtered, { entry: e, ip, family: "ipv4", kind: ki.kind, reason: "local_or_forbidden_ip" });
			else if (ki.fake_ip)
				push(fake_v4, ip);
			else
				push(valid_v4, ip);
		}
		if (length(valid_v4) > 0) {
			let b4 = 0;
			for (let ip in valid_v4) if (ct.flows[ip]) b4 += ct.flows[ip].bytes_seen;
			add_node(e, valid_v4, "ipv4", classify_ip_kind(valid_v4[0], e), b4);
		} else if (length(fake_v4) > 0) {
			add_node(e, fake_v4, "ipv4", { kind: "fake_ip", fake_ip: true, forbidden: false }, 0);
		}

		let valid_v6 = [];
		let fake_v6 = [];
		for (let ip6 in v6_list) {
			let ki = classify_ip_kind(ip6, e);
			if (ki.forbidden)
				push(filtered, { entry: e, ip: ip6, family: "ipv6", kind: ki.kind, reason: "local_or_forbidden_ip" });
			else if (ki.fake_ip)
				push(fake_v6, ip6);
			else
				push(valid_v6, ip6);
		}
		if (length(valid_v6) > 0) {
			let b6 = 0;
			for (let ip6 in valid_v6) if (ct.flows[ip6]) b6 += ct.flows[ip6].bytes_seen;
			add_node(e, valid_v6, "ipv6", classify_ip_kind(valid_v6[0], e), b6);
		} else if (length(fake_v6) > 0) {
			add_node(e, fake_v6, "ipv6", { kind: "fake_ip", fake_ip: true, forbidden: false }, 0);
		}
	}

	// 3. Add Google & fake-IP TCP/443 flows observed directly in /proc/net/nf_conntrack
	if (emit_progress) emit_progress("node_discovery:finalize", 3, 3);
	if (ct.available) {
		let ct_list = [];
		for (let ip in ct.flows)
			push(ct_list, ct.flows[ip]);
		sort(ct_list, function(a, b) { return b.bytes_seen - a.bytes_seen; });

		for (let fl in ct_list) {
			let ki = classify_ip_kind(fl.ip, "");
			if (ki.forbidden) continue;
			// Only auto-include confirmed Google IPs or fake-IPs from conntrack (avoid unrelated HTTPS traffic)
			if (ki.kind != "google" && !ki.fake_ip) continue;
			// Skip if IP already represented under a discovered hostname
			let already = false;
			for (let n in nodes) {
				if (index(n.ips, fl.ip) >= 0) { already = true; break; }
			}
			if (already) continue;
			add_node("", [ fl.ip ], fl.family, ki, fl.bytes_seen);
		}
	}

	if (ipv6_cap.supported !== true)
		push(warnings, "IPv6 not supported (" + common.as_string(ipv6_cap.status) + "); IPv6 TCP/443 checks marked not_tested");

	return common.scrub_object({
		schema_version: SCHEMA_VERSION,
		type: RESULT_TYPE,
		success: true,
		timestamp: time(),
		timestamp_iso: common.now_iso(),
		source: sources,
		nodes,
		filtered,
		warnings
	});
}

function save_last_result(result) {
	common.ensure_lab_dirs();
	return common.write_json_atomic(NODES_LAST_FILE, common.scrub_object(result));
}

function load_last_result() {
	return common.read_json_file(NODES_LAST_FILE);
}

return {
	SCHEMA_VERSION,
	RESULT_TYPE,
	NODES_LAST_FILE,
	is_google_ip,
	is_googlevideo_host,
	classify_ip_kind,
	read_conntrack_flows,
	discover_nodes,
	save_last_result,
	load_last_result
};
