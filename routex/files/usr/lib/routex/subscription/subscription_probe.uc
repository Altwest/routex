// Health-check wrapper for staged subscription outbounds.
// Reuses existing subscription/probe.uc without duplicating probing logic.
// Depends on: subscription.subscription_result.

let sub_result = require("subscription.subscription_result");

function as_string(value) {
	return value == null ? "" : "" + value;
}

// Evaluate reachability of proxy outbounds via probe_fn(outbound) -> { ok, latency_ms, reason }.
// - Partial failure: keeps reachable outbounds (ok=true, partial=true).
// - Total failure (0 reachable): returns ok=false so broken subscriptions are never published.
function evaluate_probe(outbounds, probe_fn, opts) {
	opts = opts || {};
	let source_id = as_string(opts.source_id || "");
	let min_usable = int(opts.min_usable || 1);
	if (type(outbounds) != "array" || length(outbounds) == 0) {
		return {
			...sub_result.build_result({ ok: false, source_id, stage: "probe", reason: "no_outbounds" }),
			kept: [],
			failed_tags: [],
			partial: false
		};
	}

	let kept = [];
	let failed_tags = [];
	let usable_proxies = 0;

	for (let ob in outbounds) {
		if (type(ob) != "object")
			continue;
		let t = lc(as_string(ob.type || ""));
		if (t == "direct" || t == "block" || t == "dns" || t == "selector" || t == "urltest") {
			push(kept, ob);
			continue;
		}
		let res = type(probe_fn) == "function" ? probe_fn(ob) : { ok: true };
		if (res && res.ok) {
			push(kept, ob);
			usable_proxies++;
		} else {
			push(failed_tags, as_string(ob.tag || ob.server || "unknown"));
		}
	}

	if (usable_proxies < min_usable) {
		return {
			...sub_result.build_result({
				ok: false,
				source_id,
				stage: "probe",
				reason: "all_probes_failed",
				usable: usable_proxies,
				skipped: length(failed_tags)
			}),
			kept: [],
			failed_tags,
			partial: false
		};
	}

	return {
		...sub_result.build_result({
			ok: true,
			source_id,
			stage: "probe_ok",
			usable: usable_proxies,
			skipped: length(failed_tags)
		}),
		kept,
		failed_tags,
		partial: length(failed_tags) > 0
	};
}

return {
	evaluate_probe
};
