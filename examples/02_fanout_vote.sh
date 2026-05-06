#!/usr/bin/env bash
# Pattern 2 — fan-out + vote (ensemble + judge).
#
# Ask the same question of N agents in parallel, then have a judge pick.
# Useful when you don't trust any single agent's answer.

set -euo pipefail
QUESTION="${1:-What is the most likely cause of the recent latency spike?}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# Run three agents in parallel. No stdin → task is a positional arg, no --pipe
# needed; we redirect stdout into a file so the agent's pretty-print stderr
# stays on the terminal and only the answer ends up in the file.
for a in alice bob carla; do
  ( subdo "agent_$a" pu.sh "$QUESTION" > "$TMP/$a.txt" ) &
done
wait

# Judge sees all three labelled answers. We pipe stdin in, so --pipe.
{
  for a in alice bob carla; do
    printf '\n=== %s ===\n' "$a"
    cat "$TMP/$a.txt"
  done
} | subdo agent_judge pu.sh --pipe "Pick the best answer. Output JSON per your prompt."
