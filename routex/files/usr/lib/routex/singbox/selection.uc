#!/usr/bin/env ucode
// Shared by runtime generation and the read-only cached preview.
let common = require("core.common");
let runtime_urltest = require("singbox.urltest");
let as_string = common.as_string;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;
function supported_urltest_filter_mode(mode) {
	return mode == "include" || mode == "exclude" || mode == "mixed";
}
function array_contains(values, needle) {
	for (let value in array_or_empty(values)) {
		if (value == needle)
			return true;
	}
	return false;
}

function unique_string_array(values) {
	let result = [];
	let seen = {};
	for (let value in array_or_empty(values)) {
		value = as_string(value);
		if (value == "" || seen[value])
			continue;
		seen[value] = true;
		push(result, value);
	}
	return result;
}

function object_keys_set(values) {
	let result = {};
	for (let value in array_or_empty(values))
		result[value] = true;
	return result;
}

function tag_display_name(tag, names) {
	let name = as_string(object_or_empty(names)[tag] || "");
	return name != "" ? name : tag;
}

function regex_match_set(tags, names, regexes) {
	return object_keys_set(runtime_urltest.regex_matching_tag_array(tags, names, regexes));
}

function tag_name_filter_matches(tag, names, name_filter, regex_set) {
	let name = tag_display_name(tag, names);
	return array_contains(name_filter, name) || regex_set[tag];
}

function tag_country_filter_matches(tag, countries, country_filter) {
	let country = uc(as_string(object_or_empty(countries)[tag] || ""));
	return country != "" && array_contains(country_filter, country);
}

function tag_attribute_filter_matches(tag, metadata, selected_values) {
	selected_values = array_or_empty(selected_values);
	if (length(selected_values) == 0)
		return true;

	let value = lc(as_string(object_or_empty(metadata)[tag] || ""));
	if (value == "")
		return false;
	for (let selected in selected_values)
		if (lc(as_string(selected)) == value)
			return true;
	return false;
}

function proxy_parameter_filter_matches_all(tag, metadata, protocols, transports, securities) {
	metadata = object_or_empty(metadata);
	return tag_attribute_filter_matches(tag, metadata.protocols, protocols) &&
		tag_attribute_filter_matches(tag, metadata.transports, transports) &&
		tag_attribute_filter_matches(tag, metadata.securities, securities);
}

function proxy_parameter_filter_matches_any(tag, metadata, protocols, transports, securities) {
	metadata = object_or_empty(metadata);
	return (length(array_or_empty(protocols)) > 0 &&
			tag_attribute_filter_matches(tag, metadata.protocols, protocols)) ||
		(length(array_or_empty(transports)) > 0 &&
			tag_attribute_filter_matches(tag, metadata.transports, transports)) ||
		(length(array_or_empty(securities)) > 0 &&
			tag_attribute_filter_matches(tag, metadata.securities, securities));
}

function name_or_country_filter_configured(name_filter, regexes, country_filter) {
	return length(array_or_empty(name_filter)) > 0 ||
		length(array_or_empty(regexes)) > 0 ||
		length(array_or_empty(country_filter)) > 0;
}

function urltest_all_candidate_outbounds(urltest_candidate_tags) {
	return unique_string_array(urltest_candidate_tags);
}

function urltest_matching_candidate_outbounds(urltest_candidate_tags, names, countries, name_filter, regexes, country_filter,
	metadata, proxy_parameters_enabled, proxy_parameters_operator, protocols, transports, securities, additional_matches) {
	names = object_or_empty(names);
	countries = object_or_empty(countries);
	country_filter = runtime_urltest.normalized_country_list(country_filter);

	let regex_set = regex_match_set(urltest_candidate_tags, names, regexes);
	let base_filter_configured = name_or_country_filter_configured(name_filter, regexes, country_filter);
	let additional_set = object_keys_set(additional_matches);
	let result = [];

	for (let tag in array_or_empty(urltest_candidate_tags)) {
		let base_matches = tag_name_filter_matches(tag, names, name_filter, regex_set) ||
			tag_country_filter_matches(tag, countries, country_filter);
		let matches = additional_set[tag] || base_matches;
		if (proxy_parameters_enabled && proxy_parameters_operator == "or") {
			matches = additional_set[tag] || base_matches || proxy_parameter_filter_matches_any(
				tag, metadata, protocols, transports, securities
			);
		}
		else if (proxy_parameters_enabled) {
			if (!base_filter_configured)
				base_matches = true;
			matches = additional_set[tag] ||
				(base_matches && proxy_parameter_filter_matches_all(
					tag, metadata, protocols, transports, securities
				));
		}

		if (matches)
			push(result, tag);
	}

	return unique_string_array(result);
}

function urltest_exclude_outbounds(all_outbounds, excluded_outbounds) {
	let excluded = object_keys_set(excluded_outbounds);
	let result = [];
	for (let tag in array_or_empty(all_outbounds)) {
		if (!excluded[tag])
			push(result, tag);
	}
	return result;
}

function filter_candidate_outbounds(filter_mode, urltest_candidate_tags, names, countries, metadata,
	include_names, include_regex, include_countries,
	include_proxy_parameters, include_protocols, include_transports, include_securities,
	exclude_names, exclude_regex, exclude_countries,
	exclude_proxy_parameters, exclude_protocols, exclude_transports, exclude_securities,
	include_additional_matches, exclude_additional_matches) {
	let all_outbounds = urltest_all_candidate_outbounds(urltest_candidate_tags);
	if (filter_mode == "" || filter_mode == "disabled")
		return all_outbounds;
	if (!supported_urltest_filter_mode(filter_mode))
		return all_outbounds;

	let include_outbounds = urltest_matching_candidate_outbounds(
		urltest_candidate_tags,
		names,
		countries,
		include_names,
		include_regex,
		include_countries,
		metadata,
		include_proxy_parameters,
		"and",
		include_protocols,
		include_transports,
		include_securities,
		include_additional_matches
	);
	let exclude_outbounds = urltest_matching_candidate_outbounds(
		urltest_candidate_tags,
		names,
		countries,
		exclude_names,
		exclude_regex,
		exclude_countries,
		metadata,
		exclude_proxy_parameters,
		"or",
		exclude_protocols,
		exclude_transports,
		exclude_securities,
		exclude_additional_matches
	);

	if (filter_mode == "include")
		return include_outbounds;
	if (filter_mode == "exclude")
		return urltest_exclude_outbounds(all_outbounds, exclude_outbounds);
	if (filter_mode == "mixed")
		return urltest_exclude_outbounds(include_outbounds, exclude_outbounds);
	return all_outbounds;
}

function catalog_list_value(value) {
	if (type(value) == "array") {
		let res = [];
		for (let v in value) {
			let s = trim(as_string(v));
			if (s != "")
				push(res, s);
		}
		return res;
	}
	let s = trim(as_string(value));
	return s != "" ? [ s ] : [];
}

function catalog_format_display_name(raw_name, node_prefix) {
	raw_name = as_string(raw_name);
	let prefix = trim(as_string(node_prefix));
	if (prefix == "")
		return raw_name;
	if (substr(raw_name, 0, length(prefix) + 1) == (prefix + " "))
		return raw_name;
	return prefix + " " + raw_name;
}

function catalog_match_names_or_regex(tags, raw_names, display_names, name_filter, regexes) {
	let matched = {};
	let name_list = catalog_list_value(name_filter);
	let regex_list = catalog_list_value(regexes);
	if (length(name_list) > 0) {
		for (let tag in array_or_empty(tags)) {
			let rn = as_string(raw_names[tag] || "");
			let dn = as_string(display_names[tag] || "");
			if (array_contains(name_list, dn) || array_contains(name_list, rn))
				matched[tag] = true;
		}
	}
	if (length(regex_list) > 0) {
		for (let tag in runtime_urltest.regex_matching_tag_array(tags, display_names, regex_list))
			matched[tag] = true;
		for (let tag in runtime_urltest.regex_matching_tag_array(tags, raw_names, regex_list))
			matched[tag] = true;
	}
	return matched;
}

function prepare_catalog_subscription_index(outbounds, node_prefix) {
	let keys_list = [];
	let raw_names = {};
	let display_names = {};
	let protocols_map = {};
	let transports_map = {};
	let securities_map = {};
	let by_key = {};
	let nodes = [];
	let proto_seen = {};
	let protocols_list = [];

	for (let i = 0; i < length(array_or_empty(outbounds)); i++) {
		let ob = outbounds[i];
		if (type(ob) != "object")
			continue;
		let key = "n" + i;
		let raw_name = as_string(ob.remark || ob.tag || ("server-" + (i + 1)));
		let disp_name = catalog_format_display_name(raw_name, node_prefix);
		let proto = lc(as_string(ob.type || ""));
		let tr = lc(as_string(object_or_empty(ob.transport).type || ""));
		if (tr == "" || tr == "raw") tr = "tcp";
		else if (tr == "h2") tr = "http";
		let tls = type(ob.tls) == "object" ? ob.tls : null;
		let sec = "none";
		if (tls != null && tls.enabled !== false) {
			let reality = type(tls.reality) == "object" ? tls.reality : null;
			sec = reality != null && reality.enabled !== false ? "reality" : "tls";
		}

		push(keys_list, key);
		raw_names[key] = raw_name;
		display_names[key] = disp_name;
		protocols_map[key] = proto;
		transports_map[key] = tr;
		securities_map[key] = sec;
		by_key[key] = ob;
		if (proto != "" && !proto_seen[proto]) {
			proto_seen[proto] = true;
			push(protocols_list, proto);
		}
		push(nodes, {
			key,
			tag: as_string(ob.tag || raw_name),
			raw_name,
			display_name: disp_name,
			protocol: proto
		});
	}
	sort(protocols_list);

	let countries = runtime_urltest.countries_from_flag_names(raw_names);
	for (let n in nodes)
		n.country = as_string(countries[n.key] || "");

	return {
		keys_list,
		raw_names,
		display_names,
		protocols_map,
		transports_map,
		securities_map,
		by_key,
		nodes,
		protocols_list,
		countries
	};
}

// Single source of truth for catalog subscription filtering shared by:
// - filter preview & catalog inspect (subscription/cache.uc)
// - filter probe modal (catalog.js via inspect keys)
// - runtime sing-box config generation (singbox/generator.uc)
function filter_catalog_subscription_outbounds(outbounds, filter_obj, node_prefix, prepared) {
	let idx = type(prepared) == "object" ? prepared : prepare_catalog_subscription_index(outbounds, node_prefix);
	let keys_list = idx.keys_list;
	let raw_names = idx.raw_names;
	let display_names = idx.display_names;
	let protocols_map = idx.protocols_map;
	let transports_map = idx.transports_map;
	let securities_map = idx.securities_map;
	let by_key = idx.by_key;
	let nodes = idx.nodes;
	let protocols_list = idx.protocols_list;
	let countries = idx.countries;

	if (type(filter_obj) != "object") {
		let all_names = map(nodes, n => n.display_name);
		let kept_all = map(keys_list, k => by_key[k]);
		return {
			total: length(nodes),
			matched_count: length(all_names),
			matched: all_names,
			matched_keys: keys_list,
			kept_outbounds: kept_all,
			nodes,
			protocols: protocols_list
		};
	}

	let mode = as_string(filter_obj.filter_mode || "disabled");
	if (mode == "" || mode == "disabled") {
		let all_names = map(nodes, n => n.display_name);
		let kept_all = map(keys_list, k => by_key[k]);
		return {
			total: length(nodes),
			matched_count: length(all_names),
			matched: all_names,
			matched_keys: keys_list,
			kept_outbounds: kept_all,
			nodes,
			protocols: protocols_list
		};
	}

	let detect = as_string(filter_obj.detect_server_country || "flag_emoji");
	let eff_countries = detect != "disabled" ? countries : {};
	let metadata = {
		protocols: protocols_map,
		transports: transports_map,
		securities: securities_map
	};

	let inc_out = catalog_list_value(filter_obj.include_outbounds);
	let inc_rx = catalog_list_value(filter_obj.include_regex);
	let inc_cc = catalog_list_value(filter_obj.include_countries);
	let inc_proto = catalog_list_value(filter_obj.include_protocols);
	let inc_tr = catalog_list_value(filter_obj.include_transports);
	let inc_sec = catalog_list_value(filter_obj.include_securities);
	let inc_params = (length(inc_proto) > 0 || length(inc_tr) > 0 || length(inc_sec) > 0);

	let exc_out = catalog_list_value(filter_obj.exclude_outbounds);
	let exc_rx = catalog_list_value(filter_obj.exclude_regex);
	let exc_cc = catalog_list_value(filter_obj.exclude_countries);
	let exc_proto = catalog_list_value(filter_obj.exclude_protocols);
	let exc_tr = catalog_list_value(filter_obj.exclude_transports);
	let exc_sec = catalog_list_value(filter_obj.exclude_securities);
	let exc_params = (length(exc_proto) > 0 || length(exc_tr) > 0 || length(exc_sec) > 0);

	// Match names and regexes against both raw_name and display_name so renaming
	// a subscription display name never breaks existing filters.
	let inc_name_rx = catalog_match_names_or_regex(keys_list, raw_names, display_names, inc_out, inc_rx);
	let exc_name_rx = catalog_match_names_or_regex(keys_list, raw_names, display_names, exc_out, exc_rx);
	let inc_cc_norm = runtime_urltest.normalized_country_list(inc_cc);
	let exc_cc_norm = runtime_urltest.normalized_country_list(exc_cc);
	let inc_base_configured = length(inc_out) > 0 || length(inc_rx) > 0 || length(inc_cc_norm) > 0;

	let include_set = {};
	let exclude_set = {};
	for (let k in keys_list) {
		let inc_base = !!inc_name_rx[k] || tag_country_filter_matches(k, eff_countries, inc_cc_norm);
		let inc_match = inc_base;
		if (inc_params) {
			if (!inc_base_configured)
				inc_base = true;
			inc_match = inc_base && proxy_parameter_filter_matches_all(k, metadata, inc_proto, inc_tr, inc_sec);
		}
		if (inc_match)
			include_set[k] = true;

		let exc_base = !!exc_name_rx[k] || tag_country_filter_matches(k, eff_countries, exc_cc_norm);
		let exc_match = exc_base;
		if (exc_params) {
			exc_match = exc_base || proxy_parameter_filter_matches_any(k, metadata, exc_proto, exc_tr, exc_sec);
		}
		if (exc_match)
			exclude_set[k] = true;
	}

	let kept_keys = [];
	for (let k in keys_list) {
		let keep = false;
		if (mode == "include")
			keep = !!include_set[k];
		else if (mode == "exclude")
			keep = !exclude_set[k];
		else if (mode == "mixed")
			keep = !!include_set[k] && !exclude_set[k];
		else
			keep = true;
		if (keep)
			push(kept_keys, k);
	}

	let matched = map(kept_keys, k => as_string(display_names[k] || k));
	let kept_outbounds = map(kept_keys, k => by_key[k]);
	return {
		total: length(nodes),
		matched_count: length(matched),
		matched,
		matched_keys: kept_keys,
		kept_outbounds,
		nodes,
		protocols: protocols_list
	};
}

return {
	filter_candidate_outbounds,
	prepare_catalog_subscription_index,
	filter_catalog_subscription_outbounds,
	catalog_format_display_name,
	unique_string_array,
	array_contains
};
