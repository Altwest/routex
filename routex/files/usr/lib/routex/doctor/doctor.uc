#!/usr/bin/env ucode

let fs = require("fs");
let uci_core = require("core.uci");
let lib = require("doctor.lib.common");
let check_core = require("doctor.checks.core");
let check_config = require("doctor.checks.config");
let check_dns = require("doctor.checks.dns");
let check_fw = require("doctor.checks.firewall");
let check_net = require("doctor.checks.network");
let check_deps = require("doctor.checks.dependencies");
let check_res = require("doctor.checks.resources");
let fix_engine = require("doctor.fixes.engine");
let history_store = require("doctor.history.store");
let report_gen = require("doctor.report");

function compute_summary(issues, fixes) {
	let total = length(issues);
	let errors = 0;
	let warnings = 0;
	let auto_fixed = 0;
	let manual_required = 0;

	for (let iss in issues) {
		if (iss.status == "fixed") {
			auto_fixed++;
			continue;
		}
		if (iss.severity == "critical" || iss.severity == "error")
			errors++;
		else if (iss.severity == "warning")
			warnings++;
		if (int(iss.safety_level || 4) >= 3)
			manual_required++;
	}

	let overall_status = "ok";
	if (errors > 0)
		overall_status = "error";
	else if (warnings > 0)
		overall_status = "warning";
	else if (auto_fixed > 0)
		overall_status = "fixed";

	return {
		overall_status,
		summary: {
			total,
			errors,
			warnings,
			auto_fixed,
			manual_required,
			remaining: errors + warnings
		}
	};
}

function run_diagnostics(mode, auto_fix_safe) {
	mode = lib.as_string(mode || "quick");
	if (mode != "quick" && mode != "full" && mode != "boot")
		mode = "quick";

	let lock = lib.acquire_lock("diagnose:" + mode);
	if (!lock) {
		return {
			success: false,
			error: "busy",
			message: "Диагностика RouteX Doctor уже выполняется. Дождитесь завершения текущей операции."
		};
	}

	let result;
	try {
		let started = lib.now_epoch();
		let checks = {};
		let all_issues = [];

		let modules = [
			[ "core", check_core ],
			[ "config", check_config ],
			[ "dns", check_dns ],
			[ "firewall", check_fw ],
			[ "network", check_net ]
		];

		// Boot mode stays lightweight: core, config, dns, firewall, network only
		if (mode != "boot") {
			push(modules, [ "dependencies", check_deps ]);
			push(modules, [ "resources", check_res ]);
		}

		for (let pair in modules) {
			let name = pair[0];
			let mod = pair[1];
			let chk_res;
			try {
				chk_res = mod.run_check(mode);
			} catch (e) {
				chk_res = {
					category: name,
					status: "error",
					meta: {},
					issues: [ lib.make_issue({
						id: name + "_check_exception",
						code: uc(name) + "_CHECK_EXCEPTION",
						category: name,
						title: "Внутренняя ошибка модуля проверки " + name,
						description: "Модуль диагностики завершился с исключением.",
						severity: "warning",
						safety_level: 4,
						details: lib.as_string(e)
					}) ]
				};
			}
			checks[name] = { status: chk_res.status, meta: chk_res.meta };
			for (let iss in chk_res.issues)
				push(all_issues, iss);
		}

		let fixes = [];
		let modified_files = [];
		let recheck_results = [];
		let fix_errors = [];

		// Auto-fix Level 1 & Level 2 issues sequentially when requested (e.g. boot check_and_fix or fix_all)
		if (auto_fix_safe) {
			let attempted_codes = {};
			for (let i = 0; i < length(all_issues); i++) {
				let iss = all_issues[i];
				let lvl = int(iss.safety_level || 4);
				// In boot mode only Level 1 safe auto-fixes; in explicit auto_fix_safe Level 1 & Level 2
				let max_lvl = (mode == "boot") ? 1 : 2;
				if (lvl <= max_lvl && iss.fix_action != "" && !attempted_codes[iss.code]) {
					attempted_codes[iss.code] = true;
					let fx = fix_engine.apply_fix(iss, false);
					push(fixes, fx);
					if (fx.recheck)
						push(recheck_results, { code: iss.code, recheck: fx.recheck });
					for (let mf in (fx.modified_files || []))
						push(modified_files, mf);
					if (fx.success) {
						iss.status = "fixed";
						iss.recheck_result = fx.message;
					} else {
						iss.recheck_result = fx.message;
						push(fix_errors, { code: iss.code, message: fx.message });
					}
				}
			}
		}

		let agg = compute_summary(all_issues, fixes);
		let run_record = {
			schema: 1,
			timestamp: started,
			time_str: lib.format_iso_time(started),
			duration_sec: lib.now_epoch() - started,
			mode,
			overall_status: agg.overall_status,
			summary: agg.summary,
			checks,
			issues: all_issues,
			fixes,
			modified_files,
			recheck_results,
			fix_errors
		};

		let saved = history_store.save_run(run_record);
		if (saved.success)
			run_record.id = saved.id;

		result = {
			success: true,
			run: run_record
		};
	} catch (e) {
		result = {
			success: false,
			error: "diagnose_failed",
			message: lib.as_string(e)
		};
	}

	lib.release_lock(lock);
	return result;
}

function fix_issue_action(request) {
	let lock = lib.acquire_lock("fix");
	if (!lock) {
		return {
			success: false,
			error: "busy",
			message: "Другая операция RouteX Doctor уже выполняется."
		};
	}

	let result;
	try {
		let runs = history_store.list_runs();
		let latest_run = length(runs) > 0 ? history_store.get_run(runs[0].id) : null;
		let confirmed = !!request.confirmed;

		if (request.all_safe) {
			if (!latest_run || type(latest_run.issues) != "array") {
				lib.release_lock(lock);
				return run_diagnostics("quick", true);
			}
			let fixes = [];
			let attempted = {};
			for (let i = 0; i < length(latest_run.issues); i++) {
				let iss = latest_run.issues[i];
				if (iss.status == "fixed") continue;
				let lvl = int(iss.safety_level || 4);
				if (lvl <= 2 && iss.fix_action != "" && !attempted[iss.code]) {
					attempted[iss.code] = true;
					let fx = fix_engine.apply_fix(iss, false);
					push(fixes, fx);
					push(latest_run.fixes, fx);
					for (let mf in (fx.modified_files || []))
						push(latest_run.modified_files, mf);
					if (fx.success) {
						iss.status = "fixed";
						iss.recheck_result = fx.message;
					} else {
						iss.recheck_result = fx.message;
						push(latest_run.fix_errors, { code: iss.code, message: fx.message });
					}
				}
			}
			let agg = compute_summary(latest_run.issues, latest_run.fixes);
			latest_run.overall_status = agg.overall_status;
			latest_run.summary = agg.summary;
			history_store.save_run(latest_run);
			result = { success: true, fixes, run: latest_run };
		} else {
			let issue_id = lib.as_string(request.issue_id);
			let target_issue = null;
			if (latest_run && type(latest_run.issues) == "array") {
				for (let iss in latest_run.issues) {
					if (iss.id == issue_id || iss.code == issue_id) {
						target_issue = iss;
						break;
					}
				}
			}
			if (!target_issue) {
				result = { success: false, error: "issue_not_found", message: "Указанная проблема не найдена в последней диагностике." };
			} else {
				let fx = fix_engine.apply_fix(target_issue, confirmed, lib.as_string(request.variant || ""));
				if (fx.status != "confirmation_required") {
					push(latest_run.fixes, fx);
					for (let mf in (fx.modified_files || []))
						push(latest_run.modified_files, mf);
					if (fx.success) {
						target_issue.status = "fixed";
						target_issue.recheck_result = fx.message;
					} else {
						target_issue.recheck_result = fx.message;
						push(latest_run.fix_errors, { code: target_issue.code, message: fx.message });
					}
					let agg = compute_summary(latest_run.issues, latest_run.fixes);
					latest_run.overall_status = agg.overall_status;
					latest_run.summary = agg.summary;
					history_store.save_run(latest_run);
				}
				result = { success: fx.success, fix: fx, run: latest_run };
			}
		}
	} catch (e) {
		result = { success: false, error: "fix_failed", message: lib.as_string(e) };
	}

	lib.release_lock(lock);
	return result;
}

function get_boot_mode() {
	let val = lib.trim_str(uci_core.get(lib.CONFIG_NAME + ".settings.doctor_boot_mode") || "disabled");
	if (val != "disabled" && val != "check" && val != "check_and_fix")
		val = "disabled";
	return val;
}

function set_boot_mode(mode) {
	mode = lib.as_string(mode);
	if (mode != "disabled" && mode != "check" && mode != "check_and_fix")
		return { success: false, error: "invalid_boot_mode" };
	if (!uci_core.set(lib.CONFIG_NAME + ".settings.doctor_boot_mode", mode) || !uci_core.commit(lib.CONFIG_NAME))
		return { success: false, error: "uci_commit_failed" };
	return { success: true, boot_mode: mode };
}

function get_status() {
	let runs = history_store.list_runs();
	let latest = length(runs) > 0 ? history_store.get_run(runs[0].id) : null;
	return {
		success: true,
		lock: lib.lock_status(),
		boot_mode: get_boot_mode(),
		core: lib.detect_active_core(),
		latest_run: latest,
		history_count: length(runs)
	};
}

const JOB_FILE = lib.RUNTIME_STATE_DIR + "/doctor-job.json";

const DOCTOR_JOB_PID_FILE = lib.RUNTIME_STATE_DIR + "/doctor-job.pid";
const DOCTOR_JOB_MAX_AGE_SEC = 300;

function doctor_pid_alive(pid, expected_starttime) {
	let p = int(pid || 0);
	if (p <= 1) return false;
	let st_raw = fs.readfile("/proc/" + p + "/status");
	if (!st_raw) return false;
	let state = null;
	for (let line in split(st_raw, /\r?\n/)) {
		let m = match(line, /^State:\s+([A-Za-z])/);
		if (m) { state = m[1]; break; }
	}
	if (!state || state == "Z" || state == "X")
		return false;
	let exp = lib.as_string(expected_starttime);
	if (exp != "" && match(exp, /^[0-9]+$/)) {
		let stat_raw = fs.readfile("/proc/" + p + "/stat");
		if (!stat_raw) return false;
		let rp = rindex(stat_raw, ")");
		if (rp < 0) return false;
		let fields = split(substr(stat_raw, rp + 2), " ");
		if (length(fields) <= 19 || fields[19] != exp)
			return false;
	}
	return true;
}

function doctor_pid_starttime(pid) {
	let p = int(pid || 0);
	if (p <= 1) return "";
	let stat_raw = fs.readfile("/proc/" + p + "/stat");
	if (!stat_raw) return "";
	let rp = rindex(stat_raw, ")");
	if (rp < 0) return "";
	let fields = split(substr(stat_raw, rp + 2), " ");
	return (length(fields) > 19 && match(fields[19], /^[0-9]+$/)) ? fields[19] : "";
}

function start_async_job(kind, inner_request) {
	let lock_st = lib.lock_status();
	if (lock_st.locked) {
		return {
			success: false,
			error: "busy",
			message: "Операция RouteX Doctor уже выполняется. Дождитесь завершения."
		};
	}
	lib.ensure_dir(lib.RUNTIME_STATE_DIR, 493);
	let job_id = sprintf("job-%d-%06d", int(clock()[0]), int(clock()[1] / 1000));
	let initial = {
		job_id,
		kind,
		state: "running",
		started_at: lib.now_epoch(),
		worker_pid: 0,
		worker_starttime: "",
		result: null
	};
	lib.write_json_file(JOB_FILE, initial);
	fs.unlink(DOCTOR_JOB_PID_FILE);

	let req_file = lib.RUNTIME_STATE_DIR + "/doctor-job-req.json";
	lib.write_json_file(req_file, inner_request);

	let cmd = "ucode -L " + lib.shell_quote(lib.LIB_DIR) + " " + lib.shell_quote(lib.LIB_DIR + "/doctor/doctor.uc") +
		" run-job " + lib.shell_quote(job_id) + " " + lib.shell_quote(req_file) +
		" >/dev/null 2>&1 & echo $! > " + lib.shell_quote(DOCTOR_JOB_PID_FILE);
	system(cmd);

	return { success: true, async: true, job_id, state: "running" };
}

function get_job_status(job_id) {
	let doc = lib.read_json_file(JOB_FILE);
	if (type(doc) != "object")
		return { success: false, error: "job_not_found" };
	if (job_id && job_id != "" && doc.job_id != job_id)
		return { success: false, error: "job_mismatch", current_job_id: doc.job_id };
	if (doc.state == "running") {
		let pid_raw = fs.readfile(DOCTOR_JOB_PID_FILE);
		let pid = int(doc.worker_pid || (pid_raw ? trim(pid_raw) : 0));
		let age = lib.now_epoch() - int(doc.started_at || 0);
		let within_grace = (pid <= 1 && age >= 0 && age < 5);
		let timed_out = age > DOCTOR_JOB_MAX_AGE_SEC;
		if (timed_out || (!within_grace && (pid <= 1 || !doctor_pid_alive(pid, doc.worker_starttime)))) {
			doc.state = "done";
			doc.finished_at = lib.now_epoch();
			doc.result = {
				success: false,
				error: timed_out ? "timeout" : "worker_exited",
				message: timed_out
					? "Превышено время ожидания операции RouteX Doctor"
					: "Фоновая задача RouteX Doctor завершилась неожиданно"
			};
			lib.write_json_file(JOB_FILE, doc);
			fs.unlink(DOCTOR_JOB_PID_FILE);
		}
	}
	return { success: true, job: doc };
}

function handle_action(payload_str) {
	let request;
	try {
		request = json(payload_str);
	} catch (e) {
		return { success: false, error: "invalid_json" };
	}
	if (type(request) != "object" || type(request.action) != "string")
		return { success: false, error: "invalid_request" };

	let act = request.action;
	if (act == "status")
		return get_status();
	if (act == "diagnose")
		return run_diagnostics(request.mode || "quick", !!request.auto_fix);
	if (act == "diagnose_async")
		return start_async_job("diagnose", { action: "diagnose", mode: request.mode || "quick", auto_fix: !!request.auto_fix });
	if (act == "fix")
		return fix_issue_action(request);
	if (act == "fix_async")
		return start_async_job("fix", { action: "fix", all_safe: !!request.all_safe, issue_id: request.issue_id || "", confirmed: !!request.confirmed, variant: request.variant || "" });
	if (act == "job_status")
		return get_job_status(lib.as_string(request.job_id || ""));
	if (act == "history_list")
		return { success: true, runs: history_store.list_runs() };
	if (act == "history_get") {
		let r = history_store.get_run(lib.as_string(request.id));
		return r ? { success: true, run: r } : { success: false, error: "not_found" };
	}
	if (act == "history_clear")
		return history_store.clear_history(int(request.keep || 0));
	if (act == "report")
		return report_gen.generate_report(lib.as_string(request.run_id || ""));
function propose_service_check_fixes(findings) {
	if (type(findings) != "array")
		return { success: false, error: "invalid_findings" };

	const CATALOG = {
		sc_core_stopped: {
			fix_id: "restart_routex",
			title: "Запустить / перезапустить службу RouteX и активное ядро",
			description: "Активное ядро остановлено. Безопасный перезапуск RouteX поднимет ядро и восстановит правила без изменения пользовательских настроек.",
			command_summary: "/etc/init.d/routex restart",
			safety_level: 1,
			auto_applicable: true
		},
		sc_dnsmasq_down: {
			fix_id: "restart_dnsmasq",
			title: "Перезапустить dnsmasq",
			description: "Служба dnsmasq не запущена. Перезапуск восстановит локальный DNS.",
			command_summary: "/etc/init.d/dnsmasq restart",
			safety_level: 1,
			auto_applicable: true
		},
		sc_dns_failure: {
			fix_id: "restore_dnsmasq_failsafe",
			title: "Восстановить DNS-цепочку (failsafe dnsmasq)",
			description: "Локальный DNS не резолвит домены. Восстановит безопасную конфигурацию dnsmasq и перезапустит DNS.",
			command_summary: "/usr/bin/routex dnsmasq_restore",
			safety_level: 2,
			auto_applicable: true
		},
		sc_clash_api_unreachable: {
			fix_id: "reload_routex",
			title: "Перезагрузить конфигурацию RouteX",
			description: "Clash API не отвечает при запущенном ядре. Мягкая перезагрузка RouteX восстановит контроллер.",
			command_summary: "/etc/init.d/routex reload",
			safety_level: 1,
			auto_applicable: true
		},
		sc_tproxy_inactive: {
			fix_id: "reload_routex",
			title: "Переприменить правила TProxy и nftables",
			description: "Правила TProxy не обнаружены. Перезагрузка RouteX пересоздаст таблицы nftables без изменения конфига.",
			command_summary: "/etc/init.d/routex reload",
			safety_level: 2,
			auto_applicable: true
		},
		sc_route_mismatch: {
			fix_id: "update_lists",
			title: "Обновить списки маршрутизации RouteX",
			description: "Фактический маршрут не совпал с ожидаемым. Обновление списков и nft-наборов актуализирует правила.",
			command_summary: "/usr/bin/routex list_update",
			safety_level: 2,
			auto_applicable: true
		},
		sc_config_invalid: {
			fix_id: "manual_review",
			title: "Проверить конфигурацию ядра вручную",
			description: "Обнаружена синтаксическая ошибка конфигурации ядра. Требуется ручная проверка или откат из вкладки Configuration History.",
			command_summary: "manual",
			safety_level: 4,
			auto_applicable: false
		},
		sc_tls_dpi_or_reset: {
			fix_id: "manual_review",
			title: "Проверить прокси-узел или правила обхода DPI",
			description: "Обнаружен сброс TLS (возможен DPI). Проверьте выбранный прокси-сервер во вкладке Dashboard / Sections.",
			command_summary: "manual",
			safety_level: 4,
			auto_applicable: false
		},
		sc_service_unreachable: {
			fix_id: "reload_routex",
			title: "Перезагрузить RouteX для восстановления маршрутов",
			description: "Часть сервисов недоступна. Перезагрузка RouteX обновит соединения и маршруты ядра.",
			command_summary: "/etc/init.d/routex reload",
			safety_level: 2,
			auto_applicable: true
		}
	};

	let proposals = [];
	let seen = {};
	for (let f in findings) {
		if (type(f) != "object" || !f.code) continue;
		let tpl = CATALOG[f.code];
		if (!tpl) continue;
		let dedup = tpl.fix_id + ":" + f.code;
		if (seen[dedup]) continue;
		seen[dedup] = true;
		push(proposals, {
			finding_code: f.code,
			finding_detail: lib.as_string(f.detail || ""),
			severity: lib.as_string(f.severity || "warning"),
			fix_id: tpl.fix_id,
			title: tpl.title,
			description: tpl.description,
			command_summary: tpl.command_summary,
			safety_level: tpl.safety_level,
			auto_applicable: tpl.auto_applicable,
			requires_confirmation: true
		});
	}
	return { success: true, count: length(proposals), proposals: proposals };
}

function apply_service_check_fix(fix_id, confirmed) {
	fix_id = lib.as_string(fix_id);
	if (confirmed !== true) {
		return {
			success: false,
			status: "confirmation_required",
			fix_id: fix_id,
			message: "Применение исправления заблокировано: требуется явное подтверждение пользователя (confirmed=true)."
		};
	}

	const SAFE_COMMANDS = {
		restart_dnsmasq: "/etc/init.d/dnsmasq restart",
		restore_dnsmasq_failsafe: "/usr/bin/routex dnsmasq_restore",
		restart_routex: "/etc/init.d/routex restart",
		reload_routex: "/etc/init.d/routex reload",
		update_lists: "/usr/bin/routex list_update"
	};

	let cmd = SAFE_COMMANDS[fix_id];
	if (!cmd)
		return { success: false, error: "unsupported_fix_id", message: "Данное исправление не поддерживает автоприменение." };

	let lock = lib.acquire_lock("sc_fix:" + fix_id);
	if (!lock)
		return { success: false, error: "busy", message: "RouteX Doctor уже выполняет другую операцию." };

	let out = "";
	let code = -1;
	try {
		let p = fs.popen(cmd + " 2>&1", "r");
		if (p) {
			out = p.read("all") || "";
			let st = p.close();
			code = st == null ? -1 : (st > 255 ? int(st / 256) : int(st));
		}
	} catch (e) {
		out = lib.as_string(e);
	}
	lib.release_lock(lock);
	lib.log_doctor("Applied confirmed Service Check fix '" + fix_id + "' (exit=" + code + ")", code == 0 ? "info" : "warn");
	return {
		success: code == 0,
		fix_id: fix_id,
		exit_code: code,
		message: code == 0 ? ("Исправление '" + fix_id + "' успешно применено.") : ("Ошибка применения '" + fix_id + "' (код " + code + ")"),
		output: substr(lib.trim_str(out), 0, 1000)
	};
}

	if (act == "service_check_propose")
		return propose_service_check_fixes(request.findings);
	if (act == "service_check_apply_fix")
		return apply_service_check_fix(request.fix_id, request.confirmed === true);
	if (act == "set_boot_mode")
		return set_boot_mode(request.boot_mode);

	return { success: false, error: "unsupported_action" };
}

// CLI entrypoint
let cmd = ARGV[0] || "status";
if (cmd == "run-job") {
	let job_id = lib.as_string(ARGV[1]);
	let req_file = lib.as_string(ARGV[2]);
	let self_stat = fs.readfile("/proc/self/stat");
	let self_m = self_stat ? match(self_stat, /^(\d+)/) : null;
	let self_pid = self_m ? int(self_m[1]) : 0;
	let cur_doc = lib.read_json_file(JOB_FILE);
	if (type(cur_doc) == "object" && cur_doc.job_id == job_id && self_pid > 1) {
		cur_doc.worker_pid = self_pid;
		cur_doc.worker_starttime = doctor_pid_starttime(self_pid);
		lib.write_json_file(JOB_FILE, cur_doc);
	}
	let req_raw = fs.readfile(req_file) || "{}";
	fs.unlink(req_file);
	let res = handle_action(req_raw);
	let done_doc = {
		job_id,
		state: "done",
		finished_at: lib.now_epoch(),
		result: res
	};
	lib.write_json_file(JOB_FILE, done_doc);
	fs.unlink(DOCTOR_JOB_PID_FILE);
	exit(0);
}
if (cmd == "action") {
	print(sprintf("%J\n", handle_action(ARGV[1] || "{}")));
	exit(0);
}
if (cmd == "boot-check") {
	let bm = get_boot_mode();
	if (bm == "disabled")
		exit(0);
	let res = run_diagnostics("boot", bm == "check_and_fix");
	lib.log_doctor("Boot check (" + bm + ") completed: " + (res.success ? res.run.overall_status : res.error), "info");
	exit(res.success ? 0 : 1);
}
if (cmd == "quick" || cmd == "full") {
	let res = run_diagnostics(cmd, false);
	print(sprintf("%J\n", res));
	exit(res.success ? 0 : 1);
}
if (cmd == "fix") {
	let res = run_diagnostics("quick", true);
	print(sprintf("%J\n", res));
	exit(res.success ? 0 : 1);
}
if (cmd == "report") {
	let res = report_gen.generate_report("");
	print(res.report || "");
	exit(res.success ? 0 : 1);
}
if (cmd == "status") {
	print(sprintf("%J\n", get_status()));
	exit(0);
}

warn("Usage: doctor.uc <action <json>|quick|full|fix|report|status|boot-check>\n");
exit(1);
