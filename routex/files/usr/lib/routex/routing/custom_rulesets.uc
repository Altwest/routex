#!/usr/bin/env ucode

let fs = require("fs");
let ip = require("core.ip");
let domain_config = require("config.domain");
let source_rulesets = require("routing.rulesets");

const MAX_CUSTOM_RULESET_BYTES = 8 * 1024 * 1024;
const MAX_LOGICAL_DEPTH = 16;
const MAX_FLATTENED_RULES = 200000;

function as_string(value) {
	return value == null ? "" : "" + value;
}

function valid_section_name(name) {
	name = as_string(name);
	return name != "" && match(name, /^[A-Za-z0-9_-]+$/) != null;
}

function has_control_chars(value) {
	let text = as_string(value);
	for (let i = 0; i < length(text); i++) {
		let c = ord(substr(text, i, 1));
		if (c < 32 || c == 127)
			return true;
	}
	return false;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_success(args) {
	return system(join(" ", map(args, shell_quote)) + " >/dev/null 2>&1") == 0;
}

function command_exists(bin) {
	bin = as_string(bin);
	return bin != "" && command_success([ "command", "-v", bin ]);
}

function detect_core_bin(override_bin) {
	if (as_string(override_bin) != "")
		return as_string(override_bin);
	let variant_file = getenv("SB_VARIANT_STATE_FILE") || "/etc/routex/sing-box-variant";
	let variant = trim(as_string(fs.readfile(variant_file) || ""));
	if (variant == "tachyon-core" && command_exists("tachyon-core"))
		return "tachyon-core";
	if (command_exists("sing-box"))
		return "sing-box";
	if (command_exists("tachyon-core"))
		return "tachyon-core";
	return "";
}

function url_is_valid(value) {
	let text = trim(as_string(value));
	if (text == "" || has_control_chars(text) || match(text, /[ \t\r\n]/))
		return false;
	let m = match(text, /^https?:\/\/([^\/?#]+)/);
	if (!m)
		return false;
	let authority = m[1];
	let at = rindex(authority, "@");
	let hostport = at >= 0 ? substr(authority, at + 1) : authority;
	let host = hostport;
	if (substr(hostport, 0, 1) == "[") {
		let close = index(hostport, "]");
		if (close <= 1)
			return false;
		host = substr(hostport, 1, close - 1);
	}
	else {
		let colon = index(hostport, ":");
		if (colon >= 0)
			host = substr(hostport, 0, colon);
	}
	return host != "" && match(host, /^[A-Za-z0-9._:-]+$/) != null;
}

function redact_url(value) {
	let text = trim(as_string(value));
	let m = match(text, /^(https?:\/\/)([^\/?#]+)(\/[^?#]*)?/);
	if (!m)
		return "<invalid-url>";
	let hostport = m[2];
	let at = rindex(hostport, "@");
	if (at >= 0)
		hostport = substr(hostport, at + 1);
	return m[1] + hostport + (m[3] || "");
}

function url_extension(value) {
	let clean = trim(as_string(value));
	let hash = index(clean, "#");
	if (hash >= 0)
		clean = substr(clean, 0, hash);
	let query = index(clean, "?");
	if (query >= 0)
		clean = substr(clean, 0, query);
	let slash = rindex(clean, "/");
	let base = slash >= 0 ? substr(clean, slash + 1) : clean;
	let dot = rindex(base, ".");
	return dot > 0 ? lc(substr(base, dot + 1)) : "";
}

function strip_utf8_bom(text) {
	text = as_string(text);
	if (length(text) >= 3 && ord(substr(text, 0, 1)) == 239 && ord(substr(text, 1, 1)) == 187 && ord(substr(text, 2, 1)) == 191)
		return substr(text, 3);
	return text;
}

function is_html_text(text) {
	let trimmed = trim(strip_utf8_bom(text));
	if (trimmed == "")
		return false;
	return substr(trimmed, 0, 1) == "<";
}

function classify_ip_cidr(value) {
	value = trim(as_string(value));
	if (value == "")
		return null;
	if (index(value, "/") >= 0)
		return ip.valid_ip_cidr(value) ? value : null;
	if (ip.valid_ipv4(value))
		return value + "/32";
	if (ip.valid_ipv6(value))
		return value + "/128";
	return null;
}

function dedupe_strings(items) {
	let result = [];
	let seen = {};
	for (let item in items || []) {
		item = as_string(item);
		if (item == "" || seen[item])
			continue;
		seen[item] = true;
		push(result, item);
	}
	return result;
}

function parse_plain_to_ruleset(text) {
	text = strip_utf8_bom(text);
	if (is_html_text(text))
		return { ok: false, reason: "html_response" };

	let domains = [];
	let suffixes = [];
	let keywords = [];
	let regexes = [];
	let cidrs = [];
	let non_comment = 0;
	let valid = 0;

	for (let raw_line in split(text, "\n")) {
		let line = trim(replace(as_string(raw_line), /\r/g, ""));
		if (line == "")
			continue;
		if (substr(line, 0, 1) == "#" || substr(line, 0, 2) == "//")
			continue;

		line = replace(line, /[ \t]+#.*$/, "");
		line = replace(line, /[ \t]+\/\/.*$/, "");
		line = trim(line);
		if (line == "")
			continue;

		non_comment++;

		let cidr = classify_ip_cidr(line);
		if (cidr != null) {
			push(cidrs, cidr);
			valid++;
			continue;
		}

		let low = lc(line);
		if (substr(low, 0, 5) == "full:") {
			let d = domain_config.suffix_to_ascii(trim(substr(line, 5)));
			if (d != null) {
				push(domains, d);
				valid++;
			}
			continue;
		}
		if (substr(low, 0, 7) == "domain:") {
			let body = trim(substr(line, 7));
			if (substr(body, 0, 1) == ".")
				body = substr(body, 1);
			let d = domain_config.suffix_to_ascii(body);
			if (d != null) {
				push(suffixes, d);
				valid++;
			}
			continue;
		}
		if (substr(low, 0, 8) == "keyword:") {
			let kw = domain_config.keyword_to_ascii(trim(substr(line, 8)));
			if (kw != null) {
				push(keywords, kw);
				valid++;
			}
			continue;
		}
		if (substr(low, 0, 6) == "regex:" || substr(low, 0, 7) == "regexp:") {
			let colon = index(line, ":");
			let re = domain_config.regex_to_ascii(trim(substr(line, colon + 1)));
			if (re != null) {
				push(regexes, re);
				valid++;
			}
			continue;
		}

		let body = line;
		if (substr(body, 0, 1) == ".")
			body = substr(body, 1);
		let d = domain_config.suffix_to_ascii(body);
		if (d != null) {
			push(suffixes, d);
			valid++;
		}
	}

	if (non_comment == 0 || valid == 0)
		return { ok: false, reason: "no_valid_entries" };

	let rules = [];
	let dom_rule = {};
	domains = dedupe_strings(domains);
	suffixes = dedupe_strings(suffixes);
	keywords = dedupe_strings(keywords);
	regexes = dedupe_strings(regexes);
	cidrs = dedupe_strings(cidrs);

	if (length(domains) > 0)
		dom_rule.domain = domains;
	if (length(suffixes) > 0)
		dom_rule.domain_suffix = suffixes;
	if (length(keywords) > 0)
		dom_rule.domain_keyword = keywords;
	if (length(regexes) > 0)
		dom_rule.domain_regex = regexes;
	if (length(keys(dom_rule)) > 0)
		push(rules, dom_rule);

	if (length(cidrs) > 0)
		push(rules, { ip_cidr: cidrs });

	return { ok: true, format: "plain", ruleset: { version: 3, rules } };
}

function parse_json_ruleset_text(text) {
	let parsed = null;
	try {
		parsed = json(strip_utf8_bom(text));
	}
	catch (e) {
		return { ok: false, reason: "invalid_json" };
	}
	if (type(parsed) != "object" || type(parsed.rules) != "array")
		return { ok: false, reason: "invalid_ruleset_schema" };
	return { ok: true, format: "json", ruleset: parsed };
}

function parse_raw_file(raw_path, url, core_bin) {
	let info = fs.lstat(raw_path);
	if (!info || info.type != "file" || info.size <= 0 || info.size > MAX_CUSTOM_RULESET_BYTES)
		return { ok: false, reason: "empty_or_oversized_or_symlink" };

	let raw = fs.readfile(raw_path);
	if (raw == null || raw == "")
		return { ok: false, reason: "read_failed" };

	let ext = url_extension(url);
	let is_srs_magic = length(raw) >= 3 && substr(raw, 0, 3) == "SRS";

	if (is_srs_magic || ext == "srs") {
		let bin = detect_core_bin(core_bin);
		if (bin == "")
			return { ok: false, reason: "srs_core_unavailable" };
		let tmp_json = raw_path + ".decompiled.json";
		let ok = command_success([ bin, "rule-set", "decompile", raw_path, "-o", tmp_json ]);
		if (!ok) {
			fs.unlink(tmp_json);
			return { ok: false, reason: "srs_decompile_failed" };
		}
		let json_text = fs.readfile(tmp_json);
		fs.unlink(tmp_json);
		if (json_text == null || json_text == "")
			return { ok: false, reason: "srs_decompile_empty" };
		let res = parse_json_ruleset_text(json_text);
		if (res.ok)
			res.format = "srs";
		return res;
	}

	if (is_html_text(raw))
		return { ok: false, reason: "html_response" };

	let trimmed = trim(strip_utf8_bom(raw));
	if (ext == "json" || substr(trimmed, 0, 1) == "{")
		return parse_json_ruleset_text(raw);

	return parse_plain_to_ruleset(raw);
}

function norm_str_array(value) {
	if (type(value) == "string") {
		let s = trim(value);
		return s != "" && !has_control_chars(s) ? [ s ] : [];
	}
	if (type(value) != "array")
		return [];
	let out = [];
	for (let item in value) {
		if (type(item) == "string") {
			let s = trim(item);
			if (s != "" && !has_control_chars(s))
				push(out, s);
		}
	}
	return dedupe_strings(out);
}

function norm_num_array(value) {
	if (type(value) == "int")
		return (value >= 1 && value <= 65535) ? [ value ] : [];
	if (type(value) != "array")
		return [];
	let out = [];
	for (let item in value)
		if (type(item) == "int" && item >= 1 && item <= 65535)
			push(out, item);
	return out;
}

function norm_port_range_array(value) {
	let raw = norm_str_array(value);
	let out = [];
	for (let item in raw) {
		let m = match(item, /^([0-9]*):([0-9]*)$/);
		if (!m)
			continue;
		let s_str = m[1];
		let e_str = m[2];
		if (s_str == "" && e_str == "")
			continue;
		let s = s_str == "" ? 1 : int(s_str, 10);
		let e = e_str == "" ? 65535 : int(e_str, 10);
		if (s < 1 || s > 65535 || e < 1 || e > 65535 || s > e)
			continue;
		push(out, item);
	}
	return dedupe_strings(out);
}

function has_unsupported_host_fields(rule) {
	for (let key in [ "process_name", "process_path", "process_path_regex", "package_name", "source_ip_cidr", "source_port", "source_port_range" ])
		if (rule[key] != null)
			return true;
	return false;
}

function flatten_or_rules(rules, out, depth) {
	depth = depth || 0;
	if (depth > MAX_LOGICAL_DEPTH || length(out) >= MAX_FLATTENED_RULES)
		return;
	for (let rule in rules || []) {
		if (length(out) >= MAX_FLATTENED_RULES)
			break;
		if (type(rule) != "object")
			continue;
		if (rule.invert === true)
			continue;
		if (rule.type == "logical") {
			if (rule.mode == "or" && type(rule.rules) == "array")
				flatten_or_rules(rule.rules, out, depth + 1);
			continue;
		}
		push(out, rule);
	}
}

function extract_split(parsed_ruleset, include_subnets) {
	let flat = [];
	flatten_or_rules(type(parsed_ruleset) == "object" ? parsed_ruleset.rules : [], flat);

	let domain_rules = [];
	let subnet_rules = [];

	for (let rule in flat) {
		if (has_unsupported_host_fields(rule))
			continue;

		// Pure domain rules (no network/port/port_range so safe for dns.rules on sing-box 1.14+)
		if (rule.network == null && rule.port == null && rule.port_range == null) {
			let dom = {};
			for (let k in [ "domain", "domain_suffix", "domain_keyword", "domain_regex" ]) {
				if (rule[k] != null) {
					let arr = norm_str_array(rule[k]);
					if (length(arr) > 0)
						dom[k] = arr;
				}
			}
			if (length(keys(dom)) > 0)
				push(domain_rules, dom);
		}

		// Subnet rules (never placed into dns.rules)
		if (include_subnets && rule.ip_cidr != null) {
			let raw_cidrs = norm_str_array(rule.ip_cidr);
			let valid_cidrs = [];
			for (let c in raw_cidrs) {
				let normalized = classify_ip_cidr(c);
				if (normalized != null)
					push(valid_cidrs, normalized);
			}
			valid_cidrs = dedupe_strings(valid_cidrs);
			if (length(valid_cidrs) > 0) {
				let sub = { ip_cidr: valid_cidrs };
				if (rule.network != null) {
					let net = norm_str_array(rule.network);
					if (length(net) > 0)
						sub.network = net;
				}
				if (rule.port != null) {
					let ports = norm_num_array(rule.port);
					if (length(ports) > 0)
						sub.port = ports;
				}
				if (rule.port_range != null) {
					let ranges = norm_port_range_array(rule.port_range);
					if (length(ranges) > 0)
						sub.port_range = ranges;
				}
				push(subnet_rules, sub);
			}
		}
	}

	return { domain_rules, subnet_rules };
}

function validate_source_json_file(path, core_bin) {
	let data = fs.readfile(path);
	if (data == null || data == "")
		return { ok: false, core_checked: false, reason: "empty_file" };

	let parsed = null;
	try {
		parsed = json(data);
	}
	catch (e) {
		return { ok: false, core_checked: false, reason: "invalid_json" };
	}

	if (type(parsed) != "object" || parsed.version != 3 || type(parsed.rules) != "array")
		return { ok: false, core_checked: false, reason: "invalid_schema" };

	for (let r in parsed.rules) {
		if (type(r) != "object" || length(keys(r)) == 0)
			return { ok: false, core_checked: false, reason: "empty_rule" };
	}

	let bin = detect_core_bin(core_bin);
	if (bin != "") {
		if (!command_success([ bin, "rule-set", "match", "-f", "source", path, "routex-probe.invalid" ]))
			return { ok: false, core_checked: true, reason: "core_match_failed" };
		return { ok: true, core_checked: true };
	}

	return { ok: true, core_checked: false };
}

function ensure_parent_dir(path) {
	let slash = rindex(path, "/");
	if (slash <= 0)
		return true;
	return command_success([ "mkdir", "-p", substr(path, 0, slash) ]);
}

let write_seq = 0;

function stage_atomic_ruleset(rules_array, target_path, core_bin) {
	let existing = fs.lstat(target_path);
	if (existing && existing.type == "link")
		return { ok: false, reason: "symlink_target_refused" };

	if (!ensure_parent_dir(target_path))
		return { ok: false, reason: "mkdir_failed" };

	let stamp = clock();
	write_seq++;
	let tmp_path = sprintf("%s.tmp.%d.%d.%d", target_path, stamp[0], stamp[1], write_seq);
	let payload = sprintf("%J\n", { version: 3, rules: rules_array || [] });
	let fh = fs.open(tmp_path, "wex", 384);
	if (!fh)
		return { ok: false, reason: "write_failed" };
	let written = fh.write(payload);
	let closed = fh.close();
	if (written != length(payload) || !closed) {
		fs.unlink(tmp_path);
		return { ok: false, reason: "write_failed" };
	}

	let validation = validate_source_json_file(tmp_path, core_bin);
	if (!validation.ok) {
		fs.unlink(tmp_path);
		return validation;
	}

	return {
		ok: true,
		tmp_path,
		target_path,
		core_checked: validation.core_checked
	};
}

function write_atomic_ruleset(rules_array, target_path, core_bin) {
	let staged = stage_atomic_ruleset(rules_array, target_path, core_bin);
	if (!staged.ok)
		return staged;

	if (!fs.rename(staged.tmp_path, staged.target_path)) {
		fs.unlink(staged.tmp_path);
		return { ok: false, reason: "rename_failed" };
	}

	return { ok: true, core_checked: staged.core_checked };
}

function publish_ruleset_pair(items, core_bin) {
	let staged = [];
	let core_checked = false;

	for (let item in items || []) {
		let res = stage_atomic_ruleset(item.rules, item.path, core_bin);
		if (!res.ok) {
			for (let s in staged)
				fs.unlink(s.tmp_path);
			return { ok: false, published: false, kept_previous: true, reason: res.reason, core_checked };
		}
		if (res.core_checked)
			core_checked = true;
		push(staged, res);
	}

	let backups = [];
	if (length(staged) > 1) {
		for (let s in staged) {
			let info = fs.lstat(s.target_path);
			if (info && info.type == "file") {
				let prev = fs.readfile(s.target_path);
				if (prev == null) {
					for (let st in staged)
						fs.unlink(st.tmp_path);
					for (let b in backups)
						if (b.bak_path != null)
							fs.unlink(b.bak_path);
					return { ok: false, published: false, kept_previous: true, reason: "backup_read_failed", core_checked };
				}
				let stamp = clock();
				write_seq++;
				let bak_path = sprintf("%s.bak.%d.%d.%d", s.target_path, stamp[0], stamp[1], write_seq);
				let bfh = fs.open(bak_path, "wex", 384);
				if (!bfh || bfh.write(prev) != length(prev) || !bfh.close()) {
					if (bfh)
						bfh.close();
					fs.unlink(bak_path);
					for (let st in staged)
						fs.unlink(st.tmp_path);
					for (let b in backups)
						if (b.bak_path != null)
							fs.unlink(b.bak_path);
					return { ok: false, published: false, kept_previous: true, reason: "backup_write_failed", core_checked };
				}
				push(backups, { target_path: s.target_path, had_previous: true, bak_path });
			}
			else {
				push(backups, { target_path: s.target_path, had_previous: false, bak_path: null });
			}
		}
	}

	let committed = 0;
	let rename_ok = true;
	for (let i = 0; i < length(staged); i++) {
		if (!fs.rename(staged[i].tmp_path, staged[i].target_path)) {
			rename_ok = false;
			break;
		}
		committed++;
	}

	if (!rename_ok) {
		for (let i = committed; i < length(staged); i++)
			fs.unlink(staged[i].tmp_path);
		for (let j = committed - 1; j >= 0; j--) {
			if (j < length(backups) && backups[j].had_previous && backups[j].bak_path != null)
				fs.rename(backups[j].bak_path, backups[j].target_path);
			else
				fs.unlink(staged[j].target_path);
		}
		for (let b in backups)
			if (b.bak_path != null)
				fs.unlink(b.bak_path);
		return { ok: false, published: false, kept_previous: true, reason: "rename_failed", core_checked };
	}

	for (let b in backups)
		if (b.bak_path != null)
			fs.unlink(b.bak_path);

	return { ok: true, published: true, kept_previous: false, core_checked };
}

function domains_ruleset_tag(section_name) {
	return source_rulesets.ruleset_tag(section_name, "custom", "domains");
}

function subnets_ruleset_tag(section_name) {
	return source_rulesets.ruleset_tag(section_name, "custom", "subnets");
}

function domains_ruleset_path(section_name, folder) {
	folder = as_string(folder) != "" ? as_string(folder) : (getenv("TMP_RULESET_FOLDER") || "/tmp/sing-box/rulesets");
	return folder + "/" + domains_ruleset_tag(section_name) + ".json";
}

function subnets_ruleset_path(section_name, folder) {
	folder = as_string(folder) != "" ? as_string(folder) : (getenv("TMP_RULESET_FOLDER") || "/tmp/sing-box/rulesets");
	return folder + "/" + subnets_ruleset_tag(section_name) + ".json";
}

function import_for_section(section_name, urls, options) {
	if (!valid_section_name(section_name))
		return { ok: false, attempted: 0, succeeded: 0, failed: 1, kept_previous: true, reason: "invalid_section_name" };
	options = type(options) == "object" ? options : {};
	let folder = as_string(options.ruleset_folder) != "" ? as_string(options.ruleset_folder) : (getenv("TMP_RULESET_FOLDER") || "/tmp/sing-box/rulesets");
	let include_subnets = options.include_subnets !== false;
	let core_bin = as_string(options.core_bin || "");
	let log_fn = type(options.log_fn) == "function" ? options.log_fn : function() {};
	let download_fn = options.download_fn;

	let domains_path = domains_ruleset_path(section_name, folder);
	let subnets_path = subnets_ruleset_path(section_name, folder);

	let merged_domains = [];
	let merged_subnets = [];
	let attempted = 0;
	let succeeded = 0;
	let failed = 0;
	let formats = [];
	let errors = [];

	let work_dir = sprintf("/tmp/routex-custom-rs-%d-%d", clock()[0], clock()[1]);
	command_success([ "mkdir", "-p", work_dir ]);
	command_success([ "chmod", "700", work_dir ]);

	for (let raw_url in urls || []) {
		let url = trim(as_string(raw_url));
		if (url == "")
			continue;

		if (!url_is_valid(url)) {
			log_fn("Skipping invalid custom rule-set URL in section '" + section_name + "': " + redact_url(url), "warn");
			failed++;
			push(errors, { url: redact_url(url), reason: "invalid_url" });
			continue;
		}

		attempted++;
		let raw_file = work_dir + "/raw-" + attempted;
		let dl_ok = type(download_fn) == "function" && download_fn(url, raw_file);
		if (!dl_ok) {
			log_fn("Failed to download custom rule-set for section '" + section_name + "': " + redact_url(url), "warn");
			fs.unlink(raw_file);
			failed++;
			push(errors, { url: redact_url(url), reason: "download_failed" });
			continue;
		}

		let parsed = parse_raw_file(raw_file, url, core_bin);
		fs.unlink(raw_file);
		if (!parsed.ok) {
			log_fn("Failed to parse custom rule-set for section '" + section_name + "' (" + parsed.reason + "): " + redact_url(url), "warn");
			failed++;
			push(errors, { url: redact_url(url), reason: parsed.reason });
			continue;
		}

		let split_res = extract_split(parsed.ruleset, include_subnets);
		for (let r in split_res.domain_rules)
			push(merged_domains, r);
		for (let r in split_res.subnet_rules)
			push(merged_subnets, r);
		push(formats, parsed.format);
		succeeded++;
	}

	command_success([ "rm", "-rf", work_dir ]);

	if (attempted == 0) {
		return {
			ok: failed == 0,
			attempted: 0,
			succeeded: 0,
			failed,
			kept_previous: true,
			domains_path,
			subnets_path,
			errors
		};
	}

	if (succeeded == 0) {
		log_fn("All custom rule-set URLs failed for section '" + section_name + "'; preserving previous rule-set files", "warn");
		return {
			ok: false,
			attempted,
			succeeded: 0,
			failed,
			kept_previous: true,
			domains_path,
			subnets_path,
			errors
		};
	}

	let targets = [ { rules: merged_domains, path: domains_path } ];
	if (include_subnets)
		push(targets, { rules: merged_subnets, path: subnets_path });

	let pub = publish_ruleset_pair(targets, core_bin);
	if (!pub.ok) {
		log_fn("Failed to publish custom rule-set files for section '" + section_name + "' (" + as_string(pub.reason) + "); preserving previous files", "warn");
		return {
			ok: false,
			published: false,
			attempted,
			succeeded,
			failed,
			kept_previous: true,
			reason: pub.reason,
			domains_path,
			subnets_path,
			domains_count: length(merged_domains),
			subnets_count: length(merged_subnets),
			core_checked: pub.core_checked,
			formats,
			errors
		};
	}

	return {
		ok: failed == 0,
		published: true,
		attempted,
		succeeded,
		failed,
		kept_previous: false,
		domains_path,
		subnets_path,
		domains_count: length(merged_domains),
		subnets_count: length(merged_subnets),
		core_checked: pub.core_checked,
		formats,
		errors
	};
}

return {
	url_is_valid,
	redact_url,
	url_extension,
	is_html_text,
	classify_ip_cidr,
	parse_plain_to_ruleset,
	parse_json_ruleset_text,
	parse_raw_file,
	extract_split,
	validate_source_json_file,
	write_atomic_ruleset,
	publish_ruleset_pair,
	domains_ruleset_tag,
	subnets_ruleset_tag,
	domains_ruleset_path,
	subnets_ruleset_path,
	import_for_section
};
