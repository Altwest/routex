// Hysteria2 (hysteria2://, hy2://) and TUIC (tuic://) URI parsers.
// Depends on: subscription.parser_base64, subscription.parser_validate, subscription.parser_normalize.

let pb64 = require("subscription.parser_base64");
let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function parse_hysteria2_server_ports(value) {
	value = as_string(value);
	if (index(value, ",") < 0 && index(value, "-") < 0)
		return null;

	let result = [];
	for (let entry in split(value, ",")) {
		entry = trim(entry);
		if (entry == "")
			return null;

		let dash = index(entry, "-");
		if (dash >= 0) {
			if (index(substr(entry, dash + 1), "-") >= 0)
				return null;

			let start = pval.normalize_port_number(substr(entry, 0, dash));
			let end = pval.normalize_port_number(substr(entry, dash + 1));
			if (start == "" || end == "" || int(start, 10) > int(end, 10))
				return null;

			push(result, start + ":" + end);
		} else {
			let port = pval.normalize_port_number(entry);
			if (port == "")
				return null;
			push(result, port + ":" + port);
		}
	}

	return length(result) > 0 ? result : null;
}

function parse_hysteria2(raw, url, opts) {
	opts = opts || {};
	if (!url)
		return null;
	let query = url.query || {};
	let mport = trim(as_string(query.mport || ""));
	let port_value = mport != "" ? mport : url.port;
	let server_ports = parse_hysteria2_server_ports(port_value);
	let server_port = pval.normalize_port_number(as_string(port_value));
	if (!pval.valid_server_host(url.host) || (server_ports == null && server_port == "") || as_string(url.userinfo) == "")
		return null;

	let password = url.userinfo;
	let tls = { enabled: true };
	if (as_string(query.sni || "") != "")
		tls.server_name = as_string(query.sni);
	if (pnorm.is_true(query.allowInsecure || query.insecure) && !!opts.allow_insecure)
		tls.insecure = true;
	if (as_string(query.alpn || "") != "")
		tls.alpn = pnorm.split_csv(query.alpn);

	let outbound = {
		type: "hysteria2",
		tag: url.fragment != "" ? url.fragment : (url.host + ":" + as_string(port_value)),
		share_link: raw,
		server: url.host,
		password,
		tls
	};
	if (server_ports != null)
		outbound.server_ports = server_ports;
	else
		outbound.server_port = int(server_port, 10);

	if (as_string(query.network || "") != "")
		outbound.network = as_string(query.network);
	if (pb64.is_integer_string(as_string(query.upmbps || "")))
		outbound.up_mbps = int(query.upmbps, 10);
	if (pb64.is_integer_string(as_string(query.downmbps || "")))
		outbound.down_mbps = int(query.downmbps, 10);
	if (as_string(query.obfs || "") != "" && query.obfs != "none") {
		outbound.obfs = { type: as_string(query.obfs) };
		if (as_string(query["obfs-password"] || "") != "")
			outbound.obfs.password = as_string(query["obfs-password"]);
	}
	return outbound;
}

function parse_tuic(raw, url, opts) {
	opts = opts || {};
	if (!url || !pval.valid_server_host(url.host) || !pval.valid_port(url.port) || as_string(url.userinfo) == "")
		return null;

	let query = url.query || {};
	let colon = index(url.userinfo, ":");
	let uuid = colon >= 0 ? substr(url.userinfo, 0, colon) : url.userinfo;
	let password = colon >= 0 ? substr(url.userinfo, colon + 1) : as_string(query.password || "");
	if (uuid == "")
		return null;

	let tls = { enabled: true };
	if (as_string(query.sni || "") != "")
		tls.server_name = as_string(query.sni);
	if (pnorm.is_true(query.allow_insecure || query.allowInsecure || query.insecure) && !!opts.allow_insecure)
		tls.insecure = true;
	let alpn = pnorm.split_csv(query.alpn || "");
	if (length(alpn) > 0)
		tls.alpn = alpn;

	let outbound = {
		type: "tuic",
		tag: url.fragment != "" ? url.fragment : (url.host + ":" + url.port),
		share_link: raw,
		server: url.host,
		server_port: url.port,
		uuid,
		tls
	};
	if (password != "")
		outbound.password = password;
	if (as_string(query.congestion_control || "") != "")
		outbound.congestion_control = as_string(query.congestion_control);
	if (as_string(query.udp_relay_mode || "") != "")
		outbound.udp_relay_mode = as_string(query.udp_relay_mode);
	if (pnorm.is_true(query.zero_rtt_handshake || query.reduce_rtt))
		outbound.zero_rtt_handshake = true;

	return outbound;
}

return {
	parse_hysteria2_server_ports,
	parse_hysteria2,
	parse_tuic
};
