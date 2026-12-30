#!/bin/sh
# shellcheck shell=dash
# Rollback orchestration after partial or failed RouteX installation.

routex_rollback_packages() {
	_pm="${1:-}"
	_prev_ver="${2:-}"
	_cfg_backup="${3:-}"
	_cfg_target="${4:-}"
	_cfg_sha="${5:-}"
	shift 5

	_rb_ok=1
	for _pkg_file in "$@"; do
		[ -n "$_pkg_file" ] || continue
		if [ ! -f "$_pkg_file" ]; then
			_rb_ok=0
			break
		fi
		if ! pm_backend_install_file "$_pm" "$_pkg_file"; then
			_rb_ok=0
			break
		fi
	done

	if [ "$_rb_ok" -eq 1 ] && [ -n "$_prev_ver" ]; then
		if ! routex_verify_pkg_version "$_pm" "routex" "$_prev_ver"; then
			_rb_ok=0
		fi
	fi

	if [ -n "$_cfg_backup" ] && [ -n "$_cfg_target" ]; then
		if ! routex_backup_restore "$_cfg_backup" "$_cfg_target" "$_cfg_sha"; then
			_rb_ok=0
		fi
	fi

	[ "$_rb_ok" -eq 1 ]
}
