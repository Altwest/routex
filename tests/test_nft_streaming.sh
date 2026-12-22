#!/bin/sh
# Local test suite for streaming nftables batch loader (57k+ IPv4 CIDR, IPv6,
# mixed/duplicate/empty/corrupt fixtures, >128KB, max batch size, block_leaks
# guard mirroring, flush+reload, error rollback, zero E2BIG / per-element calls).
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
LOADER="$ROOT_DIR/routex/files/usr/lib/routex/nft/stream_load.sh"
TMP=$(mktemp -d /tmp/routex-nft-stream-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT INT TERM

mkdir -p "$TMP/mockbin" "$TMP/fixtures" "$TMP/state"

# Stateful mock `nft`:
# - enforces `-f -` stdin mode (rejects large argv / per-element CLI adds)
# - logs every invocation & stdin payload
# - applies `flush set` and `add element` atomically only at EOF (rolls back on error)
cat >"$TMP/mockbin/nft" <<'EOF'
#!/bin/sh
state="$MOCK_NFT_STATE"
printf '%s\n' "$*" >>"$state/invocations.log"

if [ "$1" = "list" ] && [ "$2" = "table" ] && [ "$3" = "inet" ]; then
	[ -f "$state/table_$4" ] && exit 0
	exit 1
fi

if [ "$1" != "-f" ] || [ "$2" != "-" ]; then
	printf '%s\n' "MOCK_NFT_ERROR: non-stdin invocation: $*" >&2
	exit 99
fi

tx="$state/tx.$$"
cat >"$tx"
lines=$(wc -l <"$tx" | tr -d ' ')
bytes=$(wc -c <"$tx" | tr -d ' ')
printf '%s %s\n' "$lines" "$bytes" >>"$state/stdin_stats.log"

# Simulate failure mid-transaction -> atomic rollback (do NOT update committed state)
if [ -f "$state/fail_next" ]; then
	rm -f "$tx"
	exit 1
fi

# Commit transaction atomically into state/sets/<table_set>
awk -v sdir="$state/sets" '
	/^flush set inet / {
		key = $4 "_" $5
		flushed[key] = 1
		delete elems[key]
		next
	}
	/^add element inet / {
		key = $4 "_" $5
		l = index($0, "{")
		r = index($0, "}")
		if (l > 0 && r > l) {
			body = substr($0, l + 1, r - l - 1)
			n = split(body, arr, ",")
			for (i = 1; i <= n; i++) {
				gsub(/^[ \t]+|[ \t]+$/, "", arr[i])
				if (arr[i] != "") elems[key, arr[i]] = 1
			}
			touched[key] = 1
		}
	}
	END {
		for (k in flushed) {
			f = sdir "/" k
			printf "" > f
			close(f)
		}
		for (k in touched) {
			f = sdir "/" k
			for (ke in elems) {
				split(ke, parts, SUBSEP)
				if (parts[1] == k) print parts[2] >> f
			}
			close(f)
		}
	}
' "$tx"
cp "$tx" "$state/last_tx.nft"
rm -f "$tx"
exit 0
EOF
chmod +x "$TMP/mockbin/nft"
mkdir -p "$TMP/state/sets"

export PATH="$TMP/mockbin:$PATH"
export MOCK_NFT_STATE="$TMP/state"

# ------------------------------------------------------------------------------
# Generate test fixtures
# ------------------------------------------------------------------------------
echo "[*] Generating fixtures (57,000 IPv4 CIDR, large IPv6, mixed, duplicates, empty, corrupt)..."

# 1. 57,000 IPv4 CIDRs (> 800 KB, well above Linux 128 KB argv MAX_ARG_STRLEN)
awk 'BEGIN {
	n = 0
	for (a = 1; a <= 10 && n < 57000; a++) {
		for (b = 0; b <= 255 && n < 57000; b++) {
			for (c = 0; c <= 255 && n < 57000; c++) {
				printf "%d.%d.%d.0/24\n", a, b, c
				n++
			}
		}
	}
}' >"$TMP/fixtures/ipv4_57k.lst"
IPV4_SIZE=$(wc -c <"$TMP/fixtures/ipv4_57k.lst" | tr -d ' ')
[ "$IPV4_SIZE" -gt 131072 ] || { echo "[FAIL] ipv4_57k fixture must exceed 128 KB ($IPV4_SIZE)" >&2; exit 1; }

# 2. Large IPv6 list (5,000 CIDRs)
awk 'BEGIN {
	for (i = 0; i < 5000; i++) {
		printf "2001:db8:%x::/48\n", i
	}
}' >"$TMP/fixtures/ipv6_5k.lst"

# 3. Mixed + duplicates + empty lines + comments + corrupt CIDRs
cat >"$TMP/fixtures/mixed_dirty.lst" <<'EOF'

# Leading comment
  // Another comment

198.51.100.0/24
198.51.100.0/24
198.51.100.1 # inline comment
203.0.113.0/24 // inline comment
999.999.999.999/24
1.2.3.4/33
1.2.3.4/-1
not-an-ip
example.com
2001:db8::/32
2001:DB8::/32
2001:db8::1
::ffff:192.0.2.1
2001:db8::/129
2001:db8:::1/64
EOF

# ------------------------------------------------------------------------------
# Test 1: 57,000 IPv4 CIDRs streamed in single `nft -f -` transaction (no E2BIG)
# ------------------------------------------------------------------------------
echo "[*] Test 1: 57,000 IPv4 CIDRs via stdin (batch=1000)..."
: >"$TMP/state/invocations.log"
: >"$TMP/state/stdin_stats.log"
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/fixtures/ipv4_57k.lst" 1000
INVOC_COUNT=$(wc -l <"$TMP/state/invocations.log" | tr -d ' ')
[ "$INVOC_COUNT" -eq 1 ] || { echo "[FAIL] Expected exactly 1 nft -f - call, got $INVOC_COUNT" >&2; exit 1; }
grep -qx -- "-f -" "$TMP/state/invocations.log" || { echo "[FAIL] Expected nft -f -" >&2; exit 1; }
BATCH_LINES=$(awk '{print $1}' "$TMP/state/stdin_stats.log")
[ "$BATCH_LINES" -eq 57 ] || { echo "[FAIL] Expected 57 batch lines for 57k/1000, got $BATCH_LINES" >&2; exit 1; }
LOADED_V4=$(wc -l <"$TMP/state/sets/RouteXTable_routex_subnets" | tr -d ' ')
[ "$LOADED_V4" -eq 57000 ] || { echo "[FAIL] Expected 57000 loaded IPv4 CIDRs, got $LOADED_V4" >&2; exit 1; }
echo "[PASS] 57,000 IPv4 CIDRs ($IPV4_SIZE bytes) loaded in 1 atomic stdin call (57 batches, 0 E2BIG)"

# ------------------------------------------------------------------------------
# Test 2: Max batch size cap (4096) with 57,000 IPv4 CIDRs
# ------------------------------------------------------------------------------
echo "[*] Test 2: Max batch size cap (requested 99999 -> capped to 4096)..."
: >"$TMP/state/stdin_stats.log"
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/fixtures/ipv4_57k.lst" 99999 --flush
BATCH_LINES=$(awk '{print $1}' "$TMP/state/stdin_stats.log")
# 1 flush line + ceil(57000/4096)=14 batch lines = 15 lines
[ "$BATCH_LINES" -eq 15 ] || { echo "[FAIL] Expected 15 lines (1 flush + 14 batches of 4096), got $BATCH_LINES" >&2; exit 1; }
echo "[PASS] Max batch size cap (4096) and flush+reload verified"

# ------------------------------------------------------------------------------
# Test 3: Large IPv6 list (5,000 CIDRs)
# ------------------------------------------------------------------------------
echo "[*] Test 3: Large IPv6 list (5,000 CIDRs)..."
: >"$TMP/state/invocations.log"
sh "$LOADER" load 6 RouteXTable routex_subnets6 "$TMP/fixtures/ipv6_5k.lst" 1000 --flush
INVOC_COUNT=$(wc -l <"$TMP/state/invocations.log" | tr -d ' ')
[ "$INVOC_COUNT" -eq 1 ] || { echo "[FAIL] Expected 1 nft -f - call for IPv6" >&2; exit 1; }
LOADED_V6=$(wc -l <"$TMP/state/sets/RouteXTable_routex_subnets6" | tr -d ' ')
[ "$LOADED_V6" -eq 5000 ] || { echo "[FAIL] Expected 5000 IPv6 CIDRs, got $LOADED_V6" >&2; exit 1; }
echo "[PASS] 5,000 IPv6 CIDRs loaded via stdin"

# ------------------------------------------------------------------------------
# Test 4: Mixed file, duplicates, empty lines, comments, corrupt CIDRs (IPv4 & IPv6)
# ------------------------------------------------------------------------------
echo "[*] Test 4: Mixed/dirty file separation, deduplication, and invalid filtering..."
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/fixtures/mixed_dirty.lst" 1000 --flush
sh "$LOADER" load 6 RouteXTable routex_subnets6 "$TMP/fixtures/mixed_dirty.lst" 1000 --flush
V4_CLEAN=$(wc -l <"$TMP/state/sets/RouteXTable_routex_subnets" | tr -d ' ')
V6_CLEAN=$(wc -l <"$TMP/state/sets/RouteXTable_routex_subnets6" | tr -d ' ')
[ "$V4_CLEAN" -eq 3 ] || { echo "[FAIL] Expected 3 valid unique IPv4 entries, got $V4_CLEAN" >&2; exit 1; }
[ "$V6_CLEAN" -eq 3 ] || { echo "[FAIL] Expected 3 valid unique IPv6 entries, got $V6_CLEAN" >&2; exit 1; }
# Re-loading same file with --flush is idempotent
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/fixtures/mixed_dirty.lst" 1000 --flush
V4_RELOAD=$(wc -l <"$TMP/state/sets/RouteXTable_routex_subnets" | tr -d ' ')
[ "$V4_RELOAD" -eq 3 ] || { echo "[FAIL] Reload produced $V4_RELOAD entries instead of 3" >&2; exit 1; }
echo "[PASS] Mixed/dirty IPv4+IPv6 filtering, deduplication, and idempotent reload verified"

# ------------------------------------------------------------------------------
# Test 5: block_leaks / Guard table mirroring in same atomic transaction
# ------------------------------------------------------------------------------
echo "[*] Test 5: block_leaks / Guard table mirroring..."
touch "$TMP/state/table_RouteXGuard"
sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/fixtures/mixed_dirty.lst" 1000 --flush --mirror RouteXGuard guard_subnets
GUARD_V4=$(wc -l <"$TMP/state/sets/RouteXGuard_guard_subnets" | tr -d ' ')
[ "$GUARD_V4" -eq 3 ] || { echo "[FAIL] Guard mirror expected 3 IPv4 entries, got $GUARD_V4" >&2; exit 1; }
sh "$LOADER" load 6 RouteXTable routex_subnets6 "$TMP/fixtures/mixed_dirty.lst" 1000 --flush --mirror RouteXGuard guard_subnets6
GUARD_V6=$(wc -l <"$TMP/state/sets/RouteXGuard_guard_subnets6" | tr -d ' ')
[ "$GUARD_V6" -eq 3 ] || { echo "[FAIL] Guard mirror expected 3 IPv6 entries, got $GUARD_V6" >&2; exit 1; }
echo "[PASS] Atomic Guard mirroring (IPv4 + IPv6) verified"

# ------------------------------------------------------------------------------
# Test 6: Rollback on nft failure (previous set intact, no partial fill)
# ------------------------------------------------------------------------------
echo "[*] Test 6: Atomic rollback on nft failure..."
PREV_CONTENT=$(cat "$TMP/state/sets/RouteXTable_routex_subnets")
touch "$TMP/state/fail_next"
if sh "$LOADER" load 4 RouteXTable routex_subnets "$TMP/fixtures/ipv4_57k.lst" 1000 --flush >/dev/null 2>&1; then
	echo "[FAIL] Expected non-zero exit when nft fails" >&2
	exit 1
fi
rm -f "$TMP/state/fail_next"
AFTER_CONTENT=$(cat "$TMP/state/sets/RouteXTable_routex_subnets")
[ "$PREV_CONTENT" = "$AFTER_CONTENT" ] || { echo "[FAIL] Set was partially modified after nft failure" >&2; exit 1; }
echo "[PASS] Atomic rollback preserved previous set after nft failure"

echo "[PASS] All streaming nftables loader tests passed"
