// Routing core capability facade delegating to the unified singbox.core_registry.
// Preserves backwards-compatible helpers for singbox/* generator submodules.

let common = require("core.common");
let core_registry = require("singbox.core_registry");

let as_string = common.as_string;

function is_tachyon_core_version(value) {
	return core_registry.capabilities_for_version(value).is_tachyon;
}

function sing_box_uses_legacy_independent_cache(value) {
	return core_registry.capabilities_for_version(value).legacy_independent_cache;
}

function supports_xhttp(version, explicit_flag) {
	return core_registry.capabilities_for_version(version, explicit_flag).supports_xhttp;
}

function outbound_uses_xhttp(outbound) {
	if (type(outbound) != "object")
		return false;
	let transport = type(outbound.transport) == "object" ? outbound.transport : null;
	return transport != null && lc(as_string(transport.type || "")) == "xhttp";
}

function outbound_vless_encryption_compatible(outbound, runtime_supports_xhttp, runtime_sing_box_version) {
	if (type(outbound) != "object" || lc(as_string(outbound.type || "")) != "vless")
		return true;
	let enc = trim(as_string(outbound.encryption || ""));
	if (enc == "" || lc(enc) == "none")
		return true;
	// Standard upstream sing-box 1.13.x does not accept VLESS encryption field;
	// tachyon-core and sing-box-extended handle valid PQ encryption strings.
	let caps = core_registry.capabilities_for_version(runtime_sing_box_version, runtime_supports_xhttp);
	return !!caps.supports_vless_encryption;
}

function capabilities_for(version, explicit_xhttp, opts) {
	return core_registry.capabilities_for_version(version, explicit_xhttp, opts);
}

function get_capabilities(opts) {
	return core_registry.get_capabilities(opts);
}

function check_config_compatibility(config, caps) {
	return core_registry.check_config_compatibility(config, caps);
}

function guard_core_switch(target_opts, active_config, current_caps) {
	return core_registry.guard_core_switch(target_opts, active_config, current_caps);
}

function invalidate_cache(cache_file) {
	return core_registry.invalidate_cache(cache_file);
}

return {
	is_tachyon_core_version,
	sing_box_uses_legacy_independent_cache,
	supports_xhttp,
	outbound_uses_xhttp,
	outbound_vless_encryption_compatible,
	capabilities_for,
	get_capabilities,
	check_config_compatibility,
	guard_core_switch,
	invalidate_cache
};
