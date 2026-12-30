#!/bin/sh
# shellcheck shell=dash
# apk package manager backend (OpenWrt 25.12+).

apk_backend_installed() {
	_pkg="${1:-}"
	apk info -e "$_pkg" >/dev/null 2>&1
}

apk_backend_version() {
	_pkg="${1:-}"
	apk info -e "$_pkg" >/dev/null 2>&1 || return 0
	apk list --installed "$_pkg" 2>/dev/null | awk -v p="$_pkg" '
		$1 ~ "^" p "-" {
			sub("^" p "-", "", $1)
			print $1
			exit 0
		}
	'
}

apk_backend_install_file() {
	_file="${1:-}"
	[ -f "$_file" ] || return 1
	apk add --allow-untrusted "$_file"
}

apk_backend_remove() {
	_pkg="${1:-}"
	if ! apk_backend_installed "$_pkg"; then
		return 0
	fi
	apk del "$_pkg"
}
