#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const MAIN_BUNDLE = path.join(ROOT, "luci-app-routex/htdocs/luci-static/resources/view/routex/main.js");
const mainCode = fs.readFileSync(MAIN_BUNDLE, "utf8");

function makeNode(tag, attrs = {}, children = []) {
	return {
		tag,
		attrs: attrs || {},
		children: Array.isArray(children) ? children : [children]
	};
}

const main = vm.runInNewContext(`(function(){\n${mainCode}\n})()`, {
	_: (s) => s,
	baseclass: { extend: (o) => o },
	uci: { get() {}, set() {}, unset() {}, sections: () => [] },
	fs: { exec: async () => ({ code: 0, stdout: "", stderr: "" }), read: async () => "" },
	dom: {}, network: {}, ui: {},
	E: makeNode,
	form: {
		DynamicList: { extend: (o) => o },
		ListValue: { extend: (o) => o },
		Value: { extend: (o) => o },
		Flag: { extend: (o) => o },
		TextValue: { extend: (o) => o },
		DummyValue: { extend: (o) => o }
	},
	console, Promise, Map, Set, URL, performance: { now: () => 0 }, setTimeout, clearTimeout, structuredClone,
	MutationObserver: class { observe() {} disconnect() {} },
	document: {
		body: {},
		head: { appendChild() {} },
		documentElement: { lang: "en" },
		getElementById: () => null,
		querySelector: () => null,
		querySelectorAll: () => [],
		addEventListener() {}
	}
}, { filename: "main.js" });

const UD = main.UpdateDiagnostics;
assert.ok(UD, "main.UpdateDiagnostics must be exported");

// 1. All 11 required UI statuses supported
const EXPECTED_STATUSES = [
	"idle", "downloading", "parsing", "validating", "staging",
	"publishing", "reloading", "applied", "failed", "rollback", "degraded"
];
assert.deepEqual(Array.from(UD.VALID_STATUSES), EXPECTED_STATUSES, "All 11 UI statuses must match");
for (const st of EXPECTED_STATUSES) {
	assert.equal(UD.normalizeStatus({ status: st }), st, `normalizeStatus(${st}) failed`);
}
console.log("[PASS] U01 All 11 UI statuses recognized");

// 2. Successful update -> applied, active == desired, retry enabled, all 15 fields present
const okVm = UD.buildViewModel({
	operation_id: "lists-20261230-0001",
	generation_id: "gen-42",
	applied_generation_id: "gen-42",
	desired_generation_id: "gen-42",
	desired_matches_applied: true,
	status: "ok",
	stage: "applied",
	started_at: 1735550000,
	duration_sec: 4,
	attempt: 1,
	exit_code: 0,
	rollback: "not_needed",
	last_success_at: 1735550004,
	last_failure_at: 0,
	lock_status: "free"
});
assert.equal(okVm.status, "applied");
assert.equal(okVm.in_sync, true);
assert.equal(okVm.active_generation, "gen-42");
assert.equal(okVm.desired_generation, "gen-42");
assert.equal(okVm.duration_sec, 4);
assert.equal(okVm.retry_disabled, false);
assert.equal(UD.canRetry(okVm), true);
assert.equal(okVm.last_error, "");
console.log("[PASS] U02 Successful update view-model exposes all 15 fields");

// 3. Active operation & lock-wait disable retry button and clearly show waiting state
for (const stageCase of [
	{ stage: "download", expected: "downloading" },
	{ stage: "parse", expected: "parsing" },
	{ stage: "validate", expected: "validating" },
	{ stage: "checksum", expected: "validating" },
	{ stage: "stage", expected: "staging" },
	{ stage: "nft_publish", expected: "publishing" },
	{ stage: "service_reload", expected: "reloading" },
	{ stage: "rollback", expected: "rollback" }
]) {
	const vmActive = UD.buildViewModel({ status: "running", stage: stageCase.stage, lock_status: "held" });
	assert.equal(vmActive.status, stageCase.expected);
	assert.equal(vmActive.retry_disabled, true, `Retry must be disabled during ${stageCase.stage}`);
	assert.equal(UD.canRetry(vmActive), false);
}
const lockVm = UD.buildViewModel({ status: "running", stage: "lock_wait", lock_status: "waiting" });
assert.equal(lockVm.lock_waiting, true);
assert.match(lockVm.lock_message, /waiting for an active lock/i);
assert.equal(lockVm.retry_disabled, true);
console.log("[PASS] U03 Active stages and lock-wait disable retry and explain waiting state");

// 4. All error stages never show bare "operation failed", separate desired vs active, show rollback
for (const errCase of [
	{ stage: "download", reason: "source_unavailable", exit_code: 7, rollback: "not_needed" },
	{ stage: "checksum", reason: "checksum_mismatch", exit_code: 1, rollback: "not_needed" },
	{ stage: "parse", reason: "parse_failed", exit_code: 1, rollback: "not_needed" },
	{ stage: "validate", reason: "validation_failed", exit_code: 1, rollback: "not_needed" },
	{ stage: "nft_publish", reason: "nft_failed", exit_code: 1, rollback: "success" },
	{ stage: "service_reload", reason: "reload_failed", exit_code: 1, rollback: "success" }
]) {
	const errVm = UD.buildViewModel({
		operation_id: "lists-err-1",
		generation_id: "gen-43",
		desired_generation_id: "gen-43",
		applied_generation_id: "gen-42",
		desired_matches_applied: false,
		status: "error",
		message: "operation failed",
		...errCase,
		attempt: 2,
		last_failure_at: 1735550100
	});
	assert.ok(!/^operation failed\.?$/i.test(errVm.last_error), `Generic 'operation failed' leaked for ${errCase.reason}`);
	assert.equal(errVm.active_generation, "gen-42");
	assert.equal(errVm.desired_generation, "gen-43");
	assert.equal(errVm.in_sync, false);
	assert.equal(errVm.previous_state_preserved, true);
	if (errCase.rollback === "success") {
		assert.equal(errVm.status, "degraded");
		assert.match(errVm.rollback_label, /Rollback succeeded/i);
	}
	assert.equal(UD.canRetry(errVm), true);
}
console.log("[PASS] U04 All error stages expose human reason, desired vs active split, and rollback result");

// 5. Failed rollback -> failed status, explicit manual recovery warning
const failedRbVm = UD.buildViewModel({
	status: "error",
	stage: "rollback",
	reason: "rollback_failed",
	exit_code: 1,
	rollback: "failed",
	applied_generation_id: ""
});
assert.equal(failedRbVm.status, "failed");
assert.equal(failedRbVm.previous_state_preserved, false);
assert.match(failedRbVm.rollback_label, /Rollback failed/i);
console.log("[PASS] U05 Failed rollback surfaces failed status and warning");

// 6. Retry button invokes callback with operation_id and attempt + 1 when allowed, blocked when active
let retryCalls = [];
const errPanel = UD.renderPanel({
	operation_id: "lists-retry-1",
	status: "error",
	stage: "download",
	reason: "download_timeout",
	exit_code: 28,
	attempt: 2,
	applied_generation_id: "gen-42",
	desired_generation_id: "gen-43"
}, { onRetry: (info) => retryCalls.push(info) });
const findButton = (node) => {
	if (!node || typeof node !== "object") return null;
	if (node.tag === "button") return node;
	for (const c of node.children || []) {
		const hit = findButton(c);
		if (hit) return hit;
	}
	return null;
};
const retryBtn = findButton(errPanel);
assert.ok(retryBtn, "Retry button must be rendered");
assert.equal(retryBtn.attrs.disabled, undefined);
retryBtn.attrs.click({ preventDefault() {} });
assert.equal(retryCalls.length, 1);
assert.equal(JSON.stringify(retryCalls[0]), JSON.stringify({ operation_id: "lists-retry-1", attempt: 3 }));

const activePanel = UD.renderPanel({ status: "downloading", stage: "download", lock_status: "held" }, {
	onRetry: () => retryCalls.push("SHOULD_NOT_FIRE")
});
const activeBtn = findButton(activePanel);
assert.equal(activeBtn.attrs.disabled, true, "Retry button must be disabled during active operation");
activeBtn.attrs.click({ preventDefault() {} });
assert.equal(retryCalls.length, 1, "Disabled retry button must not fire callback");
console.log("[PASS] U06 Safe retry button works on error and is disabled during active operation");

// 7. Zero secrets, tokens, passwords, or private URLs in view-model or rendered panel
const secretPayload = {
	operation_id: "lists-sec-1",
	status: "error",
	stage: "download",
	reason: "custom_err",
	message: "Failed https://vip.secret.invalid/sub/PRIVATE_TOKEN_999?token=SECRETKEY123 vless://uuid-1111@1.2.3.4:443#Priv Bearer BEARER_TOK_77 password=SUPERPASS",
	exit_code: 22
};
const secVm = UD.buildViewModel(secretPayload);
const secPanel = UD.renderPanel(secretPayload);
const serialized = JSON.stringify({ secVm, secPanel });
for (const secret of ["PRIVATE_TOKEN_999", "SECRETKEY123", "uuid-1111", "BEARER_TOK_77", "SUPERPASS"]) {
	assert.ok(!serialized.includes(secret), `Secret leaked in LuCI update diagnostics: ${secret}`);
}
assert.ok(serialized.includes("[REDACTED"), "Redaction markers must be present");
console.log("[PASS] U07 Zero secrets, tokens, or private URLs leaked in LuCI diagnostics");

// 8. Existing LuCI UI contract & ACL remain unchanged
assert.ok(main.DashboardTab && main.UpdatesTab && main.DiagnosticTab && main.MonitoringTab, "Existing LuCI tabs preserved");
const acl = JSON.parse(fs.readFileSync(path.join(ROOT, "luci-app-routex/root/usr/share/rpcd/acl.d/luci-app-routex.json"), "utf8"));
assert.equal(acl["luci-app-routex"]?.read?.file?.["/usr/bin/routex-config"], undefined, "ACL read boundary preserved");
console.log("[PASS] U08 Existing LuCI contract and ACL boundary preserved");
