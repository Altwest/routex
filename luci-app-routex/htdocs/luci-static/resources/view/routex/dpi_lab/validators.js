'use strict';
'require baseclass';

var MAX_MEDIA_URL_LEN = 4096;
var MAX_NODES_TEXT_LEN = 4096;
var MAX_NODES_LINES = 50;
var MAX_STRATEGY_LEN = 512;
var UTLS_ALLOWED_PROFILES = ['chrome', 'android', 'ios', 'safari', 'firefox', 'edge'];

function isPrivateOrForbiddenIp(ip) {
	var s = String(ip || '').trim().toLowerCase();
	var m4 = s.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
	if (m4) {
		var a = Number(m4[1]), b = Number(m4[2]), c = Number(m4[3]), d = Number(m4[4]);
		if (a > 255 || b > 255 || c > 255 || d > 255) return true;
		if (a === 0 || a === 10 || a === 127 || a >= 224) return true;
		if (a === 100 && b >= 64 && b <= 127) return true;
		if (a === 169 && b === 254) return true;
		if (a === 172 && b >= 16 && b <= 31) return true;
		if (a === 192 && b === 168) return true;
		if (a === 198 && (b === 18 || b === 19)) return true;
		return false;
	}
	if (s.indexOf(':') >= 0) {
		// IPv4-mapped IPv6 (e.g. ::ffff:127.0.0.1 or ::ffff:7f00:1)
		var mappedV4 = s.match(/^(?:0{0,4}:){0,5}:ffff:(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$/);
		if (mappedV4)
			return isPrivateOrForbiddenIp(mappedV4[1]);
		if (/^(?:0{0,4}:){0,5}:ffff:[0-9a-f]{1,4}:[0-9a-f]{1,4}$/.test(s))
			return true;
		if (s === '::1' || s === '::' || /^f[cd][0-9a-f]{2}:/.test(s) || /^fe[89ab][0-9a-f]:/.test(s) || /^ff/.test(s) || /^2001:0?0?0?2:/.test(s))
			return true;
		// Require global unicast 2000::/3 (matches backend ipv6.is_global_unicast_ipv6)
		if (!/^[23][0-9a-f]{0,3}:/.test(s))
			return true;
		return false;
	}
	return true;
}

function validateUtlsProfileInput(profile) {
	var p = String(profile || '').trim();
	if (!p) return { ok: true, value: 'chrome' };
	if (UTLS_ALLOWED_PROFILES.indexOf(p) < 0)
		return { ok: false, error: 'Unsupported uTLS profile: ' + p };
	return { ok: true, value: p };
}

function validateDomainInput(domain) {
	var d = String(domain || '').trim().toLowerCase();
	if (!d || d.length < 3 || d.length > 253)
		return { ok: false, error: 'Invalid domain length' };
	if (/[ \t\r\n"'`$;|&<>\\]/.test(d))
		return { ok: false, error: 'Domain contains disallowed characters' };
	if (/^(\d{1,3}\.){3}\d{1,3}$/.test(d) || d.indexOf(':') >= 0)
		return { ok: false, error: 'IP literal is not allowed as domain' };
	if (!/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$/.test(d))
		return { ok: false, error: 'Invalid domain format' };
	if (/(^|\.)(localhost|local|lan|internal|home\.arpa|localdomain)$/.test(d))
		return { ok: false, error: 'Local/internal domains are not allowed' };
	return { ok: true, value: d };
}

function validateIpInput(ip) {
	var s = String(ip || '').trim();
	if (!s) return { ok: true, value: '' };
	if (/[ \t\r\n"'`$;|&<>\\]/.test(s))
		return { ok: false, error: 'IP contains disallowed characters' };
	var isV4 = /^(\d{1,3}\.){3}\d{1,3}$/.test(s);
	var isV6 = s.indexOf(':') >= 0 && /^[0-9a-fA-F:.]+$/.test(s) && s.split('::').length <= 2;
	if (!isV4 && !isV6)
		return { ok: false, error: 'Invalid IP format' };
	if (isPrivateOrForbiddenIp(s))
		return { ok: false, error: 'Private, loopback, link-local, ULA, or fake-IP is not allowed' };
	return { ok: true, value: s };
}

function validateMediaUrlInput(url) {
	var u = String(url || '').trim();
	if (!u) return { ok: false, error: 'URL is required' };
	if (u.length > MAX_MEDIA_URL_LEN)
		return { ok: false, error: 'URL exceeds maximum length (' + MAX_MEDIA_URL_LEN + ')' };
	if (/[ \t\r\n"'`$;|<>\\]/.test(u))
		return { ok: false, error: 'URL contains disallowed characters' };
	var m = u.match(/^https:\/\/([A-Za-z0-9._-]+)(?::([0-9]{1,5}))?(\/[A-Za-z0-9._~\/?#@!$&'()*+,;=%-]*)?$/);
	if (!m)
		return { ok: false, error: 'Only HTTPS URLs with a valid hostname are allowed' };
	var host = m[1].toLowerCase();
	var dv = validateDomainInput(host);
	if (!dv.ok) return { ok: false, error: dv.error };
	if (m[2] && Number(m[2]) !== 443)
		return { ok: false, error: 'Only HTTPS port 443 is allowed' };
	return { ok: true, value: u, host: host };
}

function validateStrategyOptInput(opt) {
	var s = String(opt || '').trim();
	if (!s) return { ok: true, value: '' };
	if (s.length > MAX_STRATEGY_LEN)
		return { ok: false, error: 'Strategy options exceed maximum length' };
	if (/[;&|`$<>()#"'\\\n\r]/.test(s))
		return { ok: false, error: 'Strategy options contain disallowed shell characters' };
	return { ok: true, value: s };
}

function validateNodesInput(rawText) {
	var txt = String(rawText || '').trim();
	if (!txt) return { ok: true, items: [], text: '' };
	if (txt.length > MAX_NODES_TEXT_LEN)
		return { ok: false, error: 'Node list exceeds maximum size (' + MAX_NODES_TEXT_LEN + ' chars)' };
	if (/["'`$;|&<>\\]/.test(txt))
		return { ok: false, error: 'Disallowed shell characters in node list' };
	var lines = txt.split(/[\r\n,]+/).map(function(x) { return x.trim(); }).filter(function(x) { return x && x.charAt(0) !== '#'; });
	if (lines.length > MAX_NODES_LINES)
		return { ok: false, error: 'Too many node entries (max ' + MAX_NODES_LINES + ')' };
	for (var i = 0; i < lines.length; i++) {
		if (/[ \t]/.test(lines[i]))
			return { ok: false, error: 'Disallowed whitespace in node entry: ' + lines[i] };
	}
	return { ok: true, items: lines, text: lines.join('\n') };
}

return baseclass.extend({
	MAX_MEDIA_URL_LEN: MAX_MEDIA_URL_LEN,
	MAX_NODES_TEXT_LEN: MAX_NODES_TEXT_LEN,
	MAX_NODES_LINES: MAX_NODES_LINES,
	MAX_STRATEGY_LEN: MAX_STRATEGY_LEN,
	UTLS_ALLOWED_PROFILES: UTLS_ALLOWED_PROFILES,
	isPrivateOrForbiddenIp: isPrivateOrForbiddenIp,
	validateDomainInput: validateDomainInput,
	validateIpInput: validateIpInput,
	validateMediaUrlInput: validateMediaUrlInput,
	validateStrategyOptInput: validateStrategyOptInput,
	validateUtlsProfileInput: validateUtlsProfileInput,
	validateNodesInput: validateNodesInput
});
