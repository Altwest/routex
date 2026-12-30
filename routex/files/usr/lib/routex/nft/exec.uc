// Low-level command execution helpers for RouteX nftables modules.
// Leaf module: no dependencies on other nft/* modules.
let fs = require("fs");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function normalize_status(status) {
	status = int(status);
	return status > 255 ? int(status / 256) : status;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];
	for (let arg in args)
		push(parts, shell_quote(arg));
	return join(" ", parts);
}

function run_args_status(args) {
	return normalize_status(system(command_from_args(args)));
}

function run_args(args) {
	return run_args_status(args) == 0;
}

function run_args_quiet_status(args) {
	return normalize_status(system(command_from_args(args) + " >/dev/null 2>&1"));
}

function run_args_quiet(args) {
	return run_args_quiet_status(args) == 0;
}

function command_output_from_args(args) {
	let pipe = fs.popen(command_from_args(args), "r");
	if (!pipe)
		return "";
	let data = pipe.read("all");
	let status = pipe.close();
	if (status != 0 || data == null)
		return "";
	return as_string(data);
}

function command_output_quiet_from_args(args) {
	let pipe = fs.popen(command_from_args(args) + " 2>/dev/null", "r");
	if (!pipe)
		return "";
	let data = pipe.read("all");
	let status = pipe.close();
	if (status != 0 || data == null)
		return "";
	return as_string(data);
}

return {
	normalize_status,
	shell_quote,
	command_from_args,
	run_args_status,
	run_args,
	run_args_quiet_status,
	run_args_quiet,
	command_output_from_args,
	command_output_quiet_from_args
};
