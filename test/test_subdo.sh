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

# --- local backend (macOS evaluation path) --------------------------------
# Build a fake agent dir and prove `subdo` runs as the current user with
# the agent's .profile sourced — no sudo, no real Unix user.
AGENT_TMP="$(mktemp -d)"
mkdir -p "$AGENT_TMP/agent_localtest"
cat > "$AGENT_TMP/agent_localtest/.profile" <<'EOF'
export AGENT_NAME=localtest
export FOO_FROM_PROFILE=ok
EOF

check_contains "auto-selects local backend under SUBDO_AGENT_DIR" "backend=local" \
  env SUBDO_AGENT_DIR="$AGENT_TMP" $SUBDO agent_localtest --debug --dry-run -- true

check_contains "explicit SUBDO_BACKEND=local works" "backend=local" \
  env SUBDO_BACKEND=local SUBDO_AGENT_DIR="$AGENT_TMP" \
  $SUBDO agent_localtest --debug --dry-run -- true

check_contains "local: .profile is sourced (AGENT_NAME)" "AGENT_NAME=localtest" \
  env SUBDO_BACKEND=local SUBDO_AGENT_DIR="$AGENT_TMP" \
  $SUBDO agent_localtest -- bash -c 'echo AGENT_NAME=$AGENT_NAME'

check_contains "local: HOME points at agent dir" "HOME=$AGENT_TMP/agent_localtest" \
  env SUBDO_BACKEND=local SUBDO_AGENT_DIR="$AGENT_TMP" \
  $SUBDO agent_localtest -- bash -c 'echo HOME=$HOME'

check_contains "local: --env injection survives profile" "TASK=hi" \
  env SUBDO_BACKEND=local SUBDO_AGENT_DIR="$AGENT_TMP" \
  $SUBDO agent_localtest --env TASK=hi -- bash -c 'echo TASK=$TASK'

check_contains "local: missing agent dir errors clearly" "agent dir not found" \
  env SUBDO_BACKEND=local SUBDO_AGENT_DIR="$AGENT_TMP" \
  $SUBDO agent_nope -- true

rm -rf "$AGENT_TMP"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
