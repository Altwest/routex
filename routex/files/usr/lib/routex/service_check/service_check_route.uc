// RouteX Service Check — Routing Verification Module
// Correlates expected_route (any/proxy/direct) with Clash API telemetry, FakeIP, and RouteX route_explain.
// Strictly never presents an assumption as a confirmed route.

let backend = require("service_check.service_check_backend");

function fetch_clash_connections(clash_url, secret) {
	if (!clash_url || !backend.cmd_exists("curl"))
		return null;
	let hdr = length(backend.as_string(secret)) > 0 ? (" -H " + backend.shell_quote("Authorization: Bearer " + secret)) : "";
	let r = backend.capture_cmd("curl -sS --max-time 3" + hdr + " " + backend.shell_quote(clash_url + "/connections"));
	if (r.code != 0) return null;
	try {
		let parsed = json(r.out);
		if (parsed && type(parsed.connections) == "array")
			return parsed.connections;
	} catch (e) {}
	return null;
}

function classify_outbound_kind(outbound) {
	if (!outbound || length(backend.as_string(outbound)) == 0)
		return "unknown";
	let s = lc(backend.as_string(outbound));
	if (index(s, "direct") >= 0 || index(s, "bypass") >= 0 || index(s, "local") >= 0)
		return "direct";
	if (index(s, "block") >= 0 || index(s, "reject") >= 0 || index(s, "drop") >= 0)
		return "block";
	return "proxy";
}

function find_connection_outbound(connections, host, ip, port) {
	if (!connections || type(connections) != "array")
		return null;
	let h = lc(backend.as_string(host));
	let target_ip = backend.as_string(ip);
	let target_port = port ? ("" + port) : "";
	for (let i = length(connections) - 1; i >= 0; i--) {
		let c = connections[i];
		if (!c || !c.metadata) continue;
		let m = c.metadata;
		let mh = lc(backend.as_string(m.host));
		let mip = backend.as_string(m.destinationIP);
		let mport = backend.as_string(m.destinationPort);
		let host_match = (length(h) > 0 && mh == h);
		let ip_match = (length(target_ip) > 0 && mip == target_ip);
		let port_match = (length(target_port) == 0 || mport == target_port);
		if ((host_match || ip_match) && port_match) {
			if (type(c.chains) == "array" && length(c.chains) > 0)
				return join(" <- ", c.chains);
		}
	}
	return null;
}

function explain_route_via_routex(host, port, kind, ip) {
	if (!host || length(backend.as_string(host)) == 0) return null;
	let net = (kind == "udp" || kind == "udp_dns" || kind == "quic") ? "udp" : "tcp";
	let p = int(port || 443);
	let req_obj = {
		domain: backend.as_string(host),
		port: p,
		network: net,
		source: { kind: "device", ip: "192.168.1.100", interface: "br-lan" }
	};
	if (ip && match(backend.as_string(ip), /^(\d{1,3}\.){3}\d{1,3}$/))
		req_obj.destination_ip = backend.as_string(ip);
	let payload = sprintf("%J", req_obj);
	let r = backend.capture_cmd("/usr/bin/routex route_explain " + backend.shell_quote(payload));
	if (r.code != 0) return null;
	try {
		let data = json(r.out);
		if (data && type(data) == "object")
			return data;
	} catch (e) {}
	return null;
}

function extract_explain_outbound(exp_data) {
	if (!exp_data || type(exp_data) != "object") return null;
	let d = exp_data.data || exp_data;
	if (d.decision && type(d.decision) == "object") {
		if (d.decision.outbound && length(backend.as_string(d.decision.outbound)) > 0)
			return backend.as_string(d.decision.outbound);
		if (d.decision.status == "direct")
			return "direct";
	}
	if (d.outbound && length(backend.as_string(d.outbound)) > 0)
		return backend.as_string(d.outbound);
	if (d.selected_node && length(backend.as_string(d.selected_node)) > 0)
		return backend.as_string(d.selected_node);
	if (d.status == "direct")
		return "direct";
	return null;
}

function detect_live_outbound(clash_url, secret, host, ip, port) {
	if (!clash_url || !host) return null;
	let p = int(port || 443);
	// Open a brief held TCP connection so Clash API /connections reliably sees it
	let hold_cmd = "(sleep 2) | nc " + backend.shell_quote(host) + " " + p + " >/dev/null 2>&1 & echo $!";
	let r = backend.capture_cmd(hold_cmd);
	let pid = int(backend.trim_str(r.out));
	let found = null;
	for (let attempt = 0; attempt < 3; attempt++) {
		system("usleep 250000 2>/dev/null || sleep 1");
		let conns = fetch_clash_connections(clash_url, secret);
		found = find_connection_outbound(conns, host, ip, p);
		if (found) break;
	}
	if (pid > 1)
		system("kill " + pid + " >/dev/null 2>&1");
	return found;
}

function verify_route(expected_route, probe_result, connections, core, clash_url, clash_secret) {
	let exp = expected_route || "any";
	let outbound = find_connection_outbound(connections, probe_result.host, probe_result.ip, probe_result.port);
	let source = outbound ? "clash_api" : null;

	// If short-lived curl connection already closed before Clash API poll,
	// briefly hold a TCP socket and re-query Clash API /connections.
	if (!outbound && clash_url && probe_result.status != "error") {
		outbound = detect_live_outbound(clash_url, clash_secret, probe_result.host, probe_result.ip, probe_result.port);
		if (outbound) source = "clash_api";
	}

	// Fallback to RouteX route_explain for deterministic rule-based outbound.
	if (!outbound && core && core.running) {
		let ex = explain_route_via_routex(probe_result.host, probe_result.port, probe_result.kind, probe_result.ip);
		let ex_out = extract_explain_outbound(ex);
		if (ex_out) {
			outbound = ex_out + " (rule)";
			source = "route_explain";
		}
	}

	let actual_route = "unconfirmed";
	if (outbound) {
		actual_route = classify_outbound_kind(outbound);
	}

	let route_status = "unconfirmed";
	let route_detail = (core && !core.running)
		? "Active core is stopped; route cannot be confirmed."
		: "Route could not be confirmed from live core telemetry.";

	if (outbound) {
		if (exp == "any") {
			route_status = "matched";
			route_detail = (source == "clash_api" ? "Live Clash API outbound: " : "Matched RouteX rule outbound: ") + outbound;
		} else if (actual_route == exp) {
			route_status = "matched";
			route_detail = "Matches expected " + exp + " via " + outbound;
		} else {
			route_status = "mismatch";
			route_detail = "Expected " + exp + ", but traffic used " + actual_route + " (" + outbound + ")";
		}
	} else if (core && !core.supports_clash_api) {
		route_status = "unconfirmed";
		route_detail = "Active core does not provide outbound telemetry.";
	}

	return {
		expected_route: exp,
		actual_route: actual_route,
		outbound: outbound,
		route_source: source,
		route_status: route_status,
		route_detail: route_detail
	};
}

return {
	fetch_clash_connections: fetch_clash_connections,
	classify_outbound_kind: classify_outbound_kind,
	find_connection_outbound: find_connection_outbound,
	explain_route_via_routex: explain_route_via_routex,
	verify_route: verify_route
};
