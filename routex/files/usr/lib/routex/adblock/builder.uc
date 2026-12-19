#!/usr/bin/env ucode
// RouteX Adblock — List Downloader, OOM-Safe Builder, Atomic Installer, Rollback, Domain Checker & Cron

let fs = require("fs");
let common = require("adblock.common");

function source_urls(id) {
	let lv = common.level_info(id);
	if (lv) {
		return [
			common.HAGEZI_GH_BASE + "/" + lv.file,
			common.HAGEZI_CDN_BASE + "/" + lv.file
		];
	}
	if (common.EXTRA_LISTS[id]) {
		let f = common.EXTRA_LISTS[id].file;
		return [
			common.HAGEZI_GH_BASE + "/" + f,
			common.HAGEZI_CDN_BASE + "/" + f
		];
	}
	if (substr(id, 0, 2) == "t_") {
		let tid = substr(id, 2);
		let td = common.tachyon_domain_info(tid);
		if (td) {
			return [
				common.TACHYON_GH_BASE + "/release/domains/" + tid + ".lst",
				common.TACHYON_CDN_BASE + "/release/domains/" + tid + ".lst"
			];
		}
	}
	return [];
}

function source_min_lines(id) {
	let lv = common.level_info(id);
	if (lv) return lv.min_lines;
	if (common.EXTRA_LISTS[id]) return common.EXTRA_LISTS[id].min_lines;
	if (substr(id, 0, 2) == "t_") {
		let td = common.tachyon_domain_info(substr(id, 2));
		if (td) return td.min_lines;
	}
	return 10;
}

function source_file_path(id) {
	let gz = common.SRC_DIR + "/" + id + ".txt.gz";
	if (fs.stat(gz) != null) return gz;
	let txt = common.SRC_DIR + "/" + id + ".txt";
	if (fs.stat(txt) != null) return txt;
	return "";
}

function source_cat_cmd(id) {
	let p = source_file_path(id);
	if (p == "") return "";
	if (match(p, /\.gz$/) != null)
		return "gzip -dc " + common.shell_quote(p);
	return "cat " + common.shell_quote(p);
}

function has_gzip() {
	return common.run_cmd("command -v gzip >/dev/null 2>&1") == 0;
}

function fetch_url(url, dest, timeout_sec) {
	timeout_sec = int(timeout_sec || 120);
	let base = "curl -fsSL --connect-timeout 15 --speed-limit 20000 --speed-time 15 --max-time " + timeout_sec +
		" --retry 2 --retry-delay 2 -o " + common.shell_quote(dest);
	let proxy = common.get_routex_proxy_url();
	if (proxy != "") {
		let r = common.capture_cmd(base + " --proxy " + common.shell_quote(proxy) + " " + common.shell_quote(url));
		if (r.code == 0 && fs.stat(dest) != null)
			return r;
		fs.unlink(dest);
	}
	return common.capture_cmd(base + " " + common.shell_quote(url));
}

// Parse HaGeZi dnsmasq format (local=/domain/ or address=/domain/) or plain domain list into clean domain lines
function download_source(id, log_fn) {
	let urls = source_urls(id);
	if (length(urls) == 0)
		return { ok: false, error: "unknown_source" };

	common.ensure_dirs();
	let min_lines = source_min_lines(id);
	let title = common.source_title(id);
	let tmp_dl = common.JOBS_DIR + "/ab.dl." + id + "." + common.current_pid();
	let tmp_clean = common.JOBS_DIR + "/ab.clean." + id + "." + common.current_pid();
	let is_hagezi = (substr(id, 0, 2) != "t_");
	let last_err = "download_failed";

	for (let url in urls) {
		let host = replace(replace(url, /^https?:\/\//, ""), /\/.*$/, "");
		if (log_fn) log_fn("Скачиваем " + title + " (" + host + ")...");
		fs.unlink(tmp_dl);
		fs.unlink(tmp_clean);
		let res = fetch_url(url, tmp_dl, 180);
		if (res.code != 0 || fs.stat(tmp_dl) == null) {
			last_err = common.trim_str(res.out) || ("curl exit " + res.code);
			if (log_fn) log_fn("  ! Не удалось скачать с " + host + ": " + last_err);
			continue;
		}

		// Extract version comment if present (HaGeZi header: "# Version: 2026...")
		let ver_res = common.capture_cmd("head -n 20 " + common.shell_quote(tmp_dl) + " | sed -n 's/^# Version:[[:space:]]*//p' | head -n1");
		let version = common.trim_str(ver_res.out);

		// Clean and normalize domains: pure-C sed+tr for HaGeZi (~6x faster than BusyBox awk)
		let clean_rc = 0;
		if (is_hagezi) {
			clean_rc = common.run_checked_pipe([
				"tr -d '\\r' < " + common.shell_quote(tmp_dl),
				"sed -n 's/^local=\\/\\([A-Za-z0-9._-][A-Za-z0-9._-]*\\)\\/$/\\1/p;s/^address=\\/\\([A-Za-z0-9._-][A-Za-z0-9._-]*\\)\\/$/\\1/p'",
				"tr 'A-Z' 'a-z' > " + common.shell_quote(tmp_clean)
			]);
		} else {
			let awk_script = '{ sub(/\\r$/, ""); sub(/[ \\t]*#.*$/, ""); gsub(/^[ \\t]+|[ \\t]+$/, ""); if (/^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$/) print tolower($0) }';
			clean_rc = common.run_cmd("awk " + common.shell_quote(awk_script) + " " + common.shell_quote(tmp_dl) + " > " + common.shell_quote(tmp_clean));
		}
		fs.unlink(tmp_dl);
		if (clean_rc != 0) {
			fs.unlink(tmp_clean);
			last_err = "parse_failed";
			continue;
		}

		let wc_res = common.capture_cmd("wc -l < " + common.shell_quote(tmp_clean));
		let count = int(common.trim_str(wc_res.out));
		if (count < min_lines) {
			fs.unlink(tmp_clean);
			last_err = "incomplete_file (" + count + " < " + min_lines + ")";
			if (log_fn) log_fn("  ! Получен неполный файл (" + count + " записей), пробуем зеркало...");
			continue;
		}

		// Store compressed if gzip exists to preserve router overlay flash
		let dest_gz = common.SRC_DIR + "/" + id + ".txt.gz";
		let dest_txt = common.SRC_DIR + "/" + id + ".txt";
		if (has_gzip()) {
			let gz_tmp = dest_gz + ".tmp." + common.current_pid();
			if (common.run_cmd("gzip -1 -c " + common.shell_quote(tmp_clean) + " > " + common.shell_quote(gz_tmp)) == 0 && fs.rename(gz_tmp, dest_gz)) {
				fs.unlink(dest_txt);
				fs.unlink(tmp_clean);
			} else {
				fs.unlink(gz_tmp);
				fs.rename(tmp_clean, dest_txt);
				fs.unlink(dest_gz);
			}
		} else {
			fs.rename(tmp_clean, dest_txt);
			fs.unlink(dest_gz);
		}

		let meta = common.load_meta();
		meta.sources[id] = { count, version, updated: time() };
		common.save_meta(meta);

		if (log_fn) log_fn("  ✓ " + title + ": " + count + " доменов" + (version != "" ? " (v" + version + ")" : ""));
		return { ok: true, count, version };
	}

	fs.unlink(tmp_dl);
	fs.unlink(tmp_clean);
	return { ok: false, error: last_err };
}

function cleanup_unused_sources(active_ids) {
	let keep = {};
	for (let id in active_ids) keep[id] = true;
	let entries = fs.lsdir(common.SRC_DIR);
	if (entries) {
		for (let f in entries) {
			let id = replace(replace(f, /\.txt\.gz$/, ""), /\.txt$/, "");
			if (!keep[id])
				fs.unlink(common.SRC_DIR + "/" + f);
		}
	}
	let meta = common.load_meta();
	if (type(meta.sources) == "object") {
		let changed = false;
		for (let id in keys(meta.sources)) {
			if (!keep[id]) {
				delete meta.sources[id];
				changed = true;
			}
		}
		if (changed) common.save_meta(meta);
	}
}

// OOM-safe builder: builds routex-adblock.conf with whitelist/blacklist and lean fallback
function build_dnsmasq_conf(cfg, out_path, log_fn) {
	let raw_ids = common.active_domain_source_ids(cfg);
	let ids = [];
	for (let id in raw_ids) {
		if (source_file_path(id) != "") {
			push(ids, id);
		} else if (substr(id, 0, 2) != "t_") {
			return { ok: false, error: "missing_source:" + id, message: "Нет скачанного списка " + common.source_title(id) };
		}
	}
	if (length(ids) == 0)
		return { ok: false, error: "no_sources", message: "Нет доступных списков для сборки" };

	common.ensure_dirs();
	let pid = common.current_pid();
	let allow_tmp = common.JOBS_DIR + "/ab.allow." + pid;
	let block_tmp = common.JOBS_DIR + "/ab.block." + pid;
	let count_tmp = out_path + ".count";

	// Combine user whitelist + RouteX built-in exclusions
	let allow_domains = common.normalize_domain_lines(common.load_allow_text());
	let own_hosts = common.get_routex_own_hosts();
	let allow_seen = {};
	let merged_allow = [];
	for (let d in allow_domains) {
		if (!allow_seen[d]) { allow_seen[d] = true; push(merged_allow, d); }
	}
	for (let d in own_hosts) {
		if (!allow_seen[d]) { allow_seen[d] = true; push(merged_allow, d); }
	}
	let block_domains = common.normalize_domain_lines(common.load_block_text());
	let block_seen = {};
	let uniq_block = [];
	for (let d in block_domains) {
		if (!block_seen[d]) { block_seen[d] = true; push(uniq_block, d); }
	}
	let effective_allow = [];
	for (let d in merged_allow) {
		if (!block_seen[d]) push(effective_allow, d);
	}

	let cat_parts = [];
	for (let id in ids) {
		let c = source_cat_cmd(id);
		if (c != "") push(cat_parts, c);
	}
	let stream_cmd = "{ " + join("; ", cat_parts) + "; }";

	// Pure-C fast path (grep -vE + sed): ~5x faster than BusyBox awk and <3 MB RAM
	if (length(effective_allow) <= 80 && length(uniq_block) <= 80) {
		fs.unlink(out_path);
		let prefix_lines = [];
		for (let b in uniq_block)
			push(prefix_lines, "local=/" + b + "/");
		fs.writefile(out_path, length(prefix_lines) > 0 ? (join("\n", prefix_lines) + "\n") : "");

		let pat_parts = [];
		if (length(effective_allow) > 0) {
			let esc_allow = [];
			for (let a in effective_allow) push(esc_allow, replace(a, /\./g, "\\."));
			push(pat_parts, "(^|\\.)(" + join("|", esc_allow) + ")$");
		}
		if (length(uniq_block) > 0) {
			let esc_blk = [];
			for (let b in uniq_block) push(esc_blk, replace(b, /\./g, "\\."));
			push(pat_parts, "^(" + join("|", esc_blk) + ")$");
		}

		let fast_stages = [ stream_cmd ];
		if (length(pat_parts) > 0)
			push(fast_stages, "{ grep -v -E " + common.shell_quote(join("|", pat_parts)) + " || [ $? -eq 1 ]; }");
		push(fast_stages, "sed '/^$/d;s|^|local=/|;s|$|/|' >> " + common.shell_quote(out_path) + " 2>/dev/null");
		let fast_rc = common.run_checked_pipe(fast_stages);
		if (fast_rc == 0) {
			let blocked_cnt = int(common.trim_str(common.capture_cmd("wc -l < " + common.shell_quote(out_path)).out));
			if (length(effective_allow) > 0) {
				let f = fs.open(out_path, "a");
				if (f) {
					for (let a in effective_allow)
						f.write("server=/" + a + "/#\n");
					f.close();
				}
			}
			if (blocked_cnt > 0)
				return { ok: true, count: blocked_cnt, lean: false, note: "" };
		}
		fs.unlink(out_path);
	}

	// Fallback AWK path for large manual whitelist/blacklist (>80 entries)
	fs.writefile(allow_tmp, join("\n", merged_allow) + (length(merged_allow) > 0 ? "\n" : ""));
	fs.writefile(block_tmp, join("\n", uniq_block) + (length(uniq_block) > 0 ? "\n" : ""));

	// Determine whether we have enough RAM to deduplicate across multiple lists
	let dedup = length(ids) > 1 ? 1 : 0;
	let lean_note = "";
	if (dedup == 1) {
		let meta = common.load_meta();
		let est_lines = 0;
		for (let id in ids)
			est_lines += int((meta.sources[id] && meta.sources[id].count) || 50000);
		let need_kb = int(est_lines / 12) + 24576;
		let mem = common.get_mem_info();
		if (mem.avail_kb > 0 && mem.avail_kb < need_kb) {
			dedup = 0;
			lean_note = "Памяти впритык (" + int(mem.avail_kb / 1024) + " МБ) — сборка в экономном режиме без дедупликации";
			if (log_fn) log_fn("  · " + lean_note);
		}
	}

	let awk_prog =
		'BEGIN { ' +
		'  while ((getline l < af) > 0) if (l != "") A[l] = 1; close(af); ' +
		'  while ((getline l < bf) > 0) if (l != "" && !(l in K)) { K[l] = 1; print "local=/" l "/"; n++ } close(bf); ' +
		'} ' +
		'{ ' +
		'  d = $0; ' +
		'  if (d == "" || (d in K)) next; ' +
		'  if (dedup) { if (d in S) next; S[d] = 1 } ' +
		'  x = d; ' +
		'  while (1) { ' +
		'    if (x in A) next; ' +
		'    i = index(x, "."); if (!i) break; ' +
		'    x = substr(x, i + 1); ' +
		'  } ' +
		'  print "local=/" d "/"; n++; ' +
		'} ' +
		'END { ' +
		'  for (a in A) if (!(a in K)) print "server=/" a "/#"; ' +
		'  print n + 0 > cf; ' +
		'}';

	let built_ok = false;
	let last_rc = 0;
	for (let attempt = 0; attempt < 2; attempt++) {
		fs.unlink(out_path);
		fs.unlink(count_tmp);
		let awk_stage = "awk -v af=" + common.shell_quote(allow_tmp) +
			" -v bf=" + common.shell_quote(block_tmp) +
			" -v dedup=" + dedup +
			" -v cf=" + common.shell_quote(count_tmp) +
			" " + common.shell_quote(awk_prog) +
			" > " + common.shell_quote(out_path) + " 2>/dev/null";
		last_rc = common.run_checked_pipe([ stream_cmd, awk_stage ]);
		if (last_rc == 0) {
			built_ok = true;
			break;
		}
		// OOM killer (SIGKILL = 137 >= 128): retry once in lean mode
		if (last_rc >= 128 && dedup == 1) {
			dedup = 0;
			lean_note = "Не хватило RAM при сборке — повтор в экономном режиме без дедупликации";
			if (log_fn) log_fn("  · " + lean_note);
			continue;
		}
		break;
	}

	fs.unlink(allow_tmp);
	fs.unlink(block_tmp);

	if (!built_ok) {
		fs.unlink(out_path);
		fs.unlink(count_tmp);
		let msg = last_rc >= 128
			? "Не хватило оперативной памяти для сборки списка — выберите список поменьше или отключите TIF"
			: "Не удалось собрать список (код " + last_rc + ")";
		return { ok: false, error: last_rc >= 128 ? "oom" : "build_failed", message: msg };
	}

	let count = int(common.trim_str(fs.readfile(count_tmp) || "0"));
	fs.unlink(count_tmp);
	if (count <= 0) {
		fs.unlink(out_path);
		return { ok: false, error: "empty_list", message: "Итоговый список оказался пустым" };
	}

	return { ok: true, count, lean: dedup == 0 && length(ids) > 1, note: lean_note };
}

let dnsmasq_resolver_warned = false;

function has_primary_dnsmasq_pid() {
	let pid_res = common.capture_cmd("pidof dnsmasq");
	if (pid_res.code != 0)
		return false;
	let free_pid = common.trim_str(fs.readfile(common.FREE_DNS_PID) || "");
	for (let p in split(common.trim_str(pid_res.out), /\s+/)) {
		if (p != "" && p != free_pid)
			return true;
	}
	return false;
}

function dns_port53_listening() {
	let checks = [
		{ path: "/proc/net/udp", state: "07" },
		{ path: "/proc/net/tcp", state: "0A" },
		{ path: "/proc/net/udp6", state: "07" },
		{ path: "/proc/net/tcp6", state: "0A" }
	];
	for (let ch in checks) {
		let raw = fs.readfile(ch.path);
		if (!raw || index(raw, ":0035 ") < 0) continue;
		for (let line in split(raw, /\n/)) {
			if (index(line, ":0035 ") < 0) continue;
			let cols = split(common.trim_str(line), /\s+/);
			// cols: [slot, local_addr:port, rem_addr:port, st, ...]
			if (length(cols) >= 4 && substr(cols[1], -5) == ":0035" && cols[3] == ch.state)
				return true;
		}
	}
	return false;
}

function dnsmasq_is_alive() {
	if (!has_primary_dnsmasq_pid())
		return false;

	// Check actual DNS responsiveness on 127.0.0.1:53 (works offline via localhost)
	if (common.run_cmd("command -v dig >/dev/null 2>&1") == 0) {
		let r = common.capture_cmd("dig +time=2 +tries=1 +noall +comments @127.0.0.1 localhost A");
		if (r.code == 0 && match(r.out, /status:\s*(NOERROR|NXDOMAIN|REFUSED|SERVFAIL)/) != null)
			return true;
		return false;
	}
	if (common.run_cmd("command -v nslookup >/dev/null 2>&1") == 0) {
		return common.run_cmd("nslookup localhost 127.0.0.1 >/dev/null 2>&1") == 0;
	}
	// Fallback when neither dig nor nslookup is installed: require primary PID + kernel socket on :53
	if (!dnsmasq_resolver_warned) {
		dnsmasq_resolver_warned = true;
		common.log_syslog("Отсутствуют dig и nslookup — проверка dnsmasq выполняется по PID и сокету :53", "warn");
	}
	return dns_port53_listening();
}

function wait_dnsmasq_init_idle() {
	for (let w = 0; w < 10; w++) {
		if (common.run_cmd("pgrep -f '/etc/init.d/dnsmasq' >/dev/null 2>&1") != 0)
			break;
		common.run_cmd("sleep 1");
	}
}

function restart_dnsmasq() {
	wait_dnsmasq_init_idle();
	return common.run_cmd("[ -x " + common.shell_quote(common.DNSMASQ_INIT) + " ] && " + common.shell_quote(common.DNSMASQ_INIT) + " restart >/dev/null 2>&1") == 0;
}

function restart_dnsmasq_and_wait(max_sec) {
	max_sec = int(max_sec || 20);
	let ok = restart_dnsmasq();
	for (let t = 0; t < max_sec; t++) {
		if (dnsmasq_is_alive()) return true;
		if (t == 8 && common.run_cmd("pgrep -f '/etc/init.d/dnsmasq' >/dev/null 2>&1") != 0)
			common.run_cmd("[ -x " + common.shell_quote(common.DNSMASQ_INIT) + " ] && " + common.shell_quote(common.DNSMASQ_INIT) + " start >/dev/null 2>&1");
		common.run_cmd("sleep 1");
	}
	return ok && dnsmasq_is_alive();
}

function unplug_dnsmasq_conf() {
	for (let d in common.get_all_dnsmasq_conf_dirs()) {
		fs.unlink(d + "/" + common.CONF_NAME);
		fs.unlink(d + "/" + common.CONF_NAME + ".tmp");
	}
	fs.unlink(common.RUN_DIR + "/paused.conf");
}

function stash_dnsmasq_conf() {
	common.ensure_dirs();
	let stash = common.RUN_DIR + "/paused.conf";
	fs.unlink(stash);
	let saved = false;
	for (let d in common.get_all_dnsmasq_conf_dirs()) {
		let cur = d + "/" + common.CONF_NAME;
		let st = fs.stat(cur);
		if (!saved && st && st.size > 0) {
			if (fs.rename(cur, stash) || common.run_cmd("mv -f " + common.shell_quote(cur) + " " + common.shell_quote(stash) + " 2>/dev/null") == 0)
				saved = true;
		}
		fs.unlink(cur);
		fs.unlink(cur + ".tmp");
	}
	return saved;
}

function restore_stashed_conf() {
	let stash = common.RUN_DIR + "/paused.conf";
	let st = fs.stat(stash);
	if (!st || st.size <= 0) return false;
	let dirs = common.get_dnsmasq_conf_dirs();
	if (length(dirs) == 0) return false;
	let ok = true;
	for (let i = 0; i < length(dirs); i++) {
		let d = dirs[i];
		common.ensure_dir(d);
		let dst = d + "/" + common.CONF_NAME;
		if (i == length(dirs) - 1) {
			if (!fs.rename(stash, dst) && common.run_cmd("mv -f " + common.shell_quote(stash) + " " + common.shell_quote(dst) + " 2>/dev/null") != 0)
				ok = false;
		} else {
			if (common.run_cmd("cp -f " + common.shell_quote(stash) + " " + common.shell_quote(dst) + " 2>/dev/null") != 0)
				ok = false;
		}
	}
	fs.unlink(stash);
	return ok;
}

// Atomic install with dnsmasq --test pre-check and 30s liveness rollback
function install_dnsmasq_conf(new_conf_path, log_fn, on_after_copy) {
	let dirs = common.get_dnsmasq_conf_dirs();
	let bak = common.JOBS_DIR + "/ab.old." + common.current_pid();

	// Pre-test syntax only if enough free RAM to avoid OOM alongside running dnsmasq
	let st_new = fs.stat(new_conf_path);
	let conf_kb = st_new ? int((st_new.size || 0) / 1024) : 0;
	let mem = common.get_mem_info();
	let test_rc = 0;
	if (mem.avail_kb > 0 && mem.avail_kb < (conf_kb * 4 + 16384)) {
		if (log_fn) log_fn("  · Мало свободной RAM (" + int(mem.avail_kb / 1024) + " МБ) — предпроверка dnsmasq --test пропущена, защитит 30с автооткат");
	} else {
		test_rc = common.run_cmd("dnsmasq --test --conf-file=" + common.shell_quote(new_conf_path) + " >/dev/null 2>&1");
		if (test_rc >= 128) {
			if (log_fn) log_fn("  · Предпроверка dnsmasq --test пропущена из-за нехватки RAM — проверим при запуске с автооткатом");
		} else if (test_rc != 0) {
			return { ok: false, error: "dnsmasq_test_failed", message: "dnsmasq отклонил собранный конфиг — ничего не изменено" };
		}
	}

	// Backup previous conf if any
	fs.unlink(bak);
	let had_prev = false;
	for (let d in dirs) {
		let cur = d + "/" + common.CONF_NAME;
		if (fs.stat(cur) != null && fs.stat(cur).size > 0) {
			if (common.run_cmd("cp -f " + common.shell_quote(cur) + " " + common.shell_quote(bak)) == 0) {
				had_prev = true;
				break;
			}
		}
	}

	function rollback() {
		for (let d in dirs) {
			let cur = d + "/" + common.CONF_NAME;
			fs.unlink(cur + ".tmp");
			if (had_prev && fs.stat(bak) != null)
				common.run_cmd("cp -f " + common.shell_quote(bak) + " " + common.shell_quote(cur));
			else
				fs.unlink(cur);
		}
		fs.unlink(bak);
		restart_dnsmasq();
	}

	// Copy atomically to all active dnsmasq conf-dirs
	for (let d in dirs) {
		common.ensure_dir(d);
		let dst = d + "/" + common.CONF_NAME;
		let tmp = dst + ".tmp";
		if (common.run_cmd("cp -f " + common.shell_quote(new_conf_path) + " " + common.shell_quote(tmp)) != 0 || !fs.rename(tmp, dst)) {
			rollback();
			return { ok: false, error: "no_space", message: "Не хватило места в /tmp для списка — возвращено прежнее состояние" };
		}
	}

	if (type(on_after_copy) == "function")
		on_after_copy(dirs);

	restart_dnsmasq();

	// 30-second DNS liveness watchdog (1s cadence + procd start nudge at t=10)
	for (let t = 0; t < 30; t++) {
		common.run_cmd("sleep 1");
		if (dnsmasq_is_alive()) {
			fs.unlink(bak);
			return { ok: true };
		}
		if (t == 10 && common.run_cmd("pgrep -f '/etc/init.d/dnsmasq' >/dev/null 2>&1") != 0)
			common.run_cmd("[ -x " + common.shell_quote(common.DNSMASQ_INIT) + " ] && " + common.shell_quote(common.DNSMASQ_INIT) + " start >/dev/null 2>&1");
	}

	if (log_fn) log_fn("  ! dnsmasq не ответил в течение 30 секунд — выполняем автоматический откат!");
	common.log_syslog("dnsmasq failed 30s healthcheck after adblock update; rolling back", "warn");
	rollback();
	return { ok: false, error: "dnsmasq_rollback", message: "dnsmasq не отвечает с новым списком — выполнен откат" };
}

// Check a single domain (and all its parent domains) against blacklist, whitelist, and active sources.
// Priority mirrors build_dnsmasq_conf: an exact blacklist match beats the whitelist, while a more
// specific whitelist entry (the domain itself or one of its parents) overrides a broader parent blacklist.
function check_domain(cfg, raw_domain) {
	let q = common.normalize_domain(raw_domain);
	if (q == "")
		return { ok: false, error: "invalid_domain", message: "Введите корректный домен, например doubleclick.net" };

	if (!cfg.enabled)
		return { ok: true, domain: q, state: "off", source: "", matched_rule: "" };

	// Build parent hierarchy: a.b.c -> [a.b.c, b.c, c]
	let chain = [];
	let cur = q;
	while (true) {
		push(chain, cur);
		let dot = index(cur, ".");
		if (dot < 0) break;
		cur = substr(cur, dot + 1);
	}

	let blk = {};
	for (let d in common.normalize_domain_lines(common.load_block_text()))
		blk[d] = true;
	let user_allow = {};
	for (let d in common.normalize_domain_lines(common.load_allow_text()))
		user_allow[d] = true;
	let own_allow = {};
	for (let d in common.get_routex_own_hosts())
		own_allow[d] = true;

	// Walk from most-specific to least-specific to match dnsmasq longest-domain precedence:
	// at equal specificity, blacklist beats whitelist; at different levels, the more specific rule wins.
	for (let c in chain) {
		if (blk[c]) {
			return {
				ok: true,
				domain: q,
				state: "blocked",
				in_blacklist: true,
				source: "Чёрный список",
				matched_rule: c
			};
		}
		if (user_allow[c] || own_allow[c]) {
			let allow_builtin = !user_allow[c];
			return {
				ok: true,
				domain: q,
				state: "allowed",
				in_whitelist: !allow_builtin,
				builtin_allow: allow_builtin,
				source: "",
				matched_rule: "",
				allow_rule: c
			};
		}
	}

	// 4. Downloaded source lists (fast pure-C grep -Fx, with uncompressed active-conf pre-check)
	let grep_chain_args = [];
	let conf_chain_args = [];
	for (let c in chain) {
		if (index(c, ".") < 0) continue; // skip bare TLD
		push(grep_chain_args, "-e " + common.shell_quote(c));
		push(conf_chain_args, "-e " + common.shell_quote("local=/" + c + "/"));
	}

	// Fast negative-shortcircuit: if active uncompressed routex-adblock.conf exists in tmpfs
	// (and we are not running against an isolated test DATA_DIR), a single grep -Fx avoids
	// decompressing all *.txt.gz sources on non-blocked domains.
	let active_conf = "";
	if (common.DATA_DIR == "/etc/routex/adblock") {
		for (let d in common.get_dnsmasq_conf_dirs()) {
			let p = d + "/" + common.CONF_NAME;
			let st = fs.stat(p);
			if (st && st.size > 0) { active_conf = p; break; }
		}
	}
	let conf_hit_rule = "";
	if (active_conf != "" && length(conf_chain_args) > 0) {
		let cr = common.capture_cmd("grep -Fx -m 1 " + join(" ", conf_chain_args) + " " + common.shell_quote(active_conf));
		let cm = common.trim_str(cr.out);
		if (cm == "") {
			return {
				ok: true,
				domain: q,
				state: "not_listed",
				in_whitelist: false,
				builtin_allow: false,
				allow_rule: "",
				source: "",
				matched_rule: ""
			};
		}
		conf_hit_rule = replace(replace(cm, /^local=\//, ""), /\/$/, "");
	}

	let ids = common.active_domain_source_ids(cfg);
	let hit_id = "";
	let hit_rule = "";
	let src_grep = conf_hit_rule != ""
		? ("-e " + common.shell_quote(conf_hit_rule))
		: join(" ", grep_chain_args);
	if (src_grep != "") {
		for (let id in ids) {
			let cat_cmd = source_cat_cmd(id);
			if (cat_cmd == "") continue;
			let res = common.capture_cmd(cat_cmd + " | grep -Fx -m 1 " + src_grep);
			let m = common.trim_str(res.out);
			if (m != "") {
				hit_id = id;
				hit_rule = m;
				break;
			}
		}
	}

	if (hit_id != "" || conf_hit_rule != "") {
		return {
			ok: true,
			domain: q,
			state: "blocked",
			in_blacklist: false,
			source: hit_id != "" ? common.source_title(hit_id) : "Активный список",
			matched_rule: hit_rule != "" ? hit_rule : conf_hit_rule
		};
	}
	return {
		ok: true,
		domain: q,
		state: "not_listed",
		in_whitelist: false,
		builtin_allow: false,
		allow_rule: "",
		source: "",
		matched_rule: ""
	};
}

function update_cron_line(tag, line_or_null) {
	common.ensure_dir(replace(common.CRON_FILE, /\/[^\/]+$/, ""));
	let raw = fs.readfile(common.CRON_FILE) || "";
	let kept = [];
	let existing = "";
	let tag_len = length(tag);
	for (let l in split(raw, /\r?\n/)) {
		// Match the tag as a literal, whitespace-delimited suffix (tags are written at end of line),
		// so e.g. "# routex-adblock" can never match "# routex-adblock-stats" by prefix.
		let s = replace(l, /\s+$/, "");
		if (length(s) >= tag_len && substr(s, length(s) - tag_len) == tag &&
			(length(s) == tag_len || match(substr(s, length(s) - tag_len - 1, 1), /[ \t]/) != null)) {
			existing = l;
			continue;
		}
		if (l != "") push(kept, l);
	}
	let desired = line_or_null || "";
	if (existing == desired)
		return true;
	if (desired != "")
		push(kept, desired);
	let body = length(kept) > 0 ? join("\n", kept) + "\n" : "";
	common.write_text_atomic(common.CRON_FILE, body);
	if (common.CRON_FILE == "/etc/crontabs/root")
		common.run_cmd("[ -x /etc/init.d/cron ] && /etc/init.d/cron restart >/dev/null 2>&1");
	return true;
}

function sync_update_cron(cfg) {
	// Clean up legacy pre-suffix tag ("# routex-adblock") without touching -update/-stats/-pause
	update_cron_line("# routex-adblock", null);
	if (cfg.enabled && cfg.auto_update) {
		let m = int(cfg.update_minute);
		if (m < 0 || m > 59) {
			m = int((time() + common.current_pid() * 17) % 60);
			cfg.update_minute = m;
			common.save_settings(cfg);
		}
		let line = m + " 4 * * * " + common.BIN_PATH + " adblock_cron >/dev/null 2>&1 " + common.CRON_TAG;
		return update_cron_line(common.CRON_TAG, line);
	}
	return update_cron_line(common.CRON_TAG, null);
}

return {
	source_urls,
	source_file_path,
	source_cat_cmd,
	fetch_url,
	download_source,
	cleanup_unused_sources,
	build_dnsmasq_conf,
	dns_port53_listening,
	dnsmasq_is_alive,
	restart_dnsmasq,
	restart_dnsmasq_and_wait,
	unplug_dnsmasq_conf,
	stash_dnsmasq_conf,
	restore_stashed_conf,
	install_dnsmasq_conf,
	check_domain,
	update_cron_line,
	sync_update_cron
};
