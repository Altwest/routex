// RouteX Service Check — Sanitized Report Builder
// Uses a strict allowlist of exported fields so no secrets, UUIDs, passwords,
// VLESS links, subscription keys, Clash secrets, Gemini keys, or private keys ever leak.

function sanitize_overview(ov) {
	if (!ov || type(ov) != "object") return {};
	return {
		routex_version: ov.routex_version || "unknown",
		active_core: ov.active_core ? {
			id: ov.active_core.id,
			name: ov.active_core.name,
			version: ov.active_core.version,
			status: ov.active_core.status
		} : {},
		routex_service: ov.routex_service ? { status: ov.routex_service.status } : {},
		config_check: ov.config_check ? { status: ov.config_check.status } : {},
		clash_api: ov.clash_api ? { status: ov.clash_api.status, connections: ov.clash_api.connections } : {},
		dns: ov.dns ? { status: ov.dns.status, server_count: ov.dns.server_count } : {},
		fakeip: ov.fakeip ? { status: ov.fakeip.status, enabled: ov.fakeip.enabled } : {},
		dnsmasq: ov.dnsmasq ? { status: ov.dnsmasq.status } : {},
		nftables: ov.nftables ? { status: ov.nftables.status } : {},
		tproxy: ov.tproxy ? { status: ov.tproxy.status } : {},
		interfaces: ov.interfaces ? { status: ov.interfaces.status } : {}
	};
}

function sanitize_services(services) {
	let out = [];
	if (type(services) != "array") return out;
	for (let s in services) {
		let items = [];
		for (let it in (s.items || [])) {
			push(items, {
				host: it.host,
				kind: it.kind,
				port: it.port,
				status: it.status,
				dns_ms: it.dns_ms,
				tcp_ms: it.tcp_ms,
				tls_ms: it.tls_ms,
				http_ms: it.http_ms,
				total_ms: it.total_ms,
				http_code: it.http_code,
				fakeip: it.fakeip == true,
				outbound: it.outbound || null,
				expected_route: it.expected_route || "any",
				actual_route: it.actual_route || "unconfirmed",
				route_status: it.route_status || "unconfirmed",
				error_code: it.error_code || null
			});
		}
		push(out, {
			id: s.id,
			name: s.name,
			status: s.status,
			expected_route: s.expected_route || "any",
			route_status: s.route_status || "unconfirmed",
			outbound: s.outbound || null,
			avg_ms: s.avg_ms,
			items: items
		});
	}
	return out;
}

function sanitize_dns(dns_res) {
	if (!dns_res || type(dns_res) != "object") return null;
	let out = { domain: dns_res.domain || "" };
	for (let proto in [ "udp", "doh", "dot" ]) {
		let arr = [];
		for (let e in (dns_res[proto] || [])) {
			push(arr, {
				name: e.name,
				server: e.server,
				protocol: e.protocol,
				available: e.available == true,
				ms: e.ms,
				rcode: e.rcode,
				fastest: e.fastest == true,
				error: e.error || null
			});
		}
		out[proto] = arr;
	}
	return out;
}

function build_report(overview, latest_run, dns_res) {
	return {
		schema: "routex-service-check-report/v1",
		generated_at: time(),
		redacted: true,
		overview: sanitize_overview(overview),
		overall_status: latest_run ? (latest_run.overall_status || "unknown") : "no_run",
		run_date: latest_run ? (latest_run.date || "") : "",
		mode: latest_run ? (latest_run.mode || "router") : "router",
		services: latest_run ? sanitize_services(latest_run.services) : [],
		dns: sanitize_dns(dns_res)
	};
}

function format_text_report(report) {
	let lines = [];
	push(lines, "=== RouteX Service Check Report ===");
	let ov = report.overview || {};
	push(lines, "RouteX: " + (ov.routex_version || "unknown"));
	if (ov.active_core)
		push(lines, "Core: " + (ov.active_core.name || "none") + " " + (ov.active_core.version || "") + " [" + (ov.active_core.status || "unknown") + "]");
	push(lines, "Overall Status: " + (report.overall_status || "unknown") + (report.run_date ? (" (" + report.run_date + ")") : ""));
	push(lines, "");
	push(lines, "--- System Components ---");
	push(lines, "RouteX Service: " + ((ov.routex_service && ov.routex_service.status) || "unknown"));
	push(lines, "Config Check: " + ((ov.config_check && ov.config_check.status) || "unknown"));
	push(lines, "Clash API: " + ((ov.clash_api && ov.clash_api.status) || "unknown"));
	push(lines, "DNS: " + ((ov.dns && ov.dns.status) || "unknown") + " | FakeIP: " + ((ov.fakeip && ov.fakeip.status) || "unknown"));
	push(lines, "dnsmasq: " + ((ov.dnsmasq && ov.dnsmasq.status) || "unknown") + " | nftables: " + ((ov.nftables && ov.nftables.status) || "unknown") + " | TProxy: " + ((ov.tproxy && ov.tproxy.status) || "unknown"));

	if (type(report.services) == "array" && length(report.services) > 0) {
		push(lines, "");
		push(lines, "--- Services ---");
		for (let s in report.services) {
			let line = sprintf("%-14s %-8s route=%-11s outbound=%-16s avg=%sms",
				s.name || s.id,
				s.status || "unknown",
				s.route_status || "unconfirmed",
				s.outbound || "-",
				s.avg_ms != null ? ("" + s.avg_ms) : "-"
			);
			push(lines, line);
			for (let it in (s.items || [])) {
				if (it.error_code)
					push(lines, "  ! " + it.host + " (" + it.kind + "): " + it.error_code);
			}
		}
	}

	if (report.dns) {
		push(lines, "");
		push(lines, "--- DNS (" + (report.dns.domain || "") + ") ---");
		for (let proto in [ "udp", "doh", "dot" ]) {
			let list = report.dns[proto] || [];
			if (length(list) > 0 && list[0].available)
				push(lines, uc(proto) + " fastest: " + list[0].name + " (" + list[0].server + ") " + list[0].ms + "ms");
		}
	}

	push(lines, "");
	push(lines, "[Sanitized allowlist report: no credentials, keys, UUIDs, or client IPs included]");
	return join("\n", lines);
}

return {
	build_report: build_report,
	format_text_report: format_text_report
};
