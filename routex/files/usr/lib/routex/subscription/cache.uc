#!/usr/bin/env ucode

let fs = require("fs");
let common = require("core.common");
let uci_core = require("core.uci");
let connections = require("config.connections");
let subscription_share_link = require("subscription.share_link");
let subscription_io = require("subscription.io");
let subscription_bundle = require("subscription.bundle");
let worker_owner = require("service.worker_owner");
let subscription_worker_scratch = "";

const CONFIG_NAME = getenv("ROUTEX_CONFIG_NAME") || "routex";
const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const TMP_SING_BOX_FOLDER = getenv("TMP_SING_BOX_FOLDER") || "/tmp/sing-box";
const TMP_RULESET_FOLDER = getenv("TMP_RULESET_FOLDER") || TMP_SING_BOX_FOLDER + "/rulesets";
const TMP_SUBSCRIPTION_FOLDER = getenv("TMP_SUBSCRIPTION_FOLDER") || TMP_SING_BOX_FOLDER + "/subscriptions";
const ROUTEX_RUNTIME_STATE_DIR = getenv("ROUTEX_RUNTIME_STATE_DIR") || "/var/run/routex";
const ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR = getenv("ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/subscription-update";
const ROUTEX_SUBSCRIPTION_LINKS_DIR = getenv("ROUTEX_SUBSCRIPTION_LINKS_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/subscription-links";
const ROUTEX_SUBSCRIPTION_METADATA_DIR = getenv("ROUTEX_SUBSCRIPTION_METADATA_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/subscription-metadata";
const ROUTEX_OUTBOUND_METADATA_DIR = getenv("ROUTEX_OUTBOUND_METADATA_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/outbound-metadata";
const ROUTEX_SECTION_CACHE_DIR = getenv("ROUTEX_SECTION_CACHE_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/section-cache";
const ROUTEX_RUNTIME_CACHE_FORMAT_FILE = getenv("ROUTEX_RUNTIME_CACHE_FORMAT_FILE") || ROUTEX_RUNTIME_STATE_DIR + "/cache-format";
const ROUTEX_RUNTIME_CACHE_FORMAT = getenv("ROUTEX_RUNTIME_CACHE_FORMAT") || "8";
const ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR = getenv("ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR") || "/etc/routex/subscription-cache";
const ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE = getenv("ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE") || ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR + "/cache-format";
const ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT = getenv("ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT") || "7";
const ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE = getenv("ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE") || ROUTEX_RUNTIME_STATE_DIR + "/subscription-bootstrap-retry.pid";
const ROUTEX_SUBSCRIPTION_UPDATE_LOCK_DIR = getenv("ROUTEX_SUBSCRIPTION_UPDATE_LOCK_DIR") || ROUTEX_RUNTIME_STATE_DIR + "/subscription-update.lock";
const ROUTEX_PENDING_RELOAD_FILE = getenv("ROUTEX_PENDING_RELOAD_FILE") || ROUTEX_RUNTIME_STATE_DIR + "/reload.pending";
const ROUTEX_SERVICE_INIT = getenv("ROUTEX_SERVICE_INIT") || "/etc/init.d/routex";
const SB_SERVICE_MIXED_INBOUND_ADDRESS = getenv("SB_SERVICE_MIXED_INBOUND_ADDRESS") || "127.0.0.1";
const SB_SERVICE_MIXED_INBOUND_PORT = getenv("SB_SERVICE_MIXED_INBOUND_PORT") || "4534";
const SB_VARIANT_STATE_FILE = getenv("SB_VARIANT_STATE_FILE") || "/etc/routex/sing-box-variant";
const SB_VERSION_STATE_FILE = getenv("SB_VERSION_STATE_FILE") || "/etc/routex/sing-box-version";
const ZAPRET_PROVIDER_NFQWS_BIN = getenv("ZAPRET_PROVIDER_NFQWS_BIN") || "/opt/zapret/nfq/nfqws";
const ZAPRET2_PROVIDER_NFQWS2_BIN = getenv("ZAPRET2_PROVIDER_NFQWS2_BIN") || "/opt/zapret2/nfq2/nfqws2";
const BYEDPI_BIN = getenv("BYEDPI_BIN") || "/usr/bin/ciadpi";

function as_string(value) {
	return value == null ? "" : "" + value;
}

function read_stdin() {
	let data = fs.readfile("/dev/stdin");
	return data == null ? "" : data;
}

function read_json(path) {
	if (path == null || path == "" || path == "-")
		return null;

	let data = subscription_io.read_file(path, subscription_io.CACHE_LIMIT);
	if (data == null)
		return null;

	try {
		return json(data);
	}
	catch (e) {
		return null;
	}
}

function write_file(path, value) {
	return subscription_io.write_file(as_string(path), as_string(value));
}

function write_json(path, value) {
	return write_file(path, sprintf("%J", value) + "\n");
}

function write_stdout_json(value) {
	print(sprintf("%J", value), "\n");
}

function file_first_line(path) {
	let data = fs.readfile(path);
	if (data == null)
		exit(1);

	let newline = index(data, "\n");
	print(newline >= 0 ? substr(data, 0, newline) : data, "\n");
}

function file_first_line_value(path) {
	let data = fs.readfile(path);
	if (data == null)
		return "";

	let newline = index(data, "\n");
	return newline >= 0 ? substr(data, 0, newline) : data;
}

function file_has_exact_line(path, needle) {
	let data = fs.readfile(path);
	if (data == null)
		return false;

	needle = as_string(needle);
	for (let line in split(data, "\n"))
		if (as_string(line) == needle)
			return true;

	return false;
}

function whitespace_values(value) {
	let result = [];
	for (let item in split(trim(as_string(value)), /[ \t\r\n]+/))
		if (item != "")
			push(result, item);
	return result;
}

function state_list_contains(list, value) {
	value = as_string(value);
	if (value == "")
		return false;

	for (let item in whitespace_values(list))
		if (item == value)
			return true;

	return false;
}

function append_state_list_once(list, value) {
	list = trim(as_string(list));
	value = as_string(value);

	if (value == "" || state_list_contains(list, value)) {
		print(list, "\n");
		return;
	}

	print(list, list != "" ? " " : "", value, "\n");
}

function object_or_empty(value) {
	return type(value) == "object" ? value : {};
}

function option(section, key, fallback) {
	if (fallback == null)
		fallback = "";

	let value = object_or_empty(section)[key];
	if (value == null)
		return fallback;
	if (type(value) == "array")
		return join(" ", value);
	return as_string(value);
}

function bool_value(value, fallback) {
	if (value == null)
		return !!fallback;

	value = lc(as_string(value));
	return value == "1" || value == "true" || value == "yes" || value == "on";
}

function bool_option(section, key, fallback) {
	return bool_value(object_or_empty(section)[key], fallback);
}

function unsigned_number(value) {
	value = as_string(value);
	if (value == "" || match(value, /[^0-9]/) != null)
		return null;
	return int(value);
}

function duration_to_seconds_value(value) {
	let rest = as_string(value);
	if (rest == "")
		return null;

	let total = 0.0;
	let multipliers = {
		ns: 0.000000001,
		us: 0.000001,
		ms: 0.001,
		s: 1,
		m: 60,
		h: 3600,
		d: 86400
	};

	while (rest != "") {
		let matched = match(rest, /^([0-9]+(\.[0-9]+)?)(ns|us|ms|s|m|h|d)/);
		if (!matched)
			return null;

		let token = as_string(matched[0]);
		let amount = matched[1] * 1;
		let unit = matched[3];
		total = total + amount * multipliers[unit];
		rest = substr(rest, length(token));
	}

	if (total <= 0)
		return null;

	return int(total + 0.5);
}

function update_due_status(now_value, last_run_value, interval_value) {
	let now = unsigned_number(now_value);
	let interval = unsigned_number(interval_value);

	if (now == null || interval == null || interval <= 0)
		return 2;

	let last_run = unsigned_number(last_run_value);
	if (last_run == null)
		last_run = 0;

	if (last_run > 0 && now - last_run < interval)
		return 1;

	return 0;
}

function cache_section_is_safe(section) {
	section = as_string(section);
	return section != "" && index(section, "/") < 0 && index(section, "..") < 0;
}

function append_word_once(words, value) {
	words = trim(as_string(words));
	value = as_string(value);

	if (value == "" || state_list_contains(words, value))
		return words;

	return words + (words != "" ? " " : "") + value;
}

function section_name(section) {
	return as_string(object_or_empty(section)[".name"]);
}

function source_id(section, index) {
	return as_string(section) + "-subscription-" + as_string(index);
}

function subscription_metadata_path(section) {
	section = as_string(section);
	if (!cache_section_is_safe(section))
		return "";
	return ROUTEX_SUBSCRIPTION_METADATA_DIR + "/" + section + ".json";
}

function outbound_metadata_path(section) {
	section = as_string(section);
	if (!cache_section_is_safe(section))
		return "";
	return ROUTEX_OUTBOUND_METADATA_DIR + "/" + section + ".json";
}

function section_has_subscription_urls(section) {
	return length(connections.subscription_urls(section)) > 0;
}

function section_is_subscription_proxy(section) {
	return bool_option(section, "enabled", true) &&
		connections.is_connections_action(option(section, "action", "")) &&
		section_has_subscription_urls(section);
}

function section_subscription_update_interval(section) {
	let result = "";
	let result_seconds = 0;

	for (let binding in connections.subscription_bindings(section)) {
		if (!connections.subscription_update_enabled(section, binding))
			continue;

		let value = connections.subscription_update_interval(section, binding);
		if (value == "")
			value = "1h";
		let seconds = duration_to_seconds_value(value);
		if (result == "" || (seconds != null && (result_seconds == 0 || seconds < result_seconds))) {
			result = value;
			result_seconds = seconds == null ? 0 : seconds;
		}
	}

	return result;
}

function subscription_source_count(section) {
	return length(connections.subscription_bindings(section));
}

function cache_keep_sets(sections) {
	let keep = {
		sections: "",
		sources: "",
		all: ""
	};

	for (let section in sections) {
		section = object_or_empty(section);
		let name = section_name(section);
		if (!cache_section_is_safe(name))
			continue;

		keep.sections = append_word_once(keep.sections, name);
		keep.all = append_word_once(keep.all, name);

		let bindings = connections.subscription_bindings(section);
		for (let i = 1; i <= length(bindings); i++) {
			let binding = bindings[i - 1];
			let source = connections.subscription_cache_id(name, i, binding);
			if (cache_section_is_safe(source)) {
				keep.sources = append_word_once(keep.sources, source);
				keep.all = append_word_once(keep.all, source);
			}
			let legacy = connections.subscription_legacy_cache_key(name, i, binding);
			if (legacy != "" && legacy != source && cache_section_is_safe(legacy)) {
				keep.sources = append_word_once(keep.sources, legacy);
				keep.all = append_word_once(keep.all, legacy);
			}
		}
	}

	for (let sub in connections.catalog_subscriptions()) {
		let sub_id = section_name(sub);
		let source = sub_id != "" ? ("catalog-" + sub_id) : "";
		if (source != "" && cache_section_is_safe(source)) {
			keep.sources = append_word_once(keep.sources, source);
			keep.all = append_word_once(keep.all, source);
		}
	}

	return keep;
}

function runtime_cache_missing(sections, section_cache_dir) {
	section_cache_dir = as_string(section_cache_dir);

	for (let section in sections) {
		section = object_or_empty(section);
		let name = section_name(section);
		if (!section_is_subscription_proxy(section))
			continue;
		if (!cache_section_is_safe(name))
			continue;
		if (fs.stat(section_cache_dir + "/" + name + ".json") == null)
			return true;
	}

	return false;
}

function path_starts_with(path, prefix) {
	path = as_string(path);
	prefix = as_string(prefix);
	if (prefix == "")
		return false;
	return path == prefix || substr(path, 0, length(prefix) + 1) == prefix + "/";
}

function ends_with(value, suffix) {
	value = as_string(value);
	suffix = as_string(suffix);
	return length(value) >= length(suffix) && substr(value, length(value) - length(suffix)) == suffix;
}

function cache_name_from_file(path) {
	let slash = rindex(path, "/");
	let file_name = slash >= 0 ? substr(path, slash + 1) : path;

	if (file_name == "cache-format")
		return "";
	if (ends_with(file_name, ".metadata.json"))
		return substr(file_name, 0, length(file_name) - 14);
	if (ends_with(file_name, ".json"))
		return substr(file_name, 0, length(file_name) - 5);
	if (ends_with(file_name, ".url"))
		return substr(file_name, 0, length(file_name) - 4);
	if (ends_with(file_name, ".user_agent"))
		return substr(file_name, 0, length(file_name) - 11);
	if (ends_with(file_name, ".hwid"))
		return substr(file_name, 0, length(file_name) - 5);
	if (ends_with(file_name, ".device_headers"))
		return substr(file_name, 0, length(file_name) - 15);

	return "";
}

function keep_names_for_path(path, keep, tmp_dir, persistent_dir, section_cache_dir, links_dir, metadata_dir, outbound_metadata_dir) {
	if (path_starts_with(path, tmp_dir) || path_starts_with(path, persistent_dir))
		return keep.sources;
	if (path_starts_with(path, section_cache_dir))
		return keep.all;
	if (path_starts_with(path, links_dir) || path_starts_with(path, metadata_dir) || path_starts_with(path, outbound_metadata_dir))
		return keep.sections;
	return "";
}

function stale_cache_delete_paths(sections, tmp_dir, persistent_dir, section_cache_dir, links_dir, metadata_dir, outbound_metadata_dir) {
	let keep = cache_keep_sets(sections);

	for (let path in split(read_stdin(), "\n")) {
		path = as_string(path);
		if (path == "")
			continue;

		let cache_name = cache_name_from_file(path);
		if (cache_name == "")
			continue;

		let keep_names = keep_names_for_path(path, keep, tmp_dir, persistent_dir, section_cache_dir, links_dir, metadata_dir, outbound_metadata_dir);
		if (state_list_contains(keep_names, cache_name))
			continue;

		print(path, "\n");
	}
}

function fixture_section_list(data) {
	data = object_or_empty(data);
	if (type(data.section) == "array")
		return data.section;
	if (type(data.section) == "object")
		return [ data.section ];
	if (type(data.sections) == "array")
		return data.sections;
	return [];
}

function uci_sections() {
	return uci_core.section_objects(CONFIG_NAME, "section");
}

function maintenance_plan(sections, section_cache_dir) {
	let keep = cache_keep_sets(sections);
	print("sections\t", keep.sections, "\n");
	print("sources\t", keep.sources, "\n");
	print("all\t", keep.all, "\n");
	print("missing\t", runtime_cache_missing(sections, section_cache_dir) ? "1" : "0", "\n");
}

let auto_user_agent_profiles = [
	"Happ",
	"v2rayN",
	"v2rayNG",
	"Mihomo",
	"Clash.Meta",
	"curl/8.0"
];

let auto_user_agents = {};
for (let profile in auto_user_agent_profiles)
	auto_user_agents[profile] = true;

function user_agent_supported(user_agent, default_user_agent) {
	user_agent = as_string(user_agent);
	default_user_agent = as_string(default_user_agent);

	if (user_agent == "")
		return false;
	if (user_agent == default_user_agent)
		return true;
	if (match(user_agent, /^sing-box\/[0-9A-Za-z._-]+$/) != null &&
			match(default_user_agent, /^sing-box\//) != null)
		return true;

	return auto_user_agents[user_agent] == true;
}

function user_agent_matches_config(configured_user_agent, cached_user_agent, default_user_agent) {
	configured_user_agent = as_string(configured_user_agent);
	cached_user_agent = as_string(cached_user_agent);

	if (configured_user_agent != "")
		return cached_user_agent == configured_user_agent;

	return user_agent_supported(cached_user_agent, default_user_agent);
}

let parser_module = null;

function subscription_parser() {
	if (parser_module == null)
		parser_module = require("subscription.parser");
	return parser_module;
}

function subscription_cache_is_usable(path) {
	if (fs.stat(as_string(path)) == null)
		return false;
	return subscription_parser().validate_subscription(path);
}

function source_json_path(dir, source_section) {
	return as_string(dir) + "/" + as_string(source_section) + ".json";
}

function source_url_path(dir, source_section) {
	return as_string(dir) + "/" + as_string(source_section) + ".url";
}

function source_user_agent_path(dir, source_section) {
	return as_string(dir) + "/" + as_string(source_section) + ".user_agent";
}

function source_hwid_path(dir, source_section) {
	return as_string(dir) + "/" + as_string(source_section) + ".hwid";
}

function source_device_headers_path(dir, source_section) {
	return as_string(dir) + "/" + as_string(source_section) + ".device_headers";
}

function read_text(path) {
	let data = subscription_io.read_file(as_string(path), subscription_io.HEADER_LIMIT);
	return data == null ? "" : as_string(data);
}

function source_identity(dir, source_section) {
	let own = subscription_bundle.inspect(source_json_path(dir, source_section));
	if (own.present)
		return own.valid ? own.value : null;
	let metadata = read_json(dir + "/" + source_section + ".metadata.json");
	return {
		version: 1,
		url: read_text(source_url_path(dir, source_section)),
		user_agent: read_text(source_user_agent_path(dir, source_section)),
		hwid: read_text(source_hwid_path(dir, source_section)),
		device_headers: read_text(source_device_headers_path(dir, source_section)),
		metadata: type(metadata) == "object" && length(keys(metadata)) > 1 ? metadata : null
	};
}

function write_text(path, value) {
	return write_file(path, value);
}

function copy_file(source, target) {
	return subscription_io.copy_file(as_string(source), as_string(target));
}

function unlink_path(path) {
	try {
		fs.unlink(as_string(path));
	}
	catch (e) {
	}
}

function file_nonempty(path) {
	let stat = fs.stat(as_string(path));
	return stat != null && stat.size != null && stat.size > 0;
}

function files_equal(left, right) {
	return subscription_io.files_equal(as_string(left), as_string(right));
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];

	for (let arg in args)
		push(parts, shell_quote(arg));

	return join(" ", parts);
}

function command_env(assignments) {
	let parts = [];

	for (let name, value in assignments)
		push(parts, name + "=" + shell_quote(value));

	return join(" ", parts);
}

function command_args_with(base, extra) {
	let result = [];

	for (let arg in base)
		push(result, arg);
	for (let arg in extra)
		push(result, arg);

	return result;
}

function command_output(command) {
	let pipe = fs.popen(command, "r");
	if (!pipe)
		return "";

	let data = pipe.read("all");
	let status = pipe.close();
	if (status != 0 || data == null)
		return "";

	return as_string(data);
}

function command_output_from_args(args) {
	return command_output(command_from_args(args));
}

function command_success_from_args(args) {
	return system(command_from_args(args) + " >/dev/null 2>&1") == 0;
}

function command_status_from_args(args) {
	let status = int(system(command_from_args(args)));
	return status > 255 ? int(status / 256) : status;
}

function run_silent(command) {
	system(command + " >/dev/null 2>&1");
}

function log_message(message, level) {
	level = as_string(level || "info");
	command_success_from_args([ "logger", "-t", "routex", "[" + level + "] " + as_string(message) ]);
}

function compatibility_identity(dir, source_section, record, staging_path) {
	// These are legacy views. The single committed JSON is authoritative.
	let ok = true;
	for (let field in ["url", "user_agent", "hwid", "device_headers"])
		if (!subscription_io.write_file(dir + "/" + source_section + "." + field, record[field], staging_path))
			ok = false;
	let metadata = dir + "/" + source_section + ".metadata.json";
	if (type(record.metadata) == "object" && length(keys(record.metadata)) > 1)
		ok = subscription_io.write_file(metadata, sprintf("%J\n", record.metadata), staging_path) && ok;
	else
		unlink_path(metadata);
	if (!ok)
		log_message("Subscription source was committed; some legacy cache views could not be refreshed", "warn");
}

function publish_source(dir, source_section, source, record) {
	let target = source_json_path(dir, source_section);
	return subscription_bundle.publish(source, target, record, subscription_parser().validate_subscription,
		function(tmp) { compatibility_identity(dir, source_section, record, tmp); });
}


function ensure_dir(path) {
	run_silent("mkdir -p " + shell_quote(path));
}

function chmod_path(path, mode) {
	run_silent("chmod " + shell_quote(mode) + " " + shell_quote(path));
}

function ensure_runtime_dirs() {
	ensure_dir(TMP_SING_BOX_FOLDER);
	ensure_dir(TMP_RULESET_FOLDER);
	ensure_dir(TMP_SUBSCRIPTION_FOLDER);
	ensure_dir(ROUTEX_RUNTIME_STATE_DIR);
	subscription_bundle.cleanup(TMP_SUBSCRIPTION_FOLDER);
	subscription_bundle.cleanup(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR);
	ensure_dir(ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR);
	ensure_dir(ROUTEX_SUBSCRIPTION_METADATA_DIR);
	ensure_dir(ROUTEX_OUTBOUND_METADATA_DIR);
	ensure_dir(ROUTEX_SECTION_CACHE_DIR);
}

function clear_subscription_runtime_cache() {
	run_silent("rm -rf " +
		shell_quote(TMP_SUBSCRIPTION_FOLDER) + " " +
		shell_quote(ROUTEX_SUBSCRIPTION_LINKS_DIR) + " " +
		shell_quote(ROUTEX_SUBSCRIPTION_METADATA_DIR) + " " +
		shell_quote(ROUTEX_OUTBOUND_METADATA_DIR) + " " +
		shell_quote(ROUTEX_SECTION_CACHE_DIR));
}

function ensure_runtime_cache_format() {
	ensure_dir(ROUTEX_RUNTIME_STATE_DIR);

	if (file_first_line_value(ROUTEX_RUNTIME_CACHE_FORMAT_FILE) != ROUTEX_RUNTIME_CACHE_FORMAT) {
		log_message("Runtime subscription cache format changed; clearing old subscription cache", "info");
		if (file_first_line_value(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE) == ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT)
			subscription_share_link.populate_subscription_dir(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR);
		clear_subscription_runtime_cache();
		ensure_runtime_dirs();
		write_file(ROUTEX_RUNTIME_CACHE_FORMAT_FILE, ROUTEX_RUNTIME_CACHE_FORMAT + "\n");
	}

	if (file_first_line_value(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE) != ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT) {
		run_silent("rm -rf " + shell_quote(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR));
		ensure_dir(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR);
		chmod_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, "700");
		write_file(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE, ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT + "\n");
		chmod_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE, "600");
	}
}

function temp_path(dir, section, kind) {
	if (subscription_worker_scratch != "" && dir == TMP_SUBSCRIPTION_FOLDER)
		dir = subscription_worker_scratch;
	ensure_dir(dir);
	let stamp = clock();
	return sprintf("%s/%s.%s.%d.%d", dir, as_string(section), as_string(kind), stamp[0], stamp[1]);
}

function move_file(source, target) {
	return fs.rename(as_string(source), as_string(target));
}



function get_device_model() {
	let model = fs.readfile("/tmp/sysinfo/model");
	model = trim(as_string(model));
	return model != "" ? model : "OpenWrt Router";
}

function generate_hwid() {
	let mac = trim(as_string(fs.readfile("/sys/class/net/eth0/address")));
	if (mac == "")
		mac = trim(as_string(fs.readfile("/sys/class/net/br-lan/address")));

	let input = mac + "-" + get_device_model();
	let output = command_output("printf %s " + shell_quote(input) + " | md5sum");
	let hash = length(whitespace_values(output)) > 0 ? substr(whitespace_values(output)[0], 0, 16) : "";
	return substr(hash, 0, 4) + "-" + substr(hash, 4, 4) + "-" + substr(hash, 8, 4) + "-" + substr(hash, 12, 4);
}

function hwid_matches_config(configured_hwid, cached_hwid) {
	configured_hwid = as_string(configured_hwid);
	cached_hwid = as_string(cached_hwid);

	if (configured_hwid != "")
		return cached_hwid == configured_hwid;

	return cached_hwid == "" || cached_hwid == generate_hwid();
}

function get_kernel_version() {
	return trim(command_output_from_args([ "uname", "-r" ]));
}

function device_request_headers(headers) {
	headers = object_or_empty(headers);
	if (!headers.enabled) {
		return [
			"X-Device-OS: OpenWrt Linux",
			"X-Device-Model: " + get_device_model(),
			"X-Ver-OS: " + get_kernel_version(),
			"Accept-Language: ru-RU,en,*",
			"X-Device-Locale: EN"
		];
	}

	let result = [];
	for (let item in [
		{ name: "X-Device-OS", value: headers.device_os },
		{ name: "X-Ver-OS", value: headers.ver_os },
		{ name: "X-Device-Model", value: headers.device_model },
		{ name: "X-Device-Locale", value: headers.device_locale },
		{ name: "X-App-Version", value: headers.app_version },
		{ name: "Accept-Language", value: headers.accept_language }
	]) {
		if (as_string(item.value) != "")
			push(result, item.name + ": " + as_string(item.value));
	}
	return result;
}

function restore_persistent_subscription_cache(source_section, tmp_dir, persistent_dir, expected_url, expected_user_agent, expected_hwid, default_user_agent, expected_device_headers_signature, legacy_source_section) {
	if (!cache_section_is_safe(source_section))
		return false;

	let runtime_json = source_json_path(tmp_dir, source_section);
	if (subscription_cache_is_usable(runtime_json))
		return true;

	let candidates = [ { dir: persistent_dir, key: source_section } ];
	legacy_source_section = as_string(legacy_source_section || "");
	if (legacy_source_section != "" && legacy_source_section != source_section && cache_section_is_safe(legacy_source_section)) {
		push(candidates, { dir: tmp_dir, key: legacy_source_section });
		push(candidates, { dir: persistent_dir, key: legacy_source_section });
	}

	for (let cand in candidates) {
		let cand_json = source_json_path(cand.dir, cand.key);
		if (!subscription_cache_is_usable(cand_json))
			continue;

		let identity = source_identity(cand.dir, cand.key);
		if (!identity)
			continue;
		let cached_url = identity.url, cached_user_agent = identity.user_agent;
		let cached_hwid = identity.hwid, cached_device_headers = identity.device_headers;
		if (cached_url != as_string(expected_url))
			continue;
		if (!user_agent_matches_config(expected_user_agent, cached_user_agent, default_user_agent))
			continue;
		if (!hwid_matches_config(expected_hwid, cached_hwid))
			continue;
		if (cached_device_headers != as_string(expected_device_headers_signature))
			continue;

		return publish_source(tmp_dir, source_section, cand_json, identity);
	}

	return false;
}

function subscription_source_profile(section, entry) {
	let url_str = type(entry) == "object" ? as_string(entry.url || "") : as_string(entry);
	let parsed = subscription_parser().parse_subscription_source_entry(url_str);
	if (type(parsed) != "object" || parsed.valid !== true)
		return parsed;

	let user_agent = connections.subscription_user_agent(section, entry);
	if (user_agent != "")
		parsed.user_agent = user_agent;

	parsed.hwid = connections.subscription_hwid(section, entry);
	parsed.device_headers = connections.subscription_device_headers(section, entry);
	parsed.device_headers_signature = connections.subscription_device_headers_signature(section, entry);
	parsed.download_section = connections.subscription_download_section(section, entry);
	parsed.update_enabled = connections.subscription_update_enabled(section, entry);
	parsed.update_interval = connections.subscription_update_interval(section, entry);
	parsed.show_dashboard_metadata = connections.subscription_dashboard_metadata_enabled(section, entry);
	return parsed;
}

function source_cache_profile_matches(parsed, cached_url, cached_user_agent, cached_hwid, default_user_agent, cached_device_headers) {
	return cached_url == as_string(parsed.url) &&
		user_agent_matches_config(parsed.user_agent, cached_user_agent, default_user_agent) &&
		hwid_matches_config(parsed.hwid, cached_hwid) &&
		as_string(cached_device_headers) == as_string(parsed.device_headers_signature);
}

function section_current_usable_cache(section, tmp_dir, persistent_dir, default_user_agent) {
	section = object_or_empty(section);
	let name = section_name(section);
	if (!section_has_subscription_urls(section) || !cache_section_is_safe(name))
		return false;

	let index = 0;
	for (let binding in connections.subscription_bindings(section)) {
		index++;
		let parsed = subscription_source_profile(section, binding);
		if (type(parsed) != "object" || parsed.valid !== true)
			continue;

		let source_section = connections.subscription_cache_id(name, index, binding);
		let legacy_key = connections.subscription_legacy_cache_key(name, index, binding);
		if (!restore_persistent_subscription_cache(
			source_section,
			tmp_dir,
			persistent_dir,
			parsed.url,
			parsed.user_agent,
			parsed.hwid,
			default_user_agent,
			parsed.device_headers_signature,
			legacy_key
		))
			continue;

		if (!subscription_cache_is_usable(source_json_path(tmp_dir, source_section)))
			continue;

		let identity = source_identity(tmp_dir, source_section);
		if (!identity)
			continue;
		let cached_url = identity.url, cached_user_agent = identity.user_agent;
		let cached_hwid = identity.hwid, cached_device_headers = identity.device_headers;
		if (source_cache_profile_matches(parsed, cached_url, cached_user_agent, cached_hwid, default_user_agent, cached_device_headers))
			return true;
	}

	return false;
}

function uci_section(section_name_value) {
	return object_or_empty(uci_core.get_all(CONFIG_NAME, section_name_value));
}

function uci_named_section(section_name_value) {
	return object_or_empty(uci_core.get_all(CONFIG_NAME, section_name_value));
}

function find_section(sections, name) {
	name = as_string(name);
	for (let section in sections) {
		section = object_or_empty(section);
		if (section_name(section) == name)
			return section;
	}
	return {};
}

function file_executable(path) {
	let stat = fs.stat(as_string(path));
	if (stat == null || stat.mode == null)
		return false;

	return (int(stat.mode) & 73) != 0;
}

function sing_box_service_running() {
	return command_success_from_args([ "ucode", "-L", LIB_DIR, LIB_DIR + "/service/state.uc", "sing-box-service-running" ]);
}

function provider_action_is_available(action) {
	if (action == "byedpi")
		return file_executable(BYEDPI_BIN);
	if (action == "zapret")
		return file_executable(ZAPRET_PROVIDER_NFQWS_BIN);
	if (action == "zapret2")
		return file_executable(ZAPRET2_PROVIDER_NFQWS2_BIN);
	return false;
}

function section_current_usable_cache_by_name(sections, section, default_user_agent) {
	return section_current_usable_cache(find_section(sections, section), TMP_SUBSCRIPTION_FOLDER, ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, default_user_agent);
}

function section_has_non_subscription_connection_sources(section) {
	return length(connections.connection_urls(section)) > 0 ||
		length(connections.interfaces(section)) > 0 ||
		length(connections.outbound_jsons(section)) > 0;
}

function subscription_download_target_section_is_ready(sections, download_section, startup_blocked_sections, default_user_agent) {
	download_section = as_string(download_section);
	if (download_section == "" || state_list_contains(startup_blocked_sections, download_section))
		return false;

	let section = find_section(sections, download_section);
	if (!bool_option(section, "enabled", true))
		return false;

	let action = option(section, "action", "");
	if (connections.is_connections_action(action)) {
		if (section_has_non_subscription_connection_sources(section))
			return true;
		if (section_current_usable_cache_by_name(sections, download_section, default_user_agent))
			return true;

		return false;
	}

	return provider_action_is_available(action);
}

function subscription_bootstrap_download_section_is_ready(sections, startup_blocked_sections, default_user_agent) {
	let any_target = false;

	for (let section_name_value in whitespace_values(startup_blocked_sections)) {
		let section = find_section(sections, section_name_value);
		let source_can_retry = false;

		for (let binding in connections.subscription_bindings(section)) {
			let parsed = subscription_source_profile(section, binding);
			let download_section = as_string(object_or_empty(parsed).download_section);
			if (download_section == "" || download_section == section_name_value)
				continue;
			any_target = true;

			if (subscription_download_target_section_is_ready(sections, download_section, startup_blocked_sections, default_user_agent)) {
				source_can_retry = true;
				break;
			}
		}

		if (!source_can_retry)
			return false;
	}

	if (!any_target)
		log_message("Subscription startup cannot be deferred because unavailable subscription-only rules have no download-through-section target", "error");

	return any_target;
}

function cache_candidate_paths() {
	let result = [];
	for (let dir in [
		TMP_SUBSCRIPTION_FOLDER,
		ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR,
		ROUTEX_SECTION_CACHE_DIR,
		ROUTEX_SUBSCRIPTION_LINKS_DIR,
		ROUTEX_SUBSCRIPTION_METADATA_DIR,
		ROUTEX_OUTBOUND_METADATA_DIR
	]) {
		let entries = fs.lsdir(dir);
		if (type(entries) != "array")
			continue;
		for (let entry in entries) {
			let path = dir + "/" + as_string(entry);
			let stat = fs.stat(path);
			if (stat != null && stat.type == "file")
				push(result, path);
		}
	}
	return result;
}

function prune_stale_subscription_caches_for_sections(sections) {
	ensure_runtime_dirs();
	let keep = cache_keep_sets(sections);

	for (let path in cache_candidate_paths()) {
		let cache_name = cache_name_from_file(path);
		if (cache_name == "")
			continue;

		let keep_names = keep_names_for_path(
			path,
			keep,
			TMP_SUBSCRIPTION_FOLDER,
			ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR,
			ROUTEX_SECTION_CACHE_DIR,
			ROUTEX_SUBSCRIPTION_LINKS_DIR,
			ROUTEX_SUBSCRIPTION_METADATA_DIR,
			ROUTEX_OUTBOUND_METADATA_DIR
		);
		if (!state_list_contains(keep_names, cache_name))
			unlink_path(path);
	}
}

function append_user_agent_candidate(result, seen, candidate, default_user_agent) {
	candidate = as_string(candidate);
	if (!user_agent_supported(candidate, default_user_agent) || seen[candidate])
		return;

	seen[candidate] = true;
	push(result, candidate);
}

function write_user_agent_candidates(path, configured_user_agent, preferred_user_agent, default_user_agent) {
	path = as_string(path);
	configured_user_agent = as_string(configured_user_agent);
	preferred_user_agent = as_string(preferred_user_agent);
	default_user_agent = as_string(default_user_agent);

	if (configured_user_agent != "") {
		if (!write_file(path, configured_user_agent + "\n"))
			exit(1);
		return;
	}

	let result = [];
	let seen = {};
	let candidates = [ default_user_agent, preferred_user_agent ];
	for (let profile in auto_user_agent_profiles)
		push(candidates, profile);

	for (let candidate in candidates)
		append_user_agent_candidate(result, seen, candidate, default_user_agent);

	if (!write_file(path, length(result) > 0 ? join("\n", result) + "\n" : ""))
		exit(1);
}

function write_empty_outbound_metadata() {
	write_stdout_json({
		names: {},
		countries: {}
	});
}

function is_array(value) {
	return type(value) == "array";
}

function array_or_empty(value) {
	return type(value) == "array" ? value : [];
}

function int_or_zero(value) {
	value = as_string(value);
	if (match(value, /^[0-9]+$/) == null)
		return 0;
	return int(value);
}

function count_label(count, singular, plural) {
	count = int(count || 0);
	return as_string(count) + " " + (count == 1 ? singular : plural);
}

function format_skipped_reasons(reasons) {
	if (type(reasons) != "object")
		return "";
	let parts = [];
	for (let key in sort(keys(reasons))) {
		let cnt = int_or_zero(reasons[key]);
		if (cnt > 0)
			push(parts, cnt + "x " + key);
	}
	return join(", ", parts);
}

function subscription_file_stats(path) {
	let value = object_or_empty(read_json(path));
	return {
		outbounds: length(array_or_empty(value.outbounds)),
		skipped: int_or_zero(value.skipped),
		skipped_reasons: type(value.skipped_reasons) == "object" ? value.skipped_reasons : {}
	};
}

function subscription_import_stats_text(path) {
	let stats = subscription_file_stats(path);
	let text = count_label(stats.outbounds, "proxy entry", "proxy entries");
	if (stats.skipped > 0) {
		text += ", " + count_label(stats.skipped, "skipped entry", "skipped entries");
		let detail = format_skipped_reasons(stats.skipped_reasons);
		if (detail != "")
			text += " (" + detail + ")";
	}
	return text;
}

function subscription_source_summary(section_name_value, source_index, normalized_path, result) {
	let prefix = "Subscription source " + as_string(source_index) + " for rule '" + as_string(section_name_value) + "'";
	let stats = subscription_import_stats_text(normalized_path);

	if (result == "unchanged")
		return prefix + " is unchanged: " + stats;
	if (result == "runtime-unchanged")
		return prefix + " refreshed: runtime proxy entries are unchanged (" + stats + ")";
	return prefix + " imported: " + stats;
}

function log_subscription_source_summary(section_name_value, source_index, normalized_path, result) {
	log_message(subscription_source_summary(section_name_value, source_index, normalized_path, result), "info");
}

function object_key_count(value) {
	return type(value) == "object" ? length(keys(value)) : 0;
}

function valid_metadata_object(value) {
	return type(value) == "object" && object_key_count(value) > 1;
}

function json_length(path) {
	let value = read_json(path);
	if (type(value) == "array" || type(value) == "object")
		print(length(value), "\n");
	else
		print("0\n");
}

function object_has_extra_keys(path) {
	return object_key_count(read_json(path)) > 1;
}

function safe_section(section) {
	return type(section) == "string" && match(section, /^[A-Za-z0-9_-]+$/);
}

function cache_path(cache_dir, section) {
	return cache_dir + "/" + section + ".json";
}

function load_cache(cache_dir, section) {
	return object_or_empty(read_json(cache_path(cache_dir, section)));
}

function normalize_cache(cache, section, format_version) {
	cache.version = int(format_version || 0);
	cache.section = as_string(section);
	cache.links = object_or_empty(cache.links);
	cache.outboundMetadata = object_or_empty(cache.outboundMetadata);
	cache.outboundMetadata.names = object_or_empty(cache.outboundMetadata.names);
	cache.outboundMetadata.countries = object_or_empty(cache.outboundMetadata.countries);
	cache.outboundMetadata.sources = object_or_empty(cache.outboundMetadata.sources);
	cache.servers = object_or_empty(cache.servers);
	cache.urltestCandidateTags = array_or_empty(cache.urltestCandidateTags);
	cache.urltestGroups = object_or_empty(cache.urltestGroups);
	cache.priorityGroups = object_or_empty(cache.priorityGroups);
	cache.subscriptionMetadata = array_or_empty(cache.subscriptionMetadata);
	cache.subscriptionSources = object_or_empty(cache.subscriptionSources);
	return cache;
}

function save_cache(cache_dir, section, format_version, cache) {
	cache = normalize_cache(cache, section, format_version);
	let path = cache_path(cache_dir, section);
	let stamp = clock();
	let tmp_path = sprintf("%s.%d.%d.tmp", path, stamp[0], stamp[1]);

	if (!write_json(tmp_path, cache))
		exit(1);
	if (!fs.rename(tmp_path, path)) {
		fs.unlink(tmp_path);
		exit(1);
	}
}

function write_outbound_metadata(cache_dir, format_version, section, names_path, countries_path, servers_path) {
	let cache = load_cache(cache_dir, section);
	let prev_sources = object_or_empty(object_or_empty(cache.outboundMetadata).sources);
	cache.outboundMetadata = {
		names: object_or_empty(read_json(names_path)),
		countries: object_or_empty(read_json(countries_path)),
		sources: prev_sources
	};
	cache.servers = object_or_empty(read_json(servers_path));
	save_cache(cache_dir, section, format_version, cache);
}

function metadata_array_from_file(metadata_path) {
	let metadata = read_json(metadata_path);
	let result = [];

	if (is_array(metadata)) {
		for (let item in metadata) {
			if (valid_metadata_object(item))
				push(result, item);
		}
	}
	else if (valid_metadata_object(metadata)) {
		push(result, metadata);
	}

	return result;
}

function write_subscription_metadata(cache_dir, format_version, section, metadata_path) {
	let cache = load_cache(cache_dir, section);
	cache.subscriptionMetadata = metadata_array_from_file(metadata_path);
	save_cache(cache_dir, section, format_version, cache);
}

function read_metadata_items_from_cache(cache_dir, section, legacy_path) {
	let cache = load_cache(cache_dir, section);
	let metadata = cache.subscriptionMetadata;

	if (type(metadata) != "array")
		metadata = read_json(legacy_path);

	let result = [];
	if (is_array(metadata)) {
		for (let item in metadata) {
			if (valid_metadata_object(item))
				push(result, item);
		}
	}
	else if (valid_metadata_object(metadata)) {
		push(result, metadata);
	}

	return result;
}

function metadata_source_index(item) {
	if (type(item) != "object")
		return null;
	let value = item.sourceIndex != null ? item.sourceIndex : item.source_index;
	if (value == null || as_string(value) == "")
		return null;
	return int(value);
}

function metadata_source_section(item) {
	if (type(item) != "object")
		return "";
	return as_string(item.sourceSection != null ? item.sourceSection : item.source_section);
}

function metadata_items_have_source_markers(items) {
	for (let item in items) {
		if (metadata_source_index(item) != null || metadata_source_section(item) != "")
			return true;
	}
	return false;
}

function metadata_matches_source(item, source_index, source_section, has_source_markers) {
	if (!has_source_markers)
		return false;

	let item_section = metadata_source_section(item);
	let item_index = metadata_source_index(item);
	return (item_section != "" && item_section == source_section) ||
		(item_section == "" && item_index == source_index);
}

function attach_source_metadata(item, source_index, source_section) {
	if (type(item) != "object")
		item = {};
	item.sourceIndex = source_index;
	item.sourceSection = as_string(source_section);
	return item;
}

function append_metadata_file(array_path, metadata_path, source_index, source_section) {
	if (array_path == null || array_path == "")
		return;

	let array = array_or_empty(read_json(array_path));
	let metadata = read_json(metadata_path);
	source_index = int(source_index || 0);
	source_section = as_string(source_section);

	if (valid_metadata_object(metadata)) {
		push(array, attach_source_metadata(metadata, source_index, source_section));
		write_json(array_path, array);
	}
}

function append_cached_metadata(array_path, cache_dir, section, legacy_path, source_index, source_section) {
	if (array_path == null || array_path == "")
		return;

	let array = array_or_empty(read_json(array_path));
	let items = read_metadata_items_from_cache(cache_dir, section, legacy_path);
	source_index = int(source_index || 0);
	source_section = as_string(source_section);

	let has_source_markers = metadata_items_have_source_markers(items);
	let selected = null;
	if (has_source_markers) {
		for (let item in items) {
			if (metadata_matches_source(item, source_index, source_section, true)) {
				selected = item;
				break;
			}
		}
	}
	else if (source_index > 0 && source_index <= length(items)) {
		selected = items[source_index - 1];
	}

	if (valid_metadata_object(selected)) {
		push(array, attach_source_metadata(selected, source_index, source_section));
		write_json(array_path, array);
	}
}

function write_source_metadata(cache_dir, format_version, section, source_index, source_section, metadata_path, legacy_path) {
	let cache = load_cache(cache_dir, section);
	let items = read_metadata_items_from_cache(cache_dir, section, legacy_path);
	let kept = [];
	let has_source_markers = metadata_items_have_source_markers(items);
	source_index = int(source_index || 0);
	source_section = as_string(source_section);

	for (let index, item in items) {
		let keep = has_source_markers ?
			!metadata_matches_source(item, source_index, source_section, true) :
			(index + 1) != source_index;
		if (keep && valid_metadata_object(item))
			push(kept, item);
	}

	let metadata = read_json(metadata_path);
	if (valid_metadata_object(metadata))
		push(kept, attach_source_metadata(metadata, source_index, source_section));

	sort(kept, function(first, second) {
		let first_index = metadata_source_index(first) || 999999;
		let second_index = metadata_source_index(second) || 999999;
		return first_index == second_index ? 0 : (first_index < second_index ? -1 : 1);
	});

	cache.subscriptionMetadata = kept;
	save_cache(cache_dir, section, format_version, cache);
}

function _sc_norm_name(value) {
	value = lc(replace(value == null ? "" : "" + value, /^[ \t\r\n]+|[ \t\r\n]+$/g, ""));
	return replace(value, /[ \t]+/g, " ");
}

function _sc_short_label(title) {
	let s = replace(as_string(title), /^[ \t\r\n]+|[ \t\r\n]+$/g, "");
	if (s == "") return "";
	// Strip leading protocol/url noise if URL was passed
	s = replace(s, /^https?:\/\//i, "");
	s = replace(s, /\/.*$/, "");
	s = replace(s, /[ \t]+/g, " ");
	if (length(s) > 28)
		s = substr(s, 0, 28);
	return s;
}

function _sc_source_index(section, file_name) {
	let prefix = section + "-subscription-";
	if (index(file_name, prefix) != 0)
		return 0;
	let rest = substr(file_name, length(prefix));
	rest = replace(rest, /\.json$/, "");
	let value = int(rest, 10);
	return value > 0 ? value : 0;
}

function _sc_enrich_sources(section, cache, result) {
	let sub_dirs = [ "/tmp/sing-box/subscriptions", "/etc/routex/subscription-cache" ];
	let records = {};
	let labels = {};
	let source_count = 0;

	for (let dir in sub_dirs) {
		let files = fs.lsdir(dir);
		if (type(files) != "array") continue;
		for (let name in files) {
			if (index(name, ".metadata.json") >= 0) {
				let base = replace(name, /\.metadata\.json$/, ".json");
				let idx = _sc_source_index(section, base);
				if (idx < 1) continue;
				let meta = read_json(dir + "/" + name);
				if (type(meta) == "object") {
					let raw_title = meta.profile_title || meta["profile-title"] || meta.title || meta.name || meta.url || "";
					let lbl = _sc_short_label(raw_title);
					if (lbl != "" && labels["" + idx] == null)
						labels["" + idx] = lbl;
				}
				continue;
			}
			let idx = _sc_source_index(section, name);
			if (idx < 1) continue;
			let parsed = read_json(dir + "/" + name);
			if (type(parsed) != "object" || type(parsed.outbounds) != "array") continue;
			if (records["" + idx] == null) {
				records["" + idx] = [];
				source_count++;
			}
			for (let ob in parsed.outbounds) {
				if (type(ob) == "object")
					push(records["" + idx], ob);
			}
		}
	}

	if (source_count < 2)
		return;

	let name_to_idx = {};
	let link_to_idx = {};
	for (let idx_str, outbounds in records) {
		let idx = int(idx_str, 10);
		if (labels[idx_str] == null)
			labels[idx_str] = "Sub #" + idx;
		for (let ob in outbounds) {
			for (let raw_n in [ ob.remark, ob.tag, ob.name ]) {
				let k = _sc_norm_name(raw_n);
				if (k == "") continue;
				if (name_to_idx[k] == null) name_to_idx[k] = [];
				if (index(name_to_idx[k], idx) < 0) push(name_to_idx[k], idx);
			}
			let link = as_string(ob.share_link != null ? ob.share_link : ob.link);
			if (link != "")
				link_to_idx[link] = (link_to_idx[link] != null && link_to_idx[link] != idx) ? 0 : idx;
		}
	}

	let links = object_or_empty(cache.links);
	let sources = {};
	for (let tag, disp in result.names) {
		let idx = 0;
		let link = links[tag];
		if (link != null && link_to_idx[link])
			idx = link_to_idx[link];
		if (idx < 1) {
			for (let k in [ _sc_norm_name(disp), _sc_norm_name(tag) ]) {
				if (k != "" && type(name_to_idx[k]) == "array" && length(name_to_idx[k]) == 1) {
					idx = name_to_idx[k][0];
					break;
				}
			}
		}
		if (idx > 0)
			sources[tag] = idx;
	}

	result.sources = sources;
	result.source_labels = labels;
}

function get_outbound_metadata(cache_dir, section, legacy_path) {
	let cache = load_cache(cache_dir, section);
	let metadata = cache.outboundMetadata;
	if (type(metadata) != "object")
		metadata = read_json(legacy_path);
	metadata = object_or_empty(metadata);
	let names = object_or_empty(metadata.names);
	let countries = object_or_empty(metadata.countries);
	let candidate_tags = array_or_empty(cache.urltestCandidateTags);
	let groups = object_or_empty(cache.urltestGroups);
	let priority_groups = object_or_empty(cache.priorityGroups);
	let result = {
		names: {},
		countries: {}
	};

	if (length(candidate_tags) > 0) {
		for (let tag in candidate_tags) {
			tag = as_string(tag);
			if (tag == "")
				continue;
			if (names[tag] != null)
				result.names[tag] = names[tag];
			if (countries[tag] != null)
				result.countries[tag] = countries[tag];
		}
	}
	else {
		for (let tag, name in names) {
			if (!groups[tag] && !priority_groups[tag])
				result.names[tag] = name;
		}
		for (let tag, country in countries) {
			if (!groups[tag] && !priority_groups[tag])
				result.countries[tag] = country;
		}
	}

	_sc_enrich_sources(section, cache, result);
	write_stdout_json(result);
}

function get_subscription_metadata(cache_dir, section, legacy_path) {
	let items = read_metadata_items_from_cache(cache_dir, section, legacy_path);
	if (length(items) > 0)
		write_stdout_json(items);
	else
		print("{}\n");
}

function persistent_metadata_path(source_section) {
	return ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR + "/" + as_string(source_section) + ".metadata.json";
}

function remove_subscription_source_runtime_cache(source_section) {
	if (!cache_section_is_safe(source_section))
		return;

	unlink_path(source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section));
	unlink_path(source_url_path(TMP_SUBSCRIPTION_FOLDER, source_section));
	unlink_path(source_user_agent_path(TMP_SUBSCRIPTION_FOLDER, source_section));
	unlink_path(source_hwid_path(TMP_SUBSCRIPTION_FOLDER, source_section));
	unlink_path(source_device_headers_path(TMP_SUBSCRIPTION_FOLDER, source_section));
}

function make_source_record(url, agent, hwid, headers, metadata_path, previous) {
	let record = {version: 1, url: as_string(url), user_agent: as_string(agent),
				  hwid: as_string(hwid), device_headers: as_string(headers), metadata: null};
	let fresh = read_json(metadata_path);
	if (valid_metadata_object(fresh))
		record.metadata = fresh;
	else if (subscription_bundle.identity_matches(previous, record) && valid_metadata_object(previous.metadata))
		record.metadata = previous.metadata;
	return record;
}

function persist_subscription_cache(source_section, subscription_json_path, subscription_url, effective_user_agent, effective_hwid, metadata_path, effective_device_headers_signature) {
	if (!cache_section_is_safe(source_section) || !subscription_cache_is_usable(subscription_json_path))
		return false;

	ensure_dir(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR);
	chmod_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, "700");

	let record = make_source_record(subscription_url, effective_user_agent, effective_hwid,
									effective_device_headers_signature, metadata_path,
									source_identity(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, source_section));
	let runtime = subscription_bundle.inspect(subscription_json_path);
	if (!valid_metadata_object(read_json(metadata_path)) && runtime.valid &&
		subscription_bundle.identity_matches(runtime.value, record))
		record.metadata = runtime.value.metadata;
	return publish_source(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, source_section, subscription_json_path, record);
}


function append_persistent_source_metadata(array_path, source_index, source_section) {
	let identity = source_identity(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, source_section);
	let own = subscription_bundle.inspect(source_json_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, source_section));
	if (own.present) {
		if (identity && valid_metadata_object(identity.metadata)) {
			let array = array_or_empty(read_json(array_path));
			push(array, attach_source_metadata(identity.metadata, int(source_index), source_section));
			write_json(array_path, array);
		}
		return true;
	}
	let metadata_path = persistent_metadata_path(source_section);
	if (!file_nonempty(metadata_path))
		return false;

	append_metadata_file(array_path, metadata_path, source_index, source_section);
	return true;
}

function append_available_cached_metadata(array_path, section, source_index, source_section) {
	if (array_path == null || array_path == "")
		return false;

	let before = length(array_or_empty(read_json(array_path)));
	let own = subscription_bundle.inspect(source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section));
	if (own.present) {
		if (own.valid && valid_metadata_object(own.value.metadata)) {
			let array = array_or_empty(read_json(array_path));
			push(array, attach_source_metadata(own.value.metadata, int(source_index), source_section));
			write_json(array_path, array);
		}
		return length(array_or_empty(read_json(array_path))) > before;
	}
	append_persistent_source_metadata(array_path, source_index, source_section) ||
		append_cached_metadata(array_path, ROUTEX_SECTION_CACHE_DIR, section, ROUTEX_SUBSCRIPTION_METADATA_DIR + "/" + section + ".json", source_index, source_section);
	return length(array_or_empty(read_json(array_path))) > before;
}

function sing_box_version_from_output(output) {
	let first = split(as_string(output), "\n")[0] || "";
	let fields = whitespace_values(first);
	return length(fields) > 0 ? fields[length(fields) - 1] : "";
}

function get_sing_box_version() {
	let variant_marker = trim(as_string(fs.readfile(SB_VARIANT_STATE_FILE)));
	let engine = trim(as_string(uci_core.get(CONFIG_NAME + ".settings.core_engine")));
	let has_tachyon = command_success_from_args([ "sh", "-c", "command -v tachyon-core" ]);
	let has_singbox = command_success_from_args([ "sh", "-c", "command -v sing-box" ]);
	let is_tachyon = has_tachyon && (
		engine == "tachyon-core" ||
		(engine != "" && engine != "tachyon-core" ? variant_marker == "tachyon-core" : (variant_marker == "tachyon-core" || !has_singbox))
	);
	if (is_tachyon) {
		let detected = sing_box_version_from_output(command_output_from_args([ "tachyon-core", "version" ]));
		return detected != "" ? detected : trim(as_string(fs.readfile(SB_VERSION_STATE_FILE)));
	}

	if (variant_marker == "extended-compressed") {
		let version_state = trim(as_string(fs.readfile(SB_VERSION_STATE_FILE)));
		if (version_state != "")
			return version_state;
	}

	if (!has_singbox)
		return "";

	return sing_box_version_from_output(command_output_from_args([ "sing-box", "version" ]));
}

function get_subscription_user_agent(custom_user_agent) {
	custom_user_agent = as_string(custom_user_agent);
	if (custom_user_agent != "")
		return custom_user_agent;

	let version = get_sing_box_version();
	return "sing-box/" + (version != "" ? version : "unknown");
}

function user_agent_candidates(configured_user_agent, preferred_user_agent, default_user_agent) {
	configured_user_agent = as_string(configured_user_agent);
	if (configured_user_agent != "")
		return [ configured_user_agent ];

	let result = [];
	let seen = {};
	let candidates = [ default_user_agent, preferred_user_agent ];
	for (let profile in auto_user_agent_profiles)
		push(candidates, profile);

	for (let candidate in candidates) {
		candidate = as_string(candidate);
		if (user_agent_supported(candidate, default_user_agent) && !seen[candidate]) {
			seen[candidate] = true;
			push(result, candidate);
		}
	}

	return result;
}

function get_subscription_hwid(custom_hwid) {
	custom_hwid = as_string(custom_hwid);
	return custom_hwid != "" ? custom_hwid : generate_hwid();
}

let last_download_diag = null;

function sanitize_url_host(url) {
	url = trim(as_string(url));
	if (url == "")
		return "";
	let scheme_pos = index(url, "://");
	let rest = scheme_pos >= 0 ? substr(url, scheme_pos + 3) : url;
	let slash = index(rest, "/");
	let qmark = index(rest, "?");
	let hash = index(rest, "#");
	let end = length(rest);
	if (slash >= 0 && slash < end) end = slash;
	if (qmark >= 0 && qmark < end) end = qmark;
	if (hash >= 0 && hash < end) end = hash;
	let authority = substr(rest, 0, end);
	let at = rindex(authority, "@");
	if (at >= 0)
		authority = substr(authority, at + 1);
	return trim(authority);
}

function parse_http_headers_diag(headers_path, initial_host) {
	let result = {
		http_code: 0,
		redirects: 0,
		final_host: initial_host
	};
	let data = headers_path != "" ? fs.readfile(headers_path) : null;
	if (data == null || data == "")
		return result;

	for (let raw_line in split(as_string(data), "\n")) {
		let line = trim(replace(as_string(raw_line), /\r/g, ""));
		if (line == "")
			continue;
		let sm = match(line, /^HTTP\/[0-9.]+[ \t]+([0-9]{3})\b/);
		if (sm) {
			let code = int(sm[1], 10);
			result.http_code = code;
			if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308)
				result.redirects++;
			continue;
		}
		let lm = match(line, /^[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:[ \t]*(.+)$/);
		if (lm) {
			let loc = trim(as_string(lm[1]));
			if (index(loc, "://") >= 0) {
				let h = sanitize_url_host(loc);
				if (h != "")
					result.final_host = h;
			}
		}
	}
	return result;
}

function classify_download_stage(curl_status, http_code, has_proxy, oversized, empty_body) {
	if (oversized || curl_status == 63)
		return "oversize";
	if (curl_status == 28)
		return "timeout";
	if (curl_status == 47)
		return "redirect";
	if (curl_status == 5)
		return has_proxy ? "proxy_dns" : "dns";
	if (curl_status == 6)
		return "dns";
	if (curl_status == 7)
		return has_proxy ? "proxy_connect" : "connect";
	if (curl_status == 35 || curl_status == 51 || curl_status == 58 || curl_status == 60 || curl_status == 77 || curl_status == 83)
		return "tls";
	if (curl_status == 22 && http_code >= 400)
		return "http_" + as_string(http_code);
	if (http_code >= 400)
		return "http_" + as_string(http_code);
	if (curl_status == 0 && empty_body)
		return "empty_body";
	if (has_proxy && (curl_status == 56 || curl_status == 97))
		return "proxy_error";
	return curl_status == 0 ? "ok" : "network_error";
}

function download_route_label(proxy_address, download_section) {
	if (as_string(download_section) != "")
		return "via_section:" + as_string(download_section);
	if (as_string(proxy_address) != "")
		return "via_proxy";
	return "direct";
}

function format_download_diag_summary(diag) {
	if (type(diag) != "object")
		return "";
	let parts = [];
	if (as_string(diag.host) != "")
		push(parts, "host=" + as_string(diag.host));
	if (as_string(diag.download_route) != "")
		push(parts, "route=" + as_string(diag.download_route));
	if (int_or_zero(diag.redirects) > 0) {
		let r = "redirects=" + as_string(diag.redirects);
		if (as_string(diag.redirect_host) != "" && as_string(diag.redirect_host) != as_string(diag.host))
			r += "->" + as_string(diag.redirect_host);
		push(parts, r);
	}
	if (as_string(diag.stage) != "")
		push(parts, "stage=" + as_string(diag.stage));
	if (int_or_zero(diag.http_code) > 0)
		push(parts, "http=" + as_string(diag.http_code));
	return join(", ", parts);
}

function active_core_binary() {
	let variant_marker = trim(as_string(fs.readfile(SB_VARIANT_STATE_FILE)));
	let engine = trim(as_string(uci_core.get(CONFIG_NAME + ".settings.core_engine")));
	let has_tachyon = command_success_from_args([ "sh", "-c", "command -v tachyon-core" ]);
	let has_singbox = command_success_from_args([ "sh", "-c", "command -v sing-box" ]);
	let is_tachyon = has_tachyon && (
		engine == "tachyon-core" ||
		(engine != "" && engine != "tachyon-core" ? variant_marker == "tachyon-core" : (variant_marker == "tachyon-core" || !has_singbox))
	);
	if (is_tachyon)
		return "/usr/bin/tachyon-core";
	if (has_singbox)
		return "/usr/bin/sing-box";
	if (has_tachyon)
		return "/usr/bin/tachyon-core";
	return "";
}

function classify_core_check_error(output) {
	let text = lc(as_string(output));
	if (index(text, "encryption") >= 0 || index(text, "unknown method") >= 0 ||
		index(text, "unsupported method") >= 0 || index(text, "cipher") >= 0)
		return "incompatible_encryption";
	if (index(text, "reality") >= 0 || index(text, "public_key") >= 0 || index(text, "short_id") >= 0)
		return "invalid_reality_config";
	if (index(text, "routing_mark") >= 0)
		return "invalid_routing_mark";
	if (index(text, "transport") >= 0 || index(text, "xhttp") >= 0)
		return "incompatible_transport";
	if (index(text, "tls") >= 0 || index(text, "utls") >= 0 || index(text, "ech") >= 0)
		return "incompatible_tls";
	if (index(text, "unknown field") >= 0)
		return "unsupported_outbound_field";
	if (index(text, "unknown outbound") >= 0 || index(text, "unsupported") >= 0)
		return "unsupported_outbound_type";
	return "core_rejected_outbound";
}

function sanitize_outbound_for_core_check(outbound, forced_tag) {
	let copy = {};
	for (let key, value in outbound) {
		if (key != "remark" && key != "share_link" &&
			key != "__routex_hidden" && key != "__routex_allow_group" && value != null)
			copy[key] = common.strip_null_fields(value);
	}
	if (lc(as_string(copy.type || "")) == "vless" && ("encryption" in copy)) {
		let enc = lc(trim(as_string(copy.encryption)));
		if (enc == "" || enc == "none")
			delete copy.encryption;
	}
	if ("routing_mark" in copy) {
		let parsed_mark = common.parse_routing_mark(copy.routing_mark);
		if (parsed_mark != null)
			copy.routing_mark = parsed_mark;
	}
	if (as_string(forced_tag) != "")
		copy.tag = as_string(forced_tag);
	return copy;
}

function core_check_outbounds(core_bin, outbounds, tmp_cfg_path) {
	let cfg_outbounds = [
		{ type: "direct", tag: "direct" },
		{ type: "direct", tag: "direct-out" },
		{ type: "direct", tag: "bypass-out" },
		{ type: "block", tag: "block" }
	];
	let seen = { direct: true, "direct-out": true, "bypass-out": true, block: true };
	for (let i = 0; i < length(outbounds); i++) {
		let ob = outbounds[i];
		if (type(ob) != "object")
			continue;
		let tag = as_string(ob.tag || ("node-" + i));
		if (seen[tag]) {
			if (tag == "direct" || tag == "direct-out" || tag == "bypass-out" || tag == "block")
				continue;
			tag = tag + "-" + i;
		}
		seen[tag] = true;
		push(cfg_outbounds, sanitize_outbound_for_core_check(ob, tag));
	}
	if (!write_json(tmp_cfg_path, { log: { level: "error" }, outbounds: cfg_outbounds }))
		return { ok: false, output: "failed to write check config" };

	let pipe = fs.popen(command_from_args([ core_bin, "-c", tmp_cfg_path, "check" ]) + " 2>&1", "r");
	if (!pipe) {
		unlink_path(tmp_cfg_path);
		return { ok: false, output: "failed to run core check" };
	}
	let out = as_string(pipe.read("all") || "");
	let status = int(pipe.close());
	if (status > 255)
		status = int(status / 256);
	unlink_path(tmp_cfg_path);
	return { ok: status == 0, output: out };
}

function is_group_outbound_obj(ob) {
	let t = type(ob) == "object" ? lc(as_string(ob.type || "")) : "";
	return t == "urltest" || t == "selector";
}

function is_builtin_outbound_tag(tag_name) {
	tag_name = as_string(tag_name);
	return tag_name == "" || tag_name == "direct" || tag_name == "direct-out" ||
		tag_name == "bypass-out" || tag_name == "block";
}

function is_builtin_only_outbound(ob) {
	let t = type(ob) == "object" ? lc(as_string(ob.type || "")) : "";
	return t == "direct" || t == "block" || t == "dns";
}

function isolate_outbounds_for_active_core(normalized_path, section_label) {
	let doc = read_json(normalized_path);
	if (type(doc) != "object" || type(doc.outbounds) != "array")
		return { ok: false, usable: 0, skipped: 0, skipped_reasons: {} };

	let core_bin = active_core_binary();
	let skipped = int_or_zero(doc.skipped);
	let skipped_reasons = type(doc.skipped_reasons) == "object" ? doc.skipped_reasons : {};
	let outbounds = doc.outbounds;

	if (core_bin == "" || length(outbounds) == 0) {
		return {
			ok: length(outbounds) > 0,
			usable: length(outbounds),
			skipped,
			skipped_reasons
		};
	}

	let tmp_cfg = temp_path(TMP_SUBSCRIPTION_FOLDER, "corecheck", "cfg");
	let core_checks = 0;
	function run_core_check(subset) {
		core_checks++;
		return core_check_outbounds(core_bin, subset, tmp_cfg);
	}

	let batch = run_core_check(outbounds);
	if (batch.ok) {
		return {
			ok: true,
			usable: length(outbounds),
			skipped,
			skipped_reasons,
			core_checks
		};
	}

	let working_outbounds = outbounds;
	let kept = [];
	let isolated_here = 0;

	// Fast class-based bulk pruning: when the active core rejects an entire
	// transport type (e.g. xhttp on sing-box) or outbound type, quarantine all
	// matching nodes in one pass instead of binary-searching every leaf.
	let pruned_classes = {};
	while (!batch.ok && length(working_outbounds) > 0) {
		let m_tr = match(as_string(batch.output || ""), /unknown transport type:\s*([a-zA-Z0-9_-]+)/i);
		let m_ob = !m_tr ? match(as_string(batch.output || ""), /unknown outbound type:\s*([a-zA-Z0-9_-]+)/i) : null;
		let next_working = [];
		let removed = 0;
		if (m_tr && m_tr[1]) {
			let bad_tr = lc(m_tr[1]);
			if (pruned_classes["tr:" + bad_tr])
				break;
			pruned_classes["tr:" + bad_tr] = true;
			for (let ob in working_outbounds) {
				if (type(ob) == "object" && type(ob.transport) == "object" && lc(as_string(ob.transport.type || "")) == bad_tr) {
					skipped++;
					isolated_here++;
					removed++;
					skipped_reasons["incompatible_transport"] = (skipped_reasons["incompatible_transport"] || 0) + 1;
				}
				else {
					push(next_working, ob);
				}
			}
		}
		else if (m_ob && m_ob[1]) {
			let bad_type = lc(m_ob[1]);
			if (pruned_classes["ob:" + bad_type])
				break;
			pruned_classes["ob:" + bad_type] = true;
			for (let ob in working_outbounds) {
				if (type(ob) == "object" && lc(as_string(ob.type || "")) == bad_type) {
					skipped++;
					isolated_here++;
					removed++;
					skipped_reasons["unsupported_protocol"] = (skipped_reasons["unsupported_protocol"] || 0) + 1;
				}
				else {
					push(next_working, ob);
				}
			}
		}
		else {
			break;
		}
		if (removed == 0)
			break;
		working_outbounds = next_working;
		if (length(working_outbounds) == 0)
			break;
		batch = run_core_check(working_outbounds);
	}

	if (batch.ok && length(working_outbounds) > 0) {
		kept = working_outbounds;
	}
	else if (length(working_outbounds) > 0) {
		// Batch check failed: isolate incompatible outbounds via divide-and-conquer
		// binary search so large subscriptions (hundreds of nodes) isolate a handful
		// of bad entries in O(k log N) core invocations instead of O(N).
		let by_tag = {};
		for (let i = 0; i < length(working_outbounds); i++) {
			let ob = working_outbounds[i];
			if (type(ob) == "object") {
				let t = as_string(ob.tag || "");
				if (t != "" && by_tag[t] == null)
					by_tag[t] = i;
			}
		}

		function collect_chain(idx, visiting, acc, acc_set) {
			if (visiting[idx] || acc_set[idx])
				return !visiting[idx];
			let ob = working_outbounds[idx];
			if (type(ob) != "object")
				return false;
			visiting[idx] = true;
			let detour = as_string(ob.detour || "");
			if (detour != "" && !is_builtin_outbound_tag(detour)) {
				let dep_idx = by_tag[detour];
				if (dep_idx == null || !collect_chain(dep_idx, visiting, acc, acc_set)) {
					delete visiting[idx];
					return false;
				}
			}
			delete visiting[idx];
			acc_set[idx] = true;
			push(acc, ob);
			return true;
		}

		let independent_leaves = [];
		let deferred_detours = [];
		let surviving_tags = {};

		// Pass 1: partition leaf outbounds without non-builtin detours so dependent
		// detour chains are accurately reported as broken_detour rather than
		// inheriting their broken target's error reason.
		for (let i = 0; i < length(working_outbounds); i++) {
			let ob = working_outbounds[i];
			if (type(ob) != "object") {
				skipped++;
				isolated_here++;
				skipped_reasons["invalid_outbound"] = (skipped_reasons["invalid_outbound"] || 0) + 1;
				continue;
			}
			if (is_group_outbound_obj(ob)) {
				push(kept, ob);
				continue;
			}
			let detour = as_string(ob.detour || "");
			if (detour != "" && !is_builtin_outbound_tag(detour)) {
				push(deferred_detours, i);
				continue;
			}
			push(independent_leaves, ob);
		}

		function isolate_leaf_slice(items, known_failed) {
			let n = length(items);
			if (n == 0)
				return;
			if (!known_failed) {
				let sc = run_core_check(items);
				if (sc.ok) {
					for (let ob in items) {
						push(kept, ob);
						let t = as_string(ob.tag || "");
						if (t != "")
							surviving_tags[t] = true;
					}
					return;
				}
				if (n == 1) {
					let reason = classify_core_check_error(sc.output);
					skipped++;
					isolated_here++;
					skipped_reasons[reason] = (skipped_reasons[reason] || 0) + 1;
					return;
				}
			}
			else if (n == 1) {
				let sc = run_core_check(items);
				if (sc.ok) {
					push(kept, items[0]);
					let t = as_string(items[0].tag || "");
					if (t != "")
						surviving_tags[t] = true;
				}
				else {
					let reason = classify_core_check_error(sc.output);
					skipped++;
					isolated_here++;
					skipped_reasons[reason] = (skipped_reasons[reason] || 0) + 1;
				}
				return;
			}
			let mid = int(n / 2);
			let left = [];
			let right = [];
			for (let i = 0; i < mid; i++)
				push(left, items[i]);
			for (let i = mid; i < n; i++)
				push(right, items[i]);
			isolate_leaf_slice(left, false);
			isolate_leaf_slice(right, false);
		}

		let leaves_known_failed = length(independent_leaves) == length(working_outbounds) && length(independent_leaves) > 1;
		isolate_leaf_slice(independent_leaves, leaves_known_failed);

		// Pass 2: validate outbounds with detour chains only if every target in the chain survived.
		let pending_detours = deferred_detours;
		while (length(pending_detours) > 0) {
			let next_pending = [];
			let resolved_any = false;
			for (let idx in pending_detours) {
				let ob = working_outbounds[idx];
				let detour = as_string(ob.detour || "");
				if (!surviving_tags[detour]) {
					let dep_idx = by_tag[detour];
					let dep_still_pending = false;
					if (dep_idx != null) {
						for (let p in pending_detours) {
							if (p == dep_idx && p != idx) {
								dep_still_pending = true;
								break;
							}
						}
					}
					if (dep_still_pending) {
						push(next_pending, idx);
						continue;
					}
					skipped++;
					isolated_here++;
					skipped_reasons["broken_detour"] = (skipped_reasons["broken_detour"] || 0) + 1;
					resolved_any = true;
					continue;
				}
				let chain = [];
				if (!collect_chain(idx, {}, chain, {})) {
					skipped++;
					isolated_here++;
					skipped_reasons["broken_detour"] = (skipped_reasons["broken_detour"] || 0) + 1;
					resolved_any = true;
					continue;
				}
				let sc = run_core_check(chain);
				if (sc.ok) {
					push(kept, ob);
					let t = as_string(ob.tag || "");
					if (t != "")
						surviving_tags[t] = true;
				}
				else {
					let reason = classify_core_check_error(sc.output);
					skipped++;
					isolated_here++;
					skipped_reasons[reason] = (skipped_reasons[reason] || 0) + 1;
				}
				resolved_any = true;
			}
			if (!resolved_any) {
				for (let idx in next_pending) {
					skipped++;
					isolated_here++;
					skipped_reasons["broken_detour"] = (skipped_reasons["broken_detour"] || 0) + 1;
				}
				break;
			}
			pending_detours = next_pending;
		}
	}

	// Cascade-prune detours and groups referencing any isolated outbound.
	while (true) {
		let retained_tags = {};
		for (let ob in kept) {
			let t = as_string(ob.tag || "");
			if (t != "")
				retained_tags[t] = true;
		}
		let next = [];
		let changed = false;
		for (let ob in kept) {
			let detour = as_string(ob.detour || "");
			if (detour != "" && !is_builtin_outbound_tag(detour) && !retained_tags[detour]) {
				skipped++;
				isolated_here++;
				skipped_reasons["broken_detour"] = (skipped_reasons["broken_detour"] || 0) + 1;
				changed = true;
				continue;
			}
			if (is_group_outbound_obj(ob) && type(ob.outbounds) == "array") {
				let members = [];
				for (let m in ob.outbounds) {
					m = as_string(m);
					if (m != "" && (retained_tags[m] || is_builtin_outbound_tag(m)))
						push(members, m);
				}
				if (length(members) == 0) {
					skipped++;
					isolated_here++;
					skipped_reasons["empty_group"] = (skipped_reasons["empty_group"] || 0) + 1;
					changed = true;
					continue;
				}
				ob.outbounds = members;
				if (lc(as_string(ob.type || "")) == "selector" && ob.default != null) {
					let def = as_string(ob.default);
					let found = false;
					for (let m in members) {
						if (m == def) { found = true; break; }
					}
					if (!found)
						ob.default = members[0];
				}
			}
			push(next, ob);
		}
		kept = next;
		if (!changed)
			break;
	}

	// Ensure at least one real proxy outbound (not just direct/block/dns) remains.
	let usable_proxy_count = 0;
	for (let ob in kept) {
		if (!is_builtin_only_outbound(ob) && !is_group_outbound_obj(ob))
			usable_proxy_count++;
	}

	if (usable_proxy_count == 0) {
		log_message("Subscription for '" + as_string(section_label) + "' has no usable proxy outbounds for active core (skipped " + skipped + ", core_checks=" + core_checks + ": " + format_skipped_reasons(skipped_reasons) + ")", "warn");
		return { ok: false, usable: 0, skipped, skipped_reasons, core_checks };
	}

	let final_check = run_core_check(kept);
	if (!final_check.ok) {
		// Drop any group that itself failed core check while keeping valid leaf proxies.
		let leaves = [];
		let groups = [];
		for (let ob in kept) {
			if (is_group_outbound_obj(ob))
				push(groups, ob);
			else
				push(leaves, ob);
		}
		let valid_kept = [];
		for (let ob in leaves)
			push(valid_kept, ob);
		for (let g in groups) {
			let test_set = [];
			for (let ob in leaves)
				push(test_set, ob);
			push(test_set, g);
			let gc = run_core_check(test_set);
			if (gc.ok) {
				push(valid_kept, g);
			}
			else {
				skipped++;
				isolated_here++;
				skipped_reasons["incompatible_group"] = (skipped_reasons["incompatible_group"] || 0) + 1;
			}
		}
		kept = valid_kept;
		final_check = run_core_check(kept);
		if (!final_check.ok) {
			return { ok: false, usable: 0, skipped, skipped_reasons, core_checks };
		}
	}

	doc.outbounds = kept;
	doc.skipped = skipped;
	if (length(keys(skipped_reasons)) > 0)
		doc.skipped_reasons = skipped_reasons;
	if (!write_json(normalized_path, doc))
		return { ok: false, usable: 0, skipped, skipped_reasons, core_checks };

	if (isolated_here > 0) {
		log_message("Isolated " + isolated_here + " incompatible node(s) for '" + as_string(section_label) +
			"' (kept " + usable_proxy_count + " valid, core_checks=" + core_checks + "): " + format_skipped_reasons(skipped_reasons), "warn");
	}

	return {
		ok: true,
		usable: usable_proxy_count,
		skipped,
		skipped_reasons,
		core_checks
	};
}

function download_subscription(url, filepath, http_proxy_address, headers_filepath, effective_user_agent, effective_hwid, device_headers, deadline, minimal_headers) {
	let retries = 3;
	let wait_seconds = 2;
	let timeout = 15;
	let stamp = clock();
	let suffix = sprintf(".part.%d.%d", stamp[0], stamp[1]);
	let tmpfile = filepath + suffix;
	let headers_tmpfile = (headers_filepath != "" ? headers_filepath : filepath + ".hdr") + suffix;
	let host = sanitize_url_host(url);
	let last_diag = {
		status: 1,
		curl_code: 1,
		http_code: 0,
		redirects: 0,
		host,
		redirect_host: "",
		stage: "network_error"
	};

	unlink_path(tmpfile);
	unlink_path(headers_tmpfile);

	for (let attempt = 1; attempt <= retries; attempt++) {
		let remaining = deadline - int(clock(true)[0]);
		if (remaining <= 0) {
			last_diag.status = 28;
			last_diag.curl_code = 28;
			last_diag.stage = "timeout";
			return last_diag;
		}
		let args = [
			"curl", "-fL", "-sS",
			"--max-time", min(30, remaining),
			"--max-filesize", subscription_io.SOURCE_LIMIT,
			"--max-redirs", "10",
			"--connect-timeout", timeout,
			"--speed-time", timeout,
			"--speed-limit", "1"
		];

		if (http_proxy_address != "") {
			push(args, "-x");
			push(args, "http://" + http_proxy_address);
		}
		push(args, "-D");
		push(args, headers_tmpfile);

		let request_headers = [
			"User-Agent: " + get_subscription_user_agent(effective_user_agent)
		];
		if (!minimal_headers) {
			push(request_headers, "X-HWID: " + get_subscription_hwid(effective_hwid));
			for (let header in device_request_headers(device_headers))
				push(request_headers, header);
		}
		for (let header in request_headers) {
			push(args, "-H");
			push(args, header);
		}
		push(args, url);

		let pipe = fs.popen(command_from_args(args) + " 2>/dev/null", "r"), output = fs.open(tmpfile, "w");
		let copied = { ok: false, bytes: 0, too_large: false };
		if (pipe && output && fs.chmod(tmpfile, 384))
			copied = subscription_io.copy_stream(pipe, output, subscription_io.SOURCE_LIMIT);
		let closed = output ? output.close() : false;
		let status = pipe ? int(pipe.close()) : 1;
		if (status > 255)
			status = int(status / 256);
		let oversized = copied.too_large || status == 63 ||
			subscription_io.exceeds_limit(headers_tmpfile, subscription_io.HEADER_LIMIT);
		let hdr_diag = parse_http_headers_diag(headers_tmpfile, host);
		let empty_body = status == 0 && (!copied.bytes || copied.bytes <= 0);

		last_diag = {
			status: status,
			curl_code: status,
			http_code: hdr_diag.http_code,
			redirects: hdr_diag.redirects,
			host: host,
			redirect_host: hdr_diag.final_host != host ? hdr_diag.final_host : "",
			stage: classify_download_stage(status, hdr_diag.http_code, http_proxy_address != "", oversized, empty_body)
		};

		if (status == 0 && copied.ok && closed && !oversized && copied.bytes > 0 &&
			subscription_io.complete_file(tmpfile, copied.bytes) && move_file(tmpfile, filepath)) {
			if (headers_filepath != "") {
				if (file_nonempty(headers_tmpfile))
					move_file(headers_tmpfile, headers_filepath);
				else {
					unlink_path(headers_filepath);
					unlink_path(headers_tmpfile);
				}
			}
			else {
				unlink_path(headers_tmpfile);
			}
			last_diag.status = 0;
			last_diag.stage = "ok";
			return last_diag;
		}

		unlink_path(tmpfile);
		unlink_path(headers_tmpfile);

		if (oversized) {
			last_diag.status = 63;
			last_diag.stage = "oversize";
			return last_diag;
		}
		if (int(clock(true)[0]) >= deadline) {
			last_diag.status = 28;
			last_diag.stage = "timeout";
			return last_diag;
		}

		if (status == 5 || status == 6) {
			last_diag.status = 6;
			break;
		}
		if (hdr_diag.http_code == 400 || hdr_diag.http_code == 401 || hdr_diag.http_code == 403 ||
			hdr_diag.http_code == 404 || hdr_diag.http_code == 406 || hdr_diag.http_code == 410) {
			// Deterministic client/auth/not-found response: do not waste retries on same profile.
			last_diag.status = 1;
			break;
		}

		if (attempt < retries)
			system("sleep " + min(wait_seconds, max(0, deadline - int(clock(true)[0]))));
	}

	unlink_path(tmpfile);
	unlink_path(headers_tmpfile);
	if (last_diag.status != 6 && last_diag.status != 28 && last_diag.status != 63)
		last_diag.status = 1;
	return last_diag;
}

function copy_valid_metadata_output(metadata_tmpfile, metadata_output_path) {
	if (metadata_output_path == null || metadata_output_path == "")
		return;

	if (file_nonempty(metadata_tmpfile) && object_has_extra_keys(metadata_tmpfile))
		copy_file(metadata_tmpfile, metadata_output_path) || unlink_path(metadata_output_path);
	else
		unlink_path(metadata_output_path);
}

function copy_persistent_metadata_output(source_section, metadata_output_path) {
	if (metadata_output_path == null || metadata_output_path == "")
		return;

	let own = subscription_bundle.inspect(source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section));
	if (!own.present)
		own = subscription_bundle.inspect(source_json_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, source_section));
	if (own.present) {
		if (own.valid && valid_metadata_object(own.value.metadata))
			write_json(metadata_output_path, own.value.metadata) || unlink_path(metadata_output_path);
		else
			unlink_path(metadata_output_path);
		return;
	}
	let metadata_path = persistent_metadata_path(source_section);
	if (file_nonempty(metadata_path) && object_has_extra_keys(metadata_path))
		copy_file(metadata_path, metadata_output_path) || unlink_path(metadata_output_path);
}

function subscription_config_is_current(section_name_value, subscription_url, subscription_user_agent, subscription_hwid, sections, subscription_device_headers_signature) {
	section_name_value = as_string(section_name_value);
	if (substr(section_name_value, 0, 8) == "catalog-") {
		let sub_id = substr(section_name_value, 8);
		let sub = connections.catalog_subscription(sub_id);
		if (type(sub) == "object") {
			let parsed = subscription_source_profile({}, { sub_id, subscription: sub, url: option(sub, "url", "") });
			if (type(parsed) == "object" && parsed.valid === true &&
				as_string(parsed.url) == as_string(subscription_url) &&
				as_string(parsed.user_agent) == as_string(subscription_user_agent) &&
				as_string(parsed.hwid) == as_string(subscription_hwid) &&
				as_string(parsed.device_headers_signature) == as_string(subscription_device_headers_signature))
				return true;
		}
		return false;
	}

	let section = find_section(sections, section_name_value);
	for (let binding in connections.subscription_bindings(section)) {
		let parsed = subscription_source_profile(section, binding);
		if (type(parsed) == "object" && parsed.valid === true &&
			as_string(parsed.url) == as_string(subscription_url) &&
			as_string(parsed.user_agent) == as_string(subscription_user_agent) &&
			as_string(parsed.hwid) == as_string(subscription_hwid) &&
			as_string(parsed.device_headers_signature) == as_string(subscription_device_headers_signature))
			return true;
	}

	return false;
}

function get_subscription_download_proxy_address(section_name_value, sections, parsed, phase) {
	let download_section = as_string(object_or_empty(parsed).download_section);
	if (download_section == "" || download_section == as_string(section_name_value))
		return "";

	let port = connections.subscription_download_target_port(sections, download_section, int(SB_SERVICE_MIXED_INBOUND_PORT));
	if (port <= 0)
		return "";

	if (!sing_box_service_running()) {
		if (phase == "startup")
			log_message("Subscription source for rule '" + section_name_value + "' is configured to download via rule '" + download_section + "', but sing-box is not running yet; downloading it directly during startup", "warn");
		else
			log_message("Subscription source for rule '" + section_name_value + "' is configured to download via rule '" + download_section + "', but sing-box service proxy is not running; downloading it directly", "warn");
		return "";
	}

	let address = SB_SERVICE_MIXED_INBOUND_ADDRESS + ":" + as_string(port);
	log_message("Downloading subscription for rule '" + section_name_value + "' via service proxy " + address, "debug");
	return address;
}

function download_subscription_into_cache(section_name_value, subscription_url, subscription_json_path, subscription_url_cache_path, service_proxy_address_value, subscription_user_agent, subscription_hwid, source_index, cache_section, metadata_output_path, sections, subscription_device_headers, download_section_name) {
	ensure_dir(TMP_SUBSCRIPTION_FOLDER);
	let subscription_user_agent_cache_path = source_user_agent_path(TMP_SUBSCRIPTION_FOLDER, cache_section);
	let subscription_hwid_cache_path = source_hwid_path(TMP_SUBSCRIPTION_FOLDER, cache_section);
	let subscription_device_headers_cache_path = source_device_headers_path(TMP_SUBSCRIPTION_FOLDER, cache_section);
	let raw_tmpfile = temp_path(TMP_SUBSCRIPTION_FOLDER, cache_section, "download");
	let headers_tmpfile = temp_path(TMP_SUBSCRIPTION_FOLDER, cache_section, "headers");
	let normalized_tmpfile = temp_path(TMP_SUBSCRIPTION_FOLDER, cache_section, "normalized");
	let metadata_tmpfile = temp_path(TMP_SUBSCRIPTION_FOLDER, cache_section, "metadata");
	let cached_user_agent = read_text(subscription_user_agent_cache_path);
	let default_user_agent = get_subscription_user_agent("");
	let subscription_device_headers_signature = connections.device_headers_signature(subscription_device_headers);
	let parser = subscription_parser();
	let host = sanitize_url_host(subscription_url);
	let route_label = download_route_label(service_proxy_address_value, download_section_name);
	last_download_diag = {
		host,
		redirect_host: "",
		redirects: 0,
		download_route: route_label,
		stage: "init",
		http_code: 0,
		skipped_count: 0,
		skipped_reasons: {}
	};
	// One budget spans every retry and automatic request-profile fallback.
	let budget = int(getenv("ROUTEX_SUBSCRIPTION_DOWNLOAD_BUDGET") || "90");
	if (budget < 1 || budget > 90)
		budget = 90;
	let deadline = int(clock(true)[0]) + budget;

	let attempt_index = 0;
	for (let effective_user_agent in user_agent_candidates(subscription_user_agent, cached_user_agent, default_user_agent)) {
		attempt_index++;
		unlink_path(raw_tmpfile);
		unlink_path(headers_tmpfile);
		unlink_path(normalized_tmpfile);
		unlink_path(metadata_tmpfile);

		let effective_hwid = get_subscription_hwid(subscription_hwid);
		let minimal_headers = subscription_user_agent == "" && effective_user_agent == "curl/8.0";
		let dl = download_subscription(subscription_url, raw_tmpfile, service_proxy_address_value, headers_tmpfile, effective_user_agent, effective_hwid, subscription_device_headers, deadline, minimal_headers);
		let download_status = dl.status;
		last_download_diag = {
			host: dl.host || host,
			redirect_host: dl.redirect_host || "",
			redirects: int_or_zero(dl.redirects),
			download_route: route_label,
			stage: dl.stage || "network_error",
			http_code: int_or_zero(dl.http_code),
			skipped_count: 0,
			skipped_reasons: {}
		};
		let diag_text = format_download_diag_summary(last_download_diag);

		if (download_status != 0) {
			if (metadata_output_path != "")
				unlink_path(metadata_output_path);
			if (download_status == 63) {
				log_message("Subscription response exceeds size limit for rule '" + section_name_value + "' [" + diag_text + "]; keeping the working cache", "error");
				break;
			}
			if (int(clock(true)[0]) >= deadline) {
				last_download_diag.stage = "timeout";
				log_message("Subscription download time budget exhausted for rule '" + section_name_value + "' [" + format_download_diag_summary(last_download_diag) + "]; keeping the working cache", "error");
				break;
			}
			if (download_status == 6) {
				log_message("Subscription download failed for rule '" + section_name_value + "' [" + diag_text + "]; compatibility retries skipped", "warn");
				break;
			}
			if (dl.http_code == 404 || dl.http_code == 410) {
				log_message("Subscription download failed for rule '" + section_name_value + "' [" + diag_text + "]; resource not found", "warn");
				break;
			}
			if (dl.stage == "connect" || dl.stage == "proxy_connect" || dl.stage == "tls") {
				log_message("Subscription download failed for rule '" + section_name_value + "' [" + diag_text + "]; skipping UA compatibility retries", "warn");
				break;
			}
			else if (subscription_user_agent != "")
				log_message("Subscription download failed for rule '" + section_name_value + "' with the configured request profile [" + diag_text + "]", "warn");
			else
				log_message("Subscription download attempt " + attempt_index + " failed for rule '" + section_name_value + "' [" + diag_text + "]; trying another compatibility profile", "warn");
			continue;
		}

		if (parser.content_is_gzip(raw_tmpfile)) {
			if (!parser.try_decode_gzip_content_file(raw_tmpfile)) {
				last_download_diag.stage = "gzip_decode";
				log_message("Cannot decode subscription within size limit for rule '" + section_name_value + "' [" + format_download_diag_summary(last_download_diag) + "]; keeping the working cache", "error");
				break;
			}
			log_message("Decoded gzip-compressed subscription body for rule '" + section_name_value + "'", "info");
		}

		parser.extract_ui_metadata_file(headers_tmpfile, raw_tmpfile, metadata_tmpfile) || unlink_path(metadata_tmpfile);
		copy_valid_metadata_output(metadata_tmpfile, metadata_output_path);

		if (!parser.normalize_content_validated(raw_tmpfile, normalized_tmpfile)) {
			last_download_diag.stage = "parse_invalid";
			if (metadata_output_path != "")
				unlink_path(metadata_output_path);
			if (subscription_user_agent != "")
				log_message("Downloaded subscription for rule '" + section_name_value + "' is invalid with the configured request profile [" + format_download_diag_summary(last_download_diag) + "]", "error");
			else
				log_message("Downloaded subscription for rule '" + section_name_value + "' is invalid [" + format_download_diag_summary(last_download_diag) + "]; trying another compatibility profile", "warn");
			continue;
		}

		let iso = isolate_outbounds_for_active_core(normalized_tmpfile, section_name_value);
		last_download_diag.skipped_count = int_or_zero(iso.skipped);
		last_download_diag.skipped_reasons = type(iso.skipped_reasons) == "object" ? iso.skipped_reasons : {};
		last_download_diag.core_checks = int_or_zero(iso.core_checks);
		if (!iso.ok || iso.usable <= 0) {
			last_download_diag.stage = "no_usable_outbounds";
			if (metadata_output_path != "")
				unlink_path(metadata_output_path);
			log_message("No usable outbounds remained after core compatibility isolation for rule '" + section_name_value + "' [" + format_download_diag_summary(last_download_diag) + "]; keeping the working cache", "error");
			break;
		}

		if (!subscription_share_link.populate_subscription_file(normalized_tmpfile))
			log_message("Failed to cache direct proxy links for subscription rule '" + section_name_value + "'", "warn");
		if (subscription_io.exceeds_limit(normalized_tmpfile, subscription_io.CACHE_LIMIT)) {
			last_download_diag.stage = "oversize";
			log_message("Normalized subscription exceeds size limit for rule '" + section_name_value + "'; keeping the working cache", "error");
			break;
		}

		if (!subscription_config_is_current(section_name_value, subscription_url, subscription_user_agent, subscription_hwid, sections, subscription_device_headers_signature)) {
			log_message("Subscription source settings changed while updating rule '" + section_name_value + "'; discarding superseded download", "warn");
			if (metadata_output_path != "")
				unlink_path(metadata_output_path);
			unlink_path(raw_tmpfile);
			unlink_path(headers_tmpfile);
			unlink_path(normalized_tmpfile);
			unlink_path(metadata_tmpfile);
			return 4;
		}

		let previous = source_identity(TMP_SUBSCRIPTION_FOLDER, cache_section);
		let record = make_source_record(subscription_url, effective_user_agent, effective_hwid,
										subscription_device_headers_signature, metadata_tmpfile, previous);
		if (!valid_metadata_object(record.metadata)) {
			let persistent = source_identity(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, cache_section);
			if (!subscription_bundle.inspect(subscription_json_path).present &&
				subscription_bundle.identity_matches(persistent, record) && valid_metadata_object(persistent.metadata))
				record.metadata = persistent.metadata;
		}
		let unchanged = file_nonempty(subscription_json_path) &&
			parser.runtime_outbounds_equal(normalized_tmpfile, subscription_json_path);
		if (!publish_source(TMP_SUBSCRIPTION_FOLDER, cache_section, normalized_tmpfile, record)) {
			last_download_diag.stage = "commit_failed";
			log_message("Failed to commit subscription source for rule '" + section_name_value + "'; keeping the working cache", "error");
			if (metadata_output_path != "")
				unlink_path(metadata_output_path);
			unlink_path(raw_tmpfile);
			unlink_path(headers_tmpfile);
			unlink_path(normalized_tmpfile);
			unlink_path(metadata_tmpfile);
			return 1;
		}

		persist_subscription_cache(cache_section, subscription_json_path, subscription_url, effective_user_agent, effective_hwid, metadata_tmpfile, subscription_device_headers_signature) ||
			log_message("Failed to persist last working subscription cache for source '" + cache_section + "'", "warn");
		if (!file_nonempty(metadata_output_path))
			copy_persistent_metadata_output(cache_section, metadata_output_path);
		unlink_path(raw_tmpfile);
		unlink_path(headers_tmpfile);
		unlink_path(normalized_tmpfile);
		unlink_path(metadata_tmpfile);
		last_download_diag.stage = "ok";
		log_subscription_source_summary(section_name_value, source_index, subscription_json_path, unchanged ? "runtime-unchanged" : "imported");
		return unchanged ? 2 : 0;
	}

	if (metadata_output_path != "")
		unlink_path(metadata_output_path);
	unlink_path(raw_tmpfile);
	unlink_path(headers_tmpfile);
	unlink_path(normalized_tmpfile);
	unlink_path(metadata_tmpfile);
	let final_diag = format_download_diag_summary(last_download_diag);
	if (subscription_user_agent != "")
		log_message("Configured subscription request profile for rule '" + section_name_value + "' did not produce valid proxy entries [" + final_diag + "]", "error");
	else
		log_message("No compatible subscription request profile produced valid proxy entries for rule '" + section_name_value + "' [" + final_diag + "]", "error");
	return 1;
}

function cached_source_status(source_section, parsed, legacy_source_section) {
	restore_persistent_subscription_cache(
		source_section,
		TMP_SUBSCRIPTION_FOLDER,
		ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR,
		parsed.url,
		parsed.user_agent,
		parsed.hwid,
		get_subscription_user_agent(""),
		parsed.device_headers_signature,
		legacy_source_section
	);

	let json_path = source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section);
	let url_path = source_url_path(TMP_SUBSCRIPTION_FOLDER, source_section);
	let user_agent_path = source_user_agent_path(TMP_SUBSCRIPTION_FOLDER, source_section);
	let hwid_path = source_hwid_path(TMP_SUBSCRIPTION_FOLDER, source_section);
	let device_headers_path = source_device_headers_path(TMP_SUBSCRIPTION_FOLDER, source_section);
	let had_usable_cache = subscription_cache_is_usable(json_path);
	if (!had_usable_cache && !subscription_io.exceeds_limit(json_path, subscription_io.CACHE_LIMIT))
		unlink_path(json_path);

	let identity = source_identity(TMP_SUBSCRIPTION_FOLDER, source_section) || {};
	let cached_url = identity.url || "", cached_user_agent = identity.user_agent || "";
	let cached_hwid = identity.hwid || "", cached_device_headers = identity.device_headers || "";
	if (had_usable_cache &&
		!source_cache_profile_matches(parsed, cached_url, cached_user_agent, cached_hwid, get_subscription_user_agent(""), cached_device_headers)) {
		remove_subscription_source_runtime_cache(source_section);
		return {
			usable: false,
			current: false,
			cached_url: "",
			cached_user_agent: "",
			cached_hwid: "",
			cached_device_headers: ""
		};
	}

	return {
		usable: had_usable_cache,
		current: had_usable_cache,
		cached_url,
		cached_user_agent,
		cached_hwid,
		cached_device_headers
	};
}

function update_subscription_source(section_name_value, index_value, entry, phase, metadata_output_path) {
	ensure_runtime_dirs();
	let sections = uci_sections();
	let settings = uci_named_section("settings");
	let index = int(index_value || 0);
	let section = find_section(sections, section_name_value);
	let parsed = subscription_source_profile(section, entry);
	if (type(parsed) != "object" || parsed.valid !== true) {
		log_message("Invalid subscription URL in rule '" + section_name_value + "': " + as_string(parsed.error || "Invalid subscription source entry"), "error");
		return 1;
	}

	let source_section = connections.subscription_cache_id(section_name_value, index, type(entry) == "object" ? entry : null);
	let legacy_key = connections.subscription_legacy_cache_key(section_name_value, index, type(entry) == "object" ? entry : null);
	let status = cached_source_status(source_section, parsed, legacy_key);
	if (status.usable && !status.current) {
		log_message("Discarding stale subscription cache for rule '" + section_name_value + "' source '" + index + "' because source settings changed", "info");
		remove_subscription_source_runtime_cache(source_section);
	}

	let proxy = get_subscription_download_proxy_address(section_name_value, sections, parsed, phase || "runtime");
	return download_subscription_into_cache(
		section_name_value,
		parsed.url,
		source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		source_url_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		proxy,
		parsed.user_agent,
		parsed.hwid,
		index,
		source_section,
		as_string(metadata_output_path),
		sections,
		parsed.device_headers,
		parsed.download_section
	);
}

function subscription_update_timestamp_path(section_name_value) {
	return ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR + "/" + as_string(section_name_value) + ".timestamp";
}

function current_timestamp_value() {
	let value = trim(command_output_from_args([ "date", "+%s" ]));
	return unsigned_number(value) == null ? "" : value;
}

function write_subscription_update_timestamp(section_name_value) {
	let timestamp = current_timestamp_value();
	if (timestamp == "")
		return;

	ensure_dir(ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR);
	write_file(subscription_update_timestamp_path(section_name_value), timestamp + "\n");
}

function subscription_update_due_result(section) {
	section = object_or_empty(section);
	let interval = section_subscription_update_interval(section);
	if (interval == "")
		return 1;

	let seconds = duration_to_seconds_value(interval);
	if (seconds == null) {
		log_message("Invalid subscription_update_interval value for rule '" + section_name(section) + "': " + interval, "error");
		return 2;
	}

	return update_due_status(current_timestamp_value(), file_first_line_value(subscription_update_timestamp_path(section_name(section))), seconds);
}

function finalize_subscription_section_metadata(section_name_value, metadata_tmpfile, superseded) {
	if (as_string(metadata_tmpfile) == "")
		return;

	if (!superseded) {
		if (length(array_or_empty(read_json(metadata_tmpfile))) > 0)
			write_subscription_metadata(ROUTEX_SECTION_CACHE_DIR, ROUTEX_RUNTIME_CACHE_FORMAT, section_name_value, metadata_tmpfile);
		else
			write_subscription_metadata(ROUTEX_SECTION_CACHE_DIR, ROUTEX_RUNTIME_CACHE_FORMAT, section_name_value, "");
	}

	unlink_path(metadata_tmpfile);
}

function update_count_summary(updated, unchanged, failed) {
	let parts = [];
	if (updated > 0)
		push(parts, count_label(updated, "source updated", "sources updated"));
	if (unchanged > 0)
		push(parts, count_label(unchanged, "source unchanged", "sources unchanged"));
	if (failed > 0)
		push(parts, count_label(failed, "source failed", "sources failed"));
	return length(parts) > 0 ? join(", ", parts) : "no subscription sources checked";
}

function subscription_update_section(section, force) {
	section = object_or_empty(section);
	if (!section_is_subscription_proxy(section))
		return 3;

	let section_name_value = section_name(section);
	if (!force) {
		let due_result = subscription_update_due_result(section);
		if (due_result == 1)
			return 3;
		if (due_result != 0)
			return 1;
	}

	ensure_runtime_dirs();
	log_message("Updating subscriptions for rule '" + section_name_value + "'", "info");

	let metadata_tmpfile = temp_path(TMP_SUBSCRIPTION_FOLDER, section_name_value, "metadata-section");
	write_json(metadata_tmpfile, []);

	let changed = 0;
	let unchanged = 0;
	let failed = 0;
	let superseded = 0;
	let total = 0;

	for (let binding in connections.subscription_bindings(section)) {
		total++;
		if (!force && !connections.subscription_update_enabled(section, binding))
			continue;
		let source_section = connections.subscription_cache_id(section_name_value, total, binding);
		let metadata_output_path = temp_path(TMP_SUBSCRIPTION_FOLDER, source_section, "metadata-output");
		let update_result = update_subscription_source(section_name_value, total, binding, "runtime", metadata_output_path);

		if (update_result == 0) {
			append_metadata_file(metadata_tmpfile, metadata_output_path, total, source_section);
			changed++;
		}
		else if (update_result == 2) {
			append_metadata_file(metadata_tmpfile, metadata_output_path, total, source_section);
			unchanged++;
		}
		else if (update_result == 4) {
			superseded++;
		}
		else {
			append_available_cached_metadata(metadata_tmpfile, section_name_value, total, source_section);
			failed++;
		}

		unlink_path(metadata_output_path);
	}

	if (total == 0) {
		unlink_path(metadata_tmpfile);
		log_message("Subscription URL is not set for rule '" + section_name_value + "'", "info");
		return 1;
	}

	let update_result = 2;
	if (changed > 0)
		update_result = 0;
	else if (failed > 0)
		update_result = 1;
	else if (superseded > 0)
		update_result = 4;

	finalize_subscription_section_metadata(section_name_value, metadata_tmpfile, superseded > 0);

	if (update_result == 0) {
		write_subscription_update_timestamp(section_name_value);
		log_message("Subscription update for rule '" + section_name_value + "' completed: " + update_count_summary(changed, unchanged, failed), "info");
	}
	else if (update_result == 2) {
		write_subscription_update_timestamp(section_name_value);
		log_message("Subscription update for rule '" + section_name_value + "' completed: no changes (" + count_label(unchanged, "source checked", "sources checked") + ")", "info");
	}
	else if (update_result == 4) {
		log_message("Subscription update for rule '" + section_name_value + "' was superseded by newer URLs", "info");
	}
	else {
		log_message("Subscription update for rule '" + section_name_value + "' failed: " + update_count_summary(changed, unchanged, failed), "warn");
	}

	return update_result;
}

function source_index_number(value) {
	value = as_string(value);
	if (value == "" || match(value, /[^0-9]/) != null)
		return null;

	let result = int(value);
	return result > 0 ? result : null;
}

function subscription_update_selected_source(sections, section_name_value, source_index_value, force) {
	if (!cache_section_is_safe(section_name_value)) {
		log_message("Invalid subscription rule name", "error");
		return 1;
	}

	let source_index = source_index_number(source_index_value);
	if (source_index == null) {
		log_message("Invalid subscription source index for rule '" + section_name_value + "'", "error");
		return 1;
	}

	let section = find_section(sections, section_name_value);
	if (!section_is_subscription_proxy(section)) {
		log_message("Rule '" + section_name_value + "' has no subscription sources", "info");
		return 1;
	}

	if (!force) {
		let due_result = subscription_update_due_result(section);
		if (due_result == 1)
			return 3;
		if (due_result != 0)
			return 1;
	}

	ensure_runtime_dirs();
	log_message("Updating subscription source " + source_index + " for rule '" + section_name_value + "'", "info");

	let current_index = 0;
	let selected_entry = null;
	for (let binding in connections.subscription_bindings(section)) {
		current_index++;
		if (current_index == source_index) {
			selected_entry = binding;
			break;
		}
	}

	if (selected_entry == null) {
		log_message("Subscription source '" + source_index + "' was not found for rule '" + section_name_value + "'", "info");
		return 1;
	}

	let source_section = connections.subscription_cache_id(section_name_value, source_index, selected_entry);
	let metadata_output_path = temp_path(TMP_SUBSCRIPTION_FOLDER, source_section, "metadata-output");
	let update_result = update_subscription_source(section_name_value, source_index, selected_entry, "runtime", metadata_output_path);

	if (update_result == 0 || update_result == 2)
		write_source_metadata(
			ROUTEX_SECTION_CACHE_DIR,
			ROUTEX_RUNTIME_CACHE_FORMAT,
			section_name_value,
			source_index,
			source_section,
			metadata_output_path,
			ROUTEX_SUBSCRIPTION_METADATA_DIR + "/" + section_name_value + ".json"
		);

	unlink_path(metadata_output_path);

	if (update_result == 0) {
		write_subscription_update_timestamp(section_name_value);
	}
	else if (update_result == 2) {
		write_subscription_update_timestamp(section_name_value);
	}
	else if (update_result == 4) {
		log_message("Subscription source '" + source_index + "' update for rule '" + section_name_value + "' was superseded by newer URLs", "info");
	}
	else {
		log_message("Failed to download subscription source '" + source_index + "' for rule '" + section_name_value + "'", "info");
	}

	return update_result;
}

function empty_subscription_update_summary() {
	return {
		updated: 0,
		failed: 0,
		unchanged: 0,
		superseded: 0
	};
}

function add_subscription_update_result(summary, result) {
	if (result == 0)
		summary.updated++;
	else if (result == 1)
		summary.failed++;
	else if (result == 2)
		summary.unchanged++;
	else if (result == 4)
		summary.superseded++;
}

function print_subscription_update_summary(summary) {
	print(summary.updated, "\t", summary.failed, "\t", summary.unchanged, "\t", summary.superseded, "\n");
}

function catalog_status_path(sub_id) {
	return ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR + "/catalog-" + as_string(sub_id) + ".status.json";
}

function write_catalog_subscription_status(sub_id, status_value, reason, detail, extra) {
	sub_id = as_string(sub_id);
	if (sub_id == "" || !cache_section_is_safe("catalog-" + sub_id))
		return;
	ensure_dir(ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR);
	let payload = {
		sub_id,
		status: as_string(status_value),
		reason: as_string(reason || ""),
		detail: as_string(detail || ""),
		updated_at: current_timestamp_value()
	};
	if (type(extra) == "object") {
		for (let key, val in extra) {
			if (val != null)
				payload[key] = val;
		}
	}
	write_json(catalog_status_path(sub_id), payload);
}

function read_catalog_cached_document(sub_id, sub_section) {
	let source_section = "catalog-" + as_string(sub_id);
	let candidates = [
		source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		source_json_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, source_section)
	];
	let legacy_key = option(sub_section, "legacy_cache_key", "");
	if (legacy_key != "" && legacy_key != source_section && cache_section_is_safe(legacy_key)) {
		push(candidates, source_json_path(TMP_SUBSCRIPTION_FOLDER, legacy_key));
		push(candidates, source_json_path(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR, legacy_key));
	}
	for (let p in candidates) {
		let data = read_json(p);
		if (type(data) == "object" && type(data.outbounds) == "array")
			return data;
	}
	return null;
}

function read_catalog_cached_outbounds(sub_id, sub_section) {
	let doc = read_catalog_cached_document(sub_id, sub_section);
	return doc ? doc.outbounds : [];
}

function fnv1a_32_update(h, str) {
	str = as_string(str);
	for (let i = 0; i < length(str); i++) {
		h = ((h ^ ord(str, i)) * 16777619) & 0xffffffff;
	}
	return h;
}

function fnv1a_32(str, seed) {
	let h = seed != null ? seed : 2166136261;
	return sprintf("%08x", fnv1a_32_update(h, str));
}

function catalog_outbounds_snapshot_id(outbounds) {
	if (type(outbounds) != "array" || length(outbounds) == 0)
		return "empty";
	let h1 = 2166136261;
	let h2 = 2166136261 ^ 0x5bd1e995;
	let header = "" + length(outbounds);
	h1 = fnv1a_32_update(h1, header);
	h2 = fnv1a_32_update(h2, header);
	for (let i = 0; i < length(outbounds); i++) {
		let ob = outbounds[i];
		if (type(ob) != "object")
			continue;
		let line = "\n" + join("|", [
			"n" + i,
			as_string(ob.remark || ob.tag || ""),
			lc(as_string(ob.type || "")),
			as_string(ob.server || ""),
			as_string(ob.server_port || ""),
			as_string(ob.detour || "")
		]);
		h1 = fnv1a_32_update(h1, line);
		h2 = fnv1a_32_update(h2, line);
	}
	return sprintf("%08x%08x", h1, h2);
}

function catalog_filter_preview_eval(outbounds, filter_obj, node_prefix, prepared) {
	let selection = require("singbox.selection");
	return selection.filter_catalog_subscription_outbounds(outbounds, filter_obj, node_prefix, prepared);
}

function inspect_catalog_subscriptions(req_arg) {
	req_arg = trim(as_string(req_arg || ""));
	if (req_arg != "" && substr(req_arg, 0, 1) == "{") {
		let req = null;
		try { req = json(req_arg); } catch (e) { req = null; }
		if (type(req) != "object" || as_string(req.sub_id) == "") {
			write_stdout_json({ success: false, error: "invalid_request" });
			return;
		}
		let sub_id = as_string(req.sub_id);
		let sub = connections.catalog_subscription(sub_id);
		if (type(sub) != "object") {
			write_stdout_json({ success: false, error: "not_found" });
			return;
		}
		let outbounds = read_catalog_cached_outbounds(sub_id, sub);
		let prefix = connections.subscription_node_prefix({}, sub);
		let preview = catalog_filter_preview_eval(outbounds, req.filter, prefix);
		write_stdout_json({
			success: true,
			sub_id,
			total: preview.total,
			matched_count: preview.matched_count,
			matched: preview.matched,
			matched_keys: preview.matched_keys,
			protocols: preview.protocols,
			nodes: preview.nodes
		});
		return;
	}

	let subs_out = {};
	let all_filters = connections.subscription_filters();
	let selection = require("singbox.selection");
	for (let sub in connections.catalog_subscriptions()) {
		let sub_id = section_name(sub);
		if (sub_id == "" || (req_arg != "" && req_arg != sub_id))
			continue;
		let doc = read_catalog_cached_document(sub_id, sub);
		let outbounds = doc ? doc.outbounds : [];
		let prefix = connections.subscription_node_prefix({}, sub);
		let prepared = selection.prepare_catalog_subscription_index(outbounds, prefix);
		let all_eval = catalog_filter_preview_eval(outbounds, null, prefix, prepared);
		let st = read_json(catalog_status_path(sub_id));
		if (type(st) != "object")
			st = { sub_id, status: length(all_eval.nodes) > 0 ? "cached" : "never", reason: "", detail: "", updated_at: "" };

		let flt_previews = {
			all: { count: all_eval.matched_count, matched: all_eval.matched, keys: all_eval.matched_keys }
		};
		for (let flt in all_filters) {
			let fid = section_name(flt);
			let fsub = option(flt, "subscription", "");
			if (fid == "" || fsub != sub_id)
				continue;
			let ev = catalog_filter_preview_eval(outbounds, flt, prefix, prepared);
			flt_previews[fid] = { count: ev.matched_count, matched: ev.matched, keys: ev.matched_keys };
		}

		subs_out[sub_id] = {
			sub_id,
			snapshot_id: catalog_outbounds_snapshot_id(outbounds),
			status: st,
			node_count: all_eval.total,
			skipped_count: doc ? int_or_zero(doc.skipped) : int_or_zero(st.skipped_count),
			skipped_reasons: (doc && type(doc.skipped_reasons) == "object") ? doc.skipped_reasons : object_or_empty(st.skipped_reasons),
			protocols: all_eval.protocols,
			nodes: all_eval.nodes,
			filters: flt_previews
		};
	}

	write_stdout_json({ success: true, subscriptions: subs_out });
}

function read_catalog_subscription_status(target_sub_id) {
	target_sub_id = as_string(target_sub_id);
	if (target_sub_id != "") {
		let data = read_json(catalog_status_path(target_sub_id));
		if (type(data) != "object")
			data = { sub_id: target_sub_id, status: "unknown", reason: "", detail: "", updated_at: "" };
		write_stdout_json(data);
		return;
	}
	let result = {};
	for (let sub in connections.catalog_subscriptions()) {
		let id = section_name(sub);
		if (id == "")
			continue;
		let data = read_json(catalog_status_path(id));
		result[id] = type(data) == "object" ? data : { sub_id: id, status: "unknown", reason: "", detail: "", updated_at: "" };
	}
	write_stdout_json(result);
}

function diagnose_subscription_download_dependency(sections, owner_section_name, download_section, default_user_agent) {
	owner_section_name = as_string(owner_section_name);
	download_section = as_string(download_section);
	if (download_section == "")
		return { ok: true, reason: "", detail: "" };
	if (download_section == owner_section_name)
		return { ok: false, reason: "self_dependency", detail: "Section '" + owner_section_name + "' cannot download subscriptions through itself" };

	let target = find_section(sections, download_section);
	if (section_name(target) == "" || !bool_option(target, "enabled", true))
		return { ok: false, reason: "target_missing_or_disabled", detail: "Download section '" + download_section + "' does not exist or is disabled" };

	let visited = {};
	if (owner_section_name != "")
		visited[owner_section_name] = true;
	let path = owner_section_name != "" ? [ owner_section_name ] : [];

	function walk(sec_name) {
		let sec = find_section(sections, sec_name);
		if (section_name(sec) == "" || !bool_option(sec, "enabled", true))
			return { ok: false, reason: "target_missing_or_disabled", detail: "Download section '" + sec_name + "' does not exist or is disabled" };

		let action = option(sec, "action", "");
		if (!connections.is_connections_action(action)) {
			if (provider_action_is_available(action))
				return { ok: true, reason: "", detail: "" };
			return { ok: false, reason: "dependency_provider_unavailable", detail: "Download section '" + sec_name + "' provider '" + action + "' is unavailable" };
		}

		if (section_has_non_subscription_connection_sources(sec))
			return { ok: true, reason: "", detail: "" };
		if (section_current_usable_cache_by_name(sections, sec_name, default_user_agent))
			return { ok: true, reason: "", detail: "" };

		if (visited[sec_name])
			return { ok: false, reason: "dependency_cycle", detail: "Dependency cycle detected: " + join(" -> ", path) + " -> " + sec_name };

		visited[sec_name] = true;
		push(path, sec_name);

		let found_dep = false;
		let last_err = null;
		for (let b in connections.subscription_bindings(sec)) {
			let next_sec = connections.subscription_download_section(sec, b);
			if (next_sec == "")
				continue;
			found_dep = true;
			if (visited[next_sec])
				return { ok: false, reason: "dependency_cycle", detail: "Dependency cycle detected: " + join(" -> ", path) + " -> " + next_sec };
			let sub_res = walk(next_sec);
			if (sub_res.ok)
				return sub_res;
			last_err = sub_res;
		}

		if (last_err != null)
			return last_err;
		if (!found_dep)
			return { ok: false, reason: "dependency_no_cache", detail: "Download section '" + sec_name + "' has no usable subscription cache or direct source" };
		return { ok: false, reason: "dependency_no_cache", detail: "Download section '" + sec_name + "' is not ready" };
	}

	return walk(download_section);
}

function catalog_referencing_sections(sections, sub_id) {
	sub_id = as_string(sub_id);
	let refs = [];
	for (let section in sections) {
		section = object_or_empty(section);
		if (!section_is_subscription_proxy(section))
			continue;
		let sec_name = section_name(section);
		let idx = 0;
		for (let binding in connections.subscription_bindings(section)) {
			idx++;
			if (binding.sub_id == sub_id)
				push(refs, { section, name: sec_name, index: idx, binding });
		}
	}
	return refs;
}

function catalog_subscription_due_result(sub_id, sub_section) {
	if (!bool_option(sub_section, "subscription_update_enabled", true))
		return 1;
	let interval = option(sub_section, "subscription_update_interval", "1h") || "1h";
	let seconds = duration_to_seconds_value(interval);
	if (seconds == null) {
		log_message("Invalid subscription_update_interval for catalog subscription '" + sub_id + "': " + interval, "error");
		return 2;
	}
	return update_due_status(current_timestamp_value(), file_first_line_value(subscription_update_timestamp_path("catalog-" + sub_id)), seconds);
}

function subscription_update_catalog_entry(sections, sub_id, force) {
	sub_id = as_string(sub_id);
	let sub = connections.catalog_subscription(sub_id);
	if (type(sub) != "object") {
		log_message("Catalog subscription '" + sub_id + "' was not found", "error");
		return 1;
	}

	let refs = catalog_referencing_sections(sections, sub_id);
	if (length(refs) == 0 && !force) {
		log_message("Catalog subscription '" + sub_id + "' is not referenced by any enabled section", "info");
		return 3;
	}

	if (!force) {
		let due_result = catalog_subscription_due_result(sub_id, sub);
		if (due_result == 1)
			return 3;
		if (due_result != 0)
			return 1;
	}

	ensure_runtime_dirs();
	let has_refs = length(refs) > 0;
	let owner_section = has_refs ? refs[0].section : {};
	let owner_name = has_refs ? refs[0].name : ("catalog-" + sub_id);
	let owner_index = has_refs ? refs[0].index : 1;
	let binding_obj = has_refs ? refs[0].binding : {
		ref: sub_id + ":all",
		sub_id,
		filter_id: "all",
		subscription: sub,
		filter: null,
		url: option(sub, "url", ""),
		cache_id: "catalog-" + sub_id,
		legacy_cache_key: option(sub, "legacy_cache_key", "")
	};
	let parsed = subscription_source_profile(owner_section, binding_obj);
	if (type(parsed) != "object" || parsed.valid !== true) {
		let msg = as_string(parsed.error || "Invalid subscription source entry");
		log_message("Invalid URL for catalog subscription '" + sub_id + "': " + msg, "error");
		write_catalog_subscription_status(sub_id, "error", "invalid_source", msg);
		return 1;
	}

	let source_section = "catalog-" + sub_id;
	let legacy_key = has_refs
		? connections.subscription_legacy_cache_key(owner_name, owner_index, binding_obj)
		: option(sub, "legacy_cache_key", "");
	let status = cached_source_status(source_section, parsed, legacy_key);

	if (parsed.download_section != "") {
		let dep = diagnose_subscription_download_dependency(sections, has_refs ? owner_name : "", parsed.download_section, get_subscription_user_agent(""));
		if (!dep.ok) {
			log_message("Catalog subscription '" + sub_id + "' cannot download via section '" + parsed.download_section + "': " + dep.reason + " (" + dep.detail + ")", "error");
			write_catalog_subscription_status(sub_id, "blocked", dep.reason, dep.detail);
			return 1;
		}
	}

	let proxy = get_subscription_download_proxy_address(has_refs ? owner_name : "", sections, parsed, "runtime");
	if (parsed.download_section != "" && proxy == "") {
		let detail = "Service proxy for download section '" + parsed.download_section + "' is not running";
		log_message("Catalog subscription '" + sub_id + "' cannot download via section '" + parsed.download_section + "': " + detail, "error");
		write_catalog_subscription_status(sub_id, "blocked", "dependency_proxy_not_running", detail);
		return 1;
	}

	log_message("Updating catalog subscription '" + sub_id + "' (" + count_label(length(refs), "section", "sections") + ")", "info");
	let metadata_output_path = temp_path(TMP_SUBSCRIPTION_FOLDER, source_section, "metadata-output");
	let update_result = download_subscription_into_cache(
		owner_name,
		parsed.url,
		source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		source_url_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		proxy,
		parsed.user_agent,
		parsed.hwid,
		owner_index,
		source_section,
		metadata_output_path,
		sections,
		parsed.device_headers,
		parsed.download_section
	);

	let diag = object_or_empty(last_download_diag);
	let diag_extra = {
		host: as_string(diag.host || sanitize_url_host(parsed.url)),
		redirect_host: as_string(diag.redirect_host || ""),
		redirects: int_or_zero(diag.redirects),
		download_route: as_string(diag.download_route || download_route_label(proxy, parsed.download_section)),
		stage: as_string(diag.stage || ""),
		http_code: int_or_zero(diag.http_code),
		skipped_count: int_or_zero(diag.skipped_count),
		skipped_reasons: type(diag.skipped_reasons) == "object" ? diag.skipped_reasons : {},
		core_checks: int_or_zero(diag.core_checks)
	};

	if (update_result == 0 || update_result == 2) {
		write_subscription_update_timestamp("catalog-" + sub_id);
		for (let ref in refs) {
			write_subscription_update_timestamp(ref.name);
			write_source_metadata(
				ROUTEX_SECTION_CACHE_DIR,
				ROUTEX_RUNTIME_CACHE_FORMAT,
				ref.name,
				ref.index,
				source_section,
				metadata_output_path,
				ROUTEX_SUBSCRIPTION_METADATA_DIR + "/" + ref.name + ".json"
			);
		}
		let base_msg = update_result == 0 ? "Updated successfully" : "No changes";
		if (diag_extra.skipped_count > 0) {
			let reasons_txt = format_skipped_reasons(diag_extra.skipped_reasons);
			base_msg += " (skipped " + diag_extra.skipped_count + (reasons_txt != "" ? (": " + reasons_txt) : "") + ")";
		}
		write_catalog_subscription_status(
			sub_id,
			update_result == 0 ? "ok" : "unchanged",
			"",
			base_msg,
			diag_extra
		);
	}
	else if (update_result != 4) {
		let preserved = status.usable && status.current;
		let diag_summary = format_download_diag_summary(diag_extra);
		let skip_txt = diag_extra.skipped_count > 0 ? (", skipped " + diag_extra.skipped_count + ": " + format_skipped_reasons(diag_extra.skipped_reasons)) : "";
		let detail = preserved
			? ("Update failed [" + diag_summary + skip_txt + "]; keeping last successful cache")
			: ("Update failed [" + diag_summary + skip_txt + "] and no usable cache is available");
		log_message("Catalog subscription '" + sub_id + "': " + detail, "warn");
		write_catalog_subscription_status(
			sub_id,
			"error",
			diag_extra.stage != "" ? diag_extra.stage : "download_failed",
			detail,
			diag_extra
		);
	}

	unlink_path(metadata_output_path);
	return update_result;
}

function subscription_update_request(force_value, target_section_name, target_source_index) {
	let force = as_string(force_value) == "1";
	let sections = uci_sections();
	let summary = empty_subscription_update_summary();

	target_section_name = as_string(target_section_name);
	target_source_index = as_string(target_source_index);

	if (target_section_name != "") {
		if (target_source_index == "" && connections.catalog_subscription(target_section_name) != null) {
			add_subscription_update_result(summary, subscription_update_catalog_entry(sections, target_section_name, force));
			print_subscription_update_summary(summary);
			return;
		}
		if (target_source_index != "")
			add_subscription_update_result(summary, subscription_update_selected_source(sections, target_section_name, target_source_index, force));
		else {
			let sec = find_section(sections, target_section_name);
			let bindings = connections.subscription_bindings(sec);
			let has_catalog = false;
			let seen_subs = {};
			for (let b in bindings) {
				if (b.sub_id != "") {
					has_catalog = true;
					if (!seen_subs[b.sub_id]) {
						seen_subs[b.sub_id] = true;
						add_subscription_update_result(summary, subscription_update_catalog_entry(sections, b.sub_id, force));
					}
				}
			}
			if (!has_catalog)
				add_subscription_update_result(summary, subscription_update_section(sec, force));
		}
		print_subscription_update_summary(summary);
		return;
	}

	let seen_catalog = {};
	let legacy_sections = [];
	for (let section in sections) {
		section = object_or_empty(section);
		if (!section_is_subscription_proxy(section))
			continue;
		let has_catalog = false;
		for (let binding in connections.subscription_bindings(section)) {
			if (binding.sub_id != "") {
				has_catalog = true;
				if (!seen_catalog[binding.sub_id]) {
					seen_catalog[binding.sub_id] = true;
					add_subscription_update_result(summary, subscription_update_catalog_entry(sections, binding.sub_id, force));
				}
			}
		}
		if (!has_catalog)
			push(legacy_sections, section);
	}

	for (let section in legacy_sections)
		add_subscription_update_result(summary, subscription_update_section(section, force));

	print_subscription_update_summary(summary);
}

function ensure_subscription_source_for_prepare(state, section, source_index, entry, metadata_tmpfile) {
	let section_name_value = section_name(section);
	let parsed = subscription_source_profile(section, entry);
	if (type(parsed) != "object" || parsed.valid !== true) {
		log_message("Invalid subscription source for rule '" + section_name_value + "': " + as_string(parsed.error || "Invalid subscription source entry"), "error");
		state.startup_blocked = true;
		return false;
	}

	let source_section = connections.subscription_cache_id(section_name_value, source_index, type(entry) == "object" ? entry : null);
	let legacy_key = connections.subscription_legacy_cache_key(section_name_value, source_index, type(entry) == "object" ? entry : null);
	let sub_id = type(entry) == "object" ? as_string(entry.sub_id || "") : "";
	if (sub_id != "" && type(state.prepared_catalog) == "object" && state.prepared_catalog[sub_id] != null) {
		if (state.prepared_catalog[sub_id] === true) {
			append_available_cached_metadata(metadata_tmpfile, section_name_value, source_index, source_section);
			return true;
		}
		return false;
	}

	let cached = cached_source_status(source_section, parsed, legacy_key);
	if (cached.usable && cached.current) {
		append_available_cached_metadata(metadata_tmpfile, section_name_value, source_index, source_section);
		if (sub_id != "" && type(state.prepared_catalog) == "object")
			state.prepared_catalog[sub_id] = true;
		return true;
	}

	if (parsed.download_section != "") {
		let dep = diagnose_subscription_download_dependency(state.sections, section_name_value, parsed.download_section, get_subscription_user_agent(""));
		if (!dep.ok) {
			log_message("Subscription source '" + (sub_id != "" ? sub_id : source_section) + "' in rule '" + section_name_value + "' blocked: " + dep.reason + " (" + dep.detail + ")", "warn");
			if (sub_id != "") {
				write_catalog_subscription_status(sub_id, "blocked", dep.reason, dep.detail);
				if (type(state.prepared_catalog) == "object")
					state.prepared_catalog[sub_id] = false;
			}
			return false;
		}
	}

	if (state.no_refresh) {
		log_message("No current subscription cache for rule '" + section_name_value + "' source '" + source_index + "'; skipping refresh during scoped runtime rebuild", "warn");
		return false;
	}

	let metadata_output_path = metadata_tmpfile != "" ? temp_path(TMP_SUBSCRIPTION_FOLDER, source_section, "metadata-output") : "";
	let proxy = get_subscription_download_proxy_address(section_name_value, state.sections, parsed, state.phase);
	let update_result = download_subscription_into_cache(
		section_name_value,
		parsed.url,
		source_json_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		source_url_path(TMP_SUBSCRIPTION_FOLDER, source_section),
		proxy,
		parsed.user_agent,
		parsed.hwid,
		source_index,
		source_section,
		metadata_output_path,
		state.sections,
		parsed.device_headers,
		parsed.download_section
	);

	let diag = object_or_empty(last_download_diag);
	let diag_extra = {
		host: as_string(diag.host || sanitize_url_host(parsed.url)),
		redirect_host: as_string(diag.redirect_host || ""),
		redirects: int_or_zero(diag.redirects),
		download_route: as_string(diag.download_route || download_route_label(proxy, parsed.download_section)),
		stage: as_string(diag.stage || ""),
		http_code: int_or_zero(diag.http_code),
		skipped_count: int_or_zero(diag.skipped_count),
		skipped_reasons: type(diag.skipped_reasons) == "object" ? diag.skipped_reasons : {},
		core_checks: int_or_zero(diag.core_checks)
	};

	if (update_result == 0 || update_result == 2) {
		append_metadata_file(metadata_tmpfile, metadata_output_path, source_index, source_section);
		unlink_path(metadata_output_path);
		if (sub_id != "") {
			let msg = "Prepared during startup";
			if (diag_extra.skipped_count > 0) {
				let rtxt = format_skipped_reasons(diag_extra.skipped_reasons);
				msg += " (skipped " + diag_extra.skipped_count + (rtxt != "" ? (": " + rtxt) : "") + ")";
			}
			write_catalog_subscription_status(sub_id, update_result == 0 ? "ok" : "unchanged", "", msg, diag_extra);
			if (type(state.prepared_catalog) == "object")
				state.prepared_catalog[sub_id] = true;
		}
		return true;
	}

	unlink_path(metadata_output_path);

	if (cached.usable && cached.current) {
		log_message("Keeping cached subscription for rule '" + section_name_value + "' until a fresh download succeeds", "warn");
		append_available_cached_metadata(metadata_tmpfile, section_name_value, source_index, source_section);
		if (sub_id != "" && type(state.prepared_catalog) == "object")
			state.prepared_catalog[sub_id] = true;
		return true;
	}

	if (sub_id != "") {
		let diag_summary = format_download_diag_summary(diag_extra);
		write_catalog_subscription_status(
			sub_id,
			"error",
			diag_extra.stage != "" ? diag_extra.stage : "download_failed",
			"Update failed [" + diag_summary + "] and no usable cache is available",
			diag_extra
		);
		if (type(state.prepared_catalog) == "object")
			state.prepared_catalog[sub_id] = false;
	}

	log_message("No usable subscription cache for rule '" + section_name_value + "'", "warn");
	return false;
}

function prepare_subscription_cache_section(state, section) {
	section = object_or_empty(section);
	if (!section_is_subscription_proxy(section))
		return;

	let section_name_value = section_name(section);
	let metadata_tmpfile = temp_path(TMP_SUBSCRIPTION_FOLDER, section_name_value, "metadata-section");
	write_json(metadata_tmpfile, []);

	let total = 0;
	let ready = 0;
	let failed = 0;
	for (let binding in connections.subscription_bindings(section)) {
		total++;
		if (ensure_subscription_source_for_prepare(state, section, total, binding, metadata_tmpfile))
			ready++;
		else {
			failed++;
			state.unavailable_sources = append_word_once(state.unavailable_sources, connections.subscription_cache_id(section_name_value, total, binding));
		}
	}

	if (total > 0 && ready == 0) {
		if (section_has_non_subscription_connection_sources(section)) {
			log_message("All subscription sources for rule '" + section_name_value + "' are unavailable; starting with manual proxy links only", "warn");
		}
		else {
			if (state.phase == "startup")
				log_message("No usable subscription cache for rule '" + section_name_value + "' and no manual proxy links are configured; checking whether startup can be bootstrapped through the selected proxy/VPN rule", "warn");
			else
				log_message("No usable subscription cache for rule '" + section_name_value + "' and no manual proxy links are configured; fast runtime generation cannot use this rule", "warn");
			state.startup_blocked_sections = append_word_once(state.startup_blocked_sections, section_name_value);
		}
	}
	else if (failed > 0) {
		log_message("Skipping unavailable subscription source(s) for rule '" + section_name_value + "'; using available outbounds", "warn");
	}

	let metadata_count = length(array_or_empty(read_json(metadata_tmpfile)));
	if (metadata_count > 0)
		write_subscription_metadata(ROUTEX_SECTION_CACHE_DIR, ROUTEX_RUNTIME_CACHE_FORMAT, section_name_value, metadata_tmpfile);
	else
		write_subscription_metadata(ROUTEX_SECTION_CACHE_DIR, ROUTEX_RUNTIME_CACHE_FORMAT, section_name_value, "");
	unlink_path(metadata_tmpfile);
}

function prepared_runtime_cache_should_skip(sections, section_cache_dir, phase, already_prepared) {
	return as_string(phase) == "runtime" &&
		as_string(already_prepared) == "1" &&
		!runtime_cache_missing(sections, section_cache_dir);
}

function prepare_subscription_caches(phase, already_prepared, no_refresh) {
	phase = as_string(phase || "startup");
	let sections = uci_sections();

	if (prepared_runtime_cache_should_skip(sections, ROUTEX_SECTION_CACHE_DIR, phase, already_prepared)) {
		print("\n");
		return 0;
	}

	ensure_runtime_dirs();
	let state = {
		phase,
		sections,
		settings: uci_named_section("settings"),
		startup_blocked: false,
		startup_blocked_sections: "",
		unavailable_sources: "",
		prepared_catalog: {},
		no_refresh: as_string(no_refresh) == "1"
	};

	prune_stale_subscription_caches_for_sections(sections);
	for (let section in sections)
		prepare_subscription_cache_section(state, section);

	if (state.startup_blocked)
		return 1;

	if (state.startup_blocked_sections == "") {
		print("\n");
		return 0;
	}

	if (phase == "startup" && subscription_bootstrap_download_section_is_ready(sections, state.startup_blocked_sections, get_subscription_user_agent(""))) {
		log_message("Starting temporarily without subscription-only rule(s): " + state.startup_blocked_sections + ". They will be retried through the service proxy after sing-box starts", "warn");
		print(state.startup_blocked_sections, "\n");
		return 0;
	}

	for (let section in whitespace_values(state.startup_blocked_sections))
		log_message("No usable subscription cache for rule '" + section + "' and no manual proxy links are configured; startup cannot continue", "error");

	return 1;
}



function state_ucode_status(args) {
	return command_status_from_args(command_args_with([ "ucode", "-L", LIB_DIR, LIB_DIR + "/service/state.uc" ], args)) == 0;
}

function mark_pending_subscription_recovery_reload() {
	state_ucode_status([ "mark-pending-reload", ROUTEX_PENDING_RELOAD_FILE, "subscription_deferred_recovery" ]);
}

function trigger_subscription_recovery_reload(worker) {
	if (worker)
		command_status_from_args([ "setsid", ROUTEX_SERVICE_INIT, "reload", "subscription_deferred_recovery" ]);
	else
		mark_pending_subscription_recovery_reload();
}

function subscription_bootstrap_retry_result(deferred_sections) {
	let sections = uci_sections();
	let default_user_agent = get_subscription_user_agent("");
	let result = {
		recovered: "",
		remaining: ""
	};

	for (let section in whitespace_values(deferred_sections)) {
		let value = find_section(sections, section);
		if (!section_is_subscription_proxy(value)) {
			log_message("Deferred subscription rule '" + section + "' no longer has subscription proxy sources; removing it from bootstrap retry list", "warn");
			result.recovered = append_word_once(result.recovered, section);
			continue;
		}

		log_message("Retrying deferred subscription rule '" + section + "' through the service proxy", "info");
		let update_result = subscription_update_section(value, true);
		if (update_result == 0 || update_result == 2) {
			result.recovered = append_word_once(result.recovered, section);
			continue;
		}

		if (section_current_usable_cache_by_name(sections, section, default_user_agent)) {
			log_message("Deferred subscription rule '" + section + "' has a usable cache after retry despite partial update errors", "warn");
			result.recovered = append_word_once(result.recovered, section);
			continue;
		}

		result.remaining = append_word_once(result.remaining, section);
		log_message("Deferred subscription rule '" + section + "' is still unavailable; keeping it disabled for this startup", "warn");
	}

	return result;
}

function worker_env() {
	let launcher = worker_owner.identity();
	return {
		ROUTEX_CONFIG_NAME: CONFIG_NAME,
		ROUTEX_LIB: LIB_DIR,
		TMP_SING_BOX_FOLDER,
		TMP_RULESET_FOLDER,
		TMP_SUBSCRIPTION_FOLDER,
		ROUTEX_RUNTIME_STATE_DIR,
		ROUTEX_SUBSCRIPTION_UPDATE_STATE_DIR,
		ROUTEX_SUBSCRIPTION_LINKS_DIR,
		ROUTEX_SUBSCRIPTION_METADATA_DIR,
		ROUTEX_OUTBOUND_METADATA_DIR,
		ROUTEX_SECTION_CACHE_DIR,
		ROUTEX_RUNTIME_CACHE_FORMAT_FILE,
		ROUTEX_RUNTIME_CACHE_FORMAT,
		ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR,
		ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT_FILE,
		ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_FORMAT,
		ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE,
		ROUTEX_SUBSCRIPTION_WORKER_LAUNCHER_PID: fs.readlink("/proc/self"),
		ROUTEX_SUBSCRIPTION_WORKER_LAUNCHER_TICKS: launcher ? launcher.ticks : "",
		ROUTEX_SUBSCRIPTION_UPDATE_LOCK_DIR,
		ROUTEX_PENDING_RELOAD_FILE,
		ROUTEX_SERVICE_INIT,
		SB_SERVICE_MIXED_INBOUND_ADDRESS,
		SB_SERVICE_MIXED_INBOUND_PORT,
		SB_VARIANT_STATE_FILE,
		SB_VERSION_STATE_FILE,
		ZAPRET_PROVIDER_NFQWS_BIN,
		ZAPRET2_PROVIDER_NFQWS2_BIN,
		BYEDPI_BIN
	};
}

function launch_self_worker(args, generation) {
	// Shells may relocate an inherited high descriptor before redirections.
	// Close the procd lock in this process before any worker shell can fork.
	let inherited_lock = fs.fdopen(1000, "r") || fs.fdopen(1000, "w");
	if (inherited_lock)
		inherited_lock.close();
	let command_args = command_args_with([ "setsid", "ucode", "-L", LIB_DIR, LIB_DIR + "/subscription/cache.uc" ], args);
	let environment = worker_env();
	environment.ROUTEX_WORKER_TOKEN = generation;
	let command = command_env(environment) + " " + command_from_args(command_args) + " </dev/null >/dev/null 2>&1 1000>&- & echo $!";
	return trim(command_output("sh -c " + shell_quote(command)));
}

function start_deferred_worker_locked(deferred_sections, guard) {
	let path = ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE;
	let existing = worker_owner.current(path, "subscription");
	if (existing && !existing.orphaned) {
		log_message("Subscription bootstrap retry worker is already running with PID " + existing.pid, "debug");
		return 0;
	}
	if (existing && !worker_owner.cancel(path, "subscription", guard).ok)
		return 1;
	worker_owner.discard(path);
	let generation = worker_owner.token();
	if (!generation) return 1;
	let pid = launch_self_worker([ "deferred-bootstrap-worker", deferred_sections ], generation);
	if (!worker_owner.publish(path, pid, "subscription", generation)) {
		worker_owner.kill_unpublished(pid, "subscription", generation);
		worker_owner.discard(path);
		log_message("Failed to publish subscription bootstrap retry worker PID; cancelling worker", "error");
		return 1;
	}
	log_message("Started subscription bootstrap retry worker for rule(s): " + deferred_sections, "info");
	return 0;
}

function start_deferred_subscription_bootstrap_retry_worker(deferred_sections) {
	deferred_sections = trim(as_string(deferred_sections));
	if (deferred_sections == "") return 0;
	ensure_runtime_dirs();
	let guard = worker_owner.lock(ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE);
	if (!guard) return 1;
	let result = 1;
	try { result = start_deferred_worker_locked(deferred_sections, guard); } catch (e) {}
	guard.close();
	return result;
}

function worker_scratch_path(owner) {
	return TMP_SUBSCRIPTION_FOLDER + "/.worker-" + owner.pid + "-" + owner.ticks;
}

function clean_worker_scratch(owner) {
	if (!owner) return;
	let directory = worker_scratch_path(owner), info = fs.lstat(directory);
	if (!info || info.type != "directory") return;
	for (let name in fs.lsdir(directory) || []) fs.unlink(directory + "/" + name);
	fs.rmdir(directory);
}

function stop_deferred_subscription_bootstrap_retry_worker() {
	let result = worker_owner.cancel(ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE, "subscription");
	if (!result.ok) {
		log_message("Could not stop all subscription bootstrap retry processes", "error");
		return 1;
	}
	clean_worker_scratch(result.owner);
	subscription_bundle.cleanup(TMP_SUBSCRIPTION_FOLDER);
	subscription_bundle.cleanup(ROUTEX_PERSISTENT_SUBSCRIPTION_CACHE_DIR);
	if (result.owner)
		log_message("Stopped subscription bootstrap retry worker", "info");
	return 0;
}

function run_deferred_subscription_bootstrap(deferred_sections) {
	deferred_sections = trim(as_string(deferred_sections));
	if (deferred_sections == "")
		return;

	log_message("Waiting for sing-box service proxy before retrying deferred subscription rule(s): " + deferred_sections, "info");
	let ready = false;
	for (let attempt = 1; attempt <= 10; attempt++) {
		if (sing_box_service_running()) {
			ready = true;
			break;
		}
		system("sleep 1");
	}

	if (!ready) {
		log_message("sing-box service proxy did not become ready in time; deferred subscription rule(s) will remain disabled until the next successful subscription update", "warn");
		start_deferred_subscription_bootstrap_retry_worker(deferred_sections);
		return;
	}

	let result = subscription_bootstrap_retry_result(deferred_sections);
	if (result.recovered != "") {
		log_message("Recovered deferred subscription rule(s): " + result.recovered + "; scheduling RouteX reload", "info");
		trigger_subscription_recovery_reload(false);
	}

	if (result.remaining != "") {
		log_message("Some deferred subscription rule(s) are still disabled for this startup: " + result.remaining, "warn");
		start_deferred_subscription_bootstrap_retry_worker(result.remaining);
	}
}

function deferred_subscription_bootstrap_retry_worker(remaining_sections) {
	remaining_sections = trim(as_string(remaining_sections));
	let path = ROUTEX_SUBSCRIPTION_BOOTSTRAP_RETRY_PID_FILE;
	let owner = worker_owner.wait(path, "subscription",
		getenv("ROUTEX_SUBSCRIPTION_WORKER_LAUNCHER_PID"), getenv("ROUTEX_SUBSCRIPTION_WORKER_LAUNCHER_TICKS"));
	if (!owner) return;
	subscription_worker_scratch = worker_scratch_path(owner);
	if (!fs.mkdir(subscription_worker_scratch, 448)) {
		log_message("Could not prepare subscription retry workspace", "error");
		worker_owner.forget(path, owner);
		return;
	}

	while (remaining_sections != "") {
		sleep(30000);
		if (!worker_owner.owned(path, owner)) break;
		if (!sing_box_service_running()) {
			log_message("Stopping subscription bootstrap retry worker because sing-box is not running", "warn");
			break;
		}

		ensure_runtime_dirs();
		if (!state_ucode_status([ "acquire-runtime-dir-lock", ROUTEX_SUBSCRIPTION_UPDATE_LOCK_DIR, owner.pid ])) {
			log_message("Subscription bootstrap retry skipped because another subscription update is running", "debug");
			continue;
		}

		let result = subscription_bootstrap_retry_result(remaining_sections);
		state_ucode_status([ "release-runtime-dir-lock", ROUTEX_SUBSCRIPTION_UPDATE_LOCK_DIR ]);

		if (result.recovered != "") {
			log_message("Recovered deferred subscription rule(s): " + result.recovered + "; reloading RouteX", "info");
			trigger_subscription_recovery_reload(true);
		}

		remaining_sections = result.remaining;
	}

	clean_worker_scratch(owner);
	worker_owner.forget(path, owner);
}

let mode = ARGV[0] || "";

if (mode == "file-first-line") {
	file_first_line(ARGV[1]);
}
else if (mode == "file-has-exact-line") {
	exit(file_has_exact_line(ARGV[1], ARGV[2]) ? 0 : 1);
}
else if (mode == "state-list-contains") {
	exit(state_list_contains(ARGV[1], ARGV[2]) ? 0 : 1);
}
else if (mode == "append-state-list-once") {
	append_state_list_once(ARGV[1], ARGV[2]);
}
else if (mode == "maintenance-plan") {
	maintenance_plan(uci_sections(), ARGV[1]);
}
else if (mode == "maintenance-plan-fixture") {
	let data = object_or_empty(read_json(ARGV[1]));
	connections.set_item_sections_from_data(data);
	maintenance_plan(fixture_section_list(data), ARGV[2]);
}
else if (mode == "runtime-cache-needs-rebuild") {
	exit(runtime_cache_missing(uci_sections(), ARGV[1]) ? 0 : 1);
}
else if (mode == "runtime-cache-needs-rebuild-fixture") {
	let data = object_or_empty(read_json(ARGV[1]));
	connections.set_item_sections_from_data(data);
	exit(runtime_cache_missing(fixture_section_list(data), ARGV[2]) ? 0 : 1);
}
else if (mode == "prepared-runtime-cache-should-skip-fixture") {
	let data = object_or_empty(read_json(ARGV[1]));
	connections.set_item_sections_from_data(data);
	exit(prepared_runtime_cache_should_skip(fixture_section_list(data), ARGV[2], ARGV[3], ARGV[4]) ? 0 : 1);
}
else if (mode == "ensure-runtime-dirs") {
	ensure_runtime_dirs();
}
else if (mode == "clear-runtime-cache") {
	clear_subscription_runtime_cache();
}
else if (mode == "ensure-runtime-cache-format") {
	ensure_runtime_cache_format();
}
else if (mode == "stale-cache-delete-paths") {
	stale_cache_delete_paths(uci_sections(), ARGV[1], ARGV[2], ARGV[3], ARGV[4], ARGV[5], ARGV[6]);
}
else if (mode == "stale-cache-delete-paths-fixture") {
	let data = object_or_empty(read_json(ARGV[1]));
	connections.set_item_sections_from_data(data);
	stale_cache_delete_paths(fixture_section_list(data), ARGV[2], ARGV[3], ARGV[4], ARGV[5], ARGV[6], ARGV[7]);
}
else if (mode == "section-current-usable-cache") {
	exit(section_current_usable_cache(uci_section(ARGV[1]), ARGV[2], ARGV[3], ARGV[4]) ? 0 : 1);
}
else if (mode == "restore-persistent-source") {
	let expected_hwid = ARGV[7] == null ? "" : ARGV[6];
	let default_user_agent = ARGV[7] == null ? ARGV[6] : ARGV[7];
	let expected_device_headers_signature = ARGV[8] == null ? "" : ARGV[8];
	exit(restore_persistent_subscription_cache(ARGV[1], ARGV[2], ARGV[3], ARGV[4], ARGV[5], expected_hwid, default_user_agent, expected_device_headers_signature) ? 0 : 1);
}
else if (mode == "persist-source-cache") {
	let effective_hwid = ARGV[6] == null ? "" : ARGV[5];
	let metadata_path = ARGV[6] == null ? ARGV[5] : ARGV[6];
	let effective_device_headers_signature = ARGV[7] == null ? "" : ARGV[7];
	exit(persist_subscription_cache(ARGV[1], ARGV[2], ARGV[3], ARGV[4], effective_hwid, metadata_path, effective_device_headers_signature) ? 0 : 1);
}
else if (mode == "section-current-usable-cache-fixture") {
	let data = object_or_empty(read_json(ARGV[1]));
	connections.set_item_sections_from_data(data);
	let target = as_string(ARGV[2]);
	let selected = {};
	for (let section in fixture_section_list(data)) {
		if (section_name(section) == target) {
			selected = section;
			break;
		}
	}
	exit(section_current_usable_cache(selected, ARGV[3], ARGV[4], ARGV[5]) ? 0 : 1);
}
else if (mode == "user-agent-supported") {
	exit(user_agent_supported(ARGV[1], ARGV[2]) ? 0 : 1);
}
else if (mode == "user-agent-matches-config") {
	exit(user_agent_matches_config(ARGV[1], ARGV[2], ARGV[3]) ? 0 : 1);
}
else if (mode == "write-user-agent-candidates") {
	write_user_agent_candidates(ARGV[1], ARGV[2], ARGV[3], ARGV[4]);
}
else if (mode == "source-id") {
	print(source_id(ARGV[1], int(ARGV[2] || 0)), "\n");
}
else if (mode == "subscription-metadata-path") {
	let path = subscription_metadata_path(ARGV[1]);
	if (path == "")
		exit(1);
	print(path, "\n");
}
else if (mode == "outbound-metadata-path") {
	let path = outbound_metadata_path(ARGV[1]);
	if (path == "")
		exit(1);
	print(path, "\n");
}
else if (mode == "section-is-subscription-proxy") {
	exit(section_is_subscription_proxy(uci_section(ARGV[1])) ? 0 : 1);
}
else if (mode == "update-source") {
	exit(update_subscription_source(ARGV[1], ARGV[2], ARGV[3], ARGV[4] || "runtime", ARGV[5] || ""));
}
else if (mode == "update-section") {
	exit(subscription_update_section(find_section(uci_sections(), ARGV[1] || ""), as_string(ARGV[2] || "0") == "1"));
}
else if (mode == "update-request") {
	subscription_update_request(ARGV[1] || "0", ARGV[2] || "", ARGV[3] || "");
}
else if (mode == "catalog-status") {
	read_catalog_subscription_status(ARGV[1] || "");
}
else if (mode == "mark-catalog-queued") {
	let target = as_string(ARGV[1] || "");
	let reason = as_string(ARGV[2] || "waiting_for_reload");
	let detail = as_string(ARGV[3] || "Waiting for RouteX reload to finish");
	if (target != "" && connections.catalog_subscription(target) != null) {
		write_catalog_subscription_status(target, "queued", reason, detail);
	}
	else if (target != "") {
		let sec = find_section(uci_sections(), target);
		for (let b in connections.subscription_bindings(sec)) {
			if (b.sub_id != "")
				write_catalog_subscription_status(b.sub_id, "queued", reason, detail);
		}
	}
	else {
		for (let sub in connections.catalog_subscriptions()) {
			let id = section_name(sub);
			if (id != "")
				write_catalog_subscription_status(id, "queued", reason, detail);
		}
	}
}
else if (mode == "catalog-inspect") {
	inspect_catalog_subscriptions(ARGV[1] || "");
}
else if (mode == "prepare-caches") {
	exit(prepare_subscription_caches(ARGV[1] || "startup", ARGV[2] || "0", ARGV[3] || "0"));
}
else if (mode == "run-deferred-bootstrap") {
	run_deferred_subscription_bootstrap(ARGV[1] || "");
}
else if (mode == "start-deferred-bootstrap-worker") {
	exit(start_deferred_subscription_bootstrap_retry_worker(ARGV[1] || ""));
}
else if (mode == "stop-deferred-bootstrap-worker") {
	exit(stop_deferred_subscription_bootstrap_retry_worker());
}
else if (mode == "deferred-bootstrap-worker") {
	deferred_subscription_bootstrap_retry_worker(ARGV[1] || "");
}
else if (mode == "json-length") {
	json_length(ARGV[1]);
}
else if (mode == "subscription-import-stats") {
	print(subscription_import_stats_text(ARGV[1]), "\n");
}
else if (mode == "subscription-source-summary") {
	print(subscription_source_summary(ARGV[1], ARGV[2], ARGV[3], ARGV[4]), "\n");
}
else if (mode == "object-has-extra-keys") {
	exit(object_has_extra_keys(ARGV[1]) ? 0 : 1);
}
else if (mode == "write-outbound-metadata") {
	let cache_dir = ARGV[1], format_version = ARGV[2], section = ARGV[3];
	if (!safe_section(section))
		exit(1);
	write_outbound_metadata(cache_dir, format_version, section, ARGV[4], ARGV[5], ARGV[6]);
}
else if (mode == "write-subscription-metadata") {
	let cache_dir = ARGV[1], format_version = ARGV[2], section = ARGV[3];
	if (!safe_section(section))
		exit(1);
	write_subscription_metadata(cache_dir, format_version, section, ARGV[4]);
}
else if (mode == "append-metadata-file") {
	append_metadata_file(ARGV[1], ARGV[2], ARGV[3], ARGV[4]);
}
else if (mode == "append-cached-metadata") {
	append_cached_metadata(ARGV[1], ARGV[2], ARGV[3], ARGV[4], ARGV[5], ARGV[6]);
}
else if (mode == "write-source-metadata") {
	let cache_dir = ARGV[1], format_version = ARGV[2], section = ARGV[3];
	if (!safe_section(section))
		exit(1);
	write_source_metadata(cache_dir, format_version, section, ARGV[4], ARGV[5], ARGV[6], ARGV[7]);
}
else if (mode == "get-outbound-metadata") {
	let cache_dir = ARGV[1], section = ARGV[2];
	if (!safe_section(section))
		write_empty_outbound_metadata();
	else
		get_outbound_metadata(cache_dir, section, ARGV[3]);
}
else if (mode == "empty-outbound-metadata") {
	write_empty_outbound_metadata();
}
else if (mode == "get-subscription-metadata") {
	let cache_dir = ARGV[1], section = ARGV[2];
	if (!safe_section(section))
		print("{}\n");
	else
		get_subscription_metadata(cache_dir, section, ARGV[3]);
}
else {
	warn("Usage: subscription/cache.uc <mode> ...\n");
	exit(1);
}
