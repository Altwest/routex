// DNS and DNS failover rule builders for sing-box / tachyon-core.
// Reuses existing singbox/dns.uc and singbox/dns_failover.uc without duplication.
// Depends on: core.common, singbox.constants, singbox.core_capabilities, singbox.fakeip_generator.

let constants = require("singbox.constants");
let core_caps = require("singbox.core_capabilities");
let fakeip_gen = require("singbox.fakeip_generator");

function copy_matchers(matchers) {
	let copy = {};
	for (let key, value in (matchers || {}))
		copy[key] = value;
	return copy;
}

function build_source_aware_bypass_dns_rules(matchers, rewrite_ttl, sing_box_version) {
	let rules = [];
	let non_fakeip_answer = {
		ip_cidr: [ constants.FAKEIP_INET4_RANGE, constants.FAKEIP_INET6_RANGE ],
		invert: true
	};

	if (core_caps.sing_box_uses_legacy_independent_cache(sing_box_version)) {
		push(rules, {
			type: "logical",
			mode: "and",
			rules: [ copy_matchers(matchers), non_fakeip_answer ],
			action: "route",
			server: constants.DNSMASQ_DNS_SERVER_TAG,
			rewrite_ttl
		});
	} else {
		// sing-box 1.14+ / tachyon-core: evaluate dnsmasq first, then match its response.
		let evaluate = copy_matchers(matchers);
		evaluate.action = "evaluate";
		evaluate.server = constants.DNSMASQ_DNS_SERVER_TAG;
		evaluate.rewrite_ttl = rewrite_ttl;
		push(rules, evaluate);

		non_fakeip_answer.match_response = true;
		push(rules, {
			type: "logical",
			mode: "and",
			rules: [ copy_matchers(matchers), non_fakeip_answer ],
			action: "respond"
		});
	}

	let fallback = copy_matchers(matchers);
	fallback.action = "route";
	fallback.server = constants.DNS_SERVER_TAG;
	fallback.query_type = [ "A", "AAAA" ];
	fallback.rewrite_ttl = rewrite_ttl;
	push(rules, fallback);
	return rules;
}

function add_source_aware_bypass_dns_rules(config, matchers, rewrite_ttl, sing_box_version) {
	for (let rule in build_source_aware_bypass_dns_rules(matchers, rewrite_ttl, sing_box_version))
		push(config.dns.rules, rule);
}

function validate_dns_structure(config) {
	if (type(config) != "object" || type(config.dns) != "object")
		return { ok: false, error: "missing_dns_section" };
	let servers = type(config.dns.servers) == "array" ? config.dns.servers : [];
	if (length(servers) == 0)
		return { ok: false, error: "empty_dns_servers" };

	let tags = {};
	for (let s in servers) {
		if (type(s) != "object" || !s.tag)
			return { ok: false, error: "invalid_dns_server" };
		if (tags[s.tag])
			return { ok: false, error: "duplicate_dns_server_tag:" + s.tag };
		tags[s.tag] = true;
	}
	if (config.dns.final && !tags[config.dns.final])
		return { ok: false, error: "missing_dns_final_server:" + config.dns.final };

	return {
		ok: true,
		server_count: length(servers),
		has_fakeip: !!tags[constants.FAKEIP_DNS_SERVER_TAG],
		has_bootstrap: !!tags[constants.BOOTSTRAP_DNS_SERVER_TAG]
	};
}

return {
	build_source_aware_bypass_dns_rules,
	add_source_aware_bypass_dns_rules,
	validate_dns_structure,
	is_fakeip_enabled: fakeip_gen.is_fakeip_enabled
};
