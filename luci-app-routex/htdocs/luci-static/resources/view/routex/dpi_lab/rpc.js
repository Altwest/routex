'use strict';
'require baseclass';
'require fs';
'require ui';

var SUPPORTED_SCHEMA_VERSION = 1;
var warnedSchemaVersions = {};

function checkSchemaVersion(res) {
	if (!res || typeof res !== 'object')
		return res;
	if (res.schema_version == null)
		return res;
	var ver = Number(res.schema_version);
	if (ver !== SUPPORTED_SCHEMA_VERSION && !warnedSchemaVersions[String(res.schema_version)]) {
		warnedSchemaVersions[String(res.schema_version)] = true;
		var msg = 'Smart DPI Lab backend returned unsupported schema_version=' + String(res.schema_version) + ' (expected ' + SUPPORTED_SCHEMA_VERSION + '). Some fields may not render as expected.';
		if (typeof ui !== 'undefined' && ui && typeof ui.addNotification === 'function' && typeof E === 'function')
			ui.addNotification(null, E('p', {}, [ msg ]), 'warning');
	}
	return res;
}

function parseLabResponse(out) {
	try {
		return checkSchemaVersion(JSON.parse(out || '{}'));
	} catch (e) {
		return { schema_version: SUPPORTED_SCHEMA_VERSION, success: false, error: 'Invalid JSON from Smart DPI Lab' };
	}
}

function callRead(payload) {
	return fs.exec_direct('/usr/bin/routex-read', ['dpi_lab_action', JSON.stringify(payload)]).then(parseLabResponse);
}

function callWrite(payload) {
	return fs.exec_direct('/usr/bin/routex-config', ['dpi_lab_action', JSON.stringify(payload)]).then(parseLabResponse);
}

return baseclass.extend({
	SUPPORTED_SCHEMA_VERSION: SUPPORTED_SCHEMA_VERSION,
	checkSchemaVersion: checkSchemaVersion,
	callRead: callRead,
	callWrite: callWrite
});
