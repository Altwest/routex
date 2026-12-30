#!/bin/sh
# shellcheck shell=dash
# Output formatting, standard exit codes, and secret redaction for RouteX installer.

export ROUTEX_EXIT_OK=0
export ROUTEX_EXIT_GENERAL=1
export ROUTEX_EXIT_USAGE=2
export ROUTEX_EXIT_PKG_FAIL=3
export ROUTEX_EXIT_HEALTH_FAIL=4

routex_install_redact() {
	printf '%s' "${1:-}" | sed -E \
		-e 's#(vless|vmess|trojan|ss|hysteria2|tuic|wireguard)://[^[:space:]"'\'']+#[REDACTED_URI]#g' \
		-e 's#(https?://[^/[:space:]"'\'']+)/[^[:space:]"'\'']+#\1/[REDACTED]#g' \
		-e 's#((token|secret|password|passwd|key|auth)[[:space:]]*[=:][[:space:]]*)[^[:space:]&;,"'\'']+#\1[REDACTED]#gi'
}

routex_install_result_line() {
	_status="${1:-error}"
	_code="${2:-1}"
	_msg="$(routex_install_redact "${3:-}")"
	printf 'status=%s exit_code=%s message=%s\n' "$_status" "$_code" "$_msg"
}
