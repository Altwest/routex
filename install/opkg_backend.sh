#!/bin/sh
# shellcheck shell=dash
# opkg package manager backend (supports --force-downgrade, status/version inspection).

opkg_backend_installed() {
	_pkg="${1:-}"
	_status="${ROUTEX_OPKG_STATUS_FILE:-${ROUTEX_ROOT:-}/usr/lib/opkg/status}"
	if [ -f "$_status" ]; then
		awk -v p="$_pkg" '
			$1 == "Package:" { cur = $2 }
			$1 == "Status:" && cur == p && /installed/ { found = 1; exit 0 }
			END { exit !found }
		' "$_status"
		return $?
	fi
	opkg status "$_pkg" 2>/dev/null | grep -q 'Status:.*installed'
}

opkg_backend_version() {
	_pkg="${1:-}"
	_status="${ROUTEX_OPKG_STATUS_FILE:-${ROUTEX_ROOT:-}/usr/lib/opkg/status}"
	if [ -f "$_status" ]; then
		awk -v p="$_pkg" '
			$1 == "Package:" { cur = $2; ver = ""; inst = 0 }
			$1 == "Version:" && cur == p { ver = $2 }
			$1 == "Status:" && cur == p && /installed/ { inst = 1 }
			/^$/ { if (cur == p && inst && ver != "" && !printed) { print ver; printed = 1; exit 0 } }
			END { if (cur == p && inst && ver != "" && !printed) print ver }
		' "$_status"
		return 0
	fi
	opkg status "$_pkg" 2>/dev/null | awk '$1 == "Version:" { print $2; exit 0 }'
}

opkg_backend_install_file() {
	_file="${1:-}"
	[ -f "$_file" ] || return 1
	opkg install --force-overwrite --force-reinstall --force-downgrade "$_file"
}

opkg_backend_remove() {
	_pkg="${1:-}"
	if ! opkg_backend_installed "$_pkg"; then
		return 0
	fi
	opkg remove --force-depends "$_pkg"
}
