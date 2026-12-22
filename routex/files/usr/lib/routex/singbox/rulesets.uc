#!/usr/bin/env ucode

let core_constants = require("core.constants");

const SRS_MAIN_URL = core_constants.SRS_MAIN_URL;
const SRS_ADS_HAGEZI_PRO_URL = core_constants.SRS_ADS_HAGEZI_PRO_URL;
const SRS_SUPERCELL_URL = core_constants.SRS_SUPERCELL_URL;
const SRS_GITHUB_URL = core_constants.SRS_GITHUB_URL;
const SRS_LEGIZ_RU_BUNDLE_URL = core_constants.SRS_LEGIZ_RU_BUNDLE_URL;
const SRS_LEGIZ_NO_RUSSIA_HOSTS_URL = core_constants.SRS_LEGIZ_NO_RUSSIA_HOSTS_URL;
const SRS_LEGIZ_RKNASNBLOCK_URL = core_constants.SRS_LEGIZ_RKNASNBLOCK_URL;
const SRS_LEGIZ_DISCORD_VOICE_URL = core_constants.SRS_LEGIZ_DISCORD_VOICE_URL;

const COMMUNITY_SERVICES = {
	russia_inside: true,
	russia_outside: true,
	ukraine_inside: true,
	geoblock: true,
	block: true,
	porn: true,
	news: true,
	anime: true,
	youtube: true,
	hdrezka: true,
	tiktok: true,
	google_ai: true,
	google_play: true,
	hodca: true,
	discord: true,
	meta: true,
	twitter: true,
	cloudflare: true,
	cloudfront: true,
	digitalocean: true,
	hetzner: true,
	ovh: true,
	telegram: true,
	roblox: true,
	ads_hagezi_pro: true,
	supercell: true,
	github: true,
	legiz_ru_bundle: true,
	legiz_no_russia_hosts: true,
	legiz_rknasnblock: true,
	legiz_discord_voice: true
};

// These published community sets include address rules as well as domains.
const COMMUNITY_MIXED_SERVICES = {
	discord: true, meta: true, twitter: true, cloudflare: true,
	cloudfront: true, digitalocean: true, hetzner: true, ovh: true,
	telegram: true, roblox: true
};

// These published community sets contain only IPv4/IPv6 subnets (never domains).
const COMMUNITY_SUBNETS_ONLY_SERVICES = {
	legiz_rknasnblock: true,
	legiz_discord_voice: true
};

// Mutually exclusive regional community lists.
const REGIONAL_COMMUNITY_SERVICES = [
	"russia_inside",
	"russia_outside",
	"ukraine_inside",
	"legiz_ru_bundle"
];

// Built-in community lists whose rules are already bundled inside a regional list.
const COMMUNITY_BUNDLE_INCLUDES = {
	legiz_ru_bundle: [
		"legiz_no_russia_hosts",
		"geoblock",
		"block",
		"porn",
		"news",
		"anime",
		"youtube",
		"hdrezka",
		"tiktok"
	],
	russia_inside: [
		"geoblock",
		"block",
		"porn",
		"news",
		"anime",
		"youtube",
		"hdrezka",
		"tiktok"
	],
	russia_outside: [],
	ukraine_inside: []
};

const COMMUNITY_METADATA = {
	legiz_ru_bundle: {
		label: "Legiz RU Bundle",
		description: "Combined RU domains bundle (legiz-ru/sb-rule-sets)",
		kind: "domains",
		subnets_only: false
	},
	legiz_no_russia_hosts: {
		label: "Legiz No Russia Hosts",
		description: "Domains hosted outside Russia (legiz-ru/sb-rule-sets)",
		kind: "domains",
		subnets_only: false
	},
	legiz_rknasnblock: {
		label: "Legiz RKN ASN Block",
		description: "IPv4/IPv6 ASN subnets blocked by RKN (subnets-only)",
		kind: "subnets",
		subnets_only: true
	},
	legiz_discord_voice: {
		label: "Legiz Discord Voice",
		description: "IPv4/IPv6 Discord voice server subnets (subnets-only)",
		kind: "subnets",
		subnets_only: true
	}
};

function as_string(value) {
	return value == null ? "" : "" + value;
}

function is_community(name) {
	return COMMUNITY_SERVICES[as_string(name)] === true;
}

function community_kind(name) {
	name = as_string(name);
	if (!is_community(name))
		return "unknown";
	if (COMMUNITY_SUBNETS_ONLY_SERVICES[name] === true)
		return "subnets";
	return COMMUNITY_MIXED_SERVICES[name] === true ? "mixed" : "domains";
}

function is_community_subnets_only(name) {
	return community_kind(name) == "subnets";
}

function is_regional_community(name) {
	return index(REGIONAL_COMMUNITY_SERVICES, as_string(name)) >= 0;
}

function regional_community_services() {
	let result = [];
	for (let item in REGIONAL_COMMUNITY_SERVICES)
		push(result, item);
	return result;
}

function bundle_included_lists(name) {
	let items = COMMUNITY_BUNDLE_INCLUDES[as_string(name)];
	let result = [];
	if (type(items) == "array")
		for (let item in items)
			push(result, item);
	return result;
}

function dedupe_nonempty(values) {
	let result = [];
	let seen = {};
	if (type(values) != "array")
		return result;
	for (let item in values) {
		item = trim(as_string(item));
		if (item == "" || seen[item])
			continue;
		seen[item] = true;
		push(result, item);
	}
	return result;
}

function reconcile_community_lists(active_lists, disabled_lists, target_regional) {
	let raw_active = dedupe_nonempty(active_lists);
	let raw_disabled = dedupe_nonempty(disabled_lists);

	let chosen_regional = "";
	if (target_regional != null) {
		let candidate = trim(as_string(target_regional));
		if (candidate == "" || !is_regional_community(candidate)) {
			let current_regional = "";
			for (let item in raw_active)
				if (is_regional_community(item)) {
					current_regional = item;
					break;
				}
			return {
				ok: false,
				error: "invalid_regional_target",
				message: "Invalid regional community list target",
				target: candidate,
				active: raw_active,
				disabled: raw_disabled,
				disabled_details: [],
				disabled_by: "",
				regional: current_regional,
				restored: []
			};
		}
		chosen_regional = candidate;
	}
	else {
		let found_regional = [];
		for (let item in raw_active)
			if (is_regional_community(item))
				push(found_regional, item);
		if (length(found_regional) == 1)
			chosen_regional = found_regional[0];
		else if (length(found_regional) > 1)
			chosen_regional = index(found_regional, "legiz_ru_bundle") >= 0
				? "legiz_ru_bundle"
				: found_regional[length(found_regional) - 1];
	}

	let included_set = {};
	if (chosen_regional != "")
		for (let item in bundle_included_lists(chosen_regional))
			included_set[item] = true;

	let candidates = [];
	let seen_cand = {};
	let push_cand = function(item) {
		if (item != "" && !seen_cand[item]) {
			seen_cand[item] = true;
			push(candidates, item);
		}
	};

	for (let item in raw_active)
		push_cand(item);
	if (chosen_regional != "")
		push_cand(chosen_regional);

	let active_regionals = [];
	for (let item in raw_active)
		if (is_regional_community(item))
			push(active_regionals, item);
	let same_regional = chosen_regional != "" && length(active_regionals) == 1 && active_regionals[0] == chosen_regional;

	let restored = [];
	let preserved_disabled_non_regional = [];
	let preserved_disabled_regional = [];
	for (let item in raw_disabled) {
		if (is_regional_community(item)) {
			if (same_regional && item != chosen_regional)
				push(preserved_disabled_regional, item);
			continue;
		}
		if (chosen_regional == "" || !included_set[item]) {
			if (!seen_cand[item])
				push(restored, item);
			push_cand(item);
		}
		else {
			push(preserved_disabled_non_regional, item);
		}
	}

	let final_active = [];
	let final_disabled = [];
	let disabled_details = [];
	let seen_active = {};
	let seen_disabled = {};

	let add_disabled = function(name, reason, by) {
		if (seen_disabled[name])
			return;
		seen_disabled[name] = true;
		push(final_disabled, name);
		push(disabled_details, { name, reason, by });
	};

	for (let item in candidates) {
		if (is_regional_community(item)) {
			if (item == chosen_regional) {
				if (!seen_active[item]) {
					seen_active[item] = true;
					push(final_active, item);
				}
			}
			else if (chosen_regional != "") {
				add_disabled(item, "regional_conflict", chosen_regional);
			}
		}
		else if (chosen_regional != "" && included_set[item]) {
			add_disabled(item, "included_in_bundle", chosen_regional);
		}
		else if (!seen_active[item]) {
			seen_active[item] = true;
			push(final_active, item);
		}
	}

	for (let item in preserved_disabled_regional)
		add_disabled(item, "regional_conflict", chosen_regional);
	for (let item in preserved_disabled_non_regional)
		add_disabled(item, "included_in_bundle", chosen_regional);

	return {
		ok: true,
		active: final_active,
		disabled: final_disabled,
		disabled_details,
		disabled_by: length(final_disabled) > 0 ? chosen_regional : "",
		regional: chosen_regional,
		restored
	};
}

function community_url(name) {
	name = as_string(name);
	if (!is_community(name))
		return null;
	if (name == "ads_hagezi_pro")
		return SRS_ADS_HAGEZI_PRO_URL;
	if (name == "supercell")
		return SRS_SUPERCELL_URL;
	if (name == "github")
		return SRS_GITHUB_URL;
	if (name == "legiz_ru_bundle")
		return SRS_LEGIZ_RU_BUNDLE_URL;
	if (name == "legiz_no_russia_hosts")
		return SRS_LEGIZ_NO_RUSSIA_HOSTS_URL;
	if (name == "legiz_rknasnblock")
		return SRS_LEGIZ_RKNASNBLOCK_URL;
	if (name == "legiz_discord_voice")
		return SRS_LEGIZ_DISCORD_VOICE_URL;
	return SRS_MAIN_URL + "/" + name + ".srs";
}

function community_metadata(name) {
	name = as_string(name);
	if (!is_community(name))
		return null;
	let meta = COMMUNITY_METADATA[name] || {};
	let kind = community_kind(name);
	return {
		name,
		label: meta.label || name,
		description: meta.description || "",
		kind,
		subnets_only: kind == "subnets",
		url: community_url(name)
	};
}

function hash12(value) {
	value = as_string(value);
	let first = 2166136261;
	let second = 16777619;

	for (let i = 0; i < length(value); i++) {
		let code = ord(substr(value, i, 1));
		first = (first * 33 + code) % 4294967296;
		second = (second * 131 + code) % 4294967296;
	}

	return sprintf("%06x%06x", first % 16777216, second % 16777216);
}

function file_extension(value) {
	let basename = as_string(value);
	let slash = rindex(basename, "/");
	if (slash >= 0)
		basename = substr(basename, slash + 1);

	let query = index(basename, "?");
	if (query >= 0)
		basename = substr(basename, 0, query);

	let fragment = index(basename, "#");
	if (fragment >= 0)
		basename = substr(basename, 0, fragment);

	let dot = rindex(basename, ".");
	return dot >= 0 ? lc(substr(basename, dot + 1)) : "";
}

function kind_from_reference_hint(reference) {
	reference = lc(as_string(reference));
	if (index(reference, "geosite") >= 0 || index(reference, "domain") >= 0 ||
		index(reference, "domains") >= 0 || index(reference, "adguard") >= 0 ||
		index(reference, "filter") >= 0)
		return "domains";
	if (index(reference, "geoip") >= 0 || index(reference, "subnet") >= 0 ||
		index(reference, "subnets") >= 0 || index(reference, "cidr") >= 0)
		return "subnets";
	return "unknown";
}

function remote_format(reference) {
	return file_extension(reference) == "json" ? "source" : "binary";
}

function module_exports() {
	return {
		is_community,
		community_kind,
		is_community_subnets_only,
		is_regional_community,
		regional_community_services,
		bundle_included_lists,
		reconcile_community_lists,
		community_url,
		community_metadata,
		hash12,
		file_extension,
		kind_from_reference_hint,
		remote_format
	};
}

if ((sourcepath(1) != null && sourcepath(1) != "") || ARGV[0] == null)
	return module_exports();

let mode = ARGV[0] || "";

if (mode == "file-extension")
	print(file_extension(ARGV[1]), "\n");
else if (mode == "is-community")
	exit(is_community(ARGV[1]) ? 0 : 1);
else if (mode == "is-community-subnets-only")
	exit(is_community_subnets_only(ARGV[1]) ? 0 : 1);
else if (mode == "community-kind")
	print(community_kind(ARGV[1]), "\n");
else if (mode == "community-url") {
	let url = community_url(ARGV[1]);
	if (url == null) {
		warn("Error: unknown community list: ", as_string(ARGV[1]), "\n");
		exit(1);
	}
	print(url, "\n");
}
else if (mode == "kind-from-reference-hint")
	print(kind_from_reference_hint(ARGV[1]), "\n");
else if (mode == "remote-format")
	print(remote_format(ARGV[1]), "\n");
else {
	warn("Usage: singbox/rulesets.uc <file-extension|is-community|is-community-subnets-only|community-kind|community-url|kind-from-reference-hint|remote-format> ...\n");
	exit(1);
}
