const RX_DASHBOARD_FILTERS = new Map();
const RX_SECTION_IP_STATE = new Map();
const RX_SINGLE_NODE_TESTING = new Set();
const RX_DASHBOARD_IFACE_STATE = new Map();
const RX_SINGLE_NODE_RESULTS = new Map();
let RX_DASHBOARD_IFACE_LOADED = false;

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
		if (infoByIndex.has(idx)) {
			return;
		}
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
		item.sourceKind = "subscription";
	}
	const metaLabel = `${outboundMetadata?.sourceLabels?.[item.code] || ""}`.trim();
	const metaKind = `${outboundMetadata?.sourceKinds?.[item.code] || ""}`.trim();
	if (!item.subscriptionLabel && metaLabel) {
		item.subscriptionLabel = rxSubscriptionShortLabel(metaLabel) || metaLabel;
		item.subscriptionTitle = metaLabel;
		item.sourceKind = metaKind || "source";
	} else if (!item.subscriptionLabel) {
		if (item.interfaceName) {
			item.subscriptionLabel = item.interfaceName;
			item.subscriptionTitle = item.interfaceName;
			item.sourceKind = "tunnel";
		} else if (item.urlTestInfo) {
			item.subscriptionLabel = "URLTest";
			item.subscriptionTitle = "URLTest";
			item.sourceKind = "urltest";
		} else if (item.priorityInfo) {
			item.subscriptionLabel = "Priority";
			item.subscriptionTitle = "Priority";
			item.sourceKind = "priority";
		}
	} else if (metaKind && !item.sourceKind) {
		item.sourceKind = metaKind;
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
	const kind = `${item?.sourceKind || (idx > 0 ? "subscription" : "")}`.trim();
	let toneClass = "";
	if (idx > 0) {
		toneClass = ` fkp_dashboard-page__subscription-source--c${((idx - 1) % 6) + 1}`;
	} else if (kind === "tunnel") {
		toneClass = " fkp_dashboard-page__subscription-source--tunnel";
	} else if (kind === "urltest" || kind === "priority") {
		toneClass = " fkp_dashboard-page__subscription-source--group";
	} else if (kind === "manual" || kind === "json") {
		toneClass = " fkp_dashboard-page__subscription-source--manual";
	}
	const isRu = rxIsRuLocale();
	const kindPrefixMap = isRu
		? { subscription: "Подписка: ", tunnel: "Туннель: ", manual: "Источник: ", json: "Источник: ", urltest: "Группа: ", priority: "Группа: " }
		: { subscription: "Subscription: ", tunnel: "Tunnel: ", manual: "Source: ", json: "Source: ", urltest: "Group: ", priority: "Group: " };
	const tipPrefix = kindPrefixMap[kind] || (isRu ? "Источник: " : "Source: ");
	return E(
		"span",
		{
			class: `fkp_dashboard-page__subscription-source${toneClass}`,
			"data-rx-node-source": label,
			"data-rx-node-source-kind": kind || "source",
			title: `${tipPrefix}${item.subscriptionTitle || label}`
		},
		label
	);
}

function rxFormatExternalIpError(errCode, errMsg) {
	const isRu = rxIsRuLocale();
	const mapRu = {
		timeout: "Превышено время ожидания через выбранный выход",
		dns_failed: "Ошибка разрешения DNS через выбранный выход",
		connect_failed: "Не удалось подключиться через выбранный выход",
		tls_error: "Ошибка TLS-рукопожатия через выбранный выход",
		empty_reply: "Пустой ответ от сервера через выбранный выход",
		recv_error: "Соединение сброшено через выбранный выход",
		invalid_ip_response: "Сервис проверки IP вернул некорректный ответ",
		config_missing: "Активная конфигурация ядра не найдена (запустите RouteX)",
		outbound_not_found: "Текущий выход секции не найден в активной конфигурации",
		core_start_failed: "Не удалось запустить временную проверку выбранного выхода"
	};
	if (isRu && mapRu[errCode]) {
		return mapRu[errCode];
	}
	return errMsg || (isRu ? "Не удалось выполнить запрос через выбранный выход" : "Failed to check external IP through selected exit");
}

async function rxRefreshDashboardInterfaceStates(netMod) {
	if (!netMod || typeof netMod.getDevices !== "function") {
		return;
	}
	try {
		const devs = await L.resolveDefault(netMod.getDevices(), []);
		RX_DASHBOARD_IFACE_STATE.clear();
		for (const dev of devs || []) {
			const name = dev && typeof dev.getName === "function" ? `${dev.getName() || ""}`.trim() : "";
			if (!name) continue;
			const rawUp = typeof dev._devstate === "function" ? dev._devstate("up") : null;
			const up = typeof rawUp === "boolean" ? rawUp : (typeof dev.isUp === "function" ? !!dev.isUp() : false);
			RX_DASHBOARD_IFACE_STATE.set(name, { present: true, up, state: up ? "up" : "down" });
		}
		RX_DASHBOARD_IFACE_LOADED = true;
	} catch {
		// ignore transient RPC errors
	}
}

function rxGetTunnelInterfaceState(interfaceName) {
	const name = `${interfaceName || ""}`.trim();
	if (!name || !RX_DASHBOARD_IFACE_LOADED) {
		return "";
	}
	const info = RX_DASHBOARD_IFACE_STATE.get(name);
	if (!info || !info.present) {
		return "missing";
	}
	return info.up ? "up" : "down";
}

function rxRenderTunnelInterfaceBadge(item) {
	const name = `${item?.interfaceName || ""}`.trim();
	if (!name) {
		return void 0;
	}
	const st = rxGetTunnelInterfaceState(name);
	const isRu = rxIsRuLocale();
	let label = isRu ? "Интерфейс" : "Interface";
	let stateCls = "unknown";
	if (st === "up") {
		label = isRu ? "Интерфейс: поднят" : "Interface: up";
		stateCls = "up";
	} else if (st === "down") {
		label = isRu ? "Интерфейс: отключён" : "Interface: down";
		stateCls = "down";
	} else if (st === "missing") {
		label = isRu ? "Интерфейс: отсутствует" : "Interface: missing";
		stateCls = "missing";
	}
	return E("span", {
		class: `fkp_dashboard-page__tunnel-iface-state fkp_dashboard-page__tunnel-iface-state--${stateCls}`,
		"data-rx-tunnel-iface": name,
		"data-rx-tunnel-iface-state": stateCls,
		title: `${name} — ${label}`
	}, [
		E("span", { class: "fkp_dashboard-page__tunnel-iface-state__dot" }),
		label
	]);
}

function rxRecordSingleNodeResult(sectionName, code, item, jobData, errMessage) {
	const key = `${sectionName}:${code}`;
	const ifaceState = item?.interfaceName ? rxGetTunnelInterfaceState(item.interfaceName) : "";
	if (jobData && jobData.success === true && Number(jobData.delay_ms) > 0) {
		RX_SINGLE_NODE_RESULTS.set(key, {
			status: "ok",
			delayMs: Number(jobData.delay_ms),
			errorCode: "",
			errorMessage: ""
		});
		return;
	}
	const rawCode = `${jobData?.error_code || ""}`.trim().toLowerCase();
	const rawDetail = `${jobData?.detail || jobData?.message || errMessage || ""}`.trim();
	let status = "error";
	if (ifaceState === "missing" || rawCode === "interface_missing") {
		status = "missing";
		if (item?.interfaceName) RX_DASHBOARD_IFACE_STATE.set(item.interfaceName, { present: false, up: false, state: "missing" });
	} else if (rawCode === "timeout" || /timeout|deadline exceeded/i.test(rawDetail)) {
		status = "timeout";
	} else if (rawCode === "interface_down") {
		status = "error";
		if (item?.interfaceName) RX_DASHBOARD_IFACE_STATE.set(item.interfaceName, { present: true, up: false, state: "down" });
	}
	RX_SINGLE_NODE_RESULTS.set(key, {
		status,
		delayMs: 0,
		errorCode: rawCode || status,
		errorMessage: rawDetail
	});
}

function rxFormatSingleNodeTestResult(sectionName, item, defaultFormatFn) {
	const key = `${sectionName}:${item?.code || ""}`;
	const rec = RX_SINGLE_NODE_RESULTS.get(key);
	const isRu = rxIsRuLocale();
	const ifaceState = item?.interfaceName ? rxGetTunnelInterfaceState(item.interfaceName) : "";
	if (rec) {
		if (rec.status === "ok" && rec.delayMs > 0) {
			const cls = rec.delayMs < 800
				? "fkp_dashboard-page__outbound-grid__item__latency--green"
				: (rec.delayMs < 1500
					? "fkp_dashboard-page__outbound-grid__item__latency--yellow"
					: "fkp_dashboard-page__outbound-grid__item__latency--red");
			return { text: `${rec.delayMs}ms`, cls, status: "ok", title: void 0 };
		}
		if (rec.status === "missing") {
			return {
				text: isRu ? "Интерфейс отсутствует" : "Interface missing",
				cls: "fkp_dashboard-page__outbound-grid__item__latency--red",
				status: "missing",
				title: rec.errorMessage || (isRu ? "Сетевой интерфейс не найден в системе" : "Network interface not found")
			};
		}
		if (rec.status === "timeout") {
			return {
				text: isRu ? "Тайм-аут" : "Timeout",
				cls: "fkp_dashboard-page__outbound-grid__item__latency--red",
				status: "timeout",
				title: rec.errorMessage || (isRu ? "Превышено время ожидания ответа через выход" : "Request timed out through this exit")
			};
		}
		return {
			text: isRu ? "Ошибка" : "Error",
			cls: "fkp_dashboard-page__outbound-grid__item__latency--red",
			status: "error",
			title: rec.errorMessage || (isRu ? "Ошибка проверки доступности выхода" : "Exit availability check failed")
		};
	}
	if (item?.latencyStatus === "unavailable") {
		if (ifaceState === "missing") {
			return {
				text: isRu ? "Интерфейс отсутствует" : "Interface missing",
				cls: "fkp_dashboard-page__outbound-grid__item__latency--red",
				status: "missing",
				title: isRu ? "Сетевой интерфейс не найден в системе" : "Network interface not found"
			};
		}
		return {
			text: typeof defaultFormatFn === "function" ? defaultFormatFn(item.latency, item.latencyStatus) : (isRu ? "Недоступно" : "Unavailable"),
			cls: "fkp_dashboard-page__outbound-grid__item__latency--red",
			status: "unavailable",
			title: _("The last connection check failed. Repeat the latency test to check availability.")
		};
	}
	if (item?.latency > 0) {
		const cls = item.latency < 800
			? "fkp_dashboard-page__outbound-grid__item__latency--green"
			: (item.latency < 1500
				? "fkp_dashboard-page__outbound-grid__item__latency--yellow"
				: "fkp_dashboard-page__outbound-grid__item__latency--red");
		return {
			text: typeof defaultFormatFn === "function" ? defaultFormatFn(item.latency, item.latencyStatus) : `${item.latency}ms`,
			cls,
			status: "ok",
			title: void 0
		};
	}
	return {
		text: typeof defaultFormatFn === "function" ? defaultFormatFn(item?.latency, item?.latencyStatus) : "-",
		cls: "fkp_dashboard-page__outbound-grid__item__latency--empty",
		status: "idle",
		title: _("No latency result is available. Use the latency test button to check this connection.")
	};
}

function rxRenderSingleNodeTestButton(sectionName, item, onTestSingle) {
	if (!item || !item.code || item.runtimeAvailable === false) {
		return void 0;
	}
	const key = `${sectionName}:${item.code}`;
	const busy = RX_SINGLE_NODE_TESTING.has(key);
	const isRu = rxIsRuLocale();
	const label = isRu ? "Тест" : "Test";
	const tip = item.interfaceName
		? (isRu ? "Проверить доступность и задержку через этот туннель" : "Test availability and latency through this tunnel")
		: (isRu ? "Проверить задержку этого сервера" : "Test latency for this server");
	return E("button", {
		type: "button",
		class: `btn fkp_dashboard-page__outbound-grid__item__test-button${busy ? " is-busy" : ""}`,
		"data-rx-dashboard-node-test": item.code,
		"data-rx-dashboard-node-section": sectionName,
		"data-rx-tunnel-test": item.interfaceName || void 0,
		disabled: busy ? true : void 0,
		title: tip,
		"aria-label": tip,
		click: (ev) => {
			ev.preventDefault();
			ev.stopPropagation();
			if (!busy && typeof onTestSingle === "function") {
				onTestSingle(sectionName, item.code, item);
			}
		}
	}, busy ? "…" : label);
}

function rxRenderCheckIpButton(sectionName, onCheckIp) {
	const st = RX_SECTION_IP_STATE.get(sectionName);
	const busy = !!(st && st.loading);
	const isRu = rxIsRuLocale();
	const label = busy
		? (isRu ? "Проверка IP..." : "Checking IP...")
		: (isRu ? "Проверить внешний IP" : "Check external IP");
	return E("button", {
		type: "button",
		class: "btn dashboard-sections-grid-item-check-ip",
		"data-rx-check-ip-section": sectionName,
		disabled: busy ? true : void 0,
		click: (ev) => {
			ev.preventDefault();
			ev.stopPropagation();
			if (!busy && typeof onCheckIp === "function") {
				onCheckIp(sectionName);
			}
		}
	}, label);
}

function rxRenderSectionIpBanner(sectionName, onDismiss) {
	const st = RX_SECTION_IP_STATE.get(sectionName);
	if (!st || (!st.loading && !st.data)) {
		return void 0;
	}
	const isRu = rxIsRuLocale();
	if (st.loading) {
		return E("div", {
			class: "fkp_dashboard-page__section-ip fkp_dashboard-page__section-ip--loading",
			"data-rx-section-ip-result": sectionName,
			"data-rx-section-ip-status": "loading"
		}, [
			E("span", { class: "fkp_dashboard-page__section-ip__dot" }),
			E("span", {}, isRu ? "Определение внешнего IP через текущий выход секции..." : "Checking external IP through current section exit...")
		]);
	}
	const d = st.data || {};
	const exitName = d.display_name || d.outbound || "";
	const dismissBtn = E("button", {
		type: "button",
		class: "btn fkp_dashboard-page__section-ip__close",
		title: isRu ? "Скрыть" : "Dismiss",
		click: (ev) => {
			ev.preventDefault();
			ev.stopPropagation();
			RX_SECTION_IP_STATE.delete(sectionName);
			if (typeof onDismiss === "function") onDismiss();
		}
	}, "×");

	if (d.success && d.ip) {
		return E("div", {
			class: "fkp_dashboard-page__section-ip fkp_dashboard-page__section-ip--ok",
			"data-rx-section-ip-result": sectionName,
			"data-rx-section-ip-status": "ok",
			"data-rx-section-ip-value": d.ip,
			"data-rx-section-ip-outbound": d.outbound || ""
		}, [
			E("span", { class: "fkp_dashboard-page__section-ip__dot" }),
			E("span", { class: "fkp_dashboard-page__section-ip__main" }, [
				E("span", {}, isRu ? "Внешний IP: " : "External IP: "),
				E("strong", { "data-rx-section-ip-addr": sectionName }, d.ip),
				exitName ? E("span", { class: "fkp_dashboard-page__section-ip__meta" }, ` (${isRu ? "выход" : "exit"}: ${exitName}${d.latency_ms ? `, ${d.latency_ms} ms` : ""})`) : ""
			]),
			dismissBtn
		]);
	}

	const errText = rxFormatExternalIpError(d.error_code || "", d.error || "");
	return E("div", {
		class: "fkp_dashboard-page__section-ip fkp_dashboard-page__section-ip--error",
		"data-rx-section-ip-result": sectionName,
		"data-rx-section-ip-status": "error",
		"data-rx-section-ip-outbound": d.outbound || ""
	}, [
		E("span", { class: "fkp_dashboard-page__section-ip__dot" }),
		E("span", { class: "fkp_dashboard-page__section-ip__main", "data-rx-section-ip-error": sectionName }, [
			exitName ? E("strong", {}, `${exitName}: `) : "",
			errText
		]),
		dismissBtn
	]);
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
