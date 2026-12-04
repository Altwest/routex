#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");

function parse_ubus_iface(name) {
	let res = lib.run_args([ "ubus", "call", "network.interface." + name, "status" ], 3);
	if (res.status != 0)
		return null;
	try {
		return json(res.output);
	} catch (e) {
		return null;
	}
}

function run_check(mode) {
	let issues = [];
	let rt_table = lib.constants.RT_TABLE_NAME || "routex";
	let meta = {
		lan_up: false,
		wan_up: false,
		default_route: "",
		gateway: "",
		gateway_reachable: false,
		rt_table_defined: false,
		ip_rule_present: false,
		rt_table_routes: false,
		ipv6_default_route: ""
	};

	// 1. Check LAN & WAN interfaces (via ubus or ip link fallback)
	let lan = parse_ubus_iface("lan");
	let wan = parse_ubus_iface("wan");

	if (type(lan) == "object") {
		meta.lan_up = !!lan.up;
	} else {
		let lres = lib.run_cmd("ip link show br-lan 2>/dev/null || ip link show eth0 2>/dev/null", 3);
		meta.lan_up = lres.status == 0 && (index(lres.output, "UP") >= 0);
	}

	if (type(wan) == "object") {
		meta.wan_up = !!wan.up;
	} else {
		let def_check = lib.run_cmd("ip -4 route show default 2>/dev/null", 3);
		meta.wan_up = def_check.status == 0 && lib.trim_str(def_check.output) != "";
	}

	if (!meta.lan_up) {
		push(issues, lib.make_issue({
			id: "net_lan_down",
			code: "NET_LAN_DOWN",
			category: "network",
			title: "Сетевой интерфейс LAN не активен",
			description: "Интерфейс локальной сети (lan / br-lan) не находится в состоянии UP.",
			severity: "warning",
			cause: "Сетевой мост LAN отключён или используется нестандартное имя интерфейса.",
			proposed_fix: "Проверьте настройки LAN в OpenWrt (Doctor не изменяет IP-адрес и параметры LAN автоматически).",
			safety_level: 4,
			details: "ubus network.interface.lan: " + (lan ? "down" : "unavailable")
		}));
	}

	// 2. Check default IPv4 route & gateway
	let def_res = lib.run_cmd("ip -4 route show default 2>/dev/null", 3);
	meta.default_route = lib.trim_str(def_res.output);
	if (meta.default_route == "") {
		push(issues, lib.make_issue({
			id: "net_no_default_route",
			code: "NET_NO_DEFAULT_ROUTE",
			category: "network",
			title: "Отсутствует маршрут по умолчанию (default route)",
			description: "В таблице маршрутизации IPv4 нет маршрута по умолчанию. Выход в интернет невозможен.",
			severity: "critical",
			cause: "Отсутствует подключение WAN, не получен DHCP-адрес от провайдера или упал интерфейс провайдера.",
			proposed_fix: "Проверьте физическое подключение WAN и настройки провайдера в OpenWrt (Doctor не изменяет параметры WAN автоматически).",
			safety_level: 4,
			details: "ip -4 route show default: (empty)"
		}));
	} else {
		let gw_match = match(meta.default_route, /via[ \t]+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/);
		if (gw_match) {
			meta.gateway = gw_match[1];
			if (mode == "full") {
				let ping_res = lib.run_args([ "ping", "-c", "1", "-W", "2", meta.gateway ], 4);
				meta.gateway_reachable = (ping_res.status == 0);
				if (!meta.gateway_reachable) {
					push(issues, lib.make_issue({
						id: "net_gateway_unreachable",
						code: "NET_GATEWAY_UNREACHABLE",
						category: "network",
						title: "Шлюз по умолчанию не отвечает",
						description: "Шлюз " + meta.gateway + " не отвечает на ICMP-запросы.",
						severity: "warning",
						cause: "Шлюз недоступен, потеряна связь с провайдером или шлюз блокирует ICMP.",
						proposed_fix: "Проверьте состояние WAN-подключения у провайдера.",
						safety_level: 4,
						details: "Gateway: " + meta.gateway + "\nPing output: " + lib.trim_str(ping_res.output)
					}));
				}
			}
		}
	}

	// 3. Check IPv6 default route (informational)
	let def6_res = lib.run_cmd("ip -6 route show default 2>/dev/null", 3);
	meta.ipv6_default_route = lib.trim_str(def6_res.output);

	// 4. Check RouteX routing table (/etc/iproute2/rt_tables, ip rule, ip route table routex)
	let rt_tables_raw = fs.readfile("/etc/iproute2/rt_tables") || "";
	meta.rt_table_defined = index(rt_tables_raw, rt_table) >= 0;

	let rules_res = lib.run_cmd("ip -4 rule show 2>/dev/null", 3);
	let rules_out = rules_res.output || "";
	meta.ip_rule_present = index(rules_out, "lookup " + rt_table) >= 0 || index(rules_out, "fwmark") >= 0;

	let tbl_routes = lib.run_cmd("ip -4 route show table " + lib.shell_quote(rt_table) + " 2>/dev/null", 3);
	meta.rt_table_routes = tbl_routes.status == 0 && lib.trim_str(tbl_routes.output) != "";

	if (!meta.rt_table_defined || !meta.rt_table_routes) {
		push(issues, lib.make_issue({
			id: "net_routex_routes_missing",
			code: "NET_ROUTEX_ROUTES_MISSING",
			category: "network",
			title: "Отсутствуют служебные маршруты RouteX",
			description: "Таблица маршрутизации '" + rt_table + "' не настроена или не содержит локального маршрута для TPROXY.",
			severity: "error",
			cause: "Служебная таблица маршрутизации не была инициализирована или сбросилась при перезапуске сети.",
			proposed_fix: "Восстановить служебные маршруты RouteX (без изменения настроек LAN/WAN).",
			safety_level: 2,
			fix_action: "net_reapply_routes",
			details: "rt_tables has '" + rt_table + "': " + meta.rt_table_defined + "\nip rule has lookup: " + meta.ip_rule_present + "\ntable routes: " + lib.trim_str(tbl_routes.output)
		}));
	}

	// 5. Check internet connectivity when core is running (full mode)
	if (mode == "full" && meta.default_route != "") {
		let core = lib.detect_active_core();
		let core_running = lib.run_args([ "pidof", core.name ], 2).status == 0;
		if (core_running && lib.command_exists("curl")) {
			let http_res = lib.run_args([ "curl", "-fsS", "--max-time", "5", "-o", "/dev/null", "-w", "%{http_code}", "http://connectivitycheck.gstatic.com/generate_204" ], 7);
			if (http_res.status != 0) {
				push(issues, lib.make_issue({
					id: "net_no_internet_with_core",
					code: "NET_NO_INTERNET_WITH_CORE",
					category: "network",
					title: "Ядро запущено, но отсутствует доступ в интернет",
					description: "Процесс ядра (" + core.name + ") работает, но тестовый HTTP-запрос наружу завершился с ошибкой.",
					severity: "error",
					cause: "Недоступен выбранный прокси-сервер, ошибка DNS-разрешения или некорректная маршрутизация трафика.",
					proposed_fix: "Проверьте доступность прокси-сервера, настройки DNS и правила Firewall RouteX.",
					safety_level: 4,
					details: "curl exit code: " + http_res.status + "\nOutput: " + lib.trim_str(http_res.output)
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

	return { category: "network", status, meta, issues };
}

return { run_check };
