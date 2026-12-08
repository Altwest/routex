let history = require("config.history");
let locks = require("service.operation_lock");

function fail(error) {
	return { success: false, error };
}

function dispatch(request) {
	if (request.action == "list")
		return history.list_snapshots();
	if (request.action == "snapshot")
		return history.snapshot_current(request.source || "manual");
	if (request.action == "verify")
		return history.verify_snapshot(request.id);
	if (request.action == "restore")
		return history.restore_snapshot(request.id);
	if (request.action == "overlay_backup_info")
		return history.overlay_backup_info();
	if (request.action == "overlay_backup_create")
		return history.overlay_backup_create();
	if (request.action == "overlay_backup_restore")
		return history.overlay_backup_restore();
	return fail("unsupported_action");
}

const OVERLAY_BACKUP_ACTIONS = [ "overlay_backup_info", "overlay_backup_create", "overlay_backup_restore" ];

function action(text, allow_overlay_backup) {
	if (type(text) != "string" || length(text) > 65536)
		return fail("invalid_request");
	let request;
	try {
		request = json(text);
	}
	catch (e) {
		return fail("invalid_request");
	}
	if (type(request) != "object" || type(request.action) != "string")
		return fail("invalid_request");
	for (let key in request)
		if (index(["action", "id", "source"], key) < 0)
			return fail("invalid_request");

	let is_overlay_backup = index(OVERLAY_BACKUP_ACTIONS, request.action) >= 0;
	if (allow_overlay_backup) {
		if (!is_overlay_backup)
			return fail("permission_denied");
		return dispatch(request);
	}
	if (is_overlay_backup)
		return fail("permission_denied");

	if (request.action == "list" || request.action == "restore")
		return dispatch(request);

	let lock = locks.acquire("history-action");
	if (!lock)
		return fail("busy");
	let result;
	try {
		result = dispatch(request);
	}
	catch (e) {
		result = fail("history_operation_failed");
	}
	locks.release(lock);
	return result;
}

let out = ARGV[0] == "action" ? action(ARGV[1], false) :
	ARGV[0] == "backup-action" ? action(ARGV[1], true) :
	fail("unsupported_action");
print(sprintf("%J\n", out));
