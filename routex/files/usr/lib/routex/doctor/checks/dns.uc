#!/usr/bin/env ucode

let fs = require("fs");
let uci_core = require("core.uci");
let lib = require("doctor.lib.common");

function query_dns(domain, server, timeout_sec) {
	let sec = int(timeout_sec || 3);
	if (lib.command_exists("dig")) {
		let args = [ "dig", "+short", "+time=" + sec, "+tries=1" ];
		if (server && server != "")
			push(args, "@" + server);
		push(args, domain);
		let res = lib.run_args(args, sec + 2);
		let out = lib.trim_str(res.output);
		let ok = res.status == 0 && out != "" && index(out, ";; connection timed out") < 0 && index(out, "communications error") < 0;
		return { ok, output: out, tool: "dig" };
	}
	if (lib.command_exists("nslookup")) {
		let args = [ "nslookup", domain ];
		if (server && server != "")
			push(args, server);
		let res = lib.run_args(args, sec + 2);
		let out = lib.trim_str(res.output);
		let ok = res.status == 0 && (index(out, "Address:") >= 0 || index(out, "Address 1:") >= 0);
		return { ok, output: out, tool: "nslookup" };
	}
	return { ok: false, output: "No DNS query tool (dig/nslookup) installed", tool: "none" };
}

function dnsmasq_running() {
	let res = lib.run_args([ "pidof", "dnsmasq" ], 3);
	return res.status == 0 && lib.trim_str(res.output) != "";
}

function dnsmasq_installed() {
	return lib.file_exists("/etc/init.d/dnsmasq") || lib.command_exists("dnsmasq");
}

function run_check(mode) {
	let issues = [];
	let settings = lib.get_uci_settings();
	let dont_touch_dhcp = (lib.as_string(settings.dont_touch_dhcp) == "1");
	let sb_dns_addr = lib.constants.SB_DNS_INBOUND_ADDRESS || "127.0.0.42";
	let fakeip_domain = lib.constants.FAKEIP_TEST_DOMAIN || "fakeip.podkop.fyi";

	let dns_servers = [];
	if (type(settings.dns_server) == "array")
		dns_servers = settings.dns_server;
	else if (lib.as_string(settings.dns_server) != "")
		dns_servers = split(lib.trim_str(settings.dns_server), /[ \t\r\n]+/);

	let meta = {
		dnsmasq_installed: dnsmasq_installed(),
		dnsmasq_running: false,
		dont_touch_dhcp,
		configured_servers: dns_servers,
		local_dns_ok: false,
		routex_dns_ok: false,
		fakeip_ok: false
	};

	// 1. Check local dnsmasq service
	if (meta.dnsmasq_installed) {
		meta.dnsmasq_running = dnsmasq_running();
		if (!meta.dnsmasq_running) {
			push(issues, lib.make_issue({
				id: "dns_local_service_stopped",
				code: "DNS_LOCAL_SERVICE_STOPPED",
				category: "dns",
				title: "Локальный DNS-сервис (dnsmasq) остановлен",
				description: "Процесс dnsmasq не запущен. Клиенты локальной сети не смогут разрешать доменные имена.",
				severity: "critical",
				cause: "Сервис dnsmasq аварийно завершился, завис или был остановлен.",
				proposed_fix: "Перезапустить локальный DNS-сервис dnsmasq и проверить разрешение имён.",
				safety_level: 1,
				fix_action: "dns_restart_dnsmasq",
				details: "Init script: /etc/init.d/dnsmasq\npidof dnsmasq: empty"
			}));
		}
	}

	// 2. Check conflicting dnsmasq UCI parameters (when RouteX manages DHCP/DNS)
	if (!dont_touch_dhcp && uci_core.available()) {
		let cur_servers = lib.as_string(uci_core.get("dhcp.@dnsmasq[0].server") || "");
		let has_routex_server = index(cur_servers, sb_dns_addr) >= 0;
		let legacy_section = uci_core.exists("dhcp.routex");

		if (legacy_section) {
			push(issues, lib.make_issue({
				id: "dns_legacy_conflict",
				code: "DNS_LEGACY_CONFLICT",
				category: "dns",
				title: "Обнаружена устаревшая секция dhcp.routex",
				description: "В /etc/config/dhcp присутствует устаревший экземпляр dnsmasq 'dhcp.routex', конфликтующий с текущей схемой DNS RouteX.",
				severity: "warning",
				cause: "Остатки предыдущей версии конфигурации RouteX.",
				proposed_fix: "Применить штатную конфигурацию DNS RouteX (dns/apply.uc) с резервной копией /etc/config/dhcp.",
				safety_level: 2,
				fix_action: "dns_reapply_routex",
				details: "dhcp.routex exists; dhcp.@dnsmasq[0].server=" + cur_servers
			}));
		}

		let noresolv = lib.as_string(uci_core.get("dhcp.@dnsmasq[0].noresolv") || "");
		if (has_routex_server && noresolv != "1") {
			push(issues, lib.make_issue({
				id: "dns_noresolv_conflict",
				code: "DNS_NORESOLV_CONFLICT",
				category: "dns",
				title: "Конфликт параметров dnsmasq (noresolv)",
				description: "dnsmasq перенаправляет запросы в RouteX (" + sb_dns_addr + "), но опция noresolv не равна 1 — возможна утечка DNS-запросов мимо RouteX.",
				severity: "warning",
				cause: "Параметры dnsmasq были изменены вручную или другим пакетом.",
				proposed_fix: "Восстановить штатные параметры DNS RouteX для dnsmasq (с резервной копией /etc/config/dhcp).",
				safety_level: 2,
				fix_action: "dns_reapply_routex",
				details: "dhcp.@dnsmasq[0].server=" + cur_servers + "\nnoresolv=" + noresolv
			}));
		}
	}

	// 3. Check local DNS resolution (127.0.0.1)
	if (meta.dnsmasq_running) {
		let local_q = query_dns("example.com", "127.0.0.1", 3);
		meta.local_dns_ok = local_q.ok;
		if (!local_q.ok) {
			// Check if RouteX DNS inbound (127.0.0.42) responds
			let sb_q = query_dns("example.com", sb_dns_addr, 3);
			meta.routex_dns_ok = sb_q.ok;
			push(issues, lib.make_issue({
				id: "dns_resolution_failed",
				code: "DNS_RESOLUTION_FAILED",
				category: "dns",
				title: "Локальный DNS не разрешает доменные имена",
				description: "Запрос разрешения example.com через локальный DNS (127.0.0.1) завершился неудачей.",
				severity: "critical",
				cause: sb_q.ok
					? "DNS ядра RouteX (" + sb_dns_addr + ") отвечает, но dnsmasq не перенаправляет запросы или завис."
					: "Недоступен DNS ядра (" + sb_dns_addr + "), отсутствуют рабочие upstream DNS-серверы или нет доступа к интернету.",
				proposed_fix: "Перезапустить dnsmasq и повторно проверить разрешение доменных имён (пользовательские DNS-серверы не изменяются).",
				safety_level: 1,
				fix_action: "dns_restart_dnsmasq",
				details: "Local 127.0.0.1 query (" + local_q.tool + "): " + local_q.output + "\nRouteX " + sb_dns_addr + " query: " + (sb_q.ok ? "OK" : sb_q.output)
			}));
		}
	}

	// 4. Full mode: check configured upstream DNS servers & FakeIP routing
	if (mode == "full") {
		let unreachable = [];
		for (let srv in dns_servers) {
			srv = lib.trim_str(srv);
			// Strip port/scheme if DoH/DoT URL
			if (srv == "" || index(srv, "://") >= 0)
				continue;
			let q = query_dns("example.com", srv, 3);
			if (!q.ok)
				push(unreachable, srv);
		}
		if (length(unreachable) > 0 && length(unreachable) == length(dns_servers)) {
			push(issues, lib.make_issue({
				id: "dns_upstream_unreachable",
				code: "DNS_UPSTREAM_UNREACHABLE",
				category: "dns",
				title: "Настроенные DNS-серверы недоступны",
				description: "Ни один из настроенных DNS-серверов (" + join(", ", unreachable) + ") не отвечает на запросы.",
				severity: "error",
				cause: "Отсутствует доступ в интернет, сервер заблокирован провайдером или указан неверный IP DNS-сервера.",
				proposed_fix: "Проверьте интернет-соединение WAN и настройки DNS в разделе «Настройки» RouteX (Doctor не заменяет пользовательские DNS произвольными адресами).",
				safety_level: 4,
				details: "Unreachable configured DNS servers: " + join(", ", unreachable)
			}));
		}

		// Test FakeIP DNS routing via 127.0.0.42
		let fakeip_q = query_dns(fakeip_domain, sb_dns_addr, 3);
		if (fakeip_q.ok && index(fakeip_q.output, "198.18.") >= 0) {
			meta.fakeip_ok = true;
		} else if (meta.local_dns_ok) {
			// Only warn if core is running
			let core = lib.detect_active_core();
			let pids = lib.run_args([ "pidof", core.name ], 2);
			if (pids.status == 0 && lib.trim_str(pids.output) != "") {
				push(issues, lib.make_issue({
					id: "dns_fakeip_not_responding",
					code: "DNS_FAKEIP_NOT_RESPONDING",
					category: "dns",
					title: "DNS-маршрутизация (FakeIP) не отвечает",
					description: "Тестовый запрос " + fakeip_domain + " к " + sb_dns_addr + " не вернул адрес из диапазона FakeIP (198.18.0.0/15).",
					severity: "warning",
					cause: "DNS inbound ядра не активен или DNS-маршрутизация настроена с ошибкой.",
					proposed_fix: "Перезапустить ядро и проверить конфигурацию DNS RouteX.",
					safety_level: 2,
					fix_action: "dns_reapply_routex",
					details: "Query " + fakeip_domain + " @" + sb_dns_addr + ": " + fakeip_q.output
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

	return { category: "dns", status, meta, issues };
}

return { run_check, query_dns, dnsmasq_running };
