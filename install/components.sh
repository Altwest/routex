#!/bin/sh
# shellcheck shell=dash
# Optional DPI component (zapret, zapret2, byedpi) install/remove helpers.

routex_component_is_supported() {
	case "${1:-}" in
		zapret|zapret2|byedpi) return 0 ;;
		*) return 1 ;;
	esac
}

routex_component_install_file() {
	_pm="${1:-}"
	_comp="${2:-}"
	_file="${3:-}"
	_expected_ver="${4:-}"
	routex_component_is_supported "$_comp" || return 1
	[ -f "$_file" ] || return 1
	pm_backend_install_file "$_pm" "$_file" || return 1
	if [ -n "$_expected_ver" ]; then
		routex_verify_pkg_version "$_pm" "$_comp" "$_expected_ver" || return 1
	fi
	return 0
}

# Idempotent removal: succeeds with 0 if already removed.
routex_component_remove() {
	_pm="${1:-}"
	_comp="${2:-}"
	routex_component_is_supported "$_comp" || return 1
	if ! pm_backend_installed "$_pm" "$_comp"; then
		return 0
	fi
	pm_backend_remove "$_pm" "$_comp" || return 1
	! pm_backend_installed "$_pm" "$_comp"
}
