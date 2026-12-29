'use strict';
'require baseclass';
'require form';
'require ui';
'require view.routex.dpi_lab.i18n as i18n';
'require view.routex.dpi_lab.rpc as rpc';
'require view.routex.dpi_lab.validators as val';
'require view.routex.dpi_lab.status as st';
'require view.routex.dpi_lab.overview as overviewView';
'require view.routex.dpi_lab.services as servicesView';
'require view.routex.dpi_lab.history as historyView';
'require view.routex.dpi_lab.settings as settingsView';
'require view.routex.dpi_lab.tspu as tspuView';

var tr = i18n.tr;

function createDpiLabContent(section) {
	var opt = section.option(form.DummyValue, '_dpi_lab_ui');
	opt.rawhtml = true;
	opt.render = function() {
		st.ensureResponsiveStyles();
		var root = E('div', { 'class': 'routex-dpi-lab', style: 'display:flex;flex-direction:column;gap:14px;padding:6px 0;' });
		var state = {
			tab: 'overview',
			overview: null,
			services: [],
			catalog: { zapret: [], zapret2: [] },
			history: [],
			transportJob: null,
			transportResult: null,
			mediaJob: null,
			mediaResult: null,
			nodeJob: null,
			nodeResult: null,
			lastError: '',
			diagForm: {
				trService: '',
				trDomain: 'www.youtube.com',
				trComponent: 'zapret2',
				trStrategyId: '',
				trStrategyOpt: '',
				trUtls: 'chrome',
				mpUrl: '',
				mpFamily: 'auto',
				mpComponent: 'zapret2',
				mpStrategyId: '',
				mpStrategyOpt: '',
				ndManual: '',
				ndImport: '',
				ndUseManual: true,
				ndUseDns: true,
				ndCheckTcp443: true,
				ndUseConntrack: true,
				ndMaxNodes: 12
			},
			pollTimer: null,
			pollInFlight: false,
			pageLeft: false,
			pollGen: 0
		};

		function hasActiveAnyJob() {
			var jobs = [
				state.overview && state.overview.active_job,
				state.transportJob,
				state.mediaJob,
				state.nodeJob
			];
			for (var i = 0; i < jobs.length; i++) {
				var j = jobs[i];
				if (j && (j.status === 'running' || j.status === 'queued') && !st.isTerminalJobStatus(j.status))
					return j;
			}
			return null;
		}

		function isPageVisible() {
			if (state.pageLeft || document.hidden || (document.visibilityState && document.visibilityState !== 'visible')) return false;
			if (!root || !root.isConnected) return false;
			if (root.closest && root.closest('[data-tab-active="false"]')) return false;
			return root.offsetParent !== null;
		}

		function stopPolling() {
			state.pollGen += 1;
			state.pollInFlight = false;
			if (state.pollTimer) {
				window.clearInterval(state.pollTimer);
				state.pollTimer = null;
			}
			root.setAttribute('data-rx-screen-polling', '0');
		}

		function refreshDiagnosticResults() {
			return Promise.all([
				rpc.callRead({ action: 'transport_result' }),
				rpc.callRead({ action: 'media_probe_result' }),
				rpc.callRead({ action: 'node_discovery_result' })
			]).then(function(res) {
				if (res[0] && res[0].success) state.transportResult = res[0].result || null;
				if (res[1] && res[1].success) state.mediaResult = res[1].result || null;
				if (res[2] && res[2].success) state.nodeResult = res[2].result || null;
			}).catch(function() {});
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
				if (state.pollInFlight) return;
				state.pollInFlight = true;
				var wantTr = state.transportJob && !st.isTerminalJobStatus(state.transportJob.status);
				var wantMp = state.mediaJob && !st.isTerminalJobStatus(state.mediaJob.status);
				var wantNd = state.nodeJob && !st.isTerminalJobStatus(state.nodeJob.status);
				var calls = [
					rpc.callRead({ action: 'overview' }),
					wantTr ? rpc.callRead({ action: 'transport_status' }) : Promise.resolve(null),
					wantMp ? rpc.callRead({ action: 'media_probe_status' }) : Promise.resolve(null),
					wantNd ? rpc.callRead({ action: 'node_discovery_status' }) : Promise.resolve(null)
				];
				Promise.all(calls).then(function(res) {
					state.pollInFlight = false;
					if (!isPageVisible() || gen !== state.pollGen) return;
					if (res[0] && res[0].success) state.overview = res[0];
					if (res[1] && res[1].success) state.transportJob = res[1].job || null;
					if (res[2] && res[2].success) state.mediaJob = res[2].job || null;
					if (res[3] && res[3].success) state.nodeJob = res[3].job || null;
					var stillActive = hasActiveAnyJob();
					if (!stillActive) {
						stopPolling();
						refreshDiagnosticResults().then(function() { renderAll(); });
					} else {
						renderAll();
					}
				}).catch(function(err) {
					state.pollInFlight = false;
					state.lastError = tr('Network or backend error') + ': ' + String(err || '');
				});
			}, 2500);
		}

		var onVisibilityChange = function() {
			if (!root.isConnected) {
				stopPolling();
				return;
			}
			if (!isPageVisible()) {
				stopPolling();
			} else if (hasActiveAnyJob()) {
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

		function loadData(opts) {
			var forceRefresh = !opts || opts.refresh !== false;
			state.lastError = '';
			return Promise.all([
				rpc.callRead(forceRefresh ? { action: 'overview', refresh: true } : { action: 'overview' }),
				rpc.callRead({ action: 'catalog_list' })
			]).then(function(w1) {
				if (w1[0] && w1[0].success) state.overview = w1[0];
				if (w1[1] && w1[1].success && w1[1].catalog) state.catalog = w1[1].catalog;
				renderAll();
				return Promise.all([
					rpc.callRead({ action: 'services_list' }),
					rpc.callRead({ action: 'history_list', limit: 100 })
				]);
			}).then(function(w2) {
				if (w2[0] && w2[0].success) state.services = w2[0].services || [];
				if (w2[1] && w2[1].success) state.history = w2[1].history || [];
				return Promise.all([
					rpc.callRead({ action: 'transport_status' }),
					rpc.callRead({ action: 'media_probe_status' }),
					rpc.callRead({ action: 'node_discovery_status' })
				]);
			}).then(function(w3) {
				if (w3[0] && w3[0].success) state.transportJob = w3[0].job || null;
				if (w3[1] && w3[1].success) state.mediaJob = w3[1].job || null;
				if (w3[2] && w3[2].success) state.nodeJob = w3[2].job || null;
				return Promise.all([
					rpc.callRead({ action: 'transport_result' }),
					rpc.callRead({ action: 'media_probe_result' }),
					rpc.callRead({ action: 'node_discovery_result' })
				]);
			}).then(function(w4) {
				if (w4[0] && w4[0].success) state.transportResult = w4[0].result || null;
				if (w4[1] && w4[1].success) state.mediaResult = w4[1].result || null;
				if (w4[2] && w4[2].success) state.nodeResult = w4[2].result || null;
				renderAll();
				if (hasActiveAnyJob())
					startPolling();
			}).catch(function(err) {
				state.lastError = tr('Network or backend error') + ': ' + String(err || '');
				renderAll();
			});
		}

		function startTest(mode, serviceIds) {
			var payload = { action: 'start_test', mode: mode };
			if (serviceIds && serviceIds.length) payload.services = serviceIds;
			rpc.callWrite(payload).then(function(res) {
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
			rpc.callWrite({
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
				{ id: 'tspu', label: tr('TSPU & Transport') },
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
				st.statusBadge(tr(ov.status || 'idle'), statusColor)
			]);
		}

		var viewCtx = {
			state: state,
			hasActiveAnyJob: hasActiveAnyJob,
			startPolling: startPolling,
			stopPolling: stopPolling,
			loadData: loadData,
			startTest: startTest,
			safeApply: safeApply,
			renderAll: renderAll
		};

		function renderAll() {
			var body = state.tab === 'tspu' ? tspuView.renderTspuTab(viewCtx)
				: state.tab === 'services' ? servicesView.renderServices(viewCtx)
				: state.tab === 'comparison' ? servicesView.renderComparison(viewCtx)
				: state.tab === 'history' ? historyView.renderHistory(viewCtx)
				: state.tab === 'settings' ? settingsView.renderSettings(viewCtx)
				: overviewView.renderOverview(viewCtx);
			root.innerHTML = '';
			root.appendChild(renderNav());
			root.appendChild(body);
		}

		loadData();
		return root;
	};
}

return baseclass.extend({
	createDpiLabContent: createDpiLabContent,
	validateDomainInput: val.validateDomainInput,
	validateIpInput: val.validateIpInput,
	validateMediaUrlInput: val.validateMediaUrlInput,
	validateStrategyOptInput: val.validateStrategyOptInput,
	validateUtlsProfileInput: val.validateUtlsProfileInput,
	validateNodesInput: val.validateNodesInput,
	isTerminalJobStatus: st.isTerminalJobStatus
});
