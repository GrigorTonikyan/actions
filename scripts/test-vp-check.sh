#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/vp-check/action.yaml"

[ -f "$ACTION_FILE" ] || { echo "[FAIL] Missing ${ACTION_FILE}"; exit 1; }

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

VP_SCRIPT="${TMP_ROOT}/vp-check.sh"
extract_action_step "$ACTION_FILE" "Run Vite+ Check (musl-aware)" "$VP_SCRIPT"

MOCK_BIN="${TMP_ROOT}/mock-bin"
mkdir -p "$MOCK_BIN"

cat > "${MOCK_BIN}/bun" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_BUN_LOG"
EOF
cat > "${MOCK_BIN}/bunx" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_BUNX_LOG"
if [ "${MOCK_BUNX_RC:-0}" -ne 0 ]; then
  if [ "${MOCK_BUNX_RC}" -eq 132 ]; then
    echo "error: Formatting could not start" >&2
  else
    echo "error: Lint failed" >&2
  fi
  exit "${MOCK_BUNX_RC}"
fi
EOF
cat > "${MOCK_BIN}/docker" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MOCK_DOCKER_LOG"
cmd="${1:-}"
shift || true
case "$cmd" in
  info)
    [ "${MOCK_DOCKER_INFO_OK:-true}" = "true" ] && exit 0
    exit 1
    ;;
  image)
    if [ "${1:-}" = "inspect" ]; then
      img="${2:-}"
      [ "${MOCK_IMAGE_PRESENT:-false}" = "true" ] && exit 0
      [ -n "${MOCK_INSPECT_OK_IMAGE:-}" ] && [ "$img" = "$MOCK_INSPECT_OK_IMAGE" ] && exit 0
      exit 1
    fi
    ;;
  pull)
    img="${1:-}"
    [ -n "${MOCK_PULL_FAIL_IMAGE:-}" ] && [ "$img" = "$MOCK_PULL_FAIL_IMAGE" ] && exit 1
    exit 0
    ;;
  inspect)
    target_cid="${@: -1}"
    if [ -n "${MOCK_DOOD_CID:-}" ] && [ "$target_cid" = "$MOCK_DOOD_CID" ]; then
      [[ "$*" == *"{{range .Mounts}}"* ]] && printf '%s\n' "${MOCK_DOOD_MOUNT:-/workspace}"
      exit 0
    fi
    exit 1
    ;;
  run)
    exit "${MOCK_DOCKER_RUN_RC:-0}"
    ;;
esac
exit 0
EOF
chmod +x "${MOCK_BIN}/bun" "${MOCK_BIN}/bunx" "${MOCK_BIN}/docker"

CPU_BMI2="${TMP_ROOT}/cpuinfo-bmi2"
CPU_NO_BMI2="${TMP_ROOT}/cpuinfo-nobmi2"
printf 'flags\t\t: fpu vme sse4_2 avx2 bmi1 bmi2\n' > "$CPU_BMI2"
printf 'flags\t\t: fpu vme sse4_2 popcnt aes\n' > "$CPU_NO_BMI2"

export GITHUB_SERVER_URL="https://git.gt-web-dev.com"
export GITHUB_REPOSITORY_OWNER="gt-dev"
export GITHUB_ACTION_REPOSITORY="gt-dev/actions"
export INPUT_COMMAND="check" INPUT_WORKING_DIRECTORY="." INPUT_MODE="auto"
export INPUT_INSTALL="auto" INPUT_FROZEN_LOCKFILE="true" INPUT_IMAGE=""
export INPUT_IMAGE_NAME="bun-node-alpine-ci" INPUT_IMAGE_TAG="latest" INPUT_IMAGE_OWNER=""
export INPUT_SERVER_URL="https://git.gt-web-dev.com" INPUT_PULL="auto"
export GT_VP_CHECK_LIBC="glibc" GT_VP_CHECK_ARCH="x86_64"
export GT_VP_CHECK_CPUINFO_FILE="$CPU_BMI2" GT_VP_CHECK_SELF_CID="nonexistent-cid"
export MOCK_BUNX_RC="0" MOCK_DOCKER_INFO_OK="true" MOCK_IMAGE_PRESENT="false"
export MOCK_PULL_FAIL_IMAGE="" MOCK_DOOD_CID="" MOCK_DOOD_MOUNT=""

run_vp_case() {
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/work"
  : > "${case_dir}/work/bun.lock"
  : > "${case_dir}/output"
  : > "${case_dir}/bun.log"
  : > "${case_dir}/bunx.log"
  : > "${case_dir}/docker.log"
  [ "${CASE_CREATE_NODE_MODULES:-false}" = "true" ] && mkdir -p "${case_dir}/work/node_modules"
  LAST_CASE_DIR="$case_dir"

  local path_val="${MOCK_BIN}:${PATH}"
  if [ "${MOCK_HIDE_DOCKER:-false}" = "true" ]; then
    local nodocker_bin="${case_dir}/nodocker-bin"
    mkdir -p "$nodocker_bin"
    cp "${MOCK_BIN}/bun" "${MOCK_BIN}/bunx" "${nodocker_bin}/"
    path_val="${nodocker_bin}:/usr/bin:/bin"
  fi

  local rc=0
  (
    cd "${case_dir}/work"
    PATH="$path_val" GITHUB_OUTPUT="${case_dir}/output" \
      MOCK_BUN_LOG="${case_dir}/bun.log" MOCK_BUNX_LOG="${case_dir}/bunx.log" \
      MOCK_DOCKER_LOG="${case_dir}/docker.log" bash "$VP_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  return "$rc"
}

assert_vp_outputs() {
  local label="$1" exp_mode="$2" exp_bmi2="$3" exp_img="$4"
  assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "execution-mode")" "$exp_mode" "${label} execution-mode"
  assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "cpu-has-bmi2")" "$exp_bmi2" "${label} cpu-has-bmi2"
  [ -n "$exp_img" ] && assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "image-used")" "$exp_img" "${label} image-used"
  return 0
}

echo "--> Running vp-check unit test suite..."

# Case 1: mode=auto on musl runs natively, installs deps, zero docker calls
GT_VP_CHECK_LIBC="musl" run_vp_case
assert_vp_outputs "Case 1" "native-musl" "true" ""
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "libc")" "musl" "Case 1 libc"
assert_contains "$(cat "${LAST_CASE_DIR}/bun.log")" "install --frozen-lockfile" "Case 1 bun install"
assert_contains "$(cat "${LAST_CASE_DIR}/bunx.log")" "vp check" "Case 1 bunx vp check"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/docker.log" | tr -d ' ')" "0" "Case 1 zero docker calls"
echo "    [PASS] Case 1: mode=auto on musl executes natively without Docker"

# Case 2: mode=auto on glibc x86_64 with bmi2 runs natively and skips install when node_modules exists
CASE_CREATE_NODE_MODULES="true" GT_VP_CHECK_CPUINFO_FILE="$CPU_BMI2" run_vp_case
assert_vp_outputs "Case 2" "native-glibc" "true" ""
assert_eq "$(wc -l < "${LAST_CASE_DIR}/bun.log" | tr -d ' ')" "0" "Case 2 skips bun install"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/docker.log" | tr -d ' ')" "0" "Case 2 zero docker calls"
echo "    [PASS] Case 2: mode=auto on glibc with BMI2 executes natively"

# Case 3: mode=auto on glibc aarch64 sets cpu-has-bmi2=n/a and runs natively
CASE_CREATE_NODE_MODULES="false" GT_VP_CHECK_ARCH="aarch64" run_vp_case
assert_vp_outputs "Case 3" "native-glibc" "n/a" ""
echo "    [PASS] Case 3: mode=auto on glibc aarch64 executes natively"

# Case 4: mode=auto on glibc x86_64 without bmi2 runs natively when bunx vp succeeds (zero Docker, zero warnings)
GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" run_vp_case
assert_vp_outputs "Case 4a" "native-glibc" "false" ""
assert_eq "$(wc -l < "${LAST_CASE_DIR}/docker.log" | tr -d ' ')" "0" "Case 4a zero docker calls"
assert_not_contains "$(cat "${LAST_CASE_DIR}/log")" "::warning::" "Case 4a zero warnings"
# Normal lint failure (exit 1, not SIGILL) fails fast without Docker retry
if GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" MOCK_BUNX_RC="1" run_vp_case; then
  echo "[FAIL] Case 4b: expected normal lint error exit 1 to fail"
  exit 1
fi
assert_eq "$(wc -l < "${LAST_CASE_DIR}/docker.log" | tr -d ' ')" "0" "Case 4b zero docker calls on lint error"
# Legacy SIGILL (exit 132) falls back to docker-musl with isolated node_modules
GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" MOCK_BUNX_RC="132" run_vp_case
dlog4="$(cat "${LAST_CASE_DIR}/docker.log")"
assert_vp_outputs "Case 4c" "docker-musl" "false" "git.gt-web-dev.com/gt-dev/bun-node-alpine-ci:latest"
assert_contains "$dlog4" ":/work -v /work/node_modules -w /work" "Case 4c isolates node_modules"
assert_contains "$dlog4" "vp-check check" "Case 4c forwards vp args"
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "vite-plus >= 1.12.0" "Case 4c recommends vite-plus upgrade"
echo "    [PASS] Case 4: mode=auto is native-first on x86-64-v2, fails fast on lint errors, falls back on SIGILL"

# Case 5: DooD mode + bun-node-alpine-ci pull failure falls back to bun-node-alpine:latest on SIGILL
CASE_CREATE_NODE_MODULES="true" GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" MOCK_BUNX_RC="132" \
  GT_VP_CHECK_SELF_CID="runner-cid-123" MOCK_DOOD_CID="runner-cid-123" MOCK_DOOD_MOUNT="/" \
  MOCK_PULL_FAIL_IMAGE="git.gt-web-dev.com/gt-dev/bun-node-alpine-ci:latest" run_vp_case
dlog5="$(cat "${LAST_CASE_DIR}/docker.log")"
assert_vp_outputs "Case 5" "docker-musl" "false" "git.gt-web-dev.com/gt-dev/bun-node-alpine:latest"
assert_contains "$dlog5" "volumes-from runner-cid-123" "Case 5 DooD volumes-from"
assert_contains "$dlog5" "network container:runner-cid-123" "Case 5 DooD network"
assert_contains "$dlog5" "/work/node_modules" "Case 5 DooD node_modules volume"
echo "    [PASS] Case 5: DooD mode wires volumes-from/network and falls back cleanly"

# Case 6: mode=auto on x86-64-v2 without Docker: (6a) passes if native works, (6b) exit 132 cites oxc#30164
CASE_CREATE_NODE_MODULES="false"
GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" MOCK_DOCKER_INFO_OK="false" run_vp_case
assert_vp_outputs "Case 6a" "native-glibc" "false" ""
if GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" MOCK_DOCKER_INFO_OK="false" MOCK_BUNX_RC="132" run_vp_case; then
  echo "[FAIL] Case 6b: expected exit 132 to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "oxc-project/oxc#30164" "Case 6b cites oxc#30164"
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "vite-plus >= 1.12.0" "Case 6b cites vite-plus >= 1.12.0"
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "bun-node-alpine-ci:latest" "Case 6b suggests Alpine CI container"
echo "    [PASS] Case 6: no-Docker fallback passes when native works and diagnoses SIGILL 132"

# Case 7: mode=musl on glibc: (7a) with Docker runs docker-musl directly, (7b) without Docker fails closed
INPUT_MODE="musl" run_vp_case
assert_vp_outputs "Case 7a" "docker-musl" "true" "git.gt-web-dev.com/gt-dev/bun-node-alpine-ci:latest"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/bunx.log" | tr -d ' ')" "0" "Case 7a zero bunx calls"
if INPUT_MODE="musl" MOCK_HIDE_DOCKER="true" run_vp_case; then
  echo "[FAIL] Case 7b: expected mode=musl without Docker to fail"
  exit 1
fi
assert_eq "$(wc -l < "${LAST_CASE_DIR}/bunx.log" | tr -d ' ')" "0" "Case 7b zero bunx calls"
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "mode=musl requested on glibc host without Docker" "Case 7b fail message"
echo "    [PASS] Case 7: mode=musl runs docker-musl with Docker and fails closed without Docker"

# Case 8: mode=native on x86-64-v2 forces native execution without Docker
INPUT_MODE="native" GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" run_vp_case
assert_vp_outputs "Case 8" "native-glibc" "false" ""
assert_eq "$(wc -l < "${LAST_CASE_DIR}/docker.log" | tr -d ' ')" "0" "Case 8 zero docker calls"
echo "    [PASS] Case 8: mode=native skips Docker even without BMI2"

# Case 9: shell metacharacters in inputs.command rejected fail-closed
if INPUT_COMMAND="check; id" run_vp_case; then
  echo "[FAIL] Case 9: expected shell metacharacter command to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "Unsafe shell metacharacter rejected" "Case 9 error message"
echo "    [PASS] Case 9: unsafe shell metacharacters rejected"

# Case 10: custom command, install=false, and explicit image override on SIGILL fallback
INPUT_COMMAND="fmt --check" INPUT_INSTALL="false" INPUT_IMAGE="registry.local/custom:1.0" \
  GT_VP_CHECK_CPUINFO_FILE="$CPU_NO_BMI2" MOCK_BUNX_RC="132" run_vp_case
dlog10="$(cat "${LAST_CASE_DIR}/docker.log")"
assert_vp_outputs "Case 10" "docker-musl" "false" "registry.local/custom:1.0"
assert_contains "$dlog10" "VP_INSTALL_MODE=false" "Case 10 install=false passed"
assert_contains "$dlog10" "vp-check fmt --check" "Case 10 custom args passed"
echo "    [PASS] Case 10: custom command, install=false, and image override honored"

echo "[PASS] All vp-check unit tests passed!"
