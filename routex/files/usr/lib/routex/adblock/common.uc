#!/usr/bin/env ucode
// RouteX Adblock — Common Constants, Catalog, Settings, Normalization & System Helpers

let fs = require("fs");
let uci_core = require("core.uci");

const CONFIG_NAME = getenv("ROUTEX_CONFIG_NAME") || "routex";
const LIB_DIR = getenv("ROUTEX_LIB") || "/usr/lib/routex";
const BIN_PATH = getenv("ROUTEX_BIN") || "/usr/bin/routex";

const DATA_DIR = getenv("ROUTEX_ADBLOCK_DATA_DIR") || "/etc/routex/adblock";
const RUN_DIR = getenv("ROUTEX_ADBLOCK_RUN_DIR") || "/var/run/routex/adblock";
const SRC_DIR = DATA_DIR + "/src";
const IP_DIR = DATA_DIR + "/ip";
const JOBS_DIR = RUN_DIR + "/jobs";
const STATS_DIR = RUN_DIR + "/stats";

const SETTINGS_FILE = DATA_DIR + "/settings.json";
const ALLOW_FILE = DATA_DIR + "/allow.txt";
const BLOCK_FILE = DATA_DIR + "/block.txt";
const FREE_FILE = DATA_DIR + "/free.json";
const META_FILE = DATA_DIR + "/meta.json";
const LF_BACKUP_FILE = DATA_DIR + "/logfacility.saved.json";

const CONF_NAME = "routex-adblock.conf";
const STATS_CONF_NAME = "routex-adblock-stats.conf";
const STATS_LOG_FILE = getenv("ROUTEX_ADBLOCK_STATS_LOG") || "/var/run/dnsmasq/routex-ab-queries.log";

const FREE_DNS_PORT = 53535;
const FREE_DNS_CONF = "/var/etc/routex-adblock-free.conf";
const FREE_DNS_PID = "/var/run/routex-adblock-free.pid";
const NFT_PREFIX = getenv("ROUTEX_ADBLOCK_NFT_PREFIX") || "routex_adblock";
const FREE_NFT_TABLE = NFT_PREFIX + "_free";
const DOT_NFT_TABLE = NFT_PREFIX + "_dot";
const IP_NFT_TABLE = NFT_PREFIX + "_ip";

const CRON_FILE = getenv("ROUTEX_CRON_FILE") || "/etc/crontabs/root";
const CRON_TAG = "# routex-adblock-update";
const STATS_CRON_TAG = "# routex-adblock-stats";
const PAUSE_CRON_TAG = "# routex-adblock-pause";

const DNSMASQ_INIT = getenv("DNSMASQ_INIT") || "/etc/init.d/dnsmasq";

// Combined whitelist + blacklist size cap (matches the LuCI UI limit)
const MAX_LISTS_SIZE = 58000;

const HAGEZI_GH_BASE = "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/dnsmasq";
const HAGEZI_CDN_BASE = "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/dnsmasq";
const TACHYON_GH_BASE = "https://raw.githubusercontent.com/Dushnilin/tachyon-lists/main";
const TACHYON_CDN_BASE = "https://cdn.jsdelivr.net/gh/Dushnilin/tachyon-lists@main";

const LIST_LEVELS = [
	{
		id: "light",
		file: "light.txt",
		title: "Light",
		min_lines: 10000,
		min_ram_mb: 32,
		est_domains: "~50k",
		desc_en: "Basic protection: obvious ads and trackers. Almost never breaks sites.",
		desc_ru: "Базовая защита: только самая явная реклама и трекеры. Почти ничего не ломает."
	},
	{
		id: "multi",
		file: "multi.txt",
		title: "Multi",
		min_lines: 50000,
		min_ram_mb: 64,
		est_domains: "~200k",
		desc_en: "Standard protection: ads, trackers, telemetry and known malware.",
		desc_ru: "Обычная защита: реклама, трекеры, счётчики, телеметрия и известные вредоносы."
	},
	{
		id: "pro",
		file: "pro.txt",
		title: "Pro",
		min_lines: 80000,
		min_ram_mb: 96,
		est_domains: "~300k",
		desc_en: "Recommended balance: noticeably stricter than Multi with minimal breakage.",
		desc_ru: "Рекомендуемый выбор: заметно строже Multi, а сайты почти не ломаются."
	},
	{
		id: "proplus",
		file: "pro.plus.txt",
		title: "Pro++",
		min_lines: 120000,
		min_ram_mb: 128,
		est_domains: "~400k",
		desc_en: "Stricter blocking. Ad redirects and rare services may require whitelist.",
		desc_ru: "Ещё строже. Переходы из рекламы и редкие сервисы могут потребовать белый список."
	},
	{
		id: "ultimate",
		file: "ultimate.txt",
		title: "Ultimate",
		min_lines: 180000,
		min_ram_mb: 192,
		est_domains: "~550k",
		desc_en: "Maximum blocking. Expect to use whitelist for some apps and websites.",
		desc_ru: "Максимум. Понадобится белый список: часть сайтов и приложений может работать не полностью."
	}
];

const EXTRA_LISTS = {
	tif: {
		id: "tif",
		file: "tif.mini.txt",
		title: "HaGeZi TIF mini",
		min_lines: 20000,
		desc_en: "Phishing, scam and malware domains",
		desc_ru: "Фишинг, мошенничество и вредоносные сайты"
	},
	doh: {
		id: "doh",
		file: "doh.txt",
		title: "HaGeZi DoH/DoT Bypass",
		min_lines: 200,
		desc_en: "Block third-party encrypted DNS providers",
		desc_ru: "Блокировка чужих серверов DoH/DoT"
	}
};

const TACHYON_DOMAIN_LISTS = [
	{ id: "android_ads_block", title: "Android Ads", min_lines: 50, desc_ru: "Реклама в Android-приложениях" },
	{ id: "telemetry_mobile_block", title: "Mobile Telemetry", min_lines: 50, desc_ru: "Мобильная телеметрия и трекинг" },
	{ id: "win_spy", title: "Windows Telemetry", min_lines: 50, desc_ru: "Телеметрия Windows и Microsoft" },
	{ id: "xiaomi_smarttv_ads", title: "Xiaomi / SmartTV Ads", min_lines: 20, desc_ru: "Реклама на ТВ и приставках Xiaomi" },
	{ id: "gambling_block", title: "Gambling", min_lines: 100, desc_ru: "Казино и азартные сайты" }
];

const TACHYON_IP_LISTS = [
	{ id: "et_spamhaus_block", title: "Spamhaus / ET Drop", min_lines: 100, desc_ru: "Известные вредоносные подсети Spamhaus и Emerging Threats" },
	{ id: "hagezi_tif_ip_block", title: "HaGeZi TIF IPs", min_lines: 100, desc_ru: "IP-адреса фишинга, C2 и вредоносов" },
	{ id: "botnet_attackers_ip_block", title: "Botnet / Attackers", min_lines: 100, desc_ru: "Ботнеты и активные сканеры/атакующие" }
];

const DEFAULT_ALLOW_TEXT =
	"# Переходы по рекламе в поиске Яндекса и партнёрских ссылках\n" +
	"yabs.yandex.ru\n" +
	"redirect.appmetrica.yandex.com\n" +
	"trk.mail.ru\n" +
	"s.click.aliexpress.com\n" +
	"# Виджеты Кинопоиска (трейлеры и оценки на сайте)\n" +
	"widgets.kinopoisk.ru\n";

const BUILTIN_NEVER_BLOCK = [
	// Connectivity / captive portal checks (phones, TVs, Windows, Apple, Android)
	"connectivitycheck.gstatic.com",
	"connectivitycheck.android.com",
	"clients3.google.com",
	"captive.apple.com",
	"www.msftconnecttest.com",
	"www.msftncsi.com",
	"detectportal.firefox.com",
	"nmcheck.gnome.org",
	"network-test.debian.org",
	"time.android.com",
	"time.apple.com",
	"pool.ntp.org",
	// RouteX internal diagnostic / healthcheck / failover domains
	"fakeip.podkop.fyi",
	"example.com",
	// Critical RU apps / services that break when blocked by aggressive lists
	"antibot.wildberries.ru",
	// Telegram web & GitHub/CDN so list updates never self-block
	"web.telegram.org",
	"raw.githubusercontent.com",
	"cdn.jsdelivr.net",
	"github.com",
	"api.github.com"
];

const DEFAULT_SETTINGS = {
	enabled: false,
	list: "pro",
	tif: false,
	doh_block: false,
	dot_block: false,
	dns_hijack: false,
	auto_update: true,
	update_minute: -1,
	tachyon_domains: [],
	tachyon_ips: [],
	stats_enabled: false,
	log_size: 2500,
	paused_until: 0
};

function as_string(v) {
	return v == null ? "" : "" + v;
}

function trim_str(s) {
	return replace(replace(as_string(s), /^\s+/, ""), /\s+$/, "");
}

function shell_quote(v) {
	return "'" + replace(as_string(v), /'/g, "'\\''") + "'";
}

function capture_cmd(cmd) {
	let proc = fs.popen(cmd + " 2>&1", "r");
	if (!proc)
		return { code: -1, out: "" };
	let out = proc.read("all") || "";
	let rc = proc.close();
	let code = rc == null ? -1 : (rc > 255 ? (rc >> 8) : rc);
	return { code, out };
}

function run_cmd(cmd) {
	let rc = system(cmd);
	return rc == null ? -1 : (rc > 255 ? (rc >> 8) : rc);
}

let cached_pid = 0;

function current_pid() {
	if (cached_pid > 0)
		return cached_pid;
	let raw = fs.readfile("/proc/self/stat");
	if (raw) {
		let m = match(raw, /^(\d+)/);
		if (m) {
			cached_pid = int(m[1]);
			return cached_pid;
		}
	}
	let c = clock();
	cached_pid = int(c[1] || time());
	return cached_pid;
}

function get_pid_state(pid) {
	pid = int(pid || 0);
	if (pid <= 1) return null;
	let raw = fs.readfile("/proc/" + pid + "/status");
	if (!raw) return null;
	for (let line in split(raw, /\r?\n/)) {
		let m = match(line, /^State:\s+([A-Za-z])/);
		if (m) return m[1];
	}
	return null;
}

function get_pid_starttime(pid) {
	pid = int(pid || 0);
	if (pid <= 1) return null;
	let raw = fs.readfile("/proc/" + pid + "/stat");
	if (!raw) return null;
	let rp = rindex(raw, ")");
	if (rp < 0) return null;
	let fields = split(substr(raw, rp + 2), " ");
	if (length(fields) <= 19 || !match(fields[19], /^\d+$/))
		return null;
	return fields[19];
}

function is_pid_alive(pid) {
	pid = int(pid || 0);
	if (pid <= 1) return false;
	let st = get_pid_state(pid);
	return st != null && st != "Z" && st != "X";
}

function is_pid_incarnation_alive(pid, expected_ticks) {
	if (!is_pid_alive(pid))
		return false;
	let exp = trim_str(expected_ticks);
	if (exp != "" && match(exp, /^\d+$/)) {
		let actual = get_pid_starttime(pid);
		return actual != null && actual == exp;
	}
	return true;
}

function ensure_dir(path) {
	if (!path || path == "/") return false;
	if (fs.stat(path) != null) return true;
	let parts = split(path, "/");
	let cur = "";
	for (let p in parts) {
		if (p == "") continue;
		cur += "/" + p;
		if (fs.stat(cur) == null)
			fs.mkdir(cur);
	}
	return fs.stat(path) != null;
}

function ensure_dirs() {
	ensure_dir(DATA_DIR);
	ensure_dir(SRC_DIR);
	ensure_dir(IP_DIR);
	ensure_dir(RUN_DIR);
	ensure_dir(JOBS_DIR);
	ensure_dir(STATS_DIR);
}

function remove_tree(path) {
	if (!path || path == "/") return;
	let st = fs.stat(path);
	if (!st) return;
	if (st.type != "dir") {
		fs.unlink(path);
		return;
	}
	let entries = fs.lsdir(path);
	if (entries) {
		for (let f in entries)
			remove_tree(path + "/" + f);
	}
	fs.rmdir(path);
}

function read_json_file(path) {
	let raw = fs.readfile(path);
	if (raw == null || length(raw) == 0)
		return null;
	try {
		return json(raw);
	} catch (e) {
		return null;
	}
}

function run_checked_pipe(stages) {
	if (type(stages) != "array" || length(stages) == 0)
		return 1;
	if (length(stages) == 1)
		return run_cmd(stages[0]);
	let base = "/tmp/.rx_pipe_" + current_pid() + "_" + int(clock()[0]) + "_" + int(clock()[1]);
	let status_files = [];
	let parts = [];
	for (let i = 0; i < length(stages) - 1; i++) {
		let sf = base + "_" + i + ".rc";
		push(status_files, sf);
		push(parts, "( ( " + stages[i] + " ); _rc=$?; [ $_rc -eq 0 ] || printf '%s\\n' $_rc > " + shell_quote(sf) + " )");
	}
	push(parts, stages[length(stages) - 1]);
	let last_rc = run_cmd(join(" | ", parts));
	let final_rc = last_rc;
	for (let sf in status_files) {
		let raw = fs.readfile(sf);
		fs.unlink(sf);
		if (final_rc == 0 && raw != null && trim_str(raw) != "") {
			let s_rc = int(trim_str(raw));
			if (s_rc != 0)
				final_rc = s_rc;
		}
	}
	return final_rc;
}

function write_text_atomic(path, text) {
	let dir = replace(as_string(path), /\/[^\/]+$/, "");
	if (dir != "" && dir != path)
		ensure_dir(dir);
	let payload = as_string(text);
	let tmp = path + ".tmp." + current_pid();
	let written = fs.writefile(tmp, payload);
	if (written == null || written != length(payload)) {
		fs.unlink(tmp);
		return false;
	}
	if (!fs.rename(tmp, path)) {
		fs.unlink(tmp);
		return false;
	}
	return true;
}

function write_json_atomic(path, data) {
	return write_text_atomic(path, sprintf("%.2J\n", data));
}

const LOCK_GRACE_SEC = 5;

function read_pid_file(path) {
	let raw = fs.readfile(path);
	if (raw == null)
		return 0;
	let first = trim_str(split(raw, /\r?\n/)[0]);
	return match(first, /^[1-9][0-9]{0,19}$/) ? int(first) : 0;
}

function read_lock_owner(lock_dir) {
	let pid = read_pid_file(lock_dir + "/pid");
	let ticks_raw = fs.readfile(lock_dir + "/ticks");
	let ticks = ticks_raw != null ? trim_str(split(ticks_raw, /\r?\n/)[0]) : "";
	if (!match(ticks, /^\d+$/))
		ticks = "";
	return { pid, ticks };
}

function open_lock_guard(lock_dir, blocking) {
	let guard_path = lock_dir + ".guard";
	let info = fs.lstat(guard_path);
	if (info && info.type != "file")
		return null;
	let f = fs.open(guard_path, "ae", 384);
	if (!f)
		return null;
	if (f.lock(blocking ? "x" : "xn"))
		return f;
	f.close();
	return null;
}

function write_lock_owner(lock_dir, pid, ticks) {
	let p_text = "" + pid + "\n";
	let pf = fs.open(lock_dir + "/pid", "we", 384);
	if (!pf)
		return false;
	let pok = pf.write(p_text) == length(p_text);
	pf.close();
	if (!pok || fs.readfile(lock_dir + "/pid") != p_text)
		return false;
	if (ticks && match(ticks, /^\d+$/)) {
		let t_text = ticks + "\n";
		let tf = fs.open(lock_dir + "/ticks", "we", 384);
		if (tf) {
			tf.write(t_text);
			tf.close();
		}
	}
	return true;
}

function remove_lock_dir(lock_dir) {
	let info = fs.lstat(lock_dir);
	if (!info)
		return true;
	if (info.type != "directory")
		return false;
	fs.unlink(lock_dir + "/pid");
	fs.unlink(lock_dir + "/ticks");
	return fs.rmdir(lock_dir) != false;
}

function lock_dir_held_locked(lock_dir, me, my_ticks) {
	let st = fs.lstat(lock_dir);
	if (!st)
		return { held: false, owned_by_me: false };
	if (st.type != "directory")
		return { held: true, owned_by_me: false };
	let owner = read_lock_owner(lock_dir);
	if (owner.pid == me && (owner.ticks == "" || owner.ticks == my_ticks))
		return { held: true, owned_by_me: true };
	if (owner.pid > 1 && is_pid_incarnation_alive(owner.pid, owner.ticks))
		return { held: true, owned_by_me: false };
	// Grace period for missing/empty/corrupted owner metadata
	if (owner.pid <= 1 && (time() - int(st.mtime || 0)) < LOCK_GRACE_SEC)
		return { held: true, owned_by_me: false };
	return { held: false, owned_by_me: false, stale: true };
}

function acquire_dir_lock(lock_dir) {
	let me = current_pid();
	let my_ticks = get_pid_starttime(me) || "";
	let guard = open_lock_guard(lock_dir, true);
	if (!guard)
		return false;
	let ok = false;
	try {
		if (fs.mkdir(lock_dir, 448)) {
			ok = write_lock_owner(lock_dir, me, my_ticks);
			if (!ok)
				remove_lock_dir(lock_dir);
		} else {
			let state = lock_dir_held_locked(lock_dir, me, my_ticks);
			if (state.owned_by_me) {
				ok = true;
			} else if (!state.held && state.stale) {
				if (remove_lock_dir(lock_dir) && fs.mkdir(lock_dir, 448)) {
					ok = write_lock_owner(lock_dir, me, my_ticks);
					if (!ok)
						remove_lock_dir(lock_dir);
				}
			}
		}
	} catch (e) {
		ok = false;
	}
	guard.close();
	return ok;
}

function release_dir_lock(lock_dir, force) {
	let me = current_pid();
	let my_ticks = get_pid_starttime(me) || "";
	let guard = open_lock_guard(lock_dir, true);
	if (!guard)
		return false;
	let ok = false;
	try {
		let st = fs.lstat(lock_dir);
		if (!st) {
			ok = true;
		} else if (st.type == "directory") {
			let owner = read_lock_owner(lock_dir);
			let is_mine = owner.pid == me && (owner.ticks == "" || owner.ticks == my_ticks);
			let is_dead = owner.pid > 1 && !is_pid_incarnation_alive(owner.pid, owner.ticks);
			if (force || is_mine || is_dead)
				ok = remove_lock_dir(lock_dir);
		}
	} catch (e) {
		ok = false;
	}
	guard.close();
	return ok;
}

function get_apply_lock_pid() {
	return read_pid_file(JOBS_DIR + "/apply.lock.d/pid");
}

function apply_lock_held() {
	let lock_dir = JOBS_DIR + "/apply.lock.d";
	let st = fs.lstat(lock_dir);
	if (st != null) {
		if (st.type != "directory")
			return true;
		let owner = read_lock_owner(lock_dir);
		if (owner.pid > 1 && is_pid_incarnation_alive(owner.pid, owner.ticks))
			return true;
		if (owner.pid <= 1 && (time() - int(st.mtime || 0)) < LOCK_GRACE_SEC)
			return true;
	}
	if (is_pid_alive(read_pid_file(JOBS_DIR + "/current.pid")))
		return true;
	return false;
}

function try_lock_apply() {
	ensure_dirs();
	let me = current_pid();
	let job_pid = read_pid_file(JOBS_DIR + "/current.pid");
	if (is_pid_alive(job_pid) && job_pid != me)
		return false;
	return acquire_dir_lock(JOBS_DIR + "/apply.lock.d");
}

function unlock_apply(force) {
	release_dir_lock(JOBS_DIR + "/apply.lock.d", force);
}

// Lightweight per-subsystem flock-guarded mkdir lock (e.g. "net" for :53535/nft, "stats_cfg" for stats toggle)
function acquire_named_lock(name, wait_sec) {
	ensure_dirs();
	let lock_dir = JOBS_DIR + "/" + name + ".lock.d";
	let deadline = time() + int(wait_sec || 5);
	while (true) {
		if (acquire_dir_lock(lock_dir))
			return true;
		if (time() >= deadline)
			return false;
		run_cmd("sleep 1");
	}
}

function release_named_lock(name, force) {
	release_dir_lock(JOBS_DIR + "/" + name + ".lock.d", force);
}

function valid_id(s) {
	return type(s) == "string" && length(s) > 0 && length(s) <= 80 && match(s, /^[a-zA-Z0-9._-]+$/) != null;
}

function normalize_domain(raw) {
	let s = lc(trim_str(raw));
	if (s == "" || substr(s, 0, 1) == "#")
		return "";
	// Strip inline comments
	s = replace(s, /\s*#.*$/, "");
	s = trim_str(s);
	if (s == "")
		return "";
	// Strip scheme, path, port, leading wildcards/dots
	s = replace(s, /^[a-z][a-z0-9+.-]*:\/\//, "");
	s = replace(s, /[\/?#].*$/, "");
	s = replace(s, /:\d+$/, "");
	s = replace(s, /^\*+\./, "");
	s = replace(s, /^\.+/, "");
	s = replace(s, /\.+$/, "");
	if (length(s) < 3 || length(s) > 253)
		return "";
	if (index(s, ".") < 0)
		return "";
	if (match(s, /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/) == null)
		return "";
	return s;
}

function normalize_domain_lines(text) {
	let out = [];
	let seen = {};
	for (let line in split(as_string(text), /\r?\n/)) {
		let d = normalize_domain(line);
		if (d != "" && !seen[d]) {
			seen[d] = true;
			push(out, d);
		}
	}
	return out;
}

function normalize_mac(raw) {
	let s = lc(trim_str(raw));
	s = replace(s, /-/g, ":");
	if (match(s, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) == null)
		return "";
	return s;
}

function valid_ipv4(s) {
	let m = match(s, /^(0|[1-9]\d{0,2})\.(0|[1-9]\d{0,2})\.(0|[1-9]\d{0,2})\.(0|[1-9]\d{0,2})$/);
	if (m == null)
		return false;
	return int(m[1]) <= 255 && int(m[2]) <= 255 && int(m[3]) <= 255 && int(m[4]) <= 255;
}

function get_mem_info() {
	let raw = fs.readfile("/proc/meminfo") || "";
	let total_kb = 0;
	let avail_kb = 0;
	let free_kb = 0;
	for (let line in split(raw, /\n/)) {
		let m = match(line, /^MemTotal:\s+(\d+)/);
		if (m) total_kb = int(m[1]);
		m = match(line, /^MemAvailable:\s+(\d+)/);
		if (m) avail_kb = int(m[1]);
		m = match(line, /^MemFree:\s+(\d+)/);
		if (m) free_kb = int(m[1]);
	}
	if (avail_kb <= 0) avail_kb = free_kb;
	return { total_kb, avail_kb };
}

function get_dnsmasq_rss_kb() {
	let r = capture_cmd("pidof dnsmasq");
	if (r.code != 0) return 0;
	let total = 0;
	let free_pid_raw = trim_str(fs.readfile(FREE_DNS_PID) || "");
	for (let p in split(trim_str(r.out), /\s+/)) {
		if (p == "" || p == free_pid_raw) continue;
		let st = fs.readfile("/proc/" + p + "/status");
		if (!st) continue;
		let m = match(st, /VmRSS:\s+(\d+)/);
		if (m) total += int(m[1]);
	}
	return total;
}

function get_dnsmasq_conf_dirs() {
	let dirs = [];
	let seen = {};
	let entries = fs.lsdir("/var/etc");
	if (entries) {
		for (let f in entries) {
			// Match only real instance configs (dnsmasq.conf.cfg01411c), skipping init.d temp files (*.PID)
			if (match(f, /^dnsmasq\.conf\.[A-Za-z0-9_]+$/) == null) continue;
			let raw = fs.readfile("/var/etc/" + f) || "";
			for (let line in split(raw, /\n/)) {
				let m = match(line, /^conf-dir=([^, \t\r\n]+)/);
				if (m && m[1] != "" && !seen[m[1]]) {
					seen[m[1]] = true;
					push(dirs, m[1]);
				}
			}
		}
	}
	if (length(dirs) == 0)
		push(dirs, "/tmp/dnsmasq.d");
	return dirs;
}

function get_all_dnsmasq_conf_dirs() {
	let dirs = get_dnsmasq_conf_dirs();
	let seen = {};
	for (let d in dirs) seen[d] = true;
	if (!seen["/tmp/dnsmasq.d"]) {
		seen["/tmp/dnsmasq.d"] = true;
		push(dirs, "/tmp/dnsmasq.d");
	}
	let tmp_entries = fs.lsdir("/tmp");
	if (tmp_entries) {
		for (let f in tmp_entries) {
			if (match(f, /^dnsmasq\..*\.d$/) != null) {
				let p = "/tmp/" + f;
				if (!seen[p]) {
					seen[p] = true;
					push(dirs, p);
				}
			}
		}
	}
	return dirs;
}

function is_adblock_applied() {
	let dirs = get_dnsmasq_conf_dirs();
	if (length(dirs) == 0) return false;
	for (let d in dirs) {
		let st = fs.stat(d + "/" + CONF_NAME);
		if (!st || st.size <= 0)
			return false;
	}
	return true;
}

function is_stats_applied() {
	let dirs = get_dnsmasq_conf_dirs();
	if (length(dirs) == 0) return false;
	for (let d in dirs) {
		let st = fs.stat(d + "/" + STATS_CONF_NAME);
		if (!st || st.size <= 0)
			return false;
	}
	return true;
}

function level_info(id) {
	for (let lv in LIST_LEVELS) {
		if (lv.id == id) return lv;
	}
	return null;
}

function tachyon_domain_info(id) {
	for (let it in TACHYON_DOMAIN_LISTS) {
		if (it.id == id) return it;
	}
	return null;
}

function tachyon_ip_info(id) {
	for (let it in TACHYON_IP_LISTS) {
		if (it.id == id) return it;
	}
	return null;
}

function source_title(id) {
	let lv = level_info(id);
	if (lv) return "HaGeZi " + lv.title;
	if (EXTRA_LISTS[id]) return EXTRA_LISTS[id].title;
	if (substr(id, 0, 2) == "t_") {
		let td = tachyon_domain_info(substr(id, 2));
		if (td) return "Tachyon: " + td.title;
	}
	let ti = tachyon_ip_info(id);
	if (ti) return "Tachyon IP: " + ti.title;
	return id;
}

function load_settings() {
	let saved = read_json_file(SETTINGS_FILE);
	let cfg = {};
	for (let k, v in DEFAULT_SETTINGS)
		cfg[k] = type(v) == "array" ? [] : v;
	if (type(saved) == "object") {
		if (saved.enabled != null) cfg.enabled = !!saved.enabled;
		if (level_info(saved.list)) cfg.list = saved.list;
		if (saved.tif != null) cfg.tif = !!saved.tif;
		if (saved.doh_block != null) cfg.doh_block = !!saved.doh_block;
		if (saved.dot_block != null) cfg.dot_block = !!saved.dot_block;
		if (saved.dns_hijack != null) cfg.dns_hijack = !!saved.dns_hijack;
		if (saved.auto_update != null) cfg.auto_update = !!saved.auto_update;
		if (saved.update_minute != null) {
			let m = int(saved.update_minute);
			if (m >= 0 && m <= 59) cfg.update_minute = m;
		}
		if (type(saved.tachyon_domains) == "array") {
			let seen = {};
			for (let id in saved.tachyon_domains) {
				if (tachyon_domain_info(id) && !seen[id]) {
					seen[id] = true;
					push(cfg.tachyon_domains, id);
				}
			}
		}
		if (type(saved.tachyon_ips) == "array") {
			let seen = {};
			for (let id in saved.tachyon_ips) {
				if (tachyon_ip_info(id) && !seen[id]) {
					seen[id] = true;
					push(cfg.tachyon_ips, id);
				}
			}
		}
		if (saved.stats_enabled != null) cfg.stats_enabled = !!saved.stats_enabled;
		if (saved.log_size != null) {
			let ls = int(saved.log_size);
			if (index([ 0, 800, 2500, 8000 ], ls) >= 0) cfg.log_size = ls;
		}
		if (saved.paused_until != null) {
			let pu = int(saved.paused_until);
			cfg.paused_until = pu > 0 ? pu : 0;
		}
	}
	return cfg;
}

function save_settings(cfg) {
	ensure_dirs();
	return write_json_atomic(SETTINGS_FILE, cfg);
}

function load_meta() {
	let m = read_json_file(META_FILE);
	if (type(m) != "object") m = {};
	if (type(m.sources) != "object") m.sources = {};
	if (type(m.ip_sources) != "object") m.ip_sources = {};
	return m;
}

function save_meta(m) {
	ensure_dirs();
	return write_json_atomic(META_FILE, m);
}

function load_allow_text() {
	let raw = fs.readfile(ALLOW_FILE);
	if (raw == null) return DEFAULT_ALLOW_TEXT;
	return raw;
}

function save_allow_text(text) {
	let s = as_string(text);
	if (length(s) > MAX_LISTS_SIZE) return false;
	ensure_dirs();
	return write_text_atomic(ALLOW_FILE, s);
}

function load_block_text() {
	return fs.readfile(BLOCK_FILE) || "";
}

function save_block_text(text) {
	let s = as_string(text);
	if (length(s) > MAX_LISTS_SIZE) return false;
	ensure_dirs();
	return write_text_atomic(BLOCK_FILE, s);
}

function lists_size_exceeded(allow_text, block_text) {
	return length(as_string(allow_text)) + length(as_string(block_text)) > MAX_LISTS_SIZE;
}

function load_free_devices() {
	let list = read_json_file(FREE_FILE);
	if (type(list) != "array") return [];
	let out = [];
	let seen = {};
	for (let item in list) {
		if (type(item) != "object") continue;
		let mac = normalize_mac(item.mac);
		if (mac == "" || seen[mac]) continue;
		seen[mac] = true;
		push(out, {
			mac,
			name: trim_str(item.name || "")
		});
	}
	return out;
}

function save_free_devices(list) {
	ensure_dirs();
	let out = [];
	let seen = {};
	for (let item in (type(list) == "array" ? list : [])) {
		let mac = normalize_mac(type(item) == "object" ? item.mac : item);
		if (mac == "" || seen[mac]) continue;
		seen[mac] = true;
		push(out, {
			mac,
			name: type(item) == "object" ? trim_str(item.name || "") : ""
		});
	}
	return write_json_atomic(FREE_FILE, out) ? out : null;
}

// Collect RouteX configured DNS/DoH/DoT hostnames so adblock never self-blocks RouteX DNS
function get_routex_own_hosts() {
	let cfg_st = fs.stat("/etc/config/" + CONFIG_NAME);
	let sig = cfg_st ? ("" + (cfg_st.mtime || 0) + ":" + (cfg_st.size || 0)) : "none";
	let cache_path = RUN_DIR + "/own-hosts.cache.json";
	let cached = read_json_file(cache_path);
	if (type(cached) == "object" && cached.sig == sig && type(cached.hosts) == "array" && (time() - int(cached.ts || 0)) < 15)
		return cached.hosts;

	let hosts = [];
	let seen = {};
	function add_host(raw) {
		let d = normalize_domain(raw);
		if (d != "" && !seen[d]) {
			seen[d] = true;
			push(hosts, d);
		}
	}
	for (let d in BUILTIN_NEVER_BLOCK)
		add_host(d);

	try {
		if (uci_core.available()) {
			let settings = uci_core.get_all(CONFIG_NAME, "settings") || {};
			for (let key in [ "dns_server", "bootstrap_dns_server", "dns_mtls_host", "latency_test_url" ]) {
				let v = settings[key];
				if (type(v) == "array") {
					for (let x in v) add_host(x);
				} else if (v != null) {
					add_host(v);
				}
			}
			// Protect hostnames used by RouteX sing-box / tachyon-core sections, subscriptions, servers & urltests
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "subscription_url") || []))
				if (sec.url) add_host(sec.url);
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "section_interface") || []))
				if (sec.domain_resolver_dns_server) add_host(sec.domain_resolver_dns_server);
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "server") || [])) {
				for (let k in [ "public_host", "tls_server_name", "reality_handshake_server", "tailscale_control_url" ])
					if (sec[k]) add_host(sec[k]);
			}
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "urltest") || []))
				if (sec.testing_url) add_host(sec.testing_url);
			// Protect user outbound proxy server hostnames (VLESS/VMess/Trojan/Hysteria2/etc.)
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "section") || [])) {
				let raw_list = [];
				if (type(sec.outbound_jsons) == "array") {
					for (let j in sec.outbound_jsons) push(raw_list, j);
				} else if (type(sec.outbound_jsons) == "string") {
					push(raw_list, sec.outbound_jsons);
				}
				if (type(sec.outbound_json) == "string") push(raw_list, sec.outbound_json);
				for (let raw_j in raw_list) {
					let ob;
					try { ob = json(raw_j); } catch (e) { continue; }
					if (type(ob) != "object") continue;
					if (ob.server) add_host(ob.server);
					if (type(ob.tls) == "object" && ob.tls.server_name) add_host(ob.tls.server_name);
					if (type(ob.transport) == "object" && ob.transport.host) {
						if (type(ob.transport.host) == "array") {
							for (let th in ob.transport.host) add_host(th);
						} else {
							add_host(ob.transport.host);
						}
					}
				}
			}
		}
	} catch (e) {}

	write_json_atomic(cache_path, { sig, ts: time(), hosts });
	return hosts;
}

function get_core_engine_info() {
	let engine = "sing-box";
	let variant = trim_str(fs.readfile("/etc/routex/sing-box-variant") || "");
	let proxy_dl = false;
	let dns_to_core = false;
	try {
		if (uci_core.available()) {
			let cfg_eng = trim_str(uci_core.get(CONFIG_NAME + ".settings.core_engine") || "");
			if (cfg_eng == "tachyon-core" || variant == "tachyon-core")
				engine = "tachyon-core";
			let dl_via_proxy = trim_str(uci_core.get(CONFIG_NAME + ".settings.download_lists_via_proxy") || "0");
			proxy_dl = (dl_via_proxy == "1" || lc(dl_via_proxy) == "true");
			let dns_srv = as_string(uci_core.get("dhcp.@dnsmasq[0].server") || "");
			dns_to_core = index(dns_srv, "127.0.0.42") >= 0;
		}
	} catch (e) {}
	if (!dns_to_core) {
		let entries = fs.lsdir("/var/etc");
		if (entries) {
			for (let f in entries) {
				if (match(f, /^dnsmasq\.conf\.[A-Za-z0-9_]+$/) == null) continue;
				let raw = fs.readfile("/var/etc/" + f) || "";
				if (index(raw, "127.0.0.42") >= 0) { dns_to_core = true; break; }
			}
		}
	}
	let running = run_cmd("pidof sing-box >/dev/null 2>&1 || pidof tachyon-core >/dev/null 2>&1") == 0;
	let proxy_ready = false;
	if (running && proxy_dl) {
		// Check port 4534 (0x11B6) in LISTEN state (0A) directly via /proc/net/tcp (0 subprocesses)
		let tcp = fs.readfile("/proc/net/tcp") || "";
		proxy_ready = index(tcp, ":11B6 ") >= 0 && match(tcp, /:11B6\s+[0-9A-F:]+\s+0A\b/) != null;
	}
	return {
		engine,
		variant: variant || engine,
		core_running: running,
		dns_to_core,
		proxy_downloads: proxy_dl,
		proxy_ready
	};
}

function get_routex_proxy_url() {
	let info = get_core_engine_info();
	return info.proxy_ready ? "socks5h://127.0.0.1:4534" : "";
}

function get_routex_own_ips() {
	let cfg_st = fs.stat("/etc/config/" + CONFIG_NAME);
	let sig = cfg_st ? ("" + (cfg_st.mtime || 0) + ":" + (cfg_st.size || 0)) : "none";
	let cache_path = RUN_DIR + "/own-ips.cache.json";
	let cached = read_json_file(cache_path);
	if (type(cached) == "object" && cached.sig == sig && type(cached.ips) == "array" && (time() - int(cached.ts || 0)) < 15)
		return cached.ips;

	let ips = [];
	let seen = {};
	function add_ip(raw) {
		let s = trim_str(raw);
		s = replace(s, /^[a-z][a-z0-9+.-]*:\/\//, "");
		s = replace(s, /[\/?#].*$/, "");
		s = replace(s, /:\d+$/, "");
		if (valid_ipv4(s) && !seen[s]) {
			seen[s] = true;
			push(ips, s);
		}
	}
	try {
		if (uci_core.available()) {
			let settings = uci_core.get_all(CONFIG_NAME, "settings") || {};
			for (let key in [ "dns_server", "bootstrap_dns_server" ]) {
				let v = settings[key];
				if (type(v) == "array") {
					for (let x in v) add_ip(x);
				} else if (v != null) {
					add_ip(v);
				}
			}
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "section_interface") || []))
				if (sec.domain_resolver_dns_server) add_ip(sec.domain_resolver_dns_server);
			// Protect user outbound proxy server IPv4s so Tachyon IP Firewall never blocks VPN endpoints
			for (let sec in (uci_core.section_objects(CONFIG_NAME, "section") || [])) {
				let raw_list = [];
				if (type(sec.outbound_jsons) == "array") {
					for (let j in sec.outbound_jsons) push(raw_list, j);
				} else if (type(sec.outbound_jsons) == "string") {
					push(raw_list, sec.outbound_jsons);
				}
				if (type(sec.outbound_json) == "string") push(raw_list, sec.outbound_json);
				for (let raw_j in raw_list) {
					let ob;
					try { ob = json(raw_j); } catch (e) { continue; }
					if (type(ob) == "object" && ob.server) add_ip(ob.server);
				}
			}
		}
	} catch (e) {}
	write_json_atomic(cache_path, { sig, ts: time(), ips });
	return ips;
}

// Read static DHCP host reservations (uci dhcp.@host[*]) and /etc/ethers
function load_static_host_hints() {
	let mac_to_name = {};
	let mac_to_ip = {};
	let ip_to_name = {};
	let ip_to_mac = {};

	try {
		if (uci_core.available()) {
			for (let h in (uci_core.section_objects("dhcp", "host") || [])) {
				let name = trim_str(h.name || "");
				let ip = trim_str(h.ip || "");
				let macs_raw = h.mac;
				let mac_tokens = [];
				if (type(macs_raw) == "array") {
					for (let x in macs_raw)
						for (let tok in split(as_string(x), /[ ,\t]+/)) push(mac_tokens, tok);
				} else if (macs_raw != null) {
					for (let tok in split(as_string(macs_raw), /[ ,\t]+/)) push(mac_tokens, tok);
				}
				let first_mac = "";
				for (let tok in mac_tokens) {
					let m = normalize_mac(tok);
					if (m == "") continue;
					if (first_mac == "") first_mac = m;
					if (name != "") mac_to_name[m] = name;
					if (ip != "") mac_to_ip[m] = ip;
				}
				if (ip != "" && name != "") ip_to_name[ip] = name;
				if (ip != "" && first_mac != "") ip_to_mac[ip] = first_mac;
			}
		}
	} catch (e) {}

	let ethers = fs.readfile("/etc/ethers") || "";
	for (let line in split(ethers, /\r?\n/)) {
		let s = trim_str(replace(line, /#.*$/, ""));
		if (s == "") continue;
		let p = split(s, /\s+/);
		if (length(p) < 2) continue;
		let m = normalize_mac(p[0]);
		if (m == "") continue;
		let target = p[1];
		if (valid_ipv4(target)) {
			if (!mac_to_ip[m]) mac_to_ip[m] = target;
			if (!ip_to_mac[target]) ip_to_mac[target] = m;
		} else if (!mac_to_name[m]) {
			mac_to_name[m] = target;
		}
	}

	return { mac_to_name, mac_to_ip, ip_to_name, ip_to_mac };
}

function active_domain_source_ids(cfg) {
	let ids = [ cfg.list || "pro" ];
	if (cfg.tif) push(ids, "tif");
	if (cfg.doh_block) push(ids, "doh");
	for (let td in (cfg.tachyon_domains || []))
		push(ids, "t_" + td);
	return ids;
}

function log_syslog(msg, level) {
	level = as_string(level || "info");
	run_cmd("logger -t routex-adblock " + shell_quote("[" + level + "] " + as_string(msg)));
}

return {
	CONFIG_NAME,
	LIB_DIR,
	BIN_PATH,
	DATA_DIR,
	RUN_DIR,
	SRC_DIR,
	IP_DIR,
	JOBS_DIR,
	STATS_DIR,
	SETTINGS_FILE,
	ALLOW_FILE,
	BLOCK_FILE,
	FREE_FILE,
	META_FILE,
	LF_BACKUP_FILE,
	CONF_NAME,
	STATS_CONF_NAME,
	STATS_LOG_FILE,
	FREE_DNS_PORT,
	FREE_DNS_CONF,
	FREE_DNS_PID,
	FREE_NFT_TABLE,
	DOT_NFT_TABLE,
	IP_NFT_TABLE,
	CRON_FILE,
	CRON_TAG,
	STATS_CRON_TAG,
	PAUSE_CRON_TAG,
	DNSMASQ_INIT,
	HAGEZI_GH_BASE,
	HAGEZI_CDN_BASE,
	TACHYON_GH_BASE,
	TACHYON_CDN_BASE,
	LIST_LEVELS,
	EXTRA_LISTS,
	TACHYON_DOMAIN_LISTS,
	TACHYON_IP_LISTS,
	DEFAULT_ALLOW_TEXT,
	BUILTIN_NEVER_BLOCK,
	DEFAULT_SETTINGS,
	as_string,
	trim_str,
	shell_quote,
	capture_cmd,
	run_cmd,
	current_pid,
	is_pid_alive,
	ensure_dir,
	ensure_dirs,
	read_json_file,
	write_text_atomic,
	write_json_atomic,
	valid_id,
	normalize_domain,
	normalize_domain_lines,
	normalize_mac,
	get_mem_info,
	get_dnsmasq_rss_kb,
	get_dnsmasq_conf_dirs,
	get_all_dnsmasq_conf_dirs,
	is_adblock_applied,
	is_stats_applied,
	level_info,
	tachyon_domain_info,
	tachyon_ip_info,
	source_title,
	load_settings,
	save_settings,
	load_meta,
	save_meta,
	load_allow_text,
	save_allow_text,
	load_block_text,
	save_block_text,
	load_free_devices,
	save_free_devices,
	get_routex_own_hosts,
	get_routex_own_ips,
	get_core_engine_info,
	get_routex_proxy_url,
	load_static_host_hints,
	active_domain_source_ids,
	valid_ipv4,
	lists_size_exceeded,
	get_apply_lock_pid,
	apply_lock_held,
	try_lock_apply,
	unlock_apply,
	acquire_named_lock,
	release_named_lock,
	acquire_dir_lock,
	release_dir_lock,
	get_pid_starttime,
	is_pid_incarnation_alive,
	remove_tree,
	run_checked_pipe,
	MAX_LISTS_SIZE,
	log_syslog
};
