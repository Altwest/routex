#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<EOF
Usage: $(basename "$0") <version> [output-directory]

Build RouteX IPK and APK packages along with release metadata:
  routex_<version>.ipk / .apk
  luci-app-routex_<version>.ipk / .apk
  luci-i18n-routex-ru_<version>.ipk / .apk
  install.sh, release.json, SHA256SUMS

The version must use x.y.z format (e.g., 3.2.2).
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if (( $# < 1 || $# > 2 )); then
  usage >&2
  exit 2
fi

RELEASE_VERSION="$1"
if (( $# == 2 )); then
  OUTPUT_DIR="$2"
else
  OUTPUT_DIR="$ROOT_DIR/dist/release"
fi

if [[ ! "$RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected release version in the form x.y.z" >&2
  exit 2
fi

DEFAULT_RELEASE_EPOCH="1798243200"
if [[ -z "${SOURCE_DATE_EPOCH:-}" ]]; then
  if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    SOURCE_DATE_EPOCH="$(git -C "$ROOT_DIR" log -1 --format=%ct 2>/dev/null || printf '%s' "$DEFAULT_RELEASE_EPOCH")"
  else
    SOURCE_DATE_EPOCH="$DEFAULT_RELEASE_EPOCH"
  fi
fi
if [[ ! "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]]; then
  echo "Expected SOURCE_DATE_EPOCH to be an unsigned integer Unix timestamp" >&2
  exit 2
fi
export SOURCE_DATE_EPOCH
export TZ=UTC
export LC_ALL=C

if [[ -z "${BUILD_DIR+x}" ]]; then
  BUILD_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/routex/build"
fi
if [[ -z "${SDK_CACHE_DIR+x}" ]]; then
  SDK_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/routex/openwrt-sdk"
fi
if [[ -z "${SDK_DIR+x}" ]]; then
  SDK_DIR="$SDK_CACHE_DIR/extracted"
fi
IPK_SDK_DEFAULT_URL="https://downloads.openwrt.org/releases/24.10.6/targets/x86/64/openwrt-sdk-24.10.6-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst"
IPK_SDK_DEFAULT_SHA256="9e398ea7efc098e4a986f97efff595e32d08c615fe356bcb3d885d7ad3a39ac0"
APK_SDK_DEFAULT_URL="https://downloads.openwrt.org/releases/25.12.3/targets/x86/64/openwrt-sdk-25.12.3-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst"
APK_SDK_DEFAULT_SHA256="70fc990b2f9a2705e8bbca610e421a55e789901d4aeba10d9fdd7c89777bf695"

IPK_SDK_URL="${IPK_SDK_URL:-$IPK_SDK_DEFAULT_URL}"
APK_SDK_URL="${APK_SDK_URL:-$APK_SDK_DEFAULT_URL}"
if [[ -z "${IPK_SDK_SHA256+x}" && "$IPK_SDK_URL" == "$IPK_SDK_DEFAULT_URL" ]]; then
  IPK_SDK_SHA256="$IPK_SDK_DEFAULT_SHA256"
fi
if [[ -z "${APK_SDK_SHA256+x}" && "$APK_SDK_URL" == "$APK_SDK_DEFAULT_URL" ]]; then
  APK_SDK_SHA256="$APK_SDK_DEFAULT_SHA256"
fi
IPK_SDK_SHA256="${IPK_SDK_SHA256:-}"
APK_SDK_SHA256="${APK_SDK_SHA256:-}"
OPENWRT_SDK_GPG_KEYRING="${OPENWRT_SDK_GPG_KEYRING:-}"
LUCI_FEED_URL="${LUCI_FEED_URL:-https://github.com/openwrt/luci.git}"
LUCI_FEED_COMMIT="${LUCI_FEED_COMMIT:-edc454743e333d836a1e13fdc51149336d68ae18}"

strip_trailing_slashes() {
  local p="$1"
  while [[ "$p" != "/" && "$p" == */ ]]; do
    p="${p%/}"
  done
  printf '%s' "$p"
}

path_has_unsafe_syntax() {
  local p="$1"
  [[ -n "$p" ]] || return 0
  if [[ "$p" == *$'\n'* || "$p" == *$'\r'* ]]; then
    return 0
  fi
  if [[ -z "${p//[[:space:]]/}" ]]; then
    return 0
  fi
  case "$p" in
    .. | ../* | */.. | */../*) return 0 ;;
  esac
  return 1
}

is_forbidden_dir() {
  local p
  p="$(strip_trailing_slashes "$1")"
  case "$p" in
    "" | "/" | "." | "/bin" | "/boot" | "/dev" | "/etc" | "/home" | "/lib" | "/lib64" | "/media" | "/mnt" | "/opt" | "/proc" | "/root" | "/run" | "/sbin" | "/srv" | "/sys" | "/tmp" | "/usr" | "/var" | "/var/run" | "/var/lock")
      return 0
      ;;
  esac
  if [[ -n "${HOME:-}" && "$p" == "$(strip_trailing_slashes "$HOME")" ]]; then
    return 0
  fi
  if [[ -n "${ROOT_DIR:-}" && "$p" == "$(strip_trailing_slashes "$ROOT_DIR")" ]]; then
    return 0
  fi
  return 1
}

canonicalize_existing_dir() {
  (CDPATH='' cd -P -- "$1" 2>/dev/null && pwd -P)
}

path_has_symlink_component() {
  local p="$1"
  local cur="" rest part

  p="$(strip_trailing_slashes "$p")"
  [[ "$p" == /* ]] || return 0
  rest="${p#/}"
  while [[ -n "$rest" ]]; do
    if [[ "$rest" == */* ]]; then
      part="${rest%%/*}"
      rest="${rest#*/}"
    else
      part="$rest"
      rest=""
    fi
    [[ -n "$part" ]] || continue
    cur="$cur/$part"
    if [[ -L "$cur" ]]; then
      return 0
    fi
    if [[ ! -e "$cur" ]]; then
      break
    fi
  done
  return 1
}

resolve_and_validate_managed_dir() {
  local label="$1" raw="$2"
  local path probe suffix canon_probe resolved

  if path_has_unsafe_syntax "$raw"; then
    echo "Refusing unsafe ${label}: empty, whitespace, or contains '..'" >&2
    return 2
  fi

  path="$(strip_trailing_slashes "$raw")"
  if [[ "$path" == "." ]]; then
    echo "Refusing unsafe ${label}: '.'" >&2
    return 2
  fi
  if [[ "$path" != /* ]]; then
    while [[ "$path" == ./* ]]; do
      path="${path#./}"
    done
    if [[ -z "$path" || "$path" == "." ]]; then
      echo "Refusing unsafe ${label}: relative current directory" >&2
      return 2
    fi
    path="$(strip_trailing_slashes "$PWD")/$path"
  fi

  if is_forbidden_dir "$path"; then
    echo "Refusing unsafe ${label}: $path" >&2
    return 2
  fi
  if path_has_symlink_component "$path"; then
    echo "Refusing symlink component in ${label}: $path" >&2
    return 2
  fi
  if [[ -e "$path" && ! -d "$path" ]]; then
    echo "Refusing non-directory for ${label}: $path" >&2
    return 2
  fi

  probe="$path"
  suffix=""
  while [[ ! -e "$probe" && ! -L "$probe" ]]; do
    suffix="${probe##*/}${suffix:+/$suffix}"
    probe="${probe%/*}"
    [[ -n "$probe" ]] || probe="/"
  done
  if [[ -L "$probe" ]]; then
    echo "Refusing ${label} under symlinked ancestor: $probe" >&2
    return 2
  fi
  canon_probe="$(canonicalize_existing_dir "$probe")" || {
    echo "Failed to resolve ${label} ancestor: $probe" >&2
    return 2
  }
  resolved="${canon_probe%/}${suffix:+/$suffix}"
  if is_forbidden_dir "$resolved"; then
    echo "Refusing unsafe resolved ${label}: $resolved" >&2
    return 2
  fi
  printf '%s\n' "$resolved"
}

validate_rm_target_under() {
  local raw_target="$1" raw_base="$2"
  local target base canon_base parent leaf canon_parent canon_target probe suffix canon_probe

  path_has_unsafe_syntax "$raw_target" && return 1
  path_has_unsafe_syntax "$raw_base" && return 1

  target="$(strip_trailing_slashes "$raw_target")"
  base="$(strip_trailing_slashes "$raw_base")"

  is_forbidden_dir "$target" && return 1
  [[ "$base" != "/" && "$target" != "$base" ]] || return 1
  [[ ! -L "$target" ]] || return 1
  [[ ! -L "$base" ]] || return 1
  path_has_symlink_component "$base" && return 1
  path_has_symlink_component "$target" && return 1

  if [[ ! -e "$base" && ! -L "$base" ]]; then
    [[ "$target" == "$base"/* ]] || return 1
    [[ ! -e "$target" && ! -L "$target" ]] || return 1
    return 0
  fi

  [[ -d "$base" ]] || return 1
  canon_base="$(canonicalize_existing_dir "$base")" || return 1
  [[ -n "$canon_base" && "$canon_base" != "/" ]] || return 1

  if [[ -e "$target" ]]; then
    if [[ -d "$target" ]]; then
      canon_target="$(canonicalize_existing_dir "$target")" || return 1
    else
      [[ "$target" == */* ]] || return 1
      parent="${target%/*}"
      [[ -n "$parent" ]] || parent="/"
      leaf="${target##*/}"
      [[ -n "$leaf" && "$leaf" != "." && "$leaf" != ".." ]] || return 1
      canon_parent="$(canonicalize_existing_dir "$parent")" || return 1
      canon_target="$canon_parent/$leaf"
    fi
    [[ "$canon_target" == "$canon_base"/* ]] || return 1
    return 0
  fi

  probe="$target"
  suffix=""
  while [[ ! -e "$probe" && ! -L "$probe" ]]; do
    [[ "$probe" == */* ]] || return 1
    leaf="${probe##*/}"
    probe="${probe%/*}"
    [[ -n "$probe" ]] || probe="/"
    suffix="${leaf}${suffix:+/$suffix}"
  done
  [[ -n "$suffix" ]] || return 1
  [[ ! -L "$probe" ]] || return 1
  canon_probe="$(canonicalize_existing_dir "$probe")" || return 1
  if [[ "$canon_probe" != "$canon_base" && "$canon_probe" != "$canon_base"/* ]]; then
    return 1
  fi
  return 0
}

safe_rm_rf_under() {
  local target="$1" base="$2"
  if ! validate_rm_target_under "$target" "$base"; then
    echo "Refusing unsafe recursive removal of '$target' (outside '$base')" >&2
    return 1
  fi
  if [[ -e "$target" ]]; then
    rm -rf -- "$target"
  fi
}

BUILD_DIR="$(resolve_and_validate_managed_dir "BUILD_DIR" "$BUILD_DIR")"
SDK_CACHE_DIR="$(resolve_and_validate_managed_dir "SDK_CACHE_DIR" "$SDK_CACHE_DIR")"
SDK_DIR="$(resolve_and_validate_managed_dir "SDK_DIR" "$SDK_DIR")"
OUTPUT_DIR="$(resolve_and_validate_managed_dir "OUTPUT_DIR" "$OUTPUT_DIR")"

MAINTAINER="${ROUTEX_MAINTAINER:-Altwest <altwest64@gmail.com>}"
PROJECT_URL="${ROUTEX_PROJECT_URL:-https://github.com/Altwest/routex}"

BACKEND_DESCRIPTION="Rule-based RouteX backend with hybrid sing-box + zapret orchestration"
APP_DESCRIPTION="Rule-based RouteX LuCI app with hybrid sing-box + zapret orchestration"
I18N_DESCRIPTION="Translation for luci-app-routex - Русский (Russian)"

BACKEND_DEPENDS_IPK="libc, ca-bundle, kmod-inet-diag, kmod-netlink-diag, kmod-tun, curl, ucode, ucode-mod-fs, ucode-mod-uci, kmod-nft-tproxy, coreutils-base64, bind-dig, nftables, kmod-nft-nat, ip-full"
BACKEND_CONFLICTS_IPK="https-dns-proxy, nextdns, luci-app-passwall, luci-app-passwall2, forkop, podkop-plus, podkop, trafira, luci-app-trafira, luci-app-trafira-warp, luci-app-routex-warp"
BACKEND_DEPENDS_APK="libc ca-bundle kmod-inet-diag kmod-netlink-diag kmod-tun curl ucode ucode-mod-fs ucode-mod-uci kmod-nft-tproxy coreutils-base64 bind-dig nftables kmod-nft-nat ip-full !https-dns-proxy !nextdns !luci-app-passwall !luci-app-passwall2 !forkop !podkop-plus !podkop !trafira !luci-app-trafira !luci-app-trafira-warp !luci-app-routex-warp"

APP_DEPENDS_IPK="libc, luci-base, routex"
APP_DEPENDS_APK="libc luci-base routex"

I18N_DEPENDS_IPK="libc, luci-app-routex"
I18N_DEPENDS_APK="libc luci-app-routex"

ensure_host_deps() {
  local missing=()
  local commands=(curl fakeroot file flock gcc git make patch perl sha256sum tar unshare zstd)
  for cmd in "${commands[@]}"; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if (( ${#missing[@]} > 0 )); then
    echo "Missing build dependencies: ${missing[*]}" >&2
    exit 1
  fi
  if ! unshare -r true >/dev/null 2>&1; then
    echo "Unprivileged user namespaces are required to build APK packages" >&2
    exit 1
  fi
}

resolve_trusted_sdk_sha256() {
  local url="$1" archive_name="$2" pinned_sha256="${3:-}"
  local sums_url="${url%/*}/sha256sums"
  local sums_sig_url="${sums_url}.asc"
  local sums_path="$SDK_CACHE_DIR/${archive_name}.sha256sums"
  local sums_sig_path="${sums_path}.asc"
  local expected=""

  if [[ -n "$pinned_sha256" ]]; then
    expected="$(printf '%s' "$pinned_sha256" | tr 'A-F' 'a-f')"
    if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
      echo "Invalid pinned SHA256 for $archive_name: $pinned_sha256" >&2
      return 1
    fi
    printf '%s\n' "$expected"
    return 0
  fi

  if [[ -n "$OPENWRT_SDK_GPG_KEYRING" ]]; then
    if [[ ! -s "$OPENWRT_SDK_GPG_KEYRING" ]]; then
      echo "OPENWRT_SDK_GPG_KEYRING does not exist or is empty: $OPENWRT_SDK_GPG_KEYRING" >&2
      return 1
    fi
    if ! command -v gpg >/dev/null 2>&1; then
      echo "gpg is required to verify $sums_sig_url with OPENWRT_SDK_GPG_KEYRING" >&2
      return 1
    fi
    mkdir -p "$SDK_CACHE_DIR"
    if [[ ! -f "$sums_path" ]]; then
      curl --http1.1 --fail --location --retry 5 --retry-delay 2 --output "$sums_path.part" "$sums_url"
      mv "$sums_path.part" "$sums_path"
    fi
    if [[ ! -f "$sums_sig_path" ]]; then
      curl --http1.1 --fail --location --retry 5 --retry-delay 2 --output "$sums_sig_path.part" "$sums_sig_url"
      mv "$sums_sig_path.part" "$sums_sig_path"
    fi
    if ! gpg --batch --no-default-keyring --keyring "$OPENWRT_SDK_GPG_KEYRING" --verify "$sums_sig_path" "$sums_path" >/dev/null 2>&1; then
      rm -f "$sums_path" "$sums_sig_path"
      echo "GPG signature verification failed for $sums_url" >&2
      return 1
    fi
    expected="$(awk -v n="$archive_name" '$2 == n || $2 == "*" n { print tolower($1); exit }' "$sums_path")"
    if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
      echo "Missing or invalid SHA256 entry for $archive_name in GPG-verified $sums_url" >&2
      return 1
    fi
    printf '%s\n' "$expected"
    return 0
  fi

  echo "Refusing unverified SDK $archive_name: provide IPK_SDK_SHA256/APK_SDK_SHA256 or OPENWRT_SDK_GPG_KEYRING to verify sha256sums.asc" >&2
  return 1
}

download_sdk_archive() {
  local url="$1"
  local pinned_sha256="${2:-}"
  local archive_name="${url##*/}"
  local archive_path="$SDK_CACHE_DIR/$archive_name"
  local expected actual

  mkdir -p "$SDK_CACHE_DIR"
  expected="$(resolve_trusted_sdk_sha256 "$url" "$archive_name" "$pinned_sha256")" || exit 1

  if [[ ! -f "$archive_path" ]]; then
    echo "Downloading SDK: $url" >&2
    local candidate_urls=()
    if [[ "$url" == https://downloads.openwrt.org/* ]]; then
      candidate_urls=(
        "${url/https:\/\/downloads.openwrt.org/https:\/\/openwrt.mirror.garr.it\/openwrt}"
        "${url/https:\/\/downloads.openwrt.org/https:\/\/mirrors.tuna.tsinghua.edu.cn\/openwrt}"
        "${url/https:\/\/downloads.openwrt.org/https:\/\/mirror-03.infra.openwrt.org}"
        "$url"
      )
    else
      candidate_urls=("$url")
    fi
    local downloaded=0 candidate
    for candidate in "${candidate_urls[@]}"; do
      echo "Trying SDK mirror: $candidate" >&2
      if curl --http1.1 --fail --location --connect-timeout 15 --speed-limit 200000 --speed-time 20 --retry 2 --retry-delay 2 --retry-all-errors -C - --output "$archive_path.part" "$candidate"; then
        downloaded=1
        break
      fi
      echo "Mirror failed or too slow, trying next: $candidate" >&2
    done
    if (( ! downloaded )); then
      rm -f "$archive_path.part"
      echo "Failed to download SDK from all mirrors: $url" >&2
      exit 1
    fi
    mv "$archive_path.part" "$archive_path"
  fi

  actual="$(sha256sum "$archive_path" | awk '{ print tolower($1) }')"
  if [[ "$actual" != "$expected" ]]; then
    rm -f "$archive_path"
    echo "SHA256 mismatch for $archive_name (expected $expected, got $actual)" >&2
    exit 1
  fi
  printf '%s\n' "$archive_path"
}

ACTIVE_SDK_TEMP_DIR=""
ACTIVE_VERIFY_IPK_DIR=""
ACTIVE_VERIFY_APK_FILE=""

cleanup_build_temps() {
  if [[ -n "${ACTIVE_SDK_TEMP_DIR:-}" && -e "$ACTIVE_SDK_TEMP_DIR" ]]; then
    safe_rm_rf_under "$ACTIVE_SDK_TEMP_DIR" "$SDK_DIR" || true
    ACTIVE_SDK_TEMP_DIR=""
  fi
  if [[ -n "${ACTIVE_VERIFY_IPK_DIR:-}" && -e "$ACTIVE_VERIFY_IPK_DIR" ]]; then
    safe_rm_rf_under "$ACTIVE_VERIFY_IPK_DIR" "${TMPDIR:-/tmp}" || true
    ACTIVE_VERIFY_IPK_DIR=""
  fi
  if [[ -n "${ACTIVE_VERIFY_APK_FILE:-}" && -f "$ACTIVE_VERIFY_APK_FILE" ]]; then
    rm -f -- "$ACTIVE_VERIFY_APK_FILE" || true
    ACTIVE_VERIFY_APK_FILE=""
  fi
}

trap cleanup_build_temps EXIT
trap 'cleanup_build_temps; exit 130' INT
trap 'cleanup_build_temps; exit 143' TERM

extract_sdk() {
  local kind="$1" archive_path="$2" sdk_url="$3" expected_sha256="${4:-}"
  case "$kind" in
    ipk | apk) ;;
    *)
      echo "Refusing invalid SDK kind: $kind" >&2
      return 1
      ;;
  esac
  local expected_norm
  expected_norm="$(printf '%s' "$expected_sha256" | tr 'A-F' 'a-f')"
  if [[ ! "$expected_norm" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Refusing to extract SDK without verified SHA256: $archive_path" >&2
    return 1
  fi

  local destination="$SDK_DIR/$kind"
  local marker_file="$destination/.routex-sdk-id"
  local expected_marker="url=${sdk_url}"$'\n'"sha256=${expected_norm}"
  local temp_dir extracted_root actual_sha256

  mkdir -p "$SDK_DIR"
  if [[ -d "$destination" && -f "$marker_file" ]] && [[ "$(cat "$marker_file")" == "$expected_marker" ]]; then
    printf '%s\n' "$destination"
    return 0
  fi

  actual_sha256="$(sha256sum "$archive_path" | awk '{ print tolower($1) }')"
  if [[ "$actual_sha256" != "$expected_norm" ]]; then
    echo "Refusing to extract SDK archive with mismatched SHA256: $archive_path" >&2
    return 1
  fi

  safe_rm_rf_under "$destination" "$SDK_DIR"
  temp_dir="$(mktemp -d "$SDK_DIR/.${kind}.XXXXXX")"
  ACTIVE_SDK_TEMP_DIR="$temp_dir"
  tar --zstd -xf "$archive_path" -C "$temp_dir"
  extracted_root="$(find "$temp_dir" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  mv "$extracted_root" "$destination"
  rm -f "$destination/.routex-sdk-url"
  printf '%s\n' "$expected_marker" > "$marker_file"
  rmdir "$temp_dir" 2>/dev/null || true
  ACTIVE_SDK_TEMP_DIR=""
  printf '%s\n' "$destination"
}

ensure_po2lmo() {
  local ipk_sdk_dir="$1"
  local expected_sdk_sha256="${2:-}"
  local po2lmo_bin="$ipk_sdk_dir/staging_dir/hostpkg/bin/po2lmo"
  local sdk_marker="$ipk_sdk_dir/.routex-sdk-id"
  local luci_dir="$ipk_sdk_dir/feeds/luci"
  local luci_src_dir="$luci_dir/modules/luci-base/src"
  local po2lmo_marker="$luci_src_dir/.routex-po2lmo-commit"
  local actual_luci_commit="" need_fetch=0 dirty_tree=0

  if [[ -x "$po2lmo_bin" && ! -L "$po2lmo_bin" ]]; then
    if [[ -f "$sdk_marker" ]] && grep -Eq '^sha256=[0-9a-f]{64}$' "$sdk_marker"; then
      if [[ -z "$expected_sdk_sha256" ]] || grep -Fqx "sha256=$(printf '%s' "$expected_sdk_sha256" | tr 'A-F' 'a-f')" "$sdk_marker"; then
        printf '%s\n' "$po2lmo_bin"
        return 0
      fi
    fi
    echo "Refusing unverified SDK-bundled po2lmo (missing or mismatched .routex-sdk-id in $ipk_sdk_dir)" >&2
    exit 1
  fi

  if [[ ! "$LUCI_FEED_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
    echo "Refusing unpinned or invalid LUCI_FEED_COMMIT: ${LUCI_FEED_COMMIT:-<empty>}" >&2
    exit 1
  fi

  actual_luci_commit="$(git -C "$luci_dir" rev-parse HEAD 2>/dev/null || true)"
  if [[ ! -f "$luci_src_dir/po2lmo.c" || "$actual_luci_commit" != "$LUCI_FEED_COMMIT" ]]; then
    need_fetch=1
  elif ! git -C "$luci_dir" diff --quiet HEAD -- 2>/dev/null || ! git -C "$luci_dir" diff --cached --quiet -- 2>/dev/null; then
    dirty_tree=1
    need_fetch=1
  fi

  if (( need_fetch )); then
    (
      cd "$ipk_sdk_dir"
      safe_rm_rf_under "$luci_dir" "$ipk_sdk_dir"
      mkdir -p feeds/luci
      if git -C feeds/luci init -q \
        && git -C feeds/luci remote add origin "$LUCI_FEED_URL" \
        && git -C feeds/luci fetch --depth 1 origin "$LUCI_FEED_COMMIT" >&2 \
        && git -C feeds/luci checkout --detach FETCH_HEAD >&2; then
        :
      else
        safe_rm_rf_under "$luci_dir" "$ipk_sdk_dir"
        if [[ -x ./scripts/feeds ]]; then
          ./scripts/feeds update luci >&2 || true
          if [[ "$(git -C feeds/luci rev-parse HEAD 2>/dev/null || true)" != "$LUCI_FEED_COMMIT" ]]; then
            git -C feeds/luci fetch --depth 1 origin "$LUCI_FEED_COMMIT" >&2 || true
            git -C feeds/luci checkout --detach "$LUCI_FEED_COMMIT" >&2 || true
          fi
        fi
      fi
    )
  fi

  actual_luci_commit="$(git -C "$luci_dir" rev-parse HEAD 2>/dev/null || true)"
  if [[ "$actual_luci_commit" != "$LUCI_FEED_COMMIT" ]]; then
    echo "LuCI feed revision mismatch (expected $LUCI_FEED_COMMIT, got ${actual_luci_commit:-none}); refusing to build po2lmo" >&2
    exit 1
  fi
  if ! git -C "$luci_dir" diff --quiet HEAD -- 2>/dev/null || ! git -C "$luci_dir" diff --cached --quiet -- 2>/dev/null; then
    echo "LuCI feed working tree is dirty at $LUCI_FEED_COMMIT; refusing to build po2lmo" >&2
    exit 1
  fi

  if (( ! need_fetch && ! dirty_tree )) && [[ -x "$luci_src_dir/po2lmo" && ! -L "$luci_src_dir/po2lmo" && -f "$po2lmo_marker" ]] && [[ "$(cat "$po2lmo_marker")" == "$LUCI_FEED_COMMIT" ]]; then
    printf '%s\n' "$luci_src_dir/po2lmo"
    return 0
  fi

  rm -f "$luci_src_dir/po2lmo" "$luci_src_dir"/*.o "$po2lmo_marker"
  make -C "$luci_src_dir" po2lmo >&2
  printf '%s\n' "$LUCI_FEED_COMMIT" > "$po2lmo_marker"
  printf '%s\n' "$luci_src_dir/po2lmo"
}

make_dir() {
  mkdir -p "$1"
}

normalize_package_root_modes() {
  local package_root="$1"
  find "$package_root" -type d -exec chmod 0755 {} +
  find "$package_root" -type f -exec chmod 0644 {} +
  if [[ -n "$(find "$package_root" \( -type d ! -perm 0755 -o -type f ! -perm 0644 \) -print -quit)" ]]; then
    echo "Cannot set package file modes in $package_root; use a native Linux BUILD_DIR" >&2
    exit 1
  fi
}

build_backend_root() {
  local output_root="$1"
  safe_rm_rf_under "$output_root" "$BUILD_DIR/manual"
  make_dir "$output_root/etc/init.d"
  make_dir "$output_root/etc/config"
  make_dir "$output_root/usr/bin"
  make_dir "$output_root/usr/lib/routex"
  make_dir "$output_root/usr/share/routex"

  install -m 0755 "$ROOT_DIR/routex/files/etc/init.d/routex" "$output_root/etc/init.d/routex"
  install -m 0600 "$ROOT_DIR/routex/files/etc/config/routex" "$output_root/etc/config/routex"
  install -m 0755 "$ROOT_DIR/routex/files/usr/bin/routex" "$output_root/usr/bin/routex"
  install -m 0755 "$ROOT_DIR/routex/files/usr/bin/routex-backup" "$output_root/usr/bin/routex-backup"
  install -m 0755 "$ROOT_DIR/routex/files/usr/bin/routex-config" "$output_root/usr/bin/routex-config"
  install -m 0755 "$ROOT_DIR/routex/files/usr/bin/routex-read" "$output_root/usr/bin/routex-read"
  cp -a "$ROOT_DIR/routex/files/usr/lib/routex/." "$output_root/usr/lib/routex/"
  install -m 0644 "$ROOT_DIR/routex/files/usr/share/routex/gaming-presets.json" "$output_root/usr/share/routex/gaming-presets.json"
  install -m 0644 "$ROOT_DIR/routex/files/usr/share/routex/service-check-profiles.json" "$output_root/usr/share/routex/service-check-profiles.json"

  local pubkey_src=""
  pubkey_src="$(resolve_release_pubkey "$BUILD_DIR/derived-signing.pub")"
  if [[ -n "$pubkey_src" && "${ROUTEX_EMBED_PUBKEY_IN_PACKAGE:-1}" != "0" ]]; then
    make_dir "$output_root/etc/routex"
    install -m 0644 "$pubkey_src" "$output_root/etc/routex/release-signing.pub"
  fi

  sed -i -e "s/env(\"ROUTEX_VERSION\", \"[^\"]*\")/env(\"ROUTEX_VERSION\", \"${RELEASE_VERSION}\")/g" \
    "$output_root/usr/lib/routex/core/constants.uc"

  normalize_package_root_modes "$output_root"
  chmod 0600 "$output_root/etc/config/routex"
  chmod 0755 \
    "$output_root/etc/init.d/routex" \
    "$output_root/usr/bin/routex" \
    "$output_root/usr/bin/routex-backup" \
    "$output_root/usr/bin/routex-config" \
    "$output_root/usr/bin/routex-read"
}

build_app_root() {
  local output_root="$1"
  safe_rm_rf_under "$output_root" "$BUILD_DIR/manual"
  make_dir "$output_root/www"

  cp -a "$ROOT_DIR/luci-app-routex/htdocs/." "$output_root/www/"
  cp -a "$ROOT_DIR/luci-app-routex/root/." "$output_root/"
  sed -i -e "s/var \\\$=\"routex\",ns=\"[^\"]*\"/var \\\$=\"routex\",ns=\"${RELEASE_VERSION}\"/g" \
    "$output_root/www/luci-static/resources/view/routex/main.js"

  normalize_package_root_modes "$output_root"
  find "$output_root/etc/uci-defaults" -type f -exec chmod 0755 {} + 2>/dev/null || true
  [ ! -f "$output_root/etc/config/routex" ] || chmod 0600 "$output_root/etc/config/routex"
}

build_i18n_root() {
  local output_root="$1"
  local po2lmo_bin="$2"
  local lmo_path="$output_root/usr/lib/lua/luci/i18n/routex.ru.lmo"

  safe_rm_rf_under "$output_root" "$BUILD_DIR/manual"
  make_dir "$output_root/etc/uci-defaults"
  make_dir "$(dirname "$lmo_path")"

  cat > "$output_root/etc/uci-defaults/luci-i18n-routex-ru" <<'EOF'
uci set luci.languages.ru='Русский (Russian)'; uci commit luci
EOF

  "$po2lmo_bin" "$ROOT_DIR/luci-app-routex/po/ru/routex.po" "$lmo_path"

  normalize_package_root_modes "$output_root"
  find "$output_root/etc/uci-defaults" -type f -exec chmod 0755 {} + 2>/dev/null || true
  [ ! -f "$output_root/etc/config/routex" ] || chmod 0600 "$output_root/etc/config/routex"
}

generate_apk_metadata_files() {
  local package_name="$1" package_root="$2" conffile_path="${3:-}"
  local list_file="$package_root/lib/apk/packages/${package_name}.list"

  make_dir "$(dirname "$list_file")"
  (
    cd "$package_root"
    find . -type f ! -path './lib/apk/packages/*' | LC_ALL=C sort | sed 's#^\./#/#'
  ) > "$list_file"

  if [[ -n "$conffile_path" ]]; then
    local conffiles_file="$package_root/lib/apk/packages/${package_name}.conffiles"
    local conffiles_static_file="$package_root/lib/apk/packages/${package_name}.conffiles_static"
    local hash_value
    hash_value="$(sha256sum "$package_root$conffile_path" | awk '{print $1}')"
    printf '%s\n' "$conffile_path" > "$conffiles_file"
    printf '%s %s\n' "$conffile_path" "$hash_value" > "$conffiles_static_file"
  fi

  if [[ "$package_name" == "routex" ]]; then
    printf 'routexbyedpi:routexbyedpi\n' > "$package_root/lib/apk/packages/${package_name}.rusers"
  fi
}

installed_size_bytes() {
  du -sk "$1" | awk '{print $1 * 1024}'
}

write_backend_ipk_control() {
  local control_dir="$1" installed_size="$2"
  safe_rm_rf_under "$control_dir" "$BUILD_DIR/manual"
  make_dir "$control_dir"

  cat > "$control_dir/control" <<EOF
Package: routex
Version: ${RELEASE_VERSION}
Depends: ${BACKEND_DEPENDS_IPK}
Conflicts: ${BACKEND_CONFLICTS_IPK}
Require-User: routexbyedpi:routexbyedpi
License: GPL-2.0-or-later
Section: net
URL: ${PROJECT_URL}
Maintainer: ${MAINTAINER}
Architecture: all
Installed-Size: ${installed_size}
Description: ${BACKEND_DESCRIPTION}
EOF

  cat > "$control_dir/conffiles" <<'EOF'
/etc/config/routex
EOF

  cat > "$control_dir/postinst" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="routex"
add_group_and_user
if ! group_exists "routexbyedpi"; then
	_rx_gid="$(group_add_next "routexbyedpi")"
else
	_rx_gid="$(awk -F: '$1 == "routexbyedpi" { print $3; exit }' "${IPKG_INSTROOT}/etc/group" 2>/dev/null)"
fi
if ! user_exists "routexbyedpi"; then
	user_add "routexbyedpi" "" "${_rx_gid}"
fi
group_add_user "routexbyedpi" "routexbyedpi"
[ -n "${IPKG_INSTROOT}" ] && exit 0
ROUTEX_LIB=/usr/lib/routex ucode -L /usr/lib/routex /usr/lib/routex/config/migration.uc migrate || exit $?
/usr/bin/routex package_postinst
EOF

  cat > "$control_dir/prerm" <<'EOF'
#!/usr/bin/ucode

if (getenv("IPKG_INSTROOT") == null || getenv("IPKG_INSTROOT") == "")
	system("/usr/bin/routex package_prerm " + (ARGV[0] || "") + " >/dev/null 2>&1");

exit(0);
EOF

  cat > "$control_dir/postrm" <<'EOF'
#!/bin/sh
[ "${1:-remove}" = "remove" ] || exit 0
for d in "${IPKG_INSTROOT}/usr/lib/routex" "${IPKG_INSTROOT}/usr/share/routex"; do
	[ -d "$d" ] && find "$d" -depth -type d -exec rmdir {} + 2>/dev/null || true
done
exit 0
EOF

  chmod 0755 "$control_dir/postinst" "$control_dir/prerm" "$control_dir/postrm"
}

write_app_ipk_control() {
  local control_dir="$1" installed_size="$2"
  safe_rm_rf_under "$control_dir" "$BUILD_DIR/manual"
  make_dir "$control_dir"

  cat > "$control_dir/control" <<EOF
Package: luci-app-routex
Version: ${RELEASE_VERSION}
Depends: ${APP_DEPENDS_IPK}
License: GPL-2.0-or-later
Section: luci
URL: ${PROJECT_URL}
Maintainer: ${MAINTAINER}
Architecture: all
Installed-Size: ${installed_size}
Description: ${APP_DESCRIPTION}
EOF

  cat > "$control_dir/postinst" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_postinst $0 $@
EOF

  cat > "$control_dir/prerm" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_prerm $0 $@
EOF

  chmod 0755 "$control_dir/postinst" "$control_dir/prerm"
}

write_i18n_ipk_control() {
  local control_dir="$1" installed_size="$2"
  safe_rm_rf_under "$control_dir" "$BUILD_DIR/manual"
  make_dir "$control_dir"

  cat > "$control_dir/control" <<EOF
Package: luci-i18n-routex-ru
Version: ${RELEASE_VERSION}
Depends: ${I18N_DEPENDS_IPK}
License: GPL-2.0-or-later
Section: luci
URL: ${PROJECT_URL}
Maintainer: ${MAINTAINER}
Architecture: all
Installed-Size: ${installed_size}
Description: ${I18N_DESCRIPTION}
EOF

  cat > "$control_dir/postinst" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_postinst $0 $@
EOF

  cat > "$control_dir/prerm" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_prerm $0 $@
EOF

  chmod 0755 "$control_dir/postinst" "$control_dir/prerm"
}

normalize_package_timestamps() {
  local target_dir="$1"
  [[ -d "$target_dir" ]] || return 0
  find "$target_dir" -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
}

build_ipk_package() {
  local ipkg_build_bin="$1" package_name="$2" data_root="$3" control_root="$4" output_file="$5"
  local build_dir="$BUILD_DIR/manual/ipk-${package_name}"
  local package_root="$build_dir/pkg"
  local built_file

  safe_rm_rf_under "$build_dir" "$BUILD_DIR/manual"
  make_dir "$package_root/CONTROL"
  cp -a "$data_root/." "$package_root/"
  cp -a "$control_root/." "$package_root/CONTROL/"
  normalize_package_timestamps "$package_root"

  rm -f "$output_file"
  # shellcheck disable=SC2016
  LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" fakeroot sh -c '
    chown -R 0:0 "$1"
    exec "$2" "$1" "$3"
  ' sh "$package_root" "$ipkg_build_bin" "$build_dir" >/dev/null

  built_file="$build_dir/${package_name}_${RELEASE_VERSION}_all.ipk"
  [[ -f "$built_file" ]] || { echo "Expected IPK artifact not found: $built_file" >&2; exit 1; }
  mv "$built_file" "$output_file"
}

write_backend_apk_scripts() {
  local scripts_dir="$1"
  safe_rm_rf_under "$scripts_dir" "$BUILD_DIR/manual"
  make_dir "$scripts_dir"

  cat > "$scripts_dir/backend-pre-install.sh" <<'EOF'
#!/bin/sh
exit 0
EOF

  cat > "$scripts_dir/backend-post-install.sh" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="routex"
add_group_and_user
if ! group_exists "routexbyedpi"; then
	_rx_gid="$(group_add_next "routexbyedpi")"
else
	_rx_gid="$(awk -F: '$1 == "routexbyedpi" { print $3; exit }' "${IPKG_INSTROOT}/etc/group" 2>/dev/null)"
fi
if ! user_exists "routexbyedpi"; then
	user_add "routexbyedpi" "" "${_rx_gid}"
fi
group_add_user "routexbyedpi" "routexbyedpi"
[ -n "${IPKG_INSTROOT}" ] && exit 0
ROUTEX_LIB=/usr/lib/routex ucode -L /usr/lib/routex /usr/lib/routex/config/migration.uc migrate || exit $?
/usr/bin/routex package_postinst
EOF

  cat > "$scripts_dir/backend-pre-deinstall.sh" <<'EOF'
#!/usr/bin/ucode
if (getenv("IPKG_INSTROOT") == null || getenv("IPKG_INSTROOT") == "")
	system("/usr/bin/routex package_prerm remove >/dev/null 2>&1");
exit(0);
EOF

  cat > "$scripts_dir/backend-pre-upgrade.sh" <<'EOF'
#!/usr/bin/ucode
if (getenv("IPKG_INSTROOT") == null || getenv("IPKG_INSTROOT") == "")
	system("/usr/bin/routex package_prerm upgrade >/dev/null 2>&1");
exit(0);
EOF

  cat > "$scripts_dir/backend-post-upgrade.sh" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="routex"
add_group_and_user
if ! group_exists "routexbyedpi"; then
	_rx_gid="$(group_add_next "routexbyedpi")"
else
	_rx_gid="$(awk -F: '$1 == "routexbyedpi" { print $3; exit }' "${IPKG_INSTROOT}/etc/group" 2>/dev/null)"
fi
if ! user_exists "routexbyedpi"; then
	user_add "routexbyedpi" "" "${_rx_gid}"
fi
group_add_user "routexbyedpi" "routexbyedpi"
[ -n "${IPKG_INSTROOT}" ] && exit 0
ROUTEX_LIB=/usr/lib/routex ucode -L /usr/lib/routex /usr/lib/routex/config/migration.uc migrate || exit $?
/usr/bin/routex package_postinst
EOF

  chmod 0755 "$scripts_dir"/backend-*.sh
}

write_app_apk_scripts() {
  local scripts_dir="$1"
  make_dir "$scripts_dir"

  cat > "$scripts_dir/app-pre-install.sh" <<'EOF'
#!/bin/sh
exit 0
EOF
  cat > "$scripts_dir/app-post-install.sh" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-routex"
default_postinst
EOF
  cat > "$scripts_dir/app-pre-deinstall.sh" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-routex"
default_prerm
EOF
  cat > "$scripts_dir/app-pre-upgrade.sh" <<'EOF'
#!/bin/sh
exit 0
EOF
  cat > "$scripts_dir/app-post-upgrade.sh" <<'EOF'
#!/bin/sh
export PKG_UPGRADE=1
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-routex"
default_postinst
EOF

  chmod 0755 "$scripts_dir"/app-*.sh
}

write_i18n_apk_scripts() {
  local scripts_dir="$1"
  make_dir "$scripts_dir"

  cat > "$scripts_dir/i18n-pre-install.sh" <<'EOF'
#!/bin/sh
exit 0
EOF
  cat > "$scripts_dir/i18n-post-install.sh" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-i18n-routex-ru"
default_postinst
EOF
  cat > "$scripts_dir/i18n-pre-deinstall.sh" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-i18n-routex-ru"
default_prerm
EOF
  cat > "$scripts_dir/i18n-pre-upgrade.sh" <<'EOF'
#!/bin/sh
exit 0
EOF
  cat > "$scripts_dir/i18n-post-upgrade.sh" <<'EOF'
#!/bin/sh
export PKG_UPGRADE=1
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="luci-i18n-routex-ru"
default_postinst
EOF

  chmod 0755 "$scripts_dir"/i18n-*.sh
}

build_apk_package() {
  local apk_bin="$1" package_name="$2" package_version="$3" description="$4"
  local depends="$5" files_root="$6" scripts_dir="$7" script_prefix="$8" output_file="$9"
  local temp_root="$BUILD_DIR/manual/${package_name}.apk-root"
  local temp_scripts="$BUILD_DIR/manual/${package_name}.apk-scripts"
  local build_epoch="$SOURCE_DATE_EPOCH"

  safe_rm_rf_under "$temp_root" "$BUILD_DIR/manual"
  safe_rm_rf_under "$temp_scripts" "$BUILD_DIR/manual"
  cp -a "$files_root" "$temp_root"
  cp -a "$scripts_dir" "$temp_scripts"
  normalize_package_timestamps "$temp_root"
  normalize_package_timestamps "$temp_scripts"

  # shellcheck disable=SC2016
  LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="$build_epoch" unshare -r sh -c '
    chown -R 0:0 "$1" "$2"
    shift 2
    exec "$@"
  ' sh "$temp_root" "$temp_scripts" \
    "$apk_bin" mkpkg \
    --files "$temp_root" \
    --output "$output_file" \
    -I "name:${package_name}" \
    -I "version:${package_version}" \
    -I "build-time:${build_epoch}" \
    -I "description:${description}" \
    -I "arch:noarch" \
    -I "license:GPL-2.0-or-later" \
    -I "origin:routex" \
    -I "maintainer:${MAINTAINER}" \
    -I "url:${PROJECT_URL}" \
    -I "depends:${depends}" \
    -s "pre-install:${temp_scripts}/${script_prefix}-pre-install.sh" \
    -s "post-install:${temp_scripts}/${script_prefix}-post-install.sh" \
    -s "pre-deinstall:${temp_scripts}/${script_prefix}-pre-deinstall.sh" \
    -s "pre-upgrade:${temp_scripts}/${script_prefix}-pre-upgrade.sh" \
    -s "post-upgrade:${temp_scripts}/${script_prefix}-post-upgrade.sh"
}

verify_ipk_metadata() {
  local package_file="$1" expected_package="$2" expected_version="$3"
  local tmp_dir rc=0
  tmp_dir="$(mktemp -d)"
  ACTIVE_VERIFY_IPK_DIR="$tmp_dir"
  if ! tar -xzf "$package_file" -C "$tmp_dir" \
    || ! tar -xzf "$tmp_dir/control.tar.gz" -C "$tmp_dir" \
    || ! grep -q "^Package: ${expected_package}$" "$tmp_dir/control" \
    || ! grep -q "^Version: ${expected_version}$" "$tmp_dir/control"; then
    rc=1
  fi
  safe_rm_rf_under "$tmp_dir" "${TMPDIR:-/tmp}" || true
  ACTIVE_VERIFY_IPK_DIR=""
  return "$rc"
}

verify_apk_metadata() {
  local apk_bin="$1" package_file="$2" expected_package="$3" expected_version="$4"
  local dump_file rc=0
  dump_file="$(mktemp)"
  ACTIVE_VERIFY_APK_FILE="$dump_file"
  if ! "$apk_bin" adbdump "$package_file" > "$dump_file" \
    || ! grep -q "^  name: ${expected_package}$" "$dump_file" \
    || ! grep -q "^  version: ${expected_version}$" "$dump_file"; then
    rc=1
  fi
  rm -f -- "$dump_file" || true
  ACTIVE_VERIFY_APK_FILE=""
  return "$rc"
}

resolve_host_usign() {
  local ipk_sdk_dir="${1:-}" apk_sdk_dir="${2:-}"
  if command -v usign >/dev/null 2>&1; then
    command -v usign
    return 0
  fi
  local candidate
  for candidate in \
    "$ipk_sdk_dir/staging_dir/host/bin/usign" \
    "$apk_sdk_dir/staging_dir/host/bin/usign"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

embed_pubkey_in_installer() {
  local installer_path="$1" pubkey_path="$2"
  perl -0777 -i -e '
    my $key_file = shift @ARGV;
    open my $fh, "<", $key_file or die "open $key_file: $!";
    local $/;
    my $key = <$fh>;
    close $fh;
    $key =~ s/\r//g;
    $key =~ s/\s+\z//;
    $key =~ s/'\''/'\''"'\''"'\''/g;
    my $repl = "ROUTEX_EMBEDDED_SIGNING_PUBKEY='\''" . $key . "'\''";
    while (<>) {
      s/^ROUTEX_EMBEDDED_SIGNING_PUBKEY=""$/$repl/m or die "ROUTEX_EMBEDDED_SIGNING_PUBKEY placeholder not found";
      print;
    }
  ' "$pubkey_path" "$installer_path"
}

resolve_release_pubkey() {
  local derived_out="${1:-$BUILD_DIR/derived-signing.pub}"
  local pubkey_src=""
  if [[ -n "${ROUTEX_SIGNING_PUBKEY:-}" ]]; then
    if [[ ! -s "${ROUTEX_SIGNING_PUBKEY}" ]]; then
      echo "ROUTEX_SIGNING_PUBKEY does not exist or is empty: ${ROUTEX_SIGNING_PUBKEY}" >&2
      return 1
    fi
    pubkey_src="${ROUTEX_SIGNING_PUBKEY}"
  elif [[ -s "$ROOT_DIR/routex/files/etc/routex/release-signing.pub" ]]; then
    pubkey_src="$ROOT_DIR/routex/files/etc/routex/release-signing.pub"
  fi

  if [[ -z "$pubkey_src" && -n "${ROUTEX_SIGNING_SECRET_KEY:-}" ]]; then
    if [[ ! -s "${ROUTEX_SIGNING_SECRET_KEY}" ]]; then
      echo "ROUTEX_SIGNING_SECRET_KEY does not exist or is empty: ${ROUTEX_SIGNING_SECRET_KEY}" >&2
      return 1
    fi
    if grep -q 'BEGIN .*PRIVATE KEY' "${ROUTEX_SIGNING_SECRET_KEY}" 2>/dev/null; then
      if ! command -v openssl >/dev/null 2>&1; then
        echo "openssl is required to derive PEM public key from ROUTEX_SIGNING_SECRET_KEY" >&2
        return 1
      fi
      mkdir -p "$(dirname "$derived_out")"
      openssl pkey -in "${ROUTEX_SIGNING_SECRET_KEY}" -pubout -out "$derived_out" >/dev/null 2>&1 || {
        echo "Failed to derive PEM public key from ROUTEX_SIGNING_SECRET_KEY" >&2
        return 1
      }
      pubkey_src="$derived_out"
    else
      echo "usign secret key requires ROUTEX_SIGNING_PUBKEY (or routex/files/etc/routex/release-signing.pub)" >&2
      return 1
    fi
  fi

  if [[ -n "$pubkey_src" && "${ROUTEX_EMBED_PUBKEY_IN_PACKAGE:-1}" != "0" && -z "${ROUTEX_SIGNING_SECRET_KEY:-}" ]]; then
    echo "Refusing to embed signing public key without ROUTEX_SIGNING_SECRET_KEY (release would lack SHA256SUMS.sig)" >&2
    return 1
  fi

  printf '%s\n' "$pubkey_src"
}

write_release_files() {
  local output_dir="$1" ipk_sdk_dir="${2:-}" apk_sdk_dir="${3:-}"
  local pubkey_src=""
  pubkey_src="$(resolve_release_pubkey "$BUILD_DIR/derived-signing.pub")"

  install -m 0644 "$ROOT_DIR/install.sh" "$output_dir/install.sh"
  if [[ -n "$pubkey_src" ]]; then
    install -m 0644 "$pubkey_src" "$output_dir/release-signing.pub"
    if [[ "${ROUTEX_EMBED_PUBKEY_IN_PACKAGE:-1}" != "0" ]]; then
      embed_pubkey_in_installer "$output_dir/install.sh" "$pubkey_src"
    fi
  fi

  cat > "$output_dir/release.json" <<EOF
{
  "schema": 1,
  "name": "routex",
  "version": "${RELEASE_VERSION}",
  "tag": "${RELEASE_VERSION}",
  "page": "${PROJECT_URL}/releases/tag/${RELEASE_VERSION}"
}
EOF
  (
    cd "$output_dir"
    local sum_files=(routex_* luci-app-routex_* luci-i18n-routex-ru_* install.sh release.json)
    if [[ -f release-signing.pub ]]; then
      sum_files+=(release-signing.pub)
    fi
    sha256sum "${sum_files[@]}" > SHA256SUMS
  )

  if [[ -n "${ROUTEX_SIGNING_SECRET_KEY:-}" ]]; then
    if [[ ! -s "${ROUTEX_SIGNING_SECRET_KEY}" ]]; then
      echo "ROUTEX_SIGNING_SECRET_KEY does not exist or is empty: ${ROUTEX_SIGNING_SECRET_KEY}" >&2
      exit 1
    fi
    local usign_bin="" verify_pubkey="${ROUTEX_SIGNING_VERIFY_PUBKEY:-$pubkey_src}"
    if grep -q 'BEGIN .*PRIVATE KEY' "${ROUTEX_SIGNING_SECRET_KEY}" 2>/dev/null; then
      openssl dgst -sha256 -sign "${ROUTEX_SIGNING_SECRET_KEY}" -out "$output_dir/SHA256SUMS.sig" "$output_dir/SHA256SUMS"
      openssl dgst -sha256 -verify "$verify_pubkey" -signature "$output_dir/SHA256SUMS.sig" "$output_dir/SHA256SUMS" >/dev/null
    else
      usign_bin="$(resolve_host_usign "$ipk_sdk_dir" "$apk_sdk_dir" || true)"
      if [[ -z "$usign_bin" ]]; then
        echo "usign binary not found (checked PATH and OpenWrt SDKs)" >&2
        exit 1
      fi
      "$usign_bin" -S -m "$output_dir/SHA256SUMS" -s "${ROUTEX_SIGNING_SECRET_KEY}" -x "$output_dir/SHA256SUMS.sig"
      "$usign_bin" -V -m "$output_dir/SHA256SUMS" -x "$output_dir/SHA256SUMS.sig" -p "$verify_pubkey" >/dev/null
    fi
    chmod 0644 "$output_dir/SHA256SUMS.sig"
  fi
}

main() {
  local ipk_archive apk_archive ipk_sdk_dir apk_sdk_dir po2lmo_bin ipkg_build_bin apk_bin
  local manual_root="$BUILD_DIR/manual"
  local backend_root="$manual_root/backend-root"
  local app_root="$manual_root/app-root"
  local i18n_root="$manual_root/i18n-root"
  local backend_control="$manual_root/backend-ipk-control"
  local app_control="$manual_root/app-ipk-control"
  local i18n_control="$manual_root/i18n-ipk-control"
  local apk_scripts="$manual_root/apk-scripts"

  ensure_host_deps
  mkdir -p "$BUILD_DIR" "$SDK_CACHE_DIR" "$OUTPUT_DIR"
  exec 9>"$SDK_CACHE_DIR/.build.lock"
  if ! flock -n 9; then
    echo "Another RouteX package build is already running" >&2
    exit 1
  fi

  rm -f "$OUTPUT_DIR"/routex_* "$OUTPUT_DIR"/luci-app-routex_* "$OUTPUT_DIR"/luci-i18n-routex-ru_* \
    "$OUTPUT_DIR/install.sh" "$OUTPUT_DIR/release.json" "$OUTPUT_DIR/SHA256SUMS" \
    "$OUTPUT_DIR/SHA256SUMS.sig" "$OUTPUT_DIR/release-signing.pub"

  local ipk_sdk_sha256 apk_sdk_sha256
  ipk_sdk_sha256="$(resolve_trusted_sdk_sha256 "$IPK_SDK_URL" "${IPK_SDK_URL##*/}" "$IPK_SDK_SHA256")"
  apk_sdk_sha256="$(resolve_trusted_sdk_sha256 "$APK_SDK_URL" "${APK_SDK_URL##*/}" "$APK_SDK_SHA256")"
  ipk_archive="$(download_sdk_archive "$IPK_SDK_URL" "$ipk_sdk_sha256")"
  apk_archive="$(download_sdk_archive "$APK_SDK_URL" "$apk_sdk_sha256")"
  ipk_sdk_dir="$(extract_sdk ipk "$ipk_archive" "$IPK_SDK_URL" "$ipk_sdk_sha256")"
  apk_sdk_dir="$(extract_sdk apk "$apk_archive" "$APK_SDK_URL" "$apk_sdk_sha256")"

  po2lmo_bin="$(ensure_po2lmo "$ipk_sdk_dir" "$ipk_sdk_sha256")"
  ipkg_build_bin="$ipk_sdk_dir/scripts/ipkg-build"
  apk_bin="$apk_sdk_dir/staging_dir/host/bin/apk"
  [[ -x "$ipkg_build_bin" ]] || { echo "ipkg-build not found at $ipkg_build_bin" >&2; exit 1; }
  [[ -x "$apk_bin" ]] || { echo "apk host tool not found at $apk_bin" >&2; exit 1; }

  build_backend_root "$backend_root"
  build_app_root "$app_root"
  build_i18n_root "$i18n_root" "$po2lmo_bin"

  write_backend_ipk_control "$backend_control" "$(installed_size_bytes "$backend_root")"
  write_app_ipk_control "$app_control" "$(installed_size_bytes "$app_root")"
  write_i18n_ipk_control "$i18n_control" "$(installed_size_bytes "$i18n_root")"

  build_ipk_package "$ipkg_build_bin" "routex" "$backend_root" "$backend_control" "$OUTPUT_DIR/routex_${RELEASE_VERSION}.ipk"
  build_ipk_package "$ipkg_build_bin" "luci-app-routex" "$app_root" "$app_control" "$OUTPUT_DIR/luci-app-routex_${RELEASE_VERSION}.ipk"
  build_ipk_package "$ipkg_build_bin" "luci-i18n-routex-ru" "$i18n_root" "$i18n_control" "$OUTPUT_DIR/luci-i18n-routex-ru_${RELEASE_VERSION}.ipk"

  generate_apk_metadata_files "routex" "$backend_root" "/etc/config/routex"
  generate_apk_metadata_files "luci-app-routex" "$app_root"
  generate_apk_metadata_files "luci-i18n-routex-ru" "$i18n_root"
  write_backend_apk_scripts "$apk_scripts"
  write_app_apk_scripts "$apk_scripts"
  write_i18n_apk_scripts "$apk_scripts"

  build_apk_package "$apk_bin" "routex" "$RELEASE_VERSION" "$BACKEND_DESCRIPTION" "$BACKEND_DEPENDS_APK" "$backend_root" "$apk_scripts" "backend" "$OUTPUT_DIR/routex_${RELEASE_VERSION}.apk"
  build_apk_package "$apk_bin" "luci-app-routex" "$RELEASE_VERSION" "$APP_DESCRIPTION" "$APP_DEPENDS_APK" "$app_root" "$apk_scripts" "app" "$OUTPUT_DIR/luci-app-routex_${RELEASE_VERSION}.apk"
  build_apk_package "$apk_bin" "luci-i18n-routex-ru" "$RELEASE_VERSION" "$I18N_DESCRIPTION" "$I18N_DEPENDS_APK" "$i18n_root" "$apk_scripts" "i18n" "$OUTPUT_DIR/luci-i18n-routex-ru_${RELEASE_VERSION}.apk"

  verify_ipk_metadata "$OUTPUT_DIR/routex_${RELEASE_VERSION}.ipk" "routex" "$RELEASE_VERSION"
  verify_ipk_metadata "$OUTPUT_DIR/luci-app-routex_${RELEASE_VERSION}.ipk" "luci-app-routex" "$RELEASE_VERSION"
  verify_ipk_metadata "$OUTPUT_DIR/luci-i18n-routex-ru_${RELEASE_VERSION}.ipk" "luci-i18n-routex-ru" "$RELEASE_VERSION"
  verify_apk_metadata "$apk_bin" "$OUTPUT_DIR/routex_${RELEASE_VERSION}.apk" "routex" "$RELEASE_VERSION"
  verify_apk_metadata "$apk_bin" "$OUTPUT_DIR/luci-app-routex_${RELEASE_VERSION}.apk" "luci-app-routex" "$RELEASE_VERSION"
  verify_apk_metadata "$apk_bin" "$OUTPUT_DIR/luci-i18n-routex-ru_${RELEASE_VERSION}.apk" "luci-i18n-routex-ru" "$RELEASE_VERSION"

  write_release_files "$OUTPUT_DIR" "$ipk_sdk_dir" "$apk_sdk_dir"
  safe_rm_rf_under "$BUILD_DIR/manual" "$BUILD_DIR"
  echo "RouteX ${RELEASE_VERSION} packages built in $OUTPUT_DIR"
}

main "$@"
