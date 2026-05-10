#!/usr/bin/env bash
# Pattern — record a session with script(1), replay later for debugging.
#
# `script` captures everything that hits the terminal — input, output,
# timing — into a typescript file. `scriptreplay` plays it back at the
# original speed. Brilliant for diagnosing flaky agent runs after the fact.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT [TASK]}"
TASK="${2:-}"
OUT="${OUT:-./agent-$(date +%Y%m%d-%H%M%S)}"
TYPESCRIPT="$OUT.script"
TIMING="$OUT.timing"

# -q quiet; -t writes timing info that scriptreplay needs.
if [[ -n "$TASK" ]]; then
  script -q -t 2>"$TIMING" "$TYPESCRIPT" \
    subdo "$AGENT" agent-think "$TASK"
else
  script -q -t 2>"$TIMING" "$TYPESCRIPT" \
    subdo "$AGENT" agent-think
fi

echo
echo "captured to: $TYPESCRIPT (+ $TIMING)"
echo "replay with: scriptreplay $TIMING $TYPESCRIPT"
