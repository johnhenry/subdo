#!/usr/bin/env bash
# Pattern 8 — chunked map-reduce over a large file.
#
#   split -> N chunks
#   map   -> bob summarises each chunk in parallel  (bob's think = pu.sh, Tier 1)
#   reduce-> judge merges the summaries             (judge's think = pi, Tier 2)
#
# This is the textbook *hybrid* topology: cheap parallel cognition for the
# embarrassingly-parallel map, heavier cognition for the reduce. Crucially,
# the script doesn't name pu.sh or pi anywhere — that's encoded in each
# agent's ~/bin/agent-think. The orchestrator just says "use bob for map, judge
# for reduce."

set -euo pipefail
FILE="${1:?usage: $0 BIG_FILE}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

split -l 1000 "$FILE" "$TMP/chunk_"
ls "$TMP"/chunk_* | xargs -P 4 -I{} bash -c '
  subdo agent_bob agent-think "summarize this chunk in <= 5 bullets" < "$1" > "$1.sum"
' _ {}

cat "$TMP"/chunk_*.sum | subdo agent_judge agent-think "Merge these chunk summaries into one coherent report."
