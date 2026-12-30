// HTTP/HTTPS transport for subscription downloads with strict size limits,
// timeout enforcement, atomic temporary writes, and secret-free diagnostics.
// Depends on: subscription.io, subscription.subscription_result.

let fs = require("fs");
let subscription_io = require("subscription.io");
let sub_result = require("subscription.subscription_result");
let resource_mgr = require("service.resource_manager");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function shell_quote(value) {
	return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
	let parts = [];
	for (let arg in (args || []))
		push(parts, shell_quote(arg));
	return join(" ", parts);
}

function unlink_path(path) {
	try {
		fs.unlink(as_string(path));
	} catch (e) {}
}

function file_nonempty(path) {
	let st = fs.stat(as_string(path));
	return st != null && st.size != null && st.size > 0;
}

function parse_http_headers_diag(headers_path, initial_host) {
	let result = {
		http_code: 0,
		redirects: 0,
		final_host: as_string(initial_host)
	};
	let data = as_string(headers_path) != "" ? fs.readfile(headers_path) : null;
	if (data == null || data == "")
		return result;

	for (let raw_line in split(as_string(data), "\n")) {
		let line = trim(replace(as_string(raw_line), /\r/g, ""));
		if (line == "")
			continue;
		let sm = match(line, /^HTTP\/[0-9.]+[ \t]+([0-9]{3})([ \t]|$)/);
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
				let h = sub_result.sanitize_url_host(loc);
				if (h != "")
					result.final_host = h;
			}
		}
	}
	return result;
}

function build_curl_args(opts) {
	opts = opts || {};
	let max_bytes = int(opts.max_bytes || subscription_io.SOURCE_LIMIT);
	let timeout = int(opts.connect_timeout || 15);
	let max_time = int(opts.max_time || 30);
	let args = [
		"curl", "-fL", "-sS",
		"--max-time", max_time,
		"--max-filesize", max_bytes,
		"--max-redirs", "10",
		"--connect-timeout", timeout,
		"--speed-time", timeout,
		"--speed-limit", "1"
	];
	if (as_string(opts.http_proxy_address) != "") {
		push(args, "-x");
		push(args, "http://" + as_string(opts.http_proxy_address));
	}
	if (as_string(opts.headers_tmpfile) != "") {
		push(args, "-D");
		push(args, as_string(opts.headers_tmpfile));
	}
	for (let header in (opts.request_headers || [])) {
		push(args, "-H");
		push(args, as_string(header));
	}
	push(args, as_string(opts.url));
	return args;
}

// Download subscription body atomically into filepath.
// Never leaves partial/oversized/failed output at filepath.
function download(opts) {
	opts = opts || {};
	let url = as_string(opts.url);
	let filepath = as_string(opts.filepath);
	let http_proxy_address = as_string(opts.http_proxy_address || "");
	let headers_filepath = as_string(opts.headers_filepath || "");
	let retries = int(opts.retries || 3);
	let wait_seconds = int(opts.wait_seconds || 2);
	let connect_timeout = int(opts.connect_timeout || 15);
	let max_bytes = int(opts.max_bytes || subscription_io.SOURCE_LIMIT);
	let deadline = opts.deadline != null ? int(opts.deadline) : (int(clock(true)[0]) + 45);
	let request_headers = opts.request_headers || [];
	let runner = opts.runner;

	let stamp = clock();
	let suffix = sprintf(".part.%d.%d", stamp[0], stamp[1]);
	let tmpfile = filepath + suffix;
	let headers_tmpfile = (headers_filepath != "" ? headers_filepath : filepath + ".hdr") + suffix;
	let host = sub_result.sanitize_url_host(url);
	let last_diag = {
		status: 1,
		curl_code: 1,
		http_code: 0,
		redirects: 0,
		host,
		redirect_host: "",
		stage: "network_error",
		bytes: 0
	};

	unlink_path(tmpfile);
	unlink_path(headers_tmpfile);

	if (opts.check_disk_space !== false) {
		let dir_idx = rindex(filepath, "/");
		let target_dir = dir_idx > 0 ? substr(filepath, 0, dir_idx) : "/tmp";
		let space_chk = resource_mgr.check_free_space(target_dir, int(opts.expected_bytes || 0), opts);
		if (!space_chk.ok) {
			last_diag.status = 1;
			last_diag.curl_code = 23;
			last_diag.stage = "insufficient_space";
			return last_diag;
		}
	}

	for (let attempt = 1; attempt <= retries; attempt++) {
		let remaining = deadline - int(clock(true)[0]);
		if (remaining <= 0) {
			last_diag.status = 28;
			last_diag.curl_code = 28;
			last_diag.stage = "timeout";
			return last_diag;
		}

		let status = 1;
		let copied = { ok: false, bytes: 0, too_large: false };
		let closed = false;
		let hdr_diag = { http_code: 0, redirects: 0, final_host: host };

		if (type(runner) == "function") {
			let sim = runner({
				url,
				attempt,
				remaining,
				max_bytes,
				tmpfile,
				headers_tmpfile,
				http_proxy_address,
				request_headers
			}) || {};
			status = int(sim.status != null ? sim.status : 1);
			copied = {
				ok: !!sim.ok,
				bytes: int(sim.bytes || 0),
				too_large: !!sim.too_large
			};
			closed = sim.closed != null ? !!sim.closed : true;
			hdr_diag = {
				http_code: int(sim.http_code || 0),
				redirects: int(sim.redirects || 0),
				final_host: as_string(sim.final_host || host)
			};
		} else {
			let args = build_curl_args({
				url,
				http_proxy_address,
				headers_tmpfile,
				request_headers,
				max_bytes,
				connect_timeout,
				max_time: min(30, remaining)
			});
			let pipe = fs.popen(command_from_args(args) + " 2>/dev/null", "r");
			let output = fs.open(tmpfile, "w");
			if (pipe && output && fs.chmod(tmpfile, 384))
				copied = subscription_io.copy_stream(pipe, output, max_bytes);
			closed = output ? output.close() : false;
			status = pipe ? int(pipe.close()) : 1;
			if (status > 255)
				status = int(status / 256);
			hdr_diag = parse_http_headers_diag(headers_tmpfile, host);
		}

		let oversized = copied.too_large || status == 63 ||
			subscription_io.exceeds_limit(headers_tmpfile, subscription_io.HEADER_LIMIT);
		let empty_body = status == 0 && (!copied.bytes || copied.bytes <= 0);

		last_diag = {
			status,
			curl_code: status,
			http_code: hdr_diag.http_code,
			redirects: hdr_diag.redirects,
			host,
			redirect_host: hdr_diag.final_host != host ? hdr_diag.final_host : "",
			stage: sub_result.classify_download_stage(status, hdr_diag.http_code, http_proxy_address != "", oversized, empty_body),
			bytes: copied.bytes
		};

		if (status == 0 && copied.ok && closed && !oversized && copied.bytes > 0 &&
			subscription_io.complete_file(tmpfile, copied.bytes) && fs.rename(tmpfile, filepath)) {
			if (headers_filepath != "") {
				if (file_nonempty(headers_tmpfile))
					fs.rename(headers_tmpfile, headers_filepath);
				else {
					unlink_path(headers_filepath);
					unlink_path(headers_tmpfile);
				}
			} else {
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
			last_diag.status = 1;
			break;
		}
		if (attempt < retries && type(runner) != "function")
			system("sleep " + min(wait_seconds, max(0, deadline - int(clock(true)[0]))));
	}

	unlink_path(tmpfile);
	unlink_path(headers_tmpfile);
	if (last_diag.status != 6 && last_diag.status != 28 && last_diag.status != 63)
		last_diag.status = 1;
	return last_diag;
}

return {
	parse_http_headers_diag,
	build_curl_args,
	download
};
