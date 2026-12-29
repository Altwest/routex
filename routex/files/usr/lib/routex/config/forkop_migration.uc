#!/usr/bin/env ucode

// Forkop (UCI 2.0.0, commit 129d303 baseline) -> RouteX (UCI 1.0.6) config converter,
// dry-run preview generator, and standalone config apply/rollback tool.

let fs = require("fs");
let common = require("core.common");
let core_url = require("core.url");
let core_ip = require("core.ip");
let domain_config = require("config.domain");
let rule_config = require("config.rule");
let routex_rulesets = require("singbox.rulesets");

let as_string = common.as_string;
let option = common.option;
let bool_option = common.bool_option;
let object_or_empty = common.object_or_empty;
let array_or_empty = common.array_or_empty;

const SUPPORTED_FORKOP_VERSION = "2.0.0";
const TARGET_ROUTEX_VERSION = "1.0.6";
const TARGET_APPLIED_MIGRATIONS = [
	"interface_sections",
	"enable_component_checks",
	"http_connection_urls",
	"catalog_subscriptions_and_tunnels"
];

const ROUTEX_ROOT_PREFIX = getenv("ROUTEX_ROOT") || "";
const DEFAULT_FORKOP_CONFIG = ROUTEX_ROOT_PREFIX + "/etc/config/forkop";
const DEFAULT_ROUTEX_CONFIG = ROUTEX_ROOT_PREFIX + "/etc/config/routex";
const DEFAULT_ROUTEX_CERTS_DIR = ROUTEX_ROOT_PREFIX + "/etc/routex/server-certs";
const DEFAULT_FORKOP_TAILSCALE_DIR = ROUTEX_ROOT_PREFIX + "/etc/forkop/tailscale";
const DEFAULT_ROUTEX_TAILSCALE_DIR = ROUTEX_ROOT_PREFIX + "/etc/routex/tailscale";
const DEFAULT_CONFIG_ROLLBACK_DIR = ROUTEX_ROOT_PREFIX + "/etc/routex/forkop-migration-rollback";
const LEGACY_CONFIG_ROLLBACK_DIR = ROUTEX_ROOT_PREFIX + "/etc/routex/forkop-rollback";
const FORKOP_LISTS_BASE_URL = "https://github.com/ushan0v/forkop-lists/releases/latest/download";

// Forkop 2.0.0 community_lists -> RouteX native community_lists (17 direct equivalents)
const COMMUNITY_DIRECT_MAP = {
	ru_blocked_geo: "geoblock",
	ua_blocked: "ukraine_inside",
	gemini: "google_ai",
	x: "twitter",
	ads: "ads_hagezi_pro",
	telegram: "telegram",
	youtube: "youtube",
	discord: "discord",
	tiktok: "tiktok",
	github: "github",
	google_play: "google_play",
	roblox: "roblox",
	supercell: "supercell",
	cloudflare: "cloudflare",
	hetzner: "hetzner",
	ovh: "ovh",
	digitalocean: "digitalocean"
};

// Forkop 2.0.0 community_lists without a direct RouteX built-in name (11 lists).
// Value indicates whether Forkop marks the .srs as carrying subnets.
const COMMUNITY_FORKOP_ONLY = {
	ru_blocked_all: true,
	ru_blocked_rkn: true,
	ru_only: false,
	ai: true,
	chatgpt: false,
	claude: true,
	facebook: false,
	instagram: false,
	spotify: false,
	twitch: false,
	whatsapp: true
};

// Protocols accepted by RouteX proxy-parameter filters (validator.uc)
const ROUTEX_FILTER_PROTOCOLS = {
	direct: true,
	http: true,
	hysteria2: true,
	shadowsocks: true,
	socks: true,
	trojan: true,
	vless: true,
	vmess: true
};

// Schemes accepted by RouteX selector_proxy_links (subscription/parser.uc)
const ROUTEX_LINK_SCHEMES = {
	ss: true,
	vmess: true,
	vless: true,
	trojan: true,
	hysteria2: true,
	hy2: true,
	socks: true,
	socks4: true,
	socks4a: true,
	socks5: true
};

const ROUTEX_NATIVE_SERVER_PROTOCOLS = {
	vless: true,
	vmess: true,
	trojan: true,
	shadowsocks: true,
	hysteria2: true
};

const SHADOWSOCKS_2022_METHODS = {
	"2022-blake3-aes-128-gcm": true,
	"2022-blake3-aes-256-gcm": true,
	"2022-blake3-chacha20-poly1305": true
};

const FORKOP_2_TYPES = {
	settings: true,
	section: true,
	server: true,
	server_client: true,
	subscription_url: true,
	section_interface: true,
	connection_link: true,
	urltest: true,
	fallback_group: true,
	fallback_level: true,
	tunnel: true,
	tunnel_peer: true
};

function is_ru(lang) {
	lang = lc(as_string(lang));
	return lang == "ru" || substr(lang, 0, 3) == "ru_" || substr(lang, 0, 3) == "ru-";
}

function tr(lang, en_msg, ru_msg) {
	return is_ru(lang) ? ru_msg : en_msg;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function deep_copy(value) {
	return json(sprintf("%J", value));
}

function list_value(section, key) {
	let raw = object_or_empty(section)[key];
	if (raw == null)
		return [];
	if (type(raw) == "array") {
		let res = [];
		for (let item in raw) {
			let s = as_string(item);
			if (s != "")
				push(res, s);
		}
		return res;
	}
	let s = as_string(raw);
	return s == "" ? [] : [ s ];
}

function words_value(section, key) {
	let raw = object_or_empty(section)[key];
	let parts = [];
	if (type(raw) == "array") {
		for (let item in raw)
			for (let w in split(trim(as_string(item)), /[ \t\r\n]+/))
				if (w != "")
					push(parts, w);
		return parts;
	}
	for (let w in split(trim(as_string(raw)), /[ \t\r\n]+/))
		if (w != "")
			push(parts, w);
	return parts;
}

function push_unique(arr, value) {
	value = as_string(value);
	if (value == "")
		return;
	if (!(value in arr))
		push(arr, value);
}

function safe_filename(value) {
	value = as_string(value);
	let result = "";
	for (let i = 0; i < length(value); i++) {
		let ch = substr(value, i, 1);
		result += match(ch, /^[A-Za-z0-9_.-]$/) ? ch : "_";
	}
	return result == "" ? "item" : result;
}

function sanitize_id(value, fallback) {
	value = replace(as_string(value), /[^A-Za-z0-9_]/g, "_");
	value = replace(value, /^_+|_+$/g, "");
	if (value == "")
		value = fallback || "item";
	if (match(substr(value, 0, 1), /^[0-9]$/))
		value = "s_" + value;
	return value;
}

function claim_id(taken, base, fallback) {
	let root = sanitize_id(base, fallback);
	if (!taken[root]) {
		taken[root] = true;
		return root;
	}
	for (let n = 2; n < 100000; n++) {
		let candidate = root + "_" + n;
		if (!taken[candidate]) {
			taken[candidate] = true;
			return candidate;
		}
	}
	return root + "_overflow";
}

function section_label(section) {
	let lbl = trim(option(section, "label", ""));
	return lbl != "" ? lbl : option(section, ".name", "");
}

function order_sort(left, right) {
	let lo = int(option(left, "order", "0"), 10);
	let ro = int(option(right, "order", "0"), 10);
	if (lo != ro)
		return lo < ro ? -1 : 1;
	let ln = option(left, ".name", "");
	let rn = option(right, ".name", "");
	return ln == rn ? 0 : (ln < rn ? -1 : 1);
}

function version_parts(value) {
	let m = match(trim(as_string(value)), /^([0-9]+)\.([0-9]+)\.([0-9]+)$/);
	return m ? [ int(m[1], 10), int(m[2], 10), int(m[3], 10) ] : null;
}

function compare_versions(left, right) {
	let l = version_parts(left);
	let r = version_parts(right);
	if (l == null || r == null)
		return null;
	for (let i = 0; i < 3; i++) {
		if (l[i] < r[i])
			return -1;
		if (l[i] > r[i])
			return 1;
	}
	return 0;
}

function check_version(model, lang) {
	let settings = null;
	for (let s in array_or_empty(model.sections)) {
		if (s[".type"] == "settings" && (s[".name"] == "settings" || settings == null))
			settings = s;
	}
	if (settings == null) {
		return {
			ok: false,
			code: "missing_settings",
			source_version: "",
			message: tr(lang,
				"Forkop configuration has no 'config settings' section.",
				"В конфигурации Forkop отсутствует секция 'config settings'."),
			action: tr(lang,
				"Verify that the file is a valid Forkop UCI 2.0.0 configuration (typically /etc/config/forkop) before migrating.",
				"Проверьте, что файл является корректной конфигурацией Forkop UCI 2.0.0 (обычно /etc/config/forkop), и повторите попытку.")
		};
	}

	let ver = trim(option(settings, "config_version", ""));
	if (ver == "") {
		return {
			ok: false,
			code: "missing_version",
			source_version: "",
			message: tr(lang,
				"Forkop configuration does not specify 'settings.config_version'.",
				"В конфигурации Forkop не указан параметр 'settings.config_version'."),
			action: tr(lang,
				"Ensure Forkop is updated to 2.0.0 so /etc/config/forkop contains option config_version '2.0.0', or configure RouteX manually.",
				"Убедитесь, что Forkop обновлён до 2.0.0 и в /etc/config/forkop указано option config_version '2.0.0', либо настройте RouteX вручную.")
		};
	}

	let parts = version_parts(ver);
	if (parts == null) {
		if (substr(ver, 0, 2) == "1.") {
			return {
				ok: false,
				code: "unsupported_version_1x",
				source_version: ver,
				message: tr(lang,
					"Forkop UCI version '" + ver + "' (1.x) is not supported for direct migration; RouteX migrates Forkop UCI " + SUPPORTED_FORKOP_VERSION + ".",
					"Версия конфигурации Forkop UCI '" + ver + "' (1.x) не поддерживается для прямой миграции; RouteX поддерживает миграцию формата Forkop UCI " + SUPPORTED_FORKOP_VERSION + "."),
				action: tr(lang,
					"First upgrade Forkop to 2.0.0 so Forkop runs its own 1.x -> 2.0.0 migration (including 1.x dnsmasq/crontab cleanup), verify Forkop works, and then run RouteX migration again.",
					"Сначала обновите Forkop до 2.0.0, чтобы Forkop выполнил штатную миграцию 1.x -> 2.0.0 (включая очистку настроек dnsmasq и crontab от 1.x), проверьте его работу и затем снова запустите миграцию в RouteX.")
			};
		}
		return {
			ok: false,
			code: "invalid_version",
			source_version: ver,
			message: tr(lang,
				"Unrecognized Forkop config_version '" + ver + "' (expected semantic version " + SUPPORTED_FORKOP_VERSION + ").",
				"Нераспознанное значение config_version '" + ver + "' (ожидается формат версии " + SUPPORTED_FORKOP_VERSION + ")."),
			action: tr(lang,
				"Inspect /etc/config/forkop and verify Forkop is installed at version 2.0.0, or migrate settings manually.",
				"Проверьте файл /etc/config/forkop и убедитесь, что используется Forkop 2.0.0, либо перенесите настройки вручную.")
		};
	}

	if (parts[0] == 1) {
		return {
			ok: false,
			code: "unsupported_version_1x",
			source_version: ver,
			message: tr(lang,
				"Forkop UCI version " + ver + " (1.x) is not supported for direct migration; RouteX migrates Forkop UCI " + SUPPORTED_FORKOP_VERSION + ".",
				"Версия конфигурации Forkop UCI " + ver + " (1.x) не поддерживается для прямой миграции; RouteX поддерживает перенос формата Forkop UCI " + SUPPORTED_FORKOP_VERSION + "."),
			action: tr(lang,
				"Upgrade Forkop to 2.0.0 first so Forkop converts your UCI to 2.0.0 and cleans up 1.x dnsmasq/crontab state, verify Forkop is working, then re-run RouteX migration.",
				"Сначала обновите Forkop до 2.0.0, чтобы он штатно перевёл конфигурацию в формат 2.0.0 и очистил состояние dnsmasq/crontab от 1.x, убедитесь в его работе и повторите миграцию в RouteX.")
		};
	}

	let cmp = compare_versions(ver, SUPPORTED_FORKOP_VERSION);
	if (cmp == 0)
		return { ok: true, code: "supported", source_version: ver };

	if (cmp > 0) {
		return {
			ok: false,
			code: "newer_version",
			source_version: ver,
			message: tr(lang,
				"Forkop UCI version " + ver + " is newer than the supported " + SUPPORTED_FORKOP_VERSION + " schema.",
				"Версия конфигурации Forkop UCI " + ver + " новее поддерживаемой схемы " + SUPPORTED_FORKOP_VERSION + "."),
			action: tr(lang,
				"Update RouteX to a release that supports Forkop UCI " + ver + ", or review and transfer your configuration manually.",
				"Обновите RouteX до версии с поддержкой Forkop UCI " + ver + ", либо проверьте и перенесите конфигурацию вручную.")
		};
	}

	return {
		ok: false,
		code: "unknown_version",
		source_version: ver,
		message: tr(lang,
			"Unsupported Forkop UCI version " + ver + " (only " + SUPPORTED_FORKOP_VERSION + " is supported).",
			"Неподдерживаемая версия конфигурации Forkop UCI " + ver + " (поддерживается только " + SUPPORTED_FORKOP_VERSION + ")."),
		action: tr(lang,
			"Upgrade Forkop to UCI " + SUPPORTED_FORKOP_VERSION + " before migrating, or configure RouteX manually.",
			"Обновите Forkop до формата UCI " + SUPPORTED_FORKOP_VERSION + " перед миграцией либо настройте RouteX вручную.")
	};
}

// ---------------------------------------------------------------- UCI file reader

function model_from_cursor(cursor, pkg_name) {
	let sections = [];
	let all = cursor.get_all(pkg_name);
	if (type(all) != "object")
		return null;
	let ordered = sort(values(all), (a, b) => int(a[".index"] || 0) - int(b[".index"] || 0));
	for (let s in ordered) {
		let copy = {};
		for (let k, v in s) {
			if (k == ".index")
				continue;
			copy[k] = v;
		}
		push(sections, copy);
	}
	return { sections };
}

function read_forkop_file(path) {
	path = as_string(path);
	if (path == "")
		return { error: "Forkop configuration path is empty" };
	if (fs.stat(path) == null)
		return { error: "Forkop configuration file not found: " + path };

	let uci_mod = null;
	try {
		uci_mod = require("uci");
	}
	catch (e) {
		uci_mod = null;
	}
	if (uci_mod == null)
		return { error: "ucode-mod-uci is required to read UCI configuration files" };

	let slash = rindex(path, "/");
	let dir = slash > 0 ? substr(path, 0, slash) : (slash == 0 ? "/" : ".");
	let base = slash >= 0 ? substr(path, slash + 1) : path;
	let tmp_dir = null;
	let pkg_name = base;

	if (match(pkg_name, /^[A-Za-z0-9_-]+$/) == null) {
		let stamp = clock();
		tmp_dir = sprintf("/tmp/routex-forkop-uci.%d.%d", stamp[0], stamp[1]);
		if (!fs.mkdir(tmp_dir, 0700))
			return { error: "Failed to create temporary directory for UCI parsing: " + tmp_dir };
		let content = fs.readfile(path);
		if (content == null || !fs.writefile(tmp_dir + "/forkop", content)) {
			fs.unlink(tmp_dir + "/forkop");
			fs.rmdir(tmp_dir);
			return { error: "Failed to read Forkop configuration file: " + path };
		}
		dir = tmp_dir;
		pkg_name = "forkop";
	}

	let cursor = uci_mod.cursor(dir, "/var/run/routex-forkop-migration.nonexistent");
	let loaded = cursor.load(pkg_name);
	let err = loaded ? null : (cursor.error() || "unknown UCI parse error");
	let model = loaded ? model_from_cursor(cursor, pkg_name) : null;

	if (tmp_dir != null) {
		fs.unlink(tmp_dir + "/forkop");
		fs.rmdir(tmp_dir);
	}

	if (err != null || model == null)
		return { error: "UCI cannot read " + path + ": " + (err || "empty configuration") };

	return { model };
}

// ---------------------------------------------------------------- DNS URI parsing

function parse_forkop_dns_uri(raw) {
	raw = trim(as_string(raw));
	if (raw == "")
		return { ok: false, reason: "empty" };
	if (match(raw, /[ \t\r\n@?#]/) != null)
		return { ok: false, reason: "invalid characters" };

	let scheme = core_url.scheme(raw);
	if (scheme == "")
		scheme = "udp";

	let host = core_url.host(raw);
	let port = core_url.port(raw);
	let path = core_url.path(raw);
	if (host == "")
		return { ok: false, reason: "missing host" };
	if (port != "" && (match(port, /^[0-9]+$/) == null || int(port, 10) < 1 || int(port, 10) > 65535))
		return { ok: false, reason: "invalid port" };

	let is_ip = core_ip.valid_ip(host);
	let is_ipv6 = is_ip && index(host, ":") >= 0;
	let host_fmt = is_ipv6 ? ("[" + host + "]") : host;

	if (scheme == "udp") {
		let val = (port != "" && port != "53") ? (host_fmt + ":" + port) : host;
		return { ok: true, dns_type: "udp", value: val, host, port, path: "", is_ip, scheme };
	}
	if (scheme == "tls") {
		let val = (port != "" && port != "853") ? (host_fmt + ":" + port) : host;
		return { ok: true, dns_type: "dot", value: val, host, port, path: "", is_ip, scheme };
	}
	if (scheme == "https") {
		let port_part = (port != "" && port != "443") ? (":" + port) : "";
		let path_part = path != "" ? path : "/dns-query";
		return { ok: true, dns_type: "doh", value: "https://" + host_fmt + port_part + path_part, host, port, path: path_part, is_ip, scheme };
	}

	return { ok: false, unsupported_scheme: scheme, host, port, path, is_ip, scheme };
}

function convert_dns_server_list(raw_values, context_label, ctx, single_only) {
	let parsed_supported = [];
	let dropped_unsupported = [];

	for (let raw in raw_values) {
		let p = parse_forkop_dns_uri(raw);
		if (p.ok)
			push(parsed_supported, { raw, ...p });
		else
			push(dropped_unsupported, { raw, reason: p.unsupported_scheme ? ("scheme '" + p.unsupported_scheme + "://'") : (p.reason || "invalid") });
	}

	for (let item in dropped_unsupported) {
		push(ctx.warnings, tr(ctx.lang,
			context_label + ": DNS server '" + item.raw + "' uses " + item.reason + " which RouteX does not support (RouteX supports udp, dot/tls, doh/https); skipped.",
			context_label + ": DNS-сервер '" + item.raw + "' использует неподдерживаемый в RouteX вариант (" + item.reason + "; RouteX поддерживает udp, dot/tls, doh/https) — пропущен."));
	}

	if (length(parsed_supported) == 0)
		return { ok: false, dns_type: "udp", servers: [] };

	let chosen_type = parsed_supported[0].dns_type;
	let servers = [];
	let mixed_dropped = [];

	for (let item in parsed_supported) {
		if (item.dns_type != chosen_type) {
			push(mixed_dropped, item.raw);
			continue;
		}
		if (single_only && length(servers) >= 1) {
			push(ctx.warnings, tr(ctx.lang,
				context_label + ": RouteX accepts a single DNS server here; additional server '" + item.raw + "' was omitted.",
				context_label + ": RouteX поддерживает здесь один DNS-сервер; дополнительный сервер '" + item.raw + "' пропущен."));
			continue;
		}
		push_unique(servers, item.value);
	}

	if (length(mixed_dropped) > 0) {
		push(ctx.warnings, tr(ctx.lang,
			context_label + ": RouteX uses one DNS protocol (" + chosen_type + ") per server list; servers with other schemes were omitted: " + join(", ", mixed_dropped) + ".",
			context_label + ": RouteX использует единый протокол DNS (" + chosen_type + ") для списка; серверы с другими протоколами пропущены: " + join(", ", mixed_dropped) + "."));
	}

	return { ok: true, dns_type: chosen_type, servers };
}

// ---------------------------------------------------------------- Regex & URL helpers

function url_encode_fragment(value) {
	value = as_string(value);
	let result = "";
	for (let i = 0; i < length(value); i++) {
		let ch = substr(value, i, 1);
		let code = ord(ch);
		if (match(ch, /^[A-Za-z0-9_.~!-]$/) != null || code >= 128)
			result += ch;
		else
			result += sprintf("%%%02X", code);
	}
	return result;
}

function normalize_regex_for_routex(pattern, label, ctx) {
	pattern = as_string(pattern);
	if (pattern == "")
		return null;

	// Strip (?i) prefix warning if present, since ucode ERE in RouteX validator does not parse inline (?i)
	let candidate = pattern;
	if (substr(candidate, 0, 4) == "(?i)") {
		candidate = substr(candidate, 4);
		push(ctx.warnings, tr(ctx.lang,
			label + ": Regex '" + pattern + "' used RE2 '(?i)' flag; stripped '(?i)' for RouteX compatibility (case-sensitive in RouteX).",
			label + ": Регулярное выражение '" + pattern + "' содержало RE2-флаг '(?i)'; флаг удалён для совместимости с RouteX."));
	}

	// Replace non-capturing groups (?:...) with (...)
	candidate = replace(candidate, /\(\?:/g, "(");

	try {
		regexp(candidate);
		return candidate;
	}
	catch (e) {
		push(ctx.warnings, tr(ctx.lang,
			label + ": Regex '" + pattern + "' is not compatible with RouteX ucode regexp engine (" + as_string(e.message || e) + "); omitted.",
			label + ": Регулярное выражение '" + pattern + "' несовместимо с движком регулярных выражений RouteX (" + as_string(e.message || e) + ") — пропущено."));
		return null;
	}
}

function http_link_to_outbound_json(link, name) {
	let stripped = core_url.strip_fragment(core_url.decode(link));
	let scheme = core_url.scheme(stripped);
	if (scheme != "http" && scheme != "https")
		return null;

	let host = core_url.host(stripped);
	let port_str = core_url.port(stripped);
	let port = (port_str != "" && match(port_str, /^[0-9]+$/) != null) ? int(port_str, 10) : (scheme == "https" ? 443 : 80);
	let path = core_url.path(stripped);
	if (host == "" || port < 1 || port > 65535 || (path != "" && path != "/") || index(stripped, "?") >= 0)
		return null;

	let outbound = {
		type: "http",
		tag: trim(as_string(name)) || host,
		server: host,
		server_port: port
	};
	let userinfo = core_url.userinfo(stripped);
	if (userinfo != "") {
		let colon = index(userinfo, ":");
		outbound.username = colon >= 0 ? substr(userinfo, 0, colon) : userinfo;
		if (colon >= 0)
			outbound.password = substr(userinfo, colon + 1);
	}
	if (scheme == "https")
		outbound.tls = { enabled: true };
	return outbound;
}

function parse_destinations_text(text) {
	let domains = [];
	let ips = [];
	let invalid = [];

	for (let item in rule_config.text_list_values(as_string(text), "comma-space")) {
		if (core_ip.valid_ip_or_cidr(item)) {
			push_unique(ips, item);
			continue;
		}
		let parsed = rule_config.prefixed_domain_kind_value(item);
		if (parsed != null && !((parsed.kind == "domain" || parsed.kind == "domain_suffix") &&
			match(parsed.value, /(^|\.)[0-9]+$/) != null)) {
			let formatted = parsed.kind == "domain_suffix" ? parsed.value :
				(parsed.kind == "domain" ? ("full:" + parsed.value) :
				(parsed.kind == "domain_keyword" ? ("keyword:" + parsed.value) : ("regex:" + parsed.value)));
			push_unique(domains, formatted);
		}
		else {
			push(invalid, item);
		}
	}

	return { domains, ips, invalid };
}

function file_ext_lower(reference) {
	return routex_rulesets.file_extension(as_string(reference));
}

function map_community_list(name, is_dns, out_community, out_ruleset, out_ruleset_subnets, ctx, sec_label) {
	name = trim(as_string(name));
	if (name == "")
		return;

	if (COMMUNITY_DIRECT_MAP[name] != null) {
		let mapped = COMMUNITY_DIRECT_MAP[name];
		push_unique(out_community, mapped);
		if (mapped != name) {
			push(ctx.changes, tr(ctx.lang,
				"Section '" + sec_label + "': community list '" + name + "' -> '" + mapped + "'.",
				"Секция '" + sec_label + "': встроенный список '" + name + "' -> '" + mapped + "'."));
		}
		return;
	}

	if (COMMUNITY_FORKOP_ONLY[name] != null) {
		let has_subnets = COMMUNITY_FORKOP_ONLY[name] == true;
		let slug = replace(name, /_/g, "-");
		let url = FORKOP_LISTS_BASE_URL + "/" + slug + ".srs";
		if (has_subnets && !is_dns)
			push_unique(out_ruleset_subnets, url);
		else
			push_unique(out_ruleset, url);
		push(ctx.changes, tr(ctx.lang,
			"Section '" + sec_label + "': Forkop-only list '" + name + "' -> remote rule-set " + url + (has_subnets && !is_dns ? " (with subnets)" : "") + ".",
			"Секция '" + sec_label + "': список Forkop '" + name + "' -> удалённый rule-set " + url + (has_subnets && !is_dns ? " (с подсетями)" : "") + "."));
		return;
	}

	if (routex_rulesets.is_community(name)) {
		push_unique(out_community, name);
		return;
	}

	push(ctx.warnings, tr(ctx.lang,
		"Section '" + sec_label + "': unknown community list '" + name + "' was skipped.",
		"Секция '" + sec_label + "': неизвестный встроенный список '" + name + "' пропущен."));
}

function split_filter_protocols(types_list, label, ctx) {
	let supported = [];
	let unsupported = [];
	for (let t in array_or_empty(types_list)) {
		t = lc(trim(as_string(t)));
		if (t == "")
			continue;
		if (ROUTEX_FILTER_PROTOCOLS[t])
			push_unique(supported, t);
		else
			push_unique(unsupported, t);
	}
	if (length(unsupported) > 0) {
		push(ctx.warnings, tr(ctx.lang,
			label + ": protocol filter types not supported by RouteX were omitted: " + join(", ", unsupported) + ".",
			label + ": неподдерживаемые в фильтрах RouteX типы протоколов пропущены: " + join(", ", unsupported) + "."));
	}
	return supported;
}

function pem_to_lines(value) {
	let lines = [];
	for (let line in split(replace(as_string(value), /\r/g, ""), "\n")) {
		let trimmed = trim(line);
		if (trimmed != "")
			push(lines, trimmed);
	}
	return lines;
}

// ---------------------------------------------------------------- Secret Redaction Helpers

const REDACTED_MARKER = "<REDACTED>";

const SECRET_JSON_KEY_MAP = {
	password: true,
	passwd: true,
	pass: true,
	uuid: true,
	secret: true,
	token: true,
	private_key: true,
	public_key: true,
	short_id: true,
	pre_shared_key: true,
	psk: true,
	auth_key: true,
	auth: true,
	key: true,
	cert: true,
	certificate: true,
	username: true,
	user: true,
	credential: true,
	credentials: true,
	authorization: true,
	cookie: true,
	hwid: true,
	"x-hwid": true,
	obfs_password: true,
	pbk: true,
	sid: true,
	flow_secret: true
};

function is_secret_json_key(k) {
	let lk = lc(as_string(k));
	if (SECRET_JSON_KEY_MAP[lk])
		return true;
	return index(lk, "password") >= 0 ||
		index(lk, "secret") >= 0 ||
		index(lk, "token") >= 0 ||
		index(lk, "private_key") >= 0 ||
		index(lk, "auth_key") >= 0 ||
		index(lk, "pre_shared") >= 0;
}

function redact_url(raw, hide_path_tokens) {
	raw = trim(as_string(raw));
	if (raw == "")
		return "";
	let m = match(raw, /^([A-Za-z][A-Za-z0-9+.-]*):\/\/([^\/?#]*)(\/[^?#]*)?(\?[^#]*)?(#.*)?$/);
	if (!m)
		return REDACTED_MARKER;

	let scheme = m[1];
	let authority = m[2] || "";
	let path = m[3] || "";
	let query = m[4] || "";
	let frag = m[5] || "";

	let at = rindex(authority, "@");
	if (at >= 0)
		authority = REDACTED_MARKER + "@" + substr(authority, at + 1);

	if (hide_path_tokens && path != "" && path != "/")
		path = "/" + REDACTED_MARKER;

	if (query != "")
		query = "?" + REDACTED_MARKER;

	return scheme + "://" + authority + path + query + frag;
}

function redact_proxy_uri(raw) {
	raw = trim(as_string(raw));
	if (raw == "")
		return "";
	let colon = index(raw, "://");
	if (colon <= 0)
		return REDACTED_MARKER;

	let scheme = lc(substr(raw, 0, colon));
	let rest = substr(raw, colon + 3);
	let frag = "";
	let hash = index(rest, "#");
	if (hash >= 0) {
		frag = substr(rest, hash);
		rest = substr(rest, 0, hash);
	}

	if (scheme == "vmess")
		return scheme + "://" + REDACTED_MARKER + frag;

	let q = index(rest, "?");
	let has_query = q >= 0;
	if (has_query)
		rest = substr(rest, 0, q);

	let slash = index(rest, "/");
	let path = "";
	if (slash >= 0) {
		path = substr(rest, slash);
		rest = substr(rest, 0, slash);
	}

	let at = rindex(rest, "@");
	if (at >= 0) {
		let hostport = substr(rest, at + 1);
		rest = REDACTED_MARKER + "@" + hostport;
	}
	else if (scheme == "ss") {
		rest = REDACTED_MARKER;
	}

	if (path != "" && path != "/")
		path = "/" + REDACTED_MARKER;

	return scheme + "://" + rest + path + (has_query ? ("?" + REDACTED_MARKER) : "") + frag;
}

function redact_json_value(val) {
	let t = type(val);
	if (t == "array") {
		let out = [];
		for (let item in val)
			push(out, redact_json_value(item));
		return out;
	}
	if (t == "object") {
		let out = {};
		for (let k in keys(val)) {
			let lk = lc(as_string(k));
			let v = val[k];
			if (lk == "headers" && type(v) == "object") {
				let h = {};
				for (let hk in keys(v))
					h[hk] = REDACTED_MARKER;
				out[k] = h;
			}
			else if (is_secret_json_key(k)) {
				if (type(v) == "object" || type(v) == "array")
					out[k] = redact_json_value(v);
				else
					out[k] = REDACTED_MARKER;
			}
			else {
				out[k] = redact_json_value(v);
			}
		}
		return out;
	}
	return val;
}

function redact_json_string(raw) {
	raw = trim(as_string(raw));
	if (raw == "")
		return "";
	try {
		let parsed = json(raw);
		if (type(parsed) != "object" && type(parsed) != "array")
			return REDACTED_MARKER;
		return sprintf("%J", redact_json_value(parsed));
	}
	catch (e) {
		return REDACTED_MARKER;
	}
}

function redact_free_text(text) {
	text = as_string(text);
	if (text == "")
		return "";
	// Mask any user:pass@ in URLs and sensitive query parameters in free-form error strings (POSIX ERE compatible)
	text = replace(text, /([A-Za-z][A-Za-z0-9+.-]*:\/\/)([^\/ \t\r\n@]+)@/g, "$1" + REDACTED_MARKER + "@");
	text = replace(text, /([?&](token|key|secret|password|pass|auth|pbk|sid)=)[^& \t\r\n'"]+/gi, "$1" + REDACTED_MARKER);
	let pem_start = index(text, "-----BEGIN ");
	if (pem_start >= 0 && index(text, "PRIVATE KEY-----") >= 0) {
		let pem_end = index(text, "PRIVATE KEY-----", pem_start + 11);
		let pem_end2 = pem_end >= 0 ? index(text, "-----END ", pem_end) : -1;
		let pem_tail = pem_end2 >= 0 ? index(text, "-----", pem_end2 + 9) : -1;
		if (pem_tail >= 0)
			text = substr(text, 0, pem_start) + REDACTED_MARKER + substr(text, pem_tail + 5);
	}
	return text;
}

function clone_section(sec) {
	let out = {};
	for (let k in keys(sec)) {
		let v = sec[k];
		if (type(v) == "array")
			out[k] = [ ...v ];
		else
			out[k] = v;
	}
	return out;
}

function redact_model(model) {
	let out = {
		settings: clone_section(object_or_empty(model.settings)),
		catalog_subscription: [],
		subscription_filter: [],
		catalog_tunnel: [],
		section: [],
		urltest: [],
		priority_group: [],
		priority_level: [],
		server: []
	};

	if (option(out.settings, "clash_api_secret", "") != "")
		out.settings.clash_api_secret = REDACTED_MARKER;

	for (let sub in array_or_empty(model.catalog_subscription)) {
		let c = clone_section(sub);
		if (option(c, "url", "") != "")
			c.url = redact_url(c.url, true);
		if (option(c, "hwid", "") != "")
			c.hwid = REDACTED_MARKER;
		push(out.catalog_subscription, c);
	}

	for (let sf in array_or_empty(model.subscription_filter))
		push(out.subscription_filter, clone_section(sf));

	for (let tun in array_or_empty(model.catalog_tunnel))
		push(out.catalog_tunnel, clone_section(tun));

	for (let sec in array_or_empty(model.section)) {
		let c = clone_section(sec);
		if (type(c.selector_proxy_links) == "array") {
			let links = [];
			for (let lnk in c.selector_proxy_links)
				push(links, redact_proxy_uri(lnk));
			c.selector_proxy_links = links;
		}
		if (type(c.outbound_jsons) == "array") {
			let jsons = [];
			for (let j in c.outbound_jsons)
				push(jsons, redact_json_string(j));
			c.outbound_jsons = jsons;
		}
		for (let list_key in [ "rule_set", "rule_set_with_subnets", "domain_ip_lists" ]) {
			if (type(c[list_key]) == "array") {
				let cleaned = [];
				for (let item in c[list_key]) {
					let s = as_string(item);
					if (substr(s, 0, 7) == "http://" || substr(s, 0, 8) == "https://")
						push(cleaned, redact_url(s, false));
					else
						push(cleaned, s);
				}
				c[list_key] = cleaned;
			}
		}
		push(out.section, c);
	}

	for (let ut in array_or_empty(model.urltest))
		push(out.urltest, clone_section(ut));

	for (let pg in array_or_empty(model.priority_group))
		push(out.priority_group, clone_section(pg));

	for (let pl in array_or_empty(model.priority_level))
		push(out.priority_level, clone_section(pl));

	for (let srv in array_or_empty(model.server)) {
		let c = clone_section(srv);
		for (let sk in [ "server_uuid", "server_password", "reality_private_key", "reality_short_id", "tailscale_auth_key", "tls_self_signed_key" ]) {
			if (c[sk] != null && c[sk] != "") {
				if (type(c[sk]) == "array")
					c[sk] = map(c[sk], () => REDACTED_MARKER);
				else
					c[sk] = REDACTED_MARKER;
			}
		}
		if (option(c, "inbound_json", "") != "")
			c.inbound_json = redact_json_string(c.inbound_json);
		push(out.server, c);
	}

	return out;
}

function sanitize_side_effects(side_effects) {
	let out = [];
	for (let eff in array_or_empty(side_effects)) {
		if (eff.type == "write_cert") {
			push(out, {
				type: eff.type,
				server: eff.server,
				cert_path: eff.cert_path,
				key_path: eff.key_path
			});
		}
		else if (eff.type == "copy_tailscale_state") {
			push(out, {
				type: eff.type,
				server: eff.server,
				from: eff.from,
				to: eff.to
			});
		}
		else {
			push(out, { type: eff.type });
		}
	}
	return out;
}

function sanitize_report_result(result) {
	if (!result.ok) {
		return {
			ok: false,
			code: result.code,
			source_version: result.source_version,
			target_version: result.target_version,
			message: redact_free_text(result.message),
			action: redact_free_text(result.action)
		};
	}
	return {
		ok: true,
		code: result.code,
		applied: result.applied ? true : false,
		source_version: result.source_version,
		target_version: result.target_version,
		summary: result.summary,
		changes: map(array_or_empty(result.changes), (x) => redact_free_text(x)),
		warnings: map(array_or_empty(result.warnings), (x) => redact_free_text(x)),
		unsupported: map(array_or_empty(result.unsupported), (x) => redact_free_text(x)),
		side_effects: sanitize_side_effects(result.side_effects),
		redacted_uci_text: result.redacted_uci_text
	};
}

function prepare_preflight_model(model, side_effects, staging_root) {
	if (staging_root == null || staging_root == "")
		return model;
	let cert_map = {};
	for (let eff in array_or_empty(side_effects)) {
		if (eff.type == "write_cert") {
			cert_map[eff.cert_path] = staging_root + eff.cert_path;
			cert_map[eff.key_path] = staging_root + eff.key_path;
		}
	}
	if (length(keys(cert_map)) == 0)
		return model;

	let out = {
		...model,
		server: []
	};
	for (let srv in array_or_empty(model.server)) {
		let c = clone_section(srv);
		if (c.tls_cert_path != null && cert_map[c.tls_cert_path] != null)
			c.tls_cert_path = cert_map[c.tls_cert_path];
		if (c.tls_key_path != null && cert_map[c.tls_key_path] != null)
			c.tls_key_path = cert_map[c.tls_key_path];
		if (option(c, "inbound_json", "") != "") {
			let j = c.inbound_json;
			for (let orig_p in keys(cert_map))
				j = replace(j, orig_p, cert_map[orig_p]);
			c.inbound_json = j;
		}
		push(out.server, c);
	}
	return out;
}

// ---------------------------------------------------------------- UCI Renderer

function uci_escape(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function render_section(section) {
	let lines = [];
	let stype = option(section, ".type", "");
	let sname = option(section, ".name", "");
	push(lines, "config " + stype + (sname != "" ? (" " + uci_escape(sname)) : ""));

	let ordered_keys = sort(filter(keys(section), (k) => substr(k, 0, 1) != "."));
	// Put label/enabled/action/config_version first for readability
	let priority_keys = [ "config_version", "applied_migrations", "label", "name", "enabled", "action", "section", "group", "order", "protocol" ];
	let emitted = {};
	let emit_key = (k) => {
		if (emitted[k] || section[k] == null)
			return;
		emitted[k] = true;
		let v = section[k];
		if (type(v) == "array") {
			for (let item in v)
				push(lines, "\tlist " + k + " " + uci_escape(item));
		}
		else {
			push(lines, "\toption " + k + " " + uci_escape(v));
		}
	};

	for (let k in priority_keys)
		emit_key(k);
	for (let k in ordered_keys)
		emit_key(k);

	return join("\n", lines) + "\n";
}

function render_routex_uci(model) {
	let blocks = [];
	if (type(model.settings) == "object")
		push(blocks, render_section(model.settings));

	for (let bucket in [ "catalog_subscription", "subscription_filter", "catalog_tunnel", "section", "urltest", "priority_group", "priority_level", "server" ]) {
		for (let sec in array_or_empty(model[bucket]))
			push(blocks, render_section(sec));
	}
	return join("\n", blocks);
}

// ---------------------------------------------------------------- Main model converter

function convert_model(source_model, opts) {
	opts = object_or_empty(opts);
	let lang = as_string(opts.lang || "en");
	let certs_dir = as_string(opts.certs_dir || DEFAULT_ROUTEX_CERTS_DIR);
	let forkop_ts_dir = as_string(opts.forkop_tailscale_dir || DEFAULT_FORKOP_TAILSCALE_DIR);
	let routex_ts_dir = as_string(opts.routex_tailscale_dir || DEFAULT_ROUTEX_TAILSCALE_DIR);

	let vcheck = check_version(source_model, lang);
	if (!vcheck.ok) {
		return {
			ok: false,
			code: vcheck.code,
			source_version: vcheck.source_version,
			target_version: TARGET_ROUTEX_VERSION,
			message: vcheck.message,
			action: vcheck.action
		};
	}

	let ctx = {
		lang,
		changes: [],
		warnings: [],
		unsupported: [],
		side_effects: [],
		taken_ids: { settings: true },
		section_name_map: {},
		section_label_to_new: {},
		disabled_sections: {}
	};

	let by_type = {};
	for (let s in array_or_empty(source_model.sections)) {
		let t = option(s, ".type", "");
		if (t == "")
			continue;
		if (!FORKOP_2_TYPES[t]) {
			push(ctx.warnings, tr(lang,
				"Unknown UCI section type '" + t + "' ('" + option(s, ".name", "") + "') was ignored.",
				"Неизвестный тип секции UCI '" + t + "' ('" + option(s, ".name", "") + "') пропущен."));
			continue;
		}
		if (by_type[t] == null)
			by_type[t] = [];
		push(by_type[t], s);
	}

	let fk_settings = (by_type.settings && length(by_type.settings) > 0) ? by_type.settings[0] : {};
	let fk_sections = by_type.section || [];
	let fk_servers = by_type.server || [];
	let fk_server_clients = by_type.server_client || [];
	let fk_subs = by_type.subscription_url || [];
	let fk_ifaces = by_type.section_interface || [];
	let fk_links = by_type.connection_link || [];
	let fk_urltests = by_type.urltest || [];
	let fk_fb_groups = by_type.fallback_group || [];
	let fk_fb_levels = by_type.fallback_level || [];
	let fk_tunnels = by_type.tunnel || [];
	let fk_tunnel_peers = by_type.tunnel_peer || [];

	// Pre-assign sanitized section names so all cross-references can be rewritten consistently.
	for (let sec in fk_sections) {
		let old_name = option(sec, ".name", "");
		let new_name = claim_id(ctx.taken_ids, old_name, "section");
		ctx.section_name_map[old_name] = new_name;
		let lbl = section_label(sec);
		if (lbl != "")
			ctx.section_label_to_new[lbl] = new_name;
		if (new_name != old_name) {
			push(ctx.changes, tr(lang,
				"Section ID '" + old_name + "' sanitized to '" + new_name + "' for RouteX identifier rules.",
				"Идентификатор секции '" + old_name + "' приведён к '" + new_name + "' по правилам RouteX."));
		}
	}

	let map_section_ref = (ref) => {
		ref = trim(as_string(ref));
		if (ref == "")
			return "";
		return ctx.section_name_map[ref] || ref;
	};

	// Output RouteX model buckets
	let out_settings = {
		".name": "settings",
		".type": "settings",
		config_version: TARGET_ROUTEX_VERSION,
		applied_migrations: [ ...TARGET_APPLIED_MIGRATIONS ]
	};
	let out_catalog_subs = [];
	let out_sub_filters = [];
	let out_catalog_tunnels = [];
	let out_sections = [];
	let out_urltests = [];
	let out_priority_groups = [];
	let out_priority_levels = [];
	let out_servers = [];

	// ---------------------------------------------------------------- 1. Settings

	let dns_res = convert_dns_server_list(
		list_value(fk_settings, "dns_server"),
		tr(lang, "Settings DNS", "Настройки DNS"),
		ctx,
		false
	);
	if (dns_res.ok && length(dns_res.servers) > 0) {
		out_settings.dns_type = dns_res.dns_type;
		out_settings.dns_server = dns_res.servers;
	}
	else {
		out_settings.dns_type = "udp";
		out_settings.dns_server = [ "77.88.8.8" ];
		if (length(list_value(fk_settings, "dns_server")) > 0) {
			push(ctx.warnings, tr(lang,
				"Settings DNS: fell back to UDP 77.88.8.8 because no Forkop main DNS URI was compatible with RouteX.",
				"Настройки DNS: применён резервный UDP 77.88.8.8, так как ни один основной DNS URI из Forkop не совместим с RouteX."));
		}
	}

	// Bootstrap DNS: RouteX always uses UDP IP[:port]
	let boot_servers = [];
	for (let raw in list_value(fk_settings, "bootstrap_dns_server")) {
		let p = parse_forkop_dns_uri(raw);
		if (p.host != null && p.host != "" && p.is_ip) {
			if (p.scheme != "udp") {
				push(ctx.warnings, tr(lang,
					"Settings Bootstrap DNS: '" + raw + "' converted to UDP IP '" + p.host + "' (RouteX bootstrap DNS uses UDP).",
					"Настройки Bootstrap DNS: '" + raw + "' преобразован в UDP IP '" + p.host + "' (Bootstrap DNS в RouteX использует UDP)."));
			}
			let is_v6 = index(p.host, ":") >= 0;
			let val = (p.scheme == "udp" && p.port != "" && p.port != "53")
				? ((is_v6 ? ("[" + p.host + "]") : p.host) + ":" + p.port)
				: p.host;
			push_unique(boot_servers, val);
		}
		else {
			push(ctx.warnings, tr(lang,
				"Settings Bootstrap DNS: skipped non-IP or invalid entry '" + raw + "'.",
				"Настройки Bootstrap DNS: пропущена некорректная или не-IP запись '" + raw + "'."));
		}
	}
	if (length(boot_servers) == 0)
		boot_servers = [ "77.88.8.8" ];
	out_settings.bootstrap_dns_server = boot_servers;

	// RouteX DNS failover defaults (used when >1 DNS server)
	out_settings.dns_check_interval = "10s";
	out_settings.dns_recovery_check_interval = "60s";
	out_settings.dns_check_timeout = "2s";
	out_settings.dns_failure_threshold = "3";
	out_settings.dns_recovery_threshold = "3";

	let fk_dns_timeout = trim(option(fk_settings, "dns_timeout", ""));
	if (fk_dns_timeout != "" && fk_dns_timeout != "10s") {
		push(ctx.changes, tr(lang,
			"Settings: Forkop dns_timeout='" + fk_dns_timeout + "' has no direct sing-box equivalent in RouteX; using RouteX DNS health-check failover.",
			"Настройки: параметр Forkop dns_timeout='" + fk_dns_timeout + "' не имеет прямого аналога в RouteX; используется мониторинг DNS-серверов RouteX."));
	}

	out_settings.dns_rewrite_ttl = option(fk_settings, "dns_rewrite_ttl", "60") || "60";
	let dns_strategy = option(fk_settings, "dns_strategy", "prefer_ipv4") || "prefer_ipv4";
	if (!(dns_strategy in [ "prefer_ipv4", "ipv4_only", "prefer_ipv6", "ipv6_only" ]))
		dns_strategy = "prefer_ipv4";
	out_settings.dns_strategy = dns_strategy;
	out_settings.disable_ipv6_probes = "1";

	if (bool_option(fk_settings, "dns_detour_enabled", false)) {
		let det = map_section_ref(option(fk_settings, "dns_detour_section", ""));
		if (det != "") {
			out_settings.dns_detour_enabled = "1";
			out_settings.dns_detour_section = det;
		}
		else {
			out_settings.dns_detour_enabled = "0";
		}
	}
	else {
		out_settings.dns_detour_enabled = "0";
	}

	let unmatched_dns_mode = option(fk_settings, "unmatched_dns_mode", "forkop");
	out_settings.dont_touch_dhcp = unmatched_dns_mode == "router" ? "1" : "0";
	if (unmatched_dns_mode == "router") {
		push(ctx.changes, tr(lang,
			"Settings: unmatched_dns_mode='router' -> dont_touch_dhcp='1'.",
			"Настройки: unmatched_dns_mode='router' -> dont_touch_dhcp='1'."));
	}

	let static_hosts_text = trim(option(fk_settings, "static_hosts_text", ""));
	if (static_hosts_text != "") {
		push(ctx.warnings, tr(lang,
			"Settings: 'static_hosts_text' is not managed inside RouteX UCI; add these host records to /etc/hosts or LuCI Network -> DHCP and DNS -> Hostnames.",
			"Настройки: 'static_hosts_text' не хранится в UCI RouteX; перенесите эти статические DNS-записи в /etc/hosts или LuCI Сеть -> DHCP и DNS -> Имена хостов."));
	}

	let src_ifaces = list_value(fk_settings, "source_network_interfaces");
	out_settings.source_network_interfaces = length(src_ifaces) > 0 ? src_ifaces : [ "br-lan" ];

	// routing_excluded_ips -> Alice Mode (deny)
	let excl_ips = [];
	for (let token in words_value(fk_settings, "routing_excluded_ips")) {
		if (token == "@system")
			continue; // Router-origin is disabled by default in RouteX
		if (core_ip.valid_ip_or_cidr(token))
			push_unique(excl_ips, token);
		else {
			push(ctx.warnings, tr(lang,
				"Settings: skipped invalid routing_excluded_ips entry '" + token + "'.",
				"Настройки: пропущена некорректная запись routing_excluded_ips '" + token + "'."));
		}
	}
	if (length(excl_ips) > 0) {
		out_settings.alice_mode_enabled = "1";
		out_settings.alice_list_mode = "deny";
		out_settings.alice_dashboard_enabled = "1";
		out_settings.alice_ips = excl_ips;
		push(ctx.changes, tr(lang,
			"Settings: routing_excluded_ips (" + join(", ", excl_ips) + ") -> RouteX Alice Mode (list_mode='deny').",
			"Настройки: routing_excluded_ips (" + join(", ", excl_ips) + ") -> режим Alice Mode в RouteX (alice_list_mode='deny')."));
	}
	else {
		out_settings.alice_mode_enabled = "0";
		out_settings.alice_list_mode = "allow";
		out_settings.alice_dashboard_enabled = "1";
	}

	if (bool_option(fk_settings, "enable_output_network_interface", false) && trim(option(fk_settings, "output_network_interface", "")) != "") {
		out_settings.enable_output_network_interface = "1";
		out_settings.output_network_interface = trim(option(fk_settings, "output_network_interface", ""));
	}
	else {
		out_settings.enable_output_network_interface = "0";
	}

	if (bool_option(fk_settings, "enable_badwan_interface_monitoring", false)) {
		out_settings.enable_badwan_interface_monitoring = "1";
		let bw_ifaces = list_value(fk_settings, "badwan_monitored_interfaces");
		if (length(bw_ifaces) > 0)
			out_settings.badwan_monitored_interfaces = bw_ifaces;
		let bw_delay = trim(option(fk_settings, "badwan_reload_delay", ""));
		if (bw_delay != "")
			out_settings.badwan_reload_delay = bw_delay;
	}
	else {
		out_settings.enable_badwan_interface_monitoring = "0";
	}

	let svc_listen = trim(option(fk_settings, "service_listen_address", ""));
	if (svc_listen != "")
		out_settings.service_listen_address = svc_listen;

	out_settings.disable_quic = bool_option(fk_settings, "disable_quic", false) ? "1" : "0";
	out_settings.exclude_bittorrent = bool_option(fk_settings, "bittorrent_direct", false) ? "1" : "0";
	out_settings.exclude_wifi_calling = "1";
	out_settings.exclude_ntp = "1";
	out_settings.list_update_enabled = bool_option(fk_settings, "list_update_enabled", true) ? "1" : "0";
	out_settings.update_interval = option(fk_settings, "update_interval", "1d") || "1d";
	out_settings.component_update_check_enabled = "1";
	out_settings.component_update_check_interval = "1d";
	out_settings.latency_test_url = option(fk_settings, "latency_test_url", "https://www.gstatic.com/generate_204") || "https://www.gstatic.com/generate_204";

	if (bool_option(fk_settings, "download_lists_via_proxy", false)) {
		let dl_sec = map_section_ref(option(fk_settings, "download_lists_via_proxy_section", ""));
		if (dl_sec != "") {
			out_settings.download_lists_via_proxy = "1";
			out_settings.download_lists_via_proxy_section = dl_sec;
		}
		else {
			out_settings.download_lists_via_proxy = "0";
		}
	}
	else {
		out_settings.download_lists_via_proxy = "0";
	}
	out_settings.download_components_via_proxy = "0";

	if (bool_option(fk_settings, "warp_profiles_via_proxy", false)) {
		push(ctx.warnings, tr(lang,
			"Settings: 'warp_profiles_via_proxy' is specific to Forkop built-in WARP tunnels and has no counterpart in RouteX.",
			"Настройки: параметр 'warp_profiles_via_proxy' относится к встроенным WARP-туннелям Forkop и не используется в RouteX."));
	}

	// Clash API / YACD settings
	let yacd_secret = trim(option(fk_settings, "yacd_secret_key", ""));
	if (yacd_secret != "")
		out_settings.clash_api_secret = yacd_secret;
	if (bool_option(fk_settings, "enable_yacd", false)) {
		if (yacd_secret != "") {
			out_settings.clash_api_lan_enabled = "1";
			push(ctx.changes, tr(lang,
				"Settings: enable_yacd + yacd_secret_key -> clash_api_lan_enabled='1' with clash_api_secret (RouteX provides a built-in LuCI Dashboard instead of downloading YACD).",
				"Настройки: enable_yacd + yacd_secret_key -> clash_api_lan_enabled='1' и clash_api_secret (в RouteX используется встроенный LuCI Dashboard вместо внешнего YACD)."));
		}
		else {
			push(ctx.warnings, tr(lang,
				"Settings: enable_yacd was enabled without yacd_secret_key; RouteX keeps Clash API bound to loopback (127.0.0.1:9090) unless a Clash API secret is set.",
				"Настройки: enable_yacd был включён без yacd_secret_key; RouteX оставляет Clash API на loopback (127.0.0.1:9090), пока не задан секретный ключ."));
		}
		if (bool_option(fk_settings, "enable_yacd_wan_access", false)) {
			push(ctx.warnings, tr(lang,
				"Settings: 'enable_yacd_wan_access' is not supported in RouteX for security reasons (Clash API is restricted to loopback or LAN).",
				"Настройки: параметр 'enable_yacd_wan_access' не поддерживается в RouteX по соображениям безопасности (Clash API доступен только на loopback или LAN)."));
		}
	}

	out_settings.core_engine = "sing-box";
	out_settings.config_path = option(fk_settings, "config_path", "/etc/sing-box/config.json") || "/etc/sing-box/config.json";
	out_settings.cache_path = option(fk_settings, "cache_path", "/tmp/sing-box/cache.db") || "/tmp/sing-box/cache.db";
	out_settings.log_level = option(fk_settings, "log_level", "warn") || "warn";
	out_settings.shutdown_correctly = "0";
	out_settings.doctor_boot_mode = "disabled";

	// ---------------------------------------------------------------- 2. Sections + children

	let sub_counter = 0;
	let flt_counter = 0;
	let tun_counter = 0;
	let router_origin_assigned = false;

	for (let fk_sec in fk_sections) {
		let old_name = option(fk_sec, ".name", "");
		let new_name = ctx.section_name_map[old_name];
		let lbl = section_label(fk_sec);
		let enabled = bool_option(fk_sec, "enabled", true);
		let action = option(fk_sec, "action", "connection");
		let is_dns = action == "dns";

		if (!(action in [ "connection", "bypass", "block", "dns" ])) {
			push(ctx.unsupported, tr(lang,
				"Section '" + lbl + "': unsupported action '" + action + "' — skipped.",
				"Секция '" + lbl + "': неподдерживаемое действие '" + action + "' — пропущена."));
			ctx.disabled_sections[new_name] = true;
			continue;
		}

		let out_sec = {
			".name": new_name,
			".type": "section",
			label: lbl,
			enabled: enabled ? "1" : "0",
			action
		};

		// Destinations -> domain + ip_cidr
		let dest_text = option(fk_sec, "destinations", "");
		if (trim(dest_text) != "") {
			let parsed_dest = parse_destinations_text(dest_text);
			if (length(parsed_dest.domains) > 0)
				out_sec.domain = join("\n", parsed_dest.domains);
			if (length(parsed_dest.ips) > 0) {
				if (is_dns) {
					push(ctx.warnings, tr(lang,
						"DNS section '" + lbl + "': IP/CIDR destinations (" + join(", ", parsed_dest.ips) + ") are ignored for DNS rules in RouteX.",
						"DNS-секция '" + lbl + "': IP/CIDR-адреса (" + join(", ", parsed_dest.ips) + ") не применяются для DNS-правил в RouteX."));
				}
				else {
					out_sec.ip_cidr = parsed_dest.ips;
				}
			}
			if (length(parsed_dest.invalid) > 0) {
				push(ctx.warnings, tr(lang,
					"Section '" + lbl + "': skipped invalid destination entries: " + join(", ", parsed_dest.invalid) + ".",
					"Секция '" + lbl + "': пропущены некорректные записи назначений: " + join(", ", parsed_dest.invalid) + "."));
			}
		}

		// Ports
		let ports = list_value(fk_sec, "ports");
		if (length(ports) > 0) {
			if (is_dns) {
				push(ctx.warnings, tr(lang,
					"DNS section '" + lbl + "': port conditions are not supported on DNS rules and were omitted.",
					"DNS-секция '" + lbl + "': условия по портам не поддерживаются для DNS-правил и были пропущены."));
			}
			else {
				let valid_ports = [];
				for (let p in ports) {
					let norm = rule_config.normalize_port_condition_value(p);
					if (norm != null)
						push_unique(valid_ports, norm);
				}
				if (length(valid_ports) > 0)
					out_sec.ports = valid_ports;
			}
		}

		// Devices (fully_routed_ips + @system)
		let dev_ips = [];
		let has_system_device = false;
		for (let entry in list_value(fk_sec, "fully_routed_ips")) {
			entry = trim(as_string(entry));
			if (entry == "@system")
				has_system_device = true;
			else if (core_ip.valid_ip_or_cidr(entry))
				push_unique(dev_ips, entry);
			else if (entry != "") {
				push(ctx.warnings, tr(lang,
					"Section '" + lbl + "': skipped invalid device address '" + entry + "'.",
					"Секция '" + lbl + "': пропущен некорректный адрес устройства '" + entry + "'."));
			}
		}
		if (length(dev_ips) > 0)
			out_sec.fully_routed_ips = dev_ips;

		if (has_system_device) {
			if (action == "connection" && enabled && !router_origin_assigned) {
				out_settings.router_origin_enabled = "1";
				out_settings.router_origin_section = new_name;
				router_origin_assigned = true;
				push(ctx.changes, tr(lang,
					"Section '" + lbl + "': '@system' device matcher -> RouteX router_origin_enabled='1', router_origin_section='" + new_name + "'.",
					"Секция '" + lbl + "': устройство '@system' -> router_origin_enabled='1', router_origin_section='" + new_name + "' в RouteX."));
			}
			else {
				push(ctx.warnings, tr(lang,
					"Section '" + lbl + "': '@system' router-traffic matcher could not be mapped (RouteX supports router-origin routing on a single enabled Connection section).",
					"Секция '" + lbl + "': правило для трафика роутера '@system' не удалось перенести (RouteX поддерживает маршрутизацию трафика роутера только для одной активной секции типа Connection)."));
			}
		}

		// Community lists & rule sets
		let out_comm = [];
		let out_rs = [];
		let out_rs_sub = [];
		let out_plain = [];

		for (let name in list_value(fk_sec, "community_lists"))
			map_community_list(name, is_dns, out_comm, out_rs, out_rs_sub, ctx, lbl);

		let process_ruleset_list = (items, with_subnets) => {
			for (let ref in items) {
				ref = trim(as_string(ref));
				if (ref == "")
					continue;
				if (COMMUNITY_DIRECT_MAP[ref] != null || COMMUNITY_FORKOP_ONLY[ref] != null) {
					map_community_list(ref, is_dns, out_comm, out_rs, out_rs_sub, ctx, lbl);
					continue;
				}
				let ext = file_ext_lower(ref);
				if (substr(ref, 0, 1) == "/") {
					if (ext == "srs" || ext == "json") {
						if (with_subnets && !is_dns)
							push_unique(out_rs_sub, ref);
						else
							push_unique(out_rs, ref);
					}
					else if (ext == "lst") {
						push_unique(out_plain, ref);
						push(ctx.changes, tr(lang,
							"Section '" + lbl + "': local list '" + ref + "' moved to domain_ip_lists.",
							"Секция '" + lbl + "': локальный список '" + ref + "' перенесён в domain_ip_lists."));
					}
					else {
						push(ctx.warnings, tr(lang,
							"Section '" + lbl + "': local rule-set '" + ref + "' has unsupported extension for RouteX (expected .srs, .json, or .lst); skipped.",
							"Секция '" + lbl + "': локальный rule-set '" + ref + "' имеет неподдерживаемое в RouteX расширение (ожидается .srs, .json или .lst) — пропущен."));
					}
				}
				else if (substr(ref, 0, 7) == "http://" || substr(ref, 0, 8) == "https://") {
					if (ext == "lst" || ext == "txt") {
						push_unique(out_plain, ref);
						push(ctx.changes, tr(lang,
							"Section '" + lbl + "': remote plain list '" + ref + "' moved to domain_ip_lists.",
							"Секция '" + lbl + "': удалённый текстовый список '" + ref + "' перенесён в domain_ip_lists."));
					}
					else if (with_subnets && !is_dns) {
						push_unique(out_rs_sub, ref);
					}
					else {
						push_unique(out_rs, ref);
					}
				}
				else {
					push(ctx.warnings, tr(lang,
						"Section '" + lbl + "': unsupported rule-set reference '" + ref + "' was skipped.",
						"Секция '" + lbl + "': неподдерживаемая ссылка rule-set '" + ref + "' пропущена."));
				}
			}
		};

		process_ruleset_list(list_value(fk_sec, "rule_set"), false);
		process_ruleset_list(list_value(fk_sec, "rule_set_with_subnets"), true);

		if (length(out_comm) > 0)
			out_sec.community_lists = out_comm;
		if (length(out_rs) > 0)
			out_sec.rule_set = out_rs;
		if (length(out_rs_sub) > 0)
			out_sec.rule_set_with_subnets = out_rs_sub;
		if (length(out_plain) > 0)
			out_sec.domain_ip_lists = out_plain;

		// DNS action section specifics
		if (is_dns) {
			let sec_dns = convert_dns_server_list(
				list_value(fk_sec, "dns_server"),
				tr(lang, "DNS section '" + lbl + "'", "DNS-секция '" + lbl + "'"),
				ctx,
				true
			);
			if (sec_dns.ok && length(sec_dns.servers) > 0) {
				out_sec.dns_type = sec_dns.dns_type;
				out_sec.dns_server = sec_dns.servers[0];
			}
			else {
				out_sec.enabled = "0";
				ctx.disabled_sections[new_name] = true;
				push(ctx.warnings, tr(lang,
					"DNS section '" + lbl + "': disabled because no RouteX-compatible DNS server remained.",
					"DNS-секция '" + lbl + "': отключена, так как не осталось совместимого с RouteX DNS-сервера."));
			}
			if (bool_option(fk_sec, "dns_detour_enabled", false)) {
				let target = map_section_ref(option(fk_sec, "dns_detour_section", ""));
				if (target != "" && target != new_name) {
					out_sec.dns_detour_enabled = "1";
					out_sec.dns_detour_section = target;
				}
			}
			else {
				out_sec.dns_detour_enabled = "0";
			}
		}

		// Connection section specifics: links, subscriptions, interfaces, JSON outbounds, tunnels, cascades, groups
		if (action == "connection") {
			let cascade_targets = [];
			let has_non_cascaded_link_or_sub = false;
			let usable_sources = 0;

			// A. Manual connection_link items
			let owned_links = filter(fk_links, (item) => option(item, "section", "") == old_name);
			sort(owned_links, order_sort);
			let selector_links = [];
			let json_outbounds = [];
			let taken_json_tags = {};

			// Pre-populate existing outbound_jsons tags
			for (let raw_json in list_value(fk_sec, "outbound_jsons")) {
				let obj = null;
				try { obj = json(raw_json); } catch (e) { obj = null; }
				if (type(obj) == "object" && trim(as_string(obj.tag)) != "")
					taken_json_tags[trim(as_string(obj.tag))] = true;
			}

			for (let link_item in owned_links) {
				let uri = trim(option(link_item, "uri", ""));
				let link_name = trim(option(link_item, "name", ""));
				let detour = map_section_ref(option(link_item, "detour_section", ""));
				if (uri == "")
					continue;

				let scheme = core_url.scheme(uri);
				if (scheme == "socks5h") {
					uri = "socks5://" + substr(uri, 10);
					scheme = "socks5";
				}

				if (ROUTEX_LINK_SCHEMES[scheme]) {
					let final_uri = uri;
					if (link_name != "") {
						let cur_frag = trim(core_url.fragment(uri));
						if (cur_frag != link_name)
							final_uri = core_url.strip_fragment(uri) + "#" + url_encode_fragment(link_name);
					}
					push(selector_links, final_uri);
					usable_sources++;
					if (detour != "")
						push_unique(cascade_targets, detour);
					else
						has_non_cascaded_link_or_sub = true;
				}
				else if (scheme == "http" || scheme == "https") {
					let base_tag = link_name || core_url.fragment(uri) || "HTTP proxy";
					let tag_name = base_tag;
					for (let n = 2; taken_json_tags[tag_name]; n++)
						tag_name = base_tag + " #" + n;
					let ob = http_link_to_outbound_json(uri, tag_name);
					if (ob != null) {
						if (detour != "")
							ob.detour = detour + "-out";
						taken_json_tags[tag_name] = true;
						push(json_outbounds, sprintf("%J", ob));
						usable_sources++;
						push(ctx.changes, tr(lang,
							"Section '" + lbl + "': HTTP/HTTPS link '" + tag_name + "' converted to JSON outbound.",
							"Секция '" + lbl + "': HTTP/HTTPS-ссылка '" + tag_name + "' преобразована в JSON outbound."));
					}
					else {
						push(ctx.warnings, tr(lang,
							"Section '" + lbl + "': HTTP/HTTPS link '" + base_tag + "' could not be converted; skipped.",
							"Секция '" + lbl + "': HTTP/HTTPS-ссылка '" + base_tag + "' не удалось преобразовать — пропущена."));
					}
				}
				else {
					push(ctx.unsupported, tr(lang,
						"Section '" + lbl + "': manual link '" + (link_name || scheme + "://...") + "' uses scheme '" + scheme + "://' which RouteX link parser does not support — skipped (you may add it as a JSON outbound).",
						"Секция '" + lbl + "': ссылка '" + (link_name || scheme + "://...") + "' использует схему '" + scheme + "://', не поддерживаемую парсером ссылок RouteX — пропущена (при необходимости добавьте как JSON outbound)."));
				}
			}

			// B. Subscriptions (subscription_url -> catalog_subscription + optional subscription_filter)
			let owned_subs = filter(fk_subs, (item) => option(item, "section", "") == old_name);
			let sub_refs = [];
			let sec_sub_idx = 0;

			for (let fk_sub in owned_subs) {
				let sub_url = trim(option(fk_sub, "url", ""));
				if (sub_url == "")
					continue;
				if (!(substr(sub_url, 0, 7) == "http://" || substr(sub_url, 0, 8) == "https://")) {
					push(ctx.unsupported, tr(lang,
						"Section '" + lbl + "': local subscription source '" + sub_url + "' is not supported by RouteX (only http:// and https:// URLs are supported) — skipped.",
						"Секция '" + lbl + "': локальный файл подписки '" + sub_url + "' не поддерживается в RouteX (только http:// и https://) — пропущен."));
					continue;
				}

				sec_sub_idx++;
				sub_counter++;
				let sub_id = claim_id(ctx.taken_ids, "sub_" + sub_counter, "sub");
				let sub_tag = trim(option(fk_sub, "tag", ""));
				let sub_label = sub_tag != "" ? sub_tag : (length(owned_subs) > 1 ? (lbl + " #" + sec_sub_idx) : lbl);

				let cat_sub = {
					".name": sub_id,
					".type": "catalog_subscription",
					label: sub_label,
					url: sub_url,
					subscription_update_enabled: bool_option(fk_sub, "subscription_update_enabled", true) ? "1" : "0",
					subscription_update_interval: option(fk_sub, "subscription_update_interval", "1h") || "1h",
					show_dashboard_metadata: "1",
					include_urltest_groups: "1",
					hide_urltest_group_outbounds: "1",
					hide_detour_outbounds: "1"
				};

				if (bool_option(fk_sub, "download_via_proxy_enabled", false)) {
					let dl_target = map_section_ref(option(fk_sub, "download_via_proxy_section", ""));
					if (dl_target != "" && dl_target != new_name) {
						cat_sub.download_via_proxy_enabled = "1";
						cat_sub.download_via_proxy_section = dl_target;
					}
					else {
						cat_sub.download_via_proxy_enabled = "0";
					}
				}
				else {
					cat_sub.download_via_proxy_enabled = "0";
				}

				// Parse Forkop list header 'Name: Value'
				let has_ua = false;
				let has_hwid = false;
				let has_device_hdr = false;
				let unknown_headers = [];
				for (let hdr in list_value(fk_sub, "header")) {
					let colon = index(hdr, ":");
					if (colon <= 0)
						continue;
					let hname = lc(trim(substr(hdr, 0, colon)));
					let hval = trim(substr(hdr, colon + 1));
					if (hval == "")
						continue;
					if (hname == "user-agent") {
						has_ua = true;
						cat_sub.auto_user_agent = "0";
						cat_sub.user_agent = hval;
					}
					else if (hname == "x-hwid") {
						has_hwid = true;
						cat_sub.auto_hwid = "0";
						cat_sub.hwid = hval;
					}
					else if (hname == "x-device-os") {
						has_device_hdr = true;
						cat_sub.device_os = hval;
					}
					else if (hname == "x-ver-os") {
						has_device_hdr = true;
						cat_sub.ver_os = hval;
					}
					else if (hname == "x-device-model") {
						has_device_hdr = true;
						cat_sub.device_model = hval;
					}
					else if (hname == "x-device-locale") {
						has_device_hdr = true;
						cat_sub.device_locale = hval;
					}
					else if (hname == "x-app-version") {
						has_device_hdr = true;
						cat_sub.app_version = hval;
					}
					else if (hname == "accept-language") {
						has_device_hdr = true;
						cat_sub.accept_language = hval;
					}
					else {
						push(unknown_headers, trim(substr(hdr, 0, colon)));
					}
				}
				if (!has_ua)
					cat_sub.auto_user_agent = "1";
				if (!has_hwid)
					cat_sub.auto_hwid = "1";
				cat_sub.custom_device_headers = has_device_hdr ? "1" : "0";
				if (length(unknown_headers) > 0) {
					push(ctx.warnings, tr(lang,
						"Subscription '" + sub_label + "' in section '" + lbl + "': custom HTTP headers are not supported in RouteX and were omitted: " + join(", ", unknown_headers) + ".",
						"Подписка '" + sub_label + "' в секции '" + lbl + "': произвольные HTTP-заголовки не поддерживаются в RouteX и были пропущены: " + join(", ", unknown_headers) + "."));
				}

				// Overrides
				let ov_prefix = option(fk_sub, "override_prefix", "");
				if (ov_prefix != "") {
					cat_sub.prefix_nodes = "1";
					cat_sub.node_prefix = trim(ov_prefix);
				}
				else {
					cat_sub.prefix_nodes = "0";
				}
				if (option(fk_sub, "override_suffix", "") != "") {
					push(ctx.warnings, tr(lang,
						"Subscription '" + sub_label + "' in section '" + lbl + "': 'override_suffix' is not supported in RouteX.",
						"Подписка '" + sub_label + "' в секции '" + lbl + "': параметр 'override_suffix' не поддерживается в RouteX."));
				}
				if (length(list_value(fk_sub, "override_rename")) > 0) {
					push(ctx.warnings, tr(lang,
						"Subscription '" + sub_label + "' in section '" + lbl + "': 'override_rename' rules are not supported in RouteX.",
						"Подписка '" + sub_label + "' в секции '" + lbl + "': правила переименования 'override_rename' не поддерживаются в RouteX."));
				}
				if (trim(option(fk_sub, "override_patch", "")) != "") {
					push(ctx.warnings, tr(lang,
						"Subscription '" + sub_label + "' in section '" + lbl + "': 'override_patch' JSON patch is not supported in RouteX.",
						"Подписка '" + sub_label + "' в секции '" + lbl + "': JSON-патч 'override_patch' не поддерживается в RouteX."));
				}

				push(out_catalog_subs, cat_sub);

				// Subscription exclude_types -> catalog subscription_filter
				let excl_protos = split_filter_protocols(
					list_value(fk_sub, "exclude_types"),
					tr(lang, "Subscription '" + sub_label + "'", "Подписка '" + sub_label + "'"),
					ctx
				);
				let ref_str = sub_id + ":all";
				if (length(excl_protos) > 0) {
					flt_counter++;
					let flt_id = claim_id(ctx.taken_ids, "flt_" + flt_counter, "flt");
					push(out_sub_filters, {
						".name": flt_id,
						".type": "subscription_filter",
						label: sub_label + " (exclude types)",
						filter_mode: "exclude",
						detect_server_country: "flag_emoji",
						exclude_proxy_parameters: "1",
						exclude_protocols: excl_protos
					});
					ref_str = sub_id + ":" + flt_id;
				}
				push(sub_refs, ref_str);
				usable_sources++;

				let sub_detour = map_section_ref(option(fk_sub, "detour_section", ""));
				if (sub_detour != "")
					push_unique(cascade_targets, sub_detour);
				else
					has_non_cascaded_link_or_sub = true;
			}

			// C. OS Interfaces (section_interface -> catalog_tunnel)
			let owned_ifaces = filter(fk_ifaces, (item) => option(item, "section", "") == old_name);
			let tun_refs = [];
			for (let fk_if in owned_ifaces) {
				let if_name = trim(option(fk_if, "name", ""));
				if (if_name == "")
					continue;
				tun_counter++;
				let tun_id = claim_id(ctx.taken_ids, "tun_" + tun_counter, "tun");
				let disp = trim(option(fk_if, "display_name", "")) || if_name;
				let cat_tun = {
					".name": tun_id,
					".type": "catalog_tunnel",
					label: disp,
					name: if_name,
					domain_resolver_enabled: bool_option(fk_if, "domain_resolver_enabled", false) ? "1" : "0",
					domain_resolver_dns_type: "udp",
					domain_resolver_dns_server: "8.8.8.8"
				};
				if (bool_option(fk_if, "domain_resolver_enabled", false)) {
					let if_dns = convert_dns_server_list(
						list_value(fk_if, "domain_resolver_dns_server"),
						tr(lang, "Interface '" + disp + "' in section '" + lbl + "'", "Интерфейс '" + disp + "' в секции '" + lbl + "'"),
						ctx,
						true
					);
					if (if_dns.ok && length(if_dns.servers) > 0) {
						cat_tun.domain_resolver_dns_type = if_dns.dns_type;
						cat_tun.domain_resolver_dns_server = if_dns.servers[0];
					}
					if (bool_option(fk_if, "domain_resolver_dns_detour_enabled", false)) {
						push(ctx.warnings, tr(lang,
							"Interface '" + disp + "' in section '" + lbl + "': per-interface DNS detour is not supported in RouteX.",
							"Интерфейс '" + disp + "' в секции '" + lbl + "': DNS detour для отдельного интерфейса не поддерживается в RouteX."));
					}
				}
				push(out_catalog_tunnels, cat_tun);
				push(tun_refs, tun_id);
				usable_sources++;
			}

			// D. JSON Outbounds (outbound_jsons)
			let raw_jsons = list_value(fk_sec, "outbound_jsons");
			for (let i = 0; i < length(raw_jsons); i++) {
				let raw = raw_jsons[i];
				let obj = null;
				try { obj = json(raw); } catch (e) { obj = null; }
				if (type(obj) != "object" || type(obj.type) != "string" || trim(obj.type) == "") {
					push(ctx.warnings, tr(lang,
						"Section '" + lbl + "': skipped malformed JSON outbound #" + (i + 1) + ".",
						"Секция '" + lbl + "': пропущен некорректный JSON outbound #" + (i + 1) + "."));
					continue;
				}
				if (trim(as_string(obj.tag)) == "") {
					let gen_tag = "JSON outbound " + (i + 1);
					for (let n = 2; taken_json_tags[gen_tag]; n++)
						gen_tag = "JSON outbound " + (i + 1) + " #" + n;
					obj.tag = gen_tag;
					taken_json_tags[gen_tag] = true;
				}
				// Rewrite Forkop section detour reference (section name or label) to RouteX '<section>-out'
				if (type(obj.detour) == "string" && obj.detour != "") {
					let mapped_det = ctx.section_name_map[obj.detour] || ctx.section_label_to_new[obj.detour];
					if (mapped_det != null) {
						obj.detour = mapped_det + "-out";
						push(ctx.changes, tr(lang,
							"Section '" + lbl + "': JSON outbound '" + obj.tag + "' detour rewritten to '" + obj.detour + "'.",
							"Секция '" + lbl + "': detour в JSON outbound '" + obj.tag + "' переписан на '" + obj.detour + "'."));
					}
				}
				push(json_outbounds, sprintf("%J", obj));
				usable_sources++;
			}

			// E. Native Forkop 2.0.0 tunnels (wireguard, amneziawg, warp, tailscale, openvpn-client, openconnect, json)
			let owned_tunnels = filter(fk_tunnels, (item) => option(item, "section", "") == old_name);
			sort(owned_tunnels, order_sort);
			for (let fk_tun in owned_tunnels) {
				let kind = lc(trim(option(fk_tun, "kind", "wireguard")));
				let tname = trim(option(fk_tun, "name", "")) || option(fk_tun, ".name", "");
				if (kind == "wireguard" || kind == "amneziawg") {
					push(ctx.unsupported, tr(lang,
						"Section '" + lbl + "': Forkop built-in " + kind + " tunnel '" + tname + "' relies on sing-box-forkop endpoints and cannot be imported directly. Configure it as an OpenWrt network interface and attach it in RouteX Tunnels.",
						"Секция '" + lbl + "': встроенный туннель Forkop (" + kind + ") '" + tname + "' использует sing-box-forkop endpoints и не переносится напрямую. Настройте интерфейс в OpenWrt и подключите его в разделе «Туннели» RouteX."));
				}
				else {
					push(ctx.unsupported, tr(lang,
						"Section '" + lbl + "': Forkop built-in tunnel '" + tname + "' (kind: " + kind + ") relies on sing-box-forkop endpoints and has no direct equivalent in RouteX — skipped.",
						"Секция '" + lbl + "': встроенный туннель Forkop '" + tname + "' (тип: " + kind + ") зависит от endpoints ядра sing-box-forkop и не имеет прямого аналога в RouteX — пропущен."));
				}
			}

			// F. Per-item cascades -> section-level outbound_detour
			if (length(cascade_targets) == 1 && !has_non_cascaded_link_or_sub && cascade_targets[0] != new_name) {
				out_sec.outbound_detour_enabled = "1";
				out_sec.outbound_detour_section = cascade_targets[0];
				push(ctx.changes, tr(lang,
					"Section '" + lbl + "': item cascade -> section outbound_detour_section='" + cascade_targets[0] + "'.",
					"Секция '" + lbl + "': каскад элементов -> outbound_detour_section='" + cascade_targets[0] + "' на уровне секции."));
			}
			else if (length(cascade_targets) > 0) {
				out_sec.outbound_detour_enabled = "0";
				push(ctx.warnings, tr(lang,
					"Section '" + lbl + "': Forkop configured per-item cascade (" + join(", ", cascade_targets) + ") on only some items or with multiple targets; RouteX cascades apply to the whole section, so cascade was left disabled for safety — review in LuCI.",
					"Секция '" + lbl + "': в Forkop каскад (" + join(", ", cascade_targets) + ") задан выборочно или с разными целями; в RouteX каскад применяется ко всей секции, поэтому каскад оставлен выключенным для безопасности — проверьте в LuCI."));
			}
			else {
				out_sec.outbound_detour_enabled = "0";
			}

			if (length(selector_links) > 0)
				out_sec.selector_proxy_links = selector_links;
			if (length(sub_refs) > 0)
				out_sec.subscription_refs = sub_refs;
			if (length(tun_refs) > 0)
				out_sec.tunnel_refs = tun_refs;
			if (length(json_outbounds) > 0)
				out_sec.outbound_jsons = json_outbounds;

			out_sec.dashboard_filter_mode = "disabled";
			out_sec.dashboard_detect_server_country = "flag_emoji";
			out_sec.sort_by_latency = "0";

			// If enabled connection section ended up with 0 usable outbounds, disable it safely
			if (enabled && usable_sources == 0) {
				out_sec.enabled = "0";
				ctx.disabled_sections[new_name] = true;
				push(ctx.warnings, tr(lang,
					"Section '" + lbl + "': disabled because no RouteX-compatible connection sources remained after migration (RouteX refuses to start an enabled empty Connection section).",
					"Секция '" + lbl + "': отключена, так как после миграции не осталось совместимых с RouteX источников подключения (RouteX не запускает активную пустую секцию Connection)."));
			}

			// G. URLTest groups
			let owned_urltests = filter(fk_urltests, (item) => option(item, "section", "") == old_name);
			for (let fk_ut in owned_urltests) {
				let ut_id = claim_id(ctx.taken_ids, option(fk_ut, ".name", ""), "urltest");
				let ut_name = trim(option(fk_ut, "name", "")) || ut_id;
				let fk_mode = option(fk_ut, "server_filter_mode", "all") || "all";
				let rx_mode = fk_mode == "all" ? "disabled" : fk_mode;
				if (!(rx_mode in [ "disabled", "include", "exclude", "mixed" ]))
					rx_mode = "disabled";

				let out_ut = {
					".name": ut_id,
					".type": "urltest",
					section: new_name,
					name: ut_name,
					check_interval: option(fk_ut, "check_interval", "3m") || "3m",
					tolerance: option(fk_ut, "tolerance", "50") || "50",
					testing_url: option(fk_ut, "testing_url", "https://www.gstatic.com/generate_204") || "https://www.gstatic.com/generate_204",
					idle_timeout: option(fk_ut, "idle_timeout", "30m") || "30m",
					interrupt_exist_connections: bool_option(fk_ut, "interrupt_exist_connections", false) ? "1" : "0",
					pin_dashboard: "1",
					filter_mode: rx_mode,
					detect_server_country: "flag_emoji"
				};

				let exp_status = trim(option(fk_ut, "expected_status", ""));
				if (exp_status != "" && exp_status != "*") {
					push(ctx.warnings, tr(lang,
						"URLTest '" + ut_name + "' in section '" + lbl + "': expected_status='" + exp_status + "' is not supported in RouteX.",
						"URLTest '" + ut_name + "' в секции '" + lbl + "': параметр expected_status='" + exp_status + "' не поддерживается в RouteX."));
				}

				let inc_ob = list_value(fk_ut, "include_outbounds");
				if (length(inc_ob) > 0)
					out_ut.include_outbounds = inc_ob;
				let exc_ob = list_value(fk_ut, "exclude_outbounds");
				if (length(exc_ob) > 0)
					out_ut.exclude_outbounds = exc_ob;

				let inc_rx_raw = list_value(fk_ut, "include_regex");
				let inc_rx = [];
				for (let p in inc_rx_raw) {
					let norm = normalize_regex_for_routex(p, "URLTest '" + ut_name + "'", ctx);
					if (norm != null)
						push(inc_rx, norm);
				}
				if (length(inc_rx) > 0)
					out_ut.include_regex = inc_rx;

				let exc_rx_raw = list_value(fk_ut, "exclude_regex");
				let exc_rx = [];
				for (let p in exc_rx_raw) {
					let norm = normalize_regex_for_routex(p, "URLTest '" + ut_name + "'", ctx);
					if (norm != null)
						push(exc_rx, norm);
				}
				if (length(exc_rx) > 0)
					out_ut.exclude_regex = exc_rx;

				let excl_protos = split_filter_protocols(list_value(fk_ut, "exclude_types"), "URLTest '" + ut_name + "'", ctx);
				if (length(excl_protos) > 0) {
					if (out_ut.filter_mode == "disabled")
						out_ut.filter_mode = "exclude";
					else if (out_ut.filter_mode == "include")
						out_ut.filter_mode = "mixed";
					out_ut.exclude_proxy_parameters = "1";
					out_ut.exclude_protocols = excl_protos;
				}

				push(out_urltests, out_ut);
			}

			// H. Fallback groups -> RouteX priority_group + priority_level
			let owned_fbg = filter(fk_fb_groups, (item) => option(item, "section", "") == old_name);
			for (let fk_pg in owned_fbg) {
				let old_pg_id = option(fk_pg, ".name", "");
				let new_pg_id = claim_id(ctx.taken_ids, old_pg_id, "priority_group");
				let pg_name = trim(option(fk_pg, "name", "")) || new_pg_id;

				let out_pg = {
					".name": new_pg_id,
					".type": "priority_group",
					section: new_name,
					name: pg_name,
					implementation: "watchdog",
					health_url: option(fk_pg, "health_check_url", "https://www.gstatic.com/generate_204") || "https://www.gstatic.com/generate_204",
					active_check_interval: "10s",
					check_timeout: option(fk_pg, "health_check_timeout", "5s") || "5s",
					recovery_check_interval: option(fk_pg, "health_check_interval", "5m") || "5m",
					pick_fastest: "0",
					switch_to_faster_same_priority: "0",
					interrupt_exist_connections: bool_option(fk_pg, "interrupt_exist_connections", false) ? "1" : "0",
					pin_dashboard: "1"
				};
				push(out_priority_groups, out_pg);
				push(ctx.changes, tr(lang,
					"Section '" + lbl + "': Forkop fallback_group '" + pg_name + "' -> RouteX priority_group (watchdog mode).",
					"Секция '" + lbl + "': fallback_group '" + pg_name + "' из Forkop -> priority_group RouteX (режим watchdog)."));

				let owned_levels = filter(fk_fb_levels, (lvl) => option(lvl, "group", "") == old_pg_id);
				sort(owned_levels, order_sort);
				for (let idx = 0; idx < length(owned_levels); idx++) {
					let fk_lvl = owned_levels[idx];
					let new_lvl_id = claim_id(ctx.taken_ids, option(fk_lvl, ".name", ""), "priority_level");
					let lvl_name = trim(option(fk_lvl, "name", "")) || ("Level " + (idx + 1));
					let fk_lmode = option(fk_lvl, "server_filter_mode", "include") || "include";

					let out_lvl = {
						".name": new_lvl_id,
						".type": "priority_level",
						group: new_pg_id,
						name: lvl_name,
						order: option(fk_lvl, "order", as_string(idx)) || as_string(idx)
					};

					if (fk_lmode == "direct") {
						out_lvl.direct = "1";
					}
					else {
						let rx_lmode = fk_lmode == "all" ? "disabled" : fk_lmode;
						if (!(rx_lmode in [ "disabled", "include", "exclude", "mixed" ]))
							rx_lmode = "include";
						out_lvl.filter_mode = rx_lmode;
						out_lvl.detect_server_country = "flag_emoji";

						let l_inc_ob = list_value(fk_lvl, "include_outbounds");
						if (length(l_inc_ob) > 0)
							out_lvl.include_outbounds = l_inc_ob;
						let l_exc_ob = list_value(fk_lvl, "exclude_outbounds");
						if (length(l_exc_ob) > 0)
							out_lvl.exclude_outbounds = l_exc_ob;

						let l_inc_rx = [];
						for (let p in list_value(fk_lvl, "include_regex")) {
							let norm = normalize_regex_for_routex(p, "Priority level '" + lvl_name + "'", ctx);
							if (norm != null)
								push(l_inc_rx, norm);
						}
						if (length(l_inc_rx) > 0)
							out_lvl.include_regex = l_inc_rx;

						let l_exc_rx = [];
						for (let p in list_value(fk_lvl, "exclude_regex")) {
							let norm = normalize_regex_for_routex(p, "Priority level '" + lvl_name + "'", ctx);
							if (norm != null)
								push(l_exc_rx, norm);
						}
						if (length(l_exc_rx) > 0)
							out_lvl.exclude_regex = l_exc_rx;

						let l_excl_protos = split_filter_protocols(list_value(fk_lvl, "exclude_types"), "Priority level '" + lvl_name + "'", ctx);
						if (length(l_excl_protos) > 0) {
							if (out_lvl.filter_mode == "disabled")
								out_lvl.filter_mode = "exclude";
							else if (out_lvl.filter_mode == "include")
								out_lvl.filter_mode = "mixed";
							out_lvl.exclude_proxy_parameters = "1";
							out_lvl.exclude_protocols = l_excl_protos;
						}

						if (length(list_value(fk_lvl, "include_groups")) > 0) {
							push(ctx.warnings, tr(lang,
								"Fallback level '" + lvl_name + "' in group '" + pg_name + "': nested 'include_groups' (" + join(", ", list_value(fk_lvl, "include_groups")) + ") are not supported in RouteX priority levels.",
								"Уровень '" + lvl_name + "' в группе '" + pg_name + "': вложенные группы 'include_groups' (" + join(", ", list_value(fk_lvl, "include_groups")) + ") не поддерживаются в уровнях приоритета RouteX."));
						}
					}
					push(out_priority_levels, out_lvl);
				}
			}
		}

		push(out_sections, out_sec);
	}

	// ---------------------------------------------------------------- 3. Clean dangling refs to disabled sections

	let is_section_active = {};
	for (let s in out_sections)
		if (option(s, "enabled", "1") == "1")
			is_section_active[s[".name"]] = true;

	if (out_settings.dns_detour_enabled == "1" && !is_section_active[out_settings.dns_detour_section]) {
		push(ctx.warnings, tr(lang,
			"Settings: disabled dns_detour_enabled because target section '" + out_settings.dns_detour_section + "' is disabled or missing after migration.",
			"Настройки: dns_detour_enabled отключён, так как целевая секция '" + out_settings.dns_detour_section + "' отключена или отсутствует после миграции."));
		out_settings.dns_detour_enabled = "0";
		delete out_settings.dns_detour_section;
	}
	if (out_settings.download_lists_via_proxy == "1" && !is_section_active[out_settings.download_lists_via_proxy_section]) {
		push(ctx.warnings, tr(lang,
			"Settings: disabled download_lists_via_proxy because target section '" + out_settings.download_lists_via_proxy_section + "' is disabled or missing after migration.",
			"Настройки: download_lists_via_proxy отключён, так как целевая секция '" + out_settings.download_lists_via_proxy_section + "' отключена или отсутствует после миграции."));
		out_settings.download_lists_via_proxy = "0";
		delete out_settings.download_lists_via_proxy_section;
	}
	if (out_settings.router_origin_enabled == "1" && !is_section_active[out_settings.router_origin_section]) {
		push(ctx.warnings, tr(lang,
			"Settings: disabled router_origin_enabled because target section '" + out_settings.router_origin_section + "' is disabled after migration.",
			"Настройки: router_origin_enabled отключён, так как целевая секция '" + out_settings.router_origin_section + "' отключена после миграции."));
		out_settings.router_origin_enabled = "0";
		delete out_settings.router_origin_section;
	}
	for (let s in out_sections) {
		if (s.outbound_detour_enabled == "1" && !is_section_active[s.outbound_detour_section]) {
			s.outbound_detour_enabled = "0";
			delete s.outbound_detour_section;
		}
		if (s.action == "dns" && s.dns_detour_enabled == "1" && !is_section_active[s.dns_detour_section]) {
			s.dns_detour_enabled = "0";
			delete s.dns_detour_section;
		}
	}
	for (let sub in out_catalog_subs) {
		if (sub.download_via_proxy_enabled == "1" && !is_section_active[sub.download_via_proxy_section]) {
			sub.download_via_proxy_enabled = "0";
			delete sub.download_via_proxy_section;
		}
	}

	// ---------------------------------------------------------------- 4. Servers + server_clients

	for (let fk_srv in fk_servers) {
		let old_srv_name = option(fk_srv, ".name", "");
		let new_srv_name = claim_id(ctx.taken_ids, old_srv_name, "server");
		let lbl = section_label(fk_srv);
		let enabled = bool_option(fk_srv, "enabled", false);
		let protocol = lc(trim(option(fk_srv, "protocol", "vless")));
		let clients = filter(fk_server_clients, (c) => option(c, "server", "") == old_srv_name);
		sort(clients, order_sort);

		let routing_mode = option(fk_srv, "routing_mode", "rules") || "rules";
		let routing_section = map_section_ref(option(fk_srv, "routing_section", ""));
		if (routing_mode == "section" && !is_section_active[routing_section]) {
			if (enabled) {
				enabled = false;
				push(ctx.warnings, tr(lang,
					"Server '" + lbl + "': disabled because its routing_section '" + routing_section + "' is disabled or missing after migration.",
					"Сервер '" + lbl + "': отключён, так как целевая секция маршрутизации '" + routing_section + "' отключена или отсутствует после миграции."));
			}
		}

		if (bool_option(fk_srv, "open_firewall", false)) {
			push(ctx.warnings, tr(lang,
				"Server '" + lbl + "': Forkop 'open_firewall' is not managed automatically by RouteX; ensure the listening port is allowed in OpenWrt Firewall if WAN access is needed.",
				"Сервер '" + lbl + "': опция Forkop 'open_firewall' не создаёт правила фаервола в RouteX автоматически; при необходимости откройте порт в OpenWrt Firewall."));
		}

		// Unsupported server protocols
		if (!ROUTEX_NATIVE_SERVER_PROTOCOLS[protocol] && protocol != "mixed" && protocol != "tailscale" && protocol != "json_inbound") {
			push(ctx.unsupported, tr(lang,
				"Server '" + lbl + "': protocol '" + protocol + "' is not supported by RouteX Servers — skipped.",
				"Сервер '" + lbl + "': протокол '" + protocol + "' не поддерживается в разделе «Серверы» RouteX — пропущен."));
			continue;
		}

		let out_srv = {
			".name": new_srv_name,
			".type": "server",
			label: lbl,
			enabled: enabled ? "1" : "0",
			routing_mode
		};
		if (routing_mode == "section" && routing_section != "")
			out_srv.routing_section = routing_section;

		if (protocol == "json_inbound") {
			out_srv.protocol = "json_inbound";
			out_srv.inbound_json = option(fk_srv, "inbound_json", "{}");
			push(out_servers, out_srv);
			continue;
		}

		if (protocol == "tailscale") {
			out_srv.protocol = "tailscale";
			out_srv.tailscale_control_url = option(fk_srv, "tailscale_control_url", "https://controlplane.tailscale.com") || "https://controlplane.tailscale.com";
			out_srv.tailscale_hostname = option(fk_srv, "tailscale_hostname", "routex-" + safe_filename(new_srv_name)) || ("routex-" + safe_filename(new_srv_name));
			if (option(fk_srv, "tailscale_auth_key", "") != "")
				out_srv.tailscale_auth_key = option(fk_srv, "tailscale_auth_key", "");
			out_srv.tailscale_accept_routes = bool_option(fk_srv, "tailscale_accept_routes", false) ? "1" : "0";
			out_srv.tailscale_advertise_exit_node = "1";
			let adv = list_value(fk_srv, "tailscale_advertise_routes");
			if (length(adv) > 0)
				out_srv.tailscale_advertise_routes = adv;
			if (bool_option(fk_srv, "tailscale_detour_enabled", false)) {
				push(ctx.warnings, tr(lang,
					"Tailscale server '" + lbl + "': 'tailscale_detour_enabled' is not supported in RouteX.",
					"Сервер Tailscale '" + lbl + "': параметр 'tailscale_detour_enabled' не поддерживается в RouteX."));
			}
			if (bool_option(fk_srv, "tailscale_ephemeral", false)) {
				push(ctx.warnings, tr(lang,
					"Tailscale server '" + lbl + "': 'tailscale_ephemeral' is not supported in RouteX.",
					"Сервер Tailscale '" + lbl + "': параметр 'tailscale_ephemeral' не поддерживается в RouteX."));
			}
			push(ctx.side_effects, {
				type: "copy_tailscale_state",
				server: new_srv_name,
				from: forkop_ts_dir + "/" + safe_filename(old_srv_name),
				to: routex_ts_dir + "/" + safe_filename(new_srv_name)
			});
			push(out_servers, out_srv);
			continue;
		}

		if (protocol == "mixed") {
			let inbound = {
				type: "mixed",
				listen: option(fk_srv, "listen", "::") || "::",
				listen_port: int(option(fk_srv, "listen_port", "1080"), 10)
			};
			if (bool_option(fk_srv, "mixed_auth_enabled", true) && length(clients) > 0) {
				inbound.users = [];
				for (let c in clients) {
					push(inbound.users, {
						username: option(c, "name", c[".name"]) || "client",
						password: option(c, "password", "")
					});
				}
			}
			out_srv.protocol = "json_inbound";
			out_srv.inbound_json = sprintf("%J", inbound);
			push(ctx.changes, tr(lang,
				"Server '" + lbl + "': Forkop mixed server -> RouteX json_inbound server (preserves listen address, port, and all accounts).",
				"Сервер '" + lbl + "': сервер mixed из Forkop -> сервер json_inbound в RouteX (сохранены адрес, порт и все учётные записи)."));
			push(out_servers, out_srv);
			continue;
		}

		// Standard protocols: vless, vmess, trojan, shadowsocks, hysteria2
		if (option(fk_srv, "vless_encryption", "") != "") {
			push(ctx.warnings, tr(lang,
				"Server '" + lbl + "': 'vless_encryption' is not supported in RouteX.",
				"Сервер '" + lbl + "': параметр 'vless_encryption' не поддерживается в RouteX."));
		}
		if (bool_option(fk_srv, "multiplex_enabled", false)) {
			push(ctx.warnings, tr(lang,
				"Server '" + lbl + "': 'multiplex_enabled' is not supported in RouteX.",
				"Сервер '" + lbl + "': параметр 'multiplex_enabled' не поддерживается в RouteX."));
		}
		if (option(fk_srv, "hysteria2_bbr_profile", "") != "" || option(fk_srv, "hysteria2_masquerade", "") != "") {
			push(ctx.warnings, tr(lang,
				"Server '" + lbl + "': Hysteria2 'bbr_profile' / 'masquerade' options are not supported in RouteX native server form.",
				"Сервер '" + lbl + "': опции Hysteria2 'bbr_profile' / 'masquerade' не поддерживаются в стандартной форме сервера RouteX."));
		}
		for (let c in clients) {
			if (option(c, "routing_override", "") != "") {
				push(ctx.warnings, tr(lang,
					"Server '" + lbl + "': per-client routing override on '" + option(c, "name", c[".name"]) + "' is not supported in RouteX.",
					"Сервер '" + lbl + "': индивидуальное переопределение маршрутизации клиента '" + option(c, "name", c[".name"]) + "' не поддерживается в RouteX."));
			}
		}

		// Handle TLS certificate material (router paths vs inline self_signed / custom PEM)
		let cert_path = trim(option(fk_srv, "tls_certificate_path", ""));
		let key_path = trim(option(fk_srv, "tls_key_path", ""));
		let cert_source = lc(trim(option(fk_srv, "tls_certificate_source", "")));
		let inline_cert = "";
		let inline_key = "";
		if (cert_source == "self_signed" || (cert_path == "" && trim(option(fk_srv, "tls_self_signed_certificate", "")) != "")) {
			inline_cert = trim(option(fk_srv, "tls_self_signed_certificate", ""));
			inline_key = trim(option(fk_srv, "tls_self_signed_key", ""));
		}
		else if (cert_source == "custom" || (cert_path == "" && trim(option(fk_srv, "tls_certificate", "")) != "")) {
			inline_cert = trim(option(fk_srv, "tls_certificate", ""));
			inline_key = trim(option(fk_srv, "tls_key", ""));
		}
		if (inline_cert != "" && inline_key != "") {
			cert_path = certs_dir + "/" + safe_filename(new_srv_name) + ".crt";
			key_path = certs_dir + "/" + safe_filename(new_srv_name) + ".key";
			push(ctx.side_effects, {
				type: "write_cert",
				server: new_srv_name,
				cert_path,
				key_path,
				cert_pem: inline_cert + "\n",
				key_pem: inline_key + "\n"
			});
			push(ctx.changes, tr(lang,
				"Server '" + lbl + "': inline TLS certificate/key will be written to " + cert_path + " and " + key_path + ".",
				"Сервер '" + lbl + "': встроенные TLS-сертификат и ключ будут сохранены в " + cert_path + " и " + key_path + "."));
		}

		let ss_method = option(fk_srv, "shadowsocks_method", "2022-blake3-aes-256-gcm");
		let ss_2022_multi = (protocol == "shadowsocks" && SHADOWSOCKS_2022_METHODS[ss_method] && length(clients) > 0 && trim(option(fk_srv, "shadowsocks_psk", "")) != "");
		let use_json_inbound = length(clients) > 1 || ss_2022_multi;

		if (use_json_inbound) {
			// Build full sing-box inbound JSON preserving all clients
			let inbound = {
				type: protocol,
				listen: option(fk_srv, "listen", "::") || "::",
				listen_port: int(option(fk_srv, "listen_port", "443"), 10)
			};
			if (protocol == "shadowsocks") {
				inbound.method = ss_method;
				if (SHADOWSOCKS_2022_METHODS[ss_method])
					inbound.password = option(fk_srv, "shadowsocks_psk", "");
				inbound.users = map(clients, (c) => ({ name: option(c, "name", c[".name"]), password: option(c, "password", "") }));
			}
			else if (protocol == "vless") {
				inbound.users = map(clients, (c) => {
					let u = { name: option(c, "name", c[".name"]), uuid: option(c, "uuid", "") };
					let flow = option(c, "flow", "");
					if (flow != "" && flow != "none")
						u.flow = flow;
					return u;
				});
			}
			else if (protocol == "vmess") {
				inbound.users = map(clients, (c) => ({ name: option(c, "name", c[".name"]), uuid: option(c, "uuid", ""), alterId: 0 }));
			}
			else if (protocol == "trojan" || protocol == "hysteria2") {
				inbound.users = map(clients, (c) => ({ name: option(c, "name", c[".name"]), password: option(c, "password", "") }));
				if (protocol == "hysteria2") {
					let up = option(fk_srv, "hysteria2_up_mbps", "");
					let dn = option(fk_srv, "hysteria2_down_mbps", "");
					if (up != "") inbound.up_mbps = int(up, 10);
					if (dn != "") inbound.down_mbps = int(dn, 10);
					let ot = option(fk_srv, "hysteria2_obfs_type", "");
					let op = option(fk_srv, "hysteria2_obfs_password", "");
					if (ot != "" && op != "") inbound.obfs = { type: ot, password: op };
				}
			}

			let security = option(fk_srv, "security", protocol == "vless" ? "reality" : (protocol == "trojan" || protocol == "hysteria2" ? "tls" : "none"));
			if (protocol != "shadowsocks" && security != "" && security != "none") {
				let tls = { enabled: true };
				let sni = option(fk_srv, "tls_server_name", "");
				if (sni != "") tls.server_name = sni;
				let alpn = list_value(fk_srv, "tls_alpn");
				if (length(alpn) > 0) tls.alpn = alpn;
				if (security == "tls") {
					if (cert_path != "") tls.certificate_path = cert_path;
					if (key_path != "") tls.key_path = key_path;
				}
				else if (security == "reality") {
					tls.reality = {
						enabled: true,
						handshake: {
							server: option(fk_srv, "reality_handshake_server", "www.microsoft.com"),
							server_port: int(option(fk_srv, "reality_handshake_server_port", "443"), 10)
						},
						private_key: option(fk_srv, "reality_private_key", ""),
						short_id: list_value(fk_srv, "reality_short_id")
					};
				}
				inbound.tls = tls;
			}

			let tr_type = option(fk_srv, "transport", "tcp");
			if ((protocol == "vless" || protocol == "vmess" || protocol == "trojan") && tr_type != "" && tr_type != "tcp" && tr_type != "raw") {
				let tr_obj = { type: tr_type };
				if (tr_type == "ws") {
					if (option(fk_srv, "transport_path", "") != "") tr_obj.path = option(fk_srv, "transport_path", "");
					if (option(fk_srv, "transport_host", "") != "") tr_obj.headers = { Host: option(fk_srv, "transport_host", "") };
				}
				else if (tr_type == "grpc" && option(fk_srv, "transport_service_name", "") != "") {
					tr_obj.service_name = option(fk_srv, "transport_service_name", "");
				}
				else if (tr_type == "httpupgrade") {
					if (option(fk_srv, "transport_path", "") != "") tr_obj.path = option(fk_srv, "transport_path", "");
					if (option(fk_srv, "transport_host", "") != "") tr_obj.host = option(fk_srv, "transport_host", "");
				}
				inbound.transport = tr_obj;
			}

			out_srv.protocol = "json_inbound";
			out_srv.inbound_json = sprintf("%J", inbound);
			push(ctx.changes, tr(lang,
				"Server '" + lbl + "' (" + protocol + "): converted to json_inbound to preserve all " + length(clients) + " client accounts (or SIP022 PSK + user key).",
				"Сервер '" + lbl + "' (" + protocol + "): преобразован в json_inbound для сохранения всех " + length(clients) + " клиентских учётных записей (или связки SIP022 PSK + ключ клиента)."));
			push(out_servers, out_srv);
			continue;
		}

		// Native RouteX single-client server form
		out_srv.protocol = protocol;
		out_srv.listen = option(fk_srv, "listen", "::") || "::";
		out_srv.listen_port = option(fk_srv, "listen_port", "443") || "443";
		if (option(fk_srv, "public_host", "") != "")
			out_srv.public_host = option(fk_srv, "public_host", "");

		let c0 = length(clients) > 0 ? clients[0] : {};
		if (protocol == "vless") {
			out_srv.server_uuid = option(c0, "uuid", "");
			out_srv.vless_flow = option(c0, "flow", "none") || "none";
		}
		else if (protocol == "vmess") {
			out_srv.server_uuid = option(c0, "uuid", "");
			out_srv.vmess_alter_id = "0";
		}
		else if (protocol == "trojan") {
			out_srv.server_password = option(c0, "password", "");
		}
		else if (protocol == "hysteria2") {
			out_srv.server_password = option(c0, "password", "");
			if (option(fk_srv, "hysteria2_up_mbps", "") != "")
				out_srv.hysteria2_up_mbps = option(fk_srv, "hysteria2_up_mbps", "");
			if (option(fk_srv, "hysteria2_down_mbps", "") != "")
				out_srv.hysteria2_down_mbps = option(fk_srv, "hysteria2_down_mbps", "");
			if (option(fk_srv, "hysteria2_obfs_type", "") != "")
				out_srv.hysteria2_obfs_type = option(fk_srv, "hysteria2_obfs_type", "");
			if (option(fk_srv, "hysteria2_obfs_password", "") != "")
				out_srv.hysteria2_obfs_password = option(fk_srv, "hysteria2_obfs_password", "");
		}
		else if (protocol == "shadowsocks") {
			out_srv.shadowsocks_method = ss_method;
			out_srv.server_password = option(c0, "password", "") || option(fk_srv, "shadowsocks_psk", "");
		}

		let security = option(fk_srv, "security", "");
		if (security != "")
			out_srv.security = security;
		if (option(fk_srv, "tls_server_name", "") != "")
			out_srv.tls_server_name = option(fk_srv, "tls_server_name", "");
		if (option(fk_srv, "client_fingerprint", "") != "")
			out_srv.client_fingerprint = option(fk_srv, "client_fingerprint", "");
		let alpn = list_value(fk_srv, "tls_alpn");
		if (length(alpn) > 0)
			out_srv.tls_alpn = alpn;
		if (cert_path != "")
			out_srv.tls_certificate_path = cert_path;
		if (key_path != "")
			out_srv.tls_key_path = key_path;

		for (let rk in [ "reality_handshake_server", "reality_handshake_server_port", "reality_private_key", "reality_public_key", "reality_max_time_difference" ]) {
			if (option(fk_srv, rk, "") != "")
				out_srv[rk] = option(fk_srv, rk, "");
		}
		let sids = list_value(fk_srv, "reality_short_id");
		if (length(sids) > 0)
			out_srv.reality_short_id = sids;

		for (let tk in [ "transport", "transport_path", "transport_host", "transport_service_name", "transport_xhttp_mode" ]) {
			if (option(fk_srv, tk, "") != "")
				out_srv[tk] = option(fk_srv, tk, "");
		}
		let thosts = list_value(fk_srv, "transport_hosts");
		if (length(thosts) > 0)
			out_srv.transport_hosts = thosts;

		push(out_servers, out_srv);
	}

	let routex_model = {
		settings: out_settings,
		catalog_subscription: out_catalog_subs,
		subscription_filter: out_sub_filters,
		catalog_tunnel: out_catalog_tunnels,
		section: out_sections,
		urltest: out_urltests,
		priority_group: out_priority_groups,
		priority_level: out_priority_levels,
		server: out_servers
	};

	let uci_text = render_routex_uci(routex_model);
	let redacted_model = redact_model(routex_model);
	let redacted_uci_text = render_routex_uci(redacted_model);

	return {
		ok: true,
		code: "ok",
		source_version: vcheck.source_version,
		target_version: TARGET_ROUTEX_VERSION,
		summary: {
			sections: length(out_sections),
			enabled_sections: length(filter(out_sections, (s) => s.enabled == "1")),
			catalog_subscriptions: length(out_catalog_subs),
			subscription_filters: length(out_sub_filters),
			catalog_tunnels: length(out_catalog_tunnels),
			urltests: length(out_urltests),
			priority_groups: length(out_priority_groups),
			priority_levels: length(out_priority_levels),
			servers: length(out_servers),
			warnings: length(ctx.warnings),
			unsupported: length(ctx.unsupported),
			side_effects: length(ctx.side_effects)
		},
		changes: map(ctx.changes, (x) => redact_free_text(x)),
		warnings: map(ctx.warnings, (x) => redact_free_text(x)),
		unsupported: map(ctx.unsupported, (x) => redact_free_text(x)),
		side_effects: ctx.side_effects,
		uci_text,
		redacted_uci_text,
		model: routex_model
	};
}

// ---------------------------------------------------------------- Human-readable Preview Formatter

function format_report(result, lang, include_uci) {
	let lines = [];
	if (!result.ok) {
		push(lines, tr(lang,
			"ERROR [" + result.code + "]: " + redact_free_text(result.message),
			"ОШИБКА [" + result.code + "]: " + redact_free_text(result.message)));
		if (result.action)
			push(lines, tr(lang, "Next step: ", "Дальнейшее действие: ") + redact_free_text(result.action));
		return join("\n", lines) + "\n";
	}

	let s = result.summary;
	push(lines, tr(lang,
		"=== Forkop (UCI " + result.source_version + ") -> RouteX (UCI " + result.target_version + ") Migration Preview ===",
		"=== Предпросмотр миграции Forkop (UCI " + result.source_version + ") -> RouteX (UCI " + result.target_version + ") ==="));
	push(lines, tr(lang,
		sprintf("Summary: %d sections (%d enabled), %d subscriptions, %d filters, %d tunnels, %d URLTest, %d Priority groups (%d levels), %d servers",
			s.sections, s.enabled_sections, s.catalog_subscriptions, s.subscription_filters, s.catalog_tunnels, s.urltests, s.priority_groups, s.priority_levels, s.servers),
		sprintf("Итого: секций %d (активных %d), подписок %d, фильтров %d, туннелей %d, URLTest %d, групп приоритета %d (уровней %d), серверов %d",
			s.sections, s.enabled_sections, s.catalog_subscriptions, s.subscription_filters, s.catalog_tunnels, s.urltests, s.priority_groups, s.priority_levels, s.servers)));

	if (length(result.changes) > 0) {
		push(lines, "");
		push(lines, tr(lang, "Adaptations (" + length(result.changes) + "):", "Преобразования (" + length(result.changes) + "):"));
		for (let item in result.changes)
			push(lines, "  [~] " + item);
	}

	if (length(result.warnings) > 0) {
		push(lines, "");
		push(lines, tr(lang, "Warnings (" + length(result.warnings) + "):", "Предупреждения (" + length(result.warnings) + "):"));
		for (let item in result.warnings)
			push(lines, "  [!] " + item);
	}

	if (length(result.unsupported) > 0) {
		push(lines, "");
		push(lines, tr(lang, "Unsupported items (" + length(result.unsupported) + "):", "Неподдерживаемые элементы (" + length(result.unsupported) + "):"));
		for (let item in result.unsupported)
			push(lines, "  [x] " + item);
	}

	if (length(result.side_effects) > 0) {
		push(lines, "");
		push(lines, tr(lang, "Additional files to create/copy (" + length(result.side_effects) + "):", "Дополнительные файлы для создания/копирования (" + length(result.side_effects) + "):"));
		for (let eff in result.side_effects) {
			if (eff.type == "write_cert")
				push(lines, "  [+] " + eff.cert_path + ", " + eff.key_path);
			else if (eff.type == "copy_tailscale_state")
				push(lines, "  [+] " + eff.from + " -> " + eff.to);
		}
	}

	if (include_uci) {
		let preview_uci = result.redacted_uci_text != null
			? result.redacted_uci_text
			: (result.model != null ? render_routex_uci(redact_model(result.model)) : "");
		push(lines, "");
		push(lines, tr(lang, "--- Resulting /etc/config/routex (secrets redacted) ---", "--- Итоговый /etc/config/routex (секреты скрыты) ---"));
		push(lines, trim(preview_uci));
		push(lines, tr(lang, "--- End of preview ---", "--- Конец предпросмотра ---"));
	}

	return join("\n", lines) + "\n";
}

// ---------------------------------------------------------------- Side effects & Apply/Rollback helpers

function ensure_dir(path) {
	return system("mkdir -p " + shell_quote(path) + " >/dev/null 2>&1") == 0;
}

function materialize_side_effects(result, staging_root) {
	let written = [];
	for (let eff in array_or_empty(result.side_effects)) {
		if (eff.type == "write_cert") {
			let cpath = staging_root != "" ? (staging_root + eff.cert_path) : eff.cert_path;
			let kpath = staging_root != "" ? (staging_root + eff.key_path) : eff.key_path;
			let dir = substr(cpath, 0, rindex(cpath, "/"));
			if (!ensure_dir(dir))
				return { ok: false, error: "Failed to create directory: " + dir };
			if (!fs.writefile(cpath, eff.cert_pem) || !fs.writefile(kpath, eff.key_pem))
				return { ok: false, error: "Failed to write server certificate files for " + eff.server };
			system("chmod 0600 " + shell_quote(cpath) + " " + shell_quote(kpath) + " >/dev/null 2>&1");
			push(written, cpath, kpath);
		}
		else if (eff.type == "copy_tailscale_state") {
			if (fs.stat(eff.from) != null) {
				let dest = staging_root != "" ? (staging_root + eff.to) : eff.to;
				if (!ensure_dir(dest))
					return { ok: false, error: "Failed to create Tailscale state directory: " + dest };
				if (system("cp -a " + shell_quote(eff.from + "/.") + " " + shell_quote(dest + "/") + " >/dev/null 2>&1") != 0)
					return { ok: false, error: "Failed to copy Tailscale state from " + eff.from + " to " + dest };
				push(written, dest);
			}
		}
	}
	return { ok: true, written };
}

function apply_config_file(source_path, target_path, rollback_dir, lang) {
	let loaded = read_forkop_file(source_path);
	if (loaded.error != null)
		return { ok: false, code: "read_error", message: loaded.error };

	let converted = convert_model(loaded.model, { lang });
	if (!converted.ok)
		return converted;

	if (!ensure_dir(rollback_dir))
		return { ok: false, code: "backup_failed", message: "Failed to prepare rollback directory: " + rollback_dir };

	let had_target = fs.stat(target_path) != null;
	if (had_target) {
		let orig = fs.readfile(target_path);
		if (orig == null || !fs.writefile(rollback_dir + "/routex.prev", orig))
			return { ok: false, code: "backup_failed", message: "Failed to back up existing " + target_path };
	}

	let eff_res = materialize_side_effects(converted, "");
	if (!eff_res.ok)
		return { ok: false, code: "side_effect_failed", message: eff_res.error };

	let meta = {
		had_target,
		target_path,
		source_path,
		written_files: eff_res.written
	};
	fs.writefile(rollback_dir + "/meta.json", sprintf("%J\n", meta));

	let target_dir = substr(target_path, 0, rindex(target_path, "/"));
	ensure_dir(target_dir);
	let tmp_target = target_path + ".forkop-migrate.tmp";
	if (!fs.writefile(tmp_target, converted.uci_text) || !fs.rename(tmp_target, target_path)) {
		fs.unlink(tmp_target);
		return { ok: false, code: "write_failed", message: "Failed to write " + target_path };
	}
	system("chmod 0600 " + shell_quote(target_path) + " >/dev/null 2>&1");

	// Validate resulting RouteX config if validator is available
	let lib_dir = getenv("ROUTEX_LIB") || "/usr/lib/routex";
	let validator_path = lib_dir + "/config/validator.uc";
	if (target_path == DEFAULT_ROUTEX_CONFIG && fs.stat(validator_path) != null) {
		let val_pipe = fs.popen("ROUTEX_LIB=" + shell_quote(lib_dir) + " ucode -L " + shell_quote(lib_dir) + " " + shell_quote(validator_path) + " validate-runtime 2>&1", "r");
		let val_out = val_pipe ? as_string(val_pipe.read("all") || "") : "";
		let val_rc = val_pipe ? val_pipe.close() : 1;
		if (val_rc != 0) {
			rollback_config_file(rollback_dir, lang);
			return {
				ok: false,
				code: "validation_failed",
				message: tr(lang,
					"Converted configuration failed RouteX validation (stage=validate_runtime, exit_code=" + val_rc + ") and was rolled back.",
					"Сконвертированная конфигурация не прошла проверку RouteX (stage=validate_runtime, exit_code=" + val_rc + ") и была откатана.")
			};
		}
	}

	return { ...converted, applied: true, rollback_dir };
}

function atomic_write_config(path, content) {
	let dir_idx = rindex(path, "/");
	if (dir_idx > 0)
		ensure_dir(substr(path, 0, dir_idx));
	let tmp_path = path + ".forkop-rb.tmp";
	if (!fs.writefile(tmp_path, content)) {
		fs.unlink(tmp_path);
		return false;
	}
	if (!fs.rename(tmp_path, path)) {
		fs.unlink(tmp_path);
		return false;
	}
	system("chmod 0600 " + shell_quote(path) + " >/dev/null 2>&1");
	return true;
}

function rollback_config_file(rollback_dir, lang) {
	let active_dir = rollback_dir;
	let meta = common.read_json_file(active_dir + "/meta.json");
	let legacy_mode = false;

	if (type(meta) != "object" && active_dir == DEFAULT_CONFIG_ROLLBACK_DIR) {
		let leg_meta = common.read_json_file(LEGACY_CONFIG_ROLLBACK_DIR + "/meta.json");
		if (type(leg_meta) == "object") {
			active_dir = LEGACY_CONFIG_ROLLBACK_DIR;
			meta = leg_meta;
		}
		else if (fs.stat(LEGACY_CONFIG_ROLLBACK_DIR + "/forkop.config.bak") != null) {
			active_dir = LEGACY_CONFIG_ROLLBACK_DIR;
			legacy_mode = true;
			meta = {
				had_target: fs.stat(LEGACY_CONFIG_ROLLBACK_DIR + "/routex.preexisting.config") != null,
				target_path: "/etc/config/routex",
				had_forkop: true,
				forkop_path: "/etc/config/forkop",
				written_files: []
			};
		}
	}

	if (type(meta) != "object") {
		let has_file = fs.stat(active_dir + "/meta.json") != null;
		return {
			ok: false,
			code: has_file ? "corrupted_backup" : "backup_not_found",
			message: has_file
				? tr(lang,
					"Forkop migration rollback metadata is corrupted in " + active_dir,
					"Метаданные резервной копии миграции Forkop повреждены в " + active_dir)
				: tr(lang,
					"No Forkop config migration backup found in " + active_dir,
					"Резервная копия миграции Forkop не найдена в " + active_dir)
		};
	}

	let raw_target = as_string(meta.target_path || "/etc/config/routex");
	let target_path = (ROUTEX_ROOT_PREFIX != "" && substr(raw_target, 0, length(ROUTEX_ROOT_PREFIX)) != ROUTEX_ROOT_PREFIX)
		? (ROUTEX_ROOT_PREFIX + raw_target)
		: raw_target;
	let raw_forkop = as_string(meta.forkop_path || meta.source_path || "/etc/config/forkop");
	let forkop_path = (ROUTEX_ROOT_PREFIX != "" && substr(raw_forkop, 0, length(ROUTEX_ROOT_PREFIX)) != ROUTEX_ROOT_PREFIX)
		? (ROUTEX_ROOT_PREFIX + raw_forkop)
		: raw_forkop;

	let prev_routex_file = legacy_mode ? (active_dir + "/routex.preexisting.config") : (active_dir + "/routex.prev");
	let prev_forkop_file = legacy_mode ? (active_dir + "/forkop.config.bak") : (active_dir + "/forkop.orig");

	let prev_routex_data = null;
	if (meta.had_target) {
		prev_routex_data = fs.readfile(prev_routex_file);
		if (prev_routex_data == null) {
			return {
				ok: false,
				code: "corrupted_backup",
				message: tr(lang,
					"Rollback backup is incomplete or corrupted: missing " + prev_routex_file,
					"Резервная копия отката неполна или повреждена: отсутствует " + prev_routex_file)
			};
		}
	}

	let prev_forkop_data = null;
	if (meta.had_forkop) {
		prev_forkop_data = fs.readfile(prev_forkop_file);
		if (prev_forkop_data == null) {
			return {
				ok: false,
				code: "corrupted_backup",
				message: tr(lang,
					"Rollback backup is incomplete or corrupted: missing " + prev_forkop_file,
					"Резервная копия отката неполна или повреждена: отсутствует " + prev_forkop_file)
			};
		}
	}

	// Stop RouteX service cleanly before restoring configs on live system
	let routex_init = ROUTEX_ROOT_PREFIX + "/etc/init.d/routex";
	if (ROUTEX_ROOT_PREFIX == "" && fs.stat(routex_init) != null) {
		system(shell_quote(routex_init) + " stop >/dev/null 2>&1 || true");
	}

	if (meta.had_target) {
		if (!atomic_write_config(target_path, prev_routex_data)) {
			return { ok: false, code: "restore_failed", message: "Failed to restore previous " + target_path };
		}
	}
	else if (fs.stat(target_path) != null) {
		fs.unlink(target_path);
	}

	if (meta.had_forkop) {
		if (!atomic_write_config(forkop_path, prev_forkop_data)) {
			return { ok: false, code: "restore_failed", message: "Failed to restore previous " + forkop_path };
		}
	}

	for (let p in array_or_empty(meta.written_files)) {
		let full_p = (ROUTEX_ROOT_PREFIX != "" && substr(p, 0, length(ROUTEX_ROOT_PREFIX)) != ROUTEX_ROOT_PREFIX)
			? (ROUTEX_ROOT_PREFIX + p)
			: p;
		if (substr(p, 0, length("/etc/routex/")) == "/etc/routex/")
			system("rm -rf " + shell_quote(full_p) + " >/dev/null 2>&1");
	}

	if (ROUTEX_ROOT_PREFIX == "" && meta.forkop_was_enabled) {
		let forkop_init = "/etc/init.d/forkop";
		if (fs.stat(forkop_init) != null)
			system(shell_quote(forkop_init) + " enable >/dev/null 2>&1 || true");
	}

	return {
		ok: true,
		rollback_dir: active_dir,
		restored_target: !!meta.had_target,
		restored_forkop: !!meta.had_forkop,
		message: tr(lang,
			"Restored previous configuration from " + active_dir,
			"Восстановлена прежняя конфигурация из " + active_dir)
	};
}

// ---------------------------------------------------------------- Exports & CLI

function module_exports() {
	return {
		SUPPORTED_FORKOP_VERSION,
		TARGET_ROUTEX_VERSION,
		check_version,
		read_forkop_file,
		convert_model,
		render_routex_uci,
		redact_model,
		redact_url,
		redact_proxy_uri,
		redact_free_text,
		sanitize_report_result,
		prepare_preflight_model,
		format_report,
		materialize_side_effects,
		apply_config_file,
		rollback_config_file
	};
}

if ((sourcepath(1) != null && sourcepath(1) != "") || ARGV[0] == null)
	return module_exports();

function parse_cli_args(args) {
	let opts = {
		mode: "",
		source: DEFAULT_FORKOP_CONFIG,
		output: "",
		model_out: "",
		report_json: "",
		staging_root: "",
		json: false,
		no_uci: false,
		lang: getenv("ROUTEX_LANG") || "en"
	};

	let pos = [];
	for (let i = 0; i < length(args); i++) {
		let a = as_string(args[i]);
		if (a == "")
			continue;
		if (a == "--json")
			opts.json = true;
		else if (a == "--no-uci")
			opts.no_uci = true;
		else if (a == "--lang" && i + 1 < length(args))
			opts.lang = as_string(args[++i]);
		else if (a == "--output" && i + 1 < length(args))
			opts.output = as_string(args[++i]);
		else if (a == "--model-out" && i + 1 < length(args))
			opts.model_out = as_string(args[++i]);
		else if (a == "--report-json" && i + 1 < length(args))
			opts.report_json = as_string(args[++i]);
		else if (a == "--staging-root" && i + 1 < length(args))
			opts.staging_root = as_string(args[++i]);
		else
			push(pos, a);
	}

	let start = 0;
	if (length(pos) > 0 && pos[0] == "cli")
		start = 1;
	if (length(pos) > start)
		opts.mode = pos[start];
	if (length(pos) > start + 1)
		opts.source = pos[start + 1];
	if (length(pos) > start + 2 && opts.output == "")
		opts.output = pos[start + 2];

	return opts;
}

let cli = parse_cli_args(ARGV);

if (cli.mode == "preview" || cli.mode == "convert") {
	let loaded = read_forkop_file(cli.source);
	if (loaded.error != null) {
		let err_res = {
			ok: false,
			code: "read_error",
			message: loaded.error,
			action: tr(cli.lang,
				"Check that the Forkop configuration file exists and is valid UCI.",
				"Проверьте, что файл конфигурации Forkop существует и имеет корректный формат UCI.")
		};
		if (cli.report_json != "")
			common.write_json_file(cli.report_json, err_res);
		if (cli.json)
			common.write_json(err_res);
		else
			warn(format_report(err_res, cli.lang, false));
		exit(1);
	}

	let res = convert_model(loaded.model, { lang: cli.lang });
	let safe_res = sanitize_report_result(res);
	if (cli.report_json != "")
		common.write_json_file(cli.report_json, safe_res);

	if (!res.ok) {
		if (cli.json)
			common.write_json(safe_res);
		else
			warn(format_report(safe_res, cli.lang, false));
		exit(2);
	}

	if (cli.mode == "convert") {
		if (cli.output != "") {
			let out_dir = rindex(cli.output, "/") > 0 ? substr(cli.output, 0, rindex(cli.output, "/")) : "";
			if (out_dir != "")
				ensure_dir(out_dir);
			if (!fs.writefile(cli.output, res.uci_text)) {
				warn("Failed to write converted config to ", cli.output, "\n");
				exit(1);
			}
			system("chmod 0600 " + shell_quote(cli.output) + " >/dev/null 2>&1");
		}
		if (cli.staging_root != "") {
			let eff = materialize_side_effects(res, cli.staging_root);
			if (!eff.ok) {
				warn(redact_free_text(eff.error), "\n");
				exit(1);
			}
		}
		if (cli.model_out != "") {
			let m_dir = rindex(cli.model_out, "/") > 0 ? substr(cli.model_out, 0, rindex(cli.model_out, "/")) : "";
			if (m_dir != "")
				ensure_dir(m_dir);
			let preflight_model = prepare_preflight_model(res.model, res.side_effects, cli.staging_root);
			if (!fs.writefile(cli.model_out, sprintf("%J\n", preflight_model))) {
				warn("Failed to write converted model fixture to ", cli.model_out, "\n");
				exit(1);
			}
			system("chmod 0600 " + shell_quote(cli.model_out) + " >/dev/null 2>&1");
		}
	}

	if (cli.json)
		common.write_json(safe_res);
	else
		print(format_report(safe_res, cli.lang, !cli.no_uci));
	exit(0);
}
else if (cli.mode == "apply") {
	let target = cli.output != "" ? cli.output : DEFAULT_ROUTEX_CONFIG;
	let res = apply_config_file(cli.source, target, DEFAULT_CONFIG_ROLLBACK_DIR, cli.lang);
	let safe_res = sanitize_report_result(res);
	if (cli.json)
		common.write_json(safe_res);
	else
		print(format_report(safe_res, cli.lang, false));
	exit(res.ok ? 0 : 1);
}
else if (cli.mode == "rollback") {
	let res = rollback_config_file(DEFAULT_CONFIG_ROLLBACK_DIR, cli.lang);
	if (cli.json)
		common.write_json(res);
	else
		print(res.message, "\n");
	exit(res.ok ? 0 : 1);
}
else {
	warn("Usage: forkop_migration.uc <preview|convert|apply|rollback> [forkop_config_path] [--output path] [--model-out path] [--report-json path] [--staging-root dir] [--json] [--no-uci] [--lang ru|en]\n");
	exit(1);
}
