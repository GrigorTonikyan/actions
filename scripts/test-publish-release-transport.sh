#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/publish-release/action.yaml"

[ -f "$ACTION_FILE" ] || { echo "[FAIL] Missing ${ACTION_FILE}"; exit 1; }

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

DISPATCH_SCRIPT="${TMP_ROOT}/dispatch.sh"
extract_action_step "$ACTION_FILE" "Verify Binary Asset URLs & Dispatch Package Manager Manifests" "$DISPATCH_SCRIPT"

REAL_GIT="$(command -v git)"
MOCK_BIN="${TMP_ROOT}/mock-bin"
mkdir -p "$MOCK_BIN"

cat > "${MOCK_BIN}/git" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
orig_args=("$@")
repo_dir="."
while [ $# -gt 0 ]; do
  case "$1" in
    -C) repo_dir="$2"; shift 2 ;;
    -c) shift 2 ;;
    *) break ;;
  esac
done
subcmd="${1:-}"
[ $# -gt 0 ] && shift
has_ssh="no"
[ -n "${GIT_SSH_COMMAND:-}" ] && has_ssh="yes"
auth_info="${GIT_CONFIG_KEY_0:-}=${GIT_CONFIG_VALUE_0:-}"

if [ "$subcmd" = "clone" ]; then
  pos=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --depth|--branch) shift 2 ;;
      *) pos+=("$1"); shift ;;
    esac
  done
  url="${pos[0]}"
  dest="${pos[1]}"
  printf 'CLONE %s ssh=%s auth=%s\n' "$url" "$has_ssh" "$auth_info" >> "$MOCK_GIT_LOG"
  if [[ "$url" == ssh://* ]] && [ "${MOCK_SSH_CLONE_FAIL:-false}" = "true" ]; then
    mkdir -p "$dest"
    : > "${dest}/partial.tmp"
    echo "ssh: connect to host example.invalid port 30009: Connection refused" >&2
    exit 128
  fi
  "$REAL_GIT" clone --depth 1 --branch main "$MOCK_BARE_REPO" "$dest" >/dev/null 2>&1
  "$REAL_GIT" -C "$dest" remote set-url origin "$url"
  exit 0
elif [ "$subcmd" = "push" ]; then
  origin_url="$("$REAL_GIT" -C "$repo_dir" remote get-url origin 2>/dev/null || true)"
  printf 'PUSH %s ssh=%s auth=%s\n' "$origin_url" "$has_ssh" "$auth_info" >> "$MOCK_GIT_LOG"
  if [[ "$origin_url" == ssh://* ]] && [ "${MOCK_SSH_PUSH_FAIL:-false}" = "true" ]; then
    echo "ssh: connect to host example.invalid port 30009: Connection refused" >&2
    exit 128
  fi
  "$REAL_GIT" -C "$repo_dir" push "$MOCK_BARE_REPO" "HEAD:main" >/dev/null 2>&1
  exit 0
fi

exec "$REAL_GIT" "${orig_args[@]}"
EOF
chmod +x "${MOCK_BIN}/git"

run_transport_case() {
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp" "${case_dir}/work" "${case_dir}/seed"
  : > "${case_dir}/output"
  : > "${case_dir}/git.log"
  LAST_CASE_DIR="$case_dir"

  "$REAL_GIT" init --bare -b main "${case_dir}/bare.git" >/dev/null 2>&1
  "$REAL_GIT" -C "${case_dir}/seed" init -b main >/dev/null 2>&1
  "$REAL_GIT" -C "${case_dir}/seed" config user.name "Seed"
  "$REAL_GIT" -C "${case_dir}/seed" config user.email "seed@example.invalid"
  : > "${case_dir}/seed/README.md"
  "$REAL_GIT" -C "${case_dir}/seed" add README.md
  "$REAL_GIT" -C "${case_dir}/seed" commit -q -m "init"
  "$REAL_GIT" -C "${case_dir}/seed" push "${case_dir}/bare.git" main >/dev/null 2>&1

  local sums_file="${case_dir}/SHA256SUMS.txt"
  cat > "$sums_file" << 'EOF'
a111111111111111111111111111111111111111111111111111111111111111  cddm-v4.16.0-aarch64-apple-darwin.tar.gz
b222222222222222222222222222222222222222222222222222222222222222  cddm-v4.16.0-x86_64-unknown-linux-gnu.tar.gz
EOF

  local rc=0
  (
    for kv in \
      "PATH=${MOCK_BIN}:${PATH}" \
      "REAL_GIT=${REAL_GIT}" \
      "MOCK_BARE_REPO=${case_dir}/bare.git" \
      "MOCK_GIT_LOG=${case_dir}/git.log" \
      "MOCK_SSH_CLONE_FAIL=${MOCK_SSH_CLONE_FAIL:-false}" \
      "MOCK_SSH_PUSH_FAIL=${MOCK_SSH_PUSH_FAIL:-false}" \
      "RUNNER_TEMP=${case_dir}/tmp" \
      "PKG_DISPATCH_WORK_ROOT=${case_dir}/work" \
      "GITHUB_OUTPUT=${case_dir}/output" \
      "CHECKSUMS_PATH=${sums_file}" \
      "APP_NAME=cddm" \
      "SEMVER=4.16.0" \
      "TAG_NAME=v4.16.0" \
      "SERVER_URL=https://example.invalid" \
      "REPO_OWNER=gt-dev" \
      "REPO_NAME=cddm" \
      "HOMEBREW_TAP_DEPLOY_KEY=${HOMEBREW_TAP_DEPLOY_KEY-}" \
      "GITEA_TOKEN=${GITEA_TOKEN-}" \
      "RELEASE_BOT_TOKEN=${RELEASE_BOT_TOKEN-}" \
      "GITHUB_TOKEN=${GITHUB_TOKEN-}" \
      "INPUT_DISPATCH_HOMEBREW=true" \
      "INPUT_HOMEBREW_COMPLETIONS=false" \
      "INPUT_DISPATCH_SCOOP=false" \
      "INPUT_DISPATCH_WINGET=false" \
      "INPUT_VERIFY_URLS=false" \
      "INPUT_SOURCE_PRIVATE=false" \
      "INPUT_DRY_RUN=false" \
      "INPUT_SSH_PORT=30009"; do
      export "$kv"
    done
    bash "$DISPATCH_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?

  local leftover_keys
  leftover_keys="$(find "${case_dir}/tmp" -name 'deploy-key.*' 2>/dev/null || true)"
  if [ -n "$leftover_keys" ]; then
    echo "[FAIL] Ephemeral deploy key file leaked: ${leftover_keys}"
    exit 1
  fi
  return "$rc"
}

echo "--> Running publish-release SSH-to-HTTPS transport fallback test suite..."

# Case 1: SSH clone refused -> cleans partial dir, warns, falls back to HTTPS clone & push
HOMEBREW_TAP_DEPLOY_KEY="fake-ssh-key" GITEA_TOKEN="gitea-fallback-token" \
  RELEASE_BOT_TOKEN="" GITHUB_TOKEN="" \
  MOCK_SSH_CLONE_FAIL="true" MOCK_SSH_PUSH_FAIL="false" \
  run_transport_case
case1_log="$(cat "${LAST_CASE_DIR}/log")"
case1_git="$(cat "${LAST_CASE_DIR}/git.log")"
assert_contains "$case1_log" "::warning::[WARN] SSH deploy clone failed for gt-dev/homebrew-tap (example.invalid:30009); falling back to HTTPS token transport." "Case 1 warning"
assert_contains "$case1_git" "CLONE ssh://git@example.invalid:30009/gt-dev/homebrew-tap.git ssh=yes" "Case 1 initial SSH clone attempt"
assert_contains "$case1_git" "CLONE https://example.invalid/gt-dev/homebrew-tap.git ssh=no auth=http.https://example.invalid/.extraHeader=Authorization: token gitea-fallback-token" "Case 1 HTTPS clone fallback"
assert_contains "$case1_git" "PUSH https://example.invalid/gt-dev/homebrew-tap.git ssh=no auth=http.https://example.invalid/.extraHeader=Authorization: token gitea-fallback-token" "Case 1 direct HTTPS push"
assert_not_contains "$case1_git" "PUSH ssh://" "Case 1 skips redundant SSH push after HTTPS clone"
assert_contains "$("$REAL_GIT" --git-dir="${LAST_CASE_DIR}/bare.git" ls-tree -r --name-only main)" "Formula/cddm.rb" "Case 1 committed formula"
echo "    [PASS] Case 1: SSH clone failure cleans partial dir and falls back to HTTPS clone+push"

# Case 2: SSH clone succeeds, SSH push refused -> warns and falls back to HTTPS push via RELEASE_BOT_TOKEN
HOMEBREW_TAP_DEPLOY_KEY="fake-ssh-key" GITEA_TOKEN="" \
  RELEASE_BOT_TOKEN="bot-fallback-token" GITHUB_TOKEN="" \
  MOCK_SSH_CLONE_FAIL="false" MOCK_SSH_PUSH_FAIL="true" \
  run_transport_case
case2_log="$(cat "${LAST_CASE_DIR}/log")"
case2_git="$(cat "${LAST_CASE_DIR}/git.log")"
assert_contains "$case2_log" "::warning::[WARN] SSH deploy push failed for gt-dev/homebrew-tap (example.invalid:30009); falling back to HTTPS token transport." "Case 2 warning"
assert_contains "$case2_git" "CLONE ssh://git@example.invalid:30009/gt-dev/homebrew-tap.git ssh=yes" "Case 2 SSH clone"
assert_contains "$case2_git" "PUSH ssh://git@example.invalid:30009/gt-dev/homebrew-tap.git ssh=yes" "Case 2 initial SSH push attempt"
assert_contains "$case2_git" "PUSH https://example.invalid/gt-dev/homebrew-tap.git ssh=no auth=http.https://example.invalid/.extraHeader=Authorization: token bot-fallback-token" "Case 2 HTTPS push fallback"
assert_contains "$("$REAL_GIT" --git-dir="${LAST_CASE_DIR}/bare.git" ls-tree -r --name-only main)" "Formula/cddm.rb" "Case 2 committed formula"
echo "    [PASS] Case 2: SSH push failure falls back to HTTPS token push"

# Case 3: Both SSH clone and SSH push succeed with zero HTTPS fallback
HOMEBREW_TAP_DEPLOY_KEY="fake-ssh-key" GITEA_TOKEN="unused-token" \
  RELEASE_BOT_TOKEN="" GITHUB_TOKEN="" \
  MOCK_SSH_CLONE_FAIL="false" MOCK_SSH_PUSH_FAIL="false" \
  run_transport_case
case3_log="$(cat "${LAST_CASE_DIR}/log")"
case3_git="$(cat "${LAST_CASE_DIR}/git.log")"
assert_not_contains "$case3_log" "falling back to HTTPS" "Case 3 no fallback warning"
assert_contains "$case3_git" "CLONE ssh://git@example.invalid:30009/gt-dev/homebrew-tap.git ssh=yes" "Case 3 SSH clone"
assert_contains "$case3_git" "PUSH ssh://git@example.invalid:30009/gt-dev/homebrew-tap.git ssh=yes" "Case 3 SSH push"
assert_not_contains "$case3_git" "https://" "Case 3 zero HTTPS calls"
echo "    [PASS] Case 3: healthy SSH transport uses SSH exclusively"

# Case 4 & 5: Fail-closed when SSH fails and no fallback token exists
for fail_mode in clone push; do
  rc=0
  if [ "$fail_mode" = "clone" ]; then
    HOMEBREW_TAP_DEPLOY_KEY="fake-ssh-key" GITEA_TOKEN="" RELEASE_BOT_TOKEN="" GITHUB_TOKEN="" \
      MOCK_SSH_CLONE_FAIL="true" MOCK_SSH_PUSH_FAIL="false" run_transport_case || rc=$?
  else
    HOMEBREW_TAP_DEPLOY_KEY="fake-ssh-key" GITEA_TOKEN="" RELEASE_BOT_TOKEN="" GITHUB_TOKEN="" \
      MOCK_SSH_CLONE_FAIL="false" MOCK_SSH_PUSH_FAIL="true" run_transport_case || rc=$?
  fi
  [ "$rc" -ne 0 ] || { echo "[FAIL] Expected SSH ${fail_mode} without token to fail closed"; exit 1; }
  assert_contains "$(cat "${LAST_CASE_DIR}/log")" "no GITEA_TOKEN/RELEASE_BOT_TOKEN/GITHUB_TOKEN" "Case ${fail_mode} fail-closed error"
done
echo "    [PASS] Cases 4-5: SSH clone/push failures without fallback token fail closed"

echo "[PASS] All publish-release transport fallback tests passed!"
