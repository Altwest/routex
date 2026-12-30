// Component update job grace-period and stale-PID helpers.
// Uses: components.update_lock, components.update_scheduler.
let update_lock = require("components.update_lock");
let update_scheduler = require("components.update_scheduler");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function arg_number(value) {
	value = as_string(value);
	if (value == "" || match(value, /^-?[0-9]+$/) == null)
		return 0;
	return int(value);
}

function job_started_at_within_grace(value, now, grace_seconds) {
	let started_at = arg_number(value);
	now = arg_number(now);
	grace_seconds = arg_number(grace_seconds);

	if (started_at <= 0 || now <= 0)
		return false;

	return now - started_at < grace_seconds;
}

function job_pid_valid(pid) {
	pid = as_string(pid);
	return pid != "" && match(pid, /^[0-9]+$/) != null;
}

function component_job_is_stale(pid, started_at, now, grace_seconds) {
	if (job_pid_valid(pid) && update_lock.runtime_pid_running(pid))
		return false;
	return !job_started_at_within_grace(started_at, now, grace_seconds);
}

return {
	job_started_at_within_grace,
	job_pid_valid,
	component_job_is_stale,
	update_due_status: update_scheduler.update_due_status,
	duration_to_seconds_value: update_scheduler.duration_to_seconds_value
};
