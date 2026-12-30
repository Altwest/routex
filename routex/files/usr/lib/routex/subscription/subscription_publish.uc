// Two-phase atomic subscription publication, per-source locking, and rollback.
// Depends on: subscription.cache_store, subscription.bundle, subscription.subscription_result.

let fs = require("fs");
let cache_store = require("subscription.cache_store");
let sub_result = require("subscription.subscription_result");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function unlink_path(path) {
	try {
		fs.unlink(as_string(path));
	} catch (e) {}
}

// Per-source flock so concurrent updates of the SAME subscription serialize cleanly,
// while updates of DIFFERENT subscriptions run independently in parallel.
function acquire_source_lock(store_dir, source_id, timeout_sec) {
	if (!cache_store.safe_id(source_id))
		return null;
	cache_store.ensure_dir(store_dir);
	let lock_path = as_string(store_dir) + "/.lock." + source_id;
	let file = fs.open(lock_path, "ae", 384);
	if (!file)
		return null;
	let deadline = clock(true)[0] + int(timeout_sec || 5);
	while (!file.lock("xn")) {
		if (clock(true)[0] >= deadline) {
			file.close();
			return null;
		}
		sleep(25);
	}
	return file;
}

function release_source_lock(lock_file) {
	if (!lock_file)
		return;
	try {
		lock_file.close();
	} catch (e) {}
}

function copy_atomic(src, dst) {
	let raw = fs.readfile(src);
	if (raw == null)
		return false;
	let stamp = clock();
	let tmp = dst + sprintf(".rb.%d.%d.tmp", stamp[0], stamp[1]);
	let f = fs.open(tmp, "wex", 384);
	if (!f)
		return false;
	let w = f.write(raw);
	let closed = f.close();
	let st = fs.stat(tmp);
	if (w == length(raw) && closed && st != null && st.size == length(raw) && fs.rename(tmp, dst))
		return true;
	unlink_path(tmp);
	return false;
}

// Restore the previous generation into active atomically.
function rollback_to_previous(opts) {
	opts = opts || {};
	let store_dir = as_string(opts.store_dir);
	let source_id = as_string(opts.source_id);
	if (!cache_store.safe_id(source_id))
		return { ok: false, reason: "invalid_source_id" };

	let prev = cache_store.previous_path(store_dir, source_id);
	let active = cache_store.active_path(store_dir, source_id);
	if (!cache_store.has_previous(store_dir, source_id))
		return { ok: false, reason: "no_previous_generation" };

	if (type(opts.validate_fn) == "function" && !opts.validate_fn(prev))
		return { ok: false, reason: "previous_generation_invalid" };

	if (!copy_atomic(prev, active))
		return { ok: false, reason: "rollback_copy_failed" };

	let st = cache_store.load_state(store_dir, source_id);
	let prev_sum = cache_store.sha256_file(active);
	cache_store.save_state(store_dir, source_id, {
		...st,
		active_generation: st.previous_generation,
		active_checksum: prev_sum,
		last_stage: "rolled_back"
	});
	return { ok: true, checksum: prev_sum, generation_id: st.previous_generation };
}

// Publish a staged subscription generation atomically with backup of previous generation
// and automatic rollback on publish or reload failure.
function publish_staged(opts) {
	opts = opts || {};
	let store_dir = as_string(opts.store_dir);
	let source_id = as_string(opts.source_id);
	let staged_path = as_string(opts.staged_path);
	let generation_id = as_string(opts.generation_id || "");
	let expected_checksum = as_string(opts.checksum || "");

	if (!cache_store.safe_id(source_id))
		return sub_result.build_result({ ok: false, source_id, stage: "publish", reason: "invalid_source_id" });

	let lock = acquire_source_lock(store_dir, source_id, opts.lock_timeout || 5);
	if (!lock)
		return sub_result.build_result({ ok: false, source_id, stage: "lock_wait", reason: "lock_timeout" });

	let result = null;
	try {
		if (staged_path == "" || fs.stat(staged_path) == null) {
			result = sub_result.build_result({ ok: false, source_id, stage: "publish", reason: "missing_staged_file" });
		} else if (expected_checksum != "" && cache_store.sha256_file(staged_path) != expected_checksum) {
			result = sub_result.build_result({ ok: false, source_id, stage: "publish", reason: "checksum_mismatch" });
		} else if (type(opts.validate_fn) == "function" && !opts.validate_fn(staged_path)) {
			result = sub_result.build_result({ ok: false, source_id, stage: "publish", reason: "staged_validation_failed" });
		} else {
			let active = cache_store.active_path(store_dir, source_id);
			let prev = cache_store.previous_path(store_dir, source_id);
			let cur_state = cache_store.load_state(store_dir, source_id);
			let had_active = cache_store.has_active(store_dir, source_id);
			let prev_gen = cur_state.active_generation;
			let prev_sum = cur_state.active_checksum;

			// 1. Preserve current active generation into rollback slot BEFORE replacing active.
			let backup_ok = true;
			if (had_active) {
				if (prev_sum == "")
					prev_sum = cache_store.sha256_file(active);
				backup_ok = copy_atomic(active, prev);
			}

			if (!backup_ok) {
				result = sub_result.build_result({ ok: false, source_id, stage: "publish", reason: "backup_previous_failed" });
			} else {
				// 2. Atomically publish staged -> active.
				let published = false;
				if (type(opts.publish_fn) == "function")
					published = !!opts.publish_fn(staged_path, active);
				else
					published = copy_atomic(staged_path, active);

				if (!published) {
					let rb = had_active ? rollback_to_previous({ store_dir, source_id, validate_fn: opts.validate_fn }) : { ok: false };
					result = sub_result.build_result({
						ok: false,
						source_id,
						stage: "publish",
						reason: "publish_failed",
						rollback: had_active ? (rb.ok ? "success" : "failed") : "none"
					});
				} else {
					let new_sum = cache_store.sha256_file(active);
					cache_store.save_state(store_dir, source_id, {
						active_generation: generation_id,
						active_checksum: new_sum,
						previous_generation: prev_gen,
						previous_checksum: prev_sum,
						updated_at: int(clock()[0]),
						last_stage: "published"
					});

					// 3. Optional reload hook: on failure, automatically rollback to previous generation.
					if (type(opts.reload_fn) == "function" && !opts.reload_fn(source_id, generation_id)) {
						let rb = had_active ? rollback_to_previous({ store_dir, source_id, validate_fn: opts.validate_fn }) : { ok: false };
						result = sub_result.build_result({
							ok: false,
							source_id,
							stage: "reload",
							reason: "reload_failed",
							generation_id,
							rollback: had_active ? (rb.ok ? "success" : "failed") : "none"
						});
					} else {
						unlink_path(staged_path);
						result = sub_result.build_result({
							ok: true,
							source_id,
							stage: "published",
							changed: true,
							generation_id,
							rollback: "none"
						});
					}
				}
			}
		}
	} catch (e) {
		result = sub_result.build_result({ ok: false, source_id, stage: "publish", reason: "unexpected_error" });
	}
	release_source_lock(lock);
	return result;
}

return {
	acquire_source_lock,
	release_source_lock,
	rollback_to_previous,
	publish_staged
};
