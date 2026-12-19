// Clash API connection shaping for RouteX consumers.
// Tachyon Core 0.7.6 can retain DNS queries arriving at the direct dns-in
// inbound indefinitely. They are useful to the core, but not to the RouteX
// dashboard and make its polled payload grow without bound.
const DASHBOARD_HIDDEN_TYPE = "direct/dns-in";
const DEFAULT_OUTPUT_LIMIT = 2097152;
const DEFAULT_RAW_LIMIT = 33554432;
const MAX_SKELETON_BYTES = 65536;
const MAX_ELEMENT_BYTES = 524288;

function is_dashboard_hidden(connection) {
	return type(connection) == "object" &&
		type(connection.metadata) == "object" &&
		connection.metadata.type == DASHBOARD_HIDDEN_TYPE;
}

function filter_dashboard_payload(value) {
	if (type(value) != "object")
		return value;
	if (value.connections == null) {
		value.connections = [];
		return value;
	}
	if (type(value.connections) != "array")
		return value;
	let connections = [];
	for (let connection in value.connections)
		if (!is_dashboard_hidden(connection))
			push(connections, connection);
	value.connections = connections;
	return value;
}

// Stream-parse Clash API /connections JSON, filtering out direct/dns-in records
// BEFORE enforcing output_limit so large bursts of DNS records do not break
// Dashboard/Monitoring or exhaust router memory.
function read_filtered_connections_stream(pipe, opts) {
	if (!pipe)
		return { ok: false, error: "api_failed" };

	let o = type(opts) == "object" ? opts : {};
	let output_limit = int(o.output_limit || DEFAULT_OUTPUT_LIMIT);
	if (output_limit < 1024)
		output_limit = DEFAULT_OUTPUT_LIMIT;
	let raw_limit = int(o.raw_limit || DEFAULT_RAW_LIMIT);
	if (raw_limit < output_limit)
		raw_limit = output_limit;
	let summary_only = o.summary_only === true;

	let raw_bytes = 0;
	let filtered_bytes = 0;
	let filtered_count = 0;
	let filtered_connections = [];
	let skeleton = "";

	let in_str = false;
	let escape = false;
	let depth = 0;
	let key_buf = null;
	let pending_connections_key = false;
	let expect_connections_value = false;
	let in_connections_array = false;
	let saw_connections_array = false;
	let elem_buf = null;

	while (true) {
		let chunk = pipe.read(32768);
		if (chunk == null || length(chunk) == 0)
			break;
		raw_bytes += length(chunk);
		if (raw_bytes > raw_limit)
			return { ok: false, error: "response_too_large" };

		let n = length(chunk);
		let skel_start = in_connections_array ? -1 : 0;
		let elem_start = elem_buf != null ? 0 : -1;

		for (let i = 0; i < n; i++) {
			let c = ord(chunk, i);

			if (in_str) {
				if (escape) {
					escape = false;
				} else if (c == 92) { // '\'
					escape = true;
				} else if (c == 34) { // '"'
					in_str = false;
					if (key_buf != null) {
						pending_connections_key = (key_buf == "connections");
						key_buf = null;
					}
				} else if (key_buf != null) {
					if (length(key_buf) < 32)
						key_buf += chr(c);
					else
						key_buf = null;
				}
				continue;
			}

			if (c == 34) { // '"'
				in_str = true;
				if (depth == 1 && !in_connections_array && !expect_connections_value)
					key_buf = "";
				continue;
			}

			if (in_connections_array) {
				if (c == 123) { // '{'
					if (depth == 2) {
						elem_buf = "";
						elem_start = i;
					}
					depth++;
				} else if (c == 125) { // '}'
					depth--;
					if (depth == 2 && elem_buf != null) {
						elem_buf += substr(chunk, elem_start, i - elem_start + 1);
						elem_start = -1;
						if (length(elem_buf) > MAX_ELEMENT_BYTES)
							return { ok: false, error: "response_too_large" };
						let obj;
						try {
							obj = json(elem_buf);
						} catch (e) {
							return { ok: false, error: "api_failed" };
						}
						if (!is_dashboard_hidden(obj)) {
							filtered_count++;
							if (!summary_only) {
								filtered_bytes += length(elem_buf) + 1;
								if (filtered_bytes > output_limit)
									return { ok: false, error: "response_too_large" };
								push(filtered_connections, obj);
							}
						}
						elem_buf = null;
					}
				} else if (c == 91) { // '['
					depth++;
				} else if (c == 93) { // ']'
					depth--;
					if (depth == 1) {
						in_connections_array = false;
						skel_start = i; // include closing ']' in skeleton
					}
				}
				continue;
			}

			if (c == 58) { // ':'
				if (depth == 1 && pending_connections_key) {
					expect_connections_value = true;
					pending_connections_key = false;
				}
				continue;
			}

			if (c == 32 || c == 9 || c == 10 || c == 13)
				continue;

			if (expect_connections_value) {
				expect_connections_value = false;
				if (c == 91) { // '['
					// Include '[' in skeleton, then skip interior elements
					if (skel_start >= 0) {
						skeleton += substr(chunk, skel_start, i - skel_start + 1);
						skel_start = -1;
					}
					if (length(skeleton) > MAX_SKELETON_BYTES)
						return { ok: false, error: "response_too_large" };
					depth++;
					in_connections_array = true;
					saw_connections_array = true;
					continue;
				}
				// e.g. "connections": null -> let skeleton capture it normally
			}

			if (c == 123 || c == 91) { // '{' or '['
				depth++;
				pending_connections_key = false;
			} else if (c == 125 || c == 93) { // '}' or ']'
				depth--;
				pending_connections_key = false;
			} else if (c == 44) { // ','
				pending_connections_key = false;
			}
		}

		if (skel_start >= 0 && !in_connections_array) {
			skeleton += substr(chunk, skel_start);
			if (length(skeleton) > MAX_SKELETON_BYTES)
				return { ok: false, error: "response_too_large" };
		}
		if (elem_buf != null && elem_start >= 0) {
			elem_buf += substr(chunk, elem_start);
			if (length(elem_buf) > MAX_ELEMENT_BYTES)
				return { ok: false, error: "response_too_large" };
		}
	}

	if (raw_bytes == 0 || in_str || depth != 0 || in_connections_array)
		return { ok: false, error: "api_failed" };

	let base;
	try {
		base = json(skeleton);
	} catch (e) {
		return { ok: false, error: "api_failed" };
	}

	if (type(base) != "object")
		return { ok: false, error: "api_failed" };

	if (!saw_connections_array && base.connections != null)
		return { ok: false, error: "api_failed" };
	if (!saw_connections_array && !exists(base, "connections"))
		return { ok: false, error: "api_failed" };

	if (summary_only) {
		return {
			ok: true,
			value: {
				connections: filtered_count,
				uploadTotal: base.uploadTotal,
				downloadTotal: base.downloadTotal,
				memory: base.memory
			}
		};
	}

	base.connections = filtered_connections;
	return { ok: true, value: base };
}

return {
	filter_dashboard_payload,
	is_dashboard_hidden,
	read_filtered_connections_stream
};
