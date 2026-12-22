#!/bin/sh
# Single-pass BusyBox awk streaming loader for large IPv4/IPv6 CIDR nftables sets.
# Streams batched `add element` commands into `nft -f -` via stdin to avoid Linux
# argv E2BIG limits and per-element nft invocations while keeping commits atomic.
set -eu

DEFAULT_BATCH_SIZE=1000
MAX_BATCH_SIZE=4096

usage() {
	printf '%s\n' \
		"Usage: stream_load.sh <emit|load> <4|6> <table> <set> <file> [batch_size] [--flush] [--mirror <table> <set>]" >&2
}

is_ident() {
	case "$1" in
		""|*[!A-Za-z0-9_]*) return 1 ;;
	esac
	return 0
}

is_pos_int() {
	case "$1" in
		""|*[!0-9]*) return 1 ;;
	esac
	[ "$1" -gt 0 ]
}

emit_stream() {
	family="$1"
	table="$2"
	set_name="$3"
	filepath="$4"
	batch_size="$5"
	do_flush="$6"
	mirror_table="$7"
	mirror_set="$8"

	awk \
		-v fam="$family" \
		-v tbl="$table" \
		-v sname="$set_name" \
		-v mtbl="$mirror_table" \
		-v msname="$mirror_set" \
		-v bsize="$batch_size" \
		-v do_flush="$do_flush" '
		function valid_v4(addr,    o, i) {
			if (split(addr, o, ".") != 4) return 0
			for (i = 1; i <= 4; i++) {
				if (o[i] !~ /^(0|[1-9][0-9]*)$/ || length(o[i]) > 3 || o[i] + 0 > 255) return 0
			}
			return 1
		}
		function valid_hextets(part,    h, n, i) {
			if (part == "") return 0
			n = split(part, h, ":")
			for (i = 1; i <= n; i++) {
				if (h[i] !~ /^[0-9a-fA-F]+$/ || length(h[i]) > 4) return -1
			}
			return n
		}
		function valid_v6(addr,    dc, left, right, tail_v4, last_c, tail, nl, nr, i) {
			if (index(addr, ":") == 0) return 0
			if (addr !~ /^[0-9a-fA-F:.]+$/) return 0
			if (index(addr, ":::") > 0) return 0
			tail_v4 = 0
			if (index(addr, ".") > 0) {
				last_c = 0
				for (i = length(addr); i >= 1; i--) {
					if (substr(addr, i, 1) == ":") { last_c = i; break }
				}
				if (last_c == 0) return 0
				tail = substr(addr, last_c + 1)
				if (!valid_v4(tail)) return 0
				tail_v4 = 2
				if (last_c >= 2 && substr(addr, last_c - 1, 2) == "::") {
					addr = substr(addr, 1, last_c)
				} else {
					addr = substr(addr, 1, last_c - 1)
				}
			}
			dc = index(addr, "::")
			if (dc > 0) {
				left = substr(addr, 1, dc - 1)
				right = substr(addr, dc + 2)
				if (index(right, "::") > 0) return 0
				if (substr(left, 1, 1) == ":" || substr(left, length(left), 1) == ":") return 0
				if (substr(right, 1, 1) == ":" || substr(right, length(right), 1) == ":") return 0
				nl = (left == "") ? 0 : valid_hextets(left)
				nr = (right == "") ? 0 : valid_hextets(right)
				if (nl < 0 || nr < 0) return 0
				return (nl + nr + tail_v4 <= 7)
			}
			if (substr(addr, 1, 1) == ":" || substr(addr, length(addr), 1) == ":") return 0
			nl = valid_hextets(addr)
			if (nl < 0) return 0
			return (nl + tail_v4 == 8)
		}
		function valid_entry_for(s, target_fam,    p, addr, pfx) {
			p = index(s, "/")
			if (p > 0) {
				addr = substr(s, 1, p - 1)
				pfx = substr(s, p + 1)
				if (index(pfx, "/") > 0) return 0
				if (pfx !~ /^(0|[1-9][0-9]*)$/) return 0
				if (target_fam == 4) return (valid_v4(addr) && length(pfx) <= 2 && pfx + 0 <= 32)
				if (target_fam == 6) return (valid_v6(addr) && length(pfx) <= 3 && pfx + 0 <= 128)
				return 0
			}
			if (target_fam == 4) return valid_v4(s)
			if (target_fam == 6) return valid_v6(s)
			return 0
		}
		function emit_flush_once() {
			if (do_flush == 1 && !emitted_flush) {
				printf "flush set inet %s %s\n", tbl, sname
				if (mtbl != "" && msname != "") {
					printf "flush set inet %s %s\n", mtbl, msname
				}
				emitted_flush = 1
			}
		}
		function flush_buf() {
			if (count > 0) {
				printf "add element inet %s %s { %s }\n", tbl, sname, buf
				if (mtbl != "" && msname != "") {
					printf "add element inet %s %s { %s }\n", mtbl, msname, buf
				}
				buf = ""
				count = 0
			}
		}
		BEGIN {
			buf = ""
			count = 0
			emitted_flush = 0
			valid_count = 0
			other_family_count = 0
			invalid_count = 0
			other_fam = (fam == 4) ? 6 : 4
		}
		{
			gsub(/\r/, "")
			sub(/^[ \t]+/, "")
			if ($0 == "" || substr($0, 1, 1) == "#" || substr($0, 1, 2) == "//") next
			sub(/[ \t]+#.*$/, "")
			sub(/[ \t]+\/\/.*$/, "")
			sub(/[ \t]+$/, "")
			if ($0 == "") next
			if (!valid_entry_for($0, fam)) {
				if (valid_entry_for($0, other_fam)) {
					other_family_count++
				} else {
					invalid_count++
				}
				next
			}
			elem = tolower($0)
			if (seen[elem]++) next
			emit_flush_once()
			valid_count++
			if (count == 0) {
				buf = elem
			} else {
				buf = buf ", " elem
			}
			count++
			if (count >= bsize) flush_buf()
		}
		END {
			flush_buf()
			if (invalid_count > 0) {
				printf "Warning: skipped %d invalid CIDR entries in %s\n", invalid_count, FILENAME > "/dev/stderr"
			}
			if (valid_count == 0) {
				if (do_flush == 1 || other_family_count == 0) {
					printf "Error: no valid IPv%s CIDR entries found in %s (skipped=%d)\n", fam, FILENAME, invalid_count > "/dev/stderr"
					exit 6
				}
			}
		}
	' "$filepath"
}

if [ $# -lt 5 ]; then
	usage
	exit 2
fi

MODE="$1"
FAMILY="$2"
TABLE="$3"
SET_NAME="$4"
FILEPATH="$5"
shift 5

BATCH_SIZE="${ROUTEX_NFT_BATCH_SIZE:-$DEFAULT_BATCH_SIZE}"
DO_FLUSH="0"
MIRROR_TABLE=""
MIRROR_SET=""

if [ $# -gt 0 ]; then
	case "$1" in
		--*) ;;
		*)
			BATCH_SIZE="$1"
			shift
			;;
	esac
fi

while [ $# -gt 0 ]; do
	case "$1" in
		--flush)
			DO_FLUSH="1"
			shift
			;;
		--mirror)
			if [ $# -lt 3 ]; then
				usage
				exit 2
			fi
			MIRROR_TABLE="$2"
			MIRROR_SET="$3"
			shift 3
			;;
		*)
			usage
			exit 2
			;;
	esac
done

case "$MODE" in
	emit|load) ;;
	*) usage; exit 2 ;;
esac

case "$FAMILY" in
	4|6) ;;
	*) printf '%s\n' "Invalid address family: $FAMILY (expected 4 or 6)" >&2; exit 2 ;;
esac

if ! is_ident "$TABLE" || ! is_ident "$SET_NAME"; then
	printf '%s\n' "Invalid nft table or set identifier" >&2
	exit 2
fi

if [ -n "$MIRROR_TABLE" ] || [ -n "$MIRROR_SET" ]; then
	if ! is_ident "$MIRROR_TABLE" || ! is_ident "$MIRROR_SET"; then
		printf '%s\n' "Invalid mirror nft table or set identifier" >&2
		exit 2
	fi
fi

if ! is_pos_int "$BATCH_SIZE"; then
	printf '%s\n' "Invalid batch size: $BATCH_SIZE" >&2
	exit 2
fi
if [ "$BATCH_SIZE" -gt "$MAX_BATCH_SIZE" ]; then
	BATCH_SIZE="$MAX_BATCH_SIZE"
fi

if [ -L "$FILEPATH" ] || [ ! -f "$FILEPATH" ] || [ ! -r "$FILEPATH" ]; then
	printf '%s\n' "Input file is missing, unreadable, or a symlink: $FILEPATH" >&2
	exit 3
fi

if [ "$MODE" = "emit" ]; then
	emit_stream "$FAMILY" "$TABLE" "$SET_NAME" "$FILEPATH" "$BATCH_SIZE" "$DO_FLUSH" "$MIRROR_TABLE" "$MIRROR_SET"
	exit $?
fi

# Atomic streaming load: pipe all batches into a single `nft -f -` transaction.
# If either awk or nft fails, return non-zero and nft rolls back atomically.
status_file=$(mktemp /tmp/routex-nft-stream.XXXXXX) || exit 4
chmod 600 "$status_file" 2>/dev/null || true
trap 'rm -f "$status_file"' EXIT INT TERM

(
	emit_rc=0
	emit_stream "$FAMILY" "$TABLE" "$SET_NAME" "$FILEPATH" "$BATCH_SIZE" "$DO_FLUSH" "$MIRROR_TABLE" "$MIRROR_SET" || emit_rc=$?
	printf '%s\n' "$emit_rc" >"$status_file"
) | nft -f -
nft_rc=$?

emit_rc=1
if [ -r "$status_file" ]; then
	emit_rc=$(cat "$status_file")
fi
rm -f "$status_file"

if [ "$emit_rc" != "0" ]; then
	printf '%s\n' "nft stream generation failed (exit=$emit_rc)" >&2
	exit 5
fi
if [ "$nft_rc" -ne 0 ]; then
	printf '%s\n' "nft -f - transaction failed (exit=$nft_rc)" >&2
	exit "$nft_rc"
fi
exit 0
