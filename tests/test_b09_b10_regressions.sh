#!/bin/sh
# Regression tests for Deep Audit B-09 (atomic paired custom ruleset publication with rollback)
# and B-10 (stream_load.sh --flush safety on empty / comments-only / fully corrupt files).
set -eu

if ! command -v jq >/dev/null 2>&1; then
	echo "[SKIP] jq not installed (host-only JSON assertion dependency; not required by RouteX runtime)"
	exit 0
fi

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT/routex/files/usr/lib/routex"
LOADER="$LIB/nft/stream_load.sh"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode is required" >&2
	exit 1
fi

TMPDIR="$(mktemp -d /tmp/routex-b09-b10.XXXXXX)"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM
mkdir -p "$TMPDIR/rs" "$TMPDIR/mockbin" "$TMPDIR/state/sets"

# ------------------------------------------------------------------------------
# Part 1: B-09 (atomic paired publication + rollback + symlink + parallel + no temps)
# ------------------------------------------------------------------------------
ucode -L "$LIB" -e '
let fs = require("fs");
let cr = require("routing.custom_rulesets");
function assert(cond, msg) { if (!cond) { warn("FAIL: ", msg, "\n"); exit(1); } }

let dir = "'"$TMPDIR"'/rs";
let dom = dir + "/s1-custom-domains-ruleset.json";
let sub = dir + "/s1-custom-subnets-ruleset.json";

// 1a. Missing old files -> successful pair publish
let p1 = cr.publish_ruleset_pair([
	{ rules: [{ domain_suffix: ["v1.example.org"] }], path: dom },
	{ rules: [{ ip_cidr: ["198.51.100.0/24"] }], path: sub }
], "");
assert(p1.ok === true && p1.published === true && p1.kept_previous === false, "1a initial pair publish failed");
assert(index(fs.readfile(dom), "v1.example.org") >= 0 && index(fs.readfile(sub), "198.51.100.0/24") >= 0, "1a content mismatch");

// 1b. Only domains (include_subnets=false)
let dom_only = dir + "/s_dom-custom-domains-ruleset.json";
let p_dom = cr.publish_ruleset_pair([{ rules: [{ domain_suffix: ["only.example.org"] }], path: dom_only }], "");
assert(p_dom.ok === true && index(fs.readfile(dom_only), "only.example.org") >= 0, "1b domains-only failed");

// 1c. Only subnets
let sub_only = dir + "/s_sub-custom-subnets-ruleset.json";
let p_sub = cr.publish_ruleset_pair([{ rules: [{ ip_cidr: ["203.0.113.0/24"] }], path: sub_only }], "");
assert(p_sub.ok === true && index(fs.readfile(sub_only), "203.0.113.0/24") >= 0, "1c subnets-only failed");

// 1d. Write failure on domains (symlink target) -> neither file changed
let sym_dom = dir + "/sym-dom.json";
fs.symlink(dom, sym_dom);
let sub_before = fs.readfile(sub);
let p_wd = cr.publish_ruleset_pair([
	{ rules: [{ domain_suffix: ["bad.example.org"] }], path: sym_dom },
	{ rules: [{ ip_cidr: ["192.0.2.0/24"] }], path: sub }
], "");
assert(p_wd.ok === false && p_wd.kept_previous === true, "1d domains symlink must fail");
assert(fs.readfile(sub) == sub_before, "1d subnets must remain untouched");

// 1e. Write failure on subnets (symlink target) -> domains must remain untouched
let sym_sub = dir + "/sym-sub.json";
fs.symlink(sub, sym_sub);
let dom_before = fs.readfile(dom);
let p_ws = cr.publish_ruleset_pair([
	{ rules: [{ domain_suffix: ["should-not-write.example.org"] }], path: dom },
	{ rules: [{ ip_cidr: ["192.0.2.0/24"] }], path: sym_sub }
], "");
assert(p_ws.ok === false && p_ws.kept_previous === true, "1e subnets symlink must fail");
assert(fs.readfile(dom) == dom_before, "1e domains must remain untouched");

// 1f. Rename failure on domains (target is a directory) -> subnets untouched
let dir_dom = dir + "/dir_dom";
fs.mkdir(dir_dom, 448);
let p_rd = cr.publish_ruleset_pair([
	{ rules: [{ domain_suffix: ["x.example.org"] }], path: dir_dom },
	{ rules: [{ ip_cidr: ["192.0.2.0/24"] }], path: sub }
], "");
assert(p_rd.ok === false && p_rd.kept_previous === true, "1f rename domains dir must fail");
assert(fs.readfile(sub) == sub_before, "1f subnets must remain untouched");

// 1g. Rename failure on subnets (target is a directory) -> ALREADY renamed domains MUST ROLL BACK!
let dir_sub = dir + "/dir_sub";
fs.mkdir(dir_sub, 448);
let p_rs = cr.publish_ruleset_pair([
	{ rules: [{ domain_suffix: ["rolled-back.example.org"] }], path: dom },
	{ rules: [{ ip_cidr: ["192.0.2.0/24"] }], path: dir_sub }
], "");
assert(p_rs.ok === false && p_rs.published === false && p_rs.kept_previous === true && p_rs.reason == "rename_failed", "1g rename subnets must fail");
assert(fs.readfile(dom) == dom_before, "1g domains MUST roll back to v1 on subnets rename failure");

// 1h. Rollback when old domains did NOT exist (must unlink newly created domains on subnets rename failure)
let fresh_dom = dir + "/fresh-dom.json";
let p_fresh = cr.publish_ruleset_pair([
	{ rules: [{ domain_suffix: ["temp.example.org"] }], path: fresh_dom },
	{ rules: [{ ip_cidr: ["192.0.2.0/24"] }], path: dir_sub }
], "");
assert(p_fresh.ok === false && fs.lstat(fresh_dom) == null, "1h fresh domains must be unlinked on pair rollback");

// 1i. Zero leftover .tmp.* or .bak.* files
for (let f in fs.lsdir(dir) || []) {
	assert(index(f, ".tmp.") < 0 && index(f, ".bak.") < 0, "leftover temp/backup file: " + f);
}
print("B09_PAIR_ATOMIC_AND_ROLLBACK=PASS\n");
'

# 1j. Parallel pair publications
ucode -L "$LIB" -e 'let c=require("routing.custom_rulesets"); exit(c.publish_ruleset_pair([{rules:[{domain_suffix:["p1.example.org"]}],path:"'"$TMPDIR"'/rs/par-d.json"},{rules:[{ip_cidr:["198.51.100.0/24"]}],path:"'"$TMPDIR"'/rs/par-s.json"}],"") .ok ? 0 : 1);' &
P1=$!
ucode -L "$LIB" -e 'let c=require("routing.custom_rulesets"); exit(c.publish_ruleset_pair([{rules:[{domain_suffix:["p2.example.org"]}],path:"'"$TMPDIR"'/rs/par-d.json"},{rules:[{ip_cidr:["203.0.113.0/24"]}],path:"'"$TMPDIR"'/rs/par-s.json"}],"") .ok ? 0 : 1);' &
P2=$!
wait "$P1"
wait "$P2"
jq -e '.version == 3' "$TMPDIR/rs/par-d.json" >/dev/null
jq -e '.version == 3' "$TMPDIR/rs/par-s.json" >/dev/null
if find "$TMPDIR/rs" -name '*.tmp.*' -o -name '*.bak.*' | grep -q .; then
	echo "FAIL: leftover temp/backup files after parallel pair publish" >&2
	exit 1
fi
echo "B09_PARALLEL_PAIR_PUBLISH=PASS"

# ------------------------------------------------------------------------------
# Part 2: B-10 (stream_load.sh --flush safety + partial warnings + rollback)
# ------------------------------------------------------------------------------
cat > "$TMPDIR/mockbin/nft" <<'EOF'
#!/bin/sh
state="$MOCK_NFT_STATE"
[ "$1" = "-f" ] && [ "$2" = "-" ] || exit 99
tx="$state/tx.$$"
cat > "$tx"
if [ -f "$state/fail_next" ]; then
	rm -f "$tx"
	exit 1
fi
if [ ! -s "$tx" ]; then
	rm -f "$tx"
	exit 0
fi
awk -v sdir="$state/sets" '
	/^flush set inet / { key = $4 "_" $5; flushed[key] = 1; delete elems[key]; next }
	/^add element inet / {
		key = $4 "_" $5
		l = index($0, "{"); r = index($0, "}")
		if (l > 0 && r > l) {
			n = split(substr($0, l + 1, r - l - 1), arr, ",")
			for (i = 1; i <= n; i++) {
				gsub(/^[ \t]+|[ \t]+$/, "", arr[i])
				if (arr[i] != "") elems[key, arr[i]] = 1
			}
			touched[key] = 1
		}
	}
	END {
		for (k in flushed) { f = sdir "/" k; printf "" > f; close(f) }
		for (k in touched) {
			f = sdir "/" k
			for (ke in elems) {
				split(ke, p, SUBSEP)
				if (p[1] == k) print p[2] >> f
			}
			close(f)
		}
	}
' "$tx"
rm -f "$tx"
exit 0
EOF
chmod +x "$TMPDIR/mockbin/nft"
export PATH="$TMPDIR/mockbin:$PATH"
export MOCK_NFT_STATE="$TMPDIR/state"

# Seed valid IPv4 & IPv6 sets first
printf '198.51.100.0/24\n' > "$TMPDIR/good_v4.lst"
printf '2001:db8:1::/48\n' > "$TMPDIR/good_v6.lst"
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMPDIR/good_v4.lst" 1000 --flush
sh "$LOADER" load 6 RouteXTable routex_subnets6 "$TMPDIR/good_v6.lst" 1000 --flush
grep -qx '198.51.100.0/24' "$TMPDIR/state/sets/RouteXTable_routex_subnets"
grep -qx '2001:db8:1::/48' "$TMPDIR/state/sets/RouteXTable_routex_subnets6"

# 2a. Empty file with --flush -> non-zero, NO flush, old set preserved
: > "$TMPDIR/empty.lst"
if sh "$LOADER" load 4 RouteXTable routex_subnets "$TMPDIR/empty.lst" 1000 --flush 2>"$TMPDIR/err.log"; then
	echo "FAIL: empty file with --flush must fail" >&2
	exit 1
fi
grep -qx '198.51.100.0/24' "$TMPDIR/state/sets/RouteXTable_routex_subnets"

# 2b. Comments-only file with --flush -> non-zero, NO flush, old set preserved
printf '# only comments\n// another comment\n   \n' > "$TMPDIR/comments.lst"
if sh "$LOADER" load 4 RouteXTable routex_subnets "$TMPDIR/comments.lst" 1000 --flush 2>"$TMPDIR/err.log"; then
	echo "FAIL: comments-only file with --flush must fail" >&2
	exit 1
fi
grep -qx '198.51.100.0/24' "$TMPDIR/state/sets/RouteXTable_routex_subnets"

# 2c. Corrupt IPv4-only file with --flush -> non-zero, NO flush, old set preserved
printf '999.999.999.999/24\n1.2.3.4/33\nnot-an-ip\n' > "$TMPDIR/corrupt_v4.lst"
if sh "$LOADER" load 4 RouteXTable routex_subnets "$TMPDIR/corrupt_v4.lst" 1000 --flush 2>"$TMPDIR/err.log"; then
	echo "FAIL: corrupt IPv4 file with --flush must fail" >&2
	exit 1
fi
grep -qx '198.51.100.0/24' "$TMPDIR/state/sets/RouteXTable_routex_subnets"

# 2d. Corrupt IPv6-only file with --flush -> non-zero, NO flush, old set preserved
printf '2001:db8::/129\n2001:db8:::1/64\nnot-ipv6\n' > "$TMPDIR/corrupt_v6.lst"
if sh "$LOADER" load 6 RouteXTable routex_subnets6 "$TMPDIR/corrupt_v6.lst" 1000 --flush 2>"$TMPDIR/err.log"; then
	echo "FAIL: corrupt IPv6 file with --flush must fail" >&2
	exit 1
fi
grep -qx '2001:db8:1::/48' "$TMPDIR/state/sets/RouteXTable_routex_subnets6"

# 2e. Partially corrupt file -> loads valid entries, reports skipped count to stderr, exit 0
printf '203.0.113.0/24\n999.1.2.3/24\nbad-line\n' > "$TMPDIR/partial_v4.lst"
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMPDIR/partial_v4.lst" 1000 --flush 2>"$TMPDIR/partial.err"
grep -qx '203.0.113.0/24' "$TMPDIR/state/sets/RouteXTable_routex_subnets"
grep -q 'skipped 2 invalid CIDR' "$TMPDIR/partial.err"

# 2f. nft error after flush -> non-zero, rollback preserves previous set
touch "$TMPDIR/state/fail_next"
if sh "$LOADER" load 4 RouteXTable routex_subnets "$TMPDIR/good_v4.lst" 1000 --flush 2>"$TMPDIR/err.log"; then
	echo "FAIL: nft failure must return non-zero" >&2
	exit 1
fi
rm -f "$TMPDIR/state/fail_next"
grep -qx '203.0.113.0/24' "$TMPDIR/state/sets/RouteXTable_routex_subnets"

echo "B10_STREAM_LOAD_FLUSH_SAFETY=PASS"
echo "ALL_B09_B10_REGRESSION_TESTS=PASS"
