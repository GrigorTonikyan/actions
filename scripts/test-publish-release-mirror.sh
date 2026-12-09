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

MIRROR_SCRIPT="${TMP_ROOT}/mirror-github.sh"
awk '
  BEGIN { in_step = 0; in_run = 0 }
  /^    - name: Mirror Release & Assets to GitHub/ { in_step = 1; next }
  in_step && /^    - name: / { exit }
  in_step && /^      run: \|/ { in_run = 1; next }
  in_step && in_run {
    sub(/\r$/, "")
    if ($0 ~ /^    - name: / || $0 ~ /^      [a-zA-Z0-9_-]+:/) {
      exit
    }
    sub(/^        /, "")
    print
  }
' "$ACTION_FILE" > "$MIRROR_SCRIPT"

if [ ! -s "$MIRROR_SCRIPT" ]; then
  echo "[FAIL] Failed to extract mirror-github script from ${ACTION_FILE}"
  exit 1
fi

MOCK_BIN="${TMP_ROOT}/mock-bin"
setup_mirror_mock_bin "$MOCK_BIN"

run_mirror_case() {
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp" "${case_dir}/dist" "${case_dir}/state"
  : > "${case_dir}/output"
  : > "${case_dir}/http.log"
  : > "${case_dir}/curl-args.log"
  : > "${case_dir}/curl-cfg.log"
  LAST_CASE_DIR="$case_dir"

  printf 'binary-payload' > "${case_dir}/dist/cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz"
  printf 'b222222222222222222222222222222222222222222222222222222222222222  cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz\n' > "${case_dir}/dist/SHA256SUMS.txt"
  printf '## Release Notes\n- Initial verified build\n' > "${case_dir}/tmp/default-body.md"

  local rc=0
  PATH="${MOCK_BIN}:${PATH}" \
  RUNNER_TEMP="${case_dir}/tmp" \
  GITHUB_OUTPUT="${case_dir}/output" \
  MOCK_STATE_DIR="${case_dir}/state" \
  MOCK_HTTP_LOG="${case_dir}/http.log" \
  MOCK_CURL_ARGS_LOG="${case_dir}/curl-args.log" \
  MOCK_CURL_CFG_LOG="${case_dir}/curl-cfg.log" \
  GITHUB_MIRROR_API_URL="https://api.github.example" \
  GITHUB_MIRROR_UPLOAD_URL="https://uploads.github.example" \
  GITHUB_MIRROR_TAG_POLL_ATTEMPTS="${GITHUB_MIRROR_TAG_POLL_ATTEMPTS:-2}" \
  GITHUB_MIRROR_TAG_POLL_INTERVAL="0" \
  GITHUB_MIRROR_TOKEN="${GITHUB_MIRROR_TOKEN-}" \
  GITEA_TOKEN="${GITEA_TOKEN:-gitea-test-token}" \
  GITHUB_TOKEN="${GITHUB_TOKEN:-gitea-job-token}" \
  INPUT_MIRROR_GITHUB="${INPUT_MIRROR_GITHUB:-true}" \
  INPUT_GITHUB_MIRROR_REPO="${INPUT_GITHUB_MIRROR_REPO:-}" \
  INPUT_GITHUB_MIRROR_BODY_FILE="${INPUT_GITHUB_MIRROR_BODY_FILE:-}" \
  INPUT_TITLE="${INPUT_TITLE:-}" \
  INPUT_BODY="${INPUT_BODY:-}" \
  INPUT_BODY_FILE="${INPUT_BODY_FILE:-}" \
  INPUT_DRAFT="${INPUT_DRAFT:-false}" \
  INPUT_PRERELEASE="${INPUT_PRERELEASE:-false}" \
  INPUT_DRY_RUN="${INPUT_DRY_RUN:-false}" \
  INPUT_SOURCE_PRIVATE="${INPUT_SOURCE_PRIVATE:-}" \
  INPUT_TARGET_PRIVATE="${INPUT_TARGET_PRIVATE:-}" \
  INPUT_ARTIFACTS_DIR="${case_dir}/dist" \
  CHECKSUMS_PATH="${case_dir}/dist/SHA256SUMS.txt" \
  PUBLISH_ART_DIR="${case_dir}/dist" \
  UPLOADED_ASSETS="${UPLOADED_ASSETS:-$'cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz\nSHA256SUMS.txt'}" \
  PUBLISH_REL_TITLE="cddm v4.15.0" \
  PUBLISH_REL_BODY_PATH="${case_dir}/tmp/default-body.md" \
  PUBLISH_IS_DRAFT="false" \
  PUBLISH_IS_PRERELEASE="false" \
  APP_NAME="cddm" \
  SEMVER="4.15.0" \
  TAG_NAME="v4.15.0" \
  SERVER_URL="https://example.invalid" \
  REPO_OWNER="gt-dev" \
  REPO_NAME="cddm" \
  MOCK_PUSH_MIRRORS_JSON="${MOCK_PUSH_MIRRORS_JSON:-[]}" \
  MOCK_GITEA_PRIVATE="${MOCK_GITEA_PRIVATE:-false}" \
  MOCK_GH_PRIVATE="${MOCK_GH_PRIVATE:-false}" \
  MOCK_TAG_SYNC_REQUIRED="${MOCK_TAG_SYNC_REQUIRED:-false}" \
  MOCK_TAG_NEVER_READY="${MOCK_TAG_NEVER_READY:-false}" \
  MOCK_EXISTING_GH_REL_ID="${MOCK_EXISTING_GH_REL_ID:-}" \
  MOCK_GH_ASSETS_JSON="${MOCK_GH_ASSETS_JSON:-[]}" \
  bash "$MIRROR_SCRIPT" > "${case_dir}/log" 2>&1 || rc=$?

  return "$rc"
}

echo "--> Running publish-release GitHub mirroring test suite..."

# Case 1: Disabled by default makes zero HTTP calls and clears outputs
INPUT_MIRROR_GITHUB="false" run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "" "Case 1 release-id"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-mirror-repo")" "" "Case 1 mirror-repo"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/http.log" | tr -d ' ')" "0" "Case 1 zero HTTP calls"
echo "    [PASS] Case 1: mirror-github=false skips cleanly with zero HTTP calls"

# Case 2: Missing GITHUB_MIRROR_TOKEN fails loudly even when Gitea GITHUB_TOKEN exists
case2_rc=0
GITHUB_MIRROR_TOKEN="" INPUT_MIRROR_GITHUB="true" run_mirror_case || case2_rc=$?
if [ "$case2_rc" -eq 0 ]; then
  echo "[FAIL] Case 2: expected missing GITHUB_MIRROR_TOKEN to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "GITHUB_MIRROR_TOKEN" "Case 2 error mentions GITHUB_MIRROR_TOKEN"
echo "    [PASS] Case 2: missing GITHUB_MIRROR_TOKEN fails loudly"

# Case 3: Auto-discovery from push_mirrors, release creation, asset upload, and -K token isolation
GITHUB_MIRROR_TOKEN="ghp-secret-mirror-token" \
  MOCK_PUSH_MIRRORS_JSON='[{"remote_address":"https://github.com/GrigorTonikyan/cddm.git"}]' \
  run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-mirror-repo")" "GrigorTonikyan/cddm" "Case 3 auto-discovered repo"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "777" "Case 3 created release id"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://api.github.example/repos/GrigorTonikyan/cddm/releases" "Case 3 POST /releases"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://uploads.github.example/repos/GrigorTonikyan/cddm/releases/777/assets?name=cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz" "Case 3 uploaded archive"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://uploads.github.example/repos/GrigorTonikyan/cddm/releases/777/assets?name=SHA256SUMS.txt" "Case 3 uploaded SHA256SUMS.txt"
assert_not_contains "$(cat "${LAST_CASE_DIR}/curl-args.log")" "ghp-secret-mirror-token" "Case 3 token absent from CLI args"
assert_contains "$(cat "${LAST_CASE_DIR}/curl-cfg.log")" "Authorization: Bearer ghp-secret-mirror-token" "Case 3 token passed via -K config"
echo "    [PASS] Case 3: auto-discovers GitHub push mirror, creates release, uploads assets via -K auth"

# Case 4: Tag lag triggers push_mirrors-sync + poll, idempotent PATCH update, asset replace, custom body file
custom_notes="${TMP_ROOT}/custom-gh-notes.md"
printf 'Custom GitHub Mirror Notes\n' > "$custom_notes"
GITHUB_MIRROR_TOKEN="ghp-secret-mirror-token" \
  MOCK_PUSH_MIRRORS_JSON='[{"remote_address":"git@github.com:GrigorTonikyan/cddm.git"}]' \
  MOCK_TAG_SYNC_REQUIRED="true" \
  MOCK_EXISTING_GH_REL_ID="888" \
  MOCK_GH_ASSETS_JSON='[{"id":901,"name":"SHA256SUMS.txt"}]' \
  INPUT_GITHUB_MIRROR_BODY_FILE="$custom_notes" \
  run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "888" "Case 4 updated release id"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://example.invalid/api/v1/repos/gt-dev/cddm/push_mirrors-sync" "Case 4 triggered push_mirrors-sync"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "PATCH https://api.github.example/repos/GrigorTonikyan/cddm/releases/888" "Case 4 patched release"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "Custom GitHub Mirror Notes" "Case 4 custom body included"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "DELETE https://api.github.example/repos/GrigorTonikyan/cddm/releases/assets/901" "Case 4 deleted stale asset"
echo "    [PASS] Case 4: syncs lagging tag, updates existing release idempotently, replaces assets, uses custom body file"

# Case 5: Private source repo must fail closed when targeting public GitHub mirror
case5_rc=0
GITHUB_MIRROR_TOKEN="ghp-secret-mirror-token" \
  INPUT_GITHUB_MIRROR_REPO="GrigorTonikyan/forge-client" \
  INPUT_SOURCE_PRIVATE="true" MOCK_GH_PRIVATE="false" \
  run_mirror_case || case5_rc=$?
if [ "$case5_rc" -eq 0 ]; then
  echo "[FAIL] Case 5: expected private->public GitHub mirror to fail closed"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "refusing to expose private repository" "Case 5 security violation message"
assert_not_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://api.github.example" "Case 5 zero release creation calls"
echo "    [PASS] Case 5: fail-closed guard blocks private source repo mirroring to public GitHub"

# Case 6: Missing custom body file and missing push mirror fail loudly
case6a_rc=0
GITHUB_MIRROR_TOKEN="ghp-secret-mirror-token" \
  INPUT_GITHUB_MIRROR_REPO="GrigorTonikyan/cddm" \
  INPUT_GITHUB_MIRROR_BODY_FILE="${TMP_ROOT}/missing.md" \
  run_mirror_case || case6a_rc=$?
if [ "$case6a_rc" -eq 0 ]; then
  echo "[FAIL] Case 6a: expected missing github-mirror-body-file to fail"
  exit 1
fi
case6b_rc=0
GITHUB_MIRROR_TOKEN="ghp-secret-mirror-token" \
  MOCK_PUSH_MIRRORS_JSON='[]' \
  run_mirror_case || case6b_rc=$?
if [ "$case6b_rc" -eq 0 ]; then
  echo "[FAIL] Case 6b: expected missing GitHub push mirror to fail"
  exit 1
fi
echo "    [PASS] Case 6: missing custom body file and missing push mirror fail loudly"

# Case 7: Dry-run normalizes URL override without network mutations
INPUT_DRY_RUN="true" \
  GITHUB_MIRROR_TOKEN="" \
  INPUT_GITHUB_MIRROR_REPO="https://github.com/GrigorTonikyan/actions.git" \
  run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-mirror-repo")" "GrigorTonikyan/actions" "Case 7 normalized slug"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "dry-run" "Case 7 dry-run id"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/http.log" | tr -d ' ')" "0" "Case 7 zero HTTP calls in dry-run"
echo "    [PASS] Case 7: dry-run normalizes URL override with zero network mutations"

echo "[PASS] All publish-release GitHub mirroring tests passed!"
