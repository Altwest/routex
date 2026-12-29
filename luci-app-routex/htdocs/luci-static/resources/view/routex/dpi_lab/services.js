'use strict';
'require baseclass';
'require ui';
'require view.routex.dpi_lab.i18n as i18n';
'require view.routex.dpi_lab.rpc as rpc';
'require view.routex.dpi_lab.status as st';

var tr = i18n.tr;

function renderServices(ctx) {
	var state = ctx.state;
	var rows = (state.overview && state.overview.comparison) || [];
	var table = E('table', { 'class': 'table' }, [
		E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, tr('Service')),
			E('th', { 'class': 'th' }, tr('Best Component')),
			E('th', { 'class': 'th' }, tr('Best Strategy')),
			E('th', { 'class': 'th' }, tr('Score')),
			E('th', { 'class': 'th' }, tr('Actions'))
		])
	].concat(rows.map(function(r) {
		var b = r.best_overall;
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, r.service_name),
			E('td', { 'class': 'td' }, r.winner !== 'none' ? st.statusBadge(r.winner, '#3b82f6') : '—'),
			E('td', { 'class': 'td' }, b ? b.strategy_name : tr('Not tested')),
			E('td', { 'class': 'td' }, b ? st.statusBadge(b.score + '/100', st.scoreColor(b.score)) : '—'),
			E('td', { 'class': 'td' }, [
				E('button', { type: 'button', 'class': 'btn cbi-button-action', click: function() { ctx.startTest('smart', [ r.service_id ]); } }, tr('Test')),
				' ',
				!r.builtin ? E('button', {
					type: 'button',
					'class': 'btn cbi-button-remove',
					click: function() {
						rpc.callWrite({ action: 'service_remove', service_id: r.service_id }).then(function() { ctx.loadData(); });
					}
				}, tr('Remove')) : ''
			])
		]);
	})));

	var idInp = E('input', { type: 'text', placeholder: 'my_service', 'class': 'cbi-input-text', style: 'width:130px;' });
	var nameInp = E('input', { type: 'text', placeholder: tr('Service Name'), 'class': 'cbi-input-text', style: 'width:150px;' });
	var domInp = E('input', { type: 'text', placeholder: 'example.com', 'class': 'cbi-input-text', style: 'width:170px;' });
	var addForm = E('div', { style: 'display:flex;flex-wrap:wrap;gap:6px;align-items:center;margin-top:10px;' }, [
		idInp, nameInp, domInp,
		E('button', {
			type: 'button',
			'class': 'btn cbi-button-add',
			click: function() {
				var sid = (idInp.value || '').trim();
				var dom = (domInp.value || '').trim();
				if (!sid || !dom) return;
				rpc.callWrite({
					action: 'service_upsert',
					service: { id: sid, name: (nameInp.value || sid).trim(), group: 'custom', enabled: true, builtin: false, domains: [ dom ], probe_url: 'https://' + dom + '/', port: 443 }
				}).then(function(res) {
					if (res && res.success) {
						idInp.value = ''; nameInp.value = ''; domInp.value = '';
						ctx.loadData();
					} else {
						ui.addNotification(null, E('p', (res && res.error) || tr('Failed to add service')), 'error');
					}
				});
			}
		}, tr('Add Service'))
	]);

	var svcSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:140px;' },
		rows.map(function(r) { return E('option', { value: r.service_id }, r.service_name); })
	);
	var compSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:140px;' }, [
		E('option', { value: 'zapret' }, 'Zapret (nfqws)'),
		E('option', { value: 'zapret2' }, 'Zapret 2 (nfqws2)')
	]);
	var stratSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:280px;max-width:100%;' });
	var optPreview = E('code', { style: 'display:block;padding:6px 8px;border-radius:6px;background:rgba(148,163,184,0.12);font-size:11px;word-break:break-all;' });

	function populateStrategies() {
		var list = (state.catalog && state.catalog[compSel.value]) || [];
		stratSel.innerHTML = '';
		list.forEach(function(c) {
			stratSel.appendChild(E('option', { value: c.id }, c.name + ' [' + c.id + ']'));
		});
		updatePreview();
	}
	function updatePreview() {
		var list = (state.catalog && state.catalog[compSel.value]) || [];
		var found = list.find(function(c) { return c.id === stratSel.value; });
		optPreview.textContent = found ? found.opt : '—';
	}
	compSel.addEventListener('change', populateStrategies);
	stratSel.addEventListener('change', updatePreview);
	populateStrategies();

	var manualBox = E('div', { style: 'margin-top:14px;padding:12px;border:1px solid rgba(148,163,184,0.25);border-radius:8px;display:flex;flex-direction:column;gap:8px;' }, [
		E('h4', { style: 'margin:0;' }, tr('Manual Strategy Selection')),
		E('div', { style: 'display:flex;flex-wrap:wrap;gap:8px;align-items:center;' }, [
			svcSel, compSel, stratSel,
			E('button', {
				type: 'button',
				'class': 'btn cbi-button-apply',
				click: function() {
					var list = (state.catalog && state.catalog[compSel.value]) || [];
					var found = list.find(function(c) { return c.id === stratSel.value; });
					if (!found || !svcSel.value) return;
					ctx.safeApply(compSel.value, found.id, found.opt, svcSel.value);
				}
			}, tr('Apply Selected Strategy'))
		]),
		E('div', { style: 'font-size:11px;opacity:0.75;' }, tr('Strategy parameters:')),
		optPreview
	]);

	return E('div', {}, [ table, manualBox, addForm ]);
}

function renderComparison(ctx) {
	var rows = (ctx.state.overview && ctx.state.overview.comparison) || [];
	var table = E('table', { 'class': 'table' }, [
		E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, tr('Service')),
			E('th', { 'class': 'th' }, 'Zapret (nfqws)'),
			E('th', { 'class': 'th' }, 'Zapret 2 (nfqws2)'),
			E('th', { 'class': 'th' }, tr('Winner'))
		])
	].concat(rows.map(function(r) {
		var z1 = r.zapret && r.zapret.best;
		var z2 = r.zapret2 && r.zapret2.best;
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, r.service_name),
			E('td', { 'class': 'td' }, z1 ? (z1.score + '/100 (' + z1.avg_latency_ms + ' ms)') : '—'),
			E('td', { 'class': 'td' }, z2 ? (z2.score + '/100 (' + z2.avg_latency_ms + ' ms)') : '—'),
			E('td', { 'class': 'td' }, r.winner !== 'none' ? st.statusBadge(r.winner, '#10b981') : '—')
		]);
	})));
	return E('div', {}, [ table ]);
}

return baseclass.extend({
	renderServices: renderServices,
	renderComparison: renderComparison
});
