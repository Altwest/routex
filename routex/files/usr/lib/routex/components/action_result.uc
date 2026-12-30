// Unified CLI/LuCI result formatting and error classification for component actions.
// Leaf module: no dependencies on other components/* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

function write_json(value) {
	print(sprintf("%J\n", value));
}

function normalize_component_name(component) {
	component = as_string(component);
	if (component == "sing-box" || component == "singbox")
		return "sing_box";
	if (component == "routex")
		return "routex";
	return component;
}

function status_from_compare(compare_result) {
	if (compare_result == -1)
		return "outdated";
	if (compare_result == 0)
		return "latest";
	if (compare_result == 1)
		return "dev";
	return "";
}

// Return fixed, bounded diagnostics only; command output can contain credentials.
function package_install_error_detail(output) {
	output = as_string(output);
	if (match(output, /[Nn]o space left on device|ENOSPC|[Nn]ot enough space|[Ii]nsufficient space/) != null)
		return "No space left on device (ENOSPC). Free space on the installation filesystem and retry";
	if (match(output, /unable to select packages|unresolved dependencies|unsatisfiable|breaks: world|[Cc]annot satisfy|[Cc]onflicts with|[Cc]onflicting dependencies/) != null)
		return "Package dependencies or the package manager world state could not be resolved; check the package manager log";
	if (match(output, /timed out|timeout|ETIMEDOUT/i) != null)
		return "External package command timed out before completing";
	return "";
}

function package_failure_message(message, detail) {
	let d = as_string(detail);
	return d == "" ? as_string(message) : as_string(message) + ": " + d;
}

function build_response(opts) {
	opts = opts || {};
	let extra = type(opts.extra) == "object" ? opts.extra : {};
	return {
		...extra,
		success: !!opts.success,
		kind: as_string(opts.kind || "component"),
		component: as_string(opts.component),
		action: as_string(opts.action),
		message: as_string(opts.message),
		current_version: as_string(opts.current_version),
		latest_version: as_string(opts.latest_version),
		changed: int(opts.changed || 0),
		status: as_string(opts.status),
		release_url: as_string(opts.release_url)
	};
}

function rollback_failure_summary(prev_version, res, fallback_prefix, state_dir) {
	let dir = as_string(state_dir || "/tmp/routex-update-state");
	if (res && res.packages_restored && (!res.service_started || !res.health_check)) {
		return sprintf(
			"RouteX %s packages are restored (packages_restored=1, config_restored=%d, service_started=%d, health_check=%d), but service failed to start (%s): %s. No factory reset required; fix /etc/config/routex and run %s or retry in LuCI. Diagnostics: %s",
			as_string(prev_version),
			res.config_restored ? 1 : 0,
			res.service_started ? 1 : 0,
			res.health_check ? 1 : 0,
			as_string(res.phase),
			as_string(res.root_cause || "unknown error"),
			as_string(res.recovery_cmd || "sh install.sh --recover-rollback"),
			as_string(res.diag_file || (dir + "/rollback-diagnostics.log"))
		);
	}
	return as_string(fallback_prefix) + "; rollback materials preserved in " + dir;
}

return {
	write_json,
	normalize_component_name,
	status_from_compare,
	package_install_error_detail,
	package_failure_message,
	build_response,
	rollback_failure_summary
};
