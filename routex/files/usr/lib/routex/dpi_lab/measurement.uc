#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Measurement Engine
// Performs DNS, TCP, TLS, HTTP/HTTPS, Repeatability, Latency, Throughput, Error Rate, and CPU/RAM checks.
// Reuses existing RouteX service_check_probe for DNS/TCP/TLS/HTTP without duplication.

let common = require("dpi_lab.common");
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

// Resolve all target IPs for a service (used to scope isolated nftables sandbox)
function resolve_service_ips(service) {
	let ips = [];
	let seen = {};
	let dns_results = [];
	for (let domain in (service.domains || [])) {
		let d = sc_probe.probe_dns(domain, "router", null);
		push(dns_results, { domain, ok: d.ok, ms: d.ms, ip: d.ip, error_code: d.error_code });
		if (d.ok && type(d.ips) == "array") {
			for (let ip in d.ips) {
				if (!seen[ip]) {
					seen[ip] = true;
					push(ips, ip);
				}
			}
		}
	}
	return {
		ok: length(ips) > 0,
		ips,
		dns_results
	};
}

// Single HTTP/HTTPS probe with timing and throughput (KB/s)
function probe_http_throughput(url, timeout_sec) {
	let to = int(timeout_sec || 6);
	let t0 = common.now_ms();
	let cmd = "curl -sS -o /dev/null --max-time " + to + " --connect-timeout 4 " +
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

	// 1. DNS check
	let dns = sc_probe.probe_dns(primary_domain, "router", null);
	if (!dns.ok) {
		return {
			timestamp: time(),
			timestamp_iso: common.now_iso(),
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
		let p = probe_http_throughput(service.probe_url, 6);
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
		let sp = probe_http_throughput(service.speed_url, 6);
		if (sp.ok && sp.speed_kbps > 0) {
			total_speed += sp.speed_kbps;
			speed_samples++;
		}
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
	resolve_service_ips,
	probe_http_throughput,
	measure_service
};
