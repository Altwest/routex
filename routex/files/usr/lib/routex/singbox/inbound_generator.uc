// Inbound (TPROXY, mixed proxy, TUN) spec builders for sing-box / tachyon-core.
// Depends on: core.common, singbox.constants.

let common = require("core.common");
let constants = require("singbox.constants");

let as_string = common.as_string;

function tproxy_inbound_spec(listen_port, opts) {
	opts = opts || {};
	return {
		type: "tproxy",
		tag: as_string(opts.tag || constants.TPROXY_INBOUND_TAG || "tproxy-in"),
		listen: as_string(opts.listen || "::"),
		listen_port: int(listen_port || 1602),
		network: as_string(opts.network || "tcp")
	};
}

function mixed_inbound_spec(tag, listen, listen_port) {
	return {
		type: "mixed",
		tag: as_string(tag),
		listen: as_string(listen || "127.0.0.1"),
		listen_port: int(listen_port)
	};
}

function tun_inbound_spec(opts) {
	opts = opts || {};
	return {
		type: "tun",
		tag: as_string(opts.tag || "tun-in"),
		interface_name: as_string(opts.interface_name || "routex0"),
		address: type(opts.address) == "array" ? opts.address : [ "172.19.0.1/30" ],
		mtu: int(opts.mtu || 1500),
		auto_route: !!opts.auto_route,
		strict_route: !!opts.strict_route
	};
}

return {
	tproxy_inbound_spec,
	mixed_inbound_spec,
	tun_inbound_spec
};
