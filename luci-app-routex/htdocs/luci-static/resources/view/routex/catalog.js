"use strict";
"require baseclass";
"require form";
"require fs";
"require uci";
"require ui";
"require network";
"require view.routex.main as main";

const UCI_PACKAGE = main.ROUTEX_UCI_PACKAGE || "routex";

function tr(s) {
	const r = _(s);
	if (r !== s) return r;
	const lang = (typeof L !== "undefined" && L.env && L.env.lang) || (typeof document !== "undefined" && document.documentElement && document.documentElement.lang) || "";
	if (!String(lang).toLowerCase().startsWith("ru")) return r;
	const RU = {
		"Subscriptions & Tunnels": "Подписки и туннели",
		"Centralized catalog of proxy subscriptions, reusable filters, and tunnel interfaces": "Единый каталог прокси-подписок, фильтров и сетевых туннелей",
		"Subscriptions": "Подписки",
		"Tunnels": "Туннели",
		"Cached Nodes": "Узлы в кэше",
		"Add subscription": "Добавить подписку",
		"Add tunnel": "Добавить туннель",
		"Add filter": "Добавить фильтр",
		"Direct": "Напрямую",
		"Via %s": "Через %s",
		"Nodes: %d": "Узлов: %d",
		"Used in sections": "Используется в секциях",
		"Not bound to any section": "Не привязана к секциям",
		"Update now": "Обновить",
		"Updating...": "Обновление...",
		"Edit": "Редактировать",
		"Delete": "Удалить",
		"Filters": "Фильтры",
		"All": "Все",
		"Built-in": "Встроенный",
		"No matching nodes": "Нет совпадений",
		"Cached nodes": "Узлы из кэша",
		"No cached nodes yet. Click Update to fetch.": "Кэш пуст. Нажмите «Обновить» для загрузки.",
		"Cannot delete: item is in use": "Удаление невозможно: запись используется",
		"Change the binding in the following sections before deleting:": "Измените привязку в следующих секциях перед удалением:",
		"Subscription settings": "Настройки подписки",
		"Tunnel settings": "Настройки туннеля",
		"Filter settings": "Настройки фильтра",
		"Display name": "Отображаемое имя",
		"Subscription URL": "URL подписки",
		"Download via section": "Загружать через секцию",
		"Target section": "Целевая секция",
		"Auto User-Agent": "Авто User-Agent",
		"User-Agent": "User-Agent",
		"Auto HWID": "Авто HWID",
		"HWID": "HWID",
		"Auto-update enabled": "Автообновление",
		"Update interval": "Интервал обновления",
		"Prefix node names": "Префикс имён узлов",
		"Node prefix": "Префикс узлов",
		"Network interface": "Сетевой интерфейс",
		"Enable DNS resolver": "Включить DNS-резолвер",
		"DNS type": "Тип DNS",
		"DNS server": "DNS-сервер",
		"Filter mode": "Режим фильтра",
		"Include countries (comma-separated)": "Включить страны (через запятую)",
		"Include regex (one per line)": "Включить regex (по одному в строке)",
		"Include node names (one per line)": "Включить узлы по имени (по одному в строке)",
		"Exclude countries (comma-separated)": "Исключить страны (через запятую)",
		"Exclude regex (one per line)": "Исключить regex (по одному в строке)",
		"Exclude node names (one per line)": "Исключить узлы по имени (по одному в строке)",
		"Preview": "Предпросмотр",
		"Matches: %d of %d": "Совпадений: %d из %d",
		"Save": "Сохранить",
		"Cancel": "Отмена",
		"Close": "Закрыть",
		"Refresh": "Обновить список",
		"No subscriptions in catalog yet.": "В каталоге пока нет подписок.",
		"No tunnels in catalog yet.": "В каталоге пока нет туннелей.",
		"Check all": "Проверить все",
		"Check selected (%d)": "Проверить выбранные (%d)",
		"Check": "Проверить",
		"Cancel check": "Отменить проверку",
		"Checking: %d / %d...": "Проверка: %d / %d...",
		"Checked: %d ok, %d failed": "Проверено: %d доступно, %d с ошибкой",
		"Check cancelled (%d / %d)": "Проверка отменена (%d / %d)",
		"Check timed out (%d / %d)": "Тайм-аут проверки (%d / %d)",
		"Timeout": "Тайм-аут",
		"Cancelled": "Отменено",
		"Queued": "В очереди",
		"Checking...": "Проверка...",
		"Catalog Active": "Каталог активен",
		"Ready": "Готово",
		"Probing...": "Проверка узлов...",
		"Bound: %d": "Привязано: %d",
		"Unbound: %d": "Без привязки: %d",
		"Another node check is already running.": "Другая проверка узлов уже выполняется.",
		"Subscription was updated during the check; results belong to the previous snapshot and are not bound to the new node list.": "Подписка обновилась во время проверки — результаты относятся к предыдущему снимку и не привязаны к новым узлам."
	};
	return RU[s] || r;
}

function injectCatalogStyles() {
	if (typeof document === "undefined" || document.getElementById("routex-catalog-styles"))
		return;
	const catCss = [
		/* Base .rxab tokens & shared visual primitives (never occupies #routex-adblock-styles) */
		".rx-catalog-root{--ab-surface:var(--background-color-high,rgba(127,137,156,.06));--ab-surface-2:var(--background-color-medium,rgba(127,137,156,.10));--ab-border:rgba(148,163,184,.24);--ab-border-strong:rgba(148,163,184,.38);--ab-muted:rgba(127,137,156,.88);--ab-accent:#3b82f6;--ab-green:#10b981;--ab-amber:#f59e0b;--ab-red:#ef4444;--ab-violet:#8b5cf6;display:flex;flex-direction:column;gap:14px;padding:6px 0 14px;font-family:inherit;}",
		".rx-catalog-root *{box-sizing:border-box;}",
		"@keyframes rxab-pulse{0%,100%{opacity:1;transform:scale(1);}50%{opacity:.45;transform:scale(.82);}}",
		".rx-catalog-root .rxab-card{background:var(--ab-surface);border:1px solid var(--ab-border);border-radius:12px;padding:16px;transition:border-color .16s ease,box-shadow .16s ease;}",
		".rx-catalog-root .rxab-card-title{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;font-size:14px;font-weight:700;margin-bottom:12px;letter-spacing:-.01em;}",
		".rx-catalog-root .rxab-card-title-left{display:flex;align-items:center;gap:8px;}",
		".rx-catalog-root .rxab-card-title svg{width:16px;height:16px;opacity:.8;}",
		".rx-catalog-root .rxab-hero{position:relative;overflow:hidden;border-radius:14px;padding:18px 20px;border:1px solid var(--ab-border);display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:16px;background:linear-gradient(135deg,rgba(148,163,184,.10),rgba(148,163,184,.03));}",
		".rx-catalog-root .rxab-hero.st-active{border-color:rgba(16,185,129,.38);background:linear-gradient(135deg,rgba(16,185,129,.12),rgba(14,165,233,.05));}",
		".rx-catalog-root .rxab-hero.st-running{border-color:rgba(59,130,246,.42);background:linear-gradient(135deg,rgba(59,130,246,.14),rgba(139,92,246,.05));}",
		".rx-catalog-root .rxab-hero-left{display:flex;align-items:center;gap:14px;min-width:0;flex:1 1 260px;}",
		".rx-catalog-root .rxab-emblem{width:46px;height:46px;border-radius:13px;display:flex;align-items:center;justify-content:center;flex-shrink:0;color:#fff;box-shadow:0 6px 16px rgba(0,0,0,.16);}",
		".rx-catalog-root .rxab-emblem svg{width:24px;height:24px;}",
		".rx-catalog-root .rxab-hero-title{font-size:17px;font-weight:700;line-height:1.25;display:flex;align-items:center;gap:8px;flex-wrap:wrap;}",
		".rx-catalog-root .rxab-hero-sub{font-size:12px;opacity:.75;margin-top:3px;}",
		".rx-catalog-root .rxab-hero-pills{display:flex;flex-wrap:wrap;gap:6px;margin-top:8px;}",
		".rx-catalog-root .rxab-actions,#modal_overlay .rxab-actions{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}",
		".rx-catalog-root .rxab-pill,#modal_overlay .rxab-pill{display:inline-flex;align-items:center;gap:5px;padding:3px 10px;border-radius:999px;font-size:11px;font-weight:600;line-height:1.35;white-space:nowrap;letter-spacing:.01em;}",
		".rx-catalog-root .rxab-pill-solid,#modal_overlay .rxab-pill-solid{color:#fff;}",
		".rx-catalog-root .rxab-pill-soft,#modal_overlay .rxab-pill-soft{border:1px solid currentColor;}",
		".rx-catalog-root .rxab-dot,#modal_overlay .rxab-dot{width:7px;height:7px;border-radius:50%;background:currentColor;display:inline-block;}",
		".rx-catalog-root .rxab-dot.pulse{animation:rxab-pulse 1.5s infinite ease-in-out;}",
		".rx-catalog-root .rxab-btn,#modal_overlay .rxab-btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;padding:7px 14px;border-radius:9px;font-size:12.5px;font-weight:600;line-height:1.25;border:1px solid rgba(148,163,184,.38);background:var(--background-color-high,rgba(127,137,156,.06));color:inherit;cursor:pointer;transition:all .15s ease;white-space:nowrap;}",
		".rx-catalog-root .rxab-btn:hover:not(:disabled),#modal_overlay .rxab-btn:hover:not(:disabled){transform:translateY(-1px);box-shadow:0 3px 10px rgba(0,0,0,.10);border-color:rgba(148,163,184,.55);}",
		".rx-catalog-root .rxab-btn:disabled,#modal_overlay .rxab-btn:disabled{opacity:.48;cursor:not-allowed;transform:none;box-shadow:none;}",
		".rx-catalog-root .rxab-btn-primary,#modal_overlay .rxab-btn-primary{background:linear-gradient(135deg,#10b981,#059669);border-color:transparent;color:#fff;box-shadow:0 3px 10px rgba(16,185,129,.26);}",
		".rx-catalog-root .rxab-btn-blue,#modal_overlay .rxab-btn-blue{background:linear-gradient(135deg,#3b82f6,#2563eb);border-color:transparent;color:#fff;box-shadow:0 3px 10px rgba(59,130,246,.24);}",
		".rx-catalog-root .rxab-btn-danger,#modal_overlay .rxab-btn-danger{background:rgba(239,68,68,.12);border-color:rgba(239,68,68,.40);color:#ef4444;}",
		".rx-catalog-root .rxab-btn-danger:hover:not(:disabled),#modal_overlay .rxab-btn-danger:hover:not(:disabled){background:#ef4444;color:#fff;border-color:#ef4444;}",
		".rx-catalog-root .rxab-btn-sm,#modal_overlay .rxab-btn-sm{padding:4px 10px;font-size:11.5px;border-radius:7px;}",
		".rx-catalog-root .rxab-btn-xs,#modal_overlay .rxab-btn-xs{padding:3px 8px;font-size:11px;border-radius:6px;}",
		".rx-catalog-root .rxab-kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(155px,1fr));gap:10px;}",
		".rx-catalog-root .rxab-kpi{position:relative;overflow:hidden;background:var(--ab-surface);border:1px solid var(--ab-border);border-radius:12px;padding:13px 14px 12px;display:flex;flex-direction:column;gap:4px;}",
		".rx-catalog-root .rxab-kpi::before{content:\"\";position:absolute;top:0;left:0;right:0;height:3px;background:var(--kpi-accent,rgba(148,163,184,.35));opacity:.85;}",
		".rx-catalog-root .rxab-kpi-lbl{font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:.04em;opacity:.68;}",
		".rx-catalog-root .rxab-kpi-val{font-size:20px;font-weight:800;letter-spacing:-.02em;font-variant-numeric:tabular-nums;line-height:1.2;}",
		".rx-catalog-root .rxab-kpi-sub{font-size:11px;opacity:.68;}",
		".rx-catalog-root .rxab-banner,#modal_overlay .rxab-banner{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;padding:10px 14px;border-radius:11px;font-size:12.5px;font-weight:500;border:1px solid transparent;}",
		".rx-catalog-root .rxab-banner-warn,#modal_overlay .rxab-banner-warn{background:rgba(245,158,11,.13);border-color:rgba(245,158,11,.42);}",
		".rx-catalog-root .rxab-banner-err,#modal_overlay .rxab-banner-err{background:rgba(239,68,68,.13);border-color:rgba(239,68,68,.42);}",
		".rx-catalog-root .rxab-tag,#modal_overlay .rxab-tag{font-size:11px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;padding:2px 7px;border-radius:6px;background:rgba(148,163,184,.14);border:1px solid rgba(148,163,184,.18);}",
		"#modal_overlay .rxab-input,#modal_overlay .rxab-select,#modal_overlay .rxab-textarea{border:1px solid rgba(148,163,184,.38) !important;border-radius:9px !important;background:var(--background-color-full,rgba(127,137,156,.06)) !important;padding:7px 11px !important;font-size:13px !important;}",
		"#modal_overlay .rxab-textarea{width:100%;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace !important;font-size:12px !important;line-height:1.5 !important;resize:vertical;}",
		/* Catalog-specific layout rules */
		".rxcat-stack{display:flex;flex-direction:column;gap:12px;}",
		".rxcat-sub-card{background:var(--ab-surface);border:1px solid var(--ab-border);border-radius:12px;padding:15px 16px;display:flex;flex-direction:column;gap:12px;transition:border-color .16s ease;}",
		".rxcat-sub-card:hover{border-color:var(--ab-border-strong);}",
		".rxcat-sub-head{display:flex;justify-content:space-between;align-items:flex-start;flex-wrap:wrap;gap:12px;}",
		".rxcat-sub-meta{display:flex;flex-direction:column;gap:5px;min-width:0;flex:1 1 260px;}",
		".rxcat-sub-title{display:flex;align-items:center;gap:8px;flex-wrap:wrap;font-size:15px;font-weight:700;letter-spacing:-.01em;}",
		".rxcat-url{font-size:12px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;opacity:.76;word-break:break-all;}",
		".rxcat-pills{display:flex;flex-wrap:wrap;gap:6px;align-items:center;}",
		".rxcat-usage{font-size:12px;opacity:.78;}",
		".rxcat-sub-section{border-top:1px solid var(--ab-border);padding-top:10px;display:flex;flex-direction:column;gap:8px;}",
		".rxcat-sub-section-head{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;}",
		".rxcat-sub-section-title{font-size:11.5px;font-weight:700;text-transform:uppercase;letter-spacing:.04em;opacity:.72;display:inline-flex;align-items:center;gap:6px;white-space:nowrap;}",
		".rxcat-sub-section-title svg{width:14px;height:14px;flex-shrink:0;opacity:.85;}",
		".rxcat-node-list{display:flex;flex-direction:column;gap:5px;}",
		".rxcat-node-row{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap;padding:7px 10px;border-radius:9px;border:1px solid rgba(148,163,184,.16);background:var(--background-color-full,rgba(127,137,156,.04));transition:background .14s ease,border-color .14s ease;}",
		".rxcat-node-row:hover{background:rgba(148,163,184,.08);border-color:var(--ab-border-strong);}",
		".rxcat-node-left{display:flex;align-items:center;gap:8px;min-width:0;flex:1 1 200px;cursor:pointer;margin:0;font-size:12.5px;font-weight:500;}",
		".rxcat-node-name{overflow-wrap:anywhere;}",
		".rxcat-node-right{display:flex;align-items:center;gap:6px;flex-wrap:wrap;}",
		".rxcat-filter-list{display:flex;flex-direction:column;gap:6px;}",
		".rxcat-filter-row{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;padding:8px 10px;border-radius:9px;border:1px solid rgba(148,163,184,.16);background:var(--background-color-full,rgba(127,137,156,.04));}",
		".rxcat-filter-info{display:flex;align-items:center;flex-wrap:wrap;gap:6px;min-width:0;flex:1 1 220px;font-size:12.5px;}",
		".rxcat-tun-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:10px;}",
		".rxcat-tun-card{background:var(--ab-surface);border:1px solid var(--ab-border);border-radius:12px;padding:14px 16px;display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:12px;}",
		".rxcat-progress-row{display:flex;align-items:center;gap:10px;flex-wrap:wrap;font-size:12px;}",
		".rxcat-progress-bar{flex:0 0 130px;height:6px;border-radius:99px;background:rgba(148,163,184,.22);overflow:hidden;}",
		".rxcat-progress-bar > div{height:100%;border-radius:99px;transition:width .2s ease;}",
		".rxcat-empty{padding:14px;border-radius:10px;border:1px dashed var(--ab-border-strong);font-size:12.5px;opacity:.72;text-align:center;}",
		".rxcat-field-row{display:grid;grid-template-columns:195px 1fr;gap:8px 12px;align-items:center;margin-bottom:9px;}",
		".rxcat-field-row label{font-weight:600;font-size:12.5px;}",
		".rxcat-preview-box{margin-top:10px;padding:10px 12px;border:1px solid var(--ab-border);border-radius:10px;background:var(--ab-surface);font-size:12px;}",
		"@media (max-width: 720px){",
		"  .rxab-hero{padding:14px;gap:12px;}",
		"  .rxab-hero-left{flex:0 0 auto;width:100%;}",
		"  .rxab-kpi-grid{grid-template-columns:repeat(2,minmax(0,1fr));}",
		"  .rxab-card,.rxcat-sub-card,.rxcat-tun-card{padding:12px;}",
		"  .rxcat-sub-head,.rxcat-sub-section-head,.rxcat-node-row,.rxcat-filter-row,.rxcat-tun-card{flex-direction:column;align-items:stretch;}",
		"  .rxcat-sub-meta,.rxcat-node-left,.rxcat-filter-info{flex:0 0 auto;width:100%;}",
		"  .rxab-actions,.rxcat-node-right{justify-content:flex-start;}",
		"  .rxcat-tun-grid{grid-template-columns:1fr;}",
		"  .rxcat-field-row{grid-template-columns:1fr;gap:4px;}",
		"}"
	].join("\n");
	const stCat = document.createElement("style");
	stCat.id = "routex-catalog-styles";
	stCat.textContent = catCss;
	document.head.appendChild(stCat);
}

function svgIcon(name) {
	const paths = {
		layers: '<path d="M12 3l9 4.5-9 4.5-9-4.5L12 3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M3 12.5l9 4.5 9-4.5M3 17l9 4.5 9-4.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
		globe: '<circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3.6 9h16.8M3.6 15h16.8M12 3a13 13 0 010 18M12 3a13 13 0 000 18" fill="none" stroke="currentColor" stroke-width="1.6"/>',
		tunnel: '<path d="M4 17V9a8 8 0 0116 0v8" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><path d="M8 17v-5a4 4 0 018 0v5M2 17h20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		filter: '<path d="M4 5h16l-6 7v6l-4 2v-8L4 5z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/>',
		nodes: '<circle cx="6" cy="12" r="2.5" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="18" cy="6" r="2.5" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="18" cy="18" r="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M8.3 10.9l7.4-3.8M8.3 13.1l7.4 3.8" fill="none" stroke="currentColor" stroke-width="2"/>'
	};
	const wrap = document.createElement("span");
	wrap.style.cssText = "display:inline-flex;align-items:center;justify-content:center;";
	wrap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true">' + (paths[name] || paths.layers) + "</svg>";
	return wrap.firstChild;
}

function solidPill(text, color, withDot, pulse, attrs) {
	return E("span", Object.assign({
		class: "rxab-pill rxab-pill-solid",
		style: `background:${color || "#64748b"};`
	}, attrs || {}), [
		withDot ? E("span", { class: `rxab-dot${pulse ? " pulse" : ""}` }) : "",
		text
	]);
}

function softPill(text, color, attrs) {
	return E("span", Object.assign({
		class: "rxab-pill rxab-pill-soft",
		style: `color:${color};background:${color}18;border-color:${color}44;`
	}, attrs || {}), [text]);
}

function kpiBox(label, value, accent, sub) {
	const children = [
		E("div", { class: "rxab-kpi-lbl" }, [label]),
		E("div", { class: "rxab-kpi-val", style: accent ? `color:${accent};` : "" }, [String(value)])
	];
	if (sub) children.push(E("div", { class: "rxab-kpi-sub" }, [sub]));
	return E("div", {
		class: "rxab-kpi",
		style: accent ? `--kpi-accent:${accent};` : ""
	}, children);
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
		E("div", { "data-rx-delete-blocked": "1", class: "rxab-banner rxab-banner-warn", style: "margin-bottom:10px;" }, [
			E("div", {}, [
				E("div", { style: "font-weight:600;margin-bottom:6px;" }, `${entityLabel}: ${tr("Change the binding in the following sections before deleting:")}`),
				E("ul", { "data-rx-delete-blocked-sections": "1", style: "margin:4px 0 0 18px;" },
					usages.map(u => E("li", {}, `${u.sectionLabel} (${u.sectionId})${u.filterLabel ? ` — ${u.filterLabel}` : ""}`))
				)
			])
		]),
		E("div", { class: "right" }, [
			E("button", { type: "button", class: "rxab-btn", click: ui.hideModal }, tr("Close"))
		])
	]);
}

async function execInspect(arg) {
	try {
		const args = arg ? ["subscription_catalog_inspect", arg] : ["subscription_catalog_inspect"];
		const res = await fs.exec("/usr/bin/routex-read", args);
		if (res && res.stdout) return JSON.parse(res.stdout);
	} catch (e) {
		console.warn("catalog inspect failed", e);
	}
	return { success: false, subscriptions: {} };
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

function fieldRow(label, inputEl) {
	return E("div", { class: "rxcat-field-row" }, [
		E("label", {}, label),
		inputEl
	]);
}

function showSubscriptionModal(existingId, onSaved) {
	injectCatalogStyles();
	const existing = existingId ? (uci.get(UCI_PACKAGE, existingId) || {}) : {};
	const sections = getAllSections();

	const labelIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.label || "", "data-rx-field": "label" });
	const urlIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.url || "", placeholder: "https://example.com/sub", "data-rx-field": "url" });
	const viaProxyCb = E("input", { type: "checkbox", checked: `${existing.download_via_proxy_enabled || "0"}` === "1" ? "" : null, "data-rx-field": "download_via_proxy_enabled" });
	const viaSecSel = E("select", { class: "rxab-select", style: "width:100%;", "data-rx-field": "download_via_proxy_section" },
		[E("option", { value: "", selected: !existing.download_via_proxy_section ? "" : null }, "—")].concat(sections.map(s =>
			E("option", { value: s[".name"], selected: existing.download_via_proxy_section === s[".name"] ? "" : null }, `${sectionDisplayName(s)} (${s[".name"]})`)
		))
	);
	const autoUaCb = E("input", { type: "checkbox", checked: (existing.auto_user_agent != null ? `${existing.auto_user_agent}` === "1" : true) ? "" : null, "data-rx-field": "auto_user_agent" });
	const uaIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.user_agent || "", "data-rx-field": "user_agent" });
	const autoHwidCb = E("input", { type: "checkbox", checked: (existing.auto_hwid != null ? `${existing.auto_hwid}` === "1" : true) ? "" : null, "data-rx-field": "auto_hwid" });
	const hwidIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.hwid || "", "data-rx-field": "hwid" });
	const updEnCb = E("input", { type: "checkbox", checked: (existing.subscription_update_enabled != null ? `${existing.subscription_update_enabled}` === "1" : true) ? "" : null, "data-rx-field": "subscription_update_enabled" });
	const updIntIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.subscription_update_interval || "1h", "data-rx-field": "subscription_update_interval" });
	const prefCb = E("input", { type: "checkbox", checked: `${existing.prefix_nodes || "0"}` === "1" ? "" : null, "data-rx-field": "prefix_nodes" });
	const prefIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.node_prefix || "", "data-rx-field": "node_prefix" });
	const errBox = E("div", { class: "rxab-banner rxab-banner-err", style: "margin-bottom:10px;display:none;" });

	ui.showModal(tr("Subscription settings"), [
		errBox,
		fieldRow(tr("Display name"), labelIn),
		fieldRow(tr("Subscription URL"), urlIn),
		fieldRow(tr("Download via section"), viaProxyCb),
		fieldRow(tr("Target section"), viaSecSel),
		fieldRow(tr("Auto User-Agent"), autoUaCb),
		fieldRow(tr("User-Agent"), uaIn),
		fieldRow(tr("Auto HWID"), autoHwidCb),
		fieldRow(tr("HWID"), hwidIn),
		fieldRow(tr("Auto-update enabled"), updEnCb),
		fieldRow(tr("Update interval"), updIntIn),
		fieldRow(tr("Prefix node names"), prefCb),
		fieldRow(tr("Node prefix"), prefIn),
		E("div", { class: "rxab-actions", style: "margin-top:14px;justify-content:flex-end;" }, [
			E("button", { type: "button", class: "rxab-btn", click: ui.hideModal }, tr("Cancel")),
			E("button", {
				type: "button",
				class: "rxab-btn rxab-btn-primary",
				"data-rx-modal-save": "subscription",
				click: () => {
					const url = urlIn.value.trim();
					if (!url || !/^https?:\/\//i.test(url)) {
						errBox.textContent = "URL must start with http:// or https://";
						errBox.style.display = "flex";
						return;
					}
					if (!autoHwidCb.checked && !hwidIn.value.trim()) {
						errBox.textContent = "HWID is required when Auto HWID is disabled";
						errBox.style.display = "flex";
						return;
					}
					if (viaProxyCb.checked && !viaSecSel.value) {
						errBox.textContent = "Select a target section for download-via-section";
						errBox.style.display = "flex";
						return;
					}
					const id = existingId || nextCatalogId("sub_");
					if (!existingId) uci.add(UCI_PACKAGE, "catalog_subscription", id);
					uci.set(UCI_PACKAGE, id, "label", labelIn.value.trim() || id);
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
					uci.set(UCI_PACKAGE, id, "prefix_nodes", prefCb.checked ? "1" : "0");
					if (prefCb.checked && prefIn.value.trim()) uci.set(UCI_PACKAGE, id, "node_prefix", prefIn.value.trim());
					else uci.unset(UCI_PACKAGE, id, "node_prefix");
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

function showFilterModal(subId, existingId, onSaved) {
	injectCatalogStyles();
	const existing = existingId ? (uci.get(UCI_PACKAGE, existingId) || {}) : {};
	const labelIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.label || "", "data-rx-field": "filter_label" });
	const modeSel = E("select", { class: "rxab-select", style: "width:100%;", "data-rx-field": "filter_mode" }, [
		E("option", { value: "include", selected: (existing.filter_mode || "include") === "include" ? "" : null }, "include"),
		E("option", { value: "exclude", selected: existing.filter_mode === "exclude" ? "" : null }, "exclude"),
		E("option", { value: "mixed", selected: existing.filter_mode === "mixed" ? "" : null }, "mixed"),
		E("option", { value: "disabled", selected: existing.filter_mode === "disabled" ? "" : null }, "disabled (All)")
	]);
	const incCountriesIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: asArray(existing.include_countries).join(", "), placeholder: "DE, NL", "data-rx-field": "include_countries" });
	const incRegexIn = E("textarea", { class: "rxab-textarea", rows: 2, "data-rx-field": "include_regex" }, asArray(existing.include_regex).join("\n"));
	const incOutIn = E("textarea", { class: "rxab-textarea", rows: 2, "data-rx-field": "include_outbounds" }, asArray(existing.include_outbounds).join("\n"));
	const excCountriesIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: asArray(existing.exclude_countries).join(", "), placeholder: "US", "data-rx-field": "exclude_countries" });
	const excRegexIn = E("textarea", { class: "rxab-textarea", rows: 2, "data-rx-field": "exclude_regex" }, asArray(existing.exclude_regex).join("\n"));
	const excOutIn = E("textarea", { class: "rxab-textarea", rows: 2, "data-rx-field": "exclude_outbounds" }, asArray(existing.exclude_outbounds).join("\n"));

	const previewBox = E("div", {
		"data-rx-filter-preview": "1",
		class: "rxcat-preview-box"
	}, "...");

	const buildFilterObj = () => ({
		filter_mode: modeSel.value,
		detect_server_country: "flag_emoji",
		include_countries: splitCsvInput(incCountriesIn.value),
		include_regex: splitLinesInput(incRegexIn.value),
		include_outbounds: splitLinesInput(incOutIn.value),
		exclude_countries: splitCsvInput(excCountriesIn.value),
		exclude_regex: splitLinesInput(excRegexIn.value),
		exclude_outbounds: splitLinesInput(excOutIn.value)
	});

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
		lastPreview = { count: res.matched_count || 0, matched: res.matched || [] };
		previewBox.appendChild(E("div", { style: "font-weight:700;margin-bottom:6px;", "data-rx-filter-preview-count": `${res.matched_count}` },
			tr("Matches: %d of %d").format(res.matched_count, res.total)
		));
		if (res.matched_count === 0) {
			previewBox.appendChild(softPill(tr("No matching nodes"), "#ef4444", { "data-rx-filter-empty": "1" }));
		} else {
			previewBox.appendChild(E("div", { class: "rxcat-pills" },
				(res.matched || []).map(name => E("span", { class: "rxab-tag" }, name))
			));
		}
	};

	ui.showModal(tr("Filter settings"), [
		fieldRow(tr("Display name"), labelIn),
		fieldRow(tr("Filter mode"), modeSel),
		fieldRow(tr("Include countries (comma-separated)"), incCountriesIn),
		fieldRow(tr("Include regex (one per line)"), incRegexIn),
		fieldRow(tr("Include node names (one per line)"), incOutIn),
		fieldRow(tr("Exclude countries (comma-separated)"), excCountriesIn),
		fieldRow(tr("Exclude regex (one per line)"), excRegexIn),
		fieldRow(tr("Exclude node names (one per line)"), excOutIn),
		E("div", { style: "margin-top:6px;" }, [
			E("button", { type: "button", class: "rxab-btn rxab-btn-blue rxab-btn-sm", "data-rx-filter-preview-btn": "1", click: runPreview }, tr("Preview"))
		]),
		previewBox,
		E("div", { class: "rxab-actions", style: "margin-top:14px;justify-content:flex-end;" }, [
			E("button", { type: "button", class: "rxab-btn", click: ui.hideModal }, tr("Cancel")),
			E("button", {
				type: "button",
				class: "rxab-btn rxab-btn-primary",
				"data-rx-modal-save": "filter",
				click: () => {
					const id = existingId || nextCatalogId("flt_");
					if (!existingId) uci.add(UCI_PACKAGE, "subscription_filter", id);
					const fo = buildFilterObj();
					uci.set(UCI_PACKAGE, id, "label", labelIn.value.trim() || id);
					uci.set(UCI_PACKAGE, id, "subscription", subId);
					uci.set(UCI_PACKAGE, id, "filter_mode", fo.filter_mode);
					uci.set(UCI_PACKAGE, id, "detect_server_country", "flag_emoji");
					setUciList(id, "include_countries", fo.include_countries);
					setUciList(id, "include_regex", fo.include_regex);
					setUciList(id, "include_outbounds", fo.include_outbounds);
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

function showTunnelModal(existingId, deviceNames, onSaved) {
	injectCatalogStyles();
	const existing = existingId ? (uci.get(UCI_PACKAGE, existingId) || {}) : {};
	const labelIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.label || "", "data-rx-field": "tunnel_label" });
	const ifaceIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.name || "", placeholder: "wg0", list: "rx-catalog-iface-list", "data-rx-field": "tunnel_name" });
	const datalist = E("datalist", { id: "rx-catalog-iface-list" }, (deviceNames || []).map(n => E("option", { value: n })));
	const dnsEnCb = E("input", { type: "checkbox", checked: `${existing.domain_resolver_enabled || "0"}` === "1" ? "" : null, "data-rx-field": "domain_resolver_enabled" });
	const dnsTypeSel = E("select", { class: "rxab-select", style: "width:100%;", "data-rx-field": "domain_resolver_dns_type" }, [
		E("option", { value: "udp", selected: (existing.domain_resolver_dns_type || "udp") === "udp" ? "" : null }, "udp"),
		E("option", { value: "tcp", selected: existing.domain_resolver_dns_type === "tcp" ? "" : null }, "tcp"),
		E("option", { value: "tls", selected: existing.domain_resolver_dns_type === "tls" ? "" : null }, "tls"),
		E("option", { value: "https", selected: existing.domain_resolver_dns_type === "https" ? "" : null }, "https")
	]);
	const dnsSrvIn = E("input", { type: "text", class: "rxab-input", style: "width:100%;", value: existing.domain_resolver_dns_server || "8.8.8.8", "data-rx-field": "domain_resolver_dns_server" });
	const errBox = E("div", { class: "rxab-banner rxab-banner-err", style: "margin-bottom:10px;display:none;" });

	ui.showModal(tr("Tunnel settings"), [
		errBox,
		datalist,
		fieldRow(tr("Display name"), labelIn),
		fieldRow(tr("Network interface"), ifaceIn),
		fieldRow(tr("Enable DNS resolver"), dnsEnCb),
		fieldRow(tr("DNS type"), dnsTypeSel),
		fieldRow(tr("DNS server"), dnsSrvIn),
		E("div", { class: "rxab-actions", style: "margin-top:14px;justify-content:flex-end;" }, [
			E("button", { type: "button", class: "rxab-btn", click: ui.hideModal }, tr("Cancel")),
			E("button", {
				type: "button",
				class: "rxab-btn rxab-btn-primary",
				"data-rx-modal-save": "tunnel",
				click: () => {
					const iface = ifaceIn.value.trim();
					if (!iface) {
						errBox.textContent = "Network interface is required";
						errBox.style.display = "flex";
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
}

function createCatalogContent(section) {
	const opt = section.option(form.DummyValue, "_catalog_panel");
	opt.rawhtml = true;
	opt.cfgvalue = () => "";
	opt.render = function () {
		injectCatalogStyles();
		const root = E("div", { class: "rxab rx-catalog-root", "data-rx-catalog-root": "1" });
		let inspectData = {};
		const localFilterPreviews = {};
		const selectedKeys = {};
		const probeJobs = {};
		const probeTimers = {};
		const probeBanners = {};
		let deviceNames = [];

		const stopProbePoll = (subId) => {
			if (probeTimers[subId]) {
				clearTimeout(probeTimers[subId]);
				delete probeTimers[subId];
			}
		};

		const scheduleProbePoll = (subId, jobId) => {
			stopProbePoll(subId);
			probeTimers[subId] = setTimeout(async () => {
				delete probeTimers[subId];
				const st = await execProbeStatus(jobId);
				if (st && st.found) {
					probeJobs[subId] = st;
					renderAll();
					if (st.running) {
						scheduleProbePoll(subId, jobId);
					}
				}
			}, 600);
		};

		const startProbe = async (subId, nodeKeys) => {
			const info = inspectData[subId] || {};
			const snapId = info.snapshot_id || "";
			probeBanners[subId] = "";
			const payload = { sub_id: subId, snapshot_id: snapId };
			if (Array.isArray(nodeKeys) && nodeKeys.length > 0) payload.node_keys = nodeKeys;
			const res = await execProbeStart(payload);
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
				renderAll();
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
			renderAll();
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
			renderAll();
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
				class: "rxab-pill rxab-pill-soft",
				"data-rx-node-probe-result": `${subId}:${key}`,
				"data-rx-probe-status": r.status || "",
				"data-rx-probe-delay": r.delay_ms != null ? `${r.delay_ms}` : "",
				title: r.error || "",
				style: `color:${color};background:${color}18;border-color:${color}44;max-width:220px;overflow:hidden;text-overflow:ellipsis;`
			}, [
				pulse ? E("span", { class: "rxab-dot pulse" }) : "",
				text
			]);
		};

		const renderAll = () => {
			root.innerHTML = "";
			const subs = uci.sections(UCI_PACKAGE, "catalog_subscription") || [];
			const filters = uci.sections(UCI_PACKAGE, "subscription_filter") || [];
			const tunnels = uci.sections(UCI_PACKAGE, "catalog_tunnel") || [];

			let totalNodes = 0;
			let boundSubsCount = 0;
			for (const s of subs) {
				const sid = s[".name"];
				totalNodes += (inspectData[sid] && inspectData[sid].node_count) || 0;
				if (findSubscriptionUsage(sid).length > 0) boundSubsCount++;
			}
			const anyProbeRunning = Object.values(probeJobs).some(j => j && j.running);
			const heroState = anyProbeRunning ? "st-running" : (subs.length > 0 || tunnels.length > 0 ? "st-active" : "");
			const emblemGrad = anyProbeRunning
				? "linear-gradient(135deg,#3b82f6,#6366f1)"
				: (subs.length > 0 || tunnels.length > 0
					? "linear-gradient(135deg,#10b981,#059669)"
					: "linear-gradient(135deg,#64748b,#475569)");

			// --- Hero Header (aligned with Adblock overview hero) ---
			const hero = E("div", { class: `rxab-hero ${heroState}` }, [
				E("div", { class: "rxab-hero-left" }, [
					E("div", { class: "rxab-emblem", style: `background:${emblemGrad};` }, [svgIcon("layers")]),
					E("div", { style: "min-width:0;" }, [
						E("div", { class: "rxab-hero-title" }, [
							E("span", {}, tr("Subscriptions & Tunnels")),
							anyProbeRunning
								? solidPill(tr("Probing..."), "#3b82f6", true, true)
								: solidPill(tr("Catalog Active"), subs.length > 0 || tunnels.length > 0 ? "#10b981" : "#64748b", true, false)
						]),
						E("div", { class: "rxab-hero-sub" }, tr("Centralized catalog of proxy subscriptions, reusable filters, and tunnel interfaces")),
						E("div", { class: "rxab-hero-pills" }, [
							softPill(tr("Bound: %d").format(boundSubsCount), "#0284c7"),
							softPill(tr("Unbound: %d").format(Math.max(0, subs.length - boundSubsCount)), "#64748b"),
							softPill(`${tr("Filters")}: ${filters.length}`, "#7c3aed"),
							softPill(`${tr("Tunnels")}: ${tunnels.length}`, "#059669")
						])
					])
				]),
				E("div", { class: "rxab-actions" }, [
					E("button", {
						type: "button",
						class: "rxab-btn rxab-btn-primary",
						"data-rx-catalog": "add-sub",
						click: () => showSubscriptionModal(null, () => renderAll())
					}, `+ ${tr("Add subscription")}`),
					E("button", {
						type: "button",
						class: "rxab-btn rxab-btn-blue",
						"data-rx-catalog": "add-tunnel",
						click: () => showTunnelModal(null, deviceNames, () => renderAll())
					}, `+ ${tr("Add tunnel")}`),
					E("button", {
						type: "button",
						class: "rxab-btn",
						"data-rx-catalog": "refresh",
						click: () => refreshInspect()
					}, `↻ ${tr("Refresh")}`)
				])
			]);

			// --- KPI Grid (aligned with Adblock KPI row) ---
			const kpis = E("div", { class: "rxab-kpi-grid" }, [
				kpiBox(tr("Subscriptions"), subs.length, "#10b981", tr("Bound: %d").format(boundSubsCount)),
				kpiBox(tr("Cached Nodes"), totalNodes, "#3b82f6", `${subs.length} ${tr("Subscriptions").toLowerCase()}`),
				kpiBox(tr("Filters"), filters.length, "#8b5cf6", `+ ${tr("All")} (${tr("Built-in")})`),
				kpiBox(tr("Tunnels"), tunnels.length, "#0ea5e9", tunnels.map(t => t.name).filter(Boolean).join(", ") || "—")
			]);

			// --- Subscriptions Section Card ---
			const subList = E("div", { class: "rxcat-stack" });
			if (subs.length === 0) {
				subList.appendChild(E("div", { class: "rxcat-empty" }, tr("No subscriptions in catalog yet.")));
			}

			for (const sub of subs) {
				const subId = sub[".name"];
				const info = inspectData[subId] || { status: { status: "never", reason: "", detail: "" }, node_count: 0, nodes: [], filters: {} };
				const st = info.status || {};
				const viaEnabled = `${sub.download_via_proxy_enabled || "0"}` === "1" && `${sub.download_via_proxy_section || ""}`.trim() !== "";
				const targetSec = viaEnabled ? uci.get(UCI_PACKAGE, sub.download_via_proxy_section) : null;
				const routeText = viaEnabled
					? tr("Via %s").format(targetSec ? sectionDisplayName(targetSec) : sub.download_via_proxy_section)
					: tr("Direct");
				const usages = findSubscriptionUsage(subId);
				const usageText = usages.length > 0
					? `${tr("Used in sections")}: ${usages.map(u => `${u.sectionLabel} (${u.filterLabel})`).join(", ")}`
					: tr("Not bound to any section");

				const stColor = (st.status === "ok" || st.status === "unchanged" || st.status === "cached")
					? "#10b981"
					: ((st.status === "error" || st.status === "blocked") ? "#ef4444" : "#64748b");

				const updBtn = E("button", {
					type: "button",
					class: "rxab-btn rxab-btn-blue rxab-btn-sm",
					"data-rx-sub-update": subId,
					click: async () => {
						const prevAt = (inspectData[subId] && inspectData[subId].status && inspectData[subId].status.updated_at) || "";
						updBtn.disabled = true;
						updBtn.textContent = tr("Updating...");
						try {
							await uci.save();
							await uci.apply(0).catch(() => null);
							for (let retry = 0; retry < 8; retry++) {
								let execRes = await fs.exec("/usr/bin/routex", ["subscription_update", subId]).catch(() => null);
								if (!execRes || execRes.code === 0) break;
								await new Promise(r => setTimeout(r, 5000));
							}
						} catch (e) {
							console.warn("subscription_update failed", e);
						}
						await refreshInspect();
						for (let attempt = 0; attempt < 20; attempt++) {
							const cur = inspectData[subId];
							const curAt = (cur && cur.status && cur.status.updated_at) || "";
							const curSt = (cur && cur.status && cur.status.status) || "";
							if (curAt && curAt !== prevAt && ((cur.node_count || 0) > 0 || curSt === "error" || curSt === "blocked")) break;
							await new Promise(r => setTimeout(r, 2000));
							await refreshInspect();
						}
					}
				}, `↻ ${tr("Update now")}`);

				const subFilters = filters.filter(f => !f.subscription || f.subscription === subId);
				const filterRows = [
					E("div", {
						class: "rxcat-filter-row",
						"data-rx-filter-row": `${subId}:all`
					}, [
						E("div", { class: "rxcat-filter-info" }, [
							E("strong", {}, tr("All")),
							E("span", { class: "rxab-tag" }, tr("Built-in")),
							softPill(tr("Matches: %d of %d").format(info.node_count || 0, info.node_count || 0), "#0284c7")
						])
					])
				];

				for (const flt of subFilters) {
					const fid = flt[".name"];
					const fprev = localFilterPreviews[`${subId}:${fid}`] || (info.filters && info.filters[fid]) || { count: 0, matched: [] };
					filterRows.push(E("div", {
						class: "rxcat-filter-row",
						"data-rx-filter-row": `${subId}:${fid}`
					}, [
						E("div", { class: "rxcat-filter-info" }, [
							E("strong", {}, flt.label || fid),
							E("span", { class: "rxab-tag" }, `${fid} · ${flt.filter_mode || "disabled"}`),
							softPill(
								tr("Matches: %d of %d").format(fprev.count, info.node_count || 0),
								fprev.count === 0 ? "#ef4444" : "#10b981",
								{ "data-rx-filter-count": `${fprev.count}` }
							),
							fprev.count === 0
								? softPill(tr("No matching nodes"), "#ef4444", { "data-rx-filter-empty-badge": fid })
								: E("span", { style: "font-size:11.5px;opacity:.76;overflow-wrap:anywhere;" }, (fprev.matched || []).join(", "))
						]),
						E("div", { class: "rxab-actions" }, [
							E("button", {
								type: "button",
								class: "rxab-btn rxab-btn-xs",
								"data-rx-filter-edit": fid,
								click: () => showFilterModal(subId, fid, (savedId, prev) => {
									if (prev) localFilterPreviews[`${subId}:${savedId}`] = prev;
									refreshInspect();
								})
							}, tr("Edit")),
							E("button", {
								type: "button",
								class: "rxab-btn rxab-btn-danger rxab-btn-xs",
								"data-rx-filter-delete": fid,
								click: () => {
									const fu = findFilterUsage(fid);
									if (fu.length > 0) {
										showBlockedDeleteModal(`${flt.label || fid} (${fid})`, fu);
										return;
									}
									uci.remove(UCI_PACKAGE, fid);
									notifyCatalogChanged();
									renderAll();
								}
							}, tr("Delete"))
						])
					]));
				}

				if (!selectedKeys[subId]) selectedKeys[subId] = new Set();
				const selSet = selectedKeys[subId];
				const validKeys = new Set((info.nodes || []).map(n => n.key));
				for (const k of Array.from(selSet)) {
					if (!validKeys.has(k)) selSet.delete(k);
				}

				const pjob = probeJobs[subId] || null;
				const curSnap = info.snapshot_id || "";
				const snapMismatch = !!(pjob && pjob.snapshot_id && curSnap && pjob.snapshot_id !== curSnap);
				const probeRunning = !!(pjob && pjob.running);

				let probeControls = null;
				if (info.nodes && info.nodes.length > 0) {
					const selCount = selSet.size;
					const ctrlBtns = [
						E("button", {
							type: "button",
							class: "rxab-btn rxab-btn-primary rxab-btn-xs",
							"data-rx-probe-all": subId,
							disabled: anyProbeRunning ? "" : null,
							click: () => startProbe(subId, [])
						}, tr("Check all")),
						E("button", {
							type: "button",
							class: "rxab-btn rxab-btn-xs",
							"data-rx-probe-selected": subId,
							disabled: (anyProbeRunning || selCount === 0) ? "" : null,
							click: () => startProbe(subId, Array.from(selSet))
						}, tr("Check selected (%d)").format(selCount))
					];
					if (probeRunning) {
						ctrlBtns.push(E("button", {
							type: "button",
							class: "rxab-btn rxab-btn-danger rxab-btn-xs",
							"data-rx-probe-cancel": subId,
							click: () => cancelProbe(subId)
						}, tr("Cancel check")));
					}

					let statusLine = null;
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
						statusLine = E("div", {
							class: "rxcat-progress-row",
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

					const staleLine = snapMismatch
						? E("div", {
							class: "rxab-banner rxab-banner-warn",
							"data-rx-probe-stale": subId
						}, `⚠ ${tr("Subscription was updated during the check; results belong to the previous snapshot and are not bound to the new node list.")}`)
						: null;

					const errLine = probeBanners[subId]
						? E("div", {
							class: "rxab-banner rxab-banner-err",
							"data-rx-probe-error": subId
						}, `⚠ ${probeBanners[subId]}`)
						: null;

					probeControls = E("div", { style: "display:flex;flex-direction:column;gap:8px;" }, [
						E("div", { class: "rxab-actions" }, ctrlBtns),
						statusLine,
						staleLine,
						errLine
					].filter(Boolean));
				}

				const nodesBlock = (info.nodes && info.nodes.length > 0)
					? E("div", { style: "display:flex;flex-direction:column;gap:8px;" }, [
						probeControls,
						E("div", { class: "rxcat-node-list", "data-rx-sub-nodes": subId },
							info.nodes.map(n => {
								const resObj = (!snapMismatch && pjob && pjob.results) ? pjob.results[n.key] : null;
								const badge = renderProbeBadge(subId, n.key, resObj);
								const cb = E("input", {
									type: "checkbox",
									"data-rx-node-check": `${subId}:${n.key}`,
									checked: selSet.has(n.key) ? "" : null,
									change: (ev) => {
										if (ev.target.checked) selSet.add(n.key);
										else selSet.delete(n.key);
										renderAll();
									}
								});
								return E("div", {
									class: "rxcat-node-row",
									"data-rx-node-item": n.display_name,
									"data-rx-node-key": n.key
								}, [
									E("label", { class: "rxcat-node-left" }, [
										cb,
										E("span", { class: "rxcat-node-name" }, `${n.display_name}${n.country ? ` [${n.country}]` : ""}`),
										n.protocol ? E("span", { class: "rxab-tag" }, n.protocol) : null
									].filter(Boolean)),
									E("div", { class: "rxcat-node-right" }, [
										badge,
										E("button", {
											type: "button",
											class: "rxab-btn rxab-btn-xs",
											"data-rx-node-probe-one": `${subId}:${n.key}`,
											disabled: anyProbeRunning ? "" : null,
											click: () => startProbe(subId, [n.key])
										}, tr("Check"))
									].filter(Boolean))
								]);
							})
						)
					])
					: E("div", { class: "rxcat-empty", "data-rx-sub-nodes": subId }, tr("No cached nodes yet. Click Update to fetch."));

				subList.appendChild(E("div", {
					class: "rxcat-sub-card",
					"data-rx-sub-card": subId
				}, [
					E("div", { class: "rxcat-sub-head" }, [
						E("div", { class: "rxcat-sub-meta" }, [
							E("div", { class: "rxcat-sub-title" }, [
								E("span", {}, sub.label || subId),
								E("span", { class: "rxab-tag" }, subId),
								solidPill(
									`${st.status || "never"}${st.reason ? `: ${st.reason}` : ""}`,
									stColor,
									true,
									false,
									{ "data-rx-sub-status": subId, title: st.detail || "" }
								)
							]),
							E("div", { class: "rxcat-url" }, sub.url || ""),
							E("div", { class: "rxcat-pills" }, [
								softPill(routeText, viaEnabled ? "#7c3aed" : "#0284c7", { "data-rx-sub-route": subId }),
								softPill(tr("Nodes: %d").format(info.node_count || 0), "#3b82f6", { "data-rx-sub-count": `${info.node_count || 0}` }),
								st.detail ? E("span", { style: "font-size:11.5px;opacity:.72;" }, st.detail) : null
							].filter(Boolean)),
							E("div", { class: "rxcat-usage", "data-rx-sub-usage": subId }, usageText)
						]),
						E("div", { class: "rxab-actions" }, [
							updBtn,
							E("button", {
								type: "button",
								class: "rxab-btn rxab-btn-sm",
								"data-rx-sub-edit": subId,
								click: () => showSubscriptionModal(subId, () => renderAll())
							}, tr("Edit")),
							E("button", {
								type: "button",
								class: "rxab-btn rxab-btn-sm",
								"data-rx-sub-add-filter": subId,
								click: () => showFilterModal(subId, null, (savedId, prev) => {
									if (prev) localFilterPreviews[`${subId}:${savedId}`] = prev;
									refreshInspect();
								})
							}, `+ ${tr("Add filter")}`),
							E("button", {
								type: "button",
								class: "rxab-btn rxab-btn-danger rxab-btn-sm",
								"data-rx-sub-delete": subId,
								click: () => {
									const u = findSubscriptionUsage(subId);
									if (u.length > 0) {
										showBlockedDeleteModal(`${sub.label || subId} (${subId})`, u);
										return;
									}
									uci.remove(UCI_PACKAGE, subId);
									notifyCatalogChanged();
									renderAll();
								}
							}, tr("Delete"))
						])
					]),
					E("div", { class: "rxcat-sub-section" }, [
						E("div", { class: "rxcat-sub-section-head" }, [
							E("div", { class: "rxcat-sub-section-title" }, [svgIcon("nodes"), E("span", {}, tr("Cached nodes"))])
						]),
						nodesBlock
					]),
					E("div", { class: "rxcat-sub-section" }, [
						E("div", { class: "rxcat-sub-section-head" }, [
							E("div", { class: "rxcat-sub-section-title" }, [svgIcon("filter"), E("span", {}, tr("Filters"))])
						]),
						E("div", { class: "rxcat-filter-list", "data-rx-sub-filters": subId }, filterRows)
					])
				]));
			}

			const subsCard = E("div", { class: "rxab-card" }, [
				E("div", { class: "rxab-card-title" }, [
					E("div", { class: "rxab-card-title-left" }, [
						svgIcon("globe"),
						E("span", {}, tr("Subscriptions")),
						softPill(String(subs.length), "#3b82f6")
					])
				]),
				subList
			]);

			// --- Tunnels Section Card ---
			const tunList = E("div", { class: "rxcat-tun-grid" });
			if (tunnels.length === 0) {
				tunList.appendChild(E("div", { class: "rxcat-empty" }, tr("No tunnels in catalog yet.")));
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

				tunList.appendChild(E("div", {
					class: "rxcat-tun-card",
					"data-rx-tun-card": tunId
				}, [
					E("div", { style: "display:flex;flex-direction:column;gap:6px;min-width:0;flex:1 1 200px;" }, [
						E("div", { class: "rxcat-sub-title" }, [
							E("span", {}, tun.label || tun.name || tunId),
							E("span", { class: "rxab-tag" }, tunId)
						]),
						E("div", { class: "rxcat-pills" }, [
							softPill(tun.name || "", "#0284c7", { "data-rx-tun-iface": tunId }),
							softPill(dnsText, dnsEnabled ? "#10b981" : "#64748b")
						]),
						E("div", { class: "rxcat-usage", "data-rx-tun-usage": tunId }, usageText)
					]),
					E("div", { class: "rxab-actions" }, [
						E("button", {
							type: "button",
							class: "rxab-btn rxab-btn-sm",
							"data-rx-tun-edit": tunId,
							click: () => showTunnelModal(tunId, deviceNames, () => renderAll())
						}, tr("Edit")),
						E("button", {
							type: "button",
							class: "rxab-btn rxab-btn-danger rxab-btn-sm",
							"data-rx-tun-delete": tunId,
							click: () => {
								const u = findTunnelUsage(tunId);
								if (u.length > 0) {
									showBlockedDeleteModal(`${tun.label || tun.name || tunId} (${tunId})`, u);
									return;
								}
								uci.remove(UCI_PACKAGE, tunId);
								notifyCatalogChanged();
								renderAll();
							}
						}, tr("Delete"))
					])
				]));
			}

			const tunsCard = E("div", { class: "rxab-card" }, [
				E("div", { class: "rxab-card-title" }, [
					E("div", { class: "rxab-card-title-left" }, [
						svgIcon("tunnel"),
						E("span", {}, tr("Tunnels")),
						softPill(String(tunnels.length), "#0ea5e9")
					])
				]),
				tunList
			]);

			root.appendChild(hero);
			root.appendChild(kpis);
			root.appendChild(subsCard);
			root.appendChild(tunsCard);
		};

		const refreshInspect = async () => {
			const res = await execInspect("");
			if (res && res.subscriptions) inspectData = res.subscriptions;
			const st = await execProbeStatus("");
			if (st && st.found && st.sub_id) {
				const cur = probeJobs[st.sub_id];
				if (!cur || st.job_id === cur.job_id || st.running) {
					probeJobs[st.sub_id] = st;
					if (st.running) scheduleProbePoll(st.sub_id, st.job_id);
				}
			}
			renderAll();
		};

		L.resolveDefault(network.getDevices(), []).then(devs => {
			deviceNames = (devs || []).map(d => d.getName ? d.getName() : "").filter(Boolean);
		}).catch(() => {});

		if (typeof window !== "undefined") {
			window.addEventListener("routex:catalog-changed", () => renderAll());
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
