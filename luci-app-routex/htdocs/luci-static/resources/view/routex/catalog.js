"use strict";
"require baseclass";
"require form";
"require fs";
"require uci";
"require ui";
"require network";
"require view.routex.main as main";

const UCI_PACKAGE = main.ROUTEX_UCI_PACKAGE || "routex";
const STANDARD_PROTOCOLS = ["vless", "vmess", "trojan", "shadowsocks", "hysteria2", "tuic", "socks", "http", "wireguard", "anytls"];

function tr(s) {
	const r = _(s);
	if (r !== s) return r;
	const lang = (typeof L !== "undefined" && L.env && L.env.lang) || (typeof document !== "undefined" && document.documentElement && document.documentElement.lang) || "";
	if (!String(lang).toLowerCase().startsWith("ru")) return r;
	const RU = {
		"Subscriptions & Tunnels": "Подписки и туннели",
		"Centralized catalog of proxy subscriptions, reusable filters, and tunnel interfaces": "Единый каталог подписок, фильтров и сетевых туннелей",
		"Subscriptions": "Подписки",
		"Tunnels": "Туннели",
		"Add subscription": "Добавить подписку",
		"Add tunnel": "Добавить туннель",
		"Add filter": "Добавить фильтр",
		"Direct": "Напрямую",
		"Via %s": "Через %s",
		"Nodes: %d": "Узлов: %d",
		"Used in sections": "Секции",
		"Not bound to any section": "Не привязана",
		"Update now": "Обновить",
		"Updating...": "Обновление...",
		"Edit": "Изменить",
		"Delete": "Удалить",
		"Test": "Тест",
		"Servers": "Серверы",
		"Filters": "Фильтры",
		"All": "Все",
		"Built-in": "Встроенный",
		"No matching nodes": "Нет совпадений",
		"No cached nodes yet. Click Update to fetch.": "Кэш пуст. Нажмите «Обновить» для загрузки.",
		"Cannot delete: item is in use": "Удаление невозможно: запись используется",
		"Change the binding in the following sections before deleting:": "Измените привязку в следующих секциях перед удалением:",
		"Subscription settings": "Настройки подписки",
		"Tunnel settings": "Настройки туннеля",
		"Filter settings": "Настройки фильтра",
		"Display name": "Отображаемое имя",
		"Display name (optional, used as node prefix)": "Имя подписки (необязательно, префикс имён узлов)",
		"Optional — used as prefix for node names": "Необязательно — будет префиксом к именам узлов",
		"Unnamed": "Без имени",
		"Subscription URL": "URL подписки",
		"Download via section": "Загружать через секцию",
		"Target section": "Целевая секция",
		"Auto User-Agent": "Авто User-Agent",
		"User-Agent": "User-Agent",
		"Auto HWID": "Авто HWID",
		"HWID": "HWID",
		"Auto-update enabled": "Автообновление",
		"Update interval": "Интервал обновления",
		"Network interface": "Сетевой интерфейс",
		"Select interface": "Выберите интерфейс",
		"device": "устройство",
		"Enable DNS resolver": "Включить DNS-резолвер",
		"DNS type": "Тип DNS",
		"DNS server": "DNS-сервер",
		"Filter mode": "Режим фильтра",
		"Include protocols": "Включить протоколы",
		"Exclude protocols": "Исключить протоколы",
		"Include countries (comma-separated)": "Включить страны (через запятую)",
		"Include regex (one per line)": "Включить regex (по одному в строке)",
		"Include node names (one per line)": "Включить узлы по имени (по одному в строке)",
		"Exclude countries (comma-separated)": "Исключить страны (через запятую)",
		"Exclude regex (one per line)": "Исключить regex (по одному в строке)",
		"Exclude node names (one per line)": "Исключить узлы по имени (по одному в строке)",
		"Preview": "Предпросмотр",
		"Matches: %d of %d": "Совпадений: %d из %d",
		"Shown: %d of %d": "Показано: %d из %d",
		"Save": "Сохранить",
		"Cancel": "Отмена",
		"Close": "Закрыть",
		"Refresh": "Обновить список",
		"No subscriptions in catalog yet.": "В каталоге пока нет подписок.",
		"No tunnels in catalog yet.": "В каталоге пока нет туннелей.",
		"Check all (%d)": "Проверить все (%d)",
		"Check selected (%d)": "Проверить выбранные (%d)",
		"Cancel check": "Отменить проверку",
		"Checking: %d / %d...": "Проверка: %d / %d...",
		"Checked: %d ok, %d failed": "Проверено: %d доступно, %d с ошибкой",
		"Check cancelled (%d / %d)": "Проверка отменена (%d / %d)",
		"Check timed out (%d / %d)": "Тайм-аут проверки (%d / %d)",
		"Timeout": "Тайм-аут",
		"Cancelled": "Отменено",
		"Queued": "В очереди",
		"Checking...": "Проверка...",
		"Search servers...": "Поиск по имени, стране, протоколу...",
		"Select all shown": "Выбрать все показанные",
		"All servers": "Все серверы",
		"Filter": "Фильтр",
		"Servers & availability test": "Серверы и проверка доступности",
		"Another node check is already running.": "Другая проверка узлов уже выполняется.",
		"Subscription was updated during the check; results belong to the previous snapshot and are not bound to the new node list.": "Подписка обновилась во время проверки — результаты относятся к предыдущему снимку и не привязаны к новым узлам.",
		"Skipped: %d": "Пропущено: %d",
		"+ %d more": "+ ещё %d",
		"No servers match the search": "По запросу серверы не найдены",
		"Include": "Включить (include)",
		"Exclude": "Исключить (exclude)",
		"Mixed": "Смешанный (mixed)",
		"Disabled (All)": "Отключён (Все)",
		"Saving changes...": "Сохранение...",
		"Waiting for reload...": "Ожидание перезапуска...",
		"Loading...": "Загрузка...",
		"Failed to inspect subscriptions": "Не удалось загрузить состояние каталога подписок",
		"Failed to load subscription status": "Не удалось загрузить статус и узлы подписки",
		"Failed to start subscription update": "Не удалось запустить обновление подписки",
		"Subscription update failed": "Ошибка обновления подписки",
		"Subscription update timed out": "Превышено время ожидания обновления подписки",
		"Failed to save subscription changes": "Не удалось сохранить изменения подписки"
	};
	return RU[s] || r;
}

function injectCatalogStyles() {
	if (typeof document === "undefined" || document.getElementById("routex-catalog-styles"))
		return;
	const css = [
		/* Compact Sections-style layout for Subscriptions & Tunnels */
		".rx-catalog-root{--rx-border:var(--border-color-medium,rgba(148,163,184,.28));--rx-border-low:var(--border-color-low,rgba(148,163,184,.18));--rx-surface:var(--background-color-high,rgba(127,137,156,.05));--rx-surface-alt:var(--background-color-medium,rgba(127,137,156,.09));display:flex;flex-direction:column;gap:12px;padding:4px 0 8px;font-family:inherit;}",
		".rx-catalog-root *{box-sizing:border-box;}",
		"@keyframes rxcat-pulse{0%,100%{opacity:1;transform:scale(1);}50%{opacity:.4;transform:scale(.82);}}",

		/* Section blocks matching LuCI Sections table style */
		".rxcat-block{border:1px solid var(--rx-border);border-radius:6px;background:var(--background-color-full,transparent);overflow:hidden;}",
		".rxcat-block-head{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;padding:8px 12px;background:var(--rx-surface);border-bottom:1px solid var(--rx-border);}",
		".rxcat-block-title{display:flex;align-items:center;gap:8px;font-size:13.5px;font-weight:700;}",
		".rxcat-block-actions{display:flex;align-items:center;flex-wrap:wrap;gap:6px;}",

		/* Compact subscription rows + nested filter sub-rows */
		".rxcat-group{border-bottom:1px solid var(--rx-border);}",
		".rxcat-group:last-child{border-bottom:0;}",
		".rxcat-row{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:8px 12px;background:transparent;transition:background .12s ease;}",
		".rxcat-row:hover{background:var(--rx-surface);}",
		".rxcat-row-main{display:flex;flex-direction:column;gap:3px;min-width:0;flex:1 1 280px;}",
		".rxcat-row-top{display:flex;align-items:center;flex-wrap:wrap;gap:6px;font-size:13px;line-height:1.3;}",
		".rxcat-row-name{font-weight:700;overflow-wrap:anywhere;}",
		".rxcat-row-sub{display:flex;align-items:center;flex-wrap:wrap;gap:6px;font-size:11.5px;opacity:.78;}",
		".rxcat-url{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11.5px;max-width:420px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;display:inline-block;vertical-align:bottom;}",
		".rxcat-row-actions{display:flex;align-items:center;flex-wrap:wrap;gap:5px;flex-shrink:0;}",

		/* Nested filters under each subscription */
		".rxcat-filters-wrap{border-top:1px dashed var(--rx-border-low);background:var(--rx-surface);padding:4px 12px 6px 26px;display:flex;flex-direction:column;gap:3px;}",
		".rxcat-filter-row{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:4px 8px;border-radius:5px;border:1px solid var(--rx-border-low);background:var(--background-color-full,rgba(255,255,255,.02));}",
		".rxcat-filter-row:hover{border-color:var(--rx-border);}",
		".rxcat-filter-left{display:flex;align-items:center;flex-wrap:wrap;gap:6px;min-width:0;flex:1 1 200px;font-size:12px;}",
		".rxcat-filter-name{font-weight:600;}",
		".rxcat-filter-summary{font-size:11px;opacity:.74;overflow-wrap:anywhere;}",

		/* Compact pills & tags */
		".rxcat-pill,#modal_overlay .rxcat-pill{display:inline-flex;align-items:center;gap:4px;padding:1px 7px;border-radius:999px;font-size:11px;font-weight:600;line-height:1.4;white-space:nowrap;border:1px solid transparent;}",
		".rxcat-dot,#modal_overlay .rxcat-dot{width:6px;height:6px;border-radius:50%;background:currentColor;display:inline-block;}",
		".rxcat-dot.pulse,#modal_overlay .rxcat-dot.pulse{animation:rxcat-pulse 1.4s infinite ease-in-out;}",
		".rxcat-tag,#modal_overlay .rxcat-tag{display:inline-flex;align-items:center;font-size:11px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;padding:1px 6px;border-radius:4px;background:rgba(148,163,184,.14);border:1px solid rgba(148,163,184,.22);line-height:1.35;}",
		".rxcat-btn-sm,#modal_overlay .rxcat-btn-sm{padding:2px 8px !important;font-size:11.5px !important;line-height:1.5 !important;min-height:0 !important;}",
		".rxcat-btn-xs,#modal_overlay .rxcat-btn-xs{padding:1px 7px !important;font-size:11px !important;line-height:1.45 !important;min-height:0 !important;}",
		".rxcat-empty{padding:12px;font-size:12px;opacity:.72;text-align:center;}",
		".rxcat-inline-err{margin:0 12px 6px;padding:6px 10px;border-radius:5px;font-size:11.5px;color:#b91c1c;background:rgba(239,68,68,.11);border:1px solid rgba(239,68,68,.36);overflow-wrap:anywhere;}",
		".rxcat-block-err{margin:8px 12px;padding:7px 10px;border-radius:5px;font-size:12px;color:#b91c1c;background:rgba(239,68,68,.11);border:1px solid rgba(239,68,68,.36);overflow-wrap:anywhere;}",

		/* Modal forms & unified server probe modal */
		"#modal_overlay .rxcat-field-row{display:grid;grid-template-columns:190px 1fr;gap:6px 12px;align-items:center;margin-bottom:8px;}",
		"#modal_overlay .rxcat-field-row label{font-weight:600;font-size:12.5px;}",
		"#modal_overlay .rxcat-proto-grid{display:flex;flex-wrap:wrap;gap:6px;}",
		"#modal_overlay .rxcat-proto-chip{display:inline-flex;align-items:center;gap:4px;padding:3px 8px;border-radius:6px;border:1px solid rgba(148,163,184,.35);background:rgba(148,163,184,.08);font-size:11.5px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;cursor:pointer;user-select:none;}",
		"#modal_overlay .rxcat-proto-chip input{margin:0;}",
		"#modal_overlay .rxcat-preview-box{margin-top:8px;padding:8px 10px;border:1px solid rgba(148,163,184,.3);border-radius:6px;background:rgba(148,163,184,.06);font-size:12px;max-height:150px;overflow-y:auto;}",
		"#modal_overlay .rxcat-banner{padding:8px 10px;border-radius:6px;font-size:12px;margin-bottom:8px;border:1px solid transparent;}",
		"#modal_overlay .rxcat-banner-warn{background:rgba(245,158,11,.13);border-color:rgba(245,158,11,.42);}",
		"#modal_overlay .rxcat-banner-err{background:rgba(239,68,68,.13);border-color:rgba(239,68,68,.42);}",
		"#modal_overlay .rxcat-probe-toolbar{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin-bottom:8px;}",
		"#modal_overlay .rxcat-probe-search{flex:1 1 180px;min-width:140px;}",
		"#modal_overlay .rxcat-probe-progress{display:flex;align-items:center;gap:10px;flex-wrap:wrap;font-size:12px;margin-bottom:8px;}",
		"#modal_overlay .rxcat-progress-bar{flex:0 0 130px;height:6px;border-radius:99px;background:rgba(148,163,184,.25);overflow:hidden;}",
		"#modal_overlay .rxcat-progress-bar > div{height:100%;border-radius:99px;transition:width .2s ease;}",
		"#modal_overlay .rxcat-node-scroll{max-height:54vh;overflow-y:auto;border:1px solid rgba(148,163,184,.28);border-radius:6px;}",
		"#modal_overlay .rxcat-node-row{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:6px 10px;border-bottom:1px solid rgba(148,163,184,.16);font-size:12px;}",
		"#modal_overlay .rxcat-node-row:last-child{border-bottom:0;}",
		"#modal_overlay .rxcat-node-row:hover{background:rgba(148,163,184,.08);}",
		"#modal_overlay .rxcat-node-left{display:flex;align-items:center;gap:7px;min-width:0;flex:1 1 200px;cursor:pointer;margin:0;}",
		"#modal_overlay .rxcat-node-name{overflow-wrap:anywhere;font-weight:500;}",
		"#modal_overlay .rxcat-node-right{display:flex;align-items:center;gap:6px;flex-shrink:0;}",

		/* Responsive mobile layout */
		"@media (max-width: 720px){",
		"  .rxcat-row,.rxcat-filter-row{flex-direction:column;align-items:stretch;gap:6px;}",
		"  .rxcat-row-main,.rxcat-filter-left{flex:0 0 auto;width:100%;}",
		"  .rxcat-row-actions{justify-content:flex-start;}",
		"  .rxcat-filters-wrap{padding:4px 8px 6px 12px;}",
		"  .rxcat-url{max-width:100%;}",
		"  #modal_overlay .rxcat-field-row{grid-template-columns:1fr;gap:3px;}",
		"  #modal_overlay .rxcat-field-row select.cbi-input-select{min-height:38px;font-size:14px;width:100%;}",
		"  #modal_overlay .rxcat-node-row{flex-direction:column;align-items:stretch;gap:5px;}",
		"  #modal_overlay .rxcat-node-left{flex:0 0 auto;width:100%;}",
		"  #modal_overlay .rxcat-node-right{justify-content:flex-end;}",
		"}"
	].join("\n");
	const st = document.createElement("style");
	st.id = "routex-catalog-styles";
	st.textContent = css;
	document.head.appendChild(st);
}

function softPill(text, color, attrs, withDot, pulse) {
	return E("span", Object.assign({
		class: "rxcat-pill",
		style: `color:${color};background:${color}18;border-color:${color}44;`
	}, attrs || {}), [
		withDot ? E("span", { class: `rxcat-dot${pulse ? " pulse" : ""}` }) : "",
		text
	]);
}

function asArray(v) {
	if (Array.isArray(v)) return v.map(x => `${x || ""}`.trim()).filter(Boolean);
	const s = `${v || ""}`.trim();
	return s ? [s] : [];
}

function parseSubRef(raw) {
	const s = `${raw || ""}`.trim();
	const idx = s.indexOf(":");
	if (idx < 0) return { ref: s, subId: s, filterId: "all" };
	return { ref: s, subId: s.slice(0, idx).trim(), filterId: s.slice(idx + 1).trim() || "all" };
}

function nextCatalogId(prefix) {
	const existing = new Set();
	for (const sec of uci.sections(UCI_PACKAGE)) {
		if (sec && sec[".name"]) existing.add(sec[".name"]);
	}
	const st = uci.state || {};
	for (const bucket of [st.values, st.creates, st.deletes]) {
		const pkg = bucket && bucket[UCI_PACKAGE];
		if (pkg && typeof pkg === "object") {
			for (const sid of Object.keys(pkg)) existing.add(sid);
		}
	}
	for (let i = 1; i < 100000; i++) {
		const id = `${prefix}${i}`;
		if (!existing.has(id)) return id;
	}
	return `${prefix}${Date.now()}`;
}

function getAllSections() {
	return uci.sections(UCI_PACKAGE, "section") || [];
}

function sectionDisplayName(sec) {
	if (!sec) return "";
	return `${sec.label || sec[".name"] || ""}`.trim();
}

function extractUrlHost(rawUrl) {
	const m = `${rawUrl || ""}`.trim().match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^/?#]+)/);
	if (!m) return "";
	return m[1].replace(/^.*@/, "");
}

function subscriptionDisplayTitle(sub) {
	if (!sub) return "";
	const lbl = `${sub.label || ""}`.trim();
	if (lbl) return lbl;
	const host = extractUrlHost(sub.url);
	return host || sub[".name"] || "";
}

function findSubscriptionUsage(subId) {
	const used = [];
	for (const sec of getAllSections()) {
		const refs = asArray(sec.subscription_refs);
		for (const raw of refs) {
			const p = parseSubRef(raw);
			if (p.subId === subId) {
				const flt = p.filterId !== "all" ? uci.get(UCI_PACKAGE, p.filterId) : null;
				used.push({
					sectionId: sec[".name"],
					sectionLabel: sectionDisplayName(sec),
					filterId: p.filterId,
					filterLabel: p.filterId === "all" ? tr("All") : `${flt && flt.label ? flt.label : p.filterId}`
				});
			}
		}
	}
	return used;
}

function findFilterUsage(filterId) {
	const used = [];
	for (const sec of getAllSections()) {
		const refs = asArray(sec.subscription_refs);
		for (const raw of refs) {
			const p = parseSubRef(raw);
			if (p.filterId === filterId) {
				used.push({
					sectionId: sec[".name"],
					sectionLabel: sectionDisplayName(sec),
					subId: p.subId
				});
			}
		}
	}
	return used;
}

function findOwnedSubscriptionFilters(subId) {
	const sid = `${subId || ""}`.trim();
	if (!sid) return [];
	return (uci.sections(UCI_PACKAGE, "subscription_filter") || [])
		.filter(f => f && f[".name"] && `${f.subscription || ""}`.trim() === sid);
}

function findSubscriptionDeleteUsages(subId) {
	const seen = new Set();
	const usages = [];
	const pushUnique = (u) => {
		const key = `${u.sectionId || ""}:${u.filterId || ""}`;
		if (seen.has(key)) return;
		seen.add(key);
		usages.push(u);
	};
	for (const u of findSubscriptionUsage(subId)) {
		pushUnique(u);
	}
	for (const flt of findOwnedSubscriptionFilters(subId)) {
		const fid = flt[".name"];
		const fltLabel = `${flt.label || fid}`.trim();
		for (const u of findFilterUsage(fid)) {
			pushUnique({
				sectionId: u.sectionId,
				sectionLabel: u.sectionLabel,
				filterId: fid,
				filterLabel: fltLabel
			});
		}
	}
	return usages;
}

function findTunnelUsage(tunId) {
	const used = [];
	for (const sec of getAllSections()) {
		const refs = asArray(sec.tunnel_refs);
		if (refs.includes(tunId)) {
			used.push({
				sectionId: sec[".name"],
				sectionLabel: sectionDisplayName(sec)
			});
		}
	}
	return used;
}

function showBlockedDeleteModal(entityLabel, usages) {
	injectCatalogStyles();
	ui.showModal(tr("Cannot delete: item is in use"), [
		E("div", { "data-rx-delete-blocked": "1", class: "rxcat-banner rxcat-banner-warn" }, [
			E("div", { style: "font-weight:600;margin-bottom:6px;" }, `${entityLabel}: ${tr("Change the binding in the following sections before deleting:")}`),
			E("ul", { "data-rx-delete-blocked-sections": "1", style: "margin:4px 0 0 18px;" },
				usages.map(u => E("li", {}, `${u.sectionLabel} (${u.sectionId})${u.filterLabel ? ` — ${u.filterLabel}` : ""}`))
			)
		]),
		E("div", { class: "right" }, [
			E("button", { type: "button", class: "btn cbi-button-neutral", click: ui.hideModal }, tr("Close"))
		])
	]);
}

async function execInspect(arg) {
	try {
		const args = arg ? ["subscription_catalog_inspect", arg] : ["subscription_catalog_inspect"];
		const res = await fs.exec("/usr/bin/routex-read", args);
		if (res && res.stdout) {
			const parsed = JSON.parse(res.stdout);
			if (parsed && parsed.success !== false) {
				return parsed;
			}
			return {
				success: false,
				error: (parsed && (parsed.error || parsed.message)) || "inspect_failed",
				subscriptions: null
			};
		}
		const errText = (res && (res.stderr || `exit ${res.code}`)) || "empty_response";
		return { success: false, error: `${errText}`.trim(), subscriptions: null };
	} catch (e) {
		console.warn("catalog inspect failed", e);
		return { success: false, error: (e && e.message) || "rpc_timeout", subscriptions: null };
	}
}

async function execSubUpdateAsync(subId) {
	try {
		const res = await fs.exec("/usr/bin/routex", ["subscription_update_async", subId]);
		if (res && res.stdout) {
			return JSON.parse(res.stdout);
		}
		const errText = (res && (res.stderr || `exit ${res.code}`)) || "empty_response";
		return { success: false, error: `${errText}`.trim() };
	} catch (e) {
		console.warn("subscription_update_async failed", e);
		return { success: false, error: (e && e.message) || "rpc_failed" };
	}
}

async function execSubUpdateStatus(jobId) {
	try {
		const res = await fs.exec("/usr/bin/routex-read", ["subscription_update_status", jobId]);
		if (res && res.stdout) {
			return JSON.parse(res.stdout);
		}
		const errText = (res && (res.stderr || `exit ${res.code}`)) || "empty_response";
		return { success: false, running: false, error: `${errText}`.trim() };
	} catch (e) {
		console.warn("subscription_update_status failed", e);
		return { success: false, running: false, error: (e && e.message) || "rpc_failed" };
	}
}

async function execProbeStart(payload) {
	try {
		const res = await fs.exec("/usr/bin/routex", ["subscription_probe_start", JSON.stringify(payload || {})]);
		if (res && res.stdout) return JSON.parse(res.stdout);
	} catch (e) {
		console.warn("subscription_probe_start failed", e);
	}
	return { success: false, error: "exec_failed" };
}

async function execProbeStatus(target) {
	try {
		const args = target ? ["subscription_probe_status", target] : ["subscription_probe_status"];
		const res = await fs.exec("/usr/bin/routex-read", args);
		if (res && res.stdout) return JSON.parse(res.stdout);
	} catch (e) {
		console.warn("subscription_probe_status failed", e);
	}
	return { success: false, found: false, running: false };
}

async function execProbeCancel(target) {
	try {
		const res = await fs.exec("/usr/bin/routex", ["subscription_probe_cancel", target || ""]);
		if (res && res.stdout) return JSON.parse(res.stdout);
	} catch (e) {
		console.warn("subscription_probe_cancel failed", e);
	}
	return { success: false, cancelled: false };
}

function splitCsvInput(val) {
	return `${val || ""}`.split(/[\s,;]+/).map(s => s.trim().toUpperCase()).filter(Boolean);
}

function splitLinesInput(val) {
	return `${val || ""}`.split(/\r?\n/).map(s => s.trim()).filter(Boolean);
}

function setUciList(sid, key, arr) {
	uci.unset(UCI_PACKAGE, sid, key);
	if (arr && arr.length > 0) uci.set(UCI_PACKAGE, sid, key, arr);
}

function notifyCatalogChanged() {
	if (typeof window !== "undefined") {
		window.dispatchEvent(new CustomEvent("routex:catalog-changed"));
	}
}

function fieldRow(label, inputEl, extraAttrs) {
	return E("div", Object.assign({ class: "rxcat-field-row" }, extraAttrs || {}), [
		E("label", {}, label),
		inputEl
	]);
}

function showSubscriptionModal(existingId, onSaved) {
	injectCatalogStyles();
	const existing = existingId ? (uci.get(UCI_PACKAGE, existingId) || {}) : {};
	const sections = getAllSections();

	const labelIn = E("input", {
		type: "text",
		class: "cbi-input-text",
		style: "width:100%;",
		value: existing.label || "",
		placeholder: tr("Optional — used as prefix for node names"),
		"data-rx-field": "label"
	});
	const urlIn = E("input", {
		type: "text",
		class: "cbi-input-text",
		style: "width:100%;",
		value: existing.url || "",
		placeholder: "https://example.com/sub",
		"data-rx-field": "url"
	});
	const viaProxyCb = E("input", {
		type: "checkbox",
		checked: `${existing.download_via_proxy_enabled || "0"}` === "1" ? "" : null,
		"data-rx-field": "download_via_proxy_enabled"
	});
	const viaSecSel = E("select", {
		class: "cbi-input-select",
		style: "width:100%;",
		"data-rx-field": "download_via_proxy_section"
	},
		[E("option", { value: "", selected: !existing.download_via_proxy_section ? "" : null }, "—")].concat(sections.map(s =>
			E("option", { value: s[".name"], selected: existing.download_via_proxy_section === s[".name"] ? "" : null }, `${sectionDisplayName(s)} (${s[".name"]})`)
		))
	);
	const autoUaCb = E("input", { type: "checkbox", checked: (existing.auto_user_agent != null ? `${existing.auto_user_agent}` === "1" : true) ? "" : null, "data-rx-field": "auto_user_agent" });
	const uaIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: existing.user_agent || "", "data-rx-field": "user_agent" });
	const autoHwidCb = E("input", { type: "checkbox", checked: (existing.auto_hwid != null ? `${existing.auto_hwid}` === "1" : true) ? "" : null, "data-rx-field": "auto_hwid" });
	const hwidIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: existing.hwid || "", "data-rx-field": "hwid" });
	const updEnCb = E("input", { type: "checkbox", checked: (existing.subscription_update_enabled != null ? `${existing.subscription_update_enabled}` === "1" : true) ? "" : null, "data-rx-field": "subscription_update_enabled" });
	const updIntIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: existing.subscription_update_interval || "1h", "data-rx-field": "subscription_update_interval" });
	const errBox = E("div", { class: "rxcat-banner rxcat-banner-err", style: "display:none;" });

	ui.showModal(tr("Subscription settings"), [
		errBox,
		fieldRow(tr("Display name (optional, used as node prefix)"), labelIn),
		fieldRow(tr("Subscription URL"), urlIn),
		fieldRow(tr("Download via section"), viaProxyCb),
		fieldRow(tr("Target section"), viaSecSel),
		fieldRow(tr("Auto User-Agent"), autoUaCb),
		fieldRow(tr("User-Agent"), uaIn),
		fieldRow(tr("Auto HWID"), autoHwidCb),
		fieldRow(tr("HWID"), hwidIn),
		fieldRow(tr("Auto-update enabled"), updEnCb),
		fieldRow(tr("Update interval"), updIntIn),
		E("div", { class: "right", style: "margin-top:12px;display:flex;gap:8px;justify-content:flex-end;" }, [
			E("button", { type: "button", class: "btn cbi-button-neutral", click: ui.hideModal }, tr("Cancel")),
			E("button", {
				type: "button",
				class: "btn cbi-button-positive",
				"data-rx-modal-save": "subscription",
				click: () => {
					const url = urlIn.value.trim();
					if (!url || !/^https?:\/\//i.test(url)) {
						errBox.textContent = "URL must start with http:// or https://";
						errBox.style.display = "block";
						return;
					}
					if (!autoHwidCb.checked && !hwidIn.value.trim()) {
						errBox.textContent = "HWID is required when Auto HWID is disabled";
						errBox.style.display = "block";
						return;
					}
					if (viaProxyCb.checked && !viaSecSel.value) {
						errBox.textContent = "Select a target section for download-via-section";
						errBox.style.display = "block";
						return;
					}
					const id = existingId || nextCatalogId("sub_");
					if (!existingId) uci.add(UCI_PACKAGE, "catalog_subscription", id);
					const cleanLabel = labelIn.value.trim();
					if (cleanLabel) {
						uci.set(UCI_PACKAGE, id, "label", cleanLabel);
					} else {
						uci.unset(UCI_PACKAGE, id, "label");
					}
					// Keep prefix driven cleanly by optional display name
					uci.unset(UCI_PACKAGE, id, "prefix_nodes");
					uci.unset(UCI_PACKAGE, id, "node_prefix");
					uci.set(UCI_PACKAGE, id, "url", url);
					uci.set(UCI_PACKAGE, id, "download_via_proxy_enabled", viaProxyCb.checked ? "1" : "0");
					if (viaProxyCb.checked) uci.set(UCI_PACKAGE, id, "download_via_proxy_section", viaSecSel.value);
					else uci.unset(UCI_PACKAGE, id, "download_via_proxy_section");
					uci.set(UCI_PACKAGE, id, "auto_user_agent", autoUaCb.checked ? "1" : "0");
					if (!autoUaCb.checked && uaIn.value.trim()) uci.set(UCI_PACKAGE, id, "user_agent", uaIn.value.trim());
					else if (autoUaCb.checked) uci.unset(UCI_PACKAGE, id, "user_agent");
					uci.set(UCI_PACKAGE, id, "auto_hwid", autoHwidCb.checked ? "1" : "0");
					if (!autoHwidCb.checked && hwidIn.value.trim()) uci.set(UCI_PACKAGE, id, "hwid", hwidIn.value.trim());
					else if (autoHwidCb.checked) uci.unset(UCI_PACKAGE, id, "hwid");
					uci.set(UCI_PACKAGE, id, "subscription_update_enabled", updEnCb.checked ? "1" : "0");
					uci.set(UCI_PACKAGE, id, "subscription_update_interval", updIntIn.value.trim() || "1h");
					if (existing.show_dashboard_metadata == null) uci.set(UCI_PACKAGE, id, "show_dashboard_metadata", "1");
					if (existing.include_urltest_groups == null) uci.set(UCI_PACKAGE, id, "include_urltest_groups", "1");
					ui.hideModal();
					notifyCatalogChanged();
					if (typeof onSaved === "function") onSaved(id);
				}
			}, tr("Save"))
		])
	]);
}

function buildProtocolChecklist(allProtocols, initialSelected, fieldName, onChanged) {
	const selected = new Set(asArray(initialSelected).map(p => p.toLowerCase()));
	const wrap = E("div", { class: "rxcat-proto-grid", "data-rx-proto-group": fieldName });
	const checkboxes = [];
	for (const proto of allProtocols) {
		const cb = E("input", {
			type: "checkbox",
			value: proto,
			"data-rx-field": `${fieldName}:${proto}`,
			checked: selected.has(proto) ? "" : null,
			change: () => { if (typeof onChanged === "function") onChanged(); }
		});
		checkboxes.push(cb);
		wrap.appendChild(E("label", { class: "rxcat-proto-chip" }, [cb, proto]));
	}
	return {
		el: wrap,
		getValues: () => checkboxes.filter(cb => cb.checked).map(cb => cb.value)
	};
}

function showFilterModal(subId, existingId, subInfo, onSaved) {
	injectCatalogStyles();
	const existing = existingId ? (uci.get(UCI_PACKAGE, existingId) || {}) : {};
	const detectedProtos = (subInfo && Array.isArray(subInfo.protocols)) ? subInfo.protocols : [];
	const existingProtos = asArray(existing.include_protocols).concat(asArray(existing.exclude_protocols));
	const allProtocols = Array.from(new Set([
		...detectedProtos.map(p => `${p}`.toLowerCase()),
		...existingProtos.map(p => `${p}`.toLowerCase()),
		...STANDARD_PROTOCOLS
	])).filter(Boolean);

	const labelIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: existing.label || "", "data-rx-field": "filter_label" });
	const modeSel = E("select", { class: "cbi-input-select", style: "width:100%;", "data-rx-field": "filter_mode" }, [
		E("option", { value: "include", selected: (existing.filter_mode || "include") === "include" ? "" : null }, tr("Include")),
		E("option", { value: "exclude", selected: existing.filter_mode === "exclude" ? "" : null }, tr("Exclude")),
		E("option", { value: "mixed", selected: existing.filter_mode === "mixed" ? "" : null }, tr("Mixed")),
		E("option", { value: "disabled", selected: existing.filter_mode === "disabled" ? "" : null }, tr("Disabled (All)"))
	]);

	let debounceTimer = null;
	const schedulePreview = () => {
		if (debounceTimer) clearTimeout(debounceTimer);
		debounceTimer = setTimeout(() => runPreview(), 220);
	};

	const incProtoList = buildProtocolChecklist(allProtocols, existing.include_protocols, "include_protocols", schedulePreview);
	const excProtoList = buildProtocolChecklist(allProtocols, existing.exclude_protocols, "exclude_protocols", schedulePreview);

	const incCountriesIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: asArray(existing.include_countries).join(", "), placeholder: "DE, NL", "data-rx-field": "include_countries" });
	const incRegexIn = E("textarea", { class: "cbi-input-textarea", style: "width:100%;", rows: 2, "data-rx-field": "include_regex" }, asArray(existing.include_regex).join("\n"));
	const incOutIn = E("textarea", { class: "cbi-input-textarea", style: "width:100%;", rows: 2, "data-rx-field": "include_outbounds" }, asArray(existing.include_outbounds).join("\n"));
	const excCountriesIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: asArray(existing.exclude_countries).join(", "), placeholder: "US", "data-rx-field": "exclude_countries" });
	const excRegexIn = E("textarea", { class: "cbi-input-textarea", style: "width:100%;", rows: 2, "data-rx-field": "exclude_regex" }, asArray(existing.exclude_regex).join("\n"));
	const excOutIn = E("textarea", { class: "cbi-input-textarea", style: "width:100%;", rows: 2, "data-rx-field": "exclude_outbounds" }, asArray(existing.exclude_outbounds).join("\n"));

	const incRows = [
		fieldRow(tr("Include protocols"), incProtoList.el),
		fieldRow(tr("Include countries (comma-separated)"), incCountriesIn),
		fieldRow(tr("Include regex (one per line)"), incRegexIn),
		fieldRow(tr("Include node names (one per line)"), incOutIn)
	];
	const excRows = [
		fieldRow(tr("Exclude protocols"), excProtoList.el),
		fieldRow(tr("Exclude countries (comma-separated)"), excCountriesIn),
		fieldRow(tr("Exclude regex (one per line)"), excRegexIn),
		fieldRow(tr("Exclude node names (one per line)"), excOutIn)
	];

	const syncFieldVisibility = () => {
		const m = modeSel.value;
		const showInc = (m === "include" || m === "mixed");
		const showExc = (m === "exclude" || m === "mixed");
		incRows.forEach(r => { r.style.display = showInc ? "" : "none"; });
		excRows.forEach(r => { r.style.display = showExc ? "" : "none"; });
	};
	modeSel.addEventListener("change", () => { syncFieldVisibility(); schedulePreview(); });
	for (const el of [incCountriesIn, incRegexIn, incOutIn, excCountriesIn, excRegexIn, excOutIn]) {
		el.addEventListener("input", schedulePreview);
	}

	const previewBox = E("div", {
		"data-rx-filter-preview": "1",
		class: "rxcat-preview-box"
	}, "...");

	const buildFilterObj = () => {
		const incProtos = incProtoList.getValues();
		const excProtos = excProtoList.getValues();
		return {
			filter_mode: modeSel.value,
			detect_server_country: "flag_emoji",
			include_protocols: incProtos,
			include_proxy_parameters: incProtos.length > 0 ? "1" : "0",
			include_countries: splitCsvInput(incCountriesIn.value),
			include_regex: splitLinesInput(incRegexIn.value),
			include_outbounds: splitLinesInput(incOutIn.value),
			exclude_protocols: excProtos,
			exclude_proxy_parameters: excProtos.length > 0 ? "1" : "0",
			exclude_countries: splitCsvInput(excCountriesIn.value),
			exclude_regex: splitLinesInput(excRegexIn.value),
			exclude_outbounds: splitLinesInput(excOutIn.value)
		};
	};

	let lastPreview = null;
	let previewSeq = 0;

	const runPreview = async () => {
		const seq = ++previewSeq;
		previewBox.innerHTML = "...";
		const res = await execInspect(JSON.stringify({ sub_id: subId, filter: buildFilterObj() }));
		if (seq !== previewSeq) return;
		previewBox.innerHTML = "";
		if (!res || !res.success) {
			lastPreview = null;
			previewBox.appendChild(E("span", { style: "opacity:.75;" }, "Preview unavailable (update subscription first)"));
			return;
		}
		lastPreview = {
			count: res.matched_count || 0,
			matched: res.matched || [],
			keys: res.matched_keys || []
		};
		previewBox.appendChild(E("div", { style: "font-weight:700;margin-bottom:6px;", "data-rx-filter-preview-count": `${res.matched_count}` },
			tr("Matches: %d of %d").format(res.matched_count, res.total)
		));
		if (res.matched_count === 0) {
			previewBox.appendChild(softPill(tr("No matching nodes"), "#ef4444", { "data-rx-filter-empty": "1" }));
		} else {
			const MAX_TAGS = 40;
			const list = res.matched || [];
			const shown = list.slice(0, MAX_TAGS).map(name => E("span", { class: "rxcat-tag" }, name));
			if (list.length > MAX_TAGS) {
				shown.push(softPill(tr("+ %d more").format(list.length - MAX_TAGS), "#64748b"));
			}
			previewBox.appendChild(E("div", { style: "display:flex;flex-wrap:wrap;gap:4px;" }, shown));
		}
	};

	syncFieldVisibility();
	ui.showModal(tr("Filter settings"), [
		fieldRow(tr("Display name"), labelIn),
		fieldRow(tr("Filter mode"), modeSel),
		...incRows,
		...excRows,
		E("div", { style: "margin-top:6px;" }, [
			E("button", { type: "button", class: "btn cbi-button-action rxcat-btn-sm", "data-rx-filter-preview-btn": "1", click: runPreview }, tr("Preview"))
		]),
		previewBox,
		E("div", { class: "right", style: "margin-top:12px;display:flex;gap:8px;justify-content:flex-end;" }, [
			E("button", { type: "button", class: "btn cbi-button-neutral", click: ui.hideModal }, tr("Cancel")),
			E("button", {
				type: "button",
				class: "btn cbi-button-positive",
				"data-rx-modal-save": "filter",
				click: () => {
					const id = existingId || nextCatalogId("flt_");
					if (!existingId) uci.add(UCI_PACKAGE, "subscription_filter", id);
					const fo = buildFilterObj();
					uci.set(UCI_PACKAGE, id, "label", labelIn.value.trim() || id);
					uci.set(UCI_PACKAGE, id, "subscription", subId);
					uci.set(UCI_PACKAGE, id, "filter_mode", fo.filter_mode);
					uci.set(UCI_PACKAGE, id, "detect_server_country", "flag_emoji");
					setUciList(id, "include_protocols", fo.include_protocols);
					uci.set(UCI_PACKAGE, id, "include_proxy_parameters", fo.include_protocols.length > 0 ? "1" : "0");
					setUciList(id, "include_countries", fo.include_countries);
					setUciList(id, "include_regex", fo.include_regex);
					setUciList(id, "include_outbounds", fo.include_outbounds);
					setUciList(id, "exclude_protocols", fo.exclude_protocols);
					uci.set(UCI_PACKAGE, id, "exclude_proxy_parameters", fo.exclude_protocols.length > 0 ? "1" : "0");
					setUciList(id, "exclude_countries", fo.exclude_countries);
					setUciList(id, "exclude_regex", fo.exclude_regex);
					setUciList(id, "exclude_outbounds", fo.exclude_outbounds);
					ui.hideModal();
					notifyCatalogChanged();
					if (typeof onSaved === "function") onSaved(id, lastPreview);
				}
			}, tr("Save"))
		])
	]);
	runPreview();
}

const CATALOG_BLOCKED_INTERFACES = new Set([
	"loopback", "lo", "lan", "wan", "wan6", "br-lan", "eth0", "eth1", "phy0-ap0", "phy1-ap0", "pppoe-wan"
]);

function isCatalogTunnelDeviceAllowed(devName, devObj) {
	const name = `${devName || ""}`.trim();
	if (!name || name === "lo" || CATALOG_BLOCKED_INTERFACES.has(name)) return false;
	if (devObj && typeof devObj.getType === "function") {
		const t = `${devObj.getType() || ""}`.toLowerCase();
		if (t === "alias" || t === "wifi" || t === "wireless" || t.indexOf("wlan") >= 0) return false;
	}
	return true;
}

function formatCatalogInterfaceLabel(ifaceName, devName) {
	const iName = `${ifaceName || ""}`.trim();
	const dName = `${devName || ""}`.trim();
	if (iName && dName && iName !== dName) return `${iName} (${tr("device")}: ${dName})`;
	return dName || iName;
}

function loadCatalogInterfaceChoices() {
	return Promise.all([
		L.resolveDefault(network.getNetworks(), []),
		L.resolveDefault(network.getDevices(), [])
	]).then(([nets, devs]) => {
		const devByName = new Map();
		for (const d of (devs || [])) {
			const dn = d && typeof d.getName === "function" ? `${d.getName() || ""}`.trim() : "";
			if (dn) devByName.set(dn, d);
		}
		const choices = [];
		const seenDevices = new Set();
		for (const net of (nets || [])) {
			const ifaceName = net && typeof net.getName === "function" ? `${net.getName() || ""}`.trim() : "";
			if (!ifaceName || CATALOG_BLOCKED_INTERFACES.has(ifaceName)) continue;
			const l3 = (typeof net.getL3Device === "function" && net.getL3Device())
				|| (typeof net.getDevice === "function" && net.getDevice())
				|| null;
			let devName = l3 && typeof l3.getName === "function" ? `${l3.getName() || ""}`.trim() : "";
			if (!devName) {
				const optDev = uci.get("network", ifaceName, "device") || uci.get("network", ifaceName, "ifname");
				if (optDev && !Array.isArray(optDev)) devName = `${optDev}`.trim();
			}
			if (!devName) devName = ifaceName;
			const devObj = l3 || devByName.get(devName) || null;
			if (!isCatalogTunnelDeviceAllowed(devName, devObj) || seenDevices.has(devName)) continue;
			seenDevices.add(devName);
			choices.push({ device: devName, ifaceName, label: formatCatalogInterfaceLabel(ifaceName, devName) });
		}
		for (const d of (devs || [])) {
			const devName = d && typeof d.getName === "function" ? `${d.getName() || ""}`.trim() : "";
			if (!isCatalogTunnelDeviceAllowed(devName, d) || seenDevices.has(devName)) continue;
			seenDevices.add(devName);
			choices.push({ device: devName, ifaceName: "", label: devName });
		}
		choices.sort((a, b) => a.label.localeCompare(b.label));
		return choices;
	}).catch(() => []);
}

function showTunnelModal(existingId, ifaceChoices, onSaved) {
	injectCatalogStyles();
	const existing = existingId ? (uci.get(UCI_PACKAGE, existingId) || {}) : {};
	const currentDev = `${existing.name || ""}`.trim();
	const normalizeChoices = (raw) => (Array.isArray(raw) ? raw : []).map(item => {
		if (typeof item === "string") return { device: item, ifaceName: "", label: item };
		return item && item.device ? item : null;
	}).filter(Boolean);
	const populateIfaceSelect = (sel, choicesList, selectedVal) => {
		sel.innerHTML = "";
		sel.appendChild(E("option", { value: "", selected: !selectedVal ? "" : null }, tr("Select interface")));
		let matched = !selectedVal;
		for (const c of choicesList) {
			const isSel = c.device === selectedVal;
			if (isSel) matched = true;
			sel.appendChild(E("option", { value: c.device, selected: isSel ? "" : null, "data-rx-iface-device": c.device }, c.label));
		}
		if (!matched && selectedVal) {
			sel.appendChild(E("option", { value: selectedVal, selected: "" }, selectedVal));
		}
	};
	const labelIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: existing.label || "", "data-rx-field": "tunnel_label" });
	const ifaceSel = E("select", { class: "cbi-input-select", style: "width:100%;", "data-rx-field": "tunnel_name" });
	populateIfaceSelect(ifaceSel, normalizeChoices(ifaceChoices), currentDev);
	const dnsEnCb = E("input", { type: "checkbox", checked: `${existing.domain_resolver_enabled || "0"}` === "1" ? "" : null, "data-rx-field": "domain_resolver_enabled" });
	const curDnsType = `${existing.domain_resolver_dns_type || "udp"}`.trim().toLowerCase();
	const normDnsType = curDnsType === "dot" ? "tls" : (curDnsType === "doh" ? "https" : curDnsType);
	const dnsTypeSel = E("select", { class: "cbi-input-select", style: "width:100%;", "data-rx-field": "domain_resolver_dns_type" }, [
		E("option", { value: "udp", selected: normDnsType === "udp" ? "" : null }, "udp"),
		E("option", { value: "tcp", selected: normDnsType === "tcp" ? "" : null }, "tcp"),
		E("option", { value: "tls", selected: normDnsType === "tls" ? "" : null }, "tls"),
		E("option", { value: "https", selected: normDnsType === "https" ? "" : null }, "https")
	]);
	const dnsSrvIn = E("input", { type: "text", class: "cbi-input-text", style: "width:100%;", value: existing.domain_resolver_dns_server || "8.8.8.8", "data-rx-field": "domain_resolver_dns_server" });
	const errBox = E("div", { class: "rxcat-banner rxcat-banner-err", style: "display:none;" });

	ui.showModal(tr("Tunnel settings"), [
		errBox,
		fieldRow(tr("Display name"), labelIn),
		fieldRow(tr("Network interface"), ifaceSel),
		fieldRow(tr("Enable DNS resolver"), dnsEnCb),
		fieldRow(tr("DNS type"), dnsTypeSel),
		fieldRow(tr("DNS server"), dnsSrvIn),
		E("div", { class: "right", style: "margin-top:12px;display:flex;gap:8px;justify-content:flex-end;" }, [
			E("button", { type: "button", class: "btn cbi-button-neutral", click: ui.hideModal }, tr("Cancel")),
			E("button", {
				type: "button",
				class: "btn cbi-button-positive",
				"data-rx-modal-save": "tunnel",
				click: () => {
					const iface = ifaceSel.value.trim();
					if (!iface) {
						errBox.textContent = "Network interface is required";
						errBox.style.display = "block";
						return;
					}
					const id = existingId || nextCatalogId("tun_");
					if (!existingId) uci.add(UCI_PACKAGE, "catalog_tunnel", id);
					uci.set(UCI_PACKAGE, id, "label", labelIn.value.trim() || iface);
					uci.set(UCI_PACKAGE, id, "name", iface);
					uci.set(UCI_PACKAGE, id, "domain_resolver_enabled", dnsEnCb.checked ? "1" : "0");
					uci.set(UCI_PACKAGE, id, "domain_resolver_dns_type", dnsTypeSel.value || "udp");
					uci.set(UCI_PACKAGE, id, "domain_resolver_dns_server", dnsSrvIn.value.trim() || "8.8.8.8");
					ui.hideModal();
					notifyCatalogChanged();
					if (typeof onSaved === "function") onSaved(id);
				}
			}, tr("Save"))
		])
	]);
	loadCatalogInterfaceChoices().then(fresh => {
		if (ifaceSel.isConnected && fresh && fresh.length) {
			populateIfaceSelect(ifaceSel, fresh, ifaceSel.value || currentDev);
		}
	}).catch(() => {});
}

function summarizeFilterRules(flt) {
	const parts = [];
	const mode = flt.filter_mode || "disabled";
	parts.push(mode);
	const incP = asArray(flt.include_protocols);
	const excP = asArray(flt.exclude_protocols);
	const incC = asArray(flt.include_countries);
	const excC = asArray(flt.exclude_countries);
	const incR = asArray(flt.include_regex);
	const excR = asArray(flt.exclude_regex);
	if (incP.length) parts.push(`+${incP.join(",")}`);
	if (incC.length) parts.push(`+${incC.join(",")}`);
	if (incR.length) parts.push(`/${incR[0]}/`);
	if (excP.length) parts.push(`-${excP.join(",")}`);
	if (excC.length) parts.push(`-${excC.join(",")}`);
	if (excR.length) parts.push(`!/${excR[0]}/`);
	return parts.join(" · ");
}

function createCatalogContent(section) {
	const opt = section.option(form.DummyValue, "_catalog_panel");
	opt.rawhtml = true;
	opt.cfgvalue = () => "";
	opt.render = function () {
		injectCatalogStyles();
		const root = E("div", { class: "rx-catalog-root", "data-rx-catalog-root": "1" });
		let inspectData = {};
		let inspectLoaded = false;
		let inspectLoading = false;
		let catalogError = "";
		const updatingSubs = {};
		const subErrors = {};
		const localFilterPreviews = {};
		const probeJobs = {};
		const probeTimers = {};
		const probeBanners = {};
		let probeStarting = false;
		let deviceNames = [];
		let activeModal = null; // { subId, filterId, search, selectedKeys: Set, bodyEl, listScrollTop }

		const isAnyProbeRunning = () => probeStarting || Object.values(probeJobs).some(j => j && j.running);

		const stopProbePoll = (subId) => {
			if (probeTimers[subId]) {
				clearTimeout(probeTimers[subId]);
				delete probeTimers[subId];
			}
		};

		const repaintAll = () => {
			renderAll();
			if (activeModal && activeModal.bodyEl && activeModal.bodyEl.isConnected) {
				renderActiveModalBody();
			} else if (activeModal && activeModal.bodyEl && !activeModal.bodyEl.isConnected) {
				activeModal = null;
			}
		};

		const scheduleProbePoll = (subId, jobId) => {
			stopProbePoll(subId);
			probeTimers[subId] = setTimeout(async () => {
				delete probeTimers[subId];
				const st = await execProbeStatus(jobId);
				if (st && st.found) {
					probeJobs[subId] = st;
					repaintAll();
					if (st.running) {
						scheduleProbePoll(subId, jobId);
					}
				}
			}, 600);
		};

		const startProbe = async (subId, nodeKeys) => {
			if (isAnyProbeRunning()) return;
			probeStarting = true;
			const info = inspectData[subId] || {};
			const snapId = info.snapshot_id || "";
			probeBanners[subId] = "";
			repaintAll();
			const payload = { sub_id: subId, snapshot_id: snapId };
			if (Array.isArray(nodeKeys) && nodeKeys.length > 0) payload.node_keys = nodeKeys;
			const res = await execProbeStart(payload);
			probeStarting = false;
			if (!res || !res.success) {
				if (res && res.error === "probe_busy") {
					probeBanners[subId] = tr("Another node check is already running.");
				} else if (res && res.error === "snapshot_mismatch") {
					probeBanners[subId] = tr("Subscription was updated during the check; results belong to the previous snapshot and are not bound to the new node list.");
					await refreshInspect();
					return;
				} else {
					probeBanners[subId] = `Probe failed: ${(res && res.error) || "unknown"}`;
				}
				repaintAll();
				return;
			}
			const initResults = {};
			const targetList = (Array.isArray(nodeKeys) && nodeKeys.length > 0)
				? nodeKeys
				: (info.nodes || []).map(n => n.key);
			for (const k of targetList) {
				initResults[k] = { key: k, status: "pending", delay_ms: null, error_code: "", error: "" };
			}
			probeJobs[subId] = {
				job_id: res.job_id,
				sub_id: subId,
				snapshot_id: res.snapshot_id || snapId,
				core: res.core || "",
				running: true,
				cancelled: false,
				timed_out: false,
				status: "running",
				total: res.total || targetList.length,
				done: 0,
				ok_count: 0,
				error_count: 0,
				results: initResults
			};
			repaintAll();
			scheduleProbePoll(subId, res.job_id);
		};

		const cancelProbe = async (subId) => {
			const job = probeJobs[subId];
			const target = (job && job.job_id) || subId;
			const res = await execProbeCancel(target);
			stopProbePoll(subId);
			const st = await execProbeStatus(target);
			if (st && st.found) {
				probeJobs[subId] = st;
			} else if (job) {
				job.running = false;
				job.cancelled = true;
				job.status = "cancelled";
			}
			repaintAll();
			return res;
		};

		const renderProbeBadge = (subId, key, r) => {
			if (!r) return null;
			let text = "";
			let color = "#64748b";
			let pulse = false;
			if (r.status === "ok") {
				text = `${r.delay_ms != null ? r.delay_ms : 1} ms`;
				color = "#10b981";
			} else if (r.status === "timeout") {
				text = tr("Timeout");
				color = "#d97706";
			} else if (r.status === "error") {
				text = r.error || r.error_code || "Error";
				color = "#ef4444";
			} else if (r.status === "cancelled") {
				text = tr("Cancelled");
				color = "#64748b";
			} else if (r.status === "running") {
				text = tr("Checking...");
				color = "#3b82f6";
				pulse = true;
			} else if (r.status === "pending") {
				text = tr("Queued");
				color = "#64748b";
			}
			return E("span", {
				class: "rxcat-pill",
				"data-rx-node-probe-result": `${subId}:${key}`,
				"data-rx-probe-status": r.status || "",
				"data-rx-probe-delay": r.delay_ms != null ? `${r.delay_ms}` : "",
				title: r.error || "",
				style: `color:${color};background:${color}18;border-color:${color}44;max-width:210px;overflow:hidden;text-overflow:ellipsis;`
			}, [
				pulse ? E("span", { class: "rxcat-dot pulse" }) : "",
				text
			]);
		};

		const getNodesForScope = (subId, filterId) => {
			const info = inspectData[subId] || { nodes: [], filters: {} };
			const sub = uci.get(UCI_PACKAGE, subId) || {};
			const livePrefix = `${sub.label || ""}`.trim();
			const rawList = Array.isArray(info.nodes) ? info.nodes : [];
			const allNodes = rawList.map(n => {
				if (!n || !n.raw_name) return n;
				const disp = livePrefix
					? (n.raw_name.startsWith(`${livePrefix} `) ? n.raw_name : `${livePrefix} ${n.raw_name}`)
					: n.raw_name;
				return disp === n.display_name ? n : Object.assign({}, n, { display_name: disp });
			});
			if (!filterId || filterId === "all") return allNodes;
			const fprev = localFilterPreviews[`${subId}:${filterId}`] || (info.filters && info.filters[filterId]) || null;
			if (!fprev) return [];
			if (Array.isArray(fprev.keys)) {
				const allowed = new Set(fprev.keys);
				return allNodes.filter(n => allowed.has(n.key));
			}
			const names = new Set(fprev.matched || []);
			return allNodes.filter(n => names.has(n.display_name));
		};

		const renderActiveModalBody = () => {
			if (!activeModal || !activeModal.bodyEl) return;
			const { subId, filterId, selectedKeys } = activeModal;
			const bodyEl = activeModal.bodyEl;
			const prevScroll = bodyEl.querySelector(".rxcat-node-scroll");
			if (prevScroll) activeModal.listScrollTop = prevScroll.scrollTop;

			const info = inspectData[subId] || { nodes: [], filters: {} };
			const scopedNodes = getNodesForScope(subId, filterId);
			const q = (activeModal.search || "").trim().toLowerCase();
			const visibleNodes = q
				? scopedNodes.filter(n =>
					(`${n.display_name || ""} ${n.country || ""} ${n.protocol || ""}`).toLowerCase().includes(q)
				)
				: scopedNodes;

			const scopedKeySet = new Set(scopedNodes.map(n => n.key));
			for (const k of Array.from(selectedKeys)) {
				if (!scopedKeySet.has(k)) selectedKeys.delete(k);
			}

			const pjob = probeJobs[subId] || null;
			const curSnap = info.snapshot_id || "";
			const snapMismatch = !!(pjob && pjob.snapshot_id && curSnap && pjob.snapshot_id !== curSnap);
			const anyRunning = isAnyProbeRunning();
			const probeRunning = !!(pjob && pjob.running);

			const visibleKeys = visibleNodes.map(n => n.key);
			const allVisibleSelected = visibleKeys.length > 0 && visibleKeys.every(k => selectedKeys.has(k));
			const selectedVisibleKeys = visibleKeys.filter(k => selectedKeys.has(k));
			const selectedTotal = selectedKeys.size;

			const searchIn = E("input", {
				type: "text",
				class: "cbi-input-text rxcat-probe-search",
				value: activeModal.search || "",
				placeholder: tr("Search servers..."),
				"data-rx-probe-search": "1",
				input: (ev) => {
					activeModal.search = ev.target.value;
					const pos = ev.target.selectionStart;
					renderActiveModalBody();
					const nextIn = bodyEl.querySelector('[data-rx-probe-search="1"]');
					if (nextIn) {
						nextIn.focus();
						if (typeof pos === "number") nextIn.setSelectionRange(pos, pos);
					}
				}
			});

			const selAllCb = E("input", {
				type: "checkbox",
				checked: allVisibleSelected ? "" : null,
				"data-rx-probe-select-all": "1",
				change: (ev) => {
					if (ev.target.checked) {
						visibleKeys.forEach(k => selectedKeys.add(k));
					} else {
						visibleKeys.forEach(k => selectedKeys.delete(k));
					}
					renderActiveModalBody();
				}
			});

			const toolbarBtns = [
				E("button", {
					type: "button",
					class: "btn cbi-button-positive rxcat-btn-sm",
					"data-rx-probe-all": subId,
					disabled: (anyRunning || visibleKeys.length === 0) ? "" : null,
					click: () => startProbe(subId, visibleKeys)
				}, tr("Check all (%d)").format(visibleKeys.length)),
				E("button", {
					type: "button",
					class: "btn cbi-button-action rxcat-btn-sm",
					"data-rx-probe-selected": subId,
					disabled: (anyRunning || selectedTotal === 0) ? "" : null,
					click: () => startProbe(subId, selectedVisibleKeys.length ? selectedVisibleKeys : Array.from(selectedKeys))
				}, tr("Check selected (%d)").format(selectedTotal))
			];
			if (probeRunning) {
				toolbarBtns.push(E("button", {
					type: "button",
					class: "btn cbi-button-remove rxcat-btn-sm",
					"data-rx-probe-cancel": subId,
					click: () => cancelProbe(subId)
				}, tr("Cancel check")));
			}

			let progressEl = null;
			if (pjob) {
				let ptext = "";
				let barColor = "#10b981";
				if (pjob.running) {
					ptext = tr("Checking: %d / %d...").format(pjob.done || 0, pjob.total || 0);
					barColor = "#3b82f6";
				} else if (pjob.cancelled || pjob.status === "cancelled") {
					ptext = tr("Check cancelled (%d / %d)").format(pjob.done || 0, pjob.total || 0);
					barColor = "#64748b";
				} else if (pjob.timed_out || pjob.status === "timeout") {
					ptext = tr("Check timed out (%d / %d)").format(pjob.done || 0, pjob.total || 0);
					barColor = "#f59e0b";
				} else {
					ptext = tr("Checked: %d ok, %d failed").format(pjob.ok_count || 0, pjob.error_count || 0);
				}
				const pct = (pjob.total || 0) > 0 ? Math.min(100, Math.round(((pjob.done || 0) / pjob.total) * 100)) : 0;
				progressEl = E("div", {
					class: "rxcat-probe-progress",
					"data-rx-probe-progress": subId,
					"data-rx-probe-job-status": pjob.status || "",
					"data-rx-probe-done": `${pjob.done || 0}`,
					"data-rx-probe-total": `${pjob.total || 0}`
				}, [
					E("span", { style: "font-weight:600;" }, ptext),
					E("div", { class: "rxcat-progress-bar" }, [
						E("div", { style: `width:${pct}%;background:${barColor};` })
					])
				]);
			}

			const staleEl = snapMismatch
				? E("div", { class: "rxcat-banner rxcat-banner-warn", "data-rx-probe-stale": subId },
					`⚠ ${tr("Subscription was updated during the check; results belong to the previous snapshot and are not bound to the new node list.")}`)
				: null;

			const errEl = probeBanners[subId]
				? E("div", { class: "rxcat-banner rxcat-banner-err", "data-rx-probe-error": subId }, `⚠ ${probeBanners[subId]}`)
				: null;

			let listEl = null;
			if (scopedNodes.length === 0) {
				const isBusy = !!(updatingSubs[subId] && updatingSubs[subId].running) || (!inspectLoaded && inspectLoading);
				listEl = E("div", { class: "rxcat-empty", "data-rx-sub-nodes": subId },
					isBusy
						? tr("Loading...")
						: ((info.node_count || 0) === 0
							? tr("No cached nodes yet. Click Update to fetch.")
							: tr("No matching nodes")));
			} else if (visibleNodes.length === 0) {
				listEl = E("div", { class: "rxcat-empty", "data-rx-sub-nodes": subId }, tr("No servers match the search"));
			} else {
				listEl = E("div", { class: "rxcat-node-scroll", "data-rx-sub-nodes": subId },
					visibleNodes.map(n => {
						const resObj = (!snapMismatch && pjob && pjob.results) ? pjob.results[n.key] : null;
						const badge = renderProbeBadge(subId, n.key, resObj);
						const cb = E("input", {
							type: "checkbox",
							"data-rx-node-check": `${subId}:${n.key}`,
							checked: selectedKeys.has(n.key) ? "" : null,
							change: (ev) => {
								if (ev.target.checked) selectedKeys.add(n.key);
								else selectedKeys.delete(n.key);
								renderActiveModalBody();
							}
						});
						return E("div", {
							class: "rxcat-node-row",
							"data-rx-node-item": n.display_name,
							"data-rx-node-key": n.key,
							"data-rx-node-protocol": n.protocol || ""
						}, [
							E("label", { class: "rxcat-node-left" }, [
								cb,
								E("span", { class: "rxcat-node-name" }, `${n.display_name}${n.country ? ` [${n.country}]` : ""}`),
								n.protocol ? E("span", { class: "rxcat-tag" }, n.protocol) : null
							].filter(Boolean)),
							E("div", { class: "rxcat-node-right" }, [
								badge,
								E("button", {
									type: "button",
									class: "btn cbi-button-neutral rxcat-btn-xs",
									"data-rx-node-probe-one": `${subId}:${n.key}`,
									disabled: anyRunning ? "" : null,
									click: () => startProbe(subId, [n.key])
								}, tr("Test"))
							].filter(Boolean))
						]);
					})
				);
			}

			bodyEl.innerHTML = "";
			bodyEl.appendChild(E("div", { style: "display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;margin-bottom:8px;font-size:12px;" }, [
				E("span", { style: "opacity:.8;", "data-rx-modal-scope-count": `${scopedNodes.length}` },
					tr("Shown: %d of %d").format(visibleNodes.length, info.node_count || 0)),
				E("label", { style: "display:inline-flex;align-items:center;gap:6px;cursor:pointer;margin:0;font-size:12px;" }, [
					selAllCb,
					tr("Select all shown")
				])
			]));
			bodyEl.appendChild(E("div", { class: "rxcat-probe-toolbar" }, [
				searchIn,
				...toolbarBtns
			]));
			if (progressEl) bodyEl.appendChild(progressEl);
			if (staleEl) bodyEl.appendChild(staleEl);
			if (errEl) bodyEl.appendChild(errEl);
			bodyEl.appendChild(listEl);

			if (activeModal.listScrollTop) {
				const newScroll = bodyEl.querySelector(".rxcat-node-scroll");
				if (newScroll) newScroll.scrollTop = activeModal.listScrollTop;
			}
		};

		const openNodesModal = (subId, filterId) => {
			injectCatalogStyles();
			const sub = uci.get(UCI_PACKAGE, subId) || { ".name": subId };
			const subTitle = subscriptionDisplayTitle(sub);
			let scopeTitle = tr("All servers");
			if (filterId === "all") {
				scopeTitle = `${tr("Filter")}: ${tr("All")}`;
			} else if (filterId) {
				const flt = uci.get(UCI_PACKAGE, filterId);
				scopeTitle = `${tr("Filter")}: ${(flt && flt.label) || filterId}`;
			}
			const bodyEl = E("div", {
				"data-rx-probe-modal": subId,
				"data-rx-probe-modal-filter": filterId || "subscription"
			});
			activeModal = {
				subId,
				filterId: filterId || null,
				search: "",
				selectedKeys: new Set(),
				bodyEl,
				listScrollTop: 0
			};
			renderActiveModalBody();
			if (!inspectData[subId] && !(updatingSubs[subId] && updatingSubs[subId].running)) {
				refreshInspect(subId);
			}
			ui.showModal(`${subTitle} — ${scopeTitle}`, [
				bodyEl,
				E("div", { class: "right", style: "margin-top:12px;" }, [
					E("button", {
						type: "button",
						class: "btn cbi-button-neutral",
						"data-rx-probe-modal-close": "1",
						click: () => {
							activeModal = null;
							ui.hideModal();
						}
					}, tr("Close"))
				])
			]);
		};

		const renderAll = () => {
			root.innerHTML = "";
			const subs = uci.sections(UCI_PACKAGE, "catalog_subscription") || [];
			const filters = uci.sections(UCI_PACKAGE, "subscription_filter") || [];
			const tunnels = uci.sections(UCI_PACKAGE, "catalog_tunnel") || [];

			// --- Compact Subscriptions Block (Sections style) ---
			const subRowsWrap = E("div", { "data-rx-subs-list": "1" });
			if (subs.length === 0) {
				subRowsWrap.appendChild(E("div", { class: "rxcat-empty" }, tr("No subscriptions in catalog yet.")));
			}

			for (const sub of subs) {
				const subId = sub[".name"];
				const info = inspectData[subId] || { status: { status: "never", reason: "", detail: "" }, node_count: 0, nodes: [], filters: {} };
				const st = info.status || {};
				const hasExplicitName = `${sub.label || ""}`.trim() !== "";
				const displayTitle = subscriptionDisplayTitle(sub);
				const viaEnabled = `${sub.download_via_proxy_enabled || "0"}` === "1" && `${sub.download_via_proxy_section || ""}`.trim() !== "";
				const targetSec = viaEnabled ? uci.get(UCI_PACKAGE, sub.download_via_proxy_section) : null;
				const routeText = viaEnabled
					? tr("Via %s").format(targetSec ? sectionDisplayName(targetSec) : sub.download_via_proxy_section)
					: tr("Direct");
				const usages = findSubscriptionUsage(subId);
				const usageText = usages.length > 0
					? `${tr("Used in sections")}: ${usages.map(u => `${u.sectionLabel} (${u.filterLabel})`).join(", ")}`
					: tr("Not bound to any section");

				const updState = updatingSubs[subId] || null;
				const isUpdating = !!(updState && updState.running);
				const isInitialLoading = !inspectLoaded && inspectLoading && !inspectData[subId];
				const stColor = isUpdating || isInitialLoading
					? "#3b82f6"
					: ((st.status === "ok" || st.status === "unchanged" || st.status === "cached")
						? "#10b981"
						: ((st.status === "error" || st.status === "blocked") ? "#ef4444" : "#64748b"));
				const statusLabel = isUpdating
					? (updState.message || tr("Updating..."))
					: (isInitialLoading
						? tr("Loading...")
						: `${st.status || "never"}${st.reason ? `: ${st.reason}` : ""}`);
				const pjob = probeJobs[subId] || null;
				const probeRunning = !!(pjob && pjob.running);
				const cardErrText = subErrors[subId]
					|| ((st.status === "error" || st.status === "blocked") ? (st.detail || st.reason || "") : "");

				const updBtn = E("button", {
					type: "button",
					class: "btn cbi-button-action rxcat-btn-sm",
					"data-rx-sub-update": subId,
					disabled: isUpdating ? "" : null,
					click: () => triggerSubscriptionUpdate(subId)
				}, isUpdating ? (updState.message || tr("Updating...")) : tr("Update now"));

				// Only filters belonging to THIS subscription
				const subFilters = filters.filter(f => `${f.subscription || ""}`.trim() === subId);
				const filterRows = [
					// Built-in "All" filter: ONLY "Test" action
					E("div", {
						class: "rxcat-filter-row",
						"data-rx-filter-row": `${subId}:all`
					}, [
						E("div", { class: "rxcat-filter-left" }, [
							E("span", { class: "rxcat-filter-name" }, tr("All")),
							E("span", { class: "rxcat-tag" }, tr("Built-in")),
							softPill(`${info.node_count || 0} / ${info.node_count || 0}`, "#0284c7", { "data-rx-filter-count": `${info.node_count || 0}` })
						]),
						E("div", { class: "rxcat-row-actions" }, [
							E("button", {
								type: "button",
								class: "btn cbi-button-action rxcat-btn-xs",
								"data-rx-filter-test": `${subId}:all`,
								click: () => openNodesModal(subId, "all")
							}, tr("Test"))
						])
					])
				];

				for (const flt of subFilters) {
					const fid = flt[".name"];
					const fprev = localFilterPreviews[`${subId}:${fid}`] || (info.filters && info.filters[fid]) || { count: 0, matched: [], keys: [] };
					filterRows.push(E("div", {
						class: "rxcat-filter-row",
						"data-rx-filter-row": `${subId}:${fid}`
					}, [
						E("div", { class: "rxcat-filter-left" }, [
							E("span", { class: "rxcat-filter-name" }, flt.label || fid),
							E("span", { class: "rxcat-filter-summary" }, summarizeFilterRules(flt)),
							softPill(
								`${fprev.count} / ${info.node_count || 0}`,
								fprev.count === 0 ? "#ef4444" : "#10b981",
								{ "data-rx-filter-count": `${fprev.count}` }
							),
							fprev.count === 0
								? softPill(tr("No matching nodes"), "#ef4444", { "data-rx-filter-empty-badge": fid })
								: null
						].filter(Boolean)),
						E("div", { class: "rxcat-row-actions" }, [
							E("button", {
								type: "button",
								class: "btn cbi-button-action rxcat-btn-xs",
								"data-rx-filter-test": `${subId}:${fid}`,
								click: () => openNodesModal(subId, fid)
							}, tr("Test")),
							E("button", {
								type: "button",
								class: "btn cbi-button-neutral rxcat-btn-xs",
								"data-rx-filter-edit": fid,
								click: () => showFilterModal(subId, fid, info, (savedId, prev) => {
									if (prev) localFilterPreviews[`${subId}:${savedId}`] = prev;
									refreshInspect();
								})
							}, tr("Edit")),
							E("button", {
								type: "button",
								class: "btn cbi-button-remove rxcat-btn-xs",
								"data-rx-filter-delete": fid,
								click: () => {
									const fu = findFilterUsage(fid);
									if (fu.length > 0) {
										showBlockedDeleteModal(`${flt.label || fid} (${fid})`, fu);
										return;
									}
									delete localFilterPreviews[`${subId}:${fid}`];
									if (inspectData[subId] && inspectData[subId].filters) {
										delete inspectData[subId].filters[fid];
									}
									if (activeModal && activeModal.subId === subId && activeModal.filterId === fid) {
										activeModal = null;
										ui.hideModal();
									}
									uci.remove(UCI_PACKAGE, fid);
									notifyCatalogChanged();
									if (typeof window === "undefined") renderAll();
								}
							}, tr("Delete"))
						])
					]));
				}

				subRowsWrap.appendChild(E("div", {
					class: "rxcat-group",
					"data-rx-sub-card": subId
				}, [
					E("div", { class: "rxcat-row" }, [
						E("div", { class: "rxcat-row-main" }, [
							E("div", { class: "rxcat-row-top" }, [
								E("span", { class: "rxcat-row-name", "data-rx-sub-name": subId }, displayTitle),
								!hasExplicitName ? E("span", { class: "rxcat-tag" }, tr("Unnamed")) : null,
								softPill(
									statusLabel,
									stColor,
									{ "data-rx-sub-status": subId, "data-rx-sub-updating": isUpdating ? "1" : "0", title: st.detail || cardErrText || "" },
									true,
									probeRunning || isUpdating || isInitialLoading
								),
								softPill(routeText, viaEnabled ? "#7c3aed" : "#0284c7", { "data-rx-sub-route": subId }),
								softPill(tr("Nodes: %d").format(info.node_count || 0), "#3b82f6", { "data-rx-sub-count": `${info.node_count || 0}` }),
								(info.skipped_count || 0) > 0
									? softPill(tr("Skipped: %d").format(info.skipped_count), "#d97706")
									: null
							].filter(Boolean)),
							E("div", { class: "rxcat-row-sub" }, [
								E("span", { class: "rxcat-url", title: sub.url || "" }, sub.url || ""),
								E("span", { "data-rx-sub-usage": subId }, `· ${usageText}`)
							])
						]),
						E("div", { class: "rxcat-row-actions" }, [
							E("button", {
								type: "button",
								class: "btn cbi-button-positive rxcat-btn-sm",
								"data-rx-sub-open-nodes": subId,
								click: () => openNodesModal(subId, null)
							}, `${tr("Servers")} (${info.node_count || 0})`),
							updBtn,
							E("button", {
								type: "button",
								class: "btn cbi-button-neutral rxcat-btn-sm",
								"data-rx-sub-add-filter": subId,
								click: () => showFilterModal(subId, null, info, (savedId, prev) => {
									if (prev) localFilterPreviews[`${subId}:${savedId}`] = prev;
									refreshInspect();
								})
							}, `+ ${tr("Add filter")}`),
							E("button", {
								type: "button",
								class: "btn cbi-button-neutral rxcat-btn-sm",
								"data-rx-sub-edit": subId,
								click: () => showSubscriptionModal(subId, () => refreshInspect())
							}, tr("Edit")),
							E("button", {
								type: "button",
								class: "btn cbi-button-remove rxcat-btn-sm",
								"data-rx-sub-delete": subId,
								click: () => {
									const u = findSubscriptionDeleteUsages(subId);
									if (u.length > 0) {
										showBlockedDeleteModal(`${displayTitle} (${subId})`, u);
										return;
									}
									const ownedFilters = findOwnedSubscriptionFilters(subId);
									for (const flt of ownedFilters) {
										const fid = flt[".name"];
										if (fid) {
											uci.remove(UCI_PACKAGE, fid);
											delete localFilterPreviews[`${subId}:${fid}`];
										}
									}
									for (const key of Object.keys(localFilterPreviews)) {
										if (key.startsWith(`${subId}:`)) delete localFilterPreviews[key];
									}
									stopProbePoll(subId);
									delete inspectData[subId];
									delete subErrors[subId];
									delete probeJobs[subId];
									delete probeBanners[subId];
									delete updatingSubs[subId];
									if (activeModal && activeModal.subId === subId) {
										activeModal = null;
										ui.hideModal();
									}
									uci.remove(UCI_PACKAGE, subId);
									notifyCatalogChanged();
									if (typeof window === "undefined") renderAll();
								}
							}, tr("Delete"))
						])
					]),
					cardErrText ? E("div", { class: "rxcat-inline-err", "data-rx-sub-error": subId }, `⚠ ${cardErrText}`) : null,
					E("div", { class: "rxcat-filters-wrap", "data-rx-sub-filters": subId }, filterRows)
				].filter(Boolean)));
			}

			const subsBlock = E("div", { class: "rxcat-block" }, [
				E("div", { class: "rxcat-block-head" }, [
					E("div", { class: "rxcat-block-title" }, [
						E("span", {}, tr("Subscriptions")),
						softPill(String(subs.length), "#3b82f6", { "data-rx-subs-count": String(subs.length) })
					]),
					E("div", { class: "rxcat-block-actions" }, [
						E("button", {
							type: "button",
							class: "btn cbi-button-add rxcat-btn-sm",
							"data-rx-catalog": "add-sub",
							click: () => showSubscriptionModal(null, () => renderAll())
						}, `+ ${tr("Add subscription")}`),
						E("button", {
							type: "button",
							class: "btn cbi-button-neutral rxcat-btn-sm",
							"data-rx-catalog": "refresh",
							disabled: inspectLoading ? "" : null,
							click: () => refreshInspect()
						}, inspectLoading ? tr("Updating...") : `↻ ${tr("Refresh")}`)
					])
				]),
				catalogError ? E("div", { class: "rxcat-block-err", "data-rx-catalog-error": "1" }, `⚠ ${catalogError}`) : null,
				subRowsWrap
			].filter(Boolean));

			// --- Compact Tunnels Block (Sections style) ---
			const tunRowsWrap = E("div", { "data-rx-tuns-list": "1" });
			if (tunnels.length === 0) {
				tunRowsWrap.appendChild(E("div", { class: "rxcat-empty" }, tr("No tunnels in catalog yet.")));
			}

			for (const tun of tunnels) {
				const tunId = tun[".name"];
				const usages = findTunnelUsage(tunId);
				const usageText = usages.length > 0
					? `${tr("Used in sections")}: ${usages.map(u => u.sectionLabel).join(", ")}`
					: tr("Not bound to any section");
				const dnsEnabled = `${tun.domain_resolver_enabled || "0"}` === "1";
				const dnsText = dnsEnabled
					? `DNS: ${tun.domain_resolver_dns_type || "udp"}://${tun.domain_resolver_dns_server || "8.8.8.8"}`
					: "DNS: off";

				tunRowsWrap.appendChild(E("div", {
					class: "rxcat-group",
					"data-rx-tun-card": tunId
				}, [
					E("div", { class: "rxcat-row" }, [
						E("div", { class: "rxcat-row-main" }, [
							E("div", { class: "rxcat-row-top" }, [
								E("span", { class: "rxcat-row-name" }, tun.label || tun.name || tunId),
								softPill(tun.name || "", "#0284c7", { "data-rx-tun-iface": tunId }),
								softPill(dnsText, dnsEnabled ? "#10b981" : "#64748b")
							]),
							E("div", { class: "rxcat-row-sub", "data-rx-tun-usage": tunId }, usageText)
						]),
						E("div", { class: "rxcat-row-actions" }, [
							E("button", {
								type: "button",
								class: "btn cbi-button-neutral rxcat-btn-sm",
								"data-rx-tun-edit": tunId,
								click: () => showTunnelModal(tunId, deviceNames, () => renderAll())
							}, tr("Edit")),
							E("button", {
								type: "button",
								class: "btn cbi-button-remove rxcat-btn-sm",
								"data-rx-tun-delete": tunId,
								click: () => {
									const u = findTunnelUsage(tunId);
									if (u.length > 0) {
										showBlockedDeleteModal(`${tun.label || tun.name || tunId} (${tunId})`, u);
										return;
									}
									uci.remove(UCI_PACKAGE, tunId);
									notifyCatalogChanged();
									if (typeof window === "undefined") renderAll();
								}
							}, tr("Delete"))
						])
					])
				]));
			}

			const tunsBlock = E("div", { class: "rxcat-block" }, [
				E("div", { class: "rxcat-block-head" }, [
					E("div", { class: "rxcat-block-title" }, [
						E("span", {}, tr("Tunnels")),
						softPill(String(tunnels.length), "#0ea5e9", { "data-rx-tuns-count": String(tunnels.length) })
					]),
					E("div", { class: "rxcat-block-actions" }, [
						E("button", {
							type: "button",
							class: "btn cbi-button-add rxcat-btn-sm",
							"data-rx-catalog": "add-tunnel",
							click: () => showTunnelModal(null, deviceNames, () => renderAll())
						}, `+ ${tr("Add tunnel")}`)
					])
				]),
				tunRowsWrap
			]);

			root.appendChild(subsBlock);
			root.appendChild(tunsBlock);
		};

		const refreshInspect = async (targetSubId) => {
			if (targetSubId) {
				const res = await execInspect(targetSubId);
				if (res && res.success === true && res.subscriptions) {
					if (res.subscriptions[targetSubId]) {
						inspectData[targetSubId] = res.subscriptions[targetSubId];
					} else {
						delete inspectData[targetSubId];
					}
					const stObj = inspectData[targetSubId] && inspectData[targetSubId].status;
					if (!stObj || (stObj.status !== "error" && stObj.status !== "blocked")) {
						delete subErrors[targetSubId];
					}
				} else {
					subErrors[targetSubId] = `${tr("Failed to load subscription status")}${res && res.error ? `: ${res.error}` : ""}`;
				}
				repaintAll();
				return res;
			}

			inspectLoading = true;
			repaintAll();
			const res = await execInspect("");
			inspectLoading = false;
			if (res && res.success === true && res.subscriptions) {
				inspectData = res.subscriptions;
				inspectLoaded = true;
				catalogError = "";
			} else {
				catalogError = `${tr("Failed to inspect subscriptions")}${res && res.error ? `: ${res.error}` : ""}`;
			}
			const st = await execProbeStatus("");
			if (st && st.found && st.sub_id) {
				const cur = probeJobs[st.sub_id];
				if (!cur || st.job_id === cur.job_id || st.running) {
					probeJobs[st.sub_id] = st;
					if (st.running) scheduleProbePoll(st.sub_id, st.job_id);
				}
			}
			repaintAll();
			return res;
		};

		const triggerSubscriptionUpdate = async (subId) => {
			if (updatingSubs[subId] && updatingSubs[subId].running) return;
			delete subErrors[subId];
			updatingSubs[subId] = { running: true, waiting: false, message: tr("Updating...") };
			repaintAll();

			try {
				const stMap = uci.state || {};
				let hasLocal = false;
				for (const bucket of [stMap.creates, stMap.changes, stMap.deletes, stMap.reorder]) {
					if (bucket && bucket[UCI_PACKAGE] && Object.keys(bucket[UCI_PACKAGE]).length > 0) {
						hasLocal = true;
						break;
					}
				}
				if (hasLocal) {
					updatingSubs[subId].message = tr("Saving changes...");
					repaintAll();
					await uci.save();
				}
				const staged = await uci.changes().catch(() => ({}));
				const hasStaged = !!(staged && staged[UCI_PACKAGE] && staged[UCI_PACKAGE].length > 0);
				if (hasStaged) {
					updatingSubs[subId].message = tr("Saving changes...");
					repaintAll();
					try {
						await uci.apply(10);
					} catch (applyErr) {
						if (applyErr !== 5 && `${applyErr}` !== "5") {
							const errDetail = (applyErr && applyErr.message) ? applyErr.message : `${applyErr || ""}`;
							subErrors[subId] = `${tr("Failed to save subscription changes")}${errDetail ? `: ${errDetail}` : ""}`;
							delete updatingSubs[subId];
							repaintAll();
							return;
						}
					}
				}

				updatingSubs[subId].message = tr("Updating...");
				repaintAll();
				const startRes = await execSubUpdateAsync(subId);
				if (!startRes || startRes.success !== true || !startRes.job_id) {
					const reason = (startRes && (startRes.message || startRes.error)) || "";
					subErrors[subId] = `${tr("Failed to start subscription update")}${reason ? `: ${reason}` : ""}`;
					delete updatingSubs[subId];
					repaintAll();
					return;
				}

				const jobId = startRes.job_id;
				if (startRes.waiting) {
					updatingSubs[subId].waiting = true;
					updatingSubs[subId].message = tr("Waiting for reload...");
					repaintAll();
				}

				let finalJob = null;
				let timedOut = true;
				for (let attempt = 0; attempt < 150; attempt++) {
					await new Promise(r => setTimeout(r, 1200));
					const st = await execSubUpdateStatus(jobId);
					if (st && st.running === true) {
						updatingSubs[subId] = {
							running: true,
							waiting: !!st.waiting,
							message: st.waiting ? tr("Waiting for reload...") : tr("Updating...")
						};
						repaintAll();
						continue;
					}
					finalJob = st;
					timedOut = false;
					break;
				}

				const insp = await refreshInspect(subId);
				const cur = inspectData[subId] || null;
				const curSt = (cur && cur.status) || {};
				if (timedOut) {
					subErrors[subId] = tr("Subscription update timed out");
				} else if (!insp || insp.success !== true) {
					subErrors[subId] = `${tr("Failed to load subscription status")}${insp && insp.error ? `: ${insp.error}` : ""}`;
				} else if (curSt.status === "error" || curSt.status === "blocked") {
					subErrors[subId] = curSt.detail || curSt.reason || (finalJob && finalJob.message) || tr("Subscription update failed");
				} else if (finalJob && finalJob.success === false) {
					subErrors[subId] = finalJob.message || finalJob.error || tr("Subscription update failed");
				} else {
					delete subErrors[subId];
				}
			} catch (e) {
				subErrors[subId] = `${tr("Subscription update failed")}${e && e.message ? `: ${e.message}` : ""}`;
			} finally {
				delete updatingSubs[subId];
				repaintAll();
			}
		};

		loadCatalogInterfaceChoices().then(choices => {
			deviceNames = choices || [];
		}).catch(() => {});

		if (typeof window !== "undefined") {
			if (typeof window.__rxCatalogChangedHandler === "function") {
				window.removeEventListener("routex:catalog-changed", window.__rxCatalogChangedHandler);
			}
			window.__rxCatalogChangedHandler = () => {
				if (!root.isConnected) {
					window.removeEventListener("routex:catalog-changed", window.__rxCatalogChangedHandler);
					return;
				}
				repaintAll();
			};
			window.addEventListener("routex:catalog-changed", window.__rxCatalogChangedHandler);
		}

		renderAll();
		setTimeout(() => refreshInspect(), 300);
		return root;
	};
}

return baseclass.extend({
	createCatalogContent,
	showSubscriptionModal,
	showTunnelModal,
	showFilterModal,
	findSubscriptionUsage,
	findFilterUsage,
	findTunnelUsage
});
