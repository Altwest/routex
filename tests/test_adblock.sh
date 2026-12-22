#!/bin/sh
# shellcheck shell=dash
#
# End-to-end OpenWrt runtime verification for RouteX Adblock (Phases 1, 2, 3):
# - ucode -c bytecode compilation of all adblock/*.uc modules
# - Isolated builder test (whitelist/blacklist/subdomain priority/OOM lean mode)
# - Domain checker verification
# - Live dnsmasq apply + NXDOMAIN resolution + whitelist override
# - Per-device bypass (second dnsmasq on :53535 + nftables routex_adblock_free)
# - Anti-bypass nftables (DoT:853 + DNS hijack:53)
# - Stats ingestion + query log verification
# - Clean disable & rollback verification

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
if [ -n "${ROUTEX_LIB:-}" ]; then
	LIB_DIR="$ROUTEX_LIB"
elif [ -d "$REPO_ROOT/routex/files/usr/lib/routex/adblock" ]; then
	LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
else
	LIB_DIR="/usr/lib/routex"
fi

if [ -f "$REPO_ROOT/routex/files/usr/bin/routex-read" ]; then
	ROUTEX_READ_BIN="$REPO_ROOT/routex/files/usr/bin/routex-read"
else
	ROUTEX_READ_BIN="/usr/bin/routex-read"
fi

echo "[*] 1. Checking ucode -c syntax on adblock modules..."
for f in common.uc builder.uc network.uc stats.uc adblock.uc; do
	ucode -c -o /dev/null "$LIB_DIR/adblock/$f"
done
echo "[PASS] All adblock/*.uc modules compiled cleanly"

echo "[*] 2. Verifying routex-read ACL whitelist for adblock_action..."
out_deny=$(ucode "$ROUTEX_READ_BIN" adblock_action '{"action":"disable"}' 2>&1 || true)
case "$out_deny" in
*permission_denied*) echo "[PASS] routex-read blocked mutating adblock_action" ;;
*) echo "[FAIL] routex-read allowed mutating action: $out_deny" >&2; exit 1 ;;
esac

if [ -x /usr/bin/routex-config ]; then
	out_status=$(ucode "$ROUTEX_READ_BIN" adblock_action '{"action":"status"}')
	case "$out_status" in
	*'"success": true'*|*'"success":true'*) echo "[PASS] routex-read allowed adblock_action status" ;;
	*) echo "[FAIL] routex-read status failed: $out_status" >&2; exit 1 ;;
	esac
else
	echo "[SKIP] /usr/bin/routex-config not installed in container; skipping live status dispatch"
fi

echo "[*] 3. Testing isolated builder & domain checker (whitelist, blacklist, subdomains)..."
TMP_AB=$(mktemp -d /tmp/routex-ab-test.XXXXXX)
trap 'rm -rf "$TMP_AB"' EXIT
mkdir -p "$TMP_AB/data/src" "$TMP_AB/run/jobs" "$TMP_AB/run/stats"

cat >"$TMP_AB/data/src/pro.txt" <<'EOF'
doubleclick.net
ads.example.com
yabs.yandex.ru
tracker.sub.example.org
EOF

ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ucode -L "$LIB_DIR" -e '
let fs = require("fs");
let common = require("adblock.common");
let builder = require("adblock.builder");

let cfg = common.load_settings();
cfg.enabled = true;
cfg.list = "pro";
common.save_settings(cfg);
common.save_allow_text("yabs.yandex.ru\nexample.org\n");
common.save_block_text("custom-bad.test\nyabs.yandex.ru\n");

let out = common.JOBS_DIR + "/test.conf";
let b = builder.build_dnsmasq_conf(cfg, out, null);
if (!b.ok) { warn("build failed: " + sprintf("%J", b) + "\n"); exit(1); }
let conf = fs.readfile(out);

// Blacklist must beat whitelist (yabs.yandex.ru is in both -> blocked)
if (index(conf, "local=/yabs.yandex.ru/") < 0 || index(conf, "server=/yabs.yandex.ru/#") >= 0) {
	warn("Blacklist priority over whitelist failed!\n" + conf); exit(1);
}
// Whitelist parent domain example.org must unblock tracker.sub.example.org
if (index(conf, "local=/tracker.sub.example.org/") >= 0 || index(conf, "server=/example.org/#") < 0) {
	warn("Whitelist subdomain inheritance failed!\n" + conf); exit(1);
}
// Regular blocked domain present
if (index(conf, "local=/doubleclick.net/") < 0 || index(conf, "local=/custom-bad.test/") < 0) {
	warn("Expected blocked domains missing!\n" + conf); exit(1);
}

let c1 = builder.check_domain(cfg, "sub.doubleclick.net");
if (!c1.ok || c1.state != "blocked" || c1.matched_rule != "doubleclick.net") {
	warn("check_domain blocked failed: " + sprintf("%J", c1) + "\n"); exit(1);
}
let c2 = builder.check_domain(cfg, "tracker.sub.example.org");
if (!c2.ok || c2.state != "allowed" || c2.allow_rule != "example.org") {
	warn("check_domain allowed failed: " + sprintf("%J", c2) + "\n"); exit(1);
}
let c3 = builder.check_domain(cfg, "yabs.yandex.ru");
if (!c3.ok || c3.state != "blocked" || !c3.in_blacklist) {
	warn("check_domain blacklist override failed: " + sprintf("%J", c3) + "\n"); exit(1);
}
// Regression: blacklist parent + whitelist subdomain -> allowed (whitelist is more specific)
common.save_block_text("example.org\nads.yandex.ru\nboth.test\n");
common.save_allow_text("tracker.sub.example.org\nyandex.ru\nboth.test\n");
let c4 = builder.check_domain(cfg, "tracker.sub.example.org");
if (!c4.ok || c4.state != "allowed" || c4.allow_rule != "tracker.sub.example.org") {
	warn("check_domain whitelist-subdomain override failed: " + sprintf("%J", c4) + "\n"); exit(1);
}
// Regression: whitelist parent + blacklist child -> grandchild must be blocked (matches dnsmasq)
let c5 = builder.check_domain(cfg, "sub.ads.yandex.ru");
if (!c5.ok || c5.state != "blocked" || c5.matched_rule != "ads.yandex.ru") {
	warn("check_domain 3-level child-blacklist override failed: " + sprintf("%J", c5) + "\n"); exit(1);
}
// Exact match in both blacklist and whitelist -> blocked
let c6 = builder.check_domain(cfg, "both.test");
if (!c6.ok || c6.state != "blocked" || !c6.in_blacklist) {
	warn("check_domain exact blacklist vs whitelist failed: " + sprintf("%J", c6) + "\n"); exit(1);
}
print("[PASS] Builder, priority rules, and domain checker verified\n");
'

echo "[*] 4. Testing stats log parser..."
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" ROUTEX_ADBLOCK_STATS_LOG="$TMP_AB/run/queries.log" \
ucode -L "$LIB_DIR" -e '
let fs = require("fs");
let common = require("adblock.common");
let stats = require("adblock.stats");

let cfg = common.load_settings();
cfg.enabled = true;
cfg.stats_enabled = true;
cfg.log_size = 800;
common.save_settings(cfg);

fs.writefile(common.STATS_LOG_FILE,
	"Dec 12 12:00:01 dnsmasq[123]: 2 192.168.1.50/55555 query[A] doubleclick.net from 192.168.1.50\n" +
	"Dec 12 12:00:01 dnsmasq[123]: 2 192.168.1.50/55555 config doubleclick.net is NXDOMAIN\n" +
	"Dec 12 12:00:02 dnsmasq[123]: 10 192.168.1.50/55556 query[A] openwrt.org from 192.168.1.50\n" +
	"Dec 12 12:00:02 dnsmasq[123]: 10 192.168.1.50/55556 forwarded openwrt.org to 127.0.0.42\n" +
	"Dec 12 12:00:03 dnsmasq[123]: 100 192.168.1.50/55557 query[A] third.example from 192.168.1.50\n" +
	"Dec 12 12:00:03 dnsmasq[123]: 100 192.168.1.50/55557 forwarded third.example to 127.0.0.42\n"
);

let tick = stats.stats_tick();
if (!tick.ok || tick.ingested != 3) {
	warn("stats_tick failed: " + sprintf("%J", tick) + "\n"); exit(1);
}
let rep = stats.get_stats_report();
if (rep.total != 3 || rep.blocked != 1 || rep.allowed != 2) {
	warn("stats report mismatch: " + sprintf("%J", rep) + "\n"); exit(1);
}
let qall = stats.get_query_log({ filter: "all" });
if (length(qall.items) != 3 || qall.items[0].domain != "third.example" || qall.items[2].domain != "doubleclick.net") {
	warn("query log chronological ordering failed: " + sprintf("%J", qall) + "\n"); exit(1);
}
let qlog = stats.get_query_log({ filter: "blocked", search: "doubleclick" });
if (length(qlog.items) != 1 || qlog.items[0].domain != "doubleclick.net") {
	warn("query log filter failed: " + sprintf("%J", qlog) + "\n"); exit(1);
}
print("[PASS] Stats ingestion, chronological order, and Query Log filter verified\n");
'

echo "[*] 5. Testing cron tag isolation (update vs pause vs stats) + valid_ipv4..."
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ROUTEX_CRON_FILE="$TMP_AB/run/crontabs-root" \
ucode -L "$LIB_DIR" -e '
let fs = require("fs");
let common = require("adblock.common");
let builder = require("adblock.builder");

if (!common.valid_ipv4("1.2.3.4") || !common.valid_ipv4("0.0.0.0") ||
	common.valid_ipv4("999.1.1.1") || common.valid_ipv4("1.2.3.999") ||
	common.valid_ipv4("256.0.0.1") || common.valid_ipv4("1.2.3")) {
	warn("valid_ipv4 failed\n"); exit(1);
}

let legacy_line = "5 4 * * * /usr/bin/routex adblock_cron >/dev/null 2>&1 # routex-adblock";
let update_line = "5 4 * * * /usr/bin/routex adblock_cron >/dev/null 2>&1 " + common.CRON_TAG;
let pause_line = "* * * * * /usr/bin/routex adblock_watchdog >/dev/null 2>&1 " + common.PAUSE_CRON_TAG;
let stats_line = "*/2 * * * * /usr/bin/routex adblock_stats_tick >/dev/null 2>&1 " + common.STATS_CRON_TAG;
fs.writefile(common.CRON_FILE, legacy_line + "\n" + update_line + "\n" + pause_line + "\n" + stats_line + "\n");

let cfg = common.load_settings();
cfg.enabled = true;
cfg.auto_update = true;
cfg.update_minute = 7;
common.save_settings(cfg);
builder.sync_update_cron(cfg);

let raw = fs.readfile(common.CRON_FILE);
if (index(raw, common.PAUSE_CRON_TAG) < 0) { warn("pause cron line was removed!\n" + raw); exit(1); }
if (index(raw, common.STATS_CRON_TAG) < 0) { warn("stats cron line was removed!\n" + raw); exit(1); }
if (index(raw, common.CRON_TAG) < 0) { warn("update cron line missing!\n" + raw); exit(1); }
if (match(raw, /# routex-adblock\s*($|\n)/) != null) { warn("legacy # routex-adblock line was not migrated!\n" + raw); exit(1); }
print("[PASS] Cron tag isolation, legacy cleanup, and valid_ipv4 verified\n");
'

echo "[*] 6. Testing pause guard (apply and cron skip while paused & keep paused.conf)..."
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ucode -L "$LIB_DIR" -e '
let fs = require("fs");
let common = require("adblock.common");
common.ensure_dirs();
let cfg = common.load_settings();
cfg.enabled = true;
cfg.auto_update = true;
cfg.paused_until = time() + 3600;
common.save_settings(cfg);
let stash = common.RUN_DIR + "/paused.conf";
fs.writefile(stash, "local=/stash.example/\n");
'
out_pause=$(ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" apply 2>&1 || true)
case "$out_pause" in
*'"skipped"'*) : ;;
*) echo "[FAIL] Pause guard did not skip apply: $out_pause" >&2; exit 1 ;;
esac
[ -f "$TMP_AB/run/paused.conf" ] || { echo "[FAIL] Pause guard removed paused.conf on apply" >&2; exit 1; }
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" cron
[ -f "$TMP_AB/run/paused.conf" ] || { echo "[FAIL] Pause guard removed paused.conf on cron" >&2; exit 1; }
echo "[PASS] Pause guard verified (apply + cron)"

echo "[*] 7. Testing lists size limit (save_lists + import_config > 58 KB rejected)..."
big_a=$(printf '%030000d' 0 | tr '0' 'a')
big_b=$(printf '%030000d' 0 | tr '0' 'b')
out_limit=$(ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" action '{"action":"save_lists","allow_text":"'"$big_a"'","block_text":"'"$big_b"'"}' 2>&1 || true)
case "$out_limit" in
*lists_too_large*) : ;;
*) echo "[FAIL] save_lists size limit not enforced: $out_limit" >&2; exit 1 ;;
esac
out_imp_limit=$(ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" action '{"action":"import_config","bundle":{"settings":{"enabled":true},"allow_text":"'"$big_a"'","block_text":"'"$big_b"'"}}' 2>&1 || true)
case "$out_imp_limit" in
*lists_too_large*) : ;;
*) echo "[FAIL] import_config size limit not enforced: $out_imp_limit" >&2; exit 1 ;;
esac
echo "[PASS] Lists size limit verified (save_lists + import_config)"

echo "[*] 8. Live dnsmasq + dig integration test (longest-match precedence parity with check_domain)..."
if command -v dnsmasq >/dev/null 2>&1 && command -v dig >/dev/null 2>&1; then
	ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" -e '
		let common = require("adblock.common"), builder = require("adblock.builder");
		let cfg = common.load_settings();
		cfg.enabled = true; cfg.list = "pro";
		common.save_settings(cfg);
		common.save_block_text("example.org\nads.yandex.ru\nboth.test\n");
		common.save_allow_text("www.example.org\nyandex.ru\nboth.test\n");
		let b = builder.build_dnsmasq_conf(cfg, common.JOBS_DIR + "/live.conf", null);
		if (!b.ok) { warn("live.conf build failed\n"); exit(1); }
	'
	dnsmasq --keep-in-foreground --port=53598 --listen-address=127.0.0.1 --bind-interfaces --no-resolv --no-hosts --address=/#/198.51.100.1 --pid-file= >/dev/null 2>&1 &
	PID_UP=$!
	dnsmasq --keep-in-foreground --port=53599 --listen-address=127.0.0.1 --bind-interfaces --no-resolv --no-hosts --server=127.0.0.1#53598 --conf-file="$TMP_AB/run/jobs/live.conf" --pid-file= >/dev/null 2>&1 &
	PID_AB=$!
	trap 'kill "$PID_UP" "$PID_AB" 2>/dev/null || true; rm -rf "$TMP_AB"' EXIT
	sleep 1

	check_live_parity() {
		dom="$1"; want_dns="$2"; want_chk="$3"
		got_dns=$(dig +time=2 +tries=1 +noall +comments @127.0.0.1 -p 53599 "$dom" A | grep -o 'status: [A-Z]*' | head -n1 | awk '{print $2}')
		got_chk=$(ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
			ucode -L "$LIB_DIR" -e "let c=require('adblock.common'), b=require('adblock.builder'); print(b.check_domain(c.load_settings(), '$dom').state);")
		if [ "$got_dns" != "$want_dns" ] || [ "$got_chk" != "$want_chk" ]; then
			echo "[FAIL] Parity mismatch for $dom: dns=$got_dns (want $want_dns), check_domain=$got_chk (want $want_chk)" >&2
			exit 1
		fi
	}
	check_live_parity "example.org"         "NXDOMAIN" "blocked"
	check_live_parity "other.example.org"   "NXDOMAIN" "blocked"
	check_live_parity "www.example.org"     "NOERROR"  "allowed"
	check_live_parity "cdn.www.example.org" "NOERROR"  "allowed"
	check_live_parity "yandex.ru"           "NOERROR"  "allowed"
	check_live_parity "ads.yandex.ru"       "NXDOMAIN" "blocked"
	check_live_parity "sub.ads.yandex.ru"   "NXDOMAIN" "blocked"
	check_live_parity "both.test"           "NXDOMAIN" "blocked"
	check_live_parity "doubleclick.net"     "NXDOMAIN" "blocked"

	kill "$PID_UP" "$PID_AB" 2>/dev/null || true
	wait "$PID_UP" "$PID_AB" 2>/dev/null || true
	echo "[PASS] Live dnsmasq + dig resolution matches check_domain across all 9 precedence cases"
else
	echo "[SKIP] dnsmasq or dig not installed"
fi

echo "[*] 9. Testing atomic mkdir apply mutex (blocks concurrent apply/async/pause + recovers stale lock)..."
sleep 30 &
PID_HOLDER=$!
trap 'kill "$PID_HOLDER" 2>/dev/null || true; rm -rf "$TMP_AB"' EXIT
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ucode -L "$LIB_DIR" -e "
let fs = require('fs'), common = require('adblock.common');
common.ensure_dirs();
let lock_dir = common.JOBS_DIR + '/apply.lock.d';
fs.mkdir(lock_dir);
fs.writefile(lock_dir + '/pid', '$PID_HOLDER\n');
if (!common.apply_lock_held()) { warn('apply_lock_held failed to detect live lock\n'); exit(1); }
if (common.try_lock_apply()) { warn('try_lock_apply succeeded despite live holder!\n'); exit(1); }
"
out_busy=$(ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" action '{"action":"apply"}' 2>&1 || true)
case "$out_busy" in
*job_already_running*) : ;;
*) echo "[FAIL] Async apply did not respect synchronous apply mutex: $out_busy" >&2; exit 1 ;;
esac
out_pbusy=$(ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" action '{"action":"pause","minutes":5}' 2>&1 || true)
case "$out_pbusy" in
*apply_busy*) : ;;
*) echo "[FAIL] Pause did not respect apply mutex: $out_pbusy" >&2; exit 1 ;;
esac
kill "$PID_HOLDER" 2>/dev/null || true
wait "$PID_HOLDER" 2>/dev/null || true
# Stale PID lock (dead holder) must be reclaimed cleanly
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ucode -L "$LIB_DIR" -e '
let fs = require("fs"), common = require("adblock.common");
if (!common.try_lock_apply()) { warn("try_lock_apply failed to reclaim stale PID lock\n"); exit(1); }
common.unlock_apply();
if (common.apply_lock_held()) { warn("apply_lock_held still true after unlock\n"); exit(1); }
print("[PASS] Atomic mkdir apply mutex & stale-lock recovery verified\n");
'

echo "[*] 10. Testing dnsmasq healthcheck fallback (primary PID + /proc/net socket :53 without dig/nslookup)..."
if pidof dnsmasq >/dev/null 2>&1; then
	ucode -L "$LIB_DIR" -e '
	let b = require("adblock.builder");
	if (!b.dns_port53_listening()) { warn("dns_port53_listening returned false while dnsmasq is running!\n"); exit(1); }
	if (!b.dnsmasq_is_alive()) { warn("dnsmasq_is_alive returned false while dnsmasq is running!\n"); exit(1); }
	print("[PASS] Primary PID + /proc/net socket :53 healthcheck verified\n");
	'
else
	echo "[SKIP] dnsmasq daemon not running in this environment"
fi

# Step 11 requires kernel nftables with inet NAT prerouting hook support (OpenWrt/QEMU).
# On hosts without nft_chain_nat (e.g. WSL2 5.10), the temporary probe table is cleaned up and step 11 is skipped.
nft_nat_hook_supported() {
	_probe_tbl="routex_ab_probe_$$"
	_probe_rc=0
	nft -f - >/dev/null 2>&1 <<EOF || _probe_rc=$?
add table inet $_probe_tbl
add chain inet $_probe_tbl prerouting { type nat hook prerouting priority dstnat; policy accept; }
EOF
	nft delete table inet "$_probe_tbl" >/dev/null 2>&1 || true
	[ "$_probe_rc" = 0 ]
}

echo "[*] 11. Live nftables integration test (DoT/hijack + IP bad4/keep4 + pause/resume)..."
if ! command -v nft >/dev/null 2>&1; then
	echo "[SKIP] nft not installed"
elif ! nft list tables >/dev/null 2>&1 || ! nft_nat_hook_supported; then
	echo "[SKIP] nftables inet NAT prerouting hook not supported by host kernel (e.g. WSL2); run inside OpenWrt/QEMU for full live nftables test"
else
	mkdir -p "$TMP_AB/data/ip"
	printf "198.51.100.10/32\n203.0.113.0/24\n" >"$TMP_AB/data/ip/et_spamhaus_block.txt"
	NFT_PFX="routex_ab_t$$"
	cleanup_nft_test() {
		nft delete table inet "${NFT_PFX}_dot" 2>/dev/null || true
		nft delete table inet "${NFT_PFX}_ip" 2>/dev/null || true
		nft delete table inet "${NFT_PFX}_free" 2>/dev/null || true
		rm -rf "$TMP_AB"
	}
	trap cleanup_nft_test EXIT

	ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" ROUTEX_ADBLOCK_NFT_PREFIX="$NFT_PFX" \
	ucode -L "$LIB_DIR" -e '
		let common = require("adblock.common"), net = require("adblock.network");
		let cfg = common.load_settings();
		cfg.enabled = true;
		cfg.dot_block = true;
		cfg.dns_hijack = true;
		cfg.tachyon_ips = [ "et_spamhaus_block" ];
		common.save_settings(cfg);
		let meta = common.load_meta();
		meta.ip_sources = { et_spamhaus_block: { count: 2, updated: time() } };
		common.save_meta(meta);

		let dr = net.sync_dot_block(cfg);
		if (!dr.ok || !dr.active || !net.get_dot_status().active) { warn("sync_dot_block failed: " + sprintf("%J", dr) + "\n"); exit(1); }

		let ir = net.sync_ip_block(cfg, false, null);
		if (!ir.ok || !ir.live || ir.count != 2 || !net.get_ip_status().live) { warn("sync_ip_block failed: " + sprintf("%J", ir) + "\n"); exit(1); }

		// Pause must flush chains (live=false) while keeping bad4 set loaded; resume restores instantly
		if (!net.pause_ip_block() || net.get_ip_status().live) { warn("pause_ip_block did not deactivate IP rules\n"); exit(1); }
		let rr = net.resume_ip_block(cfg);
		if (!rr.ok || !rr.live || !net.get_ip_status().live) { warn("resume_ip_block failed: " + sprintf("%J", rr) + "\n"); exit(1); }

		net.stop_dot_block();
		net.stop_ip_block();
		if (net.get_dot_status().active || net.get_ip_status().live) { warn("stop_*_block did not clean nftables\n"); exit(1); }
		print("[PASS] Live nftables DoT/DNS-hijack + IP bad4/keep4 + pause/resume verified\n");
	'
fi

echo "[*] 12. Full pause -> cron -> stash intact -> resume flow test..."
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ROUTEX_CRON_FILE="$TMP_AB/run/crontabs-pause" \
ucode -L "$LIB_DIR" -e '
	let fs = require("fs"), common = require("adblock.common"), builder = require("adblock.builder");
	common.ensure_dirs();
	let cfg = common.load_settings();
	cfg.enabled = true;
	cfg.auto_update = true;
	cfg.paused_until = time() + 600;
	common.save_settings(cfg);
	let stash = common.RUN_DIR + "/paused.conf";
	fs.writefile(stash, "local=/paused-flow.example/\n");
	let pause_line = "* * * * * " + common.BIN_PATH + " adblock_watchdog >/dev/null 2>&1 " + common.PAUSE_CRON_TAG;
	builder.update_cron_line(common.PAUSE_CRON_TAG, pause_line);
'
# Run daily cron while paused: must exit 0, keep paused.conf, keep paused_until in future, keep pause cron tag
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ROUTEX_CRON_FILE="$TMP_AB/run/crontabs-pause" \
	ucode -L "$LIB_DIR" "$LIB_DIR/adblock/adblock.uc" cron
ROUTEX_ADBLOCK_DATA_DIR="$TMP_AB/data" ROUTEX_ADBLOCK_RUN_DIR="$TMP_AB/run" \
ROUTEX_CRON_FILE="$TMP_AB/run/crontabs-pause" \
ucode -L "$LIB_DIR" -e '
	let fs = require("fs"), common = require("adblock.common");
	let cfg = common.load_settings();
	if (int(cfg.paused_until || 0) <= time()) { warn("cron corrupted paused_until!\n"); exit(1); }
	if (fs.stat(common.RUN_DIR + "/paused.conf") == null) { warn("cron deleted paused.conf!\n"); exit(1); }
	let cron_raw = fs.readfile(common.CRON_FILE) || "";
	if (index(cron_raw, common.PAUSE_CRON_TAG) < 0) { warn("cron removed pause watchdog tag!\n"); exit(1); }
	print("[PASS] Full pause -> cron -> stash & pause-cron preservation verified\n");
'

echo "[PASS] All RouteX Adblock tests succeeded!"
