#!/bin/sh
# shellcheck shell=dash
#
# Installs, updates, migrates (from Trafira and Forkop 2.0.0), and removes RouteX on OpenWrt (opkg & apk).
#
# Options:
#   --core <engine>         Select routing core engine: sing-box or tachyon-core
#   --sing-box              Use sing-box as the routing core engine
#   --tachyon-core          Use tachyon-core (Dushnilin/tachyon-core) as the core engine
#   --version <tag>         Install a specific release version instead of latest
#   --source <mode>         Download source: auto|github|jsdelivr|gh-proxy|ghfast|mirror|offline
#   --mirror <url>          Official HTTPS mirror base URL
#   --offline-dir <path>    Local directory with signed RouteX release artifacts
#   --no-i18n               Skip installing Russian LuCI translation
#   --lang <ru|en>          Output language (default: auto from LuCI or ru)
#   --preview-forkop        Preview Forkop UCI 2.0.0 -> RouteX migration without modifying system
#   --dry-run               Alias for --preview-forkop when Forkop is detected
#   --migrate-forkop        Migrate installed Forkop UCI 2.0.0 configuration to RouteX
#   --forkop-config <path>  Path to Forkop UCI config file (default: /etc/config/forkop)
#   -y, --yes               Proceed without interactive confirmation prompt after preview
#   --uninstall             Remove RouteX packages (add --purge to remove /etc/config/routex)
#   --purge                 Remove RouteX configuration along with --uninstall
#   --allow-unverified      Skip mandatory SHA256SUMS verification (not recommended)
#   --quiet                 Minimize package manager console output
#   -h, --help              Show usage information
#
# Environment:
#   ROUTEX_REPO              GitHub repository (default: Altwest/routex)
#   ROUTEX_CORE              Preselect core engine: sing-box or tachyon-core
#   ROUTEX_SOURCE            Download source mode (default: auto)
#   ROUTEX_MIRROR_URL        Official HTTPS mirror base URL
#   ROUTEX_OFFLINE_DIR       Local directory with signed RouteX artifacts
#   ROUTEX_PROXY_MIRRORS     Extra proxy mirror base URLs (comma or space separated)
#   ROUTEX_DOWNLOAD_URL      Legacy mirror base URL for GitHub releases layout
#   ROUTEX_SIGNING_PUBKEY    Path to trusted usign/PEM public key for SHA256SUMS.sig
#   ROUTEX_REQUIRE_SIGNATURE Force (1) or disable (0) signature check (default: auto when key present)
#   TACHYON_CORE_REPO        GitHub repository for tachyon-core (default: Dushnilin/tachyon-core)
#   NO_COLOR                 Disable ANSI colors

set -u

ROUTEX_ROOT="${ROUTEX_ROOT:-}"
ROUTEX_REPO="${ROUTEX_REPO:-Altwest/routex}"
TACHYON_CORE_REPO="${TACHYON_CORE_REPO:-Dushnilin/tachyon-core}"
API_URL="${ROUTEX_API_URL:-https://api.github.com}"
GITHUB_BASE_URL="${ROUTEX_GITHUB_BASE_URL:-https://github.com}"
JSDELIVR_BASE_URL="${ROUTEX_JSDELIVR_BASE_URL:-https://cdn.jsdelivr.net/gh}"
JSDELIVR_REF="${ROUTEX_JSDELIVR_REF:-releases}"
GH_PROXY_BASE_URL="${ROUTEX_GH_PROXY_BASE_URL:-https://gh-proxy.com}"
GHFAST_BASE_URL="${ROUTEX_GHFAST_BASE_URL:-https://ghfast.top}"
MIRROR="${ROUTEX_DOWNLOAD_URL:-}"
SOURCE_MODE="${ROUTEX_SOURCE:-auto}"
SOURCE_EXPLICIT=0
[ -z "${ROUTEX_SOURCE:-}" ] || SOURCE_EXPLICIT=1
MIRROR_URL="${ROUTEX_MIRROR_URL:-}"
OFFLINE_DIR="${ROUTEX_OFFLINE_DIR:-}"
PROXY_MIRRORS="${ROUTEX_PROXY_MIRRORS:-}"
ACTIVE_SOURCE=""
RESOLVED_SOURCE=""
LAST_FETCH_ERROR=""
ROUTEX_DEFAULT_PUBKEY_PATH="${ROUTEX_DEFAULT_PUBKEY_PATH:-/etc/routex/release-signing.pub}"
ROUTEX_PREV_PUBKEY_PATH="${ROUTEX_PREV_PUBKEY_PATH:-/etc/routex/release-signing.prev.pub}"
ROUTEX_EMBEDDED_SIGNING_PUBKEY=""
LOG="${ROUTEX_INSTALL_LOG:-/tmp/routex-install.log}"
LOCK_DIR="${ROUTEX_LOCK_DIR:-$ROUTEX_ROOT/var/lock/routex-install.lock}"

OUR_PACKAGES="luci-i18n-routex-ru luci-app-routex routex"
TRAFIRA_PACKAGES="luci-i18n-trafira-ru luci-app-trafira trafira"
FORKOP_PACKAGES="luci-i18n-forkop-ru luci-app-forkop forkop"
CONFLICT_PACKAGES="https-dns-proxy nextdns luci-app-passwall luci-app-passwall2 podkop-plus podkop"

BASE_DEPS="ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full"

MODE="install"
CORE_ENGINE="${ROUTEX_CORE:-}"
CORE_ENGINE_EXPLICIT=0
TARGET_VERSION=""
INSTALL_I18N="auto"
PURGE=0
ALLOW_UNVERIFIED=0
QUIET=0
LANG_OPT=""
RU=0
LOCKED=0
STATE_LOCKED=0
WORK=""
WORK_BASE=""

RECOVER_ROLLBACK=0
ROLLBACK_PACKAGES_RESTORED=0
ROLLBACK_CONFIG_RESTORED=0
ROLLBACK_SERVICE_STARTED=0
ROLLBACK_HEALTH_CHECK=0
ROLLBACK_FAILURE_CLASS=""
ROLLBACK_ROOT_CAUSE=""
ROLLBACK_DIAG_FILE=""

TRAFIRA_PRESENT=0
TRAFIRA_WAS_RUNNING=0
TRAFIRA_WAS_ENABLED=0
TRAFIRA_STOPPED=0
TRAFIRA_MIGRATION_ACTIVE=0

FORKOP_PREVIEW_ONLY=0
FORKOP_MIGRATE_EXPLICIT=0
FORKOP_MIGRATE_FORCE=0
FORKOP_CONFIG_PATH=""
ASSUME_YES=0
FORKOP_PRESENT=0
FORKOP_WAS_RUNNING=0
FORKOP_WAS_ENABLED=0
FORKOP_STATE_WAS_RUNNING=0
FORKOP_STATE_WAS_ENABLED=0
FORKOP_STOPPED=0
FORKOP_MIGRATION_ACTIVE=0
FORKOP_INSTALLED_PKGS=""
FORKOP_CORE_INSTALLED=0
FORKOP_REMOVED_PKGS=0
FORKOP_RB_DIR=""
FORKOP_CREATED_ROUTEX_CFG=0
FORKOP_PREV_ROUTEX_CFG=""
FORKOP_PREV_ROUTEX_CFG_MODE=""
FORKOP_CREATED_ROUTEX_DIR=0
FORKOP_CONVERTED_CFG=""
FORKOP_CONVERTED_MODEL=""
FORKOP_STAGED_SIDE_EFFECTS=""
FORKOP_ROLLBACK_CONFIRMED=0
PREFLIGHT_CORE_SOURCE=""
PREFLIGHT_CORE_BIN=""
PREFLIGHT_CORE_SHA256=""
PREFLIGHT_CORE_PKG_FILE=""

PM=""
EXT=""
RELEASE_JSON=""
VERSION=""
C_STEP="" C_OK="" C_WARN="" C_ERR="" C_BOLD="" C_OFF=""

sanitize_text() {
	local s="$1"
	case "$s" in
	*@* | *\?* | *token=* | *TOKEN=* | *secret=* | *SECRET=* | *password=* | *PASSWORD=* | *passwd=* | *pwd=* | *key=* | *KEY=* | *sig=* | *jwt=* | *auth=* | *Bearer* | *Basic* | *PRIVATE\ KEY* | *Authorization:*)
		printf '%s' "$s" | sed \
			-e 's|\([a-zA-Z][a-zA-Z0-9+.-]*://\)[^/@[:space:]]*@|\1***@|g' \
			-e 's|\([?&][tT][oO][kK][eE][nN]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][aA][cC][cC][eE][sS][sS]_[tT][oO][kK][eE][nN]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][aA][uU][tT][hH]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][aA][pP][iI]_[kK][eE][yY]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][aA][pP][iI][kK][eE][yY]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][kK][eE][yY]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][sS][eE][cC][rR][eE][tT]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][pP][aA][sS][sS][wW][oO][rR][dD]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][pP][aA][sS][sS][wW][dD]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][pP][wW][dD]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][sS][iI][gG]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][sS][iI][gG][nN][aA][tT][uU][rR][eE]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([?&][jJ][wW][tT]=\)[^&#[:space:]"'\'']*|\1***|g' \
			-e 's|\([Aa]uthorization:[[:space:]]*[Bb]earer[[:space:]]*\)[^[:space:]"'\'']*|\1***|g' \
			-e 's|\([Aa]uthorization:[[:space:]]*[Bb]asic[[:space:]]*\)[^[:space:]"'\'']*|\1***|g' \
			-e 's|\([tT][oO][kK][eE][nN][[:space:]]*[:=][[:space:]]*\)[^[:space:]&"'\'']*|\1***|g' \
			-e 's|\([pP][aA][sS][sS][wW][oO][rR][dD][[:space:]]*[:=][[:space:]]*\)[^[:space:]&"'\'']*|\1***|g' \
			-e 's|\([pP][aA][sS][sS][wW][dD][[:space:]]*[:=][[:space:]]*\)[^[:space:]&"'\'']*|\1***|g' \
			-e 's|\([sS][eE][cC][rR][eE][tT][[:space:]]*[:=][[:space:]]*\)[^[:space:]&"'\'']*|\1***|g' \
			-e 's|\([pP][rR][iI][vV][aA][tT][eE]_[kK][eE][yY][[:space:]]*[:=][[:space:]]*\)[^[:space:]&"'\'']*|\1***|g' \
			-e 's|\([aA][pP][iI]_[kK][eE][yY][[:space:]]*[:=][[:space:]]*\)[^[:space:]&"'\'']*|\1***|g' \
			-e 's|-----BEGIN[^-]*PRIVATE KEY-----.*|[REDACTED PRIVATE KEY]|g'
		;;
	*)
		printf '%s' "$s"
		;;
	esac
}

log() {
	local safe
	safe=$(sanitize_text "$*")
	printf '%s\n' "$safe" >>"$LOG" 2>/dev/null || true
}

t() {
	local fmt="$1"
	[ "$RU" = 1 ] && fmt="$2"
	shift 2
	# shellcheck disable=SC2059
	printf "$fmt" "$@"
}

say() {
	local safe
	safe=$(sanitize_text "$3")
	printf '%s%s%s %s\n' "$2" "$1" "$C_OFF" "$safe" 2>/dev/null || true
}

diag() {
	local src="$1" stage="$2" file="$3" kv="$4" safe
	safe=$(sanitize_text "source=$src stage=$stage file=$file $kv")
	printf '%s\n' "$safe" >>"$LOG" 2>/dev/null || true
	printf '%s\n' "$safe" >&2
}

step() {
	log "== $1: $2"
	say '[*]' "$C_STEP" "$2"
}

info() {
	log "info: $1"
	say '[+]' "$C_OK" "$1"
}

warn() {
	log "warn: $1"
	say '[!]' "$C_WARN" "$1"
}

fail() {
	local code="$1" msg="$2" hint="${3:-}"
	log "error ($code): $msg${hint:+ | $hint}"
	say '[x]' "$C_ERR" "$msg" >&2
	[ -z "$hint" ] || say '[!]' "$C_WARN" "$hint" >&2
	say '[!]' "$C_WARN" "$(t 'Installer log: %s' 'Журнал установщика: %s' "$LOG")" >&2
	cleanup
	exit "$code"
}

cleanup() {
	local lock_pid="" clean_base=""
	if [ -n "$WORK" ]; then
		clean_base="${WORK_BASE:-/tmp}"
		case "$WORK" in
		"$clean_base"/routex-install.*)
			safe_rm_rf_under "$WORK" "$clean_base" 2>/dev/null || true
			;;
		*)
			warn "$(t 'Refusing unsafe cleanup of work directory %s' 'Отказ от небезопасной очистки рабочего каталога %s' "$WORK")"
			;;
		esac
		WORK=""
	fi
	if [ "$LOCKED" = 1 ]; then
		lock_pid=$(sed -n '1p' "$LOCK_DIR/pid" 2>/dev/null || true)
		if [ "$lock_pid" = "$$" ]; then
			safe_rm_rf_lock_dir "$LOCK_DIR" 2>/dev/null || true
		fi
		LOCKED=0
	fi
	release_state_lock
}

strip_trailing_slashes() {
	local p="$1"
	while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do
		p="${p%/}"
	done
	printf '%s' "$p"
}

path_has_unsafe_syntax() {
	local p="$1" nl cr
	[ -n "$p" ] || return 0
	nl=$(printf '\n_')
	nl="${nl%_}"
	cr=$(printf '\r')
	case "$p" in
	*"$nl"* | *"$cr"*) return 0 ;;
	*[!' 	']*) ;;
	*) return 0 ;;
	esac
	case "$p" in
	.. | ../* | */.. | */../*) return 0 ;;
	esac
	return 1
}

is_forbidden_rm_target() {
	local p
	p=$(strip_trailing_slashes "$1")
	case "$p" in
	"" | "/" | "." | "/bin" | "/boot" | "/dev" | "/etc" | "/home" | "/lib" | "/lib64" | "/media" | "/mnt" | "/opt" | "/proc" | "/root" | "/run" | "/sbin" | "/srv" | "/sys" | "/tmp" | "/usr" | "/var" | "/var/run" | "/var/lock" | "/etc/config" | "/etc/init.d")
		return 0
		;;
	esac
	if [ -n "${HOME:-}" ] && [ "$p" = "$(strip_trailing_slashes "$HOME")" ]; then
		return 0
	fi
	if [ -n "$ROUTEX_ROOT" ] && [ "$p" = "$(strip_trailing_slashes "$ROUTEX_ROOT")" ]; then
		return 0
	fi
	return 1
}

canonicalize_existing_dir() {
	(CDPATH='' cd -P -- "$1" 2>/dev/null && pwd -P)
}

is_allowed_openwrt_symlink() {
	local cur="$1"
	local root canon_cur canon_tmp
	root=$(strip_trailing_slashes "${ROUTEX_ROOT:-}")
	[ "$root" != "/" ] || root=""

	canon_cur=$(canonicalize_existing_dir "$cur") || return 1
	canon_tmp=$(canonicalize_existing_dir "${root}/tmp") || canon_tmp=""

	if [ "$cur" = "${root}/var" ]; then
		[ -n "$canon_tmp" ] && [ "$canon_cur" = "$canon_tmp" ] && return 0
		return 1
	fi
	if [ "$cur" = "${root}/var/run" ]; then
		[ -n "$canon_tmp" ] && [ "$canon_cur" = "${canon_tmp}/run" ] && return 0
		[ -z "$root" ] && [ "$canon_cur" = "/run" ] && return 0
		return 1
	fi
	if [ "$cur" = "${root}/var/lock" ]; then
		[ -n "$canon_tmp" ] && [ "$canon_cur" = "${canon_tmp}/lock" ] && return 0
		[ -z "$root" ] && [ "$canon_cur" = "/run/lock" ] && return 0
		return 1
	fi
	return 1
}

path_has_disallowed_symlink() {
	local p="$1" allow_openwrt_aliases="${2:-0}"
	local cur="" rest part

	p=$(strip_trailing_slashes "$p")
	case "$p" in
	/*) ;;
	*) return 0 ;;
	esac

	rest="${p#/}"
	while [ -n "$rest" ]; do
		case "$rest" in
		*/*)
			part="${rest%%/*}"
			rest="${rest#*/}"
			;;
		*)
			part="$rest"
			rest=""
			;;
		esac
		[ -n "$part" ] || continue
		cur="$cur/$part"
		if [ -L "$cur" ]; then
			if [ "$allow_openwrt_aliases" = "1" ] && is_allowed_openwrt_symlink "$cur"; then
				continue
			fi
			return 0
		fi
		if [ ! -e "$cur" ]; then
			break
		fi
	done
	return 1
}

validate_rm_standalone() {
	local raw_target="$1" allow_openwrt_aliases="${2:-0}"
	local target parent leaf canon_parent canon_target

	path_has_unsafe_syntax "$raw_target" && return 1
	target=$(strip_trailing_slashes "$raw_target")
	is_forbidden_rm_target "$target" && return 1
	[ ! -L "$target" ] || return 1

	case "$target" in
	/*) ;;
	*) return 1 ;;
	esac

	path_has_disallowed_symlink "$target" "$allow_openwrt_aliases" && return 1

	if [ -e "$target" ]; then
		if [ -d "$target" ]; then
			canon_target=$(canonicalize_existing_dir "$target") || return 1
		else
			parent="${target%/*}"
			[ -n "$parent" ] || parent="/"
			leaf="${target##*/}"
			[ -n "$leaf" ] && [ "$leaf" != "." ] && [ "$leaf" != ".." ] || return 1
			canon_parent=$(canonicalize_existing_dir "$parent") || return 1
			canon_target="$canon_parent/$leaf"
		fi
		is_forbidden_rm_target "$canon_target" && return 1
	fi
	return 0
}

validate_rm_target_under() {
	local raw_target="$1" raw_base="$2" allow_openwrt_aliases="${3:-0}"
	local target base canon_base parent leaf canon_parent canon_target probe suffix canon_probe

	path_has_unsafe_syntax "$raw_target" && return 1
	path_has_unsafe_syntax "$raw_base" && return 1

	target=$(strip_trailing_slashes "$raw_target")
	base=$(strip_trailing_slashes "$raw_base")

	is_forbidden_rm_target "$target" && return 1
	[ "$base" != "/" ] || return 1
	[ "$target" != "$base" ] || return 1
	[ ! -L "$target" ] || return 1

	path_has_disallowed_symlink "$base" "$allow_openwrt_aliases" && return 1
	path_has_disallowed_symlink "$target" "$allow_openwrt_aliases" && return 1

	if [ ! -e "$base" ] && [ ! -L "$base" ]; then
		case "$target" in
		"$base"/*) ;;
		*) return 1 ;;
		esac
		[ ! -e "$target" ] && [ ! -L "$target" ] || return 1
		return 0
	fi

	[ -d "$base" ] || return 1
	canon_base=$(canonicalize_existing_dir "$base") || return 1
	[ -n "$canon_base" ] && [ "$canon_base" != "/" ] || return 1

	if [ -e "$target" ]; then
		if [ -d "$target" ]; then
			canon_target=$(canonicalize_existing_dir "$target") || return 1
		else
			case "$target" in
			*/*)
				parent="${target%/*}"
				[ -n "$parent" ] || parent="/"
				leaf="${target##*/}"
				;;
			*)
				return 1
				;;
			esac
			[ -n "$leaf" ] && [ "$leaf" != "." ] && [ "$leaf" != ".." ] || return 1
			canon_parent=$(canonicalize_existing_dir "$parent") || return 1
			canon_target="$canon_parent/$leaf"
		fi
		case "$canon_target" in
		"$canon_base"/*) return 0 ;;
		*) return 1 ;;
		esac
	fi

	probe="$target"
	suffix=""
	while [ ! -e "$probe" ] && [ ! -L "$probe" ]; do
		case "$probe" in
		*/*)
			leaf="${probe##*/}"
			probe="${probe%/*}"
			[ -n "$probe" ] || probe="/"
			suffix="${leaf}${suffix:+/$suffix}"
			;;
		*)
			return 1
			;;
		esac
	done
	[ -n "$suffix" ] || return 1
	canon_probe=$(canonicalize_existing_dir "$probe") || return 1
	if [ "$canon_probe" != "$canon_base" ]; then
		case "$canon_probe" in
		"$canon_base"/*) ;;
		*) return 1 ;;
		esac
	fi
	return 0
}

safe_rm_rf_under() {
	local target="$1" base="$2" allow_openwrt_aliases="${3:-0}"
	if ! validate_rm_target_under "$target" "$base" "$allow_openwrt_aliases"; then
		warn "$(t 'Refusing unsafe recursive removal of %s (outside %s)' 'Отказ от небезопасного рекурсивного удаления %s (вне %s)' "$target" "$base")"
		return 1
	fi
	if [ -e "$target" ]; then
		rm -rf -- "$target"
	fi
}

expected_trafira_rb_dir() {
	printf '%s' "$ROUTEX_ROOT/etc/routex/trafira-rollback"
}

validate_trafira_rb_dir() {
	local raw="$1" expected target
	[ -n "$raw" ] || return 1
	path_has_unsafe_syntax "$raw" && return 1
	target=$(strip_trailing_slashes "$raw")
	expected=$(strip_trailing_slashes "$(expected_trafira_rb_dir)")
	[ "$target" = "$expected" ] || return 1
	validate_rm_target_under "$target" "$ROUTEX_ROOT/etc/routex"
}

safe_rm_rf_trafira_rb_dir() {
	local target="$1"
	if ! validate_trafira_rb_dir "$target"; then
		warn "$(t 'Refusing unexpected Trafira rollback directory %s (expected %s)' 'Отказ от неожиданного каталога отката Trafira %s (ожидается %s)' "$target" "$(expected_trafira_rb_dir)")"
		return 1
	fi
	safe_rm_rf_under "$target" "$ROUTEX_ROOT/etc/routex"
}

expected_forkop_rb_dir() {
	printf '%s' "$ROUTEX_ROOT/etc/routex/forkop-rollback"
}

validate_forkop_rb_dir() {
	local raw="$1" expected target
	[ -n "$raw" ] || return 1
	path_has_unsafe_syntax "$raw" && return 1
	target=$(strip_trailing_slashes "$raw")
	expected=$(strip_trailing_slashes "$(expected_forkop_rb_dir)")
	[ "$target" = "$expected" ] || return 1
	validate_rm_target_under "$target" "$ROUTEX_ROOT/etc/routex"
}

safe_rm_rf_forkop_rb_dir() {
	local target="$1"
	if ! validate_forkop_rb_dir "$target"; then
		warn "$(t 'Refusing unexpected Forkop rollback directory %s (expected %s)' 'Отказ от неожиданного каталога отката Forkop %s (ожидается %s)' "$target" "$(expected_forkop_rb_dir)")"
		return 1
	fi
	safe_rm_rf_under "$target" "$ROUTEX_ROOT/etc/routex"
}

validate_owned_lock_dir() {
	local target="$1" marker_name="$2"
	local entry name

	[ -e "$target" ] || [ -L "$target" ] || return 0
	if [ -L "$target" ] || [ ! -d "$target" ]; then
		warn "$(t 'Refusing to remove lock directory %s: not a regular directory' 'Отказ от удаления каталога блокировки %s: не является обычным каталогом' "$target")"
		return 1
	fi

	for entry in "$target"/* "$target"/.[!.]* "$target"/..?*; do
		[ -e "$entry" ] || [ -L "$entry" ] || continue
		name="${entry##*/}"
		if { [ "$name" != "$marker_name" ] && [ "$name" != "ticks" ]; } || [ -L "$entry" ] || [ ! -f "$entry" ]; then
			warn "$(t 'Refusing to remove lock directory %s: contains unexpected entry %s' 'Отказ от удаления каталога блокировки %s: обнаружен посторонний объект %s' "$target" "$name")"
			return 1
		fi
	done
	return 0
}

safe_rm_owned_lock_dir() {
	local target="$1" marker_name="$2"

	[ -e "$target" ] || [ -L "$target" ] || return 0
	validate_owned_lock_dir "$target" "$marker_name" || return 1
	if [ -f "$target/$marker_name" ] && [ ! -L "$target/$marker_name" ]; then
		rm -f -- "$target/$marker_name" || return 1
	fi
	if [ -f "$target/ticks" ] && [ ! -L "$target/ticks" ]; then
		rm -f -- "$target/ticks" || return 1
	fi
	rmdir -- "$target"
}

safe_rm_rf_lock_dir() {
	local target="$1"
	if [ -z "${ROUTEX_LOCK_DIR:-}" ]; then
		if ! validate_rm_target_under "$target" "$ROUTEX_ROOT/var/lock" 1; then
			warn "$(t 'Refusing unsafe removal of lock directory %s' 'Отказ от небезопасного удаления каталога блокировки %s' "$target")"
			return 1
		fi
	else
		if ! validate_rm_standalone "$target" 1; then
			warn "$(t 'Refusing unsafe removal of lock directory %s' 'Отказ от небезопасного удаления каталога блокировки %s' "$target")"
			return 1
		fi
	fi
	safe_rm_owned_lock_dir "$target" "pid"
}

safe_rm_rf_op_lock() {
	local lockdir="$1" sdir="$2"
	if ! validate_rm_target_under "$lockdir" "$sdir"; then
		warn "$(t 'Refusing unsafe removal of update-state lock %s' 'Отказ от небезопасного удаления блокировки update-state %s' "$lockdir")"
		return 1
	fi
	safe_rm_owned_lock_dir "$lockdir" "owner"
}

is_valid_state_tmp_name() {
	local name="$1" suffix
	case "$name" in
	state.json.tmp) return 0 ;;
	state.tmp.*)
		suffix="${name#state.tmp.}"
		[ -n "$suffix" ] || return 1
		case "$suffix" in
		*[!0-9]*) return 1 ;;
		*) return 0 ;;
		esac
		;;
	esac
	return 1
}

is_known_rollback_entry() {
	local name="$1"
	case "$name" in
	routex.config.backup | sing-box-variant | sing-box-version | release.json | SHA256SUMS | SHA256SUMS.sig | routex_*.ipk | routex_*.apk | luci-app-routex_*.ipk | luci-app-routex_*.apk | luci-i18n-routex-ru_*.ipk | luci-i18n-routex-ru_*.apk)
		return 0
		;;
	esac
	return 1
}

validate_owned_rollback_dir() {
	local rbdir="$1" sdir="$2"
	local entry name

	[ -e "$rbdir" ] || [ -L "$rbdir" ] || return 0
	if ! validate_rm_target_under "$rbdir" "$sdir"; then
		warn "$(t 'Refusing unsafe removal of rollback directory %s' 'Отказ от небезопасного удаления каталога отката %s' "$rbdir")"
		return 1
	fi
	if [ -L "$rbdir" ] || [ ! -d "$rbdir" ]; then
		warn "$(t 'Refusing to remove rollback directory %s: not a regular directory' 'Отказ от удаления каталога отката %s: не является обычным каталогом' "$rbdir")"
		return 1
	fi
	for entry in "$rbdir"/* "$rbdir"/.[!.]* "$rbdir"/..?*; do
		[ -e "$entry" ] || [ -L "$entry" ] || continue
		name="${entry##*/}"
		if [ -L "$entry" ] || [ ! -f "$entry" ] || ! is_known_rollback_entry "$name"; then
			warn "$(t 'Refusing to remove rollback directory %s: contains unexpected entry %s' 'Отказ от удаления каталога отката %s: обнаружен посторонний объект %s' "$rbdir" "$name")"
			return 1
		fi
	done
	return 0
}

safe_rm_owned_rollback_dir() {
	local rbdir="$1" sdir="$2"
	local entry

	[ -e "$rbdir" ] || [ -L "$rbdir" ] || return 0
	validate_owned_rollback_dir "$rbdir" "$sdir" || return 1
	for entry in "$rbdir"/* "$rbdir"/.[!.]* "$rbdir"/..?*; do
		[ -e "$entry" ] || [ -L "$entry" ] || continue
		rm -f -- "$entry" || return 1
	done
	rmdir -- "$rbdir"
}

validate_state_dir_path() {
	local target="$1"
	if [ -z "${ROUTEX_STATE_DIR:-}" ]; then
		validate_rm_target_under "$target" "$ROUTEX_ROOT/etc/routex"
		return $?
	fi
	validate_rm_standalone "$target"
}

validate_state_dir_for_cleanup() {
	local target="$1"
	local entry name

	if ! validate_state_dir_path "$target"; then
		warn "$(t 'Refusing unsafe removal of state directory %s' 'Отказ от небезопасного удаления каталога состояния %s' "$target")"
		return 1
	fi

	[ -e "$target" ] || [ -L "$target" ] || return 0
	if [ -L "$target" ] || [ ! -d "$target" ]; then
		warn "$(t 'Refusing to remove state directory %s: not a regular directory' 'Отказ от удаления каталога состояния %s: не является обычным каталогом' "$target")"
		return 1
	fi

	for entry in "$target"/* "$target"/.[!.]* "$target"/..?*; do
		[ -e "$entry" ] || [ -L "$entry" ] || continue
		name="${entry##*/}"
		case "$name" in
		state | state.json | rollback-diagnostics.log)
			if [ -L "$entry" ] || [ ! -f "$entry" ]; then
				warn "$(t 'Refusing to remove state directory %s: contains unexpected entry %s' 'Отказ от удаления каталога состояния %s: обнаружен посторонний объект %s' "$target" "$name")"
				return 1
			fi
			;;
		op.lock)
			validate_rm_target_under "$entry" "$target" || return 1
			validate_owned_lock_dir "$entry" "owner" || return 1
			;;
		op.lock.guard)
			if [ -L "$entry" ] || [ ! -f "$entry" ]; then
				warn "$(t 'Refusing to remove state directory %s: contains unexpected entry %s' 'Отказ от удаления каталога состояния %s: обнаружен посторонний объект %s' "$target" "$name")"
				return 1
			fi
			;;
		rollback)
			validate_owned_rollback_dir "$entry" "$target" || return 1
			;;
		*)
			if is_valid_state_tmp_name "$name" && [ ! -L "$entry" ] && [ -f "$entry" ]; then
				continue
			fi
			warn "$(t 'Refusing to remove state directory %s: contains unexpected entry %s' 'Отказ от удаления каталога состояния %s: обнаружен посторонний объект %s' "$target" "$name")"
			return 1
			;;
		esac
	done
	return 0
}

setup_output() {
	if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
		C_STEP=$(printf '\033[1;36m')
		C_OK=$(printf '\033[1;32m')
		C_WARN=$(printf '\033[1;33m')
		C_ERR=$(printf '\033[1;31m')
		C_BOLD=$(printf '\033[1m')
		C_OFF=$(printf '\033[0m')
	fi
}

pick_language() {
	local lang="$LANG_OPT"
	[ -n "$lang" ] || lang=$(uci -q get luci.main.lang 2>/dev/null || true)
	case "$lang" in
	'' | auto | ru | ru_* | ru-*) RU=1 ;;
	*) RU=0 ;;
	esac
}

parse_args() {
	while [ $# -gt 0 ]; do
		case "$1" in
		--core)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --core requires sing-box or tachyon-core' 'Параметру --core нужно sing-box или tachyon-core')"
			case "$2" in
			sing-box | singbox)
				CORE_ENGINE="sing-box"
				CORE_ENGINE_EXPLICIT=1
				;;
			tachyon-core | tachyon)
				CORE_ENGINE="tachyon-core"
				CORE_ENGINE_EXPLICIT=1
				;;
			*)
				fail 2 "$(t 'Option --core accepts sing-box or tachyon-core' 'Параметр --core принимает sing-box или tachyon-core')"
				;;
			esac
			shift 2
			;;
		--sing-box)
			CORE_ENGINE="sing-box"
			CORE_ENGINE_EXPLICIT=1
			shift
			;;
		--tachyon-core)
			CORE_ENGINE="tachyon-core"
			CORE_ENGINE_EXPLICIT=1
			shift
			;;
		--version)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --version requires a value' 'Параметру --version нужно значение')"
			TARGET_VERSION="$2"
			shift 2
			;;
		--source)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --source requires auto|github|jsdelivr|gh-proxy|ghfast|mirror|offline' 'Параметру --source нужно значение auto|github|jsdelivr|gh-proxy|ghfast|mirror|offline')"
			SOURCE_MODE="$2"
			SOURCE_EXPLICIT=1
			shift 2
			;;
		--mirror)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --mirror requires a URL' 'Параметру --mirror нужен URL')"
			MIRROR_URL="$2"
			shift 2
			;;
		--offline-dir)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --offline-dir requires a directory path' 'Параметру --offline-dir нужен путь к каталогу')"
			OFFLINE_DIR="$2"
			shift 2
			;;
		--no-i18n)
			INSTALL_I18N=0
			shift
			;;
		--lang)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --lang requires ru or en' 'Параметру --lang нужно ru или en')"
			case "$2" in
			ru | en) LANG_OPT="$2" ;;
			*) fail 2 "$(t 'Option --lang accepts ru or en' 'Параметр --lang принимает ru или en')" ;;
			esac
			shift 2
			;;
		--uninstall)
			MODE="uninstall"
			shift
			;;
		--recover-rollback)
			RECOVER_ROLLBACK=1
			shift
			;;
		--purge)
			PURGE=1
			shift
			;;
		--allow-unverified)
			ALLOW_UNVERIFIED=1
			shift
			;;
		--quiet)
			QUIET=1
			shift
			;;
		--preview-forkop | --dry-run)
			FORKOP_PREVIEW_ONLY=1
			shift
			;;
		--migrate-forkop)
			FORKOP_MIGRATE_EXPLICIT=1
			shift
			;;
		--force-migrate-forkop)
			FORKOP_MIGRATE_EXPLICIT=1
			FORKOP_MIGRATE_FORCE=1
			shift
			;;
		--forkop-config)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --forkop-config requires a file path' 'Параметру --forkop-config нужен путь к файлу')"
			FORKOP_CONFIG_PATH="$2"
			shift 2
			;;
		-y | --yes)
			ASSUME_YES=1
			shift
			;;
		-h | --help)
			cat <<'EOF'
RouteX installer / updater for OpenWrt

Usage:
  install.sh [options]

Options:
  --core <engine>         Select core engine: sing-box or tachyon-core
  --sing-box              Install/use sing-box core
  --tachyon-core          Install/use tachyon-core (Dushnilin/tachyon-core)
  --version <x.y.z>       Install or update to a specific release tag
  --source <mode>         Download source: auto|github|jsdelivr|gh-proxy|ghfast|mirror|offline
  --mirror <url>          Official HTTPS mirror base URL
  --offline-dir <path>    Install strictly from a local directory of signed artifacts
  --no-i18n               Do not install luci-i18n-routex-ru
  --lang <ru|en>          Set installer output language
  --preview-forkop        Preview Forkop UCI 2.0.0 -> RouteX migration without modifying system
  --dry-run               Alias for --preview-forkop
  --migrate-forkop        Migrate Forkop UCI 2.0.0 installation to RouteX
  --force-migrate-forkop  Force re-migration from Forkop even if RouteX config already exists (overwrites /etc/config/routex)
  --forkop-config <path>  Path to Forkop UCI config file (default: /etc/config/forkop)
  -y, --yes               Proceed without interactive confirmation prompt after preview
  --recover-rollback      Retry service recovery after fixing configuration in rollback state
  --uninstall             Uninstall RouteX packages
  --purge                 Also remove /etc/config/routex and /etc/routex (with --uninstall)
  --allow-unverified      Skip mandatory SHA256SUMS verification (not recommended)
  --quiet                 Suppress verbose package manager output
  -h, --help              Show this help
EOF
			exit 0
			;;
		*)
			fail 2 "$(t 'Unknown option: %s' 'Неизвестный параметр: %s' "$1")"
			;;
		esac
	done

	if [ "$PURGE" = 1 ] && [ "$MODE" != "uninstall" ]; then
		fail 2 "$(t '--purge can only be used with --uninstall' '--purge используется только с --uninstall')"
	fi

	case "$SOURCE_MODE" in
	auto | github | jsdelivr | gh-proxy | ghfast | mirror | offline) ;;
	*)
		fail 2 "$(t 'Invalid --source value: %s (expected auto|github|jsdelivr|gh-proxy|ghfast|mirror|offline)' 'Недопустимое значение --source: %s (ожидается auto|github|jsdelivr|gh-proxy|ghfast|mirror|offline)' "$SOURCE_MODE")"
		;;
	esac

	if [ -n "$OFFLINE_DIR" ] && [ "$SOURCE_EXPLICIT" = 0 ]; then
		SOURCE_MODE="offline"
	fi

	if [ "$SOURCE_MODE" = "mirror" ] && [ -z "$MIRROR_URL" ] && [ -z "$MIRROR" ]; then
		fail 2 "$(t 'Source "mirror" requires --mirror URL or ROUTEX_MIRROR_URL' 'Источник "mirror" требует --mirror URL или ROUTEX_MIRROR_URL')"
	fi

	if [ "$SOURCE_MODE" = "offline" ]; then
		if [ -z "$OFFLINE_DIR" ]; then
			fail 2 "$(t 'Source "offline" requires --offline-dir PATH or ROUTEX_OFFLINE_DIR' 'Источник "offline" требует --offline-dir PATH или ROUTEX_OFFLINE_DIR')"
		fi
		if [ ! -d "$OFFLINE_DIR" ]; then
			fail 1 "$(t 'Offline directory does not exist: %s' 'Каталог offline-dir не существует: %s' "$OFFLINE_DIR")"
		fi
	fi
}

proc_pid_state() {
	local pid="$1"
	case "$pid" in '' | *[!0-9]*) return 1 ;; esac
	[ -r "/proc/$pid/status" ] || return 1
	awk '/^State:/ { print $2; exit }' "/proc/$pid/status" 2>/dev/null
}

proc_pid_starttime() {
	local pid="$1"
	case "$pid" in '' | *[!0-9]*) return 1 ;; esac
	[ -r "/proc/$pid/stat" ] || return 1
	awk '{ sub(/^.*\) /, ""); if (NF >= 20 && $20 ~ /^[0-9]+$/) print $20 }' "/proc/$pid/stat" 2>/dev/null
}

pid_is_live_incarnation() {
	local pid="$1" expected_ticks="${2:-}" st actual_ticks
	case "$pid" in '' | *[!0-9]*) return 1 ;; esac
	[ "$pid" -ge 1 ] 2>/dev/null || return 1
	kill -0 "$pid" 2>/dev/null || return 1
	st=$(proc_pid_state "$pid" || true)
	if [ "$st" = "Z" ] || [ "$st" = "X" ]; then
		return 1
	fi
	if [ -n "$expected_ticks" ]; then
		case "$expected_ticks" in
		*[!0-9]*) ;;
		*)
			actual_ticks=$(proc_pid_starttime "$pid" || true)
			[ -n "$actual_ticks" ] && [ "$actual_ticks" = "$expected_ticks" ] || return 1
			;;
		esac
	fi
	return 0
}

lock_dir_within_grace() {
	local dir="$1" grace="${2:-5}" mtime now age
	mtime=$(stat -c %Y "$dir" 2>/dev/null || true)
	if [ -z "$mtime" ] && command -v ucode >/dev/null 2>&1; then
		mtime=$(ucode -e 'let s=require("fs").lstat(ARGV[0]); if (s && s.mtime != null) print(s.mtime);' "$dir" 2>/dev/null || true)
	fi
	now=$(date +%s 2>/dev/null || true)
	case "$mtime:$now" in
	*[!0-9:]* | :* | *:) return 1 ;;
	esac
	age=$((now - mtime))
	[ "$age" -ge 0 ] && [ "$age" -lt "$grace" ]
}

lock() {
	local pid ticks my_ticks
	if [ -z "${ROUTEX_LOCK_DIR:-}" ]; then
		validate_rm_target_under "$LOCK_DIR" "$ROUTEX_ROOT/var/lock" 1 ||
			fail 1 "$(t 'Refusing unsafe lock directory %s' 'Отказ от небезопасного каталога блокировки %s' "$LOCK_DIR")"
	else
		validate_rm_standalone "$LOCK_DIR" 1 ||
			fail 1 "$(t 'Refusing unsafe lock directory %s' 'Отказ от небезопасного каталога блокировки %s' "$LOCK_DIR")"
	fi
	mkdir -p "${LOCK_DIR%/*}"
	if ! mkdir "$LOCK_DIR" 2>/dev/null; then
		pid=$(sed -n '1p' "$LOCK_DIR/pid" 2>/dev/null || true)
		ticks=$(sed -n '1p' "$LOCK_DIR/ticks" 2>/dev/null || true)
		if [ -n "$pid" ] && pid_is_live_incarnation "$pid" "$ticks"; then
			fail 1 "$(t 'Another installer is already running (PID %s)' 'Другой установщик уже запущен (PID %s)' "$pid")"
		fi
		case "$pid" in
		'' | *[!0-9]*)
			if [ -d "$LOCK_DIR" ] && [ ! -L "$LOCK_DIR" ] && lock_dir_within_grace "$LOCK_DIR" 5; then
				fail 1 "$(t 'Another installer is initializing lock %s' 'Другой установщик инициализирует блокировку %s' "$LOCK_DIR")"
			fi
			;;
		esac
		if ! safe_rm_rf_lock_dir "$LOCK_DIR"; then
			fail 1 "$(t 'Failed to clear stale lock %s' 'Не удалось очистить устаревшую блокировку %s' "$LOCK_DIR")"
		fi
		if ! mkdir "$LOCK_DIR" 2>/dev/null; then
			fail 1 "$(t 'Failed to acquire lock %s' 'Не удалось занять блокировку %s' "$LOCK_DIR")"
		fi
	fi
	printf '%s\n' "$$" >"$LOCK_DIR/pid"
	my_ticks=$(proc_pid_starttime "$$" || true)
	if [ -n "$my_ticks" ]; then
		printf '%s\n' "$my_ticks" >"$LOCK_DIR/ticks"
	fi
	LOCKED=1
}

detect_package_manager() {
	if command -v apk >/dev/null 2>&1; then
		PM="apk"
		EXT="apk"
	elif command -v opkg >/dev/null 2>&1; then
		PM="opkg"
		EXT="ipk"
	else
		fail 1 "$(t 'Neither opkg nor apk was found' 'Не найден ни opkg, ни apk')"
	fi
}

pkg_installed_version() {
	local name="$1"
	if [ "$PM" = "apk" ]; then
		awk -v p="$name" '/^P:/ { n = substr($0, 3) } /^V:/ && n == p { print substr($0, 3); exit }' "$ROUTEX_ROOT/lib/apk/db/installed" 2>/dev/null
	else
		awk -v p="$name" '
			/^Package: / { n = $2 }
			/^Version: / { v = $2 }
			/^Status: / { s = $0 }
			/^$/ { if (n == p && s ~ / installed$/) { print v; found = 1; exit } n = v = s = "" }
			END { if (!found && n == p && s ~ / installed$/) print v }
		' "$ROUTEX_ROOT/usr/lib/opkg/status" 2>/dev/null
	fi
}

run_logged() {
	local rc_file rc=1
	if [ "$QUIET" = 1 ]; then
		"$@" >>"$LOG" 2>&1
		return $?
	fi
	rc_file="${WORK:-/tmp}/cmd-rc.$$"
	rm -f "$rc_file"
	(
		"$@" 2>&1
		printf '%s\n' "$?" >"$rc_file"
	) | tee -a "$LOG"
	if [ -f "$rc_file" ]; then
		rc=$(cat "$rc_file" 2>/dev/null || echo 1)
		rm -f "$rc_file"
	fi
	case "$rc" in
	'' | *[!0-9]*) rc=1 ;;
	esac
	return "$rc"
}

pkg_remove() {
	local pkg="$1"
	if [ "$PM" = "apk" ]; then
		run_logged apk del "$pkg"
	else
		run_logged opkg remove "$pkg"
	fi
}

pkg_update_lists() {
	if [ "$PM" = "apk" ]; then
		run_logged apk update
	else
		run_logged opkg update
	fi
}

pkg_install_repo() {
	if [ "$PM" = "apk" ]; then
		run_logged apk add "$@"
	else
		run_logged opkg install "$@"
	fi
}

pkg_install_files() {
	local allow_untrusted="${1:-0}"
	shift
	if [ "$PM" = "apk" ]; then
		if run_logged apk add "$@"; then
			return 0
		fi
		if [ "$allow_untrusted" = 1 ]; then
			log "info: apk add rejected local package signature; retrying with --allow-untrusted after SHA256 verification"
			run_logged apk add --allow-untrusted "$@"
			return $?
		fi
		return 1
	else
		run_logged opkg install "$@"
	fi
}

pkg_version_matches() {
	local actual_ver="${1:-}" expected_ver="${2:-}"
	[ -n "$actual_ver" ] && [ -n "$expected_ver" ] || return 1
	if [ "$actual_ver" = "$expected_ver" ]; then
		return 0
	fi
	case "$actual_ver" in
	"${expected_ver}-"*) return 0 ;;
	esac
	return 1
}

pkg_install_routex_file() {
	local pkg_name="$1" pkg_file="$2" target_ver="$3" cur_ver="" cmp=""
	if [ "$PM" = "apk" ]; then
		pkg_install_files 1 "$pkg_file"
		return $?
	fi
	cur_ver=$(pkg_installed_version "$pkg_name" 2>/dev/null || true)
	if [ -n "$cur_ver" ]; then
		cmp=$(vercmp "$cur_ver" "$target_ver" 2>/dev/null || echo 0)
		if [ "$cmp" = "1" ]; then
			log "info: downgrading $pkg_name ($cur_ver -> $target_ver) with opkg --force-downgrade"
			pkg_install_files 1 --force-downgrade "$pkg_file"
			return $?
		elif [ "$cmp" = "0" ]; then
			log "info: reinstalling $pkg_name ($cur_ver -> $target_ver) with opkg --force-reinstall"
			pkg_install_files 1 --force-reinstall "$pkg_file"
			return $?
		fi
	fi
	pkg_install_files 1 "$pkg_file"
}

verify_installed_routex_pkg() {
	local pkg_name="$1" expected_ver="$2" actual_ver=""
	actual_ver=$(pkg_installed_version "$pkg_name" 2>/dev/null || true)
	if pkg_version_matches "$actual_ver" "$expected_ver"; then
		return 0
	fi
	log "error: post-install version mismatch for $pkg_name: expected=$expected_ver actual=${actual_ver:-none}"
	return 1
}

http_get() {
	local url="$1" out="$2" errf="" rc=0 code="" err_line=""
	LAST_FETCH_ERROR=""
	if [ -n "$WORK" ] && [ -d "$WORK" ]; then
		errf="$WORK/.http_err.$$"
	else
		errf="/tmp/.routex_http_err.$$"
	fi
	: >"$errf" 2>/dev/null || true

	if command -v curl >/dev/null 2>&1; then
		code=$(curl --fail --location --connect-timeout 10 --max-time 60 -sS '--write-out=%{http_code}' -o "$out" "$url" 2>"$errf") || rc=$?
		if [ -s "$errf" ]; then
			while IFS= read -r err_line || [ -n "$err_line" ]; do
				log "curl: $err_line"
			done <"$errf"
		fi
		rm -f "$errf" 2>/dev/null || true
		if [ "$rc" = 0 ]; then
			case "$code" in
			[45][0-9][0-9])
				LAST_FETCH_ERROR="http_$code"
				rm -f "$out"
				return 1
				;;
			esac
			if [ ! -s "$out" ]; then
				LAST_FETCH_ERROR="incomplete_file"
				rm -f "$out"
				return 1
			fi
			return 0
		fi
		case "$code" in
		[45][0-9][0-9]) LAST_FETCH_ERROR="http_$code" ;;
		*)
			case "$rc" in
			6) LAST_FETCH_ERROR="dns_error" ;;
			7) LAST_FETCH_ERROR="conn_failed" ;;
			18 | 56) LAST_FETCH_ERROR="incomplete_file" ;;
			22) LAST_FETCH_ERROR="http_error" ;;
			28) LAST_FETCH_ERROR="timeout" ;;
			35 | 51 | 60) LAST_FETCH_ERROR="tls_error" ;;
			*) LAST_FETCH_ERROR="network_error" ;;
			esac
			;;
		esac
		rm -f "$out"
		return 1
	else
		wget -T 30 -O "$out" "$url" 2>"$errf" || rc=$?
		if [ -s "$errf" ]; then
			while IFS= read -r err_line || [ -n "$err_line" ]; do
				log "wget: $err_line"
			done <"$errf"
		fi
		if [ "$rc" = 0 ] && [ -s "$out" ]; then
			rm -f "$errf" 2>/dev/null || true
			return 0
		fi
		code=$(sed -n -e 's/.*ERROR \([0-9][0-9][0-9]\).*/\1/p' -e 's/.*HTTP error \([0-9][0-9][0-9]\).*/\1/p' "$errf" 2>/dev/null | head -n 1 || true)
		if [ -n "$code" ]; then
			LAST_FETCH_ERROR="http_$code"
		elif grep -qi 'bad address\|unable to resolve\|name or service' "$errf" 2>/dev/null; then
			LAST_FETCH_ERROR="dns_error"
		elif grep -qi 'timed out' "$errf" 2>/dev/null; then
			LAST_FETCH_ERROR="timeout"
		elif [ "$rc" = 0 ]; then
			LAST_FETCH_ERROR="incomplete_file"
		else
			LAST_FETCH_ERROR="network_error"
		fi
		rm -f "$errf" "$out" 2>/dev/null || true
		return 1
	fi
}

download_retry() {
	local url="$1" out="$2" max_tries="${3:-${ROUTEX_DOWNLOAD_RETRIES:-3}}" try=1
	while [ "$try" -le "$max_tries" ]; do
		rm -f "$out"
		if http_get "$url" "$out" && [ -s "$out" ]; then
			return 0
		fi
		# Do not waste retries on permanent 404 or DNS errors when failing over
		case "$LAST_FETCH_ERROR" in
		http_404 | dns_error) break ;;
		esac
		[ "$try" -ge "$max_tries" ] || sleep 1
		try=$((try + 1))
	done
	rm -f "$out"
	return 1
}

vercmp() {
	if [ "$PM" = "apk" ]; then
		case "$(apk version -t "$1" "$2" 2>/dev/null)" in
		'<') echo -1 ;;
		'>') echo 1 ;;
		*) echo 0 ;;
		esac
	elif opkg compare-versions "$1" = "$2"; then
		echo 0
	elif opkg compare-versions "$1" '<<' "$2"; then
		echo -1
	else
		echo 1
	fi
}

file_mode_octal() {
	local p="$1" m=""
	if command -v stat >/dev/null 2>&1; then
		m=$(stat -c '%a' "$p" 2>/dev/null || stat -f '%Lp' "$p" 2>/dev/null || true)
	fi
	case "$m" in
	[0-7][0-7][0-7] | [0-7][0-7][0-7][0-7]) printf '%s' "$m" ;;
	*) printf '0600' ;;
	esac
}

detect_trafira() {
	local pkg
	TRAFIRA_PRESENT=0
	TRAFIRA_WAS_RUNNING=0
	TRAFIRA_WAS_ENABLED=0
	TRAFIRA_STOPPED=0
	TRAFIRA_MIGRATION_ACTIVE=0
	TRAFIRA_INSTALLED_PKGS=""
	TRAFIRA_REMOVED_PKGS=0
	TRAFIRA_RB_DIR=""
	TRAFIRA_CREATED_ROUTEX_CFG=0
	TRAFIRA_PREV_ROUTEX_CFG=""
	TRAFIRA_PREV_ROUTEX_CFG_MODE=""
	TRAFIRA_CREATED_ROUTEX_DIR=0

	for pkg in $TRAFIRA_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			TRAFIRA_PRESENT=1
			TRAFIRA_INSTALLED_PKGS="$TRAFIRA_INSTALLED_PKGS $pkg"
		fi
	done

	if [ "$TRAFIRA_PRESENT" = 0 ]; then
		# Leftover /etc/config/trafira or /etc/trafira after an already-completed
		# migration to RouteX must not re-trigger Trafira migration on updates.
		if [ -n "$(pkg_installed_version routex)" ]; then
			return 0
		fi
		if [ ! -f "$ROUTEX_ROOT/etc/config/trafira" ] && [ ! -d "$ROUTEX_ROOT/etc/trafira" ]; then
			return 0
		fi
	fi

	TRAFIRA_PRESENT=1
	if [ -x "$ROUTEX_ROOT/etc/init.d/trafira" ]; then
		if "$ROUTEX_ROOT/etc/init.d/trafira" status >>"$LOG" 2>&1; then
			TRAFIRA_WAS_RUNNING=1
		fi
		if "$ROUTEX_ROOT/etc/init.d/trafira" enabled >>"$LOG" 2>&1; then
			TRAFIRA_WAS_ENABLED=1
		fi
	fi
}

stage_trafira_offline_rollback() {
	local rb pkg list_file tar_list p rel
	rb=$(expected_trafira_rb_dir)
	safe_rm_rf_trafira_rb_dir "$rb" || return 1
	mkdir -p "$rb/opkg-info" "$rb/files" || return 1

	backup_pkg_db "$rb" || return 1

	for pkg in $TRAFIRA_INSTALLED_PKGS; do
		printf '%s %s\n' "$pkg" "$(pkg_installed_version "$pkg")" >>"$rb/packages.manifest"
		tar_list="$rb/${pkg}.list"
		: >"$tar_list"
		if [ "$PM" = "opkg" ]; then
			cp -a "$ROUTEX_ROOT/usr/lib/opkg/info/${pkg}."* "$rb/opkg-info/" 2>/dev/null || true
			list_file="$ROUTEX_ROOT/usr/lib/opkg/info/${pkg}.list"
			if [ -s "$list_file" ]; then
				while IFS= read -r p; do
					[ -n "$p" ] || continue
					rel="${p#/}"
					if [ -e "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
						if [ ! -d "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
							printf '%s\n' "$rel" >>"$tar_list"
						fi
					fi
				done <"$list_file"
			fi
		elif [ "$PM" = "apk" ]; then
			apk info -L "$pkg" 2>/dev/null | sed '1d' | while IFS= read -r p; do
				[ -n "$p" ] || continue
				rel="${p#/}"
				if [ -e "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
					if [ ! -d "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
						printf '%s\n' "$rel" >>"$tar_list"
					fi
				fi
			done
		fi
		if [ -s "$tar_list" ]; then
			(cd "${ROUTEX_ROOT:-/}" && tar -cf "$rb/files/${pkg}.tar" -T "$tar_list") >>"$LOG" 2>&1 || return 1
		fi
	done

	if [ -f "$ROUTEX_ROOT/etc/config/trafira" ]; then
		cp -p "$ROUTEX_ROOT/etc/config/trafira" "$rb/trafira.config.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/config/trafira" "$rb/trafira.config.bak" || return 1
	fi
	if [ -d "$ROUTEX_ROOT/etc/trafira" ]; then
		cp -a "$ROUTEX_ROOT/etc/trafira" "$rb/etc-trafira" 2>/dev/null || return 1
	fi
	if [ -f "$ROUTEX_ROOT/etc/init.d/trafira" ]; then
		cp -p "$ROUTEX_ROOT/etc/init.d/trafira" "$rb/trafira.init.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/init.d/trafira" "$rb/trafira.init.bak" || return 1
	fi

	TRAFIRA_RB_DIR="$rb"
	return 0
}

prepare_trafira_migration() {
	local pkg routex_dir_existed=0 need_cfg_copy=0 need_dir_copy=0
	[ "$TRAFIRA_PRESENT" = 1 ] || return 0

	if [ -d "$ROUTEX_ROOT/etc/routex" ]; then
		routex_dir_existed=1
	fi

	acquire_state_lock
	step migrate "$(t 'Preparing migration from Trafira to RouteX' 'Подготовка переноса данных из Trafira в RouteX')"

	if ! stage_trafira_offline_rollback; then
		fail 1 "$(t 'Cannot prepare local offline rollback bundle for Trafira; aborting before modifying system' 'Невозможно подготовить локальный комплект восстановления Trafira; миграция прервана до изменения системы')"
	fi

	if [ -f "$ROUTEX_ROOT/etc/config/routex" ]; then
		TRAFIRA_PREV_ROUTEX_CFG="$TRAFIRA_RB_DIR/routex.preexisting.config"
		TRAFIRA_PREV_ROUTEX_CFG_MODE=$(file_mode_octal "$ROUTEX_ROOT/etc/config/routex")
		cp -p "$ROUTEX_ROOT/etc/config/routex" "$TRAFIRA_PREV_ROUTEX_CFG" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/config/routex" "$TRAFIRA_PREV_ROUTEX_CFG" 2>/dev/null ||
			fail 1 "$(t 'Failed to back up pre-existing /etc/config/routex before Trafira migration' 'Не удалось сохранить существующий /etc/config/routex перед миграцией Trafira')"
		TRAFIRA_CREATED_ROUTEX_CFG=0
	elif [ -f "$ROUTEX_ROOT/etc/config/trafira" ]; then
		need_cfg_copy=1
		TRAFIRA_CREATED_ROUTEX_CFG=1
	fi

	if [ -d "$ROUTEX_ROOT/etc/trafira" ] && [ "$routex_dir_existed" = 0 ]; then
		need_dir_copy=1
		TRAFIRA_CREATED_ROUTEX_DIR=1
	fi

	TRAFIRA_MIGRATION_ACTIVE=1
	if ! write_update_state "trafira_migrating"; then
		fail 1 "$(t 'Failed to record Trafira migration state; aborting before modifying system' 'Не удалось записать состояние миграции Trafira; миграция прервана до изменения системы')"
	fi

	if [ "$need_cfg_copy" = 1 ]; then
		if ! cp -f "$ROUTEX_ROOT/etc/config/trafira" "$ROUTEX_ROOT/etc/config/trafira.routex-backup" 2>/dev/null ||
			! cp -f "$ROUTEX_ROOT/etc/config/trafira" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
			rollback_trafira_migration
			cleanup_dual_rollback_state
			fail 1 "$(t 'Failed to copy /etc/config/trafira to /etc/config/routex' 'Не удалось скопировать /etc/config/trafira в /etc/config/routex')"
		fi
		chmod 0600 "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
		info "$(t 'Copied /etc/config/trafira -> /etc/config/routex' 'Скопирован /etc/config/trafira -> /etc/config/routex')"
	fi

	if [ "$need_dir_copy" = 1 ]; then
		mkdir -p "$ROUTEX_ROOT/etc/routex"
		if ! cp -a "$ROUTEX_ROOT/etc/trafira/." "$ROUTEX_ROOT/etc/routex/" 2>/dev/null; then
			rollback_trafira_migration
			cleanup_dual_rollback_state
			fail 1 "$(t 'Failed to copy /etc/trafira to /etc/routex' 'Не удалось скопировать /etc/trafira в /etc/routex')"
		fi
		info "$(t 'Copied /etc/trafira -> /etc/routex' 'Скопирован /etc/trafira -> /etc/routex')"
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/trafira" ]; then
		if ! "$ROUTEX_ROOT/etc/init.d/trafira" stop >>"$LOG" 2>&1; then
			rollback_trafira_migration
			cleanup_dual_rollback_state
			fail 4 "$(t 'Failed to stop Trafira service before migration' 'Не удалось остановить сервис Trafira перед миграцией')"
		fi
		TRAFIRA_STOPPED=1
		if ! "$ROUTEX_ROOT/etc/init.d/trafira" disable >>"$LOG" 2>&1; then
			rollback_trafira_migration
			cleanup_dual_rollback_state
			fail 4 "$(t 'Failed to disable Trafira autostart before migration' 'Не удалось отключить автозапуск Trafira перед миграцией')"
		fi
		if ! write_update_state "trafira_migrating"; then
			rollback_trafira_migration
			cleanup_dual_rollback_state
			fail 1 "$(t 'Failed to update Trafira migration state' 'Не удалось обновить состояние миграции Trafira')"
		fi
	fi

	# Remove conflicting Trafira packages before installing RouteX (routex declares Conflicts: trafira).
	# Remove the translation package first: its dependency keeps luci-app-trafira and
	# trafira selected in apk's dependency solver if it is left installed.
	# Order: optional LuCI variant, translation, LuCI app, then base trafira package.
	for pkg in luci-app-trafira-warp $TRAFIRA_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			if ! pkg_remove "$pkg"; then
				rollback_trafira_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Failed to remove conflicting Trafira package %s before RouteX install' 'Не удалось удалить конфликтующий пакет Trafira %s перед установкой RouteX' "$pkg")"
			fi
			TRAFIRA_REMOVED_PKGS=1
		fi
	done

	if ! write_update_state "trafira_removed"; then
		rollback_trafira_migration
		cleanup_dual_rollback_state
		fail 1 "$(t 'Failed to record Trafira package removal state' 'Не удалось записать состояние удаления пакетов Trafira')"
	fi
}

finalize_trafira_migration() {
	local pkg
	[ "$TRAFIRA_PRESENT" = 1 ] || return 0

	for pkg in $TRAFIRA_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			pkg_remove "$pkg" || warn "$(t 'Could not remove old package %s' 'Не удалось удалить старый пакет %s' "$pkg")"
		fi
	done
	if [ -n "${TRAFIRA_RB_DIR:-}" ]; then
		safe_rm_rf_trafira_rb_dir "$TRAFIRA_RB_DIR" 2>/dev/null || true
		TRAFIRA_RB_DIR=""
	fi
}

trafira_check_manifest_drift() {
	local rb="$1"
	local mpkg="" mver="" cur_ver="" list_file="" rel="" pkg_bad=0
	TRAFIRA_MISSING_PKGS=""

	if [ -n "$rb" ] && [ -s "$rb/packages.manifest" ]; then
		while read -r mpkg mver; do
			[ -n "$mpkg" ] || continue
			pkg_bad=0
			cur_ver=$(pkg_installed_version "$mpkg")
			if [ -z "$cur_ver" ] || { [ -n "$mver" ] && [ "$cur_ver" != "$mver" ]; }; then
				pkg_bad=1
			elif [ -s "$rb/${mpkg}.list" ]; then
				list_file="$rb/${mpkg}.list"
				while IFS= read -r rel; do
					[ -n "$rel" ] || continue
					if [ ! -e "${ROUTEX_ROOT:-}/$rel" ] && [ ! -L "${ROUTEX_ROOT:-}/$rel" ]; then
						pkg_bad=1
						break
					fi
				done <"$list_file"
			fi
			if [ "$pkg_bad" = 1 ]; then
				TRAFIRA_MISSING_PKGS="$TRAFIRA_MISSING_PKGS $mpkg"
			fi
		done <"$rb/packages.manifest"
	else
		for mpkg in $TRAFIRA_INSTALLED_PKGS; do
			if [ -z "$(pkg_installed_version "$mpkg")" ]; then
				TRAFIRA_MISSING_PKGS="$TRAFIRA_MISSING_PKGS $mpkg"
			fi
		done
	fi

	[ -n "$TRAFIRA_MISSING_PKGS" ]
}

rollback_trafira_migration() {
	local pkg="" mver="" rb="${TRAFIRA_RB_DIR:-}" rb_ok=1 need_pkg_restore=0 restore_pkgs=""
	local attempt=0 trafira_up=0
	TRAFIRA_ROLLBACK_CONFIRMED=0
	TRAFIRA_MISSING_PKGS=""
	[ "$TRAFIRA_PRESENT" = 1 ] || return 0
	if [ -n "$rb" ] && ! validate_trafira_rb_dir "$rb"; then
		warn "$(t 'Refusing invalid Trafira rollback directory %s (expected %s)' 'Отказ от некорректного каталога отката Trafira %s (ожидается %s)' "$rb" "$(expected_trafira_rb_dir)")"
		rb=""
		TRAFIRA_RB_DIR=""
		rb_ok=0
	fi
	if [ "$TRAFIRA_REMOVED_PKGS" = 1 ]; then
		need_pkg_restore=1
	fi
	if trafira_check_manifest_drift "$rb"; then
		need_pkg_restore=1
	fi
	if [ "${TRAFIRA_MIGRATION_ACTIVE:-0}" != 1 ] && [ "$TRAFIRA_STOPPED" != 1 ] && [ "$need_pkg_restore" != 1 ] && [ "$TRAFIRA_CREATED_ROUTEX_CFG" != 1 ] && [ "$TRAFIRA_CREATED_ROUTEX_DIR" != 1 ] && [ -z "${TRAFIRA_PREV_ROUTEX_CFG:-}" ]; then
		TRAFIRA_ROLLBACK_CONFIRMED=1
		return 0
	fi

	if ! write_update_state "rolling_back"; then
		warn "$(t 'Failed to record rolling_back state in update journal; preserving rollback materials' 'Не удалось записать этап rolling_back в журнал состояния; материалы отката будут сохранены')"
		rb_ok=0
	fi
	warn "$(t 'Rolling back to previous Trafira package and service state offline' 'Офлайн-откат к прежним пакетам, настройкам и состоянию сервиса Trafira')"
	# Only remove RouteX when this was a pure Trafira -> RouteX migration (no prior RouteX update rollback).
	if [ "${ROLLBACK_READY:-0}" != 1 ]; then
		if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
			"$ROUTEX_ROOT/etc/init.d/routex" stop >>"$LOG" 2>&1 || true
			"$ROUTEX_ROOT/etc/init.d/routex" disable >>"$LOG" 2>&1 || true
		fi
		for pkg in luci-i18n-routex-ru luci-app-routex routex; do
			if [ -n "$(pkg_installed_version "$pkg")" ]; then
				pkg_remove "$pkg" >>"$LOG" 2>&1 || true
			fi
		done
	fi

	if [ "$need_pkg_restore" = 1 ] && [ -n "$rb" ] && [ -d "$rb" ]; then
		if [ "$TRAFIRA_REMOVED_PKGS" = 1 ]; then
			restore_pkgs="$TRAFIRA_INSTALLED_PKGS"
			if [ -s "$rb/packages.manifest" ]; then
				restore_pkgs=""
				while read -r pkg mver; do
					[ -n "$pkg" ] || continue
					restore_pkgs="$restore_pkgs $pkg"
				done <"$rb/packages.manifest"
			fi
		else
			restore_pkgs="$TRAFIRA_MISSING_PKGS"
		fi
		for pkg in $restore_pkgs; do
			if [ -s "$rb/files/${pkg}.tar.gz" ]; then
				(cd "${ROUTEX_ROOT:-/}" && tar -xzf "$rb/files/${pkg}.tar.gz") >>"$LOG" 2>&1 || rb_ok=0
			elif [ -s "$rb/files/${pkg}.tar" ]; then
				(cd "${ROUTEX_ROOT:-/}" && tar -xf "$rb/files/${pkg}.tar") >>"$LOG" 2>&1 || rb_ok=0
			fi
		done
		if [ "$PM" = "opkg" ] && [ -d "$rb/opkg-info" ]; then
			mkdir -p "$ROUTEX_ROOT/usr/lib/opkg/info"
			cp -a "$rb/opkg-info/." "$ROUTEX_ROOT/usr/lib/opkg/info/" 2>/dev/null || true
		fi
		# shellcheck disable=SC2086
		restore_pkg_db_exact "$rb" $restore_pkgs || rb_ok=0
	fi

	if [ -n "$rb" ] && [ -f "$rb/trafira.config.bak" ]; then
		cp -p "$rb/trafira.config.bak" "$ROUTEX_ROOT/etc/config/trafira" 2>/dev/null ||
			cp -f "$rb/trafira.config.bak" "$ROUTEX_ROOT/etc/config/trafira" || rb_ok=0
	fi
	if [ -n "$rb" ] && [ -d "$rb/etc-trafira" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/trafira"
		cp -a "$rb/etc-trafira/." "$ROUTEX_ROOT/etc/trafira/" 2>/dev/null || true
	fi
	if [ -n "$rb" ] && [ -f "$rb/trafira.init.bak" ] && [ ! -f "$ROUTEX_ROOT/etc/init.d/trafira" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/init.d"
		cp -p "$rb/trafira.init.bak" "$ROUTEX_ROOT/etc/init.d/trafira" 2>/dev/null ||
			cp -f "$rb/trafira.init.bak" "$ROUTEX_ROOT/etc/init.d/trafira" || true
		chmod 0755 "$ROUTEX_ROOT/etc/init.d/trafira" 2>/dev/null || true
	fi

	if [ "$TRAFIRA_CREATED_ROUTEX_CFG" = 1 ]; then
		rm -f "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/config/trafira.routex-backup"
	elif [ -n "${TRAFIRA_PREV_ROUTEX_CFG:-}" ] && [ -f "$TRAFIRA_PREV_ROUTEX_CFG" ]; then
		if ! cp -p "$TRAFIRA_PREV_ROUTEX_CFG" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
			cp -f "$TRAFIRA_PREV_ROUTEX_CFG" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || rb_ok=0
			chmod "${TRAFIRA_PREV_ROUTEX_CFG_MODE:-0600}" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
		fi
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/trafira" ]; then
		if [ "$TRAFIRA_WAS_ENABLED" = 1 ]; then
			if ! "$ROUTEX_ROOT/etc/init.d/trafira" enable >>"$LOG" 2>&1; then
				warn "$(t 'Failed to re-enable Trafira autostart during rollback' 'Не удалось восстановить автозапуск Trafira при откате')"
				rb_ok=0
			fi
			if ! "$ROUTEX_ROOT/etc/init.d/trafira" enabled >>"$LOG" 2>&1; then
				warn "$(t 'Trafira rollback verification failed: autostart is not enabled' 'Проверка отката Trafira не пройдена: автозапуск не включён')"
				rb_ok=0
			fi
		else
			if ! "$ROUTEX_ROOT/etc/init.d/trafira" disable >>"$LOG" 2>&1; then
				warn "$(t 'Failed to disable Trafira autostart during rollback' 'Не удалось отключить автозапуск Trafira при откате')"
				rb_ok=0
			fi
			if "$ROUTEX_ROOT/etc/init.d/trafira" enabled >>"$LOG" 2>&1; then
				warn "$(t 'Trafira rollback verification failed: autostart is still enabled' 'Проверка отката Trafira не пройдена: автозапуск всё ещё включён')"
				rb_ok=0
			fi
		fi
		if [ "$TRAFIRA_WAS_RUNNING" = 1 ]; then
			if ! "$ROUTEX_ROOT/etc/init.d/trafira" start >>"$LOG" 2>&1; then
				warn "$(t 'Failed to restore Trafira service automatically' 'Не удалось автоматически восстановить сервис Trafira')"
				rb_ok=0
			else
				trafira_up=0
				attempt=0
				while [ "$attempt" -lt 3 ]; do
					if "$ROUTEX_ROOT/etc/init.d/trafira" status >>"$LOG" 2>&1; then
						trafira_up=1
						break
					fi
					attempt=$((attempt + 1))
					[ "$attempt" -lt 3 ] && sleep 1
				done
				if [ "$trafira_up" != 1 ]; then
					warn "$(t 'Trafira rollback verification failed: service is not running' 'Проверка отката Trafira не пройдена: сервис не запущен')"
					rb_ok=0
				fi
			fi
		elif "$ROUTEX_ROOT/etc/init.d/trafira" status >>"$LOG" 2>&1; then
			if ! "$ROUTEX_ROOT/etc/init.d/trafira" stop >>"$LOG" 2>&1; then
				warn "$(t 'Failed to stop Trafira service during rollback' 'Не удалось остановить сервис Trafira при откате')"
				rb_ok=0
			elif "$ROUTEX_ROOT/etc/init.d/trafira" status >>"$LOG" 2>&1; then
				warn "$(t 'Trafira rollback verification failed: service is still running' 'Проверка отката Trafira не пройдена: сервис всё ещё запущен')"
				rb_ok=0
			fi
		fi
	elif [ "$TRAFIRA_WAS_RUNNING" = 1 ] || [ "$TRAFIRA_WAS_ENABLED" = 1 ]; then
		warn "$(t 'Trafira rollback verification failed: /etc/init.d/trafira is missing' 'Проверка отката Trafira не пройдена: отсутствует /etc/init.d/trafira')"
		rb_ok=0
	fi

	if trafira_check_manifest_drift "$rb"; then
		rb_ok=0
	fi
	if [ "$rb_ok" = 1 ]; then
		TRAFIRA_ROLLBACK_CONFIRMED=1
		if [ "${ROLLBACK_READY:-0}" != 1 ]; then
			if ! clear_update_state; then
				TRAFIRA_ROLLBACK_CONFIRMED=0
				warn "$(t 'Trafira rollback restored, but update state could not be cleared; preserving rollback materials in %s' 'Trafira восстановлена, но журнал состояния не удалось очистить; материалы сохранены в %s' "${rb:-$(update_state_dir)}")"
			else
				if [ -n "$rb" ]; then
					safe_rm_rf_trafira_rb_dir "$rb" 2>/dev/null || true
					TRAFIRA_RB_DIR=""
				fi
				if [ "$TRAFIRA_CREATED_ROUTEX_DIR" = 1 ]; then
					safe_rm_rf_under "$ROUTEX_ROOT/etc/routex" "$ROUTEX_ROOT/etc" 2>/dev/null || true
				fi
			fi
		fi
	else
		TRAFIRA_ROLLBACK_CONFIRMED=0
		warn "$(t 'Trafira rollback incomplete; preserving rollback materials in %s' 'Откат Trafira не подтверждён; материалы сохранены в %s' "${rb:-$(update_state_dir)}")"
	fi
	TRAFIRA_STOPPED=0
	TRAFIRA_MIGRATION_ACTIVE=0
	TRAFIRA_REMOVED_PKGS=0
	TRAFIRA_CREATED_ROUTEX_CFG=0
	TRAFIRA_CREATED_ROUTEX_DIR=0
}

detect_forkop() {
	local pkg cfg
	FORKOP_PRESENT=0
	FORKOP_WAS_RUNNING=0
	FORKOP_WAS_ENABLED=0
	FORKOP_STATE_WAS_RUNNING=0
	FORKOP_STATE_WAS_ENABLED=0
	FORKOP_STOPPED=0
	FORKOP_MIGRATION_ACTIVE=0
	FORKOP_INSTALLED_PKGS=""
	FORKOP_CORE_INSTALLED=0
	FORKOP_REMOVED_PKGS=0
	FORKOP_RB_DIR=""
	FORKOP_CREATED_ROUTEX_CFG=0
	FORKOP_PREV_ROUTEX_CFG=""
	FORKOP_PREV_ROUTEX_CFG_MODE=""
	FORKOP_CREATED_ROUTEX_DIR=0
	FORKOP_CONVERTED_CFG=""
FORKOP_CONVERTED_MODEL=""
	FORKOP_STAGED_SIDE_EFFECTS=""

	for pkg in $FORKOP_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			FORKOP_PRESENT=1
			FORKOP_INSTALLED_PKGS="$FORKOP_INSTALLED_PKGS $pkg"
		fi
	done
	if [ -n "$(pkg_installed_version "sing-box-forkop")" ]; then
		FORKOP_CORE_INSTALLED=1
	fi

	cfg="${FORKOP_CONFIG_PATH:-$ROUTEX_ROOT/etc/config/forkop}"
	if [ "$FORKOP_PRESENT" = 0 ]; then
		if [ "$FORKOP_PREVIEW_ONLY" = 1 ] || [ "$FORKOP_MIGRATE_EXPLICIT" = 1 ]; then
			FORKOP_PRESENT=1
		else
			# Leftover /etc/config/forkop after an already-completed migration must not
			# re-trigger Forkop migration on ordinary RouteX updates.
			if [ -n "$(pkg_installed_version routex)" ]; then
				return 0
			fi
			if [ ! -f "$cfg" ]; then
				return 0
			fi
			FORKOP_PRESENT=1
		fi
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/forkop" ]; then
		if "$ROUTEX_ROOT/etc/init.d/forkop" status >>"$LOG" 2>&1; then
			FORKOP_WAS_RUNNING=1
		fi
		if "$ROUTEX_ROOT/etc/init.d/forkop" enabled >>"$LOG" 2>&1; then
			FORKOP_WAS_ENABLED=1
		fi
	fi
	if [ -x "$ROUTEX_ROOT/etc/init.d/forkop-state" ]; then
		if "$ROUTEX_ROOT/etc/init.d/forkop-state" status >>"$LOG" 2>&1; then
			FORKOP_STATE_WAS_RUNNING=1
		fi
		if "$ROUTEX_ROOT/etc/init.d/forkop-state" enabled >>"$LOG" 2>&1; then
			FORKOP_STATE_WAS_ENABLED=1
		fi
	fi
}

extract_migrator_lib_from_pkg() {
	local pkg_file="$1" out_dir="$WORK/migrator-pkg" tmp_dir="$WORK/migrator-tmp"
	[ -n "$pkg_file" ] && [ -s "$pkg_file" ] || return 1

	safe_rm_rf_under "$out_dir" "$WORK" || return 1
	safe_rm_rf_under "$tmp_dir" "$WORK" || return 1
	mkdir -p "$out_dir" "$tmp_dir" || return 1

	case "$pkg_file" in
	*.ipk)
		if tar -xzf "$pkg_file" -C "$tmp_dir" >>"$LOG" 2>&1; then
			:
		elif command -v ar >/dev/null 2>&1 && (cd "$tmp_dir" && ar x "$pkg_file") >>"$LOG" 2>&1; then
			:
		else
			return 1
		fi
		if [ -f "$tmp_dir/data.tar.gz" ]; then
			tar -xzf "$tmp_dir/data.tar.gz" -C "$out_dir" >>"$LOG" 2>&1 || return 1
		else
			return 1
		fi
		;;
	*.apk)
		if command -v apk >/dev/null 2>&1 && apk extract --allow-untrusted --destination "$out_dir" "$pkg_file" >>"$LOG" 2>&1 &&
			[ -f "$out_dir/usr/lib/routex/config/forkop_migration.uc" ]; then
			:
		elif tar -xzf "$pkg_file" -C "$out_dir" >>"$LOG" 2>&1 &&
			[ -f "$out_dir/usr/lib/routex/config/forkop_migration.uc" ]; then
			:
		else
			return 1
		fi
		;;
	*)
		return 1
		;;
	esac

	if [ -f "$out_dir/usr/lib/routex/config/forkop_migration.uc" ]; then
		printf '%s' "$out_dir/usr/lib/routex"
		return 0
	fi
	return 1
}

resolve_forkop_migrator_lib() {
	local pkg_file="${1:-}" extracted=""
	if [ -n "${ROUTEX_MIGRATOR_LIB:-}" ] && [ -f "$ROUTEX_MIGRATOR_LIB/config/forkop_migration.uc" ]; then
		printf '%s' "$ROUTEX_MIGRATOR_LIB"
		return 0
	fi
	if [ -f "$ROUTEX_ROOT/usr/lib/routex/config/forkop_migration.uc" ]; then
		printf '%s' "$ROUTEX_ROOT/usr/lib/routex"
		return 0
	fi
	if [ -n "$pkg_file" ] && [ -s "$pkg_file" ]; then
		extracted=$(extract_migrator_lib_from_pkg "$pkg_file") || return 1
		printf '%s' "$extracted"
		return 0
	fi
	return 1
}

effective_core_engine() {
	if [ "${CORE_ENGINE:-}" = "tachyon-core" ]; then
		printf 'tachyon-core'
	else
		printf 'sing-box'
	fi
}

run_service_cmd_safe() {
	local stage="$1"
	shift
	local out_file="${WORK:-/tmp}/svc-cmd.$$.out"
	local rc=0
	: >"$out_file"
	chmod 0600 "$out_file" 2>/dev/null || true
	"$@" >"$out_file" 2>&1 || rc=$?
	rm -f "$out_file"
	if [ "$rc" = 0 ]; then
		log "service: stage=$stage exit_code=0"
	else
		log "error: stage=$stage exit_code=$rc"
	fi
	return "$rc"
}

tachyon_release_manifest_digest() {
	local lib="$1" url="$2" sums
	case "$url" in
		"https://github.com/$TACHYON_CORE_REPO/releases/download/"*) ;;
		*) return 1 ;;
	esac
	sums=$(mktemp "$WORK/tachyon-sha256.XXXXXX") || return 1
	if download_retry "${url%/*}/SHA256SUMS" "$sums"; then
		ucode -L "$lib" "$lib/components/updater.uc" checksum-manifest-digest "${url##*/}" <"$sums" 2>/dev/null || true
	fi
	rm -f "$sums"
}

stage_preflight_tachyon_core() {
	local migrator_lib="$1"
	local updater="$migrator_lib/components/updater.uc"
	local stage_dir="$WORK/preflight-core"
	local releases_json="$stage_dir/releases.json"
	local release_json="$stage_dir/release.json"
	local arch="" distrib_arch="" arch_suffix="" tag="" url="" name="" file=""
	local tc_expected="" tc_digest="" tc_actual="" bin_found=""

	[ -f "$updater" ] || return 1
	rm -rf "$stage_dir"
	mkdir -p "$stage_dir"
	arch=$(uname -m)
	distrib_arch=$(sed -n "s/^DISTRIB_ARCH=['\"]\([^'\"]*\)['\"].*/\1/p" "$ROUTEX_ROOT/etc/openwrt_release" 2>/dev/null | head -n 1)
	arch_suffix=$(ucode -L "$migrator_lib" "$updater" tachyon-core-arch-suffix "$arch" "$distrib_arch" 2>/dev/null || true)
	[ -n "$arch_suffix" ] || return 1

	if download_retry "$API_URL/repos/$TACHYON_CORE_REPO/releases?per_page=10" "$releases_json"; then
		tag=$(ucode -L "$migrator_lib" "$updater" tachyon-core-release-tag <"$releases_json" 2>/dev/null || true)
	fi
	[ -n "$tag" ] || return 1

	ucode -L "$migrator_lib" "$updater" release-by-tag "$tag" <"$releases_json" >"$release_json" 2>/dev/null || true
	url=$(ucode -L "$migrator_lib" "$updater" tachyon-core-asset-url "$arch_suffix" "$EXT" <"$release_json" 2>/dev/null || true)
	[ -n "$url" ] || return 1

	name=${url##*/}
	file="$stage_dir/$name"
	download_retry "$url" "$file" || return 1

	tc_expected=$(ucode -L "$migrator_lib" "$updater" release-asset-digest-by-url "$url" <"$release_json" 2>/dev/null || true)
	if [ -z "$tc_expected" ] && command -v jsonfilter >/dev/null 2>&1; then
		tc_digest=$(jsonfilter -i "$release_json" -e "@.assets[@.name=\"$name\"].digest" 2>/dev/null || true)
		case "$tc_digest" in
		sha256:*) tc_expected=$(printf '%s' "${tc_digest#sha256:}" | tr 'A-F' 'a-f') ;;
		esac
	fi
	if [ -n "$tc_expected" ] && ! printf '%s\n' "$tc_expected" | grep -Eq '^[0-9a-f]{64}$'; then
		tc_expected=""
	fi
	if [ -z "$tc_expected" ]; then
		tc_expected=$(tachyon_release_manifest_digest "$migrator_lib" "$url" || true)
	fi
	if [ -n "$tc_expected" ]; then
		tc_actual=$(compute_sha256 "$file" 2>/dev/null | tr 'A-F' 'a-f' || true)
		[ "$tc_actual" = "$tc_expected" ] || {
			rm -f "$file"
			return 1
		}
	elif [ "$ALLOW_UNVERIFIED" != 1 ]; then
		rm -f "$file"
		return 1
	fi

	mkdir -p "$stage_dir/extract"
	case "$name" in
	*.tar.gz | *.tgz)
		tar -xzf "$file" -C "$stage_dir/extract" >/dev/null 2>&1 || return 1
		PREFLIGHT_CORE_PKG_FILE=""
		;;
	*.ipk)
		tar -xzf "$file" -C "$stage_dir/extract" ./data.tar.gz >/dev/null 2>&1 ||
			tar -xzf "$file" -C "$stage_dir/extract" data.tar.gz >/dev/null 2>&1 || return 1
		tar -xzf "$stage_dir/extract/data.tar.gz" -C "$stage_dir/extract" >/dev/null 2>&1 || return 1
		PREFLIGHT_CORE_PKG_FILE="$file"
		;;
	*.apk)
		if command -v apk >/dev/null 2>&1 && apk extract --allow-untrusted --destination "$stage_dir/extract" "$file" >/dev/null 2>&1; then
			:
		else
			tar -xzf "$file" -C "$stage_dir/extract" >/dev/null 2>&1 || return 1
		fi
		PREFLIGHT_CORE_PKG_FILE="$file"
		;;
	*)
		return 1
		;;
	esac

	if [ -f "$stage_dir/extract/usr/bin/tachyon-core" ]; then
		bin_found="$stage_dir/extract/usr/bin/tachyon-core"
	else
		bin_found=$(find "$stage_dir/extract" -type f -path '*/bin/tachyon-core' 2>/dev/null | head -n 1)
	fi
	if [ -z "$bin_found" ]; then
		bin_found=$(find "$stage_dir/extract" -maxdepth 2 -type f -name tachyon-core 2>/dev/null | head -n 1)
	fi
	[ -n "$bin_found" ] && [ -f "$bin_found" ] || return 1
	cp -f "$bin_found" "$stage_dir/tachyon-core" || return 1
	chmod 0755 "$stage_dir/tachyon-core" || return 1
	PREFLIGHT_CORE_SOURCE="staged"
	PREFLIGHT_CORE_BIN="$stage_dir/tachyon-core"
	PREFLIGHT_CORE_SHA256=$(compute_sha256 "$PREFLIGHT_CORE_BIN" 2>/dev/null | tr 'A-F' 'a-f' || true)
	[ -n "$PREFLIGHT_CORE_SHA256" ] || return 1
	return 0
}

resolve_preflight_core_bin() {
	local migrator_lib="${1:-}"
	local core_choice="" found_bin=""
	PREFLIGHT_CORE_SOURCE=""
	PREFLIGHT_CORE_BIN=""
	PREFLIGHT_CORE_SHA256=""
	PREFLIGHT_CORE_PKG_FILE=""

	core_choice=$(effective_core_engine)
	if [ "$core_choice" = "tachyon-core" ]; then
		if [ -x "$ROUTEX_ROOT/usr/bin/tachyon-core" ]; then
			found_bin="$ROUTEX_ROOT/usr/bin/tachyon-core"
		elif command -v tachyon-core >/dev/null 2>&1; then
			found_bin=$(command -v tachyon-core)
		fi
		if [ -n "$found_bin" ] && [ -x "$found_bin" ]; then
			PREFLIGHT_CORE_SOURCE="installed"
			PREFLIGHT_CORE_BIN="$found_bin"
			PREFLIGHT_CORE_SHA256=$(compute_sha256 "$found_bin" 2>/dev/null | tr 'A-F' 'a-f' || true)
			[ -n "$PREFLIGHT_CORE_SHA256" ] || return 1
			return 0
		fi
		if [ -n "$migrator_lib" ] && stage_preflight_tachyon_core "$migrator_lib"; then
			return 0
		fi
		return 1
	fi
	if [ -x "$ROUTEX_ROOT/usr/bin/sing-box" ]; then
		found_bin="$ROUTEX_ROOT/usr/bin/sing-box"
	elif command -v sing-box >/dev/null 2>&1; then
		found_bin=$(command -v sing-box)
	fi
	if [ -n "$found_bin" ] && [ -x "$found_bin" ]; then
		PREFLIGHT_CORE_SOURCE="installed"
		PREFLIGHT_CORE_BIN="$found_bin"
		PREFLIGHT_CORE_SHA256=$(compute_sha256 "$found_bin" 2>/dev/null | tr 'A-F' 'a-f' || true)
		[ -n "$PREFLIGHT_CORE_SHA256" ] || return 1
		return 0
	fi
	return 1
}

preflight_validate_forkop_migration() {
	local migrator_lib="$1"
	local model_file="$FORKOP_CONVERTED_MODEL"
	local preflight_sb="$WORK/preflight-sing-box.json"
	local preflight_err="$WORK/preflight-check.err"
	local core_choice="" core_bin="" core_ver="1.12.0" rc=0

	core_choice=$(effective_core_engine)

	if [ -z "$model_file" ] || [ ! -s "$model_file" ]; then
		fail 1 "$(t 'Pre-flight check failed (stage=preflight_model, exit_code=1): converted model fixture is missing; Forkop remains untouched' 'Предварительная проверка не пройдена (stage=preflight_model, exit_code=1): отсутствует модель конфигурации; Forkop не изменён')"
	fi

	if [ ! -f "$migrator_lib/config/validator.uc" ]; then
		fail 1 "$(t 'Pre-flight check failed (stage=preflight_validator_missing, exit_code=1): RouteX validator (config/validator.uc) is missing; Forkop remains untouched' 'Предварительная проверка не пройдена (stage=preflight_validator_missing, exit_code=1): отсутствует валидатор RouteX (config/validator.uc); Forkop не изменён')"
	fi

	if [ ! -f "$migrator_lib/singbox/generator.uc" ]; then
		fail 1 "$(t 'Pre-flight check failed (stage=preflight_generator_missing, exit_code=1): RouteX config generator (singbox/generator.uc) is missing; Forkop remains untouched' 'Предварительная проверка не пройдена (stage=preflight_generator_missing, exit_code=1): отсутствует генератор конфигурации RouteX (singbox/generator.uc); Forkop не изменён')"
	fi

	if ! resolve_preflight_core_bin "$migrator_lib" || [ -z "$PREFLIGHT_CORE_BIN" ] || [ ! -x "$PREFLIGHT_CORE_BIN" ]; then
		fail 1 "$(t 'Pre-flight check failed (stage=preflight_core_missing, core=%s, exit_code=1): selected core binary is unavailable before cutover; Forkop remains untouched' 'Предварительная проверка не пройдена (stage=preflight_core_missing, core=%s, exit_code=1): бинарник выбранного ядра недоступен до переключения; Forkop не изменён' "$core_choice")"
	fi
	core_bin="$PREFLIGHT_CORE_BIN"

	step validate "$(t 'Pre-flight validating converted RouteX configuration' 'Предварительная проверка сконвертированной конфигурации RouteX')"
	: >"$preflight_err"
	chmod 0600 "$preflight_err" 2>/dev/null || true
	rc=0
	ROUTEX_LIB="$migrator_lib" ucode -L "$migrator_lib" "$migrator_lib/config/validator.uc" \
		validate-runtime-fixture "$model_file" '{}' >"$preflight_err" 2>&1 || rc=$?
	rm -f "$preflight_err"
	if [ "$rc" != 0 ]; then
		fail 1 "$(t 'Converted configuration failed RouteX pre-flight validation (stage=preflight_validate, exit_code=%s); Forkop remains untouched' 'Сконвертированная конфигурация не прошла предварительную проверку RouteX (stage=preflight_validate, exit_code=%s); Forkop не изменён' "$rc")"
	fi

	if [ "$core_choice" = "tachyon-core" ]; then
		core_ver=$("$core_bin" version 2>/dev/null | head -n 1 | awk '{print $NF}')
		[ -n "$core_ver" ] || core_ver="0.7.0"
		core_ver="tachyon-core-$core_ver"
	else
		core_ver=$("$core_bin" version 2>/dev/null | awk '/version/{print $3; exit}')
		[ -n "$core_ver" ] || core_ver="1.12.0"
	fi

	step core_check "$(t 'Generating temporary core config and running core check (%s) before stopping Forkop' 'Генерация временной конфигурации ядра и проверка ядром (%s) до остановки Forkop' "$core_choice")"
	mkdir -p "$WORK/preflight-sb-tmp"
	: >"$preflight_err"
	chmod 0600 "$preflight_err" 2>/dev/null || true
	rc=0
	ROUTEX_LIB="$migrator_lib" TMP_SING_BOX_FOLDER="$WORK/preflight-sb-tmp" \
		ucode -L "$migrator_lib" "$migrator_lib/singbox/generator.uc" \
		generate-config-fixture "$model_file" "$preflight_sb" \
		"192.168.1.1" "0" "0" "" "$core_ver" "check-only" >"$preflight_err" 2>&1 || rc=$?
	if [ "$rc" != 0 ] || [ ! -s "$preflight_sb" ]; then
		[ "$rc" != 0 ] || rc=1
		log "error: preflight_generate failed for core=$core_choice exit_code=$rc"
		log "error: preflight config path: $preflight_sb"
		if [ -s "$preflight_err" ]; then
			log "error: preflight generator output:"
			while IFS= read -r line; do
				log "error:   $line"
			done <"$preflight_err"
		else
			log "error: preflight generator produced no diagnostic output"
		fi
		rm -f "$preflight_err"
		rm -f "$preflight_sb"
		fail 1 "$(t 'Failed to generate RouteX core configuration during pre-flight check (stage=preflight_generate, core=%s, exit_code=%s); Forkop remains untouched' 'Не удалось сгенерировать конфигурацию ядра RouteX при предварительной проверке (stage=preflight_generate, core=%s, exit_code=%s); Forkop не изменён' "$core_choice" "$rc")"
	fi
	rm -f "$preflight_err"
	chmod 0600 "$preflight_sb" 2>/dev/null || true

	: >"$preflight_err"
	chmod 0600 "$preflight_err" 2>/dev/null || true
	rc=0
	"$core_bin" check -c "$preflight_sb" >"$preflight_err" 2>&1 || rc=$?
	rm -f "$preflight_err" "$preflight_sb"
	if [ "$rc" != 0 ]; then
		fail 1 "$(t 'Core check rejected the converted configuration before stopping Forkop (stage=preflight_core_check, core=%s, exit_code=%s); Forkop remains untouched' 'Проверка ядром отклонила сконвертированную конфигурацию до остановки Forkop (stage=preflight_core_check, core=%s, exit_code=%s); Forkop не изменён' "$core_choice" "$rc")"
	fi
	info "$(t 'Pre-flight RouteX validation and core check (%s) passed' 'Предварительная валидация RouteX и проверка ядром (%s) пройдены' "$core_choice")"
	return 0
}

run_forkop_preview_and_convert() {
	local migrator_lib="$1" cfg="" lang_arg="en" rc=0
	cfg="${FORKOP_CONFIG_PATH:-$ROUTEX_ROOT/etc/config/forkop}"
	[ "$RU" = 1 ] && lang_arg="ru"

	if ! command -v ucode >/dev/null 2>&1; then
		fail 1 "$(t 'ucode is required to preview and convert Forkop configuration' 'Для предпросмотра и конвертации конфигурации Forkop требуется ucode')"
	fi
	if [ ! -f "$cfg" ]; then
		fail 1 "$(t 'Forkop configuration file not found: %s' 'Файл конфигурации Forkop не найден: %s' "$cfg")"
	fi

	step preview "$(t 'Analyzing Forkop configuration and building migration preview' 'Анализ конфигурации Forkop и подготовка предпросмотра миграции')"
	FORKOP_CONVERTED_CFG="$WORK/forkop-migrated.uci"
	FORKOP_CONVERTED_MODEL="$WORK/forkop-model.json"
	FORKOP_STAGED_SIDE_EFFECTS="$WORK/forkop-side-effects"
	mkdir -p "$FORKOP_STAGED_SIDE_EFFECTS"

	ucode -L "$migrator_lib" "$migrator_lib/config/forkop_migration.uc" convert "$cfg" \
		--output "$FORKOP_CONVERTED_CFG" \
		--model-out "$FORKOP_CONVERTED_MODEL" \
		--report-json "$WORK/forkop-report.json" \
		--staging-root "$FORKOP_STAGED_SIDE_EFFECTS" \
		--lang "$lang_arg" || rc=$?

	if [ "$rc" != 0 ] || [ ! -s "$FORKOP_CONVERTED_CFG" ]; then
		fail 1 "$(t 'Forkop configuration migration aborted before modifying the system (see details above)' 'Миграция конфигурации Forkop прервана до изменения системы (подробности выше)')"
	fi
	chmod 0600 "$FORKOP_CONVERTED_CFG" "$FORKOP_CONVERTED_MODEL" 2>/dev/null || true

	preflight_validate_forkop_migration "$migrator_lib"
	return 0
}

confirm_forkop_migration() {
	local answer=""
	if [ "$FORKOP_PREVIEW_ONLY" = 1 ]; then
		info "$(t 'Forkop migration preview complete; no system changes were made' 'Предпросмотр миграции Forkop завершён; изменения в систему не вносились')"
		return 10
	fi
	if [ "$ASSUME_YES" = 1 ]; then
		return 0
	fi
	if [ -t 0 ] && [ -t 1 ]; then
		printf '\n%s [y/N]: ' "$(t 'Apply this Forkop -> RouteX migration now?' 'Применить эту миграцию Forkop -> RouteX сейчас?')"
		read -r answer || answer=""
		case "$answer" in
		y | Y | yes | YES | д | Д | да | ДА) return 0 ;;
		*)
			info "$(t 'Migration cancelled by user; Forkop remains untouched' 'Миграция отменена пользователем; Forkop не изменён')"
			return 10
			;;
		esac
	elif [ -r /dev/tty ] && [ -t 1 ]; then
		printf '\n%s [y/N]: ' "$(t 'Apply this Forkop -> RouteX migration now?' 'Применить эту миграцию Forkop -> RouteX сейчас?')"
		read -r answer </dev/tty || answer=""
		case "$answer" in
		y | Y | yes | YES | д | Д | да | ДА) return 0 ;;
		*)
			info "$(t 'Migration cancelled by user; Forkop remains untouched' 'Миграция отменена пользователем; Forkop не изменён')"
			return 10
			;;
		esac
	elif [ "$FORKOP_MIGRATE_EXPLICIT" = 1 ]; then
		return 0
	else
		fail 2 "$(t 'Forkop detected in non-interactive mode; review preview above and pass --migrate-forkop to apply' 'В неинтерактивном режиме обнаружен Forkop; проверьте предпросмотр выше и передайте --migrate-forkop для применения')"
	fi
}

stage_forkop_offline_rollback() {
	local rb pkg list_file tar_list p rel stage_pkgs=""
	rb=$(expected_forkop_rb_dir)
	safe_rm_rf_forkop_rb_dir "$rb" || return 1
	mkdir -p "$rb/opkg-info" "$rb/files" || return 1

	backup_pkg_db "$rb" || return 1

	stage_pkgs="$FORKOP_INSTALLED_PKGS"

	for pkg in $stage_pkgs; do
		[ -n "$(pkg_installed_version "$pkg")" ] || continue
		printf '%s %s\n' "$pkg" "$(pkg_installed_version "$pkg")" >>"$rb/packages.manifest"
		tar_list="$rb/${pkg}.list"
		: >"$tar_list"
		if [ "$PM" = "opkg" ]; then
			cp -a "$ROUTEX_ROOT/usr/lib/opkg/info/${pkg}."* "$rb/opkg-info/" 2>/dev/null || true
			list_file="$ROUTEX_ROOT/usr/lib/opkg/info/${pkg}.list"
			if [ -s "$list_file" ]; then
				while IFS= read -r p; do
					[ -n "$p" ] || continue
					rel="${p#/}"
					if [ -e "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
						if [ ! -d "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
							printf '%s\n' "$rel" >>"$tar_list"
						fi
					fi
				done <"$list_file"
			fi
		elif [ "$PM" = "apk" ]; then
			apk info -L "$pkg" 2>/dev/null | sed '1d' | while IFS= read -r p; do
				[ -n "$p" ] || continue
				rel="${p#/}"
				if [ -e "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
					if [ ! -d "${ROUTEX_ROOT:-}/$rel" ] || [ -L "${ROUTEX_ROOT:-}/$rel" ]; then
						printf '%s\n' "$rel" >>"$tar_list"
					fi
				fi
			done
		fi
		if [ -s "$tar_list" ]; then
			if ! (cd "${ROUTEX_ROOT:-/}" && tar -czf "$rb/files/${pkg}.tar.gz" -T "$tar_list") >>"$LOG" 2>&1; then
				safe_rm_rf_forkop_rb_dir "$rb" 2>/dev/null || true
				return 1
			fi
		fi
	done

	local cfg="${FORKOP_CONFIG_PATH:-$ROUTEX_ROOT/etc/config/forkop}"
	if [ -f "$cfg" ]; then
		cp -p "$cfg" "$rb/forkop.config.bak" 2>/dev/null ||
			cp -f "$cfg" "$rb/forkop.config.bak" || return 1
	fi
	if [ -d "$ROUTEX_ROOT/etc/forkop" ]; then
		cp -a "$ROUTEX_ROOT/etc/forkop" "$rb/etc-forkop" 2>/dev/null || return 1
	fi
	if [ -f "$ROUTEX_ROOT/etc/init.d/forkop" ]; then
		cp -p "$ROUTEX_ROOT/etc/init.d/forkop" "$rb/forkop.init.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/init.d/forkop" "$rb/forkop.init.bak" || return 1
	fi
	if [ -f "$ROUTEX_ROOT/etc/init.d/forkop-state" ]; then
		cp -p "$ROUTEX_ROOT/etc/init.d/forkop-state" "$rb/forkop-state.init.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/init.d/forkop-state" "$rb/forkop-state.init.bak" || return 1
	fi
	if [ -f "$ROUTEX_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" ]; then
		cp -p "$ROUTEX_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" "$rb/forkop.nft.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" "$rb/forkop.nft.bak" || return 1
	fi
	if [ -f "$ROUTEX_ROOT/etc/sing-box/config.json" ]; then
		cp -p "$ROUTEX_ROOT/etc/sing-box/config.json" "$rb/sing-box.config.json.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/sing-box/config.json" "$rb/sing-box.config.json.bak" || return 1
	fi
	if [ -f "$ROUTEX_ROOT/etc/config/sing-box" ]; then
		cp -p "$ROUTEX_ROOT/etc/config/sing-box" "$rb/sing-box.uci.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/config/sing-box" "$rb/sing-box.uci.bak" || return 1
	fi
	if [ -f "$ROUTEX_ROOT/etc/config/dhcp" ]; then
		cp -p "$ROUTEX_ROOT/etc/config/dhcp" "$rb/dhcp.config.bak" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/config/dhcp" "$rb/dhcp.config.bak" || return 1
	fi

	FORKOP_RB_DIR="$rb"
	return 0
}

prepare_forkop_migration() {
	local pkg routex_dir_existed=0 cfg=""
	[ "$FORKOP_PRESENT" = 1 ] || return 0
	if [ -z "$FORKOP_CONVERTED_CFG" ] || [ ! -s "$FORKOP_CONVERTED_CFG" ]; then
		fail 1 "$(t 'Converted Forkop configuration is missing; aborting before modifying system' 'Сконвертированная конфигурация Forkop отсутствует; миграция прервана до изменения системы')"
	fi

	if [ -d "$ROUTEX_ROOT/etc/routex" ]; then
		routex_dir_existed=1
	fi

	acquire_state_lock
	step migrate "$(t 'Preparing migration from Forkop to RouteX' 'Подготовка переноса данных из Forkop в RouteX')"

	if ! stage_forkop_offline_rollback; then
		safe_rm_rf_forkop_rb_dir "$(expected_forkop_rb_dir)" 2>/dev/null || true
		fail 1 "$(t 'Cannot prepare local offline rollback bundle for Forkop; aborting before modifying system' 'Невозможно подготовить локальный комплект восстановления Forkop; миграция прервана до изменения системы')"
	fi

	if [ -f "$ROUTEX_ROOT/etc/config/routex" ]; then
		FORKOP_PREV_ROUTEX_CFG="$FORKOP_RB_DIR/routex.preexisting.config"
		FORKOP_PREV_ROUTEX_CFG_MODE=$(file_mode_octal "$ROUTEX_ROOT/etc/config/routex")
		cp -p "$ROUTEX_ROOT/etc/config/routex" "$FORKOP_PREV_ROUTEX_CFG" 2>/dev/null ||
			cp -f "$ROUTEX_ROOT/etc/config/routex" "$FORKOP_PREV_ROUTEX_CFG" 2>/dev/null ||
			fail 1 "$(t 'Failed to back up pre-existing /etc/config/routex before Forkop migration' 'Не удалось сохранить существующий /etc/config/routex перед миграцией Forkop')"
		FORKOP_CREATED_ROUTEX_CFG=0
	else
		FORKOP_CREATED_ROUTEX_CFG=1
	fi
	if [ "$routex_dir_existed" = 0 ]; then
		FORKOP_CREATED_ROUTEX_DIR=1
	fi

	FORKOP_MIGRATION_ACTIVE=1
	if ! write_update_state "forkop_migrating"; then
		fail 1 "$(t 'Failed to record Forkop migration state; aborting before modifying system' 'Не удалось записать состояние миграции Forkop; миграция прервана до изменения системы')"
	fi

	cfg="${FORKOP_CONFIG_PATH:-$ROUTEX_ROOT/etc/config/forkop}"
	if [ -f "$cfg" ]; then
		cp -f "$cfg" "$ROUTEX_ROOT/etc/config/forkop.routex-backup" 2>/dev/null || true
	fi

	# Persist post-migration rollback snapshot in /etc/routex/forkop-migration-rollback
	# so `routex migrate_forkop rollback` works after `install.sh --migrate-forkop`.
	local mig_rb_dir="$ROUTEX_ROOT/etc/routex/forkop-migration-rollback"
	local mig_had_target="false" mig_had_forkop="false" mig_forkop_enabled="false"
	mkdir -p "$mig_rb_dir" 2>/dev/null || true
	if [ -d "$mig_rb_dir" ]; then
		if [ -f "$cfg" ]; then
			if cp -p "$cfg" "$mig_rb_dir/forkop.orig" 2>/dev/null || cp -f "$cfg" "$mig_rb_dir/forkop.orig" 2>/dev/null; then
				chmod 0600 "$mig_rb_dir/forkop.orig" 2>/dev/null || true
				mig_had_forkop="true"
			fi
		fi
		if [ "$FORKOP_CREATED_ROUTEX_CFG" = 0 ] && [ -n "$FORKOP_PREV_ROUTEX_CFG" ] && [ -f "$FORKOP_PREV_ROUTEX_CFG" ]; then
			if cp -p "$FORKOP_PREV_ROUTEX_CFG" "$mig_rb_dir/routex.prev" 2>/dev/null || cp -f "$FORKOP_PREV_ROUTEX_CFG" "$mig_rb_dir/routex.prev" 2>/dev/null; then
				chmod 0600 "$mig_rb_dir/routex.prev" 2>/dev/null || true
				mig_had_target="true"
			fi
		else
			rm -f "$mig_rb_dir/routex.prev" 2>/dev/null || true
		fi
		[ "$FORKOP_WAS_ENABLED" = 1 ] && mig_forkop_enabled="true"
		cat >"$mig_rb_dir/meta.json.tmp" <<EOF
{
  "had_target": $mig_had_target,
  "target_path": "/etc/config/routex",
  "source_path": "/etc/config/forkop",
  "had_forkop": $mig_had_forkop,
  "forkop_path": "/etc/config/forkop",
  "forkop_was_enabled": $mig_forkop_enabled,
  "written_files": []
}
EOF
		if [ -s "$mig_rb_dir/meta.json.tmp" ]; then
			chmod 0600 "$mig_rb_dir/meta.json.tmp" 2>/dev/null || true
			mv -f "$mig_rb_dir/meta.json.tmp" "$mig_rb_dir/meta.json" 2>/dev/null || rm -f "$mig_rb_dir/meta.json.tmp" 2>/dev/null || true
		fi
	fi

	mkdir -p "$ROUTEX_ROOT/etc/config"
	if ! cp -f "$FORKOP_CONVERTED_CFG" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
		rollback_forkop_migration
		cleanup_dual_rollback_state
		fail 1 "$(t 'Failed to write converted /etc/config/routex' 'Не удалось записать сконвертированный /etc/config/routex')"
	fi
	chmod 0600 "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
	info "$(t 'Converted Forkop UCI 2.0.0 -> /etc/config/routex' 'Конфигурация Forkop UCI 2.0.0 перенесена в /etc/config/routex')"

	if [ -n "$FORKOP_STAGED_SIDE_EFFECTS" ] && [ -d "$FORKOP_STAGED_SIDE_EFFECTS/etc/routex" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/routex"
		if ! cp -a "$FORKOP_STAGED_SIDE_EFFECTS/etc/routex/." "$ROUTEX_ROOT/etc/routex/" 2>/dev/null; then
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 1 "$(t 'Failed to apply migrated Forkop certificate/state files to /etc/routex' 'Не удалось скопировать перенесённые сертификаты/данные Forkop в /etc/routex')"
		fi
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/forkop" ]; then
		if ! "$ROUTEX_ROOT/etc/init.d/forkop" stop >>"$LOG" 2>&1; then
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 4 "$(t 'Failed to stop Forkop service before migration' 'Не удалось остановить сервис Forkop перед миграцией')"
		fi
		FORKOP_STOPPED=1
		if ! "$ROUTEX_ROOT/etc/init.d/forkop" disable >>"$LOG" 2>&1; then
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 4 "$(t 'Failed to disable Forkop autostart before migration' 'Не удалось отключить автозапуск Forkop перед миграцией')"
		fi
	fi
	if [ -x "$ROUTEX_ROOT/etc/init.d/forkop-state" ]; then
		"$ROUTEX_ROOT/etc/init.d/forkop-state" stop >>"$LOG" 2>&1 || true
		"$ROUTEX_ROOT/etc/init.d/forkop-state" disable >>"$LOG" 2>&1 || true
	fi
	if ! write_update_state "forkop_migrating"; then
		rollback_forkop_migration
		cleanup_dual_rollback_state
		fail 1 "$(t 'Failed to update Forkop migration state' 'Не удалось обновить состояние миграции Forkop')"
	fi

	for pkg in luci-i18n-forkop-ru luci-app-forkop forkop; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			if ! pkg_remove "$pkg"; then
				rollback_forkop_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Failed to remove conflicting Forkop package %s before RouteX install' 'Не удалось удалить конфликтующий пакет Forkop %s перед установкой RouteX' "$pkg")"
			fi
			FORKOP_REMOVED_PKGS=1
		fi
	done

	if ! write_update_state "forkop_removed"; then
		rollback_forkop_migration
		cleanup_dual_rollback_state
		fail 1 "$(t 'Failed to record Forkop package removal state' 'Не удалось записать состояние удаления пакетов Forkop')"
	fi
}

finalize_forkop_migration() {
	local pkg
	[ "$FORKOP_PRESENT" = 1 ] || return 0

	for pkg in $FORKOP_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			pkg_remove "$pkg" || warn "$(t 'Could not remove old Forkop package %s' 'Не удалось удалить старый пакет Forkop %s' "$pkg")"
		fi
	done
	if [ -n "${FORKOP_RB_DIR:-}" ]; then
		safe_rm_rf_forkop_rb_dir "$FORKOP_RB_DIR" 2>/dev/null || true
		FORKOP_RB_DIR=""
	fi
}

forkop_check_manifest_drift() {
	local rb="$1"
	local mpkg="" mver="" cur_ver="" list_file="" rel="" pkg_bad=0
	FORKOP_MISSING_PKGS=""

	if [ -n "$rb" ] && [ -s "$rb/packages.manifest" ]; then
		while read -r mpkg mver; do
			[ -n "$mpkg" ] || continue
			pkg_bad=0
			cur_ver=$(pkg_installed_version "$mpkg")
			if [ -z "$cur_ver" ] || { [ -n "$mver" ] && [ "$cur_ver" != "$mver" ]; }; then
				pkg_bad=1
			elif [ -s "$rb/${mpkg}.list" ]; then
				list_file="$rb/${mpkg}.list"
				while IFS= read -r rel; do
					[ -n "$rel" ] || continue
					if [ ! -e "${ROUTEX_ROOT:-}/$rel" ] && [ ! -L "${ROUTEX_ROOT:-}/$rel" ]; then
						pkg_bad=1
						break
					fi
				done <"$list_file"
			fi
			if [ "$pkg_bad" = 1 ]; then
				FORKOP_MISSING_PKGS="$FORKOP_MISSING_PKGS $mpkg"
			fi
		done <"$rb/packages.manifest"
	else
		for mpkg in $FORKOP_INSTALLED_PKGS; do
			if [ -z "$(pkg_installed_version "$mpkg")" ]; then
				FORKOP_MISSING_PKGS="$FORKOP_MISSING_PKGS $mpkg"
			fi
		done
	fi

	[ -n "$FORKOP_MISSING_PKGS" ]
}

rollback_forkop_migration() {
	local pkg="" mver="" rb="${FORKOP_RB_DIR:-}" rb_ok=1 need_pkg_restore=0 restore_pkgs=""
	local attempt=0 forkop_up=0 dhcp_restored=0 nft_restored=0
	FORKOP_ROLLBACK_CONFIRMED=0
	FORKOP_MISSING_PKGS=""
	[ "$FORKOP_PRESENT" = 1 ] || return 0

	if [ -n "$rb" ] && ! validate_forkop_rb_dir "$rb"; then
		warn "$(t 'Refusing invalid Forkop rollback directory %s (expected %s)' 'Отказ от некорректного каталога отката Forkop %s (ожидается %s)' "$rb" "$(expected_forkop_rb_dir)")"
		rb=""
		FORKOP_RB_DIR=""
		rb_ok=0
	fi
	if [ "$FORKOP_REMOVED_PKGS" = 1 ]; then
		need_pkg_restore=1
	fi
	if forkop_check_manifest_drift "$rb"; then
		need_pkg_restore=1
	fi
	if [ "${FORKOP_MIGRATION_ACTIVE:-0}" != 1 ] && [ "$FORKOP_STOPPED" != 1 ] && [ "$need_pkg_restore" != 1 ] && [ "$FORKOP_CREATED_ROUTEX_CFG" != 1 ] && [ "$FORKOP_CREATED_ROUTEX_DIR" != 1 ] && [ -z "${FORKOP_PREV_ROUTEX_CFG:-}" ]; then
		FORKOP_ROLLBACK_CONFIRMED=1
		return 0
	fi

	if ! write_update_state "rolling_back"; then
		warn "$(t 'Failed to record rolling_back state in update journal; preserving rollback materials' 'Не удалось записать этап rolling_back в журнал состояния; материалы отката будут сохранены')"
		rb_ok=0
	fi
	warn "$(t 'Rolling back to previous Forkop package and service state offline' 'Офлайн-откат к прежним пакетам, настройкам и состоянию сервиса Forkop')"

	if [ "${ROLLBACK_READY:-0}" != 1 ]; then
		if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
			"$ROUTEX_ROOT/etc/init.d/routex" stop >>"$LOG" 2>&1 || true
			"$ROUTEX_ROOT/etc/init.d/routex" disable >>"$LOG" 2>&1 || true
		fi
		for pkg in luci-i18n-routex-ru luci-app-routex routex; do
			if [ -n "$(pkg_installed_version "$pkg")" ]; then
				pkg_remove "$pkg" >>"$LOG" 2>&1 || true
			fi
		done
	fi

	if [ -n "$rb" ] && [ -f "$rb/dhcp.config.bak" ]; then
		if [ ! -f "$ROUTEX_ROOT/etc/config/dhcp" ] || ! cmp -s "$rb/dhcp.config.bak" "$ROUTEX_ROOT/etc/config/dhcp" 2>/dev/null; then
			cp -p "$rb/dhcp.config.bak" "$ROUTEX_ROOT/etc/config/dhcp" 2>/dev/null ||
				cp -f "$rb/dhcp.config.bak" "$ROUTEX_ROOT/etc/config/dhcp" || rb_ok=0
			dhcp_restored=1
		fi
	fi

	if [ "$need_pkg_restore" = 1 ] && [ -n "$rb" ] && [ -d "$rb" ]; then
		if [ "$FORKOP_REMOVED_PKGS" = 1 ]; then
			restore_pkgs="$FORKOP_INSTALLED_PKGS"
			if [ -s "$rb/packages.manifest" ]; then
				restore_pkgs=""
				while read -r pkg mver; do
					[ -n "$pkg" ] || continue
					restore_pkgs="$restore_pkgs $pkg"
				done <"$rb/packages.manifest"
			fi
		else
			restore_pkgs="$FORKOP_MISSING_PKGS"
		fi
		for pkg in $restore_pkgs; do
			if [ -s "$rb/files/${pkg}.tar.gz" ]; then
				(cd "${ROUTEX_ROOT:-/}" && tar -xzf "$rb/files/${pkg}.tar.gz") >>"$LOG" 2>&1 || rb_ok=0
			elif [ -s "$rb/files/${pkg}.tar" ]; then
				(cd "${ROUTEX_ROOT:-/}" && tar -xf "$rb/files/${pkg}.tar") >>"$LOG" 2>&1 || rb_ok=0
			fi
		done
		if [ "$PM" = "opkg" ] && [ -d "$rb/opkg-info" ]; then
			mkdir -p "$ROUTEX_ROOT/usr/lib/opkg/info"
			cp -a "$rb/opkg-info/." "$ROUTEX_ROOT/usr/lib/opkg/info/" 2>/dev/null || true
		fi
		# shellcheck disable=SC2086
		restore_pkg_db_exact "$rb" $restore_pkgs || rb_ok=0
	fi

	if [ -n "$rb" ] && [ -f "$rb/forkop.config.bak" ]; then
		cp -p "$rb/forkop.config.bak" "$ROUTEX_ROOT/etc/config/forkop" 2>/dev/null ||
			cp -f "$rb/forkop.config.bak" "$ROUTEX_ROOT/etc/config/forkop" || rb_ok=0
	fi
	if [ -n "$rb" ] && [ -d "$rb/etc-forkop" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/forkop"
		cp -a "$rb/etc-forkop/." "$ROUTEX_ROOT/etc/forkop/" 2>/dev/null || true
	fi
	if [ -n "$rb" ] && [ -f "$rb/forkop.init.bak" ] && [ ! -f "$ROUTEX_ROOT/etc/init.d/forkop" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/init.d"
		cp -p "$rb/forkop.init.bak" "$ROUTEX_ROOT/etc/init.d/forkop" 2>/dev/null ||
			cp -f "$rb/forkop.init.bak" "$ROUTEX_ROOT/etc/init.d/forkop" || true
		chmod 0755 "$ROUTEX_ROOT/etc/init.d/forkop" 2>/dev/null || true
	fi
	if [ -n "$rb" ] && [ -f "$rb/forkop-state.init.bak" ] && [ ! -f "$ROUTEX_ROOT/etc/init.d/forkop-state" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/init.d"
		cp -p "$rb/forkop-state.init.bak" "$ROUTEX_ROOT/etc/init.d/forkop-state" 2>/dev/null ||
			cp -f "$rb/forkop-state.init.bak" "$ROUTEX_ROOT/etc/init.d/forkop-state" || true
		chmod 0755 "$ROUTEX_ROOT/etc/init.d/forkop-state" 2>/dev/null || true
	fi
	if [ -n "$rb" ] && [ -f "$rb/forkop.nft.bak" ]; then
		mkdir -p "$ROUTEX_ROOT/usr/share/nftables.d/chain-pre/input"
		cp -p "$rb/forkop.nft.bak" "$ROUTEX_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" 2>/dev/null ||
			cp -f "$rb/forkop.nft.bak" "$ROUTEX_ROOT/usr/share/nftables.d/chain-pre/input/forkop.nft" || true
		nft_restored=1
	fi
	if [ -n "$rb" ] && [ -f "$rb/sing-box.config.json.bak" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/sing-box"
		cp -p "$rb/sing-box.config.json.bak" "$ROUTEX_ROOT/etc/sing-box/config.json" 2>/dev/null ||
			cp -f "$rb/sing-box.config.json.bak" "$ROUTEX_ROOT/etc/sing-box/config.json" || true
	fi
	if [ -n "$rb" ] && [ -f "$rb/sing-box.uci.bak" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/config"
		cp -p "$rb/sing-box.uci.bak" "$ROUTEX_ROOT/etc/config/sing-box" 2>/dev/null ||
			cp -f "$rb/sing-box.uci.bak" "$ROUTEX_ROOT/etc/config/sing-box" || true
	fi

	if [ "$FORKOP_CREATED_ROUTEX_CFG" = 1 ]; then
		rm -f "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/config/forkop.routex-backup"
	elif [ -n "${FORKOP_PREV_ROUTEX_CFG:-}" ] && [ -f "$FORKOP_PREV_ROUTEX_CFG" ]; then
		if ! cp -p "$FORKOP_PREV_ROUTEX_CFG" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
			cp -f "$FORKOP_PREV_ROUTEX_CFG" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || rb_ok=0
			chmod "${FORKOP_PREV_ROUTEX_CFG_MODE:-0600}" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
		fi
	fi

	rm -f "$ROUTEX_ROOT/var/luci-indexcache"* "$ROUTEX_ROOT/tmp/luci-indexcache"*
	safe_rm_rf_under "$ROUTEX_ROOT/tmp/luci-modulecache" "$ROUTEX_ROOT/tmp" 2>/dev/null || true
	if [ "$dhcp_restored" = 1 ] && [ -x "$ROUTEX_ROOT/etc/init.d/dnsmasq" ]; then
		"$ROUTEX_ROOT/etc/init.d/dnsmasq" restart >>"$LOG" 2>&1 || true
	fi
	if [ "$nft_restored" = 1 ] && [ -x "$ROUTEX_ROOT/etc/init.d/firewall" ]; then
		"$ROUTEX_ROOT/etc/init.d/firewall" reload >>"$LOG" 2>&1 || true
	fi
	if [ -x "$ROUTEX_ROOT/etc/init.d/rpcd" ]; then
		"$ROUTEX_ROOT/etc/init.d/rpcd" reload >>"$LOG" 2>&1 || "$ROUTEX_ROOT/etc/init.d/rpcd" restart >>"$LOG" 2>&1 || true
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/forkop-state" ]; then
		if [ "$FORKOP_STATE_WAS_ENABLED" = 1 ]; then
			"$ROUTEX_ROOT/etc/init.d/forkop-state" enable >>"$LOG" 2>&1 || rb_ok=0
		else
			"$ROUTEX_ROOT/etc/init.d/forkop-state" disable >>"$LOG" 2>&1 || true
		fi
		if [ "$FORKOP_STATE_WAS_RUNNING" = 1 ]; then
			"$ROUTEX_ROOT/etc/init.d/forkop-state" start >>"$LOG" 2>&1 || rb_ok=0
		fi
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/forkop" ]; then
		if [ "$FORKOP_WAS_ENABLED" = 1 ]; then
			if ! "$ROUTEX_ROOT/etc/init.d/forkop" enable >>"$LOG" 2>&1; then
				warn "$(t 'Failed to re-enable Forkop autostart during rollback' 'Не удалось восстановить автозапуск Forkop при откате')"
				rb_ok=0
			fi
			if ! "$ROUTEX_ROOT/etc/init.d/forkop" enabled >>"$LOG" 2>&1; then
				warn "$(t 'Forkop rollback verification failed: autostart is not enabled' 'Проверка отката Forkop не пройдена: автозапуск не включён')"
				rb_ok=0
			fi
		else
			if ! "$ROUTEX_ROOT/etc/init.d/forkop" disable >>"$LOG" 2>&1; then
				warn "$(t 'Failed to disable Forkop autostart during rollback' 'Не удалось отключить автозапуск Forkop при откате')"
				rb_ok=0
			fi
			if "$ROUTEX_ROOT/etc/init.d/forkop" enabled >>"$LOG" 2>&1; then
				warn "$(t 'Forkop rollback verification failed: autostart is still enabled' 'Проверка отката Forkop не пройдена: автозапуск всё ещё включён')"
				rb_ok=0
			fi
		fi
		if [ "$FORKOP_WAS_RUNNING" = 1 ]; then
			if ! "$ROUTEX_ROOT/etc/init.d/forkop" start >>"$LOG" 2>&1; then
				warn "$(t 'Failed to restore Forkop service automatically' 'Не удалось автоматически восстановить сервис Forkop')"
				rb_ok=0
			else
				forkop_up=0
				attempt=0
				while [ "$attempt" -lt 5 ]; do
					if "$ROUTEX_ROOT/etc/init.d/forkop" status >>"$LOG" 2>&1; then
						forkop_up=1
						break
					fi
					attempt=$((attempt + 1))
					[ "$attempt" -lt 5 ] && sleep 1
				done
				if [ "$forkop_up" != 1 ]; then
					warn "$(t 'Forkop rollback verification failed: service is not running' 'Проверка отката Forkop не пройдена: сервис не запущен')"
					rb_ok=0
				fi
			fi
		elif "$ROUTEX_ROOT/etc/init.d/forkop" status >>"$LOG" 2>&1; then
			if ! "$ROUTEX_ROOT/etc/init.d/forkop" stop >>"$LOG" 2>&1; then
				warn "$(t 'Failed to stop Forkop service during rollback' 'Не удалось остановить сервис Forkop при откате')"
				rb_ok=0
			elif "$ROUTEX_ROOT/etc/init.d/forkop" status >>"$LOG" 2>&1; then
				warn "$(t 'Forkop rollback verification failed: service is still running' 'Проверка отката Forkop не пройдена: сервис всё ещё запущен')"
				rb_ok=0
			fi
		fi
	elif [ "$FORKOP_WAS_RUNNING" = 1 ] || [ "$FORKOP_WAS_ENABLED" = 1 ]; then
		warn "$(t 'Forkop rollback verification failed: /etc/init.d/forkop is missing' 'Проверка отката Forkop не пройдена: отсутствует /etc/init.d/forkop')"
		rb_ok=0
	fi

	if forkop_check_manifest_drift "$rb"; then
		rb_ok=0
	fi
	if [ "$rb_ok" = 1 ]; then
		FORKOP_ROLLBACK_CONFIRMED=1
		if [ "${ROLLBACK_READY:-0}" != 1 ]; then
			if ! clear_update_state; then
				FORKOP_ROLLBACK_CONFIRMED=0
				warn "$(t 'Forkop rollback restored, but update state could not be cleared; preserving rollback materials in %s' 'Forkop восстановлен, но журнал состояния не удалось очистить; материалы сохранены в %s' "${rb:-$(update_state_dir)}")"
			else
				if [ -n "$rb" ]; then
					safe_rm_rf_forkop_rb_dir "$rb" 2>/dev/null || true
					FORKOP_RB_DIR=""
				fi
				if [ "$FORKOP_CREATED_ROUTEX_DIR" = 1 ]; then
					safe_rm_rf_under "$ROUTEX_ROOT/etc/routex" "$ROUTEX_ROOT/etc" 2>/dev/null || true
				fi
			fi
		fi
		info "$(t 'Rollback result: restored previous Forkop state and verified service health' 'Результат отката: прежнее состояние Forkop восстановлено и подтверждено')"
	else
		FORKOP_ROLLBACK_CONFIRMED=0
		warn "$(t 'Forkop rollback incomplete; preserving rollback materials in %s' 'Откат Forkop не подтверждён; материалы сохранены в %s' "${rb:-$(update_state_dir)}")"
	fi
	FORKOP_STOPPED=0
	FORKOP_MIGRATION_ACTIVE=0
	FORKOP_REMOVED_PKGS=0
	FORKOP_CREATED_ROUTEX_CFG=0
	FORKOP_CREATED_ROUTEX_DIR=0
}

check_conflicts() {
	local pkg found=""
	for pkg in $CONFLICT_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			found="$found $pkg"
		fi
	done
	if [ -n "$found" ]; then
		fail 1 "$(t 'Conflicting packages are installed:%s' 'Обнаружены конфликтующие пакеты:%s' "$found")" \
			"$(t 'Remove them first and run the installer again' 'Удалите их и запустите установщик снова')"
	fi
}

pkg_dep_satisfied() {
	local dep="$1"
	if [ -n "$(pkg_installed_version "$dep")" ]; then
		return 0
	fi
	if [ "$PM" = "opkg" ] && [ -f "$ROUTEX_ROOT/usr/lib/opkg/status" ]; then
		awk -v p="$dep" '
			/^Provides:/ {
				line = substr($0, 10)
				n = split(line, arr, /[ ,]+/)
				for (i = 1; i <= n; i++) {
					if (arr[i] == p) { found = 1; exit }
				}
			}
			END { exit(found ? 0 : 1) }
		' "$ROUTEX_ROOT/usr/lib/opkg/status" 2>/dev/null && return 0
	elif [ "$PM" = "apk" ] && [ -f "$ROUTEX_ROOT/lib/apk/db/installed" ]; then
		awk -v p="$dep" '
			/^p:/ {
				line = substr($0, 3)
				n = split(line, arr, /[ ]+/)
				for (i = 1; i <= n; i++) {
					sub(/=.*/, "", arr[i])
					if (arr[i] == p) { found = 1; exit }
				}
			}
			END { exit(found ? 0 : 1) }
		' "$ROUTEX_ROOT/lib/apk/db/installed" 2>/dev/null && return 0
	fi
	return 1
}

ensure_dependencies() {
	local missing="" dep
	for dep in $BASE_DEPS; do
		if ! pkg_dep_satisfied "$dep"; then
			missing="$missing $dep"
		fi
	done
	if [ -n "$missing" ]; then
		if [ "$SOURCE_MODE" = "offline" ] || [ "$ACTIVE_SOURCE" = "offline" ]; then
			fail 1 "$(t 'Missing required dependencies in offline mode:%s' 'В offline-режиме отсутствуют обязательные зависимости:%s' "$missing")" \
				"$(t 'Install base dependencies before running --offline-dir' 'Установите базовые зависимости перед запуском --offline-dir')"
		fi
		step deps "$(t 'Updating package lists and installing dependencies' 'Обновление списков пакетов и установка зависимостей')"
		pkg_update_lists || fail 1 "$(t 'Failed to update package lists' 'Не удалось обновить списки пакетов')"
		# shellcheck disable=SC2086
		pkg_install_repo $missing || fail 1 "$(t 'Failed to install required dependencies:%s' 'Не удалось установить зависимости:%s' "$missing")"
	fi
}

source_display_name() {
	local src="$1" host=""
	case "$src" in
	legacy-mirror) printf 'mirror' ;;
	proxy:*)
		host="${src#proxy:}"
		host=$(sanitize_text "$host")
		printf 'proxy(%s)' "$host"
		;;
	*) printf '%s' "$src" ;;
	esac
}

source_list() {
	local pm_raw pm_item
	if [ "$SOURCE_MODE" != "auto" ]; then
		if [ "$SOURCE_MODE" = "mirror" ] && [ -z "$MIRROR_URL" ] && [ -n "$MIRROR" ]; then
			printf '%s\n' "legacy-mirror"
		else
			printf '%s\n' "$SOURCE_MODE"
		fi
		return 0
	fi

	# Backward compatibility: legacy ROUTEX_DOWNLOAD_URL without new mirror/offline/source flags
	if [ -n "$MIRROR" ] && [ -z "$MIRROR_URL" ] && [ -z "$OFFLINE_DIR" ] && [ "$SOURCE_EXPLICIT" = 0 ]; then
		printf '%s\n' "legacy-mirror"
		return 0
	fi

	[ -z "$OFFLINE_DIR" ] || printf '%s\n' "offline"
	[ -z "$MIRROR_URL" ] || printf '%s\n' "mirror"
	# Third-party proxy endpoints are intentionally not part of the default
	# fallback chain. They are not operated by RouteX, frequently return 404
	# or HTML interstitials for release assets, and can add long DNS/timeouts
	# before the reliable GitHub source is tried. They remain available only
	# when explicitly selected with --source for deployments that need them.
	if [ -n "$PROXY_MIRRORS" ]; then
		pm_raw=$(printf '%s' "$PROXY_MIRRORS" | tr ',' ' ')
		for pm_item in $pm_raw; do
			[ -n "$pm_item" ] || continue
			printf 'proxy:%s\n' "$pm_item"
		done
	fi
	printf '%s\n' "github"
}

source_build_url() {
	local src="$1" ver="$2" file="$3" base="" gh_base=""
	gh_base=$(strip_trailing_slashes "$GITHUB_BASE_URL")
	case "$src" in
	mirror)
		base=$(strip_trailing_slashes "$MIRROR_URL")
		if [ "$ver" = "latest" ]; then
			printf '%s/latest/%s' "$base" "$file"
		else
			printf '%s/releases/%s/%s' "$base" "$ver" "$file"
		fi
		;;
	legacy-mirror)
		base=$(strip_trailing_slashes "$MIRROR")
		if [ "$ver" = "latest" ]; then
			printf '%s/%s/releases/latest/download/%s' "$base" "$ROUTEX_REPO" "$file"
		else
			printf '%s/%s/releases/download/%s/%s' "$base" "$ROUTEX_REPO" "$ver" "$file"
		fi
		;;
	jsdelivr)
		base=$(strip_trailing_slashes "$JSDELIVR_BASE_URL")
		if [ "$ver" = "latest" ]; then
			printf '%s/%s@%s/latest/%s' "$base" "$ROUTEX_REPO" "$JSDELIVR_REF" "$file"
		else
			printf '%s/%s@%s/%s' "$base" "$ROUTEX_REPO" "$ver" "$file"
		fi
		;;
	gh-proxy)
		base=$(strip_trailing_slashes "$GH_PROXY_BASE_URL")
		if [ "$ver" = "latest" ]; then
			printf '%s/%s/%s/releases/latest/download/%s' "$base" "$gh_base" "$ROUTEX_REPO" "$file"
		else
			printf '%s/%s/%s/releases/download/%s/%s' "$base" "$gh_base" "$ROUTEX_REPO" "$ver" "$file"
		fi
		;;
	ghfast)
		base=$(strip_trailing_slashes "$GHFAST_BASE_URL")
		if [ "$ver" = "latest" ]; then
			printf '%s/%s/%s/releases/latest/download/%s' "$base" "$gh_base" "$ROUTEX_REPO" "$file"
		else
			printf '%s/%s/%s/releases/download/%s/%s' "$base" "$gh_base" "$ROUTEX_REPO" "$ver" "$file"
		fi
		;;
	proxy:*)
		base=$(strip_trailing_slashes "${src#proxy:}")
		if [ "$ver" = "latest" ]; then
			printf '%s/%s/%s/releases/latest/download/%s' "$base" "$gh_base" "$ROUTEX_REPO" "$file"
		else
			printf '%s/%s/%s/releases/download/%s/%s' "$base" "$gh_base" "$ROUTEX_REPO" "$ver" "$file"
		fi
		;;
	github)
		if [ "$ver" = "latest" ]; then
			printf '%s/%s/releases/latest/download/%s' "$gh_base" "$ROUTEX_REPO" "$file"
		else
			printf '%s/%s/releases/download/%s/%s' "$gh_base" "$ROUTEX_REPO" "$ver" "$file"
		fi
		;;
	*)
		return 1
		;;
	esac
}

parse_release_version() {
	local file="$1" ver=""
	[ -s "$file" ] || return 1
	if command -v jsonfilter >/dev/null 2>&1; then
		ver=$(jsonfilter -i "$file" -e '@.version' 2>/dev/null || true)
		[ -n "$ver" ] || ver=$(jsonfilter -i "$file" -e '@.tag' 2>/dev/null || true)
		[ -n "$ver" ] || ver=$(jsonfilter -i "$file" -e '@.tag_name' 2>/dev/null || true)
	fi
	if [ -z "$ver" ]; then
		ver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" 2>/dev/null | head -n 1 || true)
	fi
	if [ -z "$ver" ]; then
		ver=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" 2>/dev/null | head -n 1 || true)
	fi
	if [ -z "$ver" ]; then
		ver=$(sed -n 's/.*"tag"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" 2>/dev/null | head -n 1 || true)
	fi
	[ -n "$ver" ] || return 1
	printf '%s' "$ver"
}

offline_find_file() {
	local ver="$1" file="$2" base="" parent="" dir_ver=""
	[ -n "$OFFLINE_DIR" ] && [ -d "$OFFLINE_DIR" ] || return 1
	base=$(strip_trailing_slashes "$OFFLINE_DIR")

	if [ "$ver" = "latest" ]; then
		if [ -f "$base/$file" ]; then
			printf '%s' "$base/$file"
			return 0
		fi
		if [ -f "$base/latest/$file" ]; then
			printf '%s' "$base/latest/$file"
			return 0
		fi
		return 1
	fi

	if [ -f "$base/releases/$ver/$file" ]; then
		printf '%s' "$base/releases/$ver/$file"
		return 0
	fi

	if [ -f "$base/$file" ]; then
		if [ "$ver" = "$VERSION" ]; then
			printf '%s' "$base/$file"
			return 0
		fi
		case "$file" in
		*"_${ver}."*)
			printf '%s' "$base/$file"
			return 0
			;;
		esac
		if [ -f "$base/release.json" ]; then
			dir_ver=$(parse_release_version "$base/release.json" 2>/dev/null || true)
			if [ "$dir_ver" = "$ver" ]; then
				printf '%s' "$base/$file"
				return 0
			fi
		fi
	fi

	parent="${base%/*}"
	if [ -n "$parent" ] && [ "$parent" != "$base" ]; then
		if [ -f "$parent/routex-$ver/$file" ]; then
			printf '%s' "$parent/routex-$ver/$file"
			return 0
		fi
		if [ -f "$parent/release-$ver/$file" ]; then
			printf '%s' "$parent/release-$ver/$file"
			return 0
		fi
		if [ -f "$parent/$ver/$file" ]; then
			printf '%s' "$parent/$ver/$file"
			return 0
		fi
	fi
	return 1
}

source_fetch_file() {
	local src="$1" ver="$2" file="$3" dest="$4" retries="${5:-}"
	local url="" alt_url="" local_path=""
	LAST_FETCH_ERROR=""
	if [ -z "$retries" ]; then
		if [ "$SOURCE_MODE" = "auto" ]; then
			retries="${ROUTEX_DOWNLOAD_RETRIES:-2}"
		else
			retries="${ROUTEX_DOWNLOAD_RETRIES:-3}"
		fi
	fi

	if [ "$src" = "offline" ]; then
		local_path=$(offline_find_file "$ver" "$file" 2>/dev/null || true)
		if [ -z "$local_path" ] || [ ! -f "$local_path" ]; then
			LAST_FETCH_ERROR="file_missing"
			return 1
		fi
		if ! cp -f -- "$local_path" "$dest" 2>/dev/null || [ ! -s "$dest" ]; then
			rm -f -- "$dest" 2>/dev/null || true
			LAST_FETCH_ERROR="incomplete_file"
			return 1
		fi
		return 0
	fi

	url=$(source_build_url "$src" "$ver" "$file") || {
		LAST_FETCH_ERROR="invalid_source"
		return 1
	}

	if download_retry "$url" "$dest" "$retries"; then
		return 0
	fi

	# jsDelivr fallback: if tag-root @<ver>/<file> returns 404, try dedicated artifacts dir @<ref>/releases/<ver>/<file>
	if [ "$src" = "jsdelivr" ] && [ "$ver" != "latest" ]; then
		case "$LAST_FETCH_ERROR" in
		http_404 | http_error)
			alt_url="$(strip_trailing_slashes "$JSDELIVR_BASE_URL")/$ROUTEX_REPO@$JSDELIVR_REF/releases/$ver/$file"
			if download_retry "$alt_url" "$dest" "$retries"; then
				return 0
			fi
			;;
		esac
	fi

	# GitHub latest fallback: if releases/latest/download/release.json fails, try GitHub API
	if [ "$src" = "github" ] && [ "$ver" = "latest" ] && [ "$file" = "release.json" ]; then
		alt_url="$API_URL/repos/$ROUTEX_REPO/releases/latest"
		if download_retry "$alt_url" "$dest" "$retries"; then
			return 0
		fi
	fi

	return 1
}

signature_verification_active() {
	local req_sig="${ROUTEX_REQUIRE_SIGNATURE:-auto}" pubkey=""
	[ "$ALLOW_UNVERIFIED" != 1 ] || return 1
	pubkey=$(resolve_signing_pubkey 2>/dev/null || true)
	if [ "$req_sig" = "0" ] && [ -z "${ROUTEX_SIGNING_PUBKEY:-}" ]; then
		return 1
	fi
	if [ "$req_sig" != 1 ] && [ -z "$pubkey" ]; then
		return 1
	fi
	return 0
}

resolve_release() {
	local src="" dsrc="" cand_ver="" srcs=""
	RELEASE_JSON="$WORK/release.json"
	RESOLVED_SOURCE=""

	if [ -n "$TARGET_VERSION" ]; then
		VERSION="$TARGET_VERSION"
		return 0
	fi

	if [ "$SOURCE_MODE" = "offline" ]; then
		step release "$(t 'Reading RouteX release metadata from offline directory' 'Чтение метаданных релиза RouteX из offline-каталога')"
		if ! source_fetch_file "offline" "latest" "release.json" "$RELEASE_JSON"; then
			diag "offline" "release" "release.json" "error=${LAST_FETCH_ERROR:-file_missing}"
			fail 1 "$(t 'Failed to read release.json from offline directory (or specify --version)' 'Не удалось прочитать release.json из offline-каталога (или укажите --version)')"
		fi
		VERSION=$(parse_release_version "$RELEASE_JSON" 2>/dev/null || true)
		[ -n "$VERSION" ] || fail 1 "$(t 'Could not determine release version from offline release.json' 'Не удалось определить версию релиза из offline release.json')"
		RESOLVED_SOURCE="offline"
		diag "offline" "release" "release.json" "result=ok version=$VERSION"
		return 0
	fi

	step release "$(t 'Checking latest RouteX release' 'Проверка последнего релиза RouteX')"
	srcs=$(source_list)
	for src in $srcs; do
		dsrc=$(source_display_name "$src")
		rm -f "$RELEASE_JSON"
		if source_fetch_file "$src" "latest" "release.json" "$RELEASE_JSON"; then
			cand_ver=$(parse_release_version "$RELEASE_JSON" 2>/dev/null || true)
			if [ -n "$cand_ver" ]; then
				VERSION="$cand_ver"
				RESOLVED_SOURCE="$src"
				diag "$dsrc" "release" "release.json" "result=ok version=$VERSION"
				return 0
			fi
			diag "$dsrc" "release" "release.json" "error=invalid_metadata"
		else
			diag "$dsrc" "release" "release.json" "error=${LAST_FETCH_ERROR:-download_failed}"
		fi
		if [ "$SOURCE_MODE" != "auto" ]; then
			fail 1 "$(t 'Failed to fetch release metadata from source %s (%s)' 'Не удалось получить метаданные релиза из источника %s (%s)' "$dsrc" "${LAST_FETCH_ERROR:-download_failed}")"
		fi
	done

	fail 1 "$(t 'Failed to determine latest RouteX release from all configured sources' 'Не удалось определить последний релиз RouteX ни из одного источника')" \
		"$(t 'Check network connectivity, pass --mirror URL, or use --offline-dir PATH' 'Проверьте сеть, укажите --mirror URL или используйте --offline-dir PATH')"
}

asset_url() {
	local name="$1" src="${ACTIVE_SOURCE:-${RESOLVED_SOURCE:-github}}"
	source_build_url "$src" "$VERSION" "$name"
}

asset_url_for_version() {
	local ver="$1" name="$2" src="${ACTIVE_SOURCE:-${RESOLVED_SOURCE:-github}}"
	source_build_url "$src" "$ver" "$name"
}

ordered_sources_with_preferred() {
	local pref="$1" all="" s=""
	all=$(source_list)
	if [ "$SOURCE_MODE" != "auto" ]; then
		printf '%s\n' "$all"
		return 0
	fi
	if [ -n "$pref" ]; then
		printf '%s\n' "$pref"
	fi
	for s in $all; do
		[ "$s" = "$pref" ] && continue
		printf '%s\n' "$s"
	done
}

fetch_verified_bundle() {
	local ver="$1" dest_dir="$2" role="${3:-target}" need_app="${4:-1}" need_i18n="${5:-0}"
	local pkg_backend="routex_${ver}.${EXT}"
	local pkg_app="luci-app-routex_${ver}.${EXT}"
	local pkg_i18n="luci-i18n-routex-ru_${ver}.${EXT}"
	local pref_src="" srcs="" src="" dsrc=""
	local sums_file="$dest_dir/SHA256SUMS" sig_file="$dest_dir/SHA256SUMS.sig"
	local sig_req=0 fetch_ok=0

	BUNDLE_PKG_BACKEND=""
	BUNDLE_PKG_APP=""
	BUNDLE_PKG_I18N=""

	if signature_verification_active; then
		sig_req=1
	fi

	if [ "$role" = "rollback" ]; then
		pref_src="${ACTIVE_SOURCE:-$RESOLVED_SOURCE}"
	else
		pref_src="$RESOLVED_SOURCE"
	fi
	srcs=$(ordered_sources_with_preferred "$pref_src")

	for src in $srcs; do
		dsrc=$(source_display_name "$src")
		rm -f "$sums_file" "$sig_file" "$dest_dir/$pkg_backend" "$dest_dir/$pkg_app" "$dest_dir/$pkg_i18n"

		# 1. Fetch SHA256SUMS
		if [ "$ALLOW_UNVERIFIED" != 1 ]; then
			if ! source_fetch_file "$src" "$ver" "SHA256SUMS" "$sums_file"; then
				diag "$dsrc" "download" "SHA256SUMS" "error=${LAST_FETCH_ERROR:-download_failed}"
				if [ "$SOURCE_MODE" = "auto" ]; then
					continue
				fi
				fail 1 "$(t 'Failed to download SHA256SUMS from %s (%s); refusing to install unverified packages' 'Не удалось скачать SHA256SUMS из %s (%s); установка непроверенных пакетов отменена' "$dsrc" "${LAST_FETCH_ERROR:-download_failed}")"
			fi
		else
			source_fetch_file "$src" "$ver" "SHA256SUMS" "$sums_file" || rm -f "$sums_file"
		fi

		# 2. Fetch and cryptographically verify SHA256SUMS.sig (crypto failure aborts immediately, NO failover)
		if [ "$sig_req" = 1 ]; then
			if ! source_fetch_file "$src" "$ver" "SHA256SUMS.sig" "$sig_file"; then
				diag "$dsrc" "download" "SHA256SUMS.sig" "error=${LAST_FETCH_ERROR:-download_failed}"
				if [ "$SOURCE_MODE" = "auto" ]; then
					continue
				fi
				verify_manifest_signature "$sums_file" "" "$role" "$dsrc"
			fi
			verify_manifest_signature "$sums_file" "$sig_file" "$role" "$dsrc"
		elif [ -s "$sums_file" ]; then
			if source_fetch_file "$src" "$ver" "SHA256SUMS.sig" "$sig_file"; then
				verify_manifest_signature "$sums_file" "$sig_file" "$role" "$dsrc"
			else
				rm -f "$sig_file"
			fi
		fi

		# 3. Fetch packages
		if ! source_fetch_file "$src" "$ver" "$pkg_backend" "$dest_dir/$pkg_backend"; then
			diag "$dsrc" "download" "$pkg_backend" "error=${LAST_FETCH_ERROR:-download_failed}"
			if [ "$SOURCE_MODE" = "auto" ]; then
				continue
			fi
			fail 1 "$(t 'Failed to download %s from %s (%s)' 'Не удалось скачать %s из %s (%s)' "$pkg_backend" "$dsrc" "${LAST_FETCH_ERROR:-download_failed}")"
		fi

		if [ "$need_app" = 1 ]; then
			if ! source_fetch_file "$src" "$ver" "$pkg_app" "$dest_dir/$pkg_app"; then
				diag "$dsrc" "download" "$pkg_app" "error=${LAST_FETCH_ERROR:-download_failed}"
				if [ "$SOURCE_MODE" = "auto" ]; then
					continue
				fi
				fail 1 "$(t 'Failed to download %s from %s (%s)' 'Не удалось скачать %s из %s (%s)' "$pkg_app" "$dsrc" "${LAST_FETCH_ERROR:-download_failed}")"
			fi
		fi

		if [ "$need_i18n" = 1 ]; then
			if ! source_fetch_file "$src" "$ver" "$pkg_i18n" "$dest_dir/$pkg_i18n"; then
				diag "$dsrc" "download" "$pkg_i18n" "error=${LAST_FETCH_ERROR:-download_failed} optional=1"
				if [ "$role" = "target" ]; then
					warn "$(t 'Failed to download Russian translation %s' 'Не удалось скачать русский перевод %s' "$pkg_i18n")"
				fi
				rm -f "$dest_dir/$pkg_i18n"
			fi
		fi

		# 4. Verify SHA-256 of every downloaded file (crypto failure aborts immediately, NO failover)
		verify_checksum "$dest_dir/$pkg_backend" "$sums_file" "$dsrc"
		if [ "$need_app" = 1 ]; then
			verify_checksum "$dest_dir/$pkg_app" "$sums_file" "$dsrc"
		fi
		if [ -f "$dest_dir/$pkg_i18n" ]; then
			verify_checksum "$dest_dir/$pkg_i18n" "$sums_file" "$dsrc"
		fi
		diag "$dsrc" "checksum" "$pkg_backend" "result=verified"

		ACTIVE_SOURCE="$src"
		BUNDLE_PKG_BACKEND="$dest_dir/$pkg_backend"
		[ "$need_app" != 1 ] || BUNDLE_PKG_APP="$dest_dir/$pkg_app"
		[ ! -f "$dest_dir/$pkg_i18n" ] || BUNDLE_PKG_I18N="$dest_dir/$pkg_i18n"
		fetch_ok=1
		break
	done

	[ "$fetch_ok" = 1 ] || return 1
	return 0
}

verify_checksum_soft() {
	local file="$1" sums="$2" name="${1##*/}" expected actual
	if [ "$ALLOW_UNVERIFIED" = 1 ]; then
		return 0
	fi
	if [ -z "$sums" ] || [ ! -s "$sums" ]; then
		return 1
	fi
	expected=$(awk -v n="$name" '$2 == n || $2 == "*" n { print tolower($1); exit }' "$sums")
	[ -n "$expected" ] || return 1
	actual=$(compute_sha256 "$file" 2>/dev/null | tr 'A-F' 'a-f') || return 1
	[ "$actual" = "$expected" ]
}

resolve_signing_pubkey() {
	local key="${ROUTEX_SIGNING_PUBKEY:-}"
	if [ -n "$key" ]; then
		printf '%s' "$key"
		return 0
	fi
	if [ -s "$ROUTEX_ROOT$ROUTEX_DEFAULT_PUBKEY_PATH" ]; then
		printf '%s' "$ROUTEX_ROOT$ROUTEX_DEFAULT_PUBKEY_PATH"
		return 0
	fi
	if [ -n "${ROUTEX_EMBEDDED_SIGNING_PUBKEY:-}" ]; then
		mkdir -p "$WORK"
		printf '%s\n' "$ROUTEX_EMBEDDED_SIGNING_PUBKEY" >"$WORK/embedded-signing.pub"
		printf '%s' "$WORK/embedded-signing.pub"
		return 0
	fi
	return 1
}

verify_sig_with_pubkey() {
	local sums="$1" sig="$2" pubkey="$3" is_pem=0
	[ -n "$pubkey" ] && [ -s "$pubkey" ] || return 1
	if grep -q 'BEGIN PUBLIC KEY' "$pubkey" 2>/dev/null; then
		is_pem=1
	fi
	if [ "$is_pem" = 1 ]; then
		if command -v openssl >/dev/null 2>&1; then
			openssl dgst -sha256 -verify "$pubkey" -signature "$sig" "$sums" >>"$LOG" 2>&1
			return $?
		fi
		return 2
	fi
	if command -v usign >/dev/null 2>&1; then
		usign -V -m "$sums" -x "$sig" -p "$pubkey" >>"$LOG" 2>&1
		return $?
	elif command -v openssl >/dev/null 2>&1; then
		openssl dgst -sha256 -verify "$pubkey" -signature "$sig" "$sums" >>"$LOG" 2>&1
		return $?
	fi
	return 3
}

verify_manifest_signature() {
	local sums="$1" sig="$2" role="${3:-target}" dsrc="${4:-$(source_display_name "${ACTIVE_SOURCE:-${RESOLVED_SOURCE:-unknown}}")}" pubkey="" prev_pubkey="" vrc=0
	local req_sig="${ROUTEX_REQUIRE_SIGNATURE:-auto}"

	if [ "$ALLOW_UNVERIFIED" = 1 ]; then
		return 0
	fi
	pubkey=$(resolve_signing_pubkey 2>/dev/null || true)
	if [ "$req_sig" = "0" ] && [ -z "${ROUTEX_SIGNING_PUBKEY:-}" ]; then
		return 0
	fi
	# Strict verification is enabled by default whenever a trusted key is present
	# (/etc/routex/release-signing.pub, embedded release key, or ROUTEX_SIGNING_PUBKEY),
	# or whenever ROUTEX_REQUIRE_SIGNATURE=1 is explicitly requested.
	if [ "$req_sig" != 1 ] && [ -z "$pubkey" ]; then
		return 0
	fi
	if [ -z "$pubkey" ] || [ ! -s "$pubkey" ]; then
		diag "$dsrc" "signature" "SHA256SUMS.sig" "error=missing_pubkey"
		fail 1 "$(t 'Trusted signing public key is missing; refusing to install unverified manifest' 'Отсутствует доверенный публичный ключ подписи; установка отменена до изменения системы')"
	fi
	if [ -z "$sig" ] || [ ! -s "$sig" ]; then
		diag "$dsrc" "signature" "SHA256SUMS.sig" "error=missing_signature"
		fail 1 "$(t 'SHA256SUMS.sig signature file is missing or empty; refusing to install' 'Файл подписи SHA256SUMS.sig отсутствует или пуст; установка отменена')" \
			"$(t 'Strict signature verification is active: this is expected if the target release does not yet publish SHA256SUMS.sig' 'Включена строгая проверка подписи: это ожидаемое поведение, если целевой релиз ещё не содержит SHA256SUMS.sig')"
	fi

	vrc=0
	verify_sig_with_pubkey "$sums" "$sig" "$pubkey" || vrc=$?
	if [ "$vrc" = 0 ]; then
		diag "$dsrc" "signature" "SHA256SUMS.sig" "result=verified"
		return 0
	fi
	if [ "$vrc" = 2 ]; then
		diag "$dsrc" "signature" "SHA256SUMS.sig" "error=missing_openssl"
		fail 1 "$(t 'openssl is required to verify PEM manifest signature' 'Для проверки PEM-подписи манифеста требуется openssl')"
	fi
	if [ "$vrc" = 3 ]; then
		diag "$dsrc" "signature" "SHA256SUMS.sig" "error=missing_verifier"
		fail 1 "$(t 'No signature verification tool (usign/openssl) available' 'Отсутствует инструмент проверки подписи (usign/openssl)')"
	fi

	# Rollback bundles created before a verified key rotation (K1 -> K2) may still
	# be signed by the previously trusted key saved in release-signing.prev.pub.
	# Target releases NEVER fall back to the previous key.
	if [ "$role" = "rollback" ] && [ -z "${ROUTEX_SIGNING_PUBKEY:-}" ]; then
		prev_pubkey="$ROUTEX_ROOT$ROUTEX_PREV_PUBKEY_PATH"
		if [ -s "$prev_pubkey" ] && verify_sig_with_pubkey "$sums" "$sig" "$prev_pubkey"; then
			log "info: Rollback manifest signature verified using previous rotated signing key ($prev_pubkey)"
			diag "$dsrc" "signature" "SHA256SUMS.sig" "result=verified_prev_key"
			return 0
		fi
	fi

	diag "$dsrc" "signature" "SHA256SUMS.sig" "error=invalid_signature"
	fail 1 "$(t 'Manifest signature verification failed (invalid signature or untrusted key)' 'Проверка подписи манифеста не пройдена (неверная подпись или неизвестный ключ)')"
}

update_state_dir() {
	printf '%s' "${ROUTEX_STATE_DIR:-$ROUTEX_ROOT/etc/routex/update-state}"
}

acquire_state_lock() {
	local sdir lockdir owner_line role pid ticks my_ticks my_owner
	sdir=$(update_state_dir)
	validate_state_dir_path "$sdir" ||
		fail 1 "$(t 'Refusing unsafe update state directory %s' 'Отказ от небезопасного каталога состояния обновления %s' "$sdir")"
	mkdir -p "$sdir"
	lockdir="$sdir/op.lock"
	my_ticks=$(proc_pid_starttime "$$" || true)
	if [ -n "$my_ticks" ]; then
		my_owner="cli:$$:$my_ticks"
	else
		my_owner="cli:$$"
	fi
	if mkdir "$lockdir" 2>/dev/null; then
		printf '%s\n' "$my_owner" >"$lockdir/owner"
		STATE_LOCKED=1
		return 0
	fi
	owner_line=$(sed -n '1p' "$lockdir/owner" 2>/dev/null || true)
	role=$(printf '%s' "$owner_line" | cut -d: -f1)
	pid=$(printf '%s' "$owner_line" | cut -d: -f2)
	ticks=$(printf '%s' "$owner_line" | cut -d: -f3)
	if [ "$role" = "cli" ] && [ "$pid" = "$$" ] && { [ -z "$ticks" ] || [ "$ticks" = "$my_ticks" ]; }; then
		STATE_LOCKED=1
		return 0
	fi
	if [ -n "$pid" ] && pid_is_live_incarnation "$pid" "$ticks"; then
		fail 1 "$(t 'Another update operation (%s) is already holding %s' 'Другая операция обновления (%s) уже удерживает %s' "$owner_line" "$lockdir")"
	fi
	case "$pid" in
	'' | *[!0-9]*)
		if [ -d "$lockdir" ] && [ ! -L "$lockdir" ] && lock_dir_within_grace "$lockdir" 5; then
			fail 1 "$(t 'Another update operation is initializing %s' 'Другая операция обновления инициализирует %s' "$lockdir")"
		fi
		;;
	esac
	if ! safe_rm_rf_op_lock "$lockdir" "$sdir"; then
		fail 1 "$(t 'Failed to clear stale update-state lock' 'Не удалось очистить устаревшую блокировку update-state')"
	fi
	if ! mkdir "$lockdir" 2>/dev/null; then
		fail 1 "$(t 'Failed to acquire update-state lock' 'Не удалось получить блокировку update-state')"
	fi
	printf '%s\n' "$my_owner" >"$lockdir/owner"
	STATE_LOCKED=1
}

release_state_lock() {
	local sdir owner role pid ticks my_ticks
	[ "${STATE_LOCKED:-0}" = 1 ] || return 0
	sdir=$(update_state_dir)
	my_ticks=$(proc_pid_starttime "$$" || true)
	owner=$(sed -n '1p' "$sdir/op.lock/owner" 2>/dev/null || true)
	role=$(printf '%s' "$owner" | cut -d: -f1)
	pid=$(printf '%s' "$owner" | cut -d: -f2)
	ticks=$(printf '%s' "$owner" | cut -d: -f3)
	if [ "$role" = "cli" ] && [ "$pid" = "$$" ] && { [ -z "$ticks" ] || [ "$ticks" = "$my_ticks" ]; }; then
		safe_rm_rf_op_lock "$sdir/op.lock" "$sdir" 2>/dev/null || true
	fi
	STATE_LOCKED=0
}

write_update_state() {
	local phase="$1" sdir sfile tmpfile
	if [ "${ROLLBACK_READY:-0}" != 1 ] && [ "${TRAFIRA_PRESENT:-0}" != 1 ] && [ "${FORKOP_PRESENT:-0}" != 1 ]; then
		return 0
	fi
	sdir=$(update_state_dir)
	mkdir -p "$sdir" 2>/dev/null || return 1
	sfile="$sdir/state"
	tmpfile="$sdir/state.tmp.$$"
	if ! {
		printf 'STATE_OWNER=cli\n'
		printf 'STATE_PHASE=%s\n' "$phase"
		printf 'STATE_ROUTEX_ROLLBACK_READY=%s\n' "${ROLLBACK_READY:-0}"
		printf 'STATE_OLD_VER=%s\n' "${ROLLBACK_OLD_VER:-}"
		printf 'STATE_TARGET_VER=%s\n' "${VERSION:-}"
		printf 'STATE_WAS_RUNNING=%s\n' "${UPDATE_WAS_RUNNING:-0}"
		printf 'STATE_WAS_ENABLED=%s\n' "${UPDATE_WAS_ENABLED:-0}"
		printf 'STATE_PKG_BACKEND=%s\n' "${ROLLBACK_PKG_BACKEND:-}"
		printf 'STATE_PKG_APP=%s\n' "${ROLLBACK_PKG_APP:-}"
		printf 'STATE_PKG_I18N=%s\n' "${ROLLBACK_PKG_I18N:-}"
		printf 'STATE_CFG_BACKUP=%s\n' "${ROLLBACK_CFG_BACKUP:-}"
		printf 'STATE_CORE_VARIANT=%s\n' "${ROLLBACK_CORE_VARIANT:-}"
		printf 'STATE_CORE_VERSION=%s\n' "${ROLLBACK_CORE_VERSION:-}"
		printf 'STATE_PACKAGES_RESTORED=%s\n' "${ROLLBACK_PACKAGES_RESTORED:-0}"
		printf 'STATE_CONFIG_RESTORED=%s\n' "${ROLLBACK_CONFIG_RESTORED:-0}"
		printf 'STATE_SERVICE_STARTED=%s\n' "${ROLLBACK_SERVICE_STARTED:-0}"
		printf 'STATE_HEALTH_CHECK=%s\n' "${ROLLBACK_HEALTH_CHECK:-0}"
		printf 'STATE_FAILURE_CLASS=%s\n' "${ROLLBACK_FAILURE_CLASS:-}"
		printf 'STATE_ROOT_CAUSE=%s\n' "${ROLLBACK_ROOT_CAUSE:-}"
		printf 'STATE_DIAG_FILE=%s\n' "${ROLLBACK_DIAG_FILE:-}"
		printf 'STATE_TRAFIRA_PRESENT=%s\n' "${TRAFIRA_PRESENT:-0}"
		printf 'STATE_TRAFIRA_INSTALLED_PKGS=%s\n' "${TRAFIRA_INSTALLED_PKGS:-}"
		printf 'STATE_TRAFIRA_WAS_RUNNING=%s\n' "${TRAFIRA_WAS_RUNNING:-0}"
		printf 'STATE_TRAFIRA_WAS_ENABLED=%s\n' "${TRAFIRA_WAS_ENABLED:-0}"
		printf 'STATE_TRAFIRA_STOPPED=%s\n' "${TRAFIRA_STOPPED:-0}"
		printf 'STATE_TRAFIRA_REMOVED_PKGS=%s\n' "${TRAFIRA_REMOVED_PKGS:-0}"
		printf 'STATE_TRAFIRA_RB_DIR=%s\n' "${TRAFIRA_RB_DIR:-}"
		printf 'STATE_TRAFIRA_CREATED_ROUTEX_CFG=%s\n' "${TRAFIRA_CREATED_ROUTEX_CFG:-0}"
		printf 'STATE_TRAFIRA_PREV_ROUTEX_CFG=%s\n' "${TRAFIRA_PREV_ROUTEX_CFG:-}"
		printf 'STATE_TRAFIRA_PREV_ROUTEX_CFG_MODE=%s\n' "${TRAFIRA_PREV_ROUTEX_CFG_MODE:-}"
		printf 'STATE_TRAFIRA_CREATED_ROUTEX_DIR=%s\n' "${TRAFIRA_CREATED_ROUTEX_DIR:-0}"
		printf 'STATE_FORKOP_PRESENT=%s\n' "${FORKOP_PRESENT:-0}"
		printf 'STATE_FORKOP_INSTALLED_PKGS=%s\n' "${FORKOP_INSTALLED_PKGS:-}"
		printf 'STATE_FORKOP_CORE_INSTALLED=%s\n' "${FORKOP_CORE_INSTALLED:-0}"
		printf 'STATE_FORKOP_WAS_RUNNING=%s\n' "${FORKOP_WAS_RUNNING:-0}"
		printf 'STATE_FORKOP_WAS_ENABLED=%s\n' "${FORKOP_WAS_ENABLED:-0}"
		printf 'STATE_FORKOP_STATE_WAS_RUNNING=%s\n' "${FORKOP_STATE_WAS_RUNNING:-0}"
		printf 'STATE_FORKOP_STATE_WAS_ENABLED=%s\n' "${FORKOP_STATE_WAS_ENABLED:-0}"
		printf 'STATE_FORKOP_STOPPED=%s\n' "${FORKOP_STOPPED:-0}"
		printf 'STATE_FORKOP_REMOVED_PKGS=%s\n' "${FORKOP_REMOVED_PKGS:-0}"
		printf 'STATE_FORKOP_RB_DIR=%s\n' "${FORKOP_RB_DIR:-}"
		printf 'STATE_FORKOP_CREATED_ROUTEX_CFG=%s\n' "${FORKOP_CREATED_ROUTEX_CFG:-0}"
		printf 'STATE_FORKOP_PREV_ROUTEX_CFG=%s\n' "${FORKOP_PREV_ROUTEX_CFG:-}"
		printf 'STATE_FORKOP_PREV_ROUTEX_CFG_MODE=%s\n' "${FORKOP_PREV_ROUTEX_CFG_MODE:-}"
		printf 'STATE_FORKOP_CREATED_ROUTEX_DIR=%s\n' "${FORKOP_CREATED_ROUTEX_DIR:-0}"
	} >"$tmpfile" 2>/dev/null; then
		rm -f "$tmpfile" 2>/dev/null || true
		return 1
	fi
	if ! mv -f "$tmpfile" "$sfile" 2>/dev/null; then
		rm -f "$tmpfile" 2>/dev/null || true
		return 1
	fi
}

clear_update_state() {
	local sdir entry
	sdir=$(update_state_dir)

	if ! validate_state_dir_for_cleanup "$sdir"; then
		warn "$(t 'Failed to remove update state directory %s' 'Не удалось удалить каталог состояния обновления %s' "$sdir")"
		return 1
	fi
	if [ ! -e "$sdir" ]; then
		STATE_LOCKED=0
		return 0
	fi

	for entry in "$sdir/state" "$sdir/state.json" "$sdir/rollback-diagnostics.log"; do
		if [ ! -f "$entry" ] || [ -L "$entry" ]; then
			continue
		fi
		rm -f -- "$entry" 2>/dev/null || true
	done
	if [ -e "$sdir/state" ] || [ -e "$sdir/state.json" ] || [ -e "$sdir/rollback-diagnostics.log" ]; then
		warn "$(t 'Failed to remove update state directory %s' 'Не удалось удалить каталог состояния обновления %s' "$sdir")"
		return 1
	fi

	for entry in "$sdir/state.json.tmp" "$sdir"/state.tmp.*; do
		if [ ! -f "$entry" ] || [ -L "$entry" ]; then
			continue
		fi
		is_valid_state_tmp_name "${entry##*/}" || continue
		rm -f -- "$entry" 2>/dev/null || true
	done
	if [ -d "$sdir/op.lock" ] && [ ! -L "$sdir/op.lock" ]; then
		safe_rm_rf_op_lock "$sdir/op.lock" "$sdir" 2>/dev/null || true
	fi
	if [ -f "$sdir/op.lock.guard" ] && [ ! -L "$sdir/op.lock.guard" ]; then
		rm -f -- "$sdir/op.lock.guard" 2>/dev/null || true
	fi
	if [ ! -d "$sdir/op.lock" ]; then
		STATE_LOCKED=0
	fi
	if [ -d "$sdir/rollback" ] && [ ! -L "$sdir/rollback" ]; then
		safe_rm_owned_rollback_dir "$sdir/rollback" "$sdir" 2>/dev/null || true
	fi
	rmdir -- "$sdir" 2>/dev/null || true

	if [ -e "$sdir" ]; then
		warn "$(t 'Failed to remove update state directory %s' 'Не удалось удалить каталог состояния обновления %s' "$sdir")"
		return 1
	fi
	return 0
}

cleanup_dual_rollback_state() {
	if [ "${ROLLBACK_READY:-0}" = 1 ] && [ "${TRAFIRA_PRESENT:-0}" = 1 ] && [ "${ROLLBACK_CONFIRMED:-0}" = 1 ] && [ "${TRAFIRA_ROLLBACK_CONFIRMED:-0}" = 1 ]; then
		if clear_update_state; then
			if [ -n "${TRAFIRA_RB_DIR:-}" ]; then
				safe_rm_rf_trafira_rb_dir "$TRAFIRA_RB_DIR" 2>/dev/null || true
				TRAFIRA_RB_DIR=""
			fi
		else
			warn "$(t 'Rollback succeeded, but update state directory could not be cleared; preserving rollback materials' 'Откат выполнен, но каталог состояния обновления не удалось очистить; материалы отката сохранены')"
		fi
	fi
	if [ "${ROLLBACK_READY:-0}" = 1 ] && [ "${FORKOP_PRESENT:-0}" = 1 ] && [ "${ROLLBACK_CONFIRMED:-0}" = 1 ] && [ "${FORKOP_ROLLBACK_CONFIRMED:-0}" = 1 ]; then
		if clear_update_state; then
			if [ -n "${FORKOP_RB_DIR:-}" ]; then
				safe_rm_rf_forkop_rb_dir "$FORKOP_RB_DIR" 2>/dev/null || true
				FORKOP_RB_DIR=""
			fi
		else
			warn "$(t 'Rollback succeeded, but update state directory could not be cleared; preserving rollback materials' 'Откат выполнен, но каталог состояния обновления не удалось очистить; материалы отката сохранены')"
		fi
	fi
}

recover_interrupted_update() {
	local sdir sfile jfile rec_ok rec_state_ok=1
	local STATE_OWNER="cli" STATE_PHASE="" STATE_ROUTEX_ROLLBACK_READY=""
	local STATE_OLD_VER=""
	local STATE_WAS_RUNNING=0 STATE_WAS_ENABLED=0
	local STATE_PKG_BACKEND="" STATE_PKG_APP="" STATE_PKG_I18N=""
	local STATE_CFG_BACKUP="" STATE_CORE_VARIANT="" STATE_CORE_VERSION=""
	local STATE_PACKAGES_RESTORED=0 STATE_CONFIG_RESTORED=0
	local STATE_SERVICE_STARTED=0 STATE_HEALTH_CHECK=0
	local STATE_FAILURE_CLASS="" STATE_ROOT_CAUSE="" STATE_DIAG_FILE=""
	local STATE_TRAFIRA_PRESENT=0 STATE_TRAFIRA_INSTALLED_PKGS=""
	local STATE_TRAFIRA_WAS_RUNNING=0 STATE_TRAFIRA_WAS_ENABLED=0
	local STATE_TRAFIRA_STOPPED=0 STATE_TRAFIRA_REMOVED_PKGS=0
	local STATE_TRAFIRA_RB_DIR="" STATE_TRAFIRA_CREATED_ROUTEX_CFG=0
	local STATE_TRAFIRA_PREV_ROUTEX_CFG="" STATE_TRAFIRA_PREV_ROUTEX_CFG_MODE=""
	local STATE_TRAFIRA_CREATED_ROUTEX_DIR=0
	local STATE_FORKOP_PRESENT=0 STATE_FORKOP_INSTALLED_PKGS=""
	local STATE_FORKOP_CORE_INSTALLED=0
	local STATE_FORKOP_WAS_RUNNING=0 STATE_FORKOP_WAS_ENABLED=0
	local STATE_FORKOP_STATE_WAS_RUNNING=0 STATE_FORKOP_STATE_WAS_ENABLED=0
	local STATE_FORKOP_STOPPED=0 STATE_FORKOP_REMOVED_PKGS=0
	local STATE_FORKOP_RB_DIR="" STATE_FORKOP_CREATED_ROUTEX_CFG=0
	local STATE_FORKOP_PREV_ROUTEX_CFG="" STATE_FORKOP_PREV_ROUTEX_CFG_MODE=""
	local STATE_FORKOP_CREATED_ROUTEX_DIR=0
	local key val

	sdir=$(update_state_dir)
	sfile="$sdir/state"
	jfile="$sdir/state.json"
	if [ ! -s "$sfile" ] && [ ! -s "$jfile" ]; then
		return 0
	fi

	acquire_state_lock

	if [ -s "$jfile" ] && [ ! -s "$sfile" ]; then
		STATE_OWNER=$(sed -n 's/.*"owner"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		[ -n "$STATE_OWNER" ] || STATE_OWNER="luci"
		STATE_PHASE=$(sed -n 's/.*"phase"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		STATE_OLD_VER=$(sed -n 's/.*"prev_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		STATE_WAS_RUNNING=$(sed -n 's/.*"was_running"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p' "$jfile" | head -n 1)
		STATE_WAS_ENABLED="$STATE_WAS_RUNNING"
		STATE_CFG_BACKUP=$(sed -n 's/.*"backup_config"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		STATE_PACKAGES_RESTORED=$(sed -n 's/.*"packages_restored"[[:space:]]*:[[:space:]]*\([a-z0-9]*\).*/\1/p' "$jfile" | head -n 1)
		[ "$STATE_PACKAGES_RESTORED" = "true" ] && STATE_PACKAGES_RESTORED=1
		[ "$STATE_PACKAGES_RESTORED" = "1" ] || STATE_PACKAGES_RESTORED=0
		STATE_CONFIG_RESTORED=$(sed -n 's/.*"config_restored"[[:space:]]*:[[:space:]]*\([a-z0-9]*\).*/\1/p' "$jfile" | head -n 1)
		[ "$STATE_CONFIG_RESTORED" = "true" ] && STATE_CONFIG_RESTORED=1
		[ "$STATE_CONFIG_RESTORED" = "1" ] || STATE_CONFIG_RESTORED=0
		STATE_SERVICE_STARTED=$(sed -n 's/.*"service_started"[[:space:]]*:[[:space:]]*\([a-z0-9]*\).*/\1/p' "$jfile" | head -n 1)
		[ "$STATE_SERVICE_STARTED" = "true" ] && STATE_SERVICE_STARTED=1
		[ "$STATE_SERVICE_STARTED" = "1" ] || STATE_SERVICE_STARTED=0
		STATE_HEALTH_CHECK=$(sed -n 's/.*"health_check"[[:space:]]*:[[:space:]]*\([a-z0-9]*\).*/\1/p' "$jfile" | head -n 1)
		[ "$STATE_HEALTH_CHECK" = "true" ] && STATE_HEALTH_CHECK=1
		[ "$STATE_HEALTH_CHECK" = "1" ] || STATE_HEALTH_CHECK=0
		STATE_FAILURE_CLASS=$(sed -n 's/.*"failure_class"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		STATE_ROOT_CAUSE=$(sed -n 's/.*"root_cause"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		STATE_DIAG_FILE=$(sed -n 's/.*"diag_file"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$jfile" | head -n 1)
		[ -f "$sdir/rollback/routex_${STATE_OLD_VER}.${EXT}" ] && STATE_PKG_BACKEND="$sdir/rollback/routex_${STATE_OLD_VER}.${EXT}"
		[ -f "$sdir/rollback/luci-app-routex_${STATE_OLD_VER}.${EXT}" ] && STATE_PKG_APP="$sdir/rollback/luci-app-routex_${STATE_OLD_VER}.${EXT}"
		[ -f "$sdir/rollback/luci-i18n-routex-ru_${STATE_OLD_VER}.${EXT}" ] && STATE_PKG_I18N="$sdir/rollback/luci-i18n-routex-ru_${STATE_OLD_VER}.${EXT}"
		[ -n "$STATE_OLD_VER" ] && STATE_ROUTEX_ROLLBACK_READY=1
	else
		while IFS='=' read -r key val; do
			case "$key" in
			STATE_OWNER) STATE_OWNER="$val" ;;
			STATE_PHASE) STATE_PHASE="$val" ;;
			STATE_ROUTEX_ROLLBACK_READY) STATE_ROUTEX_ROLLBACK_READY="$val" ;;
			STATE_OLD_VER) STATE_OLD_VER="$val" ;;
			STATE_TARGET_VER) ;;
			STATE_WAS_RUNNING) STATE_WAS_RUNNING="$val" ;;
			STATE_WAS_ENABLED) STATE_WAS_ENABLED="$val" ;;
			STATE_PKG_BACKEND) STATE_PKG_BACKEND="$val" ;;
			STATE_PKG_APP) STATE_PKG_APP="$val" ;;
			STATE_PKG_I18N) STATE_PKG_I18N="$val" ;;
			STATE_CFG_BACKUP) STATE_CFG_BACKUP="$val" ;;
			STATE_CORE_VARIANT) STATE_CORE_VARIANT="$val" ;;
			STATE_CORE_VERSION) STATE_CORE_VERSION="$val" ;;
			STATE_PACKAGES_RESTORED) STATE_PACKAGES_RESTORED="$val" ;;
			STATE_CONFIG_RESTORED) STATE_CONFIG_RESTORED="$val" ;;
			STATE_SERVICE_STARTED) STATE_SERVICE_STARTED="$val" ;;
			STATE_HEALTH_CHECK) STATE_HEALTH_CHECK="$val" ;;
			STATE_FAILURE_CLASS) STATE_FAILURE_CLASS="$val" ;;
			STATE_ROOT_CAUSE) STATE_ROOT_CAUSE="$val" ;;
			STATE_DIAG_FILE) STATE_DIAG_FILE="$val" ;;
			STATE_TRAFIRA_PRESENT) STATE_TRAFIRA_PRESENT="$val" ;;
			STATE_TRAFIRA_INSTALLED_PKGS) STATE_TRAFIRA_INSTALLED_PKGS="$val" ;;
			STATE_TRAFIRA_WAS_RUNNING) STATE_TRAFIRA_WAS_RUNNING="$val" ;;
			STATE_TRAFIRA_WAS_ENABLED) STATE_TRAFIRA_WAS_ENABLED="$val" ;;
			STATE_TRAFIRA_STOPPED) STATE_TRAFIRA_STOPPED="$val" ;;
			STATE_TRAFIRA_REMOVED_PKGS) STATE_TRAFIRA_REMOVED_PKGS="$val" ;;
			STATE_TRAFIRA_RB_DIR) STATE_TRAFIRA_RB_DIR="$val" ;;
			STATE_TRAFIRA_CREATED_ROUTEX_CFG) STATE_TRAFIRA_CREATED_ROUTEX_CFG="$val" ;;
			STATE_TRAFIRA_PREV_ROUTEX_CFG) STATE_TRAFIRA_PREV_ROUTEX_CFG="$val" ;;
			STATE_TRAFIRA_PREV_ROUTEX_CFG_MODE) STATE_TRAFIRA_PREV_ROUTEX_CFG_MODE="$val" ;;
			STATE_TRAFIRA_CREATED_ROUTEX_DIR) STATE_TRAFIRA_CREATED_ROUTEX_DIR="$val" ;;
			STATE_FORKOP_PRESENT) STATE_FORKOP_PRESENT="$val" ;;
			STATE_FORKOP_INSTALLED_PKGS) STATE_FORKOP_INSTALLED_PKGS="$val" ;;
			STATE_FORKOP_CORE_INSTALLED) STATE_FORKOP_CORE_INSTALLED="$val" ;;
			STATE_FORKOP_WAS_RUNNING) STATE_FORKOP_WAS_RUNNING="$val" ;;
			STATE_FORKOP_WAS_ENABLED) STATE_FORKOP_WAS_ENABLED="$val" ;;
			STATE_FORKOP_STATE_WAS_RUNNING) STATE_FORKOP_STATE_WAS_RUNNING="$val" ;;
			STATE_FORKOP_STATE_WAS_ENABLED) STATE_FORKOP_STATE_WAS_ENABLED="$val" ;;
			STATE_FORKOP_STOPPED) STATE_FORKOP_STOPPED="$val" ;;
			STATE_FORKOP_REMOVED_PKGS) STATE_FORKOP_REMOVED_PKGS="$val" ;;
			STATE_FORKOP_RB_DIR) STATE_FORKOP_RB_DIR="$val" ;;
			STATE_FORKOP_CREATED_ROUTEX_CFG) STATE_FORKOP_CREATED_ROUTEX_CFG="$val" ;;
			STATE_FORKOP_PREV_ROUTEX_CFG) STATE_FORKOP_PREV_ROUTEX_CFG="$val" ;;
			STATE_FORKOP_PREV_ROUTEX_CFG_MODE) STATE_FORKOP_PREV_ROUTEX_CFG_MODE="$val" ;;
			STATE_FORKOP_CREATED_ROUTEX_DIR) STATE_FORKOP_CREATED_ROUTEX_DIR="$val" ;;
			esac
		done <"$sfile"
		if [ -z "$STATE_ROUTEX_ROLLBACK_READY" ]; then
			[ -n "$STATE_OLD_VER" ] && STATE_ROUTEX_ROLLBACK_READY=1 || STATE_ROUTEX_ROLLBACK_READY=0
		fi
	fi

	case "$STATE_PHASE" in
	prepared | completed | "")
		if ! clear_update_state; then
			release_state_lock
			fail 1 "$(t 'Failed to clear stale update state directory %s; aborting before modifying system' 'Не удалось очистить устаревший каталог состояния %s; операция прервана до изменения системы' "$sdir")"
		fi
		return 0
		;;
	rollback_failed_config | rollback_failed_service)
		ROLLBACK_READY="${STATE_ROUTEX_ROLLBACK_READY:-1}"
		ROLLBACK_DIR="$sdir/rollback"
		ROLLBACK_OLD_VER="$STATE_OLD_VER"
		ROLLBACK_PKG_BACKEND="$STATE_PKG_BACKEND"
		ROLLBACK_PKG_APP="$STATE_PKG_APP"
		ROLLBACK_PKG_I18N="$STATE_PKG_I18N"
		ROLLBACK_CFG_BACKUP="$STATE_CFG_BACKUP"
		ROLLBACK_CORE_VARIANT="$STATE_CORE_VARIANT"
		ROLLBACK_CORE_VERSION="$STATE_CORE_VERSION"
		ROLLBACK_PACKAGES_RESTORED="${STATE_PACKAGES_RESTORED:-0}"
		ROLLBACK_CONFIG_RESTORED="${STATE_CONFIG_RESTORED:-0}"
		ROLLBACK_SERVICE_STARTED="${STATE_SERVICE_STARTED:-0}"
		ROLLBACK_HEALTH_CHECK="${STATE_HEALTH_CHECK:-0}"
		ROLLBACK_FAILURE_CLASS="${STATE_FAILURE_CLASS:-config_validation}"
		ROLLBACK_ROOT_CAUSE="${STATE_ROOT_CAUSE:-}"
		ROLLBACK_DIAG_FILE="${STATE_DIAG_FILE:-$sdir/rollback-diagnostics.log}"
		UPDATE_WAS_RUNNING="${STATE_WAS_RUNNING:-1}"
		UPDATE_WAS_ENABLED="${STATE_WAS_ENABLED:-1}"

		local cur_be_ver=""
		cur_be_ver=$(pkg_installed_version "routex")
		if [ -n "$ROLLBACK_OLD_VER" ] && [ "$cur_be_ver" = "$ROLLBACK_OLD_VER" ]; then
			ROLLBACK_PACKAGES_RESTORED=1
		fi

		if [ "$RECOVER_ROLLBACK" != 1 ]; then
			warn "$(t 'Previous rollback already restored RouteX %s packages, but service startup failed (phase: %s); skipping repeat rollback loop' 'Предыдущий откат уже восстановил пакеты RouteX %s, но запуск сервиса не удался (этап: %s); повторный цикл отката пропущен' "${ROLLBACK_OLD_VER:-unknown}" "$STATE_PHASE")"
			report_recoverable_rollback_state "$STATE_PHASE" "$sdir"
			release_state_lock
			fail 4 "$(t 'Rollback is awaiting configuration fix (phase: %s); run %s after fixing configuration' 'Откат ожидает исправления конфигурации (этап: %s); выполните %s после исправления конфигурации' "$STATE_PHASE" "sh install.sh --recover-rollback")"
		fi

		info "$(t 'Retrying service recovery for RouteX %s without reinstalling packages or overwriting user configuration' 'Повторная попытка восстановления сервиса RouteX %s без переустановки пакетов и перезаписи пользовательской конфигурации' "${ROLLBACK_OLD_VER:-unknown}")"
		rollback_failed_update "Retry service recovery from phase $STATE_PHASE" "$UPDATE_WAS_RUNNING" "$UPDATE_WAS_ENABLED" 1
		if [ "${ROLLBACK_CONFIRMED:-0}" = 1 ]; then
			info "$(t 'Rollback recovery completed; RouteX %s is running and healthy' 'Восстановление после отката завершено; RouteX %s запущен и исправен' "${ROLLBACK_OLD_VER:-unknown}")"
			return 2
		fi
		release_state_lock
		fail 4 "$(t 'Service recovery still failing after configuration retry; rollback materials preserved in %s' 'Восстановление сервиса по-прежнему не проходит; материалы отката сохранены в %s' "$sdir")"
		;;
	trafira_migrating | trafira_removed | forkop_migrating | forkop_removed | installing | backend_installed | rolling_back)
		local prev_label="${STATE_OLD_VER:-}"
		if [ -z "$prev_label" ]; then
			[ "${STATE_FORKOP_PRESENT:-0}" = 1 ] && prev_label="forkop" || prev_label="trafira"
		fi
		warn "$(t 'Detected interrupted RouteX update (owner: %s, phase: %s); recovering previous version %s' 'Обнаружено прерванное обновление RouteX (владелец: %s, этап: %s); восстановление прежней версии %s' "$STATE_OWNER" "$STATE_PHASE" "$prev_label")"
		ROLLBACK_READY="${STATE_ROUTEX_ROLLBACK_READY:-0}"
		ROLLBACK_DIR="$sdir/rollback"
		ROLLBACK_OLD_VER="$STATE_OLD_VER"
		ROLLBACK_PKG_BACKEND="$STATE_PKG_BACKEND"
		ROLLBACK_PKG_APP="$STATE_PKG_APP"
		ROLLBACK_PKG_I18N="$STATE_PKG_I18N"
		ROLLBACK_CFG_BACKUP="$STATE_CFG_BACKUP"
		ROLLBACK_CORE_VARIANT="$STATE_CORE_VARIANT"
		ROLLBACK_CORE_VERSION="$STATE_CORE_VERSION"
		UPDATE_WAS_RUNNING="$STATE_WAS_RUNNING"
		UPDATE_WAS_ENABLED="$STATE_WAS_ENABLED"

		TRAFIRA_PRESENT="${STATE_TRAFIRA_PRESENT:-0}"
		TRAFIRA_INSTALLED_PKGS="$STATE_TRAFIRA_INSTALLED_PKGS"
		TRAFIRA_WAS_RUNNING="${STATE_TRAFIRA_WAS_RUNNING:-0}"
		TRAFIRA_WAS_ENABLED="${STATE_TRAFIRA_WAS_ENABLED:-0}"
		TRAFIRA_STOPPED="${STATE_TRAFIRA_STOPPED:-0}"
		TRAFIRA_REMOVED_PKGS="${STATE_TRAFIRA_REMOVED_PKGS:-0}"
		if [ -n "$STATE_TRAFIRA_RB_DIR" ]; then
			if validate_trafira_rb_dir "$STATE_TRAFIRA_RB_DIR"; then
				TRAFIRA_RB_DIR="$STATE_TRAFIRA_RB_DIR"
			else
				warn "$(t 'Ignoring invalid STATE_TRAFIRA_RB_DIR from update journal: %s (expected %s)' 'Игнорируется некорректный STATE_TRAFIRA_RB_DIR из журнала обновления: %s (ожидается %s)' "$STATE_TRAFIRA_RB_DIR" "$(expected_trafira_rb_dir)")"
				TRAFIRA_RB_DIR=""
				rec_state_ok=0
			fi
		else
			TRAFIRA_RB_DIR=""
		fi
		TRAFIRA_CREATED_ROUTEX_CFG="${STATE_TRAFIRA_CREATED_ROUTEX_CFG:-0}"
		TRAFIRA_PREV_ROUTEX_CFG="$STATE_TRAFIRA_PREV_ROUTEX_CFG"
		TRAFIRA_PREV_ROUTEX_CFG_MODE="$STATE_TRAFIRA_PREV_ROUTEX_CFG_MODE"
		TRAFIRA_CREATED_ROUTEX_DIR="${STATE_TRAFIRA_CREATED_ROUTEX_DIR:-0}"

		FORKOP_PRESENT="${STATE_FORKOP_PRESENT:-0}"
		FORKOP_INSTALLED_PKGS="$STATE_FORKOP_INSTALLED_PKGS"
		FORKOP_CORE_INSTALLED="${STATE_FORKOP_CORE_INSTALLED:-0}"
		FORKOP_WAS_RUNNING="${STATE_FORKOP_WAS_RUNNING:-0}"
		FORKOP_WAS_ENABLED="${STATE_FORKOP_WAS_ENABLED:-0}"
		FORKOP_STATE_WAS_RUNNING="${STATE_FORKOP_STATE_WAS_RUNNING:-0}"
		FORKOP_STATE_WAS_ENABLED="${STATE_FORKOP_STATE_WAS_ENABLED:-0}"
		FORKOP_STOPPED="${STATE_FORKOP_STOPPED:-0}"
		FORKOP_REMOVED_PKGS="${STATE_FORKOP_REMOVED_PKGS:-0}"
		if [ -n "$STATE_FORKOP_RB_DIR" ]; then
			if validate_forkop_rb_dir "$STATE_FORKOP_RB_DIR"; then
				FORKOP_RB_DIR="$STATE_FORKOP_RB_DIR"
			else
				warn "$(t 'Ignoring invalid STATE_FORKOP_RB_DIR from update journal: %s (expected %s)' 'Игнорируется некорректный STATE_FORKOP_RB_DIR из журнала обновления: %s (ожидается %s)' "$STATE_FORKOP_RB_DIR" "$(expected_forkop_rb_dir)")"
				FORKOP_RB_DIR=""
				rec_state_ok=0
			fi
		else
			FORKOP_RB_DIR=""
		fi
		FORKOP_CREATED_ROUTEX_CFG="${STATE_FORKOP_CREATED_ROUTEX_CFG:-0}"
		FORKOP_PREV_ROUTEX_CFG="$STATE_FORKOP_PREV_ROUTEX_CFG"
		FORKOP_PREV_ROUTEX_CFG_MODE="$STATE_FORKOP_PREV_ROUTEX_CFG_MODE"
		FORKOP_CREATED_ROUTEX_DIR="${STATE_FORKOP_CREATED_ROUTEX_DIR:-0}"

		if [ "$ROLLBACK_READY" = 1 ]; then
			rollback_failed_update "Recovered interrupted update (owner: $STATE_OWNER, phase: $STATE_PHASE)" "$STATE_WAS_RUNNING" "$STATE_WAS_ENABLED"
		fi
		if [ "$TRAFIRA_PRESENT" = 1 ]; then
			TRAFIRA_MIGRATION_ACTIVE=1
			if ! write_update_state "rolling_back"; then
				warn "$(t 'Failed to record rolling_back state during interrupted recovery; preserving rollback materials' 'Не удалось записать этап rolling_back при восстановлении; материалы отката будут сохранены')"
				rec_state_ok=0
			fi
			rollback_trafira_migration
		fi
		if [ "$FORKOP_PRESENT" = 1 ]; then
			FORKOP_MIGRATION_ACTIVE=1
			if ! write_update_state "rolling_back"; then
				warn "$(t 'Failed to record rolling_back state during interrupted recovery; preserving rollback materials' 'Не удалось записать этап rolling_back при восстановлении; материалы отката будут сохранены')"
				rec_state_ok=0
			fi
			rollback_forkop_migration
		fi

		rec_ok=1
		[ "$rec_state_ok" = 1 ] || rec_ok=0
		[ "$ROLLBACK_READY" = 1 ] && [ "${ROLLBACK_CONFIRMED:-0}" != 1 ] && rec_ok=0
		[ "$TRAFIRA_PRESENT" = 1 ] && [ "${TRAFIRA_ROLLBACK_CONFIRMED:-0}" != 1 ] && rec_ok=0
		[ "$FORKOP_PRESENT" = 1 ] && [ "${FORKOP_ROLLBACK_CONFIRMED:-0}" != 1 ] && rec_ok=0

		if [ "$rec_ok" = 1 ]; then
			if ! clear_update_state; then
				release_state_lock
				fail 4 "$(t 'Interrupted update restored, but failed to clear state directory %s' 'Прерванное обновление восстановлено, но не удалось очистить каталог состояния %s' "$sdir")"
			fi
			if [ -n "${TRAFIRA_RB_DIR:-}" ]; then
				safe_rm_rf_trafira_rb_dir "$TRAFIRA_RB_DIR" 2>/dev/null || true
				TRAFIRA_RB_DIR=""
			fi
			if [ -n "${FORKOP_RB_DIR:-}" ]; then
				safe_rm_rf_forkop_rb_dir "$FORKOP_RB_DIR" 2>/dev/null || true
				FORKOP_RB_DIR=""
			fi
			info "$(t 'Interrupted update recovery completed; previous state (%s) is consistent' 'Восстановление после прерванного обновления завершено; прежнее состояние (%s) согласовано' "$prev_label")"
			return 2
		fi
		release_state_lock
		fail 4 "$(t 'Failed to recover interrupted update; rollback materials preserved in %s' 'Не удалось восстановить прерванное обновление; материалы восстановления сохранены в %s' "$sdir")"
		;;
	esac
	release_state_lock
	return 0
}

prepare_update_rollback_bundle() {
	local old_ver="$1" old_app_ver="$2" old_i18n_ver="$3"
	local sdir

	ROLLBACK_READY=0
	sdir=$(update_state_dir)
	ROLLBACK_DIR="$sdir/rollback"
	ROLLBACK_OLD_VER="$old_ver"
	ROLLBACK_PKG_BACKEND=""
	ROLLBACK_PKG_APP=""
	ROLLBACK_PKG_I18N=""
	ROLLBACK_CFG_BACKUP=""
	ROLLBACK_CORE_VARIANT=""
	ROLLBACK_CORE_VERSION=""

	[ -n "$old_ver" ] || return 0
	[ "$(vercmp "$old_ver" "$VERSION")" != 0 ] || return 0

	acquire_state_lock
	step rollback-prep "$(t 'Preparing rollback bundle for RouteX %s' 'Подготовка комплекта восстановления RouteX %s' "$old_ver")"
	safe_rm_owned_rollback_dir "$ROLLBACK_DIR" "$sdir" ||
		fail 1 "$(t 'Cannot prepare rollback directory %s; aborting before modifying system' 'Невозможно подготовить каталог восстановления %s; обновление прервано до изменения системы' "$ROLLBACK_DIR")"
	mkdir -p "$ROLLBACK_DIR" 2>/dev/null ||
		fail 1 "$(t 'Cannot prepare rollback directory %s; aborting before modifying system' 'Невозможно подготовить каталог восстановления %s; обновление прервано до изменения системы' "$ROLLBACK_DIR")"

	if [ -s "$ROUTEX_ROOT/etc/config/routex" ]; then
		ROLLBACK_CFG_BACKUP="$ROLLBACK_DIR/routex.config.backup"
		cp -f "$ROUTEX_ROOT/etc/config/routex" "$ROLLBACK_CFG_BACKUP" 2>/dev/null ||
			fail 1 "$(t 'Failed to back up /etc/config/routex before update; aborting before modifying system' 'Не удалось сохранить резервную копию /etc/config/routex; обновление прервано до изменения системы')"
	fi
	if [ -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" ]; then
		ROLLBACK_CORE_VARIANT="$ROLLBACK_DIR/sing-box-variant"
		cp -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" "$ROLLBACK_CORE_VARIANT" 2>/dev/null || ROLLBACK_CORE_VARIANT=""
	fi
	if [ -f "$ROUTEX_ROOT/etc/routex/sing-box-version" ]; then
		ROLLBACK_CORE_VERSION="$ROLLBACK_DIR/sing-box-version"
		cp -f "$ROUTEX_ROOT/etc/routex/sing-box-version" "$ROLLBACK_CORE_VERSION" 2>/dev/null || ROLLBACK_CORE_VERSION=""
	fi

	local need_rb_app=0 need_rb_i18n=0
	[ -z "$old_app_ver" ] || need_rb_app=1
	[ -z "$old_i18n_ver" ] || need_rb_i18n=1

	if ! fetch_verified_bundle "$old_ver" "$ROLLBACK_DIR" "rollback" "$need_rb_app" "$need_rb_i18n"; then
		fail 1 "$(t 'Cannot prepare rollback bundle for %s (rollback packages unavailable); aborting before modifying system' 'Невозможно подготовить комплект восстановления для %s (пакеты отката недоступны); обновление прервано до изменения системы' "$old_ver")"
	fi

	ROLLBACK_PKG_BACKEND="$BUNDLE_PKG_BACKEND"
	ROLLBACK_PKG_APP="$BUNDLE_PKG_APP"
	ROLLBACK_PKG_I18N="$BUNDLE_PKG_I18N"

	ROLLBACK_READY=1
	if ! write_update_state "prepared"; then
		fail 1 "$(t 'Failed to persist prepared state in update journal; aborting before modifying system' 'Не удалось записать этап prepared в журнал состояния; операция прервана до изменения системы')"
	fi
}

pkg_install_rollback_files() {
	if [ "$PM" = "apk" ]; then
		run_logged apk add --allow-untrusted "$@"
	else
		run_logged opkg install --force-downgrade --force-reinstall "$@"
	fi
}

is_service_noise_line() {
	local line="$1"
	case "$line" in
	"" | *"ubus:"*"Not found"* | *"ubus "*"Not found"* | *"Command failed: Not found"* | *"udhcpc: no lease"* | *"udhcpc: sending discover"* | *"udhcpc: started"* | *"udhcpc: broadcasting"*)
		return 0
		;;
	esac
	return 1
}

classify_service_failure() {
	local out_file="$1" default_class="${2:-service_start}"
	local line clean_line config_cause="" generic_cause="" saw_noise=0

	ROLLBACK_FAILURE_CLASS="$default_class"
	ROLLBACK_ROOT_CAUSE=""

	if [ -n "$out_file" ] && [ -s "$out_file" ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			clean_line=$(printf '%s' "$line" | tr '\r\t' '  ' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
			[ -n "$clean_line" ] || continue
			if is_service_noise_line "$clean_line"; then
				saw_noise=1
				continue
			fi
			if [ -z "$config_cause" ] && printf '%s\n' "$clean_line" | grep -Eqi '(validation|invalid|config|configuration|subscription|own section|own rule|circular|detour|uci|parse error|syntax error|section |cannot download|self-referen|oversecure|duplicate|missing required|schema)'; then
				config_cause="$clean_line"
				break
			fi
			if [ -z "$generic_cause" ] && printf '%s\n' "$clean_line" | grep -Eqi '(error|failed|fatal|denied|cannot|unable|not running|not applied|missing|refus)'; then
				generic_cause="$clean_line"
			fi
		done <"$out_file"
	fi

	if [ -n "$config_cause" ]; then
		ROLLBACK_FAILURE_CLASS="config_validation"
		ROLLBACK_ROOT_CAUSE=$(printf '%s' "$config_cause" | tr '\r\n' '  ' | cut -c 1-240)
	elif [ -n "$generic_cause" ]; then
		ROLLBACK_FAILURE_CLASS="$default_class"
		ROLLBACK_ROOT_CAUSE=$(printf '%s' "$generic_cause" | tr '\r\n' '  ' | cut -c 1-240)
	elif [ "$saw_noise" = 1 ]; then
		ROLLBACK_FAILURE_CLASS="$default_class"
		ROLLBACK_ROOT_CAUSE="Service did not become healthy (unclassified runtime failure; background ubus/udhcpc notices excluded)"
	elif [ "$default_class" = "health_check" ]; then
		ROLLBACK_FAILURE_CLASS="health_check"
		ROLLBACK_ROOT_CAUSE="RouteX service failed post-rollback health check"
	else
		ROLLBACK_FAILURE_CLASS="service_start"
		ROLLBACK_ROOT_CAUSE="RouteX service failed to start after rollback"
	fi
}

save_rollback_diagnostics() {
	local phase="$1" orig_reason="$2" svc_out="$3"
	local sdir dfile
	sdir=$(update_state_dir)
	mkdir -p "$sdir" 2>/dev/null || return 1
	dfile="$sdir/rollback-diagnostics.log"
	{
		printf 'timestamp=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date '+%s' 2>/dev/null || echo unknown)"
		printf 'phase=%s\n' "$phase"
		printf 'old_version=%s\n' "${ROLLBACK_OLD_VER:-}"
		printf 'target_version=%s\n' "${VERSION:-}"
		printf 'orig_reason=%s\n' "$orig_reason"
		printf 'packages_restored=%s\n' "${ROLLBACK_PACKAGES_RESTORED:-0}"
		printf 'config_restored=%s\n' "${ROLLBACK_CONFIG_RESTORED:-0}"
		printf 'service_started=%s\n' "${ROLLBACK_SERVICE_STARTED:-0}"
		printf 'health_check=%s\n' "${ROLLBACK_HEALTH_CHECK:-0}"
		printf 'failure_class=%s\n' "${ROLLBACK_FAILURE_CLASS:-}"
		printf 'root_cause=%s\n' "${ROLLBACK_ROOT_CAUSE:-}"
		printf 'recovery_command=sh install.sh --recover-rollback\n'
		printf '\n--- service output ---\n'
		if [ -n "$svc_out" ] && [ -s "$svc_out" ]; then
			cat "$svc_out"
		else
			printf '(no service output captured)\n'
		fi
		if [ -n "${LOG:-}" ] && [ -s "$LOG" ]; then
			printf '\n--- installer log tail ---\n'
			tail -n 60 "$LOG" 2>/dev/null || true
		fi
	} >"$dfile" 2>/dev/null || return 1
	chmod 0600 "$dfile" 2>/dev/null || true
	ROLLBACK_DIAG_FILE="$dfile"
	return 0
}

report_recoverable_rollback_state() {
	local phase="$1" sdir="$2"
	local diag_path="${ROLLBACK_DIAG_FILE:-$sdir/rollback-diagnostics.log}"
	warn "$(t 'Rollback status (%s): packages_restored=%s config_restored=%s service_started=%s health_check=%s' 'Статус отката (%s): packages_restored=%s config_restored=%s service_started=%s health_check=%s' "$phase" "${ROLLBACK_PACKAGES_RESTORED:-0}" "${ROLLBACK_CONFIG_RESTORED:-0}" "${ROLLBACK_SERVICE_STARTED:-0}" "${ROLLBACK_HEALTH_CHECK:-0}")"
	if [ "${ROLLBACK_PACKAGES_RESTORED:-0}" = 1 ] && [ -n "${ROLLBACK_OLD_VER:-}" ]; then
		info "$(t 'Confirmed previous RouteX %s packages are installed; no factory reset is required' 'Подтверждено: пакеты предыдущей версии RouteX %s уже установлены; заводской сброс не требуется' "$ROLLBACK_OLD_VER")"
	fi
	if [ -n "${ROLLBACK_ROOT_CAUSE:-}" ]; then
		warn "$(t 'Root cause (%s): %s' 'Первопричина (%s): %s' "${ROLLBACK_FAILURE_CLASS:-unknown}" "$ROLLBACK_ROOT_CAUSE")"
	fi
	info "$(t 'Rollback state and diagnostics preserved in %s (diagnostics: %s)' 'Состояние отката и диагностические материалы сохранены в %s (диагностика: %s)' "$sdir" "$diag_path")"
	info "$(t 'Fix the configuration error in /etc/config/routex and retry recovery with: sh install.sh --recover-rollback' 'Исправьте ошибку конфигурации в /etc/config/routex и повторите восстановление командой: sh install.sh --recover-rollback')"
}

rollback_failed_update() {
	local orig_reason="$1" was_running="$2" was_enabled="$3" preserve_user_config="${4:-0}"
	local rb_ok=1 pkgs_already_match=0 pre_be_ver="" pre_app_ver="" pre_i18n_ver=""
	local svc_out="" rb_final_phase="" sdir=""

	ROLLBACK_CONFIRMED=0
	ROLLBACK_PACKAGES_RESTORED=0
	ROLLBACK_CONFIG_RESTORED=0
	ROLLBACK_SERVICE_STARTED=0
	ROLLBACK_HEALTH_CHECK=0
	ROLLBACK_FAILURE_CLASS=""
	ROLLBACK_ROOT_CAUSE=""
	ROLLBACK_DIAG_FILE=""
	[ "${ROLLBACK_READY:-0}" = 1 ] || return 0
	sdir=$(update_state_dir)

	if [ "$preserve_user_config" != 1 ]; then
		if ! write_update_state "rolling_back"; then
			warn "$(t 'Failed to record rolling_back state in update journal; preserving rollback materials' 'Не удалось записать этап rolling_back в журнал состояния; материалы отката будут сохранены')"
			rb_ok=0
		fi
	fi
	warn "$(t 'Original update error: %s' 'Исходная ошибка обновления: %s' "$orig_reason")"
	warn "$(t 'Rolling back RouteX to previous version %s' 'Откат RouteX к предыдущей версии %s' "$ROLLBACK_OLD_VER")"

	if [ -n "$ROLLBACK_OLD_VER" ]; then
		pre_be_ver=$(pkg_installed_version "routex")
		pre_app_ver=$(pkg_installed_version "luci-app-routex")
		pre_i18n_ver=$(pkg_installed_version "luci-i18n-routex-ru")
		if [ "$pre_be_ver" = "$ROLLBACK_OLD_VER" ] && [ -x "$ROUTEX_ROOT/etc/init.d/routex" ] &&
			{ [ -z "$ROLLBACK_PKG_APP" ] || [ "$pre_app_ver" = "$ROLLBACK_OLD_VER" ]; } &&
			{ [ -z "$ROLLBACK_PKG_I18N" ] || [ "$pre_i18n_ver" = "$ROLLBACK_OLD_VER" ]; }; then
			pkgs_already_match=1
		fi
	fi

	local pkgs_ok=1
	if [ "$pkgs_already_match" = 1 ]; then
		log "info: RouteX packages already match previous version $ROLLBACK_OLD_VER; skipping reinstall"
	elif [ "$PM" = "apk" ]; then
		if [ -n "$ROLLBACK_PKG_APP" ] && [ -n "$ROLLBACK_PKG_I18N" ]; then
			pkg_install_rollback_files "$ROLLBACK_PKG_BACKEND" "$ROLLBACK_PKG_APP" "$ROLLBACK_PKG_I18N" || pkgs_ok=0
		elif [ -n "$ROLLBACK_PKG_APP" ]; then
			pkg_install_rollback_files "$ROLLBACK_PKG_BACKEND" "$ROLLBACK_PKG_APP" || pkgs_ok=0
		else
			pkg_install_rollback_files "$ROLLBACK_PKG_BACKEND" || pkgs_ok=0
		fi
	else
		if ! pkg_install_rollback_files "$ROLLBACK_PKG_BACKEND"; then
			pkgs_ok=0
		fi
		if [ -n "$ROLLBACK_PKG_APP" ]; then
			if ! pkg_install_rollback_files "$ROLLBACK_PKG_APP"; then
				pkgs_ok=0
			fi
		fi
		if [ -n "$ROLLBACK_PKG_I18N" ]; then
			pkg_install_rollback_files "$ROLLBACK_PKG_I18N" || true
		fi
	fi

	if [ -n "$ROLLBACK_OLD_VER" ]; then
		local cur_be_ver cur_app_ver
		cur_be_ver=$(pkg_installed_version "routex")
		if [ -z "$cur_be_ver" ] || [ "$cur_be_ver" != "$ROLLBACK_OLD_VER" ]; then
			warn "$(t 'Rollback verification failed: routex is still %s instead of %s' 'Проверка отката не пройдена: routex остался %s вместо %s' "${cur_be_ver:-missing}" "$ROLLBACK_OLD_VER")"
			pkgs_ok=0
		fi
		if [ -n "$ROLLBACK_PKG_APP" ]; then
			cur_app_ver=$(pkg_installed_version "luci-app-routex")
			if [ -z "$cur_app_ver" ] || [ "$cur_app_ver" != "$ROLLBACK_OLD_VER" ]; then
				warn "$(t 'Rollback verification failed: luci-app-routex is still %s instead of %s' 'Проверка отката не пройдена: luci-app-routex остался %s вместо %s' "${cur_app_ver:-missing}" "$ROLLBACK_OLD_VER")"
				pkgs_ok=0
			fi
		fi
	fi
	if [ "$pkgs_ok" = 1 ]; then
		ROLLBACK_PACKAGES_RESTORED=1
	else
		rb_ok=0
	fi

	local cfg_ok=1
	if [ "$preserve_user_config" = 1 ]; then
		log "info: Preserving user-modified /etc/config/routex during recovery retry"
	else
		if [ -n "$ROLLBACK_CFG_BACKUP" ] && [ -s "$ROLLBACK_CFG_BACKUP" ]; then
			if cp -f "$ROLLBACK_CFG_BACKUP" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
				chmod 0600 "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
			else
				cfg_ok=0
			fi
		fi
		if [ -n "$ROLLBACK_CORE_VARIANT" ] && [ -f "$ROLLBACK_CORE_VARIANT" ]; then
			mkdir -p "$ROUTEX_ROOT/etc/routex"
			cp -f "$ROLLBACK_CORE_VARIANT" "$ROUTEX_ROOT/etc/routex/sing-box-variant" 2>/dev/null || cfg_ok=0
		fi
		if [ -n "$ROLLBACK_CORE_VERSION" ] && [ -f "$ROLLBACK_CORE_VERSION" ]; then
			mkdir -p "$ROUTEX_ROOT/etc/routex"
			cp -f "$ROLLBACK_CORE_VERSION" "$ROUTEX_ROOT/etc/routex/sing-box-version" 2>/dev/null || cfg_ok=0
		fi
	fi
	if [ "$cfg_ok" = 1 ]; then
		ROLLBACK_CONFIG_RESTORED=1
	else
		rb_ok=0
	fi

	rm -f "$ROUTEX_ROOT/var/luci-indexcache"* "$ROUTEX_ROOT/tmp/luci-indexcache"*
	safe_rm_rf_under "$ROUTEX_ROOT/tmp/luci-modulecache" "$ROUTEX_ROOT/tmp" 2>/dev/null || true
	if [ -x "$ROUTEX_ROOT/etc/init.d/rpcd" ]; then
		"$ROUTEX_ROOT/etc/init.d/rpcd" reload >>"$LOG" 2>&1 || "$ROUTEX_ROOT/etc/init.d/rpcd" restart >>"$LOG" 2>&1 || true
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
		if [ "$was_enabled" = 1 ]; then
			"$ROUTEX_ROOT/etc/init.d/routex" enable >>"$LOG" 2>&1 || rb_ok=0
		else
			"$ROUTEX_ROOT/etc/init.d/routex" disable >>"$LOG" 2>&1 || true
		fi
		if [ "$was_running" = 1 ]; then
			svc_out=$(mktemp "${WORK:-/tmp}/routex-rb-svc.XXXXXX" 2>/dev/null || printf '%s/routex-rb-svc.%s' "${WORK:-/tmp}" "$$")
			if "$ROUTEX_ROOT/etc/init.d/routex" restart >"$svc_out" 2>&1; then
				cat "$svc_out" >>"$LOG" 2>/dev/null || true
				ROLLBACK_SERVICE_STARTED=1
				if verify_service_health; then
					ROLLBACK_HEALTH_CHECK=1
				else
					ROLLBACK_HEALTH_CHECK=0
					rb_ok=0
					classify_service_failure "$svc_out" "health_check"
				fi
			else
				cat "$svc_out" >>"$LOG" 2>/dev/null || true
				ROLLBACK_SERVICE_STARTED=0
				ROLLBACK_HEALTH_CHECK=0
				rb_ok=0
				classify_service_failure "$svc_out" "service_start"
			fi
		else
			"$ROUTEX_ROOT/etc/init.d/routex" stop >>"$LOG" 2>&1 || true
			ROLLBACK_SERVICE_STARTED=1
			ROLLBACK_HEALTH_CHECK=1
		fi
	else
		rb_ok=0
		ROLLBACK_FAILURE_CLASS="service_start"
		ROLLBACK_ROOT_CAUSE="/etc/init.d/routex is missing after rollback"
	fi

	if [ "$rb_ok" = 1 ]; then
		ROLLBACK_CONFIRMED=1
		if [ "${TRAFIRA_PRESENT:-0}" != 1 ]; then
			if ! clear_update_state; then
				ROLLBACK_CONFIRMED=0
			fi
		fi
		if [ "$ROLLBACK_CONFIRMED" = 1 ]; then
			info "$(t 'Rollback result: restored RouteX %s and verified previous state (packages_restored=%s config_restored=%s service_started=%s health_check=%s)' 'Результат отката: RouteX %s восстановлен, прежнее состояние подтверждено (packages_restored=%s config_restored=%s service_started=%s health_check=%s)' "$ROLLBACK_OLD_VER" "$ROLLBACK_PACKAGES_RESTORED" "$ROLLBACK_CONFIG_RESTORED" "$ROLLBACK_SERVICE_STARTED" "$ROLLBACK_HEALTH_CHECK")"
		else
			warn "$(t 'Rollback result: restored RouteX %s, but failed to clear update state directory' 'Результат отката: RouteX %s восстановлен, но не удалось очистить каталог состояния обновления' "$ROLLBACK_OLD_VER")"
		fi
	elif [ "$ROLLBACK_PACKAGES_RESTORED" = 1 ] && { [ "$ROLLBACK_SERVICE_STARTED" != 1 ] || [ "$ROLLBACK_HEALTH_CHECK" != 1 ]; }; then
		ROLLBACK_CONFIRMED=0
		if [ "$ROLLBACK_FAILURE_CLASS" = "config_validation" ]; then
			rb_final_phase="rollback_failed_config"
		else
			rb_final_phase="rollback_failed_service"
		fi
		save_rollback_diagnostics "$rb_final_phase" "$orig_reason" "$svc_out" || true
		if ! write_update_state "$rb_final_phase"; then
			warn "$(t 'Failed to persist %s state in update journal; preserving rollback materials' 'Не удалось записать этап %s в журнал состояния; материалы отката будут сохранены' "$rb_final_phase")"
		fi
		report_recoverable_rollback_state "$rb_final_phase" "$sdir"
	else
		ROLLBACK_CONFIRMED=0
		[ -n "$ROLLBACK_FAILURE_CLASS" ] || ROLLBACK_FAILURE_CLASS="package_restore"
		[ -n "$ROLLBACK_ROOT_CAUSE" ] || ROLLBACK_ROOT_CAUSE="Failed to restore RouteX $ROLLBACK_OLD_VER packages"
		save_rollback_diagnostics "rolling_back" "$orig_reason" "$svc_out" || true
		warn "$(t 'Rollback result: automatic rollback to RouteX %s encountered errors; rollback materials preserved; check %s' 'Результат отката: при автоматическом откате к RouteX %s возникли ошибки; материалы восстановления сохранены; проверьте %s' "$ROLLBACK_OLD_VER" "$LOG")"
	fi
	[ -z "$svc_out" ] || rm -f "$svc_out" 2>/dev/null || true
}

compute_sha256() {
	local file="$1"
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$file" | awk '{ print $1 }'
	elif command -v openssl >/dev/null 2>&1; then
		openssl dgst -sha256 "$file" | awk '{ print $NF }'
	else
		return 1
	fi
}

verify_checksum() {
	local file="$1" sums="$2" dsrc="${3:-$(source_display_name "${ACTIVE_SOURCE:-${RESOLVED_SOURCE:-unknown}}")}" name="${1##*/}" expected actual
	if [ "$ALLOW_UNVERIFIED" = 1 ]; then
		warn "$(t 'Skipping SHA256 verification for %s (--allow-unverified)' 'Пропуск проверки SHA256 для %s (--allow-unverified)' "$name")"
		return 0
	fi
	if [ -z "$sums" ] || [ ! -s "$sums" ]; then
		diag "$dsrc" "checksum" "$name" "error=missing_manifest"
		fail 1 "$(t 'SHA256SUMS manifest is missing or empty; refusing to install unverified %s' 'Файл SHA256SUMS отсутствует или пуст; установка непроверенного пакета %s отменена' "$name")" \
			"$(t 'Ensure the release publishes SHA256SUMS or pass --allow-unverified only if you accept the risk' 'Убедитесь, что релиз содержит SHA256SUMS, либо передайте --allow-unverified на свой риск')"
	fi
	expected=$(awk -v n="$name" '$2 == n || $2 == "*" n { print tolower($1); exit }' "$sums")
	if [ -z "$expected" ]; then
		diag "$dsrc" "checksum" "$name" "error=missing_entry"
		fail 1 "$(t 'No SHA256 entry found for %s in SHA256SUMS' 'В файле SHA256SUMS отсутствует запись для %s' "$name")"
	fi
	actual=$(compute_sha256 "$file" 2>/dev/null | tr 'A-F' 'a-f') || {
		diag "$dsrc" "checksum" "$name" "error=missing_sha256_tool"
		fail 1 "$(t 'Neither sha256sum nor openssl is available to verify %s' 'Не найдены sha256sum или openssl для проверки %s' "$name")"
	}
	if [ -z "$actual" ] || [ "$actual" != "$expected" ]; then
		diag "$dsrc" "checksum" "$name" "error=sha256_mismatch"
		fail 1 "$(t 'Checksum mismatch for %s' 'Не совпала контрольная сумма для %s' "$name")"
	fi
}

verify_service_health() {
	local attempt=0 running=0 active_engine=""

	while [ "$attempt" -lt 5 ]; do
		if "$ROUTEX_ROOT/etc/init.d/routex" status >>"$LOG" 2>&1; then
			running=1
			break
		fi
		attempt=$((attempt + 1))
		[ "$attempt" -lt 5 ] && sleep 1
	done

	if [ "$running" != 1 ]; then
		log "error: /etc/init.d/routex status reported not running after restart"
		return 1
	fi

	active_engine=$(uci -q get routex.settings.core_engine 2>/dev/null || true)
	[ -n "$active_engine" ] || active_engine="$CORE_ENGINE"
	if [ -s "$ROUTEX_ROOT/etc/sing-box/config.json" ]; then
		if [ "$active_engine" = "tachyon-core" ]; then
			if [ ! -x "$ROUTEX_ROOT/usr/bin/tachyon-core" ] && ! command -v tachyon-core >/dev/null 2>&1; then
				log "error: active engine tachyon-core binary missing after restart"
				return 1
			fi
		else
			if ! command -v sing-box >/dev/null 2>&1; then
				log "error: active engine sing-box binary missing after restart"
				return 1
			fi
		fi
	fi

	if [ -x "$ROUTEX_ROOT/usr/bin/routex" ] && command -v nft >/dev/null 2>&1; then
		if ! nft list table inet RouteXTable >>"$LOG" 2>&1; then
			log "error: nftables table inet RouteXTable is not applied after restart"
			return 1
		fi
	fi

	return 0
}

purge_routex_state() {
	local p
	if [ -L "$ROUTEX_ROOT/etc/config/routex" ] || [ -f "$ROUTEX_ROOT/etc/config/routex" ]; then
		rm -f -- "$ROUTEX_ROOT/etc/config/routex"
	elif [ -d "$ROUTEX_ROOT/etc/config/routex" ]; then
		safe_rm_rf_under "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/config" || true
	fi

	safe_rm_rf_under "$ROUTEX_ROOT/etc/routex" "$ROUTEX_ROOT/etc" || true
	safe_rm_rf_under "$ROUTEX_ROOT/var/run/routex" "$ROUTEX_ROOT/var/run" 1 || true
	safe_rm_rf_under "$ROUTEX_ROOT/tmp/run/routex" "$ROUTEX_ROOT/tmp/run" || true

	# Remove only RouteX-owned runtime paths and strictly scoped temp patterns under /tmp
	for p in \
		"$ROUTEX_ROOT/tmp/routex" \
		"$ROUTEX_ROOT/tmp/routex-bytecode" \
		"$ROUTEX_ROOT/tmp/routex-backup" \
		"$ROUTEX_ROOT/tmp/routex.latest-version.cache" \
		"$ROUTEX_ROOT/tmp/routex-doctor-report.txt" \
		"$ROUTEX_ROOT/tmp/routex-package-was-running" \
		"$ROUTEX_ROOT/tmp/routex-rule-cache."* \
		"$ROUTEX_ROOT/tmp/routex-updates."* \
		"$ROUTEX_ROOT/tmp/routex-updates-"* \
		"$ROUTEX_ROOT/tmp/routex-gaming-plan-"* \
		"$ROUTEX_ROOT/tmp/routex-explain."* \
		"$ROUTEX_ROOT/tmp/routex-route-dns."* \
		"$ROUTEX_ROOT/tmp/routex-section-nft."* \
		"$ROUTEX_ROOT/tmp/routex-ruleset-bootstrap."* \
		"$ROUTEX_ROOT/tmp/routex-ruleset-check."* \
		"$ROUTEX_ROOT/tmp/routex-ruleset-download."* \
		"$ROUTEX_ROOT/tmp/routex-"*.tmp; do
		[ -e "$p" ] || [ -L "$p" ] || continue
		safe_rm_rf_under "$p" "$ROUTEX_ROOT/tmp" || true
	done
}

do_uninstall() {
	step uninstall "$(t 'Removing RouteX packages' 'Удаление пакетов RouteX')"
	if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
		"$ROUTEX_ROOT/etc/init.d/routex" stop >>"$LOG" 2>&1 || true
		"$ROUTEX_ROOT/etc/init.d/routex" disable >>"$LOG" 2>&1 || true
	fi

	local pkg
	for pkg in $OUR_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			pkg_remove "$pkg" || warn "$(t 'Failed to remove %s' 'Не удалось удалить %s' "$pkg")"
		fi
	done

	if [ "$PURGE" = 1 ]; then
		purge_routex_state
		info "$(t 'RouteX configuration and state removed' 'Конфигурация и данные RouteX удалены')"
	fi

	rm -f "$ROUTEX_ROOT/var/luci-indexcache"* "$ROUTEX_ROOT/tmp/luci-indexcache"*
	safe_rm_rf_under "$ROUTEX_ROOT/tmp/luci-modulecache" "$ROUTEX_ROOT/tmp" 2>/dev/null || true
	[ ! -x "$ROUTEX_ROOT/etc/init.d/rpcd" ] || "$ROUTEX_ROOT/etc/init.d/rpcd" reload >>"$LOG" 2>&1 || true

	info "$(t 'RouteX has been uninstalled' 'RouteX удалён')"
}

select_core_engine() {
	local current_engine="" default_choice="1" answer=""

	if [ -n "$CORE_ENGINE" ]; then
		case "$CORE_ENGINE" in
		sing-box | singbox)
			CORE_ENGINE="sing-box"
			CORE_ENGINE_EXPLICIT=1
			;;
		tachyon-core | tachyon)
			CORE_ENGINE="tachyon-core"
			CORE_ENGINE_EXPLICIT=1
			;;
		*)
			fail 2 "$(t 'Invalid core engine: %s (expected sing-box or tachyon-core)' 'Недопустимое ядро: %s (ожидается sing-box или tachyon-core)' "$CORE_ENGINE")"
			;;
		esac
		return 0
	fi

	current_engine=$(uci -q get routex.settings.core_engine 2>/dev/null || true)
	if [ -z "$current_engine" ] && [ -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" ]; then
		if [ "$(cat "$ROUTEX_ROOT/etc/routex/sing-box-variant" 2>/dev/null || true)" = "tachyon-core" ]; then
			current_engine="tachyon-core"
		else
			current_engine="sing-box"
		fi
	fi
	[ -n "$current_engine" ] || current_engine="sing-box"
	if [ "$current_engine" = "tachyon-core" ]; then
		default_choice="2"
	fi

	if [ -t 0 ] && [ -t 1 ]; then
		printf '%s%s%s\n' "$C_BOLD" "$(t 'Select routing core engine:' 'Выберите ядро маршрутизации:')" "$C_OFF"
		printf '  1) sing-box (%s)\n' "$(t 'standard OpenWrt core' 'стандартное ядро OpenWrt')"
		printf '  2) tachyon-core (%s)\n' "$(t 'Dushnilin/tachyon-core: XHTTP, Tailscale' 'Dushnilin/tachyon-core: XHTTP и Tailscale')"
		printf '%s [%s]: ' "$(t 'Your choice' 'Ваш выбор')" "$default_choice"
		if read -r answer; then
			case "${answer:-$default_choice}" in
			2 | tachyon | tachyon-core)
				CORE_ENGINE="tachyon-core"
				CORE_ENGINE_EXPLICIT=1
				;;
			1 | sing-box | singbox | '')
				CORE_ENGINE="sing-box"
				CORE_ENGINE_EXPLICIT=1
				;;
			*)
				warn "$(t 'Unknown choice, using %s' 'Неверный выбор, используется %s' "$current_engine")"
				CORE_ENGINE="$current_engine"
				;;
			esac
		else
			CORE_ENGINE="$current_engine"
		fi
	elif [ -r /dev/tty ] && [ -t 1 ]; then
		printf '%s%s%s\n' "$C_BOLD" "$(t 'Select routing core engine:' 'Выберите ядро маршрутизации:')" "$C_OFF"
		printf '  1) sing-box (%s)\n' "$(t 'standard OpenWrt core' 'стандартное ядро OpenWrt')"
		printf '  2) tachyon-core (%s)\n' "$(t 'Dushnilin/tachyon-core: XHTTP, Tailscale' 'Dushnilin/tachyon-core: XHTTP и Tailscale')"
		printf '%s [%s]: ' "$(t 'Your choice' 'Ваш выбор')" "$default_choice"
		if read -r answer </dev/tty; then
			case "${answer:-$default_choice}" in
			2 | tachyon | tachyon-core)
				CORE_ENGINE="tachyon-core"
				CORE_ENGINE_EXPLICIT=1
				;;
			1 | sing-box | singbox | '')
				CORE_ENGINE="sing-box"
				CORE_ENGINE_EXPLICIT=1
				;;
			*)
				warn "$(t 'Unknown choice, using %s' 'Неверный выбор, используется %s' "$current_engine")"
				CORE_ENGINE="$current_engine"
				;;
			esac
		else
			CORE_ENGINE="$current_engine"
		fi
	else
		CORE_ENGINE="$current_engine"
	fi
}

verify_core_candidate_config() {
	local bin="$1" cfg="" min_cfg=""
	for cfg in "$ROUTEX_ROOT/var/run/routex/sing-box.json" "$ROUTEX_ROOT/etc/routex/sing-box.json" "$ROUTEX_ROOT/etc/sing-box/config.json"; do
		if [ -s "$cfg" ]; then
			if ! "$bin" check -c "$cfg" >>"$LOG" 2>&1; then
				warn "$(t 'Core candidate %s failed configuration check against %s' 'Кандидат ядра %s не прошёл проверку с действующей конфигурацией %s' "$bin" "$cfg")"
				return 1
			fi
			return 0
		fi
	done
	warn "$(t 'No rendered core config file found; running candidate check against minimal config' 'Файл конфигурации ядра не найден; выполняется проверка кандидата на минимальном конфиге')"
	min_cfg="$WORK/min-core-check.json"
	printf '{}\n' >"$min_cfg"
	if ! "$bin" check -c "$min_cfg" >>"$LOG" 2>&1; then
		warn "$(t 'Core candidate %s failed minimal config check; keeping current core' 'Кандидат ядра %s не прошёл проверку минимального конфига; сохраняется текущее ядро' "$bin")"
		return 1
	fi
	return 0
}

backup_pkg_db() {
	local dst="$1" src="" bak="" tmp="" world_src="" world_bak="" world_tmp=""
	[ -n "$dst" ] && mkdir -p "$dst" 2>/dev/null || return 1
	if [ "$PM" = "apk" ]; then
		src="$ROUTEX_ROOT/lib/apk/db/installed"
		bak="$dst/apk.installed.bak"
	elif [ "$PM" = "opkg" ]; then
		src="$ROUTEX_ROOT/usr/lib/opkg/status"
		bak="$dst/opkg.status.bak"
	else
		return 0
	fi
	if [ -f "$src" ]; then
		[ -r "$src" ] || return 1
		tmp="${bak}.tmp.$$"
		if ! cp -f "$src" "$tmp" 2>/dev/null || ! mv -f "$tmp" "$bak" 2>/dev/null; then
			rm -f "$tmp" 2>/dev/null || true
			return 1
		fi
		if [ -s "$src" ] && [ ! -s "$bak" ]; then
			rm -f "$bak" 2>/dev/null || true
			return 1
		fi
	fi
	if [ "$PM" = "apk" ]; then
		world_src="$ROUTEX_ROOT/etc/apk/world"
		world_bak="$dst/apk.world.bak"
		if [ -f "$world_src" ]; then
			[ -r "$world_src" ] || return 1
			world_tmp="${world_bak}.tmp.$$"
			if ! cp -f "$world_src" "$world_tmp" 2>/dev/null || ! mv -f "$world_tmp" "$world_bak" 2>/dev/null; then
				rm -f "$world_tmp" 2>/dev/null || true
				return 1
			fi
			if [ -s "$world_src" ] && [ ! -s "$world_bak" ]; then
				rm -f "$world_bak" 2>/dev/null || true
				return 1
			fi
		fi
	fi
	return 0
}

prepare_apk_world_merge() {
	local dst="$1" out_tmp="$2"
	shift 2
	local pkgs="$*" cur="$ROUTEX_ROOT/etc/apk/world" bak="$dst/apk.world.bak" cur_input="/dev/null"
	[ "$PM" = "apk" ] || return 0
	[ -r "$bak" ] && [ -s "$bak" ] || return 1
	if [ -f "$cur" ] && [ ! -r "$cur" ]; then
		return 1
	fi
	mkdir -p "${cur%/*}" 2>/dev/null || return 1
	[ -s "$cur" ] && cur_input="$cur"
	if ! awk -v pkgs="$pkgs" '
		BEGIN {
			n = split(pkgs, arr, " ")
			for (i = 1; i <= n; i++) {
				if (arr[i] != "") target[arr[i]] = 1
			}
		}
		function world_pkg(line,    name) {
			name = line
			sub(/[=<>~].*/, "", name)
			return name
		}
		NR == FNR {
			p = world_pkg($0)
			if (p != "" && (p in target)) bak_line[p] = $0
			next
		}
		{
			p = world_pkg($0)
			if (p != "" && (p in target)) next
			print $0
		}
		END {
			for (i = 1; i <= n; i++) {
				p = arr[i]
				if (p != "" && (p in bak_line)) print bak_line[p]
			}
		}
	' "$bak" "$cur_input" >"$out_tmp" 2>/dev/null; then
		rm -f "$out_tmp" 2>/dev/null || true
		return 1
	fi
	return 0
}

restore_apk_world_exact() {
	local dst="$1"
	shift
	local cur="$ROUTEX_ROOT/etc/apk/world" tmp="${ROUTEX_ROOT}/etc/apk/world.routex-restore.$$"
	[ "$PM" = "apk" ] || return 0
	if ! prepare_apk_world_merge "$dst" "$tmp" "$@"; then
		rm -f "$tmp" 2>/dev/null || true
		return 1
	fi
	if [ -f "$cur" ] && cmp -s "$tmp" "$cur" 2>/dev/null; then
		rm -f "$tmp" 2>/dev/null || true
		return 0
	fi
	if ! mv -f "$tmp" "$cur" 2>/dev/null; then
		rm -f "$tmp" 2>/dev/null || true
		return 1
	fi
	return 0
}

restore_pkg_db_exact() {
	local match_mode="all"
	case "${1:-}" in
	--any)
		match_mode="any"
		shift
		;;
	--all)
		match_mode="all"
		shift
		;;
	esac
	local dst="$1"
	shift
	local pkgs="$*" cur="" bak="" tmp="" prev_cur="" cur_input=""
	local need_cur_commit=0 has_world=0 world_cur="" world_tmp="" need_world_commit=0
	if [ "$PM" = "apk" ]; then
		cur="$ROUTEX_ROOT/lib/apk/db/installed"
		bak="$dst/apk.installed.bak"
		world_cur="$ROUTEX_ROOT/etc/apk/world"
		if [ -f "$dst/apk.world.bak" ] || [ -f "$world_cur" ]; then
			has_world=1
		fi
	elif [ "$PM" = "opkg" ]; then
		cur="$ROUTEX_ROOT/usr/lib/opkg/status"
		bak="$dst/opkg.status.bak"
	else
		return 0
	fi
	[ -r "$bak" ] && [ -s "$bak" ] || return 1
	if [ -f "$cur" ] && [ ! -r "$cur" ]; then
		return 1
	fi
	mkdir -p "${cur%/*}" 2>/dev/null || return 1
	tmp="${cur}.routex-restore.$$"
	if [ -z "$pkgs" ]; then
		if ! cp -f "$bak" "$tmp" 2>/dev/null; then
			rm -f "$tmp" 2>/dev/null || true
			return 1
		fi
	else
		cur_input="/dev/null"
		[ -s "$cur" ] && cur_input="$cur"
		if ! awk -v pm="$PM" -v pkgs="$pkgs" -v mode="$match_mode" '
			BEGIN {
				RS = ""
				ORS = "\n\n"
				n = split(pkgs, arr, " ")
				need_count = 0
				for (i = 1; i <= n; i++) {
					if (arr[i] != "" && !(arr[i] in target)) {
						target[arr[i]] = 1
						need_count++
					}
				}
				found_count = 0
			}
			function stanza_pkg(rec,    lines, m, j, line) {
				m = split(rec, lines, "\n")
				for (j = 1; j <= m; j++) {
					line = lines[j]
					if (pm == "apk" && substr(line, 1, 2) == "P:") return substr(line, 3)
					if (pm == "opkg" && substr(line, 1, 9) == "Package: ") return substr(line, 10)
				}
				return ""
			}
			NR == FNR {
				p = stanza_pkg($0)
				if (p != "" && (p in target)) {
					if (!(p in bak_rec)) found_count++
					bak_rec[p] = $0
				}
				next
			}
			{
				p = stanza_pkg($0)
				if (p != "" && (p in target)) next
				print $0
			}
			END {
				if (mode == "any") {
					if (found_count == 0) exit 2
				} else {
					if (need_count == 0 || found_count < need_count) exit 2
				}
				for (i = 1; i <= n; i++) {
					p = arr[i]
					if (p != "" && (p in bak_rec) && !(p in printed)) {
						print bak_rec[p]
						printed[p] = 1
					}
				}
			}
		' "$bak" "$cur_input" >"$tmp" 2>/dev/null; then
			rm -f "$tmp" 2>/dev/null || true
			return 1
		fi
	fi
	if [ ! -s "$tmp" ]; then
		rm -f "$tmp" 2>/dev/null || true
		return 1
	fi
	if [ ! -f "$cur" ] || ! cmp -s "$tmp" "$cur" 2>/dev/null; then
		need_cur_commit=1
	fi

	# Prepare and validate apk world BEFORE committing installed
	if [ "$has_world" = 1 ]; then
		world_tmp="${world_cur}.routex-restore.$$"
		# shellcheck disable=SC2086
		if ! prepare_apk_world_merge "$dst" "$world_tmp" $pkgs; then
			rm -f "$tmp" "$world_tmp" 2>/dev/null || true
			return 1
		fi
		if [ ! -f "$world_cur" ] || ! cmp -s "$world_tmp" "$world_cur" 2>/dev/null; then
			need_world_commit=1
		fi
	fi

	if [ "$need_cur_commit" = 0 ] && [ "$need_world_commit" = 0 ]; then
		rm -f "$tmp" "$world_tmp" 2>/dev/null || true
		return 0
	fi

	if [ "$need_cur_commit" = 1 ]; then
		if [ "$need_world_commit" = 1 ] && [ -f "$cur" ]; then
			prev_cur="${cur}.routex-prev.$$"
			if ! cp -f "$cur" "$prev_cur" 2>/dev/null; then
				rm -f "$tmp" "$world_tmp" "$prev_cur" 2>/dev/null || true
				return 1
			fi
		fi
		if ! mv -f "$tmp" "$cur" 2>/dev/null; then
			rm -f "$tmp" "$world_tmp" "$prev_cur" 2>/dev/null || true
			return 1
		fi
	else
		rm -f "$tmp" 2>/dev/null || true
	fi

	if [ "$need_world_commit" = 1 ]; then
		if ! mv -f "$world_tmp" "$world_cur" 2>/dev/null; then
			rm -f "$world_tmp" 2>/dev/null || true
			if [ "$need_cur_commit" = 1 ]; then
				if [ -n "$prev_cur" ] && [ -f "$prev_cur" ]; then
					mv -f "$prev_cur" "$cur" 2>/dev/null || cp -f "$prev_cur" "$cur" 2>/dev/null || true
				else
					rm -f "$cur" 2>/dev/null || true
				fi
			fi
			rm -f "$prev_cur" 2>/dev/null || true
			return 1
		fi
	else
		rm -f "$world_tmp" 2>/dev/null || true
	fi

	rm -f "$prev_cur" 2>/dev/null || true
	return 0
}

apply_preflight_pinned_tachyon_core() {
	local actual_sha="" installed_sha="" target_bin="$ROUTEX_ROOT/usr/bin/tachyon-core"
	local new_ver="" sb_pkg=""

	if [ -z "$PREFLIGHT_CORE_SOURCE" ] || [ -z "$PREFLIGHT_CORE_BIN" ] || [ -z "$PREFLIGHT_CORE_SHA256" ]; then
		warn "$(t 'Pre-flight pinned tachyon-core state is missing; refusing to re-resolve release during migration' 'Отсутствует зафиксированное состояние tachyon-core после предварительной проверки; повторное разрешение релиза при миграции запрещено')"
		return 1
	fi
	if [ ! -x "$PREFLIGHT_CORE_BIN" ]; then
		warn "$(t 'Pre-flight verified tachyon-core binary is no longer executable' 'Проверенный бинарник tachyon-core больше не доступен для запуска')"
		return 1
	fi

	actual_sha=$(compute_sha256 "$PREFLIGHT_CORE_BIN" 2>/dev/null | tr 'A-F' 'a-f' || true)
	if [ -z "$actual_sha" ] || [ "$actual_sha" != "$PREFLIGHT_CORE_SHA256" ]; then
		warn "$(t 'Pre-flight verified tachyon-core binary SHA-256 changed before installation; aborting' 'SHA-256 проверенного бинарника tachyon-core изменился до установки; установка отменена')"
		return 1
	fi

	step core "$(t 'Applying pre-flight verified Tachyon Core binary (no release re-resolution)' 'Применение проверенного бинарника Tachyon Core (без повторного разрешения релиза)')"

	if [ "$PREFLIGHT_CORE_SOURCE" = "installed" ]; then
		for sb_pkg in sing-box-forkop sing-box-extended sing-box-tiny sing-box; do
			if [ -n "$(pkg_installed_version "$sb_pkg")" ]; then
				pkg_remove "$sb_pkg" >>"$LOG" 2>&1 || true
			fi
		done
		rm -f "$ROUTEX_ROOT/usr/bin/sing-box" "$ROUTEX_ROOT/usr/lib/libcronet.so"
		target_bin="$PREFLIGHT_CORE_BIN"
		info "$(t 'Reusing pre-flight verified installed tachyon-core binary' 'Используется проверенный установленный бинарник tachyon-core')"
	elif [ "$PREFLIGHT_CORE_SOURCE" = "staged" ]; then
		for sb_pkg in sing-box-forkop sing-box-extended sing-box-tiny sing-box; do
			if [ -n "$(pkg_installed_version "$sb_pkg")" ]; then
				pkg_remove "$sb_pkg" >>"$LOG" 2>&1 || true
			fi
		done
		rm -f "$ROUTEX_ROOT/usr/bin/sing-box" "$ROUTEX_ROOT/usr/lib/libcronet.so"

		if [ -n "$PREFLIGHT_CORE_PKG_FILE" ] && [ -s "$PREFLIGHT_CORE_PKG_FILE" ]; then
			if ! pkg_install_files 1 "$PREFLIGHT_CORE_PKG_FILE"; then
				warn "$(t 'Failed to install pre-flight verified tachyon-core package' 'Не удалось установить проверенный пакет tachyon-core')"
				return 1
			fi
		else
			mkdir -p "$ROUTEX_ROOT/usr/bin"
			if ! cp -f "$PREFLIGHT_CORE_BIN" "$target_bin" || ! chmod 0755 "$target_bin"; then
				warn "$(t 'Failed to install pre-flight verified /usr/bin/tachyon-core' 'Не удалось установить проверенный /usr/bin/tachyon-core')"
				return 1
			fi
		fi

		installed_sha=$(compute_sha256 "$target_bin" 2>/dev/null | tr 'A-F' 'a-f' || true)
		if [ -z "$installed_sha" ] || [ "$installed_sha" != "$PREFLIGHT_CORE_SHA256" ]; then
			warn "$(t 'Installed tachyon-core SHA-256 does not match pre-flight verified binary; aborting' 'SHA-256 установленного tachyon-core не совпадает с проверенным бинарником; установка отменена')"
			return 1
		fi
	else
		return 1
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/tachyon-core" ]; then
		"$ROUTEX_ROOT/etc/init.d/tachyon-core" stop >>"$LOG" 2>&1 || true
		"$ROUTEX_ROOT/etc/init.d/tachyon-core" disable >>"$LOG" 2>&1 || true
	fi

	new_ver=$("$target_bin" version 2>/dev/null | head -n 1 | awk '{print $NF}')
	[ -n "$new_ver" ] || new_ver="unknown"

	mkdir -p "$ROUTEX_ROOT/etc/routex"
	[ ! -s "$ROUTEX_ROOT/etc/config/routex" ] || cp -f "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/routex/core-migration.uci" 2>/dev/null || true

	printf 'tachyon-core\n' >"$ROUTEX_ROOT/etc/routex/sing-box-variant"
	printf '%s\n' "$new_ver" >"$ROUTEX_ROOT/etc/routex/sing-box-version"
	if uci -q get routex.settings >/dev/null 2>&1; then
		uci set routex.settings.core_engine='tachyon-core'
		uci -q delete routex.settings.sing_box_pinned_version || true
		uci -q delete routex.settings.sing_box_pinned_variant || true
		uci commit routex
	fi
	if [ -f "$ROUTEX_ROOT/usr/lib/routex/singbox/runtime.uc" ]; then
		ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$ROUTEX_ROOT/usr/lib/routex/singbox/runtime.uc" configure-service >>"$LOG" 2>&1 || true
		ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$ROUTEX_ROOT/usr/lib/routex/singbox/runtime.uc" prepare-service-disabled >>"$LOG" 2>&1 || true
	fi
	rm -f "$ROUTEX_ROOT/tmp/routex.latest-version.cache" "$ROUTEX_ROOT/tmp/routex/system-info.json" "$ROUTEX_ROOT/var/run/routex/system-info.json" "$ROUTEX_ROOT/var/run/routex/ui-state/"* "$ROUTEX_ROOT/tmp/run/routex/ui-state/"* "$ROUTEX_ROOT/tmp/routex-bytecode/"* 2>/dev/null || true
	info "$(t 'Tachyon Core %s configured as active engine (verified SHA-256: %s)' 'Tachyon Core %s выбран активным ядром (проверенный SHA-256: %s)' "$new_ver" "$PREFLIGHT_CORE_SHA256")"
	return 0
}

install_tachyon_core_binary() {
	if [ "$FORKOP_PRESENT" = 1 ]; then
		apply_preflight_pinned_tachyon_core
		return $?
	fi
	local releases_json="$WORK/tachyon-core-releases.json"
	local release_json="$WORK/tachyon-core-release.json"
	local updater="$ROUTEX_ROOT/usr/lib/routex/components/updater.uc"
	local arch="" distrib_arch="" arch_suffix="" tag="" url="" file="" name=""
	local current_ver="" new_ver="" tmp_extract="" bin_found=""

	step core "$(t 'Installing Tachyon Core (Dushnilin/tachyon-core)' 'Установка Tachyon Core (Dushnilin/tachyon-core)')"

	[ -f "$updater" ] || {
		warn "$(t 'RouteX updater library not found; cannot install tachyon-core automatically' 'Библиотека RouteX updater не найдена; автоматическая установка tachyon-core невозможна')"
		return 1
	}

	arch=$(uname -m)
	distrib_arch=$(sed -n "s/^DISTRIB_ARCH=['\"]\([^'\"]*\)['\"].*/\1/p" "$ROUTEX_ROOT/etc/openwrt_release" 2>/dev/null | head -n 1)
	arch_suffix=$(ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$updater" tachyon-core-arch-suffix "$arch" "$distrib_arch" 2>/dev/null || true)
	if [ -z "$arch_suffix" ]; then
		warn "$(t 'Unsupported architecture for tachyon-core: %s (%s)' 'Неподдерживаемая архитектура для tachyon-core: %s (%s)' "$arch" "$distrib_arch")"
		return 1
	fi

	if download_retry "$API_URL/repos/$TACHYON_CORE_REPO/releases?per_page=10" "$releases_json"; then
		tag=$(ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$updater" tachyon-core-release-tag <"$releases_json" 2>/dev/null || true)
	fi
	if [ -z "$tag" ] && command -v curl >/dev/null 2>&1; then
		local eff_url=""
		eff_url=$(curl --connect-timeout 5 -m 15 -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$TACHYON_CORE_REPO/releases/latest" 2>/dev/null || true)
		case "$eff_url" in
		*/releases/tag/*) tag=${eff_url##*/releases/tag/} ;;
		esac
	fi
	[ -n "$tag" ] || {
		warn "$(t 'Could not find a stable Tachyon Core release' 'Не найден стабильный релиз Tachyon Core')"
		return 1
	}

	if command -v tachyon-core >/dev/null 2>&1; then
		current_ver=$(tachyon-core version 2>/dev/null | head -n 1 | awk '{print $NF}')
	fi

	if [ -n "$current_ver" ] && [ "$current_ver" = "${tag#v}" ]; then
		info "$(t 'Tachyon Core %s is already installed' 'Tachyon Core %s уже установлен' "$current_ver")"
	else
		if [ -s "$releases_json" ]; then
			ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$updater" release-by-tag "$tag" <"$releases_json" >"$release_json" 2>/dev/null || true
			url=$(ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$updater" tachyon-core-asset-url "$arch_suffix" "$EXT" <"$release_json" 2>/dev/null || true)
		fi
		if [ -z "$url" ]; then
			local base_arch=${arch_suffix%-musl}
			url="https://github.com/$TACHYON_CORE_REPO/releases/download/$tag/tachyon-core-$base_arch-$tag.$EXT"
		fi

		name=${url##*/}
		file="$WORK/$name"
		download_retry "$url" "$file" || {
			warn "$(t 'Failed to download %s' 'Не удалось скачать %s' "$name")"
			return 1
		}

		# Verify SHA256 digest BEFORE removing sing-box or extracting/installing (covers .tar.gz, .ipk, .apk)
		local tc_digest="" tc_expected="" tc_actual="" tc_allow_untrusted=0
		if [ -s "$release_json" ]; then
			tc_expected=$(ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$updater" release-asset-digest-by-url "$url" <"$release_json" 2>/dev/null || true)
			if [ -z "$tc_expected" ] && command -v jsonfilter >/dev/null 2>&1; then
				tc_digest=$(jsonfilter -i "$release_json" -e "@.assets[@.name=\"$name\"].digest" 2>/dev/null || true)
				case "$tc_digest" in
				sha256:*)
					tc_expected=$(printf '%s' "${tc_digest#sha256:}" | tr 'A-F' 'a-f')
					;;
				esac
			fi
		fi
		if [ -n "$tc_expected" ] && ! printf '%s\n' "$tc_expected" | grep -Eq '^[0-9a-f]{64}$'; then
			tc_expected=""
		fi
		if [ -z "$tc_expected" ]; then
			tc_expected=$(tachyon_release_manifest_digest "$ROUTEX_ROOT/usr/lib/routex" "$url" || true)
		fi
		if [ -n "$tc_expected" ]; then
			tc_actual=$(compute_sha256 "$file" 2>/dev/null | tr 'A-F' 'a-f' || true)
			if [ -z "$tc_actual" ] || [ "$tc_actual" != "$tc_expected" ]; then
				rm -f -- "$file" 2>/dev/null || true
				warn "$(t 'Checksum mismatch for %s' 'Не совпала контрольная сумма для %s' "$name")"
				return 1
			fi
			tc_allow_untrusted=1
		else
			if [ "$ALLOW_UNVERIFIED" != 1 ]; then
				rm -f -- "$file" 2>/dev/null || true
				warn "$(t 'No SHA256 digest available for %s; refusing to install unverified package' 'Отсутствует SHA256-хеш для %s; установка непроверенного пакета отменена' "$name")"
				return 1
			fi
			tc_allow_untrusted=1
		fi

		# Pre-extract .tar.gz and verify binary exists and executes BEFORE removing sing-box
		if [ "${name%.tar.gz}" != "$name" ]; then
			tmp_extract="$WORK/tachyon-extract"
			safe_rm_rf_under "$tmp_extract" "$WORK" || return 1
			mkdir -p "$tmp_extract"
			tar -xzf "$file" -C "$tmp_extract" >>"$LOG" 2>&1 || {
				warn "$(t 'Failed to extract %s' 'Не удалось распаковать %s' "$name")"
				return 1
			}
			bin_found=$(find "$tmp_extract" -type f -name 'tachyon-core' 2>/dev/null | head -n 1)
			[ -n "$bin_found" ] || {
				warn "$(t 'tachyon-core binary not found in archive' 'Бинарный файл tachyon-core не найден в архиве')"
				return 1
			}
			chmod 0755 "$bin_found" 2>/dev/null || true
			if ! "$bin_found" version >>"$LOG" 2>&1; then
				warn "$(t 'tachyon-core candidate binary failed execution check (wrong arch or corrupted)' 'Кандидат tachyon-core не прошёл проверку запуска (неверная архитектура или повреждён)')"
				return 1
			fi
			if ! verify_core_candidate_config "$bin_found"; then
				return 1
			fi
		fi

		local core_bak="$WORK/core-backup"
		local had_sb_bin=0 had_sb_init=0 had_cronet=0 had_cfg=0 had_var=0 had_ver=0 prev_sb_pkg="" prev_sb_sha="" stopped_for_switch=0
		safe_rm_rf_under "$core_bak" "$WORK" || return 1
		mkdir -p "$core_bak" "$ROUTEX_ROOT/etc/routex"
		if ! backup_pkg_db "$core_bak"; then
			warn "$(t 'Failed to back up package database before Tachyon Core switch' 'Не удалось сохранить базу пакетов перед переключением на Tachyon Core')"
			return 1
		fi
		if [ "$PM" = "opkg" ]; then
			mkdir -p "$core_bak/opkg-info"
			cp -a "$ROUTEX_ROOT/usr/lib/opkg/info/sing-box"* "$core_bak/opkg-info/" 2>/dev/null || true
		fi
		if [ -f "$ROUTEX_ROOT/usr/bin/sing-box" ]; then
			prev_sb_sha=$(compute_sha256 "$ROUTEX_ROOT/usr/bin/sing-box" 2>/dev/null || true)
			cp -f "$ROUTEX_ROOT/usr/bin/sing-box" "$core_bak/sing-box" 2>/dev/null && had_sb_bin=1
		fi
		if [ -f "$ROUTEX_ROOT/etc/init.d/sing-box" ]; then
			cp -p "$ROUTEX_ROOT/etc/init.d/sing-box" "$core_bak/sing-box.init" 2>/dev/null && had_sb_init=1
		fi
		if [ -f "$ROUTEX_ROOT/usr/lib/libcronet.so" ]; then
			cp -f "$ROUTEX_ROOT/usr/lib/libcronet.so" "$core_bak/libcronet.so" 2>/dev/null && had_cronet=1
		fi
		if [ -s "$ROUTEX_ROOT/etc/config/routex" ]; then
			cp -f "$ROUTEX_ROOT/etc/config/routex" "$core_bak/routex.config" 2>/dev/null && had_cfg=1
			cp -f "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/routex/core-migration.uci" 2>/dev/null || true
		fi
		if [ -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" ]; then
			cp -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" "$core_bak/sing-box-variant" 2>/dev/null && had_var=1
		fi
		if [ -f "$ROUTEX_ROOT/etc/routex/sing-box-version" ]; then
			cp -f "$ROUTEX_ROOT/etc/routex/sing-box-version" "$core_bak/sing-box-version" 2>/dev/null && had_ver=1
		fi

		if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ] && "$ROUTEX_ROOT/etc/init.d/routex" status >>"$LOG" 2>&1; then
			"$ROUTEX_ROOT/etc/init.d/routex" stop >>"$LOG" 2>&1 || true
			stopped_for_switch=1
		fi

		if command -v sing-box >/dev/null 2>&1 || [ -f "$ROUTEX_ROOT/usr/bin/sing-box" ] || [ -n "$(pkg_installed_version sing-box)" ] || [ -n "$(pkg_installed_version sing-box-tiny)" ] || [ -n "$(pkg_installed_version sing-box-extended)" ] || [ -n "$(pkg_installed_version sing-box-forkop)" ]; then
			local sb_pkg
			for sb_pkg in sing-box-forkop sing-box-extended sing-box-tiny sing-box; do
				if [ -n "$(pkg_installed_version "$sb_pkg")" ]; then
					prev_sb_pkg="$sb_pkg"
					pkg_remove "$sb_pkg" >>"$LOG" 2>&1 || true
				fi
			done
			rm -f "$ROUTEX_ROOT/usr/bin/sing-box" "$ROUTEX_ROOT/usr/lib/libcronet.so"
		fi

		local tc_install_ok=1
		case "$name" in
		*.tar.gz)
			mkdir -p "$ROUTEX_ROOT/usr/bin"
			if ! cp "$bin_found" "$ROUTEX_ROOT/usr/bin/tachyon-core" || ! chmod 0755 "$ROUTEX_ROOT/usr/bin/tachyon-core"; then
				warn "$(t 'Failed to install /usr/bin/tachyon-core' 'Не удалось установить /usr/bin/tachyon-core')"
				tc_install_ok=0
			fi
			;;
		*)
			if ! pkg_install_files "$tc_allow_untrusted" "$file"; then
				warn "$(t 'Failed to install %s' 'Не удалось установить %s' "$name")"
				tc_install_ok=0
			fi
			;;
		esac

		if [ "$tc_install_ok" = 1 ]; then
			local tc_bin="$ROUTEX_ROOT/usr/bin/tachyon-core"
			if [ ! -x "$tc_bin" ] || ! "$tc_bin" version >>"$LOG" 2>&1 || ! verify_core_candidate_config "$tc_bin"; then
				warn "$(t 'Installed tachyon-core failed post-install verification' 'Установленный tachyon-core не прошёл проверку после установки')"
				pkg_remove tachyon-core >>"$LOG" 2>&1 || true
				tc_install_ok=0
			fi
		fi

		if [ "$tc_install_ok" = 0 ]; then
			warn "$(t 'Restoring previous sing-box core after failed Tachyon Core switch' 'Восстановление прежнего ядра sing-box после сбоя переключения на Tachyon Core')"
			rm -f "$ROUTEX_ROOT/usr/bin/tachyon-core"
			if [ "$PM" = "opkg" ] && [ -d "$core_bak/opkg-info" ]; then
				cp -a "$core_bak/opkg-info/." "$ROUTEX_ROOT/usr/lib/opkg/info/" 2>/dev/null || true
			fi
			if [ -n "$prev_sb_pkg" ]; then
				if ! restore_pkg_db_exact "$core_bak" "$prev_sb_pkg"; then
					warn "$(t 'Failed to restore package database entry for %s; preserving backup' 'Не удалось восстановить запись базы пакетов для %s; резервная копия сохранена' "$prev_sb_pkg")"
					cp -a "$core_bak" "$ROUTEX_ROOT/etc/routex/core-rollback-failed" 2>/dev/null || true
				fi
			fi
			if [ "$had_sb_bin" = 1 ]; then
				mkdir -p "$ROUTEX_ROOT/usr/bin"
				cp -f "$core_bak/sing-box" "$ROUTEX_ROOT/usr/bin/sing-box" && chmod 0755 "$ROUTEX_ROOT/usr/bin/sing-box"
				if [ -n "$prev_sb_sha" ]; then
					[ "$(compute_sha256 "$ROUTEX_ROOT/usr/bin/sing-box" 2>/dev/null || true)" = "$prev_sb_sha" ] ||
						warn "$(t 'Restored sing-box binary checksum mismatch' 'Не совпала контрольная сумма восстановленного бинарника sing-box')"
				fi
			fi
			if [ "$had_sb_init" = 1 ]; then
				mkdir -p "$ROUTEX_ROOT/etc/init.d"
				cp -f "$core_bak/sing-box.init" "$ROUTEX_ROOT/etc/init.d/sing-box" && chmod 0755 "$ROUTEX_ROOT/etc/init.d/sing-box"
			fi
			if [ "$had_cronet" = 1 ]; then
				mkdir -p "$ROUTEX_ROOT/usr/lib"
				cp -f "$core_bak/libcronet.so" "$ROUTEX_ROOT/usr/lib/libcronet.so"
			fi
			if [ "$had_cfg" = 1 ]; then
				if cp -f "$core_bak/routex.config" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
					chmod 0600 "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
				else
					warn "$(t 'Failed to restore /etc/config/routex during core rollback' 'Не удалось восстановить /etc/config/routex при откате ядра')"
				fi
			fi
			if [ "$had_var" = 1 ]; then
				cp -f "$core_bak/sing-box-variant" "$ROUTEX_ROOT/etc/routex/sing-box-variant" 2>/dev/null ||
					warn "$(t 'Failed to restore sing-box-variant during core rollback' 'Не удалось восстановить sing-box-variant при откате ядра')"
			fi
			if [ "$had_ver" = 1 ]; then
				cp -f "$core_bak/sing-box-version" "$ROUTEX_ROOT/etc/routex/sing-box-version" 2>/dev/null ||
					warn "$(t 'Failed to restore sing-box-version during core rollback' 'Не удалось восстановить sing-box-version при откате ядра')"
			fi
			if [ "$stopped_for_switch" = 1 ] && [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
				"$ROUTEX_ROOT/etc/init.d/routex" restart >>"$LOG" 2>&1 || true
			fi
			return 1
		fi
	fi

	if [ -x /etc/init.d/tachyon-core ]; then
		/etc/init.d/tachyon-core stop >>"$LOG" 2>&1 || true
		/etc/init.d/tachyon-core disable >>"$LOG" 2>&1 || true
	fi

	new_ver=$(tachyon-core version 2>/dev/null | head -n 1 | awk '{print $NF}')
	[ -n "$new_ver" ] || new_ver="${tag#v}"

	mkdir -p "$ROUTEX_ROOT/etc/routex"
	[ ! -s "$ROUTEX_ROOT/etc/config/routex" ] || cp -f "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/routex/core-migration.uci" 2>/dev/null || true

	printf 'tachyon-core\n' >"$ROUTEX_ROOT/etc/routex/sing-box-variant"
	printf '%s\n' "$new_ver" >"$ROUTEX_ROOT/etc/routex/sing-box-version"
	if uci -q get routex.settings >/dev/null 2>&1; then
		uci set routex.settings.core_engine='tachyon-core'
		uci -q delete routex.settings.sing_box_pinned_version || true
		uci -q delete routex.settings.sing_box_pinned_variant || true
		uci commit routex
	fi
	if [ -f /usr/lib/routex/singbox/runtime.uc ]; then
		ucode -L /usr/lib/routex /usr/lib/routex/singbox/runtime.uc configure-service >>"$LOG" 2>&1 || true
		ucode -L /usr/lib/routex /usr/lib/routex/singbox/runtime.uc prepare-service-disabled >>"$LOG" 2>&1 || true
	fi
	rm -f /tmp/routex.latest-version.cache /tmp/routex/system-info.json /var/run/routex/system-info.json /var/run/routex/ui-state/* /tmp/run/routex/ui-state/* /tmp/routex-bytecode/* 2>/dev/null || true
	info "$(t 'Tachyon Core %s configured as active engine' 'Tachyon Core %s выбран активным ядром' "$new_ver")"
	return 0
}

install_sing_box_core_package() {
	local prev_marker="" sb_ver=""
	local core_bak="$WORK/core-sb-backup"
	local had_tc_bin=0 had_tc_init=0 had_cfg=0 had_var=0 had_ver=0 stopped_for_switch=0 had_tc_pkg=0 prev_tc_sha=""
	[ -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" ] && prev_marker=$(cat "$ROUTEX_ROOT/etc/routex/sing-box-variant" 2>/dev/null || true)
	safe_rm_rf_under "$core_bak" "$WORK" || return 1
	mkdir -p "$core_bak"
	if ! backup_pkg_db "$core_bak"; then
		warn "$(t 'Failed to back up package database before sing-box switch' 'Не удалось сохранить базу пакетов перед переключением на sing-box')"
		return 1
	fi
	if [ "$PM" = "opkg" ]; then
		mkdir -p "$core_bak/opkg-info"
		cp -a "$ROUTEX_ROOT/usr/lib/opkg/info/tachyon-core"* "$core_bak/opkg-info/" 2>/dev/null || true
	fi
	if [ -f "$ROUTEX_ROOT/etc/init.d/tachyon-core" ]; then
		cp -p "$ROUTEX_ROOT/etc/init.d/tachyon-core" "$core_bak/tachyon-core.init" 2>/dev/null && had_tc_init=1
	fi
	if [ -s "$ROUTEX_ROOT/etc/config/routex" ]; then
		cp -f "$ROUTEX_ROOT/etc/config/routex" "$core_bak/routex.config" 2>/dev/null && had_cfg=1
		cp -f "$ROUTEX_ROOT/etc/config/routex" "$ROUTEX_ROOT/etc/routex/core-migration.uci" 2>/dev/null || true
	fi
	if [ -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" ]; then
		cp -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" "$core_bak/sing-box-variant" 2>/dev/null && had_var=1
	fi
	if [ -f "$ROUTEX_ROOT/etc/routex/sing-box-version" ]; then
		cp -f "$ROUTEX_ROOT/etc/routex/sing-box-version" "$core_bak/sing-box-version" 2>/dev/null && had_ver=1
	fi
	if [ -f "$ROUTEX_ROOT/usr/bin/tachyon-core" ]; then
		prev_tc_sha=$(compute_sha256 "$ROUTEX_ROOT/usr/bin/tachyon-core" 2>/dev/null || true)
		cp -f "$ROUTEX_ROOT/usr/bin/tachyon-core" "$core_bak/tachyon-core" 2>/dev/null && had_tc_bin=1
	fi

	if [ "$prev_marker" = "tachyon-core" ] || [ -f "$ROUTEX_ROOT/usr/bin/tachyon-core" ] || command -v tachyon-core >/dev/null 2>&1; then
		# Stop RouteX before removing the active core so nftables TPROXY rules do not block opkg/apk downloads
		if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ] && "$ROUTEX_ROOT/etc/init.d/routex" status >>"$LOG" 2>&1; then
			"$ROUTEX_ROOT/etc/init.d/routex" stop >>"$LOG" 2>&1 || true
			stopped_for_switch=1
		fi
		if [ -x "$ROUTEX_ROOT/etc/init.d/tachyon-core" ]; then
			"$ROUTEX_ROOT/etc/init.d/tachyon-core" stop >>"$LOG" 2>&1 || true
			"$ROUTEX_ROOT/etc/init.d/tachyon-core" disable >>"$LOG" 2>&1 || true
		fi
		if [ -n "$(pkg_installed_version tachyon-core)" ]; then
			had_tc_pkg=1
			pkg_remove tachyon-core >>"$LOG" 2>&1 || true
		fi
		rm -f "$ROUTEX_ROOT/usr/bin/tachyon-core" "$ROUTEX_ROOT/etc/init.d/tachyon-core" "$ROUTEX_ROOT/etc/config/tachyon-core"
		safe_rm_rf_under "$ROUTEX_ROOT/etc/tachyon-core" "$ROUTEX_ROOT/etc" || true
	fi

	if [ ! -x "$ROUTEX_ROOT/usr/bin/sing-box" ] && ! command -v sing-box >/dev/null 2>&1; then
		local sb_install_ok=1
		step core "$(t 'Installing sing-box core package' 'Установка ядра sing-box')"
		if ! pkg_install_repo sing-box; then
			if ! pkg_update_lists || ! pkg_install_repo sing-box; then
				sb_install_ok=0
			fi
		fi
		if [ "$sb_install_ok" = 1 ]; then
			local sb_bin="$ROUTEX_ROOT/usr/bin/sing-box"
			if [ ! -x "$sb_bin" ] || ! "$sb_bin" version >>"$LOG" 2>&1 || ! verify_core_candidate_config "$sb_bin"; then
				warn "$(t 'Installed sing-box failed post-install verification' 'Установленный sing-box не прошёл проверку после установки')"
				pkg_remove sing-box >>"$LOG" 2>&1 || true
				rm -f "$ROUTEX_ROOT/usr/bin/sing-box"
				sb_install_ok=0
			fi
		fi
		if [ "$sb_install_ok" = 0 ]; then
			warn "$(t 'Failed to install sing-box package; restoring previous core state' 'Не удалось установить пакет sing-box; восстановление прежнего состояния ядра')"
			if [ "$PM" = "opkg" ] && [ -d "$core_bak/opkg-info" ]; then
				cp -a "$core_bak/opkg-info/." "$ROUTEX_ROOT/usr/lib/opkg/info/" 2>/dev/null || true
			fi
			if [ "$had_tc_pkg" = 1 ]; then
				if ! restore_pkg_db_exact "$core_bak" "tachyon-core"; then
					warn "$(t 'Failed to restore package database entry for tachyon-core; preserving backup' 'Не удалось восстановить запись базы пакетов для tachyon-core; резервная копия сохранена')"
					cp -a "$core_bak" "$ROUTEX_ROOT/etc/routex/core-rollback-failed" 2>/dev/null || true
				fi
			fi
			if [ "$had_tc_bin" = 1 ]; then
				mkdir -p "$ROUTEX_ROOT/usr/bin"
				cp -f "$core_bak/tachyon-core" "$ROUTEX_ROOT/usr/bin/tachyon-core" && chmod 0755 "$ROUTEX_ROOT/usr/bin/tachyon-core"
				if [ -n "$prev_tc_sha" ]; then
					[ "$(compute_sha256 "$ROUTEX_ROOT/usr/bin/tachyon-core" 2>/dev/null || true)" = "$prev_tc_sha" ] ||
						warn "$(t 'Restored tachyon-core binary checksum mismatch' 'Не совпала контрольная сумма восстановленного бинарника tachyon-core')"
				fi
			fi
			if [ "$had_tc_init" = 1 ]; then
				mkdir -p "$ROUTEX_ROOT/etc/init.d"
				cp -f "$core_bak/tachyon-core.init" "$ROUTEX_ROOT/etc/init.d/tachyon-core" && chmod 0755 "$ROUTEX_ROOT/etc/init.d/tachyon-core"
			fi
			if [ "$had_cfg" = 1 ]; then
				if cp -f "$core_bak/routex.config" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null; then
					chmod 0600 "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
				else
					warn "$(t 'Failed to restore /etc/config/routex during core rollback' 'Не удалось восстановить /etc/config/routex при откате ядра')"
				fi
			fi
			if [ "$had_var" = 1 ]; then
				cp -f "$core_bak/sing-box-variant" "$ROUTEX_ROOT/etc/routex/sing-box-variant" 2>/dev/null ||
					warn "$(t 'Failed to restore sing-box-variant during core rollback' 'Не удалось восстановить sing-box-variant при откате ядра')"
			fi
			if [ "$had_ver" = 1 ]; then
				cp -f "$core_bak/sing-box-version" "$ROUTEX_ROOT/etc/routex/sing-box-version" 2>/dev/null ||
					warn "$(t 'Failed to restore sing-box-version during core rollback' 'Не удалось восстановить sing-box-version при откате ядра')"
			fi
			if [ "$stopped_for_switch" = 1 ] && [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
				"$ROUTEX_ROOT/etc/init.d/routex" restart >>"$LOG" 2>&1 || true
			fi
			return 1
		fi
	fi

	if [ "$prev_marker" = "tachyon-core" ] || [ ! -f "$ROUTEX_ROOT/etc/routex/sing-box-variant" ]; then
		mkdir -p "$ROUTEX_ROOT/etc/routex"
		if pkg_installed_version "sing-box-tiny" | grep -q .; then
			printf 'tiny\n' >"$ROUTEX_ROOT/etc/routex/sing-box-variant"
		elif pkg_installed_version "sing-box-extended" | grep -q .; then
			printf 'extended\n' >"$ROUTEX_ROOT/etc/routex/sing-box-variant"
		elif pkg_installed_version "sing-box-forkop" | grep -q .; then
			printf 'stable\n' >"$ROUTEX_ROOT/etc/routex/sing-box-variant"
		else
			printf 'stable\n' >"$ROUTEX_ROOT/etc/routex/sing-box-variant"
		fi
		if command -v sing-box >/dev/null 2>&1; then
			sb_ver=$(sing-box version 2>/dev/null | head -n 1 | awk '{print $NF}')
			[ -n "$sb_ver" ] && printf '%s\n' "$sb_ver" >"$ROUTEX_ROOT/etc/routex/sing-box-version"
		fi
	fi

	if uci -q get routex.settings >/dev/null 2>&1; then
		uci set routex.settings.core_engine='sing-box'
		uci commit routex
	fi
	if [ "$prev_marker" = "tachyon-core" ] && [ -f "$ROUTEX_ROOT/usr/lib/routex/singbox/runtime.uc" ]; then
		ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$ROUTEX_ROOT/usr/lib/routex/singbox/runtime.uc" configure-service >>"$LOG" 2>&1 || true
		ucode -L "$ROUTEX_ROOT/usr/lib/routex" "$ROUTEX_ROOT/usr/lib/routex/singbox/runtime.uc" prepare-service-disabled >>"$LOG" 2>&1 || true
	fi
	rm -f "$ROUTEX_ROOT/tmp/routex.latest-version.cache" "$ROUTEX_ROOT/tmp/routex/system-info.json" "$ROUTEX_ROOT/var/run/routex/system-info.json" "$ROUTEX_ROOT/var/run/routex/ui-state/"* "$ROUTEX_ROOT/tmp/run/routex/ui-state/"* "$ROUTEX_ROOT/tmp/routex-bytecode/"* 2>/dev/null || true
}

apply_selected_core_engine() {
	if [ "$(effective_core_engine)" = "tachyon-core" ]; then
		if ! install_tachyon_core_binary; then
			if [ "${CORE_ENGINE_EXPLICIT:-0}" = 1 ]; then
				return 1
			fi
			warn "$(t 'You can finish installing Tachyon Core in LuCI -> Services -> RouteX -> Components' 'Вы можете завершить установку Tachyon Core в LuCI -> Сервисы -> RouteX -> Компоненты')"
		fi
	else
		install_sing_box_core_package
	fi
}

do_install_or_update() {
	local old_ver old_app_ver old_i18n_ver need_i18n=0 was_running=0 was_enabled=0
	local pkg_backend pkg_app pkg_i18n
	local cfg_backup="" restart_failed=0 rec_rc=0 migrator_lib="" confirm_rc=0

	if [ "$FORKOP_PREVIEW_ONLY" = 1 ]; then
		detect_forkop
		migrator_lib=$(resolve_forkop_migrator_lib "" 2>/dev/null || true)
		if [ -z "$migrator_lib" ]; then
			resolve_release
			pkg_backend="routex_${VERSION}.${EXT}"
			step download "$(t 'Downloading RouteX %s package for migration preview' 'Загрузка пакета RouteX %s для предпросмотра миграции' "$VERSION")"
			fetch_verified_bundle "$VERSION" "$WORK" "target" 0 0 ||
				fail 1 "$(t 'Failed to download and verify %s from all configured sources' 'Не удалось скачать и проверить %s ни из одного источника' "$pkg_backend")"
			migrator_lib=$(resolve_forkop_migrator_lib "$WORK/$pkg_backend" 2>/dev/null || true)
		fi
		[ -n "$migrator_lib" ] || fail 1 "$(t 'Failed to load Forkop migration engine from RouteX package' 'Не удалось загрузить модуль миграции Forkop из пакета RouteX')"
		run_forkop_preview_and_convert "$migrator_lib"
		info "$(t 'Forkop migration preview complete; no system changes were made' 'Предпросмотр миграции Forkop завершён; изменения в систему не вносились')"
		return 0
	fi

	recover_interrupted_update || rec_rc=$?
	if [ "$rec_rc" = 2 ]; then
		return 0
	fi
	if [ "$RECOVER_ROLLBACK" = 1 ]; then
		info "$(t 'No pending rollback recovery state found; nothing to recover' 'Ожидающее восстановление состояние отката не найдено; восстановление не требуется')"
		return 0
	fi

	old_ver=$(pkg_installed_version "routex")
	old_app_ver=$(pkg_installed_version "luci-app-routex")
	old_i18n_ver=$(pkg_installed_version "luci-i18n-routex-ru")
	if [ "$FORKOP_MIGRATE_EXPLICIT" = 1 ] && [ -n "$old_ver" ] && [ -f "$ROUTEX_ROOT/etc/config/routex" ]; then
		if [ "$FORKOP_MIGRATE_FORCE" != 1 ]; then
			fail 2 "$(t 'RouteX is already installed and /etc/config/routex already exists; refusing to overwrite existing RouteX configuration with Forkop data' 'RouteX уже установлен и /etc/config/routex уже существует; повторная миграция Forkop отклонена для защиты текущих настроек RouteX')" \
				"$(t 'Pass --force-migrate-forkop only if you explicitly want to replace /etc/config/routex (a backup will be saved in /etc/routex/forkop-migration-rollback)' 'Передайте --force-migrate-forkop только если нужно явно перезаписать /etc/config/routex (резервная копия будет сохранена в /etc/routex/forkop-migration-rollback)')"
		fi
		warn "$(t 'Force re-migration enabled (--force-migrate-forkop): existing /etc/config/routex will be replaced after saving a rollback backup' 'Включена принудительная повторная миграция (--force-migrate-forkop): текущий /etc/config/routex будет перезаписан после сохранения резервной копии')"
	fi
	check_conflicts
	select_core_engine
	resolve_release

	if [ -n "$old_ver" ] && [ "$(vercmp "$old_ver" "$VERSION")" = 0 ] && [ -n "$old_app_ver" ] && [ "$FORKOP_MIGRATE_EXPLICIT" != 1 ]; then
		info "$(t 'RouteX %s is already installed and up to date' 'RouteX %s уже установлен и актуален' "$VERSION")"
		if [ "$CORE_ENGINE_EXPLICIT" = 1 ]; then
			if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ] && "$ROUTEX_ROOT/etc/init.d/routex" status >>"$LOG" 2>&1; then
				was_running=1
			fi
			apply_selected_core_engine || fail 3 "$(t 'Failed to configure selected core engine' 'Не удалось настроить выбранное ядро')"
			if [ "$was_running" = 1 ] && [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
				if ! "$ROUTEX_ROOT/etc/init.d/routex" restart >>"$LOG" 2>&1 || ! verify_service_health; then
					fail 4 "$(t 'RouteX service failed to restart or pass health check after core switch' 'Сервис RouteX не удалось перезапустить после смены ядра')"
				fi
			fi
		fi
		return 0
	fi

	if [ -n "$old_ver" ]; then
		info "$(t 'Updating RouteX: %s -> %s' 'Обновление RouteX: %s -> %s' "$old_ver" "$VERSION")"
	else
		info "$(t 'Installing RouteX %s' 'Установка RouteX %s' "$VERSION")"
	fi

	if [ "$INSTALL_I18N" = "auto" ]; then
		if [ "$RU" = 1 ] || [ -n "$(pkg_installed_version "luci-i18n-routex-ru")" ]; then
			need_i18n=1
		fi
	elif [ "$INSTALL_I18N" = 1 ]; then
		need_i18n=1
	fi

	if [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
		if "$ROUTEX_ROOT/etc/init.d/routex" status >>"$LOG" 2>&1; then
			was_running=1
		fi
		if "$ROUTEX_ROOT/etc/init.d/routex" enabled >>"$LOG" 2>&1; then
			was_enabled=1
		fi
	fi
	detect_trafira
	if [ "$TRAFIRA_WAS_RUNNING" = 1 ]; then
		was_running=1
	fi
	if [ "$TRAFIRA_WAS_ENABLED" = 1 ]; then
		was_enabled=1
	fi
	detect_forkop
	if [ "$FORKOP_WAS_RUNNING" = 1 ]; then
		was_running=1
	fi
	if [ "$FORKOP_WAS_ENABLED" = 1 ]; then
		was_enabled=1
	fi

	pkg_backend="routex_${VERSION}.${EXT}"
	pkg_app="luci-app-routex_${VERSION}.${EXT}"
	pkg_i18n="luci-i18n-routex-ru_${VERSION}.${EXT}"

	step download "$(t 'Downloading RouteX %s packages' 'Загрузка пакетов RouteX %s' "$VERSION")"
	fetch_verified_bundle "$VERSION" "$WORK" "target" 1 "$need_i18n" ||
		fail 1 "$(t 'Failed to download and verify RouteX %s packages from all configured sources' 'Не удалось скачать и проверить пакеты RouteX %s ни из одного источника' "$VERSION")" \
			"$(t 'If strict signature verification is enabled and the release does not publish SHA256SUMS.sig yet, blocking installation is expected' 'Если включена строгая проверка подписи, а релиз ещё не содержит SHA256SUMS.sig, остановка установки является ожидаемым безопасным поведением')"

	if [ "$FORKOP_PRESENT" = 1 ]; then
		migrator_lib=$(resolve_forkop_migrator_lib "$WORK/$pkg_backend" 2>/dev/null || true)
		[ -n "$migrator_lib" ] || fail 1 "$(t 'Failed to load Forkop migration engine from RouteX package' 'Не удалось загрузить модуль миграции Forkop из пакета RouteX')"
		run_forkop_preview_and_convert "$migrator_lib"
		confirm_forkop_migration || confirm_rc=$?
		if [ "$confirm_rc" = 10 ]; then
			return 0
		elif [ "$confirm_rc" != 0 ]; then
			exit "$confirm_rc"
		fi
	fi

	ensure_dependencies

	UPDATE_WAS_RUNNING="$was_running"
	UPDATE_WAS_ENABLED="$was_enabled"
	if ! prepare_update_rollback_bundle "$old_ver" "$old_app_ver" "$old_i18n_ver"; then
		fail 1 "$(t 'Failed to prepare rollback bundle; aborting before modifying system' 'Не удалось подготовить комплект восстановления; обновление прервано до изменения системы')"
	fi

	if [ -s "$ROUTEX_ROOT/etc/config/routex" ]; then
		cfg_backup="$WORK/routex.config.backup"
		cp -f "$ROUTEX_ROOT/etc/config/routex" "$cfg_backup" 2>/dev/null || cfg_backup=""
	fi

	prepare_trafira_migration
	prepare_forkop_migration

	local pre_install_pubkey=""
	if [ -s "$ROUTEX_ROOT$ROUTEX_DEFAULT_PUBKEY_PATH" ]; then
		pre_install_pubkey="$WORK/pre-install-signing.pub"
		cp -f "$ROUTEX_ROOT$ROUTEX_DEFAULT_PUBKEY_PATH" "$pre_install_pubkey" 2>/dev/null || pre_install_pubkey=""
	fi

	step install "$(t 'Installing RouteX packages' 'Установка пакетов RouteX')"
	if ! write_update_state "installing"; then
		if [ "$TRAFIRA_PRESENT" = 1 ] || [ "$FORKOP_PRESENT" = 1 ]; then
			rollback_failed_update "Failed to persist installing state in update journal" "$was_running" "$was_enabled"
			rollback_trafira_migration
			rollback_forkop_migration
			cleanup_dual_rollback_state
		fi
		fail 1 "$(t 'Failed to persist installing state in update journal; aborting before installing packages' 'Не удалось записать этап установки в журнал состояния; операция прервана до установки пакетов')"
	fi
	if [ "$PM" = "apk" ]; then
		if [ -f "$WORK/$pkg_i18n" ]; then
			if ! pkg_install_files 1 "$WORK/$pkg_backend" "$WORK/$pkg_app" "$WORK/$pkg_i18n"; then
				rollback_failed_update "Failed to install $pkg_backend, $pkg_app, $pkg_i18n" "$was_running" "$was_enabled"
				rollback_trafira_migration
				rollback_forkop_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Package installation failed' 'Ошибка установки пакетов')"
			fi
		else
			if ! pkg_install_files 1 "$WORK/$pkg_backend" "$WORK/$pkg_app"; then
				rollback_failed_update "Failed to install $pkg_backend, $pkg_app" "$was_running" "$was_enabled"
				rollback_trafira_migration
				rollback_forkop_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Package installation failed' 'Ошибка установки пакетов')"
			fi
		fi
		for verify_pkg in routex luci-app-routex; do
			if ! verify_installed_routex_pkg "$verify_pkg" "$VERSION"; then
				rollback_failed_update "Installed version of $verify_pkg does not match target $VERSION" "$was_running" "$was_enabled"
				rollback_trafira_migration
				rollback_forkop_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Installed version of %s does not match target %s' 'Установленная версия %s не совпадает с целевой %s' "$verify_pkg" "$VERSION")"
			fi
		done
		if [ -f "$WORK/$pkg_i18n" ]; then
			if ! verify_installed_routex_pkg luci-i18n-routex-ru "$VERSION"; then
				rollback_failed_update "Installed version of luci-i18n-routex-ru does not match target $VERSION" "$was_running" "$was_enabled"
				rollback_trafira_migration
				rollback_forkop_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Installed version of %s does not match target %s' 'Установленная версия %s не совпадает с целевой %s' "luci-i18n-routex-ru" "$VERSION")"
			fi
		fi
	else
		if ! pkg_install_routex_file routex "$WORK/$pkg_backend" "$VERSION" ||
			! verify_installed_routex_pkg routex "$VERSION"; then
			rollback_failed_update "Failed to install or verify $pkg_backend ($VERSION)" "$was_running" "$was_enabled"
			rollback_trafira_migration
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 3 "$(t 'Failed to install %s' 'Не удалось установить %s' "$pkg_backend")"
		fi
		if ! write_update_state "backend_installed"; then
			rollback_failed_update "Failed to persist backend_installed state after installing $pkg_backend" "$was_running" "$was_enabled"
			rollback_trafira_migration
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 3 "$(t 'Failed to persist backend_installed state in update journal' 'Не удалось записать этап backend_installed в журнал состояния')"
		fi
		if ! pkg_install_routex_file luci-app-routex "$WORK/$pkg_app" "$VERSION" ||
			! verify_installed_routex_pkg luci-app-routex "$VERSION"; then
			rollback_failed_update "Failed to install or verify $pkg_app ($VERSION) after $pkg_backend succeeded" "$was_running" "$was_enabled"
			rollback_trafira_migration
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 3 "$(t 'Failed to install %s' 'Не удалось установить %s' "$pkg_app")"
		fi
		if [ -f "$WORK/$pkg_i18n" ]; then
			if ! pkg_install_routex_file luci-i18n-routex-ru "$WORK/$pkg_i18n" "$VERSION" ||
				! verify_installed_routex_pkg luci-i18n-routex-ru "$VERSION"; then
				rollback_failed_update "Failed to install or verify $pkg_i18n ($VERSION)" "$was_running" "$was_enabled"
				rollback_trafira_migration
				rollback_forkop_migration
				cleanup_dual_rollback_state
				fail 3 "$(t 'Failed to install %s' 'Не удалось установить %s' "$pkg_i18n")"
			fi
		fi
	fi

	if [ -f "$ROUTEX_ROOT/etc/config/routex" ]; then
		chmod 0600 "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
	fi

	rm -f "$ROUTEX_ROOT/var/luci-indexcache"* "$ROUTEX_ROOT/tmp/luci-indexcache"*
	safe_rm_rf_under "$ROUTEX_ROOT/tmp/luci-modulecache" "$ROUTEX_ROOT/tmp" 2>/dev/null || true
	if [ -x "$ROUTEX_ROOT/etc/init.d/rpcd" ]; then
		"$ROUTEX_ROOT/etc/init.d/rpcd" reload >>"$LOG" 2>&1 || "$ROUTEX_ROOT/etc/init.d/rpcd" restart >>"$LOG" 2>&1 || true
	fi
	if [ -z "$ROUTEX_ROOT" ]; then
		killall -HUP rpcd >>"$LOG" 2>&1 || true
	fi

	if ! apply_selected_core_engine; then
		if [ "$FORKOP_PRESENT" = 1 ]; then
			rollback_failed_update "Failed to configure selected core engine" "$was_running" "$was_enabled"
			rollback_forkop_migration
			cleanup_dual_rollback_state
			fail 3 "$(t 'Failed to configure selected core engine; rolled back to Forkop' 'Не удалось настроить выбранное ядро; выполнен откат к Forkop')"
		fi
	fi

	if [ "$was_enabled" = 1 ] && [ -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
		run_service_cmd_safe "routex_enable" "$ROUTEX_ROOT/etc/init.d/routex" enable ||
			warn "$(t 'Failed to enable RouteX autostart' 'Не удалось включить автозапуск RouteX')"
	fi
	if [ "$was_running" = 1 ]; then
		if [ ! -x "$ROUTEX_ROOT/etc/init.d/routex" ]; then
			restart_failed=1
		elif ! run_service_cmd_safe "routex_restart" "$ROUTEX_ROOT/etc/init.d/routex" restart; then
			restart_failed=1
		elif ! verify_service_health; then
			restart_failed=1
		fi

		if [ "$restart_failed" = 1 ]; then
			if [ "${ROLLBACK_READY:-0}" = 1 ]; then
				rollback_failed_update "RouteX service failed to restart or pass health check" "$was_running" "$was_enabled"
			fi
			if [ "$TRAFIRA_PRESENT" = 1 ]; then
				rollback_trafira_migration
			fi
			if [ "$FORKOP_PRESENT" = 1 ]; then
				rollback_forkop_migration
			fi
			cleanup_dual_rollback_state
			if [ "${ROLLBACK_READY:-0}" != 1 ] && [ "$TRAFIRA_PRESENT" != 1 ] && [ "$FORKOP_PRESENT" != 1 ] && [ -n "$cfg_backup" ] && [ -s "$cfg_backup" ]; then
				warn "$(t 'Restoring previous /etc/config/routex after failed restart' 'Восстановление прежнего /etc/config/routex после сбоя перезапуска')"
				cp -f "$cfg_backup" "$ROUTEX_ROOT/etc/config/routex" 2>/dev/null || true
				[ ! -x "$ROUTEX_ROOT/etc/init.d/routex" ] || run_service_cmd_safe "routex_restore_restart" "$ROUTEX_ROOT/etc/init.d/routex" restart || true
			fi
			fail 4 "$(t 'RouteX service failed to restart or pass health check' 'Сервис RouteX не удалось перезапустить или он не прошёл проверку состояния')"
		fi
	fi

	if [ -n "$pre_install_pubkey" ] && [ -s "$pre_install_pubkey" ] && [ -s "$ROUTEX_ROOT$ROUTEX_DEFAULT_PUBKEY_PATH" ]; then
		local pre_pub_sha="" cur_pub_sha=""
		pre_pub_sha=$(compute_sha256 "$pre_install_pubkey" 2>/dev/null || true)
		cur_pub_sha=$(compute_sha256 "$ROUTEX_ROOT$ROUTEX_DEFAULT_PUBKEY_PATH" 2>/dev/null || true)
		if [ -n "$pre_pub_sha" ] && [ -n "$cur_pub_sha" ] && [ "$pre_pub_sha" != "$cur_pub_sha" ]; then
			mkdir -p "${ROUTEX_ROOT}${ROUTEX_PREV_PUBKEY_PATH%/*}" 2>/dev/null || true
			cp -f "$pre_install_pubkey" "$ROUTEX_ROOT$ROUTEX_PREV_PUBKEY_PATH" 2>/dev/null || true
			chmod 0644 "$ROUTEX_ROOT$ROUTEX_PREV_PUBKEY_PATH" 2>/dev/null || true
		elif [ -n "$pre_pub_sha" ] && [ "$pre_pub_sha" = "$cur_pub_sha" ]; then
			rm -f "$ROUTEX_ROOT$ROUTEX_PREV_PUBKEY_PATH" 2>/dev/null || true
		fi
	fi

	local state_completed=0
	if write_update_state "completed"; then
		state_completed=1
	fi
	if ! clear_update_state; then
		if [ "$state_completed" != 1 ] && [ -s "$(update_state_dir)/state" ]; then
			fail 4 "$(t 'RouteX %s passed health check, but failed to finalize or clear update state journal; next run will recover from the journal; rollback materials preserved in %s' 'RouteX %s прошёл проверку состояния, но не удалось зафиксировать завершение или очистить журнал состояния; следующий запуск выполнит восстановление по журналу; материалы отката сохранены в %s' "$VERSION" "$(update_state_dir)")"
		fi
		warn "$(t 'RouteX %s installed, but failed to clear update state directory; remove %s manually if needed' 'RouteX %s установлен, но не удалось очистить каталог состояния обновления; при необходимости удалите %s вручную' "$VERSION" "$(update_state_dir)")"
	fi
	finalize_trafira_migration
	finalize_forkop_migration

	info "$(t 'RouteX %s installed successfully' 'RouteX %s успешно установлен' "$VERSION")"
	if ! command -v sing-box >/dev/null 2>&1 && ! command -v tachyon-core >/dev/null 2>&1; then
		warn "$(t 'Core is not installed yet: install sing-box or tachyon-core in LuCI -> Services -> RouteX -> Components' 'Ядро ещё не установлено: установите sing-box или tachyon-core в LuCI -> Сервисы -> RouteX -> Компоненты')"
	fi
}

load_install_modules() {
	_script_dir=""
	case "${0:-}" in
		*/*) _script_dir="${0%/*}" ;;
		*) _script_dir="." ;;
	esac
	_mod_dir="${ROUTEX_INSTALL_MODULES_DIR:-$_script_dir/install}"
	[ -d "$_mod_dir" ] || return 0
	for _mod in \
		output.sh \
		cli.sh \
		checksum.sh \
		release.sh \
		opkg_backend.sh \
		apk_backend.sh \
		package_backend.sh \
		backup.sh \
		verify.sh \
		rollback.sh \
		migration.sh \
		core.sh \
		components.sh; do
		if [ -f "$_mod_dir/$_mod" ]; then
			# shellcheck source=/dev/null
			. "$_mod_dir/$_mod"
		fi
	done
	export ROUTEX_INSTALL_MODULAR=1
}

main() {
	load_install_modules
	trap 'cleanup' EXIT
	trap 'trap - EXIT; cleanup; exit 130' INT
	trap 'trap - EXIT; cleanup; exit 143' TERM

	setup_output
	parse_args "$@"
	pick_language
	: >"$LOG" 2>/dev/null || true

	detect_package_manager
	lock
	WORK_BASE=$(strip_trailing_slashes "${TMPDIR:-/tmp}")
	[ -n "$WORK_BASE" ] || WORK_BASE="/tmp"
	if [ ! -d "$WORK_BASE" ] || [ ! -w "$WORK_BASE" ]; then
		fail 1 "$(t 'Temporary directory %s is not writable' 'Временный каталог %s недоступен для записи' "$WORK_BASE")"
	fi
	WORK=$(mktemp -d "$WORK_BASE/routex-install.XXXXXX") || fail 1 "$(t 'Failed to create temporary directory in %s' 'Не удалось создать временный каталог в %s' "$WORK_BASE")"

	printf '%sRouteX%s · %s\n\n' "$C_BOLD" "$C_OFF" "$PM ($EXT)"

	if [ "$MODE" = "uninstall" ]; then
		do_uninstall
	else
		do_install_or_update
	fi

	cleanup
}

main "$@"
