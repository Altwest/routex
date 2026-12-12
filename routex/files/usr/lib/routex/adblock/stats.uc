#!/usr/bin/env ucode
// RouteX Adblock — DNS Statistics, Query Log (RAM Ring Buffer) & Safe log-facility Guard

let fs = require("fs");
let uci_core = require("core.uci");
let common = require("adblock.common");
let builder = require("adblock.builder");
let network = require("adblock.network");

const SUMMARY_FILE = common.STATS_DIR + "/summary.json";
const QLOG_FILE = common.STATS_DIR + "/querylog.jsonl";
const LOCK_DIR = common.STATS_DIR + "/.lock";

function kw_in_file(kw, path) {
	let st = fs.stat(path);
	if (!st || st.type != "file" || st.size <= 0 || st.size > 262144) return false;
	let raw = fs.readfile(path);
	if (!raw || index(raw, kw) < 0) return false;
	for (let line in split(raw, /\r?\n/)) {
		let s = common.trim_str(line);
		if (s == "" || substr(s, 0, 1) == "#") continue;
		if (s == kw || substr(s, 0, length(kw) + 1) == kw + "=")
			return true;
	}
	return false;
}

function kw_in_other_confs(kw, dir) {
	if (kw_in_file(kw, "/etc/dnsmasq.conf")) return true;
	let entries = fs.lsdir(dir);
	if (entries) {
		for (let f in entries) {
			if (f == common.STATS_CONF_NAME || f == common.CONF_NAME || f == common.CONF_NAME + ".tmp" || substr(f, -4) == ".tmp")
				continue;
			if (kw_in_file(kw, dir + "/" + f)) return true;
		}
	}
	let var_entries = fs.lsdir("/var/etc");
	if (var_entries) {
		for (let f in var_entries) {
			if (match(f, /^dnsmasq\.conf\.[A-Za-z0-9_]+$/) == null) continue;
			if (kw_in_file(kw, "/var/etc/" + f)) return true;
		}
	}
	return false;
}

// Safely back up UCI dhcp.@dnsmasq[*].logfacility if set, so our log-facility doesn't conflict
function take_uci_logfacility() {
	if (!uci_core.available()) return;
	let sections = uci_core.section_objects("dhcp", "dnsmasq");
	if (!sections || length(sections) == 0) return;

	let saved = common.read_json_file(common.LF_BACKUP_FILE) || {};
	let changed = false;
	for (let sec in sections) {
		let name = sec[".name"];
		let val = sec.logfacility;
		if (name && val != null && "" + val != "") {
			if (!saved[name]) saved[name] = "" + val;
			uci_core.delete("dhcp." + name + ".logfacility");
			changed = true;
		}
	}
	if (changed) {
		common.ensure_dirs();
		common.write_json_atomic(common.LF_BACKUP_FILE, saved);
		uci_core.commit("dhcp");
	}
}

function restore_uci_logfacility() {
	let saved = common.read_json_file(common.LF_BACKUP_FILE);
	if (!saved || type(saved) != "object") {
		fs.unlink(common.LF_BACKUP_FILE);
		return;
	}
	if (uci_core.available()) {
		let changed = false;
		for (let name, val in saved) {
			if (uci_core.exists("dhcp." + name) && common.trim_str(uci_core.get("dhcp." + name + ".logfacility")) == "") {
				uci_core.set("dhcp." + name + ".logfacility", val);
				changed = true;
			}
		}
		if (changed) uci_core.commit("dhcp");
	}
	fs.unlink(common.LF_BACKUP_FILE);
}

function ensure_stats_log_file() {
	let dir = replace(common.STATS_LOG_FILE, /\/[^\/]+$/, "");
	common.ensure_dir(dir);
	if (fs.stat(common.STATS_LOG_FILE) == null)
		fs.writefile(common.STATS_LOG_FILE, "");
	// Ensure dnsmasq user can write to the log file
	common.run_cmd("chown dnsmasq:dnsmasq " + common.shell_quote(common.STATS_LOG_FILE) + " 2>/dev/null || chmod 0666 " + common.shell_quote(common.STATS_LOG_FILE) + " 2>/dev/null");
}

function build_stats_conf_text(dir) {
	let lines = [
		"# RouteX Adblock: DNS query statistics",
		"log-queries=extra"
	];
	if (!kw_in_other_confs("log-async", dir))
		push(lines, "log-async=25");
	if (!kw_in_other_confs("log-facility", dir))
		push(lines, "log-facility=" + common.STATS_LOG_FILE);
	return join("\n", lines) + "\n";
}

function plug_stats_conf(dirs) {
	take_uci_logfacility();
	ensure_stats_log_file();
	dirs = dirs || common.get_dnsmasq_conf_dirs();
	for (let d in dirs) {
		common.ensure_dir(d);
		common.write_text_atomic(d + "/" + common.STATS_CONF_NAME, build_stats_conf_text(d));
	}
}

function unplug_stats_conf() {
	for (let d in common.get_all_dnsmasq_conf_dirs())
		fs.unlink(d + "/" + common.STATS_CONF_NAME);
	restore_uci_logfacility();
}

function sync_stats_cron(cfg) {
	if (cfg.enabled && cfg.stats_enabled) {
		let line = "*/2 * * * * " + common.BIN_PATH + " adblock_stats_tick >/dev/null 2>&1 " + common.STATS_CRON_TAG;
		return builder.update_cron_line(common.STATS_CRON_TAG, line);
	}
	return builder.update_cron_line(common.STATS_CRON_TAG, null);
}

function stats_guard(cfg) {
	if (!cfg.stats_enabled) return true;
	for (let t = 0; t < 12; t += 2) {
		if (builder.dnsmasq_is_alive()) return true;
		common.run_cmd("sleep 2");
	}
	// Disable stats if dnsmasq failed to stay alive with it
	cfg.stats_enabled = false;
	common.save_settings(cfg);
	unplug_stats_conf();
	sync_stats_cron(cfg);
	builder.restart_dnsmasq_and_wait(12);
	common.log_syslog("dnsmasq failed with stats enabled; automatically disabled stats", "warn");
	return false;
}

function acquire_lock() {
	common.ensure_dirs();
	for (let i = 0; i < 10; i++) {
		if (fs.mkdir(LOCK_DIR))
			return true;
		let st = fs.stat(LOCK_DIR);
		if (st && (time() - st.mtime) > 120) {
			fs.rmdir(LOCK_DIR);
			continue;
		}
		common.run_cmd("sleep 1");
	}
	return false;
}

function release_lock() {
	fs.rmdir(LOCK_DIR);
}

function load_device_lookup() {
	let hints = common.load_static_host_hints();
	let ip_to_mac = hints.ip_to_mac;
	let mac_to_name = hints.mac_to_name;
	let ip_to_name = hints.ip_to_name;

	let leases = fs.readfile("/tmp/dhcp.leases") || "";
	for (let line in split(leases, /\r?\n/)) {
		let p = split(common.trim_str(line), /\s+/);
		if (length(p) < 4) continue;
		let mac = common.normalize_mac(p[1]);
		let ip = p[2] || "";
		let name = (p[3] && p[3] != "*") ? p[3] : "";
		if (ip != "" && mac != "") ip_to_mac[ip] = mac;
		if (mac != "" && name != "") mac_to_name[mac] = name;
		if (ip != "" && name != "") ip_to_name[ip] = name;
	}

	let arp = fs.readfile("/proc/net/arp") || "";
	let first = true;
	for (let line in split(arp, /\r?\n/)) {
		if (first) { first = false; continue; }
		let p = split(common.trim_str(line), /\s+/);
		if (length(p) < 6) continue;
		let ip = p[0] || "";
		let mac = common.normalize_mac(p[3]);
		if (ip != "" && mac != "" && mac != "00:00:00:00:00:00" && !ip_to_mac[ip])
			ip_to_mac[ip] = mac;
	}

	// Router self IPs
	let self_ips = { "127.0.0.1": true, "::1": true };
	let addrs = common.capture_cmd("ip -o addr show").out;
	for (let line in split(addrs, /\r?\n/)) {
		let m = match(line, /\binet6?\s+([0-9a-fA-F.:]+)\//);
		if (m) self_ips[m[1]] = true;
	}

	return { ip_to_mac, mac_to_name, ip_to_name, self_ips };
}

function resolve_client(ip, lookup) {
	if (!ip || ip == "" || lookup.self_ips[ip])
		return { key: "router", ip: ip || "127.0.0.1", mac: "", name: "Router" };
	let mac = lookup.ip_to_mac[ip] || "";
	let name = (mac != "" && lookup.mac_to_name[mac]) || lookup.ip_to_name[ip] || "";
	return {
		key: mac != "" ? mac : ip,
		ip,
		mac,
		name: name != "" ? name : ip
	};
}

function empty_summary() {
	return {
		since_ts: time(),
		updated_ts: time(),
		total: 0,
		blocked: 0,
		allowed: 0,
		blocked_domains: {},  // domain -> { count, clients: { key -> count } }
		allowed_domains: {},  // domain -> count
		clients: {}           // key -> { ip, mac, name, total, blocked, domains: { d -> count } }
	};
}

function trim_map_top(obj, max_keys, score_fn) {
	let ks = keys(obj);
	if (length(ks) <= max_keys) return obj;
	sort(ks, (a, b) => score_fn(obj[b]) - score_fn(obj[a]));
	let out = {};
	for (let i = 0; i < max_keys; i++)
		out[ks[i]] = obj[ks[i]];
	return out;
}

function reopen_dnsmasq_log() {
	let r = common.capture_cmd("pidof dnsmasq");
	if (r.code != 0) return;
	let free_pid = common.trim_str(fs.readfile(common.FREE_DNS_PID) || "");
	for (let p in split(common.trim_str(r.out), /\s+/)) {
		if (p != "" && p != free_pid)
			common.run_cmd("kill -USR2 " + int(p) + " >/dev/null 2>&1");
	}
}

// Ingest newly logged dnsmasq queries into summary.json + querylog.jsonl
function stats_tick() {
	if (common.apply_lock_held())
		return { ok: true, skipped: "job_running" };
	let cfg = common.load_settings();
	if (!cfg.enabled || !cfg.stats_enabled)
		return { ok: true, ingested: 0, active: false };

	if (!acquire_lock())
		return { ok: false, error: "busy" };

	let ingested = 0;
	try {
		let chunk = common.STATS_DIR + "/chunk." + common.current_pid();
		let has_log = fs.stat(common.STATS_LOG_FILE) != null && fs.stat(common.STATS_LOG_FILE).size > 0;
		if (has_log) {
			if (fs.rename(common.STATS_LOG_FILE, chunk)) {
				ensure_stats_log_file();
				reopen_dnsmasq_log();
			} else if (common.run_cmd("cp -f " + common.shell_quote(common.STATS_LOG_FILE) + " " + common.shell_quote(chunk)) == 0) {
				fs.writefile(common.STATS_LOG_FILE, "");
				reopen_dnsmasq_log();
			} else {
				has_log = false;
			}
		}

		let summary = common.read_json_file(SUMMARY_FILE) || empty_summary();
		if (type(summary.blocked_domains) != "object") summary.blocked_domains = {};
		if (type(summary.allowed_domains) != "object") summary.allowed_domains = {};
		if (type(summary.clients) != "object") summary.clients = {};

		let new_entries = [];
		if (has_log) {
			let lookup = load_device_lookup();
			let pending = {}; // seq_key -> { ts, qtype, domain, ip, state }
			let pending_order = []; // preserve strict chronological arrival order
			// Cap single-tick ingestion to 20,000 lines to protect low-RAM routers against DNS floods
			let raw = "";
			let ch_stat = fs.stat(chunk);
			if (ch_stat && ch_stat.size > 2097152) {
				raw = common.capture_cmd("tail -n 20000 " + common.shell_quote(chunk)).out || "";
			} else {
				raw = fs.readfile(chunk) || "";
			}
			fs.unlink(chunk);

			for (let line in split(raw, /\r?\n/)) {
				if (line == "") continue;
				// Format with log-queries=extra:
				// "Dec 12 12:34:56 dnsmasq[123]: 42 192.168.1.50/54321 query[A] doubleclick.net from 192.168.1.50"
				// "Dec 12 12:34:56 dnsmasq[123]: 42 192.168.1.50/54321 config doubleclick.net is NXDOMAIN"
				let m_q = match(line, /^([A-Z][a-z]{2}\s+\d+\s+\d+:\d+:\d+)\s+\S+:\s+(\d+)\s+(\S+)\s+query\[([^\]]+)\]\s+(\S+)\s+from\s+(\S+)/);
				if (m_q) {
					let seq = m_q[2] + "|" + m_q[3];
					let dom = lc(m_q[5]);
					let qip = replace(m_q[6], /^::ffff:/i, "");
					if (dom != "" && dom != "localhost" && substr(dom, -5) != ".arpa") {
						if (!pending[seq]) push(pending_order, seq);
						pending[seq] = {
							time: m_q[1],
							ts: time(),
							qtype: m_q[4],
							domain: dom,
							ip: qip,
							state: "allowed"
						};
					}
					continue;
				}
				let m_blk = match(line, /:\s+(\d+)\s+(\S+)\s+config\s+(\S+)\s+is\s+(NXDOMAIN|0\.0\.0\.0|::|NODATA)/);
				if (m_blk) {
					let seq = m_blk[1] + "|" + m_blk[2];
					let blk_target = lc(m_blk[3]);
					if (pending[seq]) {
						pending[seq].state = "blocked";
						if (blk_target != "" && blk_target != pending[seq].domain)
							pending[seq].blocked_by = blk_target;
					} else {
						// Fallback if query line was in previous chunk
						let ip = replace(m_blk[2], /\/\d+$/, "");
						push(pending_order, seq);
						pending[seq] = {
							time: "",
							ts: time(),
							qtype: "A",
							domain: blk_target,
							ip,
							state: "blocked"
						};
					}
					continue;
				}
			}

			for (let seq in pending_order) {
				let ev = pending[seq];
				if (!ev) continue;
				let cli = resolve_client(ev.ip, lookup);
				let is_blk = ev.state == "blocked";
				summary.total = int(summary.total) + 1;
				if (is_blk) summary.blocked = int(summary.blocked) + 1;
				else summary.allowed = int(summary.allowed) + 1;

				// Update client stats
				let c = summary.clients[cli.key];
				if (!c) {
					c = { ip: cli.ip, mac: cli.mac, name: cli.name, total: 0, blocked: 0, domains: {} };
					summary.clients[cli.key] = c;
				} else {
					if (cli.ip != "") c.ip = cli.ip;
					if (cli.name != "" && cli.name != cli.ip) c.name = cli.name;
				}
				c.total = int(c.total) + 1;
				if (is_blk) {
					c.blocked = int(c.blocked) + 1;
					c.domains[ev.domain] = int(c.domains[ev.domain] || 0) + 1;
				}

				// Update domain stats
				if (is_blk) {
					let bd = summary.blocked_domains[ev.domain];
					if (!bd) {
						bd = { count: 0, clients: {} };
						summary.blocked_domains[ev.domain] = bd;
					}
					bd.count = int(bd.count) + 1;
					bd.clients[cli.key] = int(bd.clients[cli.key] || 0) + 1;
				} else {
					summary.allowed_domains[ev.domain] = int(summary.allowed_domains[ev.domain] || 0) + 1;
				}

				if (cfg.log_size > 0) {
					let qitem = {
						ts: ev.ts,
						time: ev.time,
						domain: ev.domain,
						qtype: ev.qtype,
						state: ev.state,
						client_ip: cli.ip,
						client_mac: cli.mac,
						client_name: cli.name
					};
					if (ev.blocked_by) qitem.blocked_by = ev.blocked_by;
					push(new_entries, qitem);
				}
				ingested++;
			}

			// Bound memory footprint of summary maps
			summary.blocked_domains = trim_map_top(summary.blocked_domains, 500, (v) => int(v.count || 0));
			summary.allowed_domains = trim_map_top(summary.allowed_domains, 300, (v) => int(v || 0));
			summary.clients = trim_map_top(summary.clients, 128, (v) => int(v.total || 0));
			for (let k, c in summary.clients)
				c.domains = trim_map_top(c.domains || {}, 30, (v) => int(v || 0));
			summary.updated_ts = time();
			common.write_json_atomic(SUMMARY_FILE, summary);

			// Update ring-buffer query log in RAM
			if (cfg.log_size > 0 && length(new_entries) > 0) {
				let existing_lines = [];
				let old_raw = fs.readfile(QLOG_FILE);
				if (old_raw && length(old_raw) > 0) {
					for (let l in split(old_raw, /\n/)) {
						if (l != "") push(existing_lines, l);
					}
				}
				for (let e in new_entries)
					push(existing_lines, sprintf("%J", e));
				let cap = int(cfg.log_size);
				if (length(existing_lines) > cap)
					existing_lines = slice(existing_lines, length(existing_lines) - cap);
				common.write_text_atomic(QLOG_FILE, join("\n", existing_lines) + "\n");
			} else if (cfg.log_size == 0) {
				fs.unlink(QLOG_FILE);
			}
		} else if (fs.stat(SUMMARY_FILE) == null) {
			common.write_json_atomic(SUMMARY_FILE, summary);
		}
	} catch (e) {
		release_lock();
		return { ok: false, error: "" + e };
	}

	release_lock();
	return { ok: true, ingested, active: true };
}

function get_stats_report(skip_tick) {
	let cfg = common.load_settings();
	// Opportunistically flush recent lines when user opens stats tab
	if (!skip_tick && cfg.enabled && cfg.stats_enabled)
		stats_tick();

	let summary = common.read_json_file(SUMMARY_FILE) || empty_summary();
	let total = int(summary.total || 0);
	let blocked = int(summary.blocked || 0);
	let allowed = int(summary.allowed || 0);
	let ratio = total > 0 ? int((blocked * 1000) / total) / 10.0 : 0;

	let top_blocked = [];
	for (let dom, info in (summary.blocked_domains || {})) {
		let clis = [];
		for (let ck, cnt in (info.clients || {})) {
			let cm = (summary.clients && summary.clients[ck]) || {};
			push(clis, { key: ck, name: cm.name || cm.ip || ck, ip: cm.ip || "", count: int(cnt) });
		}
		sort(clis, (a, b) => b.count - a.count);
		push(top_blocked, { domain: dom, count: int(info.count || 0), clients: slice(clis, 0, 10) });
	}
	sort(top_blocked, (a, b) => b.count - a.count);
	top_blocked = slice(top_blocked, 0, 50);

	let top_allowed = [];
	for (let dom, cnt in (summary.allowed_domains || {}))
		push(top_allowed, { domain: dom, count: int(cnt) });
	sort(top_allowed, (a, b) => b.count - a.count);
	top_allowed = slice(top_allowed, 0, 30);

	let top_clients = [];
	for (let ck, c in (summary.clients || {})) {
		let doms = [];
		for (let d, cnt in (c.domains || {}))
			push(doms, { domain: d, count: int(cnt) });
		sort(doms, (a, b) => b.count - a.count);
		push(top_clients, {
			key: ck,
			ip: c.ip || "",
			mac: c.mac || "",
			name: c.name || c.ip || ck,
			total: int(c.total || 0),
			blocked: int(c.blocked || 0),
			top_blocked: slice(doms, 0, 15)
		});
	}
	sort(top_clients, (a, b) => b.total - a.total);
	top_clients = slice(top_clients, 0, 40);

	return {
		enabled: !!cfg.stats_enabled,
		applied: common.is_stats_applied(),
		log_size: int(cfg.log_size || 0),
		since_ts: int(summary.since_ts || 0),
		updated_ts: int(summary.updated_ts || 0),
		total,
		blocked,
		allowed,
		blocked_pct: ratio,
		clients_count: length(keys(summary.clients || {})),
		ip_firewall: network.get_ip_status(),
		dot_firewall: network.get_dot_status(),
		top_blocked,
		top_allowed,
		top_clients
	};
}

function get_query_log(req) {
	let cfg = common.load_settings();
	if (!(req && req.no_tick) && cfg.enabled && cfg.stats_enabled)
		stats_tick();

	let filter = (req && req.filter) || "all"; // all | blocked | allowed
	let search = lc(common.trim_str((req && req.search) || ""));
	let limit = int((req && req.limit) || 150);
	if (limit < 10) limit = 10;
	if (limit > 500) limit = 500;

	let raw = fs.readfile(QLOG_FILE) || "";
	let lines = split(raw, /\n/);
	let out = [];
	// Iterate newest first
	for (let i = length(lines) - 1; i >= 0 && length(out) < limit; i--) {
		let l = lines[i];
		if (!l || l == "") continue;
		let obj;
		try { obj = json(l); } catch (e) { continue; }
		if (type(obj) != "object") continue;
		if (filter == "blocked" && obj.state != "blocked") continue;
		if (filter == "allowed" && obj.state != "allowed") continue;
		if (search != "") {
			let hay = lc((obj.domain || "") + " " + (obj.blocked_by || "") + " " + (obj.client_name || "") + " " + (obj.client_ip || "") + " " + (obj.client_mac || ""));
			if (index(hay, search) < 0) continue;
		}
		push(out, obj);
	}
	return {
		enabled: !!cfg.stats_enabled,
		log_size: int(cfg.log_size || 0),
		total_stored: length(lines) > 0 && lines[length(lines) - 1] == "" ? length(lines) - 1 : length(lines),
		items: out
	};
}

function get_stats_bundle(req) {
	let cfg = common.load_settings();
	if (cfg.enabled && cfg.stats_enabled)
		stats_tick();
	let log_req = type(req) == "object" ? {
		filter: req.filter,
		search: req.search,
		limit: req.limit,
		no_tick: true
	} : { no_tick: true };
	return {
		stats: get_stats_report(true),
		log: get_query_log(log_req)
	};
}

function reset_stats() {
	if (!acquire_lock())
		return { ok: false, error: "busy" };
	try {
		if (fs.stat(common.STATS_LOG_FILE) != null)
			fs.writefile(common.STATS_LOG_FILE, "");
		reopen_dnsmasq_log();
		fs.unlink(QLOG_FILE);
		common.write_json_atomic(SUMMARY_FILE, empty_summary());
		network.reset_ip_hits_baseline();
	} catch (e) {
		release_lock();
		return { ok: false, error: "" + e };
	}
	release_lock();
	return { ok: true };
}

function wipe_stats() {
	unplug_stats_conf();
	builder.update_cron_line(common.STATS_CRON_TAG, null);
	fs.unlink(common.STATS_LOG_FILE);
	fs.unlink(SUMMARY_FILE);
	fs.unlink(QLOG_FILE);
	return true;
}

return {
	plug_stats_conf,
	unplug_stats_conf,
	sync_stats_cron,
	stats_guard,
	stats_tick,
	get_stats_report,
	get_query_log,
	get_stats_bundle,
	reset_stats,
	wipe_stats
};
