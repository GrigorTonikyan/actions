#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/resolve-release-version/action.yaml"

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

RESOLVE_SCRIPT="${TMP_ROOT}/resolve.sh"
extract_action_step "$ACTION_FILE" "Resolve Version & Check Release Idempotency" "$RESOLVE_SCRIPT"

MOCK_BIN="${TMP_ROOT}/mock-bin"
setup_mirror_mock_bin "$MOCK_BIN"

run_resolve_case() {
  local work_dir="$1"
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp"
  : > "${case_dir}/output"
  LAST_CASE_DIR="$case_dir"

  local rc=0
  (
    cd "$work_dir"
    export PATH="${MOCK_BIN}:${PATH}"
    export RUNNER_TEMP="${case_dir}/tmp"
    export GITHUB_OUTPUT="${case_dir}/output"
    export INPUT_TAG="${INPUT_TAG-}"
    export INPUT_VERSION_FILE="${INPUT_VERSION_FILE-}"
    export INPUT_TAG_PREFIX="${INPUT_TAG_PREFIX-v}"
    export INPUT_ALLOW_EXISTING="${INPUT_ALLOW_EXISTING-false}"
    export INPUT_VERIFY_TAG_MATCH="${INPUT_VERIFY_TAG_MATCH-true}"
    export INPUT_TOKEN="${INPUT_TOKEN-}"
    export INPUT_SERVER_URL="${INPUT_SERVER_URL-https://example.invalid}"
    export INPUT_REPOSITORY="${INPUT_REPOSITORY-gt-dev/sample}"
    export EVENT_NAME="${EVENT_NAME-push}"
    export EVENT_REF_TYPE="${EVENT_REF_TYPE-branch}"
    export EVENT_REF_NAME="${EVENT_REF_NAME-main}"
    export EVENT_REF="${EVENT_REF-refs/heads/main}"
    export MOCK_RELEASE_HTTP_CODE="${MOCK_RELEASE_HTTP_CODE-}"
    export MOCK_RELEASE_RESPONSE_JSON="${MOCK_RELEASE_RESPONSE_JSON-}"
    bash "$RESOLVE_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  return "$rc"
}

echo "--> Running resolve-release-version unit test suite..."

# Case 1: pyproject.toml + push new version (HTTP 404) -> should-release=true
ws1="${TMP_ROOT}/ws1"
mkdir -p "$ws1"
printf '[project]\nname = "demo"\nversion = "1.2.0"\n' > "${ws1}/pyproject.toml"
MOCK_RELEASE_HTTP_CODE="404" run_resolve_case "$ws1"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "should-release")" "true" "Case 1 should-release"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "version")" "1.2.0" "Case 1 version"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "tag")" "v1.2.0" "Case 1 tag"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "reason")" "new_version" "Case 1 reason"
echo "    [PASS] Case 1: pyproject.toml new version resolves should-release=true"

# Case 2: Cargo.toml [workspace.package] + existing published release (HTTP 200, draft=false) -> skip
ws2="${TMP_ROOT}/ws2"
mkdir -p "$ws2"
printf '[workspace]\nmembers = ["crates/app"]\n\n[workspace.package]\nversion = "4.16.0"\n' > "${ws2}/Cargo.toml"
MOCK_RELEASE_HTTP_CODE="200" MOCK_RELEASE_RESPONSE_JSON='{"id":10,"draft":false}' run_resolve_case "$ws2"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "should-release")" "false" "Case 2 should-release"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "version")" "4.16.0" "Case 2 version"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "reason")" "already_released" "Case 2 reason"
echo "    [PASS] Case 2: Cargo.toml existing published release skips cleanly"

# Case 3: package.json + existing draft release (HTTP 200, draft=true) -> resume_draft
ws3="${TMP_ROOT}/ws3"
mkdir -p "$ws3"
printf '{"name":"@gt-dev/app","version":"2.0.1"}\n' > "${ws3}/package.json"
MOCK_RELEASE_HTTP_CODE="200" MOCK_RELEASE_RESPONSE_JSON='{"id":11,"draft":true}' run_resolve_case "$ws3"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "should-release")" "true" "Case 3 should-release"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "reason")" "resume_draft" "Case 3 reason"
echo "    [PASS] Case 3: package.json existing draft release resumes cleanly"

# Case 4: Tag push matching version -> explicit_tag
EVENT_NAME="push" EVENT_REF_TYPE="tag" EVENT_REF_NAME="v1.2.0" EVENT_REF="refs/tags/v1.2.0" \
  run_resolve_case "$ws1"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "should-release")" "true" "Case 4 should-release"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "reason")" "explicit_tag" "Case 4 reason"
echo "    [PASS] Case 4: matching tag ref passes"

# Case 5: Tag mismatch -> fails loudly
rc5=0
EVENT_NAME="push" EVENT_REF_TYPE="tag" EVENT_REF_NAME="v9.9.9" EVENT_REF="refs/tags/v9.9.9" \
  run_resolve_case "$ws1" || rc5=$?
if [ "$rc5" -eq 0 ]; then
  echo "[FAIL] Case 5: expected tag mismatch to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "Version mismatch" "Case 5 error message"
echo "    [PASS] Case 5: mismatched tag fails loudly"

# Case 6: workflow_dispatch without tag input uses manifest version
EVENT_NAME="workflow_dispatch" EVENT_REF_TYPE="branch" EVENT_REF_NAME="main" EVENT_REF="refs/heads/main" INPUT_TAG="" \
  run_resolve_case "$ws1"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "should-release")" "true" "Case 6 should-release"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "tag")" "v1.2.0" "Case 6 tag"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "reason")" "workflow_dispatch" "Case 6 reason"
echo "    [PASS] Case 6: workflow_dispatch defaults to manifest version"

echo "--> All resolve-release-version unit tests PASSED!"
