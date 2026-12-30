// Routing rule construction and order-preserving deduplication.
// Depends on: core.common, singbox.json_renderer.

let common = require("core.common");
let json_renderer = require("singbox.json_renderer");

let as_string = common.as_string;

// Deduplicate identical routing rules while strictly preserving priority order.
function deduplicate_route_rules(rules) {
	let seen = {};
	let result = [];
	let removed = 0;
	for (let rule in (rules || [])) {
		if (type(rule) != "object")
			continue;
		let key = json_renderer.render_deterministic(rule);
		if (seen[key]) {
			removed++;
			continue;
		}
		seen[key] = true;
		push(result, rule);
	}
	return { rules: result, removed };
}

function build_section_route_rule(opts) {
	opts = opts || {};
	let rule = {
		action: as_string(opts.action || "route")
	};
	if (opts.inbound != null)
		rule.inbound = opts.inbound;
	if (as_string(opts.outbound) != "")
		rule.outbound = as_string(opts.outbound);
	for (let key in [ "domain", "domain_suffix", "domain_keyword", "domain_regex", "ip_cidr", "source_ip_cidr", "rule_set", "port", "port_range" ]) {
		if (type(opts[key]) == "array" && length(opts[key]) > 0)
			rule[key] = opts[key];
	}
	return rule;
}

return {
	deduplicate_route_rules,
	build_section_route_rule
};
