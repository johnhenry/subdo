#!/usr/bin/env bash
# Pattern 2 — fan-out + vote (ensemble + judge).
#
# Ask the same question of N agents in parallel, then have a judge pick.
# Useful when you don't trust any single agent's answer.
#
# Bonus property of `agent-think`: alice/bob/carla can each be backed by a
# different cognition tier (or even a different LLM provider) — and the
# judge sees them all uniformly. The ABI hides that.

set -euo pipefail
QUESTION="${1:-What is the most likely cause of the recent latency spike?}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# Run three agents in parallel.
for a in alice bob carla; do
  ( subdo "agent_$a" agent-think "$QUESTION" > "$TMP/$a.txt" ) &
done
wait

# Judge sees all three labelled answers.
{
  for a in alice bob carla; do
    printf '\n=== %s ===\n' "$a"
    cat "$TMP/$a.txt"
  done
} | subdo agent_judge agent-think "Pick the best answer. Output JSON per your prompt."
