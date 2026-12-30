// Validation of parsed proxy outbounds, ports, keys, flows, and field length bounds.
// Leaf module: no dependencies on other subscription/parser_* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

const MAX_HOST_LEN = 255;
const MAX_TAG_LEN = 256;
const MAX_CRED_LEN = 512;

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

function valid_port(port) {
	let port_type = type(port);
	return (port_type == "int" || port_type == "double") && port >= 1 && port <= 65535 && int(port) == port;
}

function normalize_port_number(value) {
	value = trim(as_string(value));
	if (!is_integer_string(value))
		return "";
	let port = int(value, 10);
	if (port < 1 || port > 65535)
		return "";
	return "" + port;
}

function normalize_vless_encryption(value) {
	value = as_string(value);
	return value != "" && value != "none" ? value : "";
}

function vless_flow_supported(flow) {
	return flow == null || flow == "" || flow == "xtls-rprx-vision";
}

function reality_public_key_valid(key) {
	key = trim(as_string(key));
	if (key == "" || length(key) < 32 || length(key) > 64)
		return false;
	return match(key, /^[A-Za-z0-9+/_-]+=*$/) != null;
}

function valid_server_host(host) {
	host = trim(as_string(host));
	if (host == "" || length(host) > MAX_HOST_LEN)
		return false;
	if (match(host, /[ \t\r\n\/\\]/) != null)
		return false;
	return true;
}

function outbound_validation_reason(outbound) {
	if (type(outbound) != "object")
		return "invalid_outbound";
	if (as_string(outbound.__routex_invalid_reason || "") != "")
		return as_string(outbound.__routex_invalid_reason);

	let t = lc(as_string(outbound.type || ""));
	if (t == "")
		return "missing_outbound_type";

	let tag = as_string(outbound.tag || "");
	if (length(tag) > MAX_TAG_LEN)
		return "tag_too_long";

	if (t != "direct" && t != "block" && t != "dns" && t != "selector" && t != "urltest") {
		if (!valid_server_host(outbound.server))
			return "invalid_server";
		let has_ports = type(outbound.server_ports) == "array" && length(outbound.server_ports) > 0;
		if (!has_ports && !valid_port(outbound.server_port))
			return "invalid_port";
	}

	let tls = type(outbound.tls) == "object" ? outbound.tls : null;
	let reality = tls && type(tls.reality) == "object" ? tls.reality : null;
	if (reality && reality.enabled !== false && !reality_public_key_valid(reality.public_key))
		return "invalid_reality_public_key";

	if (t == "vless") {
		let uuid = as_string(outbound.uuid || "");
		if (uuid == "" || length(uuid) > MAX_CRED_LEN)
			return "invalid_uuid";
		let flow = as_string(outbound.flow || "");
		if (!vless_flow_supported(flow))
			return "unsupported_flow";
	} else if (t == "trojan") {
		let pw = as_string(outbound.password || "");
		if (pw == "" || length(pw) > MAX_CRED_LEN)
			return "invalid_password";
	} else if (t == "shadowsocks") {
		let method = lc(as_string(outbound.method || ""));
		let pw = as_string(outbound.password || "");
		if (method == "" || method == "none" || method == "plain")
			return "incompatible_encryption";
		if (pw == "" || length(pw) > MAX_CRED_LEN)
			return "invalid_password";
	} else if (t == "hysteria2") {
		let pw = as_string(outbound.password || "");
		if (pw == "" || length(pw) > MAX_CRED_LEN)
			return "invalid_password";
	} else if (t == "tuic") {
		let uuid = as_string(outbound.uuid || "");
		if (uuid == "" || length(uuid) > MAX_CRED_LEN)
			return "invalid_uuid";
	} else if (t == "wireguard") {
		let pk = as_string(outbound.private_key || "");
		let peer = as_string(outbound.peer_public_key || "");
		if (pk == "" || peer == "" || length(pk) > MAX_CRED_LEN || length(peer) > MAX_CRED_LEN)
			return "invalid_wireguard_keys";
	}

	return "";
}

function is_valid_outbound(outbound) {
	return outbound_validation_reason(outbound) == "";
}

return {
	MAX_HOST_LEN,
	MAX_TAG_LEN,
	MAX_CRED_LEN,
	valid_port,
	normalize_port_number,
	normalize_vless_encryption,
	vless_flow_supported,
	reality_public_key_valid,
	valid_server_host,
	outbound_validation_reason,
	is_valid_outbound
};
