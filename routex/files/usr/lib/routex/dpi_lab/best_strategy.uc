#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Best Strategy Manager & Zapret vs Zapret 2 Comparison

let common = require("dpi_lab.common");
let intel = require("dpi_lab.intelligence");

function load_store() {
	let data = common.read_json_file(common.BEST_STRATEGIES_FILE);
	if (type(data) == "object" && type(data.services) == "object")
		return data;
	return { version: 1, updated_at: 0, services: {} };
}

function save_store(store) {
	store.updated_at = time();
	common.ensure_lab_dirs();
	return common.write_json_atomic(common.BEST_STRATEGIES_FILE, store);
}

function empty_component_slot() {
	return {
		best: null,
		runner_up: null,
		last_result: null,
		trials: 0,
		successes: 0,
		failures: 0,
		status: "NEW",
		confidence: 0,
		last_tested: 0
	};
}

// Record a new test result for (service_id, component) without mixing zapret & zapret2
function record_result(service_id, service_name, component, entry) {
	if (component != "zapret" && component != "zapret2")
		return { ok: false, error: "invalid_component" };

	let store = load_store();
	if (!store.services[service_id]) {
		store.services[service_id] = {
			service_id,
			service_name: service_name || service_id,
			zapret: empty_component_slot(),
			zapret2: empty_component_slot()
		};
	}

	let svc = store.services[service_id];
	svc.service_name = service_name || svc.service_name || service_id;
	let slot = svc[component] || empty_component_slot();

	slot.trials = int(slot.trials || 0) + 1;
	if (entry.available && entry.recommended)
		slot.successes = int(slot.successes || 0) + 1;
	else
		slot.failures = int(slot.failures || 0) + 1;

	slot.last_tested = time();
	slot.last_result = {
		strategy_id: entry.strategy_id,
		strategy_name: entry.strategy_name,
		strategy_opt: entry.strategy_opt,
		component,
		score: int(entry.score || 0),
		recommended: entry.recommended === true,
		available: entry.available === true,
		avg_latency_ms: int(entry.avg_latency_ms || 0),
		avg_speed_kbps: int(entry.avg_speed_kbps || 0),
		breakdown: entry.breakdown || {},
		tested_at: time(),
		tested_at_iso: common.now_iso()
	};

	// Update best and runner-up if recommended
	if (slot.last_result.recommended) {
		if (!slot.best || slot.last_result.score >= int(slot.best.score || 0)) {
			if (slot.best && slot.best.strategy_id != slot.last_result.strategy_id)
				slot.runner_up = slot.best;
			slot.best = slot.last_result;
		} else if (!slot.runner_up || slot.last_result.score > int(slot.runner_up.score || 0)) {
			if (slot.best.strategy_id != slot.last_result.strategy_id)
				slot.runner_up = slot.last_result;
		}
	}

	let conf = intel.evaluate_confidence({
		trials: slot.trials,
		successes: slot.successes,
		avg_score: slot.best ? slot.best.score : slot.last_result.score,
		last_tested: slot.last_tested
	});
	slot.confidence = conf.confidence;
	slot.status = conf.status;

	svc[component] = slot;
	store.services[service_id] = svc;
	save_store(store);
	return { ok: true, slot };
}

function get_service_best(service_id) {
	let store = load_store();
	return store.services[service_id] || null;
}

// Compare Zapret vs Zapret 2 independently for every service
function build_comparison(services_list) {
	let store = load_store();
	let rows = [];

	for (let s in (services_list || [])) {
		let rec = store.services[s.id] || {
			service_id: s.id,
			service_name: s.name,
			zapret: empty_component_slot(),
			zapret2: empty_component_slot()
		};
		let z1 = rec.zapret || empty_component_slot();
		let z2 = rec.zapret2 || empty_component_slot();

		let z1_score = z1.best ? int(z1.best.score || 0) : 0;
		let z2_score = z2.best ? int(z2.best.score || 0) : 0;

		let winner = "none";
		let best_overall = null;
		if (z1.best && z2.best) {
			let z1_lat = int(z1.best.avg_latency_ms || 99999);
			let z2_lat = int(z2.best.avg_latency_ms || 99999);
			let z1_spd = int(z1.best.avg_speed_kbps || 0);
			let z2_spd = int(z2.best.avg_speed_kbps || 0);
			let z2_wins = (z2_score > z1_score) ||
				(z2_score == z1_score && z2_lat < z1_lat) ||
				(z2_score == z1_score && z2_lat == z1_lat && z2_spd > z1_spd);
			if (z2_wins) {
				winner = "zapret2";
				best_overall = z2.best;
			} else {
				winner = "zapret";
				best_overall = z1.best;
			}
		} else if (z1.best) {
			winner = "zapret";
			best_overall = z1.best;
		} else if (z2.best) {
			winner = "zapret2";
			best_overall = z2.best;
		}

		let recommendation = intel.build_recommendation(s.name, best_overall, 0);

		push(rows, {
			service_id: s.id,
			service_name: s.name,
			group: s.group,
			enabled: s.enabled,
			builtin: s.builtin === true,
			winner,
			best_overall,
			recommendation,
			zapret: z1,
			zapret2: z2
		});
	}

	return rows;
}

return {
	load_store,
	save_store,
	record_result,
	get_service_best,
	build_comparison
};
