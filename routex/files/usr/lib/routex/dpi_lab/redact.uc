// RouteX Smart DPI Lab — Centralized Diagnostic Redaction & Safe Export (Read-Only)
// Uses pure POSIX ERE regexes compatible with OpenWrt musl ucode.

let common = require("dpi_lab.common");

const SCHEMA_VERSION = 1;

function create_redactor() {
	return {
		ip4_map: {},
		ip4_seq: 0,
		ip6_map: {},
		ip6_seq: 0,
		mac_map: {},
		mac_seq: 0
	};
}

function is_private_ipv4(ip) {
	let m = match(ip, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
	if (!m) return false;
	let a = int(m[1]), b = int(m[2]), c = int(m[3]), d = int(m[4]);
	if (a > 255 || b > 255 || c > 255 || d > 255) return false;
	if (a == 0 || a == 10 || a == 127) return true;
	if (a == 100 && b >= 64 && b <= 127) return true;
	if (a == 169 && b == 254) return true;
	if (a == 172 && b >= 16 && b <= 31) return true;
	if (a == 192 && b == 168) return true;
	if (a == 198 && (b == 18 || b == 19)) return true;
	return false;
}

function map_private_ipv4(ctx, ip) {
	if (!ctx.ip4_map[ip]) {
		ctx.ip4_seq++;
		let o4 = ((ctx.ip4_seq - 1) % 250) + 1;
		let o3 = 2 + int((ctx.ip4_seq - 1) / 250);
		ctx.ip4_map[ip] = sprintf("192.0.%d.%d", o3, o4);
	}
	return ctx.ip4_map[ip];
}

function map_private_ipv6(ctx, ip) {
	let k = lc(ip);
	if (!ctx.ip6_map[k]) {
		ctx.ip6_seq++;
		ctx.ip6_map[k] = sprintf("2001:db8::%x", ctx.ip6_seq);
	}
	return ctx.ip6_map[k];
}

function map_mac(ctx, mac) {
	let k = lc(replace(mac, /-/g, ":"));
	if (!ctx.mac_map[k]) {
		ctx.mac_seq++;
		let b5 = int(ctx.mac_seq / 256) % 256;
		let b6 = ctx.mac_seq % 256;
		ctx.mac_map[k] = sprintf("02:00:00:00:%02x:%02x", b5, b6);
	}
	return ctx.mac_map[k];
}

function redact_url_token(ctx, raw_url) {
	let m = match(raw_url, /^(https?):\/\/([^\/ \t\r\n?#]+)([^ \t\r\n]*)$/i);
	if (!m) return raw_url;
	let scheme = lc(m[1]);
	let authority = m[2];
	let rest = m[3] || "";

	// Strip userinfo (user:pass@host)
	let has_userinfo = index(authority, "@") >= 0;
	let host_port = has_userinfo ? replace(authority, /^[^@]+@/, "") : authority;
	let host = replace(host_port, /:[0-9]+$/, "");

	// Check if host is local/private
	let safe_host = host;
	if (is_private_ipv4(host)) {
		safe_host = map_private_ipv4(ctx, host);
	} else if (match(lc(host), /(^|\.)(localhost|local|lan|internal|home\.arpa|localdomain)$/)) {
		safe_host = "[redacted-local-host]";
	}

	let has_query = index(rest, "?") >= 0;
	let has_secret_query = match(rest, /[?&](token|key|auth|password|passwd|secret|sig|signature|expire|access_token|api_key|sub)=/i) != null;
	let has_sub_path = match(rest, /\/(sub|subscription|subscribe|videoplayback|profile|link)($|\/|\?)/i) != null;

	if (has_userinfo || has_secret_query || has_sub_path || (has_query && length(rest) > 24))
		return scheme + "://" + safe_host + "/... [redacted]";
	if (safe_host != host)
		return scheme + "://" + safe_host + rest;
	return raw_url;
}

function redact_string(ctx, text) {
	let s = common.as_string(text);
	if (s == "") return s;

	// 1. PEM private keys (POSIX ERE compatible)
	s = replace(s, /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[^-]*-----END [A-Z0-9 ]*PRIVATE KEY-----/g, "[redacted-private-key]");

	// 2. Proxy / subscription URIs
	s = replace(s, /(vless|vmess|trojan|ss|ssr|hy2|hysteria2|tuic|wireguard):\/\/[^ \t\r\n,'"]+/gi, "$1://[redacted]");

	// 3. HTTP / HTTPS URLs (userinfo, query secrets, subscription paths)
	s = replace(s, /https?:\/\/[^\] \t\r\n,'")]+/gi, function(u) {
		return redact_url_token(ctx, u);
	});

	// 4. HTTP Authorization & Cookie headers
	s = replace(s, /(authorization)[ \t]*:[ \t]*[^\r\n,;]+/gi, "$1: [redacted]");
	s = replace(s, /((set-)?cookie)[ \t]*:[ \t]*[^\r\n]+/gi, "$1: [redacted]");

	// 5. Key-value secrets (passwords, tokens, keys, auth, sig, bearer)
	s = replace(s, /(password|passwd|token|secret|api[_-]?key|auth[_-]?key|private[_-]?key|auth|sig|bearer)[ \t]*([:=])[ \t]*[^ \t\r\n,'";&]+/gi, "$1$2[redacted]");

	// 6. UUIDs
	s = replace(s, /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi, "[redacted-uuid]");

	// 7. User home directory paths
	s = replace(s, /(\/home\/|\/Users\/)[^\/ \t\r\n,'"]+/g, "$1[redacted]");
	s = replace(s, /([A-Za-z]:\\Users\\)[^\\ \t\r\n,'"]+/g, "$1[redacted]");

	// 8. MAC addresses (stable mapping per report)
	s = replace(s, /([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}/g, function(m) {
		return map_mac(ctx, m);
	});

	// 9. Private IPv4 addresses (stable mapping per report; public IPs preserved)
	s = replace(s, /[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/g, function(ip) {
		return is_private_ipv4(ip) ? map_private_ipv4(ctx, ip) : ip;
	});

	// 10. Private / ULA / link-local IPv6 addresses (stable mapping per report)
	s = replace(s, /(f[cd][0-9a-f]{2}|fe[89ab][0-9a-f]):[0-9a-f:]+/gi, function(ip6) {
		return map_private_ipv6(ctx, ip6);
	});

	// 11. Local / internal hostnames
	s = replace(s, /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.(lan|local|internal|home\.arpa|localdomain)/gi, "[redacted-local-host]");

	return s;
}

function is_sensitive_key(k) {
	return match(lc(common.as_string(k)), /^(password|passwd|token|secret|private_key|auth_key|api_key|authorization|cookie|set_cookie|subscription_url|subscription_urls|uci_config|raw_config)$/) != null;
}

function redact_value(ctx, val) {
	let t = type(val);
	if (t == "string")
		return redact_string(ctx, val);
	if (t == "array") {
		let out = [];
		for (let item in val)
			push(out, redact_value(ctx, item));
		return out;
	}
	if (t == "object") {
		let out = {};
		for (let k in val) {
			if (is_sensitive_key(k))
				out[k] = "[redacted]";
			else
				out[k] = redact_value(ctx, val[k]);
		}
		return out;
	}
	return val;
}

function format_text_report(kind, obj) {
	let lines = [
		"RouteX Smart DPI Lab Diagnostic Report (Redacted)",
		"Schema Version: " + SCHEMA_VERSION,
		"Kind: " + kind
	];
	if (type(obj) != "object")
		return join("\n", lines);

	if (kind == "transport") {
		push(lines, "Domain: " + (obj.domain || "-"));
		push(lines, "IP: " + (obj.ip || "-") + " (" + (obj.family || "ipv4") + ")");
		push(lines, "Class: " + (type(obj.class) == "array" && length(obj.class) > 0 ? join(", ", obj.class) : "inconclusive"));
		push(lines, "Confidence: " + int(obj.confidence || 0) + "%");
		push(lines, "Recommendation: " + (obj.recommendation || "retry_later"));
		if (type(obj.baseline) == "object") {
			push(lines, sprintf("Baseline: TCP=%s, TLS=%s, HTTP=%d",
				obj.baseline.tcp_ok ? "OK" : "FAIL",
				obj.baseline.tls_ok ? "OK" : "FAIL",
				int(obj.baseline.http_code || 0)));
		}
		if (type(obj.evidence) == "array" && length(obj.evidence) > 0) {
			push(lines, "Evidence:");
			for (let ev in obj.evidence)
				push(lines, "  - " + common.as_string(ev));
		}
	} else if (kind == "media_probe") {
		push(lines, "Domain: " + (obj.domain || "-"));
		push(lines, "URL Status: " + (obj.url_status || "-"));
		push(lines, "Data Phase: " + (obj.data_phase || "inconclusive"));
		push(lines, sprintf("HTTP: %d, Content-Type: %s", int(obj.http_code || 0), obj.content_type || "-"));
		push(lines, sprintf("Bytes: %d, Speed: %s KB/s, TTFB: %d ms",
			int(obj.bytes_received || 0), common.as_string(obj.speed_kbps || 0), int(obj.ttfb_ms || 0)));
		push(lines, "Stall: " + (obj.stall ? "yes" : "no"));
	} else if (kind == "node_discovery") {
		push(lines, "Sources: " + (type(obj.source) == "array" && length(obj.source) > 0 ? join(", ", obj.source) : "-"));
		let nodes = type(obj.nodes) == "array" ? obj.nodes : [];
		push(lines, "Nodes (" + length(nodes) + "):");
		for (let n in nodes) {
			push(lines, sprintf("  - %s [%s] (%s, %s, tcp443=%s)",
				n.hostname || "-",
				type(n.ips) == "array" ? join(", ", n.ips) : "",
				n.family || "ipv4",
				n.kind || "unknown",
				n.tcp443 || "not_tested"));
		}
		if (type(obj.warnings) == "array" && length(obj.warnings) > 0)
			push(lines, "Warnings: " + join("; ", obj.warnings));
	} else {
		if (obj.status)
			push(lines, "Lab Status: " + common.as_string(obj.status));
		if (type(obj.ipv6) == "object")
			push(lines, "IPv6: " + common.as_string(obj.ipv6.status || "not_configured"));
		if (type(obj.utls) == "object")
			push(lines, "uTLS: " + common.as_string(obj.utls.status || "unsupported") + " (fallback=" + common.as_string(obj.utls.fallback || "curl") + ")");
	}
	return join("\n", lines);
}

function build_safe_export(kind, raw_payload) {
	let allowed_kinds = [ "all", "overview", "transport", "media_probe", "node_discovery" ];
	let k = common.as_string(kind) || "all";
	if (index(allowed_kinds, k) < 0)
		return { schema_version: SCHEMA_VERSION, success: false, error: "invalid_export_kind", message: "Unsupported export kind: " + k };

	let ctx = create_redactor();
	let sanitized = redact_value(ctx, raw_payload);
	let text_report = format_text_report(k, sanitized);
	let json_report = sprintf("%.2J", sanitized);

	return {
		schema_version: SCHEMA_VERSION,
		success: true,
		redacted: true,
		kind: k,
		exported_at: common.now_iso(),
		data: sanitized,
		json_report,
		text_report
	};
}

return {
	SCHEMA_VERSION,
	create_redactor,
	redact_string,
	redact_value,
	build_safe_export
};
