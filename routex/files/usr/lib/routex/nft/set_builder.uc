// Set definitions and PID-safe shadow-set naming for RouteX nftables.
// Leaf module: no dependencies on other nft/* modules.
let fs = require("fs");

function as_string(value) {
	return value == null ? "" : "" + value;
}

const SET_DEFINITIONS = {
	ipv4: "{ type ipv4_addr; flags interval; auto-merge; }",
	ipv6: "{ type ipv6_addr; flags interval; auto-merge; }",
	inet_service: "{ type inet_service; flags interval; auto-merge; }",
	ipv4_port: "{ type ipv4_addr . inet_service; flags interval; auto-merge; }",
	ipv6_port: "{ type ipv6_addr . inet_service; flags interval; auto-merge; }",
	ifname: "{ type ifname; flags interval; }"
};

function make_shadow_sets(live_sets) {
	let stamp = clock();
	let self_pid = as_string(fs.readlink("/proc/self") || "");
	if (!match(self_pid, /^[0-9]+$/))
		self_pid = as_string(stamp[0] % 100000);
	let suffix = "_sh_" + self_pid + "_" + as_string(stamp[1] % 100000);
	return {
		subnets: as_string(live_sets.subnets) + suffix,
		subnets6: as_string(live_sets.subnets6) + suffix,
		ip_ports: as_string(live_sets.ip_ports) + suffix,
		ip6_ports: as_string(live_sets.ip6_ports) + suffix
	};
}

function section_set_list(sets) {
	return [
		as_string(sets.subnets),
		as_string(sets.subnets6),
		as_string(sets.ip_ports),
		as_string(sets.ip6_ports)
	];
}

function section_set_definitions(sets) {
	let defs = {};
	defs[as_string(sets.subnets)] = SET_DEFINITIONS.ipv4;
	defs[as_string(sets.subnets6)] = SET_DEFINITIONS.ipv6;
	defs[as_string(sets.ip_ports)] = SET_DEFINITIONS.ipv4_port;
	defs[as_string(sets.ip6_ports)] = SET_DEFINITIONS.ipv6_port;
	return defs;
}

return {
	SET_DEFINITIONS,
	make_shadow_sets,
	section_set_list,
	section_set_definitions
};
