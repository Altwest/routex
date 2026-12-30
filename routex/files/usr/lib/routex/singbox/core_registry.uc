// Unified routing core capability registry and compatibility verification.
// Single source of truth for sing-box (stable/tiny/extended) and tachyon-core.
// Depends on: core.common, singbox.core_probe.

let common = require("core.common");
let core_probe = require("singbox.core_probe");

let as_string = common.as_string;

const REGISTRY_SCHEMA_VERSION = 1;

function parse_semver(ver) {
	let m = match(as_string(ver), /([0-9]+)\.([0-9]+)(\.([0-9]+))?/);
	if (!m)
		return null;
	return [ int(m[1], 10), int(m[2], 10), int(m[4] || 0, 10) ];
}

function semver_at_least(ver, min_ver) {
	let a = parse_semver(ver);
	let b = parse_semver(min_ver);
	if (!a || !b)
		return false;
	for (let i = 0; i < 3; i++) {
		if (a[i] > b[i])
			return true;
		if (a[i] < b[i])
			return false;
	}
	return true;
}

function has_tag(tags, name) {
	name = lc(as_string(name));
	for (let t in (tags || [])) {
		if (lc(as_string(t)) == name)
			return true;
	}
	return false;
}

function has_any_tags(tags) {
	return type(tags) == "array" && length(tags) > 0;
}

function build_capabilities_from_probe(probe) {
	probe = probe || {};
	let ok = !!probe.ok;
	let engine = as_string(probe.engine || "none");
	let variant = as_string(probe.variant || "not-installed");
	let version = as_string(probe.version || "");
	let binary_path = as_string(probe.binary_path || "");
	let package_name = as_string(probe.package_name || "");
	let architecture = as_string(probe.architecture || "");
	let tags = type(probe.tags) == "array" ? probe.tags : [];

	let is_tachyon = engine == "tachyon-core" || variant == "tachyon-core" || index(lc(version), "tachyon") >= 0;
	let is_extended = !is_tachyon && (variant == "extended" || variant == "extended-compressed" || index(lc(version), "extended") >= 0);
	let is_tiny = !is_tachyon && !is_extended && (variant == "tiny" || package_name == "sing-box-tiny");

	let core_name = "none";
	if (is_tachyon)
		core_name = "tachyon-core";
	else if (is_extended)
		core_name = "sing-box-extended";
	else if (is_tiny)
		core_name = "sing-box-tiny";
	else if (engine == "sing-box")
		core_name = "sing-box";

	let tags_present = has_any_tags(tags);
	let sb_1_8 = is_tachyon || semver_at_least(version, "1.8.0");
	let sb_1_12 = is_tachyon || semver_at_least(version, "1.12.0");
	let sb_1_14 = !is_tachyon && semver_at_least(version, "1.14.0");

	let supports_xhttp = ok && (is_tachyon || is_extended || has_tag(tags, "with_xhttp"));
	let supports_grpc = ok && (is_tachyon || sb_1_12);
	let supports_websocket = ok && (is_tachyon || sb_1_8);
	let supports_reality = ok && (is_tachyon || is_extended || (sb_1_8 && (!tags_present || has_tag(tags, "with_utls"))));
	let supports_wireguard = ok && (is_tachyon || is_extended || (sb_1_8 && !is_tiny));
	let supports_amneziawg = ok && (is_tachyon || is_extended || has_tag(tags, "with_amneziawg"));
	let supports_hysteria2 = ok && (is_tachyon || is_extended || (sb_1_8 && (!is_tiny || has_tag(tags, "with_quic")) && (!tags_present || has_tag(tags, "with_quic"))));
	let supports_tuic = ok && (is_tachyon || is_extended || (sb_1_8 && (!is_tiny || has_tag(tags, "with_quic")) && (!tags_present || has_tag(tags, "with_quic"))));
	let supports_warp = supports_wireguard;
	let supports_tailscale = ok && (is_tachyon || is_extended || has_tag(tags, "with_tailscale"));
	let supports_rule_set = ok && sb_1_8;
	let supports_fakeip = ok && sb_1_8;
	let supports_dns_failover = ok && sb_1_12;
	let supports_vless_encryption = ok && (is_tachyon || is_extended || supports_xhttp);
	let legacy_independent_cache = !is_tachyon && !sb_1_14;

	let check_cmd = binary_path != "" ? [ binary_path, "check", "-c" ] : [];

	return {
		schema_version: REGISTRY_SCHEMA_VERSION,
		ok,
		error: probe.error || null,
		error_message: as_string(probe.error_message || ""),
		cache_hit: !!probe.cache_hit,
		core_name,
		engine,
		variant,
		binary_path,
		package_name,
		version,
		package_version: as_string(probe.package_version || ""),
		architecture,
		config_check_command: check_cmd,
		tags,
		is_tachyon,
		is_extended,
		is_tiny,
		supports_xhttp,
		supports_grpc,
		supports_websocket,
		supports_reality,
		supports_wireguard,
		supports_amneziawg,
		supports_hysteria2,
		supports_tuic,
		supports_warp,
		supports_tailscale,
		supports_rule_set,
		supports_fakeip,
		supports_dns_failover,
		supports_vless_encryption,
		legacy_independent_cache
	};
}

function get_capabilities(opts) {
	let probe = core_probe.probe_core(opts || {});
	return build_capabilities_from_probe(probe);
}

// Pure version/variant lookup (no binary execution) for generator/unit callers.
function capabilities_for_version(version, explicit_xhttp, opts) {
	opts = opts || {};
	let raw = as_string(version);
	let variant_file = as_string(opts.variant_state_file) != ""
		? as_string(opts.variant_state_file)
		: (getenv("SB_VARIANT_STATE_FILE") || "/etc/routex/sing-box-variant");
	let fs = require("fs");
	let marker = opts.variant != null ? as_string(opts.variant) : trim(as_string(fs.readfile(variant_file) || ""));
	let is_tc = index(lc(raw), "tachyon") >= 0 || marker == "tachyon-core";
	let is_ext = !is_tc && (index(lc(raw), "extended") >= 0 || marker == "extended" || marker == "extended-compressed");
	let is_tiny = !is_tc && !is_ext && marker == "tiny";
	let engine = is_tc ? "tachyon-core" : "sing-box";
	let variant = is_tc ? "tachyon-core" : (is_ext ? "extended" : (is_tiny ? "tiny" : "stable"));

	let probe = {
		ok: true,
		cache_hit: false,
		error: null,
		error_message: "",
		engine,
		variant,
		package_name: is_tc ? "tachyon-core" : (is_ext ? "sing-box-extended" : (is_tiny ? "sing-box-tiny" : "sing-box")),
		binary_path: is_tc ? "/usr/bin/tachyon-core" : "/usr/bin/sing-box",
		version: raw != "" ? raw : (is_tc ? "0.7.7" : "1.12.0"),
		package_version: "",
		architecture: as_string(opts.architecture || "x86_64"),
		tags: []
	};
	let caps = build_capabilities_from_probe(probe);
	if (explicit_xhttp != null) {
		caps.supports_xhttp = !!explicit_xhttp;
		caps.supports_vless_encryption = !!explicit_xhttp || caps.is_tachyon;
	}
	return caps;
}

function invalidate_cache(cache_file) {
	return core_probe.invalidate_cache(cache_file);
}

function outbound_has_amnezia_fields(item) {
	if (type(item) != "object")
		return false;
	for (let k in [ "jc", "jmin", "jmax", "s1", "s2", "h1", "h2", "h3", "h4", "amnezia", "amneziawg" ]) {
		if (item[k] != null)
			return true;
	}
	return false;
}

function add_issue(issues, code, feature, target, message) {
	push(issues, {
		code: as_string(code),
		feature: as_string(feature),
		target: as_string(target),
		message: as_string(message)
	});
}

function check_outbound_or_endpoint(item, caps, issues) {
	if (type(item) != "object")
		return;
	let t = lc(as_string(item.type || ""));
	let tag = as_string(item.tag || t || "unnamed");
	let transport = type(item.transport) == "object" ? item.transport : null;
	let tr_type = transport != null ? lc(as_string(transport.type || "")) : "";

	if (tr_type == "xhttp" && !caps.supports_xhttp)
		add_issue(issues, "incompatible_xhttp", "xhttp", tag,
			"Outbound '" + tag + "' requires XHTTP transport, which is not supported by " + caps.core_name);
	if (tr_type == "grpc" && !caps.supports_grpc)
		add_issue(issues, "incompatible_grpc", "grpc", tag,
			"Outbound '" + tag + "' requires gRPC transport, which is not supported by " + caps.core_name);
	if (tr_type == "ws" && !caps.supports_websocket)
		add_issue(issues, "incompatible_websocket", "websocket", tag,
			"Outbound '" + tag + "' requires WebSocket transport, which is not supported by " + caps.core_name);

	if (type(item.tls) == "object" && type(item.tls.reality) == "object" && item.tls.reality.enabled && !caps.supports_reality)
		add_issue(issues, "incompatible_reality", "reality", tag,
			"Outbound '" + tag + "' requires TLS Reality, which is not supported by " + caps.core_name);

	if (t == "vless") {
		let enc = trim(as_string(item.encryption || ""));
		if (enc != "" && lc(enc) != "none" && !caps.supports_vless_encryption)
			add_issue(issues, "incompatible_vless_encryption", "vless_encryption", tag,
				"Outbound '" + tag + "' requires VLESS encryption, which is not supported by " + caps.core_name);
	}

	if (t == "wireguard") {
		if (!caps.supports_wireguard)
			add_issue(issues, "incompatible_wireguard", "wireguard", tag,
				"Endpoint/outbound '" + tag + "' requires WireGuard, which is not supported by " + caps.core_name);
		if (outbound_has_amnezia_fields(item) && !caps.supports_amneziawg)
			add_issue(issues, "incompatible_amneziawg", "amneziawg", tag,
				"Endpoint/outbound '" + tag + "' requires AmneziaWG, which is not supported by " + caps.core_name);
	}

	if (t == "amneziawg" && !caps.supports_amneziawg)
		add_issue(issues, "incompatible_amneziawg", "amneziawg", tag,
			"Endpoint/outbound '" + tag + "' requires AmneziaWG, which is not supported by " + caps.core_name);

	if (t == "hysteria2" && !caps.supports_hysteria2)
		add_issue(issues, "incompatible_hysteria2", "hysteria2", tag,
			"Outbound '" + tag + "' requires Hysteria2, which is not supported by " + caps.core_name);

	if (t == "tuic" && !caps.supports_tuic)
		add_issue(issues, "incompatible_tuic", "tuic", tag,
			"Outbound '" + tag + "' requires TUIC, which is not supported by " + caps.core_name);

	if (t == "tailscale" && !caps.supports_tailscale)
		add_issue(issues, "incompatible_tailscale", "tailscale", tag,
			"Endpoint '" + tag + "' requires Tailscale, which is not supported by " + caps.core_name);

	if ((t == "warp" || item.warp === true) && !caps.supports_warp)
		add_issue(issues, "incompatible_warp", "warp", tag,
			"Endpoint '" + tag + "' requires WARP, which is not supported by " + caps.core_name);
}

function check_config_compatibility(config, caps) {
	caps = caps || get_capabilities({});
	let issues = [];

	if (!caps.ok) {
		add_issue(issues, caps.error || "core_unavailable", "core", caps.core_name || "none",
			caps.error_message || "Routing core is unavailable");
		return {
			ok: false,
			core_name: caps.core_name,
			version: caps.version,
			issues,
			summary: issues[0].message
		};
	}

	if (type(config) != "object") {
		add_issue(issues, "invalid_config", "config", "", "Configuration must be a JSON object");
		return {
			ok: false,
			core_name: caps.core_name,
			version: caps.version,
			issues,
			summary: issues[0].message
		};
	}

	for (let ob in (config.outbounds || []))
		check_outbound_or_endpoint(ob, caps, issues);
	for (let ep in (config.endpoints || []))
		check_outbound_or_endpoint(ep, caps, issues);

	if (type(config.route) == "object" && type(config.route.rule_set) == "array" && length(config.route.rule_set) > 0) {
		if (!caps.supports_rule_set)
			add_issue(issues, "incompatible_rule_set", "rule_set", "route.rule_set",
				"Configuration uses rule_set, which is not supported by " + caps.core_name);
	}

	if (type(config.dns) == "object") {
		let servers = type(config.dns.servers) == "array" ? config.dns.servers : [];
		let has_fakeip = false;
		let upstream_count = 0;
		for (let srv in servers) {
			if (type(srv) != "object")
				continue;
			let st = lc(as_string(srv.type || ""));
			if (st == "fakeip")
				has_fakeip = true;
			else if (st != "" && st != "rcode")
				upstream_count++;
		}
		if (has_fakeip && !caps.supports_fakeip)
			add_issue(issues, "incompatible_fakeip", "fakeip", "dns.servers",
				"Configuration uses FakeIP, which is not supported by " + caps.core_name);
		if ((upstream_count > 1 || config.dns.failover === true) && !caps.supports_dns_failover)
			add_issue(issues, "incompatible_dns_failover", "dns_failover", "dns.servers",
				"Configuration uses DNS failover, which is not supported by " + caps.core_name);
	}

	let summary = length(issues) == 0 ? "compatible" : issues[0].message;
	return {
		ok: length(issues) == 0,
		core_name: caps.core_name,
		version: caps.version,
		issues,
		summary
	};
}

// Pre-switch compatibility gate: evaluates target core against active config
// BEFORE stopping the currently running core.
function guard_core_switch(target_opts, active_config, current_caps) {
	let probe_opts = { ...(target_opts || {}), candidate_probe: true, bypass_cache: true };
	let target_caps = get_capabilities(probe_opts);
	let compat = active_config != null
		? check_config_compatibility(active_config, target_caps)
		: { ok: target_caps.ok, core_name: target_caps.core_name, version: target_caps.version, issues: target_caps.ok ? [] : [ { code: target_caps.error, feature: "core", target: target_caps.core_name, message: target_caps.error_message } ], summary: target_caps.ok ? "compatible" : target_caps.error_message };

	if (!target_caps.ok || !compat.ok) {
		return {
			ok: false,
			allow_switch: false,
			stop_active_core: false,
			active_preserved: true,
			rollback_required: false,
			error: !target_caps.ok ? (target_caps.error || "target_core_unavailable") : "incompatible_target_core",
			message: compat.summary,
			current_core: current_caps ? current_caps.core_name : "",
			target_capabilities: target_caps,
			compatibility: compat
		};
	}

	return {
		ok: true,
		allow_switch: true,
		stop_active_core: true,
		active_preserved: false,
		rollback_required: false,
		error: null,
		message: "Target core is compatible with active configuration",
		current_core: current_caps ? current_caps.core_name : "",
		target_capabilities: target_caps,
		compatibility: compat
	};
}

return {
	REGISTRY_SCHEMA_VERSION,
	parse_semver,
	semver_at_least,
	build_capabilities_from_probe,
	get_capabilities,
	capabilities_for_version,
	check_config_compatibility,
	guard_core_switch,
	invalidate_cache
};
