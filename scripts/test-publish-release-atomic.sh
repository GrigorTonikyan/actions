#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/publish-release/action.yaml"

if [ ! -f "$ACTION_FILE" ]; then
  echo "[FAIL] Missing ${ACTION_FILE}"
  exit 1
fi

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"
# shellcheck source=scripts/lib/mock-mirror-tools.sh
source "${SCRIPT_DIR}/lib/mock-mirror-tools.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PUBLISH_SCRIPT="${TMP_ROOT}/publish.sh"
extract_action_step "$ACTION_FILE" "Validate Artifacts, Verify SHA-256 Attestations & Publish Gitea Release" "$PUBLISH_SCRIPT"

MOCK_BIN="${TMP_ROOT}/mock-bin"
setup_mirror_mock_bin "$MOCK_BIN"

cat > "${MOCK_BIN}/curl" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
method="GET"; url=""; payload=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -K|-H|-o|-F) shift 2 ;;
    -d) payload="$2"; shift 2 ;;
    --data-binary) [ -f "${2#@}" ] && payload="$(tr '\n' ' ' < "${2#@}")"; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
[ -n "${MOCK_HTTP_LOG:-}" ] && printf '%s %s %s\n' "$method" "$url" "$payload" >> "$MOCK_HTTP_LOG"
case "$url" in
  */releases/tags/*) exit 22 ;;
  */releases/*/assets) [ "$method" = "GET" ] && printf '[]\n' && exit 0 ;;
  */releases/*/assets?name=*) printf '{"id":91}\n'; exit 0 ;;
  */releases/[0-9]*) [ "$method" = "PATCH" ] && printf '{"id":42,"html_url":"https://example.invalid/gt-dev/demo/releases/tag/v1.2.0"}\n' && exit 0 ;;
  */releases) [ "$method" = "POST" ] && printf '{"id":42,"html_url":"https://example.invalid/gt-dev/demo/releases/tag/v1.2.0"}\n' && exit 0 ;;
esac
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

GIT_REPO="${TMP_ROOT}/repo"
mkdir -p "${GIT_REPO}/dist"
(
  cd "$GIT_REPO"
  git init -q
  git config user.email "ci@example.invalid"
  git config user.name "CI"
  printf 'v1\n' > app.txt
  git add app.txt
  git commit -q -m "initial"
  git tag -a v1.1.0 -m "v1.1.0"
  printf 'v2\n' > app.txt
  git add app.txt
  git commit -q -m "feat(ci): add atomic release"
)

printf 'binary-payload' > "${GIT_REPO}/dist/demo-v1.2.0-x86_64-unknown-linux-gnu.tar.gz"
(
  cd "${GIT_REPO}/dist"
  sha256sum demo-v1.2.0-x86_64-unknown-linux-gnu.tar.gz > SHA256SUMS.txt
)

run_publish_case() {
  local draft_flag="$1"
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp"
  : > "${case_dir}/output"; : > "${case_dir}/http.log"
  LAST_CASE_DIR="$case_dir"

  local rc=0
  (
    cd "$GIT_REPO"
    export PATH="${MOCK_BIN}:${PATH}"
    export RUNNER_TEMP="${case_dir}/tmp" GITHUB_OUTPUT="${case_dir}/output"
    export MOCK_HTTP_LOG="${case_dir}/http.log"
    export GITEA_TOKEN="test-token"
    export INPUT_TAG="v1.2.0" INPUT_APP="demo" INPUT_VERSION="1.2.0"
    export INPUT_ARTIFACTS_DIR="${GIT_REPO}/dist" INPUT_CHECKSUMS_FILE=""
    export INPUT_TITLE="" INPUT_BODY="" INPUT_BODY_FILE=""
    export INPUT_GENERATE_NOTES="true" INPUT_DRAFT="$draft_flag" INPUT_PRERELEASE="false"
    export INPUT_TARGET_COMMITISH="main" INPUT_STRICT_WHITELIST="false"
    export INPUT_SERVER_URL="https://example.invalid" INPUT_REPOSITORY="gt-dev/demo"
    export INPUT_DRY_RUN="false"
    bash "$PUBLISH_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    cat "${case_dir}/log"
  fi
  return "$rc"
}

echo "--> Running publish-release atomic draft-flip test suite..."

# Case 1: New non-draft release creates draft=true -> uploads assets -> PATCH draft=false
run_publish_case "false"
http_trace="$(cat "${LAST_CASE_DIR}/http.log")"
assert_contains "$http_trace" 'POST https://example.invalid/api/v1/repos/gt-dev/demo/releases ' "Case 1 POST /releases"
if ! printf '%s\n' "$http_trace" | grep -qE '"draft":[[:space:]]*true'; then
  echo "[FAIL] Case 1: expected staged draft=true in POST /releases"
  printf '%s\n' "$http_trace"
  exit 1
fi
assert_contains "$http_trace" 'POST https://example.invalid/api/v1/repos/gt-dev/demo/releases/42/assets?name=demo-v1.2.0-x86_64-unknown-linux-gnu.tar.gz' "Case 1 uploads archive"
assert_contains "$http_trace" 'PATCH https://example.invalid/api/v1/repos/gt-dev/demo/releases/42 {"draft":false}' "Case 1 flips draft=false after upload"
assert_contains "$(cat "$(get_gh_output "${LAST_CASE_DIR}/output" "rel-body-path")")" "feat(ci): add atomic release" "Case 1 pre-tag PREV_TAG resolves HEAD..v1.1.0 commits"
echo "    [PASS] Case 1: atomic draft=true -> upload -> PATCH draft=false & pre-tag PREV_TAG fallback"

# Case 2: Explicit draft=true skips final PATCH draft=false
run_publish_case "true"
http_trace2="$(cat "${LAST_CASE_DIR}/http.log")"
if ! printf '%s\n' "$http_trace2" | grep -qE '"draft":[[:space:]]*true'; then
  echo "[FAIL] Case 2: expected draft=true in POST /releases"
  printf '%s\n' "$http_trace2"
  exit 1
fi
assert_not_contains "$http_trace2" '{"draft":false}' "Case 2 does not publish explicit draft"
echo "    [PASS] Case 2: explicit draft=true stays draft"

echo "--> All publish-release atomic unit tests PASSED!"
