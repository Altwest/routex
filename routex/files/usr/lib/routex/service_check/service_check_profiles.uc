// RouteX Service Check — Custom Profiles & Validation Module
// Built-in profiles: /usr/share/routex/service-check-profiles.json
// User override:     /etc/routex/service-check-profiles.json (survives upgrades)

let fs = require("fs");

const BUILTIN_PATH = "/usr/share/routex/service-check-profiles.json";
const USER_PATH = "/etc/routex/service-check-profiles.json";
const VALID_KINDS = [ "http", "tcp", "udp", "udp_dns", "quic" ];
const VALID_ROUTES = [ "any", "proxy", "direct" ];

function is_valid_host(h) {
	if (type(h) != "string" || length(h) == 0 || length(h) > 253)
		return false;
	return match(h, /^[A-Za-z0-9.:-]+$/) != null;
}

function validate_profiles(data) {
	let errors = [];
	if (type(data) != "object")
		return { valid: false, errors: [ "Root must be a JSON object" ] };
	if (type(data.profiles) != "array" || length(data.profiles) == 0)
		return { valid: false, errors: [ "'profiles' must be a non-empty array" ] };
	if (length(data.profiles) > 100)
		return { valid: false, errors: [ "Too many profiles (max 100)" ] };

	let seen_ids = {};
	for (let i = 0; i < length(data.profiles); i++) {
		let p = data.profiles[i];
		let pfx = "profiles[" + i + "]";
		if (type(p) != "object") {
			push(errors, pfx + " must be an object");
			continue;
		}
		if (type(p.id) != "string" || !match(p.id, /^[a-zA-Z0-9_-]{1,40}$/))
			push(errors, pfx + ".id must be 1-40 alphanumeric/underscore/dash characters");
		else if (seen_ids[p.id])
			push(errors, pfx + ".id duplicate: " + p.id);
		else
			seen_ids[p.id] = true;

		if (type(p.name) != "string" || length(p.name) == 0 || length(p.name) > 64)
			push(errors, pfx + ".name must be a non-empty string (max 64)");

		if (p.expected_route != null && index(VALID_ROUTES, p.expected_route) < 0)
			push(errors, pfx + ".expected_route must be one of: any, proxy, direct");

		if (type(p.targets) != "array" || length(p.targets) == 0 || length(p.targets) > 30) {
			push(errors, pfx + ".targets must be an array of 1-30 targets");
			continue;
		}
		for (let j = 0; j < length(p.targets); j++) {
			let t = p.targets[j];
			let tpfx = pfx + ".targets[" + j + "]";
			if (type(t) != "object") {
				push(errors, tpfx + " must be an object");
				continue;
			}
			if (t.kind != null && index(VALID_KINDS, t.kind) < 0)
				push(errors, tpfx + ".kind invalid");
			if (!is_valid_host(t.host))
				push(errors, tpfx + ".host invalid");
			if (t.port != null) {
				let port = int(t.port);
				if (port < 1 || port > 65535)
					push(errors, tpfx + ".port must be 1-65535");
			}
		}
	}
	return { valid: length(errors) == 0, errors: errors };
}

function load_profiles() {
	let path = fs.stat(USER_PATH) != null ? USER_PATH : BUILTIN_PATH;
	let raw = fs.readfile(path);
	if (!raw) return { version: 1, profiles: [], custom: false };
	try {
		let parsed = json(raw);
		parsed.custom = (path == USER_PATH);
		return parsed;
	} catch (e) {
		return { version: 1, profiles: [], custom: false };
	}
}

function save_profiles(data) {
	let check = validate_profiles(data);
	if (!check.valid)
		return { ok: false, errors: check.errors };
	fs.mkdir("/etc/routex");
	let clean = { version: 1, profiles: data.profiles };
	let tmp = USER_PATH + ".tmp";
	fs.writefile(tmp, sprintf("%.2J\n", clean));
	fs.rename(tmp, USER_PATH);
	return { ok: true, count: length(data.profiles) };
}

function reset_profiles() {
	fs.unlink(USER_PATH);
	return { ok: true, data: load_profiles() };
}

return {
	BUILTIN_PATH: BUILTIN_PATH,
	USER_PATH: USER_PATH,
	validate_profiles: validate_profiles,
	load_profiles: load_profiles,
	save_profiles: save_profiles,
	reset_profiles: reset_profiles
};
