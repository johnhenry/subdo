#!/usr/bin/env bash
# Pattern 9 — externalised chain-of-thought.
#
# Three steps, each writing its work to disk so the whole chain is
# inspectable, resumable, and individually cacheable. Each step is its own
# `agent-ask` call; backends are the agent's choice.

set -euo pipefail
PROBLEM="${1:?usage: $0 PROBLEM}"
WORK="${WORK:-./cot-$(date +%s)}"
mkdir -p "$WORK"

agent-ask agent_alice "Break this problem into ordered steps:\n$PROBLEM" \
  > "$WORK/01-steps.txt"

agent-ask agent_alice "Solve each step. Show work." < "$WORK/01-steps.txt" \
  > "$WORK/02-solutions.txt"

agent-ask agent_judge "Synthesise into a final answer with confidence score." \
  < "$WORK/02-solutions.txt" \
  > "$WORK/03-final.txt"

cat "$WORK/03-final.txt"
echo >&2 "(intermediate steps in $WORK)"
