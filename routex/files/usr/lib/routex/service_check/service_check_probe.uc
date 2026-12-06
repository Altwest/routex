// RouteX Service Check — Network Probes & Error Classifier
// Supports DNS, TCP, TLS, HTTP, UDP, UDP DNS, QUIC, plus router and LAN-client (netns) modes.

let fs = require("fs");
let backend = require("service_check.service_check_backend");

const ERROR_EXPLANATIONS = {
	dns_failure: "DNS resolution failed. The domain could not be resolved by the configured DNS server.",
	dns_timeout: "DNS query timed out. Upstream DNS or local dnsmasq/sing-box DNS did not respond in time.",
	tcp_timeout: "TCP connection timed out. Packets may be dropped by firewall, ISP, or unreachable route.",
	tcp_refused: "TCP connection refused. The target port is closed or actively rejected.",
	tls_handshake_failure: "TLS handshake failed. Possible DPI interference, SNI filtering, or protocol mismatch.",
	tls_reset: "TLS connection was reset by peer. Often caused by DPI reset injection or upstream disconnect.",
	certificate_error: "TLS certificate verification failed. Check system clock, CA bundle, or MITM interception.",
	http_403: "HTTP 403 Forbidden. Access is denied by the target service (often IP/region restriction).",
	http_451: "HTTP 451 Unavailable For Legal Reasons. Target is geo-blocked or legally restricted.",
	http_5xx: "HTTP 5xx Server Error. The remote service returned an internal server error.",
	connection_timeout: "Connection timed out during data transfer.",
	udp_failure: "UDP probe failed or no bidirectional response was received.",
	quic_failure: "QUIC/HTTP3 connection failed. UDP port 443 may be blocked or unsupported by proxy.",
	route_mismatch: "Actual traffic route does not match the expected route setting.",
	outbound_unknown: "Active core did not report a confirmed outbound for this connection."
};

function now_ms() {
	let t = clock(true);
	if (type(t) == "array" && length(t) >= 2)
		return int(t[0] * 1000 + t[1] / 1000000);
	return time() * 1000;
}

function is_ipv4(s) {
	return match(backend.as_string(s), /^(\d{1,3}\.){3}\d{1,3}$/) != null;
}

function is_fakeip(ip) {
	let s = backend.as_string(ip);
	if (match(s, /^198\.(18|19)\./)) return true;
	if (match(lc(s), /^2001:2:/)) return true;
	return false;
}

function exec_prefix(mode) {
	if (mode == "lan_client")
		return "ip netns exec routex_sc ";
	return "";
}

function netns_teardown() {
	backend.capture_cmd("ip netns del routex_sc");
	backend.capture_cmd("ip link del rxsc0");
	fs.unlink("/etc/netns/routex_sc/resolv.conf");
}

function netns_setup() {
	if (!backend.cmd_exists("ip"))
		return { ok: false, error: "ip tool not available for LAN client mode" };
	let br = backend.capture_cmd("ip -4 -o addr show dev br-lan");
	if (br.code != 0 || length(backend.trim_str(br.out)) == 0)
		return { ok: false, error: "br-lan interface with IPv4 not found" };
	let m = match(br.out, /inet\s+(\d+\.\d+\.\d+)\.(\d+)\/(\d+)/);
	if (!m)
		return { ok: false, error: "Could not parse br-lan subnet" };
	let prefix = m[1];
	let gw = prefix + "." + m[2];
	let mask = m[3];
	let client_ip = prefix + ".249";

	netns_teardown();

	let cmds = [
		"ip netns add routex_sc",
		"ip link add rxsc0 type veth peer name rxsc1",
		"ip link set rxsc0 master br-lan up",
		"ip link set rxsc1 netns routex_sc",
		"ip netns exec routex_sc ip link set lo up",
		"ip netns exec routex_sc ip link set rxsc1 up",
		"ip netns exec routex_sc ip addr add " + client_ip + "/" + mask + " dev rxsc1",
		"ip netns exec routex_sc ip route add default via " + gw
	];
	for (let c in cmds) {
		let r = backend.capture_cmd(c);
		if (r.code != 0) {
			netns_teardown();
			return { ok: false, error: "Failed to set up LAN client netns: " + backend.trim_str(r.out) };
		}
	}
	fs.mkdir("/etc/netns");
	fs.mkdir("/etc/netns/routex_sc");
	fs.writefile("/etc/netns/routex_sc/resolv.conf", "nameserver " + gw + "\n");
	return { ok: true, ip: client_ip, gw: gw };
}

function probe_dns(host, mode, resolver) {
	if (is_ipv4(host)) {
		return {
			ok: true,
			ms: 0,
			ip: host,
			ips: [ host ],
			fakeip: is_fakeip(host),
			error_code: null,
			error_detail: null
		};
	}
	let pfx = exec_prefix(mode);
	let srv = resolver || "127.0.0.1";
	let t0 = now_ms();
	let ips = [];
	let code = -1;
	let out = "";

	if (backend.cmd_exists("dig")) {
		let r = backend.capture_cmd(pfx + "dig @" + backend.shell_quote(srv) + " " + backend.shell_quote(host) + " A +short +time=3 +tries=1");
		code = r.code;
		out = r.out;
		for (let line in split(backend.trim_str(out), /\r?\n/)) {
			let l = backend.trim_str(line);
			if (is_ipv4(l)) push(ips, l);
		}
	} else if (backend.cmd_exists("nslookup")) {
		let r = backend.capture_cmd(pfx + "nslookup " + backend.shell_quote(host) + " " + backend.shell_quote(srv));
		code = r.code;
		out = r.out;
		for (let line in split(out, /\r?\n/)) {
			let m = match(line, /Address(\s+[0-9]+)?:[ \t]*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/);
			if (m && m[2] && m[2] != srv) push(ips, m[2]);
		}
	} else {
		return { ok: false, ms: 0, ip: null, ips: [], fakeip: false, error_code: "dns_failure", error_detail: "dig/nslookup not installed" };
	}

	let dt = now_ms() - t0;
	if (length(ips) > 0) {
		return {
			ok: true,
			ms: dt,
			ip: ips[0],
			ips: ips,
			fakeip: is_fakeip(ips[0]),
			error_code: null,
			error_detail: null
		};
	}
	let is_to = index(lc(out), "timed out") >= 0 || index(lc(out), "no servers could be reached") >= 0;
	let ec = is_to ? "dns_timeout" : "dns_failure";
	return {
		ok: false,
		ms: dt,
		ip: null,
		ips: [],
		fakeip: false,
		error_code: ec,
		error_detail: ERROR_EXPLANATIONS[ec]
	};
}

function classify_curl_error(code, http_code, tcp_ms, tls_ms) {
	if (code == 6) return "dns_failure";
	if (code == 7) return "tcp_refused";
	if (code == 28) {
		if (tcp_ms == null || tcp_ms == 0) return "tcp_timeout";
		return "connection_timeout";
	}
	if (code == 35) return "tls_handshake_failure";
	if (code == 51 || code == 60) return "certificate_error";
	if (code == 52 || code == 56) return "tls_reset";
	if (code == 47) return null; // Too many redirects still proves HTTPS reachability
	if (code != 0) return "connection_timeout";
	if (http_code == 403) return "http_403";
	if (http_code == 451) return "http_451";
	if (http_code >= 500 && http_code < 600) return "http_5xx";
	return null;
}

function probe_http(target, mode) {
	let host = target.host;
	let port = int(target.port || 443);
	let url = target.url || ((port == 80 ? "http://" : "https://") + host + (port != 80 && port != 443 ? (":" + port) : "") + "/");
	let dns = probe_dns(host, mode, null);
	let pfx = exec_prefix(mode);

	if (!dns.ok) {
		return {
			kind: "http",
			host: host,
			port: port,
			url: url,
			status: "error",
			stages: { dns: "error", tcp: "skip", tls: "skip", http: "skip" },
			dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
			http_code: null, ip: null, fakeip: false,
			error_code: dns.error_code,
			error_detail: dns.error_detail
		};
	}

	if (!backend.cmd_exists("curl")) {
		return {
			kind: "http",
			host: host,
			port: port,
			url: url,
			status: "unverifiable",
			stages: { dns: "ok", tcp: "skip", tls: "skip", http: "skip" },
			dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
			http_code: null, ip: dns.ip, fakeip: dns.fakeip,
			error_code: "connection_timeout",
			error_detail: "curl is not installed"
		};
	}

	let fmt = "%{http_code}|%{time_namelookup}|%{time_connect}|%{time_appconnect}|%{time_starttransfer}|%{time_total}|%{remote_ip}";
	let cmd = pfx + "curl -sS -o /dev/null -L --max-redirs 5 --connect-timeout 6 --max-time 12 -w " + backend.shell_quote(fmt) + " " + backend.shell_quote(url);
	let r = backend.capture_cmd(cmd);
	let parts = split(backend.trim_str(r.out), "|");
	let http_code = length(parts) >= 1 ? int(parts[0]) : 0;
	let t_dns = length(parts) >= 2 ? int(parts[1] * 1000) : dns.ms;
	let t_conn = length(parts) >= 3 ? int(parts[2] * 1000) : 0;
	let t_tls = length(parts) >= 4 ? int(parts[3] * 1000) : 0;
	let t_ttfb = length(parts) >= 5 ? int(parts[4] * 1000) : 0;
	let t_tot = length(parts) >= 6 ? int(parts[5] * 1000) : 0;
	let remote_ip = length(parts) >= 7 && length(parts[6]) > 0 ? parts[6] : dns.ip;

	let tcp_ms = t_conn > t_dns ? (t_conn - t_dns) : (t_conn > 0 ? t_conn : null);
	let tls_ms = t_tls > t_conn ? (t_tls - t_conn) : null;
	let http_ms = t_ttfb > (t_tls > 0 ? t_tls : t_conn) ? (t_ttfb - (t_tls > 0 ? t_tls : t_conn)) : null;

	let ec = classify_curl_error(r.code, http_code, tcp_ms, tls_ms);
	let is_https = index(lc(url), "https://") == 0;
	let stages = {
		dns: "ok",
		tcp: (r.code == 7 || (r.code == 28 && !tcp_ms)) ? "error" : "ok",
		tls: !is_https ? "skip" : ((r.code == 35 || r.code == 51 || r.code == 52 || r.code == 56 || r.code == 60) ? "error" : (tcp_ms != null || r.code == 0 ? "ok" : "skip")),
		http: (r.code == 0 && http_code > 0 && http_code < 400) ? "ok" : ((http_code == 403 || http_code == 451 || http_code >= 500) ? "warning" : (r.code == 0 ? "ok" : "error"))
	};

	let status = "ok";
	if (r.code != 0 && r.code != 47) status = "error";
	else if (ec == "http_403" || ec == "http_451" || ec == "http_5xx") status = "warning";
	else if (t_tot > 5000) status = "warning";

	return {
		kind: "http",
		host: host,
		port: port,
		url: url,
		status: status,
		stages: stages,
		dns_ms: dns.ms,
		tcp_ms: tcp_ms,
		tls_ms: tls_ms,
		http_ms: http_ms,
		total_ms: t_tot > 0 ? t_tot : dns.ms,
		http_code: http_code > 0 ? http_code : null,
		ip: remote_ip,
		fakeip: dns.fakeip || is_fakeip(remote_ip),
		error_code: ec,
		error_detail: ec ? ERROR_EXPLANATIONS[ec] : null
	};
}

function probe_tcp(target, mode) {
	let host = target.host;
	let port = int(target.port || 443);
	let dns = probe_dns(host, mode, null);
	if (!dns.ok) {
		return {
			kind: "tcp", host: host, port: port, status: "error",
			stages: { dns: "error", tcp: "skip", tls: "skip", http: "skip" },
			dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
			http_code: null, ip: null, fakeip: false,
			error_code: dns.error_code, error_detail: dns.error_detail
		};
	}

	let pfx = exec_prefix(mode);
	let t0 = now_ms();
	let ok = false;
	let ec = null;
	if (backend.cmd_exists("curl")) {
		let r = backend.capture_cmd(pfx + "curl -sS -o /dev/null --connect-timeout 5 --max-time 6 -w '%{time_connect}' " + backend.shell_quote("https://" + host + ":" + port + "/"));
		let t_conn = int(backend.trim_str(r.out) * 1000);
		if (r.code == 0 || r.code == 35 || r.code == 51 || r.code == 52 || r.code == 56 || r.code == 60 || t_conn > 0) {
			ok = true;
		} else if (r.code == 7) {
			ok = false;
			ec = "tcp_refused";
		} else {
			ok = false;
			ec = "tcp_timeout";
		}
	} else if (backend.cmd_exists("nc")) {
		let r = backend.capture_cmd(pfx + "nc -w 5 " + backend.shell_quote(host) + " " + port + " </dev/null");
		ok = (r.code == 0);
		let dt_nc = now_ms() - t0;
		if (!ok) ec = (index(lc(r.out), "refused") >= 0 || dt_nc < 3000) ? "tcp_refused" : "tcp_timeout";
	} else {
		return {
			kind: "tcp", host: host, port: port, status: "unverifiable",
			stages: { dns: "ok", tcp: "skip", tls: "skip", http: "skip" },
			dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
			http_code: null, ip: dns.ip, fakeip: dns.fakeip,
			error_code: "tcp_timeout", error_detail: "Neither curl nor nc available"
		};
	}
	let dt = now_ms() - t0;
	return {
		kind: "tcp", host: host, port: port,
		status: ok ? "ok" : "error",
		stages: { dns: "ok", tcp: ok ? "ok" : "error", tls: "skip", http: "skip" },
		dns_ms: dns.ms, tcp_ms: dt, tls_ms: null, http_ms: null, total_ms: dns.ms + dt,
		http_code: null, ip: dns.ip, fakeip: dns.fakeip,
		error_code: ec, error_detail: ec ? ERROR_EXPLANATIONS[ec] : null
	};
}

function probe_udp_dns(target, mode) {
	let host = target.host;
	let port = int(target.port || 53);
	let query = target.query || "cloudflare.com";
	let res = probe_dns(query, mode, host);
	return {
		kind: "udp_dns", host: host, port: port,
		status: res.ok ? "ok" : "error",
		stages: { dns: res.ok ? "ok" : "error", tcp: "skip", tls: "skip", http: "skip" },
		dns_ms: res.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: res.ms,
		http_code: null, ip: res.ip, fakeip: res.fakeip,
		error_code: res.ok ? null : "udp_failure",
		error_detail: res.ok ? ("Bidirectional UDP DNS OK (" + res.ip + ")") : ERROR_EXPLANATIONS.udp_failure
	};
}

function probe_udp(target, mode) {
	let host = target.host;
	let port = int(target.port || 443);
	let dns = probe_dns(host, mode, null);
	if (!dns.ok) {
		return {
			kind: "udp", host: host, port: port, status: "error",
			stages: { dns: "error", tcp: "skip", tls: "skip", http: "skip" },
			dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
			http_code: null, ip: null, fakeip: false,
			error_code: dns.error_code, error_detail: dns.error_detail
		};
	}
	let pfx = exec_prefix(mode);
	let t0 = now_ms();
	let sent = false;
	if (backend.cmd_exists("nc")) {
		let r = backend.capture_cmd(pfx + "sh -c 'printf \"\" | nc -u -w 2 \"$1\" \"$2\"' _ " + backend.shell_quote(host) + " " + port);
		sent = (r.code == 0);
	}
	let dt = now_ms() - t0;
	// Never treat UDP packet send alone as confirmed bidirectional connectivity
	return {
		kind: "udp", host: host, port: port,
		status: sent ? "warning" : "error",
		stages: { dns: "ok", tcp: "skip", tls: "skip", http: "skip" },
		dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms + dt,
		http_code: null, ip: dns.ip, fakeip: dns.fakeip,
		error_code: sent ? null : "udp_failure",
		error_detail: sent ? "UDP packet sent, bidirectional response unconfirmed" : ERROR_EXPLANATIONS.udp_failure
	};
}

function probe_quic(target, mode) {
	let host = target.host;
	let port = int(target.port || 443);
	let url = target.url || ("https://" + host + "/");
	let dns = probe_dns(host, mode, null);
	if (!dns.ok) {
		return {
			kind: "quic", host: host, port: port, url: url, status: "error",
			stages: { dns: "error", tcp: "skip", tls: "skip", http: "skip" },
			dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
			http_code: null, ip: null, fakeip: false,
			error_code: dns.error_code, error_detail: dns.error_detail
		};
	}

	let pfx = exec_prefix(mode);
	let t0 = now_ms();
	if (backend.cmd_exists("curl")) {
		let v = backend.capture_cmd("curl --version");
		if (index(lc(v.out), "http3") >= 0) {
			let r = backend.capture_cmd(pfx + "curl -sS -o /dev/null --http3-only --connect-timeout 5 --max-time 8 -w '%{http_code}' " + backend.shell_quote(url));
			let dt = now_ms() - t0;
			let http_code = int(backend.trim_str(r.out));
			if (r.code == 0 && http_code > 0) {
				return {
					kind: "quic", host: host, port: port, url: url, status: "ok",
					stages: { dns: "ok", tcp: "skip", tls: "ok", http: "ok" },
					dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: dt, total_ms: dns.ms + dt,
					http_code: http_code, ip: dns.ip, fakeip: dns.fakeip,
					error_code: null, error_detail: null
				};
			}
			return {
				kind: "quic", host: host, port: port, url: url, status: "error",
				stages: { dns: "ok", tcp: "skip", tls: "error", http: "error" },
				dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: dt, total_ms: dns.ms + dt,
				http_code: null, ip: dns.ip, fakeip: dns.fakeip,
				error_code: "quic_failure", error_detail: ERROR_EXPLANATIONS.quic_failure
			};
		}
	}
	return {
		kind: "quic", host: host, port: port, url: url, status: "unsupported",
		stages: { dns: "ok", tcp: "skip", tls: "skip", http: "skip" },
		dns_ms: dns.ms, tcp_ms: null, tls_ms: null, http_ms: null, total_ms: dns.ms,
		http_code: null, ip: dns.ip, fakeip: dns.fakeip,
		error_code: null, error_detail: "curl without HTTP/3 (QUIC) support on this device"
	};
}

function probe_target(target, mode) {
	let kind = target.kind || "http";
	if (kind == "tcp") return probe_tcp(target, mode);
	if (kind == "udp_dns") return probe_udp_dns(target, mode);
	if (kind == "udp") return probe_udp(target, mode);
	if (kind == "quic") return probe_quic(target, mode);
	return probe_http(target, mode);
}

return {
	ERROR_EXPLANATIONS: ERROR_EXPLANATIONS,
	now_ms: now_ms,
	is_ipv4: is_ipv4,
	is_fakeip: is_fakeip,
	netns_setup: netns_setup,
	netns_teardown: netns_teardown,
	probe_dns: probe_dns,
	probe_http: probe_http,
	probe_tcp: probe_tcp,
	probe_udp: probe_udp,
	probe_udp_dns: probe_udp_dns,
	probe_quic: probe_quic,
	probe_target: probe_target
};
