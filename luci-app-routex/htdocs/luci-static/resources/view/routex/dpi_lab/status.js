'use strict';
'require baseclass';

var TERMINAL_JOB_STATUSES = {
	completed: true,
	failed: true,
	cancelled: true,
	timeout: true,
	stopped_resource_limit: true
};

function isTerminalJobStatus(status) {
	return !!TERMINAL_JOB_STATUSES[String(status || '')];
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

function capColor(status) {
	if (status === 'supported' || status === 'available') return '#10b981';
	if (status === 'not_configured' || status === 'not_tested') return '#f59e0b';
	return '#64748b';
}

function classColor(cls) {
	if (cls === 'open') return '#10b981';
	if (cls === 'sni' || cls === 'tlsstall') return '#f59e0b';
	if (cls === 'freeze' || cls === 'ipdrop') return '#ef4444';
	return '#64748b';
}

function ensureResponsiveStyles() {
	if (typeof document === 'undefined' || !document.head || document.getElementById('rx-dpi-lab-tspu-css'))
		return;
	var st = document.createElement('style');
	st.id = 'rx-dpi-lab-tspu-css';
	st.textContent =
		'.rx-diag-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:10px;}' +
		'.rx-diag-row{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}' +
		'.rx-table-wrap{width:100%;overflow-x:auto;-webkit-overflow-scrolling:touch;}' +
		'.rx-diag-section{display:flex;flex-direction:column;gap:10px;padding:12px;border:1px solid rgba(148,163,184,0.25);border-radius:8px;}' +
		'@media (max-width: 768px){' +
		'  .rx-diag-row{flex-direction:column;align-items:stretch;}' +
		'  .rx-diag-row input,.rx-diag-row select,.rx-diag-row textarea,.rx-diag-row button{width:100% !important;max-width:100% !important;box-sizing:border-box;}' +
		'}';
	document.head.appendChild(st);
}

function fallbackCopyText(str) {
	if (typeof document === 'undefined' || !document.body) return false;
	try {
		var ta = document.createElement('textarea');
		ta.value = str;
		ta.setAttribute('readonly', 'readonly');
		ta.style.position = 'fixed';
		ta.style.opacity = '0';
		document.body.appendChild(ta);
		ta.select();
		var ok = document.execCommand('copy');
		document.body.removeChild(ta);
		return !!ok;
	} catch (e) {
		return false;
	}
}

function copyTextToClipboard(text) {
	var str = String(text || '');
	if (typeof navigator !== 'undefined' && navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
		return navigator.clipboard.writeText(str).then(function() { return true; }).catch(function() {
			return fallbackCopyText(str);
		});
	}
	return Promise.resolve(fallbackCopyText(str));
}

function formatDiagnosticTextReport(kind, res) {
	if (!res) return '';
	var lines = ['RouteX DPI Lab Report (' + kind + ')'];
	if (kind === 'transport') {
		lines.push('Domain: ' + (res.domain || '—'));
		lines.push('IP: ' + (res.ip || '—') + ' (' + (res.family || 'ipv4') + ')');
		lines.push('Class: ' + ((res.class || []).join(', ') || 'inconclusive'));
		lines.push('Confidence: ' + (res.confidence || 0) + '%');
		lines.push('Recommendation: ' + (res.recommendation || 'retry_later'));
		if (res.baseline) {
			lines.push('Baseline: TCP=' + (res.baseline.tcp_ok ? 'OK' : 'FAIL') + ', TLS=' + (res.baseline.tls_ok ? 'OK' : 'FAIL') + ', HTTP=' + (res.baseline.http_code || 0));
		}
		if (res.evidence && res.evidence.length) {
			lines.push('Evidence:');
			res.evidence.forEach(function(ev) { lines.push('  - ' + ev); });
		}
	} else if (kind === 'media_probe') {
		lines.push('Domain: ' + (res.domain || '—'));
		lines.push('URL Status: ' + (res.url_status || '—'));
		lines.push('Data Phase: ' + (res.data_phase || 'inconclusive'));
		lines.push('HTTP: ' + (res.http_code || 0) + ', Content-Type: ' + (res.content_type || '—'));
		lines.push('Bytes: ' + (res.bytes_received || 0) + ', Speed: ' + (res.speed_kbps || 0) + ' KB/s, TTFB: ' + (res.ttfb_ms || 0) + ' ms');
		lines.push('Stall: ' + (res.stall ? 'yes' : 'no'));
	} else if (kind === 'node_discovery') {
		lines.push('Sources: ' + ((res.source || []).join(', ') || '—'));
		lines.push('Nodes (' + ((res.nodes || []).length) + '):');
		(res.nodes || []).forEach(function(n) {
			lines.push('  - ' + (n.hostname || '—') + ' [' + ((n.ips || []).join(', ')) + '] (' + (n.family || 'ipv4') + ', ' + (n.kind || 'unknown') + ', tcp443=' + (n.tcp443 || 'not_tested') + ')');
		});
		if (res.warnings && res.warnings.length) lines.push('Warnings: ' + res.warnings.join('; '));
	}
	return lines.join('\n');
}

return baseclass.extend({
	TERMINAL_JOB_STATUSES: TERMINAL_JOB_STATUSES,
	isTerminalJobStatus: isTerminalJobStatus,
	scoreColor: scoreColor,
	statusBadge: statusBadge,
	capColor: capColor,
	classColor: classColor,
	ensureResponsiveStyles: ensureResponsiveStyles,
	copyTextToClipboard: copyTextToClipboard,
	formatDiagnosticTextReport: formatDiagnosticTextReport
});
