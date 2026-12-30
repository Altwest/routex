// Routing core (sing-box / tachyon-core) selection, compatibility verification, and switch helpers.
// Depends on: components.action_verify, components.action_backup, singbox.core_registry.

let fs = require("fs");
let action_verify = require("components.action_verify");
let action_backup = require("components.action_backup");
let core_registry = require("singbox.core_registry");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function sing_box_variant_is_package_managed(variant) {
	variant = as_string(variant);
	return variant == "stable" || variant == "tiny" || variant == "extended";
}

function package_name_for_variant(variant) {
	variant = as_string(variant);
	if (variant == "tiny")
		return "sing-box-tiny";
	if (variant == "stable")
		return "sing-box";
	if (variant == "extended")
		return "sing-box-extended";
	if (variant == "tachyon-core")
		return "tachyon-core";
	return "";
}

function engine_for_variant(variant) {
	return as_string(variant) == "tachyon-core" ? "tachyon-core" : "sing-box";
}

function parse_semver(ver) {
	let m = match(as_string(ver), /([0-9]+)\.([0-9]+)(\.([0-9]+))?/);
	if (!m)
		return null;
	return [ int(m[1]), int(m[2]), int(m[4] || 0) ];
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

// Validate that a routing core candidate (sing-box or tachyon-core) is compatible
// with the current OpenWrt router environment before installing or switching.
function check_core_compatibility(candidate, env) {
	candidate = candidate || {};
	env = env || {};

	let variant = as_string(candidate.variant);
	if (variant != "stable" && variant != "tiny" && variant != "extended" &&
		variant != "extended-compressed" && variant != "tachyon-core")
		return { ok: false, error: "unsupported_variant", message: "Unsupported routing core variant: " + variant };

	let req_arch = as_string(env.architecture);
	let cand_arch = as_string(candidate.architecture);
	if (req_arch != "" && cand_arch != "" && cand_arch != "all" && cand_arch != req_arch)
		return {
			ok: false,
			error: "arch_mismatch",
			message: "Incompatible core architecture: candidate " + cand_arch + " != host " + req_arch
		};

	let req_pkg = as_string(env.package_type);
	let cand_pkg = as_string(candidate.package_type);
	if (req_pkg != "" && cand_pkg != "" && cand_pkg != "tarball" && cand_pkg != req_pkg)
		return {
			ok: false,
			error: "package_type_mismatch",
			message: "Incompatible package format: candidate " + cand_pkg + " != host " + req_pkg
		};

	let min_version = as_string(env.min_sing_box_version || "1.12.0");
	if (variant != "tachyon-core") {
		let ver = as_string(candidate.version);
		if (ver == "" || !semver_at_least(ver, min_version))
			return {
				ok: false,
				error: "incompatible_version",
				message: "Incompatible sing-box version " + (ver || "unknown") + "; minimum required is " + min_version
			};
		if (variant == "extended" || variant == "extended-compressed") {
			if (candidate.binary_version != null && index(as_string(candidate.binary_version), "extended") < 0)
				return {
					ok: false,
					error: "incompatible_variant_binary",
					message: "Binary does not report sing-box-extended capabilities"
				};
		}
	} else {
		let ver = as_string(candidate.version);
		if (ver == "" || parse_semver(ver) == null)
			return {
				ok: false,
				error: "incompatible_version",
				message: "Invalid Tachyon Core version: " + (ver || "unknown")
			};
	}

	if (candidate.active_config != null) {
		let target_opts = {
			variant,
			core_name: engine_for_variant(variant),
			architecture: cand_arch != "" ? cand_arch : (req_arch != "" ? req_arch : "x86_64"),
			version_output: candidate.version_output != null
				? candidate.version_output
				: (engine_for_variant(variant) + " version " + as_string(candidate.version))
		};
		let guard = core_registry.guard_core_switch(target_opts, candidate.active_config, env.current_capabilities);
		if (!guard.allow_switch) {
			return {
				ok: false,
				allow_switch: false,
				stop_active_core: false,
				active_preserved: true,
				error: guard.error || "incompatible_config",
				message: guard.message,
				compatibility: guard.compatibility
			};
		}
	}

	return {
		ok: true,
		allow_switch: true,
		variant,
		engine: engine_for_variant(variant),
		package_name: package_name_for_variant(variant)
	};
}

function plan_core_switch(current_variant, target_variant) {
	current_variant = as_string(current_variant || "not-installed");
	target_variant = as_string(target_variant);
	let current_engine = current_variant == "not-installed" ? "" : engine_for_variant(current_variant);
	let target_engine = engine_for_variant(target_variant);
	let switching_engine = current_engine != "" && current_engine != target_engine;
	let conflicts = [];

	if (target_variant == "tachyon-core") {
		if (current_variant != "not-installed" && current_variant != "tachyon-core")
			conflicts = [ "sing-box-extended", "sing-box-tiny", "sing-box" ];
	} else {
		if (current_variant == "tachyon-core")
			push(conflicts, "tachyon-core");
		let target_pkg = package_name_for_variant(target_variant);
		for (let pkg in [ "sing-box-extended", "sing-box-tiny", "sing-box" ])
			if (pkg != target_pkg)
				push(conflicts, pkg);
	}

	return {
		current_variant,
		target_variant,
		current_engine,
		target_engine,
		switching_engine,
		preserve_migration_settings: switching_engine,
		conflicts
	};
}

function preserve_core_migration_settings(config_file, previous_core, target_core, now_sec, dest_dir) {
	let dir = as_string(dest_dir || "/etc/routex");
	let st = fs.stat(dir);
	if (!st)
		fs.mkdir(dir, 493);
	let migration_uci = dir + "/core-migration.uci";
	let migration_json = dir + "/core-migration.json";
	let backup_res = action_backup.backup_config_atomic(config_file, migration_uci);
	let preserved = !!backup_res.ok;
	let meta = sprintf("%J\n", {
		previous_core: as_string(previous_core),
		target_core: as_string(target_core),
		saved_at: int(now_sec || 0),
		config_file: as_string(config_file),
		migration_file: migration_uci,
		preserved
	});
	fs.writefile(migration_json, meta);
	return preserved;
}

function invalidate_core_capability_cache(cache_file) {
	return core_registry.invalidate_cache(cache_file);
}

function get_active_core_capabilities(opts) {
	return core_registry.get_capabilities(opts);
}

function verify_switched_core(expected_variant, actual_variant, binary_version, cache_file) {
	invalidate_core_capability_cache(cache_file);
	if (as_string(actual_variant) != as_string(expected_variant))
		return { ok: false, error: "variant_mismatch", message: "Active core variant mismatch: expected " + expected_variant + ", got " + actual_variant };
	if (trim(as_string(binary_version)) == "")
		return { ok: false, error: "binary_not_working", message: "Installed core binary did not report a version" };
	let check = action_verify.verify_packages_version({ core: as_string(expected_variant) }, () => as_string(actual_variant));
	return { ok: check.ok, variant: actual_variant, version: trim(as_string(binary_version)) };
}

return {
	sing_box_variant_is_package_managed,
	package_name_for_variant,
	engine_for_variant,
	check_core_compatibility,
	plan_core_switch,
	preserve_core_migration_settings,
	invalidate_core_capability_cache,
	get_active_core_capabilities,
	verify_switched_core
};
