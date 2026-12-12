#!/usr/bin/env ucode
// RouteX Adblock — Main Orchestrator, Async Job Runner & CLI/RPC Action Dispatcher

let fs = require("fs");
let common = require("adblock.common");
let builder = require("adblock.builder");
let network = require("adblock.network");
let stats = require("adblock.stats");

const SELF_SCRIPT = common.LIB_DIR + "/adblock/adblock.uc";
const ACTIVE_JOB_FILE = common.JOBS_DIR + "/current.json";
const ACTIVE_PID_FILE = common.JOBS_DIR + "/current.pid";

function read_job() {
	let j = common.read_json_file(ACTIVE_JOB_FILE);
	if (!j || type(j) != "object") return null;
	if (j.status == "running" || j.status == "queued") {
		let pid = int(common.trim_str(fs.readfile(ACTIVE_PID_FILE) || "0"));
		let queued_grace = (j.status == "queued" && (time() - int(j.started_at || 0)) < 5);
		if (!queued_grace && (pid <= 1 || !common.is_pid_alive(pid))) {
			j.status = "failed";
			j.error = j.error || "Фоновая задача завершилась неожиданно";
			j.finished_at = time();
			common.write_json_atomic(ACTIVE_JOB_FILE, j);
		}
	}
	return j;
}

function write_job(job) {
	common.ensure_dirs();
	job.updated_at = time();
	return common.write_json_atomic(ACTIVE_JOB_FILE, job);
}

function is_job_running() {
	let j = read_job();
	return j != null && (j.status == "running" || j.status == "queued");
}

function append_job_log(job, line) {
	if (!job) return;
	if (type(job.logs) != "array") job.logs = [];
	push(job.logs, "" + line);
	if (length(job.logs) > 200)
		job.logs = slice(job.logs, length(job.logs) - 200);
	write_job(job);
}

// Synchronous apply pipeline (used inside background job worker and CLI adblock_apply / adblock_cron)
function run_apply_sync_locked(mode, job) {
	let cfg = common.load_settings();
	let meta = common.load_meta();
	let force = (mode == "force");
	let boot_only = (mode == "boot");

	function log_line(msg) {
		if (job) append_job_log(job, msg);
	}

	if (!cfg.enabled) {
		log_line("Блокировка рекламы выключена — очищаем правила...");
		builder.unplug_dnsmasq_conf();
		stats.unplug_stats_conf();
		network.stop_free_dns();
		network.stop_dot_block();
		network.stop_ip_block();
		builder.sync_update_cron(cfg);
		stats.sync_stats_cron(cfg);
		builder.restart_dnsmasq_and_wait(12);
		meta.last_error = "";
		common.save_meta(meta);
		log_line("✓ Блокировка рекламы отключена");
		return { ok: true, disabled: true };
	}

	// Do not apply while a temporary pause is active: leave the stashed conf untouched.
	if (int(cfg.paused_until || 0) > time()) {
		log_line("Блокировка рекламы на паузе — пропускаем применение");
		common.log_syslog("на паузе — пропускаем применение", "info");
		return { ok: true, skipped: "paused" };
	}

	fs.unlink(common.RUN_DIR + "/paused.conf");
	// Sweep stale temp files from any previously crashed jobs so /tmp RAM stays clean
	let job_entries = fs.lsdir(common.JOBS_DIR);
	if (job_entries) {
		for (let jf in job_entries) {
			if (match(jf, /^(ab\.(old|dl|clean|allow|block|free|dot|ip)\.|routex-adblock\.conf\.(new|quick)\.)/) != null)
				fs.unlink(common.JOBS_DIR + "/" + jf);
		}
	}
	let ids = common.active_domain_source_ids(cfg);
	let lv = common.level_info(cfg.list) || { title: cfg.list };
	log_line("Применение профиля: HaGeZi " + lv.title +
		(cfg.tif ? " + TIF" : "") +
		(cfg.doh_block ? " + запрет DoH" : "") +
		(cfg.dot_block ? " + запрет DoT" : "") +
		(length(cfg.tachyon_domains) > 0 ? " + Tachyon (" + length(cfg.tachyon_domains) + ")" : ""));

	let mem = common.get_mem_info();
	if (mem.avail_kb > 0 && mem.avail_kb < 49152)
		log_line("⚠ Свободной памяти мало: " + int(mem.avail_kb / 1024) + " МБ — будет использован бережный режим");

	// Step 1: Download/refresh domain sources (unless boot_only and local files already exist)
	let now = time();
	let partial_fail = false;
	for (let id in ids) {
		let local_path = builder.source_file_path(id);
		let s_meta = (meta.sources && meta.sources[id]) || {};
		let age = now - int(s_meta.updated || 0);
		let is_fresh = local_path != "" && !force && (boot_only || (age >= 0 && age < 43200));

		if (is_fresh) {
			log_line("  ✓ " + common.source_title(id) + ": локальная копия актуальна");
			continue;
		}
		let dl = builder.download_source(id, log_line);
		if (!dl.ok) {
			if (local_path != "") {
				log_line("  ! " + common.source_title(id) + ": обновить не удалось — оставлена прежняя копия");
				partial_fail = true;
			} else if (substr(id, 0, 2) == "t_") {
				log_line("  ! " + common.source_title(id) + ": не скачался — сборка без него");
				partial_fail = true;
			} else {
				let err_msg = "Не удалось скачать " + common.source_title(id) + " (" + (dl.error || "сеть недоступна") + ")";
				log_line("ОШИБКА: " + err_msg);
				meta = common.load_meta();
				meta.last_error = err_msg;
				meta.last_error_at = time();
				common.save_meta(meta);
				return { ok: false, error: "download_failed", message: err_msg };
			}
		}
	}

	builder.cleanup_unused_sources(ids);

	// Step 2: Build dnsmasq conf (OOM-safe with lean fallback)
	log_line("Собираем список для dnsmasq...");
	let conf_tmp = common.JOBS_DIR + "/routex-adblock.conf.new." + common.current_pid();
	let built = builder.build_dnsmasq_conf(cfg, conf_tmp, log_line);
	if (!built.ok) {
		fs.unlink(conf_tmp);
		let err_msg = built.message || built.error || "Ошибка сборки списка";
		log_line("ОШИБКА: " + err_msg);
		meta = common.load_meta();
		meta.last_error = err_msg;
		meta.last_error_at = time();
		common.save_meta(meta);
		return { ok: false, error: built.error, message: err_msg };
	}
	log_line("  ✓ К блокировке: " + built.count + " доменов (белый и чёрный списки учтены)");

	// Step 3: Atomic install into dnsmasq + optional stats conf + 30s healthcheck rollback
	log_line("Подключаем список к dnsmasq и проверяем DNS...");
	let inst = builder.install_dnsmasq_conf(conf_tmp, log_line, (dirs) => {
		cfg.stats_enabled = !!common.load_settings().stats_enabled;
		if (cfg.stats_enabled)
			stats.plug_stats_conf(dirs);
		else
			stats.unplug_stats_conf();
	});
	fs.unlink(conf_tmp);

	if (!inst.ok) {
		if (cfg.stats_enabled)
			stats.stats_guard(cfg);
		let err_msg = inst.message || inst.error || "dnsmasq не запустился";
		log_line("ОШИБКА: " + err_msg);
		meta = common.load_meta();
		meta.last_error = err_msg;
		meta.last_error_at = time();
		common.save_meta(meta);
		return { ok: false, error: inst.error, message: err_msg };
	}
	log_line("  ✓ dnsmasq работает (RAM: " + int(common.get_dnsmasq_rss_kb() / 1024) + " МБ)");

	// Step 4: Sync per-device bypass, DoT/DNS hijack & IP firewall
	let free_res = network.sync_free_dns(cfg);
	if (free_res.running)
		log_line("  ✓ Обход для устройств (" + free_res.count + ") активен на порту :" + common.FREE_DNS_PORT);
	else if (!free_res.ok)
		log_line("  ! Обход для устройств не запустился: " + (free_res.error || "unknown"));

	let dot_res = network.sync_dot_block(cfg);
	if (dot_res.active)
		log_line("  ✓ Анти-обход (nftables): " + (dot_res.dot_block ? "DoT:853 " : "") + (dot_res.dns_hijack ? "DNS-перехват:53" : ""));

	if (length(cfg.tachyon_ips) > 0) {
		log_line("Обновляем IP-блоклист в nftables...");
		network.sync_ip_block(cfg, force, log_line);
	} else {
		network.stop_ip_block();
	}

	// Step 5: Reconcile any stats_enabled toggle made during Step 4, then sync cron & metadata
	let latest_stats = !!common.load_settings().stats_enabled;
	if (latest_stats != cfg.stats_enabled) {
		cfg.stats_enabled = latest_stats;
		if (cfg.stats_enabled) {
			stats.plug_stats_conf();
			builder.restart_dnsmasq();
			stats.stats_guard(cfg);
		} else {
			stats.unplug_stats_conf();
			builder.restart_dnsmasq_and_wait(12);
		}
	}
	builder.sync_update_cron(cfg);
	stats.sync_stats_cron(cfg);

	meta = common.load_meta();
	meta.count = built.count;
	meta.lean_mode = !!built.lean;
	if (!boot_only) meta.updated = time();
	meta.last_error = partial_fail ? "Часть дополнительных списков не обновилась" : "";
	meta.last_error_at = partial_fail ? time() : 0;
	common.save_meta(meta);

	log_line("✓ Готово: блокировка рекламы активна (" + built.count + " доменов)");
	return { ok: true, count: built.count, lean: !!built.lean };
}

function run_apply_sync(mode, job) {
	if (!common.try_lock_apply())
		return { ok: false, error: "apply_busy", message: "Другое применение блокировки рекламы уже выполняется" };
	let res;
	try {
		res = run_apply_sync_locked(mode, job);
	} catch (e) {
		common.unlock_apply();
		common.log_syslog("Exception in run_apply_sync: " + e, "err");
		return { ok: false, error: "internal_error", message: "" + e };
	}
	common.unlock_apply();
	return res;
}

function sync_pause_cron(paused_until) {
	if (int(paused_until || 0) > time()) {
		let line = "* * * * * " + common.BIN_PATH + " adblock_watchdog >/dev/null 2>&1 " + common.PAUSE_CRON_TAG;
		return builder.update_cron_line(common.PAUSE_CRON_TAG, line);
	}
	return builder.update_cron_line(common.PAUSE_CRON_TAG, null);
}

function run_watchdog() {
	let cfg = common.load_settings();
	if (!cfg.enabled) {
		sync_pause_cron(0);
		return { ok: true, action: "disabled" };
	}
	let now = time();
	let pu = int(cfg.paused_until || 0);
	if (pu > 0) {
		if (now < pu)
			return { ok: true, action: "paused", remaining: pu - now };
		// Pause expired -> auto-resume!
		if (!common.try_lock_apply())
			return { ok: true, action: "busy" };
		let wd_res;
		try {
			cfg.paused_until = 0;
			common.save_settings(cfg);
			sync_pause_cron(0);
			common.log_syslog("Temporary pause expired; automatically resuming Adblock", "info");
			if (builder.restore_stashed_conf()) {
				if (cfg.stats_enabled) stats.plug_stats_conf();
				if (builder.restart_dnsmasq_and_wait(15)) {
					network.sync_free_dns(cfg);
					network.sync_dot_block(cfg);
					network.resume_ip_block(cfg);
					let meta = common.load_meta();
					wd_res = { ok: true, action: "auto_resumed", fast: true, count: int(meta.count || 0) };
				}
			}
			if (!wd_res) {
				let r = run_apply_sync_locked("boot", null);
				wd_res = { ok: r.ok, action: "auto_resumed", count: r.count };
			}
		} catch (e) {
			common.unlock_apply();
			common.log_syslog("Exception in watchdog auto-resume: " + e, "err");
			return { ok: false, action: "auto_resumed", error: "" + e };
		}
		common.unlock_apply();
		return wd_res;
	}
	if (is_job_running() || common.apply_lock_held() || fs.stat("/var/run/routex.reload.lock") != null)
		return { ok: true, action: "busy" };

	let healed = [];
	if (!common.is_adblock_applied()) {
		let r = run_apply_sync("boot", null);
		if (r.ok) push(healed, "dnsmasq_conf");
		return { ok: r.ok, action: "healed", healed };
	}
	let free_devs = common.load_free_devices();
	if (length(free_devs) > 0) {
		let fst = network.get_free_status();
		if (!fst.running) {
			if (network.sync_free_dns(cfg).ok) push(healed, "free_dns");
		}
	}
	if (cfg.dot_block || cfg.dns_hijack) {
		if (!network.get_dot_status().active) {
			if (network.sync_dot_block(cfg).ok) push(healed, "dot_nft");
		}
	}
	if (length(cfg.tachyon_ips || []) > 0) {
		if (!network.get_ip_status().live) {
			if (network.resume_ip_block(cfg).ok) push(healed, "ip_nft");
		}
	}
	return { ok: true, action: length(healed) > 0 ? "healed" : "healthy", healed };
}

function build_status() {
	let cfg = common.load_settings();
	let now_ts = time();
	let pu = int(cfg.paused_until || 0);
	if (cfg.enabled && pu > 0 && now_ts >= pu && !is_job_running()) {
		run_watchdog();
		cfg = common.load_settings();
		pu = int(cfg.paused_until || 0);
	}
	let paused = cfg.enabled && pu > now_ts;
	let meta = common.load_meta();
	let mem = common.get_mem_info();
	let job = read_job();

	let applied = common.is_adblock_applied();
	let ram_mb = int((mem.total_kb || 0) / 1024);
	let recommended_list = ram_mb > 0 && ram_mb < 96 ? "light" : (ram_mb > 0 && ram_mb < 192 ? "multi" : "pro");

	return {
		success: true,
		settings: cfg,
		paused,
		pause_remaining: paused ? (pu - now_ts) : 0,
		applied,
		stats_applied: common.is_stats_applied(),
		count: (cfg.enabled && applied) ? int(meta.count || 0) : 0,
		updated: int(meta.updated || 0),
		last_error: meta.last_error || "",
		last_error_at: int(meta.last_error_at || 0),
		lean_mode: !!meta.lean_mode,
		recommended_list,
		routex_chain: common.get_core_engine_info(),
		builtin_hosts: common.get_routex_own_hosts(),
		sources: meta.sources || {},
		ip_sources: meta.ip_sources || {},
		dns_rss_kb: common.get_dnsmasq_rss_kb(),
		ram_total_kb: mem.total_kb,
		ram_avail_kb: mem.avail_kb,
		now: time(),
		free: network.get_free_status(),
		ip_firewall: network.get_ip_status(),
		dot_firewall: network.get_dot_status(),
		allow_text: common.load_allow_text(),
		allow_default: common.DEFAULT_ALLOW_TEXT,
		block_text: common.load_block_text(),
		job: job ? {
			id: job.id,
			mode: job.mode,
			status: job.status,
			started_at: job.started_at,
			updated_at: job.updated_at,
			finished_at: job.finished_at || 0,
			error: job.error || "",
			logs: job.logs || []
		} : null,
		catalog: {
			levels: common.LIST_LEVELS,
			extra: common.EXTRA_LISTS,
			tachyon_domains: common.TACHYON_DOMAIN_LISTS,
			tachyon_ips: common.TACHYON_IP_LISTS
		}
	};
}

// Fast rebuild without re-downloading (used when editing whitelist/blacklist)
function quick_rebuild_if_enabled() {
	let cfg = common.load_settings();
	if (!cfg.enabled) return { ok: true, rebuilt: false };
	if (int(cfg.paused_until || 0) > time()) {
		fs.unlink(common.RUN_DIR + "/paused.conf");
		return { ok: true, rebuilt: false, message: "Списки сохранены и применятся автоматически после снятия паузы" };
	}
	if (is_job_running() || common.apply_lock_held())
		return { ok: true, rebuilt: false, message: "Список сохранён и применится после завершения текущего обновления" };
	if (!common.try_lock_apply())
		return { ok: true, rebuilt: false, message: "Список сохранён и применится после завершения текущего обновления" };
	let conf_tmp = common.JOBS_DIR + "/routex-adblock.conf.quick." + common.current_pid();
	let qres;
	try {
		let built = builder.build_dnsmasq_conf(cfg, conf_tmp, null);
		if (!built.ok) {
			fs.unlink(conf_tmp);
			qres = { ok: false, error: built.error, message: built.message };
		} else {
			let inst = builder.install_dnsmasq_conf(conf_tmp, null, (dirs) => {
				if (cfg.stats_enabled) stats.plug_stats_conf(dirs);
			});
			fs.unlink(conf_tmp);
			if (!inst.ok) {
				qres = { ok: false, error: inst.error, message: inst.message };
			} else {
				network.sync_free_dns(cfg);
				let meta = common.load_meta();
				meta.count = built.count;
				meta.lean_mode = !!built.lean;
				meta.last_error = "";
				common.save_meta(meta);
				qres = { ok: true, rebuilt: true, count: built.count };
			}
		}
	} catch (e) {
		fs.unlink(conf_tmp);
		common.unlock_apply();
		return { ok: false, error: "internal_error", message: "" + e };
	}
	common.unlock_apply();
	return qres;
}

function start_apply_async(mode) {
	if (is_job_running() || common.apply_lock_held())
		return { success: false, error: "job_already_running", message: "Обновление уже выполняется", job: read_job() };

	common.ensure_dirs();
	let job_id = "ab_" + time() + "_" + (common.current_pid() % 10000);
	let job = {
		id: job_id,
		mode: mode || "apply",
		status: "queued",
		started_at: time(),
		updated_at: time(),
		finished_at: 0,
		error: "",
		logs: [ "Запуск задачи обновления блокировки рекламы..." ]
	};
	write_job(job);

	let cmd = "(ucode -L " + common.shell_quote(common.LIB_DIR) + " " + common.shell_quote(SELF_SCRIPT) +
		" run-job " + common.shell_quote(mode || "apply") + ") >/dev/null 2>&1 </dev/null &";
	common.run_cmd(cmd);

	return { success: true, job_id, job };
}

function execute_job(mode) {
	common.ensure_dirs();
	common.write_text_atomic(ACTIVE_PID_FILE, "" + common.current_pid() + "\n");
	let job = read_job() || {
		id: "ab_" + time(),
		mode: mode || "apply",
		status: "running",
		started_at: time(),
		logs: []
	};
	job.status = "running";
	write_job(job);

	let res = run_apply_sync(mode || "apply", job);
	job.status = res.ok ? "done" : "failed";
	job.error = res.ok ? "" : (res.message || res.error || "Ошибка");
	job.finished_at = time();
	write_job(job);
	fs.unlink(ACTIVE_PID_FILE);
	return res.ok ? 0 : 1;
}

function add_domain_to_file(file_path, default_text, domain) {
	let raw = fs.readfile(file_path);
	if (raw == null) raw = default_text || "";
	let existing = common.normalize_domain_lines(raw);
	for (let d in existing) {
		if (d == domain) return raw;
	}
	if (length(raw) > 0 && substr(raw, -1) != "\n") raw += "\n";
	raw += domain + "\n";
	common.write_text_atomic(file_path, raw);
	return raw;
}

function remove_domain_from_file(file_path, default_text, domain) {
	let raw = fs.readfile(file_path);
	if (raw == null) raw = default_text || "";
	let out = [];
	for (let line in split(raw, /\r?\n/)) {
		if (common.normalize_domain(line) == domain) continue;
		push(out, line);
	}
	let text = join("\n", out);
	if (text != "" && substr(text, -1) != "\n") text += "\n";
	common.write_text_atomic(file_path, text);
	return text;
}

function handle_action(raw_json) {
	let req;
	try {
		req = type(raw_json) == "string" ? json(raw_json) : raw_json;
	} catch (e) {
		return { success: false, error: "invalid_json" };
	}
	if (type(req) != "object")
		return { success: false, error: "invalid_request" };

	let action = common.as_string(req.action);

	// ---- Read-only actions ----
	if (action == "status")
		return build_status();

	if (action == "catalog") {
		return {
			success: true,
			catalog: {
				levels: common.LIST_LEVELS,
				extra: common.EXTRA_LISTS,
				tachyon_domains: common.TACHYON_DOMAIN_LISTS,
				tachyon_ips: common.TACHYON_IP_LISTS
			}
		};
	}

	if (action == "job_status")
		return { success: true, now: time(), job: read_job() };

	if (action == "check_domain") {
		let cfg = common.load_settings();
		let r = builder.check_domain(cfg, req.domain);
		r.success = r.ok;
		return r;
	}

	if (action == "devices_list")
		return { success: true, free: network.get_free_status() };

	if (action == "stats_get")
		return { success: true, stats: stats.get_stats_report() };

	if (action == "query_log")
		return { success: true, log: stats.get_query_log(req) };

	if (action == "stats_bundle") {
		let b = stats.get_stats_bundle(req);
		return { success: true, stats: b.stats, log: b.log };
	}

	if (action == "export_config") {
		return {
			success: true,
			bundle: {
				format: "routex-adblock-v1",
				exported_at: time(),
				settings: common.load_settings(),
				allow_text: common.load_allow_text(),
				block_text: common.load_block_text(),
				free_devices: common.load_free_devices()
			}
		};
	}

	// ---- Mutating actions ----
	if (action == "save_settings") {
		let cur = common.load_settings();
		let s = type(req.settings) == "object" ? req.settings : req;
		if (s.enabled != null) cur.enabled = !!s.enabled;
		if (s.list && common.level_info(s.list)) cur.list = s.list;
		if (s.tif != null) cur.tif = !!s.tif;
		if (s.doh_block != null) cur.doh_block = !!s.doh_block;
		if (s.dot_block != null) cur.dot_block = !!s.dot_block;
		if (s.dns_hijack != null) cur.dns_hijack = !!s.dns_hijack;
		if (s.auto_update != null) cur.auto_update = !!s.auto_update;
		if (type(s.tachyon_domains) == "array") {
			let td = [];
			let seen = {};
			for (let id in s.tachyon_domains) {
				if (common.tachyon_domain_info(id) && !seen[id]) { seen[id] = true; push(td, id); }
			}
			cur.tachyon_domains = td;
		}
		if (type(s.tachyon_ips) == "array") {
			let ti = [];
			let seen = {};
			for (let id in s.tachyon_ips) {
				if (common.tachyon_ip_info(id) && !seen[id]) { seen[id] = true; push(ti, id); }
			}
			cur.tachyon_ips = ti;
		}
		if (s.stats_enabled != null) cur.stats_enabled = !!s.stats_enabled;
		if (s.log_size != null) {
			let ls = int(s.log_size);
			if (index([ 0, 800, 2500, 8000 ], ls) >= 0) cur.log_size = ls;
		}
		if (req.apply === true) {
			cur.paused_until = 0;
			common.save_settings(cur);
			sync_pause_cron(0);
			return start_apply_async(req.force ? "force" : "apply");
		}
		common.save_settings(cur);
		return { success: true, settings: cur };
	}

	if (action == "apply" || action == "update_now") {
		let cur = common.load_settings();
		if (req.settings && type(req.settings) == "object") {
			let r = handle_action({ action: "save_settings", settings: req.settings });
			if (!r.success) return r;
			cur = common.load_settings();
		}
		if (!cur.enabled && action == "apply") {
			cur.enabled = true;
		}
		cur.paused_until = 0;
		common.save_settings(cur);
		sync_pause_cron(0);
		return start_apply_async(action == "update_now" || req.force ? "force" : "apply");
	}

	if (action == "pause") {
		let cur = common.load_settings();
		if (!cur.enabled)
			return { success: false, error: "not_enabled", message: "Блокировка рекламы уже выключена" };
		if (!common.try_lock_apply())
			return { success: false, error: "apply_busy", message: "Дождитесь завершения текущего обновления" };
		try {
			let mins = int(req.minutes || 5);
			if (mins < 1) mins = 1;
			if (mins > 1440) mins = 1440;
			cur.paused_until = time() + mins * 60;
			common.save_settings(cur);
			builder.stash_dnsmasq_conf();
			network.stop_free_dns();
			network.stop_dot_block();
			network.pause_ip_block();
			builder.restart_dnsmasq_and_wait(12);
			sync_pause_cron(cur.paused_until);
		} catch (e) {
			common.unlock_apply();
			return { success: false, error: "internal_error", message: "" + e };
		}
		common.unlock_apply();
		return { success: true, paused_until: cur.paused_until, status: build_status() };
	}

	if (action == "resume") {
		if (!common.try_lock_apply())
			return { success: false, error: "apply_busy", message: "Дождитесь завершения текущего обновления" };
		let fast_ok = false;
		try {
			let cur = common.load_settings();
			cur.paused_until = 0;
			cur.enabled = true;
			common.save_settings(cur);
			sync_pause_cron(0);
			// Instant zero-rebuild restore from stashed tmpfs conf + preloaded nft bad4 set (~4-6s)
			if (builder.restore_stashed_conf()) {
				if (cur.stats_enabled) stats.plug_stats_conf();
				if (builder.restart_dnsmasq_and_wait(15)) {
					network.sync_free_dns(cur);
					network.sync_dot_block(cur);
					network.resume_ip_block(cur);
					fast_ok = true;
				}
			}
		} catch (e) {
			common.unlock_apply();
			return { success: false, error: "internal_error", message: "" + e };
		}
		common.unlock_apply();
		if (fast_ok)
			return { success: true, fast: true, status: build_status() };
		// Fallback (e.g. after router reboot while paused): run asynchronously so rpcd never times out
		return start_apply_async("boot");
	}

	if (action == "import_config") {
		let b = req.bundle;
		if (type(b) != "object" || type(b.settings) != "object")
			return { success: false, error: "invalid_bundle", message: "Некорректный JSON-файл конфигурации Adblock" };
		let allow_txt = type(b.allow_text) == "string" ? b.allow_text : common.load_allow_text();
		let block_txt = type(b.block_text) == "string" ? b.block_text : common.load_block_text();
		if (common.lists_size_exceeded(allow_txt, block_txt))
			return { success: false, error: "lists_too_large", message: "Суммарный размер белого и чёрного списков превышает лимит 58 КБ" };
		let sr = handle_action({ action: "save_settings", settings: b.settings });
		if (!sr.success) return sr;
		if (type(b.allow_text) == "string") common.save_allow_text(b.allow_text);
		if (type(b.block_text) == "string") common.save_block_text(b.block_text);
		if (type(b.free_devices) == "array")
			common.save_free_devices(slice(b.free_devices, 0, 256));
		let cur = common.load_settings();
		cur.paused_until = 0;
		common.save_settings(cur);
		sync_pause_cron(0);
		if (cur.enabled)
			return start_apply_async("apply");
		return { success: true, status: build_status() };
	}

	if (action == "disable") {
		let me = common.current_pid();
		let pid = int(common.trim_str(fs.readfile(ACTIVE_PID_FILE) || "0"));
		if (pid > 1 && pid != me && common.is_pid_alive(pid))
			common.run_cmd("kill " + pid + " >/dev/null 2>&1");
		let lock_pid = common.get_apply_lock_pid();
		if (lock_pid > 1 && lock_pid != me && lock_pid != pid && common.is_pid_alive(lock_pid))
			common.run_cmd("kill " + lock_pid + " >/dev/null 2>&1");
		fs.unlink(ACTIVE_PID_FILE);
		fs.unlink(ACTIVE_JOB_FILE);
		common.unlock_apply(true);
		common.acquire_named_lock("net", 3);
		common.acquire_named_lock("stats_cfg", 3);
		let cur = common.load_settings();
		cur.enabled = false;
		cur.paused_until = 0;
		common.save_settings(cur);
		sync_pause_cron(0);
		builder.unplug_dnsmasq_conf();
		stats.unplug_stats_conf();
		network.stop_free_dns();
		network.stop_dot_block();
		network.stop_ip_block();
		builder.sync_update_cron(cur);
		stats.sync_stats_cron(cur);
		builder.restart_dnsmasq_and_wait(12);
		common.release_named_lock("net", true);
		common.release_named_lock("stats_cfg", true);
		return { success: true, status: build_status() };
	}

	if (action == "save_lists") {
		let allow_txt = req.allow_text != null ? common.as_string(req.allow_text) : common.load_allow_text();
		let block_txt = req.block_text != null ? common.as_string(req.block_text) : common.load_block_text();
		if (common.lists_size_exceeded(allow_txt, block_txt))
			return { success: false, error: "lists_too_large", message: "Суммарный размер белого и чёрного списков превышает лимит 58 КБ" };
		if (req.allow_text != null) common.save_allow_text(allow_txt);
		if (req.block_text != null) common.save_block_text(block_txt);
		let r = quick_rebuild_if_enabled();
		return { success: r.ok, error: r.error, message: r.message, count: r.count };
	}

	if (action == "reset_allow_default") {
		common.save_allow_text(common.DEFAULT_ALLOW_TEXT);
		let r = quick_rebuild_if_enabled();
		return { success: r.ok, allow_text: common.DEFAULT_ALLOW_TEXT, count: r.count, error: r.error, message: r.message };
	}

	if (action == "quick_allow" || action == "quick_block") {
		let dom = common.normalize_domain(req.domain);
		if (dom == "")
			return { success: false, error: "invalid_domain", message: "Некорректный домен" };
		common.ensure_dirs();
		if (action == "quick_allow") {
			remove_domain_from_file(common.BLOCK_FILE, "", dom);
			add_domain_to_file(common.ALLOW_FILE, common.DEFAULT_ALLOW_TEXT, dom);
		} else {
			remove_domain_from_file(common.ALLOW_FILE, common.DEFAULT_ALLOW_TEXT, dom);
			add_domain_to_file(common.BLOCK_FILE, "", dom);
		}
		let r = quick_rebuild_if_enabled();
		return { success: r.ok, domain: dom, count: r.count, error: r.error, message: r.message };
	}

	if (action == "free_toggle") {
		let mac = common.normalize_mac(req.mac);
		if (mac == "")
			return { success: false, error: "invalid_mac", message: "Некорректный MAC-адрес" };
		let name = common.trim_str(req.name || "");
		let list = common.load_free_devices();
		let next = [];
		let found = false;
		for (let item in list) {
			if (item.mac == mac) {
				found = true;
				if (req.bypassed === true) push(next, { mac, name: name || item.name });
			} else {
				push(next, item);
			}
		}
		if (!found && req.bypassed !== false)
			push(next, { mac, name });
		common.save_free_devices(next);
		let cfg = common.load_settings();
		if (int(cfg.paused_until || 0) > time())
			return { success: true, free: network.get_free_status() };
		let sync_res = network.sync_free_dns(cfg);
		if (cfg.dot_block || cfg.dns_hijack)
			network.sync_dot_block(cfg);
		return { success: sync_res.ok, free: network.get_free_status(), error: sync_res.error };
	}

	if (action == "stats_config") {
		let cur = common.load_settings();
		let was_on = !!cur.stats_enabled;
		if (req.enabled != null) cur.stats_enabled = !!req.enabled;
		if (req.log_size != null) {
			let ls = int(req.log_size);
			if (index([ 0, 800, 2500, 8000 ], ls) >= 0) cur.log_size = ls;
		}
		common.save_settings(cur);
		if (cur.log_size == 0)
			fs.unlink(common.STATS_DIR + "/querylog.jsonl");
		if (cur.enabled && was_on != cur.stats_enabled) {
			if (common.apply_lock_held()) {
				// An apply job is already running and will plug/unplug stats conf cleanly on install
				stats.sync_stats_cron(cur);
			} else if (common.acquire_named_lock("stats_cfg", 5)) {
				let ok = true;
				try {
					if (cur.stats_enabled) {
						stats.plug_stats_conf();
						stats.sync_stats_cron(cur);
						builder.restart_dnsmasq();
						ok = stats.stats_guard(cur);
					} else {
						stats.unplug_stats_conf();
						stats.sync_stats_cron(cur);
						builder.restart_dnsmasq_and_wait(12);
					}
				} catch (e) {
					common.release_named_lock("stats_cfg");
					return { success: false, error: "internal_error", message: "" + e };
				}
				common.release_named_lock("stats_cfg");
				if (!ok)
					return { success: false, error: "stats_guard_triggered", message: "dnsmasq не запустился со статистикой — статистика выключена" };
			} else {
				return { success: false, error: "stats_busy", message: "Повторите через пару секунд" };
			}
		} else if (!cur.stats_enabled) {
			stats.sync_stats_cron(cur);
		}
		return { success: true, settings: cur, stats: stats.get_stats_report() };
	}

	if (action == "stats_reset") {
		let r = stats.reset_stats();
		return { success: r.ok, error: r.error };
	}

	return { success: false, error: "unknown_action", action };
}

function cleanup_all() {
	let me = common.current_pid();
	let pid = int(common.trim_str(fs.readfile(ACTIVE_PID_FILE) || "0"));
	if (pid > 1 && pid != me && common.is_pid_alive(pid))
		common.run_cmd("kill " + pid + " >/dev/null 2>&1");
	let lock_pid = common.get_apply_lock_pid();
	if (lock_pid > 1 && lock_pid != me && lock_pid != pid && common.is_pid_alive(lock_pid))
		common.run_cmd("kill " + lock_pid + " >/dev/null 2>&1");
	common.acquire_named_lock("net", 3);
	common.acquire_named_lock("stats_cfg", 3);
	builder.unplug_dnsmasq_conf();
	stats.wipe_stats();
	network.stop_free_dns();
	network.stop_dot_block();
	network.stop_ip_block();
	builder.update_cron_line("# routex-adblock", null);
	builder.update_cron_line(common.CRON_TAG, null);
	builder.update_cron_line(common.PAUSE_CRON_TAG, null);
	builder.restart_dnsmasq_and_wait(12);
	common.release_named_lock("net", true);
	common.release_named_lock("stats_cfg", true);
	// Remove all persisted and runtime Adblock data directories completely
	common.remove_tree(common.DATA_DIR);
	common.remove_tree(common.RUN_DIR);
	return { ok: true };
}

// CLI Entrypoint
let cmd = ARGV[0] || "status";
if (cmd == "action") {
	let res = handle_action(ARGV[1] || "{}");
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "run-job") {
	exit(execute_job(ARGV[1] || "apply"));
} else if (cmd == "apply") {
	let res = run_apply_sync(ARGV[1] || "apply", null);
	print(sprintf("%.2J\n", res));
	exit(res.ok ? 0 : 1);
} else if (cmd == "disable") {
	let res = handle_action('{"action":"disable"}');
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "cron") {
	let cfg = common.load_settings();
	if (!cfg.enabled || !cfg.auto_update) exit(0);
	// Skip entirely while a temporary pause is active (run_apply_sync would also guard, but exit early)
	if (int(cfg.paused_until || 0) > time()) exit(0);
	if (int(cfg.paused_until || 0) > 0) {
		cfg.paused_until = 0;
		common.save_settings(cfg);
		sync_pause_cron(0);
	}
	// Avoid racing with an active RouteX reload/update operation
	for (let w = 0; w < 6; w++) {
		if (fs.stat("/var/run/routex.reload.lock") == null) break;
		common.run_cmd("sleep 5");
	}
	if (fs.stat("/var/run/routex.reload.lock") != null || is_job_running() || common.apply_lock_held())
		exit(0);
	let res = run_apply_sync("force", null);
	exit(res.ok ? 0 : 1);
} else if (cmd == "stats-tick") {
	run_watchdog();
	let res = stats.stats_tick();
	exit(res.ok ? 0 : 1);
} else if (cmd == "watchdog") {
	let res = run_watchdog();
	print(sprintf("%.2J\n", res));
	exit(res.ok ? 0 : 1);
} else if (cmd == "boot-sync") {
	let cfg = common.load_settings();
	if (!cfg.enabled) exit(0);
	if (int(cfg.paused_until || 0) > time()) {
		sync_pause_cron(cfg.paused_until);
		exit(0);
	} else if (int(cfg.paused_until || 0) > 0) {
		cfg.paused_until = 0;
		common.save_settings(cfg);
		sync_pause_cron(0);
	}
	// Restore /tmp/dnsmasq.d/routex-adblock.conf + nftables + bypass after router reboot
	if (!common.is_adblock_applied()) {
		let res = run_apply_sync("boot", null);
		exit(res.ok ? 0 : 1);
	}
	network.sync_free_dns(cfg);
	network.sync_dot_block(cfg);
	if (length(cfg.tachyon_ips) > 0)
		network.sync_ip_block(cfg, false, null);
	builder.sync_update_cron(cfg);
	stats.sync_stats_cron(cfg);
	// Catch up missed daily update if router was offline >25h
	if (cfg.auto_update) {
		let meta = common.load_meta();
		let age = time() - int(meta.updated || 0);
		if (meta.updated && age > 90000 && !is_job_running())
			start_apply_async("force");
	}
	exit(0);
} else if (cmd == "check") {
	let res = handle_action({ action: "check_domain", domain: ARGV[1] || "" });
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "cleanup") {
	let res = cleanup_all();
	print(sprintf("%.2J\n", res));
	exit(0);
} else {
	print(sprintf("%.2J\n", build_status()));
	exit(0);
}
