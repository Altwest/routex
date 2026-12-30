// Package manager (opkg / apk) transaction builders and strict execution verifier.
// Depends on: components.action_verify, components.action_result.

let action_verify = require("components.action_verify");
let action_result = require("components.action_result");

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

function list_update_command(is_apk) {
	return is_apk ? "apk update </dev/null" : "opkg update </dev/null";
}

function install_name_command(is_apk, package_name) {
	package_name = as_string(package_name);
	return is_apk ?
		command_from_args([ "apk", "add", package_name ]) + " </dev/null" :
		command_from_args([ "opkg", "install", package_name ]) + " </dev/null";
}

function install_files_command(is_apk, files, opts) {
	opts = opts || {};
	let args;
	if (is_apk) {
		args = [ "apk", "add", "--allow-untrusted" ];
		if (opts.force_reinstall)
			push(args, "--force-reinstall");
	} else {
		args = [ "opkg", "install", "--force-overwrite", "--force-downgrade" ];
		if (opts.force_reinstall)
			push(args, "--force-reinstall");
	}
	for (let file in (files || []))
		push(args, file);
	return command_from_args(args) + " </dev/null";
}

function downgrade_name_commands(is_apk, package_name, package_version, already_installed) {
	package_name = as_string(package_name);
	package_version = as_string(package_version);
	if (is_apk) {
		if (package_version == "")
			return [];
		let spec = package_name + "=" + package_version;
		if (already_installed)
			return [ command_from_args([ "apk", "fix", "--reinstall", "--upgrade", spec ]) + " </dev/null" ];
		return [ command_from_args([ "apk", "add", spec ]) + " </dev/null" ];
	}
	return [
		command_from_args([ "opkg", "install", "--force-overwrite", "--force-reinstall", "--force-downgrade", package_name ]) + " </dev/null",
		command_from_args([ "opkg", "install", "--force-downgrade", package_name ]) + " </dev/null"
	];
}

function remove_command(is_apk, package_name, force_broken_world) {
	package_name = as_string(package_name);
	if (is_apk) {
		let args = [ "apk", "del" ];
		if (force_broken_world)
			push(args, "--force-broken-world");
		push(args, package_name);
		return command_from_args(args) + " </dev/null";
	}
	return command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null";
}

function isolated_apk_core_command(files, simulate) {
	// No repository candidates: the solver can use only installed dependencies
	// and the explicitly supplied, verified local core archive.
	let args = [ "apk", "--no-network", "--repositories-file", "/dev/null", "add",
		"--allow-untrusted", "--force-reinstall" ];
	if (simulate)
		push(args, "--simulate");
	for (let file in (files || []))
		push(args, file);
	return command_from_args(args) + " </dev/null";
}

function isolated_apk_plan_is_core_only(output) {
	let changed = 0, complete = 0;
	for (let raw in split(as_string(output), "\n")) {
		let line = trim(raw);
		if (line == "")
			continue;
		if (match(line, /^\(1\/1\) (Upgrading|Downgrading|Reinstalling|Installing) sing-box-extended \([^()\r\n]+\)$/))
			changed++;
		else if (match(line, /^OK: [0-9]+([.][0-9]+)? (B|KiB|MiB|GiB) in [0-9]+ packages$/))
			complete++;
		else
			return false;
	}
	return changed == 1 && complete == 1;
}

// Execute a package manager transaction with strict exit-code and actual-version verification.
// Never reports ok=true if the package manager failed (unless post_check_fn explicitly confirms
// the target state) OR if any expected package version does not match what is actually installed.
function execute_transaction(opts) {
	opts = opts || {};
	let args = opts.args || [];
	let timeout_sec = int(opts.timeout_sec || 0);
	let run_res = action_verify.run_command_with_timeout(args, timeout_sec, opts.runner);

	if (run_res.timed_out) {
		return {
			ok: false,
			exit_code: run_res.exit_code || 124,
			timed_out: true,
			error: "command_timeout",
			detail: action_result.package_install_error_detail("timeout"),
			output: run_res.output || "",
			verification: null
		};
	}

	let cmd_ok = !!run_res.ok;
	if (!cmd_ok && type(opts.post_check_fn) == "function" && opts.post_check_fn())
		cmd_ok = true;

	if (!cmd_ok) {
		let detail = action_result.package_install_error_detail(run_res.output || "");
		return {
			ok: false,
			exit_code: run_res.exit_code || 1,
			timed_out: false,
			error: opts.is_apk ? "apk_failed" : "opkg_failed",
			detail,
			output: run_res.output || "",
			verification: null
		};
	}

	if (type(opts.expected_versions) == "object" && type(opts.version_fn) == "function") {
		let verification = action_verify.verify_packages_version(opts.expected_versions, opts.version_fn);
		if (!verification.ok) {
			return {
				ok: false,
				exit_code: 1,
				timed_out: false,
				error: "version_mismatch",
				detail: action_verify.format_version_mismatch(verification),
				output: run_res.output || "",
				verification
			};
		}
		return {
			ok: true,
			exit_code: 0,
			timed_out: false,
			error: "",
			detail: "",
			output: run_res.output || "",
			verification
		};
	}

	return {
		ok: true,
		exit_code: 0,
		timed_out: false,
		error: "",
		detail: "",
		output: run_res.output || "",
		verification: null
	};
}

return {
	list_update_command,
	install_name_command,
	install_files_command,
	downgrade_name_commands,
	remove_command,
	isolated_apk_core_command,
	isolated_apk_plan_is_core_only,
	execute_transaction
};
