'use strict';
'require baseclass';
'require form';
'require fs';
'require ui';


function isRuLocale() {
	var lang = (typeof L !== 'undefined' && L.env && L.env.lang) || (typeof document !== 'undefined' && document.documentElement && document.documentElement.lang) || '';
	return String(lang).toLowerCase().indexOf('ru') === 0;
}


function injectAdblockStyles() {
	if (typeof document === 'undefined' || document.getElementById('routex-adblock-styles'))
		return;
	var css = [
		'.rxab{--ab-surface:var(--background-color-high,rgba(127,137,156,.06));--ab-surface-2:var(--background-color-medium,rgba(127,137,156,.10));--ab-border:rgba(148,163,184,.24);--ab-border-strong:rgba(148,163,184,.38);--ab-muted:rgba(127,137,156,.88);--ab-accent:#3b82f6;--ab-green:#10b981;--ab-amber:#f59e0b;--ab-red:#ef4444;--ab-violet:#8b5cf6;display:flex;flex-direction:column;gap:14px;padding:6px 0 14px;font-family:inherit;}',
		'.rxab *{box-sizing:border-box;}',
		'@keyframes rxab-pulse{0%,100%{opacity:1;transform:scale(1);}50%{opacity:.45;transform:scale(.82);}}',
		'@keyframes rxab-shimmer{0%{transform:translateX(-100%);}100%{transform:translateX(220%);}}',

		/* Segmented navigation */
		'.rxab-nav{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:10px;padding:5px;border-radius:12px;background:var(--ab-surface-2);border:1px solid var(--ab-border);}',
		'.rxab-tabs{display:flex;flex-wrap:wrap;gap:4px;}',
		'.rxab-tab{display:inline-flex;align-items:center;gap:7px;padding:8px 14px;border-radius:9px;border:1px solid transparent;background:transparent;color:inherit;font-size:13px;font-weight:500;cursor:pointer;transition:all .16s ease;line-height:1.2;}',
		'.rxab-tab:hover{background:rgba(148,163,184,.14);}',
		'.rxab-tab.is-active{background:var(--ab-accent);color:#fff;font-weight:600;box-shadow:0 2px 8px rgba(59,130,246,.32);}',
		'.rxab-tab svg{width:15px;height:15px;flex-shrink:0;opacity:.9;}',

		/* Cards */
		'.rxab-card{background:var(--ab-surface);border:1px solid var(--ab-border);border-radius:12px;padding:16px;transition:border-color .16s ease,box-shadow .16s ease;}',
		'.rxab-card-title{display:flex;align-items:center;justify-content:space-between;gap:8px;font-size:14px;font-weight:700;margin-bottom:12px;letter-spacing:-.01em;}',
		'.rxab-card-title-left{display:flex;align-items:center;gap:8px;}',
		'.rxab-card-title svg{width:16px;height:16px;opacity:.8;}',

		/* Hero Header */
		'.rxab-hero{position:relative;overflow:hidden;border-radius:14px;padding:18px 20px;border:1px solid var(--ab-border);display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:16px;background:linear-gradient(135deg,rgba(148,163,184,.10),rgba(148,163,184,.03));}',
		'.rxab-hero.st-active{border-color:rgba(16,185,129,.38);background:linear-gradient(135deg,rgba(16,185,129,.12),rgba(14,165,233,.05));}',
		'.rxab-hero.st-running{border-color:rgba(59,130,246,.42);background:linear-gradient(135deg,rgba(59,130,246,.14),rgba(139,92,246,.05));}',
		'.rxab-hero.st-paused{border-color:rgba(245,158,11,.42);background:linear-gradient(135deg,rgba(245,158,11,.13),rgba(234,179,8,.04));}',
		'.rxab-hero-left{display:flex;align-items:center;gap:14px;min-width:240px;}',
		'.rxab-emblem{width:46px;height:46px;border-radius:13px;display:flex;align-items:center;justify-content:center;flex-shrink:0;color:#fff;box-shadow:0 6px 16px rgba(0,0,0,.16);}',
		'.rxab-emblem svg{width:24px;height:24px;}',
		'.rxab-hero-title{font-size:17px;font-weight:700;line-height:1.25;display:flex;align-items:center;gap:8px;flex-wrap:wrap;}',
		'.rxab-hero-sub{font-size:12px;opacity:.75;margin-top:3px;}',
		'.rxab-hero-pills{display:flex;flex-wrap:wrap;gap:6px;margin-top:8px;}',
		'.rxab-actions{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}',

		/* Badges & Pills */
		'.rxab-pill{display:inline-flex;align-items:center;gap:5px;padding:3px 10px;border-radius:999px;font-size:11px;font-weight:600;line-height:1.35;white-space:nowrap;letter-spacing:.01em;}',
		'.rxab-pill-solid{color:#fff;}',
		'.rxab-pill-soft{border:1px solid currentColor;}',
		'.rxab-dot{width:7px;height:7px;border-radius:50%;background:currentColor;display:inline-block;}',
		'.rxab-dot.pulse{animation:rxab-pulse 1.5s infinite ease-in-out;}',

		/* Buttons */
		'.rxab-btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;padding:7px 14px;border-radius:9px;font-size:12.5px;font-weight:600;line-height:1.25;border:1px solid var(--ab-border-strong);background:var(--ab-surface);color:inherit;cursor:pointer;transition:all .15s ease;white-space:nowrap;}',
		'.rxab-btn:hover:not(:disabled){transform:translateY(-1px);box-shadow:0 3px 10px rgba(0,0,0,.10);border-color:rgba(148,163,184,.55);}',
		'.rxab-btn:active:not(:disabled){transform:translateY(0);}',
		'.rxab-btn:disabled{opacity:.48;cursor:not-allowed;transform:none;box-shadow:none;}',
		'.rxab-btn-primary{background:linear-gradient(135deg,#10b981,#059669);border-color:transparent;color:#fff;box-shadow:0 3px 10px rgba(16,185,129,.26);}',
		'.rxab-btn-primary:hover:not(:disabled){box-shadow:0 5px 14px rgba(16,185,129,.36);filter:brightness(1.04);}',
		'.rxab-btn-blue{background:linear-gradient(135deg,#3b82f6,#2563eb);border-color:transparent;color:#fff;box-shadow:0 3px 10px rgba(59,130,246,.24);}',
		'.rxab-btn-blue:hover:not(:disabled){box-shadow:0 5px 14px rgba(59,130,246,.34);filter:brightness(1.05);}',
		'.rxab-btn-danger{background:rgba(239,68,68,.12);border-color:rgba(239,68,68,.40);color:#ef4444;}',
		'.rxab-btn-danger:hover:not(:disabled){background:#ef4444;color:#fff;border-color:#ef4444;}',
		'.rxab-btn-amber{background:rgba(245,158,11,.12);border-color:rgba(245,158,11,.42);color:#d97706;}',
		'.rxab-btn-amber:hover:not(:disabled){background:#f59e0b;color:#fff;border-color:#f59e0b;}',
		'.rxab-btn-sm{padding:4px 10px;font-size:11.5px;border-radius:7px;}',
		'.rxab-btn-xs{padding:3px 8px;font-size:11px;border-radius:6px;}',

		/* KPI Grid */
		'.rxab-kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(155px,1fr));gap:10px;}',
		'.rxab-kpi{position:relative;overflow:hidden;background:var(--ab-surface);border:1px solid var(--ab-border);border-radius:12px;padding:13px 14px 12px;display:flex;flex-direction:column;gap:4px;}',
		'.rxab-kpi::before{content:"";position:absolute;top:0;left:0;right:0;height:3px;background:var(--kpi-accent,rgba(148,163,184,.35));opacity:.85;}',
		'.rxab-kpi-lbl{font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:.04em;opacity:.68;}',
		'.rxab-kpi-val{font-size:20px;font-weight:800;letter-spacing:-.02em;font-variant-numeric:tabular-nums;line-height:1.2;}',
		'.rxab-kpi-sub{font-size:11px;opacity:.68;}',
		'.rxab-mini-bar{height:4px;border-radius:99px;background:rgba(148,163,184,.22);overflow:hidden;margin-top:4px;}',
		'.rxab-mini-bar > div{height:100%;border-radius:99px;transition:width .3s ease;}',

		/* Banners */
		'.rxab-banner{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;padding:11px 15px;border-radius:11px;font-size:13px;font-weight:500;border:1px solid transparent;}',
		'.rxab-banner-warn{background:rgba(245,158,11,.13);border-color:rgba(245,158,11,.42);}',
		'.rxab-banner-err{background:rgba(239,68,68,.13);border-color:rgba(239,68,68,.42);}',
		'.rxab-banner-info{background:rgba(59,130,246,.10);border-color:rgba(59,130,246,.32);}',

		/* Level Cards */
		'.rxab-levels{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:10px;}',
		'.rxab-level{position:relative;cursor:pointer;border-radius:11px;padding:13px 14px;border:1.5px solid var(--ab-border);background:var(--ab-surface);transition:all .16s ease;display:flex;flex-direction:column;gap:6px;}',
		'.rxab-level:hover{border-color:rgba(59,130,246,.55);transform:translateY(-1px);box-shadow:0 4px 12px rgba(0,0,0,.07);}',
		'.rxab-level.is-selected{border-color:#3b82f6;background:linear-gradient(180deg,rgba(59,130,246,.12),rgba(59,130,246,.04));box-shadow:0 0 0 3px rgba(59,130,246,.15);}',
		'.rxab-level-top{display:flex;align-items:center;justify-content:space-between;gap:6px;}',
		'.rxab-level-head{display:flex;align-items:center;gap:8px;font-weight:700;font-size:13.5px;}',
		'.rxab-radio{width:16px;height:16px;border-radius:50%;border:2px solid rgba(148,163,184,.6);display:inline-flex;align-items:center;justify-content:center;flex-shrink:0;transition:all .15s ease;}',
		'.rxab-level.is-selected .rxab-radio{border-color:#3b82f6;background:#3b82f6;}',
		'.rxab-level.is-selected .rxab-radio::after{content:"";width:6px;height:6px;border-radius:50%;background:#fff;}',
		'.rxab-level-desc{font-size:12px;opacity:.78;line-height:1.4;flex:1;}',
		'.rxab-level-meta{display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin-top:2px;}',
		'.rxab-tag{font-size:11px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;padding:2px 7px;border-radius:6px;background:rgba(148,163,184,.14);border:1px solid rgba(148,163,184,.18);}',

		/* Modern Toggle Switch */
		'.rxab-toggle-list{display:flex;flex-direction:column;gap:2px;}',
		'.rxab-toggle-row{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:8px 10px;border-radius:9px;cursor:pointer;transition:background .14s ease;}',
		'.rxab-toggle-row:hover{background:rgba(148,163,184,.09);}',
		'.rxab-toggle-text{display:flex;flex-direction:column;gap:2px;font-size:13px;line-height:1.35;}',
		'.rxab-toggle-sub{font-size:11.5px;opacity:.70;}',
		'.rxab-switch{position:relative;display:inline-block;width:38px;height:22px;flex-shrink:0;}',
		'.rxab-switch input{opacity:0;width:0;height:0;position:absolute;}',
		'.rxab-slider{position:absolute;inset:0;border-radius:999px;background:rgba(148,163,184,.42);transition:background .18s ease;}',
		'.rxab-slider::before{content:"";position:absolute;width:16px;height:16px;left:3px;top:3px;border-radius:50%;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.28);transition:transform .18s ease;}',
		'.rxab-switch input:checked + .rxab-slider{background:#3b82f6;}',
		'.rxab-switch input:checked + .rxab-slider::before{transform:translateX(16px);}',
		'.rxab-switch.sw-green input:checked + .rxab-slider{background:#10b981;}',

		/* Terminal Operation Log */
		'.rxab-log-wrap{border-radius:12px;overflow:hidden;border:1px solid rgba(51,65,85,.55);background:#0f172a;color:#e2e8f0;box-shadow:0 6px 18px rgba(0,0,0,.16);}',
		'.rxab-log-head{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:10px 14px;background:rgba(30,41,59,.92);border-bottom:1px solid rgba(71,85,105,.45);font-size:12.5px;font-weight:600;}',
		'.rxab-log-progress{height:3px;background:rgba(59,130,246,.2);overflow:hidden;position:relative;}',
		'.rxab-log-progress::after{content:"";position:absolute;top:0;left:0;width:45%;height:100%;background:linear-gradient(90deg,transparent,#3b82f6,#38bdf8,transparent);animation:rxab-shimmer 1.3s infinite linear;}',
		'.rxab-log-body{margin:0;padding:12px 14px;max-height:240px;overflow:auto;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:12px;line-height:1.55;white-space:pre-wrap;color:#cbd5e1;}',
		'.rxab-log-line-ok{color:#34d399;}',
		'.rxab-log-line-warn{color:#fbbf24;}',
		'.rxab-log-line-err{color:#f87171;font-weight:600;}',

		/* Inputs & Textareas */
		'.rxab-input,.rxab-select,.rxab-textarea{border:1px solid var(--ab-border-strong) !important;border-radius:9px !important;background:var(--background-color-full,rgba(127,137,156,.06)) !important;padding:7px 11px !important;font-size:13px !important;transition:border-color .15s ease,box-shadow .15s ease !important;}',
		'.rxab-input:focus,.rxab-select:focus,.rxab-textarea:focus{outline:none !important;border-color:#3b82f6 !important;box-shadow:0 0 0 3px rgba(59,130,246,.16) !important;}',
		'.rxab-textarea{width:100%;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace !important;font-size:12px !important;line-height:1.5 !important;resize:vertical;}',

		/* Tables & Top Bars */
		'.rxab-table{width:100%;border-collapse:collapse;}',
		'.rxab-table th{font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:.04em;opacity:.7;text-align:left;padding:9px 10px;border-bottom:1px solid var(--ab-border);}',
		'.rxab-table td{padding:9px 10px;border-bottom:1px solid rgba(148,163,184,.12);vertical-align:middle;font-size:12.5px;}',
		'.rxab-table tr:hover td{background:rgba(148,163,184,.06);}',
		'.rxab-rank-item{position:relative;border-radius:8px;padding:7px 10px;margin-bottom:5px;overflow:hidden;border:1px solid rgba(148,163,184,.14);}',
		'.rxab-rank-fill{position:absolute;top:0;left:0;bottom:0;pointer-events:none;border-radius:8px;opacity:.14;}',
		'.rxab-rank-row{position:relative;display:flex;align-items:center;justify-content:space-between;gap:8px;}',

		/* Quick shortcuts & details */
		'.rxab-quickbar{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}',
		'.rxab-chip{display:inline-flex;align-items:center;gap:6px;padding:5px 11px;border-radius:999px;font-size:12px;font-weight:500;background:var(--ab-surface);border:1px solid var(--ab-border);color:inherit;cursor:pointer;transition:all .14s ease;}',
		'.rxab-chip:hover{border-color:#3b82f6;background:rgba(59,130,246,.08);}',
		'.rxab-grid-2{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:12px;}',
		'.rxab-details summary{cursor:pointer;font-weight:600;font-size:13.5px;user-select:none;list-style:none;display:flex;align-items:center;justify-content:space-between;}',
		'.rxab-details summary::-webkit-details-marker{display:none;}',
		'.rxab-details summary::after{content:"▸";opacity:.6;transition:transform .16s ease;}',
		'.rxab-details[open] summary::after{transform:rotate(90deg);}'
	].join('\n');

	var st = document.createElement('style');
	st.id = 'routex-adblock-styles';
	st.textContent = css;
	document.head.appendChild(st);
}

function svgIcon(name) {
	var paths = {
		shield: '<path d="M12 2l7 3v6c0 5-3.4 9.3-7 11-3.6-1.7-7-6-7-11V5l7-3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M9.2 12.2l2 2 3.8-4.2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
		shieldOff: '<path d="M12 2l7 3v6c0 5-3.4 9.3-7 11-3.6-1.7-7-6-7-11V5l7-3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M9 9l6 6M15 9l-6 6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		list: '<path d="M4 6h16M4 12h16M4 18h10" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><circle cx="18" cy="18" r="2.2" fill="none" stroke="currentColor" stroke-width="2"/>',
		devices: '<rect x="3" y="4" width="13" height="10" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 18h5M9.5 14v4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><rect x="16" y="9" width="5" height="11" rx="1.2" fill="none" stroke="currentColor" stroke-width="2"/>',
		chart: '<path d="M4 19V5M4 19h16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><rect x="7" y="11" width="3" height="5" rx="1" fill="currentColor"/><rect x="12" y="8" width="3" height="8" rx="1" fill="currentColor"/><rect x="17" y="5" width="3" height="11" rx="1" fill="currentColor"/>',
		layers: '<path d="M12 3l9 4.5-9 4.5-9-4.5L12 3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M3 12.5l9 4.5 9-4.5M3 17l9 4.5 9-4.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
		lock: '<rect x="5" y="11" width="14" height="9" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M8 11V7a4 4 0 018 0v4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		search: '<circle cx="11" cy="11" r="6.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M16 16l4.5 4.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
		globe: '<circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3.6 9h16.8M3.6 15h16.8M12 3a13 13 0 010 18M12 3a13 13 0 000 18" fill="none" stroke="currentColor" stroke-width="1.6"/>',
		flame: '<path d="M12 3c2 3.5 5 5.2 5 9.2A5 5 0 117 12.2C7 9.6 8.6 7.8 9.7 6.5c.3 1.3 1 2.2 1.8 2.7-.2-2 .1-4.2.5-6.2z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/>'
	};
	var wrap = document.createElement('span');
	wrap.style.cssText = 'display:inline-flex;align-items:center;justify-content:center;';
	wrap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true">' + (paths[name] || paths.shield) + '</svg>';
	return wrap.firstChild;
}

var ADBLOCK_READ_TIMEOUT_MS = 15000;
var ADBLOCK_WRITE_TIMEOUT_MS = 30000;
var ADBLOCK_POLL_MAX_WAIT_MS = 300000;
var ADBLOCK_POLL_MAX_ERRORS = 8;

function execAdblockWithTimeout(bin, payload, timeoutMs) {
	var timer = null;
	var rpcPromise = Promise.resolve().then(function() {
		return fs.exec_direct(bin, ['adblock_action', JSON.stringify(payload)]);
	}).then(function(out) {
		try { return JSON.parse(out || '{}'); } catch (e) { return { success: false, error: 'Invalid JSON from Adblock' }; }
	}).catch(function(err) {
		return { success: false, error: (err && err.message) ? err.message : 'RPC error from Adblock' };
	});
	var timeoutPromise = new Promise(function(resolve) {
		timer = window.setTimeout(function() {
			resolve({ success: false, error: 'timeout', message: _('Operation timed out') });
		}, timeoutMs);
	});
	return Promise.race([rpcPromise, timeoutPromise]).then(function(res) {
		if (timer !== null) {
			window.clearTimeout(timer);
			timer = null;
		}
		return res;
	});
}

function callRead(payload) {
	return execAdblockWithTimeout('/usr/bin/routex-read', payload, ADBLOCK_READ_TIMEOUT_MS);
}

function callWrite(payload) {
	return execAdblockWithTimeout('/usr/bin/routex-config', payload, ADBLOCK_WRITE_TIMEOUT_MS);
}

function fmtNum(n) {
	return Number(n || 0).toLocaleString();
}

function fmtTime(ts) {
	ts = Number(ts || 0);
	if (!ts) return _('Never');
	try { return new Date(ts * 1000).toLocaleString(); } catch (e) { return String(ts); }
}

function fmtMb(kb) {
	kb = Number(kb || 0);
	return (kb / 1024).toFixed(1) + ' MB';
}

function pill(text, color, withDot, pulse) {
	return E('span', {
		'class': 'rxab-pill rxab-pill-solid',
		style: 'background:' + (color || '#64748b') + ';'
	}, [
		withDot ? E('span', { 'class': 'rxab-dot' + (pulse ? ' pulse' : '') }) : '',
		text
	]);
}

function softPill(text, color) {
	return E('span', {
		'class': 'rxab-pill rxab-pill-soft',
		style: 'color:' + color + ';background:' + color + '18;border-color:' + color + '44;'
	}, [ text ]);
}

function kpiBox(label, value, accent, sub, barPct, barColor) {
	var children = [
		E('div', { 'class': 'rxab-kpi-lbl' }, [ label ]),
		E('div', { 'class': 'rxab-kpi-val', style: accent ? ('color:' + accent + ';') : '' }, [ String(value) ])
	];
	if (sub) children.push(E('div', { 'class': 'rxab-kpi-sub' }, [ sub ]));
	if (barPct != null) {
		children.push(E('div', { 'class': 'rxab-mini-bar' }, [
			E('div', { style: 'width:' + Math.max(2, Math.min(100, barPct)) + '%;background:' + (barColor || accent || '#3b82f6') + ';' })
		]));
	}
	return E('div', {
		'class': 'rxab-kpi',
		style: accent ? ('--kpi-accent:' + accent + ';') : ''
	}, children);
}

function makeSwitch(checked, onChange, green) {
	var cb = E('input', { type: 'checkbox', checked: checked ? 'checked' : null });
	cb.addEventListener('change', function() { onChange(cb.checked); });
	return E('label', { 'class': 'rxab-switch' + (green ? ' sw-green' : '') }, [
		cb,
		E('span', { 'class': 'rxab-slider' })
	]);
}

function createAdblockContent(section) {
	var opt = section.option(form.DummyValue, '_adblock_ui');
	opt.rawhtml = true;
	opt.render = function() {
		injectAdblockStyles();
		var root = E('div', { 'class': 'rxab routex-adblock' });
		var state = {
			tab: 'overview',
			status: null,
			draft: null,
			checkResult: null,
			checkInput: '',
			allowText: '',
			blockText: '',
			listsDirty: false,
			stats: null,
			qlog: null,
			qFilter: 'all',
			qSearch: '',
			selectedDomain: null,
			selectedClient: null,
			autoRefreshStats: false,
			statsTimer: null,
			searchTimer: null,
			busy: false,
			pollTimer: null,
			pollInFlight: false,
			statsInFlight: false,
			hiddenJobId: null
		};

		function hasDraftChanges() {
			if (!state.status || !state.status.settings || !state.draft) return false;
			var s = state.status.settings;
			var d = state.draft;
			if (s.list !== d.list || !!s.tif !== !!d.tif || !!s.doh_block !== !!d.doh_block ||
				!!s.dot_block !== !!d.dot_block || !!s.dns_hijack !== !!d.dns_hijack ||
				!!s.auto_update !== !!d.auto_update) return true;
			var a1 = (s.tachyon_domains || []).slice().sort().join(',');
			var a2 = (d.tachyon_domains || []).slice().sort().join(',');
			if (a1 !== a2) return true;
			var b1 = (s.tachyon_ips || []).slice().sort().join(',');
			var b2 = (d.tachyon_ips || []).slice().sort().join(',');
			return b1 !== b2;
		}

		function isScreenVisible() {
			if (!root || !root.isConnected) return false;
			if (document.hidden || (document.visibilityState && document.visibilityState !== 'visible')) return false;
			if (root.closest && root.closest('[data-tab-active="false"]')) return false;
			return root.offsetParent !== null;
		}

		function updatePollingAttr() {
			root.setAttribute('data-rx-screen-polling', (state.statsTimer || state.pollTimer) ? '1' : '0');
		}

		function stopStatsTimer() {
			if (state.statsTimer) {
				window.clearInterval(state.statsTimer);
				state.statsTimer = null;
			}
			updatePollingAttr();
		}

		function syncStatsTimer() {
			stopStatsTimer();
			if (state.autoRefreshStats && state.tab === 'stats' && isScreenVisible()) {
				state.statsTimer = window.setInterval(function() {
					if (!isScreenVisible() || state.tab !== 'stats' || !state.autoRefreshStats) {
						stopStatsTimer();
						return;
					}
					var ae = document.activeElement;
					if (ae && root.contains(ae) && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA' || ae.tagName === 'SELECT'))
						return;
					loadStats();
				}, 5000);
			}
			updatePollingAttr();
		}

		function syncDraftFromStatus(st) {
			if (!st || !st.settings) return;
			var s = st.settings;
			state.draft = {
				enabled: !!s.enabled,
				list: s.list || 'pro',
				tif: !!s.tif,
				doh_block: !!s.doh_block,
				dot_block: !!s.dot_block,
				dns_hijack: !!s.dns_hijack,
				auto_update: !!s.auto_update,
				tachyon_domains: (s.tachyon_domains || []).slice(),
				tachyon_ips: (s.tachyon_ips || []).slice(),
				stats_enabled: !!s.stats_enabled,
				log_size: Number(s.log_size != null ? s.log_size : 2500)
			};
			if (!state.listsDirty) {
				state.allowText = st.allow_text != null ? st.allow_text : '';
				state.blockText = st.block_text != null ? st.block_text : '';
			}
		}

		function stopPoll() {
			if (state.pollTimer) {
				window.clearTimeout(state.pollTimer);
				state.pollTimer = null;
			}
			state.pollInFlight = false;
			state.pollStartedAt = 0;
			state.pollConsecutiveErrors = 0;
			updatePollingAttr();
		}

		function scheduleNextPoll() {
			if (state.pollTimer) {
				window.clearTimeout(state.pollTimer);
				state.pollTimer = null;
			}
			if (!isScreenVisible()) {
				updatePollingAttr();
				return;
			}
			if (!state.pollStartedAt)
				state.pollStartedAt = Date.now();
			if (Date.now() - state.pollStartedAt >= ADBLOCK_POLL_MAX_WAIT_MS) {
				stopPoll();
				renderAll();
				return;
			}
			state.pollTimer = window.setTimeout(function() {
				state.pollTimer = null;
				if (!isScreenVisible()) { stopPoll(); return; }
				if (state.pollInFlight) { scheduleNextPoll(); return; }
				state.pollInFlight = true;
				callRead({ action: 'job_status' }).then(function(res) {
					state.pollInFlight = false;
					if (!isScreenVisible()) { updatePollingAttr(); return; }
					if (!res || !res.success) {
						state.pollConsecutiveErrors = (state.pollConsecutiveErrors || 0) + 1;
						if (state.pollConsecutiveErrors >= ADBLOCK_POLL_MAX_ERRORS) {
							stopPoll();
							renderAll();
							return;
						}
						scheduleNextPoll();
						return;
					}
					state.pollConsecutiveErrors = 0;
					if (state.status) {
						state.status.job = res.job;
						if (res.now) state.status.now = res.now;
					}
					var j = res.job;
					if (!j || (j.status !== 'running' && j.status !== 'queued')) {
						stopPoll();
						loadStatus(false);
					} else {
						renderAll();
						scheduleNextPoll();
					}
				}).catch(function() {
					state.pollInFlight = false;
					state.pollConsecutiveErrors = (state.pollConsecutiveErrors || 0) + 1;
					if (!root.isConnected || state.pollConsecutiveErrors >= ADBLOCK_POLL_MAX_ERRORS) {
						stopPoll();
						return;
					}
					scheduleNextPoll();
				});
			}, 1000);
		}

		function ensurePollIfRunning() {
			var j = state.status && state.status.job;
			if (j && (j.status === 'running' || j.status === 'queued')) {
				if (!state.pollTimer && !state.pollInFlight)
					scheduleNextPoll();
			} else {
				stopPoll();
			}
		}

		function loadStatus(keepDraft) {
			return callRead({ action: 'status' }).then(function(res) {
				if (res && res.success) {
					state.status = res;
					if (!keepDraft || !state.draft) syncDraftFromStatus(res);
					ensurePollIfRunning();
				}
				renderAll();
			});
		}

		function loadStats() {
			if (state.statsInFlight) return Promise.resolve();
			state.statsInFlight = true;
			return callRead({
				action: 'stats_bundle',
				filter: state.qFilter,
				search: state.qSearch,
				limit: 150
			}).then(function(res) {
				state.statsInFlight = false;
				if (res && res.success) {
					if (res.stats) state.stats = res.stats;
					if (res.log) state.qlog = res.log;
				}
				renderAll();
			}).catch(function() {
				state.statsInFlight = false;
			});
		}

		function runApply(mode) {
			if (state.busy) return;
			state.busy = true;
			renderAll();
			var payload = {
				action: mode === 'force' ? 'update_now' : 'apply',
				force: mode === 'force',
				settings: Object.assign({}, state.draft, { enabled: true })
			};
			callWrite(payload).then(function(res) {
				state.busy = false;
				if (!res || !res.success) {
					ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Adblock apply failed'), 'error');
				}
				return loadStatus(false);
			}).catch(function(err) {
				state.busy = false;
				ui.addNotification(null, E('p', String(err)), 'error');
				renderAll();
			});
		}

		function runDisable() {
			if (state.busy) return;
			state.busy = true;
			renderAll();
			callWrite({ action: 'disable' }).then(function(res) {
				state.busy = false;
				if (res && res.success && res.status) {
					state.status = res.status;
					syncDraftFromStatus(res.status);
				} else {
					ui.addNotification(null, E('p', (res && res.error) || 'Failed to disable Adblock'), 'error');
				}
				renderAll();
			});
		}

		function renderNav() {
			var tabs = [
				{ id: 'overview', label: _('Overview'), icon: 'shield' },
				{ id: 'lists', label: _('Check & Lists'), icon: 'list' },
				{ id: 'devices', label: _('Bypass Devices'), icon: 'devices' },
				{ id: 'stats', label: _('Stats & Query Log'), icon: 'chart' }
			];
			var job = state.status && state.status.job;
			var running = job && (job.status === 'running' || job.status === 'queued');
			return E('div', { 'class': 'rxab-nav' }, [
				E('div', { 'class': 'rxab-tabs' }, tabs.map(function(t) {
					var active = state.tab === t.id;
					return E('button', {
						type: 'button',
						'class': 'rxab-tab' + (active ? ' is-active' : ''),
						click: function() {
							state.tab = t.id;
							syncStatsTimer();
							if (t.id === 'stats') loadStats();
							else if (t.id === 'devices') loadStatus(true);
							else renderAll();
						}
					}, [ svgIcon(t.icon), E('span', {}, [ t.label ]) ]);
				})),
				running ? pill(_('Updating...'), '#3b82f6', true, true) : ''
			]);
		}

		function renderOverview() {
			var st = state.status;
			var d = state.draft;
			var job = st.job;
			var running = job && (job.status === 'running' || job.status === 'queued');
			var active = st.settings.enabled && st.applied;
			var ramAvailMb = Math.round((st.ram_avail_kb || 0) / 1024);
			var ramTotalMb = Math.round((st.ram_total_kb || 0) / 1024);
			var ramUsedPct = ramTotalMb > 0 ? Math.round(((ramTotalMb - ramAvailMb) / ramTotalMb) * 100) : 0;

			var paused = !!st.paused;
			var pauseMin = Math.max(1, Math.ceil((st.pause_remaining || 0) / 60));
			var statusColor = running ? '#3b82f6' : (paused ? '#f59e0b' : (active ? '#10b981' : (st.settings.enabled ? '#f59e0b' : '#64748b')));
			var statusText = running ? _('Updating...') : (paused ? (_('Paused') + ' (' + pauseMin + 'm)') : (active ? _('Adblock Active') : (st.settings.enabled ? _('Not applied') : _('Disabled'))));
			var heroCls = 'rxab-hero ' + (running ? 'st-running' : (paused ? 'st-paused' : (active ? 'st-active' : '')));

			function runPause(mins) {
				if (state.busy) return;
				state.busy = true; renderAll();
				callWrite({ action: 'pause', minutes: mins }).then(function(res) {
					state.busy = false;
					if (res && res.success && res.status) { state.status = res.status; syncDraftFromStatus(res.status); }
					else ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Pause failed'), 'error');
					renderAll();
				}).catch(function(err) {
					state.busy = false;
					ui.addNotification(null, E('p', String(err)), 'error');
					loadStatus(true);
				});
			}

			function runResume() {
				if (state.busy) return;
				state.busy = true; renderAll();
				callWrite({ action: 'resume' }).then(function(res) {
					state.busy = false;
					if (res && res.success && res.status) {
						state.status = res.status;
						syncDraftFromStatus(res.status);
						renderAll();
					} else {
						loadStatus(false);
					}
				}).catch(function(err) {
					state.busy = false;
					ui.addNotification(null, E('p', String(err)), 'error');
					loadStatus(false);
				});
			}

			var chain = st.routex_chain || {};
			var chainPill = chain.dns_to_core
				? softPill('DNS → ' + (chain.engine || 'sing-box') + (chain.core_running ? '' : ' (off)'), chain.core_running ? '#0284c7' : '#d97706')
				: softPill('DNS → system', '#64748b');

			var emblemGrad = running
				? 'linear-gradient(135deg,#3b82f6,#6366f1)'
				: (paused ? 'linear-gradient(135deg,#f59e0b,#d97706)'
					: (active ? 'linear-gradient(135deg,#10b981,#059669)' : 'linear-gradient(135deg,#64748b,#475569)'));

			var btnDisabled = (state.busy || running) ? 'disabled' : null;
			var header = E('div', { 'class': heroCls }, [
				E('div', { 'class': 'rxab-hero-left' }, [
					E('div', { 'class': 'rxab-emblem', style: 'background:' + emblemGrad + ';' }, [
						svgIcon(active || running ? 'shield' : 'shieldOff')
					]),
					E('div', {}, [
						E('div', { 'class': 'rxab-hero-title' }, [
							E('span', {}, [ _('Adblock') ]),
							pill(statusText, statusColor, true, running || active)
						]),
						E('div', { 'class': 'rxab-hero-sub' }, [ _('DNS-level filtering integrated with RouteX') ]),
						E('div', { 'class': 'rxab-hero-pills' }, [
							chainPill,
							chain.proxy_ready ? softPill('Proxy DL', '#7c3aed') : '',
							st.lean_mode ? softPill(_('Lean mode'), '#d97706') : '',
							(st.dot_firewall && st.dot_firewall.active) ? softPill(_('DoT/DNS Guard') + ': ON', '#0284c7') : '',
							(st.ip_firewall && st.ip_firewall.live) ? softPill('IP Firewall: ' + fmtNum(st.ip_firewall.count), '#7c3aed') : ''
						])
					])
				]),
				E('div', { 'class': 'rxab-actions' }, [
					paused ? E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-primary',
						'data-rx-adblock-apply': 'top',
						disabled: btnDisabled,
						click: runResume
					}, [ '▶ ' + _('Resume Now') ]) : E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-primary',
						'data-rx-adblock-apply': 'top',
						disabled: btnDisabled,
						click: function() { runApply('apply'); }
					}, [ st.settings.enabled ? _('Apply Settings') : _('Enable & Apply') ]),
					(st.settings.enabled && !paused) ? E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-amber',
						disabled: btnDisabled,
						click: function() { runPause(5); }
					}, [ '⏸ ' + _('Pause 5m') ]) : '',
					(st.settings.enabled && !paused) ? E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-amber',
						disabled: btnDisabled,
						click: function() { runPause(15); }
					}, [ '⏸ ' + _('Pause 15m') ]) : '',
					st.settings.enabled ? E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-blue',
						disabled: btnDisabled,
						click: function() { runApply('force'); }
					}, [ '↻ ' + _('Update Now') ]) : '',
					st.settings.enabled ? E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-danger',
						disabled: btnDisabled,
						click: runDisable
					}, [ _('Disable') ]) : ''
				])
			]);

			var kpis = E('div', { 'class': 'rxab-kpi-grid' }, [
				kpiBox(_('Blocked domains'), fmtNum(st.count), active ? '#10b981' : '#64748b', (st.settings.list || 'pro').toUpperCase()),
				kpiBox(_('Protection level'), (st.settings.list || 'pro').toUpperCase(), '#3b82f6', (st.settings.tif ? '+ TIF ' : '') + (st.settings.doh_block ? '+ DoH' : '')),
				kpiBox(_('dnsmasq RAM'), fmtMb(st.dns_rss_kb), '#0ea5e9', _('Adblock Active')),
				kpiBox(_('Free RAM'), ramAvailMb + ' MB', ramAvailMb < 40 ? '#f59e0b' : '#10b981', '/ ' + ramTotalMb + ' MB', ramUsedPct, ramAvailMb < 40 ? '#f59e0b' : '#3b82f6'),
				kpiBox(_('IP Firewall drops'), st.ip_firewall && st.ip_firewall.live ? fmtNum(st.ip_firewall.hits) : '—', '#8b5cf6', st.ip_firewall && st.ip_firewall.live ? fmtNum(st.ip_firewall.count) + ' IP' : _('Off')),
				kpiBox(_('Last update'), st.updated ? fmtTime(st.updated) : _('Never'), '#64748b')
			]);

			var errBanner = st.last_error ? E('div', { 'class': 'rxab-banner rxab-banner-err' }, [
				E('span', {}, [ '⚠ ' + st.last_error ])
			]) : '';

			var pauseBanner = paused ? E('div', { 'class': 'rxab-banner rxab-banner-warn' }, [
				E('span', {}, [ '⏸ ' + _('Adblock is temporarily paused (auto-resumes in %d min)').replace('%d', String(pauseMin)) ]),
				E('button', { type: 'button', 'class': 'rxab-btn rxab-btn-primary rxab-btn-sm', click: runResume }, [ _('Resume Now') ])
			]) : '';

			var dirtyBanner = (!running && hasDraftChanges()) ? E('div', { 'class': 'rxab-banner rxab-banner-warn' }, [
				E('span', {}, [ '● ' + _('Unsaved changes — click Apply Settings to activate') ]),
				E('button', { type: 'button', 'class': 'rxab-btn rxab-btn-primary rxab-btn-sm', click: function() { runApply('apply'); } }, [ _('Apply Settings') ])
			]) : '';

			var quickPills = E('div', { 'class': 'rxab-quickbar' }, [
				E('button', {
					type: 'button',
					'class': 'rxab-chip',
					click: function() { state.tab = 'devices'; loadStatus(true); }
				}, [ svgIcon('devices'), _('Bypass') + ': ' + ((st.free && st.free.free) ? st.free.free.length : 0) ]),
				E('button', {
					type: 'button',
					'class': 'rxab-chip',
					click: function() { state.tab = 'stats'; syncStatsTimer(); loadStats(); }
				}, [ svgIcon('chart'), _('Stats') + ': ' + (st.settings.stats_enabled ? _('Adblock Active') : _('Off')) ])
			]);

			// Protection level cards
			var ramHints = { light: '~9 MB', multi: '~15 MB', pro: '~19 MB', proplus: '~28 MB', ultimate: '~38 MB' };
			var levels = (st.catalog && st.catalog.levels) || [];
			var levelGrid = E('div', { 'class': 'rxab-levels' }, levels.map(function(lv) {
				var sel = d.list === lv.id;
				var isRec = (st.recommended_list || 'pro') === lv.id;
				var lowRam = ramTotalMb > 0 && ramTotalMb < lv.min_ram_mb;
				return E('div', {
					'class': 'rxab-level' + (sel ? ' is-selected' : ''),
					click: function() { d.list = lv.id; renderAll(); }
				}, [
					E('div', { 'class': 'rxab-level-top' }, [
						E('div', { 'class': 'rxab-level-head' }, [
							E('span', { 'class': 'rxab-radio' }),
							E('span', {}, [ lv.title ])
						]),
						isRec ? pill(_('Recommended'), '#10b981') : ''
					]),
					E('div', { 'class': 'rxab-level-desc' }, [ isRuLocale() ? lv.desc_ru : lv.desc_en ]),
					E('div', { 'class': 'rxab-level-meta' }, [
						E('span', { 'class': 'rxab-tag' }, [ lv.est_domains ]),
						ramHints[lv.id] ? E('span', { 'class': 'rxab-tag' }, [ 'RAM ' + ramHints[lv.id] ]) : ''
					]),
					lowRam ? E('div', { style: 'font-size:11px;color:#d97706;font-weight:600;' }, [ '⚠ ' + _('Low RAM warning') + ' (≥' + lv.min_ram_mb + ' MB)' ]) : ''
				]);
			}));

			function toggleRow(label, sub, checked, onChange) {
				return E('div', {
					'class': 'rxab-toggle-row',
					click: function(ev) {
						if (ev.target.tagName === 'INPUT' || ev.target.closest('.rxab-switch')) return;
						onChange(!checked);
						renderAll();
					}
				}, [
					E('div', { 'class': 'rxab-toggle-text' }, [
						E('span', { style: 'font-weight:500;' }, [ label ]),
						sub ? E('span', { 'class': 'rxab-toggle-sub' }, [ sub ]) : ''
					]),
					makeSwitch(checked, function(v) { onChange(v); renderAll(); })
				]);
			}

			var extraBox = E('div', { 'class': 'rxab-card' }, [
				E('div', { 'class': 'rxab-card-title' }, [
					E('span', { 'class': 'rxab-card-title-left' }, [ svgIcon('lock'), _('Additional Protection') ])
				]),
				E('div', { 'class': 'rxab-toggle-list' }, [
					toggleRow(_('Phishing & Malware (HaGeZi TIF mini)'), null, d.tif, function(v) { d.tif = v; }),
					toggleRow(_('Block third-party DoH servers (DNS list)'), null, d.doh_block, function(v) { d.doh_block = v; }),
					toggleRow(_('Block DoT port 853 (nftables)'), (d.doh_block || d.dot_block) ? ('⚠ ' + _('Private DNS note')) : null, d.dot_block, function(v) { d.dot_block = v; }),
					toggleRow(_('Intercept LAN DNS port 53 (nftables)'), null, d.dns_hijack, function(v) { d.dns_hijack = v; }),
					toggleRow(_('Daily automatic list update (04:xx)'), null, d.auto_update, function(v) { d.auto_update = v; })
				])
			]);

			function toggleArrayItem(arr, id, on) {
				var idx = arr.indexOf(id);
				if (on && idx < 0) arr.push(id);
				else if (!on && idx >= 0) arr.splice(idx, 1);
			}

			var tDom = (st.catalog && st.catalog.tachyon_domains) || [];
			var tIp = (st.catalog && st.catalog.tachyon_ips) || [];

			var tachyonBox = E('div', { 'class': 'rxab-grid-2' }, [
				E('div', { 'class': 'rxab-card' }, [
					E('div', { 'class': 'rxab-card-title' }, [
						E('span', { 'class': 'rxab-card-title-left' }, [ svgIcon('globe'), _('Thematic Domain Lists (Tachyon)') ])
					]),
					E('div', { 'class': 'rxab-toggle-list' }, tDom.map(function(it) {
						return toggleRow(it.title, isRuLocale() ? it.desc_ru : '', d.tachyon_domains.indexOf(it.id) >= 0, function(v) {
							toggleArrayItem(d.tachyon_domains, it.id, v);
						});
					}))
				]),
				E('div', { 'class': 'rxab-card' }, [
					E('div', { 'class': 'rxab-card-title' }, [
						E('span', { 'class': 'rxab-card-title-left' }, [ svgIcon('flame'), _('Dangerous IP Firewall Lists (Tachyon -> nftables)') ])
					]),
					E('div', { 'class': 'rxab-toggle-list' }, tIp.map(function(it) {
						return toggleRow(it.title, isRuLocale() ? it.desc_ru : '', d.tachyon_ips.indexOf(it.id) >= 0, function(v) {
							toggleArrayItem(d.tachyon_ips, it.id, v);
						});
					}))
				])
			]);

			var elapsedSec = (job && job.started_at)
				? Math.max(0, (running ? (st.now || Math.floor(Date.now() / 1000)) : (job.finished_at || job.updated_at || job.started_at)) - job.started_at)
				: 0;
			var showLog = job && job.logs && job.logs.length > 0 && (running || state.hiddenJobId !== job.id);
			var logBody = showLog ? E('div', { 'class': 'rxab-log-body' }, job.logs.map(function(line) {
				var cls = '';
				if (line.indexOf('✓') >= 0) cls = 'rxab-log-line-ok';
				else if (line.indexOf('ОШИБКА') >= 0 || line.indexOf('ERROR') >= 0) cls = 'rxab-log-line-err';
				else if (line.indexOf('!') >= 0) cls = 'rxab-log-line-warn';
				return E('div', { 'class': cls }, [ line ]);
			})) : null;
			if (logBody) {
				window.setTimeout(function() { try { logBody.scrollTop = logBody.scrollHeight; } catch (e) {} }, 0);
			}
			var logBox = logBody ? E('div', { 'class': 'rxab-log-wrap' }, [
				E('div', { 'class': 'rxab-log-head' }, [
					E('span', {}, [ _('Operation Log') + (elapsedSec > 0 ? ' · ' + elapsedSec + 's' : '') ]),
					E('div', { style: 'display:flex;align-items:center;gap:8px;' }, [
						pill(job.status, job.status === 'done' ? '#10b981' : (job.status === 'failed' ? '#ef4444' : '#3b82f6'), running, running),
						!running ? E('button', {
							type: 'button',
							style: 'background:transparent;border:1px solid rgba(148,163,184,.35);color:#cbd5e1;border-radius:6px;padding:1px 7px;font-size:11px;cursor:pointer;',
							click: function() { state.hiddenJobId = job.id; renderAll(); }
						}, [ '✕' ]) : ''
					])
				]),
				running ? E('div', { 'class': 'rxab-log-progress' }) : '',
				logBody
			]) : '';

			var srcRows = [];
			Object.keys(st.sources || {}).forEach(function(id) {
				var info = st.sources[id] || {};
				srcRows.push(E('tr', {}, [
					E('td', { style: 'font-family:monospace;font-weight:600;' }, [ id ]),
					E('td', {}, [ fmtNum(info.count) ]),
					E('td', {}, [ info.version || '—' ]),
					E('td', { style: 'opacity:.8;' }, [ fmtTime(info.updated) ])
				]));
			});
			Object.keys(st.ip_sources || {}).forEach(function(id) {
				var info = st.ip_sources[id] || {};
				srcRows.push(E('tr', {}, [
					E('td', { style: 'font-family:monospace;font-weight:600;' }, [ 'ip:' + id ]),
					E('td', {}, [ fmtNum(info.count) ]),
					E('td', {}, [ softPill('IPv4 CIDR', '#7c3aed') ]),
					E('td', { style: 'opacity:.8;' }, [ fmtTime(info.updated) ])
				]));
			});
			var sourcesDetails = srcRows.length ? E('details', { 'class': 'rxab-card rxab-details' }, [
				E('summary', {}, [ _('Downloaded Lists & Versions') + ' (' + srcRows.length + ')' ]),
				E('div', { style: 'overflow-x:auto;margin-top:12px;' }, [
					E('table', { 'class': 'rxab-table' }, [
						E('thead', {}, [
							E('tr', {}, [
								E('th', {}, [ _('List') ]),
								E('th', {}, [ _('Entries') ]),
								E('th', {}, [ _('Version') ]),
								E('th', {}, [ _('Updated') ])
							])
						]),
						E('tbody', {}, srcRows)
					])
				])
			]) : '';

			var bottomActions = E('div', {
				'class': 'rxab-card rxab-footer-actions',
				style: 'display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:12px;'
			}, [
				E('span', { style: 'font-size:12px;opacity:.75;' }, [
					(!running && hasDraftChanges())
						? ('● ' + _('Unsaved changes — click Apply Settings to activate'))
						: (running ? _('Operation in progress…') : '')
				]),
				E('div', { 'class': 'rxab-actions' }, [
					paused ? E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-primary',
						'data-rx-adblock-apply': 'bottom',
						disabled: btnDisabled,
						click: runResume
					}, [ '▶ ' + _('Resume Now') ]) : E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-primary',
						'data-rx-adblock-apply': 'bottom',
						disabled: btnDisabled,
						click: function() { runApply('apply'); }
					}, [ st.settings.enabled ? _('Apply Settings') : _('Enable & Apply') ])
				])
			]);

			return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [
				header,
				pauseBanner,
				dirtyBanner,
				errBanner,
				logBox,
				kpis,
				quickPills,
				E('div', { 'class': 'rxab-card' }, [
					E('div', { 'class': 'rxab-card-title' }, [
						E('span', { 'class': 'rxab-card-title-left' }, [ svgIcon('layers'), _('Protection Strictness (HaGeZi)') ])
					]),
					levelGrid
				]),
				extraBox,
				tachyonBox,
				sourcesDetails,
				bottomActions
			]);
		}

		function quickDomainAction(action, domain, onDone) {
			callWrite({ action: action, domain: domain }).then(function(res) {
				if (res && res.success) {
					ui.addNotification(null, E('p', domain + ': ' + (action === 'quick_allow' ? _('Allowed') : _('Blocked'))), 'info');
					state.listsDirty = false;
					loadStatus(true).then(function() { if (onDone) onDone(); });
				} else {
					ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Failed'), 'error');
				}
			});
		}

		function renderLists() {
			var inp = E('input', {
				type: 'text',
				'class': 'rxab-input',
				value: state.checkInput,
				placeholder: _('Enter domain (e.g. doubleclick.net)'),
				style: 'flex:1;min-width:220px;'
			});
			inp.addEventListener('input', function() { state.checkInput = inp.value; });

			function doCheck() {
				var q = (inp.value || '').trim();
				if (!q) return;
				callRead({ action: 'check_domain', domain: q }).then(function(res) {
					state.checkResult = res;
					renderAll();
				});
			}
			inp.addEventListener('keydown', function(ev) { if (ev.key === 'Enter') doCheck(); });

			var resView = '';
			if (state.checkResult) {
				var r = state.checkResult;
				if (!r.success) {
					resView = E('div', { 'class': 'rxab-banner rxab-banner-err', style: 'margin-top:12px;' }, [ r.message || r.error ]);
				} else {
					var col = r.state === 'blocked' ? '#ef4444' : (r.state === 'allowed' ? '#10b981' : '#64748b');
					var lbl = r.state === 'blocked' ? _('Blocked') : (r.state === 'allowed' ? _('Allowed') : (r.state === 'off' ? _('Adblock is off') : _('Not listed')));
					var details = [];
					if (r.source) details.push(r.source + (r.matched_rule ? ' (' + r.matched_rule + ')' : ''));
					if (r.allow_rule) details.push('whitelist: ' + r.allow_rule + (r.builtin_allow ? ' [built-in]' : ''));
					resView = E('div', {
						'class': 'rxab-banner',
						style: 'margin-top:12px;background:' + col + '14;border-color:' + col + '44;'
					}, [
						E('div', { style: 'display:flex;align-items:center;gap:10px;flex-wrap:wrap;' }, [
							E('strong', { style: 'font-family:monospace;font-size:13.5px;' }, [ r.domain ]),
							pill(lbl, col, true),
							details.length ? E('span', { style: 'font-size:12px;opacity:.82;' }, [ details.join(' • ') ]) : ''
						]),
						r.state !== 'off' ? E('div', { style: 'display:flex;gap:8px;' }, [
							r.state === 'blocked' ? E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-primary rxab-btn-sm',
								click: function() { quickDomainAction('quick_allow', r.domain, doCheck); }
							}, [ _('Unblock') ]) : E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-danger rxab-btn-sm',
								click: function() { quickDomainAction('quick_block', r.domain, doCheck); }
							}, [ _('Block') ])
						]) : ''
					]);
				}
			}

			function countDomains(txt) {
				return String(txt || '').split(/\r?\n/).filter(function(l) {
					l = l.replace(/#.*$/, '').trim();
					return l.length >= 3 && l.indexOf('.') > 0;
				}).length;
			}

			var allowCountEl = E('span', { 'class': 'rxab-tag' }, [ String(countDomains(state.allowText)) ]);
			var blockCountEl = E('span', { 'class': 'rxab-tag' }, [ String(countDomains(state.blockText)) ]);
			var saveListsBtn = E('button', {
				type: 'button',
				'class': 'rxab-btn rxab-btn-primary',
				click: function() {
					if ((state.allowText || '').length + (state.blockText || '').length > 58000) {
						ui.addNotification(null, E('p', isRuLocale() ? 'Суммарный размер белого и чёрного списков превышает лимит 58 КБ.' : 'Combined whitelist and blacklist exceed 58 KB limit.'), 'error');
						return;
					}
					callWrite({ action: 'save_lists', allow_text: state.allowText, block_text: state.blockText }).then(function(res) {
						if (res && res.success) {
							state.listsDirty = false;
							ui.addNotification(null, E('p', (res.message || (_('Save & Rebuild') + ': OK')) + (res.count ? ' (' + fmtNum(res.count) + ')' : '')), 'info');
							loadStatus(true);
						} else {
							ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Save failed'), 'error');
						}
					});
				}
			}, [ _('Save & Rebuild') + (state.listsDirty ? ' *' : '') ]);

			var allowTa = E('textarea', { rows: 10, 'class': 'rxab-textarea', placeholder: _('One domain per line; # for comments; URLs are auto-cleaned') }, [ state.allowText ]);
			allowTa.addEventListener('input', function() {
				state.allowText = allowTa.value;
				state.listsDirty = true;
				allowCountEl.textContent = String(countDomains(state.allowText));
				saveListsBtn.textContent = _('Save & Rebuild') + ' *';
			});

			var blockTa = E('textarea', { rows: 10, 'class': 'rxab-textarea', placeholder: _('One domain per line; # for comments; URLs are auto-cleaned') }, [ state.blockText ]);
			blockTa.addEventListener('input', function() {
				state.blockText = blockTa.value;
				state.listsDirty = true;
				blockCountEl.textContent = String(countDomains(state.blockText));
				saveListsBtn.textContent = _('Save & Rebuild') + ' *';
			});

			var quickChips = ['pagead2.googlesyndication.com', 'an.yandex.ru', 'yabs.yandex.ru', 'dns.google'].map(function(dom) {
				return E('button', {
					type: 'button',
					'class': 'rxab-chip',
					style: 'font-family:monospace;font-size:11.5px;padding:3px 10px;',
					click: function() { state.checkInput = dom; inp.value = dom; doCheck(); }
				}, [ dom ]);
			});

			return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [
				E('div', { 'class': 'rxab-card' }, [
					E('div', { 'class': 'rxab-card-title' }, [
						E('span', { 'class': 'rxab-card-title-left' }, [ svgIcon('search'), _('Check Domain') ])
					]),
					E('div', { style: 'display:flex;gap:8px;flex-wrap:wrap;' }, [
						inp,
						E('button', { type: 'button', 'class': 'rxab-btn rxab-btn-blue', click: doCheck }, [ _('Check') ])
					]),
					E('div', { style: 'display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin-top:10px;' }, [
						E('span', { style: 'font-size:11.5px;opacity:.7;' }, [ _('Quick test') + ':' ])
					].concat(quickChips)),
					resView
				]),
				E('div', { 'class': 'rxab-grid-2' }, [
					E('div', { 'class': 'rxab-card' }, [
						E('div', { 'class': 'rxab-card-title' }, [
							E('span', { 'class': 'rxab-card-title-left' }, [ _('Whitelist (Never Blocked)'), allowCountEl ]),
							E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-xs',
								click: function() {
									if (!window.confirm(_('Reset whitelist to Russian defaults?'))) return;
									callWrite({ action: 'reset_allow_default' }).then(function(res) {
										if (res && res.success) {
											state.allowText = res.allow_text || '';
											state.listsDirty = false;
											loadStatus(true);
										}
									});
								}
							}, [ _('Reset RU Defaults') ])
						]),
						allowTa
					]),
					E('div', { 'class': 'rxab-card' }, [
						E('div', { 'class': 'rxab-card-title' }, [
							E('span', { 'class': 'rxab-card-title-left' }, [ _('Blacklist (Always Blocked)'), blockCountEl ])
						]),
						blockTa
					])
				]),
				E('div', { 'class': 'rxab-card', style: 'display:flex;flex-wrap:wrap;gap:10px;justify-content:space-between;align-items:center;padding:12px 16px;' }, [
					E('div', { style: 'display:flex;flex-wrap:wrap;gap:8px;' }, [
						E('button', {
							type: 'button',
							'class': 'rxab-btn rxab-btn-sm',
							click: function() {
								function cleanText(txt) {
									var seen = {};
									var comments = [];
									var doms = [];
									String(txt || '').split(/\r?\n/).forEach(function(line) {
										var t = line.trim();
										if (!t) return;
										if (t.charAt(0) === '#') { comments.push(t); return; }
										var d = t.replace(/\s*#.*$/, '').trim().toLowerCase()
											.replace(/^[a-z][a-z0-9+.-]*:\/\//, '').replace(/[\/?#].*$/, '')
											.replace(/:\d+$/, '').replace(/^\*+\./, '').replace(/^\.+|\.+$/g, '');
										if (d.length >= 3 && d.indexOf('.') > 0 && !seen[d]) {
											seen[d] = true;
											doms.push(d);
										}
									});
									doms.sort();
									return comments.concat(doms).join('\n') + (comments.length || doms.length ? '\n' : '');
								}
								state.allowText = cleanText(state.allowText);
								state.blockText = cleanText(state.blockText);
								state.listsDirty = true;
								renderAll();
							}
						}, [ '✨ ' + _('Clean & Sort') ]),
						E('button', {
							type: 'button',
							'class': 'rxab-btn rxab-btn-sm',
							click: function() {
								callRead({ action: 'export_config' }).then(function(res) {
									if (!res || !res.success || !res.bundle) return;
									var blob = new Blob([ JSON.stringify(res.bundle, null, 2) ], { type: 'application/json' });
									var url = URL.createObjectURL(blob);
									var a = E('a', { href: url, download: 'routex-adblock-config.json' });
									document.body.appendChild(a);
									a.click();
									document.body.removeChild(a);
									URL.revokeObjectURL(url);
								});
							}
						}, [ '⬇ ' + _('Export JSON') ]),
						E('button', {
							type: 'button',
							'class': 'rxab-btn rxab-btn-sm',
							click: function() {
								var fi = E('input', { type: 'file', accept: '.json,application/json', style: 'display:none;' });
								fi.addEventListener('change', function() {
									var file = fi.files && fi.files[0];
									if (!file) return;
									var reader = new FileReader();
									reader.onload = function() {
										try {
											var bundle = JSON.parse(String(reader.result || '{}'));
											callWrite({ action: 'import_config', bundle: bundle }).then(function(res) {
												if (res && res.success) {
													state.listsDirty = false;
													ui.addNotification(null, E('p', _('Configuration imported successfully')), 'info');
													loadStatus(false);
												} else {
													ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Import failed'), 'error');
												}
											});
										} catch (e) {
											ui.addNotification(null, E('p', 'Invalid JSON: ' + e.message), 'error');
										}
									};
									reader.readAsText(file);
								});
								document.body.appendChild(fi);
								fi.click();
								document.body.removeChild(fi);
							}
						}, [ '⬆ ' + _('Import JSON') ])
					]),
					saveListsBtn
				]),
				(state.status && state.status.builtin_hosts && state.status.builtin_hosts.length) ? E('details', { 'class': 'rxab-card rxab-details' }, [
					E('summary', {}, [ _('Built-in RouteX Exclusions') + ' (' + state.status.builtin_hosts.length + ')' ]),
					E('div', { style: 'margin-top:10px;display:flex;flex-wrap:wrap;gap:6px;' }, state.status.builtin_hosts.map(function(h) {
						return E('span', { 'class': 'rxab-tag' }, [ h ]);
					}))
				]) : ''
			]);
		}

		function renderDevices() {
			var free = (state.status && state.status.free) || { running: false, devices: [], free: [] };
			var macInp = E('input', { type: 'text', 'class': 'rxab-input', placeholder: 'aa:bb:cc:dd:ee:ff', style: 'width:190px;font-family:monospace;' });
			var nameInp = E('input', { type: 'text', 'class': 'rxab-input', placeholder: _('Device'), style: 'width:190px;' });

			function toggleDev(mac, name, bypassed) {
				callWrite({ action: 'free_toggle', mac: mac, name: name, bypassed: bypassed }).then(function(res) {
					if (res && res.success) {
						state.status.free = res.free;
						renderAll();
					} else {
						ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Failed'), 'error');
					}
				});
			}

			var srcColors = { dhcp: '#0284c7', static: '#7c3aed', arp: '#64748b', saved: '#d97706' };
			var rows = (free.devices || []).map(function(dev) {
				return E('tr', {}, [
					E('td', { style: 'font-weight:600;' }, [ dev.name || '—' ]),
					E('td', { style: 'font-family:monospace;' }, [ dev.ip || '—' ]),
					E('td', { style: 'font-family:monospace;opacity:.88;' }, [ dev.mac ]),
					E('td', {}, [ softPill(dev.source || '—', srcColors[dev.source] || '#64748b') ]),
					E('td', {}, [ makeSwitch(!!dev.bypassed, function(v) { toggleDev(dev.mac, dev.name, v); }, true) ])
				]);
			});

			var offHint = !(state.status && state.status.settings && state.status.settings.enabled) ? E('div', { 'class': 'rxab-banner rxab-banner-info' }, [
				E('span', {}, [ 'ℹ ' + _('Bypass rules will activate automatically when Adblock is enabled.') ])
			]) : '';

			return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [
				E('div', { 'class': 'rxab-card', style: 'display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;' }, [
					E('div', { style: 'display:flex;align-items:center;gap:10px;flex-wrap:wrap;' }, [
						svgIcon('devices'),
						E('strong', { style: 'font-size:14.5px;' }, [ _('Bypass DNS Service') ]),
						pill(free.running ? _('Running') + ' (:' + (free.port || 53535) + ')' : _('Stopped'), free.running ? '#10b981' : '#64748b', true, free.running),
						softPill(String((free.free || []).length), '#3b82f6')
					]),
					E('button', { type: 'button', 'class': 'rxab-btn rxab-btn-sm', click: function() { loadStatus(true); } }, [ '↻ ' + _('Refresh') ])
				]),
				offHint,
				E('div', { 'class': 'rxab-card' }, [
					E('div', { style: 'display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:14px;' }, [
						E('span', { style: 'font-size:13px;font-weight:600;' }, [ _('Add MAC manually') + ':' ]),
						macInp,
						nameInp,
						E('button', {
							type: 'button',
							'class': 'rxab-btn rxab-btn-blue rxab-btn-sm',
							click: function() { toggleDev(macInp.value, nameInp.value, true); }
						}, [ '+ ' + _('Add') ])
					]),
					E('div', { style: 'overflow-x:auto;' }, [
						E('table', { 'class': 'rxab-table' }, [
							E('thead', {}, [
								E('tr', {}, [
									E('th', {}, [ _('Device') ]),
									E('th', {}, [ _('IP Address') ]),
									E('th', {}, [ _('MAC Address') ]),
									E('th', {}, [ _('Source') ]),
									E('th', {}, [ _('Bypass Adblock') ])
								])
							]),
							E('tbody', {}, rows.length ? rows : [ E('tr', {}, [ E('td', { colspan: 5, style: 'opacity:.65;text-align:center;padding:18px;' }, [ _('No data yet') ]) ]) ])
						])
					])
				])
			]);
		}

		function renderStats() {
			var st = state.status;
			var stats = state.stats || { enabled: st.settings.stats_enabled, total: 0, blocked: 0, blocked_pct: 0, clients_count: 0, top_blocked: [], top_clients: [] };
			var qlog = state.qlog || { items: [] };

			var selSize = E('select', { 'class': 'rxab-select' }, [
				E('option', { value: '0', selected: st.settings.log_size === 0 ? 'selected' : null }, [ _('Off') ]),
				E('option', { value: '800', selected: st.settings.log_size === 800 ? 'selected' : null }, [ _('Small (800)') ]),
				E('option', { value: '2500', selected: st.settings.log_size === 2500 ? 'selected' : null }, [ _('Medium (2500)') ]),
				E('option', { value: '8000', selected: st.settings.log_size === 8000 ? 'selected' : null }, [ _('Large (8000)') ])
			]);

			function saveStatsCfg(enabledVal) {
				var en = enabledVal != null ? enabledVal : !!st.settings.stats_enabled;
				callWrite({ action: 'stats_config', enabled: en, log_size: Number(selSize.value) }).then(function(res) {
					if (res && res.success) {
						state.status.settings = res.settings;
						state.stats = res.stats;
						loadStats();
					} else {
						ui.addNotification(null, E('p', (res && (res.message || res.error)) || 'Stats config failed'), 'error');
						loadStatus(true);
					}
				});
			}
			selSize.addEventListener('change', function() { saveStatsCfg(null); });

			var controls = E('div', { 'class': 'rxab-card', style: 'display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;' }, [
				E('div', { style: 'display:flex;flex-wrap:wrap;align-items:center;gap:16px;' }, [
					E('div', { style: 'display:flex;align-items:center;gap:10px;font-weight:600;font-size:13.5px;' }, [
						makeSwitch(!!st.settings.stats_enabled, function(v) { saveStatsCfg(v); }, true),
						E('span', {}, [ _('Enable DNS Statistics & Query Log') ])
					]),
					E('label', { style: 'display:flex;align-items:center;gap:8px;font-size:12.5px;' }, [ _('Query Log Size (RAM)') + ':', selSize ]),
					E('div', { style: 'display:flex;align-items:center;gap:8px;font-size:12.5px;' }, [
						makeSwitch(!!state.autoRefreshStats, function(v) { state.autoRefreshStats = v; syncStatsTimer(); }),
						E('span', {}, [ _('Auto-refresh (5s)') ])
					])
				]),
				E('div', { style: 'display:flex;gap:8px;' }, [
					E('button', { type: 'button', 'class': 'rxab-btn rxab-btn-blue rxab-btn-sm', click: loadStats }, [ '↻ ' + _('Refresh') ]),
					E('button', {
						type: 'button',
						'class': 'rxab-btn rxab-btn-danger rxab-btn-sm',
						click: function() {
							if (!window.confirm(_('Reset all collected statistics and query log?'))) return;
							state.selectedDomain = null;
							state.selectedClient = null;
							callWrite({ action: 'stats_reset' }).then(loadStats);
						}
					}, [ _('Reset Stats') ])
				])
			]);

			var pct = Math.max(0, Math.min(100, Number(stats.blocked_pct || 0)));
			var ratioBar = stats.total > 0 ? E('div', { 'class': 'rxab-card', style: 'padding:12px 16px;' }, [
				E('div', { style: 'display:flex;justify-content:space-between;font-size:12.5px;margin-bottom:8px;font-weight:600;' }, [
					E('span', { style: 'color:#ef4444;' }, [ '● ' + _('Blocked') + ': ' + fmtNum(stats.blocked) + ' (' + pct + '%)' ]),
					E('span', { style: 'color:#10b981;' }, [ '● ' + _('Allowed') + ': ' + fmtNum(stats.allowed) + ' (' + (100 - pct).toFixed(1) + '%)' ])
				]),
				E('div', { style: 'height:10px;border-radius:999px;overflow:hidden;background:linear-gradient(90deg,#10b981,#34d399);display:flex;' }, [
					E('div', { style: 'width:' + pct + '%;background:linear-gradient(90deg,#ef4444,#f87171);transition:width .35s ease;' })
				])
			]) : '';

			var kpis = E('div', { 'class': 'rxab-kpi-grid' }, [
				kpiBox(_('Total Queries'), fmtNum(stats.total), '#3b82f6'),
				kpiBox(_('Blocked Queries'), fmtNum(stats.blocked), '#ef4444'),
				kpiBox(_('Block Rate'), (stats.blocked_pct || 0) + '%', '#f59e0b'),
				kpiBox(_('Active Clients'), fmtNum(stats.clients_count), '#0ea5e9'),
				kpiBox(_('IP Firewall drops'), stats.ip_firewall && stats.ip_firewall.live ? fmtNum(stats.ip_firewall.hits) : '—', '#8b5cf6')
			]);

			var topBlockedList = (stats.top_blocked || []).slice(0, 15);
			var maxDomCnt = topBlockedList.length ? Math.max(1, topBlockedList[0].count || 1) : 1;
			var topDomRows = topBlockedList.map(function(item) {
				var expanded = state.selectedDomain === item.domain;
				var wPct = Math.max(4, Math.round(((item.count || 0) / maxDomCnt) * 100));
				return E('div', { 'class': 'rxab-rank-item' }, [
					E('div', { 'class': 'rxab-rank-fill', style: 'width:' + wPct + '%;background:#ef4444;' }),
					E('div', { 'class': 'rxab-rank-row' }, [
						E('span', {
							style: 'cursor:pointer;font-family:monospace;font-size:12px;word-break:break-all;font-weight:500;',
							click: function() { state.selectedDomain = expanded ? null : item.domain; renderAll(); }
						}, [ item.domain ]),
						E('div', { style: 'display:flex;align-items:center;gap:6px;flex-shrink:0;' }, [
							pill(fmtNum(item.count), '#ef4444'),
							E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-xs',
								click: function() { quickDomainAction('quick_allow', item.domain, loadStats); }
							}, [ _('Unblock') ])
						])
					]),
					expanded && item.clients && item.clients.length ? E('div', { style: 'position:relative;margin-top:6px;padding-left:10px;font-size:11px;opacity:.85;' }, item.clients.map(function(c) {
						return E('div', {}, [ '↳ ' + (c.name || c.ip) + ': ' + fmtNum(c.count) ]);
					})) : ''
				]);
			});

			var topClientsList = (stats.top_clients || []).slice(0, 15);
			var maxCliCnt = topClientsList.length ? Math.max(1, topClientsList[0].total || 1) : 1;
			var topCliRows = topClientsList.map(function(cli) {
				var expanded = state.selectedClient === cli.key;
				var wPct = Math.max(4, Math.round(((cli.total || 0) / maxCliCnt) * 100));
				return E('div', { 'class': 'rxab-rank-item' }, [
					E('div', { 'class': 'rxab-rank-fill', style: 'width:' + wPct + '%;background:#3b82f6;' }),
					E('div', {
						'class': 'rxab-rank-row',
						style: 'cursor:pointer;',
						click: function() { state.selectedClient = expanded ? null : cli.key; renderAll(); }
					}, [
						E('div', {}, [
							E('strong', { style: 'font-size:13px;' }, [ cli.name || cli.ip ]),
							cli.ip && cli.name !== cli.ip ? E('span', { style: 'font-size:11px;opacity:.7;margin-left:6px;font-family:monospace;' }, [ cli.ip ]) : ''
						]),
						E('div', { style: 'display:flex;align-items:center;gap:6px;flex-shrink:0;' }, [
							pill(fmtNum(cli.blocked), '#ef4444'),
							pill(fmtNum(cli.total), '#64748b'),
							E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-xs',
								click: function(ev) {
									ev.stopPropagation();
									state.qSearch = cli.ip || cli.name || '';
									loadStats();
								}
							}, [ _('Log') ])
						])
					]),
					expanded && cli.top_blocked && cli.top_blocked.length ? E('div', { style: 'position:relative;margin-top:6px;padding-left:10px;font-size:11px;opacity:.85;font-family:monospace;' }, cli.top_blocked.map(function(d) {
						return E('div', {}, [ '↳ ' + d.domain + ' (' + fmtNum(d.count) + ')' ]);
					})) : ''
				]);
			});

			// Query Log filters + table
			var searchInp = E('input', {
				type: 'text',
				'class': 'rxab-input',
				value: state.qSearch,
				placeholder: _('Search domain, device or IP...'),
				style: 'flex:1;min-width:190px;'
			});
			searchInp.addEventListener('input', function() {
				state.qSearch = searchInp.value;
				if (state.searchTimer) window.clearTimeout(state.searchTimer);
				state.searchTimer = window.setTimeout(function() {
					callRead({ action: 'query_log', filter: state.qFilter, search: state.qSearch, limit: 150, no_tick: true }).then(function(res) {
						if (res && res.success) {
							state.qlog = res.log;
							if (document.activeElement !== searchInp) renderAll();
						}
					});
				}, 300);
			});
			searchInp.addEventListener('keydown', function(ev) {
				if (ev.key === 'Enter') {
					if (state.searchTimer) window.clearTimeout(state.searchTimer);
					state.qSearch = searchInp.value;
					loadStats();
				}
			});

			var filterBtns = ['all', 'blocked', 'allowed'].map(function(f) {
				var lbl = f === 'all' ? _('All') : (f === 'blocked' ? _('Blocked') : _('Allowed'));
				return E('button', {
					type: 'button',
					'class': state.qFilter === f ? 'rxab-btn rxab-btn-blue rxab-btn-sm' : 'rxab-btn rxab-btn-sm',
					click: function() { state.qFilter = f; state.qSearch = searchInp.value; loadStats(); }
				}, [ lbl ]);
			});

			var qRows = (qlog.items || []).slice(0, 100).map(function(row) {
				var isBlk = row.state === 'blocked';
				var cliLabel = row.client_name || row.client_ip || '—';
				var actionDomain = (isBlk && row.blocked_by) ? row.blocked_by : row.domain;
				return E('tr', {}, [
					E('td', { style: 'font-size:11.5px;white-space:nowrap;opacity:.8;font-family:monospace;' }, [ row.time || fmtTime(row.ts) ]),
					E('td', { style: 'font-family:monospace;font-size:12px;word-break:break-all;' }, [
						E('div', { style: 'font-weight:500;' }, [ row.domain ]),
						row.blocked_by ? E('div', { style: 'font-size:10.5px;color:#ef4444;margin-top:2px;' }, [ '↳ CNAME: ' + row.blocked_by ]) : ''
					]),
					E('td', {}, [ E('span', { 'class': 'rxab-tag' }, [ row.qtype || 'A' ]) ]),
					E('td', {
						title: _('Click client to filter'),
						style: 'font-size:12.5px;cursor:pointer;text-decoration:underline dotted;',
						click: function() {
							state.qSearch = row.client_ip || row.client_name || '';
							loadStats();
						}
					}, [ cliLabel ]),
					E('td', {}, [ pill(isBlk ? _('Blocked') : _('Allowed'), isBlk ? '#ef4444' : '#10b981', true) ]),
					E('td', {}, [
						E('button', {
							type: 'button',
							'class': 'rxab-btn rxab-btn-xs ' + (isBlk ? 'rxab-btn-primary' : 'rxab-btn-danger'),
							click: function() { quickDomainAction(isBlk ? 'quick_allow' : 'quick_block', actionDomain, loadStats); }
						}, [ isBlk ? _('Unblock') : _('Block') ])
					])
				]);
			});

			return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [
				controls,
				kpis,
				ratioBar,
				E('div', { 'class': 'rxab-grid-2' }, [
					E('div', { 'class': 'rxab-card' }, [
						E('div', { 'class': 'rxab-card-title' }, [ _('Top Blocked Domains') ]),
						E('div', {}, topDomRows.length ? topDomRows : [ E('div', { style: 'opacity:.65;font-size:13px;padding:8px 0;' }, [ _('No data yet') ]) ])
					]),
					E('div', { 'class': 'rxab-card' }, [
						E('div', { 'class': 'rxab-card-title' }, [ _('Top Clients') ]),
						E('div', {}, topCliRows.length ? topCliRows : [ E('div', { style: 'opacity:.65;font-size:13px;padding:8px 0;' }, [ _('No data yet') ]) ])
					])
				]),
				E('div', { 'class': 'rxab-card' }, [
					E('div', { style: 'display:flex;flex-wrap:wrap;gap:8px;align-items:center;justify-content:space-between;margin-bottom:12px;' }, [
						E('strong', { style: 'font-size:14px;' }, [ _('Query Log') + ' (' + (qlog.items ? qlog.items.length : 0) + ')' ]),
						E('div', { style: 'display:flex;gap:6px;flex-wrap:wrap;flex:1;justify-content:flex-end;align-items:center;' }, filterBtns.concat([
							searchInp,
							state.qSearch ? E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-sm',
								click: function() { state.qSearch = ''; loadStats(); }
							}, [ _('Clear') ]) : '',
							E('button', {
								type: 'button',
								'class': 'rxab-btn rxab-btn-blue rxab-btn-sm',
								click: function() { state.qSearch = searchInp.value; loadStats(); }
							}, [ '↻ ' + _('Refresh') ])
						]))
					]),
					E('div', { style: 'overflow-x:auto;' }, [
						E('table', { 'class': 'rxab-table' }, [
							E('thead', {}, [
								E('tr', {}, [
									E('th', {}, [ _('Time') ]),
									E('th', {}, [ _('Domain') ]),
									E('th', {}, [ _('Type') ]),
									E('th', {}, [ _('Device') ]),
									E('th', {}, [ _('Status') ]),
									E('th', {}, [ _('Action') ])
								])
							]),
							E('tbody', {}, qRows.length ? qRows : [ E('tr', {}, [ E('td', { colspan: 6, style: 'opacity:.65;text-align:center;padding:18px;' }, [ _('No data yet') ]) ]) ])
						])
					])
				])
			]);
		}

		function renderAll() {
			root.innerHTML = '';
			root.appendChild(renderNav());
			if (!state.status || !state.draft) {
				root.appendChild(E('div', { 'class': 'rxab-card', style: 'padding:28px;text-align:center;opacity:.7;' }, [ _('Loading...') ]));
				return;
			}
			if (state.tab === 'overview') root.appendChild(renderOverview());
			else if (state.tab === 'lists') root.appendChild(renderLists());
			else if (state.tab === 'devices') root.appendChild(renderDevices());
			else if (state.tab === 'stats') root.appendChild(renderStats());
		}

		function syncScreenLifecycle() {
			if (!isScreenVisible()) {
				stopStatsTimer();
				stopPoll();
				return;
			}
			syncStatsTimer();
			var j = state.status && state.status.job;
			if (j && (j.status === 'running' || j.status === 'queued') && !state.pollTimer) {
				scheduleNextPoll();
			}
			updatePollingAttr();
		}

		if (typeof window !== 'undefined') {
			if (typeof window.__rxAdblockLifecycleHandler === 'function') {
				window.removeEventListener('routex:screen-changed', window.__rxAdblockLifecycleHandler);
				document.removeEventListener('visibilitychange', window.__rxAdblockLifecycleHandler);
				window.removeEventListener('pagehide', window.__rxAdblockLifecycleHandler);
			}
			window.__rxAdblockLifecycleHandler = function() {
				if (!root.isConnected) {
					stopStatsTimer();
					stopPoll();
					window.removeEventListener('routex:screen-changed', window.__rxAdblockLifecycleHandler);
					document.removeEventListener('visibilitychange', window.__rxAdblockLifecycleHandler);
					window.removeEventListener('pagehide', window.__rxAdblockLifecycleHandler);
					return;
				}
				syncScreenLifecycle();
			};
			window.addEventListener('routex:screen-changed', window.__rxAdblockLifecycleHandler);
			document.addEventListener('visibilitychange', window.__rxAdblockLifecycleHandler);
			window.addEventListener('pagehide', window.__rxAdblockLifecycleHandler);
		}

		loadStatus(false);
		updatePollingAttr();
		return root;
	};
}

return baseclass.extend({
	createAdblockContent: createAdblockContent
});
