#!/bin/sh
# shellcheck shell=dash
#
# Prepare an official HTTPS / jsDelivr-compatible RouteX mirror directory
# from a locally built and signed release directory.
#
# Usage:
#   scripts/prepare-mirror.sh VERSION DIST_DIR MIRROR_DIR
#
# Environment:
#   ROUTEX_SIGNING_PUBKEY   Path to trusted usign or PEM public key (optional if
#                           DIST_DIR/release-signing.pub or repo key exists)
#
# This script operates strictly locally and never publishes anything to the internet.

set -eu

usage() {
	cat >&2 <<'EOF'
Usage: scripts/prepare-mirror.sh VERSION DIST_DIR MIRROR_DIR

Prepares <MIRROR_DIR>/releases/<VERSION>/ and updates <MIRROR_DIR>/latest/release.json
after verifying required artifacts, SHA-256 checksums, and SHA256SUMS.sig signature.
EOF
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
	usage
	exit 0
fi

if [ $# -ne 3 ]; then
	usage
	exit 2
fi

VERSION="$1"
DIST_DIR="$2"
MIRROR_DIR="$3"

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)

case "$VERSION" in
'' | *[!0-9A-Za-z._-]* | *..* | */*)
	echo "ERROR: Invalid VERSION: $VERSION" >&2
	exit 2
	;;
esac

if [ ! -d "$DIST_DIR" ]; then
	echo "ERROR: DIST_DIR does not exist: $DIST_DIR" >&2
	exit 1
fi

if [ -z "$MIRROR_DIR" ]; then
	echo "ERROR: MIRROR_DIR must not be empty" >&2
	exit 2
fi

REQUIRED_FILES="
release.json
SHA256SUMS
SHA256SUMS.sig
install.sh
routex_${VERSION}.ipk
routex_${VERSION}.apk
luci-app-routex_${VERSION}.ipk
luci-app-routex_${VERSION}.apk
luci-i18n-routex-ru_${VERSION}.ipk
luci-i18n-routex-ru_${VERSION}.apk
"

# Files that must be covered by SHA256SUMS (all required artifacts except SHA256SUMS itself and its signature)
CHECKSUM_FILES="
release.json
install.sh
routex_${VERSION}.ipk
routex_${VERSION}.apk
luci-app-routex_${VERSION}.ipk
luci-app-routex_${VERSION}.apk
luci-i18n-routex-ru_${VERSION}.ipk
luci-i18n-routex-ru_${VERSION}.apk
"

compute_sha256() {
	local f="$1"
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$f" | awk '{ print tolower($1) }'
	elif command -v openssl >/dev/null 2>&1; then
		openssl dgst -sha256 "$f" | awk '{ print tolower($NF) }'
	else
		echo "ERROR: Neither sha256sum nor openssl is available" >&2
		return 1
	fi
}

resolve_pubkey() {
	if [ -n "${ROUTEX_SIGNING_PUBKEY:-}" ]; then
		[ -s "$ROUTEX_SIGNING_PUBKEY" ] || {
			echo "ERROR: ROUTEX_SIGNING_PUBKEY does not exist or is empty: $ROUTEX_SIGNING_PUBKEY" >&2
			return 1
		}
		printf '%s' "$ROUTEX_SIGNING_PUBKEY"
		return 0
	fi
	if [ -s "$DIST_DIR/release-signing.pub" ]; then
		printf '%s' "$DIST_DIR/release-signing.pub"
		return 0
	fi
	if [ -s "$REPO_ROOT/routex/files/etc/routex/release-signing.pub" ]; then
		printf '%s' "$REPO_ROOT/routex/files/etc/routex/release-signing.pub"
		return 0
	fi
	echo "ERROR: No trusted signing public key found (set ROUTEX_SIGNING_PUBKEY or provide release-signing.pub)" >&2
	return 1
}

verify_signature() {
	local sums="$1" sig="$2" pubkey="$3" is_pem=0
	if [ ! -s "$sums" ] || [ ! -s "$sig" ]; then
		echo "ERROR: SHA256SUMS or SHA256SUMS.sig is missing or empty" >&2
		return 1
	fi
	if grep -q 'BEGIN PUBLIC KEY' "$pubkey" 2>/dev/null; then
		is_pem=1
	fi
	if [ "$is_pem" = 1 ]; then
		if ! command -v openssl >/dev/null 2>&1; then
			echo "ERROR: openssl is required to verify PEM signature" >&2
			return 1
		fi
		openssl dgst -sha256 -verify "$pubkey" -signature "$sig" "$sums" >/dev/null 2>&1
		return $?
	fi
	if command -v usign >/dev/null 2>&1; then
		usign -V -m "$sums" -x "$sig" -p "$pubkey" >/dev/null 2>&1
		return $?
	elif command -v openssl >/dev/null 2>&1; then
		openssl dgst -sha256 -verify "$pubkey" -signature "$sig" "$sums" >/dev/null 2>&1
		return $?
	fi
	echo "ERROR: Neither usign nor openssl is available to verify SHA256SUMS.sig" >&2
	return 1
}

# 1. Verify all required files exist and are non-empty in DIST_DIR
for f in $REQUIRED_FILES; do
	if [ ! -f "$DIST_DIR/$f" ] || [ ! -s "$DIST_DIR/$f" ]; then
		echo "ERROR: Missing or empty required release artifact: $DIST_DIR/$f" >&2
		exit 1
	fi
done

# 2. Verify release.json version matches VERSION
rel_ver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$DIST_DIR/release.json" | head -n 1 || true)
if [ "$rel_ver" != "$VERSION" ]; then
	echo "ERROR: release.json version ('$rel_ver') does not match VERSION ('$VERSION')" >&2
	exit 1
fi

# 3. Verify SHA256SUMS.sig signature with trusted public key
PUBKEY=$(resolve_pubkey) || exit 1
if ! verify_signature "$DIST_DIR/SHA256SUMS" "$DIST_DIR/SHA256SUMS.sig" "$PUBKEY"; then
	echo "ERROR: Manifest signature verification failed for $DIST_DIR/SHA256SUMS.sig" >&2
	exit 1
fi

# 4. Verify SHA-256 of every required file against signed SHA256SUMS
for f in $CHECKSUM_FILES; do
	expected=$(awk -v n="$f" '$2 == n || $2 == "*" n { print tolower($1); exit }' "$DIST_DIR/SHA256SUMS")
	if [ -z "$expected" ]; then
		echo "ERROR: Missing SHA256SUMS entry for $f" >&2
		exit 1
	fi
	actual=$(compute_sha256 "$DIST_DIR/$f")
	if [ -z "$actual" ] || [ "$actual" != "$expected" ]; then
		echo "ERROR: SHA-256 mismatch for $f (expected $expected, got $actual)" >&2
		exit 1
	fi
done

# 5. Stage files into MIRROR_DIR/releases/.staging-<VERSION>.$$ and verify again
mkdir -p "$MIRROR_DIR/releases" "$MIRROR_DIR/latest"
STAGE_DIR="$MIRROR_DIR/releases/.staging-${VERSION}.$$"
rm -rf -- "$STAGE_DIR"
trap 'rm -rf -- "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR"

for f in $REQUIRED_FILES; do
	cp -f -- "$DIST_DIR/$f" "$STAGE_DIR/$f"
done
if [ -f "$DIST_DIR/release-signing.pub" ] && [ -s "$DIST_DIR/release-signing.pub" ]; then
	cp -f -- "$DIST_DIR/release-signing.pub" "$STAGE_DIR/release-signing.pub"
fi

# 6. Atomically promote staged directory to releases/<VERSION> and update latest/release.json
TARGET_DIR="$MIRROR_DIR/releases/$VERSION"
rm -rf -- "$TARGET_DIR"
mv -- "$STAGE_DIR" "$TARGET_DIR"
trap - EXIT

TMP_LATEST="$MIRROR_DIR/latest/release.json.tmp.$$"
cp -f -- "$TARGET_DIR/release.json" "$TMP_LATEST"
mv -f -- "$TMP_LATEST" "$MIRROR_DIR/latest/release.json"

echo "[OK] Prepared mirror release $VERSION in $TARGET_DIR and updated $MIRROR_DIR/latest/release.json"
