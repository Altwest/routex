#!/bin/sh
# shellcheck shell=dash
# Isolated Legiz ruleset cache regression test:
# Verifies initial refresh, repeated refresh, corrupt/empty cache recovery,
# unreachable source preservation, no stale temp files, parallel refresh, and
# zero leakage from host /etc/routex/sing-box-variant.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

TMP=$(mktemp -d /tmp/routex-legiz-iso.XXXXXX)
trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP/uci_cfg" "$TMP/rulesets" "$TMP/subs" "$TMP/cache" "$TMP/mockbin" "$TMP/state"

cat >"$TMP/mockbin/df" <<'MOCK'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'tmpfs 65536 1024 64512 2%% /tmp\n'
MOCK
chmod +x "$TMP/mockbin/df"

cat >"$TMP/mockbin/sing-box" <<'MOCK'
#!/bin/sh
if [ "$1" = "rule-set" ] && [ "$2" = "decompile" ]; then
	src="$3"; out=""
	shift 3
	while [ $# -gt 0 ]; do
		if [ "$1" = "-o" ]; then out="$2"; shift 2; continue; fi
		shift
	done
	[ -s "$src" ] || exit 1
	head -c 3 "$src" | grep -q '^SRS$' || exit 1
	[ -n "$out" ] && printf '{"version":3,"rules":[]}\n' >"$out"
	exit 0
fi
exit 0
MOCK
chmod +x "$TMP/mockbin/sing-box"
ln -sf "$TMP/mockbin/sing-box" "$TMP/mockbin/tachyon-core"

cat >"$TMP/mockbin/curl" <<'MOCK'
#!/bin/sh
out=""; url=""; write_out=""
while [ $# -gt 0 ]; do
	case "$1" in
		--output|-o) out="$2"; shift 2 ;;
		--write-out|-w) write_out="$2"; shift 2 ;;
		--connect-timeout|--max-time|--max-filesize|--proxy|--noproxy) shift 2 ;;
		http://*|https://*) url="$1"; shift ;;
		*) shift ;;
	esac
done
state="$MOCK_LEGIZ_STATE"
if [ -f "$state/fail_all" ]; then
	[ -n "$write_out" ] && printf '000'
	exit 28
fi
ver="v1"
[ -f "$state/version" ] && ver=$(cat "$state/version")
printf 'SRS-%s-%s\n' "$ver" "$url" >"$out"
[ -n "$write_out" ] && printf '200'
exit 0
MOCK
chmod +x "$TMP/mockbin/curl"

cat >"$TMP/uci_cfg/routex" <<'UCIEOF'
config settings 'settings'
	option config_version '1.0.6'
	option dns_type 'udp'
	option dns_server '1.1.1.1'
	option bootstrap_dns_server '8.8.8.8'
	option dns_rewrite_ttl '60'
	option update_interval '1d'
	option service_listen_address '127.0.0.1'

config section 'main'
	option enabled '1'
	option action 'block'
	option community_lists_enabled '1'
	list community_lists 'legiz_ru_bundle'
	list community_lists 'legiz_rknasnblock'
UCIEOF

SB_VARIANT_STATE_FILE="$TMP/state/sing-box-variant" \
ROUTEX_UCI_CONFIG_DIR="$TMP/uci_cfg" \
	ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" generate-config \
	"$TMP/sb.json" "$TMP/rulesets" "$TMP/subs" "" "1" "1.14.0"

cat >"$TMP/check.uc" <<'UCEOF'
let fs = require("fs");
let cache = require("singbox.ruleset_cache");
let cfg = json(fs.readfile(getenv("MOCK_CFG")));
let state = getenv("MOCK_LEGIZ_STATE");
let cdir = getenv("ROUTEX_RULESET_CACHE_DIR");

function assert(c, m) { if (!c) { warn("ASSERTION FAILED: " + m + "\n"); exit(1); } }

let ev = [];
assert(cache.refresh(cfg, null, (e) => push(ev, e)) === true, "initial refresh failed");
assert(length(ev) == 0, "unexpected events on initial refresh");
cache.apply(cfg, "1.14.0");
let rkn = filter(cfg.route.rule_set || [], (r) => index(r.tag, "legiz_rknasnblock") >= 0)[0];
assert(rkn != null && rkn.initial_path != null && fs.stat(rkn.initial_path) != null, "rkn cached file missing");
let v1 = fs.readfile(rkn.initial_path);
assert(index(v1, "SRS-v1-") == 0, "expected v1 content");

ev = [];
assert(cache.refresh(cfg, null, (e) => push(ev, e)) === true, "repeated refresh failed");

fs.writefile(state + "/fail_all", "1");
fs.writefile(state + "/version", "v2");
ev = [];
assert(cache.refresh(cfg, null, (e) => push(ev, e)) === false, "unreachable must return false");
assert(fs.readfile(rkn.initial_path) == v1, "v1 must be preserved on failure");

fs.unlink(state + "/fail_all");
fs.writefile(rkn.initial_path, "CORRUPT_GARBAGE");
assert(cache.refresh(cfg, null, (e) => push(ev, e)) === true, "recovery over corrupt cache failed");
assert(index(fs.readfile(rkn.initial_path), "SRS-v2-") == 0, "corrupt cache not replaced with v2");

fs.writefile(rkn.initial_path, "");
assert(cache.refresh(cfg, null, (e) => push(ev, e)) === true, "recovery over empty cache failed");
assert(index(fs.readfile(rkn.initial_path), "SRS-v2-") == 0, "empty cache not replaced with v2");

let leftover = filter(fs.lsdir(cdir) || [], (n) => index(n, ".tmp") >= 0);
assert(length(leftover) == 0, "stale tmp files left in cache dir: " + sprintf("%J", leftover));

print("LEGIZ_ISO_OK\n");
UCEOF

PATH="$TMP/mockbin:$PATH" \
SB_VARIANT_STATE_FILE="$TMP/state/sing-box-variant" \
ROUTEX_UCI_CONFIG_DIR="$TMP/uci_cfg" \
ROUTEX_RULESET_CACHE_DIR="$TMP/cache" \
MOCK_CFG="$TMP/sb.json" \
MOCK_LEGIZ_STATE="$TMP/state" \
	ucode -L "$LIB_DIR" "$TMP/check.uc" | grep -q '^LEGIZ_ISO_OK$'

(PATH="$TMP/mockbin:$PATH" SB_VARIANT_STATE_FILE="$TMP/state/sing-box-variant" ROUTEX_UCI_CONFIG_DIR="$TMP/uci_cfg" ROUTEX_RULESET_CACHE_DIR="$TMP/cache" MOCK_CFG="$TMP/sb.json" MOCK_LEGIZ_STATE="$TMP/state" \
	ucode -L "$LIB_DIR" -e 'let fs=require("fs"), c=require("singbox.ruleset_cache"); exit(c.refresh(json(fs.readfile(getenv("MOCK_CFG")))) ? 0 : 1);') &
p1=$!
(PATH="$TMP/mockbin:$PATH" SB_VARIANT_STATE_FILE="$TMP/state/sing-box-variant" ROUTEX_UCI_CONFIG_DIR="$TMP/uci_cfg" ROUTEX_RULESET_CACHE_DIR="$TMP/cache" MOCK_CFG="$TMP/sb.json" MOCK_LEGIZ_STATE="$TMP/state" \
	ucode -L "$LIB_DIR" -e 'let fs=require("fs"), c=require("singbox.ruleset_cache"); exit(c.refresh(json(fs.readfile(getenv("MOCK_CFG")))) ? 0 : 1);') &
p2=$!
wait "$p1"
wait "$p2"

echo "[PASS] Legiz cache isolation & resilience verified"
