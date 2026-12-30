#!/bin/sh
# shellcheck shell=dash
# Regression tests for CI/Release dynamic version resolution, reusable workflow
# propagation, mixed-version guards, and artifact metadata verification.
set -eu

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$ROOT_DIR/scripts/ci-version.sh"
CI_YML="$ROOT_DIR/.github/workflows/ci.yml"
BUILD_YML="$ROOT_DIR/.github/workflows/build.yml"
NIGHTLY_YML="$ROOT_DIR/.github/workflows/nightly-runtime.yml"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

pass() {
	printf 'PASS: %s\n' "$*"
}

test -f "$SCRIPT" || fail "scripts/ci-version.sh is missing"
test -f "$CI_YML" || fail ".github/workflows/ci.yml is missing"
test -f "$BUILD_YML" || fail ".github/workflows/build.yml is missing"
test -f "$NIGHTLY_YML" || fail ".github/workflows/nightly-runtime.yml is missing"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/routex-ci-ver-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

# 1. Zero hardcoded 3.2.24 in workflow YAML files
for wf in "$CI_YML" "$BUILD_YML" "$NIGHTLY_YML"; do
	if grep -Fn '3.2.24' "$wf"; then
		fail "Hardcoded 3.2.24 found in $wf"
	fi
done
pass "[V01] zero hardcoded 3.2.24 references in ci.yml, build.yml, nightly-runtime.yml"

# 2. Workflow structure checks: workflow_call.inputs.version and propagation to all jobs
grep -q 'workflow_call:' "$CI_YML" || fail "ci.yml missing workflow_call"
grep -q 'needs.resolve-version.outputs.version' "$CI_YML" || fail "ci.yml jobs do not consume resolve-version output"
ci_refs=$(grep -c 'needs.resolve-version.outputs.version' "$CI_YML")
[ "$ci_refs" -ge 3 ] || fail "ci.yml must pass resolved version to all 3 downstream jobs (found $ci_refs)"

grep -q 'uses: ./.github/workflows/ci.yml' "$BUILD_YML" || fail "build.yml missing reusable ci.yml call"
# shellcheck disable=SC2016
grep -Fq 'version: ${{ needs.resolve-version.outputs.version }}' "$BUILD_YML" \
	|| fail "build.yml does not pass resolved version into reusable ci.yml"
grep -q 'needs.resolve-version.outputs.version' "$NIGHTLY_YML" \
	|| fail "nightly-runtime.yml does not propagate resolved version"
pass "[V02] workflow_call input and version propagation verified across all jobs"

# 3. Resolve scenarios: tag 3.2.24, tag 3.2.25, workflow_dispatch 3.2.25, branch fallback, workflow_call
OUT="$TMP/gh_out"

: >"$OUT"
v=$(sh "$SCRIPT" resolve --ref-type tag --ref-name 3.2.24 --event-name push --repo-dir "$ROOT_DIR" --github-output "$OUT")
[ "$v" = "3.2.24" ] || fail "tag 3.2.24 resolved to '$v'"
grep -qx 'source=tag' "$OUT" || fail "tag 3.2.24 wrong source"
grep -qx 'strict_release=true' "$OUT" || fail "tag 3.2.24 should enable strict_release"
pass "[V03] resolve tag 3.2.24 -> version=3.2.24 source=tag strict_release=true"

: >"$OUT"
v=$(sh "$SCRIPT" resolve --ref-type tag --ref-name 3.2.25 --event-name push --repo-dir "$ROOT_DIR" --github-output "$OUT")
[ "$v" = "3.2.25" ] || fail "tag 3.2.25 resolved to '$v'"
if grep -Fq '3.2.24' "$OUT"; then
	fail "tag 3.2.25 output leaked 3.2.24"
fi
grep -qx 'source=tag' "$OUT" || fail "tag 3.2.25 wrong source"
grep -qx 'strict_release=true' "$OUT" || fail "tag 3.2.25 should enable strict_release"
pass "[V04] resolve tag 3.2.25 -> version=3.2.25 with zero 3.2.24 leakage"

: >"$OUT"
v=$(sh "$SCRIPT" resolve --input-version 3.2.25 --ref-type branch --ref-name master --event-name workflow_dispatch --repo-dir "$ROOT_DIR" --github-output "$OUT")
[ "$v" = "3.2.25" ] || fail "workflow_dispatch 3.2.25 resolved to '$v'"
if grep -Fq '3.2.24' "$OUT"; then
	fail "workflow_dispatch 3.2.25 output leaked 3.2.24"
fi
grep -qx 'source=input' "$OUT" || fail "workflow_dispatch wrong source"
grep -qx 'strict_release=false' "$OUT" || fail "workflow_dispatch should not force strict_release"
pass "[V05] resolve workflow_dispatch 3.2.25 -> version=3.2.25 source=input"

: >"$OUT"
v=$(sh "$SCRIPT" resolve --ref-type branch --ref-name master --event-name push --repo-dir "$ROOT_DIR" --github-output "$OUT")
[ "$v" = "3.2.24" ] || fail "branch fallback resolved to '$v'"
grep -qx 'source=makefile' "$OUT" || fail "branch fallback wrong source"
grep -qx 'strict_release=false' "$OUT" || fail "branch fallback should have strict_release=false"
pass "[V06] resolve branch without tag -> explicit Makefile fallback (3.2.24)"

: >"$OUT"
v=$(ROUTEX_STRICT_RELEASE=true sh "$SCRIPT" resolve --input-version 3.2.25 --ref-type branch --ref-name master --event-name workflow_call --repo-dir "$ROOT_DIR" --github-output "$OUT")
[ "$v" = "3.2.25" ] || fail "workflow_call 3.2.25 resolved to '$v'"
grep -qx 'strict_release=true' "$OUT" || fail "workflow_call strict_release propagation failed"
pass "[V07] resolve workflow_call 3.2.25 propagates version and strict_release"

# 4. Negative resolve guards: tag/input conflict & invalid version format
if sh "$SCRIPT" resolve --ref-type tag --ref-name 3.2.25 --input-version 3.2.24 --event-name push --repo-dir "$ROOT_DIR" >/dev/null 2>&1; then
	fail "Expected failure on tag/input version conflict (3.2.25 vs 3.2.24)"
fi
if sh "$SCRIPT" resolve --input-version v3.2.25 --ref-type branch --ref-name master --event-name workflow_dispatch --repo-dir "$ROOT_DIR" >/dev/null 2>&1; then
	fail "Expected failure on invalid semver 'v3.2.25'"
fi
pass "[V08] conflicting tag/input and invalid version formats rejected with non-zero exit"

# 5. Repository metadata checks (verify-repo)
sh "$SCRIPT" verify-repo --version 3.2.24 --strict-release false --repo-dir "$ROOT_DIR" >/dev/null \
	|| fail "verify-repo non-strict failed for current repo Makefiles"
sh "$SCRIPT" verify-repo --version 3.2.25 --strict-release false --repo-dir "$ROOT_DIR" >/dev/null \
	|| fail "verify-repo non-strict failed for 3.2.25 dispatch"

# Isolated strict-release repo fixture (verifies Makefiles + CHANGELOG + README)
FIX_REPO="$TMP/repo-strict"
mkdir -p "$FIX_REPO/routex" "$FIX_REPO/luci-app-routex"
cat >"$FIX_REPO/routex/Makefile" <<'EOF'
PKG_VERSION:=$(or $(ROUTEX_HAS_RELEASE_VERSION),3.2.25)
EOF
cat >"$FIX_REPO/luci-app-routex/Makefile" <<'EOF'
PKG_VERSION:=$(or $(ROUTEX_HAS_RELEASE_VERSION),3.2.25)
EOF
printf '## [3.2.25] - 2026-12-30\n- Release notes\n' >"$FIX_REPO/CHANGELOG.md"
printf 'https://github.com/Altwest/routex/releases/download/3.2.25/SHA256SUMS\n--version 3.2.25\n' >"$FIX_REPO/README.md"

sh "$SCRIPT" verify-repo --version 3.2.25 --strict-release true --repo-dir "$FIX_REPO" >/dev/null \
	|| fail "verify-repo strict failed on consistent 3.2.25 fixture"
if sh "$SCRIPT" verify-repo --version 3.2.24 --strict-release true --repo-dir "$FIX_REPO" >/dev/null 2>&1; then
	fail "verify-repo strict unexpectedly accepted 3.2.24 against 3.2.25 fixture"
fi
if sh "$SCRIPT" verify-repo --version 3.2.25 --strict-release true --repo-dir "$ROOT_DIR" >/dev/null 2>&1; then
	fail "verify-repo strict unexpectedly accepted 3.2.25 against 3.2.24 repo"
fi
pass "[V09] verify-repo enforces Makefiles/CHANGELOG/README consistency on strict release"

# 6. Synthetic artifact verification + mixed-version guard (fast, no SDK required)
ART="$TMP/art-3.2.25"
mkdir -p "$ART"
make_fake_ipk() {
	pkg="$1"
	ver="$2"
	out_file="$3"
	w="$TMP/ipk_${pkg}_${ver}"
	rm -rf "$w"
	mkdir -p "$w/ctrl" "$w/data"
	printf '2.0\n' >"$w/debian-binary"
	printf 'Package: %s\nVersion: %s\nArchitecture: all\n' "$pkg" "$ver" >"$w/ctrl/control"
	tar -czf "$w/control.tar.gz" -C "$w/ctrl" ./control
	tar -czf "$w/data.tar.gz" -C "$w/data" .
	tar -czf "$out_file" -C "$w" ./debian-binary ./control.tar.gz ./data.tar.gz
}

for pkg in routex luci-app-routex luci-i18n-routex-ru; do
	make_fake_ipk "$pkg" "3.2.25" "$ART/${pkg}_3.2.25.ipk"
	printf 'ADB_PLACEHOLDER_%s_3.2.25\n' "$pkg" >"$ART/${pkg}_3.2.25.apk"
done
printf '{"version":"3.2.25","tag":"3.2.25"}\n' >"$ART/release.json"
(cd "$ART" && sha256sum ./*.ipk ./*.apk release.json | sed 's| \./| |' >SHA256SUMS)

# Run verify-artifacts with PATH excluding apk so synthetic apk placeholder passes structure check
PATH="/usr/bin:/bin" HOME="$TMP/empty_home" sh "$SCRIPT" verify-artifacts --version 3.2.25 --dir "$ART" >/dev/null \
	|| fail "verify-artifacts failed on valid 3.2.25 artifact set"

# Negative: mixed version file (3.2.24 leaked into 3.2.25 dir) must FAIL
cp "$ART/routex_3.2.25.ipk" "$ART/routex_3.2.24.ipk"
if PATH="/usr/bin:/bin" HOME="$TMP/empty_home" sh "$SCRIPT" verify-artifacts --version 3.2.25 --dir "$ART" >/dev/null 2>&1; then
	fail "verify-artifacts failed to reject mixed 3.2.24 file in 3.2.25 directory"
fi
rm -f "$ART/routex_3.2.24.ipk"

# Negative: wrong IPK internal control Version (3.2.24 inside *_3.2.25.ipk) must FAIL
make_fake_ipk "routex" "3.2.24" "$ART/routex_3.2.25.ipk"
(cd "$ART" && sha256sum ./*.ipk ./*.apk release.json | sed 's| \./| |' >SHA256SUMS)
if PATH="/usr/bin:/bin" HOME="$TMP/empty_home" sh "$SCRIPT" verify-artifacts --version 3.2.25 --dir "$ART" >/dev/null 2>&1; then
	fail "verify-artifacts failed to reject mismatched IPK internal control Version"
fi
pass "[V10] verify-artifacts catches mixed versions and internal IPK metadata mismatches"

# 7. Optional full real build.sh 3.2.25 verification (enabled via ROUTEX_TEST_BUILD_3225=1)
if [ "${ROUTEX_TEST_BUILD_3225:-0}" = "1" ]; then
	REAL_OUT="$TMP/real-3.2.25"
	mkdir -p "$REAL_OUT"
	(cd "$ROOT_DIR" && bash ./build.sh 3.2.25 "$REAL_OUT" >/dev/null 2>&1) \
		|| fail "Real build.sh 3.2.25 failed"
	sh "$SCRIPT" verify-artifacts --version 3.2.25 --dir "$REAL_OUT" >/dev/null \
		|| fail "verify-artifacts failed on real build.sh 3.2.25 output"
	if grep -Fq '3.2.24' "$REAL_OUT/release.json" || grep -Fq '3.2.24' "$REAL_OUT/SHA256SUMS"; then
		fail "Real 3.2.25 release.json or SHA256SUMS leaked 3.2.24"
	fi
	pass "[V11] real build.sh 3.2.25 IPK+APK+release.json+SHA256SUMS verified with zero 3.2.24 references"
fi

printf '%s\n' "CI_VERSION_PROPAGATION_SUITE=PASS"
