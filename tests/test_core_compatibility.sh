#!/bin/sh
# RouteX 3.2.22 core compatibility matrix test suite.
# Tests sing-box (stable, tiny, extended, extended-compressed) and tachyon-core
# inside an isolated OpenWrt environment (/opt/routex-test).
set -eu

# Environment variables:
#   ROUTEX_LIB        - path to RouteX ucode library (default: <repo>/routex/files/usr/lib/routex if present, else /usr/lib/routex)
#   ROUTEX_CORES_DIR  - directory with core binaries (stable, tiny, extended, extended-compressed, tachyon-core)
#   ROUTEX_TEST_BASE  - base workspace under /opt/routex-test or /opt/routex-openwrt
#   ROUTEX_RUNS_DIR   - output directory for per-core logs and matrix.tsv
# Expected exit codes: 0 when all 5 cores pass; 1 on missing tools or compatibility failure.
SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
BASE_DIR="${ROUTEX_TEST_BASE:-/opt/routex-test}"
CORES_DIR="${ROUTEX_CORES_DIR:-$BASE_DIR/cores}"
RUNS_DIR="${ROUTEX_RUNS_DIR:-$BASE_DIR/runs}"
if [ -n "${ROUTEX_LIB:-}" ]; then
  LIB_DIR="$ROUTEX_LIB"
elif [ -d "$REPO_ROOT/routex/files/usr/lib/routex" ]; then
  LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
else
  LIB_DIR="/usr/lib/routex"
fi

TMP_STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/routex-core-compat-state.XXXXXX")"
# shellcheck disable=SC2317
cleanup_tmp_state() {
  rm -rf "$TMP_STATE_DIR"
}
trap cleanup_tmp_state EXIT INT TERM

mkdir -p "$RUNS_DIR"

if ! command -v ucode >/dev/null 2>&1; then
  echo "ERROR: ucode is required (run inside OpenWrt routex-test environment)" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required" >&2
  exit 1
fi

# Verify BASE_DIR is under /opt/routex-test or /opt/routex-openwrt
RESOLVED_BASE="$(realpath "$BASE_DIR" 2>/dev/null || printf '%s' "$BASE_DIR")"
case "$RESOLVED_BASE" in
  /opt/routex-test|/opt/routex-test/*|/opt/routex-openwrt|/opt/routex-openwrt/*) ;;
  *)
    echo "ERROR: ROUTEX_TEST_BASE must be inside /opt/routex-test or /opt/routex-openwrt (got: $RESOLVED_BASE)" >&2
    exit 1
    ;;
esac

# Prepare shared local mock rule-set fixtures (no real user subscriptions or secrets)
FIXTURES_DIR="$BASE_DIR/fixtures"
mkdir -p "$FIXTURES_DIR"

cat > "$FIXTURES_DIR/custom.json" <<'EOF'
{
  "version": 2,
  "rules": [
    {
      "domain": ["exact.test.invalid"],
      "domain_suffix": ["suffix.test.invalid"],
      "domain_keyword": ["kwtest"],
      "domain_regex": ["^re[0-9]+\\.test\\.invalid$"],
      "ip_cidr": ["198.51.100.0/24", "2001:db8:10::/48"]
    }
  ]
}
EOF

cat > "$FIXTURES_DIR/custom.txt" <<'EOF'
# Custom plain-text mixed rule-set fixture
full:full.test.invalid
domain:dom.test.invalid
keyword:kwplain
regex:^media[0-9]+\.test\.invalid$
regexp:^edge-.*\.test\.invalid$
203.0.113.0/24
2001:db8:20::/48
EOF

cat > "$FIXTURES_DIR/custom.lst" <<'EOF'
domain:lst.test.invalid
192.0.2.0/24
EOF

# Create a valid minimal binary .srs using extended sing-box (or stable) if available
SRS_COMPILER=""
for cand in "$CORES_DIR/extended/sing-box" "$CORES_DIR/stable/sing-box"; do
  if [ -x "$cand" ]; then
    SRS_COMPILER="$cand"
    break
  fi
done
if [ -n "$SRS_COMPILER" ]; then
  "$SRS_COMPILER" rule-set compile -o "$FIXTURES_DIR/custom.srs" "$FIXTURES_DIR/custom.json" >/dev/null 2>&1 || true
fi

# Create stateful mock nft wrapper in $BASE_DIR/mockbin (no kernel nft_tables required in WSL2)
MOCKBIN="$BASE_DIR/mockbin"
mkdir -p "$MOCKBIN"
cat > "$MOCKBIN/nft" <<'EOF'
#!/bin/sh
set -eu
LOG="${ROUTEX_MOCK_NFT_LOG:-/opt/routex-test/runs/nft-mock.log}"
if [ "${1:-}" = "-f" ] && [ "${2:-}" = "-" ]; then
  {
    echo "=== NFT_BATCH_BEGIN ==="
    cat
    echo "=== NFT_BATCH_END ==="
  } >> "$LOG"
  exit 0
fi
echo "UNEXPECTED_NFT_ARGV: $*" >> "$LOG"
exit 2
EOF
chmod +x "$MOCKBIN/nft"

# Create IPv4 + IPv6 CIDR fixture files for nft streaming test
CIDR4_FILE="$FIXTURES_DIR/cidrs_v4.txt"
CIDR6_FILE="$FIXTURES_DIR/cidrs_v6.txt"
awk 'BEGIN { for (i = 0; i < 1200; i++) printf "198.18.%d.%d/32\n", int(i / 256), i % 256 }' > "$CIDR4_FILE"
awk 'BEGIN { for (i = 1; i <= 250; i++) printf "2001:db8:%x::/48\n", i }' > "$CIDR6_FILE"

# Probe a single capability by running `<core> check -c <probe.json>`
probe_feature() {
  core_bin="$1"
  probe_json="$2"
  probe_log="$3"
  if "$core_bin" check -c "$probe_json" >"$probe_log" 2>&1; then
    echo "yes"
  else
    echo "no"
  fi
}

# Generate a RouteX sing-box config from a UCI fixture via generator.uc
generate_fixture_cfg() {
  fixture_json="$1"
  out_cfg="$2"
  supports_xhttp="$3"
  core_ver="$4"
  variant_marker="$5"
  log_file="$6"

  variant_file="$TMP_STATE_DIR/sing-box-variant"
  printf '%s\n' "$variant_marker" > "$variant_file"
  if ROUTEX_LIB="$LIB_DIR" \
     SB_VARIANT_STATE_FILE="$variant_file" \
     ROUTEX_MOCK_CUSTOM_DIR="$FIXTURES_DIR" \
     ucode -L "$LIB_DIR" "$LIB_DIR/singbox/generator.uc" \
       generate-config-fixture "$fixture_json" "$out_cfg" "127.0.0.1" "0" "$supports_xhttp" "" "$core_ver" \
       >"$log_file" 2>&1; then
    return 0
  else
    return 1
  fi
}

# Build standard JSON fixtures for scenarios 1..10
write_uci_fixtures() {
  fdir="$1"
  mkdir -p "$fdir"

  # Scenario 1: standard profile (VLESS Reality, TProxy, detour)
  cat > "$fdir/01_standard.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "dns_rewrite_ttl": "60",
    "update_interval": "1d",
    "log_level": "warn",
    "source_network_interfaces": ["br-lan"],
    "enable_output_network_interface": "0",
    "ipv6_enabled": "0",
    "block_leaks": "0",
    "monolithic_config": "0",
    "exclude_ntp": "0",
    "quic_disable": "0",
    "yacd": "0",
    "exclude_from_ip_enabled": "0",
    "mixed_inbound_enabled": "0"
  },
  "section": [
    {
      ".name": "main",
      "enabled": "1",
      "action": "proxy",
      "selector_proxy_links": ["vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443?encryption=none&security=reality&sni=example.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=01020304&type=tcp#test-reality"],
      "user_domain_list_type": "text",
      "user_domains_text": "example.org",
      "community_lists_enabled": "0",
      "custom_rulesets_enabled": "0"
    }
  ]
}
EOF

  # Scenario 2: DNS section (domain lists allowed, subnets-only rejected)
  cat > "$fdir/02_dns_section.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "dns_rewrite_ttl": "60",
    "update_interval": "1d",
    "log_level": "warn",
    "source_network_interfaces": ["br-lan"],
    "ipv6_enabled": "0",
    "block_leaks": "0"
  },
  "section": [
    {
      ".name": "dns_only",
      "enabled": "1",
      "action": "dns",
      "dns_type": "udp",
      "dns_server": "8.8.8.8",
      "community_lists_enabled": "1",
      "community_lists": ["legiz_no_russia_hosts"]
    }
  ]
}
EOF

  # Scenario 3: legiz_ru_bundle
  cat > "$fdir/03_legiz_bundle.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "dns_rewrite_ttl": "60",
    "update_interval": "1d",
    "log_level": "warn",
    "source_network_interfaces": ["br-lan"],
    "ipv6_enabled": "0",
    "block_leaks": "0"
  },
  "section": [
    {
      ".name": "main",
      "enabled": "1",
      "action": "proxy",
      "selector_proxy_links": ["vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443?encryption=none&security=reality&sni=example.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=01020304&type=tcp#test-reality"],
      "community_lists_enabled": "1",
      "community_lists": ["legiz_ru_bundle"]
    }
  ]
}
EOF

  # Scenario 4: IP-only Legiz lists (must be absent from dns.rules)
  cat > "$fdir/04_legiz_ip_only.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "dns_rewrite_ttl": "60",
    "update_interval": "1d",
    "log_level": "warn",
    "source_network_interfaces": ["br-lan"],
    "ipv6_enabled": "1",
    "block_leaks": "0"
  },
  "section": [
    {
      ".name": "main",
      "enabled": "1",
      "action": "proxy",
      "selector_proxy_links": ["vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443?encryption=none&security=reality&sni=example.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=01020304&type=tcp#test-reality"],
      "community_lists_enabled": "1",
      "community_lists": ["legiz_rknasnblock", "legiz_discord_voice"]
    }
  ]
}
EOF

  # Scenario 5 & 6: IPv6 + block_leaks + Legiz + custom mixed ruleset
  cat > "$fdir/05_full_ipv6_leaks.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "dns_rewrite_ttl": "60",
    "update_interval": "1d",
    "log_level": "warn",
    "source_network_interfaces": ["br-lan"],
    "ipv6_enabled": "1",
    "block_leaks": "1"
  },
  "section": [
    {
      ".name": "main",
      "enabled": "1",
      "action": "proxy",
      "selector_proxy_links": ["vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443?encryption=none&security=reality&sni=example.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=01020304&type=tcp#test-reality"],
      "community_lists_enabled": "1",
      "community_lists": ["legiz_ru_bundle", "legiz_rknasnblock", "legiz_discord_voice"],
      "user_domain_list_type": "text",
      "user_domains_text": "custom.test.invalid",
      "user_subnet_list_type": "text",
      "user_subnets_text": "198.51.100.0/24 2001:db8:30::/48"
    }
  ]
}
EOF

  # Scenario 10: XHTTP outbound capability test
  cat > "$fdir/10_xhttp_capability.json" <<'EOF'
{
  "settings": {
    "config_version": "1.0.6",
    "dns_type": "udp",
    "dns_server": "1.1.1.1",
    "bootstrap_dns_server": "8.8.8.8",
    "dns_rewrite_ttl": "60",
    "update_interval": "1d",
    "log_level": "warn",
    "source_network_interfaces": ["br-lan"],
    "ipv6_enabled": "0",
    "block_leaks": "0"
  },
  "section": [
    {
      ".name": "xhttp_sec",
      "enabled": "1",
      "action": "proxy",
      "selector_proxy_links": ["vless://11111111-1111-1111-1111-111111111111@198.51.100.20:443?encryption=none&security=tls&sni=xhttp.test.invalid&type=xhttp&path=%2Fapi&mode=auto#test-xhttp"],
      "user_domain_list_type": "text",
      "user_domains_text": "xhttp.test.invalid"
    }
  ]
}
EOF
}

write_uci_fixtures "$FIXTURES_DIR/uci"

# Prepare protocol/feature capability probe configs
PROBES_DIR="$FIXTURES_DIR/probes"
mkdir -p "$PROBES_DIR"

cat > "$PROBES_DIR/probe_source_json.json" <<EOF
{
  "log": { "level": "error" },
  "inbounds": [ { "type": "tproxy", "tag": "tproxy-in", "listen": "::", "listen_port": 1602 } ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": {
    "rule_set": [
      { "type": "local", "tag": "src-test", "format": "source", "path": "$FIXTURES_DIR/custom.json" }
    ],
    "rules": [ { "rule_set": ["src-test"], "outbound": "direct" } ]
  }
}
EOF

cat > "$PROBES_DIR/probe_binary_srs.json" <<EOF
{
  "log": { "level": "error" },
  "inbounds": [ { "type": "tproxy", "tag": "tproxy-in", "listen": "::", "listen_port": 1602 } ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": {
    "rule_set": [
      { "type": "local", "tag": "srs-test", "format": "binary", "path": "$FIXTURES_DIR/custom.srs" }
    ],
    "rules": [ { "rule_set": ["srs-test"], "outbound": "direct" } ]
  }
}
EOF

cat > "$PROBES_DIR/probe_xhttp.json" <<'EOF'
{
  "log": { "level": "error" },
  "outbounds": [
    {
      "type": "vless",
      "tag": "p-xhttp",
      "server": "198.51.100.20",
      "server_port": 443,
      "uuid": "11111111-1111-1111-1111-111111111111",
      "tls": { "enabled": true, "server_name": "xhttp.test.invalid" },
      "transport": { "type": "xhttp", "path": "/api", "mode": "auto", "x_padding_bytes": "100-1000" }
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "final": "direct" }
}
EOF

cat > "$PROBES_DIR/probe_hysteria2.json" <<'EOF'
{
  "log": { "level": "error" },
  "outbounds": [
    {
      "type": "hysteria2",
      "tag": "p-hy2",
      "server": "198.51.100.21",
      "server_port": 443,
      "password": "test-password",
      "tls": { "enabled": true, "server_name": "hy2.test.invalid" }
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "final": "direct" }
}
EOF

cat > "$PROBES_DIR/probe_tuic.json" <<'EOF'
{
  "log": { "level": "error" },
  "outbounds": [
    {
      "type": "tuic",
      "tag": "p-tuic",
      "server": "198.51.100.22",
      "server_port": 443,
      "uuid": "11111111-1111-1111-1111-111111111111",
      "password": "test-password",
      "congestion_control": "bbr",
      "tls": { "enabled": true, "server_name": "tuic.test.invalid", "alpn": ["h3"] }
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "final": "direct" }
}
EOF

cat > "$PROBES_DIR/probe_naive.json" <<'EOF'
{
  "log": { "level": "error" },
  "outbounds": [
    {
      "type": "naive",
      "tag": "p-naive",
      "server": "198.51.100.23",
      "server_port": 443,
      "username": "u",
      "password": "p",
      "tls": { "enabled": true, "server_name": "naive.test.invalid" }
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "final": "direct" }
}
EOF

cat > "$PROBES_DIR/probe_wireguard.json" <<'EOF'
{
  "log": { "level": "error" },
  "endpoints": [
    {
      "type": "wireguard",
      "tag": "wg-ep",
      "address": ["10.0.0.2/32"],
      "private_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
      "peers": [
        {
          "address": "198.51.100.24",
          "port": 51820,
          "public_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "allowed_ips": ["0.0.0.0/0"]
        }
      ]
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": { "final": "direct" }
}
EOF

MATRIX_TSV="$RUNS_DIR/matrix.tsv"
printf 'core\tversion\tconfig\tcommunity\tcustom\tdns\tipv6\tkill_switch\tnft_stream\tregional\trestart\tfallback\tcap_gating\toverall\n' > "$MATRIX_TSV"

run_core_suite() {
  core_id="$1"
  core_bin="$2"
  supports_xhttp="$3"
  variant_marker="$4"

  cdir="$RUNS_DIR/$core_id"
  mkdir -p "$cdir/configs" "$cdir/logs" "$cdir/cache"

  if [ ! -x "$core_bin" ]; then
    echo "[SKIP] $core_id binary not found at $core_bin"
    printf '%s\tmissing\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\tSKIP\n' "$core_id" >> "$MATRIX_TSV"
    return 0
  fi

  echo "============================================================"
  echo "Testing core: $core_id ($core_bin)"
  echo "============================================================"

  "$core_bin" version > "$cdir/version.txt" 2>&1 || true
  core_ver="$(head -n 1 "$cdir/version.txt" | awk '{print $NF}')"
  if [ "$core_id" = "tachyon-core" ]; then
    core_ver="tachyon-$core_ver"
    "$core_bin" version --json > "$cdir/tachyon-capabilities.json" 2>&1 || true
  fi
  echo "Detected version: $core_ver"

  # Probe capabilities
  cap_source="$(probe_feature "$core_bin" "$PROBES_DIR/probe_source_json.json" "$cdir/logs/probe_source.log")"
  cap_srs="$(probe_feature "$core_bin" "$PROBES_DIR/probe_binary_srs.json" "$cdir/logs/probe_srs.log")"
  cap_xhttp="$(probe_feature "$core_bin" "$PROBES_DIR/probe_xhttp.json" "$cdir/logs/probe_xhttp.log")"
  cap_hy2="$(probe_feature "$core_bin" "$PROBES_DIR/probe_hysteria2.json" "$cdir/logs/probe_hy2.log")"
  cap_tuic="$(probe_feature "$core_bin" "$PROBES_DIR/probe_tuic.json" "$cdir/logs/probe_tuic.log")"
  cap_naive="$(probe_feature "$core_bin" "$PROBES_DIR/probe_naive.json" "$cdir/logs/probe_naive.log")"
  cap_wg="$(probe_feature "$core_bin" "$PROBES_DIR/probe_wireguard.json" "$cdir/logs/probe_wg.log")"

  cat > "$cdir/capabilities.json" <<EOF
{
  "core": "$core_id",
  "version": "$core_ver",
  "source_json_ruleset": "$cap_source",
  "binary_srs_ruleset": "$cap_srs",
  "xhttp": "$cap_xhttp",
  "hysteria2": "$cap_hy2",
  "tuic": "$cap_tuic",
  "naive": "$cap_naive",
  "wireguard": "$cap_wg"
}
EOF
  echo "Capabilities: source=$cap_source srs=$cap_srs xhttp=$cap_xhttp hy2=$cap_hy2 tuic=$cap_tuic naive=$cap_naive wg=$cap_wg"

  st_cfg="PASS"
  st_comm="PASS"
  st_custom="PASS"
  st_dns="PASS"
  st_ipv6="PASS"
  st_ks="PASS"
  st_nft="PASS"
  st_reg="PASS"
  st_restart="PASS"
  st_fallback="PASS"
  st_cap="PASS"

  # Scenario 1: standard profile
  if generate_fixture_cfg "$FIXTURES_DIR/uci/01_standard.json" "$cdir/configs/01_standard.json" "$supports_xhttp" "$core_ver" "$variant_marker" "$cdir/logs/01_gen.log" \
     && "$core_bin" check -c "$cdir/configs/01_standard.json" >"$cdir/logs/01_check.log" 2>&1; then
    echo "  [PASS] 01_standard"
  else
    echo "  [FAIL] 01_standard (see $cdir/logs/01_check.log)"
    st_cfg="FAIL"
  fi

  # Scenario 2: DNS section
  if generate_fixture_cfg "$FIXTURES_DIR/uci/02_dns_section.json" "$cdir/configs/02_dns_section.json" "$supports_xhttp" "$core_ver" "$variant_marker" "$cdir/logs/02_gen.log" \
     && "$core_bin" check -c "$cdir/configs/02_dns_section.json" >"$cdir/logs/02_check.log" 2>&1; then
    echo "  [PASS] 02_dns_section"
  else
    echo "  [FAIL] 02_dns_section (see $cdir/logs/02_check.log)"
    st_dns="FAIL"
  fi

  # Scenario 3: legiz_ru_bundle
  if generate_fixture_cfg "$FIXTURES_DIR/uci/03_legiz_bundle.json" "$cdir/configs/03_legiz_bundle.json" "$supports_xhttp" "$core_ver" "$variant_marker" "$cdir/logs/03_gen.log" \
     && "$core_bin" check -c "$cdir/configs/03_legiz_bundle.json" >"$cdir/logs/03_check.log" 2>&1; then
    echo "  [PASS] 03_legiz_bundle"
  else
    echo "  [FAIL] 03_legiz_bundle (see $cdir/logs/03_check.log)"
    st_comm="FAIL"
  fi

  # Scenario 4: IP-only Legiz lists (verify 0 occurrences in dns.rules)
  if generate_fixture_cfg "$FIXTURES_DIR/uci/04_legiz_ip_only.json" "$cdir/configs/04_legiz_ip_only.json" "$supports_xhttp" "$core_ver" "$variant_marker" "$cdir/logs/04_gen.log" \
     && "$core_bin" check -c "$cdir/configs/04_legiz_ip_only.json" >"$cdir/logs/04_check.log" 2>&1; then
    bad_dns="$(jq '[.dns.rules[]? | .rule_set[]? | select(test("legiz_rknasnblock|legiz_discord_voice"))] | length' "$cdir/configs/04_legiz_ip_only.json")"
    if [ "$bad_dns" -eq 0 ]; then
      echo "  [PASS] 04_legiz_ip_only (dns_leak=0)"
    else
      echo "  [FAIL] 04_legiz_ip_only (ip-only leaked into dns.rules: $bad_dns)"
      st_comm="FAIL"
      st_dns="FAIL"
    fi
  else
    echo "  [FAIL] 04_legiz_ip_only (see $cdir/logs/04_check.log)"
    st_comm="FAIL"
  fi

  # Scenario 5: Custom mixed rulesets (.txt, .lst, .json, .srs) + separation + core check
  if ROUTEX_LIB="$LIB_DIR" TMP_RULESET_FOLDER="$cdir/cache" ucode -L "$LIB_DIR" -e "
    let cr = require('routing.custom_rulesets');
    let fs = require('fs');
    let files = {
      'https://example.test/custom.txt': '$FIXTURES_DIR/custom.txt',
      'https://example.test/custom.json': '$FIXTURES_DIR/custom.json',
      'https://example.test/custom.lst': '$FIXTURES_DIR/custom.lst',
      'https://example.test/custom.srs': '$FIXTURES_DIR/custom.srs'
    };
    let ok_fetch = function(url, dest) {
      let src = files[url];
      if (!src || !fs.stat(src)) return { ok: false };
      return { ok: fs.writefile(dest, fs.readfile(src)) != null };
    };
    let res = cr.import_for_section('main', [
      'https://example.test/custom.txt',
      'https://example.test/custom.json',
      'https://example.test/custom.lst',
      'https://example.test/custom.srs'
    ], {
      ruleset_folder: '$cdir/cache',
      include_subnets: true,
      core_bin: '$core_bin',
      download_fn: ok_fetch
    });
    if (!res.published || res.domains_count < 1 || res.subnets_count < 1) {
      warn(sprintf('IMPORT_FAIL: %J\n', res));
      exit(11);
    }
    // Verify unreachable/HTML URL preserves previous valid cache
    let bad_fetch = function(url, dest) {
      return { ok: fs.writefile(dest, '<html><body>502 Bad Gateway</body></html>') != null };
    };
    let bad = cr.import_for_section('main', ['https://example.test/custom.txt'], {
      ruleset_folder: '$cdir/cache',
      include_subnets: true,
      core_bin: '$core_bin',
      download_fn: bad_fetch
    });
    if (bad.ok || !bad.kept_previous) {
      warn(sprintf('FALLBACK_FAIL: %J\n', bad));
      exit(14);
    }
    if (!fs.stat(res.domains_path) || !fs.stat(res.subnets_path)) exit(15);
    print('CUSTOM_OK ' + res.domains_path + ' ' + res.subnets_path + '\n');
  " >"$cdir/logs/05_custom_split.log" 2>&1; then
    dom_path="$(awk '{print $2}' "$cdir/logs/05_custom_split.log")"
    sub_path="$(awk '{print $3}' "$cdir/logs/05_custom_split.log")"
    cat > "$cdir/configs/05_custom_mixed.json" <<EOF
{
  "log": { "level": "error" },
  "inbounds": [ { "type": "tproxy", "tag": "tproxy-in", "listen": "::", "listen_port": 1602 } ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": {
    "rule_set": [
      { "type": "local", "tag": "main-custom-domains", "format": "source", "path": "$dom_path" },
      { "type": "local", "tag": "main-custom-subnets", "format": "source", "path": "$sub_path" }
    ],
    "rules": [
      { "rule_set": ["main-custom-domains", "main-custom-subnets"], "outbound": "direct" }
    ]
  }
}
EOF
    if "$core_bin" check -c "$cdir/configs/05_custom_mixed.json" >"$cdir/logs/05_check.log" 2>&1; then
      echo "  [PASS] 05_custom_mixed + fallback cache preserved"
    else
      echo "  [FAIL] 05_custom_mixed check failed (see $cdir/logs/05_check.log)"
      st_custom="FAIL"
    fi
  else
    echo "  [FAIL] 05_custom_split failed (see $cdir/logs/05_custom_split.log)"
    st_custom="FAIL"
    st_fallback="FAIL"
  fi

  # Scenario 6: IPv6 + block_leaks + kill switch + streaming nftables
  if generate_fixture_cfg "$FIXTURES_DIR/uci/05_full_ipv6_leaks.json" "$cdir/configs/06_full_ipv6_leaks.json" "$supports_xhttp" "$core_ver" "$variant_marker" "$cdir/logs/06_gen.log" \
     && "$core_bin" check -c "$cdir/configs/06_full_ipv6_leaks.json" >"$cdir/logs/06_check.log" 2>&1; then
    echo "  [PASS] 06_full_ipv6_leaks config"
  else
    echo "  [FAIL] 06_full_ipv6_leaks config (see $cdir/logs/06_check.log)"
    st_ipv6="FAIL"
    st_ks="FAIL"
  fi

  NFT_LOG="$cdir/logs/nft-mock.log"
  : > "$NFT_LOG"
  if PATH="$MOCKBIN:$PATH" ROUTEX_MOCK_NFT_LOG="$NFT_LOG" sh "$LIB_DIR/nft/stream_load.sh" load \
       4 RouteXTable routex_subnets "$CIDR4_FILE" 500 --flush --mirror RouteXGuard routex_subnets \
     && PATH="$MOCKBIN:$PATH" ROUTEX_MOCK_NFT_LOG="$NFT_LOG" sh "$LIB_DIR/nft/stream_load.sh" load \
       6 RouteXTable routex_subnets6 "$CIDR6_FILE" 500 --flush --mirror RouteXGuard routex_subnets6; then
    if grep -q "RouteXGuard" "$NFT_LOG" && ! grep -q "UNEXPECTED_NFT_ARGV" "$NFT_LOG"; then
      echo "  [PASS] 06_nft_streaming (IPv4+IPv6+RouteXGuard via stdin)"
    else
      echo "  [FAIL] 06_nft_streaming mock verification failed"
      st_nft="FAIL"
    fi
  else
    echo "  [FAIL] 06_nft_streaming execution failed"
    st_nft="FAIL"
  fi

  # Scenario 7: Regional switching legiz_ru_bundle -> russia_inside -> legiz_ru_bundle
  if ROUTEX_LIB="$LIB_DIR" ucode -L "$LIB_DIR" -e "
    let rs = require('singbox.rulesets');
    let s1 = rs.reconcile_community_lists(['legiz_ru_bundle', 'legiz_no_russia_hosts', 'youtube', 'discord'], []);
    if (index(s1.active, 'legiz_no_russia_hosts') >= 0 || index(s1.disabled, 'legiz_no_russia_hosts') < 0) exit(21);
    let s2 = rs.reconcile_community_lists(['russia_inside', 'discord'], s1.disabled, 'russia_inside');
    if (index(s2.active, 'russia_inside') < 0 || index(s2.active, 'legiz_no_russia_hosts') < 0) exit(22);
    let s3 = rs.reconcile_community_lists(['legiz_ru_bundle', 'legiz_no_russia_hosts', 'discord'], s2.disabled, 'legiz_ru_bundle');
    if (index(s3.active, 'legiz_ru_bundle') < 0 || index(s3.disabled, 'legiz_no_russia_hosts') < 0) exit(23);
    print('REGIONAL_SWITCH_OK\n');
  " >"$cdir/logs/07_regional.log" 2>&1; then
    echo "  [PASS] 07_regional_switch"
  else
    echo "  [FAIL] 07_regional_switch (see $cdir/logs/07_regional.log)"
    st_reg="FAIL"
  fi

  # Scenario 8: Restart idempotency (regenerate identical config, zero duplicate rule_set tags)
  if generate_fixture_cfg "$FIXTURES_DIR/uci/05_full_ipv6_leaks.json" "$cdir/configs/08_restart.json" "$supports_xhttp" "$core_ver" "$variant_marker" "$cdir/logs/08_gen.log" \
     && "$core_bin" check -c "$cdir/configs/08_restart.json" >"$cdir/logs/08_check.log" 2>&1; then
    dup_tags="$(jq '[.route.rule_set[]?.tag] | length - (unique | length)' "$cdir/configs/08_restart.json")"
    if [ "$dup_tags" -eq 0 ]; then
      echo "  [PASS] 08_restart (duplicate_tags=0)"
    else
      echo "  [FAIL] 08_restart (duplicate_tags=$dup_tags)"
      st_restart="FAIL"
    fi
  else
    echo "  [FAIL] 08_restart"
    st_restart="FAIL"
  fi

  # Scenario 10: Missing capability handling (XHTTP)
  if [ "$supports_xhttp" = "1" ]; then
    if generate_fixture_cfg "$FIXTURES_DIR/uci/10_xhttp_capability.json" "$cdir/configs/10_xhttp.json" "1" "$core_ver" "$variant_marker" "$cdir/logs/10_gen.log" \
       && "$core_bin" check -c "$cdir/configs/10_xhttp.json" >"$cdir/logs/10_check.log" 2>&1; then
      echo "  [PASS] 10_capability_xhttp (supported & accepted by core)"
    else
      echo "  [FAIL] 10_capability_xhttp (expected supported, see $cdir/logs/10_check.log)"
      st_cap="FAIL"
    fi
  else
    if generate_fixture_cfg "$FIXTURES_DIR/uci/10_xhttp_capability.json" "$cdir/configs/10_xhttp.json" "0" "$core_ver" "$variant_marker" "$cdir/logs/10_gen.log"; then
      echo "  [FAIL] 10_capability_xhttp (should have rejected XHTTP when unsupported)"
      st_cap="FAIL"
    else
      if grep -qi "XHTTP" "$cdir/logs/10_gen.log"; then
        echo "  [PASS] 10_capability_xhttp (rejected cleanly with clear warning; no invalid config generated)"
      else
        echo "  [FAIL] 10_capability_xhttp (rejected without XHTTP warning)"
        st_cap="FAIL"
      fi
    fi
  fi

  overall="PASS"
  for s in "$st_cfg" "$st_comm" "$st_custom" "$st_dns" "$st_ipv6" "$st_ks" "$st_nft" "$st_reg" "$st_restart" "$st_fallback" "$st_cap"; do
    if [ "$s" != "PASS" ]; then
      overall="FAIL"
    fi
  done

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$core_id" "$core_ver" "$st_cfg" "$st_comm" "$st_custom" "$st_dns" "$st_ipv6" "$st_ks" "$st_nft" "$st_reg" "$st_restart" "$st_fallback" "$st_cap" "$overall" \
    >> "$MATRIX_TSV"
}

run_core_suite "sing-box-stable" "$CORES_DIR/stable/sing-box" "0" "stable"
run_core_suite "sing-box-tiny" "$CORES_DIR/tiny/sing-box" "0" "tiny"
run_core_suite "sing-box-extended" "$CORES_DIR/extended/sing-box" "1" "extended"
run_core_suite "sing-box-extended-compressed" "$CORES_DIR/extended-compressed/sing-box" "1" "extended-compressed"
run_core_suite "tachyon-core" "$CORES_DIR/tachyon-core/tachyon-core" "1" "tachyon-core"

echo ""
echo "=== CORE COMPATIBILITY MATRIX ==="
cat "$MATRIX_TSV"

# Generate SHA256SUMS of all produced configs & logs
(
  cd "$RUNS_DIR"
  find . -type f ! -name SHA256SUMS | sort | xargs sha256sum > "$RUNS_DIR/SHA256SUMS"
)

if awk -F'\t' 'NR>1 && $14 != "PASS" { fail=1 } END { exit fail }' "$MATRIX_TSV"; then
  echo "ALL_5_CORES_COMPATIBILITY=PASS"
  exit 0
else
  echo "SOME_CORES_FAILED=CHECK_MATRIX"
  exit 1
fi
