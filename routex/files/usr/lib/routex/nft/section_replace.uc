// Section subnet replacement validation and signature helpers.
// Uses: fs, nft.verify, nft.shadow_publish.
let fs = require("fs");
let nft_verify = require("nft.verify");
let shadow_publish = require("nft.shadow_publish");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function section_config_signature(section) {
	let result = { name: as_string(section[".name"]) }, names = keys(section);
	sort(names);
	for (let name in names)
		if (substr(name, 0, 1) != ".")
			result[name] = section[name];
	return sprintf("%J", result);
}

function source_rule_is_valid(rule, depth, ip_or_cidr_fn) {
	if (type(rule) != "object" || depth > 64)
		return false;
	if (rule.ip_cidr != null) {
		if (type(rule.ip_cidr) != "array" && type(rule.ip_cidr) != "string")
			return false;
		for (let value in (type(rule.ip_cidr) == "array" ? rule.ip_cidr : [ rule.ip_cidr ]))
			if (type(value) != "string" || !ip_or_cidr_fn(value))
				return false;
	}
	if (rule.rules != null) {
		if (type(rule.rules) != "array")
			return false;
		for (let child in rule.rules)
			if (!source_rule_is_valid(child, depth + 1, ip_or_cidr_fn))
				return false;
	}
	return true;
}

function input_is_valid(input, helpers) {
	if (type(input) != "object" || type(input.path) != "string" || input.path == "")
		return false;
	let info = fs.stat(input.path);
	if (!info || info.type != "file" || info.size > 8388608)
		return false;
	if (input.kind == "source") {
		let source = helpers.read_json_file(input.path);
		if (type(source) != "object" || type(source.rules) != "array")
			return false;
		for (let rule in source.rules)
			if (!source_rule_is_valid(rule, 0, helpers.ip_or_cidr))
				return false;
		return true;
	}
	if (input.kind != "plain")
		return false;
	let lines = helpers.trimmed_lines(input.path);
	if (length(lines) == 0)
		return false;
	for (let value in lines)
		if (!helpers.ip_or_cidr(value))
			return false;
	return true;
}

return {
	section_config_signature,
	source_rule_is_valid,
	input_is_valid,
	table_inventory: nft_verify.table_inventory,
	table_present_in_inventory: nft_verify.table_present_in_inventory,
	publish_shadow: shadow_publish.publish
};
