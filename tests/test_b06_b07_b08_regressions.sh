#!/bin/sh
# Regression tests for Deep Audit B-06 (corrupted community cache & atomic unique staging),
# B-07 (supported comma-space mode in community.uc), and B-08 (unknown community_url -> null/error).
set -eu

if ! command -v jq >/dev/null 2>&1; then
	echo "[SKIP] jq not installed (host-only JSON assertion dependency; not required by RouteX runtime)"
	exit 0
fi

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "ERROR: ucode is required" >&2
	exit 1
fi

TMPDIR="$(mktemp -d /tmp/routex-b06-b07-b08.XXXXXX)"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM
mkdir -p "$TMPDIR/cache" "$TMPDIR/norm"

# 1. B-06 & B-07: community.publish() cases
ucode -L "$LIB" -e '
let fs = require("fs");
let comm = require("routing.community");
let rule = require("config.rule");
function assert(cond, msg) { if (!cond) { warn("FAIL: ", msg, "\n"); exit(1); } }

let dir = "'"$TMPDIR"'/cache";
let norm = "'"$TMPDIR"'/norm/out.txt";
let inp = "'"$TMPDIR"'/in.txt";

// 1a. Missing cache + newlines, multiple spaces, blank lines, comments, duplicates (B-07 + B-06)
fs.writefile(inp, "\n# header comment\n198.51.100.0/24   203.0.113.0/24\n// slash comment\n198.51.100.0/24\n192.0.2.0/24 # inline comment\n\n");
let entry = { path: dir + "/c1.json", family: 4 };
assert(comm.publish(entry, inp, norm) === true, "missing cache publish failed");
let p1 = json(fs.readfile(entry.path));
assert(length(p1.rules[0].ip_cidr) == 3, "expected 3 unique CIDRs, got " + length(p1.rules[0].ip_cidr));

// 1b. Empty cache file -> recovers and writes valid JSON
let entry_empty = { path: dir + "/c_empty.json", family: 4 };
fs.writefile(entry_empty.path, "");
assert(comm.publish(entry_empty, inp, norm) === true, "empty cache publish failed");
assert(length(json(fs.readfile(entry_empty.path)).rules[0].ip_cidr) == 3, "empty cache recovery content mismatch");

// 1c. Corrupted old JSON cache -> recovers and replaces with valid JSON
let entry_corrupt = { path: dir + "/c_corrupt.json", family: 4 };
fs.writefile(entry_corrupt.path, "{corrupted_json!!!");
assert(comm.publish(entry_corrupt, inp, norm) === true, "corrupted cache publish must recover");
assert(length(json(fs.readfile(entry_corrupt.path)).rules[0].ip_cidr) == 3, "corrupted cache recovery content mismatch");

// 1d. Successful update merges previous valid entries
fs.writefile(inp, "198.18.0.0/15\n");
assert(comm.publish(entry, inp, norm) === true, "merge update failed");
let p2 = json(fs.readfile(entry.path));
assert(length(p2.rules[0].ip_cidr) == 4, "expected 4 merged CIDRs, got " + length(p2.rules[0].ip_cidr));

// 1e. Write error (unwritable normalized_path) -> preserves old cache & leaves no staging files
let before_err = fs.readfile(entry.path);
assert(comm.publish(entry, inp, "'"$TMPDIR"'/no_such_dir/norm.txt") === false, "write error must return false");
assert(fs.readfile(entry.path) == before_err, "old cache must be preserved on write error");

// 1f. Rename error (target is a directory) -> returns false & leaves no staging files
fs.mkdir(dir + "/target_is_dir", 448);
assert(comm.publish({ path: dir + "/target_is_dir", family: 4 }, inp, norm) === false, "rename error must return false");

// 1g. Symlink target refused
fs.symlink(dir + "/c1.json", dir + "/sym.json");
assert(comm.publish({ path: dir + "/sym.json", family: 4 }, inp, norm) === false, "symlink target must be refused");

// 1h. Domains + CIDRs with comma-space
let mixed_vals = rule.text_list_values("example.org   198.51.100.0/24\n# c\nfoo.bar, 2001:db8::/32\n", "comma-space");
assert(length(mixed_vals) == 4, "expected 4 mixed tokens, got " + length(mixed_vals));

// Ensure no leftover .new or .tmp.* files
for (let f in fs.lsdir(dir) || []) {
	assert(index(f, ".new") < 0 && index(f, ".tmp.") < 0, "leftover staging file found: " + f);
}
print("B06_B07_PUBLISH_AND_PARSING=PASS\n");
'

# 2. Parallel publish calls -> both succeed or fail cleanly without leaving staging files
printf '198.51.100.0/24\n' > "$TMPDIR/p1.txt"
printf '203.0.113.0/24\n' > "$TMPDIR/p2.txt"
ucode -L "$LIB" -e 'let c=require("routing.community"); exit(c.publish({path:"'"$TMPDIR"'/cache/par.json",family:4},"'"$TMPDIR"'/p1.txt","'"$TMPDIR"'/norm/p1.txt")?0:1);' &
PID1=$!
ucode -L "$LIB" -e 'let c=require("routing.community"); exit(c.publish({path:"'"$TMPDIR"'/cache/par.json",family:4},"'"$TMPDIR"'/p2.txt","'"$TMPDIR"'/norm/p2.txt")?0:1);' &
PID2=$!
wait "$PID1"
wait "$PID2"
jq -e '.version == 3 and (.rules[0].ip_cidr | length >= 1)' "$TMPDIR/cache/par.json" >/dev/null
if find "$TMPDIR/cache" -name '*.new' -o -name '*.tmp.*' | grep -q .; then
	echo "FAIL: leftover staging files after parallel publish" >&2
	exit 1
fi
echo "B06_PARALLEL_PUBLISH_CLEAN=PASS"

# 3. B-08: community_url() returns null on unknown/malicious names and preserves valid/Legiz URLs
ucode -L "$LIB" -e '
let rs = require("singbox.rulesets");
function assert(cond, msg) { if (!cond) { warn("FAIL: ", msg, "\n"); exit(1); } }

for (let bad in ["", "unknown_list", "../evil", "main;id"]) {
	assert(rs.community_url(bad) == null, "community_url must return null for: " + bad);
}
for (let good in ["russia_inside", "youtube", "legiz_ru_bundle", "legiz_no_russia_hosts", "legiz_rknasnblock", "legiz_discord_voice"]) {
	let u = rs.community_url(good);
	assert(type(u) == "string" && substr(u, 0, 8) == "https://", "valid community_url missing for: " + good);
}
print("B08_COMMUNITY_URL_API=PASS\n");
'

# CLI check for unknown community list (must exit non-zero with clear error)
for bad in "" "unknown_list" "../evil" "main;id"; do
	if ucode -L "$LIB" "$LIB/singbox/rulesets.uc" community-url "$bad" >"$TMPDIR/cli.out" 2>"$TMPDIR/cli.err"; then
		echo "FAIL: CLI community-url should fail for: $bad" >&2
		exit 1
	fi
	grep -qi "unknown community list" "$TMPDIR/cli.err"
done
ucode -L "$LIB" "$LIB/singbox/rulesets.uc" community-url legiz_ru_bundle | grep -q '^https://.*ru-bundle\.srs$'
echo "B08_COMMUNITY_URL_CLI=PASS"
echo "ALL_B06_B07_B08_REGRESSION_TESTS=PASS"
