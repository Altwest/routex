// Atomic two-phase shadow-set publication and switch for RouteX nftables.
// Guarantees live sets are never flushed outside an atomic nft -f - transaction.
// Uses: nft.exec, nft.set_builder, nft.verify.
let nft_exec = require("nft.exec");
let set_builder = require("nft.set_builder");
let nft_verify = require("nft.verify");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function cleanup_shadow_sets(table, shadow_names) {
	for (let name in shadow_names)
		nft_exec.run_args_quiet([ "nft", "delete", "set", "inet", as_string(table), as_string(name) ]);
}

// Execute two-phase shadow staging + atomic live switch.
// ctx = {
//   table, section_name, live_sets, shadow_sets, budget,
//   with_transaction, nft_write, create_shadow_sets, populate_target_sets,
//   log_warn
// }
function publish(ctx) {
	let table = as_string(ctx.table);
	let sec_name = as_string(ctx.section_name || "unknown");
	let live_names = set_builder.section_set_list(ctx.live_sets);
	let shadow_names = set_builder.section_set_list(ctx.shadow_sets);
	let budget = int(ctx.budget || 67108864);

	let flush_live_sets_in_tx = function() {
		for (let name in live_names)
			if (!ctx.nft_write([ "nft", "flush", "set", "inet", table, name ]))
				return false;
		return true;
	};
	let delete_shadow_sets_in_tx = function() {
		for (let name in shadow_names)
			if (!ctx.nft_write([ "nft", "delete", "set", "inet", table, name ]))
				return false;
		return true;
	};
	let commit_live_switch = function() {
		return ctx.with_transaction(function() {
			return flush_live_sets_in_tx() &&
				ctx.populate_target_sets(ctx.live_sets) &&
				delete_shadow_sets_in_tx();
		}, budget);
	};

	let ok = false;
	let fail_stage = "atomic_switch";
	let fail_reason = "switch_transaction_failed";
	let err_detail = "";

	// Phase 1: Stage & verify shadow generation without touching live sets
	let shadow_ready = false;
	try {
		shadow_ready = ctx.with_transaction(function() {
			return ctx.create_shadow_sets(ctx.shadow_sets) &&
				ctx.populate_target_sets(ctx.shadow_sets);
		}, budget);
		if (!shadow_ready) {
			fail_stage = "shadow_prepare";
			fail_reason = "shadow_transaction_failed";
		}
	}
	catch (e) {
		err_detail = trim("" + e);
		fail_stage = "shadow_prepare";
		fail_reason = err_detail != "" ? err_detail : "shadow_exception";
		shadow_ready = false;
	}

	if (shadow_ready && !nft_verify.verify_sets(table, shadow_names)) {
		fail_stage = "shadow_verify";
		fail_reason = "shadow_set_verification_failed";
		shadow_ready = false;
	}

	// Phase 2: Atomic switch inside a single nft -f - transaction (with 1 safe atomic retry)
	if (shadow_ready) {
		try {
			ok = commit_live_switch();
		}
		catch (e) {
			err_detail = trim("" + e);
			ok = false;
		}
		if (!ok) {
			if (type(ctx.log_warn) == "function")
				ctx.log_warn("Retrying atomic section subnet switch: section=" + sec_name + " stage=atomic_switch reason=first_attempt_failed");
			try {
				ok = commit_live_switch();
			}
			catch (e) {
				err_detail = trim("" + e);
				ok = false;
			}
			if (!ok) {
				fail_stage = "atomic_switch";
				fail_reason = err_detail != "" ? err_detail : "retry_transaction_failed";
			}
		}
	}

	if (!ok)
		cleanup_shadow_sets(table, shadow_names);

	return {
		ok,
		stage: ok ? "applied" : fail_stage,
		reason: ok ? "" : fail_reason
	};
}

return {
	cleanup_shadow_sets,
	publish
};
