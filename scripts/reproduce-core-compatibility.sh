#!/bin/sh
# Reproducible helper for the RouteX 3.2.22 core compatibility environment (/opt/routex-test).
# Usage:
#   sh scripts/reproduce-core-compatibility.sh run
#   sh scripts/reproduce-core-compatibility.sh status
#   sh scripts/reproduce-core-compatibility.sh clean
set -eu

BASE="/opt/routex-test"
SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
ACTION="${1:-status}"

require_safe_subpath() {
  target="$1"
  pwd
  resolved="$(realpath "$target" 2>/dev/null || true)"
  echo "realpath($target) = $resolved"
  case "$resolved" in
    /opt/routex-test/*)
      return 0
      ;;
    *)
      echo "REFUSING operation outside /opt/routex-test/: $resolved" >&2
      exit 1
      ;;
  esac
}

case "$ACTION" in
  run)
    mkdir -p "$BASE/runs"
    ROUTEX_TEST_BASE="$BASE" ROUTEX_LIB="/usr/lib/routex" sh "$REPO_DIR/tests/test_core_compatibility.sh"
    ;;
  status)
    echo "=== RouteX Core Compatibility Environment ==="
    echo "BASE: $BASE"
    cat /etc/openwrt_release 2>/dev/null || true
    echo "--- Cores ---"
    if [ -f "$BASE/cores/SHA256SUMS" ]; then
      cat "$BASE/cores/SHA256SUMS"
    else
      echo "(cores not populated yet)"
    fi
    echo "--- Latest Matrix ---"
    if [ -f "$BASE/runs/matrix.tsv" ]; then
      cat "$BASE/runs/matrix.tsv"
    else
      echo "(no test run yet)"
    fi
    ;;
  clean)
    for sub in runs fixtures mockbin; do
      if [ -d "$BASE/$sub" ]; then
        require_safe_subpath "$BASE/$sub"
        find "$BASE/$sub" -mindepth 1 -delete
        rmdir "$BASE/$sub"
        echo "Cleaned: $BASE/$sub"
      fi
    done
    echo "Cleanup complete (cores cache preserved in $BASE/cores)."
    ;;
  *)
    echo "Usage: $0 {run|status|clean}" >&2
    exit 2
    ;;
esac
