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
extract_action_step "$ACTION_FILE" "Mirror Release & Assets to GitHub" "$MIRROR_SCRIPT"

MOCK_BIN="${TMP_ROOT}/mock-bin"
setup_mirror_mock_bin "$MOCK_BIN"

run_mirror_case() {
  exec_mirror_case "$TMP_ROOT" "$MOCK_BIN" "$MIRROR_SCRIPT"
}

echo "--> Running publish-release GitHub mirroring test suite..."

# Case 1: Disabled by default makes zero HTTP calls and clears outputs
INPUT_MIRROR_GITHUB="false" run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "" "Case 1 release-id"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-mirror-repo")" "" "Case 1 mirror-repo"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/http.log" | tr -d ' ')" "0" "Case 1 zero HTTP calls"
echo "    [PASS] Case 1: mirror-github=false skips cleanly with zero HTTP calls"

# Case 2: Missing GH_MIRROR_TOKEN and GITHUB_MIRROR_TOKEN fails loudly even when Gitea GITHUB_TOKEN exists
case2_rc=0
GH_MIRROR_TOKEN="" GITHUB_MIRROR_TOKEN="" INPUT_MIRROR_GITHUB="true" run_mirror_case || case2_rc=$?
if [ "$case2_rc" -eq 0 ]; then
  echo "[FAIL] Case 2: expected missing GH_MIRROR_TOKEN to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "GH_MIRROR_TOKEN" "Case 2 error mentions GH_MIRROR_TOKEN"
echo "    [PASS] Case 2: missing GH_MIRROR_TOKEN / GITHUB_MIRROR_TOKEN fails loudly"

# Case 3: Auto-discovery from push_mirrors, release creation, asset upload, and -K token isolation via GH_MIRROR_TOKEN
GH_MIRROR_TOKEN="ghp-secret-mirror-token" \
  GITHUB_MIRROR_TOKEN="" \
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
  GH_MIRROR_TOKEN="" \
  GITHUB_MIRROR_TOKEN="" \
  INPUT_GITHUB_MIRROR_REPO="https://github.com/GrigorTonikyan/actions.git" \
  run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-mirror-repo")" "GrigorTonikyan/actions" "Case 7 normalized slug"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "dry-run" "Case 7 dry-run id"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/http.log" | tr -d ' ')" "0" "Case 7 zero HTTP calls in dry-run"
echo "    [PASS] Case 7: dry-run normalizes URL override with zero network mutations"

# Case 8: Legacy GITHUB_MIRROR_TOKEN fallback remains supported when GH_MIRROR_TOKEN is unset
GH_MIRROR_TOKEN="" \
  GITHUB_MIRROR_TOKEN="ghp-legacy-fallback-token" \
  MOCK_PUSH_MIRRORS_JSON='[{"remote_address":"https://github.com/GrigorTonikyan/cddm.git"}]' \
  run_mirror_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "777" "Case 8 fallback created release id"
assert_contains "$(cat "${LAST_CASE_DIR}/curl-cfg.log")" "Authorization: Bearer ghp-legacy-fallback-token" "Case 8 fallback token via -K"
echo "    [PASS] Case 8: GITHUB_MIRROR_TOKEN fallback works when GH_MIRROR_TOKEN is unset"

# Case 9: push_mirrors-sync HTTP 403 logs warning status and response snippet, then falls back cleanly
GH_MIRROR_TOKEN="ghp-secret-mirror-token" \
  INPUT_GITHUB_MIRROR_REPO="GrigorTonikyan/cddm" \
  MOCK_TAG_NEVER_READY="true" \
  MOCK_SYNC_HTTP_CODE="403" \
  MOCK_SYNC_BODY='{"message":"user should have permission"}' \
  run_mirror_case
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "HTTP 403" "Case 9 logs HTTP 403"
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "user should have permission" "Case 9 logs sync response snippet"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "777" "Case 9 succeeds via fallback"
echo "    [PASS] Case 9: push_mirrors-sync non-2xx status and snippet logged cleanly"

# Case 10: Lagging tag triggers Git Data API POST /git/refs + target_commitish release creation
GH_MIRROR_TOKEN="ghp-secret-mirror-token" \
  INPUT_GITHUB_MIRROR_REPO="GrigorTonikyan/cddm" \
  INPUT_TARGET_COMMITISH="abc123def456" \
  MOCK_TAG_NEVER_READY="true" \
  run_mirror_case
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "GET https://api.github.example/repos/GrigorTonikyan/cddm/commits/abc123def456" "Case 10 verifies commit exists"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://api.github.example/repos/GrigorTonikyan/cddm/git/refs" "Case 10 creates tag ref"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" "refs/tags/v4.15.0" "Case 10 tag ref payload"
assert_contains "$(cat "${LAST_CASE_DIR}/http.log")" '"target_commitish": "abc123def456"' "Case 10 passes target_commitish"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "777" "Case 10 created release id"
echo "    [PASS] Case 10: creates missing GitHub tag ref via POST /git/refs and passes target_commitish"

# Case 11: POST /git/refs HTTP 422 race resolves when tag ref appears concurrently
GH_MIRROR_TOKEN="ghp-secret-mirror-token" \
  INPUT_GITHUB_MIRROR_REPO="GrigorTonikyan/cddm" \
  MOCK_TAG_NEVER_READY="true" \
  MOCK_GIT_REFS_HTTP_CODE="422" \
  MOCK_GIT_REFS_RACE_CREATE="true" \
  run_mirror_case
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "HTTP 422 race resolved" "Case 11 race resolved log"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "github-release-id")" "777" "Case 11 created release id"
echo "    [PASS] Case 11: HTTP 422 race on POST /git/refs re-verifies tag ref cleanly"

# Case 12: Missing commit on GitHub (404) fails closed with zero POST /git/refs or /releases calls
case12_rc=0
GH_MIRROR_TOKEN="ghp-secret-mirror-token" \
  INPUT_GITHUB_MIRROR_REPO="GrigorTonikyan/cddm" \
  MOCK_TAG_NEVER_READY="true" \
  MOCK_COMMIT_HTTP_CODE="404" \
  run_mirror_case || case12_rc=$?
if [ "$case12_rc" -eq 0 ]; then
  echo "[FAIL] Case 12: expected missing commit on GitHub to fail closed"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "is not present on 'GrigorTonikyan/cddm'" "Case 12 error mentions missing commit"
assert_not_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://api.github.example/repos/GrigorTonikyan/cddm/git/refs" "Case 12 zero git/refs POST"
assert_not_contains "$(cat "${LAST_CASE_DIR}/http.log")" "POST https://api.github.example/repos/GrigorTonikyan/cddm/releases" "Case 12 zero releases POST"
echo "    [PASS] Case 12: missing commit on GitHub fails closed without creating ref or release"

echo "[PASS] All publish-release GitHub mirroring tests passed!"
