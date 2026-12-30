// Bounded retry and backoff helpers for RouteX update operations.
// Leaf module: no dependencies on other components/* modules.

function as_string(value) {
	return value == null ? "" : "" + value;
}

function compute_backoff_ms(attempt, base_ms, max_ms) {
	attempt = int(attempt || 1);
	if (attempt < 1)
		attempt = 1;
	base_ms = int(base_ms || 250);
	max_ms = int(max_ms || 5000);
	let delay = base_ms;
	for (let i = 1; i < attempt; i++) {
		delay = delay * 2;
		if (delay >= max_ms)
			return max_ms;
	}
	return delay > max_ms ? max_ms : delay;
}

function run_with_retry(operation, opts) {
	opts = type(opts) == "object" ? opts : {};
	let max_attempts = int(opts.max_attempts || 2);
	if (max_attempts < 1)
		max_attempts = 1;
	let base_ms = int(opts.base_ms || 200);
	let max_ms = int(opts.max_ms || 3000);
	let last_result = false;

	for (let attempt = 1; attempt <= max_attempts; attempt++) {
		last_result = operation(attempt);
		if (last_result)
			return { ok: true, attempts: attempt, result: last_result };
		if (attempt < max_attempts) {
			let delay_ms = compute_backoff_ms(attempt, base_ms, max_ms);
			if (type(opts.on_retry) == "function")
				opts.on_retry(attempt, delay_ms);
			if (delay_ms > 0)
				sleep(delay_ms);
		}
	}

	return { ok: false, attempts: max_attempts, result: last_result };
}

function classify_transfer_reason(exit_code) {
	let code = int(exit_code || 0);
	if (code == 28 || code == 124)
		return "download_timeout";
	return "source_unavailable";
}

return {
	compute_backoff_ms,
	run_with_retry,
	classify_transfer_reason
};
