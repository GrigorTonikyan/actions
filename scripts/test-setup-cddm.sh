#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/setup-cddm/action.yaml"

if [ ! -f "$ACTION_FILE" ]; then
  echo "[FAIL] Missing ${ACTION_FILE}"
  exit 1
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"

INSTALL_SCRIPT="${TMP_ROOT}/install-cddm.sh"
extract_action_step "$ACTION_FILE" "Install Latest or Pinned Verified CDDM Binary" "$INSTALL_SCRIPT"

FIXTURES_DIR="${TMP_ROOT}/fixtures"
mkdir -p "$FIXTURES_DIR"

build_mock_release() {
  local tag="$1"
  local semver="${tag#v}"
  local rel_dir="${FIXTURES_DIR}/${tag}"
  mkdir -p "${rel_dir}/payload"

  cat > "${rel_dir}/payload/cddm" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then
  printf 'cddm %s\n' "${semver}"
  exit 0
fi
exit 0
EOF
  chmod +x "${rel_dir}/payload/cddm"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${rel_dir}/payload/cddm-mcp"
  chmod +x "${rel_dir}/payload/cddm-mcp"

  local arch_name="cddm-${tag}-x86_64-unknown-linux-gnu.tar.gz"
  tar -czf "${rel_dir}/${arch_name}" -C "${rel_dir}/payload" cddm cddm-mcp
  local sha
  sha="$(sha256sum "${rel_dir}/${arch_name}" | awk '{print tolower($1)}')"
  if [ "${MOCK_ZERO_HASH:-false}" = "true" ]; then
    sha="0000000000000000000000000000000000000000000000000000000000000000"
  fi
  printf '%s  %s\n' "$sha" "$arch_name" > "${rel_dir}/SHA256SUMS.txt"
  printf '%s' "$sha" > "${rel_dir}/sha256"
}

PINNED_VER="$(grep 'PINNED_VERSION="' "$ACTION_FILE" | head -n1 | awk -F'"' '{print $2}')"
PINNED_SHA="$(grep 'PINNED_SHA256="' "$ACTION_FILE" | head -n1 | awk -F'"' '{print $2}')"

build_mock_release "v4.12.0"
build_mock_release "v4.10.5"
build_mock_release "$PINNED_VER"

MOCK_BIN="${TMP_ROOT}/mock-bin"
mkdir -p "$MOCK_BIN"

cat > "${MOCK_BIN}/uname" << 'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-m" ]; then
  printf 'x86_64\n'
  exit 0
fi
printf 'Linux\n'
EOF
chmod +x "${MOCK_BIN}/uname"

cat > "${MOCK_BIN}/curl" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [ -n "${MOCK_CURL_ARGS_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$MOCK_CURL_ARGS_LOG"
fi

out=""
url=""
has_cfg="false"
is_head="false"
while [ $# -gt 0 ]; do
  case "$1" in
    -o)
      out="$2"
      shift 2
      ;;
    -K)
      has_cfg="true"
      if [ -n "${MOCK_CURL_CFG_PERM_LOG:-}" ] && [ -f "$2" ]; then
        cat "$2" > "$MOCK_CURL_CFG_PERM_LOG"
      fi
      shift 2
      ;;
    -*I*|*--head*)
      is_head="true"
      shift
      ;;
    -*)
      shift
      ;;
    *)
      url="$1"
      shift
      ;;
  esac
done

if [[ "$url" == */releases\?* ]] || [[ "$url" == */releases/latest ]]; then
  if [ "${MOCK_LATEST_FAIL:-false}" = "true" ]; then
    exit 22
  fi
  if [[ "$url" == *"/wrong-org/cddm/"* ]]; then
    exit 22
  fi
  latest_tag="${MOCK_LATEST_TAG:-v4.12.0}"
  ready_entry="$(printf '{"id":999,"tag_name":"%s","draft":false,"prerelease":false,"assets":[{"name":"cddm-%s-x86_64-unknown-linux-gnu.tar.gz"},{"name":"SHA256SUMS.txt"}]}' "$latest_tag" "$latest_tag")"
  if [ -n "${MOCK_INCOMPLETE_TAG:-}" ]; then
    incomplete_entry="$(printf '{"id":1000,"tag_name":"%s","draft":false,"prerelease":false,"assets":[]}' "$MOCK_INCOMPLETE_TAG")"
    printf '[%s,%s]\n' "$incomplete_entry" "$ready_entry" > "$out"
  else
    printf '[%s]\n' "$ready_entry" > "$out"
  fi
  exit 0
fi

for tag in v4.12.0 v4.10.5 "${PINNED_VER:-v4.11.0}"; do
  if [[ "$url" == *"/releases/download/${tag}/SHA256SUMS.txt" ]]; then
    if [ "$is_head" = "true" ]; then
      test -f "${MOCK_FIXTURES}/${tag}/SHA256SUMS.txt" && exit 0 || exit 22
    fi
    if [ "${MOCK_ZERO_SHA256SUMS:-false}" = "true" ]; then
      printf '0000000000000000000000000000000000000000000000000000000000000000  cddm-%s-x86_64-unknown-linux-gnu.tar.gz\n' "$tag" > "$out"
    else
      cp "${MOCK_FIXTURES}/${tag}/SHA256SUMS.txt" "$out"
    fi
    exit 0
  fi
  arch_file="cddm-${tag}-x86_64-unknown-linux-gnu.tar.gz"
  if [[ "$url" == *"/releases/download/${tag}/${arch_file}" ]]; then
    if [ "$is_head" = "true" ]; then
      test -f "${MOCK_FIXTURES}/${tag}/${arch_file}" && exit 0 || exit 22
    fi
    cp "${MOCK_FIXTURES}/${tag}/${arch_file}" "$out"
    exit 0
  fi
done

echo "Mock curl unhandled URL: $url (has_cfg=$has_cfg)" >&2
exit 22
EOF
chmod +x "${MOCK_BIN}/curl"

# Provide minimal jq override check: test POSIX fallback too by masking jq when requested
run_case() {
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp" "${case_dir}/dest" "${case_dir}/prebin"
  : > "${case_dir}/output"
  : > "${case_dir}/path"
  LAST_CASE_DIR="$case_dir"

  local extra_path=""
  if [ -n "${PREINSTALLED_CDDM_VER:-}" ]; then
    cat > "${case_dir}/prebin/cddm" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then
  printf 'cddm %s\n' "${PREINSTALLED_CDDM_VER}"
  exit 0
fi
exit 0
EOF
    chmod +x "${case_dir}/prebin/cddm"
    extra_path="${case_dir}/prebin:"
  fi

  local rc=0
  (
    export PATH="${MOCK_BIN}:${extra_path}/usr/bin:/bin"
    export MOCK_FIXTURES="$FIXTURES_DIR"
    export PINNED_VER="$PINNED_VER"
    export RUNNER_TEMP="${case_dir}/tmp"
    export GITHUB_OUTPUT="${case_dir}/output"
    export GITHUB_PATH="${case_dir}/path"
    export GITHUB_SERVER_URL="https://example.invalid"
    export GITHUB_REPOSITORY_OWNER="${MOCK_REPO_OWNER:-gt-dev}"
    export GITHUB_ACTION_REPOSITORY="${MOCK_ACTION_REPO:-gt-dev/actions}"
    export INPUT_VERSION="${INPUT_VERSION:-latest}"
    export INPUT_SHA256="${INPUT_SHA256:-}"
    export INPUT_REPOSITORY="${INPUT_REPOSITORY:-${MOCK_REPO_OWNER:-gt-dev}/cddm}"
    export INPUT_SERVER_URL="${INPUT_SERVER_URL:-https://example.invalid}"
    export INPUT_DESTINATION="${case_dir}/dest"
    export INPUT_TOKEN="${INPUT_TOKEN:-}"
    export GITHUB_TOKEN="${MOCK_GITHUB_TOKEN:-}"
    export GITEA_TOKEN="${MOCK_GITEA_TOKEN:-}"
    export MOCK_LATEST_TAG="${MOCK_LATEST_TAG:-v4.12.0}"
    export MOCK_INCOMPLETE_TAG="${MOCK_INCOMPLETE_TAG:-}"
    export MOCK_LATEST_FAIL="${MOCK_LATEST_FAIL:-false}"
    export MOCK_ZERO_SHA256SUMS="${MOCK_ZERO_SHA256SUMS:-false}"
    export MOCK_CURL_ARGS_LOG="${case_dir}/curl-args.log"
    export MOCK_CURL_CFG_PERM_LOG="${case_dir}/curl-cfg.log"
    bash "$INSTALL_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  return "$rc"
}

echo "--> Running setup-cddm unit test suite..."

# Case 1: Default latest resolves newest release (v4.12.0), verifies SHA256SUMS.txt, and installs
PREINSTALLED_CDDM_VER="" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.12.0" "Case 1 resolved version"
assert_eq "$(grep '^tag=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "v4.12.0" "Case 1 resolved tag"
assert_eq "$(grep '^cached=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "false" "Case 1 cached=false"
assert_eq "$("${LAST_CASE_DIR}/dest/cddm" --version)" "cddm 4.12.0" "Case 1 installed binary version"
echo "    [PASS] Case 1: version=latest resolves newest release and verifies SHA256SUMS.txt"

# Case 2: Pre-installed older version (4.9.2) upgrades cleanly to latest (4.12.0)
PREINSTALLED_CDDM_VER="4.9.2" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.12.0" "Case 2 upgraded version"
assert_eq "$(grep '^cached=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "false" "Case 2 does not false-hit cache"
echo "    [PASS] Case 2: outdated pre-installed binary is upgraded to latest"

# Case 3: Pre-installed matching latest (4.12.0) hits fast-path without download
PREINSTALLED_CDDM_VER="4.12.0" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.12.0" "Case 3 fast-path version"
assert_eq "$(grep '^cached=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "true" "Case 3 cached=true"
echo "    [PASS] Case 3: up-to-date binary hits fast-path"

# Case 4: /releases/latest outage fails loudly (refuses silent downgrade)
if PREINSTALLED_CDDM_VER="" MOCK_LATEST_FAIL="true" INPUT_VERSION="latest" run_case; then
  echo "[FAIL] Case 4: expected failure when /releases/latest fails"
  exit 1
fi
if ! grep -q "Refusing silent version downgrade" "${LAST_CASE_DIR}/log"; then
  echo "[FAIL] Case 4: expected silent downgrade error guard"
  cat "${LAST_CASE_DIR}/log"
  exit 1
fi
echo "    [PASS] Case 4: /releases/latest failure refuses silent version downgrade"

# Case 5: Zeroed 0{64} digest in SHA256SUMS.txt is rejected
if PREINSTALLED_CDDM_VER="" MOCK_LATEST_TAG="v4.12.0" MOCK_ZERO_SHA256SUMS="true" INPUT_VERSION="latest" run_case; then
  echo "[FAIL] Case 5: expected zeroed SHA256SUMS.txt digest to be rejected"
  exit 1
fi
if ! grep -q "forbidden all-zero SHA-256" "${LAST_CASE_DIR}/log"; then
  echo "[FAIL] Case 5: expected all-zero checksum error message"
  cat "${LAST_CASE_DIR}/log"
  exit 1
fi
echo "    [PASS] Case 5: all-zero 0{64} SHA-256 checksum rejected"

# Case 6: Explicit pinned version override (4.10.5) installs requested version
PREINSTALLED_CDDM_VER="" INPUT_VERSION="4.10.5" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.10.5" "Case 6 explicit version"
assert_eq "$(grep '^tag=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "v4.10.5" "Case 6 explicit tag"
echo "    [PASS] Case 6: explicit semver override installs requested version"

# Case 7: Optional token passed via curl -K config file, never in CLI args or URLs
PREINSTALLED_CDDM_VER="" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" INPUT_TOKEN="super-secret-token" run_case
if grep -q "super-secret-token" "${LAST_CASE_DIR}/curl-args.log"; then
  echo "[FAIL] Case 7: token leaked into curl CLI arguments"
  exit 1
fi
if ! grep -q 'Authorization: token super-secret-token' "${LAST_CASE_DIR}/curl-cfg.log"; then
  echo "[FAIL] Case 7: expected Authorization header in curl -K config"
  exit 1
fi
echo "    [PASS] Case 7: token transmitted strictly via curl -K config (zero CLI/URL leak)"

# Case 8: Cross-org consumer (wrong-org/cddm) falls back to action owner repository (gt-dev/cddm)
PREINSTALLED_CDDM_VER="" MOCK_REPO_OWNER="wrong-org" MOCK_ACTION_REPO="gt-dev/actions" INPUT_REPOSITORY="wrong-org/cddm" INPUT_VERSION="latest" MOCK_LATEST_TAG="v4.12.0" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.12.0" "Case 8 fallback version"
echo "    [PASS] Case 8: cross-org consumer falls back cleanly to action owner cddm repo"

# Case 9: Explicit SHA-256 override accepts matching digest and rejects mismatched digest
V4105_SHA="$(cat "${FIXTURES_DIR}/v4.10.5/sha256")"
PREINSTALLED_CDDM_VER="" INPUT_VERSION="v4.10.5" INPUT_SHA256="$V4105_SHA" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.10.5" "Case 9 matching override version"
if PREINSTALLED_CDDM_VER="" INPUT_VERSION="v4.10.5" INPUT_SHA256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" run_case; then
  echo "[FAIL] Case 9: expected mismatched SHA-256 override to fail"
  exit 1
fi
echo "    [PASS] Case 9: explicit sha256 override validates match and rejects mismatch"

# Case 10: Incomplete latest release (assets pending) is skipped cleanly in favor of newest ready release
PREINSTALLED_CDDM_VER="" MOCK_INCOMPLETE_TAG="v4.13.0" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" run_case
assert_eq "$(grep '^version=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "4.12.0" "Case 10 skips incomplete release"
assert_eq "$(grep '^tag=' "${LAST_CASE_DIR}/output" | cut -d= -f2)" "v4.12.0" "Case 10 ready tag"
echo "    [PASS] Case 10: incomplete latest release without binary assets is skipped cleanly"

# Case 11: action.yaml defaults inputs.token to ${{ github.token }}
TOKEN_DEFAULT="$(awk '
  /^  token:/ { in_tok = 1; next }
  in_tok && (/^[^[:space:]]/ || /^  [a-zA-Z0-9_-]+:/) { exit }
  in_tok && $1 == "default:" { print; exit }
' "$ACTION_FILE")"
if [[ "$TOKEN_DEFAULT" != *'${{ github.token }}'* ]]; then
  echo "[FAIL] Case 11: expected setup-cddm inputs.token default to reference github.token, got '${TOKEN_DEFAULT}'"
  exit 1
fi
echo "    [PASS] Case 11: setup-cddm inputs.token defaults to github.token"

# Case 12: Empty INPUT_TOKEN falls back to GITHUB_TOKEN strictly via curl -K config
PREINSTALLED_CDDM_VER="" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" INPUT_TOKEN="" MOCK_GITHUB_TOKEN="gh-fallback-token" run_case
if grep -q "gh-fallback-token" "${LAST_CASE_DIR}/curl-args.log"; then
  echo "[FAIL] Case 12: GITHUB_TOKEN leaked into curl CLI arguments"
  exit 1
fi
if ! grep -q 'Authorization: token gh-fallback-token' "${LAST_CASE_DIR}/curl-cfg.log"; then
  echo "[FAIL] Case 12: expected GITHUB_TOKEN fallback Authorization header in curl -K config"
  exit 1
fi
echo "    [PASS] Case 12: empty INPUT_TOKEN falls back to GITHUB_TOKEN via curl -K config"

# Case 13: Explicit INPUT_TOKEN takes precedence over GITHUB_TOKEN
PREINSTALLED_CDDM_VER="" MOCK_LATEST_TAG="v4.12.0" INPUT_VERSION="latest" INPUT_TOKEN="explicit-tok" MOCK_GITHUB_TOKEN="gh-fallback-token" run_case
if ! grep -q 'Authorization: token explicit-tok' "${LAST_CASE_DIR}/curl-cfg.log"; then
  echo "[FAIL] Case 13: expected explicit INPUT_TOKEN to override GITHUB_TOKEN"
  exit 1
fi
if grep -q 'gh-fallback-token' "${LAST_CASE_DIR}/curl-cfg.log"; then
  echo "[FAIL] Case 13: expected GITHUB_TOKEN not to be used when INPUT_TOKEN is set"
  exit 1
fi
echo "    [PASS] Case 13: explicit INPUT_TOKEN overrides GITHUB_TOKEN"

echo "[PASS] All setup-cddm unit tests passed!"
