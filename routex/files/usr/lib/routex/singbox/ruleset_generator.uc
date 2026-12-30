// Ruleset registration and address-matcher inspection helpers.
// Reuses existing singbox/rulesets.uc without duplication.
// Depends on: core.common.

let common = require("core.common");

let as_string = common.as_string;

function ruleset_registered(config, tag_name) {
	let list = type(config) == "object" && type(config.route) == "object" && type(config.route.rule_set) == "array"
		? config.route.rule_set
		: [];
	for (let entry in list) {
		if (type(entry) == "object" && as_string(entry.tag) == as_string(tag_name))
			return true;
	}
	return false;
}

function ruleset_has_address_matchers(value) {
	if (type(value) == "array") {
		for (let item in value)
			if (ruleset_has_address_matchers(item))
				return true;
	} else if (type(value) == "object") {
		if (value.ip_cidr != null || value.ip_is_private != null)
			return true;
		return ruleset_has_address_matchers(value.rules);
	}
	return false;
}

function register_remote_ruleset(config, tag, url, update_interval, download_detour) {
	if (ruleset_registered(config, tag))
		return false;
	let rule_set = {
		type: "remote",
		tag: as_string(tag),
		format: "binary",
		url: as_string(url),
		update_interval: as_string(update_interval || "1d")
	};
	if (as_string(download_detour) != "")
		rule_set.download_detour = as_string(download_detour);
	push(config.route.rule_set, rule_set);
	return true;
}

function register_local_ruleset(config, tag, path, format) {
	if (ruleset_registered(config, tag))
		return false;
	push(config.route.rule_set, {
		type: "local",
		tag: as_string(tag),
		format: as_string(format || "source"),
		path: as_string(path)
	});
	return true;
}

return {
	ruleset_registered,
	ruleset_has_address_matchers,
	register_remote_ruleset,
	register_local_ruleset
};
