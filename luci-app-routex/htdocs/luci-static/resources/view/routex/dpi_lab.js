'use strict';
'require baseclass';
'require form';
'require fs';
'require ui';
'require view.routex.theme as theme';

var RU_DICT = {
	'Overview': 'Обзор',
	'Services': 'Сервисы',
	'Comparison': 'Сравнение',
	'History': 'История',
	'Settings': 'Настройки',
	'Lab Status': 'Статус лаборатории',
	'Installed': 'Установлен',
	'Not installed': 'Не установлен',
	'Tested / Successful': 'Протестировано / Успешно',
	'Best Quality Rating': 'Общий рейтинг качества',
	'Quick Test': 'Быстрый тест',
	'Smart Selection': 'Интеллектуальный подбор',
	'Full Test': 'Полный тест',
	'Emergency Stop': 'Аварийная остановка',
	'Clean Sandbox': 'Очистить песочницу',
	'Smart Recommendations': 'Умные рекомендации',
	'No verified strategies yet. Run Quick Test or Smart Selection to evaluate Zapret and Zapret 2 in an isolated sandbox.': 'Подтверждённых стратегий пока нет. Запустите «Быстрый тест» или «Интеллектуальный подбор» для проверки Zapret и Zapret 2 в изолированной песочнице.',
	'Apply Zapret': 'Применить Zapret',
	'Apply Zapret 2': 'Применить Zapret 2',
	'Restore Points': 'Точки восстановления',
	'Created': 'Создано',
	'Component': 'Компонент',
	'Strategy': 'Стратегия',
	'Action': 'Действие',
	'Actions': 'Действия',
	'Rollback': 'Откатить',
	'Service': 'Сервис',
	'Best Component': 'Лучший компонент',
	'Best Strategy': 'Лучшая стратегия',
	'Score': 'Рейтинг',
	'Not tested': 'Не тестировался',
	'Test': 'Тест',
	'Remove': 'Удалить',
	'Service Name': 'Название сервиса',
	'Add Service': 'Добавить сервис',
	'Winner': 'Победитель',
	'Clear History': 'Очистить историю',
	'Time': 'Время',
	'Details': 'Подробности',
	'Retest': 'Повторить',
	'Manual': 'Ручной',
	'Automatic': 'Автоматический',
	'Observer': 'Наблюдательный',
	'Operating Mode: ': 'Режим работы: ',
	'Auto-apply verified best strategy (Automatic mode only)': 'Автоматически применять лучшую проверенную стратегию (только в автоматическом режиме)',
	'Enable Automatic Scheduler': 'Включить автоматический планировщик',
	'Scheduled Test Mode: ': 'Режим планового теста: ',
	'Check Interval (hours): ': 'Интервал проверок (часов): ',
	'Max CPU Load (%): ': 'Макс. нагрузка CPU (%): ',
	'Min Free RAM (MB): ': 'Мин. свободной RAM (МБ): ',
	'Save Settings': 'Сохранить настройки',
	'Smart DPI Lab test started (%s).': 'Тест Smart DPI Lab запущен (%s).',
	'Failed to start test': 'Не удалось запустить тест',
	'Apply verified strategy with automatic backup and rollback protection?': 'Применить проверенную стратегию с автоматическим резервным копированием и защитой отката?',
	'Strategy applied and verified successfully.': 'Стратегия успешно применена и проверена.',
	'Apply failed': 'Ошибка применения стратегии',
	'Sandbox resources cleaned.': 'Временные ресурсы песочницы очищены.',
	'Running isolated test: %s (%d/%d)': 'Изолированное тестирование: %s (%d/%d)',
	'Roll back RouteX configuration to this restore point?': 'Откатить конфигурацию RouteX к этой точке восстановления?',
	'Configuration rolled back successfully.': 'Конфигурация успешно восстановлена.',
	'Rollback failed.': 'Ошибка отката конфигурации.',
	'Failed to add service': 'Не удалось добавить сервис',
	'Smart DPI Lab settings saved.': 'Настройки Smart DPI Lab сохранены.',
	'idle': 'Ожидание',
	'running': 'Выполняется',
	'cleanup_required': 'Требуется очистка',
	'Service availability confirmed by repeated checks.': 'Доступность сервиса подтверждена повторными проверками.',
	'Connection stability is higher than alternatives.': 'Стабильность соединения выше альтернатив.',
	'CPU and RAM load remain within safe limits.': 'Нагрузка на CPU и RAM в безопасных пределах.',
	'Manual Strategy Selection': 'Ручной выбор стратегии для сервиса',
	'Apply Selected Strategy': 'Применить выбранную стратегию',
	'Strategy parameters:': 'Параметры стратегии:'
};

function isRuLocale() {
	var lang = (typeof L !== 'undefined' && L.env && L.env.lang) || (typeof document !== 'undefined' && document.documentElement && document.documentElement.lang) || '';
	return String(lang).toLowerCase().indexOf('ru') === 0;
}

function tr(str) {
	var res = _(str);
	if (res === str && isRuLocale()) {
		if (RU_DICT[str]) return RU_DICT[str];
		var m = String(str).match(/^Low connection latency \((\d+) ms\)\.$/);
		if (m) return 'Низкая задержка соединения (' + m[1] + ' мс).';
	}
	return res;
}

function callRead(payload) {
	return fs.exec_direct('/usr/bin/routex-read', ['dpi_lab_action', JSON.stringify(payload)]).then(function(out) {
		try { return JSON.parse(out || '{}'); } catch (e) { return { success: false, error: 'Invalid JSON from Smart DPI Lab' }; }
	});
}

function callWrite(payload) {
	return fs.exec_direct('/usr/bin/routex-config', ['dpi_lab_action', JSON.stringify(payload)]).then(function(out) {
		try { return JSON.parse(out || '{}'); } catch (e) { return { success: false, error: 'Invalid JSON from Smart DPI Lab' }; }
	});
}

function scoreColor(score) {
	var s = Number(score || 0);
	if (s >= 80) return '#10b981';
	if (s >= 50) return '#f59e0b';
	return '#ef4444';
}

function statusBadge(text, color) {
	return E('span', {
		style: 'display:inline-block;padding:2px 8px;border-radius:10px;font-size:11px;font-weight:600;color:#fff;background:' + (color || '#64748b')
	}, [ text ]);
}

function createDpiLabContent(section) {
	var opt = section.option(form.DummyValue, '_dpi_lab_ui');
	opt.rawhtml = true;
	opt.render = function() {
		var root = E('div', { 'class': 'routex-dpi-lab', style: 'display:flex;flex-direction:column;gap:14px;padding:6px 0;' });
		var state = {
			tab: 'overview',
			overview: null,
			services: [],
			catalog: { zapret: [], zapret2: [] },
			history: [],
			pollTimer: null,
			pageLeft: false,
			pollGen: 0
		};

		function isPageVisible() {
			if (state.pageLeft || document.hidden || (document.visibilityState && document.visibilityState !== 'visible')) return false;
			if (!root || !root.isConnected) return false;
			if (root.closest && root.closest('[data-tab-active="false"]')) return false;
			return root.offsetParent !== null;
		}

		function stopPolling() {
			state.pollGen += 1;
			if (state.pollTimer) {
				window.clearInterval(state.pollTimer);
				state.pollTimer = null;
			}
			root.setAttribute('data-rx-screen-polling', '0');
		}

		function startPolling() {
			stopPolling();
			if (!isPageVisible()) return;
			var gen = state.pollGen;
			root.setAttribute('data-rx-screen-polling', '1');
			state.pollTimer = window.setInterval(function() {
				if (!isPageVisible() || gen !== state.pollGen) {
					stopPolling();
					return;
				}
				callRead({ action: 'overview' }).then(function(res) {
					if (!isPageVisible() || gen !== state.pollGen) return;
					if (res && res.success) {
						state.overview = res;
						renderAll();
						if (!res.active_job || (res.active_job.status !== 'running' && res.active_job.status !== 'queued'))
							stopPolling();
					}
				}).catch(function() {});
			}, 2500);
		}

		var onVisibilityChange = function() {
			if (!root.isConnected) {
				stopPolling();
				return;
			}
			if (!isPageVisible()) {
				stopPolling();
			} else if (state.overview && state.overview.active_job &&
				(state.overview.active_job.status === 'running' || state.overview.active_job.status === 'queued')) {
				startPolling();
			}
		};
		var onPageLeave = function() {
			state.pageLeft = true;
			stopPolling();
		};
		if (typeof window.__rxDpiLabVisHandler === 'function') {
			document.removeEventListener('visibilitychange', window.__rxDpiLabVisHandler);
			window.removeEventListener('routex:screen-changed', window.__rxDpiLabVisHandler);
		}
		if (typeof window.__rxDpiLabLeaveHandler === 'function') {
			window.removeEventListener('pagehide', window.__rxDpiLabLeaveHandler);
			window.removeEventListener('beforeunload', window.__rxDpiLabLeaveHandler);
		}
		window.__rxDpiLabVisHandler = onVisibilityChange;
		window.__rxDpiLabLeaveHandler = onPageLeave;
		document.addEventListener('visibilitychange', onVisibilityChange);
		window.addEventListener('routex:screen-changed', onVisibilityChange);
		window.addEventListener('pagehide', onPageLeave);
		window.addEventListener('beforeunload', onPageLeave);
		root.setAttribute('data-rx-screen-polling', '0');

		function loadData() {
			return Promise.all([
				callRead({ action: 'overview' }),
				callRead({ action: 'services_list' }),
				callRead({ action: 'history_list', limit: 100 }),
				callRead({ action: 'catalog_list' })
			]).then(function(results) {
				if (results[0] && results[0].success) state.overview = results[0];
				if (results[1] && results[1].success) state.services = results[1].services || [];
				if (results[2] && results[2].success) state.history = results[2].history || [];
				if (results[3] && results[3].success && results[3].catalog) state.catalog = results[3].catalog;
				renderAll();
				if (state.overview && state.overview.active_job &&
					(state.overview.active_job.status === 'running' || state.overview.active_job.status === 'queued')) {
					startPolling();
				}
			});
		}

		function startTest(mode, serviceIds) {
			var payload = { action: 'start_test', mode: mode };
			if (serviceIds && serviceIds.length) payload.services = serviceIds;
			callWrite(payload).then(function(res) {
				if (res && res.success) {
					ui.addNotification(null, E('p', tr('Smart DPI Lab test started (%s).').format(mode)), 'info');
					loadData();
					startPolling();
				} else {
					ui.addNotification(null, E('p', (res && (res.message || res.error)) || tr('Failed to start test')), 'error');
				}
			});
		}

		function safeApply(component, strategyId, strategyOpt, serviceId) {
			if (!window.confirm(tr('Apply verified strategy with automatic backup and rollback protection?')))
				return;
			callWrite({
				action: 'safe_apply',
				component: component,
				strategy_id: strategyId,
				strategy_opt: strategyOpt,
				service_id: serviceId
			}).then(function(res) {
				if (res && res.success) {
					ui.addNotification(null, E('p', tr('Strategy applied and verified successfully.')), 'info');
				} else {
					var msg = (res && res.result && res.result.message) || (res && res.error) || tr('Apply failed');
					ui.addNotification(null, E('p', msg), 'error');
				}
				loadData();
			});
		}

		function renderNav() {
			var tabs = [
				{ id: 'overview', label: tr('Overview') },
				{ id: 'services', label: tr('Services') },
				{ id: 'comparison', label: tr('Comparison') },
				{ id: 'history', label: tr('History') },
				{ id: 'settings', label: tr('Settings') }
			];
			var ov = state.overview || {};
			var statusColor = ov.status === 'running' ? '#3b82f6' : (ov.status === 'cleanup_required' ? '#ef4444' : '#10b981');
			return E('div', { 'class': 'rx-nav' }, [
				E('div', { 'class': 'rx-tabs' }, tabs.map(function(t) {
					var active = state.tab === t.id;
					return E('button', {
						type: 'button',
						'class': 'rx-tab' + (active ? ' is-active' : ''),
						click: function() { state.tab = t.id; renderAll(); }
					}, [ t.label ]);
				})),
				statusBadge(tr(ov.status || 'idle'), statusColor)
			]);
		}

		function renderOverview() {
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
				badge: statusBadge(tr(ov.status || 'idle'), statusColor),
				subtitle: theme.trText('Isolated sandbox testing and automatic selection of Zapret / Zapret 2 strategies', 'Изолированное тестирование и подбор оптимальных стратегий Zapret и Zapret 2'),
				actions: [
					E('button', { type: 'button', 'class': 'btn cbi-button-positive', click: function() { startTest('smart'); } }, tr('Smart Selection')),
					E('button', { type: 'button', 'class': 'btn cbi-button-apply', click: function() { startTest('quick'); } }, tr('Quick Test')),
					E('button', { type: 'button', 'class': 'btn cbi-button-neutral', click: function() { startTest('full'); } }, tr('Full Test')),
					E('button', { type: 'button', 'class': 'btn cbi-button-reset', click: function() {
						callWrite({ action: 'cancel_test' }).then(function() { loadData(); });
					} }, tr('Emergency Stop')),
					E('button', { type: 'button', 'class': 'btn cbi-button-neutral', click: function() {
						callWrite({ action: 'cleanup' }).then(function() {
							ui.addNotification(null, E('p', tr('Sandbox resources cleaned.')), 'info');
							loadData();
						});
					} }, tr('Clean Sandbox'))
				]
			});

			var cards = E('div', { 'class': 'rx-kpi-grid' }, [
				E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + statusColor + ';' }, [
					E('div', { 'class': 'rx-kpi-lbl' }, tr('Lab Status')),
					E('div', { style: 'margin-top:4px;' }, [ statusBadge(tr(ov.status || 'idle'), statusColor) ])
				]),
				E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + (z1.installed ? '#10b981' : '#64748b') + ';' }, [
					E('div', { 'class': 'rx-kpi-lbl' }, 'Zapret (nfqws)'),
					E('div', { style: 'margin-top:4px;' }, [ statusBadge(z1.installed ? tr('Installed') : tr('Not installed'), z1.installed ? '#10b981' : '#64748b') ])
				]),
				E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + (z2.installed ? '#0ea5e9' : '#64748b') + ';' }, [
					E('div', { 'class': 'rx-kpi-lbl' }, 'Zapret 2 (nfqws2)'),
					E('div', { style: 'margin-top:4px;' }, [ statusBadge(z2.installed ? tr('Installed') : tr('Not installed'), z2.installed ? '#10b981' : '#64748b') ])
				]),
				E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:#3b82f6;' }, [
					E('div', { 'class': 'rx-kpi-lbl' }, tr('Tested / Successful')),
					E('div', { 'class': 'rx-kpi-val' }, counts.total + ' / ' + counts.successful)
				]),
				E('div', { 'class': 'rx-kpi', style: '--rx-kpi-accent:' + scoreColor(ov.overall_score) + ';' }, [
					E('div', { 'class': 'rx-kpi-lbl' }, tr('Best Quality Rating')),
					E('div', { 'class': 'rx-kpi-val', style: 'color:' + scoreColor(ov.overall_score) + ';' }, (ov.overall_score || 0) + ' / 100')
				])
			]);

			var actions = '';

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
			var recBox = E('div', { 'class': 'rx-card', style: 'display:flex;flex-direction:column;gap:10px;' }, [
				E('div', { 'class': 'rx-card-title', style: 'margin-bottom:2px;' }, [
					E('span', { 'class': 'rx-card-title-left' }, [ theme.svgIcon('sparkles'), tr('Smart Recommendations') ])
				]),
				recs.length === 0
					? E('div', { 'class': 'rx-banner' }, tr('No verified strategies yet. Run Quick Test or Smart Selection to evaluate Zapret and Zapret 2 in an isolated sandbox.'))
					: E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(270px,1fr));gap:10px;' }, recs.map(function(r) {
						var b = r.best_overall;
						var z1 = r.zapret && r.zapret.best;
						var z2 = r.zapret2 && r.zapret2.best;
						var rec = r.recommendation || {};
						var btns = [];
						if (z1) {
							btns.push(E('button', {
								type: 'button',
								'class': r.winner === 'zapret' ? 'btn cbi-button-apply' : 'btn cbi-button-neutral',
								click: function() { safeApply('zapret', z1.strategy_id, z1.strategy_opt, r.service_id); }
							}, tr('Apply Zapret') + ' (' + z1.score + ')'));
						}
						if (z2) {
							btns.push(E('button', {
								type: 'button',
								'class': r.winner === 'zapret2' ? 'btn cbi-button-apply' : 'btn cbi-button-neutral',
								click: function() { safeApply('zapret2', z2.strategy_id, z2.strategy_opt, r.service_id); }
							}, tr('Apply Zapret 2') + ' (' + z2.score + ')'));
						}
						return E('div', { 'class': 'rx-dpi-rec-card' }, [
							E('div', { style: 'display:flex;justify-content:space-between;align-items:center;gap:8px;' }, [
								E('strong', { style: 'font-size:14px;' }, r.service_name),
								statusBadge(b.component + ' · ' + b.score + '/100', scoreColor(b.score))
							]),
							z1 ? E('div', { style: 'font-size:12px;' }, [ E('strong', {}, 'Zapret: '), z1.strategy_name + ' (' + z1.score + '/100, ' + z1.avg_latency_ms + ' ms)' ]) : '',
							z2 ? E('div', { style: 'font-size:12px;' }, [ E('strong', {}, 'Zapret 2: '), z2.strategy_name + ' (' + z2.score + '/100, ' + z2.avg_latency_ms + ' ms)' ]) : '',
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
									callWrite({ action: 'rollback', backup_id: rp.backup_id, reason: 'manual_ui_rollback' }).then(function(res) {
										ui.addNotification(null, E('p', res && res.success ? tr('Configuration rolled back successfully.') : tr('Rollback failed.')), res && res.success ? 'info' : 'error');
										loadData();
									});
								}
							}, tr('Rollback'))
						])
					]);
				})))
			]);

			return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [ hero, cards, jobBox, recBox, rpBox ]);
		}

		function renderServices() {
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
					E('td', { 'class': 'td' }, r.winner !== 'none' ? statusBadge(r.winner, '#3b82f6') : '—'),
					E('td', { 'class': 'td' }, b ? b.strategy_name : tr('Not tested')),
					E('td', { 'class': 'td' }, b ? statusBadge(b.score + '/100', scoreColor(b.score)) : '—'),
					E('td', { 'class': 'td' }, [
						E('button', { type: 'button', 'class': 'btn cbi-button-action', click: function() { startTest('smart', [ r.service_id ]); } }, tr('Test')),
						' ',
						!r.builtin ? E('button', {
							type: 'button',
							'class': 'btn cbi-button-remove',
							click: function() {
								callWrite({ action: 'service_remove', service_id: r.service_id }).then(function() { loadData(); });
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
						callWrite({
							action: 'service_upsert',
							service: { id: sid, name: (nameInp.value || sid).trim(), group: 'custom', enabled: true, builtin: false, domains: [ dom ], probe_url: 'https://' + dom + '/', port: 443 }
						}).then(function(res) {
							if (res && res.success) {
								idInp.value = ''; nameInp.value = ''; domInp.value = '';
								loadData();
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
							safeApply(compSel.value, found.id, found.opt, svcSel.value);
						}
					}, tr('Apply Selected Strategy'))
				]),
				E('div', { style: 'font-size:11px;opacity:0.75;' }, tr('Strategy parameters:')),
				optPreview
			]);

			return E('div', {}, [ table, manualBox, addForm ]);
		}

		function renderComparison() {
			var rows = (state.overview && state.overview.comparison) || [];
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
					E('td', { 'class': 'td' }, r.winner !== 'none' ? statusBadge(r.winner, '#10b981') : '—')
				]);
			})));
			return E('div', {}, [ table ]);
		}

		function renderHistory() {
			var items = state.history || [];
			var clearBtn = E('button', {
				type: 'button',
				'class': 'btn cbi-button-reset',
				style: 'margin-bottom:8px;',
				click: function() {
					callWrite({ action: 'history_clear' }).then(function() { loadData(); });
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
					E('td', { 'class': 'td' }, statusBadge((h.score || 0) + '/100', scoreColor(h.score))),
					E('td', { 'class': 'td' }, [
						E('span', {}, h.failure_reason || (h.avg_latency_ms + ' ms, ' + (h.avg_speed_kbps || 0) + ' KB/s')),
						' ',
						E('button', {
							type: 'button',
							'class': 'btn cbi-button-neutral',
							style: 'padding:1px 6px;font-size:11px;',
							click: function() { startTest('retest', [ h.service_id ]); }
						}, tr('Retest'))
					])
				]);
			})));
			return E('div', {}, [ clearBtn, table ]);
		}

		function renderSettings() {
			var cfg = (state.overview && state.overview.settings) || {};
			var modeSel = E('select', { 'class': 'cbi-input-select' }, [
				E('option', { value: 'manual', selected: cfg.mode === 'manual' ? 'selected' : null }, tr('Manual')),
				E('option', { value: 'automatic', selected: cfg.mode === 'automatic' ? 'selected' : null }, tr('Automatic')),
				E('option', { value: 'observer', selected: cfg.mode === 'observer' ? 'selected' : null }, tr('Observer'))
			]);
			var schedChk = E('input', { type: 'checkbox', checked: cfg.scheduler_enabled ? 'checked' : null });
			var autoApplyChk = E('input', { type: 'checkbox', checked: cfg.auto_apply ? 'checked' : null, disabled: cfg.mode !== 'automatic' ? 'disabled' : null });
			modeSel.addEventListener('change', function() {
				autoApplyChk.disabled = modeSel.value !== 'automatic';
				if (modeSel.value !== 'automatic') autoApplyChk.checked = false;
			});
			var testModeSel = E('select', { 'class': 'cbi-input-select' }, [
				E('option', { value: 'quick', selected: cfg.test_mode === 'quick' ? 'selected' : null }, tr('Quick Test')),
				E('option', { value: 'smart', selected: cfg.test_mode === 'smart' ? 'selected' : null }, tr('Smart Selection')),
				E('option', { value: 'full', selected: cfg.test_mode === 'full' ? 'selected' : null }, tr('Full Test'))
			]);
			var intervalInp = E('input', { type: 'number', min: 1, max: 168, value: cfg.interval_hours || 24, 'class': 'cbi-input-text' });
			var cpuInp = E('input', { type: 'number', min: 30, max: 100, value: cfg.max_cpu_pct || 95, 'class': 'cbi-input-text' });
			var ramInp = E('input', { type: 'number', min: 8, max: 256, value: cfg.min_free_ram_mb || 24, 'class': 'cbi-input-text' });

			var saveBtn = E('button', {
				type: 'button',
				'class': 'btn cbi-button-save',
				click: function() {
					callWrite({
						action: 'settings_save',
						settings: {
							mode: modeSel.value,
							scheduler_enabled: schedChk.checked,
							test_mode: testModeSel.value,
							auto_apply: autoApplyChk.checked,
							interval_hours: Number(intervalInp.value),
							max_cpu_pct: Number(cpuInp.value),
							min_free_ram_mb: Number(ramInp.value)
						}
					}).then(function(res) {
						if (res && res.success) {
							ui.addNotification(null, E('p', tr('Smart DPI Lab settings saved.')), 'info');
							loadData();
						}
					});
				}
			}, tr('Save Settings'));

			return E('div', { style: 'display:flex;flex-direction:column;gap:10px;max-width:480px;' }, [
				E('label', {}, [ tr('Operating Mode: '), modeSel ]),
				E('label', {}, [ autoApplyChk, ' ', tr('Auto-apply verified best strategy (Automatic mode only)') ]),
				E('label', {}, [ schedChk, ' ', tr('Enable Automatic Scheduler') ]),
				E('label', {}, [ tr('Scheduled Test Mode: '), testModeSel ]),
				E('label', {}, [ tr('Check Interval (hours): '), intervalInp ]),
				E('label', {}, [ tr('Max CPU Load (%): '), cpuInp ]),
				E('label', {}, [ tr('Min Free RAM (MB): '), ramInp ]),
				E('div', {}, [ saveBtn ])
			]);
		}

		function renderAll() {
			var body = state.tab === 'services' ? renderServices()
				: state.tab === 'comparison' ? renderComparison()
				: state.tab === 'history' ? renderHistory()
				: state.tab === 'settings' ? renderSettings()
				: renderOverview();
			root.innerHTML = '';
			root.appendChild(renderNav());
			root.appendChild(body);
		}

		loadData();
		return root;
	};
}

return baseclass.extend({
	createDpiLabContent: createDpiLabContent
});
