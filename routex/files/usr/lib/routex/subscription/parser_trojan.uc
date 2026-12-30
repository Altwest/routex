// Trojan URI parser.
// Depends on: subscription.parser_validate, subscription.parser_normalize.

let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function parse_trojan(raw, url, opts) {
	opts = opts || {};
	if (!url || !pval.valid_server_host(url.host) || !pval.valid_port(url.port) || as_string(url.userinfo) == "")
		return null;

	let query = url.query || {};
	let outbound = {
		type: "trojan",
		tag: url.fragment != "" ? url.fragment : (url.host + ":" + url.port),
		share_link: raw,
		server: url.host,
		server_port: url.port,
		password: url.userinfo
	};

	let tls_res = type(opts.add_tls) == "function" ?
		opts.add_tls(url, query.security || "", true) :
		pnorm.build_tls(query, query.security || "", true, !!opts.allow_insecure);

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
	parse_trojan
};
