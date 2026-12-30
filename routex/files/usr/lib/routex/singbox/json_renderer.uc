// Deterministic JSON serialization, atomic writes, and secret-free diagnostics.
// Leaf module: no dependencies on other singbox/* generator submodules.

let fs = require("fs");
let common = require("core.common");

let as_string = common.as_string;

function parent_dir(path) {
	path = as_string(path);
	let slash = rindex(path, "/");
	return slash <= 0 ? "" : substr(path, 0, slash);
}

function ensure_dir(path) {
	path = as_string(path);
	if (path == "" || path == "/")
		return true;
	if (fs.stat(path) != null)
		return true;

	let parent = parent_dir(path);
	if (parent != "" && !ensure_dir(parent))
		return false;

	return fs.mkdir(path, 0755) || fs.stat(path) != null;
}

function ensure_parent_dir(path) {
	return ensure_dir(parent_dir(path));
}

// Recursively sort all object keys so serialized JSON is byte-for-byte deterministic.
function canonicalize(value) {
	if (type(value) == "array") {
		let arr = [];
		for (let item in value)
			push(arr, canonicalize(item));
		return arr;
	}
	if (type(value) == "object") {
		let out = {};
		let names = keys(value);
		sort(names, function(a, b) {
			return a < b ? -1 : (a > b ? 1 : 0);
		});
		for (let name in names)
			out[name] = canonicalize(value[name]);
		return out;
	}
	return value;
}

function render_deterministic(value) {
	return sprintf("%J\n", canonicalize(value));
}

function redact_diagnostics(text) {
	let s = as_string(text);
	if (s == "")
		return "";
	s = replace(s, /(vless|vmess|trojan|ss|hysteria2|tuic|wireguard):\/\/[^ \t\r\n"']+/gi, "[REDACTED_URI]");
	s = replace(s, /(uuid|password|private_key|pre_shared_key|token|secret|key)[ \t]*[=:][ \t]*[^ \t\r\n,;,"']+/gi, function(m, k) {
		return k + "=[REDACTED]";
	});
	return s;
}

function atomic_write_json_file(path, value) {
	let stamp = clock();
	let tmp_path = sprintf("%s.%d.%d.tmp", as_string(path), stamp[0], stamp[1]);

	if (!ensure_parent_dir(path))
		return false;
	if (!common.write_json_file(tmp_path, value))
		return false;
	if (!fs.rename(tmp_path, path)) {
		fs.unlink(tmp_path);
		return false;
	}
	return true;
}

return {
	parent_dir,
	ensure_dir,
	ensure_parent_dir,
	canonicalize,
	render_deterministic,
	redact_diagnostics,
	atomic_write_json_file
};
