"use strict";
"require baseclass";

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

		/* Unified buttons across sections (without overriding .rxab-btn) */
		".routex-unified-ui .cbi-button:not(.rxab-btn),.routex-unified-ui .btn:not(.rxab-btn){border-radius:9px !important;font-weight:600;font-size:12.5px;line-height:1.25;padding:7px 14px;border:1px solid var(--rx-border-strong);transition:all .15s ease;text-shadow:none !important;}",
		".routex-unified-ui .cbi-button:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .btn:not(.rxab-btn):hover:not(:disabled){transform:translateY(-1px);box-shadow:0 3px 10px rgba(0,0,0,.09);}",
		".routex-unified-ui .cbi-button:not(.rxab-btn):active:not(:disabled),.routex-unified-ui .btn:not(.rxab-btn):active:not(:disabled){transform:translateY(0);}",
		".routex-unified-ui .cbi-button-apply:not(.rxab-btn),.routex-unified-ui .cbi-button-action.important:not(.rxab-btn){background:linear-gradient(135deg,#3b82f6,#2563eb) !important;border-color:transparent !important;color:#fff !important;box-shadow:0 3px 10px rgba(59,130,246,.24);}",
		".routex-unified-ui .cbi-button-apply:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-action.important:not(.rxab-btn):hover:not(:disabled){filter:brightness(1.05);box-shadow:0 5px 14px rgba(59,130,246,.34);}",
		".routex-unified-ui .cbi-button-positive:not(.rxab-btn),.routex-unified-ui .cbi-button-save:not(.rxab-btn),.routex-unified-ui .cbi-button-add:not(.rxab-btn){background:linear-gradient(135deg,#10b981,#059669) !important;border-color:transparent !important;color:#fff !important;box-shadow:0 3px 10px rgba(16,185,129,.24);}",
		".routex-unified-ui .cbi-button-positive:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-save:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-add:not(.rxab-btn):hover:not(:disabled){filter:brightness(1.04);box-shadow:0 5px 14px rgba(16,185,129,.34);}",
		".routex-unified-ui .cbi-button-remove:not(.rxab-btn),.routex-unified-ui .cbi-button-negative:not(.rxab-btn),.routex-unified-ui .cbi-button-reset:not(.rxab-btn){background:rgba(239,68,68,.11) !important;border-color:rgba(239,68,68,.38) !important;color:#ef4444 !important;}",
		".routex-unified-ui .cbi-button-remove:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-negative:not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-reset:not(.rxab-btn):hover:not(:disabled){background:#ef4444 !important;border-color:#ef4444 !important;color:#fff !important;}",
		".routex-unified-ui .cbi-button-action:not(.important):not(.rxab-btn),.routex-unified-ui .cbi-button-edit:not(.rxab-btn){background:var(--rx-surface) !important;border-color:var(--rx-border-strong) !important;color:inherit !important;}",
		".routex-unified-ui .cbi-button-action:not(.important):not(.rxab-btn):hover:not(:disabled),.routex-unified-ui .cbi-button-edit:not(.rxab-btn):hover:not(:disabled){border-color:var(--rx-accent) !important;background:rgba(59,130,246,.08) !important;}",

		/* Unified inputs, selects & textareas */
		".routex-unified-ui input[type='text'],.routex-unified-ui input[type='password'],.routex-unified-ui input[type='number'],.routex-unified-ui input[type='url'],.routex-unified-ui select,.routex-unified-ui textarea{border-radius:9px !important;border:1px solid var(--rx-border-strong) !important;transition:border-color .15s ease,box-shadow .15s ease;}",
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
		".routex-unified-ui .cbi-section[data-tab='section'] .table.cbi-section-table,.routex-unified-ui .cbi-section[data-tab='server'] .table.cbi-section-table{border-radius:12px !important;border:1px solid var(--rx-border) !important;background:var(--rx-surface) !important;overflow:hidden;}",
		".routex-unified-ui .cbi-section-table .tr.table-titles .th{font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:.04em;opacity:.72;border-bottom:1px solid var(--rx-border);padding:10px 12px;}",
		".routex-unified-ui .cbi-section-table .tr.cbi-rowstyle-1,.routex-unified-ui .cbi-section-table .tr.cbi-rowstyle-2{transition:background .14s ease;}",
		".routex-unified-ui .cbi-section-table .tr.cbi-rowstyle-1:hover,.routex-unified-ui .cbi-section-table .tr.cbi-rowstyle-2:hover{background:rgba(148,163,184,.07);}",
		".routex-unified-ui .cbi-section-create{margin-top:12px;}",

		/* Settings, Devices, Gaming, Profiles, History, Routing form cards */
		".routex-unified-ui div[data-tab='settings'] div[data-tab='general'],.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'],.routex-unified-ui div[data-tab='settings'] div[data-tab='gaming']{background:var(--rx-surface);border:1px solid var(--rx-border);border-radius:12px;padding:12px 16px;}",
		".routex-unified-ui div[data-tab='settings'] .cbi-value{padding:10px 8px;border-bottom:1px solid rgba(148,163,184,.12);border-radius:8px;transition:background .14s ease;}",
		".routex-unified-ui div[data-tab='settings'] .cbi-value:last-child{border-bottom:none;}",
		".routex-unified-ui div[data-tab='settings'] .cbi-value:hover{background:rgba(148,163,184,.05);}",
		".routex-unified-ui .routex-feature-slot > div{border-radius:12px;}",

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

		/* Service Check & DPI Lab alignment */
		".routex-unified-ui .rxsc-root .rxsc-card,.routex-unified-ui .routex-dpi-lab .cbi-section{border-radius:12px !important;border-color:var(--rx-border) !important;}",

		/* Mobile responsiveness (390x844 and narrow screens) */
		"@media (max-width:720px){",
		"  .routex-unified-ui > .cbi-tabmenu{padding:4px !important;gap:3px;border-radius:11px;}",
		"  .routex-unified-ui > .cbi-tabmenu > li > a{padding:6px 10px !important;font-size:12px !important;}",
		"  .routex-unified-ui .cbi-section .cbi-tabmenu{padding:3px !important;gap:3px;}",
		"  .routex-unified-ui .cbi-section .cbi-tabmenu > li > a{padding:5px 9px !important;font-size:11.5px !important;}",
		"  .routex-unified-ui div[data-tab='settings'] div[data-tab='general'],.routex-unified-ui div[data-tab='settings'] div[data-tab='alice'],.routex-unified-ui div[data-tab='settings'] div[data-tab='gaming']{padding:10px 10px;}",
		"  .routex-unified-ui .fkp_dashboard-page__outbound-section,.routex-unified-ui .fkp_dashboard-page__alice,.routex-unified-ui .fkp_monitoring-page__panel{padding:12px !important;}",
		"  .routex-unified-ui .cbi-page-actions{padding:10px 12px !important;justify-content:stretch;}",
		"  .routex-unified-ui .cbi-page-actions > .btn,.routex-unified-ui .cbi-page-actions > .cbi-button{flex:1 1 auto;justify-content:center;text-align:center;}",
		"  .routex-unified-ui .cbi-section-table{display:block;overflow-x:auto;max-width:100%;}",
		"}"
	].join("\n");

	var st = document.createElement("style");
	st.id = "routex-unified-theme-styles";
	st.textContent = css;
	document.head.appendChild(st);
}

return baseclass.extend({
	injectStyles: injectStyles
});
