#!/bin/sh
# shellcheck shell=dash
# Static & unit regression checks for scripts/nightly-multiarch-smoke.sh
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$REPO_ROOT/scripts/nightly-multiarch-smoke.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== Nightly Multi-Arch Runner Unit Tests ==="

# 1. Guest script & packages must live under persistent rootfs path, never under /tmp
if grep -q '/tmp/run-guest-checks\.sh\|/tmp/routex-pkgs' "$RUNNER"; then
	echo "[FAIL] Guest script or packages still placed under /tmp" >&2
	exit 1
fi
# shellcheck disable=SC2016
grep -Fq 'GUEST_SCRIPT_PATH="${GUEST_PERSIST_DIR}/guest-checks.sh"' "$RUNNER"
echo "  [PASS] Guest script placed under persistent path (/etc/routex-nightly/guest-checks.sh), not /tmp"

# 2. ARM64 chroot explicitly invokes /usr/bin/qemu-aarch64-static /bin/sh
# shellcheck disable=SC2016
grep -Fq 'chroot "$MOUNT_DIR" /usr/bin/qemu-aarch64-static /bin/sh' "$RUNNER"
echo "  [PASS] ARM64 chroot explicitly uses /usr/bin/qemu-aarch64-static /bin/sh"

# 3. Missing image in manifest returns NOT_TESTED (exit 0) and never PASS
MOCK_BIN="$TMP_DIR/mock_bin"
MOCK_REL="$TMP_DIR/rel"
MOCK_LOGS="$TMP_DIR/logs"
MOCK_WORK="$TMP_DIR/work"
mkdir -p "$MOCK_BIN" "$MOCK_REL" "$MOCK_LOGS" "$MOCK_WORK"
: > "$MOCK_REL/routex_3.2.24.ipk"
: > "$MOCK_REL/luci-app-routex_3.2.24.ipk"
: > "$MOCK_REL/luci-i18n-routex-ru_3.2.24.ipk"

cat > "$MOCK_BIN/qemu-system-aarch64" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$MOCK_BIN/qemu-system-aarch64"

cat > "$MOCK_BIN/curl" <<'EOF'
#!/bin/sh
out=""
while [ $# -gt 0 ]; do
	if [ "$1" = "-o" ]; then out="$2"; shift 2; continue; fi
	shift
done
if [ -n "$out" ]; then
	if [ "${MOCK_CURL_MODE:-missing}" = "missing" ]; then
		printf '0000000000000000000000000000000000000000000000000000000000000000 *unrelated.bin\n' > "$out"
	elif [ "${MOCK_CURL_MODE:-}" = "bad_sha" ]; then
		case "$out" in
			*sha256sums)
				printf '1111111111111111111111111111111111111111111111111111111111111111 *openwrt-24.10.6-armsr-armv8-generic-kernel.bin\n' > "$out"
				printf '2222222222222222222222222222222222222222222222222222222222222222 *openwrt-24.10.6-armsr-armv8-generic-ext4-rootfs.img.gz\n' >> "$out"
				;;
			*)
				printf 'corrupted-image-payload' > "$out"
				;;
		esac
	fi
fi
exit 0
EOF
chmod +x "$MOCK_BIN/curl"

PATH="$MOCK_BIN:$PATH" MOCK_CURL_MODE="missing" bash "$RUNNER" \
	--arch aarch64_generic --openwrt 24.10.6 --pkg-mgr opkg \
	--runtime-mode full-system-qemu --target armsr/armv8 \
	--release-dir "$MOCK_REL" --version 3.2.24 \
	--log-dir "$MOCK_LOGS" --work-dir "$MOCK_WORK" \
	--summary "$MOCK_LOGS/summary-missing.md"
# shellcheck disable=SC2016
grep -Fq '`NOT_TESTED`' "$MOCK_LOGS/summary-missing.md"
echo "  [PASS] Missing image in manifest yields honest NOT_TESTED"

# 4. Checksum mismatch returns hard FAIL (non-zero exit)
if PATH="$MOCK_BIN:$PATH" MOCK_CURL_MODE="bad_sha" bash "$RUNNER" \
	--arch aarch64_generic --openwrt 24.10.6 --pkg-mgr opkg \
	--runtime-mode full-system-qemu --target armsr/armv8 \
	--release-dir "$MOCK_REL" --version 3.2.24 \
	--log-dir "$MOCK_LOGS" --work-dir "$MOCK_WORK" \
	--summary "$MOCK_LOGS/summary-badsha.md" >/dev/null 2>&1; then
	echo "[FAIL] Runner succeeded despite SHA-256 mismatch!" >&2
	exit 1
fi
# shellcheck disable=SC2016
grep -Fq '`FAIL`' "$MOCK_LOGS/summary-badsha.md"
echo "  [PASS] Checksum mismatch returns hard FAIL (non-zero exit)"

# 5. qemu-user-chroot uses offline/userspace install (IPKG_INSTROOT for opkg, --no-scripts only inside apk chroot) and keeps package extraction & userspace checks mandatory
grep -Fq 'export IPKG_INSTROOT="/"' "$RUNNER"
grep -Fq 'APK_CHROOT_FLAGS="--no-scripts"' "$RUNNER"
grep -Fq '[ -f /usr/lib/routex/dpi_lab/sandbox.uc ]' "$RUNNER"
grep -Fq 'ROUTEX_LIB=/usr/lib/routex ucode -L /usr/lib/routex /usr/lib/routex/config/migration.uc migrate' "$RUNNER"
grep -Fq '/usr/bin/routex show_version' "$RUNNER"
grep -Fq 'dpi_lab_action' "$RUNNER"
echo "  [PASS] qemu-user-chroot uses offline/userspace install and enforces package extraction & userspace checks"

# 6. qemu-user-chroot explicitly records NOT_APPLICABLE for live procd/ubus and NFQUEUE (never fake PASS)
grep -Fq 'record_row "Live procd/ubus post-install, init & reboot" "NOT_APPLICABLE" "qemu-user-chroot has no guest kernel/procd/ubus runtime"' "$RUNNER"
grep -Fq 'record_row "Native NFQUEUE (nfqws/nfqws2/kmod-nft-queue)" "NOT_APPLICABLE" "qemu-user-chroot has no guest kernel/procd/ubus runtime"' "$RUNNER"
echo "  [PASS] qemu-user-chroot marks live procd/ubus and NFQUEUE as NOT_APPLICABLE"

# 7. Missing release artifacts return hard FAIL (non-zero exit)
EMPTY_REL="$TMP_DIR/empty_rel"
mkdir -p "$EMPTY_REL"
if PATH="$MOCK_BIN:$PATH" bash "$RUNNER" \
	--arch aarch64_cortex-a53 --openwrt 25.12.3 --pkg-mgr apk \
	--runtime-mode qemu-user-chroot --target bcm27xx/bcm2710 \
	--release-dir "$EMPTY_REL" --version 3.2.24 \
	--log-dir "$MOCK_LOGS" --work-dir "$MOCK_WORK" \
	--summary "$MOCK_LOGS/summary-missing-rel.md" >/dev/null 2>&1; then
	echo "[FAIL] Runner succeeded despite missing release packages!" >&2
	exit 1
fi
# shellcheck disable=SC2016
grep -Fq '`FAIL`' "$MOCK_LOGS/summary-missing-rel.md"
echo "  [PASS] Missing release artifacts return hard FAIL (non-zero exit)"

echo "=== All Nightly Multi-Arch Runner Unit Tests PASSED ==="
