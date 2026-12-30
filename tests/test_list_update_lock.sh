#!/bin/sh

set -eu

ROOT_DIR=$(cd -- "$(dirname -- "$0")/.." && pwd)
UPDATES_UC="$ROOT_DIR/routex/files/usr/lib/routex/components/updates.uc"

fail() {
	printf '%s\n' "FAIL: $*" >&2
	exit 1
}

test -f "$UPDATES_UC" || fail "updates.uc is missing"

block=$(awk '
/^function finish_section_nft_collection\(/ { in_block=1 }
in_block { print }
in_block && /^function / && $0 !~ /^function finish_section_nft_collection\(/ { exit }
' "$UPDATES_UC")

case "$block" in
	*"acquire_runtime_lock(RELOAD_LOCK_DIR, true)"*) ;;
	*) fail "section list publication must wait for the reload lock" ;;
esac

case "$block" in
	*"acquire_runtime_lock(RELOAD_LOCK_DIR, false)"*)
		fail "section list publication must not fail immediately on a busy reload lock" ;;
esac

printf '%s\n' "LIST_UPDATE_RELOAD_LOCK_REGRESSION=PASS"

Nft_apply=$(cat "$ROOT_DIR/routex/files/usr/lib/routex/nft/apply.uc")
case "$Nft_apply" in
	*"let flush_section_sets = function"*"Retrying section subnet replacement"*) ;;
	*) fail "nft section replacement retry path is missing" ;;
esac

printf '%s\n' "LIST_UPDATE_NFT_RETRY_REGRESSION=PASS"
