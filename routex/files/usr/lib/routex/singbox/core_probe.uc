// Routing core binary/package probe and fingerprint-validated capability cache.
// Leaf module: depends only on fs and core.common.
// Never stores secrets, UCI credentials, or routing configurations in cache.

let fs = require("fs");
let common = require("core.common");

let as_string = common.as_string;

const CACHE_SCHEMA_VERSION = 1;
const DEFAULT_CACHE_FILE = "/var/run/routex/core-capabilities.json";
const DEFAULT_PROBE_TIMEOUT = 5;

const SUPPORTED_ARCH_PATTERNS = [
	/^x86_64$/,
	/^i[3-6]86$/,
	/^aarch64(_[A-Za-z0-9_-]+)?$/,
	/^arm64(_[A-Za-z0-9_-]+)?$/,
	/^arm_[A-Za-z0-9_-]+$/,
	/^armv[6-8][a-z0-9_-]*$/,
	/^mips(el|64|64el)?(_[A-Za-z0-9_-]+)?$/,
	/^riscv64(_[A-Za-z0-9_-]+)?$/,
	/^powerpc(64)?(_[A-Za-z0-9_-]+)?$/
];

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function default_cache_file(opts) {
	opts = opts || {};
	if (as_string(opts.cache_file) != "")
		return as_string(opts.cache_file);
	let env_path = getenv("ROUTEX_CORE_CAP_CACHE_FILE");
	if (as_string(env_path) != "")
		return as_string(env_path);
	return DEFAULT_CACHE_FILE;
}

function variant_state_path(opts) {
	opts = opts || {};
	if (as_string(opts.variant_state_file) != "")
		return as_string(opts.variant_state_file);
	return getenv("SB_VARIANT_STATE_FILE") || "/etc/routex/sing-box-variant";
}

function version_state_path(opts) {
	opts = opts || {};
	if (as_string(opts.version_state_file) != "")
		return as_string(opts.version_state_file);
	return getenv("SB_VERSION_STATE_FILE") || "/etc/routex/sing-box-version";
}

function read_first_line(path) {
	let data = fs.readfile(as_string(path));
	if (data == null)
		return "";
	let nl = index(data, "\n");
	return trim(nl >= 0 ? substr(data, 0, nl) : as_string(data));
}

function run_capture_with_timeout(cmd, timeout_sec) {
	timeout_sec = int(timeout_sec || DEFAULT_PROBE_TIMEOUT);
	if (timeout_sec < 1)
		timeout_sec = 1;
	// POSIX/BusyBox watchdog fallback when `timeout` applet is absent
	let wrapped = "if command -v timeout >/dev/null 2>&1; then " +
		"timeout " + timeout_sec + " sh -c " + shell_quote(cmd) + "; " +
		"else " +
		"sh -c " + shell_quote(cmd) + " & _p=$!; " +
		"( sleep " + timeout_sec + "; kill -9 $_p 2>/dev/null ) >/dev/null 2>&1 & _w=$!; " +
		"wait $_p; _rc=$?; kill $_w 2>/dev/null; wait $_w 2>/dev/null; exit $_rc; " +
		"fi";
	let p = fs.popen(wrapped + " 2>&1", "r");
	if (!p)
		return { ok: false, exit_code: 127, output: "" };
	let out = p.read("all");
	let rc = p.close();
	let exit_code = rc == null ? 1 : (rc > 255 ? int(rc / 256) : int(rc));
	return { ok: exit_code == 0, exit_code, output: as_string(out) };
}

function command_path(name) {
	name = as_string(name);
	if (name == "")
		return "";
	if (substr(name, 0, 1) == "/")
		return fs.stat(name) != null ? name : "";
	let r = run_capture_with_timeout("command -v " + shell_quote(name), 3);
	if (!r.ok)
		return "";
	return trim(r.output);
}

function file_is_executable(path) {
	let st = fs.stat(as_string(path));
	if (!st || st.type != "file")
		return false;
	return (int(st.mode || 0) & 73) != 0;
}

function file_sha256(path) {
	let st = fs.stat(as_string(path));
	if (!st || st.type != "file")
		return "";
	let r = run_capture_with_timeout("sha256sum " + shell_quote(path), 5);
	if (!r.ok)
		return "";
	let fields = split(trim(r.output), /[ \t\r\n]+/);
	let hash = length(fields) > 0 ? as_string(fields[0]) : "";
	return match(hash, /^[0-9a-fA-F]{64}$/) ? lc(hash) : "";
}

function detect_host_architecture(opts) {
	opts = opts || {};
	if (as_string(opts.architecture) != "")
		return trim(as_string(opts.architecture));

	let os_release = fs.readfile("/etc/os-release");
	if (os_release != null) {
		for (let line in split(as_string(os_release), "\n")) {
			if (substr(line, 0, 13) == "OPENWRT_ARCH=") {
				let val = trim(substr(line, 13));
				val = replace(val, /^["']/, "");
				val = replace(val, /["']$/, "");
				if (val != "")
					return val;
			}
		}
	}

	let r = run_capture_with_timeout("uname -m", 3);
	return r.ok ? trim(r.output) : "";
}

function is_supported_architecture(arch) {
	arch = trim(as_string(arch));
	if (arch == "")
		return false;
	for (let pat in SUPPORTED_ARCH_PATTERNS) {
		if (match(arch, pat) != null)
			return true;
	}
	return false;
}

function detect_package_version(package_name, opts) {
	opts = opts || {};
	if (opts.package_version != null)
		return trim(as_string(opts.package_version));
	package_name = as_string(package_name);
	if (package_name == "")
		return "";
	// OpenWrt apk or opkg lookup (read-only, fast, safe on non-OpenWrt hosts)
	let r = run_capture_with_timeout(
		"if command -v apk >/dev/null 2>&1; then " +
		"apk info -e " + shell_quote(package_name) + " >/dev/null 2>&1 && apk list --installed " + shell_quote(package_name) + " 2>/dev/null | head -n 1; " +
		"elif command -v opkg >/dev/null 2>&1; then " +
		"opkg status " + shell_quote(package_name) + " 2>/dev/null | sed -n 's/^Version:[[:space:]]*//p' | head -n 1; " +
		"fi",
		4
	);
	if (!r.ok)
		return "";
	let line = trim(r.output);
	if (line == "")
		return "";
	// apk list format: "<pkg>-<ver> <arch> ..."
	let prefix = package_name + "-";
	if (substr(line, 0, length(prefix)) == prefix) {
		let rest = substr(line, length(prefix));
		let fields = split(rest, /[ \t]+/);
		return length(fields) > 0 ? as_string(fields[0]) : "";
	}
	return line;
}

function parse_version_output(output, fallback_version) {
	let raw = as_string(output);
	let lines = split(raw, "\n");
	let first_line = length(lines) > 0 ? trim(as_string(lines[0])) : "";
	let version = "";
	let engine_hint = "";
	let tags = [];

	if (index(lc(raw), "tachyon") >= 0)
		engine_hint = "tachyon-core";
	else if (index(lc(raw), "sing-box") >= 0)
		engine_hint = "sing-box";

	// Extract version token (e.g., "sing-box version 1.12.22", "tachyon-core version 0.7.7", "v0.7.7")
	let vm = match(first_line, /version[ \t]+v?([0-9]+\.[0-9]+(\.[0-9]+)?([A-Za-z0-9._+-]*)?)/);
	if (vm != null) {
		version = as_string(vm[1]);
	} else {
		let m2 = match(first_line, /(^|[ \t])v?([0-9]+\.[0-9]+(\.[0-9]+)?([A-Za-z0-9._+-]*)?)($|[ \t])/);
		if (m2 != null)
			version = as_string(m2[2]);
	}

	if (version == "" && as_string(fallback_version) != "") {
		let fm = match(trim(as_string(fallback_version)), /^v?([0-9]+\.[0-9]+(\.[0-9]+)?([A-Za-z0-9._+-]*)?)$/);
		if (fm != null)
			version = as_string(fm[1]);
	}

	// Extract Tags: line (sing-box build tags like with_quic,with_utls,with_tailscale,with_gvisor,...)
	for (let line in lines) {
		let l = trim(as_string(line));
		if (substr(lc(l), 0, 5) == "tags:") {
			let body = trim(substr(l, 5));
			for (let tok in split(replace(body, /[, \t\r\n]+/g, " "), " ")) {
				tok = trim(tok);
				if (tok != "")
					push(tags, tok);
			}
		}
	}

	return {
		first_line,
		version,
		engine_hint,
		tags
	};
}

function resolve_target_binary(opts) {
	opts = opts || {};
	let variant_marker = opts.variant != null
		? trim(as_string(opts.variant))
		: read_first_line(variant_state_path(opts));

	if (as_string(opts.binary_path) != "") {
		let bp = as_string(opts.binary_path);
		let is_tc = variant_marker == "tachyon-core" ||
			as_string(opts.core_name) == "tachyon-core" ||
			index(bp, "tachyon-core") >= 0;
		return {
			binary_path: bp,
			variant_marker,
			expected_engine: is_tc ? "tachyon-core" : "sing-box"
		};
	}

	let tc_path = command_path("tachyon-core");
	let sb_path = command_path("sing-box");

	if (variant_marker == "tachyon-core" || as_string(opts.core_name) == "tachyon-core") {
		return {
			binary_path: tc_path != "" ? tc_path : "/usr/bin/tachyon-core",
			variant_marker: variant_marker != "" ? variant_marker : "tachyon-core",
			expected_engine: "tachyon-core"
		};
	}

	if (variant_marker != "" && variant_marker != "not-installed") {
		return {
			binary_path: sb_path != "" ? sb_path : "/usr/bin/sing-box",
			variant_marker,
			expected_engine: "sing-box"
		};
	}

	if (tc_path != "" && sb_path == "") {
		return {
			binary_path: tc_path,
			variant_marker: "tachyon-core",
			expected_engine: "tachyon-core"
		};
	}

	if (sb_path != "") {
		return {
			binary_path: sb_path,
			variant_marker: "stable",
			expected_engine: "sing-box"
		};
	}

	return {
		binary_path: "",
		variant_marker: "not-installed",
		expected_engine: "none"
	};
}

function build_fingerprint(binary_path, variant_marker, package_version) {
	let st = binary_path != "" ? fs.stat(binary_path) : null;
	if (!st || st.type != "file") {
		return {
			binary_path: as_string(binary_path),
			exists: false,
			size: 0,
			mtime: 0,
			sha256: "",
			variant_marker: as_string(variant_marker),
			package_version: as_string(package_version)
		};
	}
	return {
		binary_path: as_string(binary_path),
		exists: true,
		size: int(st.size || 0),
		mtime: int(st.mtime || 0),
		sha256: file_sha256(binary_path),
		variant_marker: as_string(variant_marker),
		package_version: as_string(package_version)
	};
}

function fingerprints_equal(a, b) {
	if (type(a) != "object" || type(b) != "object")
		return false;
	return as_string(a.binary_path) == as_string(b.binary_path) &&
		!!a.exists == !!b.exists &&
		int(a.size || 0) == int(b.size || 0) &&
		int(a.mtime || 0) == int(b.mtime || 0) &&
		as_string(a.sha256) == as_string(b.sha256) &&
		as_string(a.variant_marker) == as_string(b.variant_marker) &&
		as_string(a.package_version) == as_string(b.package_version);
}

function ensure_parent_dir(path) {
	let slash = rindex(as_string(path), "/");
	if (slash <= 0)
		return true;
	let dir = substr(path, 0, slash);
	if (fs.stat(dir) != null)
		return true;
	return system("mkdir -p " + shell_quote(dir) + " >/dev/null 2>&1") == 0;
}

function read_cache(cache_file) {
	let data = fs.readfile(as_string(cache_file));
	if (data == null)
		return null;
	try {
		let parsed = json(data);
		if (type(parsed) != "object" || int(parsed.schema_version || 0) != CACHE_SCHEMA_VERSION)
			return null;
		return parsed;
	} catch (e) {
		return null;
	}
}

function write_cache(cache_file, fingerprint, probe_result) {
	if (as_string(cache_file) == "")
		return false;
	ensure_parent_dir(cache_file);
	// Whitelist strictly non-sensitive metadata fields only (no secrets, no configs)
	let payload = {
		schema_version: CACHE_SCHEMA_VERSION,
		probed_at: time(),
		fingerprint,
		probe: {
			ok: !!probe_result.ok,
			error: probe_result.error,
			error_message: as_string(probe_result.error_message),
			engine: as_string(probe_result.engine),
			variant: as_string(probe_result.variant),
			package_name: as_string(probe_result.package_name),
			binary_path: as_string(probe_result.binary_path),
			version: as_string(probe_result.version),
			package_version: as_string(probe_result.package_version),
			architecture: as_string(probe_result.architecture),
			tags: probe_result.tags || []
		}
	};
	let tmp = cache_file + ".tmp." + time();
	if (fs.writefile(tmp, sprintf("%J\n", payload)) == null)
		return false;
	if (!fs.rename(tmp, cache_file)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function invalidate_cache(cache_file) {
	let target = as_string(cache_file) != "" ? as_string(cache_file) : default_cache_file({});
	try {
		fs.unlink(target);
	} catch (e) {
	}
	return true;
}

function package_name_for(engine, variant, version) {
	if (engine == "tachyon-core" || variant == "tachyon-core")
		return "tachyon-core";
	if (variant == "tiny")
		return "sing-box-tiny";
	if (variant == "extended" || variant == "extended-compressed" || index(lc(as_string(version)), "extended") >= 0)
		return "sing-box-extended";
	if (engine == "sing-box")
		return "sing-box";
	return "";
}

function probe_core(opts) {
	opts = opts || {};
	let cache_file = default_cache_file(opts);
	let use_cache = !opts.bypass_cache && opts.version_output == null && !opts.candidate_probe;

	let target = resolve_target_binary(opts);
	let binary_path = target.binary_path;
	let variant_marker = target.variant_marker;
	let expected_engine = target.expected_engine;
	let arch = detect_host_architecture(opts);

	// 1. Validate architecture first if explicitly unsupported
	if (!is_supported_architecture(arch)) {
		return {
			ok: false,
			cache_hit: false,
			error: "unsupported_arch",
			error_message: "Unsupported architecture: " + (arch || "unknown"),
			engine: expected_engine,
			variant: variant_marker,
			package_name: package_name_for(expected_engine, variant_marker, ""),
			binary_path,
			version: "",
			package_version: "",
			architecture: arch,
			tags: []
		};
	}

	// 2. If host expected_architecture is provided and mismatches candidate architecture
	if (as_string(opts.expected_architecture) != "" && as_string(opts.expected_architecture) != arch) {
		return {
			ok: false,
			cache_hit: false,
			error: "unsupported_arch",
			error_message: "Architecture mismatch: " + arch + " != " + as_string(opts.expected_architecture),
			engine: expected_engine,
			variant: variant_marker,
			package_name: package_name_for(expected_engine, variant_marker, ""),
			binary_path,
			version: "",
			package_version: "",
			architecture: arch,
			tags: []
		};
	}

	// 3. Synthetic version_output probe (used for unit/candidate checks without touching live binary)
	if (opts.version_output != null) {
		let parsed = parse_version_output(opts.version_output, opts.fallback_version || "");
		let engine = parsed.engine_hint != "" ? parsed.engine_hint : expected_engine;
		let variant = variant_marker != "" && variant_marker != "not-installed"
			? variant_marker
			: (engine == "tachyon-core" ? "tachyon-core" : (index(lc(parsed.version), "extended") >= 0 ? "extended" : "stable"));
		if (parsed.version == "") {
			return {
				ok: false,
				cache_hit: false,
				error: "unknown_version",
				error_message: "Could not parse routing core version from output",
				engine,
				variant,
				package_name: package_name_for(engine, variant, ""),
				binary_path,
				version: "",
				package_version: as_string(opts.package_version || ""),
				architecture: arch,
				tags: parsed.tags
			};
		}
		return {
			ok: true,
			cache_hit: false,
			error: null,
			error_message: "",
			engine,
			variant,
			package_name: package_name_for(engine, variant, parsed.version),
			binary_path: binary_path != "" ? binary_path : ("/usr/bin/" + engine),
			version: parsed.version,
			package_version: as_string(opts.package_version || ""),
			architecture: arch,
			tags: parsed.tags
		};
	}

	// 4. Missing core check
	if (binary_path == "" || fs.stat(binary_path) == null) {
		if (use_cache)
			invalidate_cache(cache_file);
		return {
			ok: false,
			cache_hit: false,
			error: "missing_core",
			error_message: "Routing core binary not found" + (binary_path != "" ? (": " + binary_path) : ""),
			engine: "none",
			variant: "not-installed",
			package_name: "",
			binary_path: "",
			version: "",
			package_version: "",
			architecture: arch,
			tags: []
		};
	}

	let prelim_pkg = package_name_for(expected_engine, variant_marker, "");
	let pkg_ver = detect_package_version(prelim_pkg, opts);
	let fp = build_fingerprint(binary_path, variant_marker, pkg_ver);

	// 5. Cache check with automatic invalidation on fingerprint mismatch
	if (use_cache) {
		let cached = read_cache(cache_file);
		if (cached != null && fingerprints_equal(cached.fingerprint, fp) && type(cached.probe) == "object" &&
			as_string(cached.probe.architecture) == arch) {
			return {
				...cached.probe,
				cache_hit: true
			};
		}
	}

	// 6. Corrupt / non-executable / empty binary check
	if (!file_is_executable(binary_path) || fp.size <= 0) {
		let res = {
			ok: false,
			cache_hit: false,
			error: "corrupt_binary",
			error_message: "Routing core binary is empty or not executable: " + binary_path,
			engine: expected_engine,
			variant: variant_marker,
			package_name: prelim_pkg,
			binary_path,
			version: "",
			package_version: pkg_ver,
			architecture: arch,
			tags: []
		};
		if (use_cache)
			write_cache(cache_file, fp, res);
		return res;
	}

	// 7. Execute `<binary> version`
	let run = run_capture_with_timeout(shell_quote(binary_path) + " version", opts.timeout_sec || DEFAULT_PROBE_TIMEOUT);
	if (!run.ok) {
		let res = {
			ok: false,
			cache_hit: false,
			error: "corrupt_binary",
			error_message: "Routing core binary failed to execute (exit " + run.exit_code + "): " + binary_path,
			engine: expected_engine,
			variant: variant_marker,
			package_name: prelim_pkg,
			binary_path,
			version: "",
			package_version: pkg_ver,
			architecture: arch,
			tags: []
		};
		if (use_cache)
			write_cache(cache_file, fp, res);
		return res;
	}

	let fallback_ver = variant_marker == "extended-compressed" ? read_first_line(version_state_path(opts)) : "";
	let parsed = parse_version_output(run.output, fallback_ver);
	let engine = parsed.engine_hint != "" ? parsed.engine_hint : expected_engine;
	let variant = variant_marker != "" && variant_marker != "not-installed"
		? variant_marker
		: (engine == "tachyon-core" ? "tachyon-core" : (index(lc(parsed.version), "extended") >= 0 ? "extended" : "stable"));
	let pkg_name = package_name_for(engine, variant, parsed.version);

	if (parsed.version == "") {
		let res = {
			ok: false,
			cache_hit: false,
			error: "unknown_version",
			error_message: "Routing core binary returned unrecognized version output",
			engine,
			variant,
			package_name: pkg_name,
			binary_path,
			version: "",
			package_version: pkg_ver,
			architecture: arch,
			tags: parsed.tags
		};
		if (use_cache)
			write_cache(cache_file, fp, res);
		return res;
	}

	let res = {
		ok: true,
		cache_hit: false,
		error: null,
		error_message: "",
		engine,
		variant,
		package_name: pkg_name,
		binary_path,
		version: parsed.version,
		package_version: pkg_ver,
		architecture: arch,
		tags: parsed.tags
	};
	if (use_cache)
		write_cache(cache_file, fp, res);
	return res;
}

return {
	CACHE_SCHEMA_VERSION,
	DEFAULT_CACHE_FILE,
	default_cache_file,
	detect_host_architecture,
	is_supported_architecture,
	parse_version_output,
	build_fingerprint,
	fingerprints_equal,
	probe_core,
	invalidate_cache
};
