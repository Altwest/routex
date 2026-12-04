// RouteX Service Check — DNS Testing & Local DNS Chain Diagnostics
// Supports UDP DNS, DoH (+https), DoT (+tls) using dig/curl without heavy dependencies.

let backend = require("service_check.service_check_backend");
let probe = require("service_check.service_check_probe");

const DNS_SERVERS = {
	udp: [
		{ name: "Cloudflare", server: "1.1.1.1" },
		{ name: "Cloudflare Secondary", server: "1.0.0.1" },
		{ name: "Google", server: "8.8.8.8" },
		{ name: "Google Secondary", server: "8.8.4.4" },
		{ name: "Quad9", server: "9.9.9.9" },
		{ name: "AdGuard DNS", server: "94.140.14.14" },
		{ name: "Yandex DNS", server: "77.88.8.8" },
		{ name: "OpenDNS", server: "208.67.222.222" },
		{ name: "DNS.SB", server: "185.222.222.222" },
		{ name: "ControlD", server: "76.76.2.0" }
	],
	doh: [
		{ name: "Cloudflare DoH", server: "1.1.1.1", url: "https://cloudflare-dns.com/dns-query" },
		{ name: "Google DoH", server: "8.8.8.8", url: "https://dns.google/dns-query" },
		{ name: "Quad9 DoH", server: "9.9.9.9", url: "https://dns.quad9.net/dns-query" },
		{ name: "AdGuard DoH", server: "dns.adguard-dns.com", url: "https://dns.adguard-dns.com/dns-query" },
		{ name: "DNS.SB DoH", server: "doh.dns.sb", url: "https://doh.dns.sb/dns-query" },
		{ name: "Mullvad DoH", server: "dns.mullvad.net", url: "https://dns.mullvad.net/dns-query" },
		{ name: "ControlD DoH", server: "freedns.controld.com", url: "https://freedns.controld.com/p0" },
		{ name: "LibreDNS DoH", server: "doh.libredns.gr", url: "https://doh.libredns.gr/dns-query" }
	],
	dot: [
		{ name: "Cloudflare DoT", server: "1.1.1.1" },
		{ name: "Google DoT", server: "8.8.8.8" },
		{ name: "Quad9 DoT", server: "9.9.9.9" },
		{ name: "AdGuard DoT", server: "dns.adguard-dns.com" },
		{ name: "DNS.SB DoT", server: "dot.sb" },
		{ name: "Mullvad DoT", server: "dns.mullvad.net" },
		{ name: "Yandex DoT", server: "common.dot.dns.yandex.net" },
		{ name: "ControlD DoT", server: "p0.freedns.controld.com" }
	]
};

function parse_dig_output(out, elapsed_ms) {
	let ips = [];
	let qtime = elapsed_ms;
	let rcode = "NOERROR";
	for (let line in split(backend.as_string(out), /\r?\n/)) {
		let m_st = match(line, /status:\s+([A-Z]+)/);
		if (m_st && m_st[1]) rcode = m_st[1];
		let m_qt = match(line, /Query time:\s+(\d+)\s+(msec|usec)/);
		if (m_qt && m_qt[1]) {
			qtime = m_qt[2] == "usec" ? int(int(m_qt[1]) / 1000) : int(m_qt[1]);
			if (qtime <= 0) qtime = 1;
		}
		let m_a = match(line, /\s+IN\s+A\s+(\d+\.\d+\.\d+\.\d+)/);
		if (m_a && m_a[1]) push(ips, m_a[1]);
	}
	return { ips: ips, ms: qtime, rcode: rcode };
}

function test_single_dns(proto, entry, domain) {
	let q = domain || "cloudflare.com";
	let has_dig = backend.cmd_exists("dig");
	let t0 = probe.now_ms();

	if (proto == "doh" && !has_dig && backend.cmd_exists("curl") && entry.url) {
		let r = backend.capture_cmd("curl -sS --max-time 5 -H 'accept: application/dns-json' " + backend.shell_quote(entry.url + "?name=" + q + "&type=A"));
		let dt = probe.now_ms() - t0;
		if (r.code == 0) {
			try {
				let j = json(r.out);
				let ips = [];
				if (j && type(j.Answer) == "array") {
					for (let a in j.Answer) {
						if (a && a.type == 1 && a.data) push(ips, a.data);
					}
				}
				return {
					name: entry.name, server: entry.server, protocol: "DoH",
					available: length(ips) > 0, ms: dt, ips: ips,
					rcode: j && j.Status == 0 ? "NOERROR" : ("STATUS_" + (j ? j.Status : "ERR")),
					error: length(ips) > 0 ? null : "No A records returned"
				};
			} catch (e) {}
		}
		return {
			name: entry.name, server: entry.server, protocol: "DoH",
			available: false, ms: dt, ips: [], rcode: "ERROR",
			error: "DoH request failed"
		};
	}

	if (!has_dig) {
		if (proto == "udp" && backend.cmd_exists("nslookup")) {
			let res = probe.probe_dns(q, "router", entry.server);
			return {
				name: entry.name, server: entry.server, protocol: "UDP",
				available: res.ok, ms: res.ms, ips: res.ips,
				rcode: res.ok ? "NOERROR" : "ERROR",
				error: res.error_detail
			};
		}
		return {
			name: entry.name, server: entry.server, protocol: uc(proto),
			available: false, ms: null, ips: [], rcode: "UNSUPPORTED",
			error: "dig is required for " + uc(proto) + " testing"
		};
	}

	let flag = proto == "doh" ? "+https" : (proto == "dot" ? "+tls" : "+notcp");
	let cmd = "dig " + flag + " +tries=1 +time=4 @" + backend.shell_quote(entry.server) + " " + backend.shell_quote(q) + " A";
	let r = backend.capture_cmd(cmd);
	let dt = probe.now_ms() - t0;
	let parsed = parse_dig_output(r.out, dt);
	let ok = (r.code == 0 && length(parsed.ips) > 0);
	return {
		name: entry.name,
		server: entry.server,
		protocol: proto == "doh" ? "DoH" : (proto == "dot" ? "DoT" : "UDP"),
		available: ok,
		ms: ok ? parsed.ms : null,
		ips: parsed.ips,
		rcode: ok ? parsed.rcode : (r.code != 0 ? "TIMEOUT" : parsed.rcode),
		error: ok ? null : (index(lc(r.out), "timed out") >= 0 ? "DNS timeout" : (index(lc(r.out), "invalid option") >= 0 ? "dig build lacks " + flag : "Resolution failed"))
	};
}

function sort_dns_results(list) {
	let sorted = sort(list, function(a, b) {
		if (a.available && !b.available) return -1;
		if (!a.available && b.available) return 1;
		if (!a.available && !b.available) return 0;
		return (a.ms || 99999) - (b.ms || 99999);
	});
	if (length(sorted) > 0 && sorted[0].available)
		sorted[0].fastest = true;
	return sorted;
}

function run_dns_matrix(domain, progress_cb) {
	let q = (domain && length(backend.trim_str(domain)) > 0) ? backend.trim_str(domain) : "cloudflare.com";
	let total = length(DNS_SERVERS.udp) + length(DNS_SERVERS.doh) + length(DNS_SERVERS.dot);
	let done = 0;
	let out = { domain: q, udp: [], doh: [], dot: [] };

	for (let proto in [ "udp", "doh", "dot" ]) {
		let res_list = [];
		for (let entry in DNS_SERVERS[proto]) {
			let item = test_single_dns(proto, entry, q);
			push(res_list, item);
			done++;
			if (progress_cb) {
				let should_stop = progress_cb(done, total, proto, item, out);
				if (should_stop) return out;
			}
		}
		out[proto] = sort_dns_results(res_list);
	}
	return out;
}

function check_local_dns_chain() {
	let steps = [];
	let dnsmasq = backend.capture_cmd("pidof dnsmasq");
	push(steps, {
		step: "dnsmasq",
		status: (dnsmasq.code == 0 && length(backend.trim_str(dnsmasq.out)) > 0) ? "ok" : "error",
		detail: dnsmasq.code == 0 ? "dnsmasq running" : "dnsmasq not running"
	});

	let r1 = probe.probe_dns("cloudflare.com", "router", "127.0.0.1");
	push(steps, {
		step: "local_127_0_0_1",
		status: r1.ok ? "ok" : "error",
		ms: r1.ms,
		ip: r1.ip,
		fakeip: r1.fakeip,
		detail: r1.ok ? ("Resolved to " + r1.ip + " in " + r1.ms + "ms") : (r1.error_detail || "Failed")
	});

	let r2 = probe.probe_dns("cloudflare.com", "router", "127.0.0.42");
	push(steps, {
		step: "routex_dns_127_0_0_42",
		status: r2.ok ? "ok" : "warning",
		ms: r2.ms,
		ip: r2.ip,
		fakeip: r2.fakeip,
		detail: r2.ok ? ("sing-box DNS responded " + r2.ip + " in " + r2.ms + "ms") : "127.0.0.42:53 did not respond"
	});

	let r3 = probe.probe_dns("fakeip.podkop.fyi", "router", "127.0.0.1");
	push(steps, {
		step: "fakeip_check",
		status: (r3.ok && r3.fakeip) ? "ok" : "warning",
		ms: r3.ms,
		ip: r3.ip,
		fakeip: r3.fakeip,
		detail: (r3.ok && r3.fakeip) ? ("FakeIP active: " + r3.ip) : (r3.ok ? ("Returned real IP: " + r3.ip) : "FakeIP test domain did not resolve")
	});

	return { steps: steps };
}

return {
	DNS_SERVERS: DNS_SERVERS,
	run_dns_matrix: run_dns_matrix,
	check_local_dns_chain: check_local_dns_chain
};
