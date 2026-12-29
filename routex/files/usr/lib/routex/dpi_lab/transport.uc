#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Transport Diagnostics Engine (TSPU Classifier)
// Read-only diagnostics: never modifies UCI, never applies strategies, never restarts live services.
// Transport class is strictly separated from strategy quality scores (0..100).

let fs = require("fs");
let common = require("dpi_lab.common");
let ipv6 = require("dpi_lab.ipv6");
let sandbox = require("dpi_lab.sandbox");
let measurement = require("dpi_lab.measurement");
let utls = require("dpi_lab.utls");

const SCHEMA_VERSION = 1;
const RESULT_TYPE = "transport_result";
const TRANSPORT_LAST_FILE = common.DATA_DIR + "/transport_last.json";

const FOREIGN_SNI_HOST = "www.cloudflare.com";
const DEFAULT_CONNECT_TIMEOUT_SEC = 4;
const DEFAULT_PROBE_TIMEOUT_SEC = 8;
const DEFAULT_VOLUME_TIMEOUT_SEC = 12;
const MAX_SMALL_RESPONSE_BYTES = 65536;
const VOLUME_RANGE_END = 262143;       // 256 KB
const VOLUME_EXPECTED_BYTES = 262144;
const FREEZE_MIN_BYTES = 4096;
const FREEZE_MAX_BYTES = 200000;

const VALID_CLASSES = [ "open", "sni", "freeze", "ipdrop", "tlsstall", "inconclusive" ];
const VALID_RECOMMENDATIONS = [ "none", "strategy", "change_node", "strategy_or_change_node", "tunnel", "retry_later" ];

const DEFAULT_VOLUME_MIRRORS = [
	"https://proof.ovh.net/files/10Mb.dat",
	"https://nbg1-speed.hetzner.de/10MB.bin",
	"https://speedtest.tele2.net/10MB.zip"
];

// --- Validation & SSRF protection ---

function is_valid_domain(domain) {
	let d = lc(common.trim_str(domain));
	if (length(d) < 3 || length(d) > 253) return false;
	if (ipv6.is_ipv4(d) || ipv6.is_ipv6(d)) return false;
	if (!match(d, /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$/))
		return false;
	// Reject local/internal suffixes to prevent LAN SSRF
	if (match(d, /(^|\.)(localhost|local|lan|internal|home\.arpa|localdomain)$/))
		return false;
	return true;
}

function is_private_or_reserved_v4(ip) {
	let m = match(common.trim_str(ip), /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
	if (!m) return true;
	let a = int(m[1]), b = int(m[2]), c = int(m[3]), d = int(m[4]);
	if (a > 255 || b > 255 || c > 255 || d > 255) return true;
	if (a == 0) return true;                          // 0.0.0.0/8
	if (a == 10) return true;                         // 10.0.0.0/8 (RFC1918)
	if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 (CGNAT)
	if (a == 127) return true;                        // 127.0.0.0/8 (loopback)
	if (a == 169 && b == 254) return true;            // 169.254.0.0/16 (link-local)
	if (a == 172 && b >= 16 && b <= 31) return true;  // 172.16.0.0/12 (RFC1918)
	if (a == 192 && b == 168) return true;            // 192.168.0.0/16 (RFC1918)
	if (a >= 224) return true;                        // Multicast / reserved
	return false;
}

function is_public_routable_ip(ip) {
	let s = common.trim_str(ip);
	if (ipv6.is_ipv4(s)) {
		if (ipv6.is_fakeip_v4(s)) return false;
		return !is_private_or_reserved_v4(s);
	}
	if (ipv6.is_ipv6(s)) {
		if (ipv6.is_fakeip_v6(s)) return false;
		return ipv6.is_global_unicast_ipv6(s);
	}
	return false;
}

function validate_volume_url(url) {
	let u = common.trim_str(url);
	if (u == "") return { ok: false, error: "empty_url" };
	if (match(u, /[ \t\r\n"'`$;|<>\\]/))
		return { ok: false, error: "invalid_url_chars", message: "URL contains disallowed characters" };
	let m = match(u, /^https:\/\/([A-Za-z0-9._-]+)(:([0-9]{1,5}))?(\/[A-Za-z0-9._~\/?#@!$&'()*+,;=%-]*)?$/);
	if (!m)
		return { ok: false, error: "invalid_url_scheme", message: "Only HTTPS URLs with a valid hostname are allowed" };
	let host = lc(m[1]);
	if (!is_valid_domain(host))
		return { ok: false, error: "ssrf_blocked_host", message: "Host is not an allowed public domain: " + host };
	let port = m[3] ? int(m[3]) : 443;
	if (port != 443)
		return { ok: false, error: "invalid_port", message: "Only port 443 is allowed for transport probes" };
	return { ok: true, url: u, host, port };
}

// --- TLS error classifier (ported from tspu-class-test tls_err_class) ---

function classify_tls_error(stderr_text, curl_rc) {
	let e = lc(common.as_string(stderr_text));
	let rc = int(curl_rc || 0);
	if (rc == 0) return "OK";
	if (index(e, "reset by peer") >= 0 || index(e, "connection reset") >= 0 || index(e, "reset") >= 0)
		return "RST";
	if (index(e, "unexpected eof") >= 0 || index(e, "eof") >= 0)
		return "EOF";
	if (index(e, "timed out") >= 0 || index(e, "timeout") >= 0)
		return "TLS_TO";
	if (index(e, "handshake failure") >= 0)
		return "A-HSFLR";
	if (index(e, "protocol version") >= 0)
		return "A-PROTO";
	if (index(e, "unrecognized") >= 0)
		return "A-NOALPN";
	if (index(e, "no_application_protocol") >= 0 || index(e, "no application protocol") >= 0)
		return "A-NOAPP";
	if (index(e, "illegal_parameter") >= 0 || index(e, "illegal parameter") >= 0)
		return "A-ILLEG";
	if (index(e, "alert") >= 0)
		return "A-XX";
	if (index(e, "certificate") >= 0 || rc == 60)
		return "CERT";
	if (index(e, "empty reply") >= 0)
		return "DRP";
	return "TLS_ERR";
}

function is_foreign_tls_server_reply(curl_rc, tcp_ok, tls_class, stderr_text) {
	let rc = int(curl_rc || 0);
	if (rc == 0 || rc == 60) return true;
	if (rc == 35 && tcp_ok) {
		if (tls_class == "A-HSFLR" || tls_class == "A-PROTO" || tls_class == "A-NOALPN" ||
			tls_class == "A-NOAPP" || tls_class == "A-ILLEG" || tls_class == "A-XX" || tls_class == "CERT")
			return true;
	}
	return false;
}

// --- DNS checks (via RouteX and bypassing RouteX/FakeIP via DoH) ---

function probe_dns_routex(domain) {
	let resolved = measurement.resolve_service_ips({ domains: [ domain ] });
	let v4 = [];
	let v6 = [];
	let fakeip_v4 = false;
	let fakeip_v6 = false;
	for (let ip in (resolved.ipv4_ips || [])) {
		if (ipv6.is_fakeip_v4(ip)) fakeip_v4 = true;
		push(v4, ip);
	}
	for (let ip6 in (resolved.ipv6_ips || [])) {
		if (ipv6.is_fakeip_v6(ip6)) fakeip_v6 = true;
		push(v6, ip6);
	}
	return {
		ok: length(v4) > 0 || length(v6) > 0,
		resolver: "routex_local",
		ipv4_ips: v4,
		ipv6_ips: v6,
		fakeip: fakeip_v4 || fakeip_v6
	};
}

function doh_query_type(domain, qtype) {
	if (!common.cmd_exists("curl"))
		return { ok: false, ips: [], error: "curl_unavailable" };

	let endpoints = [
		"https://dns.google/resolve?name=" + domain + "&type=" + qtype,
		"https://cloudflare-dns.com/dns-query?name=" + domain + "&type=" + qtype
	];
	let want_type = (qtype == "AAAA") ? 28 : 1;

	for (let ep in endpoints) {
		let cmd = "curl -sS --noproxy '*' --connect-timeout 3 --max-time 5 --max-filesize 32768 " +
			"-H 'Accept: application/dns-json' " + common.shell_quote(ep);
		let r = common.capture_cmd(cmd);
		if (r.code != 0 || length(common.trim_str(r.out)) == 0)
			continue;
		let parsed = null;
		try {
			parsed = json(r.out);
		} catch (e) {
			parsed = null;
		}
		if (type(parsed) != "object" || type(parsed.Answer) != "array")
			continue;
		let ips = [];
		let seen = {};
		for (let ans in parsed.Answer) {
			if (type(ans) != "object" || int(ans.type || 0) != want_type)
				continue;
			let ip = common.trim_str(ans.data);
			if (qtype == "A" && ipv6.is_ipv4(ip) && !seen[ip]) {
				seen[ip] = true;
				push(ips, ip);
			} else if (qtype == "AAAA" && ipv6.is_ipv6(ip) && !seen[ip]) {
				seen[ip] = true;
				push(ips, ip);
			}
		}
		if (length(ips) > 0)
			return { ok: true, ips, provider: index(ep, "dns.google") >= 0 ? "dns.google" : "cloudflare-dns" };
	}
	return { ok: false, ips: [], error: "doh_unavailable" };
}

function probe_dns_bypass(domain, include_ipv6) {
	let a = doh_query_type(domain, "A");
	let aaaa = include_ipv6 ? doh_query_type(domain, "AAAA") : { ok: false, ips: [] };
	let v4 = [];
	let v6 = [];
	for (let ip in (a.ips || [])) {
		if (is_public_routable_ip(ip)) push(v4, ip);
	}
	for (let ip6 in (aaaa.ips || [])) {
		if (is_public_routable_ip(ip6)) push(v6, ip6);
	}
	return {
		ok: length(v4) > 0 || length(v6) > 0,
		resolver: "doh_bypass",
		provider: a.provider || aaaa.provider || null,
		ipv4_ips: v4,
		ipv6_ips: v6,
		error: (length(v4) > 0 || length(v6) > 0) ? null : (a.error || "doh_unavailable")
	};
}

// --- Low-level safe HTTPS probe (no redirects, bounded size & time, clean temp files) ---

function format_resolve_ip(ip, family) {
	return (family == "ipv6") ? ("[" + ip + "]") : ip;
}

function run_https_probe(opts) {
	let host = common.trim_str(opts.host);
	let ip = common.trim_str(opts.ip);
	let family = (opts.family == "ipv6") ? "ipv6" : "ipv4";
	let url = common.trim_str(opts.url || ("https://" + host + "/"));
	let connect_to = int(opts.connect_timeout_sec || DEFAULT_CONNECT_TIMEOUT_SEC);
	let max_to = int(opts.max_time_sec || DEFAULT_PROBE_TIMEOUT_SEC);
	let max_bytes = int(opts.max_bytes || MAX_SMALL_RESPONSE_BYTES);
	let range_end = opts.range_end != null ? int(opts.range_end) : null;
	let speed_limit = opts.speed_limit_bps != null ? int(opts.speed_limit_bps) : null;
	let speed_time = opts.speed_time_sec != null ? int(opts.speed_time_sec) : null;
	let verify_tls = opts.verify_tls === true;

	if (!is_valid_domain(host)) {
		return {
			ok: false, tcp_ok: false, tls_ok: false, http_code: 0,
			bytes: 0, elapsed_ms: 0, speed_kbps: 0, curl_rc: -1,
			tls_class: "INVALID", redirect_blocked: false, error: "invalid_domain"
		};
	}
	if (!is_public_routable_ip(ip)) {
		return {
			ok: false, tcp_ok: false, tls_ok: false, http_code: 0,
			bytes: 0, elapsed_ms: 0, speed_kbps: 0, curl_rc: -1,
			tls_class: "SSRF_BLOCKED", redirect_blocked: false, error: "ssrf_blocked_ip"
		};
	}

	let client = { ok: true, engine: "curl", binary: "curl", profile: null, hello: null, fallback_used: false };
	if (opts.utls_profile != null && opts.utls_profile != "") {
		client = utls.resolve_client(opts.utls_profile);
		if (!client.ok) {
			return {
				ok: false, tcp_ok: false, tls_ok: false, http_code: 0,
				bytes: 0, elapsed_ms: 0, speed_kbps: 0, curl_rc: -1,
				tls_class: "INVALID_UTLS", redirect_blocked: false, error: client.error
			};
		}
	}

	if (client.engine == "curl" && !common.cmd_exists("curl")) {
		return {
			ok: false, status: "unsupported", reason: "curl_not_found",
			tcp_ok: false, tls_ok: false, http_code: 0,
			bytes: 0, elapsed_ms: 0, speed_kbps: 0, curl_rc: -1,
			tls_class: "UNSUPPORTED", redirect_blocked: false, error: "curl_not_found"
		};
	}

	common.ensure_lab_dirs();
	let err_file = common.RUN_DIR + "/tr_err_" + common.current_pid() + "_" + int(clock()[1] || 0) + ".tmp";
	let fam_flag = (family == "ipv6") ? "-6" : "-4";
	let resolve_arg = host + ":443:" + format_resolve_ip(ip, family);

	let parts = [];
	if (client.engine == "utls") {
		push(parts, "UTLS_HELLO=" + common.shell_quote(client.hello));
		push(parts, common.shell_quote(client.binary));
	} else {
		push(parts, "curl");
	}
	push(parts, fam_flag);
	if (!verify_tls)
		push(parts, "-k");
	// Strictly NO -L (no redirects to arbitrary destinations)
	push(parts, "-sS", "--noproxy", "'*'");
	push(parts, "--connect-timeout", "" + connect_to);
	push(parts, "--max-time", "" + max_to);
	push(parts, "--max-filesize", "" + max_bytes);
	if (range_end != null && range_end > 0)
		push(parts, "-r", "0-" + range_end);
	if (speed_limit != null && speed_limit > 0 && speed_time != null && speed_time > 0)
		push(parts, "--speed-limit", "" + speed_limit, "--speed-time", "" + speed_time);
	push(parts, "--resolve", common.shell_quote(resolve_arg));
	push(parts, "-o", "/dev/null");
	push(parts, "-w", "'TR_MET:%{http_code}|%{time_connect}|%{time_appconnect}|%{time_total}|%{size_download}|%{speed_download}|%{redirect_url}\\n'");
	push(parts, common.shell_quote(url));

	let t0 = common.now_ms();
	let cmd = join(" ", parts) + " 2>" + common.shell_quote(err_file);
	let r = common.capture_cmd(cmd);
	let wall_ms = common.now_ms() - t0;

	let stderr_raw = fs.readfile(err_file) || "";
	if (fs.stat(err_file) != null)
		fs.unlink(err_file);

	let met_line = "";
	for (let line in split(common.as_string(r.out), /\r?\n/)) {
		if (index(line, "TR_MET:") == 0)
			met_line = substr(line, 7);
	}
	let m = split(common.trim_str(met_line), "|");
	let http_code = (length(m) >= 1 && match(m[0], /^\d+$/)) ? int(m[0]) : 0;
	let conn_s = length(m) >= 2 ? (+m[1] || 0) : 0;
	let tls_s = length(m) >= 3 ? (+m[2] || 0) : 0;
	let total_s = length(m) >= 4 ? (+m[3] || 0) : 0;
	let bytes = (length(m) >= 5 && match(m[4], /^\d+$/)) ? int(m[4]) : 0;
	let speed_bps = length(m) >= 6 ? (+m[5] || 0) : 0;
	let redirect_url = length(m) >= 7 ? common.trim_str(m[6]) : "";

	let tcp_ok = conn_s > 0 || http_code > 0;
	let tls_ok = tls_s > 0 || http_code > 0;
	let elapsed_ms = total_s > 0 ? int(total_s * 1000) : wall_ms;
	let speed_kbps = int(speed_bps / 1024);
	let tls_class = classify_tls_error(stderr_raw, r.code);

	// Detect blocked redirect to another host (we never follow redirects)
	let redirect_blocked = false;
	if (http_code >= 300 && http_code < 400 && redirect_url != "") {
		let rm = match(redirect_url, /^https?:\/\/([^\/:?#]+)/i);
		if (rm && lc(rm[1]) != lc(host))
			redirect_blocked = true;
	}

	let http_ok = (http_code >= 200 && http_code < 500) && !redirect_blocked;
	return {
		ok: r.code == 0 && http_ok,
		tcp_ok,
		tls_ok,
		http_code,
		bytes,
		elapsed_ms,
		speed_kbps,
		curl_rc: r.code,
		tls_class,
		client_engine: client.engine,
		fallback_used: client.fallback_used === true,
		redirect_blocked,
		error: r.code == 0 ? (redirect_blocked ? "redirect_blocked" : null) : (common.trim_str(stderr_raw) || ("curl_exit_" + r.code))
	};
}

// --- Volume freeze probe (requires 2-attempt confirmation; never declares freeze on 1 short probe) ---

function run_volume_probe(domain, ip, family, opts) {
	let o = type(opts) == "object" ? opts : {};
	let vol_url = "https://" + domain + "/";
	let vol_host = domain;
	let vol_ip = ip;

	if (o.volume_url != null && common.trim_str(o.volume_url) != "") {
		let v = validate_volume_url(o.volume_url);
		if (!v.ok) {
			return {
				tested: false,
				bytes: 0,
				stall_after_bytes: 0,
				elapsed_ms: 0,
				speed_kbps: 0,
				confirmed: false,
				stalled: false,
				error: v.error
			};
		}
		vol_url = v.url;
		vol_host = v.host;
		if (vol_host != domain) {
			let d_res = probe_dns_bypass(vol_host, family == "ipv6");
			let list = (family == "ipv6") ? d_res.ipv6_ips : d_res.ipv4_ips;
			if (length(list) == 0) {
				let r_res = probe_dns_routex(vol_host);
				list = (family == "ipv6") ? r_res.ipv6_ips : r_res.ipv4_ips;
			}
			let picked = null;
			for (let cand in list) {
				if (is_public_routable_ip(cand)) { picked = cand; break; }
			}
			if (!picked) {
				return {
					tested: false,
					bytes: 0,
					stall_after_bytes: 0,
					elapsed_ms: 0,
					speed_kbps: 0,
					confirmed: false,
					stalled: false,
					error: "volume_host_unresolved"
				};
			}
			vol_ip = picked;
		}
	}

	let p1 = run_https_probe({
		host: vol_host,
		ip: vol_ip,
		family,
		url: vol_url,
		connect_timeout_sec: DEFAULT_CONNECT_TIMEOUT_SEC,
		max_time_sec: int(o.volume_timeout_sec || DEFAULT_VOLUME_TIMEOUT_SEC),
		max_bytes: VOLUME_EXPECTED_BYTES + 4096,
		range_end: VOLUME_RANGE_END,
		speed_limit_bps: 1000,
		speed_time_sec: 5,
		utls_profile: o.utls_profile
	});

	let is_freeze_candidate = function(p) {
		let aborted = (p.curl_rc == 28 || p.curl_rc == 56 || p.curl_rc == 18);
		let partial_206 = (p.http_code == 206 && p.bytes < VOLUME_EXPECTED_BYTES);
		return (aborted || partial_206) && p.bytes >= FREEZE_MIN_BYTES && p.bytes <= FREEZE_MAX_BYTES;
	};

	let confirmed = false;
	let attempt2_bytes = 0;
	let stall_after = 0;

	if (is_freeze_candidate(p1)) {
		// Mandatory second confirmation attempt to avoid false-positive freeze on a single short probe
		let p2 = run_https_probe({
			host: vol_host,
			ip: vol_ip,
			family,
			url: vol_url,
			connect_timeout_sec: DEFAULT_CONNECT_TIMEOUT_SEC,
			max_time_sec: int(o.volume_timeout_sec || DEFAULT_VOLUME_TIMEOUT_SEC),
			max_bytes: VOLUME_EXPECTED_BYTES + 4096,
			range_end: VOLUME_RANGE_END,
			speed_limit_bps: 1000,
			speed_time_sec: 5,
			utls_profile: o.utls_profile
		});
		attempt2_bytes = p2.bytes;
		if (is_freeze_candidate(p2)) {
			confirmed = true;
			stall_after = int((p1.bytes + p2.bytes) / 2);
		}
	}

	return {
		tested: true,
		bytes: p1.bytes,
		attempt2_bytes,
		stall_after_bytes: confirmed ? stall_after : 0,
		elapsed_ms: p1.elapsed_ms,
		speed_kbps: p1.speed_kbps,
		http_code: p1.http_code,
		curl_rc: p1.curl_rc,
		stalled: confirmed,
		confirmed,
		error: p1.error
	};
}

// --- Isolated strategy TLS probe (read-only: uses sandbox.uc, never touches UCI or live service) ---

function run_strategy_probe(domain, ip, family, opts) {
	let o = type(opts) == "object" ? opts : {};
	let component = common.as_string(o.component || "zapret2");
	let strategy_opt = common.as_string(o.strategy_opt || "");
	let strategy_id = common.as_string(o.strategy_id || "transport_probe_strategy");

	if (strategy_opt == "") {
		return {
			tested: false,
			status: "skipped",
			component,
			reason: "no_strategy_specified"
		};
	}

	if (!common.cmd_exists("nft")) {
		return {
			tested: false,
			status: "skipped",
			component,
			reason: "nft_unavailable"
		};
	}

	let comp_info = sandbox.get_component_info(component);
	if (!comp_info || !comp_info.installed) {
		return {
			tested: false,
			status: "skipped",
			component,
			reason: "component_not_installed"
		};
	}

	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();
	if (family == "ipv6" && ipv6_cap.supported !== true) {
		return {
			tested: false,
			status: "not_tested",
			component,
			family: "ipv6",
			reason: ipv6_cap.reason || "IPv6 not supported"
		};
	}

	let sbx = sandbox.create_session({
		component,
		service: "transport_" + replace(domain, /[^A-Za-z0-9_]/g, "_"),
		strategy_id,
		strategy_opt,
		target_ips: family == "ipv4" ? [ ip ] : [],
		target_ipv6_ips: family == "ipv6" ? [ ip ] : [],
		settings: o.settings
	});
	if (!sbx.ok) {
		return {
			tested: false,
			status: "skipped",
			component,
			reason: sbx.error || "sandbox_unavailable",
			message: sbx.message
		};
	}

	let session = sbx.session;
	let val = sandbox.validate_session(session);
	if (!val.ok) {
		sandbox.cleanup_session(session);
		return {
			tested: false,
			status: "rejected",
			component,
			reason: val.error || "invalid_strategy",
			message: val.message
		};
	}

	let started = sandbox.start_session(session, val.comp);
	if (!started.ok) {
		sandbox.cleanup_session(session);
		return {
			tested: false,
			status: "failed",
			component,
			reason: started.error || "sandbox_start_failed",
			message: started.message
		};
	}

	// Never mark IPv6 strategy bypass successful if IPv6 sandbox set is inactive
	if (family == "ipv6" && session.ipv6_active !== true) {
		sandbox.cleanup_session(session);
		return {
			tested: false,
			status: "not_tested",
			component,
			family: "ipv6",
			reason: "IPv6 sandbox set is not active (bypass prevented)"
		};
	}

	sandbox.mark_measuring(session);
	let probe = null;
	try {
		probe = run_https_probe({
			host: domain,
			ip,
			family,
			connect_timeout_sec: DEFAULT_CONNECT_TIMEOUT_SEC,
			max_time_sec: DEFAULT_PROBE_TIMEOUT_SEC,
			utls_profile: o.utls_profile
		});
		sandbox.mark_completed(session);
	} catch (e) {
		sandbox.mark_failed(session, "Transport strategy probe exception: " + e);
		sandbox.cleanup_session(session);
		return {
			tested: false,
			status: "error",
			component,
			reason: "probe_exception",
			message: "" + e
		};
	}
	sandbox.cleanup_session(session);

	return {
		tested: true,
		status: "tested",
		component,
		strategy_id,
		family,
		sandbox_ipv6_active: session.ipv6_active === true,
		tcp_ok: probe.tcp_ok,
		tls_ok: probe.tls_ok,
		http_code: probe.http_code,
		bytes: probe.bytes,
		elapsed_ms: probe.elapsed_ms,
		curl_rc: probe.curl_rc,
		tls_class: probe.tls_class,
		ok: probe.ok
	};
}

// --- Pure classifier (deterministic, unit-testable) ---

function classify_transport(data) {
	let baseline = data.baseline || {};
	let correct = (data.sni_probe && data.sni_probe.correct_sni) || {};
	let foreign = (data.sni_probe && data.sni_probe.foreign_sni) || {};
	let vol = data.volume_probe || {};
	let strat = data.strategy_probe || {};
	let evidence = [];

	let classes = [];
	let confidence = 40;

	let base_open = baseline.tcp_ok === true && baseline.tls_ok === true && int(baseline.http_code || 0) >= 200 && int(baseline.http_code || 0) < 500;
	let freeze_confirmed = vol.confirmed === true && vol.stalled === true;
	let foreign_replied = is_foreign_tls_server_reply(foreign.curl_rc, foreign.tcp_ok, foreign.tls_class, foreign.error);
	let strategy_fixed = strat.tested === true && strat.tls_ok === true && !base_open;

	// Case 1: Baseline open
	if (base_open) {
		push(evidence, sprintf("Baseline HTTPS succeeded without bypass (HTTP %d, %d ms)", int(baseline.http_code || 0), int(baseline.elapsed_ms || 0)));
		if (freeze_confirmed) {
			push(classes, "freeze");
			push(evidence, sprintf("Confirmed volume freeze on 2 attempts (stalled around %d bytes)", int(vol.stall_after_bytes || vol.bytes || 0)));
			confidence = 85;
		} else {
			push(classes, "open");
			confidence = 90;
		}
	} else {
		// Never classify a general WAN outage (no default route / offline router) as ipdrop!
		if (data.wan_ok === false) {
			push(classes, "inconclusive");
			push(evidence, "General WAN connectivity check failed (no default route or upstream outage); refusing to classify as ipdrop");
			confidence = 10;
		} else if (correct.tcp_ok !== true && foreign.tcp_ok !== true) {
			if (foreign.curl_rc != null && correct.curl_rc != null) {
				push(classes, "ipdrop");
				push(evidence, sprintf("TCP 443 failed for both target SNI (rc=%d) and foreign SNI %s (rc=%d) on IP %s",
					int(correct.curl_rc), FOREIGN_SNI_HOST, int(foreign.curl_rc), common.as_string(data.ip)));
				confidence = 86;
			} else {
				push(classes, "inconclusive");
				push(evidence, "Insufficient TCP probe data to distinguish ipdrop from local outage");
				confidence = 25;
			}
		} else if (foreign_replied || strategy_fixed) {
			push(classes, "sni");
			if (foreign_replied) {
				push(evidence, sprintf("Target SNI failed (%s, rc=%d) while foreign SNI %s reached TLS server (%s, rc=%d)",
					common.as_string(correct.tls_class), int(correct.curl_rc || 0), FOREIGN_SNI_HOST,
					common.as_string(foreign.tls_class), int(foreign.curl_rc || 0)));
				confidence = 82;
			}
			if (strategy_fixed) {
				push(evidence, sprintf("Isolated %s strategy succeeded (HTTP %d, TLS ok) where baseline failed",
					common.as_string(strat.component), int(strat.http_code || 0)));
				confidence = confidence >= 82 ? 92 : 85;
			}
		} else if (correct.tcp_ok === true || foreign.tcp_ok === true) {
			push(classes, "tlsstall");
			push(evidence, sprintf("TCP 443 connected, but TLS handshake stalled/failed for both target (%s) and foreign SNI (%s)",
				common.as_string(correct.tls_class), common.as_string(foreign.tls_class)));
			confidence = 72;
		} else {
			push(classes, "inconclusive");
			push(evidence, "Probe results were insufficient for reliable classification");
			confidence = 25;
		}

		if (freeze_confirmed) {
			push(classes, "freeze");
			push(evidence, sprintf("Confirmed volume freeze on 2 attempts (stalled around %d bytes)", int(vol.stall_after_bytes || vol.bytes || 0)));
			if (confidence < 82) confidence = 82;
		}
	}

	if (length(classes) == 0) {
		push(classes, "inconclusive");
		confidence = 20;
	}

	// Recommendation mapping (strictly within VALID_RECOMMENDATIONS)
	let has_open = index(classes, "open") >= 0;
	let has_sni = index(classes, "sni") >= 0;
	let has_freeze = index(classes, "freeze") >= 0;
	let has_ipdrop = index(classes, "ipdrop") >= 0;
	let has_tlsstall = index(classes, "tlsstall") >= 0;

	let recommendation = "retry_later";
	if (has_open && !has_freeze)
		recommendation = "none";
	else if (has_freeze)
		recommendation = "tunnel";
	else if (has_ipdrop && (has_sni || has_tlsstall))
		recommendation = "strategy_or_change_node";
	else if (has_ipdrop)
		recommendation = "change_node";
	else if (has_sni || has_tlsstall)
		recommendation = "strategy";

	return {
		class: classes,
		confidence,
		evidence,
		recommendation
	};
}

// --- Full single-family diagnostic runner ---

function run_family_diagnostic(domain, ip, family, opts) {
	let o = type(opts) == "object" ? opts : {};
	let emit_progress = type(o.on_progress) == "function" ? o.on_progress : null;

	// 1. Baseline without strategy (also serves as correct_sni probe)
	if (emit_progress) emit_progress("transport:sni_probe:" + family, 2, 4);
	let base = run_https_probe({
		host: domain,
		ip,
		family,
		connect_timeout_sec: DEFAULT_CONNECT_TIMEOUT_SEC,
		max_time_sec: DEFAULT_PROBE_TIMEOUT_SEC,
		utls_profile: o.utls_profile
	});

	if (base.reason == "curl_not_found") {
		return {
			family,
			status: "unsupported",
			reason: "curl_not_found",
			ip,
			class: [ "inconclusive" ],
			confidence: 0,
			baseline: { tcp_ok: false, tls_ok: false, http_code: 0, bytes: 0, elapsed_ms: 0 },
			sni_probe: { correct_sni: {}, foreign_sni: {} },
			volume_probe: { bytes: 0, stall_after_bytes: 0, elapsed_ms: 0, speed_kbps: 0 },
			strategy_probe: { tested: false, status: "skipped", reason: "curl_not_found" },
			evidence: [ "curl binary is not installed (unsupported)" ],
			recommendation: "retry_later"
		};
	}

	let baseline = {
		tcp_ok: base.tcp_ok,
		tls_ok: base.tls_ok,
		http_code: base.http_code,
		bytes: base.bytes,
		elapsed_ms: base.elapsed_ms
	};

	let correct_sni = {
		host: domain,
		tcp_ok: base.tcp_ok,
		tls_ok: base.tls_ok,
		http_code: base.http_code,
		curl_rc: base.curl_rc,
		tls_class: base.tls_class,
		elapsed_ms: base.elapsed_ms,
		redirect_blocked: base.redirect_blocked
	};

	// 2. Foreign SNI probe to the SAME IP (verify_tls=true so CERT mismatch gives rc=60)
	let f_raw = run_https_probe({
		host: FOREIGN_SNI_HOST,
		ip,
		family,
		verify_tls: true,
		connect_timeout_sec: DEFAULT_CONNECT_TIMEOUT_SEC,
		max_time_sec: DEFAULT_PROBE_TIMEOUT_SEC
	});

	let foreign_sni = {
		host: FOREIGN_SNI_HOST,
		tcp_ok: f_raw.tcp_ok,
		tls_ok: f_raw.tls_ok,
		http_code: f_raw.http_code,
		curl_rc: f_raw.curl_rc,
		tls_class: f_raw.tls_class,
		tls_replied: is_foreign_tls_server_reply(f_raw.curl_rc, f_raw.tcp_ok, f_raw.tls_class, f_raw.error),
		elapsed_ms: f_raw.elapsed_ms
	};

	// 3. Optional isolated strategy probe (read-only sandbox)
	let strategy_probe = run_strategy_probe(domain, ip, family, o);

	// 4. Volume freeze probe (2-attempt confirmation)
	if (emit_progress) emit_progress("transport:volume_probe:" + family, 3, 4);
	let volume_probe = (base.tcp_ok || f_raw.tcp_ok || o.force_volume_probe === true)
		? run_volume_probe(domain, ip, family, o)
		: {
			tested: false,
			bytes: 0,
			stall_after_bytes: 0,
			elapsed_ms: 0,
			speed_kbps: 0,
			stalled: false,
			confirmed: false
		};

	let wan_ok = true;
	if (correct_sni.tcp_ok !== true && foreign_sni.tcp_ok !== true) {
		let wan = measurement.check_internet_connectivity();
		wan_ok = (wan && wan.ok === true);
	}

	let classified = classify_transport({
		ip,
		wan_ok,
		baseline,
		sni_probe: { correct_sni, foreign_sni },
		volume_probe,
		strategy_probe
	});

	return {
		family,
		status: wan_ok ? "tested" : "inconclusive",
		wan_ok,
		failure_reason: wan_ok ? null : "wan_offline",
		ip,
		class: classified.class,
		confidence: classified.confidence,
		baseline,
		sni_probe: { correct_sni, foreign_sni },
		volume_probe,
		strategy_probe,
		evidence: classified.evidence,
		recommendation: classified.recommendation
	};
}

// --- Top-level entry point ---

function run_diagnostic(opts) {
	let o = type(opts) == "object" ? opts : {};
	let domain = lc(common.trim_str(o.domain));

	if (!is_valid_domain(domain)) {
		return {
			schema_version: SCHEMA_VERSION,
			type: RESULT_TYPE,
			success: false,
			error: "invalid_domain",
			message: "Invalid or disallowed target domain: " + common.as_string(o.domain),
			domain,
			family: "ipv4",
			ip: "",
			class: [ "inconclusive" ],
			confidence: 0,
			evidence: [ "Target domain failed validation or SSRF allowlist" ],
			recommendation: "retry_later"
		};
	}

	if (o.utls_profile != null && o.utls_profile != "") {
		let uv = utls.validate_profile(o.utls_profile);
		if (!uv.ok) {
			return {
				schema_version: SCHEMA_VERSION,
				type: RESULT_TYPE,
				success: false,
				error: uv.error,
				message: uv.message,
				domain,
				family: "ipv4",
				ip: "",
				class: [ "inconclusive" ],
				confidence: 0,
				evidence: [ uv.message ],
				recommendation: "retry_later"
			};
		}
	}

	if (o.volume_url != null && common.trim_str(o.volume_url) != "") {
		let vv = validate_volume_url(o.volume_url);
		if (!vv.ok) {
			return {
				schema_version: SCHEMA_VERSION,
				type: RESULT_TYPE,
				success: false,
				error: vv.error,
				message: vv.message,
				domain,
				family: "ipv4",
				ip: "",
				class: [ "inconclusive" ],
				confidence: 0,
				evidence: [ vv.message ],
				recommendation: "retry_later"
			};
		}
	}

	let emit_progress = type(o.on_progress) == "function" ? o.on_progress : null;
	if (emit_progress) emit_progress("transport:dns", 1, 4);

	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();
	let dns_routex = probe_dns_routex(domain);
	let dns_bypass = probe_dns_bypass(domain, ipv6_cap.supported === true);

	// Pick target IPv4: explicit validated IP -> DoH bypass IP -> non-fakeip RouteX IP
	let ip4 = "";
	let ip6 = "";
	if (o.ip != null && common.trim_str(o.ip) != "") {
		let req_ip = common.trim_str(o.ip);
		if (!is_public_routable_ip(req_ip)) {
			return {
				schema_version: SCHEMA_VERSION,
				type: RESULT_TYPE,
				success: false,
				error: "ssrf_blocked_ip",
				message: "Target IP is private, loopback, link-local, or fake-IP: " + req_ip,
				domain,
				family: "ipv4",
				ip: "",
				class: [ "inconclusive" ],
				confidence: 0,
				evidence: [ "Explicit IP rejected by SSRF guard" ],
				recommendation: "retry_later"
			};
		}
		if (ipv6.is_ipv4(req_ip)) ip4 = req_ip;
		else if (ipv6.is_ipv6(req_ip)) ip6 = req_ip;
	}

	if (ip4 == "") {
		for (let c in (dns_bypass.ipv4_ips || [])) {
			if (is_public_routable_ip(c)) { ip4 = c; break; }
		}
	}
	if (ip4 == "") {
		for (let c in (dns_routex.ipv4_ips || [])) {
			if (is_public_routable_ip(c)) { ip4 = c; break; }
		}
	}

	if (ip6 == "" && ipv6_cap.supported === true) {
		for (let c in (dns_bypass.ipv6_ips || [])) {
			if (is_public_routable_ip(c)) { ip6 = c; break; }
		}
		if (ip6 == "") {
			for (let c in (dns_routex.ipv6_ips || [])) {
				if (is_public_routable_ip(c)) { ip6 = c; break; }
			}
		}
	}

	let fam_v4 = ip4 != ""
		? run_family_diagnostic(domain, ip4, "ipv4", o)
		: {
			family: "ipv4",
			status: "not_tested",
			ip: "",
			class: [ "inconclusive" ],
			confidence: 0,
			baseline: { tcp_ok: false, tls_ok: false, http_code: 0, bytes: 0, elapsed_ms: 0 },
			sni_probe: { correct_sni: {}, foreign_sni: {} },
			volume_probe: { bytes: 0, stall_after_bytes: 0, elapsed_ms: 0, speed_kbps: 0 },
			strategy_probe: {},
			evidence: [ dns_routex.fakeip ? "Only fake-IP returned by local DNS and DoH bypass unavailable" : "No routable IPv4 resolved for domain" ],
			recommendation: "retry_later"
		};

	let fam_v6;
	if (ipv6_cap.supported !== true) {
		fam_v6 = {
			family: "ipv6",
			status: "not_tested",
			capability_status: ipv6_cap.status,
			reason: ipv6_cap.reason || "IPv6 not configured",
			ip: "",
			class: [],
			confidence: 0,
			evidence: [],
			recommendation: "none"
		};
	} else if (ip6 == "") {
		fam_v6 = {
			family: "ipv6",
			status: "not_tested",
			capability_status: ipv6_cap.status,
			reason: "No routable IPv6 (AAAA) resolved for domain",
			ip: "",
			class: [],
			confidence: 0,
			evidence: [],
			recommendation: "none"
		};
	} else {
		fam_v6 = run_family_diagnostic(domain, ip6, "ipv6", o);
	}

	if (emit_progress) emit_progress("transport:classify", 4, 4);
	let primary = (fam_v4.status == "tested" || fam_v4.status == "unsupported") ? fam_v4 : ((fam_v6.status == "tested" || fam_v6.status == "unsupported") ? fam_v6 : fam_v4);
	let result = {
		schema_version: SCHEMA_VERSION,
		type: RESULT_TYPE,
		success: true,
		status: primary.status == "unsupported" ? "unsupported" : "ok",
		reason: primary.reason || null,
		timestamp: time(),
		timestamp_iso: common.now_iso(),
		domain,
		family: primary.family,
		ip: primary.ip,
		class: primary.class,
		confidence: primary.confidence,
		baseline: primary.baseline,
		sni_probe: primary.sni_probe,
		volume_probe: primary.volume_probe,
		strategy_probe: primary.strategy_probe,
		dns: {
			routex: dns_routex,
			bypass: dns_bypass
		},
		families: {
			ipv4: fam_v4,
			ipv6: fam_v6
		},
		evidence: primary.evidence,
		recommendation: primary.recommendation
	};

	return common.scrub_object(result);
}

function save_last_result(result) {
	common.ensure_lab_dirs();
	return common.write_json_atomic(TRANSPORT_LAST_FILE, common.scrub_object(result));
}

function load_last_result() {
	return common.read_json_file(TRANSPORT_LAST_FILE);
}

return {
	SCHEMA_VERSION,
	RESULT_TYPE,
	TRANSPORT_LAST_FILE,
	FOREIGN_SNI_HOST,
	VALID_CLASSES,
	VALID_RECOMMENDATIONS,
	is_valid_domain,
	is_public_routable_ip,
	validate_volume_url,
	classify_tls_error,
	probe_dns_routex,
	probe_dns_bypass,
	run_https_probe,
	run_volume_probe,
	run_strategy_probe,
	classify_transport,
	run_diagnostic,
	save_last_result,
	load_last_result
};
