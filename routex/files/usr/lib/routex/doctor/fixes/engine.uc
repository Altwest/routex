#!/usr/bin/env ucode

let fs = require("fs");
let uci_core = require("core.uci");
let lib = require("doctor.lib.common");
let backup_mgr = require("doctor.backup.manager");
let check_core = require("doctor.checks.core");
let check_config = require("doctor.checks.config");
let check_dns = require("doctor.checks.dns");
let check_fw = require("doctor.checks.firewall");
let check_net = require("doctor.checks.network");
let check_deps = require("doctor.checks.dependencies");
let check_res = require("doctor.checks.resources");

function recheck_category(category, issue_code) {
	let res = null;
	if (category == "core") res = check_core.run_check("quick");
	else if (category == "config") res = check_config.run_check("quick");
	else if (category == "dns") res = check_dns.run_check("quick");
	else if (category == "firewall") res = check_fw.run_check("quick");
	else if (category == "network") res = check_net.run_check("quick");
	else if (category == "dependencies") res = check_deps.run_check("quick");
	else if (category == "resources") res = check_res.run_check("quick");

	if (!res)
		return { resolved: false, still_present: true, remaining_issues: [] };

	let still_present = false;
	for (let iss in res.issues) {
		if (iss.code == issue_code) {
			still_present = true;
			break;
		}
	}
	return {
		resolved: !still_present,
		still_present,
		category_status: res.status,
		remaining_count: length(res.issues),
		meta: res.meta
	};
}

// Individual fix handlers — each returns { attempted, ok, message, modified_files, backup_id, rolled_back }

function fix_core_start(issue) {
	let core = lib.detect_active_core();
	if (!core.installed || !core.executable)
		return { attempted: false, ok: false, message: "Бинарный файл ядра недоступен.", modified_files: [] };

	// Verify config before starting
	if (!lib.file_readable(core.config_path))
		return { attempted: false, ok: false, message: "Конфигурационный файл ядра недоступен для чтения.", modified_files: [] };

	let chk = lib.run_args([ core.path, "check", "-c", core.config_path ], 8);
	if (chk.status != 0)
		return { attempted: false, ok: false, message: "Конфигурация ядра не прошла проверку: " + lib.redact_secrets(lib.trim_str(chk.output)), modified_files: [] };

	let res;
	if (lib.file_executable("/etc/init.d/sing-box")) {
		res = lib.run_args([ "/etc/init.d/sing-box", "start" ], 15);
		system("sleep 2");
		// If sing-box.main.enabled=0, init.d/sing-box exits 0 without starting the process; fall back to routex start
		if (length(check_core.find_core_pids(core.name)) == 0 && lib.file_executable("/etc/init.d/routex")) {
			res = lib.run_args([ "/etc/init.d/routex", "start" ], 45);
			system("sleep 2");
		}
	} else if (lib.file_executable("/etc/init.d/routex")) {
		res = lib.run_args([ "/etc/init.d/routex", "start" ], 45);
		system("sleep 2");
	} else {
		return { attempted: false, ok: false, message: "Штатный init-скрипт запуска ядра не найден.", modified_files: [] };
	}

	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? "Команда запуска ядра выполнена." : ("Ошибка запуска ядра: " + lib.trim_str(res.output)),
		modified_files: []
	};
}

function fix_core_restart(issue) {
	let core = lib.detect_active_core();
	if (!core.installed || !core.executable)
		return { attempted: false, ok: false, message: "Бинарный файл ядра недоступен.", modified_files: [] };

	let res;
	if (lib.file_executable("/etc/init.d/sing-box"))
		res = lib.run_args([ "/etc/init.d/sing-box", "restart" ], 18);
	else if (lib.file_executable("/etc/init.d/routex"))
		res = lib.run_args([ "/etc/init.d/routex", "restart" ], 25);
	else
		return { attempted: false, ok: false, message: "Штатный init-скрипт перезапуска не найден.", modified_files: [] };

	system("sleep 2");
	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? "Выполнен контролируемый перезапуск ядра." : ("Ошибка перезапуска: " + lib.trim_str(res.output)),
		modified_files: []
	};
}

function fix_core_permissions(issue) {
	let path = lib.as_string(issue.fix_params.path);
	if (path == "" || !lib.file_exists(path))
		return { attempted: false, ok: false, message: "Файл ядра не найден.", modified_files: [] };
	let res = lib.run_args([ "chmod", "0755", path ], 5);
	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? ("Восстановлены права исполнения для " + path) : ("Ошибка chmod: " + lib.trim_str(res.output)),
		modified_files: [ path ]
	};
}

function fix_core_sync_marker(issue) {
	let expected = lib.as_string(issue.fix_params.expected_core);
	if (expected != "sing-box" && expected != "tachyon-core")
		return { attempted: false, ok: false, message: "Некорректный тип ядра.", modified_files: [] };

	let bak = backup_mgr.create_backup([ lib.SB_VARIANT_STATE_FILE ], "core_sync_marker");
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать резервную копию (" + bak.error + "). Изменения отменены.", modified_files: [] };

	let marker_val = expected == "tachyon-core" ? "tachyon-core\n" : "stable\n";
	if (!lib.ensure_dir("/etc/routex", 493) || fs.writefile(lib.SB_VARIANT_STATE_FILE, marker_val) == null) {
		backup_mgr.rollback_backup(bak.id);
		return { attempted: true, ok: false, message: "Ошибка записи маркера ядра; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
	}

	return {
		attempted: true,
		ok: true,
		message: "Маркер варианта ядра синхронизирован (" + expected + ").",
		modified_files: [ lib.SB_VARIANT_STATE_FILE ],
		backup_id: bak.id
	};
}

function fix_core_switch_engine(issue) {
	let target = lib.as_string(issue.fix_params.target_engine);
	if (target != "sing-box" && target != "tachyon-core")
		return { attempted: false, ok: false, message: "Некорректное целевое ядро.", modified_files: [] };

	let bak = backup_mgr.create_backup([ lib.CONFIG_FILE, lib.SB_VARIANT_STATE_FILE ], "core_switch_engine");
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать резервную копию (" + bak.error + ").", modified_files: [] };

	if (!uci_core.set(lib.CONFIG_NAME + ".settings.core_engine", target) || !uci_core.commit(lib.CONFIG_NAME)) {
		backup_mgr.rollback_backup(bak.id);
		return { attempted: true, ok: false, message: "Ошибка обновления UCI; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
	}

	if (lib.file_executable("/etc/init.d/routex"))
		lib.run_args([ "/etc/init.d/routex", "restart" ], 25);

	return {
		attempted: true,
		ok: true,
		message: "Активное ядро переключено на " + target + ".",
		modified_files: [ lib.CONFIG_FILE ],
		backup_id: bak.id
	};
}

function fix_core_install_variant(issue, chosen_variant) {
	let variant = lib.as_string(chosen_variant || issue.fix_params.default_variant || "tachyon_core");
	let comp_action = "";
	let engine_name = "";
	let label = "";

	if (variant == "tachyon_core") {
		comp_action = "install_tachyon_core";
		engine_name = "tachyon-core";
		label = "Tachyon Core";
	} else if (variant == "extended" || variant == "sing_box_extended") {
		comp_action = "install_extended";
		engine_name = "sing-box";
		label = "sing-box-extended";
	} else {
		return { attempted: false, ok: false, message: "Неизвестный вариант ядра: " + variant, modified_files: [] };
	}

	let bak = backup_mgr.create_backup([ lib.CONFIG_FILE, lib.SB_VARIANT_STATE_FILE ], "core_install_" + variant);
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать резервную копию (" + bak.error + "). Установка отменена.", modified_files: [] };

	// Use RouteX's own component_action installer (timeout 60s)
	let res = lib.run_args([ "/usr/bin/routex", "component_action", "sing_box", comp_action ], 60);
	let parsed = null;
	try { parsed = json(lib.trim_str(res.output)); } catch (e) {}
	let install_ok = (res.status == 0) && (type(parsed) != "object" || parsed.success !== false);

	if (!install_ok) {
		let err_msg = (type(parsed) == "object" && parsed.message) ? lib.as_string(parsed.message) : lib.trim_str(res.output);
		return {
			attempted: true,
			ok: false,
			message: "Не удалось установить " + label + ": " + lib.redact_secrets(err_msg),
			modified_files: [],
			backup_id: bak.id
		};
	}

	uci_core.set(lib.CONFIG_NAME + ".settings.core_engine", engine_name);
	uci_core.commit(lib.CONFIG_NAME);

	if (lib.file_executable("/etc/init.d/routex"))
		lib.run_args([ "/etc/init.d/routex", "restart" ], 30);

	return {
		attempted: true,
		ok: true,
		message: "Ядро " + label + " установлено и активировано. RouteX перезапущен.",
		modified_files: [ lib.CONFIG_FILE, lib.SB_VARIANT_STATE_FILE ],
		backup_id: bak.id
	};
}

function fix_config_permissions(issue) {
	let path = lib.as_string(issue.fix_params.path);
	if (path == "" || !lib.file_exists(path))
		return { attempted: false, ok: false, message: "Файл конфигурации не найден.", modified_files: [] };
	let res = lib.run_args([ "chmod", "0644", path ], 5);
	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? ("Права чтения восстановлены для " + path) : "Не удалось изменить права файла.",
		modified_files: [ path ]
	};
}

function fix_config_json_format(issue) {
	let path = lib.as_string(issue.fix_params.path);
	let raw = fs.readfile(path);
	let repair = check_config.try_repair_json_format(raw);
	if (!repair)
		return { attempted: false, ok: false, message: "Автоматическое исправление форматирования невозможно.", modified_files: [] };

	let bak = backup_mgr.create_backup([ path ], "config_fix_json_format");
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать резервную копию (" + bak.error + "). Изменения отменены.", modified_files: [] };

	let tmp = path + ".doctor-check.tmp";
	if (fs.writefile(tmp, repair.fixed) == null) {
		return { attempted: true, ok: false, message: "Ошибка записи временного файла конфигурации.", modified_files: [], backup_id: bak.id };
	}

	// Validate repaired config with active core before applying!
	let core = lib.detect_active_core();
	if (core.installed && core.executable) {
		let chk = lib.run_args([ core.path, "check", "-c", tmp ], 10);
		if (chk.status != 0) {
			fs.unlink(tmp);
			return {
				attempted: true,
				ok: false,
				message: "Исправленный JSON не прошёл проверку " + core.name + " check; оригинал сохранён без изменений.",
				modified_files: [],
				backup_id: bak.id
			};
		}
	}

	if (!fs.rename(tmp, path)) {
		fs.unlink(tmp);
		backup_mgr.rollback_backup(bak.id);
		return { attempted: true, ok: false, message: "Не удалось применить исправленный файл; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
	}

	return {
		attempted: true,
		ok: true,
		message: "Форматирование JSON исправлено (" + join(", ", repair.reasons) + ") и проверено ядром.",
		modified_files: [ path ],
		backup_id: bak.id
	};
}

function fix_config_restore_backup(issue) {
	let path = lib.as_string(issue.fix_params.path);
	let found = backup_mgr.find_latest_backup_for_file(path);
	if (!found)
		return { attempted: false, ok: false, message: "Резервная копия для " + path + " не найдена.", modified_files: [] };

	let bak = backup_mgr.create_backup([ path ], "pre_restore_" + path);
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать страховочную резервную копию (" + bak.error + ").", modified_files: [] };

	let content = fs.readfile(found.payload_path);
	if (content == null)
		return { attempted: true, ok: false, message: "Не удалось прочитать файл резервной копии.", modified_files: [], backup_id: bak.id };

	let tmp = path + ".doctor-restore.tmp";
	if (fs.writefile(tmp, content) == null || !fs.rename(tmp, path)) {
		fs.unlink(tmp);
		backup_mgr.rollback_backup(bak.id);
		return { attempted: true, ok: false, message: "Ошибка восстановления файла; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
	}

	return {
		attempted: true,
		ok: true,
		message: "Файл " + path + " восстановлен из резервной копии " + found.backup_id + ".",
		modified_files: [ path ],
		backup_id: bak.id
	};
}

function fix_config_regenerate(issue) {
	let core = lib.detect_active_core();
	let path = lib.as_string(issue.fix_params.path || core.config_path);

	let bak = backup_mgr.create_backup([ path, lib.CONFIG_FILE ], "config_regenerate");
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать резервную копию (" + bak.error + "). Изменения отменены.", modified_files: [] };

	// Use RouteX's own singbox/runtime.uc or reload mechanism
	let res = lib.run_args([ "ucode", "-L", lib.LIB_DIR, lib.LIB_DIR + "/singbox/runtime.uc", "generate-config" ], 20);
	if (res.status != 0 && lib.file_executable("/etc/init.d/routex")) {
		res = lib.run_args([ "/etc/init.d/routex", "reload" ], 25);
	}

	// Verify resulting config
	if (!lib.file_readable(path)) {
		backup_mgr.rollback_backup(bak.id);
		return { attempted: true, ok: false, message: "Не удалось сгенерировать конфигурацию; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
	}

	if (core.installed && core.executable) {
		let chk = lib.run_args([ core.path, "check", "-c", path ], 10);
		if (chk.status != 0) {
			backup_mgr.rollback_backup(bak.id);
			return { attempted: true, ok: false, message: "Новая конфигурация не прошла проверку ядра; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
		}
	}

	return {
		attempted: true,
		ok: true,
		message: "Конфигурация ядра успешно пересоздана и проверена.",
		modified_files: [ path ],
		backup_id: bak.id
	};
}

function fix_dns_restart_dnsmasq(issue) {
	if (!lib.file_executable("/etc/init.d/dnsmasq"))
		return { attempted: false, ok: false, message: "Скрипт /etc/init.d/dnsmasq не найден.", modified_files: [] };

	let res = lib.run_args([ "/etc/init.d/dnsmasq", "restart" ], 12);
	system("sleep 1");
	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? "Локальный DNS-сервис dnsmasq перезапущен." : ("Ошибка перезапуска dnsmasq: " + lib.trim_str(res.output)),
		modified_files: []
	};
}

function fix_dns_reapply_routex(issue) {
	let bak = backup_mgr.create_backup([ "/etc/config/dhcp" ], "dns_reapply_routex");
	if (!bak.success)
		return { attempted: false, ok: false, message: "Не удалось создать резервную копию /etc/config/dhcp (" + bak.error + ").", modified_files: [] };

	let res = lib.run_args([ "ucode", "-L", lib.LIB_DIR, lib.LIB_DIR + "/dns/apply.uc", "configure" ], 15);
	if (res.status != 0) {
		backup_mgr.rollback_backup(bak.id);
		return { attempted: true, ok: false, message: "Ошибка применения параметров DNS RouteX; выполнен откат /etc/config/dhcp.", modified_files: [], backup_id: bak.id, rolled_back: true };
	}

	system("sleep 1");
	return {
		attempted: true,
		ok: true,
		message: "Штатные параметры DNS RouteX повторно применены.",
		modified_files: [ "/etc/config/dhcp" ],
		backup_id: bak.id
	};
}

function fix_fw_reapply_routex(issue) {
	// Never flush system firewall! Only reapply RouteX's own nftables table via RouteX mechanisms.
	let res = lib.run_args([ "ucode", "-L", lib.LIB_DIR, lib.LIB_DIR + "/nft/apply.uc", "apply" ], 20);
	if (res.status != 0 && lib.file_executable("/etc/init.d/routex"))
		res = lib.run_args([ "/etc/init.d/routex", "reload" ], 25);

	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? "Штатные правила nftables RouteX повторно применены." : ("Ошибка применения правил Firewall: " + lib.trim_str(res.output)),
		modified_files: []
	};
}

function valid_rt_table_name(value) {
	return type(value) == "string" && match(value, /^[A-Za-z0-9_.-]{1,64}$/) != null;
}

function valid_fwmark_value(value) {
	return type(value) == "string" && match(value, /^(0x[0-9a-fA-F]{1,8}|[0-9]{1,10})(\/(0x[0-9a-fA-F]{1,8}|[0-9]{1,10}))?$/) != null;
}

function rule_table_present(rules_output, rt_table) {
	let needle = "lookup " + rt_table;
	for (let line in split(lib.as_string(rules_output), /\r?\n/)) {
		let pos = index(line, needle);
		if (pos < 0)
			continue;
		let after = substr(line, pos + length(needle), 1);
		if (after == "" || after == " " || after == "\t")
			return true;
	}
	return false;
}

function fix_net_reapply_routes(issue) {
	// Never modify LAN IP or WAN settings! Only restore RouteX's own rt_tables entry & service route.
	let rt_table = lib.trim_str(lib.constants.RT_TABLE_NAME || "routex");
	let fakeip_mark = lib.trim_str(lib.constants.NFT_FAKEIP_MARK || "0x04000000");
	if (!valid_rt_table_name(rt_table)) {
		return {
			attempted: false,
			ok: false,
			error: "invalid_rt_table",
			message: "Недопустимое имя таблицы маршрутизации RouteX.",
			modified_files: []
		};
	}
	if (!valid_fwmark_value(fakeip_mark)) {
		return {
			attempted: false,
			ok: false,
			error: "invalid_fakeip_mark",
			message: "Недопустимое значение fwmark RouteX.",
			modified_files: []
		};
	}

	let rt_file = getenv("ROUTEX_RT_TABLES") || "/etc/iproute2/rt_tables";
	let modified = [];
	let bak_id = "";

	let raw = fs.readfile(rt_file) || "";
	if (index(raw, rt_table) < 0) {
		let bak = backup_mgr.create_backup([ rt_file ], "net_reapply_routes");
		if (!bak.success)
			return { attempted: false, ok: false, message: "Не удалось создать резервную копию " + rt_file + " (" + bak.error + ").", modified_files: [] };
		bak_id = bak.id;
		let rt_dir = replace(rt_file, /\/[^\/]+$/, "");
		if (rt_dir != "" && rt_dir != rt_file)
			lib.ensure_dir(rt_dir, 493);
		let updated = raw + (length(raw) > 0 && substr(raw, length(raw) - 1) != "\n" ? "\n" : "") + "200 " + rt_table + "\n";
		let written = fs.writefile(rt_file, updated);
		if (written == null || written != length(updated)) {
			backup_mgr.rollback_backup(bak.id);
			return { attempted: true, ok: false, message: "Ошибка обновления " + rt_file + "; выполнен откат.", modified_files: [], backup_id: bak.id, rolled_back: true };
		}
		push(modified, rt_file);
	}

	let rules_res = lib.run_args([ "ip", "-4", "rule", "show" ], 5);
	if (rules_res.status != 0 || !rule_table_present(rules_res.output, rt_table))
		lib.run_args([ "ip", "-4", "rule", "add", "fwmark", fakeip_mark, "table", rt_table, "priority", "105" ], 5);
	let r_res = lib.run_args([ "ip", "-4", "route", "replace", "local", "0.0.0.0/0", "dev", "lo", "table", rt_table ], 5);

	return {
		attempted: true,
		ok: r_res.status == 0,
		message: r_res.status == 0 ? ("Служебные маршруты таблицы '" + rt_table + "' восстановлены.") : ("Ошибка добавления маршрута: " + lib.trim_str(r_res.output)),
		modified_files: modified,
		backup_id: bak_id
	};
}

function fix_deps_install_packages(issue) {
	let pkgs = type(issue.fix_params.packages) == "array" ? issue.fix_params.packages : [];
	if (length(pkgs) == 0)
		return { attempted: false, ok: false, message: "Список пакетов для установки пуст.", modified_files: [] };

	// Validate package names strictly
	let safe_pkgs = [];
	for (let p in pkgs) {
		p = lib.as_string(p);
		if (match(p, /^[a-z0-9][a-z0-9._+-]*$/))
			push(safe_pkgs, p);
	}
	if (length(safe_pkgs) == 0)
		return { attempted: false, ok: false, message: "Некорректные имена пакетов.", modified_files: [] };

	let pkg_mgr = check_deps.detect_pkg_manager();
	let res;
	if (pkg_mgr == "apk") {
		let args = [ "apk", "add" ];
		for (let p in safe_pkgs) push(args, p);
		res = lib.run_args(args, 55);
	} else if (pkg_mgr == "opkg") {
		lib.run_args([ "opkg", "update" ], 30);
		let args = [ "opkg", "install" ];
		for (let p in safe_pkgs) push(args, p);
		res = lib.run_args(args, 55);
	} else {
		return { attempted: false, ok: false, message: "Менеджер пакетов (apk/opkg) не найден.", modified_files: [] };
	}

	return {
		attempted: true,
		ok: res.status == 0,
		message: res.status == 0 ? ("Пакеты установлены: " + join(", ", safe_pkgs)) : ("Ошибка установки пакетов: " + lib.trim_str(res.output)),
		modified_files: []
	};
}

function fix_res_cleanup_temp(issue) {
	// Only clean RouteX temp files and old backups; NEVER delete user configs!
	let patterns = [
		"/tmp/sing-box/*.tmp",
		"/tmp/sing-box/*.log",
		"/var/run/routex/*.tmp",
		"/var/run/routex/ui-state/*.tmp",
		"/tmp/routex-*.tmp"
	];
	let removed = 0;
	for (let pat in patterns) {
		for (let p in fs.glob(pat)) {
			if (fs.unlink(p))
				removed++;
		}
	}
	let pruned_bak = backup_mgr.prune_old_backups(5);
	return {
		attempted: true,
		ok: true,
		message: "Очищено временных файлов RouteX: " + removed + ", устаревших резервных копий: " + pruned_bak + ".",
		modified_files: []
	};
}

function execute_fix_handler(issue, chosen_variant) {
	let act = lib.as_string(issue.fix_action);
	if (act == "core_start") return fix_core_start(issue);
	if (act == "core_restart") return fix_core_restart(issue);
	if (act == "core_fix_permissions") return fix_core_permissions(issue);
	if (act == "core_sync_marker") return fix_core_sync_marker(issue);
	if (act == "core_switch_engine") return fix_core_switch_engine(issue);
	if (act == "core_install_variant") return fix_core_install_variant(issue, chosen_variant);
	if (act == "config_fix_permissions") return fix_config_permissions(issue);
	if (act == "config_fix_json_format") return fix_config_json_format(issue);
	if (act == "config_restore_backup") return fix_config_restore_backup(issue);
	if (act == "config_regenerate") return fix_config_regenerate(issue);
	if (act == "dns_restart_dnsmasq") return fix_dns_restart_dnsmasq(issue);
	if (act == "dns_reapply_routex") return fix_dns_reapply_routex(issue);
	if (act == "fw_reapply_routex") return fix_fw_reapply_routex(issue);
	if (act == "net_reapply_routes") return fix_net_reapply_routes(issue);
	if (act == "deps_install_packages") return fix_deps_install_packages(issue);
	if (act == "res_cleanup_temp") return fix_res_cleanup_temp(issue);

	return {
		attempted: false,
		ok: false,
		message: "Автоматическое исправление для данной проблемы не предусмотрено.",
		modified_files: []
	};
}

// Main entry: safely apply fix for a single issue + mandatory post-fix verification
function apply_fix(issue, confirmed, chosen_variant) {
	if (type(issue) != "object")
		return { success: false, status: "failed", message: "Некорректный объект проблемы." };

	let level = int(issue.safety_level || 4);
	if (level == 4 || lib.as_string(issue.fix_action) == "") {
		return {
			success: false,
			status: "manual_required",
			issue_id: issue.id,
			code: issue.code,
			safety_level: level,
			message: "Требуется ручное вмешательство пользователя. Doctor не выполняет рискованные эксперименты.",
			modified_files: [],
			recheck: null
		};
	}

	if (level == 3 && !confirmed) {
		return {
			success: false,
			status: "confirmation_required",
			issue_id: issue.id,
			code: issue.code,
			safety_level: level,
			confirm_summary: issue.confirm_summary || issue.proposed_fix,
			message: "Требуется подтверждение пользователя перед выполнением исправления.",
			modified_files: [],
			recheck: null
		};
	}

	lib.log_doctor("Applying fix '" + issue.fix_action + "' for " + issue.code + " (level " + level + ")", "info");
	let exec_res = execute_fix_handler(issue, chosen_variant);

	// Mandatory post-fix verification (TZ section 6: NEVER trust exit code 0 alone!)
	let recheck = recheck_category(issue.category, issue.code);
	let truly_fixed = exec_res.attempted && recheck.resolved;

	// If file was modified with backup, and recheck says problem is STILL present, rollback!
	let rolled_back = !!exec_res.rolled_back;
	if (!truly_fixed && !rolled_back && exec_res.backup_id && exec_res.backup_id != "" && length(exec_res.modified_files || []) > 0) {
		let rb = backup_mgr.rollback_backup(exec_res.backup_id);
		rolled_back = rb.success;
	}

	let final_msg = truly_fixed
		? ("Ошибка успешно исправлена. " + exec_res.message)
		: ("Не удалось исправить проблему автоматически. " + exec_res.message + (rolled_back ? " Выполнен безопасный откат изменений." : ""));

	lib.log_doctor("Fix result for " + issue.code + ": " + (truly_fixed ? "FIXED" : "FAILED"), truly_fixed ? "info" : "warn");

	return {
		success: truly_fixed,
		status: truly_fixed ? "fixed" : "failed",
		issue_id: issue.id,
		code: issue.code,
		fix_action: issue.fix_action,
		safety_level: level,
		message: final_msg,
		modified_files: exec_res.modified_files || [],
		backup_id: exec_res.backup_id || "",
		rolled_back,
		recheck
	};
}

return { apply_fix, recheck_category, fix_net_reapply_routes };
