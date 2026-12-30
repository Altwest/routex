// FakeIP configuration builder for sing-box / tachyon-core.
// Depends on: core.common, singbox.constants.

let common = require("core.common");
let constants = require("singbox.constants");

function is_fakeip_enabled(settings) {
	return common.bool_option(common.object_or_empty(settings), "fakeip_enabled", true);
}

function fakeip_server_spec(settings, opts) {
	opts = opts || {};
	let inet4 = common.as_string(opts.inet4_range || constants.FAKEIP_INET4_RANGE || "198.18.0.0/15");
	let inet6 = common.as_string(opts.inet6_range || constants.FAKEIP_INET6_RANGE || "fc00::/18");
	let ipv6 = common.bool_option(common.object_or_empty(settings), "ipv6_enabled", false);

	let spec = {
		type: "fakeip",
		tag: constants.FAKEIP_DNS_SERVER_TAG || "fakeip-dns-server",
		inet4_range: inet4
	};
	if (ipv6 && inet6 != "")
		spec.inet6_range = inet6;
	return spec;
}

return {
	is_fakeip_enabled,
	fakeip_server_spec
};
