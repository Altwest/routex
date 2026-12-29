#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Measurement Engine
// Performs DNS, TCP, TLS, HTTP/HTTPS, Repeatability, Latency, Throughput, Error Rate, and CPU/RAM checks.
// Reuses existing RouteX service_check_probe for DNS/TCP/TLS/HTTP without duplication.

let common = require("dpi_lab.common");
let ipv6 = require("dpi_lab.ipv6");
let utls = require("dpi_lab.utls");
let sc_probe = require("service_check.service_check_probe");

const DEFAULT_REPEAT_COUNT = 3;
const CONNECTIVITY_CHECK_URL = "https://www.gstatic.com/generate_204";

// Pre-check general internet connectivity to distinguish network loss from strategy failure
function check_internet_connectivity() {
	if (!common.cmd_exists("curl"))
		return { ok: true, skipped: true };
	let r = common.capture_cmd("curl -sS -o /dev/null --max-time 4 --connect-timeout 3 -w '%{http_code}' " + common.shell_quote(CONNECTIVITY_CHECK_URL));
	let code = int(common.trim_str(r.out) || 0);
	return {
		ok: r.code == 0 && code >= 200 && code < 500,
		http_code: code
	};
}

// Resolve AAAA records for a domain (IPv6)
function probe_dns_aaaa(host, resolver) {
	if (ipv6.is_ipv6(host)) {
		return { ok: true, ms: 0, ips: [ host ], error_code: null };
	}
	let srv = resolver || "127.0.0.1";
	let t0 = common.now_ms();
	let ips = [];
	let seen = {};

	if (common.cmd_exists("dig")) {
		let r = common.capture_cmd("dig @" + common.shell_quote(srv) + " " + common.shell_quote(host) + " AAAA +short +time=3 +tries=1");
		for (let line in split(common.trim_str(r.out), /\r?\n/)) {
			let l = common.trim_str(line);
			if (ipv6.is_ipv6(l) && !seen[l]) {
				seen[l] = true;
				push(ips, l);
			}
		}
	} else if (common.cmd_exists("nslookup")) {
		let r = common.capture_cmd("nslookup -type=AAAA " + common.shell_quote(host) + " " + common.shell_quote(srv));
		let past_name = false;
		for (let line in split(common.as_string(r.out), /\r?\n/)) {
			if (match(line, /^Name:/)) { past_name = true; continue; }
			if (!past_name) continue;
			let m = match(line, /Address(\s+[0-9]+)?:[ \t]*([0-9A-Fa-f:]+)/);
			if (m && m[2] && ipv6.is_ipv6(m[2]) && !seen[m[2]]) {
				seen[m[2]] = true;
				push(ips, m[2]);
			}
		}
	}

	return {
		ok: length(ips) > 0,
		ms: common.now_ms() - t0,
		ips,
		error_code: length(ips) > 0 ? null : "no_aaaa"
	};
}

// Resolve all target IPs (IPv4 and IPv6, separated by family) for a service
function resolve_service_ips(service, opts) {
	let o = type(opts) == "object" ? opts : {};
	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();
	let ipv4_ips = [];
	let ipv6_ips = [];
	let seen4 = {};
	let seen6 = {};
	let dns_results = [];
	for (let domain in (service.domains || [])) {
		let d = sc_probe.probe_dns(domain, "router", null);
		let d6 = probe_dns_aaaa(domain, null);
		push(dns_results, {
			domain,
			ok: d.ok,
			ms: d.ms,
			ip: d.ip,
			ipv6_ips: d6.ips,
			error_code: d.error_code
		});
		if (d.ok && type(d.ips) == "array") {
			for (let ip in d.ips) {
				if (ipv6.is_ipv4(ip) && !seen4[ip]) {
					seen4[ip] = true;
					push(ipv4_ips, ip);
				}
			}
		}
		if (d6.ok && type(d6.ips) == "array") {
			for (let ip6 in d6.ips) {
				if (ipv6.is_ipv6(ip6) && !seen6[ip6]) {
					seen6[ip6] = true;
					push(ipv6_ips, ip6);
				}
			}
		}
	}
	return {
		ok: length(ipv4_ips) > 0 || (ipv6_cap.supported === true && length(ipv6_ips) > 0),
		ips: ipv4_ips,
		ipv4_ips,
		ipv6_ips,
		ipv6_capability: ipv6_cap,
		dns_results
	};
}

// Single HTTP/HTTPS probe with timing, throughput (KB/s), explicit address family, and optional uTLS fallback
function probe_http_throughput(url, timeout_sec, opts) {
	let o = type(opts) == "object" ? opts : {};
	let to = int(timeout_sec || 6);
	let fam = (o.family == "ipv6") ? "ipv6" : "ipv4";
	let fam_flag = (fam == "ipv6") ? "-6" : "-4";

	let client = {
		ok: true,
		engine: "curl",
		binary: "curl",
		profile: null,
		hello: null,
		fallback_used: false
	};
	if (o.utls_profile != null && o.utls_profile != "") {
		client = utls.resolve_client(o.utls_profile);
		if (!client.ok) {
			return {
				ok: false,
				family: fam,
				client_engine: "invalid",
				utls_profile: common.as_string(o.utls_profile),
				fallback_used: false,
				http_code: 0,
				connect_ms: 0,
				tls_ms: 0,
				total_ms: 0,
				speed_kbps: 0,
				size_bytes: 0,
				error: client.error || "invalid_utls_profile"
			};
		}
	}

	let t0 = common.now_ms();
	let prefix = client.engine == "utls"
		? ("UTLS_HELLO=" + common.shell_quote(client.hello) + " " + common.shell_quote(client.binary))
		: "curl";
	let cmd = prefix + " " + fam_flag + " -sS -o /dev/null --max-time " + to + " --connect-timeout 4 " +
		"-w '\\nLAB_METRICS:%{http_code} %{time_connect} %{time_appconnect} %{time_total} %{speed_download} %{size_download}\\n' " +
		common.shell_quote(url);
	let r = common.capture_cmd(cmd);
	let elapsed = common.now_ms() - t0;

	let metrics_line = "";
	for (let line in split(common.as_string(r.out), /\r?\n/)) {
		if (index(line, "LAB_METRICS:") == 0)
			metrics_line = substr(line, 12);
	}
	let parts = split(common.trim_str(metrics_line), /\s+/);
	if (r.code != 0 || length(parts) < 6 || !match(parts[0], /^[0-9]+$/)) {
		let parsed_code = (length(parts) >= 1 && match(parts[0], /^[0-9]+$/)) ? int(parts[0]) : 0;
		return {
			ok: false,
			family: fam,
			client_engine: client.engine,
			utls_profile: client.profile,
			fallback_used: client.fallback_used === true,
			http_code: parsed_code,
			connect_ms: elapsed,
			tls_ms: 0,
			total_ms: elapsed,
			speed_kbps: 0,
			size_bytes: 0,
			error: common.trim_str(replace(r.out, /LAB_METRICS:[^\n]*/g, "")) || ("curl_exit_" + r.code)
		};
	}

	let http_code = int(parts[0]);
	let connect_ms = int((+parts[1] || 0) * 1000);
	let tls_ms = int((+parts[2] || 0) * 1000);
	let total_ms = int((+parts[3] || 0) * 1000);
	let speed_bps = +parts[4] || 0;
	let size_bytes = int(parts[5] || 0);

	return {
		ok: http_code >= 200 && http_code < 400,
		family: fam,
		client_engine: client.engine,
		utls_profile: client.profile,
		fallback_used: client.fallback_used === true,
		http_code,
		connect_ms: connect_ms > 0 ? connect_ms : elapsed,
		tls_ms,
		total_ms: total_ms > 0 ? total_ms : elapsed,
		speed_kbps: int(speed_bps / 1024),
		size_bytes,
		error: null
	};
}

// Full objective measurement of a service under the current (sandboxed) environment
function measure_service(service, opts) {
	let o = opts || {};
	let repeats = int(o.repeats || DEFAULT_REPEAT_COUNT);
	if (repeats < 1) repeats = 1;
	if (repeats > 5) repeats = 5;

	let res_before = common.get_system_resources();
	let primary_domain = service.domains[0];
	let port = int(service.port || 443);
	let ipv6_cap = o.ipv6_capability || ipv6.detect_capability();

	function build_ipv6_not_tested(reason) {
		return {
			family: "ipv6",
			status: "not_tested",
			available: false,
			capability_status: ipv6_cap.status,
			reason: common.as_string(reason || ipv6_cap.reason || "IPv6 not tested")
		};
	}

	// 1. DNS check
	let dns = sc_probe.probe_dns(primary_domain, "router", null);
	if (!dns.ok) {
		return {
			timestamp: time(),
			timestamp_iso: common.now_iso(),
			family: "ipv4",
			families: {
				ipv4: { family: "ipv4", status: "tested", available: false, reason: "DNS resolution failed" },
				ipv6: build_ipv6_not_tested(ipv6_cap.supported ? "Skipped after DNS failure" : ipv6_cap.reason)
			},
			indeterminate: false,
			available: false,
			dns,
			tcp: { ok: false, skipped: true },
			tls: { ok: false, skipped: true },
			http: { ok: false, skipped: true },
			attempts: [],
			metrics: {
				availability_pct: 0,
				stability_pct: 0,
				avg_latency_ms: 0,
				avg_speed_kbps: 0,
				error_rate_pct: 100,
				cpu_pct: res_before.cpu_pct,
				mem_used_pct: res_before.mem_used_pct
			},
			failure_reason: "DNS resolution failed: " + common.as_string(dns.error_code)
		};
	}

	// 2. TCP check (using RouteX service_check_probe)
	let tcp_raw = sc_probe.probe_tcp({ host: primary_domain, port }, "router");
	let tcp = {
		ok: tcp_raw && tcp_raw.status == "ok",
		ms: tcp_raw ? tcp_raw.tcp_ms : 0,
		error_code: tcp_raw ? tcp_raw.error_code : "tcp_failed"
	};

	// 3. Repeatability HTTP/HTTPS + TLS + Throughput checks
	let attempts = [];
	let ok_count = 0;
	let tls_ok = false;
	let total_latency = 0;
	let total_speed = 0;
	let speed_samples = 0;
	let last_error = "";

	for (let i = 0; i < repeats; i++) {
		let p = probe_http_throughput(service.probe_url, 6, { family: "ipv4", utls_profile: o.utls_profile });
		let expected = service.expected_codes || [ 200, 204, 301, 302 ];
		let code_ok = p.ok || index(expected, p.http_code) >= 0;
		p.ok = code_ok;
		if (p.tls_ms > 0 || code_ok)
			tls_ok = true;
		push(attempts, p);
		if (code_ok) {
			ok_count++;
			total_latency += p.connect_ms;
			if (p.speed_kbps > 0) {
				total_speed += p.speed_kbps;
				speed_samples++;
			}
		} else {
			last_error = p.error || ("HTTP " + p.http_code);
		}
		if (i < repeats - 1)
			sleep(150);
	}

	let tls = {
		ok: tls_ok,
		error_code: tls_ok ? null : (tcp.ok ? "tls_handshake_failure" : "tcp_failed")
	};

	// Optional dedicated speed sample if speed_url differs and service is reachable
	if (ok_count > 0 && service.speed_url && service.speed_url != service.probe_url) {
		let sp = probe_http_throughput(service.speed_url, 6, { family: "ipv4", utls_profile: o.utls_profile });
		if (sp.ok && sp.speed_kbps > 0) {
			total_speed += sp.speed_kbps;
			speed_samples++;
		}
	}

	// 4. Optional IPv6 probe ONLY when capability is supported AND IPv6 sandbox set is active
	let ipv6_res;
	if (!ipv6_cap.supported) {
		ipv6_res = build_ipv6_not_tested(ipv6_cap.reason);
	} else if (o.sandbox_ipv6_active !== true) {
		ipv6_res = build_ipv6_not_tested("IPv6 sandbox set is not active; refusing to mark IPv6 as tested outside sandbox");
	} else if (type(o.target_ipv6_ips) != "array" || length(o.target_ipv6_ips) == 0) {
		ipv6_res = build_ipv6_not_tested("No AAAA records resolved for target service");
	} else {
		let p6 = probe_http_throughput(service.probe_url, 6, { family: "ipv6", utls_profile: o.utls_profile });
		let expected6 = service.expected_codes || [ 200, 204, 301, 302 ];
		let ok6 = p6.ok || index(expected6, p6.http_code) >= 0;
		ipv6_res = {
			family: "ipv6",
			status: "tested",
			available: ok6,
			capability_status: ipv6_cap.status,
			http_code: p6.http_code,
			connect_ms: p6.connect_ms,
			tls_ms: p6.tls_ms,
			speed_kbps: p6.speed_kbps,
			client_engine: p6.client_engine,
			error: ok6 ? null : (p6.error || ("HTTP " + p6.http_code))
		};
	}

	let res_after = common.get_system_resources();
	let availability_pct = int((ok_count * 100) / repeats);
	let error_rate_pct = 100 - availability_pct;
	let avg_latency_ms = ok_count > 0 ? int(total_latency / ok_count) : 0;
	let avg_speed_kbps = speed_samples > 0 ? int(total_speed / speed_samples) : 0;

	// Stability considers both repeatability and latency variance
	let stability_pct = availability_pct;
	if (ok_count >= 2 && avg_latency_ms > 0) {
		let max_dev = 0;
		for (let a in attempts) {
			if (!a.ok) continue;
			let dev = a.connect_ms > avg_latency_ms ? (a.connect_ms - avg_latency_ms) : (avg_latency_ms - a.connect_ms);
			if (dev > max_dev) max_dev = dev;
		}
		let jitter_ratio = (max_dev * 100) / avg_latency_ms;
		if (jitter_ratio > 60)
			stability_pct = stability_pct > 15 ? (stability_pct - 15) : 0;
		else if (jitter_ratio > 30)
			stability_pct = stability_pct > 5 ? (stability_pct - 5) : 0;
	}

	let available = ok_count > 0 && tcp.ok && tls.ok;
	let failure_reason = "";
	if (!available) {
		if (!tcp.ok) failure_reason = "TCP connection failed (" + common.as_string(tcp.error_code) + ")";
		else if (!tls.ok) failure_reason = "TLS handshake failed (" + common.as_string(tls.error_code) + ")";
		else failure_reason = "HTTP probe failed: " + last_error;
	}

	return {
		timestamp: time(),
		timestamp_iso: common.now_iso(),
		family: ipv6_res.status == "tested" ? "dual" : "ipv4",
		families: {
			ipv4: {
				family: "ipv4",
				status: "tested",
				available,
				dns_ok: dns.ok,
				tcp_ok: tcp.ok,
				tls_ok: tls.ok,
				http_passed: ok_count,
				http_total: repeats,
				avg_latency_ms,
				avg_speed_kbps
			},
			ipv6: ipv6_res
		},
		indeterminate: false,
		available,
		dns,
		tcp,
		tls,
		http: {
			ok: ok_count > 0,
			passed: ok_count,
			total: repeats
		},
		attempts,
		metrics: {
			availability_pct,
			stability_pct,
			avg_latency_ms,
			avg_speed_kbps,
			error_rate_pct,
			cpu_pct: res_after.cpu_pct,
			mem_used_pct: res_after.mem_used_pct
		},
		failure_reason
	};
}

return {
	check_internet_connectivity,
	probe_dns_aaaa,
	resolve_service_ips,
	probe_http_throughput,
	measure_service
};
