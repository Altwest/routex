// Actual package version verification, service failure classification, and bounded timeout runner.
// Leaf module: no dependencies on other components/* modules.

let fs = require("fs");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];
	for (let arg in (args || []))
		push(parts, shell_quote(arg));
	return join(" ", parts);
}

function is_routex_service_noise_line(line) {
	let s = trim(as_string(line));
	if (s == "")
		return true;
	if (match(s, /ubus.*Not found/i) ||
		match(s, /Command failed:[ \t]*Not found/i) ||
		match(s, /udhcpc:[ \t]*(no lease|sending discover|started|broadcasting)/i))
		return true;
	return false;
}

function classify_routex_service_failure(output, default_class) {
	let cls = default_class || "service_start";
	let config_cause = "";
	let generic_cause = "";
	let saw_noise = false;
	for (let raw_line in split(as_string(output), "\n")) {
		let line = trim(replace(as_string(raw_line), /[\r\t]+/g, " "));
		if (line == "")
			continue;
		if (is_routex_service_noise_line(line)) {
			saw_noise = true;
			continue;
		}
		if (config_cause == "" && match(line, /(validation|invalid|config|configuration|subscription|own section|own rule|circular|detour|uci|parse error|syntax error|section |cannot download|self-referen|oversecure|duplicate|missing required|schema)/i)) {
			config_cause = substr(line, 0, 240);
			break;
		}
		if (generic_cause == "" && match(line, /(error|failed|fatal|denied|cannot|unable|not running|not applied|missing|refus)/i))
			generic_cause = substr(line, 0, 240);
	}
	if (config_cause != "")
		return { failure_class: "config_validation", root_cause: config_cause };
	if (generic_cause != "")
		return { failure_class: cls, root_cause: generic_cause };
	if (saw_noise)
		return {
			failure_class: cls,
			root_cause: "Service did not become healthy (unclassified runtime failure; background ubus/udhcpc notices excluded)"
		};
	if (cls == "health_check")
		return { failure_class: "health_check", root_cause: "RouteX service failed post-rollback health check" };
	return { failure_class: "service_start", root_cause: "RouteX service failed to start after rollback" };
}

// Verify that every expected package is actually installed at the expected version.
// expected_map: { "routex": "3.2.24", "luci-app-routex": "3.2.24", ... }
// version_fn: function(pkg_name) -> installed version string ("" if not installed)
function verify_packages_version(expected_map, version_fn) {
	let verified = {};
	let mismatched = [];
	if (type(expected_map) != "object" || type(version_fn) != "function")
		return { ok: false, verified, mismatched: [ { pkg: "*", expected: "", actual: "", reason: "invalid_arguments" } ] };

	let checked = 0;
	for (let pkg, expected in expected_map) {
		let exp = trim(as_string(expected));
		if (exp == "")
			continue;
		checked++;
		let actual = trim(as_string(version_fn(pkg)));
		verified[pkg] = actual;
		if (actual != exp) {
			push(mismatched, {
				pkg: as_string(pkg),
				expected: exp,
				actual: actual,
				reason: actual == "" ? "not_installed" : "version_mismatch"
			});
		}
	}

	return {
		ok: checked > 0 && length(mismatched) == 0,
		checked,
		verified,
		mismatched
	};
}

function format_version_mismatch(verification) {
	if (!verification || length(verification.mismatched || []) == 0)
		return "";
	let parts = [];
	for (let item in verification.mismatched) {
		let actual = item.actual != "" ? item.actual : "not-installed";
		push(parts, item.pkg + " (expected " + item.expected + ", actual " + actual + ")");
	}
	return "Installed package version mismatch: " + join(", ", parts);
}

function verify_package_absent(package_name, is_installed_fn, provider_installed_fn) {
	let pkg_present = type(is_installed_fn) == "function" ? !!is_installed_fn(package_name) : false;
	let provider_present = type(provider_installed_fn) == "function" ? !!provider_installed_fn() : false;
	return {
		ok: !pkg_present && !provider_present,
		pkg_present,
		provider_present
	};
}

// Run an external command with a hard timeout in seconds.
// Works both when coreutils/busybox `timeout` is installed and on minimal OpenWrt
// BusyBox ash builds without the `timeout` applet (POSIX shell watchdog fallback).
// Returns { ok, exit_code, timed_out, output }.
function run_command_with_timeout(args, timeout_sec, runner) {
	let sec = int(timeout_sec || 0);
	if (type(runner) == "function")
		return runner(args, sec);

	let cmd = command_from_args(args);
	if (sec > 0) {
		let has_timeout = system("command -v timeout >/dev/null 2>&1") == 0;
		if (has_timeout) {
			cmd = "timeout " + sec + " " + cmd;
		} else {
			cmd = "( " + cmd + " & pid=$!; " +
				"( sleep " + sec + "; kill -TERM $pid 2>/dev/null; sleep 1; kill -KILL $pid 2>/dev/null ) >/dev/null 2>&1 & wd=$!; " +
				"wait $pid; rc=$?; kill $wd 2>/dev/null; wait $wd 2>/dev/null; " +
				"if [ \"$rc\" -eq 143 ] || [ \"$rc\" -eq 137 ]; then exit 124; fi; exit $rc )";
		}
	}
	let pipe = fs.popen(cmd + " 2>&1", "r");
	if (!pipe)
		return { ok: false, exit_code: 1, timed_out: false, output: "" };
	let data = pipe.read("all");
	let status = pipe.close();
	let code = int(status);
	if (code > 255)
		code = int(code / 256);
	let timed_out = (code == 124 || code == 137 || code == 143);
	return {
		ok: code == 0,
		exit_code: code,
		timed_out,
		output: data == null ? "" : as_string(data)
	};
}

return {
	is_routex_service_noise_line,
	classify_routex_service_failure,
	verify_packages_version,
	format_version_mismatch,
	verify_package_absent,
	run_command_with_timeout
};
