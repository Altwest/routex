// Scheduling, duration parsing, due-status calculation, and crontab marker filtering.
// Leaf module: no dependencies on other components/* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

function unsigned_number(value) {
	value = as_string(value);
	if (value == "" || match(value, /[^0-9]/) != null)
		return null;
	return int(value);
}

function update_due_status(now_value, last_run_value, interval_value) {
	let now = unsigned_number(now_value);
	let interval = unsigned_number(interval_value);

	if (now == null || interval == null || interval <= 0)
		return 2;

	let last_run = unsigned_number(last_run_value);
	if (last_run == null)
		last_run = 0;

	if (last_run > 0 && now - last_run < interval)
		return 1;

	return 0;
}

function update_is_due(now_value, last_run_value, interval_value) {
	return update_due_status(now_value, last_run_value, interval_value) == 0;
}

function duration_to_seconds_value(value) {
	let rest = as_string(value);
	if (rest == "")
		return null;

	let total = 0.0;
	let multipliers = {
		ns: 0.000000001,
		us: 0.000001,
		ms: 0.001,
		s: 1,
		m: 60,
		h: 3600,
		d: 86400
	};

	while (rest != "") {
		let matched = match(rest, /^([0-9]+(\.[0-9]+)?)(ns|us|ms|s|m|h|d)/);
		if (!matched)
			return null;

		let token = as_string(matched[0]);
		let amount = matched[1] * 1;
		let unit = matched[3];
		total = total + amount * multipliers[unit];
		rest = substr(rest, length(token));
	}

	if (total <= 0)
		return null;

	return int(total + 0.5);
}

function due_check_cron_schedule_text(value) {
	let seconds = unsigned_number(value);
	if (seconds == null || seconds <= 60)
		return "* * * * *";

	if (seconds % 86400 == 0)
		return "0 0 * * *";

	if (seconds % 3600 == 0) {
		let hours = seconds / 3600;
		if (hours >= 1 && hours <= 23)
			return hours == 1 ? "0 * * * *" : "0 */" + hours + " * * *";
	}

	if (seconds % 60 == 0) {
		let minutes = seconds / 60;
		if (minutes >= 1 && minutes <= 59)
			return minutes == 1 ? "* * * * *" : "*/" + minutes + " * * * *";
	}

	return "* * * * *";
}

function update_cron_job(interval, command, bin, marker) {
	let seconds = duration_to_seconds_value(interval);
	if (seconds == null)
		return "";
	let schedule = due_check_cron_schedule_text(seconds);
	return schedule == null ? "" : schedule + " " + as_string(bin) + " " + as_string(command) + " " + as_string(marker);
}

function subscription_update_cron_job(min_interval_seconds, bin, marker) {
	let schedule = due_check_cron_schedule_text(min_interval_seconds);
	if (schedule == null)
		return "";
	return schedule + " " + as_string(bin) + " subscription_update_if_due " + as_string(marker);
}

function line_contains_any_marker(line, markers) {
	line = as_string(line);
	for (let marker in markers) {
		marker = as_string(marker);
		if (marker != "" && index(line, marker) >= 0)
			return true;
	}
	return false;
}

function filter_cron_markers_text(data, markers) {
	data = as_string(data);
	if (data == "")
		return "";

	let lines = split(data, "\n");
	let ended_with_newline = substr(data, -1) == "\n";
	let count = ended_with_newline ? length(lines) - 1 : length(lines);
	let output = [];

	for (let i = 0; i < count; i++) {
		if (!line_contains_any_marker(lines[i], markers))
			push(output, lines[i]);
	}

	if (length(output) == 0)
		return "";

	return join("\n", output) + "\n";
}

return {
	unsigned_number,
	update_due_status,
	update_is_due,
	duration_to_seconds_value,
	due_check_cron_schedule_text,
	update_cron_job,
	subscription_update_cron_job,
	line_contains_any_marker,
	filter_cron_markers_text
};
