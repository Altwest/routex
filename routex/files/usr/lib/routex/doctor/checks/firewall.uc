#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");

function run_check(mode) {
	let issues = [];
	let table_name = lib.constants.NFT_TABLE_NAME || "RouteXTable";
	let fakeip_mark = lib.constants.NFT_FAKEIP_MARK || "0x04000000";
	let outbound_mark = lib.constants.NFT_OUTBOUND_MARK || "0x08000000";

	let meta = {
		nft_available: false,
		table_present: false,
		chains_present: [],
		has_marks: false,
		has_ipv4_rules: false,
		has_ipv6_rules: false,
		tproxy_module_loaded: false
	};

	// 1. Check nftables binary
	if (!lib.command_exists("nft")) {
		push(issues, lib.make_issue({
			id: "fw_nft_missing",
			code: "FW_NFT_MISSING",
			category: "firewall",
			title: "Утилита nftables (nft) не установлена",
			description: "RouteX требует nftables для перенаправления трафика, но команда 'nft' не найдена.",
			severity: "critical",
			cause: "Пакет nftables не установлен в системе.",
			proposed_fix: "Установить пакет nftables (требуется подтверждение пользователя).",
			safety_level: 3,
			fix_action: "deps_install_packages",
			fix_params: { packages: [ "nftables" ] },
			confirm_summary: "Установить системный пакет nftables через менеджер пакетов?",
			details: "command -v nft returned non-zero"
		}));
		return { category: "firewall", status: "error", meta, issues };
	}

	meta.nft_available = true;

	// 2. Check nftables subsystem working
	let list_tables = lib.run_args([ "nft", "list", "tables" ], 5);
	if (list_tables.status != 0) {
		push(issues, lib.make_issue({
			id: "fw_nft_unavailable",
			code: "FW_NFT_UNAVAILABLE",
			category: "firewall",
			title: "Подсистема nftables недоступна",
			description: "Команда 'nft list tables' завершилась с ошибкой.",
			severity: "critical",
			cause: "Отсутствуют модули ядра nf_tables или недостаточно прав / ограничение контейнера.",
			proposed_fix: "Проверьте наличие модулей ядра kmod-nft-core и состояние службы firewall.",
			safety_level: 4,
			details: list_tables.output
		}));
		return { category: "firewall", status: "error", meta, issues };
	}

	// 3. Check kmod-nft-tproxy (via /proc/modules or /sys/module)
	let proc_mods = fs.readfile("/proc/modules") || "";
	meta.tproxy_module_loaded = index(proc_mods, "nft_tproxy") >= 0 || lib.file_exists("/sys/module/nft_tproxy") || lib.file_exists("/sys/module/nf_tproxy_ipv4");

	// 4. Check RouteXTable existence and contents
	let tbl_res = lib.run_args([ "nft", "list", "table", "inet", table_name ], 5);
	if (tbl_res.status != 0) {
		push(issues, lib.make_issue({
			id: "fw_routex_table_missing",
			code: "FW_ROUTEX_TABLE_MISSING",
			category: "firewall",
			title: "Отсутствует таблица Firewall RouteX (" + table_name + ")",
			description: "В nftables не найдена таблица inet " + table_name + ". Трафик не перенаправляется через RouteX.",
			severity: "critical",
			cause: "Правила RouteX не были применены после старта или были сброшены перезапуском firewall.",
			proposed_fix: "Повторно применить штатные правила RouteX (без очистки системного Firewall).",
			safety_level: 2,
			fix_action: "fw_reapply_routex",
			details: "nft list table inet " + table_name + " failed:\n" + tbl_res.output
		}));
		return { category: "firewall", status: "error", meta, issues };
	}

	meta.table_present = true;
	let rules_text = tbl_res.output || "";

	// 5. Check chains, marks, IPv4/IPv6 rules
	for (let chain_name in [ "mangle", "mangle_output", "proxy", "tproxy" ]) {
		if (index(rules_text, "chain " + chain_name) >= 0)
			push(meta.chains_present, chain_name);
	}

	meta.has_marks = index(rules_text, "mark") >= 0 || index(rules_text, fakeip_mark) >= 0 || index(rules_text, outbound_mark) >= 0;
	meta.has_ipv4_rules = index(rules_text, "ip ") >= 0 || index(rules_text, "tproxy ip ") >= 0;
	meta.has_ipv6_rules = index(rules_text, "ip6 ") >= 0 || index(rules_text, "tproxy ip6 ") >= 0;

	if (length(meta.chains_present) == 0 || (!meta.has_ipv4_rules && !meta.has_marks)) {
		push(issues, lib.make_issue({
			id: "fw_routex_rules_incomplete",
			code: "FW_ROUTEX_RULES_INCOMPLETE",
			category: "firewall",
			title: "Правила маршрутизации RouteX в nftables неполные",
			description: "Таблица inet " + table_name + " существует, но в ней отсутствуют необходимые цепочки или правила маркировки трафика.",
			severity: "error",
			cause: "Незавершённое применение правил или частичный сброс таблицы.",
			proposed_fix: "Восстановить штатные правила RouteX через механизм перезагрузки RouteX (системный firewall не затрагивается).",
			safety_level: 2,
			fix_action: "fw_reapply_routex",
			details: "Chains found: " + join(", ", meta.chains_present) + "\nHas marks: " + meta.has_marks + "\nHas IPv4: " + meta.has_ipv4_rules + "\nHas IPv6: " + meta.has_ipv6_rules
		}));
	}

	// 6. Check for known competing firewall tables (podkop, passwall, clash, etc.)
	let conflicts = [];
	for (let line in split(list_tables.output, "\n")) {
		let l = lib.trim_str(line);
		if (match(l, /(PodkopTable|passwall|homeproxy|openclash|mihomo)/i))
			push(conflicts, l);
	}
	if (length(conflicts) > 0) {
		push(issues, lib.make_issue({
			id: "fw_conflicting_tables",
			code: "FW_CONFLICTING_TABLES",
			category: "firewall",
			title: "Обнаружены конфликтующие таблицы Firewall",
			description: "В nftables присутствуют таблицы сторонних прокси-решений: " + join(", ", conflicts) + ".",
			severity: "warning",
			cause: "На роутере одновременно активен другой инструмент маршрутизации трафика.",
			proposed_fix: "Отключите конфликтующий сервис вручную. Doctor не удаляет сторонние таблицы Firewall автоматически.",
			safety_level: 4,
			details: "Conflicting nft tables:\n" + join("\n", conflicts)
		}));
	}

	let status = "ok";
	for (let iss in issues) {
		if (iss.severity == "critical" || iss.severity == "error")
			status = "error";
		else if (status == "ok" && iss.severity == "warning")
			status = "warning";
	}

	return { category: "firewall", status, meta, issues };
}

return { run_check };
