// Canonical normalization, transport builder, and stable identity-based deduplication.
// Depends on: subscription.parser_validate.

let pval = require("subscription.parser_validate");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function split_csv(value) {
	let result = [];
	for (let item in split(as_string(value), ",")) {
		item = trim(item);
		if (item != "")
			push(result, item);
	}
	return result;
}

function is_true(value) {
	if (value == null || value == "")
		return false;
	let s = lc(as_string(value));
	return s == "1" || s == "true" || s == "yes" || s == "on";
}

function canonical_runtime_value(value) {
	if (type(value) == "array") {
		let result = [];
		for (let item in value)
			push(result, canonical_runtime_value(item));
		return result;
	}
	if (type(value) == "object") {
		let result = {};
		let names = keys(value);
		sort(names, function(a, b) {
			return a < b ? -1 : (a > b ? 1 : 0);
		});
		for (let name in names) {
			if (name == "share_link")
				continue;
			result[name] = canonical_runtime_value(value[name]);
		}
		return result;
	}
	return value;
}

// Compute a deterministic identity key from connection parameters (EXCLUDING tag/display name).
// Different servers sharing the same display name get distinct keys and are NEVER wrongly dropped.
function outbound_identity_key(outbound) {
	if (type(outbound) != "object")
		return "";
	let copy = {};
	for (let k, v in outbound) {
		if (k == "tag" || k == "remark" || k == "share_link")
			continue;
		copy[k] = v;
	}
	return sprintf("%J", canonical_runtime_value(copy));
}

// Stable deduplication: preserves first occurrence order and keeps different servers
// even when they have the same display name (tag).
function deduplicate_outbounds(outbounds) {
	let seen = {};
	let result = [];
	let duplicates = 0;
	for (let ob in (outbounds || [])) {
		if (!pval.is_valid_outbound(ob))
			continue;
		let key = outbound_identity_key(ob);
		if (key != "" && seen[key]) {
			duplicates++;
			continue;
		}
		if (key != "")
			seen[key] = true;
		push(result, ob);
	}
	return { outbounds: result, duplicates };
}

function tls_alpn_for_transport(alpn, transport) {
	transport = lc(as_string(transport));
	if (transport == "xhttp" && length(alpn) == 0)
		return [ "h2", "http/1.1" ];
	if ((transport == "ws" || transport == "httpupgrade") && length(alpn) > 0)
		return [ "http/1.1" ];
	return alpn;
}

function build_tls(query, security, always_tls, allow_insecure) {
	query = query || {};
	security = lc(as_string(security));
	let sni = as_string(query.sni || query.peer || "");
	let fp = as_string(query.fp || "");
	let pbk = as_string(query.pbk || "");
	let sid = as_string(query.sid || "");
	let transport = lc(as_string(query.type || query.net || ""));
	let alpn = tls_alpn_for_transport(split_csv(query.alpn || ""), transport);

	let enabled = always_tls || security == "tls" || security == "reality" || security == "xtls" || pbk != "";
	if (!enabled)
		return { ok: true, tls: null };

	let tls = { enabled: true };
	if (sni != "")
		tls.server_name = sni;
	if (is_true(query.allowInsecure || query.insecure) && allow_insecure)
		tls.insecure = true;
	if (length(alpn) > 0)
		tls.alpn = alpn;

	if (security == "reality" || pbk != "") {
		if (!pval.reality_public_key_valid(pbk))
			return { ok: false, tls: null };
		tls.utls = { enabled: true, fingerprint: fp != "" ? fp : "chrome" };
		tls.reality = { enabled: true, public_key: pbk };
		if (sid != "")
			tls.reality.short_id = sid;
	} else if (fp != "") {
		tls.utls = { enabled: true, fingerprint: fp };
	}

	return { ok: true, tls };
}

function build_transport(query, sni) {
	query = query || {};
	let t = lc(as_string(query.type || query.net || ""));
	let path = as_string(query.path || "");
	let host = as_string(query.host || "");
	let service_name = as_string(query.serviceName || query.service_name || "");

	if (t == "" || t == "tcp" || t == "raw" || t == "none")
		return null;
	if (t == "ws") {
		let res = { type: "ws", path: path != "" ? path : "/" };
		if (host != "")
			res.headers = { Host: host };
		return res;
	}
	if (t == "grpc") {
		let res = { type: "grpc" };
		if (service_name != "")
			res.service_name = service_name;
		return res;
	}
	if (t == "http" || t == "h2") {
		let res = { type: "http" };
		if (path != "")
			res.path = path;
		if (host != "")
			res.host = split_csv(host);
		return res;
	}
	if (t == "httpupgrade") {
		let res = { type: "httpupgrade" };
		if (path != "")
			res.path = path;
		if (host != "")
			res.host = host;
		return res;
	}
	if (t == "xhttp") {
		let res = {
			type: "xhttp",
			mode: as_string(query.mode || "auto"),
			path: path != "" ? path : "/",
			x_padding_bytes: "100-1000",
			no_grpc_header: false,
			sc_max_each_post_bytes: 1000000,
			sc_min_posts_interval_ms: 30
		};
		let eff_host = host != "" ? host : as_string(sni || "");
		if (eff_host != "")
			res.host = eff_host;
		return res;
	}
	return null;
}

return {
	split_csv,
	is_true,
	canonical_runtime_value,
	outbound_identity_key,
	deduplicate_outbounds,
	tls_alpn_for_transport,
	build_tls,
	build_transport
};
