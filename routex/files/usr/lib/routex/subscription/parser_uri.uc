// Unified URI dispatcher and deterministic subscription text parser.
// Depends on: parser_base64, parser_validate, parser_normalize, parser_result,
//             parser_vless, parser_trojan, parser_ss, parser_hysteria, parser_wireguard.

let pb64 = require("subscription.parser_base64");
let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");
let pres = require("subscription.parser_result");
let pvless = require("subscription.parser_vless");
let ptrojan = require("subscription.parser_trojan");
let pss = require("subscription.parser_ss");
let phy = require("subscription.parser_hysteria");
let pwg = require("subscription.parser_wireguard");

const MAX_LINE_LEN = 262144;

function as_string(value) {
	return value == null ? "" : "" + value;
}

function is_supported_scheme(line) {
	line = as_string(line);
	return pb64.starts_with(line, "ss://") ||
		pb64.starts_with(line, "vmess://") ||
		pb64.starts_with(line, "vless://") ||
		pb64.starts_with(line, "trojan://") ||
		pb64.starts_with(line, "hysteria2://") ||
		pb64.starts_with(line, "hy2://") ||
		pb64.starts_with(line, "tuic://") ||
		pb64.starts_with(line, "wireguard://") ||
		pb64.starts_with(line, "wg://") ||
		pb64.starts_with(line, "awg://") ||
		pb64.starts_with(line, "socks://") ||
		pb64.starts_with(line, "socks4://") ||
		pb64.starts_with(line, "socks4a://") ||
		pb64.starts_with(line, "socks5://");
}

function parse_uri(line, opts) {
	opts = opts || {};
	line = trim(as_string(line));
	let line_no = int(opts.line_no || 0);

	if (line == "" || pb64.starts_with(line, "#"))
		return { ok: false, ignored: true, outbound: null, error: null };
	if (length(line) > MAX_LINE_LEN)
		return { ok: false, ignored: false, outbound: null, error: pres.make_error(line_no, "unknown", "line_too_long", line) };

	let scheme_pos = index(line, "://");
	if (scheme_pos <= 0)
		return { ok: false, ignored: false, outbound: null, error: pres.make_error(line_no, "unknown", "malformed_uri", line) };

	let scheme = lc(substr(line, 0, scheme_pos));
	let outbound = null;

	if (scheme == "ss") {
		outbound = pss.parse_shadowsocks(line);
	} else {
		let url = pb64.parse_url(line);
		if (!url)
			return { ok: false, ignored: false, outbound: null, error: pres.make_error(line_no, scheme, "malformed_uri", line) };
		if (scheme == "vless")
			outbound = pvless.parse_vless(line, url, opts);
		else if (scheme == "trojan")
			outbound = ptrojan.parse_trojan(line, url, opts);
		else if (scheme == "hysteria2" || scheme == "hy2")
			outbound = phy.parse_hysteria2(line, url, opts);
		else if (scheme == "tuic")
			outbound = phy.parse_tuic(line, url, opts);
		else if (scheme == "wireguard" || scheme == "wg" || scheme == "awg")
			outbound = pwg.parse_wireguard(line, url);
		else
			return { ok: false, ignored: false, outbound: null, error: pres.make_error(line_no, scheme, "unsupported_protocol", line) };
	}

	if (outbound == null)
		return { ok: false, ignored: false, outbound: null, error: pres.make_error(line_no, scheme, "invalid_uri_fields", line) };

	let val_reason = pval.outbound_validation_reason(outbound);
	if (val_reason != "")
		return { ok: false, ignored: false, outbound: null, error: pres.make_error(line_no, scheme, val_reason, line) };

	return { ok: true, ignored: false, outbound, error: null };
}

// Parse a full subscription text (Base64, plain-text URI list, or mixed with comments/blank lines).
// Single bad lines never abort parsing; secrets are never included in errors; result is deterministic.
function parse_subscription_text(raw, opts) {
	opts = opts || {};
	let text = as_string(raw);
	let fmt = pb64.detect_format(text);
	if (fmt == "empty")
		return pres.build_parse_result({ format: "empty", outbounds: [], skipped: 0, errors: [] });

	let work = text;
	if (fmt == "base64") {
		let decoded = pb64.base64_decode(trim(text));
		if (decoded == null || decoded == "") {
			return pres.build_parse_result({
				format: "base64",
				outbounds: [],
				skipped: 1,
				skipped_reasons: { invalid_base64: 1 },
				errors: [ pres.make_error(1, "base64", "invalid_base64", "") ]
			});
		}
		work = decoded;
	}

	work = replace(work, /\r/g, "");
	let parsed_outbounds = [];
	let skipped = 0;
	let skipped_reasons = {};
	let errors = [];

	let lines = split(work, "\n");
	for (let i = 0; i < length(lines); i++) {
		let res = parse_uri(lines[i], { ...opts, line_no: i + 1 });
		if (res.ignored)
			continue;
		if (res.ok) {
			push(parsed_outbounds, res.outbound);
		} else {
			skipped++;
			let r = res.error ? res.error.reason : "parse_failed";
			skipped_reasons[r] = (skipped_reasons[r] || 0) + 1;
			if (res.error)
				push(errors, res.error);
		}
	}

	let dedup = pnorm.deduplicate_outbounds(parsed_outbounds);
	if (dedup.duplicates > 0) {
		skipped += dedup.duplicates;
		skipped_reasons["duplicate_server"] = (skipped_reasons["duplicate_server"] || 0) + dedup.duplicates;
	}

	return pres.build_parse_result({
		format: fmt == "base64" ? "base64" : "uri-list",
		outbounds: dedup.outbounds,
		skipped,
		skipped_reasons,
		errors
	});
}

return {
	is_supported_scheme,
	parse_uri,
	parse_subscription_text
};
