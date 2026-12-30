#!/bin/sh
# shellcheck shell=dash
# Post-install verification of actual installed package versions and autostart state.

routex_verify_pkg_version() {
	_pm="${1:-}"
	_pkg="${2:-}"
	_expected="${3:-}"
	[ -n "$_pkg" ] && [ -n "$_expected" ] || return 1
	_actual="$(pm_backend_version "$_pm" "$_pkg" 2>/dev/null || true)"
	[ -n "$_actual" ] || return 1
	# Strip OpenWrt -rN revision suffix if expected has no -rN
	case "$_expected" in
		*-r[0-9]*)
			[ "$_actual" = "$_expected" ]
			;;
		*)
			_norm="${_actual%-r*}"
			[ "$_actual" = "$_expected" ] || [ "$_norm" = "$_expected" ]
			;;
	esac
}

# Verify every listed package matches expected version; never returns 0 on partial mismatch.
routex_verify_all_packages() {
	_pm="${1:-}"
	_expected="${2:-}"
	shift 2
	_checked=0
	for _pkg in "$@"; do
		[ -n "$_pkg" ] || continue
		_checked=$((_checked + 1))
		routex_verify_pkg_version "$_pm" "$_pkg" "$_expected" || return 1
	done
	[ "$_checked" -gt 0 ]
}

routex_verify_autostart_enabled() {
	_init="${1:-${ROUTEX_ROOT:-}/etc/init.d/routex}"
	[ -x "$_init" ] || return 1
	"$_init" enabled >/dev/null 2>&1
}
