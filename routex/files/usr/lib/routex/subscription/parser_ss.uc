// Shadowsocks (SIP002 & legacy Base64) URI parser.
// Depends on: subscription.parser_base64, subscription.parser_validate.

let pb64 = require("subscription.parser_base64");
let pval = require("subscription.parser_validate");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function is_shadowsocks_userinfo_format(value) {
	if (type(value) != "string")
		return false;
	let first = index(value, ":");
	if (first <= 0 || first >= length(value) - 1)
		return false;
	let rest = substr(value, first + 1);
	let second = index(rest, ":");
	return second < 0 || index(substr(rest, second + 1), ":") < 0;
}

function parse_shadowsocks(raw) {
	raw = as_string(raw);
	if (!pb64.starts_with(raw, "ss://"))
		return null;

	let body = substr(raw, 5);
	let fragment = "";
	let hash_pos = index(body, "#");
	if (hash_pos >= 0) {
		fragment = pb64.urldecode(substr(body, hash_pos + 1));
		body = substr(body, 0, hash_pos);
	}

	let query = "";
	let question_pos = index(body, "?");
	if (question_pos >= 0) {
		query = substr(body, question_pos + 1);
		body = substr(body, 0, question_pos);
	}

	let userinfo, hostport;
	let at_pos = rindex(body, "@");
	if (at_pos >= 0) {
		userinfo = substr(body, 0, at_pos);
		hostport = substr(body, at_pos + 1);
	} else {
		let decoded = pb64.base64_decode(body);
		if (!decoded)
			return null;
		at_pos = rindex(decoded, "@");
		if (at_pos < 0)
			return null;
		userinfo = substr(decoded, 0, at_pos);
		hostport = substr(decoded, at_pos + 1);
	}

	userinfo = pb64.urldecode(userinfo);
	if (!is_shadowsocks_userinfo_format(userinfo)) {
		let decoded = pb64.base64_decode(userinfo);
		if (!decoded)
			return null;
		userinfo = decoded;
	}

	let cred_colon = index(userinfo, ":");
	let host_port = pb64.parse_host_port(hostport);
	if (cred_colon <= 0)
		return null;
	let method = substr(userinfo, 0, cred_colon);
	let password = substr(userinfo, cred_colon + 1);
	if (method == "" || method == "ss" || password == "" || !pval.valid_server_host(host_port[0]) || !pval.valid_port(host_port[1]))
		return null;

	let params = pb64.parse_query(query);
	let plugin = params.plugin || "";
	let plugin_opts = params["plugin-opts"] || "";
	if (plugin != "" && plugin_opts == "") {
		let parsed_plugin = match(plugin, /^([^;]+);(.*)$/);
		if (parsed_plugin) {
			plugin = parsed_plugin[1];
			plugin_opts = parsed_plugin[2];
		}
	}

	let outbound = {
		type: "shadowsocks",
		tag: fragment != "" ? fragment : (host_port[0] + ":" + host_port[1]),
		share_link: raw,
		server: host_port[0],
		server_port: host_port[1],
		method,
		password
	};
	if (plugin != "")
		outbound.plugin = plugin;
	if (plugin_opts != "")
		outbound.plugin_opts = plugin_opts;
	return outbound;
}

return {
	is_shadowsocks_userinfo_format,
	parse_shadowsocks
};
