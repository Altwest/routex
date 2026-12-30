#!/bin/sh
# shellcheck shell=dash
# Release version resolution and package filename helpers for RouteX installer.

routex_release_version_from_json() {
	_file="${1:-}"
	[ -f "$_file" ] || return 1
	sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' "$_file" | head -n 1
}

routex_release_pkg_filename() {
	_pkg="${1:-}"
	_ver="${2:-}"
	_ext="${3:-ipk}"
	printf '%s_%s.%s\n' "$_pkg" "$_ver" "$_ext"
}
