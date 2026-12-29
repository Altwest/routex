#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Media / Videoplayback Range Probe Engine
// Read-only diagnostics with strict SSRF allowlist, SABR/UMP awareness, and expire validation.

let fs = require("fs");
let common = require("dpi_lab.common");
let ipv6 = require("dpi_lab.ipv6");
let sandbox = require("dpi_lab.sandbox");
let services_mod = require("dpi_lab.services");
let transport = require("dpi_lab.transport");
let utls = require("dpi_lab.utls");

const SCHEMA_VERSION = 1;
const RESULT_TYPE = "media_probe_result";
const MEDIA_PROBE_LAST_FILE = common.DATA_DIR + "/media_probe_last.json";

const DEFAULT_RANGE_BYTES = 262144; // 256 KB (0-262143)
const MIN_RANGE_BYTES = 4096;
const MAX_RANGE_BYTES = 1048576;    // 1 MB hard cap
const DEFAULT_TIMEOUT_SEC = 20;
const DEFAULT_CONNECT_TIMEOUT_SEC = 8;
const DEFAULT_SPEED_LIMIT_BPS = 20000;
const DEFAULT_SPEED_TIME_SEC = 8;

const BUILTIN_MEDIA_SUFFIXES = [
	"googlevideo.com",
	"youtube.com",
	"ytimg.com",
	"youtu.be",
	"ggpht.com"
];

function host_matches_suffix(host, suffix) {
	let h = lc(common.trim_str(host));
	let s = lc(common.trim_str(suffix));
	if (h == "" || s == "") return false;
	if (h == s) return true;
	let tail = "." + s;
	return length(h) > length(tail) && substr(h, length(h) - length(tail)) == tail;
}

function is_allowed_media_host(host) {
	let h = lc(common.trim_str(host));
	if (!transport.is_valid_domain(h))
		return false;

	for (let sfx in BUILTIN_MEDIA_SUFFIXES) {
		if (host_matches_suffix(h, sfx))
			return true;
	}

	// Also allow domains explicitly configured in DPI Lab services
	let svcs = services_mod.load_services();
	for (let svc in (svcs || [])) {
		for (let dom in (svc.domains || [])) {
			if (host_matches_suffix(h, dom))
				return true;
		}
	}
	return false;
}

function validate_media_url(raw_url) {
	let u = common.trim_str(raw_url);
	if (u == "")
		return { ok: false, error: "empty_url", message: "Media URL is required" };
	if (length(u) > 4096)
		return { ok: false, error: "url_too_long", message: "Media URL exceeds maximum length (4096)" };
	if (match(u, /[ \t\r\n"'`$;|<>\\]/))
		return { ok: false, error: "invalid_url_chars", message: "Media URL contains disallowed characters" };

	let m = match(u, /^https:\/\/([A-Za-z0-9._-]+)(:([0-9]{1,5}))?(\/[A-Za-z0-9._~\/?#@!$&'()*+,;=%-]*)?$/);
	if (!m)
		return { ok: false, error: "invalid_url_scheme", message: "Only HTTPS URLs with a valid hostname are allowed" };

	let host = lc(m[1]);
	let port = m[3] ? int(m[3]) : 443;
	if (port != 443)
		return { ok: false, error: "invalid_port", message: "Only HTTPS port 443 is allowed for media probes" };

	if (!is_allowed_media_host(host))
		return { ok: false, error: "ssrf_blocked_host", message: "Host is not in the allowed media/service domain allowlist: " + host };

	// Parse metadata from query string
	let is_sabr_url = match(lc(u), /([?&](sabr=1|rqh=1|ump=1)|vnd\.yt[-.]ump)/) != null;
	let has_videoplayback = index(lc(u), "videoplayback") >= 0;
	let has_mime_video = match(lc(u), /mime=video(%2f|\/)mp4/) != null;

	let expire_ts = 0;
	let em = match(u, /[?&]expire=([0-9]{9,12})/);
	if (em) expire_ts = int(em[1]);
	let now = time();
	let expired = expire_ts > 0 && expire_ts <= now;
	let expire_left_sec = (expire_ts > now) ? (expire_ts - now) : 0;

	return {
		ok: true,
		url: u,
		host,
		port,
		is_sabr_url,
		has_videoplayback,
		has_mime_video,
		expire_ts,
		expired,
		expire_left_sec
	};
}

function parse_response_headers(raw_hdr) {
	let content_type = "";
	let content_range = "";
	for (let line in split(common.as_string(raw_hdr), /\r?\n/)) {
		let m1 = match(line, /^[Cc]ontent-[Tt]ype:\s*(.+)$/);
		if (m1) content_type = common.trim_str(split(m1[1], ";")[0]);
		let m2 = match(line, /^[Cc]ontent-[Rr]ange:\s*(.+)$/);
		if (m2) content_range = common.trim_str(m2[1]);
	}
	return { content_type, content_range };
}

function is_sabr_content_type(ct) {
	let s = lc(common.trim_str(ct));
	return index(s, "vnd.yt-ump") >= 0 || index(s, "vnd.yt.ump") >= 0 || index(s, "sabr") >= 0;
}

function resolve_media_ip(host, family) {
	let want_v6 = (family == "ipv6");
	let dns_t0 = common.now_ms();
	let bypass = transport.probe_dns_bypass(host, want_v6);
	let list = want_v6 ? (bypass.ipv6_ips || []) : (bypass.ipv4_ips || []);
	let resolved_via = "doh_bypass";
	let fake_ip = false;

	if (length(list) == 0) {
		let r = transport.probe_dns_routex(host);
		list = want_v6 ? (r.ipv6_ips || []) : (r.ipv4_ips || []);
		resolved_via = "routex_local";
		fake_ip = r.fakeip === true;
	}

	let dns_ms = common.now_ms() - dns_t0;
	let selected = null;
	let blocked_reason = null;

	for (let ip in list) {
		if (ipv6.is_fakeip_v4(ip) || ipv6.is_fakeip_v6(ip)) {
			fake_ip = true;
			blocked_reason = "fake_ip_blocked";
			continue;
		}
		if (!transport.is_public_routable_ip(ip)) {
			blocked_reason = "ssrf_blocked_ip";
			continue;
		}
		selected = ip;
		break;
	}

	return {
		ok: selected != null,
		ip: selected,
		dns_ms,
		resolved_via,
		fake_ip,
		error: selected != null ? null : (blocked_reason || "dns_resolution_failed")
	};
}

function exec_range_probe(url_info, ip, family, opts) {
	let o = type(opts) == "object" ? opts : {};
	let expected_bytes = int(o.bytes || DEFAULT_RANGE_BYTES);
	if (expected_bytes < MIN_RANGE_BYTES) expected_bytes = MIN_RANGE_BYTES;
	if (expected_bytes > MAX_RANGE_BYTES) expected_bytes = MAX_RANGE_BYTES;
	let range_end = expected_bytes - 1;
	let timeout_sec = int(o.timeout_sec || DEFAULT_TIMEOUT_SEC);
	if (timeout_sec < 8) timeout_sec = 8;
	if (timeout_sec > 90) timeout_sec = 90;

	let client = { ok: true, engine: "curl", binary: "curl", profile: null, hello: null, fallback_used: false };
	if (o.utls_profile != null && o.utls_profile != "") {
		client = utls.resolve_client(o.utls_profile);
		if (!client.ok)
			return { ok: false, error: client.error, message: client.message };
	}

	if (client.engine == "curl" && !common.cmd_exists("curl")) {
		return {
			ok: false,
			status: "unsupported",
			reason: "curl_not_found",
			error: "curl_not_found",
			tcp_ok: false,
			tls_ok: false,
			connect_ms: 0,
			tls_ms: 0,
			http_code: 0,
			content_type: "",
			content_range: "",
			ttfb_ms: 0,
			bytes_received: 0,
			expected_bytes,
			duration_ms: 0,
			speed_kbps: 0,
			curl_rc: -1,
			sabr: url_info.is_sabr_url,
			data_phase: "unsupported",
			media_interpretation: "curl_not_found",
			stall: false,
			stall_after_bytes: 0,
			redirect_blocked: false,
			client_engine: "none",
			fallback_used: false,
			evidence: [ "curl binary is not installed (unsupported)" ]
		};
	}

	common.ensure_lab_dirs();
	let uniq = "" + common.current_pid() + "_" + int(clock()[1] || 0);
	let hdr_file = common.RUN_DIR + "/mp_hdr_" + uniq + ".tmp";
	let err_file = common.RUN_DIR + "/mp_err_" + uniq + ".tmp";

	let fam_flag = (family == "ipv6") ? "-6" : "-4";
	let resolve_ip = (family == "ipv6") ? ("[" + ip + "]") : ip;
	let resolve_arg = url_info.host + ":443:" + resolve_ip;

	let parts = [];
	if (client.engine == "utls") {
		push(parts, "UTLS_HELLO=" + common.shell_quote(client.hello));
		push(parts, common.shell_quote(client.binary));
	} else {
		push(parts, "curl");
	}
	// Strictly NO -L (redirects to arbitrary hosts are forbidden)
	push(parts, fam_flag, "-k", "-sS", "--noproxy", "'*'");
	push(parts, "--connect-timeout", "" + DEFAULT_CONNECT_TIMEOUT_SEC);
	push(parts, "--max-time", "" + timeout_sec);
	push(parts, "--max-filesize", "" + (expected_bytes + 8192));
	push(parts, "--speed-limit", "" + DEFAULT_SPEED_LIMIT_BPS, "--speed-time", "" + DEFAULT_SPEED_TIME_SEC);
	push(parts, "-H", "'Accept: */*'", "-H", "'Referer: https://www.youtube.com/'", "-H", "'Origin: https://www.youtube.com'");
	push(parts, "-r", "0-" + range_end);
	push(parts, "--resolve", common.shell_quote(resolve_arg));
	push(parts, "-D", common.shell_quote(hdr_file));
	push(parts, "-o", "/dev/null");
	push(parts, "-w", "'MP_MET:%{http_code}|%{time_connect}|%{time_appconnect}|%{time_starttransfer}|%{time_total}|%{size_download}|%{speed_download}|%{redirect_url}\\n'");
	push(parts, common.shell_quote(url_info.url));

	let t0 = common.now_ms();
	let r = common.capture_cmd(join(" ", parts) + " 2>" + common.shell_quote(err_file));
	let wall_ms = common.now_ms() - t0;

	let hdr_raw = fs.readfile(hdr_file) || "";
	let err_raw = fs.readfile(err_file) || "";
	if (fs.stat(hdr_file) != null) fs.unlink(hdr_file);
	if (fs.stat(err_file) != null) fs.unlink(err_file);

	let hdr = parse_response_headers(hdr_raw);
	let met_line = "";
	for (let line in split(common.as_string(r.out), /\r?\n/)) {
		if (index(line, "MP_MET:") == 0)
			met_line = substr(line, 7);
	}
	let m = split(common.trim_str(met_line), "|");
	let http_code = (length(m) >= 1 && match(m[0], /^\d+$/)) ? int(m[0]) : 0;
	let conn_ms = length(m) >= 2 ? int((+m[1] || 0) * 1000) : 0;
	let tls_ms = length(m) >= 3 ? int((+m[2] || 0) * 1000) : 0;
	let ttfb_ms = length(m) >= 4 ? int((+m[3] || 0) * 1000) : 0;
	let total_ms = length(m) >= 5 ? int((+m[4] || 0) * 1000) : wall_ms;
	let bytes_received = (length(m) >= 6 && match(m[5], /^\d+$/)) ? int(m[5]) : 0;
	let speed_kbps = length(m) >= 7 ? int((+m[6] || 0) / 1024) : 0;
	let redirect_url = length(m) >= 8 ? common.trim_str(m[7]) : "";

	let tcp_ok = conn_ms > 0 || http_code > 0;
	let tls_ok = tls_ms > 0 || http_code > 0;

	let redirect_blocked = false;
	if (http_code >= 300 && http_code < 400 && redirect_url != "") {
		let rm = match(redirect_url, /^https?:\/\/([^\/:?#]+)/i);
		if (rm && lc(rm[1]) != lc(url_info.host))
			redirect_blocked = true;
	}

	let sabr_detected = url_info.is_sabr_url || is_sabr_content_type(hdr.content_type);
	let evidence = [];
	let data_phase = "inconclusive";
	let status = "inconclusive";
	let media_interpretation = "unknown";
	let stall = false;
	let stall_after_bytes = 0;

	if (redirect_blocked) {
		data_phase = "inconclusive";
		status = "redirect_blocked";
		media_interpretation = "redirect_blocked";
		push(evidence, "Cross-host redirect blocked (no curl -L)");
	} else if (!tcp_ok) {
		data_phase = "tcp_failure";
		status = "tcp_failure";
		media_interpretation = "transport_failure";
		push(evidence, sprintf("TCP 443 connection failed (curl_rc=%d)", r.code));
	} else if (!tls_ok && http_code == 0) {
		data_phase = "tls_failure";
		status = "tls_failure";
		media_interpretation = "transport_failure";
		push(evidence, sprintf("TLS handshake failed (curl_rc=%d, %s)", r.code, transport.classify_tls_error(err_raw, r.code)));
	} else if (http_code == 403 || http_code == 410) {
		data_phase = "expired_url";
		status = "expired_url";
		media_interpretation = "expired_or_rejected";
		push(evidence, sprintf("HTTP %d returned for media URL (likely expired or rejected signature)", http_code));
	} else if (sabr_detected && bytes_received < expected_bytes) {
		// Honest SABR/UMP handling: short GET Range is a control/service response, NOT data_stall
		data_phase = "sabr_ump_control_response";
		status = "service_response";
		media_interpretation = "sabr_ump_control_response";
		stall = false;
		push(evidence, sprintf("SABR/UMP detected (received %d B on GET Range); player uses POST UMP, short GET is not a data stall", bytes_received));
	} else if ((r.code == 28 || r.code == 56 || r.code == 18) && bytes_received >= 4096 && bytes_received < expected_bytes) {
		data_phase = "data_stall";
		status = "data_stall";
		media_interpretation = "data_phase_stall";
		stall = true;
		stall_after_bytes = bytes_received;
		push(evidence, sprintf("Data-phase stall/abort at %d B (curl_rc=%d, expected %d B)", bytes_received, r.code, expected_bytes));
	} else if (http_code == 206 && r.code == 0 && bytes_received >= expected_bytes) {
		data_phase = "complete";
		status = "complete";
		media_interpretation = "media_stream";
		push(evidence, sprintf("Full HTTP 206 Range received (%d B, TTFB %d ms, %d KB/s)", bytes_received, ttfb_ms, speed_kbps));
	} else if (http_code == 206 && r.code == 0 && bytes_received > 0 && bytes_received < expected_bytes) {
		data_phase = "partial";
		status = "partial";
		media_interpretation = "partial_range_response";
		push(evidence, sprintf("Partial HTTP 206 received (%d / %d B without curl error)", bytes_received, expected_bytes));
	} else if (http_code == 200) {
		if (bytes_received >= expected_bytes) {
			data_phase = "complete";
			status = "complete";
			media_interpretation = "media_stream";
			push(evidence, sprintf("HTTP 200 received %d B (server ignored Range header)", bytes_received));
		} else {
			data_phase = "inconclusive";
			status = "inconclusive";
			media_interpretation = "range_ignored";
			push(evidence, sprintf("HTTP 200 instead of 206 with %d B received", bytes_received));
		}
	} else {
		data_phase = "inconclusive";
		status = "inconclusive";
		media_interpretation = "short_or_unexpected";
		push(evidence, sprintf("Unexpected media probe response (http=%d, curl_rc=%d, bytes=%d)", http_code, r.code, bytes_received));
	}

	return {
		ok: !redirect_blocked,
		tcp_ok,
		tls_ok,
		connect_ms: conn_ms,
		tls_ms,
		http_code,
		content_type: hdr.content_type,
		content_range: hdr.content_range,
		ttfb_ms,
		bytes_received,
		expected_bytes,
		duration_ms: total_ms > 0 ? total_ms : wall_ms,
		speed_kbps,
		curl_rc: r.code,
		sabr: sabr_detected,
		data_phase,
		status,
		media_interpretation,
		stall,
		stall_after_bytes,
		redirect_blocked,
		client_engine: client.engine,
		fallback_used: client.fallback_used === true,
		evidence
	};
}

function run_strategy_media_probe(url_info, ip, family, opts) {
	let o = type(opts) == "object" ? opts : {};
	let component = common.as_string(o.component || "zapret2");
	let strategy_opt = common.as_string(o.strategy_opt || "");
	let strategy_id = common.as_string(o.strategy_id || "media_probe_strategy");

	if (strategy_opt == "")
		return { tested: false, status: "skipped", component, reason: "no_strategy_specified" };
	if (!common.cmd_exists("nft"))
		return { tested: false, status: "skipped", component, reason: "nft_unavailable" };

	let comp_info = sandbox.get_component_info(component);
	if (!comp_info || !comp_info.installed)
		return { tested: false, status: "skipped", component, reason: "component_not_installed" };

	let sbx = sandbox.create_session({
		component,
		service: "media_" + replace(url_info.host, /[^A-Za-z0-9_]/g, "_"),
		strategy_id,
		strategy_opt,
		target_ips: family == "ipv4" ? [ ip ] : [],
		target_ipv6_ips: family == "ipv6" ? [ ip ] : [],
		settings: o.settings
	});
	if (!sbx.ok)
		return { tested: false, status: "skipped", component, reason: sbx.error || "sandbox_unavailable" };

	let session = sbx.session;
	let val = sandbox.validate_session(session);
	if (!val.ok) {
		sandbox.cleanup_session(session);
		return { tested: false, status: "rejected", component, reason: val.error || "invalid_strategy" };
	}
	let started = sandbox.start_session(session, val.comp);
	if (!started.ok) {
		sandbox.cleanup_session(session);
		return { tested: false, status: "failed", component, reason: started.error || "sandbox_start_failed" };
	}
	if (family == "ipv6" && session.ipv6_active !== true) {
		sandbox.cleanup_session(session);
		return { tested: false, status: "not_tested", component, family: "ipv6", reason: "IPv6 sandbox set not active" };
	}

	sandbox.mark_measuring(session);
	let res = null;
	try {
		res = exec_range_probe(url_info, ip, family, o);
		sandbox.mark_completed(session);
	} catch (e) {
		sandbox.mark_failed(session, "Media strategy probe exception: " + e);
		sandbox.cleanup_session(session);
		return { tested: false, status: "error", component, reason: "probe_exception", message: "" + e };
	}
	sandbox.cleanup_session(session);

	res.tested = true;
	res.component = component;
	res.strategy_id = strategy_id;
	return res;
}

function run_media_probe(opts) {
	let o = type(opts) == "object" ? opts : {};
	let family = (o.family == "ipv6") ? "ipv6" : "ipv4";

	let uv = validate_media_url(o.url);
	if (!uv.ok) {
		return {
			schema_version: SCHEMA_VERSION,
			type: RESULT_TYPE,
			success: false,
			error: uv.error,
			message: uv.message,
			domain: "",
			url_status: "invalid",
			status: "inconclusive",
			family,
			http_code: 0,
			content_type: "",
			ttfb_ms: 0,
			bytes_received: 0,
			duration_ms: 0,
			speed_kbps: 0,
			data_phase: "inconclusive",
			stall: false,
			baseline: {},
			strategy_probe: {},
			evidence: [ uv.message ]
		};
	}

	if (o.utls_profile != null && o.utls_profile != "") {
		let pval = utls.validate_profile(o.utls_profile);
		if (!pval.ok) {
			return {
				schema_version: SCHEMA_VERSION,
				type: RESULT_TYPE,
				success: false,
				error: pval.error,
				message: pval.message,
				domain: uv.host,
				url_status: "valid",
				status: "inconclusive",
				family,
				http_code: 0,
				content_type: "",
				ttfb_ms: 0,
				bytes_received: 0,
				duration_ms: 0,
				speed_kbps: 0,
				data_phase: "inconclusive",
				stall: false,
				baseline: {},
				strategy_probe: {},
				evidence: [ pval.message ]
			};
		}
	}

	// Already expired URL -> return expired_url immediately without network traffic
	if (uv.expired) {
		return {
			schema_version: SCHEMA_VERSION,
			type: RESULT_TYPE,
			success: true,
			timestamp: time(),
			timestamp_iso: common.now_iso(),
			domain: uv.host,
			url_status: "expired_url",
			status: "expired_url",
			retryable: true,
			family,
			http_code: 0,
			content_type: "",
			ttfb_ms: 0,
			bytes_received: 0,
			duration_ms: 0,
			speed_kbps: 0,
			data_phase: "expired_url",
			stall: false,
			baseline: {},
			strategy_probe: {},
			evidence: [ sprintf("URL expire=%d is in the past; fetch a fresh videoplayback URL", uv.expire_ts) ]
		};
	}

	// IPv6 capability check
	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();
	if (family == "ipv6" && ipv6_cap.supported !== true) {
		return {
			schema_version: SCHEMA_VERSION,
			type: RESULT_TYPE,
			success: true,
			timestamp: time(),
			timestamp_iso: common.now_iso(),
			domain: uv.host,
			url_status: "valid",
			status: "unsupported",
			ipv6_status: "not_tested",
			family: "ipv6",
			http_code: 0,
			content_type: "",
			ttfb_ms: 0,
			bytes_received: 0,
			duration_ms: 0,
			speed_kbps: 0,
			data_phase: "unsupported",
			stall: false,
			baseline: {},
			strategy_probe: {},
			evidence: [ ipv6_cap.reason || "IPv6 not supported in current environment" ]
		};
	}

	// DNS resolution & post-DNS SSRF check before connecting
	let emit_progress = type(o.on_progress) == "function" ? o.on_progress : null;
	if (emit_progress) emit_progress("media_probe:dns", 1, 3);
	let dns = resolve_media_ip(uv.host, family);
	if (!dns.ok) {
		let is_ssrf = (dns.error == "ssrf_blocked_ip" || dns.error == "fake_ip_blocked");
		return {
			schema_version: SCHEMA_VERSION,
			type: RESULT_TYPE,
			success: !is_ssrf,
			error: is_ssrf ? dns.error : null,
			timestamp: time(),
			timestamp_iso: common.now_iso(),
			domain: uv.host,
			url_status: "valid",
			status: is_ssrf ? dns.error : "inconclusive",
			family,
			dns,
			http_code: 0,
			content_type: "",
			ttfb_ms: 0,
			bytes_received: 0,
			duration_ms: 0,
			speed_kbps: 0,
			data_phase: "inconclusive",
			stall: false,
			baseline: {},
			strategy_probe: {},
			evidence: [ "DNS resolution failed or returned disallowed IP (" + common.as_string(dns.error) + ")" ]
		};
	}

	if (emit_progress) emit_progress("media_probe:range_probe", 2, 3);
	let base = exec_range_probe(uv, dns.ip, family, o);
	if (emit_progress) emit_progress("media_probe:strategy_probe", 3, 3);
	let strat = base.reason == "curl_not_found"
		? { tested: false, status: "skipped", reason: "curl_not_found" }
		: run_strategy_media_probe(uv, dns.ip, family, o);

	let result = {
		schema_version: SCHEMA_VERSION,
		type: RESULT_TYPE,
		success: !base.redirect_blocked,
		error: base.redirect_blocked ? "redirect_blocked" : null,
		reason: base.reason || null,
		timestamp: time(),
		timestamp_iso: common.now_iso(),
		domain: uv.host,
		ip: dns.ip,
		dns,
		url_status: base.data_phase == "expired_url" ? "expired_url" : "valid",
		status: base.status,
		media_interpretation: base.media_interpretation,
		retryable: base.data_phase == "expired_url",
		family,
		http_code: base.http_code,
		content_type: base.content_type,
		content_range: base.content_range,
		ttfb_ms: base.ttfb_ms,
		bytes_received: base.bytes_received,
		duration_ms: base.duration_ms,
		speed_kbps: base.speed_kbps,
		data_phase: base.data_phase,
		stall: base.stall,
		stall_after_bytes: base.stall_after_bytes,
		baseline: base,
		strategy_probe: strat,
		evidence: base.evidence
	};

	return common.scrub_object(result);
}

function save_last_result(result) {
	common.ensure_lab_dirs();
	return common.write_json_atomic(MEDIA_PROBE_LAST_FILE, common.scrub_object(result));
}

function load_last_result() {
	return common.read_json_file(MEDIA_PROBE_LAST_FILE);
}

return {
	SCHEMA_VERSION,
	RESULT_TYPE,
	MEDIA_PROBE_LAST_FILE,
	is_allowed_media_host,
	validate_media_url,
	resolve_media_ip,
	run_media_probe,
	save_last_result,
	load_last_result
};
