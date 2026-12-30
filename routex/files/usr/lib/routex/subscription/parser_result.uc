// Structured parsing results, per-line error diagnostics, and secret redaction.
// Leaf module: no dependencies on other subscription/parser_* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

// Redact credentials, UUIDs, passwords, keys, and base64 payloads from a URI before logging/errors.
function redact_uri_secret(line) {
	let s = trim(as_string(line));
	if (s == "")
		return "";
	let scheme_pos = index(s, "://");
	if (scheme_pos <= 0)
		return "[REDACTED_LINE]";
	let scheme = lc(substr(s, 0, scheme_pos));
	let rest = substr(s, scheme_pos + 3);
	let hash = index(rest, "#");
	if (hash >= 0)
		rest = substr(rest, 0, hash);
	let qmark = index(rest, "?");
	if (qmark >= 0)
		rest = substr(rest, 0, qmark);
	let at = rindex(rest, "@");
	if (at >= 0) {
		let hostport = substr(rest, at + 1);
		let slash = index(hostport, "/");
		if (slash >= 0)
			hostport = substr(hostport, 0, slash);
		return scheme + "://[REDACTED]@" + hostport;
	}
	return scheme + "://[REDACTED]";
}

function make_error(line_no, scheme, reason, detail) {
	return {
		line: int(line_no || 0),
		scheme: lc(as_string(scheme || "unknown")),
		reason: as_string(reason || "parse_failed"),
		detail: redact_uri_secret(detail || "")
	};
}

function build_parse_result(opts) {
	opts = opts || {};
	let outbounds = type(opts.outbounds) == "array" ? opts.outbounds : [];
	let errors = type(opts.errors) == "array" ? opts.errors : [];
	let skipped_reasons = type(opts.skipped_reasons) == "object" ? opts.skipped_reasons : {};
	return {
		ok: length(outbounds) > 0,
		version: 1,
		format: as_string(opts.format || "uri-list"),
		outbounds,
		count: length(outbounds),
		skipped: int(opts.skipped || 0),
		skipped_reasons,
		errors
	};
}

return {
	redact_uri_secret,
	make_error,
	build_parse_result
};
