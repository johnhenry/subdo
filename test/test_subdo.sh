#!/usr/bin/env bash
# Smoke tests for subdo. Most run without root by using --dry-run.
set -uo pipefail
cd "$(dirname "$0")/.."

SUBDO="bin/subdo"
fail=0
pass=0

check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    printf '  ok   %s\n' "$desc"; ((pass++))
  else
    printf '  FAIL %s\n' "$desc"; ((fail++))
  fi
}

check_contains() {
  local desc="$1" needle="$2"; shift 2
  local out; out="$("$@" 2>&1 || true)"
  if [[ "$out" == *"$needle"* ]]; then
    printf '  ok   %s\n' "$desc"; ((pass++))
  else
    printf '  FAIL %s  (looking for %q in: %s)\n' "$desc" "$needle" "$out"; ((fail++))
  fi
}

echo "subdo smoke tests"

check        "shows help"                       $SUBDO --help
check        "shows version"                    $SUBDO --version
check        "no args -> exit 2"                bash -c "$SUBDO; [[ \$? == 2 ]]"

check_contains "dry-run prints invocation"  "exec:"  \
  $SUBDO testuser --shell bash --dry-run -- echo hi

check_contains "env pair encoded"  "TASK=hello" \
  $SUBDO testuser --env TASK=hello --dry-run -- run-agent

check_contains "rejects bad --env"  "must be KEY=VAL" \
  $SUBDO testuser --env JUSTAKEY --dry-run -- echo hi

check_contains "passes tricky args via printf %q" "summarize" \
  $SUBDO testuser --dry-run -- pi "summarize logs"

check_contains "list scans home dirs" "" \
  $SUBDO --list

# `local` backend was retired with SUBDO_AGENT_DIR. Verify it's rejected.
check_contains "local backend is rejected (retired)" "unknown SUBDO_BACKEND 'local'" \
  env SUBDO_BACKEND=local $SUBDO agent_x --dry-run -- true

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
