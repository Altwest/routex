#!/usr/bin/env ucode
// RouteX Smart DPI Lab — IPv6 Capability Detection & Address Family Helpers

let fs = require("fs");
let common = require("dpi_lab.common");

const SCHEMA_VERSION = 1;
const PROC_IF_INET6 = "/proc/net/if_inet6";
const PROC_IPV6_ROUTE = "/proc/net/ipv6_route";

function is_ipv4(ip) {
	let s = common.trim_str(ip);
	let m = match(s, /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
	if (!m) return false;
	for (let i = 1; i <= 4; i++) {
		let v = int(m[i]);
		if (v < 0 || v > 255) return false;
	}
	return true;
}

function is_ipv6(ip) {
	let s = common.trim_str(ip);
	if (length(s) < 2 || length(s) > 45) return false;
	if (index(s, ":") < 0) return false;
	if (!match(s, /^[0-9A-Fa-f:.]+$/)) return false;
	// At most one "::" compression
	let parts = split(s, "::");
	if (length(parts) > 2) return false;
	return true;
}

function format_hex_ipv6(hex32) {
	let h = lc(common.trim_str(hex32));
	if (!match(h, /^[0-9a-f]{32}$/)) return null;
	let groups = [];
	for (let i = 0; i < 32; i += 4)
		push(groups, substr(h, i, 4));
	return join(":", groups);
}

function hex32_is_loopback(hex32) {
	return lc(hex32) == "00000000000000000000000000000001";
}

function hex32_is_unspecified(hex32) {
	return lc(hex32) == "00000000000000000000000000000000";
}

function hex32_is_ula(hex32) {
	return match(lc(hex32), /^f[cd]/) != null;
}

function hex32_is_link_local(hex32) {
	return match(lc(hex32), /^fe[89ab]/) != null;
}

function hex32_is_multicast(hex32) {
	return match(lc(hex32), /^ff/) != null;
}

function hex32_is_global_unicast(hex32) {
	// IANA Global Unicast 2000::/3 (first hex digit 2 or 3)
	return match(lc(hex32), /^[23]/) != null;
}

function is_ula_ipv6(ip) {
	let s = lc(common.trim_str(ip));
	return is_ipv6(s) && match(s, /^f[cd][0-9a-f]{2}:/) != null;
}

function is_link_local_ipv6(ip) {
	let s = lc(common.trim_str(ip));
	return is_ipv6(s) && match(s, /^fe[89ab][0-9a-f]:/) != null;
}

function is_loopback_ipv6(ip) {
	let s = lc(common.trim_str(ip));
	return s == "::1" || s == "0:0:0:0:0:0:0:1" || s == "0000:0000:0000:0000:0000:0000:0000:0001";
}

function is_global_unicast_ipv6(ip) {
	let s = lc(common.trim_str(ip));
	if (!is_ipv6(s)) return false;
	if (is_loopback_ipv6(s) || is_ula_ipv6(s) || is_link_local_ipv6(s))
		return false;
	return match(s, /^[23][0-9a-f]{0,3}:/) != null;
}

function is_fakeip_v4(ip) {
	return match(common.trim_str(ip), /^198\.1[89]\./) != null;
}

function is_fakeip_v6(ip) {
	return match(lc(common.trim_str(ip)), /^2001:0?0?0?2:/) != null;
}

function split_ips_by_family(ips) {
	let v4 = [];
	let v6 = [];
	let seen4 = {};
	let seen6 = {};
	for (let raw in (ips || [])) {
		let s = common.trim_str(raw);
		if (s == "") continue;
		if (is_ipv4(s)) {
			if (!seen4[s]) {
				seen4[s] = true;
				push(v4, s);
			}
		} else if (is_ipv6(s)) {
			if (!seen6[s]) {
				seen6[s] = true;
				push(v6, s);
			}
		}
	}
	return { ipv4: v4, ipv6: v6 };
}

function parse_ip6_default_route_output(raw) {
	if (!raw) return false;
	for (let line in split(common.as_string(raw), /\r?\n/)) {
		let l = common.trim_str(line);
		if (l == "") continue;
		if (!match(l, /^default(\s|$)/)) continue;
		if (match(l, /\b(unreachable|prohibit|blackhole|throw)\b/)) continue;
		if (match(l, /\bdev\s+lo(\s|$)/)) continue;
		return true;
	}
	return false;
}

function parse_proc_ipv6_route(raw) {
	if (!raw) return false;
	for (let line in split(common.as_string(raw), /\r?\n/)) {
		let parts = split(common.trim_str(line), /\s+/);
		if (length(parts) < 10) continue;
		let dest = lc(parts[0]);
		let prefix = lc(parts[1]);
		let flags_hex = lc(parts[8]);
		let dev = parts[9];
		if (dest != "00000000000000000000000000000000" || prefix != "00")
			continue;
		if (dev == "lo")
			continue;
		// RTF_UP = 0x1, RTF_REJECT = 0x00200000
		let flags = int("0x" + flags_hex);
		if ((flags & 1) == 0) continue;
		if ((flags & 0x200000) != 0) continue;
		return true;
	}
	return false;
}

function check_default_route(opts) {
	let o = type(opts) == "object" ? opts : {};
	if (o.default_route_output != null)
		return parse_ip6_default_route_output(o.default_route_output);

	let env_route = getenv("ROUTEX_DPI_LAB_IPV6_DEFAULT_ROUTE");
	if (env_route != null)
		return parse_ip6_default_route_output(env_route);

	if (common.cmd_exists("ip")) {
		let r = common.capture_cmd("ip -6 route show default");
		if (r.code == 0)
			return parse_ip6_default_route_output(r.out);
	}

	let route_path = o.proc_ipv6_route || getenv("ROUTEX_DPI_LAB_PROC_IPV6_ROUTE") || PROC_IPV6_ROUTE;
	let raw = fs.readfile(route_path);
	if (raw != null)
		return parse_proc_ipv6_route(raw);

	return false;
}

// Detect global IPv6 capability.
// Returns:
//   status: "supported" | "not_configured" | "unsupported" | "error"
function detect_capability(opts) {
	let o = type(opts) == "object" ? opts : {};
	try {
		let if_inet6_raw = null;
		let if_inet6_exists = false;

		if (o.if_inet6_content != null) {
			if_inet6_raw = common.as_string(o.if_inet6_content);
			if_inet6_exists = true;
		} else {
			let env_path = getenv("ROUTEX_DPI_LAB_PROC_IF_INET6");
			let path = o.proc_if_inet6 || env_path || PROC_IF_INET6;
			if (fs.stat(path) != null) {
				if_inet6_exists = true;
				if_inet6_raw = fs.readfile(path);
			}
		}

		if (!if_inet6_exists) {
			return {
				schema_version: SCHEMA_VERSION,
				supported: false,
				status: "unsupported",
				has_global_address: false,
				has_default_route: false,
				ula_only: false,
				global_addresses: [],
				reason: "IPv6 stack is not available (/proc/net/if_inet6 missing)"
			};
		}

		if (if_inet6_raw == null) {
			return {
				schema_version: SCHEMA_VERSION,
				supported: false,
				status: "error",
				has_global_address: false,
				has_default_route: false,
				ula_only: false,
				global_addresses: [],
				reason: "Failed to read /proc/net/if_inet6"
			};
		}

		let global_addrs = [];
		let ula_addrs = [];
		let seen = {};

		for (let line in split(if_inet6_raw, /\r?\n/)) {
			let l = common.trim_str(line);
			if (l == "") continue;
			let parts = split(l, /\s+/);
			if (length(parts) < 6) continue;
			let hex32 = lc(parts[0]);
			let scope = lc(parts[3]);
			let ifname = parts[5];

			if (!match(hex32, /^[0-9a-f]{32}$/)) continue;
			if (ifname == "lo") continue;
			if (hex32_is_loopback(hex32) || hex32_is_unspecified(hex32)) continue;
			if (hex32_is_link_local(hex32) || hex32_is_multicast(hex32)) continue;

			if (hex32_is_ula(hex32)) {
				let formatted_ula = format_hex_ipv6(hex32);
				if (formatted_ula) push(ula_addrs, formatted_ula);
				continue;
			}

			// Scope 00 = global; require IANA global unicast (2000::/3)
			if (scope == "00" && hex32_is_global_unicast(hex32)) {
				let formatted = format_hex_ipv6(hex32);
				if (formatted && !seen[formatted]) {
					seen[formatted] = true;
					push(global_addrs, formatted);
				}
			}
		}

		let has_global = length(global_addrs) > 0;
		let has_ula = length(ula_addrs) > 0;
		let has_default = check_default_route(o);

		if (has_global && has_default) {
			return {
				schema_version: SCHEMA_VERSION,
				supported: true,
				status: "supported",
				has_global_address: true,
				has_default_route: true,
				ula_only: false,
				global_addresses: global_addrs,
				reason: "Global IPv6 address and default route available"
			};
		}

		let ula_only = has_ula && !has_global;
		let reason = "No global IPv6 address or default route";
		if (ula_only && !has_default)
			reason = "Only ULA (fc00::/7) address present; no global IPv6 address or default route";
		else if (!has_default && has_global)
			reason = "No global IPv6 default route";
		else if (has_default && !has_global)
			reason = "Default IPv6 route present, but no global unicast IPv6 address";

		return {
			schema_version: SCHEMA_VERSION,
			supported: false,
			status: "not_configured",
			has_global_address: has_global,
			has_default_route: has_default,
			ula_only,
			global_addresses: global_addrs,
			reason
		};
	} catch (e) {
		return {
			schema_version: SCHEMA_VERSION,
			supported: false,
			status: "error",
			has_global_address: false,
			has_default_route: false,
			ula_only: false,
			global_addresses: [],
			reason: "IPv6 capability detection error: " + e
		};
	}
}

return {
	SCHEMA_VERSION,
	is_ipv4,
	is_ipv6,
	is_ula_ipv6,
	is_link_local_ipv6,
	is_loopback_ipv6,
	is_global_unicast_ipv6,
	is_fakeip_v4,
	is_fakeip_v6,
	split_ips_by_family,
	detect_capability
};
