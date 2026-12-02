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

function action(text) {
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

	if (request.action == "list" || request.action == "restore" ||
		request.action == "overlay_backup_info" ||
		request.action == "overlay_backup_create" ||
		request.action == "overlay_backup_restore")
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

print(sprintf("%J\n", ARGV[0] == "action" ? action(ARGV[1]) : fail("unsupported_action")));
