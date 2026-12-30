#!/bin/sh
# shellcheck shell=dash
# Routing core selection (sing-box vs tachyon-core) and compatibility guard.

routex_core_validate_choice() {
	case "${1:-}" in
		sing-box|tachyon-core) return 0 ;;
		*) return 2 ;;
	esac
}

routex_core_check_compat() {
	_engine="${1:-}"
	_host_arch="${2:-}"
	_cand_arch="${3:-}"
	_host_ext="${4:-}"
	_cand_ext="${5:-}"

	routex_core_validate_choice "$_engine" || return 1
	if [ -n "$_host_arch" ] && [ -n "$_cand_arch" ] && [ "$_cand_arch" != "all" ] && [ "$_cand_arch" != "$_host_arch" ]; then
		return 1
	fi
	if [ -n "$_host_ext" ] && [ -n "$_cand_ext" ] && [ "$_cand_ext" != "tar.gz" ] && [ "$_cand_ext" != "$_host_ext" ]; then
		return 1
	fi
	return 0
}
