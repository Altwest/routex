// Structured subscription result, stage classification, and secret redaction.
// Leaf module: no dependencies on other subscription/* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

function int_or_zero(value) {
	value = as_string(value);
	if (match(value, /^[0-9]+$/) == null)
		return 0;
	return int(value);
}

// Extract only host[:port] from a URL, stripping credentials, paths, query tokens, and fragments.
function sanitize_url_host(url) {
	url = trim(as_string(url));
	if (url == "")
		return "";
	let scheme_pos = index(url, "://");
	let rest = scheme_pos >= 0 ? substr(url, scheme_pos + 3) : url;
	let slash = index(rest, "/");
	let qmark = index(rest, "?");
	let hash = index(rest, "#");
	let end = length(rest);
	if (slash >= 0 && slash < end) end = slash;
	if (qmark >= 0 && qmark < end) end = qmark;
	if (hash >= 0 && hash < end) end = hash;
	let authority = substr(rest, 0, end);
	let at = rindex(authority, "@");
	if (at >= 0)
		authority = substr(authority, at + 1);
	return trim(authority);
}

// Redact private subscription URLs, proxy share links, bearer tokens, and secret query parameters.
function redact_secrets(text) {
	let s = as_string(text);
	if (s == "")
		return "";
	// Mask proxy share links (vless://, vmess://, trojan://, ss://, hysteria2://, tuic://)
	s = replace(s, /(vless|vmess|trojan|ss|ssr|hysteria2|hysteria|tuic):\/\/[^ \t\r\n"']+/gi, "[REDACTED_SHARE_LINK]");
	// Mask http(s) URLs with path/query/credentials, keeping only scheme://host/[REDACTED]
	s = replace(s, /https?:\/\/[^ \t\r\n"']+/gi, function(m) {
		let host = sanitize_url_host(m);
		let scheme = lc(substr(m, 0, 5)) == "https" ? "https://" : "http://";
		return host != "" ? (scheme + host + "/[REDACTED]") : "[REDACTED_URL]";
	});
	// Mask Authorization / Bearer tokens
	s = replace(s, /Bearer[ \t]+[A-Za-z0-9._~+\/=-]+/gi, "Bearer [REDACTED]");
	// Mask sensitive key=value parameters
	s = replace(s, /(token|secret|password|passwd|key|auth|hwid)[ \t]*[=:][ \t]*[^ \t\r\n&;,"']+/gi, function(m, k) {
		return k + "=[REDACTED]";
	});
	return s;
}

function classify_download_stage(curl_status, http_code, has_proxy, oversized, empty_body) {
	if (oversized || curl_status == 63)
		return "oversize";
	if (curl_status == 28)
		return "timeout";
	if (curl_status == 47)
		return "redirect";
	if (curl_status == 5)
		return has_proxy ? "proxy_dns" : "dns";
	if (curl_status == 6)
		return "dns";
	if (curl_status == 7)
		return has_proxy ? "proxy_connect" : "connect";
	if (curl_status == 35 || curl_status == 51 || curl_status == 58 || curl_status == 60 || curl_status == 77 || curl_status == 83)
		return "tls";
	if (curl_status == 22 && http_code >= 400)
		return "http_" + as_string(http_code);
	if (http_code >= 400)
		return "http_" + as_string(http_code);
	if (curl_status == 0 && empty_body)
		return "empty_body";
	if (has_proxy && (curl_status == 56 || curl_status == 97))
		return "proxy_error";
	return curl_status == 0 ? "ok" : "network_error";
}

function download_route_label(proxy_address, download_section) {
	if (as_string(download_section) != "")
		return "via_section:" + as_string(download_section);
	if (as_string(proxy_address) != "")
		return "via_proxy";
	return "direct";
}

function format_download_diag_summary(diag) {
	if (type(diag) != "object")
		return "";
	let parts = [];
	if (as_string(diag.host) != "")
		push(parts, "host=" + as_string(diag.host));
	if (as_string(diag.download_route) != "")
		push(parts, "route=" + as_string(diag.download_route));
	if (int_or_zero(diag.redirects) > 0) {
		let r = "redirects=" + as_string(diag.redirects);
		if (as_string(diag.redirect_host) != "" && as_string(diag.redirect_host) != as_string(diag.host))
			r += "->" + as_string(diag.redirect_host);
		push(parts, r);
	}
	if (as_string(diag.stage) != "")
		push(parts, "stage=" + as_string(diag.stage));
	if (int_or_zero(diag.http_code) > 0)
		push(parts, "http=" + as_string(diag.http_code));
	return join(", ", parts);
}

function build_result(opts) {
	opts = opts || {};
	return {
		ok: !!opts.ok,
		source_id: as_string(opts.source_id),
		stage: as_string(opts.stage || (opts.ok ? "ok" : "error")),
		reason: redact_secrets(opts.reason || ""),
		changed: !!opts.changed,
		unchanged: !!opts.unchanged,
		generation_id: as_string(opts.generation_id || ""),
		rollback: as_string(opts.rollback || "none"),
		host: as_string(opts.host || ""),
		http_code: int_or_zero(opts.http_code),
		usable: int_or_zero(opts.usable),
		skipped: int_or_zero(opts.skipped)
	};
}

return {
	sanitize_url_host,
	redact_secrets,
	classify_download_stage,
	download_route_label,
	format_download_diag_summary,
	build_result
};
