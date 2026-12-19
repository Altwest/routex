// RouteX Service Check — Custom Profiles & Validation Module
// Built-in profiles: /usr/share/routex/service-check-profiles.json
// User override:     /etc/routex/service-check-profiles.json (survives upgrades)

let fs = require("fs");

const BUILTIN_PATH = "/usr/share/routex/service-check-profiles.json";
const USER_PATH = "/etc/routex/service-check-profiles.json";
const VALID_KINDS = [ "http", "tcp", "udp", "udp_dns", "quic" ];
const VALID_ROUTES = [ "any", "proxy", "direct" ];

const DEFAULT_PROFILES = [
	{ id: "telegram", name: "Telegram", category: "messenger", expected_route: "any", targets: [
		{ kind: "http", host: "web.telegram.org", port: 443, url: "https://web.telegram.org/" },
		{ kind: "http", host: "api.telegram.org", port: 443, url: "https://api.telegram.org/" },
		{ kind: "http", host: "t.me", port: 443, url: "https://t.me/", optional: true }
	]},
	{ id: "youtube", name: "YouTube", category: "video", expected_route: "any", targets: [
		{ kind: "http", host: "www.youtube.com", port: 443, url: "https://www.youtube.com/generate_204" },
		{ kind: "http", host: "youtubei.googleapis.com", port: 443, url: "https://youtubei.googleapis.com/" },
		{ kind: "http", host: "i.ytimg.com", port: 443, url: "https://i.ytimg.com/generate_204", optional: true }
	]},
	{ id: "instagram", name: "Instagram", category: "social", expected_route: "any", targets: [
		{ kind: "http", host: "www.instagram.com", port: 443, url: "https://www.instagram.com/" },
		{ kind: "http", host: "i.instagram.com", port: 443, url: "https://i.instagram.com/" },
		{ kind: "http", host: "graph.instagram.com", port: 443, url: "https://graph.instagram.com/", optional: true }
	]},
	{ id: "discord", name: "Discord", category: "messenger", expected_route: "any", targets: [
		{ kind: "http", host: "discord.com", port: 443, url: "https://discord.com/" },
		{ kind: "http", host: "gateway.discord.gg", port: 443, url: "https://gateway.discord.gg/" },
		{ kind: "http", host: "cdn.discordapp.com", port: 443, url: "https://cdn.discordapp.com/", optional: true }
	]},
	{ id: "whatsapp", name: "WhatsApp", category: "messenger", expected_route: "any", targets: [
		{ kind: "http", host: "web.whatsapp.com", port: 443, url: "https://web.whatsapp.com/" },
		{ kind: "tcp", host: "g.whatsapp.net", port: 5222 },
		{ kind: "udp", host: "g.whatsapp.net", port: 443, optional: true }
	]},
	{ id: "github", name: "GitHub", category: "dev", expected_route: "any", targets: [
		{ kind: "http", host: "github.com", port: 443, url: "https://github.com/" },
		{ kind: "http", host: "api.github.com", port: 443, url: "https://api.github.com/" },
		{ kind: "http", host: "raw.githubusercontent.com", port: 443, url: "https://raw.githubusercontent.com/", optional: true }
	]},
	{ id: "google", name: "Google", category: "search", expected_route: "any", targets: [
		{ kind: "http", host: "www.gstatic.com", port: 443, url: "https://www.gstatic.com/generate_204" },
		{ kind: "http", host: "www.google.com", port: 443, url: "https://www.google.com/generate_204" },
		{ kind: "quic", host: "www.google.com", port: 443, url: "https://www.google.com/generate_204", optional: true }
	]},
	{ id: "gemini", name: "Gemini", category: "ai", expected_route: "any", targets: [
		{ kind: "http", host: "gemini.google.com", port: 443, url: "https://gemini.google.com/" },
		{ kind: "http", host: "aistudio.google.com", port: 443, url: "https://aistudio.google.com/" },
		{ kind: "http", host: "generativelanguage.googleapis.com", port: 443, url: "https://generativelanguage.googleapis.com/", optional: true }
	]},
	{ id: "tiktok", name: "TikTok", category: "video", expected_route: "any", targets: [
		{ kind: "http", host: "www.tiktok.com", port: 443, url: "https://www.tiktok.com/" },
		{ kind: "http", host: "api16-normal-c-useast1a.tiktokv.com", port: 443, url: "https://api16-normal-c-useast1a.tiktokv.com/", optional: true }
	]},
	{ id: "facebook", name: "Facebook", category: "social", expected_route: "any", targets: [
		{ kind: "http", host: "www.facebook.com", port: 443, url: "https://www.facebook.com/" },
		{ kind: "http", host: "graph.facebook.com", port: 443, url: "https://graph.facebook.com/", optional: true }
	]},
	{ id: "x", name: "X", category: "social", expected_route: "any", targets: [
		{ kind: "http", host: "x.com", port: 443, url: "https://x.com/" },
		{ kind: "http", host: "api.x.com", port: 443, url: "https://api.x.com/", optional: true }
	]},
	{ id: "cloudflare", name: "Cloudflare", category: "network", expected_route: "any", targets: [
		{ kind: "http", host: "cp.cloudflare.com", port: 443, url: "https://cp.cloudflare.com/generate_204" },
		{ kind: "tcp", host: "1.1.1.1", port: 443 },
		{ kind: "udp_dns", host: "1.1.1.1", port: 53, query: "cloudflare.com" },
		{ kind: "quic", host: "cloudflare.com", port: 443, url: "https://cloudflare.com/", optional: true }
	]}
];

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
	if (raw) {
		try {
			let parsed = json(raw);
			if (parsed && type(parsed.profiles) == "array" && length(parsed.profiles) > 0) {
				parsed.custom = (path == USER_PATH);
				return parsed;
			}
		} catch (e) {}
	}
	return { version: 1, profiles: DEFAULT_PROFILES, custom: false };
}

function save_profiles(data) {
	let check = validate_profiles(data);
	if (!check.valid)
		return { ok: false, errors: check.errors };
	fs.mkdir("/etc/routex");
	let clean = { version: 1, profiles: data.profiles };
	let tmp = USER_PATH + ".tmp." + int(clock()[1]);
	let payload = sprintf("%.2J\n", clean);
	let written = fs.writefile(tmp, payload);
	if (written == null || written != length(payload)) {
		fs.unlink(tmp);
		return { ok: false, errors: [ "Failed to write profiles file" ] };
	}
	if (!fs.rename(tmp, USER_PATH)) {
		fs.unlink(tmp);
		return { ok: false, errors: [ "Failed to replace profiles file" ] };
	}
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
