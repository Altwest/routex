#!/bin/sh
# shellcheck shell=dash
# Verify byte-for-byte reproducible RouteX package builds between two output directories.
set -eu

fail() {
	printf 'REPRODUCIBILITY_FAIL: %s\n' "$*" >&2
	exit 1
}

dir1=""
dir2=""
version=""

while [ $# -gt 0 ]; do
	case "$1" in
		--dir1) dir1="${2:-}"; shift 2 ;;
		--dir2) dir2="${2:-}"; shift 2 ;;
		--version) version="${2:-}"; shift 2 ;;
		*) fail "Unknown option: $1" ;;
	esac
done

[ -d "$dir1" ] || fail "Build #1 directory not found: $dir1"
[ -d "$dir2" ] || fail "Build #2 directory not found: $dir2"
[ -n "$version" ] || fail "Missing --version"

(cd "$dir1" && sha256sum -c SHA256SUMS >/dev/null) || fail "Build #1 SHA256SUMS verification failed"
(cd "$dir2" && sha256sum -c SHA256SUMS >/dev/null) || fail "Build #2 SHA256SUMS verification failed"

list1=$(cd "$dir1" && find . -maxdepth 1 -type f | LC_ALL=C sort)
list2=$(cd "$dir2" && find . -maxdepth 1 -type f | LC_ALL=C sort)
[ "$list1" = "$list2" ] || fail "Artifact file lists differ between $dir1 and $dir2"

expected_files="routex_${version}.ipk routex_${version}.apk luci-app-routex_${version}.ipk luci-app-routex_${version}.apk luci-i18n-routex-ru_${version}.ipk luci-i18n-routex-ru_${version}.apk install.sh release.json SHA256SUMS"

for f in $expected_files; do
	[ -f "$dir1/$f" ] || fail "Missing $f in build #1 ($dir1)"
	[ -f "$dir2/$f" ] || fail "Missing $f in build #2 ($dir2)"
	if ! cmp -s "$dir1/$f" "$dir2/$f"; then
		s1=$(wc -c <"$dir1/$f")
		s2=$(wc -c <"$dir2/$f")
		h1=$(sha256sum "$dir1/$f" | awk '{print $1}')
		h2=$(sha256sum "$dir2/$f" | awk '{print $1}')
		fail "First differing artifact: $f (build1=${s1}B/${h1} vs build2=${s2}B/${h2})"
	fi
done

printf 'REPRODUCIBILITY_PASS version=%s artifacts=9 (byte-identical)\n' "$version"
