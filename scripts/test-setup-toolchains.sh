#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/setup-toolchains/action.yaml"

if [ ! -f "$ACTION_FILE" ]; then
  echo "[FAIL] Missing ${ACTION_FILE}"
  exit 1
fi

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

SCCACHE_SCRIPT="${TMP_ROOT}/setup-sccache.sh"
extract_action_step "$ACTION_FILE" "Configure sccache & Shared Rust CI Cache" "$SCCACHE_SCRIPT"

make_mock_sccache() {
  local dest="$1"
  mkdir -p "$(dirname "$dest")"
  cat > "$dest" << 'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--show-stats" ]; then
  printf 'Compile requests                      0\n'
  printf 'Cache location                  %s\n' "${SCCACHE_DIR:-unset}"
  exit 0
fi
exit 0
EOF
  chmod +x "$dest"
}

echo "--> Running setup-toolchains sccache unit test suite..."

# Case 1: Runner-mounted hostedtoolcache sccache + writable /var/cache/ci
c1="${TMP_ROOT}/case1"
mkdir -p "${c1}/home" "${c1}/ci-cache"
: > "${c1}/env"; : > "${c1}/path"; : > "${c1}/output"
hosted_bin="${c1}/hostedtoolcache/sccache/sccache"
make_mock_sccache "$hosted_bin"
LAST_CASE_DIR="$c1"

(
  export HOME="${c1}/home"
  export GITHUB_ENV="${c1}/env"
  export GITHUB_PATH="${c1}/path"
  export GITHUB_OUTPUT="${c1}/output"
  export GT_HOSTED_SCCACHE="$hosted_bin"
  export GT_CI_CACHE_ROOT="${c1}/ci-cache"
  export INPUT_SCCACHE="true"
  export INPUT_SCCACHE_CACHE_SIZE="25G"
  unset SCCACHE_DIR XWIN_CACHE_DIR SCCACHE_CACHE_SIZE || true
  bash "$SCCACHE_SCRIPT"
) > "${c1}/log" 2>&1

assert_eq "$(get_gh_output "${c1}/output" "enabled")" "true" "Case 1 enabled output"
assert_eq "$(get_gh_output "${c1}/output" "path")" "$hosted_bin" "Case 1 path output"
assert_eq "$(get_gh_output "${c1}/output" "dir")" "${c1}/ci-cache/sccache" "Case 1 dir output"
assert_eq "$(get_gh_output "${c1}/output" "xwin-dir")" "${c1}/ci-cache/xwin" "Case 1 xwin-dir output"
assert_contains "$(cat "${c1}/env")" "RUSTC_WRAPPER=${hosted_bin}" "Case 1 RUSTC_WRAPPER env"
assert_contains "$(cat "${c1}/env")" "CARGO_INCREMENTAL=0" "Case 1 CARGO_INCREMENTAL env"
assert_contains "$(cat "${c1}/env")" "SCCACHE_DIR=${c1}/ci-cache/sccache" "Case 1 SCCACHE_DIR env"
assert_contains "$(cat "${c1}/env")" "SCCACHE_CACHE_SIZE=25G" "Case 1 SCCACHE_CACHE_SIZE env"
assert_contains "$(cat "${c1}/env")" "XWIN_CACHE_DIR=${c1}/ci-cache/xwin" "Case 1 XWIN_CACHE_DIR env"
assert_contains "$(cat "${c1}/log")" "Compile requests                      0" "Case 1 --show-stats output"
echo "    [PASS] Case 1: hostedtoolcache sccache and persistent CI cache wired cleanly"

# Case 2: Container pre-baked sccache in PATH without /var/cache/ci falls back to HOME/.cache/sccache
c2="${TMP_ROOT}/case2"
mkdir -p "${c2}/home" "${c2}/bin"
: > "${c2}/env"; : > "${c2}/path"; : > "${c2}/output"
make_mock_sccache "${c2}/bin/sccache"
LAST_CASE_DIR="$c2"

(
  export PATH="${c2}/bin:${PATH}"
  export HOME="${c2}/home"
  export GITHUB_ENV="${c2}/env"
  export GITHUB_PATH="${c2}/path"
  export GITHUB_OUTPUT="${c2}/output"
  export GT_HOSTED_SCCACHE="${c2}/missing/sccache"
  export GT_CI_CACHE_ROOT="${c2}/no-ci-cache"
  export INPUT_SCCACHE="true"
  export INPUT_SCCACHE_CACHE_SIZE="10G"
  unset SCCACHE_DIR XWIN_CACHE_DIR SCCACHE_CACHE_SIZE || true
  bash "$SCCACHE_SCRIPT"
) > "${c2}/log" 2>&1

assert_eq "$(get_gh_output "${c2}/output" "enabled")" "true" "Case 2 enabled output"
assert_eq "$(get_gh_output "${c2}/output" "dir")" "${c2}/home/.cache/sccache" "Case 2 fallback dir output"
assert_eq "$(get_gh_output "${c2}/output" "xwin-dir")" "" "Case 2 empty xwin-dir when /var/cache/ci absent"
assert_contains "$(cat "${c2}/env")" "SCCACHE_CACHE_SIZE=10G" "Case 2 custom cache size"
assert_not_contains "$(cat "${c2}/env")" "XWIN_CACHE_DIR=" "Case 2 no XWIN_CACHE_DIR without /var/cache/ci"
echo "    [PASS] Case 2: PATH sccache falls back cleanly without /var/cache/ci"

# Case 3: sccache=false skips cleanly without touching env
c3="${TMP_ROOT}/case3"
mkdir -p "${c3}/home"
: > "${c3}/env"; : > "${c3}/path"; : > "${c3}/output"
LAST_CASE_DIR="$c3"

(
  export HOME="${c3}/home"
  export GITHUB_ENV="${c3}/env"
  export GITHUB_PATH="${c3}/path"
  export GITHUB_OUTPUT="${c3}/output"
  export GT_HOSTED_SCCACHE="$hosted_bin"
  export INPUT_SCCACHE="false"
  bash "$SCCACHE_SCRIPT"
) > "${c3}/log" 2>&1

assert_eq "$(get_gh_output "${c3}/output" "enabled")" "false" "Case 3 disabled output"
assert_eq "$(wc -l < "${c3}/env" | tr -d ' ')" "0" "Case 3 empty GITHUB_ENV"
echo "    [PASS] Case 3: sccache=false skips cleanly"

# Case 4: Missing sccache emits warning without failing job
c4="${TMP_ROOT}/case4"
mkdir -p "${c4}/home" "${c4}/empty-bin"
: > "${c4}/env"; : > "${c4}/path"; : > "${c4}/output"
LAST_CASE_DIR="$c4"

(
  export PATH="${c4}/empty-bin:/usr/bin:/bin"
  export HOME="${c4}/home"
  export GITHUB_ENV="${c4}/env"
  export GITHUB_PATH="${c4}/path"
  export GITHUB_OUTPUT="${c4}/output"
  export GT_HOSTED_SCCACHE="${c4}/missing/sccache"
  export INPUT_SCCACHE="true"
  bash "$SCCACHE_SCRIPT"
) > "${c4}/log" 2>&1

assert_eq "$(get_gh_output "${c4}/output" "enabled")" "false" "Case 4 enabled=false when missing"
assert_contains "$(cat "${c4}/log")" "::warning::" "Case 4 emits warning"
echo "    [PASS] Case 4: missing sccache warns gracefully without breaking build"

BUN_PATH_SCRIPT="${TMP_ROOT}/setup-bun-path.sh"
extract_action_step "$ACTION_FILE" "Expose Workspace & Vite+ Binaries on PATH" "$BUN_PATH_SCRIPT"

run_bun_path_case() {
  local cid="$1"
  local path_val="$2"
  local case_dir="${TMP_ROOT}/${cid}"
  mkdir -p "${case_dir}/home" "${case_dir}/ws" "${case_dir}/tmp"
  : > "${case_dir}/gh_path"; : > "${case_dir}/output"
  LAST_CASE_DIR="$case_dir"
  (
    cd "${case_dir}/ws"
    export PATH="$path_val" HOME="${case_dir}/home" BUN_INSTALL="${case_dir}/home/.bun"
    export GITHUB_WORKSPACE="${case_dir}/ws" GITHUB_PATH="${case_dir}/gh_path" GITHUB_OUTPUT="${case_dir}/output"
    export RUNNER_TEMP="${case_dir}/tmp" GT_BUN_SHIM_DIR="${case_dir}/shims"
    bash "$BUN_PATH_SCRIPT"
  ) > "${case_dir}/log" 2>&1
}

# Case 5: No pre-installed vp -> creates shims, does not create node_modules/, resolves root & nested local bin
run_bun_path_case "case5" "/usr/bin:/bin"
c5="${LAST_CASE_DIR}"
[ ! -d "${c5}/ws/node_modules" ] || { echo "[FAIL] Case 5: must not create empty node_modules/"; exit 1; }
assert_eq "$(get_gh_output "${c5}/output" "vp-path")" "${c5}/shims/vp" "Case 5 vp-path output"
assert_contains "$(cat "${c5}/gh_path")" "${c5}/ws/node_modules/.bin" "Case 5 exposes workspace node_modules/.bin"
assert_contains "$(cat "${c5}/gh_path")" "${c5}/shims" "Case 5 exposes shim dir"
for b in vp vpx vpr; do
  [ -x "${c5}/shims/${b}" ] || { echo "[FAIL] Case 5: missing executable shim ${b}"; exit 1; }
done
mkdir -p "${c5}/ws/node_modules/.bin" "${c5}/ws/apps/web"
printf '#!/usr/bin/env bash\necho "local-vp:$*"\n' > "${c5}/ws/node_modules/.bin/vp"
chmod +x "${c5}/ws/node_modules/.bin/vp"
assert_eq "$(cd "${c5}/ws" && PATH="${c5}/shims:/usr/bin:/bin" vp --version)" "local-vp:--version" "Case 5 root shim dispatches local vp"
assert_eq "$(cd "${c5}/ws/apps/web" && GITHUB_WORKSPACE="${c5}/ws" PATH="${c5}/shims:/usr/bin:/bin" vp check)" "local-vp:check" "Case 5 nested shim dispatches local vp"
echo "    [PASS] Case 5: workspace-aware vp/vpx/vpr shims created without creating node_modules/"

# Case 6: Shim falls back to bunx -p vite-plus when local node_modules/.bin/vp is absent
mkdir -p "${c5}/mock-bunx"
printf '#!/usr/bin/env bash\necho "bunx:$*"\n' > "${c5}/mock-bunx/bunx"
chmod +x "${c5}/mock-bunx/bunx"
mkdir -p "${c5}/empty-ws"
assert_eq "$(cd "${c5}/empty-ws" && GITHUB_WORKSPACE="${c5}/empty-ws" PATH="${c5}/shims:${c5}/mock-bunx:/usr/bin:/bin" vp check)" "bunx:-p vite-plus vp check" "Case 6 bunx fallback"
echo "    [PASS] Case 6: shim falls back to bunx -p vite-plus when local bin is absent"

# Case 7: Pre-installed vp in ~/.vite-plus/bin skips shim creation and outputs existing binary path
mkdir -p "${TMP_ROOT}/case7/home/.vite-plus/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "${TMP_ROOT}/case7/home/.vite-plus/bin/vp"
chmod +x "${TMP_ROOT}/case7/home/.vite-plus/bin/vp"
run_bun_path_case "case7" "/usr/bin:/bin"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "vp-path")" "${LAST_CASE_DIR}/home/.vite-plus/bin/vp" "Case 7 pre-installed vp-path"
[ ! -d "${LAST_CASE_DIR}/shims" ] || { echo "[FAIL] Case 7: must not create shims when vp is already available"; exit 1; }
echo "    [PASS] Case 7: pre-installed vp in ~/.vite-plus/bin skips shim creation"

echo "[PASS] All setup-toolchains tests passed!"
