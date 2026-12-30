// Normalized internal model for routing core configuration generation.
// Depends on: core.common, singbox.core_capabilities.

let common = require("core.common");
let core_caps = require("singbox.core_capabilities");

let as_string = common.as_string;
let object_or_empty = common.object_or_empty;
let option = common.option;
let list_option = common.list_option;
let bool_option = common.bool_option;

function filter_enabled_sections(sections, deferred_set) {
	deferred_set = deferred_set || {};
	let active = [];
	for (let sec in (sections || [])) {
		if (type(sec) != "object")
			continue;
		let name = as_string(sec[".name"]);
		if (!bool_option(sec, "enabled", true))
			continue;
		if (name != "" && deferred_set[name])
			continue;
		push(active, sec);
	}
	return active;
}

function normalize_section_model(section) {
	section = object_or_empty(section);
	return {
		name: as_string(section[".name"]),
		enabled: bool_option(section, "enabled", true),
		action: option(section, "action", ""),
		community_lists: list_option(section, "community_lists"),
		domain_suffix: list_option(section, "domain_suffix"),
		ip_cidr: list_option(section, "ip_cidr"),
		source_ip_cidr: list_option(section, "source_ip_cidr"),
		custom_urls: list_option(section, "custom_urls")
	};
}

function build_generation_context(opts) {
	opts = opts || {};
	let deferred_map = {};
	for (let name in split(trim(as_string(opts.deferred_sections || "")), /[ \t\r\n,]+/))
		if (name != "")
			deferred_map[name] = true;

	let caps = core_caps.capabilities_for(opts.sing_box_version || "", opts.supports_xhttp);
	let sections = filter_enabled_sections(opts.sections || [], deferred_map);
	let servers = filter_enabled_sections(opts.servers || [], {});

	return {
		settings: object_or_empty(opts.settings),
		sections,
		servers,
		service_address: as_string(opts.service_address || "127.0.0.1"),
		mwan3_active: !!opts.mwan3_active,
		validation_only: !!opts.validation_only,
		capabilities: caps,
		has_active_routes: length(sections) > 0 || length(servers) > 0
	};
}

return {
	filter_enabled_sections,
	normalize_section_model,
	build_generation_context
};
