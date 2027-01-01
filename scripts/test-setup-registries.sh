#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/setup-registries/action.yaml"

[ -f "$ACTION_FILE" ] || { echo "[FAIL] Missing ${ACTION_FILE}"; exit 1; }

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

REG_SCRIPT="${TMP_ROOT}/configure-registries.sh"
extract_action_step "$ACTION_FILE" "Configure Private Package Manager Registries" "$REG_SCRIPT"

FAKE_CA="${TMP_ROOT}/ca.crt"
printf 'FAKE-CA\n' > "$FAKE_CA"

export GITHUB_SERVER_URL="https://example.invalid"
export GITHUB_REPOSITORY_OWNER="gt-dev"
export GITHUB_ACTOR="gt-dev"
export SSL_CERT_FILE="$FAKE_CA"
export INPUT_SERVER_URL="https://example.invalid"
export INPUT_OWNER="gt-dev"

run_case() {
  local cargo_on="$1" npm_on="$2" pypi_on="$3" reg_name="$4" tok="$5"
  local case_dir
  case_dir="$(mktemp -d "${TMP_ROOT}/c.XXXXXX")"
  mkdir -p "${case_dir}/home" "${case_dir}/work" "${case_dir}/cargo-home"
  LAST_CASE_DIR="$case_dir"
  local rc=0
  (
    cd "${case_dir}/work"
    HOME="${case_dir}/home" CARGO_HOME="${case_dir}/cargo-home" \
      GITHUB_ENV="${case_dir}/env" GITHUB_OUTPUT="${case_dir}/output" \
      INPUT_CARGO="$cargo_on" INPUT_NPM="$npm_on" INPUT_PYPI="$pypi_on" \
      INPUT_CARGO_NAME="$reg_name" INPUT_TOKEN="$tok" \
      bash "$REG_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  return "$rc"
}

echo "--> Running setup-registries unit test suite..."

# Case 1: Custom CARGO_HOME writes both CARGO_HOME/config.toml and HOME/.cargo/config.toml + GITHUB_ENV
run_case "true" "false" "false" "gitea" ""
for cfg_file in "${LAST_CASE_DIR}/cargo-home/config.toml" "${LAST_CASE_DIR}/home/.cargo/config.toml"; do
  [ -f "$cfg_file" ] || { echo "[FAIL] Case 1: missing ${cfg_file}"; exit 1; }
  cfg_content="$(cat "$cfg_file")"
  assert_contains "$cfg_content" 'global-credential-providers = ["cargo:token"]' "Case 1 global-credential-providers"
  assert_contains "$cfg_content" 'credential-provider = "cargo:token"' "Case 1 registry credential-provider"
  assert_contains "$cfg_content" 'index = "sparse+https://example.invalid/api/packages/gt-dev/cargo/"' "Case 1 sparse index"
  assert_contains "$cfg_content" "cainfo = \"${FAKE_CA}\"" "Case 1 cainfo"
  assert_contains "$cfg_content" 'git-fetch-with-cli = true' "Case 1 git-fetch-with-cli"
done
env_content="$(cat "${LAST_CASE_DIR}/env")"
assert_contains "$env_content" "CARGO_REGISTRY_GLOBAL_CREDENTIAL_PROVIDERS=cargo:token" "Case 1 env global provider"
assert_contains "$env_content" "CARGO_REGISTRIES_GITEA_INDEX=sparse+https://example.invalid/api/packages/gt-dev/cargo/" "Case 1 env index"
assert_contains "$env_content" "CARGO_REGISTRIES_GITEA_CREDENTIAL_PROVIDER=cargo:token" "Case 1 env provider"
assert_contains "$env_content" "CARGO_HTTP_CAINFO=${FAKE_CA}" "Case 1 env cainfo"
assert_contains "$env_content" "CARGO_NET_GIT_FETCH_WITH_CLI=true" "Case 1 env git-fetch-with-cli"
echo "    [PASS] Case 1: custom CARGO_HOME and HOME/.cargo config.toml + GITHUB_ENV configured"

# Case 2: Token handling (Bearer prefixing, no double-prefix, zero log/env leak, zero workspace files)
SECRET_RAW="super-secret-cargo-tok"
run_case "true" "false" "false" "gitea" "$SECRET_RAW"
for cred_file in "${LAST_CASE_DIR}/cargo-home/credentials.toml" "${LAST_CASE_DIR}/home/.cargo/credentials.toml"; do
  [ -f "$cred_file" ] || { echo "[FAIL] Case 2a: missing ${cred_file}"; exit 1; }
  assert_contains "$(cat "$cred_file")" "token = \"Bearer ${SECRET_RAW}\"" "Case 2a Bearer prefix"
done
assert_not_contains "$(cat "${LAST_CASE_DIR}/log")" "$SECRET_RAW" "Case 2a no token echo in logs"
assert_not_contains "$(cat "${LAST_CASE_DIR}/env")" "$SECRET_RAW" "Case 2a no raw token in GITHUB_ENV"
assert_eq "$(find "${LAST_CASE_DIR}/work" -mindepth 1 | wc -l | tr -d ' ')" "0" "Case 2a zero workspace files"

run_case "true" "false" "false" "gitea" "Bearer ${SECRET_RAW}"
cred_prefixed="$(cat "${LAST_CASE_DIR}/cargo-home/credentials.toml")"
assert_contains "$cred_prefixed" "token = \"Bearer ${SECRET_RAW}\"" "Case 2b keeps single Bearer"
assert_not_contains "$cred_prefixed" "Bearer Bearer " "Case 2b no double Bearer prefix"
echo "    [PASS] Case 2: credentials.toml token normalized without leaks or workspace pollution"

# Case 3: Custom hyphenated cargo-registry-name normalizes env var suffix
run_case "true" "false" "false" "gt-private" ""
assert_contains "$(cat "${LAST_CASE_DIR}/cargo-home/config.toml")" "[registries.gt-private]" "Case 3 TOML section"
env3="$(cat "${LAST_CASE_DIR}/env")"
assert_contains "$env3" "CARGO_REGISTRIES_GT_PRIVATE_INDEX=sparse+https://example.invalid/api/packages/gt-dev/cargo/" "Case 3 env index"
assert_contains "$env3" "CARGO_REGISTRIES_GT_PRIVATE_CREDENTIAL_PROVIDER=cargo:token" "Case 3 env provider"
echo "    [PASS] Case 3: hyphenated cargo-registry-name normalized in TOML and GITHUB_ENV"

# Case 4: cargo=false skips Cargo config and env while configuring PyPI/NPM
run_case "false" "true" "true" "gitea" ""
[ ! -f "${LAST_CASE_DIR}/cargo-home/config.toml" ] || { echo "[FAIL] Case 4: unexpected cargo config.toml"; exit 1; }
assert_not_contains "$(cat "${LAST_CASE_DIR}/env")" "CARGO_" "Case 4 zero CARGO_ env vars"
[ -f "${LAST_CASE_DIR}/home/.npmrc" ] || { echo "[FAIL] Case 4: missing .npmrc"; exit 1; }
[ -f "${LAST_CASE_DIR}/home/.config/uv/uv.toml" ] || { echo "[FAIL] Case 4: missing uv.toml"; exit 1; }
echo "    [PASS] Case 4: cargo=false skips Cargo while configuring PyPI and NPM"

# Case 5: Unsafe cargo-registry-name rejected fail-closed
if run_case "true" "false" "false" "bad;name" ""; then
  echo "[FAIL] Case 5: expected unsafe cargo-registry-name to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "Invalid cargo-registry-name" "Case 5 error message"
echo "    [PASS] Case 5: unsafe cargo-registry-name rejected fail-closed"

# Case 6: Validate generated config.toml with real cargo when available and nightly -Z supported
if command -v cargo >/dev/null 2>&1; then
  run_case "true" "false" "false" "gitea" ""
  probe_out=""
  if probe_out="$(CARGO_HOME="${LAST_CASE_DIR}/cargo-home" cargo -Z unstable-options config get registry.global-credential-providers 2>&1)"; then
    assert_contains "$probe_out" '["cargo:token"]' "Case 6 cargo config get"
    echo "    [PASS] Case 6: generated config.toml validated by cargo config get"
  else
    echo "    [INFO] Case 6: skipped cargo -Z config get check (unstable flag unavailable)"
  fi
else
  echo "    [INFO] Case 6: skipped (cargo not installed)"
fi

echo "[PASS] All setup-registries unit tests passed!"
