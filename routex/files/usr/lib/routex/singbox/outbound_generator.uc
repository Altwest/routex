// Outbound normalization, protocol registry, and core-compatibility filtering.
// Depends on: core.common, singbox.core_capabilities.

let common = require("core.common");
let core_caps = require("singbox.core_capabilities");

let as_string = common.as_string;

const SUPPORTED_PROTOCOLS = {
	vless: true,
	trojan: true,
	shadowsocks: true,
	vmess: true,
	hysteria2: true,
	tuic: true,
	wireguard: true,
	socks: true,
	http: true,
	direct: true,
	block: true,
	dns: true,
	selector: true,
	urltest: true,
	tor: true,
	ssh: true,
	anytls: true,
	naive: true,
	tailscale: true
};

function is_supported_protocol(proto) {
	return !!SUPPORTED_PROTOCOLS[lc(as_string(proto))];
}

function normalize_outbound_routing_mark(outbound) {
	if (type(outbound) != "object" || !("routing_mark" in outbound))
		return { ok: true };
	let raw = outbound.routing_mark;
	if (raw == null || trim(as_string(raw)) == "") {
		delete outbound.routing_mark;
		return { ok: true };
	}
	let parsed = common.parse_routing_mark(raw);
	if (parsed == null)
		return { ok: false, error: "invalid routing_mark '" + as_string(raw) + "'" };
	outbound.routing_mark = parsed;
	return { ok: true };
}

function copy_subscription_outbound(outbound, new_tag) {
	let copy = {};
	for (let key, value in outbound) {
		if (key != "tag" && key != "remark" && key != "share_link" &&
			key != "__routex_hidden" && key != "__routex_allow_group" && value != null)
			copy[key] = common.strip_null_fields(value);
	}
	if (lc(as_string(copy.type || "")) == "vless" && ("encryption" in copy)) {
		let enc = lc(trim(as_string(copy.encryption)));
		if (enc == "" || enc == "none")
			delete copy.encryption;
	}
	normalize_outbound_routing_mark(copy);
	if (as_string(copy.type || "") == "hysteria2" &&
		type(copy.tls) == "object" &&
		copy.tls.utls != null) {
		let tls = {};
		for (let key, value in copy.tls) {
			if (key != "utls")
				tls[key] = value;
		}
		copy.tls = tls;
	}
	copy.tag = new_tag;
	return copy;
}

function filter_compatible_outbounds(outbounds, opts) {
	opts = opts || {};
	let caps = core_caps.capabilities_for(opts.sing_box_version || "", opts.supports_xhttp);
	let kept = [];
	let skipped = [];

	for (let ob in (outbounds || [])) {
		if (type(ob) != "object" || !is_supported_protocol(ob.type)) {
			push(skipped, { tag: as_string(ob && ob.tag), reason: "unsupported_protocol" });
			continue;
		}
		if (!caps.supports_xhttp && core_caps.outbound_uses_xhttp(ob)) {
			push(skipped, { tag: as_string(ob.tag), reason: "xhttp_requires_extended_or_tachyon" });
			continue;
		}
		if (!core_caps.outbound_vless_encryption_compatible(ob, caps.supports_xhttp, opts.sing_box_version || "")) {
			push(skipped, { tag: as_string(ob.tag), reason: "incompatible_vless_encryption" });
			continue;
		}
		push(kept, ob);
	}

	return { kept, skipped, capabilities: caps };
}

return {
	SUPPORTED_PROTOCOLS,
	is_supported_protocol,
	normalize_outbound_routing_mark,
	copy_subscription_outbound,
	filter_compatible_outbounds
};
