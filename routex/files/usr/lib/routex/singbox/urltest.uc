#!/usr/bin/env ucode

let common = require("core.common");

let as_string = common.as_string;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;

function contains(values, needle) {
	for (let value in values) {
		if (value == needle)
			return true;
	}
	return false;
}

function regex_matches(value, pattern) {
	pattern = as_string(pattern);
	if (pattern == "")
		return false;

	try {
		return match(as_string(value), regexp(pattern)) != null;
	}
	catch (e) {
		return false;
	}
}

function normalized_country_list(values) {
	let result = [];
	for (let value in array_or_empty(values)) {
		value = uc(as_string(value));
		if (length(value) == 2)
			push(result, value);
	}
	return result;
}

function byte_at(value, index) {
	return ord(substr(value, index, 1));
}

function regional_indicator_letter(value, index) {
	if (index + 3 >= length(value))
		return "";

	if (byte_at(value, index) != 240 ||
		byte_at(value, index + 1) != 159 ||
		byte_at(value, index + 2) != 135)
		return "";

	let letter = byte_at(value, index + 3) - 166;
	if (letter < 0 || letter > 25)
		return "";

	return chr(65 + letter);
}

function country_from_flag_emoji(value) {
	value = as_string(value);

	for (let i = 0; i + 7 < length(value); i++) {
		let first = regional_indicator_letter(value, i);
		if (first == "")
			continue;

		let second = regional_indicator_letter(value, i + 4);
		if (second != "")
			return first + second;
	}

	return "";
}

const COUNTRY_TOKEN_MAP = {
	de: "DE", germany: "DE", deutschland: "DE", frankfurt: "DE", berlin: "DE", munich: "DE", falkenstein: "DE", nuremberg: "DE",
	nl: "NL", netherlands: "NL", holland: "NL", amsterdam: "NL", rotterdam: "NL",
	fi: "FI", finland: "FI", helsinki: "FI", espoo: "FI",
	us: "US", usa: "US", america: "US", dallas: "US", chicago: "US", miami: "US", seattle: "US", ashburn: "US", silicon: "US",
	uk: "GB", gb: "GB", britain: "GB", england: "GB", london: "GB", manchester: "GB",
	pl: "PL", poland: "PL", warsaw: "PL", krakow: "PL", gdansk: "PL",
	ch: "CH", switzerland: "CH", zurich: "CH", geneva: "CH", swiss: "CH",
	jp: "JP", japan: "JP", tokyo: "JP", osaka: "JP",
	sg: "SG", singapore: "SG",
	fr: "FR", france: "FR", paris: "FR", marseille: "FR", strasbourg: "FR",
	se: "SE", sweden: "SE", stockholm: "SE", gothenburg: "SE",
	tr: "TR", turkey: "TR", turkiye: "TR", istanbul: "TR", ankara: "TR",
	kz: "KZ", kazakhstan: "KZ", almaty: "KZ", astana: "KZ",
	ee: "EE", estonia: "EE", tallinn: "EE",
	lv: "LV", latvia: "LV", riga: "LV",
	lt: "LT", lithuania: "LT", vilnius: "LT",
	at: "AT", austria: "AT", vienna: "AT",
	cz: "CZ", czech: "CZ", czechia: "CZ", prague: "CZ",
	it: "IT", italy: "IT", milan: "IT", rome: "IT",
	es: "ES", spain: "ES", madrid: "ES", barcelona: "ES",
	ca: "CA", canada: "CA", toronto: "CA", montreal: "CA", vancouver: "CA",
	no: "NO", norway: "NO", oslo: "NO",
	ie: "IE", ireland: "IE", dublin: "IE",
	ro: "RO", romania: "RO", bucharest: "RO",
	bg: "BG", bulgaria: "BG", sofia: "BG",
	hk: "HK", hongkong: "HK",
	kr: "KR", korea: "KR", seoul: "KR",
	ae: "AE", uae: "AE", dubai: "AE", emirates: "AE",
	ru: "RU", russia: "RU", moscow: "RU", spb: "RU",
	ua: "UA", ukraine: "UA", kyiv: "UA", kiev: "UA",
	il: "IL", israel: "IL",
	india: "IN", mumbai: "IN", bangalore: "IN", delhi: "IN",
	br: "BR", brazil: "BR",
	au: "AU", australia: "AU", sydney: "AU", melbourne: "AU",
	md: "MD", moldova: "MD", chisinau: "MD",
	rs: "RS", serbia: "RS", belgrade: "RS",
	hu: "HU", hungary: "HU", budapest: "HU",
	sk: "SK", slovakia: "SK", bratislava: "SK",
	be: "BE", belgium: "BE", brussels: "BE",
	dk: "DK", denmark: "DK", copenhagen: "DK",
	pt: "PT", portugal: "PT", lisbon: "PT",
	gr: "GR", greece: "GR", athens: "GR",
	cy: "CY", cyprus: "CY", limassol: "CY", nicosia: "CY",
	ge: "GE", georgia: "GE", tbilisi: "GE",
	am: "AM", armenia: "AM", yerevan: "AM"
};

const COUNTRY_SUBSTR_RULES = [
	[ "US", "united states" ], [ "US", "new york" ], [ "US", "los angeles" ],
	[ "GB", "united kingdom" ], [ "HK", "hong kong" ], [ "KR", "south korea" ],
	[ "IL", "tel aviv" ], [ "BR", "sao paulo" ],
	[ "DE", "германи" ], [ "DE", "франкфурт" ], [ "DE", "берлин" ],
	[ "NL", "нидерланд" ], [ "NL", "голланд" ], [ "NL", "амстердам" ],
	[ "FI", "финлянди" ], [ "FI", "хельсинк" ],
	[ "US", "сша" ], [ "US", "америк" ], [ "US", "нью йорк" ],
	[ "GB", "великобритани" ], [ "GB", "англи" ], [ "GB", "лондон" ],
	[ "PL", "польш" ], [ "PL", "варшав" ],
	[ "CH", "швейцари" ], [ "CH", "цюрих" ], [ "CH", "женев" ],
	[ "JP", "япони" ], [ "JP", "токио" ],
	[ "SG", "сингапур" ], [ "FR", "франци" ], [ "FR", "париж" ],
	[ "SE", "швеци" ], [ "SE", "стокгольм" ],
	[ "TR", "турци" ], [ "TR", "стамбул" ],
	[ "KZ", "казахстан" ], [ "KZ", "алмат" ],
	[ "EE", "эстони" ], [ "LV", "латви" ], [ "LT", "литв" ],
	[ "AT", "австри" ], [ "CZ", "чехи" ], [ "CZ", "праг" ],
	[ "IT", "итали" ], [ "IT", "милан" ], [ "ES", "испани" ], [ "ES", "мадрид" ],
	[ "CA", "канад" ], [ "NO", "норвеги" ], [ "IE", "ирланди" ],
	[ "RO", "румыни" ], [ "BG", "болгари" ], [ "HK", "гонконг" ],
	[ "KR", "коре" ], [ "AE", "оаэ" ], [ "AE", "дуба" ],
	[ "RU", "росси" ], [ "RU", "москв" ], [ "UA", "украин" ], [ "UA", "киев" ],
	[ "IL", "израил" ], [ "IN", "инди" ], [ "BR", "бразили" ], [ "AU", "австрали" ],
	[ "MD", "молдов" ], [ "RS", "серби" ], [ "HU", "венгри" ], [ "SK", "словаки" ],
	[ "BE", "бельги" ], [ "DK", "дани" ], [ "PT", "португали" ], [ "GR", "греци" ],
	[ "CY", "кипр" ], [ "GE", "грузи" ], [ "AM", "армени" ]
];

function country_from_text_name(value) {
	let text = lc(as_string(value));
	if (text == "")
		return "";
	let clean = replace(text, /[][_()/#@|:+.,-]+/g, " ");
	clean = replace(clean, /[ \t\r\n]+/g, " ");
	for (let rule in COUNTRY_SUBSTR_RULES) {
		if (index(clean, rule[1]) >= 0)
			return rule[0];
	}
	let tokens = split(clean, " ");
	for (let tok in tokens) {
		if (tok == "")
			continue;
		let cc = COUNTRY_TOKEN_MAP[tok];
		if (cc != null)
			return cc;
		let stripped = replace(tok, /[0-9]+$/, "");
		if (stripped != "" && stripped != tok) {
			cc = COUNTRY_TOKEN_MAP[stripped];
			if (cc != null)
				return cc;
		}
	}
	return "";
}

function countries_from_flag_names(names) {
	names = object_or_empty(names);
	let result = {};

	for (let tag, name in names) {
		let country = country_from_flag_emoji(name);
		if (country == "")
			country = country_from_text_name(name);
		if (country != "")
			result[tag] = country;
	}

	return result;
}

function regex_matching_tag_array(tags, names, regexes) {
	tags = array_or_empty(tags);
	names = object_or_empty(names);
	regexes = array_or_empty(regexes);
	let result = [];

	for (let tag in tags) {
		let name = names[tag];
		name = name == null || as_string(name) == "" ? tag : as_string(name);

		for (let pattern in regexes) {
			if (regex_matches(name, pattern)) {
				push(result, tag);
				break;
			}
		}
	}

	return result;
}

function filter_array(mode, tags, names, countries, name_filter, regex_tags, country_filter) {
	tags = array_or_empty(tags);
	names = object_or_empty(names);
	countries = object_or_empty(countries);
	name_filter = array_or_empty(name_filter);
	regex_tags = array_or_empty(regex_tags);
	country_filter = array_or_empty(country_filter);
	let result = [];

	for (let tag in tags) {
		let name = as_string(names[tag] || tag);
		let country = uc(as_string(countries[tag] || ""));
		let matched = contains(name_filter, name) ||
			contains(name_filter, tag) ||
			(country != "" && contains(country_filter, country)) ||
			contains(regex_tags, tag);

		if ((mode == "include" && matched) || (mode == "exclude" && !matched))
			push(result, tag);
	}

	return result;
}

function filter_mode(mode, tags, names, countries, include_names, include_regexes, include_countries, exclude_names, exclude_regexes, exclude_countries) {
	include_countries = normalized_country_list(include_countries);
	exclude_countries = normalized_country_list(exclude_countries);

	let include_regex_tags = regex_matching_tag_array(tags, names, include_regexes);
	let exclude_regex_tags = regex_matching_tag_array(tags, names, exclude_regexes);

	if (mode == "include")
		return filter_array("include", tags, names, countries, include_names, include_regex_tags, include_countries);
	if (mode == "exclude")
		return filter_array("exclude", tags, names, countries, exclude_names, exclude_regex_tags, exclude_countries);
	if (mode == "mixed") {
		let included = filter_array("include", tags, names, countries, include_names, include_regex_tags, include_countries);
		return filter_array("exclude", included, names, countries, exclude_names, exclude_regex_tags, exclude_countries);
	}
	return array_or_empty(tags);
}

return {
	normalized_country_list,
	countries_from_flag_names,
	regex_matching_tag_array,
	filter_array,
	filter_mode
};
