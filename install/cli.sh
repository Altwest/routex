#!/bin/sh
# shellcheck shell=dash
# CLI argument validation and mode normalization helpers for RouteX installer.

routex_cli_is_supported_flag() {
	case "${1:-}" in
		--core|--sing-box|--tachyon-core|--version|--source|--mirror|--offline-dir|\
		--no-i18n|--lang|--preview-forkop|--dry-run|--migrate-forkop|--force-migrate-forkop|\
		--forkop-config|-y|--yes|--uninstall|--purge|--allow-unverified|--quiet|--recover-rollback|-h|--help)
			return 0
			;;
		*)
			return 1
			;;
	esac
}

routex_cli_validate_version_tag() {
	_ver="${1:-}"
	case "$_ver" in
		v[0-9]*) _ver="${_ver#v}" ;;
	esac
	printf '%s' "$_ver" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'
}

routex_cli_validate_mode_combo() {
	_mode="${1:-install}"
	_purge="${2:-0}"
	if [ "$_purge" = "1" ] && [ "$_mode" != "uninstall" ]; then
		return 2
	fi
	return 0
}
