// Final structural and core-compatibility verification of generated sing-box / tachyon-core JSON.
// Depends on: core.common, singbox.core_capabilities, singbox.json_renderer.

let common = require("core.common");
let core_caps = require("singbox.core_capabilities");
let json_renderer = require("singbox.json_renderer");

let as_string = common.as_string;

function has_internal_fields(value) {
	if (type(value) == "array") {
		for (let item in value)
			if (has_internal_fields(item))
				return true;
	} else if (type(value) == "object") {
		for (let k, v in value) {
			if (substr(k, 0, 9) == "__routex_")
				return true;
			if (has_internal_fields(v))
				return true;
		}
	}
	return false;
}

function verify_config(config, opts) {
	opts = opts || {};
	let errors = [];

	if (type(config) != "object")
		return { ok: false, errors: [ "config_not_object" ] };

	for (let req in [ "dns", "inbounds", "outbounds", "route" ]) {
		if (config[req] == null)
			push(errors, "missing_section:" + req);
	}
	if (length(errors) > 0)
		return { ok: false, errors };

	let caps = opts.capabilities != null
		? opts.capabilities
		: core_caps.capabilities_for(opts.sing_box_version || "", opts.supports_xhttp);

	// 1. Outbound tag uniqueness + core capability compatibility
	let outbound_tags = {};
	for (let ob in (config.outbounds || [])) {
		if (type(ob) != "object" || as_string(ob.tag) == "") {
			push(errors, "outbound_missing_tag");
			continue;
		}
		if (outbound_tags[ob.tag])
			push(errors, "duplicate_outbound_tag:" + ob.tag);
		outbound_tags[ob.tag] = true;

		if (!caps.supports_xhttp && core_caps.outbound_uses_xhttp(ob))
			push(errors, "incompatible_xhttp_outbound:" + ob.tag);
	}

	let compat = core_caps.check_config_compatibility(config, caps);
	if (!compat.ok) {
		for (let issue in (compat.issues || [])) {
			if (issue.code == "incompatible_xhttp")
				continue; // already reported above as incompatible_xhttp_outbound:<tag>
			push(errors, issue.code + (as_string(issue.target) != "" ? (":" + issue.target) : ""));
		}
	}

	// 2. Ruleset tag uniqueness
	let ruleset_tags = {};
	let rule_sets = type(config.route.rule_set) == "array" ? config.route.rule_set : [];
	for (let rs in rule_sets) {
		if (type(rs) != "object" || as_string(rs.tag) == "") {
			push(errors, "ruleset_missing_tag");
			continue;
		}
		if (ruleset_tags[rs.tag])
			push(errors, "duplicate_ruleset_tag:" + rs.tag);
		ruleset_tags[rs.tag] = true;
	}

	// 3. Validate route.rules references (no dangling outbound or rule_set tags)
	let rules = type(config.route.rules) == "array" ? config.route.rules : [];
	for (let r in rules) {
		if (type(r) != "object")
			continue;
		if (as_string(r.outbound) != "" && !outbound_tags[r.outbound])
			push(errors, "dangling_route_outbound:" + r.outbound);
		if (type(r.rule_set) == "array") {
			for (let tag in r.rule_set) {
				if (!ruleset_tags[as_string(tag)])
					push(errors, "dangling_route_ruleset:" + as_string(tag));
			}
		} else if (type(r.rule_set) == "string" && r.rule_set != "") {
			if (!ruleset_tags[r.rule_set])
				push(errors, "dangling_route_ruleset:" + r.rule_set);
		}
	}

	// 4. No internal __routex_* metadata left in rendered config
	if (has_internal_fields(config))
		push(errors, "internal_metadata_leaked");

	// 5. Ensure config serializes cleanly to valid JSON
	let serialized = json_renderer.render_deterministic(config);
	let reparsed = null;
	try {
		reparsed = json(serialized);
	} catch (e) {
		reparsed = null;
	}
	if (type(reparsed) != "object")
		push(errors, "invalid_json_serialization");

	return {
		ok: length(errors) == 0,
		errors,
		outbound_count: length(keys(outbound_tags)),
		ruleset_count: length(keys(ruleset_tags)),
		rule_count: length(rules)
	};
}

return {
	has_internal_fields,
	verify_config
};
