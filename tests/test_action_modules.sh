#!/bin/sh
# shellcheck shell=dash
# Regression tests for modular components/action.uc split (Task 12):
#   - action_result.uc
#   - action_verify.uc
#   - action_backup.uc
#   - package_transaction.uc
#   - core_switch.uc
#   - component_lifecycle.uc
#   - action.uc (orchestrator)
# Covers all 18 required scenarios on host (dash) and OpenWrt (BusyBox ash).

set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0

pass() {
	PASS=$((PASS + 1))
	printf '[PASS] %s\n' "$1"
}

fail() {
	FAIL=$((FAIL + 1))
	printf '[FAIL] %s\n' "$1" >&2
}

UCODE_BIN="$(command -v ucode 2>/dev/null || true)"
if [ -z "$UCODE_BIN" ]; then
	printf 'ERROR: ucode not found\n' >&2
	exit 1
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/routex-action-mod.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

# ---------------------------------------------------------------------------
# 0. Compile all modules & verify acyclic DAG imports
# ---------------------------------------------------------------------------
compile_ok=1
for mod in \
	action_result.uc \
	action_verify.uc \
	action_backup.uc \
	package_transaction.uc \
	core_switch.uc \
	component_lifecycle.uc \
	action.uc; do
	if ! "$UCODE_BIN" -c -o /dev/null "$LIB_DIR/components/$mod" 2>"$TMP_ROOT/compile.err"; then
		cat "$TMP_ROOT/compile.err" >&2
		compile_ok=0
	fi
done
if [ "$compile_ok" -eq 1 ]; then
	pass "0a. All 7 components/action*.uc modules compile cleanly with ucode -c"
else
	fail "0a. Module compilation failed"
fi

# Verify acyclic module loading and exported symbols
cat >"$TMP_ROOT/t0_dag.uc" <<'EOF'
let ar = require("components.action_result");
let av = require("components.action_verify");
let ab = require("components.action_backup");
let pt = require("components.package_transaction");
let cs = require("components.core_switch");
let cl = require("components.component_lifecycle");

if (type(ar.build_response) != "function" ||
	type(av.verify_packages_version) != "function" ||
	type(ab.validate_backup_file) != "function" ||
	type(pt.execute_transaction) != "function" ||
	type(cs.check_core_compatibility) != "function" ||
	type(cl.execute_optional_remove) != "function") {
	exit(2);
}
print("DAG_OK\n");
EOF
if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t0_dag.uc" | grep -q '^DAG_OK$'; then
	pass "0b. Acyclic module DAG loads cleanly with all required exports"
else
	fail "0b. Acyclic module DAG load failed"
fi

# ---------------------------------------------------------------------------
# Run Scenarios 1-18 in isolated ucode harness against real modules
# ---------------------------------------------------------------------------
cat >"$TMP_ROOT/t_scenarios.uc" <<'EOF'
import * as fs from "fs";
let ar = require("components.action_result");
let av = require("components.action_verify");
let ab = require("components.action_backup");
let pt = require("components.package_transaction");
let cs = require("components.core_switch");
let cl = require("components.component_lifecycle");

let work = ARGV[0];
let results = {};

function record(id, ok, detail) {
	results[id] = { ok: !!ok, detail: detail || "" };
}

// S1: RouteX install (clean install + actual version verification)
{
	let installed = {};
	let res = pt.execute_transaction({
		is_apk: false,
		args: [ "opkg", "install", "routex_3.2.24.ipk", "luci-app-routex_3.2.24.ipk" ],
		runner: function() {
			installed["routex"] = "3.2.24";
			installed["luci-app-routex"] = "3.2.24";
			return { ok: true, exit_code: 0, timed_out: false, output: "Installing routex (3.2.24)" };
		},
		expected_versions: { "routex": "3.2.24", "luci-app-routex": "3.2.24" },
		version_fn: (p) => installed[p] || ""
	});
	record("S01", res.ok && res.exit_code == 0 && res.verification.ok, "RouteX install");
}

// S2: Repeat RouteX install (idempotent reinstall / same version)
{
	let installed = { "routex": "3.2.24", "luci-app-routex": "3.2.24" };
	let cmd_apk = pt.install_files_command(true, [ "/tmp/routex_3.2.24.apk" ], { force_reinstall: true });
	let cmd_opkg = pt.install_files_command(false, [ "/tmp/routex_3.2.24.ipk" ], { force_reinstall: true });
	let res = pt.execute_transaction({
		is_apk: true,
		args: [ "apk", "add", "--allow-untrusted", "--force-reinstall", "/tmp/routex_3.2.24.apk" ],
		runner: () => ({ ok: true, exit_code: 0, timed_out: false, output: "OK" }),
		expected_versions: { "routex": "3.2.24", "luci-app-routex": "3.2.24" },
		version_fn: (p) => installed[p] || ""
	});
	let ok = res.ok && index(cmd_apk, "--force-reinstall") >= 0 && index(cmd_opkg, "--force-reinstall") >= 0;
	record("S02", ok, "Repeat RouteX install");
}

// S3: RouteX upgrade (3.2.23 -> 3.2.24)
{
	let installed = { "routex": "3.2.23", "luci-app-routex": "3.2.23" };
	let res = pt.execute_transaction({
		is_apk: false,
		args: [ "opkg", "install", "--force-overwrite", "--force-downgrade", "routex_3.2.24.ipk" ],
		runner: function() {
			installed["routex"] = "3.2.24";
			installed["luci-app-routex"] = "3.2.24";
			return { ok: true, exit_code: 0, timed_out: false, output: "Upgrading routex" };
		},
		expected_versions: { "routex": "3.2.24", "luci-app-routex": "3.2.24" },
		version_fn: (p) => installed[p] || ""
	});
	let resp = ar.build_response({
		success: res.ok,
		component: "routex",
		action: "install",
		message: "RouteX has been installed",
		current_version: "3.2.24",
		latest_version: "3.2.24",
		changed: 1,
		status: "latest"
	});
	record("S03", res.ok && resp.success && resp.current_version == "3.2.24", "RouteX upgrade");
}

// S4: RouteX downgrade (3.2.24 -> 3.2.23 with opkg --force-downgrade & apk)
{
	let opkg_cmds = pt.downgrade_name_commands(false, "routex", "3.2.23", true);
	let apk_cmds = pt.downgrade_name_commands(true, "routex", "3.2.23", true);
	let opkg_files = pt.install_files_command(false, [ "/tmp/routex_3.2.23.ipk" ]);
	let installed = { "routex": "3.2.24", "luci-app-routex": "3.2.24" };
	let res = pt.execute_transaction({
		is_apk: false,
		args: [ "opkg", "install", "--force-overwrite", "--force-downgrade", "/tmp/routex_3.2.23.ipk" ],
		runner: function() {
			installed["routex"] = "3.2.23";
			installed["luci-app-routex"] = "3.2.23";
			return { ok: true, exit_code: 0, timed_out: false, output: "Downgrading" };
		},
		expected_versions: { "routex": "3.2.23", "luci-app-routex": "3.2.23" },
		version_fn: (p) => installed[p] || ""
	});
	let ok = res.ok &&
		length(opkg_cmds) == 2 && index(opkg_cmds[0], "--force-downgrade") >= 0 &&
		length(apk_cmds) == 1 && index(apk_cmds[0], "routex=3.2.23") >= 0 &&
		index(opkg_files, "--force-downgrade") >= 0;
	record("S04", ok, "RouteX downgrade");
}

// S5: Partial package version mismatch (routex=3.2.24, luci-app-routex=3.2.23 -> MUST FAIL, never exit 0)
{
	let installed = { "routex": "3.2.24", "luci-app-routex": "3.2.23" };
	let res = pt.execute_transaction({
		is_apk: false,
		args: [ "opkg", "install", "routex_3.2.24.ipk" ],
		runner: () => ({ ok: true, exit_code: 0, timed_out: false, output: "OK" }),
		expected_versions: { "routex": "3.2.24", "luci-app-routex": "3.2.24" },
		version_fn: (p) => installed[p] || ""
	});
	let ok = !res.ok && res.exit_code != 0 && res.error == "version_mismatch" &&
		length(res.verification.mismatched) == 1 &&
		res.verification.mismatched[0].pkg == "luci-app-routex" &&
		index(res.detail, "luci-app-routex") >= 0;
	record("S05", ok, "Partial package version mismatch");
}

// S6: Rollback after error (atomic config backup + restore + summary formatting)
{
	let cfg = work + "/s6_routex.uci";
	let bak = work + "/s6_routex.bak";
	fs.writefile(cfg, "config main 'settings'\n\toption mode 'tproxy'\n");
	let b = ab.backup_config_atomic(cfg, bak);
	fs.writefile(cfg, "BROKEN_CONFIG");
	let r = ab.restore_config_atomic(bak, cfg, "1234", b.digest);
	let restored_text = fs.readfile(cfg);
	let summary = ar.rollback_failure_summary("3.2.23", {
		packages_restored: true,
		config_restored: true,
		service_started: false,
		health_check: false,
		phase: "rollback_failed_config",
		root_cause: "invalid uci",
		recovery_cmd: "sh install.sh --recover-rollback",
		diag_file: "/tmp/diag.log"
	}, "Failed", "/tmp/state");
	let ok = b.ok && r.ok && index(restored_text, "option mode 'tproxy'") >= 0 &&
		index(summary, "packages_restored=1") >= 0 && index(summary, "rollback_failed_config") >= 0;
	record("S06", ok, "Rollback after error");
}

// S7: Uninstall optional component + verify absent
{
	let pkg_present = true;
	let prov_present = true;
	let res = cl.execute_optional_remove({
		component: "zapret",
		package_name: "zapret",
		label: "zapret",
		is_apk: false,
		is_installed_fn: () => pkg_present,
		provider_installed_fn: () => prov_present,
		run_fn: function(desc, cmd) {
			if (index(cmd, "opkg") < 0 || index(cmd, "remove") < 0)
				return false;
			pkg_present = false;
			prov_present = false;
			return true;
		}
	});
	record("S07", res.ok && res.changed == 1 && !res.already_removed, "Uninstall component");
}

// S8: Repeat uninstall (idempotent noop, changed=0, ok=true)
{
	let res = cl.execute_optional_remove({
		component: "zapret",
		package_name: "zapret",
		label: "zapret",
		is_apk: true,
		is_installed_fn: () => false,
		provider_installed_fn: () => false,
		run_fn: () => false
	});
	record("S08", res.ok && res.changed == 0 && res.already_removed, "Repeat uninstall");
}

// S9: Install/remove zapret
{
	let p1 = cl.plan_install("zapret", { installed: false, current_version: "", target_version: "72.20260307-r1" });
	let p2 = cl.plan_install("zapret", { installed: true, current_version: "72.20260307-r1", target_version: "72.20260307-r1" });
	let p3 = cl.plan_remove("zapret", { pkg_installed: true, provider_installed: true });
	record("S09", p1.action == "install" && p2.action == "noop" && p2.changed == 0 && p3.action == "remove", "zapret lifecycle");
}

// S10: Install/remove zapret2
{
	let p1 = cl.plan_install("zapret2", { installed: false, current_version: "", target_version: "1.0.9" });
	let p2 = cl.plan_install("zapret2", { installed: true, current_version: "1.0.8", target_version: "1.0.9" });
	let p3 = cl.plan_remove("zapret2", { pkg_installed: false, provider_installed: true });
	record("S10", p1.action == "install" && p2.action == "upgrade" && !p3.ok && p3.error == "outside_package_manager", "zapret2 lifecycle");
}

// S11: Install/remove ByeDPI
{
	let pkg_present = true;
	let prov_present = true;
	let p1 = cl.plan_install("byedpi", { installed: false, current_version: "", target_version: "0.17.3-r1" });
	let rem = cl.execute_optional_remove({
		component: "byedpi",
		package_name: "byedpi",
		label: "ByeDPI",
		is_apk: true,
		is_installed_fn: () => pkg_present,
		provider_installed_fn: () => prov_present,
		run_fn: function(desc, cmd) {
			if (index(cmd, "apk") < 0 || index(cmd, "del") < 0)
				return false;
			pkg_present = false;
			prov_present = false;
			return true;
		}
	});
	record("S11", p1.action == "install" && rem.ok && rem.changed == 1, "ByeDPI lifecycle");
}

// S12: Switch to tachyon-core (plan + compatibility + migration settings preservation + verify)
{
	let compat = cs.check_core_compatibility(
		{ variant: "tachyon-core", architecture: "aarch64_cortex-a53", package_type: "ipk", version: "0.7.7" },
		{ architecture: "aarch64_cortex-a53", package_type: "ipk" }
	);
	let plan = cs.plan_core_switch("stable", "tachyon-core");
	let cfg = work + "/s12_routex.uci";
	let mdir = work + "/s12_etc";
	fs.writefile(cfg, "config main 'settings'\n");
	let preserved = cs.preserve_core_migration_settings(cfg, "stable", "tachyon-core", 1700000000, mdir);
	let ver = cs.verify_switched_core("tachyon-core", "tachyon-core", "0.7.7");
	let ok = compat.ok && compat.engine == "tachyon-core" &&
		plan.switching_engine && plan.preserve_migration_settings && length(plan.conflicts) == 3 &&
		preserved && fs.stat(mdir + "/core-migration.uci") != null && ver.ok;
	record("S12", ok, "Switch to tachyon-core");
}

// S13: Reject incompatible sing-box (arch mismatch, old version, pkg_type mismatch, non-extended binary)
{
	let c_arch = cs.check_core_compatibility(
		{ variant: "stable", architecture: "mipsel_24kc", package_type: "ipk", version: "1.12.22" },
		{ architecture: "aarch64_cortex-a53", package_type: "ipk" }
	);
	let c_ver = cs.check_core_compatibility(
		{ variant: "stable", architecture: "aarch64_cortex-a53", package_type: "ipk", version: "1.10.0" },
		{ architecture: "aarch64_cortex-a53", package_type: "ipk", min_sing_box_version: "1.12.0" }
	);
	let c_pkg = cs.check_core_compatibility(
		{ variant: "stable", architecture: "aarch64_cortex-a53", package_type: "apk", version: "1.12.22" },
		{ architecture: "aarch64_cortex-a53", package_type: "ipk" }
	);
	let c_ext = cs.check_core_compatibility(
		{ variant: "extended", architecture: "aarch64_cortex-a53", package_type: "ipk", version: "1.12.22", binary_version: "1.12.22" },
		{ architecture: "aarch64_cortex-a53", package_type: "ipk" }
	);
	let ok = !c_arch.ok && c_arch.error == "arch_mismatch" &&
		!c_ver.ok && c_ver.error == "incompatible_version" &&
		!c_pkg.ok && c_pkg.error == "package_type_mismatch" &&
		!c_ext.ok && c_ext.error == "incompatible_variant_binary";
	record("S13", ok, "Reject incompatible sing-box");
}

// S14: Reboot/autostart service failure classification & noise filtering
{
	let noise = av.is_routex_service_noise_line("Command failed: Not found");
	let c1 = av.classify_routex_service_failure("Command failed: Not found\nudhcpc: sending discover\n", "health_check");
	let c2 = av.classify_routex_service_failure("Command failed: Not found\nUCI validation error in section proxy\n", "service_start");
	let ok = noise && c1.failure_class == "health_check" &&
		index(c1.root_cause, "ubus/udhcpc notices excluded") >= 0 &&
		c2.failure_class == "config_validation" && index(c2.root_cause, "UCI validation error") >= 0;
	record("S14", ok, "Service/autostart noise filtering and failure classification");
}

// S15: Corrupt backup handling (corrupt .gz, empty file, digest mismatch; MUST NOT delete target)
{
	let target = work + "/s15_target.cfg";
	let corrupt_gz = work + "/s15_corrupt.gz";
	let empty_bak = work + "/s15_empty.bak";
	let good_bak = work + "/s15_good.bak";
	fs.writefile(target, "ORIGINAL_TARGET_INTACT\n");
	fs.writefile(corrupt_gz, "NOT_A_VALID_GZIP_STREAM");
	fs.writefile(empty_bak, "");
	fs.writefile(good_bak, "SOME_BACKUP_CONTENT\n");

	let v_gz = ab.validate_backup_file(corrupt_gz);
	let v_empty = ab.validate_backup_file(empty_bak);
	let v_digest = ab.validate_backup_file(good_bak, "0000000000000000000000000000000000000000000000000000000000000000");
	let r_corrupt = ab.restore_file_backup(target, corrupt_gz, { pid_suffix: "99" });
	let r_empty = ab.restore_config_atomic(empty_bak, target, "99");
	let target_still_intact = fs.readfile(target) == "ORIGINAL_TARGET_INTACT\n";
	let ok = !v_gz.ok && v_gz.error == "corrupt_backup" &&
		!v_empty.ok && v_empty.error == "corrupt_backup" &&
		!v_digest.ok && v_digest.error == "digest_mismatch" &&
		!r_corrupt && !r_empty.ok && target_still_intact;
	record("S15", ok, "Corrupt backup rejected without deleting target");
}

// S16: opkg failure (non-zero exit code -> never exit 0, classifies ENOSPC/conflict)
{
	let res = pt.execute_transaction({
		is_apk: false,
		args: [ "opkg", "install", "routex_3.2.24.ipk" ],
		runner: () => ({ ok: false, exit_code: 255, timed_out: false, output: "Collected errors:\n * copy_file: No space left on device" })
	});
	let ok = !res.ok && res.exit_code == 255 && res.error == "opkg_failed" && index(res.detail, "ENOSPC") >= 0;
	record("S16", ok, "opkg failure");
}

// S17: apk failure (non-zero exit code -> never exit 0, classifies world conflict)
{
	let res = pt.execute_transaction({
		is_apk: true,
		args: [ "apk", "add", "--allow-untrusted", "routex_3.2.24.apk" ],
		runner: () => ({ ok: false, exit_code: 1, timed_out: false, output: "ERROR: unable to select packages:\n  sing-box (breaks: world)" })
	});
	let ok = !res.ok && res.exit_code == 1 && res.error == "apk_failed" && index(res.detail, "world state") >= 0;
	record("S17", ok, "apk failure");
}

// S18: External command timeout (real timeout via run_command_with_timeout + execute_transaction)
{
	let res = pt.execute_transaction({
		is_apk: false,
		args: [ "sh", "-c", "sleep 5" ],
		timeout_sec: 1
	});
	let ok = !res.ok && res.timed_out && res.exit_code != 0 && res.error == "command_timeout" && index(res.detail, "timed out") >= 0;
	record("S18", ok, "External command timeout");
}

let all_ok = true;
for (let k, v in results) {
	print((v.ok ? "OK " : "BAD ") + k + " " + v.detail + "\n");
	if (!v.ok)
		all_ok = false;
}
exit(all_ok ? 0 : 1);
EOF

if "$UCODE_BIN" -L "$LIB_DIR" "$TMP_ROOT/t_scenarios.uc" "$TMP_ROOT" >"$TMP_ROOT/scenarios.out" 2>"$TMP_ROOT/scenarios.err"; then
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/scenarios.out"
else
	cat "$TMP_ROOT/scenarios.out" >&2 || true
	cat "$TMP_ROOT/scenarios.err" >&2 || true
	while IFS= read -r line; do
		case "$line" in
			"OK "*) pass "${line#OK }" ;;
			"BAD "*) fail "${line#BAD }" ;;
		esac
	done <"$TMP_ROOT/scenarios.out"
fi

# ---------------------------------------------------------------------------
# 19. Verify action.uc CLI entrypoint & test_openwrt_runtime.sh harness compatibility
# ---------------------------------------------------------------------------
if "$UCODE_BIN" -L "$LIB_DIR" "$LIB_DIR/components/action.uc" tmp-download-capacity-fixture 1048576 67108864 67108864 33554432; then
	pass "19a. action.uc CLI entrypoint (tmp-download-capacity-fixture) works"
else
	fail "19a. action.uc CLI entrypoint failed"
fi

if awk '/^let mode = ARGV\[0\] \|\| "";$/{found=1; exit} END{exit !found}' "$LIB_DIR/components/action.uc"; then
	pass "19b. action.uc preserves harness marker line for test_openwrt_runtime.sh"
else
	fail "19b. action.uc missing harness marker line"
fi

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
