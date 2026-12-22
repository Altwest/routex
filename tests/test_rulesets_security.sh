#!/bin/sh
# Negative security test suite for RouteX rulesets, custom_rulesets,
# streaming nftables loader, UCI section validation, and secret redaction.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LIB_DIR="$ROOT_DIR/routex/files/usr/lib/routex"
LOADER="$LIB_DIR/nft/stream_load.sh"
TMP=$(mktemp -d /tmp/routex-sec-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT INT TERM

mkdir -p "$TMP/rulesets" "$TMP/mockbin" "$TMP/state"

# Mock nft that records invocations and refuses non-stdin calls
cat >"$TMP/mockbin/nft" <<'EOF'
#!/bin/sh
[ "$1" = "-f" ] && [ "$2" = "-" ] || exit 99
cat >"$MOCK_SEC_STATE/last.nft"
exit 0
EOF
chmod +x "$TMP/mockbin/nft"

# Mock sing-box that rejects invalid regex "[" in rule-set match
cat >"$TMP/mockbin/sing-box" <<'EOF'
#!/bin/sh
if [ "$1" = "rule-set" ] && [ "$2" = "match" ]; then
	shift 2
	[ "$1" = "-f" ] && shift 2
	if grep -q '\[broken-regex' "$1"; then
		exit 1
	fi
	exit 0
fi
exit 0
EOF
chmod +x "$TMP/mockbin/sing-box"

export PATH="$TMP/mockbin:$PATH"
export MOCK_SEC_STATE="$TMP/state"
export TMP_SEC="$TMP"

echo "[*] 1. Testing URL validation, secret redaction, parser hardening, symlink protection, and section injection..."
cat >"$TMP/test_sec.uc" <<'EOF'
let fs = require("fs");
let custom_rs = require("routing.custom_rulesets");
let rule = require("config.rule");
let cache = require("singbox.ruleset_cache");

function assert(cond, msg) {
	if (!cond) {
		warn("SECURITY ASSERTION FAILED: " + msg + "\n");
		exit(1);
	}
}

let tmp = getenv("TMP_SEC");
let rs_dir = tmp + "/rulesets";

// 1a. Dangerous URL schemes & control characters rejected
for (let bad in [
	"",
	"   ",
	"file:///etc/passwd",
	"ftp://example.org/list.srs",
	"ssh://root@example.org/list.srs",
	"javascript:alert(1)",
	"data:text/plain,example.org",
	"https://example.org/a.srs\nhttps://evil.org/b.srs",
	"https://example.org/a.srs\r\nX-Injected: 1",
	"https://example.org/has space.srs",
	"https://example.org/ctrl\x07.srs"
]) {
	assert(custom_rs.url_is_valid(bad) === false, "Dangerous URL must be rejected: " + sprintf("%J", bad));
}

// 1b. Secret redaction in URLs & logs (credentials, query tokens, fragments never leaked)
let secret_url = "https://admin:SUPER_SECRET_PASS_99@panel.example.org/sub/list.txt?token=SECRET_TOKEN_777&auth=BEARER_888#frag_secret";
let redacted = custom_rs.redact_url(secret_url);
assert(index(redacted, "SUPER_SECRET_PASS_99") < 0, "Password leaked in redact_url: " + redacted);
assert(index(redacted, "SECRET_TOKEN_777") < 0, "Query token leaked in redact_url: " + redacted);
assert(index(redacted, "BEARER_888") < 0, "Auth param leaked in redact_url: " + redacted);
assert(index(redacted, "frag_secret") < 0, "Fragment leaked in redact_url: " + redacted);

let logs = [];
custom_rs.import_for_section("sec_log", [ secret_url ], {
	ruleset_folder: rs_dir,
	include_subnets: true,
	log_fn: (msg) => push(logs, msg),
	download_fn: () => false
});
let all_logs = join("\n", logs);
assert(index(all_logs, "SUPER_SECRET_PASS_99") < 0 && index(all_logs, "SECRET_TOKEN_777") < 0, "Secret leaked into import logs");

// 1c. Symlink traversal refusal (raw input symlink AND target output symlink)
fs.writefile(tmp + "/real.txt", "safe.example.org\n");
system("ln -sf " + tmp + "/real.txt " + tmp + "/sym_in.txt");
let sym_in = custom_rs.parse_raw_file(tmp + "/sym_in.txt", "https://example.org/a.txt", "");
assert(sym_in.ok === false, "Symlink input file must be rejected");

fs.writefile(tmp + "/victim.txt", "DO_NOT_OVERWRITE");
system("ln -sf " + tmp + "/victim.txt " + rs_dir + "/sym_target.json");
let sym_out = custom_rs.write_atomic_ruleset([{ domain: ["a.example"] }], rs_dir + "/sym_target.json", "");
assert(sym_out.ok === false && sym_out.reason == "symlink_target_refused", "Symlink output target must be refused");
assert(fs.readfile(tmp + "/victim.txt") == "DO_NOT_OVERWRITE", "Symlink victim file was modified!");

// 1d. Atomic file permissions (0600) & no execution of shell script payloads
let pwn_marker = tmp + "/pwned_exec";
let res_exec = custom_rs.import_for_section("sec_exec", ["https://example.org/script.txt"], {
	ruleset_folder: rs_dir,
	include_subnets: true,
	download_fn: (u, d) => fs.writefile(d, "#!/bin/sh\ntouch " + pwn_marker + "\nsafe.example.org\n") != null
});
assert(res_exec.ok === true, "Script-like plain file should parse safe domains only");
assert(fs.stat(pwn_marker) == null, "Downloaded content must NEVER be executed!");
let st = fs.lstat(rs_dir + "/sec_exec-custom-domains-ruleset.json");
assert(st != null && (st.mode & 511) == 384, "Published ruleset file must have 0600 permissions, got: " + sprintf("%o", st ? st.mode : 0));

// 1e. Deeply nested logical JSON (DoS protection) + unsupported rule stripping + control char stripping
let deep = { domain: ["leaf.example.org"] };
for (let i = 0; i < 40; i++)
	deep = { type: "logical", mode: "or", rules: [ deep ] };
let hostile_json = {
	version: 3,
	rules: [
		deep,
		{ invert: true, domain: ["inv.example.org"] },
		{ type: "logical", mode: "and", rules: [{ domain: ["and.example.org"] }] },
		{ process_name: ["sh"], domain: ["proc.example.org"] },
		{ source_ip_cidr: ["192.168.1.0/24"], domain: ["src.example.org"] },
		{ domain: ["good.example.org", "bad\x00ctrl.example.org", "bad\nline.example.org"], ip_cidr: ["198.51.100.0/24", "198.51.100.0/24", "999.999.999.999/24"] }
	]
};
let split_res = custom_rs.extract_split(hostile_json, true);
let dom_s = sprintf("%J", split_res.domain_rules);
let sub_s = sprintf("%J", split_res.subnet_rules);
assert(index(dom_s, "good.example.org") >= 0, "valid domain missing");
for (let bad in ["leaf.example.org", "inv.example.org", "and.example.org", "proc.example.org", "src.example.org", "bad"])
	assert(index(dom_s, bad) < 0, "hostile/deep rule leaked: " + bad);
assert(length(split_res.subnet_rules) == 1 && length(split_res.subnet_rules[0].ip_cidr) == 1, "duplicate/invalid CIDRs not stripped");

// 1f. HTML with UTF-8 BOM & HTTP 200 rejected; broken regex rejected by sing-box rule-set match
let bom_html = "\xef\xbb\xbf<!DOCTYPE html><html><body>Error</body></html>";
assert(custom_rs.parse_plain_to_ruleset(bom_html).ok === false, "BOM HTML must be rejected");
let bad_re = custom_rs.write_atomic_ruleset([{ domain_regex: ["[broken-regex"] }], rs_dir + "/bad_re.json", "sing-box");
assert(bad_re.ok === false, "Broken regex must be rejected by sing-box match");
assert(fs.stat(rs_dir + "/bad_re.json") == null, "Rejected ruleset must not be published");

// 1g. Section name injection rejected in both custom_rulesets and switch_regional_community_list
for (let bad_sec in ["../evil", "main;id", "sec/sub", "sec name", "$(id)"]) {
	assert(custom_rs.import_for_section(bad_sec, ["https://example.org/a.txt"], { ruleset_folder: rs_dir }).ok === false, "Bad section name must be rejected: " + bad_sec);
	assert(rule.switch_regional_community_list(bad_sec, "legiz_ru_bundle", "routex").ok === false, "Bad section name in switch_regional must be rejected: " + bad_sec);
}

// 1h. ruleset_cache.uc notify_failure redacts URLs with credentials/queries
let cache_events = [];
cache.refresh({ route: { rule_set: [{ type: "remote", tag: "https://user:PASS_SECRET@host/x?tok=1", url: "file:///etc/passwd", http_client: {} }] } }, null, (e) => push(cache_events, e));
assert(length(cache_events) == 1 && index(cache_events[0].tag, "PASS_SECRET") < 0, "ruleset_cache leaked credential in tag");

print("SECURITY_UCODE_OK\n");
EOF
ucode -L "$LIB_DIR" "$TMP/test_sec.uc" | grep -q '^SECURITY_UCODE_OK$'
echo "[PASS] URL, secret redaction, parser hardening, symlink refusal, 0600 perms, and section injection checks passed"

echo "[*] 2. Testing nftables streaming loader against shell/nft injection & symlink traversal..."
PWN_NFT="$TMP/pwn_nft"
cat >"$TMP/hostile_cidrs.lst" <<EOF
198.51.100.0/24
1.1.1.1 }; delete table inet RouteXTable; #
\$(touch $PWN_NFT)
\`touch $PWN_NFT\`
1.2.3.4; touch $PWN_NFT
2001:db8::/48
2001:db8::1 }; flush ruleset; #
EOF

# Reject shell injection in table / set / mirror identifiers
# shellcheck disable=SC2016
for bad_ident in "RouteXTable;touch $PWN_NFT" 'tbl$(id)' 'tbl`id`' "../etc" "bad space"; do
	if sh "$LOADER" load 4 "$bad_ident" routex_subnets "$TMP/hostile_cidrs.lst" 1000 >/dev/null 2>&1; then
		echo "[FAIL] stream_load.sh accepted hostile table name: $bad_ident" >&2
		exit 1
	fi
	if sh "$LOADER" load 4 RouteXTable "$bad_ident" "$TMP/hostile_cidrs.lst" 1000 >/dev/null 2>&1; then
		echo "[FAIL] stream_load.sh accepted hostile set name: $bad_ident" >&2
		exit 1
	fi
done

# Reject symlink input file
ln -sf "$TMP/hostile_cidrs.lst" "$TMP/sym_cidrs.lst"
if sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/sym_cidrs.lst" 1000 >/dev/null 2>&1; then
	echo "[FAIL] stream_load.sh accepted symlink input file" >&2
	exit 1
fi

# Hostile CIDR file must ONLY emit the 1 valid IPv4 CIDR and NEVER execute anything
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/hostile_cidrs.lst" 1000
[ ! -e "$PWN_NFT" ] || { echo "[FAIL] Shell injection executed!" >&2; exit 1; }
grep -qx 'add element inet RouteXTable routex_subnets { 198.51.100.0/24 }' "$TMP/state/last.nft" || {
	echo "[FAIL] Unexpected nft output from hostile_cidrs.lst: $(cat "$TMP/state/last.nft")" >&2
	exit 1
}

sh "$LOADER" load 6 RouteXTable routex_subnets6 "$TMP/hostile_cidrs.lst" 1000
grep -qx 'add element inet RouteXTable routex_subnets6 { 2001:db8::/48 }' "$TMP/state/last.nft" || {
	echo "[FAIL] Unexpected IPv6 nft output from hostile_cidrs.lst" >&2
	exit 1
}

echo "[PASS] nftables streaming loader injection & symlink security checks passed"
echo "[PASS] All RouteX rulesets security tests passed"
