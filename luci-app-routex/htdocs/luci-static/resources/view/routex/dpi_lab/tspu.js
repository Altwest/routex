'use strict';
'require baseclass';
'require ui';
'require view.routex.dpi_lab.i18n as i18n';
'require view.routex.dpi_lab.rpc as rpc';
'require view.routex.dpi_lab.validators as val';
'require view.routex.dpi_lab.status as st';

var tr = i18n.tr;

function renderCopyActions(kind, resObj) {
	if (!resObj) return '';
	function doSafeExport(asText) {
		rpc.callRead({ action: 'diagnostics_export', kind: kind, data: resObj }).then(function(exp) {
			if (!exp || !exp.success) {
				var errMsg = (exp && (exp.message || exp.error)) || tr('Export failed');
				ui.addNotification(null, E('p', {}, [ tr('Export failed') + ': ' + errMsg ]), 'error');
				return;
			}
			var content = asText ? String(exp.text_report || '') : String(exp.json_report || '');
			window.__rxLastCopied = content;
			st.copyTextToClipboard(content).then(function(ok) {
				ui.addNotification(null, E('p', {}, [ tr(ok ? 'Copied to clipboard.' : 'Copy failed.') ]), ok ? 'info' : 'warning');
			});
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, [ tr('Export failed') + ': ' + String(err || '') ]), 'error');
		});
	}
	return E('div', { 'class': 'rx-diag-row', style: 'margin-top:4px;' }, [
		E('button', {
			type: 'button',
			'class': 'btn cbi-button-neutral',
			'data-action': 'copy-json',
			'data-kind': kind,
			click: function() { doSafeExport(false); }
		}, tr('Copy JSON')),
		E('button', {
			type: 'button',
			'class': 'btn cbi-button-neutral',
			'data-action': 'copy-text',
			'data-kind': kind,
			click: function() { doSafeExport(true); }
		}, tr('Copy Text Report'))
	]);
}

function renderJobStatusBanner(job) {
	if (!job) return '';
	var jst = String(job.status || '');
	if (jst === 'running' || jst === 'queued') {
		var stepTxt = job.current_step ? (job.current_step + ' (' + (job.completed_steps || 0) + '/' + (job.total_steps || 1) + ')') : jst;
		return E('div', { 'data-job-banner': 'running', style: 'padding:6px 10px;border:1px solid #3b82f6;border-radius:6px;background:rgba(59,130,246,0.08);font-size:12px;word-break:break-word;overflow-wrap:anywhere;' }, [
			st.statusBadge(jst, '#3b82f6'), ' ', stepTxt
		]);
	}
	if (jst === 'failed' || jst === 'cancelled' || jst === 'timeout' || jst === 'stopped_resource_limit') {
		var wd = job.watchdog_triggered ? ' [watchdog]' : '';
		var msg = job.error || (jst === 'cancelled' ? 'Job cancelled by user' : ('Job ended with status: ' + jst));
		var color = jst === 'cancelled' ? '#f59e0b' : '#ef4444';
		return E('div', { 'data-job-banner': jst, style: 'padding:6px 10px;border:1px solid ' + color + ';border-radius:6px;background:rgba(239,68,68,0.08);color:' + color + ';font-size:12px;word-break:break-word;overflow-wrap:anywhere;' }, [
			st.statusBadge(jst + wd, color), ' ', msg,
			E('div', { style: 'margin-top:4px;opacity:0.9;' }, tr('If a job failed due to a temporary network glitch or watchdog timeout, retry the diagnostic first; change configuration only after repeated confirmed failures.'))
		]);
	}
	return '';
}

function renderTspuTab(ctx) {
	var state = ctx.state;
	var ov = state.overview || {};
	var ipv6Cap = ov.ipv6 || { supported: false, status: 'not_configured', has_global_address: false, has_default_route: false, reason: '' };
	var utlsCap = ov.utls || { available: false, status: 'unsupported', profiles: [], fallback: 'curl' };
	var caps = ov.capabilities || { nft: false, nf_conntrack: false };
	var comps = (ov.sandbox && ov.sandbox.components) || {};
	var activeJob = ctx.hasActiveAnyJob();
	var f = state.diagForm;

	var errBanner = state.lastError
		? E('div', { style: 'padding:8px 10px;border:1px solid #ef4444;border-radius:6px;background:rgba(239,68,68,0.1);color:#ef4444;font-size:12px;word-break:break-word;overflow-wrap:anywhere;' }, state.lastError)
		: E('div');

	var guidanceNotes = [
		tr('Safe read-only baseline check: does not modify /etc/config/routex or apply strategies automatically.')
	];
	if (!(comps.zapret && comps.zapret.installed) && !(comps.zapret2 && comps.zapret2.installed))
		guidanceNotes.push(tr('Optional components (Zapret / Zapret 2 / utlscurl / nf_conntrack) are not required for read-only baseline, DNS, media probe, and manual node checks.'));
	if (!ipv6Cap.supported)
		guidanceNotes.push(tr('IPv6 is not configured on WAN (IPv4 diagnostics work normally; IPv6 checks are honestly marked not_tested).'));
	var guidanceBox = E('div', { 'data-empty-state': 'tspu-guidance', style: 'padding:8px 10px;border:1px solid rgba(59,130,246,0.3);border-radius:6px;background:rgba(59,130,246,0.06);font-size:12px;display:flex;flex-direction:column;gap:4px;' },
		guidanceNotes.map(function(line) { return E('div', {}, line); })
	);

	// --- 1. Transport Diagnostics ---
	var svcSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:140px;' }, [
		E('option', { value: '' }, '— ' + tr('Service') + ' —')
	].concat((state.services || []).map(function(s) {
		return E('option', { value: s.id, selected: f.trService === s.id ? 'selected' : null }, s.name);
	})));
	var domInp = E('input', { type: 'text', 'class': 'cbi-input-text', value: f.trDomain, placeholder: 'www.youtube.com', style: 'min-width:180px;' });
	svcSel.addEventListener('change', function() {
		f.trService = svcSel.value;
		var found = (state.services || []).find(function(s) { return s.id === svcSel.value; });
		if (found && found.domains && found.domains[0]) {
			f.trDomain = found.domains[0];
			domInp.value = f.trDomain;
		}
	});
	domInp.addEventListener('input', function() { f.trDomain = domInp.value; });

	var trCompSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:130px;' }, [
		E('option', { value: 'zapret', selected: f.trComponent === 'zapret' ? 'selected' : null }, 'Zapret (nfqws)'),
		E('option', { value: 'zapret2', selected: f.trComponent === 'zapret2' ? 'selected' : null }, 'Zapret 2 (nfqws2)')
	]);
	var trStratSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:200px;max-width:300px;' });
	var trStratInp = E('input', { type: 'text', 'class': 'cbi-input-text', value: f.trStrategyOpt, placeholder: tr('Strategy (optional)'), style: 'min-width:220px;flex:1;' });
	function populateTrStrats() {
		var list = (state.catalog && state.catalog[trCompSel.value]) || [];
		trStratSel.innerHTML = '';
		trStratSel.appendChild(E('option', { value: '' }, tr('Without strategy (baseline only)')));
		list.forEach(function(c) {
			trStratSel.appendChild(E('option', { value: c.id, selected: f.trStrategyId === c.id ? 'selected' : null }, c.name));
		});
	}
	populateTrStrats();
	trCompSel.addEventListener('change', function() { f.trComponent = trCompSel.value; f.trStrategyId = ''; populateTrStrats(); });
	trStratSel.addEventListener('change', function() {
		f.trStrategyId = trStratSel.value;
		var list = (state.catalog && state.catalog[trCompSel.value]) || [];
		var c = list.find(function(x) { return x.id === trStratSel.value; });
		f.trStrategyOpt = c ? c.opt : '';
		trStratInp.value = f.trStrategyOpt;
	});
	trStratInp.addEventListener('input', function() { f.trStrategyOpt = trStratInp.value; });
	var trUtlsSel = E('select', { 'class': 'cbi-input-select', 'data-field': 'tr_utls', style: 'min-width:140px;' },
		val.UTLS_ALLOWED_PROFILES.map(function(p) {
			return E('option', { value: p, selected: f.trUtls === p ? 'selected' : null },
				'uTLS: ' + p + (utlsCap.available ? '' : ' (curl fallback)'));
		})
	);
	trUtlsSel.addEventListener('change', function() { f.trUtls = trUtlsSel.value; });

	var trRunning = state.transportJob && (state.transportJob.status === 'running' || state.transportJob.status === 'queued');
	var trStartBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-apply',
		click: function() {
			if (ctx.hasActiveAnyJob()) {
				ui.addNotification(null, E('p', tr('Another DPI Lab job is already running.')), 'warning');
				return;
			}
			var dv = val.validateDomainInput(f.trDomain);
			if (!dv.ok) { ui.addNotification(null, E('p', dv.error), 'error'); return; }
			var sv = val.validateStrategyOptInput(f.trStrategyOpt);
			if (!sv.ok) { ui.addNotification(null, E('p', sv.error), 'error'); return; }
			var uv = val.validateUtlsProfileInput(f.trUtls);
			if (!uv.ok) { ui.addNotification(null, E('p', uv.error), 'error'); return; }
			rpc.callWrite({
				action: 'transport_start',
				domain: dv.value,
				component: f.trComponent,
				strategy_id: f.trStrategyId || undefined,
				strategy_opt: sv.value || undefined,
				utls_profile: uv.value
			}).then(function(res) {
				if (res && res.success) {
					state.transportJob = res.job;
					ctx.renderAll();
					ctx.startPolling();
				} else {
					ui.addNotification(null, E('p', (res && (res.message || res.error)) || tr('Failed to start test')), 'error');
				}
			}).catch(function(e) {
				state.lastError = tr('Network or backend error') + ': ' + String(e);
				ctx.renderAll();
			});
		}
	}, tr('Run'));
	if (activeJob) trStartBtn.disabled = true;
	var trStopBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-reset',
		click: function() {
			rpc.callWrite({ action: 'transport_cancel', job_id: state.transportJob ? state.transportJob.job_id : undefined }).then(function() { ctx.loadData(); });
		}
	}, tr('Stop'));
	var trRefreshBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-neutral',
		click: function() { ctx.loadData(); }
	}, tr('Refresh Status'));

	var trRes = state.transportResult;
	var trBody = E('div', { style: 'font-size:12px;opacity:0.8;' }, tr('No diagnostic result yet.'));
	if (trRes && trRes.type === 'transport_result') {
		var fam4 = (trRes.families && trRes.families.ipv4) || null;
		var fam6 = (trRes.families && trRes.families.ipv6) || { family: 'ipv6', status: 'not_tested', reason: ipv6Cap.reason || '' };
		var cSni = (trRes.sni_probe && trRes.sni_probe.correct_sni) || {};
		var fSni = (trRes.sni_probe && trRes.sni_probe.foreign_sni) || {};
		var base = trRes.baseline || {};
		var vol = trRes.volume_probe || {};
		trBody = E('div', { style: 'display:flex;flex-direction:column;gap:8px;' }, [
			E('div', { style: 'display:flex;flex-wrap:wrap;gap:6px;align-items:center;' },
				(trRes.class || []).map(function(c) { return st.statusBadge(c, st.classColor(c)); }).concat([
					st.statusBadge(tr('Confidence') + ': ' + (trRes.confidence || 0) + '%', '#3b82f6'),
					st.statusBadge(tr('Recommendation') + ': ' + (trRes.recommendation || 'retry_later'), '#0f766e'),
					E('span', { style: 'font-size:12px;' }, (trRes.domain || '') + (trRes.ip ? (' (' + trRes.ip + ')') : ''))
				])
			),
			E('div', { 'class': 'rx-diag-grid' }, [
				E('div', { style: 'padding:8px;border:1px solid rgba(148,163,184,0.2);border-radius:6px;font-size:12px;' }, [
					E('strong', {}, 'IPv4: '),
					st.statusBadge(fam4 ? (fam4.status || 'tested') : 'tested', fam4 && fam4.status === 'not_tested' ? '#f59e0b' : '#3b82f6'),
					E('div', {}, 'Baseline: TCP=' + (base.tcp_ok ? 'OK' : 'FAIL') + ', TLS=' + (base.tls_ok ? 'OK' : 'FAIL') + ', HTTP=' + (base.http_code || 0) + ', ' + (base.elapsed_ms || 0) + ' ms')
				]),
				E('div', { style: 'padding:8px;border:1px solid rgba(148,163,184,0.2);border-radius:6px;font-size:12px;' }, [
					E('strong', {}, 'IPv6: '),
					st.statusBadge(fam6.status === 'not_tested' ? 'not_tested' : (fam6.status || 'not_tested'), fam6.status === 'tested' ? '#3b82f6' : '#f59e0b'),
					E('div', {}, fam6.status === 'not_tested' ? (fam6.reason || 'not_tested') : ('Class: ' + (fam6.class || []).join(', ')))
				])
			]),
			E('div', { 'class': 'rx-table-wrap' }, [
				E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, 'SNI / Probe'),
						E('th', { 'class': 'th' }, 'TCP'),
						E('th', { 'class': 'th' }, 'TLS / Reply'),
						E('th', { 'class': 'th' }, 'Code / Class')
					]),
					E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td' }, tr('Correct SNI') + ' (' + (cSni.host || trRes.domain || '') + ')'),
						E('td', { 'class': 'td' }, cSni.tcp_ok ? 'OK' : 'FAIL'),
						E('td', { 'class': 'td' }, cSni.tls_ok ? 'OK' : 'FAIL'),
						E('td', { 'class': 'td' }, 'rc=' + (cSni.curl_rc || 0) + ' / ' + (cSni.tls_class || '—'))
					]),
					E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td' }, tr('Foreign SNI') + ' (' + (fSni.host || 'www.cloudflare.com') + ')'),
						E('td', { 'class': 'td' }, fSni.tcp_ok ? 'OK' : 'FAIL'),
						E('td', { 'class': 'td' }, fSni.tls_replied ? 'replied' : (fSni.tls_ok ? 'OK' : 'FAIL')),
						E('td', { 'class': 'td' }, 'rc=' + (fSni.curl_rc || 0) + ' / ' + (fSni.tls_class || '—'))
					]),
					E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td' }, tr('Volume Probe')),
						E('td', { 'class': 'td' }, (vol.bytes || 0) + ' B'),
						E('td', { 'class': 'td' }, vol.confirmed ? ('stall @ ' + (vol.stall_after_bytes || 0) + ' B') : 'no stall'),
						E('td', { 'class': 'td' }, (vol.speed_kbps || 0) + ' KB/s')
					])
				])
			]),
			E('ul', { style: 'margin:0;padding-left:18px;font-size:12px;word-break:break-word;overflow-wrap:anywhere;' },
				(trRes.evidence || []).map(function(ev) { return E('li', {}, ev); })
			),
			renderCopyActions('transport', trRes)
		]);
	}

	var trSec = E('div', { 'class': 'rx-diag-section', 'data-section': 'transport' }, [
		E('h4', { style: 'margin:0;' }, tr('Transport Diagnostics')),
		E('div', { 'class': 'rx-diag-row' }, [ svcSel, domInp, trCompSel, trUtlsSel, trStratSel, trStratInp ]),
		E('div', { 'class': 'rx-diag-row' }, [ trStartBtn, trStopBtn, trRefreshBtn, trRunning ? st.statusBadge('running', '#3b82f6') : '' ]),
		renderJobStatusBanner(state.transportJob),
		trBody
	]);

	// --- 2. Media Probe ---
	var mpUrlInp = E('input', { type: 'text', 'class': 'cbi-input-text', value: f.mpUrl, placeholder: 'https://rr1---sn-....googlevideo.com/videoplayback?...', style: 'min-width:260px;flex:1;' });
	mpUrlInp.addEventListener('input', function() { f.mpUrl = mpUrlInp.value; });
	var mpFamSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:110px;' }, [
		E('option', { value: 'auto', selected: f.mpFamily === 'auto' ? 'selected' : null }, 'auto'),
		E('option', { value: 'ipv4', selected: f.mpFamily === 'ipv4' ? 'selected' : null }, 'IPv4'),
		E('option', { value: 'ipv6', selected: f.mpFamily === 'ipv6' ? 'selected' : null }, 'IPv6')
	]);
	mpFamSel.addEventListener('change', function() { f.mpFamily = mpFamSel.value; });
	var mpCompSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:130px;' }, [
		E('option', { value: 'zapret', selected: f.mpComponent === 'zapret' ? 'selected' : null }, 'Zapret (nfqws)'),
		E('option', { value: 'zapret2', selected: f.mpComponent === 'zapret2' ? 'selected' : null }, 'Zapret 2 (nfqws2)')
	]);
	var mpStratSel = E('select', { 'class': 'cbi-input-select', 'data-field': 'mp_strategy_sel', style: 'min-width:200px;max-width:300px;' });
	var mpStratInp = E('input', { type: 'text', 'class': 'cbi-input-text', 'data-field': 'mp_strategy_opt', value: f.mpStrategyOpt, placeholder: tr('Strategy (optional)'), style: 'min-width:220px;flex:1;' });
	function populateMpStrats() {
		var list = (state.catalog && state.catalog[mpCompSel.value]) || [];
		mpStratSel.innerHTML = '';
		mpStratSel.appendChild(E('option', { value: '' }, tr('Without strategy (baseline only)')));
		list.forEach(function(c) {
			mpStratSel.appendChild(E('option', { value: c.id, selected: f.mpStrategyId === c.id ? 'selected' : null }, c.name));
		});
	}
	populateMpStrats();
	mpCompSel.addEventListener('change', function() { f.mpComponent = mpCompSel.value; f.mpStrategyId = ''; populateMpStrats(); });
	mpStratSel.addEventListener('change', function() {
		f.mpStrategyId = mpStratSel.value;
		var list = (state.catalog && state.catalog[mpCompSel.value]) || [];
		var c = list.find(function(x) { return x.id === mpStratSel.value; });
		f.mpStrategyOpt = c ? c.opt : '';
		mpStratInp.value = f.mpStrategyOpt;
	});
	mpStratInp.addEventListener('input', function() { f.mpStrategyOpt = mpStratInp.value; });

	var mpRunning = state.mediaJob && (state.mediaJob.status === 'running' || state.mediaJob.status === 'queued');
	var mpStartBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-apply',
		click: function() {
			if (ctx.hasActiveAnyJob()) {
				ui.addNotification(null, E('p', tr('Another DPI Lab job is already running.')), 'warning');
				return;
			}
			var uv = val.validateMediaUrlInput(f.mpUrl);
			if (!uv.ok) { ui.addNotification(null, E('p', uv.error), 'error'); return; }
			var sv = val.validateStrategyOptInput(f.mpStrategyOpt);
			if (!sv.ok) { ui.addNotification(null, E('p', sv.error), 'error'); return; }
			var fam = f.mpFamily === 'auto' ? (ipv6Cap.supported ? 'ipv6' : 'ipv4') : f.mpFamily;
			rpc.callWrite({
				action: 'media_probe_start',
				url: uv.value,
				bytes: 262144,
				family: fam,
				component: f.mpComponent,
				strategy_id: f.mpStrategyId || undefined,
				strategy_opt: sv.value || undefined
			}).then(function(res) {
				if (res && res.success) {
					state.mediaJob = res.job;
					ctx.renderAll();
					ctx.startPolling();
				} else {
					ui.addNotification(null, E('p', (res && (res.message || res.error)) || tr('Failed to start test')), 'error');
				}
			}).catch(function(e) {
				state.lastError = tr('Network or backend error') + ': ' + String(e);
				ctx.renderAll();
			});
		}
	}, tr('Run'));
	if (activeJob) mpStartBtn.disabled = true;
	var mpStopBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-reset',
		click: function() {
			rpc.callWrite({ action: 'media_probe_cancel', job_id: state.mediaJob ? state.mediaJob.job_id : undefined }).then(function() { ctx.loadData(); });
		}
	}, tr('Stop'));

	var mpRes = state.mediaResult;
	var mpBody = E('div', { style: 'font-size:12px;opacity:0.8;' }, tr('No diagnostic result yet.'));
	if (mpRes && mpRes.type === 'media_probe_result') {
		var dp = mpRes.data_phase || 'inconclusive';
		var mpColor = dp === 'complete' ? '#10b981'
			: (dp === 'sabr_ump_control_response' ? '#3b82f6'
			: (dp === 'partial' || dp === 'expired_url' ? '#f59e0b'
			: (dp === 'data_stall' || dp === 'tls_failure' || dp === 'tcp_failure' ? '#ef4444' : '#64748b')));
		var mpNote = dp === 'complete' ? tr('Full media stream received')
			: (dp === 'partial' ? tr('Partial Range response')
			: (dp === 'data_stall' ? tr('Data phase stall detected')
			: (dp === 'sabr_ump_control_response' ? tr('SABR/UMP control response: short GET Range is normal for SABR/UMP players and is NOT a data stall.')
			: (dp === 'expired_url' ? tr('Fresh URL required: link has expired. Copy a fresh videoplayback URL from DevTools.')
			: tr('Unsupported or inconclusive')))));
		mpBody = E('div', { style: 'display:flex;flex-direction:column;gap:8px;' }, [
			E('div', { style: 'display:flex;flex-wrap:wrap;gap:6px;align-items:center;' }, [
				st.statusBadge(dp, mpColor),
				st.statusBadge('HTTP ' + (mpRes.http_code || 0), '#3b82f6'),
				st.statusBadge(mpRes.family || 'ipv4', '#64748b'),
				mpRes.stall ? st.statusBadge('STALL', '#ef4444') : ''
			]),
			E('div', { style: 'padding:8px;border-radius:6px;background:rgba(148,163,184,0.12);font-size:12px;' }, mpNote),
			E('div', { 'class': 'rx-diag-grid', style: 'font-size:12px;' }, [
				E('div', {}, 'URL status: ' + (mpRes.url_status || '—')),
				E('div', {}, 'Content-Type: ' + (mpRes.content_type || '—')),
				E('div', {}, 'TTFB: ' + (mpRes.ttfb_ms || 0) + ' ms'),
				E('div', {}, 'Bytes: ' + (mpRes.bytes_received || 0) + ' B'),
				E('div', {}, 'Speed: ' + (mpRes.speed_kbps || 0) + ' KB/s'),
				E('div', {}, 'Strategy probe: ' + ((mpRes.strategy_probe && mpRes.strategy_probe.status) || 'skipped'))
			]),
			renderCopyActions('media_probe', mpRes)
		]);
	}

	var mpSec = E('div', { 'class': 'rx-diag-section', 'data-section': 'media_probe' }, [
		E('h4', { style: 'margin:0;' }, tr('Media Probe')),
		E('div', { 'class': 'rx-diag-row' }, [ mpUrlInp, mpFamSel, mpCompSel ]),
		E('div', { 'class': 'rx-diag-row' }, [ mpStratSel, mpStratInp ]),
		E('div', { 'class': 'rx-diag-row' }, [ mpStartBtn, mpStopBtn, mpRunning ? st.statusBadge('running', '#3b82f6') : '' ]),
		renderJobStatusBanner(state.mediaJob),
		mpBody
	]);

	// --- 3. Node Discovery ---
	var ndManInp = E('input', { type: 'text', 'class': 'cbi-input-text', value: f.ndManual, placeholder: 'rr1---sn-....googlevideo.com', style: 'min-width:220px;flex:1;' });
	ndManInp.addEventListener('input', function() { f.ndManual = ndManInp.value; });
	var ndImpTxt = E('textarea', { 'class': 'cbi-input-textarea', rows: 2, placeholder: tr('Import node list (one per line)'), style: 'width:100%;max-width:520px;' }, f.ndImport);
	ndImpTxt.addEventListener('input', function() { f.ndImport = ndImpTxt.value; });
	var ndMaxInp = E('input', { type: 'number', min: 1, max: 32, value: f.ndMaxNodes, 'class': 'cbi-input-text', style: 'width:80px;' });
	ndMaxInp.addEventListener('input', function() { f.ndMaxNodes = Math.max(1, Math.min(32, Number(ndMaxInp.value) || 12)); });

	var chkMan = E('input', { type: 'checkbox', checked: f.ndUseManual ? 'checked' : null });
	chkMan.addEventListener('change', function() { f.ndUseManual = chkMan.checked; });
	var chkDns = E('input', { type: 'checkbox', 'data-field': 'nd_use_dns', checked: f.ndUseDns ? 'checked' : null });
	chkDns.addEventListener('change', function() { f.ndUseDns = chkDns.checked; });
	var chkTcp = E('input', { type: 'checkbox', 'data-field': 'nd_check_tcp443', checked: f.ndCheckTcp443 ? 'checked' : null });
	chkTcp.addEventListener('change', function() { f.ndCheckTcp443 = chkTcp.checked; });
	var chkCt = E('input', { type: 'checkbox', checked: (f.ndUseConntrack && caps.nf_conntrack) ? 'checked' : null });
	if (!caps.nf_conntrack) chkCt.disabled = true;
	chkCt.addEventListener('change', function() { f.ndUseConntrack = chkCt.checked; });

	var ndRunning = state.nodeJob && (state.nodeJob.status === 'running' || state.nodeJob.status === 'queued');
	var ndStartBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-apply',
		click: function() {
			if (ctx.hasActiveAnyJob()) {
				ui.addNotification(null, E('p', tr('Another DPI Lab job is already running.')), 'warning');
				return;
			}
			var mv = val.validateNodesInput(f.ndUseManual ? f.ndManual : '');
			if (!mv.ok) { ui.addNotification(null, E('p', mv.error), 'error'); return; }
			var iv = val.validateNodesInput(f.ndImport);
			if (!iv.ok) { ui.addNotification(null, E('p', iv.error), 'error'); return; }
			rpc.callWrite({
				action: 'node_discovery_start',
				manual_nodes: mv.items,
				import_text: iv.text,
				use_dns: !!f.ndUseDns,
				use_conntrack: !!(f.ndUseConntrack && caps.nf_conntrack),
				check_tcp443: !!f.ndCheckTcp443,
				max_nodes: f.ndMaxNodes
			}).then(function(res) {
				if (res && res.success) {
					state.nodeJob = res.job;
					ctx.renderAll();
					ctx.startPolling();
				} else {
					ui.addNotification(null, E('p', (res && (res.message || res.error)) || tr('Failed to start test')), 'error');
				}
			}).catch(function(e) {
				state.lastError = tr('Network or backend error') + ': ' + String(e);
				ctx.renderAll();
			});
		}
	}, tr('Run'));
	if (activeJob) ndStartBtn.disabled = true;
	var ndStopBtn = E('button', {
		type: 'button',
		'class': 'btn cbi-button-reset',
		click: function() {
			rpc.callWrite({ action: 'node_discovery_cancel', job_id: state.nodeJob ? state.nodeJob.job_id : undefined }).then(function() { ctx.loadData(); });
		}
	}, tr('Stop'));

	var ndRes = state.nodeResult;
	var ndBody = E('div', { style: 'font-size:12px;opacity:0.8;' }, tr('No diagnostic result yet.'));
	if (ndRes && ndRes.type === 'node_discovery_result') {
		ndBody = E('div', { style: 'display:flex;flex-direction:column;gap:8px;' }, [
			E('div', { 'class': 'rx-table-wrap' }, [
				E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, 'Hostname'),
						E('th', { 'class': 'th' }, 'IP'),
						E('th', { 'class': 'th' }, 'Family'),
						E('th', { 'class': 'th' }, 'Kind'),
						E('th', { 'class': 'th' }, 'TCP 443'),
						E('th', { 'class': 'th' }, 'Bytes')
					])
				].concat((ndRes.nodes || []).map(function(n) {
					var kColor = n.kind === 'google' ? '#10b981' : (n.kind === 'ggc' ? '#3b82f6' : (n.kind === 'fake_ip' ? '#f59e0b' : '#64748b'));
					return E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td' }, n.hostname || '—'),
						E('td', { 'class': 'td' }, (n.ips || []).join(', ')),
						E('td', { 'class': 'td' }, n.family || 'ipv4'),
						E('td', { 'class': 'td' }, st.statusBadge(n.kind || 'unknown', kColor)),
						E('td', { 'class': 'td' }, st.statusBadge(n.tcp443 || 'not_tested', n.tcp443 === 'reachable' ? '#10b981' : (n.tcp443 === 'unreachable' ? '#ef4444' : '#f59e0b'))),
						E('td', { 'class': 'td' }, String(n.bytes_seen || 0))
					]);
				})))
			]),
			(ndRes.warnings && ndRes.warnings.length) ? E('div', { style: 'font-size:12px;color:#f59e0b;word-break:break-word;overflow-wrap:anywhere;' }, tr('Warnings') + ': ' + ndRes.warnings.join('; ')) : '',
			(ndRes.filtered && ndRes.filtered.length) ? E('div', { style: 'font-size:12px;opacity:0.75;' }, tr('Filtered entries') + ': ' + ndRes.filtered.length) : '',
			renderCopyActions('node_discovery', ndRes)
		]);
	}

	var ndSec = E('div', { 'class': 'rx-diag-section', 'data-section': 'node_discovery' }, [
		E('h4', { style: 'margin:0;' }, tr('Node Discovery')),
		E('div', { 'class': 'rx-diag-row' }, [ ndManInp, E('label', {}, [ tr('Max nodes') + ': ', ndMaxInp ]) ]),
		ndImpTxt,
		E('div', { 'class': 'rx-diag-row', style: 'font-size:12px;' }, [
			E('label', {}, [ chkMan, ' manual' ]),
			E('label', {}, [ chkDns, ' DNS' ]),
			E('label', {}, [ chkTcp, ' TCP 443' ]),
			E('label', {}, [ chkCt, ' /proc/net/nf_conntrack ', caps.nf_conntrack ? st.statusBadge('supported', '#10b981') : st.statusBadge('unsupported', '#64748b') ])
		]),
		E('div', { 'class': 'rx-diag-row' }, [ ndStartBtn, ndStopBtn, ndRunning ? st.statusBadge('running', '#3b82f6') : '' ]),
		renderJobStatusBanner(state.nodeJob),
		ndBody
	]);

	// --- 4. Environment Capabilities ---
	var capSec = E('div', { 'class': 'rx-diag-section', 'data-section': 'capabilities' }, [
		E('h4', { style: 'margin:0;' }, tr('Environment Capabilities')),
		E('div', { 'class': 'rx-diag-grid', style: 'font-size:12px;' }, [
			E('div', {}, [ 'IPv6 capability: ', st.statusBadge(ipv6Cap.status || 'not_configured', st.capColor(ipv6Cap.status)) ]),
			E('div', {}, [ 'Global IPv6: ', st.statusBadge(ipv6Cap.has_global_address ? 'supported' : 'not_configured', st.capColor(ipv6Cap.has_global_address ? 'supported' : 'not_configured')) ]),
			E('div', {}, [ 'IPv6 default route: ', st.statusBadge(ipv6Cap.has_default_route ? 'supported' : 'not_configured', st.capColor(ipv6Cap.has_default_route ? 'supported' : 'not_configured')) ]),
			E('div', {}, [ 'uTLS (utlscurl): ', st.statusBadge(utlsCap.available ? 'supported' : 'unsupported', st.capColor(utlsCap.available ? 'supported' : 'unsupported')), ' (fallback: ' + (utlsCap.fallback || 'curl') + ')' ]),
			E('div', {}, [ 'uTLS profiles: ', (utlsCap.profiles && utlsCap.profiles.length) ? utlsCap.profiles.join(', ') : 'none (curl fallback)' ]),
			E('div', {}, [ '/proc/net/nf_conntrack: ', st.statusBadge(caps.nf_conntrack ? 'supported' : 'unsupported', st.capColor(caps.nf_conntrack ? 'supported' : 'unsupported')) ]),
			E('div', {}, [ 'nftables: ', st.statusBadge(caps.nft ? 'supported' : 'unsupported', st.capColor(caps.nft ? 'supported' : 'unsupported')) ]),
			E('div', {}, [ 'Zapret / Zapret 2: ', st.statusBadge((comps.zapret && comps.zapret.installed) ? 'supported' : 'unsupported', st.capColor((comps.zapret && comps.zapret.installed) ? 'supported' : 'unsupported')), ' / ', st.statusBadge((comps.zapret2 && comps.zapret2.installed) ? 'supported' : 'unsupported', st.capColor((comps.zapret2 && comps.zapret2.installed) ? 'supported' : 'unsupported')) ])
		])
	]);

	return E('div', { style: 'display:flex;flex-direction:column;gap:14px;' }, [ errBanner, guidanceBox, trSec, mpSec, ndSec, capSec ]);
}

return baseclass.extend({
	renderTspuTab: renderTspuTab
});
