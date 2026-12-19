#!/usr/bin/env ucode
// RouteX Adblock — Per-Device Bypass (dnsmasq+nft), DoT/DNS Anti-Bypass & Dangerous IP Firewall

let fs = require("fs");
let common = require("adblock.common");
let builder = require("adblock.builder");

// ---- Per-device bypass (second dnsmasq on FREE_DNS_PORT + nftables redirect by MAC) ----

function is_free_dns_alive() {
	let raw = common.trim_str(fs.readfile(common.FREE_DNS_PID) || "");
	let pid = int(raw);
	return pid > 1 && common.is_pid_alive(pid);
}

function find_primary_dnsmasq_conf() {
	let entries = fs.lsdir("/var/etc");
	if (!entries) return "";
	let fallback = "";
	for (let f in entries) {
		if (match(f, /^dnsmasq\.conf\.[A-Za-z0-9_]+$/) == null) continue;
		let full = "/var/etc/" + f;
		if (fallback == "") fallback = full;
		let raw = fs.readfile(full) || "";
		if (index("\n" + raw, "\nconf-dir=") >= 0)
			return full;
	}
	return fallback;
}

function generate_free_dns_conf() {
	let primary = find_primary_dnsmasq_conf();
	if (primary == "") return null;
	let raw = fs.readfile(primary) || "";
	if (raw == "") return null;

	let lines = [
		"# RouteX Adblock: DNS without adblock for bypassed devices (mirrors primary dnsmasq forwarding)",
		"port=" + common.FREE_DNS_PORT,
		"bind-dynamic",
		"pid-file=" + common.FREE_DNS_PID
	];
	let has_resolv = false;
	let has_cache = false;

	for (let line in split(raw, /\r?\n/)) {
		if (match(line, /^(server=|no-resolv$|resolv-file=|strict-order$|all-servers$|cache-size=|domain-needed$|bogus-priv$|stop-dns-rebind$|rebind-localhost-ok$|rebind-domain-ok=)/) != null) {
			push(lines, line);
			if (match(line, /^(no-resolv$|resolv-file=)/) != null) has_resolv = true;
			if (match(line, /^cache-size=/) != null) has_cache = true;
		}
		let lm = match(line, /^local=\/([^\/]+)\/$/);
		if (lm && lm[1] != "")
			push(lines, "server=/" + lm[1] + "/127.0.0.1");
	}
	if (!has_resolv && fs.stat("/tmp/resolv.conf.d/resolv.conf.auto") != null)
		push(lines, "resolv-file=/tmp/resolv.conf.d/resolv.conf.auto");
	if (!has_cache)
		push(lines, "cache-size=1000");

	return join("\n", lines) + "\n";
}

function apply_free_nft(macs) {
	if (length(macs) == 0) {
		common.run_cmd("nft delete table inet " + common.FREE_NFT_TABLE + " >/dev/null 2>&1");
		return true;
	}
	let els = join(", ", macs);
	let script =
		"table inet " + common.FREE_NFT_TABLE + "\n" +
		"delete table inet " + common.FREE_NFT_TABLE + "\n" +
		"table inet " + common.FREE_NFT_TABLE + " {\n" +
		"\tset macs { type ether_addr; elements = { " + els + " }; }\n" +
		"\tchain pre {\n" +
		"\t\ttype nat hook prerouting priority dstnat - 10; policy accept;\n" +
		"\t\tether saddr @macs meta l4proto { tcp, udp } th dport 53 redirect to :" + common.FREE_DNS_PORT + "\n" +
		"\t}\n" +
		"}\n";
	let tmp = common.JOBS_DIR + "/ab.free.nft." + common.current_pid();
	common.ensure_dirs();
	fs.writefile(tmp, script);
	let rc = common.run_cmd("nft -f " + common.shell_quote(tmp) + " >/dev/null 2>&1");
	fs.unlink(tmp);
	return rc == 0;
}

function stop_free_dns() {
	common.run_cmd("nft delete table inet " + common.FREE_NFT_TABLE + " >/dev/null 2>&1");
	let raw = common.trim_str(fs.readfile(common.FREE_DNS_PID) || "");
	let pid = int(raw);
	if (pid > 1)
		common.run_cmd("kill " + pid + " >/dev/null 2>&1");
	// Also clean any stray process bound to our conf
	common.run_cmd("pkill -f " + common.shell_quote("-C " + common.FREE_DNS_CONF) + " >/dev/null 2>&1");
	fs.unlink(common.FREE_DNS_PID);
	fs.unlink(common.FREE_DNS_CONF);
	fs.unlink(common.FREE_DNS_CONF + ".macs");
	return true;
}

function sync_free_dns(cfg) {
	if (!common.acquire_named_lock("net", 5))
		return { ok: false, running: is_free_dns_alive(), error: "net_lock_busy" };
	let res;
	try {
		let devices = common.load_free_devices();
		let macs = [];
		for (let d in devices) push(macs, d.mac);

		if (!cfg.enabled || length(macs) == 0) {
			stop_free_dns();
			res = { ok: true, running: false, count: 0 };
		} else {
			let conf_text = generate_free_dns_conf();
			if (!conf_text) {
				stop_free_dns();
				res = { ok: false, running: false, error: "primary_dnsmasq_conf_missing" };
			} else {
				let prev_conf = fs.readfile(common.FREE_DNS_CONF) || "";
				if (!is_free_dns_alive() || prev_conf != conf_text) {
					if (is_free_dns_alive()) {
						let old_pid = int(common.trim_str(fs.readfile(common.FREE_DNS_PID) || "0"));
						if (old_pid > 1) common.run_cmd("kill " + old_pid + " >/dev/null 2>&1");
						for (let t = 0; t < 5 && is_free_dns_alive(); t++)
							common.run_cmd("sleep 1");
					}
					common.ensure_dir("/var/etc");
					common.write_text_atomic(common.FREE_DNS_CONF, conf_text);
					fs.unlink(common.FREE_DNS_PID);
					common.run_cmd("dnsmasq -C " + common.shell_quote(common.FREE_DNS_CONF) + " >/dev/null 2>&1");
					for (let t = 0; t < 5 && !is_free_dns_alive(); t++)
						common.run_cmd("sleep 1");
					if (!is_free_dns_alive()) {
						common.run_cmd("nft delete table inet " + common.FREE_NFT_TABLE + " >/dev/null 2>&1");
						fs.unlink(common.FREE_DNS_CONF + ".macs");
						common.log_syslog("Bypass dnsmasq failed to start", "warn");
						res = { ok: false, running: false, error: "free_dnsmasq_start_failed" };
					}
				}
				if (!res) {
					let macs_sig = join("\n", macs);
					let nft_exists = common.run_cmd("nft -t list table inet " + common.FREE_NFT_TABLE + " >/dev/null 2>&1") == 0;
					let prev_sig = fs.readfile(common.FREE_DNS_CONF + ".macs") || "";
					if (!nft_exists || prev_sig != macs_sig) {
						if (!apply_free_nft(macs))
							res = { ok: false, running: false, error: "free_nft_failed" };
						else
							common.write_text_atomic(common.FREE_DNS_CONF + ".macs", macs_sig);
					}
					if (!res) res = { ok: true, running: true, count: length(macs) };
				}
			}
		}
	} catch (e) {
		common.release_named_lock("net");
		return { ok: false, running: false, error: "" + e };
	}
	common.release_named_lock("net");
	return res;
}

function get_free_status() {
	let alive = is_free_dns_alive();
	let nft_ok = common.run_cmd("nft -t list table inet " + common.FREE_NFT_TABLE + " >/dev/null 2>&1") == 0;
	let free_list = common.load_free_devices();
	let free_map = {};
	for (let item in free_list) free_map[item.mac] = item.name || "";

	// Discover LAN devices from DHCP leases + static UCI dhcp.@host + /etc/ethers + ARP table
	let dev_map = {};
	let hints = common.load_static_host_hints();
	let leases = fs.readfile("/tmp/dhcp.leases") || "";
	for (let line in split(leases, /\r?\n/)) {
		let parts = split(common.trim_str(line), /\s+/);
		if (length(parts) < 4) continue;
		let mac = common.normalize_mac(parts[1]);
		if (mac == "") continue;
		let ip = parts[2] || hints.mac_to_ip[mac] || "";
		let name = (parts[3] && parts[3] != "*") ? parts[3] : (hints.mac_to_name[mac] || "");
		dev_map[mac] = { mac, ip, name, source: "dhcp", bypassed: free_map[mac] != null };
	}

	for (let mac, hname in hints.mac_to_name) {
		if (!dev_map[mac]) {
			dev_map[mac] = { mac, ip: hints.mac_to_ip[mac] || "", name: hname, source: "static", bypassed: free_map[mac] != null };
		} else if (dev_map[mac].name == "" && hname != "") {
			dev_map[mac].name = hname;
		}
	}

	// Identify WAN device(s) directly from /proc/net/route (0 subprocesses) so WAN ARP entries are excluded
	let wan_devs = {};
	let rt_raw = fs.readfile("/proc/net/route") || "";
	let rt_first = true;
	for (let line in split(rt_raw, /\r?\n/)) {
		if (rt_first) { rt_first = false; continue; }
		let cols = split(common.trim_str(line), /\s+/);
		if (length(cols) >= 2 && cols[1] == "00000000" && cols[0] != "")
			wan_devs[cols[0]] = true;
	}

	let arp = fs.readfile("/proc/net/arp") || "";
	let first = true;
	for (let line in split(arp, /\r?\n/)) {
		if (first) { first = false; continue; }
		let parts = split(common.trim_str(line), /\s+/);
		if (length(parts) < 6) continue;
		if (wan_devs[parts[5]]) continue;
		let mac = common.normalize_mac(parts[3]);
		if (mac == "" || mac == "00:00:00:00:00:00") continue;
		let ip = parts[0] || "";
		if (!dev_map[mac]) {
			dev_map[mac] = { mac, ip, name: hints.mac_to_name[mac] || hints.ip_to_name[ip] || free_map[mac] || "", source: "arp", bypassed: free_map[mac] != null };
		} else if (dev_map[mac].ip == "") {
			dev_map[mac].ip = ip;
		}
	}

	// Ensure configured bypass devices that are currently offline still appear
	for (let item in free_list) {
		if (!dev_map[item.mac]) {
			dev_map[item.mac] = { mac: item.mac, ip: "", name: item.name || "", source: "saved", bypassed: true };
		} else if (item.name != "" && dev_map[item.mac].name == "") {
			dev_map[item.mac].name = item.name;
		}
	}

	let devices = [];
	for (let mac, info in dev_map)
		push(devices, info);

	return {
		running: alive && nft_ok,
		dns_alive: alive,
		nft_active: nft_ok,
		port: common.FREE_DNS_PORT,
		free: free_list,
		devices
	};
}

// ---- Anti-bypass: DoT (TCP/UDP 853) drop & LAN DNS port 53 hijack ----

function stop_dot_block() {
	common.run_cmd("nft delete table inet " + common.DOT_NFT_TABLE + " >/dev/null 2>&1");
	return true;
}

function sync_dot_block(cfg) {
	if (!common.acquire_named_lock("net", 5))
		return { ok: false, active: false, error: "net_lock_busy" };
	let res;
	try {
		if (!cfg.enabled || (!cfg.dot_block && !cfg.dns_hijack)) {
			stop_dot_block();
			res = { ok: true, active: false, dot_block: false, dns_hijack: false };
		} else {
			let own_ips = common.get_routex_own_ips();
			let free_devices = common.load_free_devices();
			let free_macs = [];
			for (let d in free_devices) push(free_macs, d.mac);

			let lines = [
				"table inet " + common.DOT_NFT_TABLE,
				"delete table inet " + common.DOT_NFT_TABLE,
				"table inet " + common.DOT_NFT_TABLE + " {"
			];
			if (length(own_ips) > 0)
				push(lines, "\tset allow_dns4 { type ipv4_addr; elements = { " + join(", ", own_ips) + " }; }");
			if (length(free_macs) > 0)
				push(lines, "\tset free_macs { type ether_addr; elements = { " + join(", ", free_macs) + " }; }");

			if (cfg.dot_block) {
				push(lines, "\tchain forward_dot {");
				push(lines, "\t\ttype filter hook forward priority filter - 4; policy accept;");
				if (length(free_macs) > 0)
					push(lines, "\t\tether saddr @free_macs return");
				if (length(own_ips) > 0)
					push(lines, "\t\tip daddr @allow_dns4 return");
				push(lines, "\t\tmeta l4proto { tcp, udp } th dport 853 counter reject with icmpx type admin-prohibited");
				push(lines, "\t}");
			}

			if (cfg.dns_hijack) {
				push(lines, "\tchain prerouting_hijack {");
				// Priority dstnat + 5 (-95): runs AFTER RouteXTable.dns_redirect (-101) and routex_adblock_free (-110)
				// so fully_routed_ips and bypassed devices are never hijacked
				push(lines, "\t\ttype nat hook prerouting priority dstnat + 5; policy accept;");
				push(lines, "\t\tiifname \"lo\" return");
				push(lines, "\t\tfib daddr type local return");
				if (length(free_macs) > 0)
					push(lines, "\t\tether saddr @free_macs return");
				push(lines, "\t\tmeta l4proto { tcp, udp } th dport 53 counter redirect to :53");
				push(lines, "\t}");
			}

			push(lines, "}");

			common.ensure_dirs();
			let tmp = common.JOBS_DIR + "/ab.dot.nft." + common.current_pid();
			fs.writefile(tmp, join("\n", lines) + "\n");
			let rc = common.run_cmd("nft -f " + common.shell_quote(tmp) + " >/dev/null 2>&1");
			fs.unlink(tmp);
			res = {
				ok: rc == 0,
				active: rc == 0,
				dot_block: !!cfg.dot_block && rc == 0,
				dns_hijack: !!cfg.dns_hijack && rc == 0
			};
		}
	} catch (e) {
		common.release_named_lock("net");
		return { ok: false, active: false, error: "" + e };
	}
	common.release_named_lock("net");
	return res;
}

// ---- Dangerous IP blocklists (Tachyon IPv4 CIDRs -> nftables inet routex_adblock_ip) ----

function ip_list_clean_awk() {
	return 'BEGIN { ' +
		'  nr = split("0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4", R, " "); ' +
		'  for (i = 1; i <= nr; i++) { split(R[i], q, "[./]"); RN[i] = ((q[1]*256+q[2])*256+q[3])*256+q[4]; RL[i] = q[5]+0 } ' +
		'} ' +
		'function ip(a, b, c, d) { return ((a * 256 + b) * 256 + c) * 256 + d } ' +
		'function blk(n, l) { return int(n / (2 ^ (32 - l))) } ' +
		'{ sub(/\\r$/, ""); sub(/[ \\t#].*$/, "") } ' +
		'{ ' +
		'  if ($0 !~ /^[0-9][0-9.]*[0-9](\\/[0-9]+)?$/) next; ' +
		'  z = $0; if (gsub(/\\./, ".", z) != 3 || gsub(/\\//, "/", z) > 1) next; ' +
		'  nparts = split($0, P, "[./]"); ' +
		'  for (i = 1; i <= 4; i++) if (P[i] == "" || length(P[i]) > 3 || P[i] + 0 > 255) next; ' +
		'  if (nparts == 5 && (P[5] == "" || length(P[5]) > 2)) next; ' +
		'  l = (nparts >= 5 ? P[5] + 0 : 32); if (l < 8 || l > 32) next; ' +
		'  n = ip(P[1], P[2], P[3], P[4]); n = blk(n, l) * (2 ^ (32 - l)); ' +
		'  for (i = 1; i <= nr; i++) { m = (l < RL[i] ? l : RL[i]); if (blk(n, m) == blk(RN[i], m)) next } ' +
		'  k = n "/" l; if (k in S) next; S[k] = 1; ' +
		'  printf "%d.%d.%d.%d/%d\\n", int(n / 16777216), int(n / 65536) % 256, int(n / 256) % 256, n % 256, l; ' +
		'}';
}

function download_ip_source(id, log_fn) {
	let info = common.tachyon_ip_info(id);
	if (!info) return { ok: false, error: "unknown_ip_source" };

	common.ensure_dirs();
	let urls = [
		common.TACHYON_GH_BASE + "/release/subnets/ipv4/" + id + ".lst",
		common.TACHYON_CDN_BASE + "/release/subnets/ipv4/" + id + ".lst"
	];
	let tmp_dl = common.JOBS_DIR + "/ab.ip.dl." + id + "." + common.current_pid();
	let out_path = common.IP_DIR + "/" + id + ".txt";
	let tmp_out = out_path + ".tmp." + common.current_pid();

	for (let url in urls) {
		let host = replace(replace(url, /^https?:\/\//, ""), /\/.*$/, "");
		if (log_fn) log_fn("Скачиваем " + common.source_title(id) + " (" + host + ")...");
		fs.unlink(tmp_dl);
		fs.unlink(tmp_out);
		let res = builder.fetch_url(url, tmp_dl, 180);
		if (res.code != 0 || fs.stat(tmp_dl) == null) {
			if (log_fn) log_fn("  ! Не удалось скачать с " + host);
			continue;
		}
		let clean_rc = common.run_cmd("awk " + common.shell_quote(ip_list_clean_awk()) + " " + common.shell_quote(tmp_dl) + " > " + common.shell_quote(tmp_out));
		fs.unlink(tmp_dl);
		if (clean_rc != 0) { fs.unlink(tmp_out); continue; }

		let count = int(common.trim_str(common.capture_cmd("wc -l < " + common.shell_quote(tmp_out)).out));
		if (count < info.min_lines) {
			fs.unlink(tmp_out);
			if (log_fn) log_fn("  ! Неполный IP-список (" + count + "), пробуем зеркало...");
			continue;
		}

		fs.rename(tmp_out, out_path);
		let meta = common.load_meta();
		meta.ip_sources[id] = { count, updated: time() };
		common.save_meta(meta);
		if (log_fn) log_fn("  ✓ " + common.source_title(id) + ": " + count + " IP/подсетей");
		return { ok: true, count };
	}

	fs.unlink(tmp_dl);
	fs.unlink(tmp_out);
	return { ok: false, error: "ip_download_failed" };
}

function get_keep_ips() {
	let ips = [];
	let seen = {};
	function add(s) {
		s = common.trim_str(s);
		if (common.valid_ipv4(s) && !seen[s]) {
			seen[s] = true;
			push(ips, s);
		}
	}
	// Default gateway
	let rt = common.capture_cmd("ip -4 route show default").out;
	for (let line in split(rt, /\r?\n/)) {
		let m = match(line, /\bvia\s+([0-9.]+)/);
		if (m) add(m[1]);
	}
	// System resolv.conf nameservers
	for (let p in [ "/tmp/resolv.conf.d/resolv.conf.auto", "/tmp/resolv.conf.auto", "/etc/resolv.conf" ]) {
		let raw = fs.readfile(p) || "";
		for (let line in split(raw, /\r?\n/)) {
			let m = match(line, /^\s*nameserver\s+([0-9.]+)/);
			if (m) add(m[1]);
		}
	}
	// RouteX configured DNS servers
	for (let ip in common.get_routex_own_ips())
		add(ip);
	return ips;
}

function stop_ip_block() {
	common.run_cmd("nft delete table inet " + common.IP_NFT_TABLE + " >/dev/null 2>&1");
	fs.unlink(common.RUN_DIR + "/ip.sig");
	return true;
}

function sync_ip_block(cfg, force_download, log_fn) {
	let ids = cfg.tachyon_ips || [];

	// Remove unused IP files and stale metadata
	let keep_map = {};
	for (let id in ids) keep_map[id] = true;
	let entries = fs.lsdir(common.IP_DIR);
	if (entries) {
		for (let f in entries) {
			let id = replace(f, /\.txt$/, "");
			if (!keep_map[id]) fs.unlink(common.IP_DIR + "/" + f);
		}
	}
	let meta_clean = common.load_meta();
	if (type(meta_clean.ip_sources) == "object") {
		let ip_changed = false;
		for (let id in keys(meta_clean.ip_sources)) {
			if (!keep_map[id]) {
				delete meta_clean.ip_sources[id];
				ip_changed = true;
			}
		}
		if (ip_changed) common.save_meta(meta_clean);
	}

	if (!cfg.enabled || length(ids) == 0) {
		stop_ip_block();
		return { ok: true, live: false, count: 0 };
	}

	let now = time();
	let meta = common.load_meta();
	let src_files = [];
	let any_downloaded = false;
	for (let id in ids) {
		let p = common.IP_DIR + "/" + id + ".txt";
		let updated = int((meta.ip_sources[id] && meta.ip_sources[id].updated) || 0);
		let fresh = !force_download && fs.stat(p) != null && fs.stat(p).size > 0 && (now - updated) >= 0 && (now - updated) < 43200;
		if (fresh) {
			if (log_fn) log_fn("  ✓ " + common.source_title(id) + ": свежий (" + int((now - updated) / 60) + " мин назад)");
			push(src_files, p);
		} else {
			let dl = download_ip_source(id, log_fn);
			if (dl.ok) any_downloaded = true;
			if (dl.ok || (fs.stat(p) != null && fs.stat(p).size > 0))
				push(src_files, p);
		}
	}

	if (length(src_files) == 0) {
		stop_ip_block();
		return { ok: false, live: false, count: 0, error: "no_ip_files" };
	}

	// Skip reloading tens of thousands of CIDRs into nftables if table is already live with exact same list set
	let wanted_sig_prefix = join(",", ids) + " ";
	let cur_sig = common.trim_str(fs.readfile(common.RUN_DIR + "/ip.sig") || "");
	let cur_nft = common.capture_cmd("nft -t list table inet " + common.IP_NFT_TABLE);
	if (!force_download && !any_downloaded && substr(cur_sig, 0, length(wanted_sig_prefix)) == wanted_sig_prefix &&
		cur_nft.code == 0 && index(cur_nft.out, "drop") >= 0) {
		let sig_parts = split(cur_sig, /\s+/);
		let cur_cnt = length(sig_parts) >= 2 ? int(sig_parts[length(sig_parts) - 1]) : 0;
		if (log_fn) log_fn("  ✓ IP-блоклист в nftables уже актуален (" + cur_cnt + " IP/подсетей)");
		return { ok: true, live: true, count: cur_cnt };
	}

	let mem = common.get_mem_info();
	if (mem.avail_kb > 0 && mem.avail_kb < 24576) {
		if (log_fn) log_fn("  ! Свободной RAM " + int(mem.avail_kb / 1024) + " МБ — загрузка опасных IP в nftables пропущена");
		return { ok: false, live: false, count: 0, error: "low_memory" };
	}

	let keep_ips = get_keep_ips();
	let keep_clause = length(keep_ips) > 0 ? (" elements = { " + join(", ", keep_ips) + " };") : "";
	let nft_file = common.JOBS_DIR + "/ab.ip.nft." + common.current_pid();
	common.ensure_dirs();

	let header =
		"table inet " + common.IP_NFT_TABLE + "\n" +
		"delete table inet " + common.IP_NFT_TABLE + "\n" +
		"table inet " + common.IP_NFT_TABLE + " {\n" +
		"\tset bad4 { type ipv4_addr; flags interval; auto-merge; }\n" +
		"\tset keep4 { type ipv4_addr; flags interval; auto-merge;" + keep_clause + " }\n" +
		"\tchain forward_bad { type filter hook forward priority filter - 5; policy accept; ip daddr @keep4 return; ip saddr @keep4 return; ip daddr @bad4 counter drop; ip saddr @bad4 counter drop; }\n" +
		"\tchain input_bad { type filter hook input priority filter - 5; policy accept; ip saddr @keep4 return; ip saddr @bad4 counter drop; }\n" +
		"\tchain output_bad { type filter hook output priority filter - 5; policy accept; ip daddr 127.0.0.0/8 return; meta mark & 0x08000000 != 0 return; ip daddr @keep4 return; ip daddr @bad4 counter drop; }\n" +
		"}\n";

	fs.writefile(nft_file, header);

	let quoted_srcs = [];
	for (let sf in src_files) push(quoted_srcs, common.shell_quote(sf));

	let batch_awk =
		'!s[$0]++ { b = b (n++ ? ", " : "") $0; tot++ } ' +
		'n == 2000 { print "add element inet " t " bad4 { " b " }"; b = ""; n = 0 } ' +
		'END { if (n) print "add element inet " t " bad4 { " b " }"; print tot + 0 > cf }';

	let count_tmp = nft_file + ".cnt";
	let awk_rc = common.run_cmd("awk -v t=" + common.shell_quote(common.IP_NFT_TABLE) +
		" -v cf=" + common.shell_quote(count_tmp) + " " + common.shell_quote(batch_awk) +
		" " + join(" ", quoted_srcs) + " >> " + common.shell_quote(nft_file));
	if (awk_rc != 0) {
		fs.unlink(count_tmp);
		fs.unlink(nft_file);
		if (log_fn) log_fn("  ! Ошибка формирования IP-списка (awk exit " + awk_rc + ")");
		return { ok: false, live: false, count: 0, error: "ip_build_failed" };
	}

	let total_cnt = int(common.trim_str(fs.readfile(count_tmp) || "0"));
	fs.unlink(count_tmp);

	let res = common.capture_cmd("nft -f " + common.shell_quote(nft_file));
	fs.unlink(nft_file);
	if (res.code != 0) {
		common.run_cmd("nft delete table inet " + common.IP_NFT_TABLE + " >/dev/null 2>&1");
		if (log_fn) log_fn("  ! nftables не принял IP-список: " + common.trim_str(res.out));
		return { ok: false, live: false, count: 0, error: "nft_load_failed" };
	}

	common.write_text_atomic(common.RUN_DIR + "/ip.sig", join(",", ids) + " " + total_cnt + "\n");
	if (log_fn) log_fn("  ✓ В файрволе активно " + total_cnt + " опасных IP/подсетей");
	return { ok: true, live: true, count: total_cnt };
}

function get_ip_table_handle() {
	let r = common.capture_cmd("nft -t -a list table inet " + common.IP_NFT_TABLE);
	if (r.code != 0) return "";
	let m = match(r.out, /# handle (\d+)/);
	return m ? m[1] : "";
}

function parse_ip_raw_hits(text) {
	let total = 0;
	for (let line in split(text || "", /\r?\n/)) {
		if (index(line, "drop") < 0) continue;
		let m = match(line, /counter packets (\d+)/);
		if (m) total += int(m[1]);
	}
	return total;
}

function get_ip_raw_hits() {
	let r = common.capture_cmd("nft -t list table inet " + common.IP_NFT_TABLE);
	if (r.code != 0) return 0;
	return parse_ip_raw_hits(r.out);
}

function reset_ip_hits_baseline() {
	let r = common.capture_cmd("nft -t -a list table inet " + common.IP_NFT_TABLE);
	let m = r.code == 0 ? match(r.out, /# handle (\d+)/) : null;
	if (m)
		common.write_text_atomic(common.RUN_DIR + "/ip.hits0", m[1] + " " + parse_ip_raw_hits(r.out) + "\n");
	else
		fs.unlink(common.RUN_DIR + "/ip.hits0");
}

function pause_ip_block() {
	let r = common.capture_cmd("nft -t list table inet " + common.IP_NFT_TABLE);
	if (r.code != 0) return true;
	return common.run_cmd(
		"nft flush chain inet " + common.IP_NFT_TABLE + " forward_bad; " +
		"nft flush chain inet " + common.IP_NFT_TABLE + " input_bad; " +
		"nft flush chain inet " + common.IP_NFT_TABLE + " output_bad"
	) == 0;
}

function resume_ip_block(cfg) {
	let ids = cfg.tachyon_ips || [];
	if (!cfg.enabled || length(ids) == 0) {
		stop_ip_block();
		return { ok: true, live: false, count: 0 };
	}
	let r = common.capture_cmd("nft -t list table inet " + common.IP_NFT_TABLE);
	if (r.code == 0 && index(r.out, "set bad4") >= 0) {
		if (index(r.out, "drop") >= 0) {
			let sig = common.trim_str(fs.readfile(common.RUN_DIR + "/ip.sig") || "");
			let sp = split(sig, /\s+/);
			return { ok: true, live: true, count: length(sp) >= 2 ? int(sp[length(sp) - 1]) : 0 };
		}
		let script =
			"flush chain inet " + common.IP_NFT_TABLE + " forward_bad\n" +
			"add rule inet " + common.IP_NFT_TABLE + " forward_bad ip daddr @keep4 return\n" +
			"add rule inet " + common.IP_NFT_TABLE + " forward_bad ip saddr @keep4 return\n" +
			"add rule inet " + common.IP_NFT_TABLE + " forward_bad ip daddr @bad4 counter drop\n" +
			"add rule inet " + common.IP_NFT_TABLE + " forward_bad ip saddr @bad4 counter drop\n" +
			"flush chain inet " + common.IP_NFT_TABLE + " input_bad\n" +
			"add rule inet " + common.IP_NFT_TABLE + " input_bad ip saddr @keep4 return\n" +
			"add rule inet " + common.IP_NFT_TABLE + " input_bad ip saddr @bad4 counter drop\n" +
			"flush chain inet " + common.IP_NFT_TABLE + " output_bad\n" +
			"add rule inet " + common.IP_NFT_TABLE + " output_bad ip daddr 127.0.0.0/8 return\n" +
			"add rule inet " + common.IP_NFT_TABLE + " output_bad meta mark & 0x08000000 != 0 return\n" +
			"add rule inet " + common.IP_NFT_TABLE + " output_bad ip daddr @keep4 return\n" +
			"add rule inet " + common.IP_NFT_TABLE + " output_bad ip daddr @bad4 counter drop\n";
		let tmp = common.JOBS_DIR + "/ab.ip.resume." + common.current_pid();
		common.ensure_dirs();
		fs.writefile(tmp, script);
		let rc = common.run_cmd("nft -f " + common.shell_quote(tmp) + " >/dev/null 2>&1");
		fs.unlink(tmp);
		if (rc == 0) {
			let sig = common.trim_str(fs.readfile(common.RUN_DIR + "/ip.sig") || "");
			let sp = split(sig, /\s+/);
			return { ok: true, live: true, count: length(sp) >= 2 ? int(sp[length(sp) - 1]) : 0 };
		}
	}
	return sync_ip_block(cfg, false, null);
}

function get_ip_status() {
	let r = common.capture_cmd("nft -t -a list table inet " + common.IP_NFT_TABLE);
	let live = r.code == 0 && index(r.out, "drop") >= 0;
	let count = 0;
	let hits = 0;
	if (live) {
		let sig = common.trim_str(fs.readfile(common.RUN_DIR + "/ip.sig") || "");
		let parts = split(sig, /\s+/);
		if (length(parts) >= 2) count = int(parts[length(parts) - 1]);
		hits = parse_ip_raw_hits(r.out);
		let hm = match(r.out, /# handle (\d+)/);
		let cur_handle = hm ? hm[1] : "";
		let h0 = common.trim_str(fs.readfile(common.RUN_DIR + "/ip.hits0") || "");
		let hp = split(h0, /\s+/);
		if (length(hp) == 2 && cur_handle != "" && hp[0] == cur_handle && hits >= int(hp[1]))
			hits -= int(hp[1]);
	}
	return { live, count, hits };
}

function get_dot_status() {
	let r = common.capture_cmd("nft -t list table inet " + common.DOT_NFT_TABLE);
	let active = r.code == 0;
	let dot_hits = 0;
	let hijack_hits = 0;
	if (active) {
		for (let line in split(r.out, /\r?\n/)) {
			let m = match(line, /dport 853 counter packets (\d+)/);
			if (m) dot_hits += int(m[1]);
			m = match(line, /dport 53 counter packets (\d+)/);
			if (m) hijack_hits += int(m[1]);
		}
	}
	return { active, dot_hits, hijack_hits };
}

return {
	is_free_dns_alive,
	sync_free_dns,
	stop_free_dns,
	get_free_status,
	sync_dot_block,
	stop_dot_block,
	get_dot_status,
	download_ip_source,
	sync_ip_block,
	pause_ip_block,
	resume_ip_block,
	stop_ip_block,
	get_ip_status,
	reset_ip_hits_baseline
};
