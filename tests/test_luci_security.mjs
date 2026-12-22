#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const ROOT = path.resolve(import.meta.dirname, "..");

// 1. Load main.js and section.js helpers in isolated VM
const mainCode = fs.readFileSync(path.join(ROOT, "luci-app-routex/htdocs/luci-static/resources/view/routex/main.js"), "utf8");
const main = vm.runInNewContext(`(function(){\n${mainCode}\n})()`, {
	_: (s) => s,
	baseclass: { extend: (o) => o },
	uci: { get() {}, set() {}, unset() {}, sections: () => [] },
	fs: { exec: async () => ({ code: 0, stdout: "", stderr: "" }), read: async () => "" },
	dom: {}, network: {}, ui: {}, E: () => ({}),
	form: { DynamicList: { extend: (o) => o }, ListValue: { extend: (o) => o }, Value: { extend: (o) => o }, Flag: { extend: (o) => o }, TextValue: { extend: (o) => o }, DummyValue: { extend: (o) => o } },
	console, Promise, Map, Set, URL, performance: { now: () => 0 }, setTimeout, clearTimeout, structuredClone,
	MutationObserver: class { observe() {} disconnect() {} },
	document: { body: {}, head: { appendChild() {} }, documentElement: { lang: "en" }, getElementById: () => null, querySelector: () => null, querySelectorAll: () => [], addEventListener() {} }
}, { filename: "main.js" });

const secCode = fs.readFileSync(path.join(ROOT, "luci-app-routex/htdocs/luci-static/resources/view/routex/section.js"), "utf8");
const instrumented = secCode.replace(
	"const EntryPoint={configureSectionSection,createSectionContent,setActionProvidersAvailabilityLoader};",
	"const EntryPoint={escapeHtmlText,validateCustomRulesetUrl,formatCustomRulesetsEmptyWarning};"
);
const sec = vm.runInNewContext(`(function(){\n${instrumented}\n})()`, {
	_: (s) => s,
	baseclass: { extend: (o) => o },
	uci: { get() {}, set() {}, unset() {}, sections: () => [] },
	main, localDevices: {}, fs: { read: async () => "" }, dom: {}, network: {},
	ui: { DynamicList: { extend: (o) => ({ extend: (p) => p, ...o }) } },
	form: {
		DynamicList: { extend: (o) => ({ extend: (p) => p, ...o }) },
		ListValue: { extend: (o) => ({ extend: (p) => p, ...o }) },
		Value: { extend: (o) => ({ extend: (p) => p, ...o }) },
		Flag: { extend: (o) => ({ extend: (p) => p, ...o }) },
		TextValue: { extend: (o) => ({ extend: (p) => p, ...o }) },
		DummyValue: { extend: (o) => ({ extend: (p) => p, ...o }) }
	},
	E: () => ({}), console, Map, Set, Promise
}, { filename: "section.js" });

// 2. Dangerous URL schemes & control chars MUST be rejected
for (const badUrl of [
	"",
	"   ",
	"file:///etc/passwd",
	"ftp://example.org/a.srs",
	"ssh://root@192.168.1.1/a.srs",
	"javascript:alert(1)",
	"JAVASCRIPT:alert(1)",
	"data:text/html,<script>alert(1)</script>",
	"vbscript:msgbox(1)",
	"https://example.org/a.srs\n<script>alert(1)</script>",
	"https://example.org/a.srs\x00.txt",
	"https://example.org/a b.srs"
]) {
	assert.notEqual(sec.validateCustomRulesetUrl(badUrl), true, `Dangerous URL accepted in LuCI: ${JSON.stringify(badUrl)}`);
}

// 3. HTML/XSS escaping for rawhtml warning boxes
const xssPayload = `<script>alert("xss")</script><img src=x onerror='alert(1)'> &`;
const escaped = sec.escapeHtmlText(xssPayload);
assert.ok(!escaped.includes("<script>"), "Unescaped <script> tag!");
assert.ok(!escaped.includes("<img"), "Unescaped <img tag!");
assert.ok(escaped.includes("&lt;script&gt;"), "Expected &lt;script&gt;");
assert.ok(escaped.includes("&quot;xss&quot;"), "Expected &quot;");
assert.ok(escaped.includes("&#39;alert(1)&#39;"), "Expected &#39;");
assert.ok(escaped.includes("&amp;"), "Expected &amp;");

// Verify rawhtml notices in section.js always wrap dynamic text in escapeHtmlText()
assert.match(secCode, /data-routex-community-dedup-notice="1">\$\{escapeHtmlText\(m\)\}/);
assert.match(secCode, /data-routex-custom-rulesets-empty-notice="1">\$\{escapeHtmlText\(d\)\}/);

// 4. ACL security: verify no arbitrary shell execution granted in luci-app-routex.json
const acl = JSON.parse(fs.readFileSync(path.join(ROOT, "luci-app-routex/root/usr/share/rpcd/acl.d/luci-app-routex.json"), "utf8"));
const aclStr = JSON.stringify(acl);
for (const forbidden of ["/bin/sh", "/bin/ash", "/bin/bash", "/usr/bin/env", "eval"]) {
	assert.ok(!aclStr.includes(forbidden), `Forbidden shell execution found in LuCI ACL: ${forbidden}`);
}
// Verify read ACL does NOT grant write-only /usr/bin/routex-config or /usr/bin/routex
const readExec = acl["luci-app-routex"]?.read?.file || {};
assert.equal(readExec["/usr/bin/routex-config"], undefined, "Read ACL must not grant /usr/bin/routex-config");
assert.equal(readExec["/usr/bin/routex"], undefined, "Read ACL must not grant mutating /usr/bin/routex");

console.log("[PASS] LuCI security audit tests (URL schemes, XSS escaping, ACL separation) passed");
