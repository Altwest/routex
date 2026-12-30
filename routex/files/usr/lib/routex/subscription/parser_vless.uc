// VLESS URI parser.
// Depends on: subscription.parser_validate, subscription.parser_normalize.

let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function parse_vless(raw, url, opts) {
	opts = opts || {};
	if (!url || !pval.valid_server_host(url.host) || !pval.valid_port(url.port) || as_string(url.userinfo) == "")
		return null;

	let query = url.query || {};
	let flow = as_string(query.flow || "");
	if (!pval.vless_flow_supported(flow))
		return null;

	let packet_encoding = as_string(query.packetEncoding || "");
	if (packet_encoding != "xudp" && packet_encoding != "packetaddr")
		packet_encoding = "";
	let encryption = pval.normalize_vless_encryption(query.encryption || "");

	let outbound = {
		type: "vless",
		tag: url.fragment != "" ? url.fragment : (url.host + ":" + url.port),
		share_link: raw,
		server: url.host,
		server_port: url.port,
		uuid: url.userinfo
	};
	if (encryption != "")
		outbound.encryption = encryption;
	if (flow != "")
		outbound.flow = flow;
	if (packet_encoding != "")
		outbound.packet_encoding = packet_encoding;

	let tls_res = type(opts.add_tls) == "function" ?
		opts.add_tls(url, query.security || "", false) :
		pnorm.build_tls(query, query.security || "", false, !!opts.allow_insecure);

	if (type(tls_res) == "array") {
		if (!tls_res[1])
			return null;
		if (tls_res[0])
			outbound.tls = tls_res[0];
	} else {
		if (!tls_res || !tls_res.ok)
			return null;
		if (tls_res.tls)
			outbound.tls = tls_res.tls;
	}

	let transport = type(opts.add_transport) == "function" ?
		opts.add_transport(url) :
		pnorm.build_transport(query, query.sni || "");
	if (transport)
		outbound.transport = transport;

	return outbound;
}

return {
	parse_vless
};
