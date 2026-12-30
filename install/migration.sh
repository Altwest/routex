#!/bin/sh
# shellcheck shell=dash
# Forkop 2.0.0 -> RouteX migration guard and planning helpers.

routex_forkop_detect() {
	_cfg="${1:-${ROUTEX_ROOT:-}/etc/config/forkop}"
	[ -s "$_cfg" ]
}

# Refuse silent overwrite of existing /etc/config/routex unless --force-migrate-forkop is set.
routex_forkop_guard_existing_routex() {
	_routex_cfg="${1:-${ROUTEX_ROOT:-}/etc/config/routex}"
	_force="${2:-0}"
	if [ -s "$_routex_cfg" ] && [ "$_force" != "1" ]; then
		return 1
	fi
	return 0
}

routex_forkop_plan_mode() {
	_preview="${1:-0}"
	_migrate="${2:-0}"
	if [ "$_preview" = "1" ]; then
		printf 'preview\n'
	elif [ "$_migrate" = "1" ]; then
		printf 'migrate\n'
	else
		printf 'none\n'
	fi
}
