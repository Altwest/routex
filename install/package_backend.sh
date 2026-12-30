#!/bin/sh
# shellcheck shell=dash
# Unified package manager interface dispatching to opkg_backend.sh or apk_backend.sh.

pm_backend_detect() {
	if [ -n "${ROUTEX_PM_OVERRIDE:-}" ]; then
		printf '%s\n' "$ROUTEX_PM_OVERRIDE"
		return 0
	fi
	if command -v apk >/dev/null 2>&1; then
		printf 'apk\n'
		return 0
	fi
	if command -v opkg >/dev/null 2>&1; then
		printf 'opkg\n'
		return 0
	fi
	return 1
}

pm_backend_ext() {
	case "${1:-}" in
		apk) printf 'apk\n' ;;
		opkg) printf 'ipk\n' ;;
		*) return 1 ;;
	esac
}

pm_backend_installed() {
	_pm="${1:-}"
	_pkg="${2:-}"
	case "$_pm" in
		apk) apk_backend_installed "$_pkg" ;;
		opkg) opkg_backend_installed "$_pkg" ;;
		*) return 1 ;;
	esac
}

pm_backend_version() {
	_pm="${1:-}"
	_pkg="${2:-}"
	case "$_pm" in
		apk) apk_backend_version "$_pkg" ;;
		opkg) opkg_backend_version "$_pkg" ;;
		*) return 1 ;;
	esac
}

pm_backend_install_file() {
	_pm="${1:-}"
	_file="${2:-}"
	case "$_pm" in
		apk) apk_backend_install_file "$_file" ;;
		opkg) opkg_backend_install_file "$_file" ;;
		*) return 1 ;;
	esac
}

pm_backend_remove() {
	_pm="${1:-}"
	_pkg="${2:-}"
	case "$_pm" in
		apk) apk_backend_remove "$_pkg" ;;
		opkg) opkg_backend_remove "$_pkg" ;;
		*) return 1 ;;
	esac
}
