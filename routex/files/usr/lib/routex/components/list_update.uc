// List update orchestration helpers (generation metadata, stage runner, pass execution).
// Uses: config.connections, service.list_generation, service.list_diagnostics, components.update_retry.
let connections = require("config.connections");
let list_gen = require("service.list_generation");
let list_diag = require("service.list_diagnostics");
let update_retry = require("components.update_retry");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function collect_list_generation_meta(sections, helpers) {
	let sec_names = [], sources = [], rulesets = [];
	for (let section in sections) {
		if (!helpers.bool_option(section, "enabled", true))
			continue;
		let sname = helpers.section_name(section);
		if (sname != "")
			push(sec_names, sname);
		for (let c in connections.community_lists(section)) {
			push(sources, "community:" + as_string(c));
			push(rulesets, "community:" + as_string(c));
		}
		for (let u in helpers.list_option_values(section, "domain_ip_lists"))
			push(sources, as_string(u));
		for (let r in connections.rule_sets_with_subnets(section))
			push(sources, as_string(r));
		for (let cr in connections.active_custom_rulesets(section))
			push(rulesets, as_string(cr));
	}
	return { sections: sec_names, sources, rulesets };
}

function run_list_update_stage(stage, sections, settings, operation, log_fn, section_name_fn) {
	let ok = true;
	for (let section in sections) {
		let reason = "operation_failed", passed = false;
		try { passed = operation(section, settings); }
		catch (e) { reason = "internal_error"; }
		if (!passed) {
			log_fn("Lists update stage failed: section=" + section_name_fn(section) +
				" stage=" + as_string(stage) + " reason=" + reason, "warn");
			ok = false;
		}
	}
	return ok;
}

function run_list_update_pass(ctx) {
	let op_id = getenv("ROUTEX_LIST_OPERATION_ID") || list_diag.make_operation_id("lists");
	let attempt = int(getenv("ROUTEX_LIST_ATTEMPT") || "1");
	let gen = list_gen.begin_desired(collect_list_generation_meta(ctx.sections, ctx.helpers));

	if (!ctx.dns_probe_passed(ctx.proxy_address)) {
		ctx.log_message("Lists update failed: stage=dns_probe reason=dns_unavailable; no list changes attempted", "error");
		list_gen.mark_failed(gen, "dns_probe", "dns_unavailable", "not_needed");
		list_diag.record_error({
			operation_id: op_id,
			component: "lists",
			section: "global",
			stage: "download",
			attempt,
			exit_code: 1,
			reason: "source_unavailable",
			rollback: "not_needed",
			generation_id: gen.generation_id
		});
		return false;
	}
	ctx.github_probe(ctx.proxy_address);

	ctx.log_message("Downloading and processing lists", "info");
	let ok = true;

	if (type(ctx.current_config) == "object" && !ctx.refresh_startup_cache(ctx.current_config, ctx.proxy_address)) {
		ok = false;
		list_gen.mark_staged(gen, false, "ruleset_cache_refresh_failed");
		list_diag.record_error({
			operation_id: op_id,
			component: "lists",
			section: "global",
			stage: "download",
			attempt,
			exit_code: 1,
			reason: "source_unavailable",
			rollback: "not_needed",
			generation_id: gen.generation_id
		});
	}
	else {
		list_gen.mark_staged(gen, true, "");
		list_gen.mark_validated(gen, true, "");
	}

	if (ok) {
		if (!run_list_update_stage("section_subnets", ctx.sections, ctx.settings, ctx.update_section_subnet_lists, ctx.log_message, ctx.helpers.section_name)) {
			ok = false;
			list_gen.mark_nft_published(gen, false, "section_subnets_publish_failed", "ok");
			list_diag.record_error({
				operation_id: op_id,
				component: "lists",
				section: "global",
				stage: "nft_publish",
				attempt,
				exit_code: 1,
				reason: "nft_command_failed",
				rollback: "success",
				generation_id: gen.generation_id
			});
		}
		else {
			list_gen.mark_nft_published(gen, true, "", "none");
			list_gen.commit_applied(gen);
			list_diag.record_success({
				operation_id: op_id,
				component: "lists",
				generation_id: gen.generation_id,
				attempt
			});
		}
	}

	if (ok) {
		ctx.write_timestamp();
		ctx.log_message("Lists update completed successfully", "info");
	}
	else {
		ctx.log_message("Lists update failed; see list and stage warnings above", "error");
	}

	return ok;
}

return {
	collect_list_generation_meta,
	run_list_update_stage,
	run_list_update_pass,
	classify_transfer_reason: update_retry.classify_transfer_reason
};
