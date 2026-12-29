'use strict';
'require baseclass';
'require ui';
'require view.routex.dpi_lab.i18n as i18n';
'require view.routex.dpi_lab.rpc as rpc';

var tr = i18n.tr;

function renderSettings(ctx) {
	var cfg = (ctx.state.overview && ctx.state.overview.settings) || {};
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
			rpc.callWrite({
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
					ctx.loadData();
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

return baseclass.extend({
	renderSettings: renderSettings
});
