#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");

function find_core_pids(bin_name) {
	let pids = [];
	let seen = {};
	let res = lib.run_args([ "pidof", bin_name ], 3);
	if (res.status == 0) {
		for (let p in split(lib.trim_str(res.output), /[ \t\r\n]+/)) {
			if (match(p, /^[1-9][0-9]*$/) && !seen[p]) {
				seen[p] = true;
				push(pids, p);
			}
		}
	}
	if (length(pids) == 0) {
		let self = lib.self_pid();
		for (let p in fs.glob("/proc/[0-9]*/cmdline")) {
			let m = match(p, /^\/proc\/([0-9]+)\/cmdline$/);
			if (!m || m[1] == self) continue;
			let cmd = fs.readfile(p);
			if (cmd) {
				let norm = join(" ", split(cmd, "\0"));
				if (index(norm, bin_name) >= 0 && index(norm, " run") >= 0 && !seen[m[1]]) {
					seen[m[1]] = true;
					push(pids, m[1]);
				}
			}
		}
	}
	return pids;
}

function process_state(pid) {
	let raw = fs.readfile("/proc/" + pid + "/stat");
	if (!raw)
		return "";
	let end = rindex(raw, ")");
	if (end < 0)
		return "";
	let rest = lib.trim_str(substr(raw, end + 1));
	return length(rest) > 0 ? substr(rest, 0, 1) : "";
}

function listening_ports_snapshot() {
	let res = lib.run_cmd("ss -tulnp 2>/dev/null || netstat -tulnp 2>/dev/null || cat /proc/net/tcp /proc/net/tcp6 2>/dev/null", 4);
	return res.output || "";
}

function port_is_listening(snapshot, port) {
	let p = lib.as_string(port);
	if (p == "" || snapshot == "")
		return false;
	return index(snapshot, ":" + p + " ") >= 0 || index(snapshot, ":" + p + "\t") >= 0 || index(snapshot, ":" + p + "\n") >= 0;
}

function detect_core_version(core_path) {
	let res = lib.run_args([ core_path, "version" ], 5);
	if (res.status != 0)
		return { ok: false, version: "", raw: lib.trim_str(res.output) };
	let raw = lib.trim_str(res.output);
	let first = split(raw, "\n")[0] || "";
	let fields = split(lib.trim_str(first), /[ \t]+/);
	let ver = length(fields) > 0 ? fields[length(fields) - 1] : first;
	return { ok: true, version: ver, raw };
}

function recent_core_startup_errors(core_name) {
	let res = lib.run_cmd("logread 2>/dev/null | grep -E '(sing-box|tachyon-core|routex)' | grep -iE '(fatal|error|panic|failed to start|bind: address already in use)' | tail -n 10", 4);
	if (res.status != 0)
		return "";
	return lib.redact_secrets(lib.trim_str(res.output));
}

function count_xhttp_usage() {
	let count = 0;
	let sources = [];
	for (let p in fs.glob("/etc/routex/subscription-cache/*.json")) {
		if (index(p, ".metadata.json") >= 0) continue;
		let doc = lib.read_json_file(p);
		if (type(doc) == "object" && type(doc.outbounds) == "array") {
			let local_count = 0;
			for (let o in doc.outbounds) {
				if (type(o) == "object" && type(o.transport) == "object" && lc(lib.as_string(o.transport.type)) == "xhttp")
					local_count++;
			}
			if (local_count > 0) {
				count += local_count;
				push(sources, p + " (" + local_count + ")");
			}
		}
	}
	let uci_raw = fs.readfile(lib.CONFIG_FILE) || "";
	if (index(uci_raw, "transport 'xhttp'") >= 0 || index(uci_raw, 'transport "xhttp"') >= 0) {
		count++;
		push(sources, lib.CONFIG_FILE + " (server transport xhttp)");
	}
	return { count, sources };
}

function core_supports_xhttp(core, version_str) {
	if (core.name == "tachyon-core" || core.marker == "tachyon-core")
		return true;
	if (core.marker == "extended" || core.marker == "extended-compressed")
		return true;
	if (index(lc(lib.as_string(version_str)), "extended") >= 0)
		return true;
	return false;
}

function routex_enabled_or_running() {
	let rc = fs.glob("/etc/rc.d/S*routex");
	let enabled = type(rc) == "array" && length(rc) > 0;
	let ubus_res = lib.run_cmd("ubus call service list '{\"name\":\"routex\"}' 2>/dev/null", 3);
	let running = index(ubus_res.output, '"running": true') >= 0 || index(ubus_res.output, '"running":true') >= 0;
	return { enabled, running };
}

function run_check(mode) {
	let issues = [];
	let core = lib.detect_active_core();
	let meta = {
		core_name: core.name,
		core_path: core.path,
		configured_engine: core.configured_engine || "sing-box",
		installed: core.installed,
		executable: core.executable,
		version: "",
		running: false,
		pids: [],
		control_port_open: false,
		tproxy_port_open: false
	};

	// 1. Check binary presence
	if (!core.installed) {
		let alt_hint = core.alt_path != "" ? (" Обнаружено альтернативное ядро: " + core.alt_name + " (" + core.alt_path + ").") : "";
		push(issues, lib.make_issue({
			id: "core_binary_missing",
			code: "CORE_BINARY_MISSING",
			category: "core",
			title: "Исполняемый файл ядра отсутствует",
			description: "Активное ядро (" + core.name + ") не найдено в системе." + alt_hint,
			severity: "critical",
			cause: "Пакет ядра " + core.name + " не установлен, был удалён или повреждён после обновления.",
			proposed_fix: core.alt_path != ""
				? "Переключить активное ядро на установленное (" + core.alt_name + ") или установить " + core.name + " через раздел «Компоненты»."
				: "Установите ядро " + core.name + " через раздел «Компоненты» в интерфейсе RouteX (Doctor не скачивает ядро без вашего разрешения).",
			safety_level: core.alt_path != "" ? 3 : 4,
			fix_action: core.alt_path != "" ? "core_switch_engine" : "",
			fix_params: core.alt_path != "" ? { target_engine: core.alt_name } : {},
			confirm_summary: core.alt_path != "" ? ("Изменить параметр routex.settings.core_engine на '" + core.alt_name + "' и перезапустить RouteX?") : "",
			details: "Expected core: " + core.name + "\nConfigured engine: " + (core.configured_engine || "(default)") + "\nVariant marker: " + (core.marker || "(none)") + "\nAlternate core: " + (core.alt_path || "none")
		}));
		return { category: "core", status: "error", meta, issues };
	}

	// 2. Check binary executability
	if (!core.executable) {
		push(issues, lib.make_issue({
			id: "core_not_executable",
			code: "CORE_NOT_EXECUTABLE",
			category: "core",
			title: "Нет прав на выполнение бинарного файла ядра",
			description: "Файл ядра " + core.path + " существует, но не имеет флага исполнения (+x).",
			severity: "critical",
			cause: "Права доступа к " + core.path + " были сброшены при ручном копировании или восстановлении.",
			proposed_fix: "Восстановить права на выполнение (chmod 0755 " + core.path + ") и перезапустить ядро.",
			safety_level: 2,
			fix_action: "core_fix_permissions",
			fix_params: { path: core.path },
			details: "Binary path: " + core.path
		}));
		return { category: "core", status: "error", meta, issues };
	}

	// 3. Check core version / execution sanity
	let ver = detect_core_version(core.path);
	if (!ver.ok) {
		push(issues, lib.make_issue({
			id: "core_exec_failed",
			code: "CORE_EXEC_FAILED",
			category: "core",
			title: "Бинарный файл ядра не запускается",
			description: "Не удалось выполнить '" + core.path + " version'. Возможно, бинарный файл повреждён или собран под другую архитектуру.",
			severity: "critical",
			cause: "Повреждённый бинарник, несовместимая архитектура CPU или отсутствующая динамическая библиотека.",
			proposed_fix: "Переустановите ядро через раздел «Компоненты» RouteX.",
			safety_level: 4,
			details: "Command: " + core.path + " version\nOutput: " + ver.raw
		}));
	} else {
		meta.version = ver.version;
	}

	// 4. Check core engine vs marker mismatch
	if (core.configured_engine != "" && core.marker != "" &&
		((core.configured_engine == "tachyon-core" && core.marker != "tachyon-core") ||
		 (core.configured_engine == "sing-box" && core.marker == "tachyon-core"))) {
		push(issues, lib.make_issue({
			id: "core_engine_mismatch",
			code: "CORE_ENGINE_MISMATCH",
			category: "core",
			title: "Несоответствие выбранного ядра и маркера установки",
			description: "В конфигурации RouteX выбрано ядро '" + core.configured_engine + "', но маркер состояния указывает на '" + core.marker + "'.",
			severity: "warning",
			cause: "Смена ядра не была завершена корректно или конфигурация была перенесена с другого устройства.",
			proposed_fix: "Синхронизировать маркер варианта ядра и перезагрузить конфигурацию RouteX.",
			safety_level: 2,
			fix_action: "core_sync_marker",
			fix_params: { expected_core: core.configured_engine },
			details: "UCI core_engine: " + core.configured_engine + "\nMarker file: " + core.marker
		}));
	}

	// 4.5 Check xhttp transport compatibility with currently installed core
	let xhttp = count_xhttp_usage();
	meta.xhttp_nodes = xhttp.count;
	meta.supports_xhttp = core_supports_xhttp(core, meta.version);
	if (xhttp.count > 0 && !meta.supports_xhttp) {
		push(issues, lib.make_issue({
			id: "core_xhttp_unsupported",
			code: "CORE_XHTTP_UNSUPPORTED",
			category: "core",
			title: "Текущее ядро (" + core.name + ") не поддерживает транспорт xhttp",
			description: "В подписках/конфигурации найдено " + xhttp.count + " узлов с транспортом xhttp, но установленное стандартное ядро sing-box их не поддерживает и отфильтровывает при запуске.",
			severity: "critical",
			cause: "Для работы узлов с транспортом xhttp требуется Tachyon Core или sing-box-extended.",
			proposed_fix: "Установить Tachyon Core или sing-box-extended штатным механизмом RouteX (требуется подтверждение и выбор ядра).",
			safety_level: 3,
			fix_action: "core_install_variant",
			fix_params: {
				default_variant: "tachyon_core",
				choices: [
					{ id: "tachyon_core", label: "Tachyon Core (поддерживает xhttp, рекомендуется)" },
					{ id: "extended", label: "sing-box-extended (поддерживает xhttp)" }
				]
			},
			confirm_summary: "Выберите ядро с поддержкой xhttp для установки через штатный установщик RouteX (текущее ядро sing-box будет заменено, после чего RouteX перезапустится):",
			details: "Active core: " + core.name + " (" + (meta.version || "unknown") + ")\nVariant marker: " + (core.marker || "stable") + "\nxhttp sources:\n" + join("\n", xhttp.sources)
		}));
	}

	// 5. Check running process and hung/zombie state
	let pids = find_core_pids(core.name);
	meta.pids = pids;
	let alive_pids = [];
	let hung_pids = [];
	for (let pid in pids) {
		let st = process_state(pid);
		if (st == "Z" || st == "T")
			push(hung_pids, pid + "(" + st + ")");
		else if (st != "")
			push(alive_pids, pid);
	}
	meta.running = length(alive_pids) > 0;

	if (length(hung_pids) > 0 && length(alive_pids) == 0) {
		push(issues, lib.make_issue({
			id: "core_process_hung",
			code: "CORE_PROCESS_HUNG",
			category: "core",
			title: "Процесс ядра завис или находится в состоянии зомби",
			description: "Обнаружен зависший процесс ядра " + core.name + ": " + join(", ", hung_pids) + ".",
			severity: "critical",
			cause: "Процесс ядра перестал отвечать или остановился некорректно.",
			proposed_fix: "Выполнить контролируемый перезапуск ядра штатным механизмом RouteX.",
			safety_level: 1,
			fix_action: "core_restart",
			fix_params: { core_name: core.name },
			details: "Hung PIDs: " + join(", ", hung_pids)
		}));
	} else if (!meta.running) {
		let recent_err = recent_core_startup_errors(core.name);
		push(issues, lib.make_issue({
			id: "core_not_running",
			code: "CORE_NOT_RUNNING",
			category: "core",
			title: "Ядро RouteX остановлено",
			description: "Процесс активного ядра (" + core.name + ") в данный момент не запущен.",
			severity: "critical",
			cause: recent_err != "" ? "Ядро завершилось с ошибкой при запуске или было остановлено вручную." : "Сервис ядра не был запущен или был остановлен.",
			proposed_fix: "Запустить ядро штатным механизмом RouteX и проверить его работу.",
			safety_level: 1,
			fix_action: "core_start",
			fix_params: { core_name: core.name },
			details: "Core binary: " + core.path + "\nVersion: " + (meta.version || "unknown") + (recent_err != "" ? ("\nRecent errors:\n" + recent_err) : "\nNo recent startup errors found in logread.")
		}));
	} else {
		// 6. Process is running — check control & TPROXY ports
		let ports_snap = listening_ports_snapshot();
		let clash_port = lib.constants.SB_CLASH_API_CONTROLLER_PORT || "9090";
		let tproxy_port = lib.constants.SB_TPROXY_INBOUND_PORT || "1602";

		// Check if Clash API is configured in config.json
		let cfg = lib.read_json_file(core.config_path);
		let clash_configured = type(cfg) == "object" && type(cfg.experimental) == "object" &&
			type(cfg.experimental.clash_api) == "object" &&
			lib.as_string(cfg.experimental.clash_api.external_controller) != "";

		if (clash_configured) {
			let ec = lib.as_string(cfg.experimental.clash_api.external_controller);
			let colon = rindex(ec, ":");
			if (colon >= 0)
				clash_port = substr(ec, colon + 1);
			meta.control_port_open = port_is_listening(ports_snap, clash_port);
			if (!meta.control_port_open && mode == "full") {
				push(issues, lib.make_issue({
					id: "core_control_port_closed",
					code: "CORE_CONTROL_PORT_CLOSED",
					category: "core",
					title: "Управляющий порт ядра недоступен",
					description: "Процесс " + core.name + " запущен (PID " + join(",", alive_pids) + "), но порт Clash API :" + clash_port + " не прослушивается.",
					severity: "warning",
					cause: "Ядро зависло на инициализации, порт занят другим сервисом или Clash API не смог открыться.",
					proposed_fix: "Выполнить контролируемый перезапуск ядра.",
					safety_level: 1,
					fix_action: "core_restart",
					fix_params: { core_name: core.name },
					details: "Expected Clash API port: " + clash_port + "\nPIDs: " + join(", ", alive_pids)
				}));
			}
		}

		// Check TPROXY port if tproxy inbound exists in config
		let has_tproxy = false;
		if (type(cfg) == "object" && type(cfg.inbounds) == "array") {
			for (let inb in cfg.inbounds) {
				if (type(inb) == "object" && inb.type == "tproxy") {
					has_tproxy = true;
					if (inb.listen_port)
						tproxy_port = lib.as_string(inb.listen_port);
				}
			}
		}
		if (has_tproxy) {
			meta.tproxy_port_open = port_is_listening(ports_snap, tproxy_port);
			if (!meta.tproxy_port_open) {
				push(issues, lib.make_issue({
					id: "core_tproxy_port_closed",
					code: "CORE_TPROXY_PORT_CLOSED",
					category: "core",
					title: "Порт TPROXY ядра не прослушивается",
					description: "Ядро " + core.name + " запущено, но порт прозрачного прокси TPROXY (:" + tproxy_port + ") не открыт.",
					severity: "error",
					cause: "Ошибка биндинга сокета TPROXY или незавершённая инициализация ядра.",
					proposed_fix: "Перезапустить ядро и повторно проверить открытые порты.",
					safety_level: 1,
					fix_action: "core_restart",
					fix_params: { core_name: core.name },
					details: "Expected TPROXY port: " + tproxy_port + "\nPIDs: " + join(", ", alive_pids)
				}));
			}
		}
	}

	let status = "ok";
	for (let iss in issues) {
		if (iss.severity == "critical" || iss.severity == "error")
			status = "error";
		else if (status == "ok" && iss.severity == "warning")
			status = "warning";
	}

	return { category: "core", status, meta, issues };
}

return { run_check, find_core_pids, detect_core_version };
