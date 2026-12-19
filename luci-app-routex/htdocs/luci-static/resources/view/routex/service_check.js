'use strict';
'require baseclass';
'require form';
'require fs';
'require ui';

var RPC_READ_TIMEOUT_MS = 15000;
var RPC_WRITE_TIMEOUT_MS = 30000;
var POLL_MAX_WAIT_MS = 180000;
var POLL_MAX_ERRORS = 5;

function execDirectWithTimeout(bin, args, timeoutMs, errLabel) {
	var timer = null;
	var rpcPromise = Promise.resolve().then(function() {
		return fs.exec_direct(bin, args);
	}).then(function(out) {
		try { return JSON.parse(out || '{}'); } catch (e) { return { success: false, error: 'Invalid JSON from ' + errLabel }; }
	}).catch(function(err) {
		return { success: false, error: (err && err.message) ? err.message : ('RPC error from ' + errLabel) };
	});
	var timeoutPromise = new Promise(function(resolve) {
		timer = setTimeout(function() {
			resolve({ success: false, error: 'timeout', message: _('Operation timed out') });
		}, timeoutMs);
	});
	return Promise.race([rpcPromise, timeoutPromise]).then(function(res) {
		if (timer !== null) { clearTimeout(timer); timer = null; }
		return res;
	});
}

function callRead(payload) {
	return execDirectWithTimeout('/usr/bin/routex-read', ['service_check_action', JSON.stringify(payload)], RPC_READ_TIMEOUT_MS, 'backend');
}

function callWrite(payload) {
	return execDirectWithTimeout('/usr/bin/routex-config', ['service_check_action', JSON.stringify(payload)], RPC_WRITE_TIMEOUT_MS, 'backend');
}

function callDoctorRead(payload) {
	return execDirectWithTimeout('/usr/bin/routex-read', ['doctor_action', JSON.stringify(payload)], RPC_READ_TIMEOUT_MS, 'Doctor');
}

function callDoctorWrite(payload) {
	return execDirectWithTimeout('/usr/bin/routex-config', ['doctor_action', JSON.stringify(payload)], RPC_WRITE_TIMEOUT_MS, 'Doctor');
}

function statusLabel(st) {
	var map = {
		ok: _('Working'),
		error: _('Failed'),
		warning: _('Warning'),
		unsupported: _('Unsupported'),
		unverifiable: _('Unverifiable'),
		matched: _('Route matches expected'),
		mismatch: _('Route mismatch'),
		unconfirmed: _('Route unconfirmed')
	};
	return map[st] || st || _('Unknown');
}

var SERVICE_ICONS = {
	telegram: '<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="11" fill="#26A5E4"/><path fill="#fff" d="M17.3 7.2l-1.9 9.1c-.1.6-.5.8-1 .5l-2.9-2.1-1.4 1.3c-.2.2-.3.3-.6.3l.2-3 5.4-4.9c.2-.2-.1-.3-.4-.1l-6.7 4.2-2.9-.9c-.6-.2-.6-.6.1-.9l11.2-4.3c.5-.2 1 .1.9.8z"/></svg>',
	youtube: '<svg viewBox="0 0 24 24" width="20" height="20"><rect x="1" y="4" width="22" height="16" rx="4.5" fill="#FF0000"/><path fill="#fff" d="M10 8.8l5.8 3.2-5.8 3.2z"/></svg>',
	instagram: '<svg viewBox="0 0 24 24" width="20" height="20"><defs><linearGradient id="ig-g" x1="0" y1="24" x2="24" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FD5949"/><stop offset="0.5" stop-color="#D6249F"/><stop offset="1" stop-color="#285AEB"/></linearGradient></defs><rect x="2" y="2" width="20" height="20" rx="5.5" fill="url(#ig-g)"/><circle cx="12" cy="12" r="4.2" fill="none" stroke="#fff" stroke-width="1.8"/><circle cx="17.3" cy="6.7" r="1.2" fill="#fff"/></svg>',
	discord: '<svg viewBox="0 0 24 24" width="20" height="20"><rect x="1" y="2" width="22" height="20" rx="5" fill="#5865F2"/><path fill="#fff" d="M17.7 7.6a13 13 0 0 0-3.2-1l-.4.8a12 12 0 0 0-4.2 0l-.4-.8a13 13 0 0 0-3.2 1C4.3 10.6 3.8 13.5 4 16.4a13.2 13.2 0 0 0 4 2l.8-1.3a8.5 8.5 0 0 1-1.3-.6l.3-.2a9.2 9.2 0 0 0 8.4 0l.3.2c-.4.2-.9.4-1.3.6l.8 1.3a13.2 13.2 0 0 0 4-2c.3-3.3-.5-6.2-2.3-8.8zM9.5 14.6c-.8 0-1.4-.7-1.4-1.6s.6-1.6 1.4-1.6 1.4.7 1.4 1.6-.6 1.6-1.4 1.6zm5 0c-.8 0-1.4-.7-1.4-1.6s.6-1.6 1.4-1.6 1.4.7 1.4 1.6-.6 1.6-1.4 1.6z"/></svg>',
	whatsapp: '<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="11" fill="#25D366"/><path fill="#fff" d="M16.6 14.3c-.2-.1-1.5-.7-1.7-.8-.2-.1-.4-.1-.6.1-.2.2-.6.8-.8 1-.1.2-.3.2-.5.1-.2-.1-1.1-.4-2-1.2-.8-.7-1.3-1.5-1.4-1.8-.1-.2 0-.4.1-.5l.4-.5c.1-.2.2-.3.3-.5.1-.2 0-.3 0-.5-.1-.1-.6-1.4-.8-1.9-.2-.5-.4-.4-.6-.4h-.5c-.2 0-.5.1-.7.3-.2.3-.9.9-.9 2.2s1 2.5 1.1 2.7c.1.2 1.9 3 4.7 4.1.7.3 1.2.4 1.6.6.7.2 1.3.2 1.8.1.5-.1 1.5-.6 1.7-1.2.2-.6.2-1.1.1-1.2-.1-.1-.2-.2-.5-.3z"/></svg>',
	github: '<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="11" fill="#24292F"/><path fill="#fff" d="M12 4.5a7.5 7.5 0 0 0-2.4 14.6c.4.1.5-.2.5-.4v-1.4c-2.1.5-2.5-.9-2.5-.9-.3-.9-.8-1.1-.8-1.1-.7-.5.1-.5.1-.5.7.1 1.1.8 1.1.8.7 1.1 1.7.8 2.2.6.1-.5.3-.8.5-1-1.7-.2-3.4-.8-3.4-3.7 0-.8.3-1.5.8-2-.1-.2-.3-1 .1-2 0 0 .6-.2 2.1.8a7.2 7.2 0 0 1 3.8 0c1.5-1 2.1-.8 2.1-.8.4 1 .2 1.8.1 2 .5.5.8 1.2.8 2 0 2.9-1.7 3.5-3.4 3.7.3.2.5.7.5 1.4v2c0 .2.1.5.5.4A7.5 7.5 0 0 0 12 4.5z"/></svg>',
	google: '<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="11" fill="#fff"/><path fill="#EA4335" d="M12 6.8c1.4 0 2.6.5 3.6 1.4l2.7-2.7A9.2 9.2 0 0 0 12 3a9 9 0 0 0-8 4.9l3.1 2.4c.7-2.1 2.6-3.5 4.9-3.5z"/><path fill="#4285F4" d="M20.6 12.2c0-.6-.1-1.3-.2-1.8H12v3.6h4.8c-.2 1.1-.9 2-1.8 2.6l2.9 2.2c1.7-1.6 2.7-3.9 2.7-6.6z"/><path fill="#FBBC05" d="M7.1 13.7A5.4 5.4 0 0 1 6.8 12c0-.6.1-1.2.3-1.7L4 7.9A9 9 0 0 0 3 12c0 1.5.4 2.9 1 4.1l3.1-2.4z"/><path fill="#34A853" d="M12 21c2.4 0 4.5-.8 6-2.2l-2.9-2.2c-.8.5-1.8.9-3.1.9-2.3 0-4.2-1.5-4.9-3.6L4 16.1A9 9 0 0 0 12 21z"/></svg>',
	gemini: '<svg viewBox="0 0 24 24" width="20" height="20"><defs><linearGradient id="gm-g" x1="2" y1="2" x2="22" y2="22" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#4E8CFF"/><stop offset="0.5" stop-color="#9B72CB"/><stop offset="1" stop-color="#D96570"/></linearGradient></defs><path fill="url(#gm-g)" d="M12 1.5C12.8 7.5 16.5 11.2 22.5 12c-6 .8-9.7 4.5-10.5 10.5-.8-6-4.5-9.7-10.5-10.5 6-.8 9.7-4.5 10.5-10.5z"/></svg>',
	tiktok: '<svg viewBox="0 0 24 24" width="20" height="20"><rect x="1" y="1" width="22" height="22" rx="5.5" fill="#111"/><path fill="#25F4EE" d="M14.2 5.2v8.1a2.6 2.6 0 1 1-1.9-2.5V8.6a4.8 4.8 0 1 0 4.1 4.7V9.1a5.4 5.4 0 0 0 3.1 1V7.9a3.3 3.3 0 0 1-3.1-2.7h-2.2z" transform="translate(-0.7,-0.5)"/><path fill="#FE2C55" d="M14.2 5.2v8.1a2.6 2.6 0 1 1-1.9-2.5V8.6a4.8 4.8 0 1 0 4.1 4.7V9.1a5.4 5.4 0 0 0 3.1 1V7.9a3.3 3.3 0 0 1-3.1-2.7h-2.2z" transform="translate(0.7,0.5)"/><path fill="#fff" d="M14.2 5.2v8.1a2.6 2.6 0 1 1-1.9-2.5V8.6a4.8 4.8 0 1 0 4.1 4.7V9.1a5.4 5.4 0 0 0 3.1 1V7.9a3.3 3.3 0 0 1-3.1-2.7h-2.2z"/></svg>',
	facebook: '<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="11" fill="#1877F2"/><path fill="#fff" d="M15.4 15.1l.5-3.1h-3v-2c0-.9.4-1.7 1.8-1.7h1.4V5.6s-1.3-.2-2.5-.2c-2.5 0-4.2 1.5-4.2 4.3V12H6.7v3.1h2.7V22a11 11 0 0 0 3.5 0v-6.9h2.5z"/></svg>',
	x: '<svg viewBox="0 0 24 24" width="20" height="20"><rect x="1" y="1" width="22" height="22" rx="5.5" fill="#111" stroke="#334155" stroke-width="1"/><path fill="#fff" d="M16.9 5.5h2.4l-5.3 6 6.2 8h-4.9l-3.8-5-4.4 5H4.7l5.6-6.4L4.4 5.5h5l3.4 4.6 4.1-4.6zm-.8 12.6h1.3L8.5 6.8H7.1l9 11.3z"/></svg>',
	cloudflare: '<svg viewBox="0 0 24 24" width="20" height="20"><rect x="1" y="2" width="22" height="20" rx="5" fill="#F38020"/><path fill="#fff" d="M16.8 15.8H7.2a2.7 2.7 0 0 1-.4-5.4 4.2 4.2 0 0 1 8-1.1 3.1 3.1 0 0 1 2.8 1.9 2.3 2.3 0 0 1-.8 4.6z"/></svg>',
	default: '<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="9.5" fill="none" stroke="#3b82f6" stroke-width="1.8"/><ellipse cx="12" cy="12" rx="4.5" ry="9.5" fill="none" stroke="#3b82f6" stroke-width="1.5"/><line x1="2.5" y1="12" x2="21.5" y2="12" stroke="#3b82f6" stroke-width="1.5"/></svg>'
};

function renderServiceIcon(id, name) {
	var key = (id || '').toLowerCase();
	var hasBrand = !!SERVICE_ICONS[key];
	var svg = SERVICE_ICONS[key] || SERVICE_ICONS.default;
	var wrap = E('span', { 'class': 'rxsc-svc-icon', 'title': name || id || '' });
	wrap.innerHTML = svg;
	if (hasBrand) return wrap;
	return E('span', { 'class': 'rxsc-svc-head', 'title': name || id || '' }, [
		wrap,
		E('strong', { 'style': 'color:var(--text);font-size:13px;' }, name || id)
	]);
}

var COUNTRY_NAMES = {
	EE: 'Эстония', DE: 'Германия', NL: 'Нидерланды', US: 'США', FI: 'Финляндия',
	SE: 'Швеция', GB: 'Великобритания', FR: 'Франция', PL: 'Польша', LV: 'Латвия',
	LT: 'Литва', TR: 'Турция', JP: 'Япония', SG: 'Сингапур', CA: 'Канада',
	CH: 'Швейцария', AT: 'Австрия', CZ: 'Чехия', NO: 'Норвегия', IT: 'Италия',
	ES: 'Испания', UA: 'Украина', RU: 'Россия', KZ: 'Казахстан', AE: 'ОАЭ',
	HK: 'Гонконг', KR: 'Южная Корея', AU: 'Австралия', BG: 'Болгария', RO: 'Румыния',
	MD: 'Молдова', GE: 'Грузия', AM: 'Армения', IE: 'Ирландия', BE: 'Бельгия',
	BY: 'Беларусь', PT: 'Португалия', GR: 'Греция', HU: 'Венгрия', SK: 'Словакия',
	SI: 'Словения', HR: 'Хорватия', RS: 'Сербия', DK: 'Дания', IS: 'Исландия',
	LU: 'Люксембург', MT: 'Мальта', CY: 'Кипр', IL: 'Израиль', BR: 'Бразилия',
	IN: 'Индия', MX: 'Мексика', AR: 'Аргентина', CL: 'Чили', TW: 'Тайвань',
	VN: 'Вьетнам', TH: 'Таиланд', ID: 'Индонезия', MY: 'Малайзия', PH: 'Филиппины',
	NZ: 'Новая Зеландия', ZA: 'ЮАР', EG: 'Египет', SA: 'Саудовская Аравия',
	QA: 'Катар', UZ: 'Узбекистан', AZ: 'Азербайджан', KG: 'Киргизия', AL: 'Албания',
	BA: 'Босния и Герцеговина', ME: 'Черногория', MK: 'Северная Македония'
};

var COUNTRY_KEYWORDS = [
	['EE', /эстон|estonia|tallinn|таллин/i], ['DE', /герман|germany|frankfurt|франкфурт|berlin|берлин/i],
	['NL', /нидерланд|netherlands|amsterdam|амстердам|holland/i], ['US', /сша|usa|united states|new york|los angeles|dallas|miami/i],
	['FI', /финлянд|finland|helsinki|хельсинки/i], ['SE', /швец|sweden|stockholm|стокгольм/i],
	['GB', /великобрит|united kingdom|london|лондон|\buk\b/i], ['FR', /франц|france|paris|париж/i],
	['PL', /польш|poland|warsaw|варшав/i], ['LV', /латв|latvia|riga|рига/i],
	['LT', /литв|lithuania|vilnius|вильнюс/i], ['TR', /турц|turkey|istanbul|стамбул/i],
	['JP', /япон|japan|tokyo|токио/i], ['SG', /сингапур|singapore/i],
	['CA', /канад|canada|toronto|montreal/i], ['CH', /швейцар|switzerland|zurich|цюрих/i],
	['AT', /австр|austria|vienna|вена/i], ['CZ', /чехи|czech|prague|прага/i],
	['NO', /норвег|norway|oslo|осло/i], ['IT', /итал|italy|milan|rome/i],
	['ES', /испан|spain|madrid|barcelona/i], ['UA', /украин|ukraine|kyiv/i],
	['RU', /росси|russia|moscow|москв/i], ['KZ', /казахстан|kazakhstan|almaty/i],
	['AE', /оаэ|uae|dubai|дубай/i], ['HK', /гонконг|hong kong/i],
	['BG', /болгар|bulgaria|sofia/i], ['RO', /румын|romania|bucharest/i],
	['BY', /беларус|belarus|minsk|минск/i]
];

var FLAG_SVGS = {
	EE: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#0072CE"/><rect y="5" width="21" height="5" fill="#111"/><rect y="10" width="21" height="5" fill="#fff"/></svg>',
	DE: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#111"/><rect y="5" width="21" height="5" fill="#DD0000"/><rect y="10" width="21" height="5" fill="#FFCE00"/></svg>',
	NL: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#AE1C28"/><rect y="5" width="21" height="5" fill="#fff"/><rect y="10" width="21" height="5" fill="#21468B"/></svg>',
	FR: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="7" height="15" fill="#002395"/><rect x="7" width="7" height="15" fill="#fff"/><rect x="14" width="7" height="15" fill="#ED2939"/></svg>',
	IT: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="7" height="15" fill="#009246"/><rect x="7" width="7" height="15" fill="#fff"/><rect x="14" width="7" height="15" fill="#CE2B37"/></svg>',
	PL: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="7.5" fill="#fff"/><rect y="7.5" width="21" height="7.5" fill="#DC143C"/></svg>',
	UA: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="7.5" fill="#0057B7"/><rect y="7.5" width="21" height="7.5" fill="#FFD700"/></svg>',
	RU: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#fff"/><rect y="5" width="21" height="5" fill="#0039A6"/><rect y="10" width="21" height="5" fill="#D52B1E"/></svg>',
	FI: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#fff"/><rect x="5" width="3.5" height="15" fill="#003580"/><rect y="5.8" width="21" height="3.5" fill="#003580"/></svg>',
	SE: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#006AA7"/><rect x="5" width="3" height="15" fill="#FECC00"/><rect y="6" width="21" height="3" fill="#FECC00"/></svg>',
	LV: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#9E3039"/><rect y="6" width="21" height="3" fill="#fff"/></svg>',
	LT: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#FDB913"/><rect y="5" width="21" height="5" fill="#006A44"/><rect y="10" width="21" height="5" fill="#C1272D"/></svg>',
	AT: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#ED2939"/><rect y="5" width="21" height="5" fill="#fff"/><rect y="10" width="21" height="5" fill="#ED2939"/></svg>',
	CH: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#D52B1E"/><rect x="9" y="3" width="3" height="9" fill="#fff"/><rect x="6" y="6" width="9" height="3" fill="#fff"/></svg>',
	JP: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#fff"/><circle cx="10.5" cy="7.5" r="4" fill="#BC002D"/></svg>',
	US: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#B22234"/><rect y="2" width="21" height="2" fill="#fff"/><rect y="6" width="21" height="2" fill="#fff"/><rect y="10" width="21" height="2" fill="#fff"/><rect width="9" height="8" fill="#3C3B6E"/></svg>',
	GB: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#012169"/><path stroke="#fff" stroke-width="2.5" d="M0 0l21 15M21 0L0 15"/><path stroke="#C8102E" stroke-width="1.2" d="M0 0l21 15M21 0L0 15"/><rect x="8.5" width="4" height="15" fill="#fff"/><rect y="5.5" width="21" height="4" fill="#fff"/><rect x="9.3" width="2.4" height="15" fill="#C8102E"/><rect y="6.3" width="21" height="2.4" fill="#C8102E"/></svg>',
	TR: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="15" fill="#E30A17"/><circle cx="8.5" cy="7.5" r="3.6" fill="#fff"/><circle cx="9.6" cy="7.5" r="2.9" fill="#E30A17"/><circle cx="12.8" cy="7.5" r="1.1" fill="#fff"/></svg>',
	BG: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="5" fill="#fff"/><rect y="5" width="21" height="5" fill="#00966E"/><rect y="10" width="21" height="5" fill="#D62612"/></svg>',
	RO: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="7" height="15" fill="#002B7F"/><rect x="7" width="7" height="15" fill="#FCD116"/><rect x="14" width="7" height="15" fill="#CE1126"/></svg>',
	ES: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="3.8" fill="#AA151B"/><rect y="3.8" width="21" height="7.4" fill="#F1BF00"/><rect y="11.2" width="21" height="3.8" fill="#AA151B"/></svg>',
	CZ: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="7.5" fill="#fff"/><rect y="7.5" width="21" height="7.5" fill="#D7141A"/><polygon points="0,0 10,7.5 0,15" fill="#11457E"/></svg>',
	BY: '<svg viewBox="0 0 21 15" width="18" height="13"><rect width="21" height="10" fill="#CF101A"/><rect y="10" width="21" height="5" fill="#007C30"/><rect width="3.2" height="15" fill="#fff"/><path d="M0.6 1.5l1 1.5-1 1.5 1 1.5-1 1.5 1 1.5-1 1.5 1 1.5-1 1.5" stroke="#CF101A" stroke-width="0.9" fill="none"/></svg>'
};

function detectCountryFromOutbound(outbound) {
	if (!outbound) return null;
	var s = String(outbound);
	// 1. Decode Regional Indicator emoji pair (e.g. 🇪🇪 -> EE)
	var chars = Array.from(s);
	for (var i = 0; i < chars.length - 1; i++) {
		var c1 = chars[i].codePointAt(0);
		var c2 = chars[i + 1].codePointAt(0);
		if (c1 >= 0x1F1E6 && c1 <= 0x1F1FF && c2 >= 0x1F1E6 && c2 <= 0x1F1FF) {
			var code = String.fromCharCode(65 + (c1 - 0x1F1E6)) + String.fromCharCode(65 + (c2 - 0x1F1E6));
			return { code: code, name: COUNTRY_NAMES[code] || code };
		}
	}
	// 2. Match country/city keywords
	for (var k = 0; k < COUNTRY_KEYWORDS.length; k++) {
		if (COUNTRY_KEYWORDS[k][1].test(s)) {
			var cc = COUNTRY_KEYWORDS[k][0];
			return { code: cc, name: COUNTRY_NAMES[cc] || cc };
		}
	}
	return null;
}

function countryCodeToEmoji(code) {
	if (!code || code.length !== 2) return '';
	var c = code.toUpperCase();
	var a = c.charCodeAt(0) - 65;
	var b = c.charCodeAt(1) - 65;
	if (a < 0 || a > 25 || b < 0 || b > 25) return '';
	return String.fromCodePoint(0x1F1E6 + a, 0x1F1E6 + b);
}

function renderOutboundBadge(outbound) {
	if (!outbound) return E('span', {}, _('outbound unknown'));
	var country = detectCountryFromOutbound(outbound);
	if (!country) return E('span', { 'title': outbound }, outbound);
	var flagEl = E('span', { 'class': 'rxsc-flag' });
	if (FLAG_SVGS[country.code]) {
		flagEl.innerHTML = FLAG_SVGS[country.code];
	} else {
		var emoji = countryCodeToEmoji(country.code);
		if (emoji) {
			flagEl.textContent = emoji;
			flagEl.className = 'rxsc-flag rxsc-flag-emoji';
		} else {
			flagEl.textContent = country.code;
			flagEl.className = 'rxsc-flag rxsc-flag-code';
		}
	}
	return E('span', { 'class': 'rxsc-country-badge', 'title': outbound }, [
		flagEl,
		E('span', {}, country.name)
	]);
}

function injectStyles() {
	if (document.getElementById('rxsc-styles')) return;
	var css = [
		"@font-face { font-family: 'TwemojiCountryFlags'; src: url('/luci-static/resources/view/routex/fonts/TwemojiCountryFlags.woff2') format('woff2'); font-display: swap; }",
		'.rxsc-root { --bg: #0f1117; --surface: #161922; --surface-soft: #1d212e; --border: #2a3042; --text: #e6e9f2; --muted: #9aa3b8; --accent: #3b82f6; --ok: #22c55e; --warn: #f59e0b; --err: #ef4444; --info: #64748b; color: var(--text); font-family: system-ui, -apple-system, sans-serif; max-width: 1120px; margin: 0 auto; padding: 12px 0; }',
		'.rxsc-root.rxsc-light { --bg: #f8fafc; --surface: #ffffff; --surface-soft: #f1f5f9; --border: #cbd5e1; --text: #0f172a; --muted: #475569; }',
		'.rxsc-hero { background: var(--surface); border: 1px solid var(--border); border-radius: 14px; padding: 20px; text-align: center; margin-bottom: 16px; }',
		'.rxsc-hero h2 { margin: 0 0 8px 0; font-size: 22px; font-weight: 700; color: var(--text); }',
		'.rxsc-hero p { margin: 0 auto 12px; max-width: 680px; color: var(--muted); font-size: 13px; line-height: 1.5; }',
		'.rxsc-pills { display: flex; flex-wrap: wrap; gap: 8px; justify-content: center; margin-top: 10px; }',
		'.rxsc-pill { background: var(--surface-soft); border: 1px solid var(--border); border-radius: 999px; padding: 4px 12px; font-size: 12px; color: var(--text); }',
		'.rxsc-theme-bar { display: inline-flex; background: var(--surface-soft); border: 1px solid var(--border); border-radius: 999px; padding: 3px; gap: 4px; margin-bottom: 10px; }',
		'.rxsc-theme-btn { background: transparent; border: none; color: var(--muted); padding: 4px 12px; border-radius: 999px; cursor: pointer; font-size: 12px; }',
		'.rxsc-theme-btn.active { background: var(--accent); color: #fff; }',
		'.rxsc-tabs { display: flex; flex-wrap: wrap; gap: 6px; background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 6px; margin-bottom: 16px; }',
		'.rxsc-tab { background: transparent; border: none; color: var(--muted); padding: 8px 16px; border-radius: 8px; cursor: pointer; font-size: 13px; font-weight: 600; transition: 0.15s; }',
		'.rxsc-tab.active { background: var(--accent); color: #fff; }',
		'.rxsc-card { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 16px; margin-bottom: 14px; }',
		'.rxsc-card h3 { margin: 0 0 12px 0; font-size: 15px; font-weight: 600; color: var(--text); display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: 8px; }',
		'.rxsc-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 10px; }',
		'.rxsc-tile { background: var(--surface-soft); border: 1px solid var(--border); border-radius: 10px; padding: 12px; min-width: 0; }',
		'.rxsc-tile-title { font-size: 12px; color: var(--muted); margin-bottom: 4px; display: flex; justify-content: space-between; align-items: center; gap: 6px; }',
		'.rxsc-tile-val { font-size: 14px; font-weight: 600; color: var(--text); overflow-wrap: anywhere; }',
		'.rxsc-tile-sub { font-size: 11px; color: var(--muted); margin-top: 4px; overflow-wrap: anywhere; }',
		'.rxsc-badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 11px; font-weight: 600; }',
		'.rxsc-b-ok, .rxsc-b-matched { background: rgba(34,197,94,0.18); color: #4ade80; border: 1px solid rgba(34,197,94,0.35); }',
		'.rxsc-b-warning, .rxsc-b-unconfirmed { background: rgba(245,158,11,0.18); color: #fbbf24; border: 1px solid rgba(245,158,11,0.35); }',
		'.rxsc-b-error, .rxsc-b-mismatch { background: rgba(239,68,68,0.18); color: #f87171; border: 1px solid rgba(239,68,68,0.35); }',
		'.rxsc-b-unsupported, .rxsc-b-unverifiable { background: rgba(100,116,139,0.2); color: #94a3b8; border: 1px solid rgba(100,116,139,0.35); }',
		'.rxsc-btn { background: var(--surface-soft); color: var(--text); border: 1px solid var(--border); border-radius: 8px; padding: 7px 14px; font-size: 13px; cursor: pointer; font-weight: 500; }',
		'.rxsc-btn:hover { border-color: var(--accent); }',
		'.rxsc-btn-primary { background: var(--accent); border-color: var(--accent); color: #fff; }',
		'.rxsc-btn-danger { background: rgba(239,68,68,0.18); border-color: rgba(239,68,68,0.45); color: #f87171; }',
		'.rxsc-row { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }',
		'.rxsc-input, .rxsc-select, .rxsc-textarea { background: var(--surface-soft); color: var(--text); border: 1px solid var(--border); border-radius: 8px; padding: 7px 10px; font-size: 13px; }',
		'.rxsc-textarea { width: 100%; min-height: 180px; font-family: monospace; font-size: 12px; box-sizing: border-box; }',
		'.rxsc-svc-card { background: var(--surface-soft); border: 1px solid var(--border); border-radius: 10px; padding: 12px; cursor: pointer; }',
		'.rxsc-svc-card:hover { border-color: var(--accent); }',
		'.rxsc-svc-head { display: inline-flex; align-items: center; gap: 8px; }',
		'.rxsc-svc-icon { display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border-radius: 7px; flex-shrink: 0; }',
		'.rxsc-svc-icon svg { width: 26px; height: 26px; display: block; }',
		'.rxsc-country-badge { display: inline-flex; align-items: center; gap: 5px; vertical-align: middle; color: var(--text); font-weight: 500; }',
		'.rxsc-flag { display: inline-flex; align-items: center; border-radius: 2px; overflow: hidden; box-shadow: 0 0 0 1px rgba(255,255,255,0.15); }',
		'.rxsc-flag-emoji { font-family: "TwemojiCountryFlags", "Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji", sans-serif; font-size: 16px; line-height: 1; box-shadow: none; }',
		'.rxsc-flag-code { background: var(--surface); padding: 0 4px; font-size: 10px; font-weight: 700; }',
		'.rxsc-svc-details { margin-top: 10px; padding-top: 10px; border-top: 1px solid var(--border); font-size: 12px; cursor: default; }',
		'.rxsc-stage { display: inline-block; padding: 2px 6px; border-radius: 4px; margin-right: 4px; font-size: 11px; font-weight: 600; background: var(--surface); border: 1px solid var(--border); }',
		'.rxsc-progress { width: 100%; height: 8px; background: var(--surface-soft); border-radius: 999px; overflow: hidden; margin: 8px 0; }',
		'.rxsc-progress-bar { height: 100%; background: var(--accent); transition: width 0.2s; }',
		'.rxsc-table { width: 100%; border-collapse: separate; border-spacing: 0; font-size: 12px; background: var(--surface-soft) !important; border: 1px solid var(--border) !important; border-radius: 10px; overflow: hidden; color: var(--text) !important; }',
		'.rxsc-table thead, .rxsc-table tbody, .rxsc-table tr { background: transparent !important; border: none !important; }',
		'.rxsc-table th, .rxsc-table td { text-align: left; padding: 10px 12px !important; border: none !important; border-bottom: 1px solid var(--border) !important; background: transparent !important; color: var(--text) !important; vertical-align: middle; }',
		'.rxsc-table thead th { background: var(--surface) !important; color: var(--muted) !important; font-weight: 600; font-size: 11px; text-transform: uppercase; letter-spacing: 0.03em; }',
		'.rxsc-table tbody tr:last-child td { border-bottom: none !important; }',
		'.rxsc-table tbody tr:hover td { background: rgba(59,130,246,0.08) !important; }',
		'.rxsc-fastest td { background: rgba(34,197,94,0.12) !important; }',
		'.rxsc-pre { background: var(--surface-soft); border: 1px solid var(--border); border-radius: 8px; padding: 10px; font-size: 11px; overflow-x: auto; white-space: pre-wrap; color: var(--text); }'
	].join('\n');
	var style = document.createElement('style');
	style.id = 'rxsc-styles';
	style.textContent = css;
	document.head.appendChild(style);
}

var ServiceCheckApp = {
	state: {
		tab: 'overview',
		theme: localStorage.getItem('rxsc_theme') || 'dark',
		mode: 'router',
		overview: null,
		dnsChain: null,
		checkJobId: null,
		checkState: null,
		dnsJobId: null,
		dnsState: null,
		customResult: null,
		history: [],
		historyDiff: null,
		profiles: null,
		report: null,
		doctorProposals: null,
		doctorLoading: false,
		openTiles: {},
		pollTimer: null
	},

	mount: function(container) {
		var self = this;
		injectStyles();
		this.container = container;
		this.container.className = 'rxsc-root' + (this.state.theme === 'light' ? ' rxsc-light' : '');
		this.container.innerHTML = '<div class="rxsc-card">' + _('Loading Service Check...') + '</div>';
		Promise.all([
			callRead({ action: 'overview' }),
			callRead({ action: 'history_list' }),
			callRead({ action: 'profiles_get' })
		]).then(function(data) {
			if (data[0] && data[0].success) self.state.overview = data[0].overview;
			if (data[1] && data[1].success) {
				self.state.history = data[1].history || [];
				self.state.historyDiff = data[1].diff || null;
			}
			if (data[2] && data[2].success) self.state.profiles = data[2].data || { version: 1, profiles: [] };
			self.redraw();
		}).catch(function() {
			self.redraw();
		});
	},

	setTheme: function(t) {
		this.state.theme = t;
		localStorage.setItem('rxsc_theme', t);
		this.container.className = 'rxsc-root' + (t === 'light' ? ' rxsc-light' : '');
		this.redraw();
	},

	redraw: function() {
		var self = this;
		var s = this.state;
		var ov = s.overview || {};
		var core = ov.active_core || {};

		var nodes = [];

		// Hero header
		nodes.push(E('div', { 'class': 'rxsc-hero' }, [
			E('h2', {}, _('RouteX Service Check')),
			E('div', { 'class': 'rxsc-theme-bar' }, [
				E('button', { 'class': 'rxsc-theme-btn' + (s.theme === 'auto' ? ' active' : ''), 'click': function() { self.setTheme('auto'); } }, _('LuCI')),
				E('button', { 'class': 'rxsc-theme-btn' + (s.theme === 'light' ? ' active' : ''), 'click': function() { self.setTheme('light'); } }, _('Light')),
				E('button', { 'class': 'rxsc-theme-btn' + (s.theme === 'dark' ? ' active' : ''), 'click': function() { self.setTheme('dark'); } }, _('Dark'))
			]),
			E('p', {}, _('Diagnoses the full traffic path from the router to target services: DNS, TCP, TLS, HTTP, UDP/QUIC, and routing telemetry.')),
			E('div', { 'class': 'rxsc-pills' }, [
				E('span', { 'class': 'rxsc-pill' }, 'RouteX ' + (ov.routex_version || 'unknown')),
				E('span', { 'class': 'rxsc-pill' }, _('Core') + ': ' + (core.name || 'none') + ' ' + (core.version || '')),
				E('span', { 'class': 'rxsc-pill' }, 'Clash API: ' + statusLabel(ov.clash_api && ov.clash_api.status)),
				E('span', { 'class': 'rxsc-pill' }, 'DNS: ' + statusLabel(ov.dns && ov.dns.status))
			])
		]));

		// 5 Tabs
		var tabs = [
			['overview', _('Overview')],
			['services', _('Service Check')],
			['dns', _('DNS Test')],
			['routing', _('Routing')],
			['history', _('History & Reports')]
		];
		nodes.push(E('div', { 'class': 'rxsc-tabs' }, tabs.map(function(t) {
			return E('button', {
				'class': 'rxsc-tab' + (s.tab === t[0] ? ' active' : ''),
				'click': function() { s.tab = t[0]; self.redraw(); }
			}, t[1]);
		})));

		if (s.tab === 'overview') nodes.push(this.renderOverview());
		else if (s.tab === 'services') nodes.push(this.renderServices());
		else if (s.tab === 'dns') nodes.push(this.renderDns());
		else if (s.tab === 'routing') nodes.push(this.renderRouting());
		else if (s.tab === 'history') nodes.push(this.renderHistory());

		this.container.innerHTML = '';
		nodes.forEach(function(n) { self.container.appendChild(n); });
	},

	makeBadge: function(st) {
		return E('span', { 'class': 'rxsc-badge rxsc-b-' + (st || 'unverifiable') }, statusLabel(st));
	},

	renderOverview: function() {
		var self = this;
		var ov = this.state.overview || {};
		var core = ov.active_core || {};

		var tiles = [
			[_('RouteX Version'), ov.routex_version || 'unknown', 'ok', ''],
			[_('Active Core'), (core.name || 'none') + ' ' + (core.version || ''), core.status, core.detail || ''],
			[_('RouteX Service'), statusLabel(ov.routex_service && ov.routex_service.status), ov.routex_service && ov.routex_service.status, ov.routex_service && ov.routex_service.detail],
			[_('Config Check'), statusLabel(ov.config_check && ov.config_check.status), ov.config_check && ov.config_check.status, ov.config_check && ov.config_check.detail],
			[_('Clash API'), statusLabel(ov.clash_api && ov.clash_api.status), ov.clash_api && ov.clash_api.status, ov.clash_api && ov.clash_api.detail],
			[_('DNS'), statusLabel(ov.dns && ov.dns.status), ov.dns && ov.dns.status, ov.dns && ov.dns.detail],
			[_('FakeIP'), statusLabel(ov.fakeip && ov.fakeip.status), ov.fakeip && ov.fakeip.status, ov.fakeip && ov.fakeip.detail],
			[_('dnsmasq'), statusLabel(ov.dnsmasq && ov.dnsmasq.status), ov.dnsmasq && ov.dnsmasq.status, ov.dnsmasq && ov.dnsmasq.detail],
			[_('nftables'), statusLabel(ov.nftables && ov.nftables.status), ov.nftables && ov.nftables.status, ov.nftables && ov.nftables.detail],
			[_('TProxy'), statusLabel(ov.tproxy && ov.tproxy.status), ov.tproxy && ov.tproxy.status, ov.tproxy && ov.tproxy.detail],
			[_('Network Interfaces'), statusLabel(ov.interfaces && ov.interfaces.status), ov.interfaces && ov.interfaces.status, ov.interfaces && ov.interfaces.detail]
		];

		return E('div', {}, [
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, [
					E('span', {}, _('System Diagnostics')),
					E('div', { 'class': 'rxsc-row' }, [
						E('button', { 'class': 'rxsc-btn', 'click': function() {
							callRead({ action: 'overview' }).then(function(r) {
								if (r.success) { self.state.overview = r.overview; self.redraw(); }
							});
						} }, _('Refresh')),
						E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() {
							self.state.tab = 'services';
							self.startServiceCheck();
						} }, _('Run Full Check'))
					])
				]),
				E('div', { 'class': 'rxsc-grid' }, tiles.map(function(t) {
					return E('div', { 'class': 'rxsc-tile' }, [
						E('div', { 'class': 'rxsc-tile-title' }, [ E('span', {}, t[0]), self.makeBadge(t[2]) ]),
						E('div', { 'class': 'rxsc-tile-val' }, t[1] || '-'),
						t[3] ? E('div', { 'class': 'rxsc-tile-sub' }, t[3]) : ''
					]);
				}))
			]),
			this.renderDoctorHandoffCard()
		]);
	},

	analyzeInDoctor: function() {
		var self = this;
		this.state.doctorLoading = true;
		this.redraw();
		callRead({ action: 'doctor_handoff' }).then(function(h) {
			if (!h || !h.success) {
				self.state.doctorLoading = false;
				self.state.doctorProposals = [];
				self.redraw();
				return;
			}
			return callDoctorRead({ action: 'service_check_propose', findings: h.findings || [] }).then(function(p) {
				self.state.doctorLoading = false;
				self.state.doctorProposals = (p && p.success && Array.isArray(p.proposals)) ? p.proposals : [];
				self.redraw();
			});
		}).catch(function() {
			self.state.doctorLoading = false;
			self.redraw();
		});
	},

	confirmDoctorFix: function(prop) {
		var self = this;
		ui.showModal(_('Confirm RouteX Doctor Fix'), [
			E('p', {}, prop.title),
			E('p', { 'style': 'color:#9aa3b8;font-size:13px;' }, prop.description),
			E('pre', { 'class': 'rxsc-pre' }, _('Action') + ': ' + prop.command_summary + '\n' + _('Finding') + ': ' + prop.finding_detail),
			E('div', { 'class': 'right', 'style': 'margin-top:14px;display:flex;gap:8px;justify-content:flex-end;' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
				E('button', { 'class': 'btn cbi-button-action', 'click': function() {
					ui.hideModal();
					callDoctorWrite({ action: 'service_check_apply_fix', fix_id: prop.fix_id, confirmed: true }).then(function(res) {
						ui.addNotification(null, E('p', {}, (res && res.message) || _('Fix completed')));
						callRead({ action: 'overview' }).then(function(ov) {
							if (ov && ov.success) self.state.overview = ov.overview;
							self.analyzeInDoctor();
						});
					});
				} }, _('Confirm & Apply'))
			])
		]);
	},

	renderDoctorHandoffCard: function() {
		var self = this;
		var s = this.state;
		var props = s.doctorProposals;
		return E('div', { 'class': 'rxsc-card' }, [
			E('h3', {}, [
				E('span', {}, _('RouteX Doctor — Safe Fix Proposals')),
				E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'disabled': s.doctorLoading ? 'disabled' : null, 'click': function() { self.analyzeInDoctor(); } },
					s.doctorLoading ? _('Analyzing...') : _('Send Findings to Doctor'))
			]),
			props === null
				? E('div', { 'class': 'rxsc-tile-sub' }, _('Click "Send Findings to Doctor" to get safe fix proposals. Fixes are never applied without your explicit confirmation.'))
				: (props.length === 0
					? E('div', { 'class': 'rxsc-tile-sub', 'style': 'color:#4ade80;' }, _('No issues requiring fixes were found.'))
					: E('div', { 'style': 'display:flex;flex-direction:column;gap:8px;' }, props.map(function(p) {
						return E('div', { 'class': 'rxsc-tile' }, [
							E('div', { 'class': 'rxsc-tile-title' }, [
								E('strong', { 'style': 'color:var(--text);font-size:13px;' }, p.title),
								E('span', { 'class': 'rxsc-badge rxsc-b-' + (p.severity === 'error' ? 'error' : 'warning') }, _('Level') + ' ' + p.safety_level)
							]),
							E('div', { 'class': 'rxsc-tile-sub' }, p.description),
							E('div', { 'class': 'rxsc-tile-sub' }, _('Detail') + ': ' + p.finding_detail + ' | ' + _('Command') + ': ' + p.command_summary),
							p.auto_applicable
								? E('div', { 'style': 'margin-top:8px;' }, [
									E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() { self.confirmDoctorFix(p); } }, _('Apply with Confirmation...'))
								])
								: E('div', { 'class': 'rxsc-tile-sub', 'style': 'color:#fbbf24;margin-top:4px;' }, _('Manual review required'))
						]);
					})))
		]);
	},

	startServiceCheck: function() {
		var self = this;
		callWrite({ action: 'start_check', mode: this.state.mode }).then(function(r) {
			if (!r.success) {
				ui.addNotification(null, E('p', {}, r.error || _('Failed to start check')));
				return;
			}
			self.state.checkJobId = r.job_id;
			self.state.checkState = r.state;
			self.redraw();
			self.pollJob('check');
		});
	},

	startDnsTest: function(domain) {
		var self = this;
		callWrite({ action: 'start_dns', domain: domain || 'cloudflare.com' }).then(function(r) {
			if (!r.success) {
				ui.addNotification(null, E('p', {}, r.error || _('Failed to start DNS test')));
				return;
			}
			self.state.dnsJobId = r.job_id;
			self.state.dnsState = r.state;
			self.redraw();
			self.pollJob('dns');
		});
	},

	isScreenVisible: function() {
		if (!this.root || !this.root.isConnected || document.hidden) return false;
		if (this.root.closest && this.root.closest('[data-tab-active="false"]')) return false;
		return this.root.offsetParent !== null;
	},

	stopPollJob: function(kind) {
		this._pollTimers = this._pollTimers || {};
		this._pollStartedAt = this._pollStartedAt || {};
		this._pollErrors = this._pollErrors || {};
		var kinds = kind ? [kind] : ['check', 'dns'];
		for (var i = 0; i < kinds.length; i++) {
			var k = kinds[i];
			if (this._pollTimers[k]) {
				clearTimeout(this._pollTimers[k]);
				this._pollTimers[k] = null;
			}
			this._pollStartedAt[k] = 0;
			this._pollErrors[k] = 0;
		}
		if (this.root) {
			var active = !!(this._pollTimers.check || this._pollTimers.dns);
			this.root.setAttribute('data-rx-screen-polling', active ? '1' : '0');
		}
	},

	ensureLifecycleBound: function() {
		if (this._lifecycleBound || typeof window === 'undefined') return;
		this._lifecycleBound = true;
		var self = this;
		if (typeof window.__rxSvcCheckLifecycle === 'function') {
			window.removeEventListener('routex:screen-changed', window.__rxSvcCheckLifecycle);
			document.removeEventListener('visibilitychange', window.__rxSvcCheckLifecycle);
		}
		window.__rxSvcCheckLifecycle = function() {
			if (!self.isScreenVisible()) {
				self.stopPollJob();
				return;
			}
			var cs = self.state.checkState;
			if (self.state.checkJobId && cs && (cs.status === 'running' || cs.status === 'queued')) {
				self.pollJob('check');
			}
			var ds = self.state.dnsState;
			if (self.state.dnsJobId && ds && (ds.status === 'running' || ds.status === 'queued')) {
				self.pollJob('dns');
			}
		};
		window.addEventListener('routex:screen-changed', window.__rxSvcCheckLifecycle);
		document.addEventListener('visibilitychange', window.__rxSvcCheckLifecycle);
	},

	pollJob: function(kind) {
		var self = this;
		self.ensureLifecycleBound();
		self._pollTimers = self._pollTimers || {};
		self._pollStartedAt = self._pollStartedAt || {};
		self._pollErrors = self._pollErrors || {};
		var jobId = kind === 'dns' ? this.state.dnsJobId : this.state.checkJobId;
		if (!jobId) {
			self.stopPollJob(kind);
			return;
		}
		if (self._pollTimers[kind]) {
			clearTimeout(self._pollTimers[kind]);
			self._pollTimers[kind] = null;
		}
		if (!self.isScreenVisible()) {
			self.stopPollJob(kind);
			return;
		}
		if (!self._pollStartedAt[kind])
			self._pollStartedAt[kind] = Date.now();
		if (Date.now() - self._pollStartedAt[kind] >= POLL_MAX_WAIT_MS) {
			self.stopPollJob(kind);
			return;
		}
		if (self.root) self.root.setAttribute('data-rx-screen-polling', '1');
		self._pollTimers[kind] = setTimeout(function() {
			self._pollTimers[kind] = null;
			if (!self.isScreenVisible()) { self.stopPollJob(kind); return; }
			callRead({ action: 'job_status', job_id: jobId }).then(function(r) {
				if (!r || !r.success || !r.state) {
					self._pollErrors[kind] = (self._pollErrors[kind] || 0) + 1;
					if (self._pollErrors[kind] >= POLL_MAX_ERRORS || (r && r.error === 'Job not found')) {
						self.stopPollJob(kind);
						return;
					}
					self.pollJob(kind);
					return;
				}
				self._pollErrors[kind] = 0;
				if (kind === 'dns') self.state.dnsState = r.state;
				else self.state.checkState = r.state;
				self.redraw();
				if (r.state.status === 'running' || r.state.status === 'queued') {
					self.pollJob(kind);
				} else {
					self.stopPollJob(kind);
					if (kind === 'check') {
						callRead({ action: 'history_list' }).then(function(h) {
							if (h && h.success) {
								self.state.history = h.history || [];
								self.state.historyDiff = h.diff || null;
								self.redraw();
							}
						}).catch(function() {});
					}
				}
			}).catch(function() {
				self._pollErrors[kind] = (self._pollErrors[kind] || 0) + 1;
				if (self._pollErrors[kind] >= POLL_MAX_ERRORS) {
					self.stopPollJob(kind);
					return;
				}
				self.pollJob(kind);
			});
		}, 1500);
	},

	cancelJob: function(kind) {
		var self = this;
		var jobId = kind === 'dns' ? this.state.dnsJobId : this.state.checkJobId;
		if (!jobId) return;
		callWrite({ action: 'cancel_job', job_id: jobId }).then(function(r) {
			if (r.success && r.state) {
				if (kind === 'dns') self.state.dnsState = r.state;
				else self.state.checkState = r.state;
				self.redraw();
			}
		});
	},

	renderServices: function() {
		var self = this;
		var s = this.state;
		var st = s.checkState;
		var running = st && (st.status === 'running' || st.status === 'queued');
		var services = (st && st.services && st.services.length) ? st.services : ((s.history[0] && s.history[0].services) || []);

		var hostInput = E('input', { 'class': 'rxsc-input', 'type': 'text', 'placeholder': _('Domain or IP (e.g. example.com)') });
		var portInput = E('input', { 'class': 'rxsc-input', 'type': 'number', 'value': '443', 'style': 'width:90px;' });
		var kindSelect = E('select', { 'class': 'rxsc-select' }, [
			E('option', { 'value': 'http' }, 'HTTP/HTTPS'),
			E('option', { 'value': 'tcp' }, 'TCP'),
			E('option', { 'value': 'udp' }, 'UDP'),
			E('option', { 'value': 'quic' }, 'QUIC')
		]);

		var profEditor = E('textarea', { 'class': 'rxsc-textarea' }, JSON.stringify(s.profiles || { version: 1, profiles: [] }, null, 2));

		var pct = (st && st.total > 0) ? Math.round((st.progress / st.total) * 100) : 0;

		return E('div', {}, [
			// Controls & Mode
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, [
					E('span', {}, _('Check Parameters')),
					E('div', { 'class': 'rxsc-row' }, [
						running
							? E('button', { 'class': 'rxsc-btn rxsc-btn-danger', 'click': function() { self.cancelJob('check'); } }, _('Stop Check'))
							: E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() { self.startServiceCheck(); } }, _('Start Service Check'))
					])
				]),
				E('div', { 'class': 'rxsc-row' }, [
					E('label', {}, [
						E('input', { 'type': 'radio', 'name': 'rxsc_mode', 'checked': s.mode === 'router' ? 'checked' : null, 'change': function() { s.mode = 'router'; } }),
						' ' + _('From router (fast)')
					]),
					E('label', {}, [
						E('input', { 'type': 'radio', 'name': 'rxsc_mode', 'checked': s.mode === 'lan_client' ? 'checked' : null, 'change': function() { s.mode = 'lan_client'; } }),
						' ' + _('As LAN client (netns)')
					])
				]),
				running ? E('div', { 'style': 'margin-top:10px;' }, [
					E('div', { 'class': 'rxsc-tile-sub' }, _('Checking') + ': ' + (st.current_service || '...') + ' (' + st.progress + '/' + st.total + ')'),
					E('div', { 'class': 'rxsc-progress' }, [ E('div', { 'class': 'rxsc-progress-bar', 'style': 'width:' + pct + '%;' }) ])
				]) : ''
			]),

			// Custom IP / Domain Check
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, _('Check Custom IP or Domain')),
				E('div', { 'class': 'rxsc-row' }, [
					hostInput, portInput, kindSelect,
					E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() {
						callWrite({ action: 'custom_check', host: hostInput.value, port: parseInt(portInput.value, 10) || 443, kind: kindSelect.value, mode: s.mode }).then(function(r) {
							if (!r.success) { ui.addNotification(null, E('p', {}, r.error || _('Check failed'))); return; }
							s.customResult = r.result;
							self.redraw();
						});
					} }, _('Check'))
				]),
				s.customResult ? E('div', { 'class': 'rxsc-tile', 'style': 'margin-top:10px;' }, [
					E('div', { 'class': 'rxsc-tile-title' }, [
						E('span', {}, s.customResult.host + ':' + s.customResult.port + ' (' + s.customResult.kind + ')'),
						self.makeBadge(s.customResult.status)
					]),
					E('div', { 'class': 'rxsc-tile-sub' },
						'DNS: ' + (s.customResult.dns_ms != null ? s.customResult.dns_ms + 'ms' : '-') +
						' | TCP: ' + (s.customResult.tcp_ms != null ? s.customResult.tcp_ms + 'ms' : '-') +
						' | TLS: ' + (s.customResult.tls_ms != null ? s.customResult.tls_ms + 'ms' : '-') +
						' | HTTP: ' + (s.customResult.http_code || '-') +
						' | IP: ' + (s.customResult.ip || '-') + (s.customResult.fakeip ? ' (FakeIP)' : '') +
						' | Outbound: ' + (s.customResult.outbound || '-') +
						' | Route: ' + statusLabel(s.customResult.route_status)
					),
					s.customResult.error_detail ? E('div', { 'class': 'rxsc-tile-sub', 'style': 'color:#f87171;' }, s.customResult.error_detail) : ''
				]) : ''
			]),

			// Service Cards Grid
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, _('Services') + ' (' + services.length + ')'),
				services.length === 0
					? E('div', { 'class': 'rxsc-tile-sub' }, _('Click "Start Service Check" to run diagnostics.'))
					: E('div', { 'class': 'rxsc-grid' }, services.map(function(svc) {
						var isOpen = !!s.openTiles[svc.id];
						return E('div', { 'class': 'rxsc-svc-card', 'click': function() { s.openTiles[svc.id] = !s.openTiles[svc.id]; self.redraw(); } }, [
							E('div', { 'class': 'rxsc-tile-title' }, [
								renderServiceIcon(svc.id, svc.name),
								self.makeBadge(svc.status)
							]),
							E('div', { 'class': 'rxsc-tile-sub' }, [
								E('span', {}, (svc.avg_ms != null ? (svc.avg_ms + ' ms') : '-') + ' · '),
								renderOutboundBadge(svc.outbound),
								E('span', {}, ' · ' + statusLabel(svc.route_status))
							]),
							isOpen ? E('div', { 'class': 'rxsc-svc-details', 'click': function(ev) { ev.stopPropagation(); } }, (svc.items || []).map(function(it) {
								var stg = it.stages || {};
								return E('div', { 'style': 'margin-bottom:8px;padding-bottom:6px;border-bottom:1px dashed var(--border);' }, [
									E('div', { 'class': 'rxsc-row' }, [
										E('strong', {}, it.host + ':' + (it.port || '')),
										self.makeBadge(it.status)
									]),
									E('div', { 'style': 'margin:4px 0;' }, [
										E('span', { 'class': 'rxsc-stage' }, 'DNS: ' + (stg.dns || '-') + (it.dns_ms != null ? ' ' + it.dns_ms + 'ms' : '')),
										E('span', { 'class': 'rxsc-stage' }, 'TCP: ' + (stg.tcp || '-') + (it.tcp_ms != null ? ' ' + it.tcp_ms + 'ms' : '')),
										E('span', { 'class': 'rxsc-stage' }, 'TLS: ' + (stg.tls || '-') + (it.tls_ms != null ? ' ' + it.tls_ms + 'ms' : '')),
										E('span', { 'class': 'rxsc-stage' }, 'HTTP: ' + (it.http_code || stg.http || '-'))
									]),
									E('div', { 'class': 'rxsc-tile-sub' },
										'IP: ' + (it.ip || '-') + (it.fakeip ? ' [FakeIP]' : '') +
										' | Outbound: ' + (it.outbound || '-') +
										' | Expected: ' + (it.expected_route || 'any') + ' / Actual: ' + (it.actual_route || 'unconfirmed')
									),
									it.error_detail ? E('div', { 'style': 'color:#f87171;margin-top:3px;' }, (it.error_code ? '[' + it.error_code + '] ' : '') + it.error_detail) : ''
								]);
							})) : ''
						]);
					}))
			]),

			// Custom Targets Editor
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, [
					E('span', {}, _('Custom Targets & Profiles (JSON)')),
					E('div', { 'class': 'rxsc-row' }, [
						E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() {
							var parsed;
							try { parsed = JSON.parse(profEditor.value); } catch (e) { ui.addNotification(null, E('p', {}, _('Invalid JSON syntax'))); return; }
							callWrite({ action: 'profiles_save', data: parsed }).then(function(r) {
								if (!r.success) { ui.addNotification(null, E('p', {}, (r.errors || [r.error]).join('; '))); return; }
								s.profiles = parsed;
								ui.addNotification(null, E('p', {}, _('Profiles saved successfully')));
							});
						} }, _('Save Profiles')),
						E('button', { 'class': 'rxsc-btn', 'click': function() {
							var blob = new Blob([profEditor.value], { type: 'application/json' });
							var a = document.createElement('a');
							a.href = URL.createObjectURL(blob);
							a.download = 'routex-service-check-profiles.json';
							a.click();
						} }, _('Export JSON')),
						E('button', { 'class': 'rxsc-btn rxsc-btn-danger', 'click': function() {
							callWrite({ action: 'profiles_reset' }).then(function(r) {
								if (r.success) { s.profiles = r.data; self.redraw(); }
							});
						} }, _('Reset Defaults'))
					])
				]),
				profEditor
			])
		]);
	},

	renderDns: function() {
		var self = this;
		var s = this.state;
		var st = s.dnsState;
		var running = st && (st.status === 'running' || st.status === 'queued');
		var domainInput = E('input', { 'class': 'rxsc-input', 'type': 'text', 'value': (st && st.domain) || 'cloudflare.com' });
		var pct = (st && st.total > 0) ? Math.round((st.progress / st.total) * 100) : 0;

		var res = (st && st.result) || null;
		var protoTables = [];
		if (res) {
			[['udp', 'UDP DNS'], ['doh', 'DoH (DNS over HTTPS)'], ['dot', 'DoT (DNS over TLS)']].forEach(function(pair) {
				var list = res[pair[0]] || [];
				protoTables.push(E('div', { 'class': 'rxsc-card' }, [
					E('h3', {}, pair[1]),
					E('table', { 'class': 'rxsc-table' }, [
						E('thead', {}, E('tr', {}, [
							E('th', {}, _('Server')), E('th', {}, _('Address')), E('th', {}, _('Latency')),
							E('th', {}, _('IPs')), E('th', {}, _('Code')), E('th', {}, _('Status'))
						])),
						E('tbody', {}, list.map(function(row) {
							return E('tr', { 'class': row.fastest ? 'rxsc-fastest' : '' }, [
								E('td', {}, row.name + (row.fastest ? ' ★' : '')),
								E('td', {}, row.server),
								E('td', {}, row.ms != null ? (row.ms + ' ms') : '-'),
								E('td', {}, (row.ips || []).join(', ') || '-'),
								E('td', {}, row.rcode || '-'),
								E('td', {}, row.available ? self.makeBadge('ok') : E('span', { 'style': 'color:#f87171;' }, row.error || _('Failed')))
							]);
						}))
					])
				]));
			});
		}

		return E('div', {}, [
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, _('DNS Benchmark (UDP / DoH / DoT)')),
				E('div', { 'class': 'rxsc-row' }, [
					domainInput,
					running
						? E('button', { 'class': 'rxsc-btn rxsc-btn-danger', 'click': function() { self.cancelJob('dns'); } }, _('Stop'))
						: E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() { self.startDnsTest(domainInput.value); } }, _('Start DNS Test')),
					E('button', { 'class': 'rxsc-btn', 'click': function() {
						callRead({ action: 'dns_chain' }).then(function(r) {
							if (r.success) { s.dnsChain = r.chain; self.redraw(); }
						});
					} }, _('Check Local DNS Chain'))
				]),
				running ? E('div', { 'style': 'margin-top:10px;' }, [
					E('div', { 'class': 'rxsc-tile-sub' }, (st.current || '...') + ' (' + st.progress + '/' + st.total + ')'),
					E('div', { 'class': 'rxsc-progress' }, [ E('div', { 'class': 'rxsc-progress-bar', 'style': 'width:' + pct + '%;' }) ])
				]) : ''
			]),
			s.dnsChain ? E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, _('Local RouteX DNS Chain')),
				E('div', { 'class': 'rxsc-grid' }, (s.dnsChain.steps || []).map(function(step) {
					return E('div', { 'class': 'rxsc-tile' }, [
						E('div', { 'class': 'rxsc-tile-title' }, [ E('span', {}, step.step), self.makeBadge(step.status) ]),
						E('div', { 'class': 'rxsc-tile-sub' }, step.detail || '')
					]);
				}))
			]) : ''
		].concat(protoTables));
	},

	renderRouting: function() {
		var self = this;
		var s = this.state;
		var services = (s.checkState && s.checkState.services && s.checkState.services.length)
			? s.checkState.services
			: ((s.history[0] && s.history[0].services) || []);
		var profList = (s.profiles && s.profiles.profiles) || [];
		var routeOverrides = {};
		profList.forEach(function(p) { routeOverrides[p.id] = p.expected_route || 'any'; });

		return E('div', { 'class': 'rxsc-card' }, [
			E('h3', {}, [
				E('span', {}, _('Routing Verification')),
				E('div', { 'class': 'rxsc-row' }, [
					E('button', { 'class': 'rxsc-btn', 'click': function() {
						if (!s.profiles || !s.profiles.profiles) return;
						s.profiles.profiles.forEach(function(p) {
							if (routeOverrides[p.id]) p.expected_route = routeOverrides[p.id];
						});
						callWrite({ action: 'profiles_save', data: s.profiles }).then(function(r) {
							if (r.success) {
								ui.addNotification(null, E('p', {}, _('Expected routes saved')));
								self.startServiceCheck();
							}
						});
					} }, _('Save & Re-verify')),
					E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() { self.startServiceCheck(); } }, _('Re-verify Routes'))
				])
			]),
			services.length === 0
				? E('div', { 'class': 'rxsc-tile-sub' }, _('Run a Service Check first to inspect routing telemetry.'))
				: E('table', { 'class': 'rxsc-table' }, [
					E('thead', {}, E('tr', {}, [
						E('th', {}, _('Service')), E('th', {}, _('Expected Route')),
						E('th', {}, _('Outbound')), E('th', {}, _('Verification Result'))
					])),
					E('tbody', {}, services.map(function(svc) {
						var curExp = routeOverrides[svc.id] || svc.expected_route || 'any';
						var sel = E('select', {
							'class': 'rxsc-select',
							'change': function(ev) { routeOverrides[svc.id] = ev.target.value; }
						}, ['any', 'proxy', 'direct'].map(function(opt) {
							return E('option', { 'value': opt, 'selected': curExp === opt ? 'selected' : null }, opt);
						}));
						return E('tr', {}, [
							E('td', {}, renderServiceIcon(svc.id, svc.name)),
							E('td', {}, sel),
							E('td', {}, renderOutboundBadge(svc.outbound)),
							E('td', {}, self.makeBadge(svc.route_status))
						]);
					}))
				])
		]);
	},

	renderHistory: function() {
		var self = this;
		var s = this.state;
		var diff = s.historyDiff;

		return E('div', {}, [
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, [
					E('span', {}, _('Reports (Sanitized Allowlist)')),
					E('div', { 'class': 'rxsc-row' }, [
						E('button', { 'class': 'rxsc-btn rxsc-btn-primary', 'click': function() {
							callRead({ action: 'report_export' }).then(function(r) {
								if (!r.success) return;
								s.report = r;
								self.redraw();
								if (navigator.clipboard && r.text) {
									navigator.clipboard.writeText(r.text);
									ui.addNotification(null, E('p', {}, _('Text report copied to clipboard')));
								}
							});
						} }, _('Copy Text Report')),
						E('button', { 'class': 'rxsc-btn', 'click': function() {
							callRead({ action: 'report_export' }).then(function(r) {
								if (!r.success) return;
								var blob = new Blob([JSON.stringify(r.report, null, 2)], { type: 'application/json' });
								var a = document.createElement('a');
								a.href = URL.createObjectURL(blob);
								a.download = 'routex-service-check-report.json';
								a.click();
							});
						} }, _('Export JSON'))
					])
				]),
				s.report ? E('pre', { 'class': 'rxsc-pre' }, s.report.text || '') : E('div', { 'class': 'rxsc-tile-sub' }, _('No credentials, UUIDs, passwords, or keys are ever included in exported reports.'))
			]),
			diff ? E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, _('Comparison with Previous Run') + ' (' + (diff.previous_date || '') + ')'),
				E('div', { 'class': 'rxsc-tile-sub' },
					_('New errors') + ': ' + (diff.new_errors || []).length +
					' | ' + _('Resolved errors') + ': ' + (diff.resolved_errors || []).length +
					' | ' + _('Outbound changes') + ': ' + (diff.outbound_changes || []).length +
					' | ' + _('Latency changes') + ': ' + (diff.latency_changes || []).length
				)
			]) : '',
			E('div', { 'class': 'rxsc-card' }, [
				E('h3', {}, [
					E('span', {}, _('Check History (Last 10 Runs in RAM)')),
					E('button', { 'class': 'rxsc-btn rxsc-btn-danger', 'click': function() {
						callWrite({ action: 'history_clear' }).then(function() {
							s.history = []; s.historyDiff = null; self.redraw();
						});
					} }, _('Clear History'))
				]),
				s.history.length === 0
					? E('div', { 'class': 'rxsc-tile-sub' }, _('History is empty.'))
					: E('table', { 'class': 'rxsc-table' }, [
						E('thead', {}, E('tr', {}, [
							E('th', {}, _('Date')), E('th', {}, _('Mode')), E('th', {}, _('Core')),
							E('th', {}, _('Summary')), E('th', {}, _('Status'))
						])),
						E('tbody', {}, s.history.map(function(h) {
							var sm = h.summary || {};
							return E('tr', {}, [
								E('td', {}, h.date || h.id),
								E('td', {}, h.mode || 'router'),
								E('td', {}, h.core || '-'),
								E('td', {}, 'OK: ' + (sm.ok || 0) + ' / Warn: ' + (sm.warning || 0) + ' / Err: ' + (sm.error || 0)),
								E('td', {}, self.makeBadge(h.overall_status))
							]);
						}))
					])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
};

return baseclass.extend({
	createServiceCheckContent: function(section) {
		var o = section.option(form.DummyValue, '_service_check_panel');
		o.render = function(sectionId) {
			var host = E('div', { id: this.cbid(sectionId), 'class': 'routex-feature-slot rxsc-root' });
			ServiceCheckApp.mount(host);
			return host;
		};
	}
});
