#!/bin/sh
# shellcheck shell=dash
#
# Verifies LuCI rpcd ACL separation in luci-app-routex.json:
# - luci-app-routex-status: status-only (no UCI routex, no /tmp/all_system_backup.tar.gz)
# - luci-app-routex: RouteX UI & config (no /tmp/all_system_backup.tar.gz)
# - luci-app-routex-backup: privileged full /overlay backup export

set -eu

if ! command -v jq >/dev/null 2>&1; then
	echo "[SKIP] jq not installed (host-only JSON assertion dependency; not required by RouteX runtime)"
	exit 0
fi

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
ACL_FILE="$REPO_ROOT/luci-app-routex/root/usr/share/rpcd/acl.d/luci-app-routex.json"

jq empty "$ACL_FILE"

jq -e '
	has("luci-app-routex-status") and
	has("luci-app-routex") and
	has("luci-app-routex-backup") and
	(.["luci-app-routex-status"].read.uci == null) and
	(.["luci-app-routex-status"].read.file["/tmp/routex-backup/all_system_backup.tar.gz"] == null) and
	(.["luci-app-routex-status"].read.file["/usr/bin/routex-read"] == null) and
	(.["luci-app-routex"].read.file["/tmp/routex-backup/all_system_backup.tar.gz"] == null) and
	(.["luci-app-routex"].write.file["/usr/bin/routex-backup"] == null) and
	(.["luci-app-routex-backup"].read.file["/tmp/routex-backup/all_system_backup.tar.gz"] == ["read"]) and
	(.["luci-app-routex-backup"].write.file["/usr/bin/routex-backup"] == ["exec"]) and
	(.["luci-app-routex-backup"].write.file["/usr/bin/routex-config"] == null)
' "$ACL_FILE" >/dev/null

printf '[PASS] LuCI ACL separation verified (%s)\n' "$ACL_FILE"
