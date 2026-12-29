#!/bin/sh
# Regression coverage for DNS failover reloads that keep the same core PID.
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT/routex/files/usr/lib/routex"

if ! command -v ucode >/dev/null 2>&1; then
	echo "[SKIP] ucode is required"
	exit 0
fi

ucode -c -o /dev/null "$LIB/service/state.uc"
ucode -c -o /dev/null "$LIB/service/lifecycle.uc"
echo "[PASS] DNS failover reload modules compile"

if ucode -L "$LIB" "$LIB/service/state.uc" sing-box-reload-same-pid-allowed-fixture 1 1; then
	echo "[PASS] same PID is accepted only when explicitly allowed and service is running"
else
	echo "[FAIL] same PID should be accepted for a live DNS failover reload" >&2
	exit 1
fi

if ucode -L "$LIB" "$LIB/service/state.uc" sing-box-reload-same-pid-allowed-fixture 1 0; then
	echo "[FAIL] same PID was accepted for a non-running service" >&2
	exit 1
else
	echo "[PASS] same PID is rejected when the service is not running"
fi

if ucode -L "$LIB" "$LIB/service/state.uc" sing-box-reload-same-pid-allowed-fixture 0 1; then
	echo "[FAIL] same PID was accepted without the DNS failover opt-in" >&2
	exit 1
else
	echo "[PASS] same PID remains rejected for strict reloads"
fi

grep -F '"dns-after", "1" ]' "$LIB/service/lifecycle.uc" >/dev/null
grep -F '"dns-restored", "1" ]' "$LIB/service/lifecycle.uc" >/dev/null
grep -F 'ARGV[4], ARGV[5]' "$LIB/service/state.uc" >/dev/null
echo "[PASS] DNS failover and restore paths use the opt-in"

echo "DNS_FAILOVER_RELOAD_REGRESSION=PASS"
