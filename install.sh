#!/bin/sh
# shellcheck shell=dash
#
# Installs, updates, migrates (from Trafira), and removes RouteX on OpenWrt (opkg & apk).
#
# Options:
#   --version <tag>   Install a specific release version instead of latest
#   --no-i18n         Skip installing Russian LuCI translation
#   --lang <ru|en>    Output language (default: auto from LuCI or ru)
#   --uninstall       Remove RouteX packages (add --purge to remove /etc/config/routex)
#   --purge           Remove RouteX configuration along with --uninstall
#   --quiet           Minimize package manager console output
#   -h, --help        Show usage information
#
# Environment:
#   ROUTEX_REPO          GitHub repository (default: Altwest/routex)
#   ROUTEX_DOWNLOAD_URL  Optional mirror base URL for GitHub releases
#   NO_COLOR             Disable ANSI colors

set -u

ROUTEX_REPO="${ROUTEX_REPO:-Altwest/routex}"
API_URL="https://api.github.com"
MIRROR="${ROUTEX_DOWNLOAD_URL:-}"
LOG="/tmp/routex-install.log"
LOCK_DIR="/var/lock/routex-install.lock"

OUR_PACKAGES="routex luci-app-routex luci-i18n-routex-ru"
TRAFIRA_PACKAGES="luci-i18n-trafira-ru luci-app-trafira trafira"
CONFLICT_PACKAGES="https-dns-proxy nextdns luci-app-passwall luci-app-passwall2 forkop podkop-plus podkop"

BASE_DEPS="ca-bundle curl ucode ucode-mod-fs ucode-mod-uci kmod-inet-diag kmod-netlink-diag kmod-tun kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full"

MODE="install"
TARGET_VERSION=""
INSTALL_I18N="auto"
PURGE=0
QUIET=0
LANG_OPT=""
RU=0
LOCKED=0
WORK=""

PM=""
EXT=""
RELEASE_JSON=""
VERSION=""
C_STEP="" C_OK="" C_WARN="" C_ERR="" C_BOLD="" C_OFF=""

log() {
	printf '%s\n' "$*" >>"$LOG" 2>/dev/null || true
}

t() {
	local fmt="$1"
	[ "$RU" = 1 ] && fmt="$2"
	shift 2
	# shellcheck disable=SC2059
	printf "$fmt" "$@"
}

say() {
	printf '%s%s%s %s\n' "$2" "$1" "$C_OFF" "$3" 2>/dev/null || true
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
	[ -z "$WORK" ] || rm -rf "$WORK"
	[ "$LOCKED" = 0 ] || rm -rf "$LOCK_DIR"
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
		--version)
			[ $# -ge 2 ] || fail 2 "$(t 'Option --version requires a value' 'Параметру --version нужно значение')"
			TARGET_VERSION="$2"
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
		--purge)
			PURGE=1
			shift
			;;
		--quiet)
			QUIET=1
			shift
			;;
		-h | --help)
			cat <<'EOF'
RouteX installer / updater for OpenWrt

Usage:
  install.sh [options]

Options:
  --version <x.y.z>  Install or update to a specific release tag
  --no-i18n          Do not install luci-i18n-routex-ru
  --lang <ru|en>     Set installer output language
  --uninstall        Uninstall RouteX packages
  --purge            Also remove /etc/config/routex and /etc/routex (with --uninstall)
  --quiet            Suppress verbose package manager output
  -h, --help         Show this help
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
}

lock() {
	local pid
	mkdir -p "${LOCK_DIR%/*}"
	if ! mkdir "$LOCK_DIR" 2>/dev/null; then
		pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
		if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
			fail 1 "$(t 'Another installer is already running (PID %s)' 'Другой установщик уже запущен (PID %s)' "$pid")"
		fi
		rm -rf "$LOCK_DIR"
		mkdir "$LOCK_DIR" || fail 1 "$(t 'Failed to acquire lock %s' 'Не удалось занять блокировку %s' "$LOCK_DIR")"
	fi
	echo "$$" >"$LOCK_DIR/pid"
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
		awk -v p="$name" '/^P:/ { n = substr($0, 3) } /^V:/ && n == p { print substr($0, 3); exit }' /lib/apk/db/installed 2>/dev/null
	else
		awk -v p="$name" '
			/^Package: / { n = $2 }
			/^Version: / { v = $2 }
			/^Status: / { s = $0 }
			/^$/ { if (n == p && s ~ / installed$/) { print v; exit } n = v = s = "" }
			END { if (n == p && s ~ / installed$/) print v }
		' /usr/lib/opkg/status 2>/dev/null
	fi
}

pkg_remove() {
	local pkg="$1"
	if [ "$PM" = "apk" ]; then
		if [ "$QUIET" = 1 ]; then
			apk del "$pkg" >>"$LOG" 2>&1
		else
			apk del "$pkg" 2>&1 | tee -a "$LOG"
		fi
	else
		if [ "$QUIET" = 1 ]; then
			opkg remove "$pkg" >>"$LOG" 2>&1
		else
			opkg remove "$pkg" 2>&1 | tee -a "$LOG"
		fi
	fi
}

pkg_update_lists() {
	if [ "$PM" = "apk" ]; then
		if [ "$QUIET" = 1 ]; then
			apk update >>"$LOG" 2>&1
		else
			apk update 2>&1 | tee -a "$LOG"
		fi
	else
		if [ "$QUIET" = 1 ]; then
			opkg update >>"$LOG" 2>&1
		else
			opkg update 2>&1 | tee -a "$LOG"
		fi
	fi
}

pkg_install_repo() {
	local pkgs="$*"
	if [ "$PM" = "apk" ]; then
		if [ "$QUIET" = 1 ]; then
			# shellcheck disable=SC2086
			apk add $pkgs >>"$LOG" 2>&1
		else
			# shellcheck disable=SC2086
			apk add $pkgs 2>&1 | tee -a "$LOG"
		fi
	else
		if [ "$QUIET" = 1 ]; then
			# shellcheck disable=SC2086
			opkg install $pkgs >>"$LOG" 2>&1
		else
			# shellcheck disable=SC2086
			opkg install $pkgs 2>&1 | tee -a "$LOG"
		fi
	fi
}

pkg_install_files() {
	if [ "$PM" = "apk" ]; then
		if [ "$QUIET" = 1 ]; then
			apk add --allow-untrusted "$@" >>"$LOG" 2>&1
		else
			apk add --allow-untrusted "$@" 2>&1 | tee -a "$LOG"
		fi
	else
		if [ "$QUIET" = 1 ]; then
			opkg install "$@" >>"$LOG" 2>&1
		else
			opkg install "$@" 2>&1 | tee -a "$LOG"
		fi
	fi
}

http_get() {
	local url="$1" out="$2"
	if command -v curl >/dev/null 2>&1; then
		curl --fail --location --connect-timeout 10 --max-time 60 -sS -o "$out" "$url" >>"$LOG" 2>&1
	else
		wget -T 30 -q -O "$out" "$url" >>"$LOG" 2>&1
	fi
}

download_retry() {
	local url="$1" out="$2" try
	for try in 1 2 3; do
		rm -f "$out"
		if http_get "$url" "$out" && [ -s "$out" ]; then
			return 0
		fi
		[ "$try" = 3 ] || sleep 2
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

migrate_from_trafira() {
	local has_trafira=0 pkg
	for pkg in $TRAFIRA_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			has_trafira=1
			break
		fi
	done

	if [ "$has_trafira" = 0 ] && [ ! -f /etc/config/trafira ] && [ ! -d /etc/trafira ]; then
		return 0
	fi

	step migrate "$(t 'Migrating configuration and state from Trafira to RouteX' 'Перенос конфигурации и данных из Trafira в RouteX')"

	if [ -x /etc/init.d/trafira ]; then
		/etc/init.d/trafira stop >>"$LOG" 2>&1 || true
		/etc/init.d/trafira disable >>"$LOG" 2>&1 || true
	fi

	if [ -f /etc/config/trafira ] && [ ! -f /etc/config/routex ]; then
		cp -f /etc/config/trafira /etc/config/trafira.routex-backup
		cp -f /etc/config/trafira /etc/config/routex
		info "$(t 'Copied /etc/config/trafira -> /etc/config/routex' 'Скопирован /etc/config/trafira -> /etc/config/routex')"
	fi

	if [ -d /etc/trafira ] && [ ! -d /etc/routex ]; then
		mkdir -p /etc/routex
		cp -a /etc/trafira/. /etc/routex/ 2>/dev/null || true
		info "$(t 'Copied /etc/trafira -> /etc/routex' 'Скопирован /etc/trafira -> /etc/routex')"
	fi

	for pkg in $TRAFIRA_PACKAGES; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			pkg_remove "$pkg" || warn "$(t 'Could not remove old package %s' 'Не удалось удалить старый пакет %s' "$pkg")"
		fi
	done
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

ensure_dependencies() {
	local missing="" dep
	for dep in $BASE_DEPS; do
		if [ -z "$(pkg_installed_version "$dep")" ]; then
			missing="$missing $dep"
		fi
	done
	if [ -n "$missing" ]; then
		step deps "$(t 'Updating package lists and installing dependencies' 'Обновление списков пакетов и установка зависимостей')"
		pkg_update_lists || fail 1 "$(t 'Failed to update package lists' 'Не удалось обновить списки пакетов')"
		# shellcheck disable=SC2086
		pkg_install_repo $missing || fail 1 "$(t 'Failed to install required dependencies:%s' 'Не удалось установить зависимости:%s' "$missing")"
	fi
}

resolve_release() {
	local api_endpoint
	RELEASE_JSON="$WORK/release.json"

	if [ -n "$MIRROR" ]; then
		if [ -n "$TARGET_VERSION" ]; then
			VERSION="$TARGET_VERSION"
		else
			download_retry "$MIRROR/$ROUTEX_REPO/releases/latest/download/release.json" "$RELEASE_JSON" ||
				fail 1 "$(t 'Failed to fetch release.json from mirror' 'Не удалось загрузить release.json с зеркала')"
			VERSION=$(jsonfilter -i "$RELEASE_JSON" -e '@.version' 2>/dev/null || true)
		fi
		[ -n "$VERSION" ] || fail 1 "$(t 'Could not determine release version' 'Не удалось определить версию релиза')"
		return 0
	fi

	if [ -n "$TARGET_VERSION" ]; then
		api_endpoint="$API_URL/repos/$ROUTEX_REPO/releases/tags/$TARGET_VERSION"
	else
		api_endpoint="$API_URL/repos/$ROUTEX_REPO/releases/latest"
	fi

	step release "$(t 'Checking latest RouteX release on GitHub' 'Проверка последнего релиза RouteX на GitHub')"
	download_retry "$api_endpoint" "$RELEASE_JSON" ||
		fail 1 "$(t 'Failed to query GitHub release metadata' 'Не удалось получить данные о релизе на GitHub')" \
			"$(t 'Check internet/DNS or set ROUTEX_DOWNLOAD_URL mirror' 'Проверьте интернет/DNS или задайте зеркало ROUTEX_DOWNLOAD_URL')"

	VERSION=$(jsonfilter -i "$RELEASE_JSON" -e '@.tag_name' 2>/dev/null || true)
	[ -n "$VERSION" ] || fail 1 "$(t 'Release metadata contains no tag_name' 'В ответе GitHub отсутствует tag_name')"
}

asset_url() {
	local name="$1"
	if [ -n "$MIRROR" ]; then
		printf '%s/%s/releases/download/%s/%s' "$MIRROR" "$ROUTEX_REPO" "$VERSION" "$name"
	else
		jsonfilter -i "$RELEASE_JSON" -e "@.assets[@.name=\"$name\"].browser_download_url" 2>/dev/null
	fi
}

verify_checksum_if_available() {
	local file="$1" sums="$2" expected actual
	[ -s "$sums" ] || return 0
	expected=$(awk -v n="${file##*/}" '$2 == n || $2 == "*" n { print $1; exit }' "$sums")
	[ -n "$expected" ] || return 0
	actual=$(sha256sum "$file" | cut -d ' ' -f 1)
	[ "$actual" = "$expected" ] || fail 1 "$(t 'Checksum mismatch for %s' 'Не совпала контрольная сумма для %s' "${file##*/}")"
}

do_uninstall() {
	step uninstall "$(t 'Removing RouteX packages' 'Удаление пакетов RouteX')"
	if [ -x /etc/init.d/routex ]; then
		/etc/init.d/routex stop >>"$LOG" 2>&1 || true
		/etc/init.d/routex disable >>"$LOG" 2>&1 || true
	fi

	local pkg
	for pkg in luci-i18n-routex-ru luci-app-routex routex; do
		if [ -n "$(pkg_installed_version "$pkg")" ]; then
			pkg_remove "$pkg" || warn "$(t 'Failed to remove %s' 'Не удалось удалить %s' "$pkg")"
		fi
	done

	if [ "$PURGE" = 1 ]; then
		rm -rf /etc/config/routex /etc/routex /var/run/routex /tmp/routex*
		info "$(t 'RouteX configuration and state removed' 'Конфигурация и данные RouteX удалены')"
	fi

	rm -f /var/luci-indexcache* /tmp/luci-indexcache*
	rm -rf /tmp/luci-modulecache/
	[ ! -x /etc/init.d/rpcd ] || /etc/init.d/rpcd reload >>"$LOG" 2>&1 || true

	info "$(t 'RouteX has been uninstalled' 'RouteX удалён')"
}

do_install_or_update() {
	local old_ver need_i18n=0 was_running=0
	local pkg_backend pkg_app pkg_i18n url_backend url_app url_i18n url_sums sums_file=""

	old_ver=$(pkg_installed_version "routex")
	check_conflicts
	resolve_release

	if [ -n "$old_ver" ] && [ "$(vercmp "$old_ver" "$VERSION")" = 0 ] && [ -n "$(pkg_installed_version "luci-app-routex")" ]; then
		info "$(t 'RouteX %s is already installed and up to date' 'RouteX %s уже установлен и актуален' "$VERSION")"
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

	if [ -x /etc/init.d/routex ] && /etc/init.d/routex status >>"$LOG" 2>&1; then
		was_running=1
	fi

	migrate_from_trafira
	ensure_dependencies

	pkg_backend="routex_${VERSION}.${EXT}"
	pkg_app="luci-app-routex_${VERSION}.${EXT}"
	pkg_i18n="luci-i18n-routex-ru_${VERSION}.${EXT}"

	url_backend=$(asset_url "$pkg_backend")
	url_app=$(asset_url "$pkg_app")
	url_i18n=$(asset_url "$pkg_i18n")
	url_sums=$(asset_url "SHA256SUMS")

	[ -n "$url_backend" ] && [ -n "$url_app" ] ||
		fail 1 "$(t 'Release %s does not contain packages for .%s' 'Релиз %s не содержит пакетов .%s' "$VERSION" "$EXT")"

	step download "$(t 'Downloading RouteX %s packages' 'Загрузка пакетов RouteX %s' "$VERSION")"
	download_retry "$url_backend" "$WORK/$pkg_backend" || fail 1 "$(t 'Failed to download %s' 'Не удалось скачать %s' "$pkg_backend")"
	download_retry "$url_app" "$WORK/$pkg_app" || fail 1 "$(t 'Failed to download %s' 'Не удалось скачать %s' "$pkg_app")"
	if [ "$need_i18n" = 1 ] && [ -n "$url_i18n" ]; then
		download_retry "$url_i18n" "$WORK/$pkg_i18n" || warn "$(t 'Failed to download Russian translation %s' 'Не удалось скачать русский перевод %s' "$pkg_i18n")"
	fi

	if [ -n "$url_sums" ]; then
		sums_file="$WORK/SHA256SUMS"
		download_retry "$url_sums" "$sums_file" || sums_file=""
	fi
	verify_checksum_if_available "$WORK/$pkg_backend" "$sums_file"
	verify_checksum_if_available "$WORK/$pkg_app" "$sums_file"
	[ ! -f "$WORK/$pkg_i18n" ] || verify_checksum_if_available "$WORK/$pkg_i18n" "$sums_file"

	step install "$(t 'Installing RouteX packages' 'Установка пакетов RouteX')"
	if [ "$PM" = "apk" ]; then
		if [ -f "$WORK/$pkg_i18n" ]; then
			pkg_install_files "$WORK/$pkg_backend" "$WORK/$pkg_app" "$WORK/$pkg_i18n" ||
				fail 3 "$(t 'Package installation failed' 'Ошибка установки пакетов')"
		else
			pkg_install_files "$WORK/$pkg_backend" "$WORK/$pkg_app" ||
				fail 3 "$(t 'Package installation failed' 'Ошибка установки пакетов')"
		fi
	else
		pkg_install_files "$WORK/$pkg_backend" || fail 3 "$(t 'Failed to install %s' 'Не удалось установить %s' "$pkg_backend")"
		pkg_install_files "$WORK/$pkg_app" || fail 3 "$(t 'Failed to install %s' 'Не удалось установить %s' "$pkg_app")"
		if [ -f "$WORK/$pkg_i18n" ]; then
			pkg_install_files "$WORK/$pkg_i18n" || warn "$(t 'Failed to install %s' 'Не удалось установить %s' "$pkg_i18n")"
		fi
	fi

	rm -f /var/luci-indexcache* /tmp/luci-indexcache*
	rm -rf /tmp/luci-modulecache/
	if [ -x /etc/init.d/rpcd ]; then
		/etc/init.d/rpcd reload >>"$LOG" 2>&1 || /etc/init.d/rpcd restart >>"$LOG" 2>&1 || true
	fi
	killall -HUP rpcd >>"$LOG" 2>&1 || true

	if [ "$was_running" = 1 ] && [ -x /etc/init.d/routex ]; then
		/etc/init.d/routex restart >>"$LOG" 2>&1 || true
	fi

	info "$(t 'RouteX %s installed successfully' 'RouteX %s успешно установлен' "$VERSION")"
	if ! command -v sing-box >/dev/null 2>&1; then
		warn "$(t 'sing-box is not installed yet: install it in LuCI -> Services -> RouteX -> Components' 'Ядро sing-box ещё не установлено: установите его в LuCI -> Сервисы -> RouteX -> Компоненты')"
	fi
}

main() {
	setup_output
	parse_args "$@"
	pick_language
	: >"$LOG" 2>/dev/null || true

	detect_package_manager
	lock
	WORK=$(mktemp -d /tmp/routex-install.XXXXXX) || fail 1 "$(t 'Failed to create temporary directory' 'Не удалось создать временный каталог')"

	printf '%sRouteX%s · %s\n\n' "$C_BOLD" "$C_OFF" "$PM ($EXT)"

	if [ "$MODE" = "uninstall" ]; then
		do_uninstall
	else
		do_install_or_update
	fi

	cleanup
}

main "$@"
