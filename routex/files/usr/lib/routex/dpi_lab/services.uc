#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Service Groups Catalog (Editable via LuCI)

let common = require("dpi_lab.common");

const DEFAULT_SERVICES = [
	{
		id: "youtube",
		name: "YouTube",
		group: "video",
		enabled: true,
		builtin: true,
		domains: [ "www.youtube.com", "i.ytimg.com" ],
		probe_url: "https://www.youtube.com/generate_204",
		speed_url: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
		port: 443,
		expected_codes: [ 200, 204, 301, 302 ]
	},
	{
		id: "discord",
		name: "Discord",
		group: "messenger",
		enabled: true,
		builtin: true,
		domains: [ "discord.com", "gateway.discord.gg" ],
		probe_url: "https://discord.com/api/v10/gateway",
		speed_url: "https://discord.com/api/v10/gateway",
		port: 443,
		expected_codes: [ 200, 301, 302 ]
	},
	{
		id: "telegram",
		name: "Telegram",
		group: "messenger",
		enabled: true,
		builtin: true,
		domains: [ "telegram.org", "web.telegram.org" ],
		probe_url: "https://telegram.org/",
		speed_url: "https://telegram.org/",
		port: 443,
		expected_codes: [ 200, 301, 302 ]
	},
	{
		id: "twitch",
		name: "Twitch",
		group: "video",
		enabled: true,
		builtin: true,
		domains: [ "www.twitch.tv", "gql.twitch.tv" ],
		probe_url: "https://www.twitch.tv/",
		speed_url: "https://www.twitch.tv/",
		port: 443,
		expected_codes: [ 200, 301, 302 ]
	},
	{
		id: "instagram",
		name: "Instagram",
		group: "social",
		enabled: true,
		builtin: true,
		domains: [ "www.instagram.com" ],
		probe_url: "https://www.instagram.com/",
		speed_url: "https://www.instagram.com/",
		port: 443,
		expected_codes: [ 200, 301, 302 ]
	},
	{
		id: "facebook",
		name: "Facebook",
		group: "social",
		enabled: true,
		builtin: true,
		domains: [ "www.facebook.com" ],
		probe_url: "https://www.facebook.com/",
		speed_url: "https://www.facebook.com/",
		port: 443,
		expected_codes: [ 200, 301, 302 ]
	},
	{
		id: "x",
		name: "X (Twitter)",
		group: "social",
		enabled: true,
		builtin: true,
		domains: [ "x.com", "api.x.com" ],
		probe_url: "https://x.com/",
		speed_url: "https://x.com/",
		port: 443,
		expected_codes: [ 200, 301, 302, 403 ]
	}
];

function load_services() {
	let saved = common.read_json_file(common.SERVICES_FILE);
	if (type(saved) == "array" && length(saved) > 0)
		return saved;
	common.ensure_lab_dirs();
	common.write_json_atomic(common.SERVICES_FILE, DEFAULT_SERVICES);
	return DEFAULT_SERVICES;
}

function save_services(services) {
	if (type(services) != "array")
		return { ok: false, error: "invalid_services_list" };
	let cleaned = [];
	for (let svc in services) {
		if (type(svc) != "object" || !common.valid_id(svc.id))
			continue;
		let domains = [];
		if (type(svc.domains) == "array") {
			for (let d in svc.domains) {
				let ds = common.trim_str(d);
				if (length(ds) > 0 && match(ds, /^[A-Za-z0-9._-]+$/))
					push(domains, ds);
			}
		}
		if (length(domains) == 0)
			continue;
		let p_url = common.trim_str(svc.probe_url || ("https://" + domains[0] + "/"));
		if (!match(p_url, /^https?:\/\/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+$/))
			p_url = "https://" + domains[0] + "/";
		let s_url = common.trim_str(svc.speed_url || p_url);
		if (!match(s_url, /^https?:\/\/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+$/))
			s_url = p_url;
		push(cleaned, {
			id: svc.id,
			name: common.trim_str(svc.name || svc.id),
			group: common.trim_str(svc.group || "custom"),
			enabled: svc.enabled !== false,
			builtin: svc.builtin === true,
			domains,
			probe_url: p_url,
			speed_url: s_url,
			port: int(svc.port || 443),
			expected_codes: type(svc.expected_codes) == "array" ? svc.expected_codes : [ 200, 204, 301, 302 ]
		});
	}
	if (length(cleaned) == 0)
		return { ok: false, error: "empty_services_list" };
	common.write_json_atomic(common.SERVICES_FILE, cleaned);
	return { ok: true, services: cleaned };
}

function get_service(service_id) {
	let list = load_services();
	for (let svc in list) {
		if (svc.id == service_id)
			return svc;
	}
	return null;
}

function upsert_service(svc) {
	if (type(svc) != "object" || !common.valid_id(svc.id))
		return { ok: false, error: "invalid_service_id" };
	let list = load_services();
	let found = false;
	for (let i = 0; i < length(list); i++) {
		if (list[i].id == svc.id) {
			list[i] = svc;
			found = true;
			break;
		}
	}
	if (!found)
		push(list, svc);
	return save_services(list);
}

function remove_service(service_id) {
	let list = load_services();
	let next = [];
	for (let svc in list) {
		if (svc.id == service_id && !svc.builtin)
			continue;
		push(next, svc);
	}
	return save_services(next);
}

return {
	DEFAULT_SERVICES,
	load_services,
	save_services,
	get_service,
	upsert_service,
	remove_service
};
