#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ACTION_FILE="${REPO_ROOT}/verify-issue-checklists/action.yaml"

if [ ! -f "$ACTION_FILE" ]; then
  echo "[FAIL] Missing ${ACTION_FILE}"
  exit 1
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# shellcheck source=scripts/lib/test-assertions.sh
source "${SCRIPT_DIR}/lib/test-assertions.sh"

VERIFY_SCRIPT="${TMP_ROOT}/verify.sh"
extract_action_step "$ACTION_FILE" "Verify Linked Issue Acceptance Criteria Checklists" "$VERIFY_SCRIPT"

MOCK_BIN="${TMP_ROOT}/mock-bin"
mkdir -p "$MOCK_BIN"

if ! command -v jq >/dev/null 2>&1; then
  PY_BIN="$(command -v python || command -v python3 || true)"
  if [ -z "$PY_BIN" ] || ! "$PY_BIN" -c "import json" >/dev/null 2>&1; then
    PY_BIN="$(command -v python3 || true)"
  fi
  [ -n "$PY_BIN" ] && "$PY_BIN" -c "import json" >/dev/null 2>&1 || { echo "[FAIL] Need jq or python."; exit 1; }
  printf '#!%s\n' "$PY_BIN" > "${MOCK_BIN}/jq"
  cat >> "${MOCK_BIN}/jq" << 'EOF'
import json, pathlib, sys

pos = [a for a in sys.argv[1:] if not a.startswith("-")]
expr = pos[0] if pos else ""
file_path = pos[1] if len(pos) > 1 else None
raw = pathlib.Path(file_path).read_text(encoding="utf-8").strip() if file_path else sys.stdin.read().strip()
data = json.loads(raw) if raw else None

def resolve_path(obj, path_expr):
    cur = obj
    for part in path_expr.strip(".").split("."):
        if not part:
            continue
        cur = cur.get(part) if isinstance(cur, dict) else None
    return "" if cur is None else str(cur)

if expr.startswith(".[]? | "):
    sub_expr = expr.split("|", 1)[1].strip().split("//")[0].strip()
    for item in (data if isinstance(data, list) else []):
        val = resolve_path(item, sub_expr)
        if val:
            print(val)
else:
    path_part = expr.split("//")[0].strip()
    val = resolve_path(data, path_part)
    if val:
        print(val)
EOF
  chmod +x "${MOCK_BIN}/jq"
fi

cat > "${MOCK_BIN}/curl" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

[ -n "${MOCK_CURL_ARGS_LOG:-}" ] && printf '%s\n' "$*" >> "$MOCK_CURL_ARGS_LOG"

out_file=""
url=""
write_fmt=""
while [ $# -gt 0 ]; do
  case "$1" in
    -K)
      if [ -n "${MOCK_CURL_CFG_LOG:-}" ] && [ -f "$2" ]; then
        cat "$2" >> "$MOCK_CURL_CFG_LOG"
      fi
      shift 2
      ;;
    -H) shift 2 ;;
    -o) out_file="$2"; shift 2 ;;
    -w) write_fmt="$2"; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done

[ -n "${MOCK_HTTP_CALLS_LOG:-}" ] && printf '%s\n' "$url" >> "$MOCK_HTTP_CALLS_LOG"

respond() {
  local code="$1"
  local body="$2"
  printf '%s' "$body" > "$out_file"
  [ -n "$write_fmt" ] && printf '%s' "$code"
  exit 0
}

serve_fixture() {
  local fpath="$1" fallback_code="$2" fallback_body="$3"
  [ -f "$fpath" ] && respond "200" "$(cat "$fpath")"
  respond "$fallback_code" "$fallback_body"
}

if [[ "$url" =~ /api/v1/repos/[^/]+/[^/]+/pulls/([0-9]+)/commits ]]; then
  serve_fixture "${MOCK_FIXTURES}/pr-${BASH_REMATCH[1]}-commits.json" "200" "[]"
elif [[ "$url" =~ /api/v1/repos/[^/]+/[^/]+/pulls/([0-9]+)$ ]]; then
  serve_fixture "${MOCK_FIXTURES}/pr-${BASH_REMATCH[1]}.json" "404" '{"message":"PR not found"}'
elif [[ "$url" =~ /api/v1/repos/[^/]+/[^/]+/issues/([0-9]+)$ ]]; then
  [ "${MOCK_FORCE_HTTP_500:-false}" = "true" ] && respond "500" '{"message":"Internal server error"}'
  serve_fixture "${MOCK_FIXTURES}/issue-${BASH_REMATCH[1]}.json" "404" '{"message":"Issue not found"}'
fi

respond "404" '{"message":"Unhandled mock endpoint"}'
EOF
chmod +x "${MOCK_BIN}/curl"

FIXTURES="${TMP_ROOT}/fixtures"
mkdir -p "$FIXTURES"

cat > "${FIXTURES}/issue-7.json" << 'EOF'
{"number":7,"title":"Wire CI gate","body":"## Acceptance Criteria\n- [x] Job wired\n* [X] Gate passes"}
EOF
cat > "${FIXTURES}/issue-12.json" << 'EOF'
{"number":12,"title":"Harden tokens","body":"## Acceptance Criteria\n1. [x] Use curl -K\n2. [x] Zero URL tokens"}
EOF
cat > "${FIXTURES}/issue-19.json" << 'EOF'
{"number":19,"title":"Ignore fenced examples","body":"## Acceptance Criteria\n```markdown\n- [ ] Example unchecked inside backticks\n```\n  ~~~~text\n  - [ ] Indented unchecked inside tildes\n  ~~~~\n- [x] Real criterion complete"}
EOF
cat > "${FIXTURES}/issue-20.json" << 'EOF'
{"number":20,"title":"Incomplete work","body":"## Acceptance Criteria\n- [x] Step one done\n- [ ] Missing unit tests\n- [ ] Missing README docs"}
EOF
cat > "${FIXTURES}/issue-21.json" << 'EOF'
{"number":21,"title":"Duplicate headings","body":"## Acceptance Criteria\n- [x] Item A\n### Acceptance Criteria\n- [x] Item B"}
EOF
cat > "${FIXTURES}/issue-22.json" << 'EOF'
{"number":22,"title":"Plain tracking issue","body":"Informational tracking task without checklist items."}
EOF
cat > "${FIXTURES}/issue-66.json" << 'EOF'
{"number":66,"title":"Add verify-issue-checklists","body":"## Acceptance Criteria\n- [x] Action exists\n- [x] Tests pass"}
EOF
cat > "${FIXTURES}/issue-67.json" << 'EOF'
{"number":67,"title":"Adopt action","body":"## Acceptance Criteria\n- [x] Adopted cleanly"}
EOF
cat > "${FIXTURES}/pr-10.json" << 'EOF'
{"number":10,"title":"feat: add checks (Refs #88)","body":"Fixes #12\nCloses owner/repo#99","head":{"ref":"feat/19-ignore-fences"}}
EOF
cat > "${FIXTURES}/pr-10-commits.json" << 'EOF'
[{"commit":{"message":"ci: wire gate (Closes #7)"}}]
EOF
cat > "${FIXTURES}/pr-11.json" << 'EOF'
{"number":11,"title":"feat: incomplete","body":"Resolves: #20","head":{"ref":"feat/20-incomplete"}}
EOF
cat > "${FIXTURES}/pr-11-commits.json" << 'EOF'
[]
EOF
cat > "${FIXTURES}/pr-12.json" << 'EOF'
{"number":12,"title":"chore: unlinked","body":"Refs #50 and other/repo#51","head":{"ref":"main"}}
EOF
cat > "${FIXTURES}/pr-12-commits.json" << 'EOF'
[{"commit":{"message":"chore: touch docs"}}]
EOF
cat > "${FIXTURES}/event-10.json" << 'EOF'
{"pull_request":{"number":10,"title":"feat: add checks (Refs #88)","body":"Fixes #12\nCloses owner/repo#99","head":{"ref":"feat/19-ignore-fences"}}}
EOF

export PATH="${MOCK_BIN}:${PATH}" MOCK_FIXTURES="$FIXTURES"
export GITHUB_SERVER_URL="https://example.invalid" GITHUB_REPOSITORY="gt-dev/sample"
export INPUT_SERVER_URL="https://example.invalid" INPUT_REPOSITORY="gt-dev/sample"

run_verify_case() {
  local case_dir="${TMP_ROOT}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp" "${case_dir}/work"
  : > "${case_dir}/output"
  : > "${case_dir}/curl-args.log"
  : > "${case_dir}/curl-cfg.log"
  : > "${case_dir}/http-calls.log"
  LAST_CASE_DIR="$case_dir"

  local rc=0
  (
    cd "${case_dir}/work"
    RUNNER_TEMP="${case_dir}/tmp" GITHUB_OUTPUT="${case_dir}/output" \
    GITHUB_EVENT_NAME="${MOCK_EVENT_NAME:-pull_request}" GITHUB_EVENT_PATH="${MOCK_EVENT_PATH:-}" \
    INPUT_TOKEN="${INPUT_TOKEN:-test-token}" INPUT_PR_NUMBER="${INPUT_PR_NUMBER:-}" \
    INPUT_HEAD_REF="${INPUT_HEAD_REF:-}" INPUT_ISSUES="${INPUT_ISSUES:-}" \
    INPUT_REQUIRE_LINKED_ISSUE="${INPUT_REQUIRE_LINKED_ISSUE:-true}" \
    INPUT_SKIP_ON_WORKFLOW_DISPATCH="${INPUT_SKIP_ON_WORKFLOW_DISPATCH:-true}" \
    EVENT_PR_NUMBER="${EVENT_PR_NUMBER:-}" EVENT_HEAD_REF="${EVENT_HEAD_REF:-}" \
    MOCK_CURL_ARGS_LOG="${case_dir}/curl-args.log" MOCK_CURL_CFG_LOG="${case_dir}/curl-cfg.log" \
    MOCK_HTTP_CALLS_LOG="${case_dir}/http-calls.log" MOCK_FORCE_HTTP_500="${MOCK_FORCE_HTTP_500:-false}" \
    bash "$VERIFY_SCRIPT"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  return "$rc"
}

echo "--> Running verify-issue-checklists unit test suite..."

# Case 1: PR body + commit + branch extraction, cross-repo & Refs ignored, fences ignored -> PASS
MOCK_EVENT_PATH="${FIXTURES}/event-10.json" EVENT_PR_NUMBER="10" run_verify_case
log1="$(cat "${LAST_CASE_DIR}/log")"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "verified-issues")" "7,12,19" "Case 1 verified-issues"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "unchecked-count")" "0" "Case 1 unchecked-count"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "skipped")" "false" "Case 1 skipped"
assert_contains "$log1" "[PASS] Verified 3 linked issue(s) (7,12,19)" "Case 1 pass log"
echo "    [PASS] Case 1: extracts PR/commit/branch issues, ignores cross-repo/Refs, ignores fenced code blocks"

# Case 2: Unchecked items fail closed with exact items and remediation
if INPUT_PR_NUMBER="11" run_verify_case; then
  echo "[FAIL] Case 2: expected unchecked items to fail"
  exit 1
fi
log2="$(cat "${LAST_CASE_DIR}/log")"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "unchecked-count")" "2" "Case 2 unchecked-count"
assert_contains "$log2" "  - [ ] Missing unit tests" "Case 2 lists unchecked item 1"
assert_contains "$log2" "  - [ ] Missing README docs" "Case 2 lists unchecked item 2"
assert_contains "$log2" "vcs_update_issue / forge-client issue update" "Case 2 remediation"
echo "    [PASS] Case 2: unchecked acceptance criteria fail closed with actionable diagnostics"

# Case 3: Duplicate Acceptance Criteria heading emits warning while passing
INPUT_ISSUES="21" run_verify_case
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "duplicate Acceptance Criteria heading" "Case 3 duplicate heading warn"
echo "    [PASS] Case 3: duplicate Acceptance Criteria heading emits warning"

# Case 4: Issue without checklist items emits warning and passes
INPUT_ISSUES="22" run_verify_case
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "contains no Markdown checklist items" "Case 4 no checklist warn"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "unchecked-count")" "0" "Case 4 unchecked-count"
echo "    [PASS] Case 4: issue with zero checklist items warns and passes"

# Case 5: Zero linked issues fails when require-linked-issue=true, passes when false
if INPUT_PR_NUMBER="12" INPUT_REQUIRE_LINKED_ISSUE="true" run_verify_case; then
  echo "[FAIL] Case 5a: expected zero linked issues to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "No linked Gitea issue found" "Case 5a message"
INPUT_PR_NUMBER="12" INPUT_REQUIRE_LINKED_ISSUE="false" run_verify_case
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "require-linked-issue=false" "Case 5b warn message"
echo "    [PASS] Case 5: zero linked issues enforces require-linked-issue flag"

# Case 6: workflow_dispatch without PR or explicit issues skips cleanly with zero HTTP calls
MOCK_EVENT_NAME="workflow_dispatch" run_verify_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "skipped")" "true" "Case 6 skipped"
assert_eq "$(wc -l < "${LAST_CASE_DIR}/http-calls.log" | tr -d ' ')" "0" "Case 6 zero HTTP calls"
echo "    [PASS] Case 6: workflow_dispatch without context skips cleanly"

# Case 7: workflow_dispatch WITH explicit issues verifies them
MOCK_EVENT_NAME="workflow_dispatch" INPUT_ISSUES="66, #67" run_verify_case
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "verified-issues")" "66,67" "Case 7 verified-issues"
assert_eq "$(get_gh_output "${LAST_CASE_DIR}/output" "skipped")" "false" "Case 7 skipped"
echo "    [PASS] Case 7: workflow_dispatch with explicit issues verifies checklists"

# Case 8: Token transmitted strictly via curl -K config, never in CLI args
INPUT_ISSUES="66" INPUT_TOKEN="super-secret-gate-token" run_verify_case
assert_not_contains "$(cat "${LAST_CASE_DIR}/curl-args.log")" "super-secret-gate-token" "Case 8 no token in curl args"
assert_contains "$(cat "${LAST_CASE_DIR}/curl-cfg.log")" "Authorization: token super-secret-gate-token" "Case 8 token in curl -K config"
echo "    [PASS] Case 8: token transmitted strictly via curl -K header config"

# Case 9: HTTP 500 API error fails closed with status code
if INPUT_ISSUES="66" MOCK_FORCE_HTTP_500="true" run_verify_case; then
  echo "[FAIL] Case 9: expected HTTP 500 to fail"
  exit 1
fi
assert_contains "$(cat "${LAST_CASE_DIR}/log")" "HTTP 500" "Case 9 HTTP 500 error"
echo "    [PASS] Case 9: Gitea API failure fails closed with HTTP status"

echo "[PASS] All verify-issue-checklists unit tests passed!"
