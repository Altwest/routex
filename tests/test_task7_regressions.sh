#!/bin/sh
# shellcheck shell=dash
# Regression tests for Task 7 (F-01, F-03, F-06).
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
LIB_DIR="${ROUTEX_LIB:-$REPO_ROOT/routex/files/usr/lib/routex}"

PASS=0
FAIL=0
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/routex-task7-reg.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1" >&2; }

echo "[*] 1. Testing F-01 postrm empty-dir cleanup safety..."
FAKE_ROOT="$TMP_DIR/root"
mkdir -p "$FAKE_ROOT/usr/lib/routex/sub1/sub2" "$FAKE_ROOT/usr/share/routex" "$FAKE_ROOT/etc/config"
printf 'keep-config\n' > "$FAKE_ROOT/etc/config/routex"
POSTRM="$TMP_DIR/postrm"
awk '/cat > "\$control_dir\/postrm" <<'\''EOF'\''/{p=1;next} p && /^EOF$/{exit} p{print}' "$REPO_ROOT/build.sh" > "$POSTRM"
chmod +x "$POSTRM"

IPKG_INSTROOT="$FAKE_ROOT" "$POSTRM" upgrade
if [ -d "$FAKE_ROOT/usr/lib/routex/sub1/sub2" ]; then ok "F-01: postrm upgrade keeps directories"; else bad "F-01: postrm upgrade removed dirs"; fi

mkdir -p "$FAKE_ROOT/usr/lib/routex/user-dir"
printf 'user-data\n' > "$FAKE_ROOT/usr/lib/routex/user-dir/keep.txt"
IPKG_INSTROOT="$FAKE_ROOT" "$POSTRM" remove
if [ ! -d "$FAKE_ROOT/usr/lib/routex/sub1" ]; then ok "F-01: postrm remove deletes empty RouteX subdir"; else bad "F-01: empty subdir left behind"; fi
if [ ! -d "$FAKE_ROOT/usr/share/routex" ]; then ok "F-01: postrm remove deletes empty /usr/share/routex"; else bad "F-01: /usr/share/routex left behind"; fi
if [ -f "$FAKE_ROOT/usr/lib/routex/user-dir/keep.txt" ]; then ok "F-01: postrm remove preserves non-empty dir with user file"; else bad "F-01: user file lost"; fi
if [ -f "$FAKE_ROOT/etc/config/routex" ]; then ok "F-01: postrm remove preserves /etc/config/routex"; else bad "F-01: /etc/config/routex lost"; fi

rm -f "$FAKE_ROOT/usr/lib/routex/user-dir/keep.txt"
IPKG_INSTROOT="$FAKE_ROOT" "$POSTRM" remove
if [ ! -d "$FAKE_ROOT/usr/lib/routex" ]; then ok "F-01: repeated postrm remove cleans remaining empty /usr/lib/routex"; else bad "F-01: /usr/lib/routex still exists"; fi

echo "[*] 2. Testing F-03 SB_VARIANT_STATE_FILE isolation in custom_rulesets.uc..."
if grep -q 'getenv("SB_VARIANT_STATE_FILE")' "$LIB_DIR/routing/custom_rulesets.uc"; then
	ok "F-03: custom_rulesets.uc reads SB_VARIANT_STATE_FILE"
else
	bad "F-03: custom_rulesets.uc missing SB_VARIANT_STATE_FILE"
fi

echo "[*] 3. Testing F-06 jq guard skips cleanly when jq is absent..."
NO_JQ_BIN="$TMP_DIR/no-jq-bin"
mkdir -p "$NO_JQ_BIN"
for d in /usr/bin /bin; do
	for b in sh dash awk grep sed cat rm mkdir mktemp chmod dirname basename pwd tr cut head tail wc; do
		if [ -x "$d/$b" ] && [ ! -e "$NO_JQ_BIN/$b" ]; then
			ln -s "$d/$b" "$NO_JQ_BIN/$b"
		fi
	done
done
OUT_NO_JQ=$(PATH="$NO_JQ_BIN" sh "$REPO_ROOT/tests/test_acl.sh" 2>&1)
RC_NO_JQ=$?
if [ "$RC_NO_JQ" -eq 0 ] && printf '%s\n' "$OUT_NO_JQ" | grep -q '\[SKIP\] jq not installed'; then
	ok "F-06: test_acl.sh prints [SKIP] and exits 0 when jq is absent"
else
	bad "F-06: unexpected result without jq (rc=$RC_NO_JQ out=$OUT_NO_JQ)"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
