#!/usr/bin/env bash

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
