#!/bin/sh
# shellcheck shell=dash
# Atomic configuration backup, integrity validation, and safe restore helpers.

routex_backup_create() {
	_src="${1:-}"
	_dst="${2:-}"
	[ -s "$_src" ] || return 1
	_dir="$(dirname "$_dst")"
	mkdir -p "$_dir" 2>/dev/null || return 1
	_tmp="${_dst}.tmp.$$"
	if ! cp -f "$_src" "$_tmp" 2>/dev/null; then
		rm -f "$_tmp"
		return 1
	fi
	chmod 0600 "$_tmp" 2>/dev/null || true
	if ! mv -f "$_tmp" "$_dst" 2>/dev/null; then
		rm -f "$_tmp"
		return 1
	fi
	[ -s "$_dst" ]
}

routex_backup_validate() {
	_path="${1:-}"
	_expected_sha="${2:-}"
	[ -f "$_path" ] || return 1
	[ -s "$_path" ] || return 1
	if [ -n "$_expected_sha" ]; then
		_actual="$(routex_sha256_file "$_path" | tr '[:upper:]' '[:lower:]')"
		_exp="$(printf '%s' "$_expected_sha" | tr '[:upper:]' '[:lower:]')"
		[ -n "$_actual" ] && [ "$_actual" = "$_exp" ] || return 1
	fi
	return 0
}

# Never overwrites or deletes target if backup is missing, empty, or corrupted.
routex_backup_restore() {
	_backup="${1:-}"
	_target="${2:-}"
	_expected_sha="${3:-}"
	routex_backup_validate "$_backup" "$_expected_sha" || return 1
	_tmp="${_target}.restore.$$"
	if ! cp -f "$_backup" "$_tmp" 2>/dev/null; then
		rm -f "$_tmp"
		return 1
	fi
	chmod 0600 "$_tmp" 2>/dev/null || true
	if ! mv -f "$_tmp" "$_target" 2>/dev/null; then
		rm -f "$_tmp"
		return 1
	fi
	return 0
}
