#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const ROOT = path.resolve(import.meta.dirname, "..");

function evalLuciModule(relPath, extraRequires = {}) {
	const code = fs.readFileSync(path.join(ROOT, relPath), "utf8");
	const baseclass = {
		extend(obj) {
			return obj;
		}
	};
	const uciStore = {};
	const uci = {
		get(pkg, sec, opt) {
			return uciStore[`${pkg}.${sec}.${opt}`];
		},
		set(pkg, sec, opt, val) {
			uciStore[`${pkg}.${sec}.${opt}`] = val;
		},
		unset(pkg, sec, opt) {
			delete uciStore[`${pkg}.${sec}.${opt}`];
		},
		sections() {
			return [];
		},
		_store: uciStore
	};
	const sandbox = {
		_: (s) => s,
		baseclass,
		uci,
		fs: { exec: async () => ({ code: 0, stdout: "", stderr: "" }), read: async () => "" },
		dom: {},
		network: {},
		ui: {},
		form: {
			DynamicList: { extend: (o) => o },
			ListValue: { extend: (o) => o },
			Value: { extend: (o) => o },
			Flag: { extend: (o) => o },
			TextValue: { extend: (o) => o },
			DummyValue: { extend: (o) => o }
		},
		E: () => ({}),
		console,
		Promise,
		Map,
		Set,
		URL,
		performance: { now: () => 0 },
		setTimeout,
		clearTimeout,
		structuredClone,
		MutationObserver: class { observe() {} disconnect() {} },
		document: {
			body: {},
			head: { appendChild() {} },
			documentElement: { lang: "en" },
			getElementById: () => null,
			querySelector: () => null,
			querySelectorAll: () => [],
			addEventListener() {}
		},
		...extraRequires
	};
	const wrapped = `(function(){\n${code}\n})()`;
	return { exports: vm.runInNewContext(wrapped, sandbox, { filename: relPath }), uci };
}

// 1. Verify main.js exports DOMAIN_LIST_OPTIONS and DOMAIN_LIST_METADATA
const { exports: main } = evalLuciModule("luci-app-routex/htdocs/luci-static/resources/view/routex/main.js");

const expected = {
	legiz_ru_bundle: {
		label: "Legiz RU Bundle",
		kind: "domains",
		subnetsOnly: false,
		url: "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/ru-bundle.srs"
	},
	legiz_no_russia_hosts: {
		label: "Legiz No Russia Hosts",
		kind: "domains",
		subnetsOnly: false,
		url: "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/no-russia-hosts.srs"
	},
	legiz_rknasnblock: {
		label: "Legiz RKN ASN Block",
		kind: "subnets",
		subnetsOnly: true,
		url: "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/rknasnblock.srs"
	},
	legiz_discord_voice: {
		label: "Legiz Discord Voice",
		kind: "subnets",
		subnetsOnly: true,
		url: "https://raw.githubusercontent.com/legiz-ru/sb-rule-sets/main/discord-voice-ip-list.srs"
	}
};

for (const [key, exp] of Object.entries(expected)) {
	assert.equal(main.DOMAIN_LIST_OPTIONS[key], exp.label, `DOMAIN_LIST_OPTIONS[${key}] mismatch`);
	const meta = main.DOMAIN_LIST_METADATA[key];
	assert.ok(meta, `DOMAIN_LIST_METADATA[${key}] missing`);
	assert.equal(meta.label, exp.label);
	assert.equal(meta.kind, exp.kind);
	assert.equal(meta.subnetsOnly, exp.subnetsOnly);
	assert.equal(meta.url, exp.url);
	assert.ok(typeof meta.description === "string" && meta.description.length > 0, `description missing for ${key}`);
}

// Existing community lists preserved
assert.equal(main.DOMAIN_LIST_OPTIONS.russia_inside, "Russia inside");
assert.equal(main.DOMAIN_LIST_OPTIONS.discord, "Discord");
assert.equal(main.DOMAIN_LIST_OPTIONS.github, "GitHub");

// 2. Verify section.js dropdown labeling, subnets-only marking, and DNS validation warning
const secCode = fs.readFileSync(path.join(ROOT, "luci-app-routex/htdocs/luci-static/resources/view/routex/section.js"), "utf8");
const instrumented = secCode.replace(
	"const EntryPoint={configureSectionSection,createSectionContent,setActionProvidersAvailabilityLoader};",
	"const EntryPoint={configureSectionSection,createSectionContent,setActionProvidersAvailabilityLoader,loadRulesetValues,formatBuiltinRulesetLabel,isBuiltinSubnetsOnlyRuleset,reconcileCommunityListsSelection,inferTargetRegionalFromChange,formatDisabledCommunityWarning,writeBuiltInRulesetReferences,getBuiltInRulesetReferences,getBuiltInDisabledRulesetReferences,validateCustomRulesetUrl,formatCustomRulesetsEmptyWarning};"
);
const tmpUciStore = {};
const uciMock = {
	get(pkg, sec, opt) { return tmpUciStore[`${pkg}.${sec}.${opt}`]; },
	set(pkg, sec, opt, val) { tmpUciStore[`${pkg}.${sec}.${opt}`] = val; },
	unset(pkg, sec, opt) { delete tmpUciStore[`${pkg}.${sec}.${opt}`]; },
	sections() { return []; }
};
const secMod = vm.runInNewContext(`(function(){\n${instrumented}\n})()`, {
	_: (s) => s,
	baseclass: { extend: (o) => o },
	uci: uciMock,
	main,
	localDevices: {},
	fs: { read: async () => "" },
	dom: {},
	network: {},
	ui: {
		DynamicList: {
			extend: (o) => ({ extend: (p) => p, ...o })
		}
	},
	form: {
		DynamicList: { extend: (o) => ({ extend: (p) => p, ...o }) },
		ListValue: { extend: (o) => ({ extend: (p) => p, ...o }) },
		Value: { extend: (o) => ({ extend: (p) => p, ...o }) },
		Flag: { extend: (o) => ({ extend: (p) => p, ...o }) },
		TextValue: { extend: (o) => ({ extend: (p) => p, ...o }) },
		DummyValue: { extend: (o) => ({ extend: (p) => p, ...o }) }
	},
	E: () => ({}),
	console,
	Map,
	Set,
	Promise
}, { filename: "section.js" });

assert.equal(secMod.isBuiltinSubnetsOnlyRuleset("legiz_rknasnblock"), true);
assert.equal(secMod.isBuiltinSubnetsOnlyRuleset("legiz_discord_voice"), true);
assert.equal(secMod.isBuiltinSubnetsOnlyRuleset("legiz_ru_bundle"), false);
assert.equal(secMod.isBuiltinSubnetsOnlyRuleset("legiz_no_russia_hosts"), false);

const rknLabel = secMod.formatBuiltinRulesetLabel("legiz_rknasnblock", "Legiz RKN ASN Block");
assert.match(rknLabel, /\[subnets-only\]/, "rknasnblock label must contain [subnets-only]");
assert.match(rknLabel, /RKN/, "rknasnblock label must include description");

// Routing section includes all 4 Legiz lists
uciMock.set("routex", "sec_route", "action", "connection");
const routeOpt = { values: {}, value(k, v) { this.values[k] = v; } };
secMod.loadRulesetValues(routeOpt, "sec_route");
for (const key of Object.keys(expected)) {
	assert.ok(routeOpt.values[key], `routing section missing ${key}`);
}

// DNS section hides subnets-only lists when not selected
uciMock.set("routex", "sec_dns", "action", "dns");
const dnsOpt = { values: {}, value(k, v) { this.values[k] = v; } };
secMod.loadRulesetValues(dnsOpt, "sec_dns");
assert.ok(dnsOpt.values.legiz_ru_bundle, "DNS section must allow legiz_ru_bundle");
assert.ok(dnsOpt.values.legiz_no_russia_hosts, "DNS section must allow legiz_no_russia_hosts");
assert.equal(dnsOpt.values.legiz_rknasnblock, undefined, "DNS section must hide legiz_rknasnblock");
assert.equal(dnsOpt.values.legiz_discord_voice, undefined, "DNS section must hide legiz_discord_voice");

// Verify validate warning on community_lists in section.js
assert.match(secCode, /IP-only \(subnets-only\) lists cannot be used in DNS rules/);

// 3. Regional list switching, deduplication, warnings, form update & duplicate protection
assert.deepEqual(Array.from(main.REGIONAL_COMMUNITY_LISTS), [
	"russia_inside",
	"russia_outside",
	"ukraine_inside",
	"legiz_ru_bundle"
]);
assert.ok(main.COMMUNITY_BUNDLE_INCLUDES.legiz_ru_bundle.includes("legiz_no_russia_hosts"));
assert.ok(main.COMMUNITY_BUNDLE_INCLUDES.legiz_ru_bundle.includes("youtube"));

// Saving an unchanged built-in selection must not erase intentional manual conditions.
uciMock.set("routex", "sec_same", "community_lists", ["telegram"]);
uciMock.set("routex", "sec_same", "domain", ["keep.example"]);
secMod.writeBuiltInRulesetReferences("sec_same", ["telegram"]);
assert.deepEqual(Array.from(uciMock.get("routex", "sec_same", "domain")), ["keep.example"]);

// Set up section with russia_inside + legiz_no_russia_hosts + youtube + discord + custom rule_set
uciMock.set("routex", "sec_reg", "action", "connection");
uciMock.set("routex", "sec_reg", "community_lists", ["russia_inside", "legiz_no_russia_hosts", "youtube", "discord"]);
uciMock.set("routex", "sec_reg", "domain", ["stale.example"]);
uciMock.set("routex", "sec_reg", "ip_cidr", ["203.0.113.0/24"]);
uciMock.set("routex", "sec_reg", "domain_ip_lists", ["https://example.com/stale.lst"]);
uciMock.set("routex", "sec_reg", "rule_set", ["https://example.com/custom.srs"]);
uciMock.set("routex", "sec_reg", "custom_rulesets", ["https://example.com/stale.json"]);
uciMock.set("routex", "sec_reg", "custom_rulesets_enabled", "1");

// Transition 1: russia_inside -> legiz_ru_bundle
secMod.writeBuiltInRulesetReferences("sec_reg", ["russia_inside", "legiz_no_russia_hosts", "youtube", "discord", "legiz_ru_bundle"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "legiz_ru_bundle"]);
assert.deepEqual(Array.from(secMod.getBuiltInDisabledRulesetReferences("sec_reg")), ["russia_inside", "legiz_no_russia_hosts", "youtube"]);
assert.equal(uciMock.get("routex", "sec_reg", "community_lists_disabled_by"), "legiz_ru_bundle");
assert.equal(uciMock.get("routex", "sec_reg", "rule_set"), undefined,
	"changing built-in lists must clear stale custom rule-set references");
for (const key of ["domain", "ip_cidr", "domain_ip_lists", "custom_rulesets", "custom_rulesets_enabled"]) {
	assert.equal(uciMock.get("routex", "sec_reg", key), undefined,
		`changing built-in lists must clear stale ${key}`);
}

// Warning text includes disabled lists and reasons
const warnRes = secMod.reconcileCommunityListsSelection(
	["russia_inside", "legiz_no_russia_hosts", "youtube", "discord", "legiz_ru_bundle"],
	[],
	"legiz_ru_bundle"
);
const warningText = secMod.formatDisabledCommunityWarning(warnRes);
assert.match(warningText, /Automatically disabled due to Legiz RU Bundle/);
assert.match(warningText, /Legiz No Russia Hosts \(included in Legiz RU Bundle\)/);
assert.match(warningText, /Russia inside \(replaced by regional list Legiz RU Bundle\)/);

// Form dropdown protection: hides bundled duplicates when legiz_ru_bundle is active, keeps regional options for switching
const formOpt = { values: {}, value(k, v) { this.values[k] = v; } };
secMod.loadRulesetValues(formOpt, "sec_reg");
assert.equal(formOpt.values.legiz_no_russia_hosts, undefined, "legiz_no_russia_hosts must be hidden while legiz_ru_bundle active");
assert.equal(formOpt.values.youtube, undefined, "youtube must be hidden while legiz_ru_bundle active");
assert.ok(formOpt.values.russia_inside, "russia_inside must remain available for switching back");
assert.ok(formOpt.values.russia_outside, "russia_outside must remain available for switching");
assert.ok(formOpt.values.ukraine_inside, "ukraine_inside must remain available for switching");

// Transition 2: legiz_ru_bundle -> russia_inside (restores legiz_no_russia_hosts, keeps youtube disabled)
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "legiz_ru_bundle", "russia_inside"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "russia_inside", "legiz_no_russia_hosts"]);
assert.deepEqual(Array.from(secMod.getBuiltInDisabledRulesetReferences("sec_reg")), ["legiz_ru_bundle", "youtube"]);

// Transition 3 & 4: russia_outside -> legiz_ru_bundle -> russia_outside
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "russia_inside", "legiz_no_russia_hosts", "russia_outside"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "legiz_no_russia_hosts", "russia_outside", "youtube"]);
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "legiz_no_russia_hosts", "russia_outside", "youtube", "legiz_ru_bundle"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "legiz_ru_bundle"]);
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "legiz_ru_bundle", "russia_outside"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "russia_outside", "legiz_no_russia_hosts", "youtube"]);

// After switching back to russia_outside, dropdown restores legiz_no_russia_hosts & youtube
const formOptAfter = { values: {}, value(k, v) { this.values[k] = v; } };
secMod.loadRulesetValues(formOptAfter, "sec_reg");
assert.ok(formOptAfter.values.legiz_no_russia_hosts, "legiz_no_russia_hosts restored in dropdown");
assert.ok(formOptAfter.values.youtube, "youtube restored in dropdown");

// Transition 5 & 6: ukraine_inside -> legiz_ru_bundle -> ukraine_inside
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "russia_outside", "legiz_no_russia_hosts", "youtube", "ukraine_inside"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "legiz_no_russia_hosts", "youtube", "ukraine_inside"]);
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "legiz_no_russia_hosts", "youtube", "ukraine_inside", "legiz_ru_bundle"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "legiz_ru_bundle"]);
secMod.writeBuiltInRulesetReferences("sec_reg", ["discord", "legiz_ru_bundle", "ukraine_inside"]);
assert.deepEqual(Array.from(secMod.getBuiltInRulesetReferences("sec_reg")), ["discord", "ukraine_inside", "legiz_no_russia_hosts", "youtube"]);

console.log("[PASS] LuCI Legiz metadata, subnets-only marking, DNS exclusion, regional switching & dedup warnings verified");

// 4. Custom rule-set URLs LuCI validation, toggle & empty warning
for (const goodUrl of [
	"https://example.org/list.srs",
	"https://example.org/list.json",
	"https://example.org/list.lst",
	"https://example.org/list.txt",
	"https://example.org/feed/no-extension",
	"http://192.168.1.10:8080/rules"
]) {
	assert.equal(secMod.validateCustomRulesetUrl(goodUrl), true, `Expected valid URL: ${goodUrl}`);
}
for (const badUrl of ["", "   ", "ftp://example.org/a.srs", "/etc/local.srs", "https://example.org/has space.srs", "not-a-url"]) {
	assert.notEqual(secMod.validateCustomRulesetUrl(badUrl), true, `Expected invalid URL: ${badUrl}`);
}
const emptyWarn = secMod.formatCustomRulesetsEmptyWarning("1", []);
assert.match(emptyWarn, /no URLs are configured/i, "Expected warning when custom_rulesets_enabled=1 and empty");
assert.equal(secMod.formatCustomRulesetsEmptyWarning("0", []), "", "No warning when disabled");
assert.equal(secMod.formatCustomRulesetsEmptyWarning("1", ["https://example.org/a.srs"]), "", "No warning when URL present");
assert.match(secCode, /cr\.retain=!0/, "custom_rulesets must retain saved URLs when toggle is disabled");

console.log("[PASS] LuCI custom_rulesets_enabled & custom_rulesets validation and warnings verified");
