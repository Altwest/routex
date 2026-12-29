#!/usr/bin/env ucode
// RouteX Smart DPI Lab — uTLS Profile Capability & Safe Fallback Manager

let fs = require("fs");
let common = require("dpi_lab.common");

const SCHEMA_VERSION = 1;
const DEFAULT_UTLS_BIN = "/usr/bin/utlscurl";
const DEFAULT_PROFILE = "chrome";

// Fixed allowlist of supported uTLS profiles (arbitrary values are strictly rejected)
const PROFILE_HELLO_MAP = {
	chrome: "chrome",
	android: "chrome",
	ios: "ios",
	safari: "safari",
	firefox: "firefox",
	edge: "edge"
};

const SUPPORTED_PROFILES = [ "chrome", "android", "ios", "safari", "firefox", "edge" ];

function get_binary_path(opts) {
	let o = type(opts) == "object" ? opts : {};
	let raw = o.binary_path || getenv("ROUTEX_DPI_LAB_UTLS_BIN") || DEFAULT_UTLS_BIN;
	let p = common.trim_str(raw);
	if (!match(p, /^\/[A-Za-z0-9._\/-]+$/) || index(p, "..") >= 0)
		return null;
	return p;
}

function validate_profile(profile) {
	if (profile == null || profile == "") {
		return {
			ok: true,
			profile: DEFAULT_PROFILE,
			hello: PROFILE_HELLO_MAP[DEFAULT_PROFILE]
		};
	}
	if (type(profile) != "string") {
		return {
			ok: false,
			error: "invalid_utls_profile",
			message: "uTLS profile must be a string"
		};
	}
	// Strictly reject whitespace, shell metacharacters, or unknown names
	if (!match(profile, /^[a-z]+$/) || PROFILE_HELLO_MAP[profile] == null) {
		return {
			ok: false,
			error: "invalid_utls_profile",
			message: "Unsupported uTLS profile: " + common.as_string(profile)
		};
	}
	return {
		ok: true,
		profile,
		hello: PROFILE_HELLO_MAP[profile]
	};
}

function check_binary_runnable(bin_path) {
	if (!bin_path) return { ok: false, reason: "Invalid utlscurl binary path" };
	let st = fs.stat(bin_path);
	if (!st || st.type != "file")
		return { ok: false, reason: "utlscurl binary not found at " + bin_path };
	let r = common.capture_cmd(common.shell_quote(bin_path) + " --version");
	if (r.code != 0)
		return { ok: false, reason: "utlscurl binary is not runnable (exit " + r.code + ")" };
	return { ok: true, version: common.trim_str(r.out) };
}

function get_capability(opts) {
	let bin_path = get_binary_path(opts);
	let chk = check_binary_runnable(bin_path);
	if (chk.ok) {
		return {
			schema_version: SCHEMA_VERSION,
			available: true,
			status: "available",
			binary: bin_path,
			profiles: SUPPORTED_PROFILES,
			fallback: "curl"
		};
	}
	return {
		schema_version: SCHEMA_VERSION,
		available: false,
		status: "unsupported",
		binary: bin_path || DEFAULT_UTLS_BIN,
		profiles: [],
		fallback: "curl",
		reason: chk.reason
	};
}

// Resolve HTTP client engine for a requested uTLS profile with transparent fallback to curl.
// Unknown or malformed profiles are always rejected (even if utlscurl is absent).
function resolve_client(profile, opts) {
	let v = validate_profile(profile);
	if (!v.ok)
		return v;

	let cap = get_capability(opts);
	if (cap.available) {
		return {
			ok: true,
			engine: "utls",
			binary: cap.binary,
			profile: v.profile,
			hello: v.hello,
			fallback_used: false,
			fallback_reason: null
		};
	}

	return {
		ok: true,
		engine: "curl",
		binary: "curl",
		profile: v.profile,
		hello: v.hello,
		fallback_used: true,
		fallback_reason: cap.reason || "utlscurl is unavailable"
	};
}

return {
	SCHEMA_VERSION,
	DEFAULT_UTLS_BIN,
	DEFAULT_PROFILE,
	SUPPORTED_PROFILES,
	PROFILE_HELLO_MAP,
	get_binary_path,
	validate_profile,
	get_capability,
	resolve_client
};
