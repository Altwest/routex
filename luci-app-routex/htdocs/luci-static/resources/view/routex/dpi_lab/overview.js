'use strict';
'require baseclass';
'require ui';
'require view.routex.theme as theme';
'require view.routex.dpi_lab.i18n as i18n';
'require view.routex.dpi_lab.rpc as rpc';
'require view.routex.dpi_lab.status as st';

var tr = i18n.tr;

function renderOverview(ctx) {
	var state = ctx.state;
	var ov = state.overview || {};
	var sbx = ov.sandbox || {};
	var comps = sbx.components || {};
	var z1 = comps.zapret || {};
	var z2 = comps.zapret2 || {};
	var counts = ov.counts || { total: 0, successful: 0 };
	var job = ov.active_job;
	var statusColor = ov.status === 'running' ? '#3b82f6' : (ov.status === 'cleanup_required' ? '#ef4444' : '#10b981');

	var hero = theme.createHero({
		icon: 'flask',
		accent: ov.status === 'running' ? '#3b82f6' : '#10b981',
		stateClass: ov.status === 'running' ? 'st-running' : 'st-active',
		title: theme.trText('Smart DPI Lab', 'Лаборатория DPI'),
		badge: st.statusBadge(tr(ov.status || 'idle'), statusColor),
		subtitle: theme.trText('Isolated sandbox testing and automatic selection of Zapret / Zapret 2 strategies', 'Изолированное тестирование и подбор оптимальных стратегий Zapret и Zapret 2'),
		actions: [
			E('button', { type: 'button', 'class': 'btn cbi-button-positive', click: function() { ctx.startTest('smart'); } }, tr('Smart Selection')),
			E('button', { type: 'button', 'class': 'btn cbi-button-apply', click: function() { ctx.startTest('quick'); } }, tr('Quick Test')),
			E('button', { type: 'button', 'class': 'btn cbi-button-neutral', click: function() { ctx.startTest('full'); } }, tr('Full Test')),
			E('button', { type: 'button', 'class': 'btn cbi-button-reset', click: function() {
				rpc.callWrite({ action: 'cancel_test' }).then(function() { ctx.loadData(); });
			} }, tr('Emergency Stop')),
			E('button', { type: 'button', 'class': 'btn cbi-button-neutral', click: function() {
				rpc.callWrite({ action: 'cleanup' }).then(function() {
					ui.addNotification(null, E('p', tr('Sandbox resources cleaned.')), 'info');
					ctx.loadData();
				});
			} }, tr('Clean Sandbox'))
		]
	});

	var cards = E('div', { 'class': 'rx-kpi-grid' }, [
		E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + statusColor + ';' }, [
			E('div', { 'class': 'rx-kpi-lbl' }, tr('Lab Status')),
			E('div', { style: 'margin-top:4px;' }, [ st.statusBadge(tr(ov.status || 'idle'), statusColor) ])
		]),
		E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + (z1.installed ? '#10b981' : '#64748b') + ';' }, [
			E('div', { 'class': 'rx-kpi-lbl' }, 'Zapret (nfqws)'),
			E('div', { style: 'margin-top:4px;' }, [ st.statusBadge(z1.installed ? tr('Installed') : tr('Not installed'), z1.installed ? '#10b981' : '#64748b') ])
		]),
		E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + (z2.installed ? '#0ea5e9' : '#64748b') + ';' }, [
			E('div', { 'class': 'rx-kpi-lbl' }, 'Zapret 2 (nfqws2)'),
			E('div', { style: 'margin-top:4px;' }, [ st.statusBadge(z2.installed ? tr('Installed') : tr('Not installed'), z2.installed ? '#10b981' : '#64748b') ])
		]),
		E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:#3b82f6;' }, [
			E('div', { 'class': 'rx-kpi-lbl' }, tr('Tested / Successful')),
			E('div', { 'class': 'rx-kpi-val' }, counts.total + ' / ' + counts.successful)
		]),
		E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + st.scoreColor(ov.overall_score) + ';' }, [
			E('div', { 'class': 'rx-kpi-lbl' }, tr('Best Quality Rating')),
			E('div', { 'class': 'rx-kpi-val', style: 'color:' + st.scoreColor(ov.overall_score) + ';' }, (ov.overall_score || 0) + ' / 100')
		])
	]);

	var jobBox = E('div');
	if (job && (job.status === 'running' || job.status === 'queued')) {
		var pct = job.total_steps > 0 ? Math.round((job.completed_steps * 100) / job.total_steps) : 0;
		jobBox = E('div', { style: 'padding:10px;border:1px solid #3b82f6;border-radius:8px;background:rgba(59,130,246,0.08);' }, [
			E('div', { style: 'font-weight:600;' }, tr('Running isolated test: %s (%d/%d)').format(job.current_step || job.mode, job.completed_steps || 0, job.total_steps || 0)),
			E('div', { style: 'height:8px;background:rgba(148,163,184,0.25);border-radius:4px;margin-top:6px;overflow:hidden;' }, [
				E('div', { style: 'height:100%;background:#3b82f6;width:' + pct + '%;' })
			])
		]);
	} else if (ov.last_job && (ov.last_job.status === 'stopped_resource_limit' || ov.last_job.status === 'failed') && ov.last_job.error) {
		jobBox = E('div', { style: 'padding:10px;border:1px solid #ef4444;border-radius:8px;background:rgba(239,68,68,0.1);color:#ef4444;font-weight:500;' }, [
			tr('Last test stopped') + ': ' + ov.last_job.error
		]);
	}

	var recs = (ov.comparison || []).filter(function(r) { return r.best_overall; });
	var emptyRecText = (!z1.installed && !z2.installed)
		? tr('Neither Zapret nor Zapret 2 is installed. Strategy testing requires one of them, while read-only TSPU & Transport diagnostics remain available.')
		: tr('No verified strategies yet. Run Quick Test or Smart Selection to evaluate Zapret and Zapret 2 in an isolated sandbox.');
	var recBox = E('div', { 'class': 'rx-card', style: 'display:flex;flex-direction:column;gap:10px;' }, [
		E('div', { 'class': 'rx-card-title', style: 'margin-bottom:2px;' }, [
			E('span', { 'class': 'rx-card-title-left' }, [ theme.svgIcon('sparkles'), tr('Smart Recommendations') ])
		]),
		recs.length === 0
			? E('div', { 'class': 'rx-banner', 'data-empty-state': 'overview-empty' }, emptyRecText)
			: E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(270px,1fr));gap:10px;' }, recs.map(function(r) {
				var b = r.best_overall;
				var rz1 = r.zapret && r.zapret.best;
				var rz2 = r.zapret2 && r.zapret2.best;
				var rec = r.recommendation || {};
				var btns = [];
				if (rz1) {
					btns.push(E('button', {
						type: 'button',
						'class': r.winner === 'zapret' ? 'btn cbi-button-apply' : 'btn cbi-button-neutral',
						click: function() { ctx.safeApply('zapret', rz1.strategy_id, rz1.strategy_opt, r.service_id); }
					}, tr('Apply Zapret') + ' (' + rz1.score + ')'));
				}
				if (rz2) {
					btns.push(E('button', {
						type: 'button',
						'class': r.winner === 'zapret2' ? 'btn cbi-button-apply' : 'btn cbi-button-neutral',
						click: function() { ctx.safeApply('zapret2', rz2.strategy_id, rz2.strategy_opt, r.service_id); }
					}, tr('Apply Zapret 2') + ' (' + rz2.score + ')'));
				}
				return E('div', { 'class': 'rx-dpi-rec-card' }, [
					E('div', { style: 'display:flex;justify-content:space-between;align-items:center;gap:8px;' }, [
						E('strong', { style: 'font-size:14px;' }, r.service_name),
						st.statusBadge(b.component + ' · ' + b.score + '/100', st.scoreColor(b.score))
					]),
					rz1 ? E('div', { style: 'font-size:12px;' }, [ E('strong', {}, 'Zapret: '), rz1.strategy_name + ' (' + rz1.score + '/100, ' + rz1.avg_latency_ms + ' ms)' ]) : '',
					rz2 ? E('div', { style: 'font-size:12px;' }, [ E('strong', {}, 'Zapret 2: '), rz2.strategy_name + ' (' + rz2.score + '/100, ' + rz2.avg_latency_ms + ' ms)' ]) : '',
					E('ul', { style: 'margin:4px 0;padding-left:16px;font-size:12px;opacity:0.85;' },
						(rec.reasons || []).map(function(txt) { return E('li', {}, tr(txt)); })
					),
					E('div', { style: 'display:flex;flex-wrap:wrap;gap:6px;margin-top:auto;padding-top:4px;' }, btns)
				]);
			}))
	]);

	var rps = ov.restore_points || [];
	var rpBox = rps.length === 0 ? E('div') : E('div', { 'class': 'rx-card', style: 'display:flex;flex-direction:column;gap:8px;' }, [
		E('div', { 'class': 'rx-card-title', style: 'margin-bottom:2px;' }, [
			E('span', { 'class': 'rx-card-title-left' }, [ theme.svgIcon('history'), tr('Restore Points') ])
		]),
		E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, tr('Created')),
				E('th', { 'class': 'th' }, tr('Component')),
				E('th', { 'class': 'th' }, tr('Strategy')),
				E('th', { 'class': 'th' }, tr('Action'))
			])
		].concat(rps.slice(0, 5).map(function(rp) {
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, rp.created_at_iso || ''),
				E('td', { 'class': 'td' }, rp.component || ''),
				E('td', { 'class': 'td' }, rp.strategy_id || ''),
				E('td', { 'class': 'td' }, [
					E('button', {
						type: 'button',
						'class': 'btn cbi-button-reset',
						click: function() {
							if (!window.confirm(tr('Roll back RouteX configuration to this restore point?'))) return;
							rpc.callWrite({ action: 'rollback', backup_id: rp.backup_id, reason: 'manual_ui_rollback' }).then(function(res) {
								ui.addNotification(null, E('p', res && res.success ? tr('Configuration rolled back successfully.') : tr('Rollback failed.')), res && res.success ? 'info' : 'error');
								ctx.loadData();
							});
						}
					}, tr('Rollback'))
				])
			]);
		})))
	]);

	return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [ hero, cards, jobBox, recBox, rpBox ]);
}

return baseclass.extend({
	renderOverview: renderOverview
});
