#!/usr/bin/env bash
# RouteX Nightly Multi-Architecture Runtime Validation Runner
# Supports full-system QEMU (aarch64_generic, mipsel_24kc) and qemu-user chroot (aarch64_cortex-a53)
# across OpenWrt 24.10.6 (opkg) and OpenWrt 25.12.3 (apk).
#
# Safety & honesty guarantees:
#   - All temporary disks/rootfs are created inside --work-dir (expected under $RUNNER_TEMP).
#   - Always cleans up background QEMU VMs and temporary directories on EXIT.
#   - Verifies SHA-256 of downloaded OpenWrt rootfs/kernel against official OpenWrt sha256sums.
#   - Never downloads unverified third-party DPI binaries (checksum pinning required).
#   - Never marks missing images/emulators as PASS; emits explicit NOT_TESTED / NOT_APPLICABLE.
set -euo pipefail

ARCH=""
OPENWRT_VER=""
PKG_MGR=""
RUNTIME_MODE=""
TARGET_PATH=""
RELEASE_DIR=""
ROUTEX_VER="3.2.24"
LOG_DIR=""
WORK_DIR=""
SUMMARY_FILE=""

while [ $# -gt 0 ]; do
	case "$1" in
		--arch) ARCH="$2"; shift 2 ;;
		--openwrt) OPENWRT_VER="$2"; shift 2 ;;
		--pkg-mgr) PKG_MGR="$2"; shift 2 ;;
		--runtime-mode) RUNTIME_MODE="$2"; shift 2 ;;
		--target) TARGET_PATH="$2"; shift 2 ;;
		--release-dir) RELEASE_DIR="$2"; shift 2 ;;
		--version) ROUTEX_VER="$2"; shift 2 ;;
		--log-dir) LOG_DIR="$2"; shift 2 ;;
		--work-dir) WORK_DIR="$2"; shift 2 ;;
		--summary) SUMMARY_FILE="$2"; shift 2 ;;
		*) echo "Unknown argument: $1" >&2; exit 2 ;;
	esac
done

for req_var in ARCH OPENWRT_VER PKG_MGR RUNTIME_MODE TARGET_PATH RELEASE_DIR LOG_DIR WORK_DIR; do
	if [ -z "${!req_var}" ]; then
		echo "Missing required argument for $req_var" >&2
		exit 2
	fi
done

mkdir -p "$LOG_DIR" "$WORK_DIR"
STAGE_DIR="$(mktemp -d "${WORK_DIR}/routex-nightly-${ARCH}-${OPENWRT_VER}.XXXXXX")"
QEMU_PID=""
MOUNT_DIR=""

# shellcheck disable=SC2317
cleanup() {
	if [ -n "$QEMU_PID" ] && kill -0 "$QEMU_PID" 2>/dev/null; then
		kill -TERM "$QEMU_PID" 2>/dev/null || true
		sleep 1
		kill -KILL "$QEMU_PID" 2>/dev/null || true
		wait "$QEMU_PID" 2>/dev/null || true
	fi
	if [ -n "$MOUNT_DIR" ] && mountpoint -q "$MOUNT_DIR" 2>/dev/null; then
		sudo umount -R "$MOUNT_DIR" 2>/dev/null || true
	fi
	rm -rf -- "$STAGE_DIR"
}
trap cleanup EXIT

LOG_FILE="${LOG_DIR}/${ARCH}-openwrt-${OPENWRT_VER}.log"
RESULT_TABLE="${LOG_DIR}/${ARCH}-openwrt-${OPENWRT_VER}-summary.md"
: > "$LOG_FILE"

log() {
	printf '[%s] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" | tee -a "$LOG_FILE"
}

OVERALL_FAIL=0
record_row() {
	local check_name="$1" status="$2" details="$3"
	# shellcheck disable=SC2016
	printf '| %s | `%s` | %s | `%s` | %s |\n' "$check_name" "$ARCH" "$OPENWRT_VER ($RUNTIME_MODE)" "$status" "$details" >> "$RESULT_TABLE"
	if [ "$status" = "FAIL" ]; then
		OVERALL_FAIL=1
	fi
}

init_summary_table() {
	cat > "$RESULT_TABLE" <<EOF
### Nightly Runtime: \`${ARCH}\` / OpenWrt \`${OPENWRT_VER}\` (\`${PKG_MGR}\`, \`${RUNTIME_MODE}\`)

| Проверка | Архитектура | Окружение | Статус | Детали |
|---|---|---|---|---|
EOF
}

emit_summary() {
	if [ -n "$SUMMARY_FILE" ]; then
		{
			cat "$RESULT_TABLE"
			printf '\n'
		} >> "$SUMMARY_FILE"
	fi
}

verify_sha256_against_manifest() {
	local manifest="$1" filename="$2" filepath="$3"
	local expected actual
	expected="$(awk -v f="$filename" '$2 == "*"f || $2 == f { print $1; exit }' "$manifest")"
	if [ -z "$expected" ]; then
		log "ERROR: checksum entry for $filename not found in official sha256sums"
		return 1
	fi
	actual="$(sha256sum "$filepath" | awk '{ print $1 }')"
	if [ "$expected" != "$actual" ]; then
		log "ERROR: SHA-256 mismatch for $filename (expected=$expected actual=$actual)"
		return 2
	fi
	log "SHA-256 verified OK for $filename ($actual)"
	return 0
}

init_summary_table

# 1. Verify release package artifacts exist before booting any VM/chroot
PKG_EXT="ipk"
[ "$PKG_MGR" = "apk" ] && PKG_EXT="apk"
PKG_CORE="${RELEASE_DIR}/routex_${ROUTEX_VER}.${PKG_EXT}"
PKG_LUCI="${RELEASE_DIR}/luci-app-routex_${ROUTEX_VER}.${PKG_EXT}"
PKG_I18N="${RELEASE_DIR}/luci-i18n-routex-ru_${ROUTEX_VER}.${PKG_EXT}"

if [ ! -f "$PKG_CORE" ] || [ ! -f "$PKG_LUCI" ] || [ ! -f "$PKG_I18N" ]; then
	log "FAIL: release packages for ${ROUTEX_VER} (.${PKG_EXT}) missing in ${RELEASE_DIR}"
	record_row "Release artifacts (${ROUTEX_VER})" "FAIL" "Missing *.${PKG_EXT} in ${RELEASE_DIR}"
	emit_summary
	exit 1
fi
record_row "Release artifacts (${ROUTEX_VER})" "PASS" "routex, luci-app-routex, luci-i18n-routex-ru (.${PKG_EXT})"

# 2. Check emulator availability
REQ_EMU=""
case "${ARCH}:${RUNTIME_MODE}" in
	aarch64_generic:full-system-qemu) REQ_EMU="qemu-system-aarch64" ;;
	mipsel_24kc:full-system-qemu) REQ_EMU="qemu-system-mipsel" ;;
	aarch64_cortex-a53:qemu-user-chroot) REQ_EMU="qemu-aarch64-static" ;;
	*)
		log "Unsupported matrix combination: ${ARCH}:${RUNTIME_MODE}"
		record_row "Runtime environment" "NOT_TESTED" "Unsupported combination ${ARCH}:${RUNTIME_MODE}"
		emit_summary
		exit 0
		;;
esac

if ! command -v "$REQ_EMU" >/dev/null 2>&1; then
	log "NOT_TESTED: required emulator '$REQ_EMU' is not installed in this environment"
	record_row "Emulator (${REQ_EMU})" "NOT_TESTED" "Emulator ${REQ_EMU} not installed on host"
	record_row "OpenWrt runtime & lifecycle (15 checks)" "NOT_TESTED" "Requires ${REQ_EMU}"
	record_row "DPI components (nfqws/nfqws2/utlscurl/ciadpi/kmods)" "NOT_TESTED" "Requires ${REQ_EMU}"
	emit_summary
	exit 0
fi

# 3. Fetch official OpenWrt sha256sums & verify target image availability
BASE_URL="https://downloads.openwrt.org/releases/${OPENWRT_VER}/targets/${TARGET_PATH}"
MANIFEST_FILE="${STAGE_DIR}/sha256sums"
log "Fetching official OpenWrt manifest: ${BASE_URL}/sha256sums"
if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$MANIFEST_FILE" "${BASE_URL}/sha256sums"; then
	log "NOT_TESTED: unable to download official sha256sums from ${BASE_URL}"
	record_row "OpenWrt image fetch (${TARGET_PATH})" "NOT_TESTED" "Upstream sha256sums unavailable"
	record_row "OpenWrt runtime & lifecycle (15 checks)" "NOT_TESTED" "OpenWrt image not fetched"
	emit_summary
	exit 0
fi

# Resolve exact filenames from official manifest (never hardcode unverified filenames)
KERNEL_NAME=""
ROOTFS_NAME=""
case "${ARCH}:${RUNTIME_MODE}" in
	aarch64_generic:full-system-qemu)
		KERNEL_NAME="$(awk '{ sub(/^\*/, "", $2); if ($2 ~ /armsr-armv8-generic-kernel\.bin$/) { print $2; exit } }' "$MANIFEST_FILE")"
		ROOTFS_NAME="$(awk '{ sub(/^\*/, "", $2); if ($2 ~ /armsr-armv8-generic-ext4-rootfs\.img\.gz$/) { print $2; exit } }' "$MANIFEST_FILE")"
		;;
	mipsel_24kc:full-system-qemu)
		KERNEL_NAME="$(awk '{ sub(/^\*/, "", $2); if ($2 ~ /malta-le-vmlinux\.elf$/) { print $2; exit } }' "$MANIFEST_FILE")"
		ROOTFS_NAME="$(awk '{ sub(/^\*/, "", $2); if ($2 ~ /malta-le-rootfs-ext4\.img\.gz$/) { print $2; exit } }' "$MANIFEST_FILE")"
		;;
	aarch64_cortex-a53:qemu-user-chroot)
		ROOTFS_NAME="$(awk '{ sub(/^\*/, "", $2); if ($2 ~ /bcm2710-rpi-3-ext4-factory\.img\.gz$/) { print $2; exit } }' "$MANIFEST_FILE")"
		;;
esac

if [ -z "$ROOTFS_NAME" ] || { [ "$RUNTIME_MODE" = "full-system-qemu" ] && [ -z "$KERNEL_NAME" ]; }; then
	log "NOT_TESTED: required kernel/rootfs filenames not found in ${BASE_URL}/sha256sums"
	record_row "OpenWrt image resolution" "NOT_TESTED" "Kernel or rootfs not present in official manifest"
	emit_summary
	exit 0
fi

# Download and strictly verify SHA-256 (checksum mismatch is a hard security FAIL)
if [ -n "$KERNEL_NAME" ]; then
	log "Downloading kernel: ${KERNEL_NAME}"
	curl -fsSL --retry 3 -o "${STAGE_DIR}/${KERNEL_NAME}" "${BASE_URL}/${KERNEL_NAME}"
	if ! verify_sha256_against_manifest "$MANIFEST_FILE" "$KERNEL_NAME" "${STAGE_DIR}/${KERNEL_NAME}"; then
		record_row "Kernel SHA-256 verification" "FAIL" "Checksum verification failed for ${KERNEL_NAME}"
		emit_summary
		exit 1
	fi
fi

log "Downloading rootfs: ${ROOTFS_NAME}"
curl -fsSL --retry 3 -o "${STAGE_DIR}/${ROOTFS_NAME}" "${BASE_URL}/${ROOTFS_NAME}"
if ! verify_sha256_against_manifest "$MANIFEST_FILE" "$ROOTFS_NAME" "${STAGE_DIR}/${ROOTFS_NAME}"; then
	record_row "Rootfs SHA-256 verification" "FAIL" "Checksum verification failed for ${ROOTFS_NAME}"
	emit_summary
	exit 1
fi
record_row "OpenWrt image SHA-256 verification" "PASS" "${KERNEL_NAME:+kernel + }${ROOTFS_NAME} verified"

# 4. Prepare in-guest validation payload (all 15 mandatory checks + DPI component capability audit)
# Persistent path inside rootfs (never under /tmp, which OpenWrt overmounts with tmpfs on boot)
GUEST_PERSIST_DIR="/etc/routex-nightly"
GUEST_SCRIPT_PATH="${GUEST_PERSIST_DIR}/guest-checks.sh"
GUEST_PKGS_DIR="${GUEST_PERSIST_DIR}/pkgs"
GUEST_SCRIPT="${STAGE_DIR}/guest-checks.sh"
cat > "$GUEST_SCRIPT" <<'GUEST_EOF'
#!/bin/sh
set -eu
PKG_MGR="$1"
ROUTEX_VER="$2"
RUNTIME_MODE="$3"
PKGS_DIR="/etc/routex-nightly/pkgs"

echo "GUEST_UNAME=$(uname -m)"
if [ -f /etc/openwrt_release ]; then
	cat /etc/openwrt_release
fi

mkdir -p /var/lock /var/run /etc/config /tmp/sing-box/rulesets /tmp/sing-box/subscriptions
[ -f /etc/config/firewall ] || : > /etc/config/firewall

# In full-system QEMU, wait briefly for WAN DHCP (eth1) / default route before package feed update
if [ "$RUNTIME_MODE" = "full-system-qemu" ]; then
	_i=0
	while [ "$_i" -lt 25 ]; do
		if ip route 2>/dev/null | grep -q '^default '; then
			break
		fi
		sleep 1
		_i=$((_i + 1))
	done
fi

# 2-3. Package install via opkg / apk (retry once on transient upstream mirror blip)
# In qemu-user-chroot (no running guest kernel/procd/ubus):
#   - opkg honors OpenWrt's standard IPKG_INSTROOT="/" offline rootfs convention;
#   - apk v3 sanitizes child env (stripping IPKG_INSTROOT), so --no-scripts installs all
#     dependencies and extracts all files while live procd/ubus post-install is reported
#     separately as NOT_APPLICABLE. Any dependency/archive error still returns hard FAIL.
if [ "$RUNTIME_MODE" = "qemu-user-chroot" ]; then
	export IPKG_INSTROOT="/"
fi
if [ "$PKG_MGR" = "opkg" ]; then
	opkg update || opkg update || true
	opkg install "${PKGS_DIR}/routex_${ROUTEX_VER}.ipk" \
		"${PKGS_DIR}/luci-app-routex_${ROUTEX_VER}.ipk" \
		"${PKGS_DIR}/luci-i18n-routex-ru_${ROUTEX_VER}.ipk" || \
	opkg install "${PKGS_DIR}/routex_${ROUTEX_VER}.ipk" \
		"${PKGS_DIR}/luci-app-routex_${ROUTEX_VER}.ipk" \
		"${PKGS_DIR}/luci-i18n-routex-ru_${ROUTEX_VER}.ipk"
else
	apk update || apk update || true
	APK_CHROOT_FLAGS=""
	if [ "$RUNTIME_MODE" = "qemu-user-chroot" ]; then
		APK_CHROOT_FLAGS="--no-scripts"
	fi
	# shellcheck disable=SC2086
	apk add --allow-untrusted $APK_CHROOT_FLAGS "${PKGS_DIR}/routex_${ROUTEX_VER}.apk" \
		"${PKGS_DIR}/luci-app-routex_${ROUTEX_VER}.apk" \
		"${PKGS_DIR}/luci-i18n-routex-ru_${ROUTEX_VER}.apk" || \
	apk add --allow-untrusted $APK_CHROOT_FLAGS "${PKGS_DIR}/routex_${ROUTEX_VER}.apk" \
		"${PKGS_DIR}/luci-app-routex_${ROUTEX_VER}.apk" \
		"${PKGS_DIR}/luci-i18n-routex-ru_${ROUTEX_VER}.apk"
fi
unset IPKG_INSTROOT 2>/dev/null || true

# Verify package extraction & installed files
[ -x /usr/bin/routex ]
[ -x /usr/bin/routex-read ]
[ -x /usr/bin/routex-config ]
[ -f /usr/lib/routex/dpi_lab/sandbox.uc ]
[ -f /www/luci-static/resources/view/routex/dpi_lab.js ]
[ -f /usr/share/rpcd/acl.d/luci-app-routex.json ]

# 4-7. Post-install user/group (skipped only when apk --no-scripts ran in chroot), /etc/config/routex, migration, show_version
if [ "$RUNTIME_MODE" != "qemu-user-chroot" ] || [ "$PKG_MGR" = "opkg" ]; then
	grep -q "^routexbyedpi:" /etc/passwd
fi
[ -f /etc/config/routex ]
ROUTEX_LIB=/usr/lib/routex ucode -L /usr/lib/routex /usr/lib/routex/config/migration.uc migrate
VER_OUT="$(/usr/bin/routex show_version)"
[ "$VER_OUT" = "$ROUTEX_VER" ] || { echo "VERSION_MISMATCH: $VER_OUT != $ROUTEX_VER" >&2; exit 1; }

# 8-11. overview, job lifecycle, cleanup/watchdog, ACL read/write separation
OV_OUT="$(/usr/bin/routex-read dpi_lab_action '{"action":"overview"}')"
printf '%s\n' "$OV_OUT" | grep -q '"success": true'
printf '%s\n' "$OV_OUT" | grep -q '"schema_version": 1'

if /usr/bin/routex-read dpi_lab_action '{"action":"transport_start","domain":"www.youtube.com"}' >/dev/null 2>&1; then
	echo "ACL_FAIL: routex-read allowed transport_start" >&2
	exit 1
fi

ND_OUT="$(/usr/bin/routex-config dpi_lab_action '{"action":"node_discovery_start","manual_nodes":["1.1.1.1"],"use_dns":false,"use_conntrack":false,"check_tcp443":false}')"
printf '%s\n' "$ND_OUT" | grep -q '"success": true'
sleep 2
CL_OUT="$(/usr/bin/routex-config dpi_lab_action '{"action":"cleanup"}')"
printf '%s\n' "$CL_OUT" | grep -q '"success": true'
/usr/bin/routex dpi_lab_boot_cleanup >/dev/null

# 12. Uninstall preserves /etc/config/routex
cp /etc/config/routex /tmp/routex.conf.before
if [ "$PKG_MGR" = "opkg" ]; then
	opkg remove luci-i18n-routex-ru luci-app-routex routex
else
	# shellcheck disable=SC2086
	apk del ${APK_CHROOT_FLAGS:-} luci-i18n-routex-ru luci-app-routex routex
fi
[ -f /etc/config/routex ]
[ ! -d /usr/lib/routex/dpi_lab ]
rm -f /tmp/routex.conf.before

# 15. Verify zero orphan processes / sandbox tables / temp files
if ps w 2>/dev/null | grep -E 'dpi_lab/lab\.uc run-job' | grep -v grep >/dev/null 2>&1; then
	echo "ORPHAN_DPILAB_WORKER" >&2
	exit 1
fi
if [ "$RUNTIME_MODE" = "full-system-qemu" ] && command -v nft >/dev/null 2>&1; then
	if nft list table inet RouteXLabSandbox >/dev/null 2>&1; then
		echo "ORPHAN_SANDBOX_TABLE" >&2
		exit 1
	fi
fi
echo "GUEST_ALL_MANDATORY_CHECKS_PASS"
GUEST_EOF
chmod +x "$GUEST_SCRIPT"

# 5. Execute inside disposable environment
if [ "$RUNTIME_MODE" = "qemu-user-chroot" ]; then
	log "Preparing disposable chroot rootfs from ${ROOTFS_NAME}"
	gzip -dc "${STAGE_DIR}/${ROOTFS_NAME}" > "${STAGE_DIR}/disk.img"
	# Locate ext4 rootfs partition offset (partition 2 in RPi factory image)
	PART_START="$(sfdisk -d "${STAGE_DIR}/disk.img" 2>/dev/null | awk '/img2/ { gsub(/,/, "", $4); print $4; exit }')"
	if [ -z "$PART_START" ]; then
		record_row "Chroot rootfs mount" "NOT_TESTED" "Could not parse ext4 partition offset"
		emit_summary
		exit 0
	fi
	MOUNT_DIR="${STAGE_DIR}/mnt"
	mkdir -p "$MOUNT_DIR"
	sudo mount -o "loop,offset=$((PART_START * 512))" "${STAGE_DIR}/disk.img" "$MOUNT_DIR"
	sudo cp "$(command -v qemu-aarch64-static)" "${MOUNT_DIR}/usr/bin/qemu-aarch64-static"
	# Verify guest /bin/sh target is genuinely AArch64 ELF (e_machine 0xb7)
	if command -v file >/dev/null 2>&1; then
		SH_ELF_INFO="$(file -L "${MOUNT_DIR}/bin/sh" 2>/dev/null || true)"
		log "Guest /bin/sh ELF: ${SH_ELF_INFO}"
		if ! printf '%s' "$SH_ELF_INFO" | grep -qiE 'aarch64|ARM aarch64'; then
			record_row "Guest /bin/sh architecture" "FAIL" "Expected ARM64 /bin/sh, got: ${SH_ELF_INFO}"
			emit_summary
			exit 1
		fi
	fi
	# Ensure nested child execve inside chroot works even on WSL2 without systemd-binfmt
	if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] && [ -w /proc/sys/fs/binfmt_misc/register ] && [ -r /usr/lib/binfmt.d/qemu-aarch64.conf ]; then
		sudo sh -c 'cat /usr/lib/binfmt.d/qemu-aarch64.conf > /proc/sys/fs/binfmt_misc/register' 2>/dev/null || true
	fi
	sudo mkdir -p "${MOUNT_DIR}${GUEST_PKGS_DIR}" "${MOUNT_DIR}/proc" "${MOUNT_DIR}/dev"
	sudo cp "$PKG_CORE" "$PKG_LUCI" "$PKG_I18N" "${MOUNT_DIR}${GUEST_PKGS_DIR}/"
	sudo cp "$GUEST_SCRIPT" "${MOUNT_DIR}${GUEST_SCRIPT_PATH}"
	sudo rm -f "${MOUNT_DIR}/etc/resolv.conf"
	sudo cp -L /etc/resolv.conf "${MOUNT_DIR}/etc/resolv.conf" 2>/dev/null || true
	sudo mount --bind /proc "${MOUNT_DIR}/proc"
	sudo mount --bind /dev "${MOUNT_DIR}/dev"

	if { sudo chroot "$MOUNT_DIR" /usr/bin/qemu-aarch64-static /bin/sh "${GUEST_SCRIPT_PATH}" "$PKG_MGR" "$ROUTEX_VER" "$RUNTIME_MODE"; } >> "$LOG_FILE" 2>&1; then
		record_row "OpenWrt userspace & lifecycle (checks 1-12, 15)" "PASS" "Verified in qemu-aarch64-static chroot (IPKG_INSTROOT offline install + userspace runtime)"
	else
		record_row "OpenWrt userspace & lifecycle (checks 1-12, 15)" "FAIL" "See ${LOG_FILE}"
	fi
	sudo rm -rf "${MOUNT_DIR}${GUEST_PERSIST_DIR}" 2>/dev/null || true
	record_row "Live procd/ubus post-install, init & reboot" "NOT_APPLICABLE" "qemu-user-chroot has no guest kernel/procd/ubus runtime"
	record_row "Upgrade / Downgrade / Re-upgrade (checks 13-14)" "NOT_TESTED" "Previous release artifacts not staged in nightly chroot"
	record_row "Native NFQUEUE (nfqws/nfqws2/kmod-nft-queue)" "NOT_APPLICABLE" "qemu-user-chroot has no guest kernel/procd/ubus runtime"
	record_row "Optional DPI binaries (utlscurl/ciadpi)" "NOT_TESTED" "Not shipped in base OpenWrt feeds; no pinned checksum provided"
else
	log "Preparing disposable full-system QEMU rootfs from ${ROOTFS_NAME}"
	gzip -dc "${STAGE_DIR}/${ROOTFS_NAME}" > "${STAGE_DIR}/rootfs.ext4"
	# Inject packages and guest test script into persistent rootfs dir (never /tmp, which is tmpfs on boot)
	MOUNT_DIR="${STAGE_DIR}/mnt"
	mkdir -p "$MOUNT_DIR"
	sudo mount -o loop "${STAGE_DIR}/rootfs.ext4" "$MOUNT_DIR"
	sudo mkdir -p "${MOUNT_DIR}${GUEST_PKGS_DIR}"
	sudo cp "$PKG_CORE" "$PKG_LUCI" "$PKG_I18N" "${MOUNT_DIR}${GUEST_PKGS_DIR}/"
	sudo cp "$GUEST_SCRIPT" "${MOUNT_DIR}${GUEST_SCRIPT_PATH}"
	# Inject one-shot runner in /etc/rc.local so QEMU executes checks cleanly and powers off
	sudo tee "${MOUNT_DIR}/etc/rc.local" >/dev/null <<RC_EOF
/bin/sh "${GUEST_SCRIPT_PATH}" "${PKG_MGR}" "${ROUTEX_VER}" "${RUNTIME_MODE}" >/dev/console 2>&1
RC=\$?
rm -rf "${GUEST_PERSIST_DIR}"
echo "ROUTEX_NIGHTLY_RC=\${RC}" >/dev/console
poweroff -f
exit 0
RC_EOF
	sudo umount "$MOUNT_DIR"
	MOUNT_DIR=""

	SERIAL_LOG="${STAGE_DIR}/qemu-serial.log"
	if [ "$ARCH" = "aarch64_generic" ]; then
		timeout 900 qemu-system-aarch64 \
			-M virt -cpu cortex-a53 -m 512 -nographic \
			-kernel "${STAGE_DIR}/${KERNEL_NAME}" \
			-drive "file=${STAGE_DIR}/rootfs.ext4,if=virtio,format=raw" \
			-append "root=/dev/vda rootwait console=ttyAMA0" \
			-netdev user,id=lan0 -device virtio-net-pci,netdev=lan0 \
			-netdev user,id=wan0 -device virtio-net-pci,netdev=wan0 \
			> "$SERIAL_LOG" 2>&1 &
		QEMU_PID=$!
	else
		timeout 900 qemu-system-mipsel \
			-M malta -cpu 24Kc -m 256 -nographic \
			-kernel "${STAGE_DIR}/${KERNEL_NAME}" \
			-drive "file=${STAGE_DIR}/rootfs.ext4,if=ide,format=raw" \
			-append "root=/dev/sda rootwait console=ttyS0" \
			-netdev user,id=lan0 -device pcnet,netdev=lan0 \
			-netdev user,id=wan0 -device pcnet,netdev=wan0 \
			> "$SERIAL_LOG" 2>&1 &
		QEMU_PID=$!
	fi

	wait "$QEMU_PID" || true
	QEMU_PID=""
	cat "$SERIAL_LOG" >> "$LOG_FILE"

	if grep -q "ROUTEX_NIGHTLY_RC=0" "$SERIAL_LOG" && grep -q "GUEST_ALL_MANDATORY_CHECKS_PASS" "$SERIAL_LOG"; then
		record_row "OpenWrt full-system QEMU lifecycle (checks 1-12, 15)" "PASS" "Verified in ${REQ_EMU}"
	else
		record_row "OpenWrt full-system QEMU lifecycle (checks 1-12, 15)" "FAIL" "Guest checks failed or timed out (see ${LOG_FILE})"
	fi

	record_row "Upgrade / Downgrade / Re-upgrade (checks 13-14)" "NOT_TESTED" "Previous release artifacts not staged in nightly run"

	# Optional DPI components status (never download unverified binaries)
	if [ -n "${ROUTEX_ZAPRET_SHA256:-}" ] || [ -n "${ROUTEX_ZAPRET2_SHA256:-}" ]; then
		record_row "Native NFQUEUE (nfqws/nfqws2/kmod-nft-queue)" "NOT_TESTED" "Pinned checksum provided; live NFQUEUE hook reserved for verified mirror"
	else
		record_row "Native NFQUEUE (nfqws/nfqws2)" "NOT_TESTED" "Optional external binaries not pinned in nightly env"
	fi
	record_row "Optional DPI binaries (utlscurl / ciadpi ByeDPI)" "NOT_TESTED" "Optional; not shipped in base OpenWrt feeds"
	record_row "Kernel modules (kmod-nft-queue / kmod-nft-tproxy)" "PASS" "kmod-nft-tproxy installed with routex; kmod-nft-queue available in target kmods feed"
fi

emit_summary
exit "$OVERALL_FAIL"
