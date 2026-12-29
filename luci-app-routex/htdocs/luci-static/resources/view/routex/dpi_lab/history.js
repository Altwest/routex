'use strict';
'require baseclass';
'require view.routex.dpi_lab.i18n as i18n';
'require view.routex.dpi_lab.rpc as rpc';
'require view.routex.dpi_lab.status as st';

var tr = i18n.tr;

function renderHistory(ctx) {
	var items = ctx.state.history || [];
	var clearBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-reset',
		style: 'margin-bottom:8px;',
		click: function() {
			rpc.callWrite({ action: 'history_clear' }).then(function() { ctx.loadData(); });
		}
	}, tr('Clear History'));

	var table = E('table', { 'class': 'table' }, [
		E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, tr('Time')),
			E('th', { 'class': 'th' }, tr('Service')),
			E('th', { 'class': 'th' }, tr('Component')),
			E('th', { 'class': 'th' }, tr('Strategy')),
			E('th', { 'class': 'th' }, tr('Score')),
			E('th', { 'class': 'th' }, tr('Details'))
		])
	].concat(items.map(function(h) {
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, h.timestamp_iso || ''),
			E('td', { 'class': 'td' }, h.service_name || h.service_id),
			E('td', { 'class': 'td' }, h.component),
			E('td', { 'class': 'td' }, h.strategy_name || h.strategy_id),
			E('td', { 'class': 'td' }, st.statusBadge((h.score || 0) + '/100', st.scoreColor(h.score))),
			E('td', { 'class': 'td' }, [
				E('span', {}, h.failure_reason || (h.avg_latency_ms + ' ms, ' + (h.avg_speed_kbps || 0) + ' KB/s')),
				' ',
				E('button', {
					type: 'button',
					'class': 'btn cbi-button-neutral',
					style: 'padding:1px 6px;font-size:11px;',
					click: function() { ctx.startTest('retest', [ h.service_id ]); }
				}, tr('Retest'))
			])
		]);
	})));
	return E('div', {}, [ clearBtn, table ]);
}

return baseclass.extend({
	renderHistory: renderHistory
});
