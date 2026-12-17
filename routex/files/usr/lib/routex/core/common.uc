#!/usr/bin/env ucode

let fs = require("fs");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function read_json_file(path) {
	let data = fs.readfile(path);
	if (data == null)
		return null;

	try {
		return json(data);
	}
	catch (e) {
		return null;
	}
}

function read_stdin() {
	let input = fs.open("/dev/stdin", "r");
	if (!input)
		return "";
	let data = input.read("all");
	input.close();
	return data == null ? "" : data;
}

function read_stdin_json() {
	let data = read_stdin();
	try {
		return json(data);
	}
	catch (e) {
		return null;
	}
}

function write_json(value) {
	print(sprintf("%J", value), "\n");
}

function write_compact_string_array(values) {
	print("[");
	for (let i = 0; i < length(values); i++) {
		if (i > 0)
			print(",");
		print(sprintf("%J", as_string(values[i])));
	}
	print("]\n");
}

function csv_to_json_array(value) {
	value = as_string(value);
	write_compact_string_array(value == "" ? [] : split(value, ","));
}

function write_json_file(path, value) {
	return fs.writefile(path, sprintf("%J\n", value));
}

function strip_null_fields(value) {
	if (type(value) == "array") {
		let result = [];
		for (let item in value) {
			if (item == null)
				continue;
			push(result, strip_null_fields(item));
		}
		return result;
	}

	if (type(value) == "object") {
		let result = {};
		for (let key, item in value) {
			if (item == null)
				continue;
			result[key] = strip_null_fields(item);
		}
		return result;
	}

	return value;
}

function parse_routing_mark(value) {
	if (type(value) == "int")
		return value >= 0 && value <= 4294967295 ? value : null;

	let text = lc(trim(as_string(value)));
	if (text == "")
		return null;

	if (substr(text, 0, 2) == "0x") {
		let hex_digits = substr(text, 2);
		if (hex_digits == "" || match(hex_digits, /^[0-9a-f]+$/) == null)
			return null;
		let result = 0;
		for (let i = 0; i < length(hex_digits); i++) {
			let digit = index("0123456789abcdef", substr(hex_digits, i, 1));
			if (digit < 0)
				return null;
			result = result * 16 + digit;
			if (result > 4294967295)
				return null;
		}
		return result;
	}

	if (match(text, /^[0-9]+$/) == null)
		return null;

	let parsed = int(text, 10);
	return parsed >= 0 && parsed <= 4294967295 ? parsed : null;
}

function format_routing_mark_hex(value) {
	let parsed = parse_routing_mark(value);
	return parsed == null ? "" : sprintf("0x%08x", parsed);
}

function strip_internal_fields(value) {
	if (type(value) == "array") {
		for (let i = 0; i < length(value); i++)
			value[i] = strip_internal_fields(value[i]);
		return value;
	}

	if (type(value) == "object") {
		for (let key in keys(value)) {
			if (substr(key, 0, 2) == "__") {
				delete value[key];
				continue;
			}
			value[key] = strip_internal_fields(value[key]);
		}
	}

	return value;
}

function array_or_empty(value) {
	return type(value) == "array" ? value : [];
}

function object_or_empty(value) {
	return type(value) == "object" ? value : {};
}

function object_key_count(value) {
	return type(value) == "object" ? length(keys(value)) : 0;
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

function list_option(section, key) {
	let value = object_or_empty(section)[key];
	if (value == null)
		return [];
	if (type(value) == "array")
		return value;
	let text = trim(as_string(value));
	return text == "" ? [] : split(text, " ");
}

function bool_option(section, key, fallback) {
	if (fallback == null)
		fallback = false;
	let value = option(section, key, fallback ? "1" : "0");
	return value == "1" || value == "true" || value == "yes" || value == "on";
}

function int_option(section, key, fallback) {
	let value = option(section, key, fallback);
	if (match(value, /[^0-9]/))
		return int(fallback, 10);
	return int(value, 10);
}

return {
	as_string,
	read_json_file,
	read_stdin,
	read_stdin_json,
	write_json,
	write_compact_string_array,
	csv_to_json_array,
	write_json_file,
	strip_null_fields,
	parse_routing_mark,
	format_routing_mark_hex,
	strip_internal_fields,
	array_or_empty,
	object_or_empty,
	object_key_count,
	option,
	list_option,
	bool_option,
	int_option
};
