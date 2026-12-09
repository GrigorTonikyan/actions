#!/usr/bin/env bash

extract_action_step() {
  local action_file="$1"
  local step_name="$2"
  local out_script="$3"
  awk -v target="$step_name" '
    BEGIN { in_step = 0; in_run = 0 }
    index($0, "    - name: " target) == 1 { in_step = 1; next }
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
  ' "$action_file" > "$out_script"

  if [ ! -s "$out_script" ]; then
    echo "[FAIL] Failed to extract step '${step_name}' from ${action_file}"
    exit 1
  fi
}

get_gh_output() {
  local file="$1"
  local key="$2"
  awk -v target="$key" '
    $0 ~ ("^" target "=") {
      printf "%s", substr($0, length(target) + 2)
      exit
    }
  ' "$file"
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local label="$3"
  if [ "$actual" != "$expected" ]; then
    echo "[FAIL] ${label}: expected '${expected}', got '${actual}'"
    cat "${LAST_CASE_DIR}/log"
    exit 1
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if ! printf '%s\n' "$haystack" | grep -qF "$needle"; then
    echo "[FAIL] ${label}: expected content to contain '${needle}', got:"
    printf '%s\n' "$haystack"
    cat "${LAST_CASE_DIR}/log"
    exit 1
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if printf '%s\n' "$haystack" | grep -qF "$needle"; then
    echo "[FAIL] ${label}: expected content NOT to contain '${needle}', got:"
    printf '%s\n' "$haystack"
    exit 1
  fi
}
