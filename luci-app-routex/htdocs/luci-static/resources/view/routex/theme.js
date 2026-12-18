"use strict";
"require baseclass";
"require form";

function isRuLocale() {
	var lang = (typeof L !== "undefined" && L.env && L.env.lang) || (typeof document !== "undefined" && document.documentElement && document.documentElement.lang) || "";
	return String(lang).toLowerCase().indexOf("ru") === 0;
}

function trText(en, ru) {
	var translated = _(en);
	if (translated !== en) return translated;
	return isRuLocale() && ru ? ru : en;
}

function svgIcon(name) {
	var paths = {
		sliders: '<path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		devices: '<rect x="3" y="4" width="13" height="10" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 18h5M9.5 14v4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><rect x="16" y="9" width="5" height="11" rx="1.2" fill="none" stroke="currentColor" stroke-width="2"/>',
		gamepad: '<rect x="2.5" y="7" width="19" height="11" rx="4" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 10.5v4M5 12.5h4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><circle cx="15.5" cy="11.5" r="1" fill="currentColor"/><circle cx="17.5" cy="13.5" r="1" fill="currentColor"/>',
		layers: '<path d="M12 3l9 4.5-9 4.5-9-4.5L12 3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M3 12.5l9 4.5 9-4.5M3 17l9 4.5 9-4.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
		history: '<path d="M3 12a9 9 0 109-9 9.75 9.75 0 00-6.74 2.74L3 8" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/><path d="M3 3v5h5M12 7v5l3 2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
		route: '<circle cx="6" cy="19" r="3" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="18" cy="5" r="3" fill="none" stroke="currentColor" stroke-width="2"/><path d="M9 19h5a3.5 3.5 0 000-7h-4a3.5 3.5 0 010-7h5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		flask: '<path d="M9 3h6M10 3v5.5L4.5 18a2 2 0 001.7 3h11.6a2 2 0 001.7-3L14 8.5V3" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/><path d="M7.5 14h9" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
		archive: '<rect x="3" y="4" width="18" height="4" rx="1" fill="none" stroke="currentColor" stroke-width="2"/><path d="M5 8v10a2 2 0 002 2h10a2 2 0 002-2V8M10 12h4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		sparkles: '<path d="M12 3l1.8 4.8L18.5 9.5l-4.7 1.7L12 16l-1.8-4.8L5.5 9.5l4.7-1.7L12 3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/>'
	};
	var wrap = document.createElement("span");
	wrap.style.cssText = "display:inline-flex;align-items:center;justify-content:center;";
	wrap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true">' + (paths[name] || paths.sliders) + "</svg>";
	return wrap.firstChild;
}

function createHero(opts) {
	opts = opts || {};
	var accent = opts.accent || "#3b82f6";
	var pills = Array.isArray(opts.pills) ? opts.pills : [];
	var actions = Array.isArray(opts.actions) ? opts.actions : [];

	var emblemBg = "linear-gradient(135deg," + accent + "," + accent + "cc)";
	var left = E("div", { "class": "rx-hero-left" }, [
		E("div", { "class": "rx-emblem", style: "background:" + emblemBg + ";" }, [ svgIcon(opts.icon || "sliders") ]),
		E("div", {}, [
			E("div", { "class": "rx-hero-title" }, [
				E("span", {}, [ opts.title || "" ]),
				opts.badge || ""
			]),
			opts.subtitle ? E("div", { "class": "rx-hero-sub" }, [ opts.subtitle ]) : "",
			pills.length ? E("div", { "class": "rx-hero-pills" }, pills) : ""
		])
	]);

	var children = [ left ];
	if (actions.length) {
		children.push(E("div", { "class": "rx-actions" }, actions));
	}

	return E("div", {
		"class": "rx-hero" + (opts.stateClass ? (" " + opts.stateClass) : ""),
		style: "--rx-hero-accent:" + accent + ";"
	}, children);
}

function addTabHero(section, opts) {
	var opt = section.option(form.DummyValue, "_rx_hero_" + (opts.id || "header"));
	opt.rawhtml = true;
	opt.render = function() {
		return E("div", { "class": "rx-hero-slot" }, [ createHero(opts) ]);
	};
	return opt;
}

function injectStyles() {
	if (typeof document === "undefined" || document.getElementById("routex-unified-theme-styles"))
		return;

	var css = [
		/* Design tokens aligned with Adblock (rxab) */
		".routex-unified-ui{--rx-surface:var(--background-color-high,rgba(127,137,156,.06));--rx-surface-2:var(--background-color-medium,rgba(127,137,156,.10));--rx-border:rgba(148,163,184,.24);--rx-border-strong:rgba(148,163,184,.38);--rx-muted:rgba(127,137,156,.88);--rx-accent:#3b82f6;--rx-accent-dark:#2563eb;--rx-green:#10b981;--rx-green-dark:#059669;--rx-amber:#f59e0b;--rx-red:#ef4444;--rx-violet:#8b5cf6;font-family:inherit;}",
		".routex-unified-ui *{box-sizing:border-box;}",

		/* Page header */
		".routex-unified-ui > h2,.routex-unified-ui > .cbi-map-descr{margin-left:0;margin-right:0;}",
		".routex-unified-ui > h2{font-weight:800;letter-spacing:-.02em;margin-bottom:4px;}",
		".routex-unified-ui > .cbi-map-descr{font-size:13px;opacity:.75;margin-bottom:14px;}",

		/* Reusable Adblock-style primitives (.rx-*) */
		".routex-unified-ui .rx-hero-slot{margin-bottom:14px;}",
		".routex-unified-ui .rx-hero{position:relative;overflow:hidden;border-radius:14px;padding:16px 20px;border:1px solid var(--rx-border);display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:14px;background:linear-gradient(135deg,rgba(59,130,246,.09),rgba(148,163,184,.03));}",
		".routex-unified-ui .rx-hero.st-active{border-color:rgba(16,185,129,.38);background:linear-gradient(135deg,rgba(16,185,129,.12),rgba(14,165,233,.05));}",
		".routex-unified-ui .rx-hero.st-running{border-color:rgba(59,130,246,.42);background:linear-gradient(135deg,rgba(59,130,246,.14),rgba(139,92,246,.05));}",
		".routex-unified-ui .rx-hero-left{display:flex;align-items:center;gap:14px;min-width:0;flex:1 1 240px;}",
		".routex-unified-ui .rx-emblem{width:44px;height:44px;border-radius:12px;display:flex;align-items:center;justify-content:center;flex-shrink:0;color:#fff;box-shadow:0 6px 16px rgba(0,0,0,.15);}",
		".routex-unified-ui .rx-emblem svg{width:22px;height:22px;}",
		".routex-unified-ui .rx-hero-title{font-size:16.5px;font-weight:700;line-height:1.25;display:flex;align-items:center;gap:8px;flex-wrap:wrap;letter-spacing:-.01em;}",
		".routex-unified-ui .rx-hero-sub{font-size:12.5px;opacity:.76;margin-top:3px;line-height:1.4;}",
		".routex-unified-ui .rx-hero-pills{display:flex;flex-wrap:wrap;gap:6px;margin-top:8px;}",
		".routex-unified-ui .rx-actions{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}",

		".routex-unified-ui .rx-nav{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:10px;padding:5px;border-radius:12px;background:var(--rx-surface-2);border:1px solid var(--rx-border);}",
		".routex-unified-ui .rx-tabs{display:flex;flex-wrap:wrap;gap:4px;}",
		".routex-unified-ui .rx-tab{display:inline-flex;align-items:center;gap:7px;padding:7px 13px;border-radius:9px;border:1px solid transparent;background:transparent;color:inherit;font-size:13px;font-weight:500;cursor:pointer;transition:all .16s ease;line-height:1.25;}",
		".routex-unified-ui .rx-tab:hover{background:rgba(148,163,184,.14);}",
		".routex-unified-ui .rx-tab.is-active{background:var(--rx-accent);color:#fff;font-weight:600;box-shadow:0 2px 8px rgba(59,130,246,.32);}",

		".routex-unified-ui .rx-card{background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:16px;transition:border-color .16s ease,box-shadow .16s ease;}",
		".routex-unified-ui .rx-card-title{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;font-size:14px;font-weight:700;margin:0 0 12px 0;letter-spacing:-.01em;}",
		".routex-unified-ui .rx-card-title-left{display:flex;align-items:center;gap:8px;}",
		".routex-unified-ui .rx-card-title svg{width:16px;height:16px;opacity:.82;flex-shrink:0;}",

		".routex-unified-ui .rx-kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(155px,1fr));gap:10px;}",
		".routex-unified-ui .rx-kpi{position:relative;overflow:hidden;background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:13px 14px 12px;display:flex;flex-direction:column;gap:4px;}",
		".routex-unified-ui .rx-kpi::before{content:'';position:absolute;top:0;left:0;right:0;height:3px;background:var(--rx-kpi-accent,var(--rx-accent));opacity:.88;}",
		".routex-unified-ui .rx-kpi-lbl{font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:.04em;opacity:.68;}",
		".routex-unified-ui .rx-kpi-val{font-size:19px;font-weight:800;letter-spacing:-.02em;font-variant-numeric:tabular-nums;line-height:1.25;}",

		".routex-unified-ui .rx-pill{display:inline-flex;align-items:center;gap:5px;padding:3px 10px;border-radius:999px;font-size:11px;font-weight:600;line-height:1.35;white-space:nowrap;}",
		".routex-unified-ui .rx-banner{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;padding:11px 15px;border-radius:11px;font-size:13px;font-weight:500;border:1px solid rgba(59,130,246,.30);background:rgba(59,130,246,.08);}",
		".routex-unified-ui .rx-banner-warn{background:rgba(245,158,11,.12);border-color:rgba(245,158,11,.40);}",
		".routex-unified-ui .rx-banner-err{background:rgba(239,68,68,.12);border-color:rgba(239,68,68,.40);color:#ef4444;}",
		".routex-unified-ui .rx-code-box{border-radius:10px;padding:10px 14px;background:#0f172a;color:#cbd5e1;border:1px solid rgba(51,65,85,.55);font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:12px;line-height:1.6;overflow-x:auto;}",

		/* Primary segmented top navigation (matches .rxab-nav / .rxab-tab) */
		".routex-unified-ui > .cbi-tabmenu{display:flex !important;flex-wrap:wrap;align-items:center;gap:4px;padding:5px !important;margin:0 0 16px 0 !important;border-radius:12px;background:var(--rx-surface-2) !important;border:1px solid var(--rx-border) !important;list-style:none;}",
		".routex-unified-ui > .cbi-tabmenu::before,.routex-unified-ui > .cbi-tabmenu::after{display:none !important;content:none !important;}",
		".routex-unified-ui > .cbi-tabmenu > li{margin:0 !important;padding:0 !important;border:none !important;background:transparent !important;box-shadow:none !important;float:none !important;display:inline-flex;}",
		".routex-unified-ui > .cbi-tabmenu > li > a{display:inline-flex;align-items:center;gap:6px;padding:8px 14px !important;border-radius:9px !important;border:1px solid transparent !important;background:transparent !important;color:inherit !important;font-size:13px;font-weight:500;line-height:1.25;text-decoration:none !important;transition:all .16s ease;white-space:nowrap;}",
		".routex-unified-ui > .cbi-tabmenu > li:hover > a{background:rgba(148,163,184,.15) !important;}",
		".routex-unified-ui > .cbi-tabmenu > li.cbi-tab > a{background:var(--rx-accent) !important;color:#fff !important;font-weight:600;box-shadow:0 2px 8px rgba(59,130,246,.32);}",

		/* Secondary segmented sub-navigation (Settings & Diagnostics sub-tabs) */
		".routex-unified-ui .cbi-section .cbi-tabmenu{display:flex !important;flex-wrap:wrap;align-items:center;gap:4px;padding:4px !important;margin:0 0 14px 0 !important;border-radius:11px;background:var(--rx-surface) !important;border:1px solid var(--rx-border) !important;list-style:none;}",
		".routex-unified-ui .cbi-section .cbi-tabmenu::before,.routex-unified-ui .cbi-section .cbi-tabmenu::after{display:none !important;content:none !important;}",
		".routex-unified-ui .cbi-section .cbi-tabmenu > li{margin:0 !important;padding:0 !important;border:none !important;background:transparent !important;box-shadow:none !important;float:none !important;display:inline-flex;}",
		".routex-unified-ui .cbi-section .cbi-tabmenu > li > a{display:inline-flex;align-items:center;gap:6px;padding:6px 12px !important;border-radius:8px !important;border:1px solid transparent !important;background:transparent !important;color:inherit !important;font-size:12.5px;font-weight:500;line-height:1.25;text-decoration:none !important;transition:all .15s ease;white-space:nowrap;}",
		".routex-unified-ui .cbi-section .cbi-tabmenu > li:hover > a{background:rgba(148,163,184,.14) !important;}",
		".routex-unified-ui .cbi-section .cbi-tabmenu > li.cbi-tab > a{background:rgba(59,130,246,.14) !important;color:var(--rx-accent-dark) !important;border-color:rgba(59,130,246,.34) !important;font-weight:600;box-shadow:none;}",

		/* Unified buttons across sections (without overriding .rxab-btn or .rx-tab) */
		".routex-unified-ui .cbi-button:not(.rxab-btn):not(.rx-tab),.routex-unified-ui .btn:not(.rxab-btn):not(.rx-tab){border-radius:9px !important;font-weight:600;font-size:12.5px;line-height:1.25;padding:7px 14px;border:1px solid var(--rx-border-strong);transition:all .15s ease;text-shadow:none !important;}",
		".routex-unified-ui .cbi-button:not(.rxab-btn):not(.rx-tab):hover:not(:disabled),.routex-unified-ui .btn:not(.rxab-btn):not(.rx-tab):hover:not(:disabled){transform:translateY(-1px);box-shadow:0 3px 10px rgba(0,0,0,.09);}",
		".routex-unified-ui .cbi-button:not(.rxab-btn):not(.rx-tab):active:not(:disabled),.routex-unified-ui .btn:not(.rxab-btn):not(.rx-tab):active:not(:disabled){transform:translateY(0);}",
		".routex-unified-ui .cbi-button-apply:not(.rxab-btn),.routex-unified-ui .cbi-button-action.important:not(.rxab-btn){background:linear-gradient(135deg,#3b82f6,#2563eb) !important;border-color:transparent !important;color:#fff !important;box-shadow:0 3px 10px rgba(59,130,246,.24);}",
		".routex-unified-ui .cbi-button-apply:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-action.important:not(.rxab-btn):hover:not(:disabled){filter:brightness(1.05);box-shadow:0 5px 14px rgba(59,130,246,.34);}",
		".routex-unified-ui .cbi-button-positive:not(.rxab-btn),.routex-unified-ui .cbi-button-save:not(.rxab-btn),.routex-unified-ui .cbi-button-add:not(.rxab-btn){background:linear-gradient(135deg,#10b981,#059669) !important;border-color:transparent !important;color:#fff !important;box-shadow:0 3px 10px rgba(16,185,129,.24);}",
		".routex-unified-ui .cbi-button-positive:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-save:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-add:not(.rxab-btn):hover:not(:disabled){filter:brightness(1.04);box-shadow:0 5px 14px rgba(16,185,129,.34);}",
		".routex-unified-ui .cbi-button-remove:not(.rxab-btn),.routex-unified-ui .cbi-button-negative:not(.rxab-btn),.routex-unified-ui .cbi-button-reset:not(.rxab-btn){background:rgba(239,68,68,.11) !important;border-color:rgba(239,68,68,.38) !important;color:#ef4444 !important;}",
		".routex-unified-ui .cbi-button-remove:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-negative:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-reset:not(.rxab-btn):hover:not(:disabled){background:#ef4444 !important;border-color:#ef4444 !important;color:#fff !important;}",
		".routex-unified-ui .cbi-button-action:not(.important):not(.rxab-btn),.routex-unified-ui .cbi-button-edit:not(.rxab-btn),.routex-unified-ui .cbi-button-neutral:not(.rxab-btn){background:var(--rx-surface) !important;border-color:var(--rx-border-strong) !important;color:inherit !important;}",
		".routex-unified-ui .cbi-button-action:not(.important):not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-edit:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-neutral:not(.rxab-btn):hover:not(:disabled){border-color:var(--rx-accent) !important;background:rgba(59,130,246,.08) !important;}",

		/* Unified inputs, selects & textareas */
		".routex-unified-ui input[type='text'],.routex-unified-ui input[type='password'],.routex-unified-ui input[type='number'],.routex-unified-ui input[type='url'],.routex-unified-ui select,.routex-unified-ui textarea,.routex-unified-ui .cbi-dropdown{border-radius:9px !important;border-color:var(--rx-border-strong) !important;transition:border-color .15s ease,box-shadow .15s ease;}",
		".routex-unified-ui input[type='text']:focus,.routex-unified-ui input[type='password']:focus,.routex-unified-ui input[type='number']:focus,.routex-unified-ui input[type='url']:focus,.routex-unified-ui select:focus,.routex-unified-ui textarea:focus{outline:none !important;border-color:var(--rx-accent) !important;box-shadow:0 0 0 3px rgba(59,130,246,.16) !important;}",

		/* Bottom Save & Apply footer bar */
		".routex-unified-ui .cbi-page-actions{background:var(--rx-surface) !important;border:1px solid var(--rx-border) !important;border-radius:12px !important;padding:12px 16px !important;margin-top:16px !important;display:flex;flex-wrap:wrap;align-items:center;justify-content:flex-end;gap:8px;}",
		".routex-unified-ui .cbi-page-actions > .cbi-button-apply,.routex-unified-ui .cbi-page-actions > .cbi-button-save,.routex-unified-ui .cbi-page-actions > .cbi-button-reset{margin:0 !important;}",

		/* Dashboard KPI cards (aligned with .rxab-kpi) */
		".routex-unified-ui .fkp_dashboard-page__widgets-section{gap:10px !important;}",
		".routex-unified-ui .fkp_dashboard-page__widgets-section__item{position:relative;overflow:hidden;border-radius:12px !important;border:1px solid var(--rx-border) !important;background:var(--rx-surface) !important;padding:14px 16px 12px !important;box-shadow:none !important;transition:border-color .16s ease,box-shadow .16s ease;}",
		".routex-unified-ui .fkp_dashboard-page__widgets-section__item::before{content:'';position:absolute;top:0;left:0;right:0;height:3px;background:var(--rx-accent);opacity:.85;}",
		".routex-unified-ui .fkp_dashboard-page__widgets-section > div:nth-child(2) .fkp_dashboard-page__widgets-section__item::before{background:var(--rx-violet);}",
		".routex-unified-ui .fkp_dashboard-page__widgets-section > div:nth-child(3) .fkp_dashboard-page__widgets-section__item::before{background:#0ea5e9;}",
		".routex-unified-ui .fkp_dashboard-page__widgets-section > div:nth-child(4) .fkp_dashboard-page__widgets-section__item::before{background:var(--rx-green);}",
		".routex-unified-ui .fkp_dashboard-page__widgets-section__item__title{font-size:11.5px !important;font-weight:700 !important;text-transform:uppercase;letter-spacing:.04em;opacity:.74;margin-bottom:6px !important;}",

		/* Dashboard outbound sections & node/tunnel cards */
		".routex-unified-ui .fkp_dashboard-page__outbound-section,.routex-unified-ui .fkp_dashboard-page__alice{border-radius:14px !important;border:1px solid var(--rx-border) !important;background:var(--rx-surface) !important;padding:16px !important;box-shadow:none !important;}",
		".routex-unified-ui .fkp_dashboard-page__outbound-section__title-section__title{font-size:15px !important;font-weight:700 !important;letter-spacing:-.01em;}",
		".routex-unified-ui .fkp_dashboard-page__outbound-grid__item{border-radius:11px !important;border:1.5px solid var(--rx-border) !important;background:var(--background-color-full,var(--rx-surface)) !important;transition:all .16s ease !important;}",
		".routex-unified-ui .fkp_dashboard-page__outbound-grid__item--selectable:hover{border-color:rgba(59,130,246,.55) !important;transform:translateY(-1px);box-shadow:0 4px 12px rgba(0,0,0,.07) !important;}",
		".routex-unified-ui .fkp_dashboard-page__outbound-grid__item--active,.routex-unified-ui .fkp_dashboard-page__outbound-grid__item--in-use{border-color:var(--rx-green) !important;background:linear-gradient(180deg,rgba(16,185,129,.10),rgba(16,185,129,.02)) !important;box-shadow:0 0 0 3px rgba(16,185,129,.14) !important;}",
		".routex-unified-ui .fkp_dashboard-page__subscription-source{border-radius:999px !important;font-size:11px !important;font-weight:600 !important;}",

		/* Monitoring (/connections) */
		".routex-unified-ui .fkp_monitoring-page__panel{border-radius:12px !important;border:1px solid var(--rx-border) !important;background:var(--rx-surface) !important;padding:14px !important;box-shadow:none !important;}",
		".routex-unified-ui .fkp_monitoring-page__tabs{border-radius:10px !important;background:var(--rx-surface-2) !important;border:1px solid var(--rx-border) !important;padding:3px !important;}",
		".routex-unified-ui .fkp_monitoring-page__tab{border-radius:8px !important;font-weight:500;transition:all .15s ease;}",
		".routex-unified-ui .fkp_monitoring-page__tab--active{background:var(--rx-accent) !important;color:#fff !important;font-weight:600;box-shadow:0 2px 6px rgba(59,130,246,.28);}",
		".routex-unified-ui .fkp_monitoring-page__tab--active .fkp_monitoring-page__tab-badge{background:rgba(255,255,255,.22) !important;color:#fff !important;}",
		".routex-unified-ui .fkp_monitoring-page__table th{font-size:11px !important;font-weight:700 !important;text-transform:uppercase;letter-spacing:.04em;opacity:.72;border-bottom:1px solid var(--rx-border) !important;}",
		".routex-unified-ui .fkp_monitoring-page__table td{border-bottom:1px solid rgba(148,163,184,.12) !important;}",
		".routex-unified-ui .fkp_monitoring-page__table tbody tr:hover td{background:rgba(148,163,184,.06) !important;}",
		".routex-unified-ui .fkp_monitoring-page__icon-button{border-radius:9px !important;border-color:var(--rx-border-strong) !important;}",

		/* Sections & Servers GridSection tables */
		".routex-unified-ui .cbi-section[data-tab='section'] .table.cbi-section-table,.routex-unified-ui .cbi-section[data-tab='server'] .table.cbi-section-table,.routex-unified-ui .rx-card .table{border-radius:11px !important;border:1px solid var(--rx-border) !important;background:var(--background-color-full,var(--rx-surface)) !important;overflow:hidden;width:100%;}",
		".routex-unified-ui .cbi-section-table .tr.table-titles .th,.routex-unified-ui .rx-card .table .tr.table-titles .th{font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:.04em;opacity:.72;border-bottom:1px solid var(--rx-border);padding:9px 12px;text-align:left;}",
		".routex-unified-ui .rx-card .table .td{padding:9px 12px;border-bottom:1px solid rgba(148,163,184,.12);vertical-align:middle;font-size:12.5px;}",
		".routex-unified-ui .cbi-section-table .tr.cbi-rowstyle-1:hover,.routex-unified-ui .cbi-section-table .tr.cbi-rowstyle-2:hover,.routex-unified-ui .rx-card .table .tr:not(.table-titles):hover{background:rgba(148,163,184,.06);}",
		".routex-unified-ui .cbi-section-create{margin-top:12px;}",

		/* === 7 TARGET SCREENS CONTENT STYLING (Adblock visual language) === */

		/* 1 & 2. Settings -> General & Devices (Alice) */
		".routex-unified-ui div[data-tab='settings'] div[data-tab='general'] > .cbi-value,.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'] > .cbi-value{background:var(--rx-surface);border-left:1px solid var(--rx-border);border-right:1px solid var(--rx-border);border-bottom:1px solid rgba(148,163,184,.14);padding:12px 16px;margin:0 !important;transition:background .14s ease;}",
		".routex-unified-ui div[data-tab='settings'] div[data-tab='general'] > .cbi-value:hover,.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'] > .cbi-value:hover{background:rgba(148,163,184,.07);}",
		".routex-unified-ui div[data-tab='settings'] div[data-tab='general'] > .rx-hero-slot + .cbi-value,.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'] > .rx-hero-slot + .cbi-value{border-top:1px solid var(--rx-border);border-top-left-radius:12px;border-top-right-radius:12px;}",
		".routex-unified-ui div[data-tab='settings'] div[data-tab='general'] > .cbi-value:last-child,.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'] > .cbi-value:last-child{border-bottom:1px solid var(--rx-border);border-bottom-left-radius:12px;border-bottom-right-radius:12px;}",
		".routex-unified-ui div[data-tab='settings'] .cbi-value-title{font-weight:600;font-size:13px;}",
		".routex-unified-ui div[data-tab='settings'] .cbi-value-description{font-size:12px;opacity:.75;line-height:1.45;}",
		".routex-unified-ui div[data-tab='settings'] .cbi-dynlist > .item{border-radius:8px;border-color:var(--rx-border-strong);}",

		/* 3. Settings -> Gaming Presets */
		".routex-unified-ui div[data-tab='settings'] div[data-tab='gaming'] > .cbi-value:not(#cbi-routex-settings-_gaming_presets){background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:14px 16px;margin-bottom:14px !important;}",
		".routex-unified-ui #routex-gaming-presets{display:flex;flex-direction:column;gap:12px;background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:16px;}",
		".routex-unified-ui #routex-gaming-presets > .cbi-section-descr{padding:10px 14px;border-radius:10px;background:rgba(139,92,246,.08);border:1px solid rgba(139,92,246,.24);font-size:12.5px;line-height:1.45;margin:0;}",
		".routex-unified-ui #routex-gaming-presets h3,.routex-unified-ui #routex-gaming-presets h4{font-size:14px;font-weight:700;letter-spacing:-.01em;margin:8px 0 4px 0;padding-top:10px;border-top:1px solid var(--rx-border);}",
		".routex-unified-ui #routex-gaming-presets .cbi-value{padding:8px 6px;border-bottom:1px solid rgba(148,163,184,.12);margin:0;}",
		".routex-unified-ui #routex-gaming-presets .cbi-value:last-child{border-bottom:none;}",
		".routex-unified-ui #routex-gaming-presets .routex-form-controls{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}",

		/* 4. Settings -> Profiles */
		".routex-unified-ui #routex-profiles{display:flex;flex-direction:column;gap:12px;background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:16px;}",
		".routex-unified-ui #routex-profiles > .cbi-section-descr{padding:10px 14px;border-radius:10px;background:rgba(16,185,129,.08);border:1px solid rgba(16,185,129,.25);font-size:12.5px;line-height:1.45;margin:0;}",
		".routex-unified-ui #routex-profiles h3,.routex-unified-ui #routex-profiles h4{font-size:14px;font-weight:700;letter-spacing:-.01em;margin:10px 0 4px 0;padding-top:10px;border-top:1px solid var(--rx-border);}",
		".routex-unified-ui #routex-profiles h3:first-of-type,.routex-unified-ui #routex-profiles h4:first-of-type{border-top:none;padding-top:0;margin-top:2px;}",
		".routex-unified-ui #routex-profiles .cbi-value{padding:9px 6px;border-bottom:1px solid rgba(148,163,184,.12);margin:0;}",
		".routex-unified-ui #routex-profiles .cbi-value:last-child{border-bottom:none;}",
		".routex-unified-ui #routex-profiles .routex-form-controls{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}",
		".routex-unified-ui #routex-profiles pre{border-radius:10px;padding:12px 14px;background:#0f172a;color:#e2e8f0;border:1px solid rgba(51,65,85,.55);font-size:12px;overflow-x:auto;}",

		/* 5. Settings -> Configuration History */
		".routex-unified-ui .rx-history-wrap{display:flex;flex-direction:column;gap:14px;}",
		".routex-unified-ui .rx-history-wrap .alert-message.notice{border-radius:10px;border:1px solid rgba(59,130,246,.28);background:rgba(59,130,246,.07);padding:12px 15px !important;margin:0;font-size:13px;}",

		/* 6. Diagnostics -> Routing Check */
		".routex-unified-ui #routex-route-explanation{display:flex;flex-direction:column;gap:12px;background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:16px;}",
		".routex-unified-ui #routex-route-explanation .cbi-section{background:transparent !important;border:none !important;box-shadow:none !important;margin:0 !important;padding:0 !important;}",
		".routex-unified-ui #routex-route-explanation .cbi-section-descr{padding:10px 14px;border-radius:10px;background:rgba(59,130,246,.08);border:1px solid rgba(59,130,246,.24);font-size:12.5px;line-height:1.45;margin:0 0 8px 0;}",
		".routex-unified-ui #routex-route-explanation .cbi-value{padding:9px 6px;border-bottom:1px solid rgba(148,163,184,.12);margin:0;}",
		".routex-unified-ui #routex-route-explanation .routex-form-controls{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}",
		".routex-unified-ui #routex-route-explanation .fkp_diagnostic-details{margin-top:8px;padding:10px 14px;border-radius:10px;border:1px solid var(--rx-border);background:var(--rx-surface-2);}",
		".routex-unified-ui #routex-route-explanation .fkp_diagnostic-details > summary{cursor:pointer;font-weight:600;font-size:13px;}",
		".routex-unified-ui #routex-route-explanation .fkp_diagnostic-actions{margin-top:10px;display:flex;flex-wrap:wrap;gap:8px;align-items:center;}",
		".routex-unified-ui #routex-route-submit{background:linear-gradient(135deg,#3b82f6,#2563eb) !important;border-color:transparent !important;color:#fff !important;box-shadow:0 3px 10px rgba(59,130,246,.26);padding:8px 18px !important;}",
		".routex-unified-ui #routex-route-submit:hover:not(:disabled){filter:brightness(1.05);box-shadow:0 5px 14px rgba(59,130,246,.36);}",
		".routex-unified-ui #routex-route-explanation-result:not(:empty){margin-top:6px;padding:14px 16px;border-radius:12px;border:1px solid rgba(59,130,246,.30);background:var(--background-color-full,var(--rx-surface));}",

		/* 7. Diagnostics -> Smart DPI Lab */
		".routex-unified-ui .routex-dpi-lab{display:flex;flex-direction:column;gap:14px;padding:0 !important;}",
		".routex-unified-ui .routex-dpi-lab .rx-dpi-rec-card{background:var(--background-color-full,var(--rx-surface));border:1px solid var(--rx-border);border-radius:12px;padding:14px;display:flex;flex-direction:column;gap:7px;transition:border-color .16s ease,box-shadow .16s ease;}",
		".routex-unified-ui .routex-dpi-lab .rx-dpi-rec-card:hover{border-color:rgba(59,130,246,.45);box-shadow:0 4px 12px rgba(0,0,0,.06);}",

		/* Catalog (Subscriptions & Tunnels) alignment */
		".routex-unified-ui .rx-catalog-root .rxcat-card,.routex-unified-ui .rx-catalog-root > div{border-radius:12px;}",

		/* Components (Updates) cards */
		".routex-unified-ui .fkp_updates-page__component{border-radius:12px !important;border:1px solid var(--rx-border) !important;background:var(--rx-surface) !important;padding:16px !important;box-shadow:none !important;transition:border-color .16s ease,box-shadow .16s ease;}",
		".routex-unified-ui .fkp_updates-page__component:hover{border-color:rgba(59,130,246,.38) !important;}",
		".routex-unified-ui .fkp_updates-page__component__title{font-weight:700 !important;letter-spacing:-.01em;}",

		/* Diagnostics cards & alerts */
		".routex-unified-ui .fkp_diagnostic_alert,.routex-unified-ui .fkp_diagnostic-page__right-bar__wiki,.routex-unified-ui .fkp_diagnostic-page__right-bar__actions,.routex-unified-ui .fkp_diagnostic-page__right-bar__system-info{border-radius:12px !important;border:1px solid var(--rx-border) !important;background:var(--rx-surface) !important;box-shadow:none !important;}",
		".routex-unified-ui .fkp_diagnostic_alert--success{border-color:rgba(16,185,129,.36) !important;background:rgba(16,185,129,.06) !important;}",
		".routex-unified-ui .fkp_diagnostic_alert--warning{border-color:rgba(245,158,11,.38) !important;background:rgba(245,158,11,.07) !important;}",
		".routex-unified-ui .fkp_diagnostic_alert--error{border-color:rgba(239,68,68,.38) !important;background:rgba(239,68,68,.07) !important;}",
		".routex-unified-ui .fkp_diagnostic-page__run_check_wrapper .btn,.routex-unified-ui .fkp_diagnostic-page__run_check_wrapper .cbi-button{border-radius:11px !important;padding:9px 16px !important;}",

		/* Service Check alignment */
		".routex-unified-ui .rxsc-root .rxsc-card{border-radius:12px !important;border-color:var(--rx-border) !important;}",

		/* Mobile responsiveness (390x844 and narrow screens) */
		"@media (max-width:720px){",
		"  .routex-unified-ui > .cbi-tabmenu{padding:4px !important;gap:3px;border-radius:11px;}",
		"  .routex-unified-ui > .cbi-tabmenu > li > a{padding:6px 10px !important;font-size:12px !important;}",
		"  .routex-unified-ui .cbi-section .cbi-tabmenu{padding:3px !important;gap:3px;}",
		"  .routex-unified-ui .cbi-section .cbi-tabmenu > li > a{padding:5px 9px !important;font-size:11.5px !important;}",
		"  .routex-unified-ui .rx-hero{padding:13px 14px;gap:10px;}",
		"  .routex-unified-ui .rx-emblem{width:38px;height:38px;border-radius:10px;}",
		"  .routex-unified-ui .rx-hero-title{font-size:15px;}",
		"  .routex-unified-ui .rx-card{padding:12px;}",
		"  .routex-unified-ui div[data-tab='settings'] div[data-tab='general'] > .cbi-value,.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'] > .cbi-value{padding:10px 12px;}",
		"  .routex-unified-ui #routex-gaming-presets,.routex-unified-ui #routex-profiles,.routex-unified-ui #routex-route-explanation{padding:12px;}",
		"  .routex-unified-ui #routex-gaming-presets .routex-form-controls > *,.routex-unified-ui #routex-profiles .routex-form-controls > *,.routex-unified-ui #routex-route-explanation .routex-form-controls > *{max-width:100%;}",
		"  .routex-unified-ui .fkp_dashboard-page__outbound-section,.routex-unified-ui .fkp_dashboard-page__alice,.routex-unified-ui .fkp_monitoring-page__panel{padding:12px !important;}",
		"  .routex-unified-ui .cbi-page-actions{padding:10px 12px !important;justify-content:stretch;}",
		"  .routex-unified-ui .cbi-page-actions > .btn,.routex-unified-ui .cbi-page-actions > .cbi-button{flex:1 1 auto;justify-content:center;text-align:center;}",
		"  .routex-unified-ui .cbi-section-table,.routex-unified-ui .rx-card .table{display:block;overflow-x:auto;max-width:100%;}",
		"}"
	].join("\n");

	var st = document.createElement("style");
	st.id = "routex-unified-theme-styles";
	st.textContent = css;
	document.head.appendChild(st);
}

return baseclass.extend({
	injectStyles: injectStyles,
	createHero: createHero,
	addTabHero: addTabHero,
	svgIcon: svgIcon,
	trText: trText
});
