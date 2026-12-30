#!/bin/sh
# shellcheck shell=dash
# SHA-256 computation and offline/release manifest verification for RouteX installer.

routex_sha256_file() {
	_path="${1:-}"
	[ -f "$_path" ] || return 1
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$_path" 2>/dev/null | awk '{print $1}'
		return 0
	fi
	if command -v openssl >/dev/null 2>&1; then
		openssl dgst -sha256 "$_path" 2>/dev/null | awk '{print $NF}'
		return 0
	fi
	return 1
}

routex_verify_manifest_entry() {
	_manifest="${1:-}"
	_file="${2:-}"
	_name="${3:-}"
	[ -f "$_manifest" ] || return 1
	[ -f "$_file" ] || return 1
	[ -n "$_name" ] || _name="$(basename "$_file")"

	_expected="$(awk -v target="$_name" '
		{
			f = $2
			sub(/^\*/, "", f)
			sub(/^.*\//, "", f)
			if (f == target) { print tolower($1); exit 0 }
		}
	' "$_manifest")"
	[ -n "$_expected" ] || return 1

	_actual="$(routex_sha256_file "$_file" | tr '[:upper:]' '[:lower:]')"
	[ -n "$_actual" ] || return 1
	[ "$_actual" = "$_expected" ]
}

routex_verify_offline_bundle() {
	_dir="${1:-}"
	_ver="${2:-}"
	_ext="${3:-ipk}"
	[ -d "$_dir" ] || return 1
	[ -f "$_dir/SHA256SUMS" ] || return 1
	for _pkg in "routex_${_ver}.${_ext}" "luci-app-routex_${_ver}.${_ext}"; do
		[ -f "$_dir/$_pkg" ] || return 1
		routex_verify_manifest_entry "$_dir/SHA256SUMS" "$_dir/$_pkg" "$_pkg" || return 1
	done
	if [ -f "$_dir/luci-i18n-routex-ru_${_ver}.${_ext}" ]; then
		routex_verify_manifest_entry "$_dir/SHA256SUMS" "$_dir/luci-i18n-routex-ru_${_ver}.${_ext}" "luci-i18n-routex-ru_${_ver}.${_ext}" || return 1
	fi
	return 0
}
