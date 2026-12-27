#!/usr/bin/env bash

setup_mirror_mock_bin() {
  local mock_bin="$1"
  mkdir -p "$mock_bin"

  # Lightweight Python-backed jq shim only when jq is absent locally (e.g. Windows Git Bash)
  if ! command -v jq >/dev/null 2>&1; then
    local py_bin=""
    for cand in python3 python; do
      if command -v "$cand" >/dev/null 2>&1 && "$cand" --version >/dev/null 2>&1; then
        py_bin="$(command -v "$cand")"
        break
      fi
    done
    if [ -z "$py_bin" ]; then
      echo "[FAIL] Neither jq nor python is available to run mirror tests."
      exit 1
    fi
    printf '#!%s\n' "$py_bin" > "${mock_bin}/jq"
    cat >> "${mock_bin}/jq" << 'EOF'
import json, sys, urllib.parse

args, null_input, vs, vj, expr, input_file, i = sys.argv[1:], False, {}, {}, "", None, 0
while i < len(args):
    a = args[i]
    if a in ("-r", "-rn", "-n"):
        null_input = null_input or ("n" in a)
        i += 1
    elif a == "--arg":
        vs[args[i + 1]] = args[i + 2]
        i += 3
    elif a == "--argjson":
        vj[args[i + 1]] = json.loads(args[i + 2])
        i += 3
    elif a.startswith("-"):
        i += 1
    elif not expr:
        expr = a
        i += 1
    else:
        input_file = a
        i += 1

raw = "" if null_input else (open(input_file, "r", encoding="utf-8").read() if input_file else sys.stdin.read())
data = None if null_input else json.loads(raw or "null")
if "@uri" in expr:
    sys.stdout.write(urllib.parse.quote(vs.get("v", ""), safe=""))
elif 'contains("github.com")' in expr:
    for item in (data or []):
        addr = item.get("remote_address") or ""
        if "github.com" in addr.lower():
            sys.stdout.write(addr)
            break
elif 'has("private")' in expr:
    sys.stdout.write("unknown" if not isinstance(data, dict) or "private" not in data else ("true" if data["private"] else "false"))
elif "{tag_name:" in expr:
    obj = {"tag_name": vs["tag"], "name": vs["name"], "body": vs["body"], "draft": vj["draft"], "prerelease": vj["prerelease"]}
    if "target_commitish" in vs:
        obj["target_commitish"] = vs["target_commitish"]
    sys.stdout.write(json.dumps(obj))
elif "{ref:" in expr and "sha:" in expr:
    sys.stdout.write(json.dumps({"ref": vs["ref"], "sha": vs["sha"]}))
elif "select(.tag_name == $tag)" in expr:
    sys.stdout.write(next((str(x.get("id", "")) for x in (data or []) if x.get("tag_name") == vs["tag"]), ""))
elif "select(.name == $name)" in expr:
    sys.stdout.write(next((str(x.get("id", "")) for x in (data or []) if x.get("name") == vs["name"]), ""))
elif expr in (".id // empty", ".html_url // empty", ".upload_url // empty", ".version // empty", ".sha // empty"):
    val = (data or {}).get(expr.split(".")[1].split()[0])
    if val is not None:
        sys.stdout.write(str(val))
elif expr == ".draft // false":
    sys.stdout.write("true" if isinstance(data, dict) and data.get("draft") is True else "false")
EOF
    chmod +x "${mock_bin}/jq"
  fi

  cat > "${mock_bin}/curl" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ -n "${MOCK_CURL_ARGS_LOG:-}" ] && printf '%s\n' "$*" >> "$MOCK_CURL_ARGS_LOG"
method="GET"; url=""; data_file=""; out_file=""; write_fmt=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -K) [ -n "${MOCK_CURL_CFG_LOG:-}" ] && [ -f "$2" ] && cat "$2" >> "$MOCK_CURL_CFG_LOG"; shift 2 ;;
    -o) out_file="$2"; shift 2 ;;
    -w) write_fmt="$2"; shift 2 ;;
    -H|-F) shift 2 ;;
    --data-binary) data_file="${2#@}"; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
emit_resp() {
  local code="$1"
  local body="$2"
  if [ -n "$out_file" ]; then
    printf '%s' "$body" > "$out_file"
  elif [ "$code" -lt 400 ] 2>/dev/null || [ -z "$write_fmt" ]; then
    printf '%s\n' "$body"
  fi
  if [ -n "$write_fmt" ]; then
    printf '%s' "${code}"
    return 0
  fi
  if [ "$code" -ge 400 ] 2>/dev/null; then
    return 22
  fi
  return 0
}
preview=""
[ -n "$data_file" ] && [ -f "$data_file" ] && [[ "$url" != *"/assets?"* ]] && preview=" $(tr '\n' ' ' < "$data_file")"
[ -n "${MOCK_HTTP_LOG:-}" ] && printf '%s %s%s\n' "$method" "$url" "$preview" >> "$MOCK_HTTP_LOG"

case "$url" in
  */api/v1/repos/*/push_mirrors-sync)
    sync_code="${MOCK_SYNC_HTTP_CODE:-200}"
    if [ "$sync_code" -ge 200 ] 2>/dev/null && [ "$sync_code" -lt 300 ] 2>/dev/null; then
      printf 'sync-triggered' > "${MOCK_STATE_DIR}/synced"
    fi
    emit_resp "$sync_code" "${MOCK_SYNC_BODY:-}"
    exit $? ;;
  */api/v1/repos/*/push_mirrors) emit_resp 200 "${MOCK_PUSH_MIRRORS_JSON:-[]}"; exit $? ;;
  */api/v1/repos/*) emit_resp 200 "{\"private\": ${MOCK_GITEA_PRIVATE:-false}}"; exit $? ;;
  */repos/*/commits/*)
    commit_code="${MOCK_COMMIT_HTTP_CODE:-200}"
    if [ "$commit_code" = "200" ]; then
      csha="${url##*/commits/}"
      emit_resp 200 "{\"sha\":\"${csha}\"}"
    else
      emit_resp "$commit_code" '{"message":"No commit found for SHA"}'
    fi
    exit $? ;;
  */repos/*/git/refs)
    ref_code="${MOCK_GIT_REFS_HTTP_CODE:-201}"
    if [ "$ref_code" = "201" ] || [ "$ref_code" = "200" ] || [ "${MOCK_GIT_REFS_RACE_CREATE:-false}" = "true" ]; then
      printf 'ref-created' > "${MOCK_STATE_DIR}/ref-created"
    fi
    if [ "$ref_code" = "201" ] || [ "$ref_code" = "200" ]; then
      emit_resp "$ref_code" '{"ref":"refs/tags/v4.15.0"}'
    else
      emit_resp "$ref_code" "${MOCK_GIT_REFS_BODY:-{\"message\":\"Reference already exists\"}}"
    fi
    exit $? ;;
  */repos/*/git/ref/tags/*)
    [ -f "${MOCK_STATE_DIR}/ref-created" ] && emit_resp 200 '{"ref":"refs/tags/v4.15.0"}' && exit 0
    [ "${MOCK_TAG_SYNC_REQUIRED:-false}" = "true" ] && [ ! -f "${MOCK_STATE_DIR}/synced" ] && exit 22
    [ "${MOCK_TAG_NEVER_READY:-false}" = "true" ] && exit 22
    printf '{"ref":"refs/tags/v4.15.0"}\n'; exit 0 ;;
  */repos/*/releases/assets/*) [ "$method" = "DELETE" ] && exit 0 ;;
  */repos/*/releases/*/assets?per_page=100) printf '%s\n' "${MOCK_GH_ASSETS_JSON:-[]}"; exit 0 ;;
  */assets?name=*) [ "$method" = "POST" ] && printf '{"id":555,"state":"uploaded"}\n' && exit 0 ;;
  */repos/*/releases?per_page=30) printf '[]\n'; exit 0 ;;
esac

if [[ "$url" =~ /repos/([^/]+/[^/]+)/releases/tags/ ]]; then
  rp="${BASH_REMATCH[1]}"
  [ -n "${MOCK_EXISTING_GH_REL_ID:-}" ] && printf '{"id":%s,"html_url":"https://github.com/%s/releases/tag/v4.15.0","upload_url":"https://uploads.github.example/repos/%s/releases/%s/assets{?name,label}"}\n' "$MOCK_EXISTING_GH_REL_ID" "$rp" "$rp" "$MOCK_EXISTING_GH_REL_ID" && exit 0
  exit 22
elif [[ "$url" =~ /repos/([^/]+/[^/]+)/releases/[0-9]+$ ]] && [ "$method" = "PATCH" ]; then
  rp="${BASH_REMATCH[1]}"; rid="${MOCK_EXISTING_GH_REL_ID:-888}"
  printf '{"id":%s,"html_url":"https://github.com/%s/releases/tag/v4.15.0","upload_url":"https://uploads.github.example/repos/%s/releases/%s/assets{?name,label}"}\n' "$rid" "$rp" "$rp" "$rid"
  exit 0
elif [[ "$url" =~ /repos/([^/]+/[^/]+)/releases$ ]] && [ "$method" = "POST" ]; then
  rp="${BASH_REMATCH[1]}"
  printf '{"id":777,"html_url":"https://github.com/%s/releases/tag/v4.15.0","upload_url":"https://uploads.github.example/repos/%s/releases/777/assets{?name,label}"}\n' "$rp" "$rp"
  exit 0
elif [[ "$url" == *"/repos/"* ]]; then
  printf '{"private": %s}\n' "${MOCK_GH_PRIVATE:-false}"; exit 0
fi
echo "Mock curl unhandled request: ${method} ${url}" >&2
exit 22
EOF
  chmod +x "${mock_bin}/curl"
}

exec_mirror_case() {
  local tmp_root="$1"
  local mock_bin="$2"
  local mirror_script="$3"
  local case_dir="${tmp_root}/case-${RANDOM}-${RANDOM}"
  mkdir -p "${case_dir}/tmp" "${case_dir}/dist" "${case_dir}/state"
  : > "${case_dir}/output"; : > "${case_dir}/http.log"; : > "${case_dir}/curl-args.log"; : > "${case_dir}/curl-cfg.log"
  LAST_CASE_DIR="$case_dir"

  printf 'binary-payload' > "${case_dir}/dist/cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz"
  printf 'b222222222222222222222222222222222222222222222222222222222222222  cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz\n' > "${case_dir}/dist/SHA256SUMS.txt"
  printf '## Release Notes\n- Initial verified build\n' > "${case_dir}/tmp/default-body.md"

  local rc=0
  (
    export PATH="${mock_bin}:${PATH}" RUNNER_TEMP="${case_dir}/tmp" GITHUB_OUTPUT="${case_dir}/output"
    export MOCK_STATE_DIR="${case_dir}/state" MOCK_HTTP_LOG="${case_dir}/http.log"
    export MOCK_CURL_ARGS_LOG="${case_dir}/curl-args.log" MOCK_CURL_CFG_LOG="${case_dir}/curl-cfg.log"
    export GITHUB_MIRROR_API_URL="https://api.github.example" GITHUB_MIRROR_UPLOAD_URL="https://uploads.github.example"
    export GITHUB_MIRROR_TAG_POLL_ATTEMPTS="${GITHUB_MIRROR_TAG_POLL_ATTEMPTS:-2}" GITHUB_MIRROR_TAG_POLL_INTERVAL="0"
    export GH_MIRROR_TOKEN="${GH_MIRROR_TOKEN-}" GITHUB_MIRROR_TOKEN="${GITHUB_MIRROR_TOKEN-}"
    export GITEA_TOKEN="${GITEA_TOKEN:-gitea-test-token}" GITHUB_TOKEN="${GITHUB_TOKEN:-gitea-job-token}"
    export INPUT_MIRROR_GITHUB="${INPUT_MIRROR_GITHUB:-true}" INPUT_GITHUB_MIRROR_REPO="${INPUT_GITHUB_MIRROR_REPO:-}"
    export INPUT_GITHUB_MIRROR_BODY_FILE="${INPUT_GITHUB_MIRROR_BODY_FILE:-}" INPUT_DRY_RUN="${INPUT_DRY_RUN:-false}"
    export INPUT_TARGET_COMMITISH="${INPUT_TARGET_COMMITISH:-deadbeef1234567890}" GITHUB_SHA="${GITHUB_SHA:-deadbeef1234567890}"
    export INPUT_SOURCE_PRIVATE="${INPUT_SOURCE_PRIVATE:-}" INPUT_TARGET_PRIVATE="${INPUT_TARGET_PRIVATE:-}"
    export INPUT_ARTIFACTS_DIR="${case_dir}/dist" CHECKSUMS_PATH="${case_dir}/dist/SHA256SUMS.txt" PUBLISH_ART_DIR="${case_dir}/dist"
    export UPLOADED_ASSETS="${UPLOADED_ASSETS:-$'cddm-v4.15.0-x86_64-unknown-linux-gnu.tar.gz\nSHA256SUMS.txt'}"
    export PUBLISH_REL_TITLE="cddm v4.15.0" PUBLISH_REL_BODY_PATH="${case_dir}/tmp/default-body.md"
    export PUBLISH_IS_DRAFT="false" PUBLISH_IS_PRERELEASE="false" APP_NAME="cddm" SEMVER="4.15.0" TAG_NAME="v4.15.0"
    export SERVER_URL="https://example.invalid" REPO_OWNER="gt-dev" REPO_NAME="cddm"
    export MOCK_PUSH_MIRRORS_JSON="${MOCK_PUSH_MIRRORS_JSON:-[]}" MOCK_GITEA_PRIVATE="${MOCK_GITEA_PRIVATE:-false}"
    export MOCK_GH_PRIVATE="${MOCK_GH_PRIVATE:-false}" MOCK_TAG_SYNC_REQUIRED="${MOCK_TAG_SYNC_REQUIRED:-false}"
    export MOCK_SYNC_HTTP_CODE="${MOCK_SYNC_HTTP_CODE:-200}" MOCK_SYNC_BODY="${MOCK_SYNC_BODY:-}"
    export MOCK_TAG_NEVER_READY="${MOCK_TAG_NEVER_READY:-false}" MOCK_COMMIT_HTTP_CODE="${MOCK_COMMIT_HTTP_CODE:-200}"
    export MOCK_GIT_REFS_HTTP_CODE="${MOCK_GIT_REFS_HTTP_CODE:-201}" MOCK_GIT_REFS_RACE_CREATE="${MOCK_GIT_REFS_RACE_CREATE:-false}"
    export MOCK_EXISTING_GH_REL_ID="${MOCK_EXISTING_GH_REL_ID:-}" MOCK_GH_ASSETS_JSON="${MOCK_GH_ASSETS_JSON:-[]}"
    bash "$mirror_script"
  ) > "${case_dir}/log" 2>&1 || rc=$?
  return "$rc"
}
