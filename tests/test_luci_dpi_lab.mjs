#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const dpiLabPath = path.join(ROOT, "luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js");
const dpiLabCode = fs.readFileSync(dpiLabPath, "utf8");

// Lightweight DOM mock sufficient to exercise render, events, tabs, polling, and CSS injection
class MockEl {
	constructor(tag, attrs = {}, children = []) {
		this.tagName = String(tag || "div").toUpperCase();
		this.attrs = {};
		this.listeners = {};
		this.children = [];
		this.isConnected = true;
		this.offsetParent = {};
		this._innerHTML = "";
		this.value = attrs.value != null ? String(attrs.value) : "";
		this.checked = !!attrs.checked;
		this.disabled = !!attrs.disabled;
		for (const [k, v] of Object.entries(attrs || {})) {
			if (k === "click" && typeof v === "function") {
				this.addEventListener("click", v);
			} else if (v != null) {
				this.attrs[k] = String(v);
			}
		}
		const list = Array.isArray(children) ? children : (children != null ? [children] : []);
		for (const c of list) {
			if (c === "" || c == null) continue;
			this.children.push(c);
		}
	}
	set innerHTML(v) {
		this._innerHTML = String(v);
		if (v === "") this.children = [];
	}
	get innerHTML() { return this._innerHTML; }
	set textContent(v) { this.children = [String(v)]; }
	get textContent() {
		return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" ");
	}
	appendChild(c) { this.children.push(c); return c; }
	setAttribute(k, v) { this.attrs[k] = String(v); }
	getAttribute(k) { return this.attrs[k]; }
	addEventListener(ev, fn) { (this.listeners[ev] ||= []).push(fn); }
	click() { for (const fn of (this.listeners.click || [])) fn(); }
	closest() { return null; }
	findAll(pred, out = []) {
		if (pred(this)) out.push(this);
		for (const c of this.children) {
			if (c && typeof c.findAll === "function") c.findAll(pred, out);
		}
		return out;
	}
}

function loadDpiLab(execHandler) {
	const headStyles = [];
	const notifications = [];
	const intervals = new Map();
	let nextIntervalId = 1;
	const docListeners = {};
	const winListeners = {};

	const doc = {
		hidden: false,
		visibilityState: "visible",
		documentElement: { lang: "ru" },
		head: { appendChild: (el) => headStyles.push(el) },
		getElementById: (id) => headStyles.find((s) => s.id === id) || null,
		createElement: (tag) => new MockEl(tag),
		addEventListener: (ev, fn) => { (docListeners[ev] ||= []).push(fn); },
		removeEventListener: () => {}
	};
	const win = {
		confirm: () => true,
		setInterval: (fn, ms) => {
			const id = nextIntervalId++;
			intervals.set(id, { fn, ms });
			return id;
		},
		clearInterval: (id) => { intervals.delete(id); },
		addEventListener: (ev, fn) => { (winListeners[ev] ||= []).push(fn); },
		removeEventListener: () => {}
	};

	const ctx = {
		_: (s) => s,
		L: { env: { lang: "ru" } },
		baseclass: { extend: (o) => o },
		form: { DummyValue: "DummyValue" },
		fs: {
			exec_direct: async (bin, args) => execHandler(bin, args)
		},
		ui: {
			addNotification: (_t, el, type) => notifications.push({ text: el.textContent, type })
		},
		theme: {
			createHero: (cfg) => new MockEl("div", { class: "rx-hero" }, [cfg.title, ...(cfg.actions || [])]),
			trText: (_en, ru) => ru,
			svgIcon: () => new MockEl("span")
		},
		E: (tag, attrs, children) => new MockEl(tag, attrs, children),
		document: doc,
		window: win,
		Promise, Number, String, Array, Object, Math, JSON, RegExp, console
	};

	const resourcesDir = path.join(ROOT, "luci-app-routex/htdocs/luci-static/resources");
	const moduleCache = new Map();

	function evalLuciModule(modPath) {
		if (moduleCache.has(modPath)) return moduleCache.get(modPath);
		const filePath = path.join(resourcesDir, ...modPath.split(".")) + ".js";
		const code = fs.readFileSync(filePath, "utf8");
		const modCtx = { ...ctx };
		const reqRe = /^['"]require\s+([A-Za-z0-9._-]+)(?:\s+as\s+([A-Za-z0-9_$]+))?['"];?\s*$/gm;
		let m;
		while ((m = reqRe.exec(code)) !== null) {
			const depName = m[1];
			const alias = m[2] || depName.split(".").pop();
			if (depName.startsWith("view.routex.dpi_lab.")) {
				modCtx[alias] = evalLuciModule(depName);
			}
		}
		const exported = vm.runInNewContext(`(function(){\n${code}\n})()`, modCtx, { filename: path.basename(filePath) });
		moduleCache.set(modPath, exported);
		return exported;
	}

	const mod = evalLuciModule("view.routex.dpi_lab");
	return { mod, headStyles, notifications, intervals, docListeners, winListeners, doc };
}

// 1. Unit tests for all security validators
{
	const { mod } = loadDpiLab(async () => "{}");

	assert.equal(mod.validateDomainInput("www.youtube.com").ok, true);
	for (const bad of ["", "a", "127.0.0.1", "::1", "localhost", "router.lan", "foo.local", "example.com;id", "$(whoami).com"]) {
		assert.equal(mod.validateDomainInput(bad).ok, false, `Domain should be rejected: ${bad}`);
	}

	assert.equal(mod.validateIpInput("203.0.113.10").ok, true);
	for (const badIp of [
		"127.0.0.1", "10.0.0.1", "172.16.0.1", "192.168.1.1", "169.254.1.1", "198.18.0.1",
		"::1", "fd00::1", "fe80::1", "8.8.8.8;id",
		// F-07: IPv4-mapped IPv6 and non-global IPv6
		"::ffff:127.0.0.1", "::ffff:192.168.1.1", "::ffff:10.0.0.1", "::ffff:7f00:1", "100::1"
	]) {
		assert.equal(mod.validateIpInput(badIp).ok, false, `Forbidden IP accepted: ${badIp}`);
	}

	// F-02: uTLS profile allowlist validator
	assert.equal(mod.validateUtlsProfileInput("chrome").ok, true);
	assert.equal(mod.validateUtlsProfileInput("firefox").ok, true);
	assert.equal(mod.validateUtlsProfileInput("opera").ok, false);
	assert.equal(mod.validateUtlsProfileInput("chrome;id").ok, false);

	assert.equal(mod.validateMediaUrlInput("https://rr1---sn-test.googlevideo.com/videoplayback?expire=1999999999&sabr=1").ok, true);
	for (const badUrl of [
		"",
		"http://rr1---sn-test.googlevideo.com/videoplayback",
		"https://127.0.0.1/videoplayback",
		"https://localhost/videoplayback",
		"https://rr1---sn-test.googlevideo.com:8443/videoplayback",
		"https://rr1---sn-test.googlevideo.com/videoplayback;id",
		"https://rr1---sn-test.googlevideo.com/" + "a".repeat(4200)
	]) {
		assert.equal(mod.validateMediaUrlInput(badUrl).ok, false, `Bad media URL accepted: ${badUrl.slice(0, 80)}`);
	}

	assert.equal(mod.validateStrategyOptInput("--filter-tcp=443 --lua-desync=multisplit:pos=1,midsld").ok, true);
	assert.equal(mod.validateStrategyOptInput("--filter-tcp=443; rm -rf /").ok, false);
	assert.equal(mod.validateNodesInput("rr1---sn-test.googlevideo.com\n203.0.113.10").ok, true);
	assert.equal(mod.validateNodesInput("rr1---sn-test.googlevideo.com;id").ok, false);
	assert.equal(mod.validateNodesInput(Array(60).fill("a.googlevideo.com").join("\n")).ok, false);

	for (const st of ["completed", "failed", "cancelled", "timeout", "stopped_resource_limit"]) {
		assert.equal(mod.isTerminalJobStatus(st), true, `Expected terminal status: ${st}`);
	}
	assert.equal(mod.isTerminalJobStatus("running"), false);
	assert.equal(mod.isTerminalJobStatus("queued"), false);
}

// 2. Full UI interaction test: tab rendering, read/write RPC separation, polling, cancel, reload, SABR/UMP, IPv6 not_tested, mobile CSS
{
	const calls = [];
	let activeTransportJob = null;

	const mockResponses = {
		overview: () => ({
			success: true,
			status: activeTransportJob ? "running" : "idle",
			active_job: activeTransportJob,
			sandbox: { components: { zapret: { installed: false }, zapret2: { installed: true } } },
			ipv6: { schema_version: 1, supported: false, status: "not_configured", has_global_address: false, has_default_route: false, ula_only: true, reason: "Only ULA present" },
			utls: { schema_version: 1, available: false, status: "unsupported", profiles: [], fallback: "curl" },
			capabilities: { nft: true, nf_conntrack: false },
			counts: { total: 0, successful: 0 },
			comparison: [],
			restore_points: []
		}),
		services_list: () => ({ success: true, services: [{ id: "youtube", name: "YouTube", domains: ["www.youtube.com"] }] }),
		history_list: () => ({ success: true, history: [] }),
		catalog_list: () => ({ success: true, catalog: { zapret: [], zapret2: [{ id: "z2_ms", name: "Multisplit", opt: "--filter-tcp=443 --lua-desync=multisplit:pos=1" }] } }),
		transport_status: () => ({ success: true, job: activeTransportJob }),
		transport_result: () => ({
			success: true,
			result: {
				schema_version: 1,
				type: "transport_result",
				success: true,
				domain: "www.youtube.com",
				ip: "203.0.113.10",
				class: ["sni", "freeze", "ipdrop"],
				confidence: 85,
				baseline: { tcp_ok: true, tls_ok: false, http_code: 0, bytes: 0, elapsed_ms: 35 },
				sni_probe: {
					correct_sni: { host: "www.youtube.com", tcp_ok: true, tls_ok: false, curl_rc: 35, tls_class: "RST" },
					foreign_sni: { host: "www.cloudflare.com", tcp_ok: true, tls_replied: true, curl_rc: 60, tls_class: "CERT" }
				},
				volume_probe: { bytes: 18432, stall_after_bytes: 18432, speed_kbps: 3, confirmed: true },
				families: {
					ipv4: { family: "ipv4", status: "tested", class: ["sni", "freeze"] },
					ipv6: { family: "ipv6", status: "not_tested", reason: "Only ULA present" }
				},
				evidence: ["Target SNI RST while foreign SNI replied CERT"],
				recommendation: "tunnel"
			}
		}),
		media_probe_status: () => ({ success: true, job: { job_id: "lab_mp_fail", job_kind: "media_probe", status: "failed", watchdog_triggered: true, error: "Watchdog timeout: worker stalled" } }),
		media_probe_result: () => ({
			success: true,
			result: {
				schema_version: 1,
				type: "media_probe_result",
				success: true,
				domain: "rr1---sn-test.googlevideo.com",
				url_status: "valid",
				status: "service_response",
				media_interpretation: "sabr_ump_control_response",
				data_phase: "sabr_ump_control_response",
				family: "ipv4",
				http_code: 200,
				content_type: "application/vnd.yt-ump",
				ttfb_ms: 110,
				bytes_received: 31,
				speed_kbps: 1,
				stall: false
			}
		}),
		node_discovery_status: () => ({ success: true, job: null }),
		node_discovery_result: () => ({
			success: true,
			result: {
				schema_version: 1,
				type: "node_discovery_result",
				success: true,
				source: ["manual", "dns"],
				nodes: [{ hostname: "rr1---sn-test.googlevideo.com", ips: ["74.125.103.71"], family: "ipv4", kind: "google", fake_ip: false, tcp443: "reachable", bytes_seen: 0 }],
				filtered: [{ entry: "192.168.1.1", reason: "local_or_forbidden_ip" }],
				warnings: ["nf_conntrack not available"]
			}
		}),
		transport_start: () => {
			activeTransportJob = { job_id: "lab_tr_1", job_kind: "transport_diagnostic", status: "running" };
			return { success: true, job_id: "lab_tr_1", job: activeTransportJob };
		},
		transport_cancel: () => {
			activeTransportJob = { job_id: "lab_tr_1", job_kind: "transport_diagnostic", status: "cancelled" };
			return { success: true, job_id: "lab_tr_1", status: "cancelled" };
		},
		media_probe_start: () => ({ success: true, job_id: "lab_mp_1", job: { job_id: "lab_mp_1", job_kind: "media_probe", status: "running" } }),
		node_discovery_start: () => ({ success: true, job_id: "lab_nd_1", job: { job_id: "lab_nd_1", job_kind: "node_discovery", status: "running" } })
	};

	const { mod, headStyles, intervals, winListeners } = loadDpiLab(async (bin, args) => {
		const payload = JSON.parse(args[1] || "{}");
		calls.push({ bin, action: payload.action, payload });
		const fn = mockResponses[payload.action];
		return JSON.stringify(fn ? fn(payload) : { success: true });
	});

	let optObj = null;
	const fakeSection = { option: () => (optObj = {}) };
	mod.createDpiLabContent(fakeSection);
	const root = optObj.render();
	await new Promise((r) => setTimeout(r, 20));

	// Verify mobile responsive CSS was injected
	assert.ok(headStyles.some((s) => s.textContent.includes("@media (max-width: 768px)") && s.textContent.includes(".rx-table-wrap")), "Missing mobile responsive CSS");

	// Switch to TSPU & Transport tab
	const tabBtn = root.findAll((el) => el.tagName === "BUTTON" && el.textContent.includes("ТСПУ и Транспорт"))[0];
	assert.ok(tabBtn, "TSPU & Transport tab button not found");
	tabBtn.click();

	const txt = root.textContent;
	// Verify all 4 sections + classes + SABR/UMP + IPv6 not_tested + unsupported conntrack
	assert.ok(txt.includes("Транспортная диагностика"), "Missing Transport section");
	assert.ok(txt.includes("Media probe"), "Missing Media Probe section");
	assert.ok(txt.includes("Обнаружение узлов"), "Missing Node Discovery section");
	assert.ok(txt.includes("Возможности окружения"), "Missing Capabilities section");
	assert.ok(txt.includes("sni") && txt.includes("freeze") && txt.includes("ipdrop"), "Missing transport classes");
	assert.ok(txt.includes("not_tested"), "Missing IPv6 not_tested status");
	assert.ok(txt.includes("not_configured"), "Missing IPv6 not_configured status");
	assert.ok(txt.includes("unsupported"), "Missing unsupported status");
	assert.ok(txt.includes("sabr_ump_control_response") && txt.includes("НЕ является обрывом потока"), "Missing honest SABR/UMP rendering");
	assert.ok(!txt.includes("STALL"), "SABR/UMP must not display STALL badge");

	// F-04: Failed/watchdog job banner must be displayed in Media Probe section
	assert.ok(txt.includes("Watchdog timeout: worker stalled") && txt.includes("[watchdog]"), "F-04 failed/watchdog job error banner missing");

	// F-02: uTLS selector in transport & strategy input in media probe must exist
	assert.ok(root.findAll((el) => el.attrs["data-field"] === "tr_utls").length === 1, "F-02 transport uTLS profile selector missing");
	assert.ok(root.findAll((el) => el.attrs["data-field"] === "mp_strategy_opt").length === 1, "F-02 media probe strategy input missing");

	// F-03: Separate DNS and TCP 443 checkboxes in node discovery
	assert.ok(root.findAll((el) => el.attrs["data-field"] === "nd_use_dns").length === 1, "F-03 DNS checkbox missing");
	assert.ok(root.findAll((el) => el.attrs["data-field"] === "nd_check_tcp443").length === 1, "F-03 TCP 443 checkbox missing");

	// F-07: Initial loadData() must pass refresh: true on overview
	assert.ok(calls.some((c) => c.action === "overview" && c.payload && c.payload.refresh === true), "F-07 initial overview must request refresh:true");

	// Start transport_diagnostic -> must use /usr/bin/routex-config, pass utls_profile (F-02), and start polling
	const trSec = root.findAll((el) => el.attrs["data-section"] === "transport")[0];
	const trRunBtn = trSec.findAll((el) => el.tagName === "BUTTON" && el.textContent.trim() === "Запустить")[0];
	trRunBtn.click();
	await new Promise((r) => setTimeout(r, 20));
	const trStartCall = calls.find((c) => c.bin === "/usr/bin/routex-config" && c.action === "transport_start");
	assert.ok(trStartCall && trStartCall.payload.utls_profile === "chrome", "F-02 transport_start must pass utls_profile");
	assert.equal(intervals.size, 1, "Polling should start when job is running");

	// Cancel transport_diagnostic -> must use /usr/bin/routex-config and stop polling when cancelled
	const trSec2 = root.findAll((el) => el.attrs["data-section"] === "transport")[0];
	const trStopBtn = trSec2.findAll((el) => el.tagName === "BUTTON" && el.textContent.trim() === "Остановить")[0];
	trStopBtn.click();
	await new Promise((r) => setTimeout(r, 20));
	assert.ok(calls.some((c) => c.bin === "/usr/bin/routex-config" && c.action === "transport_cancel"), "transport_cancel must use routex-config");

	// Verify all read actions used /usr/bin/routex-read
	for (const readAct of ["transport_status", "transport_result", "media_probe_status", "media_probe_result", "node_discovery_status", "node_discovery_result"]) {
		assert.ok(calls.some((c) => c.bin === "/usr/bin/routex-read" && c.action === readAct), `Expected ${readAct} via routex-read`);
	}

	// Verify page leave stops polling cleanly
	for (const fn of (winListeners.pagehide || [])) fn();
	assert.equal(intervals.size, 0, "Polling must stop on pagehide");

	// Verify NO auto-apply action exists in TSPU tab
	assert.ok(!calls.some((c) => c.action === "safe_apply"), "TSPU diagnostics must not trigger strategy apply");
}

// 3. Schema version compatibility tests (v1, legacy without schema_version, unknown future version warning without crash)
{
	let payloadToReturn = "{}";
	const { mod, notifications } = loadDpiLab(async () => payloadToReturn);

	// Legacy response without schema_version -> accepted silently, zero warnings
	payloadToReturn = JSON.stringify({ success: true, status: "idle", sandbox: { components: {} }, counts: { total: 0, successful: 0 }, comparison: [], restore_points: [] });
	const sec1 = { option: () => ({}) };
	const opt1 = {};
	sec1.option = () => opt1;
	mod.createDpiLabContent(sec1);
	opt1.render();
	await new Promise((r) => setTimeout(r, 40));
	assert.equal(notifications.filter((n) => n.type === "warning").length, 0, "Legacy response without schema_version must not warn");

	// Current schema_version=1 -> accepted silently, zero warnings
	payloadToReturn = JSON.stringify({ schema_version: 1, success: true, status: "idle", sandbox: { components: {} }, counts: { total: 0, successful: 0 }, comparison: [], restore_points: [] });
	const sec2 = {};
	const opt2 = {};
	sec2.option = () => opt2;
	mod.createDpiLabContent(sec2);
	opt2.render();
	await new Promise((r) => setTimeout(r, 40));
	assert.equal(notifications.filter((n) => n.type === "warning").length, 0, "schema_version=1 must not warn");

	// Unknown future schema_version=99 -> emits one warning notification and does NOT throw
	payloadToReturn = JSON.stringify({ schema_version: 99, success: true, status: "idle", sandbox: { components: {} }, counts: { total: 0, successful: 0 }, comparison: [], restore_points: [] });
	const sec3 = {};
	const opt3 = {};
	sec3.option = () => opt3;
	mod.createDpiLabContent(sec3);
	opt3.render();
	await new Promise((r) => setTimeout(r, 40));
	const schemaWarns = notifications.filter((n) => n.type === "warning" && n.text.includes("schema_version=99"));
	assert.equal(schemaWarns.length, 1, "Unknown schema_version=99 must emit one non-fatal warning");
}

// 4. Empty state, optional component guidance, safe diagnostics_export via routex-read, and export error handling
{
	const exportCalls = [];
	let failExport = false;
	const { mod, notifications } = loadDpiLab(async (bin, args) => {
		const payload = JSON.parse(args[1] || "{}");
		exportCalls.push({ bin, action: payload.action, payload });
		if (payload.action === "overview") {
			return JSON.stringify({
				schema_version: 1,
				success: true,
				status: "idle",
				sandbox: { components: { zapret: { installed: false }, zapret2: { installed: false } } },
				ipv6: { supported: false, status: "not_configured" },
				utls: { available: false, status: "unsupported", profiles: [], fallback: "curl" },
				capabilities: { nft: false, nf_conntrack: false },
				counts: { total: 0, successful: 0 },
				comparison: [],
				restore_points: []
			});
		}
		if (payload.action === "transport_result") {
			return JSON.stringify({
				schema_version: 1,
				success: true,
				result: { schema_version: 1, type: "transport_result", success: true, domain: "www.youtube.com", class: ["open"], confidence: 90, recommendation: "none", evidence: ["ok"] }
			});
		}
		if (payload.action === "diagnostics_export") {
			if (failExport)
				return JSON.stringify({ schema_version: 1, success: false, error: "export_unavailable" });
			return JSON.stringify({
				schema_version: 1,
				success: true,
				redacted: true,
				kind: payload.kind,
				json_report: '{"redacted":true,"domain":"www.youtube.com"}',
				text_report: "RouteX Smart DPI Lab Diagnostic Report (Redacted)"
			});
		}
		return JSON.stringify({ schema_version: 1, success: true });
	});

	const sec = {};
	const opt = {};
	sec.option = () => opt;
	mod.createDpiLabContent(sec);
	const root = opt.render();
	await new Promise((r) => setTimeout(r, 40));

	// Overview empty state when neither Zapret nor Zapret 2 is installed
	const ovEmpty = root.findAll((el) => el.attrs["data-empty-state"] === "overview-empty");
	assert.equal(ovEmpty.length, 1, "Overview empty state banner must be rendered");
	assert.ok(ovEmpty[0].textContent.includes("Ни Zapret, ни Zapret 2 не установлены"), "Overview empty state must explain optional Zapret/Zapret2");

	// Switch to TSPU tab -> guidance banner must explain read-only, optional components, and IPv6 not_configured
	const tspuBtn = root.findAll((el) => el.tagName === "BUTTON" && el.textContent.includes("ТСПУ и Транспорт"))[0];
	tspuBtn.click();
	const guidance = root.findAll((el) => el.attrs["data-empty-state"] === "tspu-guidance");
	assert.equal(guidance.length, 1, "TSPU guidance banner must be rendered");
	assert.ok(guidance[0].textContent.includes("read-only"), "Guidance must mention read-only safety");
	assert.ok(guidance[0].textContent.includes("not_tested"), "Guidance must explain IPv6 not_tested");

	// Copy JSON must call diagnostics_export via /usr/bin/routex-read
	const copyJsonBtn = root.findAll((el) => el.attrs["data-action"] === "copy-json" && el.attrs["data-kind"] === "transport")[0];
	assert.ok(copyJsonBtn, "Copy JSON button must exist");
	copyJsonBtn.click();
	await new Promise((r) => setTimeout(r, 20));
	assert.ok(exportCalls.some((c) => c.bin === "/usr/bin/routex-read" && c.action === "diagnostics_export"), "Copy JSON must use routex-read diagnostics_export");

	// Export failure must show error notification and NOT crash
	failExport = true;
	const copyTxtBtn = root.findAll((el) => el.attrs["data-action"] === "copy-text" && el.attrs["data-kind"] === "transport")[0];
	copyTxtBtn.click();
	await new Promise((r) => setTimeout(r, 20));
	assert.ok(notifications.some((n) => n.type === "error" && n.text.includes("export_unavailable")), "Export failure must notify error");
}

console.log("[PASS] All LuCI DPI Lab Task 5 UI, polling, responsive, and security tests passed");
