// Base64 decoding, URL/query/host:port parsing, and source format detection.
// Leaf module: no dependencies on other subscription/parser_* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

function starts_with(value, prefix) {
	value = as_string(value);
	prefix = as_string(prefix);
	return substr(value, 0, length(prefix)) == prefix;
}

function is_integer_string(value) {
	if (type(value) != "string" || value == "")
		return false;
	for (let i = 0; i < length(value); i++) {
		let code = ord(substr(value, i, 1));
		if (code < 48 || code > 57)
			return false;
	}
	return true;
}

function base64_decode(value) {
	value = as_string(value);
	if (index(value, "\n") >= 0 || index(value, "\r") >= 0 || index(value, "\t") >= 0 || index(value, " ") >= 0)
		value = replace(value, /[ \t\r\n]+/g, "");
	if (index(value, "-") >= 0)
		value = replace(value, /-/g, "+");
	if (index(value, "_") >= 0)
		value = replace(value, /_/g, "/");
	if (value == "")
		return null;
	if (match(value, /^[A-Za-z0-9+\/]+=*$/) == null)
		return null;

	let remainder = length(value) % 4;
	if (remainder == 1)
		return null;
	if (remainder > 1) {
		for (let i = 0; i < 4 - remainder; i++)
			value += "=";
	}

	return b64dec(value);
}

function urldecode(value) {
	value = as_string(value);
	if (index(value, "%") < 0 && index(value, "+") < 0)
		return value;

	if (index(value, "+") >= 0)
		value = replace(value, /\+/g, " ");
	if (index(value, "%") < 0)
		return value;
	return replace(value, /%([0-9A-Fa-f][0-9A-Fa-f])/g, function(all, hex_value) {
		return chr(hex(hex_value));
	});
}

function parse_query(query) {
	let params = {};
	query = as_string(query);
	if (query == "")
		return params;

	for (let pair in split(query, "&")) {
		if (pair == "")
			continue;
		let equals = index(pair, "=");
		let key = equals >= 0 ? substr(pair, 0, equals) : pair;
		let value = equals >= 0 ? substr(pair, equals + 1) : "";
		key = urldecode(key);
		if (key != "")
			params[key] = urldecode(value);
	}
	return params;
}

function parse_port_value(value) {
	value = as_string(value);
	return is_integer_string(value) ? int(value, 10) : value;
}

function parse_host_port(value) {
	value = as_string(value);
	if (length(value) > 0 && substr(value, length(value) - 1) == "/")
		value = substr(value, 0, length(value) - 1);
	if (starts_with(value, "[")) {
		let m = match(value, /^\[([^\]]+)\]:(.+)$/);
		return m ? [ m[1], parse_port_value(m[2]) ] : [ "", null ];
	}

	let colon = rindex(value, ":");
	if (colon < 0)
		return [ "", null ];

	let host = substr(value, 0, colon);
	let port = substr(value, colon + 1);
	return [ host, parse_port_value(port) ];
}

function parse_url(url) {
	url = as_string(url);
	let scheme_pos = index(url, "://");
	if (scheme_pos <= 0)
		return null;

	let scheme = lc(substr(url, 0, scheme_pos));
	let rest = substr(url, scheme_pos + 3);
	let fragment = "";
	let hash_pos = index(rest, "#");
	if (hash_pos >= 0) {
		fragment = urldecode(substr(rest, hash_pos + 1));
		rest = substr(rest, 0, hash_pos);
	}

	let query = "";
	let question_pos = index(rest, "?");
	if (question_pos >= 0) {
		query = substr(rest, question_pos + 1);
		rest = substr(rest, 0, question_pos);
	}

	let slash_pos = index(rest, "/");
	let authority = slash_pos >= 0 ? substr(rest, 0, slash_pos) : rest;
	let path = slash_pos >= 0 ? substr(rest, slash_pos) : "";
	let userinfo = "";
	let hostport = authority;
	let at_pos = rindex(authority, "@");
	if (at_pos >= 0) {
		userinfo = urldecode(substr(authority, 0, at_pos));
		hostport = substr(authority, at_pos + 1);
	}

	let host_port = parse_host_port(hostport);
	return {
		scheme,
		userinfo,
		host: host_port[0],
		port: host_port[1],
		path,
		query: parse_query(query),
		fragment
	};
}

function detect_format(data) {
	let text = trim(as_string(data));
	if (text == "")
		return "empty";
	let first = substr(text, 0, 1);
	if (first == "{" || first == "[")
		return "json";
	if (match(text, /(^|\n)[ \t]*proxies:[ \t]*(#.*)?(\r?\n|$)/) != null)
		return "clash-yaml";
	if (match(text, /(^|\n)[ \t]*(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|awg|socks|socks4|socks4a|socks5):\/\//i) != null)
		return "uri-list";
	let decoded = base64_decode(text);
	if (decoded != null && decoded != "") {
		if (match(decoded, /(^|\n)[ \t]*(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|awg|socks|socks4|socks4a|socks5):\/\//i) != null)
			return "base64";
	}
	return "unknown";
}

return {
	starts_with,
	is_integer_string,
	base64_decode,
	urldecode,
	parse_query,
	parse_port_value,
	parse_host_port,
	parse_url,
	detect_format
};
