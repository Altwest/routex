#!/bin/sh
# shellcheck shell=dash
# Unified routing core capability registry & compatibility test suite (Task 20).

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/test_harness.sh
. "$REPO_ROOT/tests/lib/test_harness.sh"

LIB_DIR="$REPO_ROOT/routex/files/usr/lib/routex"
if [ ! -d "$LIB_DIR" ]; then
	LIB_DIR="/usr/lib/routex"
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-core-compat.XXXXXX")"
cleanup() {
	rm -rf "$TMP_ROOT"
}
trap cleanup EXIT INT TERM

CACHE_FILE="$TMP_ROOT/core-capabilities.json"
VARIANT_FILE="$TMP_ROOT/sing-box-variant"
VERSION_FILE="$TMP_ROOT/sing-box-version"
MOCK_BIN_DIR="$TMP_ROOT/bin"
mkdir -p "$MOCK_BIN_DIR"

export ROUTEX_CORE_CAP_CACHE_FILE="$CACHE_FILE"
export SB_VARIANT_STATE_FILE="$VARIANT_FILE"
export SB_VERSION_STATE_FILE="$VERSION_FILE"

# Create mock binaries
cat > "$MOCK_BIN_DIR/tachyon-core" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "version" ]; then
	printf 'tachyon-core version 0.7.7\nEnvironment: go1.24.0 linux/amd64\nTags: with_quic,with_utls,with_gvisor,with_tailscale,with_xhttp,with_amneziawg\n'
	exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/tachyon-core"

cat > "$MOCK_BIN_DIR/sing-box-stock" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "version" ]; then
	printf 'sing-box version 1.12.22\nEnvironment: go1.23.4 linux/amd64\nTags: with_quic,with_utls,with_gvisor\n'
	exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/sing-box-stock"

cat > "$MOCK_BIN_DIR/sing-box-tiny" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "version" ]; then
	printf 'sing-box version 1.12.22\nEnvironment: go1.23.4 linux/amd64\nTags: with_utls\n'
	exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/sing-box-tiny"

cat > "$MOCK_BIN_DIR/sing-box-old" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "version" ]; then
	printf 'sing-box version 1.7.5\nEnvironment: go1.21.0 linux/amd64\nTags: with_utls\n'
	exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/sing-box-old"

cat > "$MOCK_BIN_DIR/sing-box-corrupt-exec" <<'EOF'
#!/bin/sh
exit 126
EOF
chmod +x "$MOCK_BIN_DIR/sing-box-corrupt-exec"

: > "$MOCK_BIN_DIR/sing-box-empty"
chmod +x "$MOCK_BIN_DIR/sing-box-empty"

cat > "$MOCK_BIN_DIR/sing-box-unknown-ver" <<'EOF'
#!/bin/sh
printf 'custom-binary build-without-semver\n'
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/sing-box-unknown-ver"

run_uc() {
	ucode -L "$LIB_DIR" -e "$1"
}

# 1. Syntax compilation of new & updated modules
test_start "ucode compilation of core_probe, core_registry, core_capabilities, core_switch, config_verify"
for mod in \
	"$LIB_DIR/singbox/core_probe.uc" \
	"$LIB_DIR/singbox/core_registry.uc" \
	"$LIB_DIR/singbox/core_capabilities.uc" \
	"$LIB_DIR/singbox/config_verify.uc" \
	"$LIB_DIR/components/core_switch.uc" \
	"$LIB_DIR/config/validator.uc" \
	"$LIB_DIR/diagnostics/runtime.uc"; do
	if ! ucode -c -o /dev/null "$mod"; then
		test_fail "ucode -c failed for $mod"
	fi
done
test_pass "ok"

# 2. Probe tachyon-core 0.7.7 and verify all 19 required fields
test_start "tachyon-core 0.7.7 full capability schema"
printf 'tachyon-core\n' > "$VARIANT_FILE"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let c = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/tachyon-core', architecture: 'aarch64_cortex-a53' });
	let required = [
		'core_name','binary_path','package_name','version','architecture','config_check_command',
		'supports_xhttp','supports_grpc','supports_websocket','supports_reality',
		'supports_wireguard','supports_amneziawg','supports_hysteria2','supports_tuic',
		'supports_warp','supports_tailscale','supports_rule_set','supports_fakeip','supports_dns_failover'
	];
	let missing = [];
	for (let k in required) if (!(k in c)) push(missing, k);
	print(sprintf('%J', {
		ok: c.ok, missing, core_name: c.core_name, version: c.version, arch: c.architecture,
		pkg: c.package_name, cmd: c.config_check_command,
		xhttp: c.supports_xhttp, grpc: c.supports_grpc, ws: c.supports_websocket,
		reality: c.supports_reality, wg: c.supports_wireguard, awg: c.supports_amneziawg,
		hy2: c.supports_hysteria2, tuic: c.supports_tuic, warp: c.supports_warp,
		ts: c.supports_tailscale, rs: c.supports_rule_set, fakeip: c.supports_fakeip,
		failover: c.supports_dns_failover
	}));
")"
assert_contains "$out" '"ok": true' "tachyon-core ok"
assert_contains "$out" '"missing": [ ]' "all 19 fields present"
assert_contains "$out" '"core_name": "tachyon-core"' "core_name"
assert_contains "$out" '"version": "0.7.7"' "version 0.7.7"
assert_contains "$out" '"pkg": "tachyon-core"' "package_name"
assert_contains "$out" '"xhttp": true' "supports_xhttp"
assert_contains "$out" '"awg": true' "supports_amneziawg"
assert_contains "$out" '"ts": true' "supports_tailscale"
assert_contains "$out" '"hy2": true' "supports_hysteria2"
assert_contains "$out" '"tuic": true' "supports_tuic"
assert_contains "$out" '"wg": true' "supports_wireguard"
assert_contains "$out" '"warp": true' "supports_warp"
assert_contains "$out" '"rs": true' "supports_rule_set"
assert_contains "$out" '"fakeip": true' "supports_fakeip"
assert_contains "$out" '"failover": true' "supports_dns_failover"
test_pass "ok"

# 3. Probe stock sing-box 1.12.22
test_start "stock sing-box 1.12.22 capabilities"
printf 'stable\n' > "$VARIANT_FILE"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let c = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', variant: 'stable', architecture: 'x86_64' });
	print(sprintf('%J', {
		ok: c.ok, core_name: c.core_name, version: c.version, pkg: c.package_name,
		xhttp: c.supports_xhttp, awg: c.supports_amneziawg, ts: c.supports_tailscale,
		wg: c.supports_wireguard, hy2: c.supports_hysteria2, tuic: c.supports_tuic,
		reality: c.supports_reality, rs: c.supports_rule_set, fakeip: c.supports_fakeip,
		failover: c.supports_dns_failover
	}));
")"
assert_contains "$out" '"ok": true' "stock ok"
assert_contains "$out" '"core_name": "sing-box"' "core_name sing-box"
assert_contains "$out" '"version": "1.12.22"' "version 1.12.22"
assert_contains "$out" '"xhttp": false' "stock no xhttp"
assert_contains "$out" '"awg": false' "stock no amneziawg"
assert_contains "$out" '"ts": false' "stock no tailscale without tag"
assert_contains "$out" '"wg": true' "stock wireguard"
assert_contains "$out" '"hy2": true' "stock hysteria2"
assert_contains "$out" '"tuic": true' "stock tuic"
assert_contains "$out" '"reality": true' "stock reality"
assert_contains "$out" '"rs": true' "stock rule_set"
assert_contains "$out" '"fakeip": true' "stock fakeip"
assert_contains "$out" '"failover": true' "stock dns_failover"
test_pass "ok"

# 4. Missing core
test_start "missing core error classification"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let c = reg.get_capabilities({ binary_path: '$TMP_ROOT/does-not-exist', architecture: 'x86_64' });
	print(sprintf('%J', { ok: c.ok, error: c.error, core_name: c.core_name }));
")"
assert_contains "$out" '"ok": false' "missing not ok"
assert_contains "$out" '"error": "missing_core"' "error missing_core"
assert_contains "$out" '"core_name": "none"' "core_name none"
test_pass "ok"

# 5. Corrupted binaries (empty & non-zero exit)
test_start "corrupted binary detection (empty and failing exec)"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let c1 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-empty', architecture: 'x86_64', bypass_cache: true });
	let c2 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-corrupt-exec', architecture: 'x86_64', bypass_cache: true });
	print(sprintf('%J', { e1: c1.error, ok1: c1.ok, e2: c2.error, ok2: c2.ok }));
")"
assert_contains "$out" '"e1": "corrupt_binary"' "empty binary corrupt"
assert_contains "$out" '"e2": "corrupt_binary"' "failing binary corrupt"
assert_contains "$out" '"ok1": false' "ok1 false"
assert_contains "$out" '"ok2": false' "ok2 false"
test_pass "ok"

# 6. Unsupported architecture
test_start "unsupported architecture and arch mismatch detection"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let c1 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', architecture: 'sparc64_exotic' });
	let c2 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', architecture: 'mipsel_24kc', expected_architecture: 'aarch64_generic' });
	print(sprintf('%J', { e1: c1.error, e2: c2.error }));
")"
assert_contains "$out" '"e1": "unsupported_arch"' "exotic arch rejected"
assert_contains "$out" '"e2": "unsupported_arch"' "arch mismatch rejected"
test_pass "ok"

# 7. Unknown version
test_start "unknown version detection"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let c = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-unknown-ver', architecture: 'x86_64', bypass_cache: true });
	print(sprintf('%J', { ok: c.ok, error: c.error }));
")"
assert_contains "$out" '"ok": false' "unknown version not ok"
assert_contains "$out" '"error": "unknown_version"' "error unknown_version"
test_pass "ok"

# 8. XHTTP + tachyon-core (ACCEPT) vs XHTTP + stock sing-box (REJECT pre-stop) vs non-XHTTP + stock sing-box (ACCEPT)
test_start "XHTTP compatibility matrix & pre-stop switch rejection"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let tc = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/tachyon-core', variant: 'tachyon-core', architecture: 'x86_64' });
	let sb = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', variant: 'stable', architecture: 'x86_64' });
	let cfg_xhttp = {
		outbounds: [ { type: 'vless', tag: 'proxy-xhttp', transport: { type: 'xhttp', path: '/x' }, tls: { enabled: true, reality: { enabled: true } } } ],
		route: { rule_set: [ { tag: 'rs1', type: 'remote' } ] },
		dns: { servers: [ { tag: 'd1', type: 'https' }, { tag: 'd2', type: 'udp' }, { tag: 'f1', type: 'fakeip' } ] }
	};
	let cfg_plain = {
		outbounds: [ { type: 'vless', tag: 'proxy-ws', transport: { type: 'ws', path: '/' }, tls: { enabled: true, reality: { enabled: true } } } ],
		route: { rule_set: [ { tag: 'rs1', type: 'remote' } ] },
		dns: { servers: [ { tag: 'd1', type: 'https' }, { tag: 'd2', type: 'udp' }, { tag: 'f1', type: 'fakeip' } ] }
	};
	let r_tc_xhttp = reg.check_config_compatibility(cfg_xhttp, tc);
	let r_sb_plain = reg.check_config_compatibility(cfg_plain, sb);
	let r_sb_xhttp = reg.check_config_compatibility(cfg_xhttp, sb);
	let guard = reg.guard_core_switch({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', variant: 'stable', architecture: 'x86_64' }, cfg_xhttp, tc);
	print(sprintf('%J', {
		tc_xhttp: r_tc_xhttp.ok,
		sb_plain: r_sb_plain.ok,
		sb_xhttp: r_sb_xhttp.ok,
		sb_xhttp_code: r_sb_xhttp.issues[0].code,
		allow_switch: guard.allow_switch,
		stop_active_core: guard.stop_active_core,
		active_preserved: guard.active_preserved
	}));
")"
assert_contains "$out" '"tc_xhttp": true' "xhttp + tachyon-core accepted"
assert_contains "$out" '"sb_plain": true' "non-xhttp + stock sing-box accepted"
assert_contains "$out" '"sb_xhttp": false' "xhttp + stock sing-box rejected"
assert_contains "$out" '"sb_xhttp_code": "incompatible_xhttp"' "incompatible_xhttp code"
assert_contains "$out" '"allow_switch": false' "switch blocked"
assert_contains "$out" '"stop_active_core": false' "active core NOT stopped"
assert_contains "$out" '"active_preserved": true' "active core preserved"
test_pass "ok"

# 9. Feature compatibility matrix: rule_set, FakeIP, DNS failover, WireGuard, AmneziaWG, Tailscale, Reality, Hysteria2, TUIC
test_start "full feature compatibility matrix (WG/AWG/Tailscale/Reality/Hy2/TUIC/rule_set/FakeIP/failover)"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let tc = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/tachyon-core', variant: 'tachyon-core', architecture: 'x86_64' });
	let sb = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', variant: 'stable', architecture: 'x86_64' });
	let tiny = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-tiny', variant: 'tiny', architecture: 'x86_64' });
	let old = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-old', variant: 'stable', architecture: 'x86_64' });

	let cfg_full = {
		outbounds: [
			{ type: 'vless', tag: 'r1', tls: { enabled: true, reality: { enabled: true } }, transport: { type: 'grpc' } },
			{ type: 'hysteria2', tag: 'hy1' },
			{ type: 'tuic', tag: 'tu1' }
		],
		endpoints: [
			{ type: 'wireguard', tag: 'wg1' },
			{ type: 'tailscale', tag: 'ts1' }
		],
		route: { rule_set: [ { tag: 'rs1', type: 'remote' } ] },
		dns: { servers: [ { tag: 'd1', type: 'https' }, { tag: 'd2', type: 'udp' }, { tag: 'f1', type: 'fakeip' } ] }
	};
	let cfg_awg = { endpoints: [ { type: 'wireguard', tag: 'awg1', jc: 4, jmin: 40, jmax: 70 } ] };

	let r_tc_full = reg.check_config_compatibility(cfg_full, tc);
	let r_tc_awg = reg.check_config_compatibility(cfg_awg, tc);
	let r_sb_awg = reg.check_config_compatibility(cfg_awg, sb);
	let r_sb_ts = reg.check_config_compatibility({ endpoints: [ { type: 'tailscale', tag: 'ts1' } ] }, sb);
	let r_tiny_wg = reg.check_config_compatibility({ endpoints: [ { type: 'wireguard', tag: 'wg1' } ] }, tiny);
	let r_tiny_hy2 = reg.check_config_compatibility({ outbounds: [ { type: 'hysteria2', tag: 'hy1' } ] }, tiny);
	let r_tiny_tuic = reg.check_config_compatibility({ outbounds: [ { type: 'tuic', tag: 'tu1' } ] }, tiny);
	let r_old_rs = reg.check_config_compatibility({ route: { rule_set: [ { tag: 'rs1' } ] } }, old);
	let r_old_fakeip = reg.check_config_compatibility({ dns: { servers: [ { tag: 'f1', type: 'fakeip' } ] } }, old);
	let r_old_failover = reg.check_config_compatibility({ dns: { servers: [ { tag: 'd1', type: 'https' }, { tag: 'd2', type: 'udp' } ] } }, old);
	print(sprintf('%J', {
		tc_full: r_tc_full.ok, tc_awg: r_tc_awg.ok, sb_awg: r_sb_awg.ok, sb_ts: r_sb_ts.ok,
		tiny_wg: r_tiny_wg.ok, tiny_hy2: r_tiny_hy2.ok, tiny_tuic: r_tiny_tuic.ok,
		old_rs: r_old_rs.ok, old_fakeip: r_old_fakeip.ok, old_failover: r_old_failover.ok
	}));
")"
assert_contains "$out" '"tc_full": true' "tachyon-core supports full matrix"
assert_contains "$out" '"tc_awg": true' "tachyon-core supports amneziawg"
assert_contains "$out" '"sb_awg": false' "stock sing-box rejects amneziawg"
assert_contains "$out" '"sb_ts": false' "stock sing-box without tag rejects tailscale"
assert_contains "$out" '"tiny_wg": false' "tiny rejects wireguard"
assert_contains "$out" '"tiny_hy2": false' "tiny rejects hysteria2"
assert_contains "$out" '"tiny_tuic": false' "tiny rejects tuic"
assert_contains "$out" '"old_rs": false' "sing-box 1.7.5 rejects rule_set"
assert_contains "$out" '"old_fakeip": false' "sing-box 1.7.5 rejects fakeip"
assert_contains "$out" '"old_failover": false' "sing-box 1.7.5 rejects dns_failover"
test_pass "ok"

# 10. Cache hit, automatic invalidation on binary/version change, and zero secrets in cache
test_start "capability cache hit, auto-invalidation on core switch, and zero secrets"
rm -f "$CACHE_FILE"
printf 'stable\n' > "$VARIANT_FILE"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let sw = require('components.core_switch');
	let c1 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', variant: 'stable', architecture: 'x86_64' });
	let c2 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/sing-box-stock', variant: 'stable', architecture: 'x86_64' });
	// Switch to tachyon-core: fingerprint changes -> cache auto-invalidates
	let c3 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/tachyon-core', variant: 'tachyon-core', architecture: 'x86_64' });
	sw.invalidate_core_capability_cache('$CACHE_FILE');
	let fs = require('fs');
	let exists_after_inv = fs.stat('$CACHE_FILE') != null;
	// Re-probe to populate cache for secret inspection
	let c4 = reg.get_capabilities({ binary_path: '$MOCK_BIN_DIR/tachyon-core', variant: 'tachyon-core', architecture: 'x86_64' });
	print(sprintf('%J', {
		c1_hit: c1.cache_hit, c2_hit: c2.cache_hit, c3_hit: c3.cache_hit,
		c2_core: c2.core_name, c3_core: c3.core_name, exists_after_inv, c4_hit: c4.cache_hit
	}));
")"
assert_contains "$out" '"c1_hit": false' "first probe misses cache"
assert_contains "$out" '"c2_hit": true' "second identical probe hits cache"
assert_contains "$out" '"c3_hit": false' "switched core auto-invalidates cache"
assert_contains "$out" '"c2_core": "sing-box"' "c2 sing-box"
assert_contains "$out" '"c3_core": "tachyon-core"' "c3 tachyon-core"
assert_contains "$out" '"exists_after_inv": false' "explicit invalidate removes cache"
assert_file_exists "$CACHE_FILE" "cache file created"
cache_body="$(cat "$CACHE_FILE")"
for forbidden in "vless://" "password" "uuid" "private_key"; do
	case "$cache_body" in
		*"$forbidden"*) test_fail "cache leaked forbidden token: $forbidden" ;;
	esac
done
test_pass "ok"

# 11. Identical result across all consumers + rollback preservation on incompatible switch
test_start "unified result across consumers & rollback preservation"
out="$(run_uc "
	let reg = require('singbox.core_registry');
	let caps_mod = require('singbox.core_capabilities');
	let sw = require('components.core_switch');
	let model = require('singbox.model');
	let verify = require('singbox.config_verify');

	let opts = { binary_path: '$MOCK_BIN_DIR/tachyon-core', variant: 'tachyon-core', architecture: 'x86_64' };
	let r1 = reg.get_capabilities(opts);
	let r2 = caps_mod.get_capabilities(opts);
	let r3 = sw.get_active_core_capabilities(opts);
	let m = model.build_generation_context({ sing_box_version: 'tachyon-core 0.7.7' });

	let xhttp_cfg = {
		dns: { servers: [ { tag: 'd1', type: 'https' } ] },
		inbounds: [],
		outbounds: [ { type: 'vless', tag: 'ob1', transport: { type: 'xhttp' } } ],
		route: { rules: [], rule_set: [] }
	};
	// Pre-switch check via core_switch with active xhttp config targeting stock sing-box
	let sw_chk = sw.check_core_compatibility(
		{ variant: 'stable', version: '1.12.22', architecture: 'x86_64', active_config: xhttp_cfg },
		{ architecture: 'x86_64', current_capabilities: r1 }
	);
	let v_tc = verify.verify_config(xhttp_cfg, { capabilities: r1 });
	let v_sb = verify.verify_config(xhttp_cfg, { sing_box_version: '1.12.22', supports_xhttp: false });
	print(sprintf('%J', {
		same_core: r1.core_name == r2.core_name && r2.core_name == r3.core_name && m.capabilities.is_tachyon,
		same_xhttp: r1.supports_xhttp == r2.supports_xhttp && r2.supports_xhttp == r3.supports_xhttp && m.capabilities.supports_xhttp,
		sw_ok: sw_chk.ok, sw_stop: sw_chk.stop_active_core, sw_preserved: sw_chk.active_preserved,
		v_tc_ok: v_tc.ok, v_sb_ok: v_sb.ok
	}));
")"
assert_contains "$out" '"same_core": true' "identical core across consumers"
assert_contains "$out" '"same_xhttp": true' "identical xhttp across consumers"
assert_contains "$out" '"sw_ok": false' "core_switch rejects incompatible switch"
assert_contains "$out" '"sw_stop": false' "core_switch does not stop active core"
assert_contains "$out" '"sw_preserved": true' "core_switch preserves active core"
assert_contains "$out" '"v_tc_ok": true' "config_verify accepts xhttp on tachyon-core"
assert_contains "$out" '"v_sb_ok": false' "config_verify rejects xhttp on stock sing-box"
test_pass "ok"

harness_finish
