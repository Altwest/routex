const RX_DASHBOARD_FILTERS = new Map();

const RX_COUNTRY_NAMES_RU = {
	DE: "Германия", NL: "Нидерланды", FI: "Финляндия", US: "США", GB: "Великобритания",
	PL: "Польша", CH: "Швейцария", JP: "Япония", SG: "Сингапур", FR: "Франция",
	SE: "Швеция", TR: "Турция", KZ: "Казахстан", EE: "Эстония", LV: "Латвия",
	LT: "Литва", AT: "Австрия", CZ: "Чехия", IT: "Италия", ES: "Испания",
	CA: "Канада", NO: "Норвегия", IE: "Ирландия", RO: "Румыния", BG: "Болгария",
	HK: "Гонконг", KR: "Корея", AE: "ОАЭ", RU: "Россия", UA: "Украина",
	IL: "Израиль", IN: "Индия", BR: "Бразилия", AU: "Австралия", MD: "Молдова",
	RS: "Сербия", HU: "Венгрия", SK: "Словакия", BE: "Бельгия", DK: "Дания",
	PT: "Португалия", GR: "Греция", CY: "Кипр", GE: "Грузия", AM: "Армения"
};

const RX_COUNTRY_NAMES_EN = {
	DE: "Germany", NL: "Netherlands", FI: "Finland", US: "USA", GB: "UK",
	PL: "Poland", CH: "Switzerland", JP: "Japan", SG: "Singapore", FR: "France",
	SE: "Sweden", TR: "Turkey", KZ: "Kazakhstan", EE: "Estonia", LV: "Latvia",
	LT: "Lithuania", AT: "Austria", CZ: "Czechia", IT: "Italy", ES: "Spain",
	CA: "Canada", NO: "Norway", IE: "Ireland", RO: "Romania", BG: "Bulgaria",
	HK: "Hong Kong", KR: "South Korea", AE: "UAE", RU: "Russia", UA: "Ukraine",
	IL: "Israel", IN: "India", BR: "Brazil", AU: "Australia", MD: "Moldova",
	RS: "Serbia", HU: "Hungary", SK: "Slovakia", BE: "Belgium", DK: "Denmark",
	PT: "Portugal", GR: "Greece", CY: "Cyprus", GE: "Georgia", AM: "Armenia"
};

const RX_COUNTRY_TEXT_RULES = [
	["DE", /\b(germany|deutschland|frankfurt|berlin|munich|falkenstein|nuremberg|de)\b|германи|франкфурт|берлин/i],
	["NL", /\b(netherlands|holland|amsterdam|rotterdam|nl)\b|нидерланд|голланд|амстердам/i],
	["FI", /\b(finland|helsinki|espoo|fi)\b|финлянди|хельсинк/i],
	["US", /\b(united[\s._-]*states|usa|america|new[\s._-]*york|los[\s._-]*angeles|dallas|chicago|miami|seattle|ashburn|silicon|us)\b|сша|америк|нью[\s._-]*йорк/i],
	["GB", /\b(united[\s._-]*kingdom|britain|england|london|manchester|uk|gb)\b|великобритани|англи|лондон/i],
	["PL", /\b(poland|warsaw|krakow|gdansk|pl)\b|польш|варшав/i],
	["CH", /\b(switzerland|zurich|geneva|swiss|ch)\b|швейцари|цюрих|женев/i],
	["JP", /\b(japan|tokyo|osaka|jp)\b|япони|токио|осак/i],
	["SG", /\b(singapore|sg)\b|сингапур/i],
	["FR", /\b(france|paris|marseille|strasbourg|fr)\b|франци|париж/i],
	["SE", /\b(sweden|stockholm|gothenburg|se)\b|швеци|стокгольм/i],
	["TR", /\b(turkey|turkiye|istanbul|ankara|tr)\b|турци|стамбул/i],
	["KZ", /\b(kazakhstan|almaty|astana|kz)\b|казахстан|алмат|астан/i],
	["EE", /\b(estonia|tallinn|ee)\b|эстони|таллин/i],
	["LV", /\b(latvia|riga|lv)\b|латви|риг/i],
	["LT", /\b(lithuania|vilnius|lt)\b|литв|вильнюс/i],
	["AT", /\b(austria|vienna|at)\b|австри|вен[аеу]/i],
	["CZ", /\b(czech|czechia|prague|cz)\b|чехи|праг/i],
	["IT", /\b(italy|milan|rome|it)\b|итали|милан|рим/i],
	["ES", /\b(spain|madrid|barcelona|es)\b|испани|мадрид|барселон/i],
	["CA", /\b(canada|toronto|montreal|vancouver|ca)\b|канад|торонт/i],
	["NO", /\b(norway|oslo|no)\b|норвеги|осло/i],
	["IE", /\b(ireland|dublin|ie)\b|ирланди|дублин/i],
	["RO", /\b(romania|bucharest|ro)\b|румыни|бухарест/i],
	["BG", /\b(bulgaria|sofia|bg)\b|болгари|софи/i],
	["HK", /\b(hong[\s._-]*kong|hk)\b|гонконг/i],
	["KR", /\b(south[\s._-]*korea|korea|seoul|kr)\b|коре[яию]|сеул/i],
	["AE", /\b(uae|dubai|emirates|ae)\b|оаэ|дуба[йя]/i],
	["RU", /\b(russia|moscow|spb|ru)\b|росси|москв/i],
	["UA", /\b(ukraine|kyiv|kiev|ua)\b|украин|киев/i],
	["IL", /\b(israel|tel[\s._-]*aviv|il)\b|израил|тель[\s._-]*авив/i],
	["IN", /\b(india|mumbai|bangalore|delhi)\b|инди[яию]|мумба/i],
	["BR", /\b(brazil|sao[\s._-]*paulo|br)\b|бразили/i],
	["AU", /\b(australia|sydney|melbourne|au)\b|австрали|сидне/i],
	["MD", /\b(moldova|chisinau|md)\b|молдов|кишин/i],
	["RS", /\b(serbia|belgrade|rs)\b|серби|белград/i],
	["HU", /\b(hungary|budapest|hu)\b|венгри|будапешт/i],
	["SK", /\b(slovakia|bratislava|sk)\b|словаки|братислав/i],
	["BE", /\b(belgium|brussels|be)\b|бельги|брюссел/i],
	["DK", /\b(denmark|copenhagen|dk)\b|дани[яию]|копенгаген/i],
	["PT", /\b(portugal|lisbon|pt)\b|португали|лиссабон/i],
	["GR", /\b(greece|athens|gr)\b|греци|афин/i],
	["CY", /\b(cyprus|limassol|nicosia|cy)\b|кипр/i],
	["GE", /\b(georgia|tbilisi|ge)\b|грузи|тбилис/i],
	["AM", /\b(armenia|yerevan|am)\b|армени|ереван/i]
];

function rxIsRuLocale() {
	try {
		const lang = (typeof L !== "undefined" && L?.env?.lang) || (typeof document !== "undefined" && document?.documentElement?.lang) || "";
		return String(lang).toLowerCase().startsWith("ru");
	} catch {
		return false;
	}
}

function rxCountryCodeToFlag(code) {
	const cc = `${code || ""}`.trim().toUpperCase();
	if (!/^[A-Z]{2}$/.test(cc)) {
		return "";
	}
	return String.fromCodePoint(0x1F1E6 + (cc.charCodeAt(0) - 65), 0x1F1E6 + (cc.charCodeAt(1) - 65));
}

function rxCountryName(code) {
	const cc = `${code || ""}`.trim().toUpperCase();
	if (!cc) return "";
	return (rxIsRuLocale() ? RX_COUNTRY_NAMES_RU[cc] : RX_COUNTRY_NAMES_EN[cc]) || RX_COUNTRY_NAMES_EN[cc] || cc;
}

function rxHasFlagEmoji(text) {
	return /[\uD83C][\uDDE6-\uDDFF][\uD83C][\uDDE6-\uDDFF]/.test(`${text || ""}`);
}

function rxCountryFromFlag(text) {
	const m = `${text || ""}`.match(/([\uD83C][\uDDE6-\uDDFF])([\uD83C][\uDDE6-\uDDFF])/);
	if (!m) return "";
	const a = m[1].codePointAt(0) - 0x1F1E6;
	const b = m[2].codePointAt(0) - 0x1F1E6;
	if (a < 0 || a > 25 || b < 0 || b > 25) return "";
	return String.fromCharCode(65 + a) + String.fromCharCode(65 + b);
}

function rxDetectCountryCode(name, metaCountry) {
	const direct = `${metaCountry || ""}`.trim().toUpperCase();
	if (/^[A-Z]{2}$/.test(direct)) {
		return direct;
	}
	const fromFlag = rxCountryFromFlag(name);
	if (fromFlag) {
		return fromFlag;
	}
	const normalized = `${name || ""}`.replace(/[_\-\[\]()/#@|:+.,]+/g, " ");
	for (const [code, re] of RX_COUNTRY_TEXT_RULES) {
		if (re.test(normalized)) {
			return code;
		}
	}
	return "";
}

function rxObjectIndexMap(value) {
	if (!value || typeof value !== "object" || Array.isArray(value)) {
		return {};
	}
	return Object.fromEntries(
		Object.entries(value).flatMap(([key, item]) => {
			const idx = Number(item);
			return Number.isInteger(idx) && idx > 0 ? [[key, String(idx)]] : [];
		})
	);
}

function rxSubscriptionShortLabel(title) {
	const text = `${title || ""}`.trim();
	if (!text) {
		return "";
	}
	const primary = text.split("|")[0].trim();
	const words = primary.split(/\s+/).filter(Boolean);
	return words.slice(0, 2).join(" ");
}

function rxFallbackSubscriptionTitle(rawUrl, index) {
	const text = `${rawUrl || ""}`.trim();
	const m = text.match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^/?#]+)(\/[^?#]*)?/);
	if (m) {
		const host = (m[1] || "").toLowerCase().replace(/^.*@/, "").replace(/:\d+$/, "");
		const pathPart = (m[2] || "").trim();
		const isLocal = host === "localhost" || /^(127\.|10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|\[::1\]|::1)/.test(host);
		if (isLocal && pathPart && pathPart !== "/") {
			const seg = pathPart.replace(/\/+$/, "").replace(/^.*\//, "").replace(/\.(txt|json|yaml|yml|sub|conf)$/i, "");
			if (seg) {
				return seg;
			}
		}
		if (host) {
			const shortHost = host.replace(/^(www|sub|subs|api|cdn|link|get)\./, "");
			return shortHost || host;
		}
	}
	return `Sub #${index}`;
}

function rxBuildSubscriptionLabelByCode({
	section,
	sourceCount,
	subscriptionMetadata,
	outboundMetadata,
	dashboardCache,
	getMetadataSourceIndex,
	getListValues
}) {
	const labelByCode = new Map();
	const sources = outboundMetadata?.sources || {};
	const sourceKeys = Object.keys(sources);
	if (!sourceKeys.length) {
		return labelByCode;
	}

	const distinctIndexes = new Set(Object.values(sources).map((v) => Number(v)).filter((n) => Number.isInteger(n) && n > 0));
	if (sourceCount < 1 && distinctIndexes.size < 1) {
		return labelByCode;
	}

	const sectionName = section?.[".name"] || "";
	const infoByIndex = new Map();
	const cachedSources = dashboardCache?.subscriptionSources;
	if (cachedSources && typeof cachedSources === "object" && !Array.isArray(cachedSources)) {
		for (const [rawIdx, rawTitle] of Object.entries(cachedSources)) {
			const idx = Number(rawIdx);
			const title = `${rawTitle || ""}`.trim();
			const label = rxSubscriptionShortLabel(title);
			if (Number.isInteger(idx) && idx > 0 && label) {
				infoByIndex.set(idx, { label, title, index: idx });
			}
		}
	}

	const rawMeta = subscriptionMetadata?.length ? subscriptionMetadata : dashboardCache?.subscriptionMetadata;
	const metaItems = (Array.isArray(rawMeta) ? rawMeta : rawMeta ? [rawMeta] : []).filter(Boolean);
	metaItems.forEach((meta, order) => {
		const parsedIdx = typeof getMetadataSourceIndex === "function"
			? getMetadataSourceIndex(sectionName, Math.max(sourceCount, metaItems.length), meta)
			: void 0;
		const idx = parsedIdx || order + 1;
		const title = `${meta.title || meta.fileName || ""}`.trim();
		const label = rxSubscriptionShortLabel(title);
		if (idx > 0 && label) {
			infoByIndex.set(idx, { label, title, index: idx });
		}
	});

	const urls = typeof getListValues === "function" ? getListValues(section?.subscription_urls) : [];
	for (const idx of distinctIndexes) {
		if (!infoByIndex.has(idx)) {
			const title = rxFallbackSubscriptionTitle(urls[idx - 1], idx);
			const label = rxSubscriptionShortLabel(title);
			if (label) {
				infoByIndex.set(idx, { label, title, index: idx });
			}
		}
	}

	for (const [code, rawIdx] of Object.entries(sources)) {
		const info = infoByIndex.get(Number(rawIdx));
		if (info && code) {
			labelByCode.set(code, info);
		}
	}
	return labelByCode;
}

function rxApplySubscriptionLabel(item, labelByCode, outboundMetadata) {
	if (!item || !item.code) {
		return;
	}
	const info = labelByCode?.get(item.code);
	if (info) {
		item.subscriptionLabel = info.label;
		item.subscriptionTitle = info.title;
		item.subscriptionSourceIndex = info.index;
	}
	const metaCountry = outboundMetadata?.countries?.[item.code] || item.country || "";
	const cc = rxDetectCountryCode(item.displayName || item.code, metaCountry);
	if (cc) {
		item.detectedCountry = cc;
		item.detectedCountryFlag = rxCountryCodeToFlag(cc);
	}
}

function rxAttachSubscriptionLabels(outbounds, labelByCode, outboundMetadata) {
	for (const outbound of outbounds || []) {
		rxApplySubscriptionLabel(outbound, labelByCode, outboundMetadata);
		for (const member of outbound.urlTestInfo?.outbounds || []) {
			rxApplySubscriptionLabel(member, labelByCode, outboundMetadata);
		}
		for (const member of outbound.priorityInfo?.outbounds || []) {
			rxApplySubscriptionLabel(member, labelByCode, outboundMetadata);
		}
	}
}

function rxRenderOutboundTitleParts(item, renderFlagsFn) {
	const name = `${item?.displayName || ""}`;
	const parts = typeof renderFlagsFn === "function" ? renderFlagsFn(name) : [name];
	const prefix = (!rxHasFlagEmoji(name) && item?.detectedCountryFlag)
		? [E("span", { class: "fkp_dashboard-page__flag-emoji" }, item.detectedCountryFlag), " "]
		: [];
	const badge = rxRenderSubscriptionSourceBadge(item);
	return [...prefix, ...parts, badge].filter(Boolean);
}

function rxRenderSubscriptionSourceBadge(item) {
	const label = `${item?.subscriptionLabel || ""}`.trim();
	if (!label) {
		return void 0;
	}
	const idx = Number(item?.subscriptionSourceIndex || 0);
	const toneClass = idx > 0 ? ` fkp_dashboard-page__subscription-source--c${((idx - 1) % 6) + 1}` : "";
	const tipPrefix = rxIsRuLocale() ? "Подписка: " : "Subscription: ";
	return E(
		"span",
		{
			class: `fkp_dashboard-page__subscription-source${toneClass}`,
			title: `${tipPrefix}${item.subscriptionTitle || label}`
		},
		label
	);
}

function rxGetSectionFilterState(sectionName) {
	const key = `${sectionName || ""}`;
	if (!RX_DASHBOARD_FILTERS.has(key)) {
		RX_DASHBOARD_FILTERS.set(key, { sourceIndex: 0, country: "" });
	}
	return RX_DASHBOARD_FILTERS.get(key);
}

function rxFilterSectionOutbounds(sectionName, outbounds) {
	const state = rxGetSectionFilterState(sectionName);
	if (!state.sourceIndex && !state.country) {
		return outbounds || [];
	}
	return (outbounds || []).filter((item) => {
		if (state.sourceIndex && Number(item.subscriptionSourceIndex || 0) !== state.sourceIndex) {
			return false;
		}
		if (state.country && item.detectedCountry !== state.country) {
			return false;
		}
		return true;
	});
}

function rxRenderSectionFilterBar(section, gridEl, prefixNodes, renderOutboundFn) {
	const outbounds = section?.outbounds || [];
	const subMap = new Map();
	const countryMap = new Map();

	for (const item of outbounds) {
		const sIdx = Number(item.subscriptionSourceIndex || 0);
		if (sIdx > 0 && item.subscriptionLabel) {
			const cur = subMap.get(sIdx) || { index: sIdx, label: item.subscriptionLabel, title: item.subscriptionTitle || item.subscriptionLabel, count: 0 };
			cur.count += 1;
			subMap.set(sIdx, cur);
		}
		const cc = item.detectedCountry || "";
		if (cc) {
			const cur = countryMap.get(cc) || { code: cc, flag: item.detectedCountryFlag || rxCountryCodeToFlag(cc), name: rxCountryName(cc), count: 0 };
			cur.count += 1;
			countryMap.set(cc, cur);
		}
	}

	const subs = Array.from(subMap.values()).sort((a, b) => a.index - b.index);
	const countries = Array.from(countryMap.values()).sort((a, b) => (b.count - a.count) || a.name.localeCompare(b.name));

	if (subs.length < 2 && countries.length < 2) {
		return void 0;
	}

	const state = rxGetSectionFilterState(section.sectionName);
	if (state.sourceIndex && !subMap.has(state.sourceIndex)) {
		state.sourceIndex = 0;
	}
	if (state.country && !countryMap.has(state.country)) {
		state.country = "";
	}

	const isRu = rxIsRuLocale();
	const bar = E("div", { class: "fkp_dashboard-page__filter-bar" });

	const updateView = () => {
		const filtered = rxFilterSectionOutbounds(section.sectionName, outbounds);
		gridEl.replaceChildren(...prefixNodes, ...filtered.map((item) => renderOutboundFn(item)));
		renderChips();
	};

	const renderChips = () => {
		const rows = [];
		if (subs.length >= 2) {
			rows.push(
				E("div", { class: "fkp_dashboard-page__filter-row" }, [
					E("span", { class: "fkp_dashboard-page__filter-label" }, isRu ? "Подписки:" : "Subscriptions:"),
					E("button", {
						type: "button",
						class: `fkp_dashboard-page__filter-chip${state.sourceIndex === 0 ? " fkp_dashboard-page__filter-chip--active" : ""}`,
						click: (ev) => { ev.preventDefault(); ev.stopPropagation(); state.sourceIndex = 0; updateView(); }
					}, `${isRu ? "Все" : "All"} (${outbounds.length})`),
					...subs.map((sub) => {
						const tone = ((sub.index - 1) % 6) + 1;
						const active = state.sourceIndex === sub.index;
						return E("button", {
							type: "button",
							class: `fkp_dashboard-page__filter-chip fkp_dashboard-page__filter-chip--c${tone}${active ? " fkp_dashboard-page__filter-chip--active" : ""}`,
							title: sub.title,
							click: (ev) => {
								ev.preventDefault();
								ev.stopPropagation();
								state.sourceIndex = active ? 0 : sub.index;
								updateView();
							}
						}, `${sub.label} (${sub.count})`);
					})
				])
			);
		}
		if (countries.length >= 2) {
			rows.push(
				E("div", { class: "fkp_dashboard-page__filter-row" }, [
					E("span", { class: "fkp_dashboard-page__filter-label" }, isRu ? "Страны:" : "Countries:"),
					E("button", {
						type: "button",
						class: `fkp_dashboard-page__filter-chip${state.country === "" ? " fkp_dashboard-page__filter-chip--active" : ""}`,
						click: (ev) => { ev.preventDefault(); ev.stopPropagation(); state.country = ""; updateView(); }
					}, isRu ? "Все" : "All"),
					...countries.map((c) => {
						const active = state.country === c.code;
						return E("button", {
							type: "button",
							class: `fkp_dashboard-page__filter-chip${active ? " fkp_dashboard-page__filter-chip--active" : ""}`,
							title: `${c.name} (${c.code})`,
							click: (ev) => {
								ev.preventDefault();
								ev.stopPropagation();
								state.country = active ? "" : c.code;
								updateView();
							}
						}, [
							c.flag ? E("span", { class: "fkp_dashboard-page__flag-emoji" }, c.flag) : "",
							` ${c.name} (${c.count})`
						]);
					})
				])
			);
		}
		bar.replaceChildren(...rows);
	};

	renderChips();
	return bar;
}
