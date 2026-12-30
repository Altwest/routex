// WireGuard & AmneziaWG (wireguard://, wg://, awg://) URI parser.
// Depends on: subscription.parser_base64, subscription.parser_validate, subscription.parser_normalize.

let pb64 = require("subscription.parser_base64");
let pval = require("subscription.parser_validate");
let pnorm = require("subscription.parser_normalize");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function parse_reserved(value) {
	let parts = pnorm.split_csv(value);
	if (length(parts) == 0)
		return null;
	let nums = [];
	for (let p in parts) {
		if (!pb64.is_integer_string(p))
			return null;
		let n = int(p, 10);
		if (n < 0 || n > 255)
			return null;
		push(nums, n);
	}
	return nums;
}

function parse_wireguard(raw, url) {
	if (!url || !pval.valid_server_host(url.host) || !pval.valid_port(url.port))
		return null;

	let query = url.query || {};
	let private_key = as_string(url.userinfo || query.private_key || query.privatekey || "");
	let peer_public_key = as_string(query.publickey || query.public_key || query.peer_public_key || "");
	if (private_key == "" || peer_public_key == "")
		return null;

	let local_address = pnorm.split_csv(query.address || query.local_address || "");
	if (length(local_address) == 0)
		local_address = [ "10.0.0.2/32" ];

	let outbound = {
		type: "wireguard",
		tag: url.fragment != "" ? url.fragment : (url.host + ":" + url.port),
		share_link: raw,
		server: url.host,
		server_port: url.port,
		local_address,
		private_key,
		peer_public_key
	};

	if (as_string(query.presharedkey || query.pre_shared_key || "") != "")
		outbound.pre_shared_key = as_string(query.presharedkey || query.pre_shared_key);
	if (pb64.is_integer_string(as_string(query.mtu || ""))) {
		let mtu = int(query.mtu, 10);
		if (mtu >= 576 && mtu <= 65535)
			outbound.mtu = mtu;
	}
	let reserved = parse_reserved(query.reserved || "");
	if (reserved != null)
		outbound.reserved = reserved;

	// AmneziaWG obfuscation parameters
	let awg_keys = [ "jc", "jmin", "jmax", "s1", "s2", "h1", "h2", "h3", "h4" ];
	let awg = {};
	for (let k in awg_keys) {
		if (pb64.is_integer_string(as_string(query[k] || "")))
			awg[k] = int(query[k], 10);
	}
	if (length(keys(awg)) > 0)
		outbound.amnezia = awg;

	return outbound;
}

return {
	parse_wireguard
};
