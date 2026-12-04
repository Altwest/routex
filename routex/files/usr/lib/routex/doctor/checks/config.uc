#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");
let backup_mgr = require("doctor.backup.manager");

// Check whether raw JSON text can be unambiguously repaired (UTF-8 BOM or trailing commas)
function try_repair_json_format(raw) {
	if (type(raw) != "string" || raw == "")
		return null;
	let fixed = raw;
	let reasons = [];

	// Strip UTF-8 BOM
	if (length(fixed) >= 3 && ord(fixed, 0) == 239 && ord(fixed, 1) == 187 && ord(fixed, 2) == 191) {
		fixed = substr(fixed, 3);
		push(reasons, "удалён UTF-8 BOM");
	}

	// Remove trailing commas before } or ] (POSIX ERE safe)
	let no_trailing = replace(fixed, /,([ \t\r\n]*(\}|\]))/g, "$1");
	if (no_trailing != fixed) {
		fixed = no_trailing;
		push(reasons, "удалены лишние висячие запятые");
	}

	if (length(reasons) == 0)
		return null;

	try {
		let parsed = json(fixed);
		if (type(parsed) == "object")
			return { fixed, parsed, reasons };
	} catch (e) {
	}
	return null;
}

function run_check(mode) {
	let issues = [];
	let core = lib.detect_active_core();
	let config_path = core.config_path;
	let meta = {
		uci_config_path: lib.CONFIG_FILE,
		uci_valid: true,
		core_config_path: config_path,
		core_config_exists: false,
		core_config_valid_json: false,
		core_check_passed: false
	};

	// 1. Check /etc/config/routex existence & readability
	if (!lib.file_exists(lib.CONFIG_FILE)) {
		let has_backup = backup_mgr.find_latest_backup_for_file(lib.CONFIG_FILE) != null;
		push(issues, lib.make_issue({
			id: "config_uci_missing",
			code: "CONFIG_UCI_MISSING",
			category: "config",
			title: "Отсутствует файл конфигурации RouteX",
			description: "Основной UCI-файл конфигурации " + lib.CONFIG_FILE + " не найден.",
			severity: "critical",
			cause: "Файл был случайно удалён или повреждён.",
			proposed_fix: has_backup
				? "Восстановить " + lib.CONFIG_FILE + " из последней резервной копии Doctor."
				: "Восстановите конфигурацию из раздела «История конфигураций» или переустановите пакет routex.",
			safety_level: has_backup ? 2 : 4,
			fix_action: has_backup ? "config_restore_backup" : "",
			fix_params: has_backup ? { path: lib.CONFIG_FILE } : {},
			details: "Missing file: " + lib.CONFIG_FILE
		}));
		meta.uci_valid = false;
	} else {
		// Validate UCI syntax via uci export
		let uci_res = lib.run_args([ "uci", "-q", "show", lib.CONFIG_NAME ], 5);
		if (uci_res.status != 0) {
			meta.uci_valid = false;
			push(issues, lib.make_issue({
				id: "config_uci_syntax_error",
				code: "CONFIG_UCI_SYNTAX_ERROR",
				category: "config",
				title: "Синтаксическая ошибка в UCI-конфигурации RouteX",
				description: "UCI не может прочитать файл " + lib.CONFIG_FILE + ".",
				severity: "critical",
				cause: "Незакрытые кавычки или повреждённая структура в файле /etc/config/routex.",
				proposed_fix: "Восстановите рабочую версию из резервной копии или исправьте файл вручную.",
				safety_level: backup_mgr.find_latest_backup_for_file(lib.CONFIG_FILE) != null ? 2 : 4,
				fix_action: backup_mgr.find_latest_backup_for_file(lib.CONFIG_FILE) != null ? "config_restore_backup" : "",
				fix_params: { path: lib.CONFIG_FILE },
				details: lib.redact_secrets(uci_res.output)
			}));
		}
	}

	// 2. Check core JSON config existence
	if (!lib.file_exists(config_path)) {
		let has_backup = backup_mgr.find_latest_backup_for_file(config_path) != null;
		push(issues, lib.make_issue({
			id: "config_core_missing",
			code: "CONFIG_CORE_MISSING",
			category: "config",
			title: "Отсутствует конфигурационный файл ядра",
			description: "Файл конфигурации ядра " + config_path + " не найден.",
			severity: "critical",
			cause: "Конфигурация ядра ещё не была сгенерирована или была удалена.",
			proposed_fix: has_backup
				? "Восстановить " + config_path + " из резервной копии или пересоздать через RouteX."
				: "Пересоздать конфигурацию ядра штатным механизмом RouteX (reload).",
			safety_level: 2,
			fix_action: has_backup ? "config_restore_backup" : "config_regenerate",
			fix_params: { path: config_path },
			details: "Expected core config: " + config_path + "\nBackup available: " + (has_backup ? "yes" : "no")
		}));
		return { category: "config", status: "error", meta, issues };
	}

	meta.core_config_exists = true;

	// 3. Check readability
	if (!lib.file_readable(config_path)) {
		push(issues, lib.make_issue({
			id: "config_core_unreadable",
			code: "CONFIG_CORE_UNREADABLE",
			category: "config",
			title: "Конфигурационный файл ядра недоступен для чтения",
			description: "Нет прав на чтение файла " + config_path + ".",
			severity: "critical",
			cause: "Неверные права доступа к файлу конфигурации.",
			proposed_fix: "Восстановить права чтения (chmod 0644 " + config_path + ").",
			safety_level: 2,
			fix_action: "config_fix_permissions",
			fix_params: { path: config_path },
			details: "Path: " + config_path
		}));
		return { category: "config", status: "error", meta, issues };
	}

	// 4. Parse JSON (also detect strict-JSON formatting defects like BOM / trailing commas that json-c tolerates but sing-box rejects)
	let raw = fs.readfile(config_path);
	let repair_check = try_repair_json_format(raw);
	if (repair_check != null) {
		push(issues, lib.make_issue({
			id: "config_json_format_error",
			code: "CONFIG_JSON_FORMAT_ERROR",
			category: "config",
			title: "Ошибка форматирования JSON в конфигурации ядра",
			description: "Файл " + config_path + " содержит исправимую ошибку форматирования (" + join(", ", repair_check.reasons) + ").",
			severity: "error",
			cause: "Лишняя запятая или метка UTF-8 BOM, препятствующие разбору JSON ядром.",
			proposed_fix: "Создать резервную копию, автоматически исправить форматирование JSON без изменения параметров и проверить конфигурацию ядром.",
			safety_level: 2,
			fix_action: "config_fix_json_format",
			fix_params: { path: config_path },
			details: "Detected repair: " + join(", ", repair_check.reasons)
		}));
		return { category: "config", status: "error", meta, issues };
	}

	let parsed = null;
	let parse_err = "";
	try {
		parsed = json(raw);
	} catch (e) {
		parse_err = lib.as_string(e);
	}

	if (type(parsed) != "object") {
		let has_backup = backup_mgr.find_latest_backup_for_file(config_path) != null;
		push(issues, lib.make_issue({
			id: "config_json_invalid",
			code: "CONFIG_JSON_INVALID",
			category: "config",
			title: "Синтаксическая ошибка JSON в конфигурации ядра",
			description: "Файл " + config_path + " не является корректным JSON-объектом.",
			severity: "critical",
			cause: "Повреждённый файл конфигурации или ошибка при ручном редактировании.",
			proposed_fix: has_backup
				? "Восстановить предыдущую рабочую копию " + config_path + " из резервной копии."
				: "Пересоздать конфигурацию ядра из настроек UCI RouteX (с предварительным бекапом).",
			safety_level: 2,
			fix_action: has_backup ? "config_restore_backup" : "config_regenerate",
			fix_params: { path: config_path },
			details: "Parse error: " + parse_err
		}));
		return { category: "config", status: "error", meta, issues };
	}

	meta.core_config_valid_json = true;

	// 5. Required top-level sections
	let missing_sections = [];
	if (type(parsed.inbounds) != "array" || length(parsed.inbounds) == 0)
		push(missing_sections, "inbounds");
	if (type(parsed.outbounds) != "array" || length(parsed.outbounds) == 0)
		push(missing_sections, "outbounds");
	if (type(parsed.route) != "object")
		push(missing_sections, "route");

	if (length(missing_sections) > 0) {
		push(issues, lib.make_issue({
			id: "config_missing_required_sections",
			code: "CONFIG_MISSING_REQUIRED_SECTIONS",
			category: "config",
			title: "Отсутствуют обязательные разделы конфигурации",
			description: "В " + config_path + " отсутствуют или пусты обязательные разделы: " + join(", ", missing_sections) + ".",
			severity: "error",
			cause: "Неполная генерация конфигурации или ручное удаление обязательных секций.",
			proposed_fix: "Пересоздать конфигурацию ядра из актуальных настроек RouteX (с резервной копией).",
			safety_level: 2,
			fix_action: "config_regenerate",
			fix_params: { path: config_path },
			details: "Missing sections: " + join(", ", missing_sections)
		}));
	}

	// 6. Check duplicate listen ports and inbound/outbound validity
	let seen_ports = {};
	let dup_ports = [];
	let invalid_inbounds = [];
	if (type(parsed.inbounds) == "array") {
		for (let i = 0; i < length(parsed.inbounds); i++) {
			let inb = parsed.inbounds[i];
			if (type(inb) != "object" || lib.as_string(inb.type) == "") {
				push(invalid_inbounds, "inbound[" + i + "]");
				continue;
			}
			if (inb.listen_port != null) {
				let key = lib.as_string(inb.listen || "0.0.0.0") + ":" + lib.as_string(inb.listen_port);
				if (seen_ports[key])
					push(dup_ports, key + " (" + seen_ports[key] + " & " + (inb.tag || inb.type) + ")");
				else
					seen_ports[key] = lib.as_string(inb.tag || inb.type);
			}
		}
	}
	if (length(dup_ports) > 0) {
		push(issues, lib.make_issue({
			id: "config_duplicate_ports",
			code: "CONFIG_DUPLICATE_PORTS",
			category: "config",
			title: "Обнаружены конфликтующие порты inbound",
			description: "Несколько входящих подключений используют одинаковый адрес и порт: " + join("; ", dup_ports) + ".",
			severity: "error",
			cause: "Две секции или серверные inbound настроены на один порт.",
			proposed_fix: "Измените конфликтующий порт в настройках серверов RouteX и примените конфигурацию.",
			safety_level: 4,
			details: "Duplicate ports:\n" + join("\n", dup_ports)
		}));
	}

	let seen_outbounds = {};
	let dup_outbounds = [];
	if (type(parsed.outbounds) == "array") {
		for (let out in parsed.outbounds) {
			if (type(out) != "object")
				continue;
			let tag = lib.as_string(out.tag);
			if (tag != "") {
				if (seen_outbounds[tag])
					push(dup_outbounds, tag);
				else
					seen_outbounds[tag] = true;
			}
		}
	}
	if (length(dup_outbounds) > 0) {
		push(issues, lib.make_issue({
			id: "config_duplicate_outbounds",
			code: "CONFIG_DUPLICATE_OUTBOUNDS",
			category: "config",
			title: "Обнаружены дублирующиеся теги outbound",
			description: "Повторяющиеся теги исходящих подключений: " + join(", ", dup_outbounds) + ".",
			severity: "error",
			cause: "Конфликт имён серверов или секций при генерации конфигурации.",
			proposed_fix: "Пересоздать конфигурацию RouteX или переименовать конфликтующие серверы.",
			safety_level: 2,
			fix_action: "config_regenerate",
			fix_params: { path: config_path },
			details: "Duplicate outbound tags: " + join(", ", dup_outbounds)
		}));
	}

	// 7. Check external file references (local rule_sets, TLS certs/keys)
	let missing_refs = [];
	if (type(parsed.route) == "object" && type(parsed.route.rule_set) == "array") {
		for (let rs in parsed.route.rule_set) {
			if (type(rs) == "object" && rs.type == "local" && lib.as_string(rs.path) != "") {
				if (!lib.file_exists(rs.path))
					push(missing_refs, "rule_set(" + (rs.tag || "local") + "): " + rs.path);
			}
		}
	}
	if (type(parsed.inbounds) == "array") {
		for (let inb in parsed.inbounds) {
			if (type(inb) == "object" && type(inb.tls) == "object") {
				if (lib.as_string(inb.tls.certificate_path) != "" && !lib.file_exists(inb.tls.certificate_path))
					push(missing_refs, "tls.certificate_path: " + inb.tls.certificate_path);
				if (lib.as_string(inb.tls.key_path) != "" && !lib.file_exists(inb.tls.key_path))
					push(missing_refs, "tls.key_path: " + inb.tls.key_path);
			}
		}
	}
	if (length(missing_refs) > 0) {
		push(issues, lib.make_issue({
			id: "config_missing_external_files",
			code: "CONFIG_MISSING_EXTERNAL_FILES",
			category: "config",
			title: "Отсутствуют внешние файлы, указанные в конфигурации",
			description: "Конфигурация ссылается на отсутствующие файлы: " + join(", ", missing_refs) + ".",
			severity: "error",
			cause: "Локальные rule-set или сертификаты были удалены или очищены после перезагрузки (/tmp).",
			proposed_fix: "Обновить списки/перезагрузить RouteX или восстановить отсутствующие файлы.",
			safety_level: 2,
			fix_action: "config_regenerate",
			fix_params: { path: config_path },
			details: "Missing references:\n" + join("\n", missing_refs)
		}));
	}

	// 8. Run built-in core validator (<core> check -c <config_path>)
	if (core.installed && core.executable) {
		let chk = lib.run_args([ core.path, "check", "-c", config_path ], 10);
		if (chk.status == 0) {
			meta.core_check_passed = true;
		} else {
			meta.core_check_passed = false;
			let err_out = lib.redact_secrets(lib.trim_str(chk.output));
			push(issues, lib.make_issue({
				id: "config_core_check_failed",
				code: "CONFIG_CORE_CHECK_FAILED",
				category: "config",
				title: "Конфигурация не прошла проверку ядра (" + core.name + " check)",
				description: "Встроенная проверка " + core.name + " обнаружила ошибку в файле " + config_path + ".",
				severity: "critical",
				cause: "Несовместимые параметры ядра, ошибка схемы конфигурации или неподдерживаемая опция для текущей версии " + core.name + ".",
				proposed_fix: "Пересоздать конфигурацию штатным механизмом RouteX (с резервной копией) или проверить детали ошибки.",
				safety_level: 2,
				fix_action: "config_regenerate",
				fix_params: { path: config_path },
				details: "Command: " + core.path + " check -c " + config_path + "\nExit code: " + chk.status + "\nOutput:\n" + err_out
			}));
		}
	}

	let status = "ok";
	for (let iss in issues) {
		if (iss.severity == "critical" || iss.severity == "error")
			status = "error";
		else if (status == "ok" && iss.severity == "warning")
			status = "warning";
	}

	return { category: "config", status, meta, issues };
}

return { run_check, try_repair_json_format };
