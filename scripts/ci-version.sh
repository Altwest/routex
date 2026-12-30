#!/bin/sh
# shellcheck shell=dash
# Single source of truth for CI/Release version resolution and verification.
# Used by .github/workflows/ci.yml, build.yml, and nightly-runtime.yml.
set -eu

fail() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

is_semver() {
	case "${1:-}" in
		*[!0-9.]*|"") return 1 ;;
	esac
	awk -v v="${1:-}" 'BEGIN { exit (v ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ ? 0 : 1) }'
}

extract_makefile_version() {
	mk="$1"
	[ -f "$mk" ] || fail "Makefile not found: $mk"
	v=$(sed -n 's/^PKG_VERSION:=.*,\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\))$/\1/p' "$mk" | head -n 1)
	if [ -z "$v" ]; then
		v=$(sed -n 's/^PKG_VERSION:=\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\1/p' "$mk" | head -n 1)
	fi
	is_semver "$v" || fail "Could not parse PKG_VERSION from $mk (got: '$v')"
	printf '%s\n' "$v"
}

find_apk_bin() {
	if command -v apk >/dev/null 2>&1; then
		command -v apk
		return 0
	fi
	if [ -d "${HOME:-/root}/.cache/routex/openwrt-sdk" ]; then
		found=$(find "${HOME:-/root}/.cache/routex/openwrt-sdk" -type f -name apk -perm -111 2>/dev/null | head -n 1 || true)
		if [ -n "$found" ]; then
			printf '%s\n' "$found"
			return 0
		fi
	fi
	return 1
}

cmd_resolve() {
	input_version=""
	ref_type=""
	ref_name=""
	event_name=""
	repo_dir="."
	github_output="${GITHUB_OUTPUT:-}"

	while [ $# -gt 0 ]; do
		case "$1" in
			--input-version) input_version="${2:-}"; shift 2 ;;
			--ref-type) ref_type="${2:-}"; shift 2 ;;
			--ref-name) ref_name="${2:-}"; shift 2 ;;
			--event-name) event_name="${2:-}"; shift 2 ;;
			--repo-dir) repo_dir="${2:-}"; shift 2 ;;
			--github-output) github_output="${2:-}"; shift 2 ;;
			*) fail "Unknown option for resolve: $1" ;;
		esac
	done

	version=""
	source="makefile"
	strict_release="false"

	if [ "$ref_type" = "tag" ]; then
		[ -n "$ref_name" ] || fail "Tag ref_name is empty"
		if [ -n "$input_version" ] && [ "$input_version" != "$ref_name" ]; then
			fail "Version mismatch: tag '$ref_name' conflicts with input version '$input_version'"
		fi
		version="$ref_name"
		source="tag"
		strict_release="true"
	elif [ -n "$input_version" ]; then
		version="$input_version"
		source="input"
		if [ "$event_name" = "workflow_call" ] && [ "${ROUTEX_STRICT_RELEASE:-}" = "true" ]; then
			strict_release="true"
		fi
	else
		mk_main=$(extract_makefile_version "$repo_dir/routex/Makefile")
		mk_luci=$(extract_makefile_version "$repo_dir/luci-app-routex/Makefile")
		[ "$mk_main" = "$mk_luci" ] || fail "Makefile version mismatch: routex=$mk_main vs luci-app-routex=$mk_luci"
		version="$mk_main"
		source="makefile"
		strict_release="false"
	fi

	is_semver "$version" || fail "Resolved version must match x.y.z (got: '$version', source: '$source')"

	default_epoch="1798243200"
	epoch="${SOURCE_DATE_EPOCH:-}"
	if [ -z "$epoch" ]; then
		if git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
			epoch=$(git -C "$repo_dir" log -1 --format=%ct 2>/dev/null || printf '%s' "$default_epoch")
		else
			epoch="$default_epoch"
		fi
	fi
	case "$epoch" in
		*[!0-9]*|"") fail "Invalid SOURCE_DATE_EPOCH: '$epoch'" ;;
	esac

	if [ -n "$github_output" ]; then
		{
			printf 'version=%s\n' "$version"
			printf 'source=%s\n' "$source"
			printf 'strict_release=%s\n' "$strict_release"
			printf 'source_date_epoch=%s\n' "$epoch"
		} >>"$github_output"
	fi

	printf '%s\n' "$version"
}

cmd_verify_repo() {
	version=""
	repo_dir="."
	strict_release="false"

	while [ $# -gt 0 ]; do
		case "$1" in
			--version) version="${2:-}"; shift 2 ;;
			--repo-dir) repo_dir="${2:-}"; shift 2 ;;
			--strict-release) strict_release="${2:-true}"; shift 2 ;;
			*) fail "Unknown option for verify-repo: $1" ;;
		esac
	done

	is_semver "$version" || fail "Invalid version for verify-repo: '$version'"

	mk_main=$(extract_makefile_version "$repo_dir/routex/Makefile")
	mk_luci=$(extract_makefile_version "$repo_dir/luci-app-routex/Makefile")
	[ "$mk_main" = "$mk_luci" ] || fail "Makefile version mismatch: routex/Makefile=$mk_main vs luci-app-routex/Makefile=$mk_luci"

	if [ "$strict_release" = "true" ]; then
		[ "$mk_main" = "$version" ] || fail "routex/Makefile PKG_VERSION ($mk_main) does not match release version ($version)"
		[ "$mk_luci" = "$version" ] || fail "luci-app-routex/Makefile PKG_VERSION ($mk_luci) does not match release version ($version)"

		[ -f "$repo_dir/CHANGELOG.md" ] || fail "CHANGELOG.md not found"
		if ! grep -Eq "^##[[:space:]]+(\\[${version}\\]|${version})([[:space:]]|\$|-)" "$repo_dir/CHANGELOG.md"; then
			fail "CHANGELOG.md does not contain a section for release version $version"
		fi

		[ -f "$repo_dir/README.md" ] || fail "README.md not found"
		if ! grep -Fq "releases/download/${version}/SHA256SUMS" "$repo_dir/README.md" || \
		   ! grep -Fq -- "--version ${version}" "$repo_dir/README.md"; then
			fail "README.md does not reference release version $version"
		fi
	fi

	printf 'VERIFY_REPO_OK version=%s strict=%s\n' "$version" "$strict_release"
}

cmd_verify_artifacts() {
	version=""
	dir=""

	while [ $# -gt 0 ]; do
		case "$1" in
			--version) version="${2:-}"; shift 2 ;;
			--dir) dir="${2:-}"; shift 2 ;;
			*) fail "Unknown option for verify-artifacts: $1" ;;
		esac
	done

	is_semver "$version" || fail "Invalid version for verify-artifacts: '$version'"
	[ -d "$dir" ] || fail "Artifacts directory not found: $dir"

	# 1. release.json
	[ -f "$dir/release.json" ] || fail "Missing release.json in $dir"
	jq -e --arg v "$version" '.version == $v and .tag == $v' "$dir/release.json" >/dev/null \
		|| fail "release.json version/tag does not match $version"

	# 2. SHA256SUMS integrity & expected filenames
	[ -f "$dir/SHA256SUMS" ] || fail "Missing SHA256SUMS in $dir"
	(cd "$dir" && sha256sum -c SHA256SUMS >/dev/null) || fail "SHA256SUMS verification failed in $dir"

	for pkg in routex luci-app-routex luci-i18n-routex-ru; do
		for ext in ipk apk; do
			fname="${pkg}_${version}.${ext}"
			[ -f "$dir/$fname" ] || fail "Missing expected package artifact: $fname"
			grep -Fq "  $fname" "$dir/SHA256SUMS" || fail "SHA256SUMS missing entry for $fname"
		done
	done

	# 3. Guard against mixed versions in the same artifacts directory
	for f in "$dir"/*.ipk "$dir"/*.apk; do
		[ -f "$f" ] || continue
		base=$(basename "$f")
		case "$base" in
			*"_${version}.ipk"|*"_${version}.apk") ;;
			*) fail "Mixed package version detected in $dir: unexpected file '$base' for version '$version'" ;;
		esac
	done

	# 4. IPK internal control metadata verification
	for pkg in routex luci-app-routex luci-i18n-routex-ru; do
		ipk="$dir/${pkg}_${version}.ipk"
		ctrl=$(tar -xzOf "$ipk" ./control.tar.gz 2>/dev/null | tar -xzO ./control 2>/dev/null || true)
		[ -n "$ctrl" ] || fail "Failed to read control metadata from $ipk"
		ipk_ver=$(printf '%s\n' "$ctrl" | sed -n 's/^Version:[[:space:]]*//p' | head -n 1)
		ipk_pkg=$(printf '%s\n' "$ctrl" | sed -n 's/^Package:[[:space:]]*//p' | head -n 1)
		[ "$ipk_pkg" = "$pkg" ] || fail "IPK package name mismatch in $ipk: expected '$pkg', got '$ipk_pkg'"
		[ "$ipk_ver" = "$version" ] || fail "IPK metadata Version mismatch in $ipk: expected '$version', got '$ipk_ver'"
	done

	# 5. APK internal metadata verification (via apk adbdump when available)
	apk_bin=""
	apk_bin=$(find_apk_bin || true)
	for pkg in routex luci-app-routex luci-i18n-routex-ru; do
		apk_file="$dir/${pkg}_${version}.apk"
		[ -s "$apk_file" ] || fail "APK artifact is empty: $apk_file"
		if [ -n "$apk_bin" ]; then
			dump=$("$apk_bin" adbdump "$apk_file" 2>/dev/null || true)
			printf '%s\n' "$dump" | grep -Eq "^[[:space:]]*name:[[:space:]]*${pkg}\$" \
				|| fail "APK metadata name mismatch in $apk_file (expected '$pkg')"
			printf '%s\n' "$dump" | grep -Eq "^[[:space:]]*version:[[:space:]]*${version}\$" \
				|| fail "APK metadata version mismatch in $apk_file (expected '$version')"
		fi
	done

	printf 'VERIFY_ARTIFACTS_OK version=%s dir=%s\n' "$version" "$dir"
}

subcmd="${1:-}"
[ -n "$subcmd" ] || fail "Usage: ci-version.sh <resolve|verify-repo|verify-artifacts> [options]"
shift

case "$subcmd" in
	resolve) cmd_resolve "$@" ;;
	verify-repo) cmd_verify_repo "$@" ;;
	verify-artifacts) cmd_verify_artifacts "$@" ;;
	*) fail "Unknown command: $subcmd" ;;
esac
