#!/usr/bin/env bash
# Pattern 9 — externalised chain-of-thought.
#
# Three steps, each writing its work to disk so the whole chain is
# inspectable, resumable, and individually cacheable. Each step is its own
# `agent-think` call; backends are the agent's choice.

set -euo pipefail
PROBLEM="${1:?usage: $0 PROBLEM}"
WORK="${WORK:-./cot-$(date +%s)}"
mkdir -p "$WORK"

subdo agent_alice agent-think "Break this problem into ordered steps:\n$PROBLEM" \
  > "$WORK/01-steps.txt"

subdo agent_alice agent-think "Solve each step. Show work." < "$WORK/01-steps.txt" \
  > "$WORK/02-solutions.txt"

subdo agent_judge agent-think "Synthesise into a final answer with confidence score." \
  < "$WORK/02-solutions.txt" \
  > "$WORK/03-final.txt"

cat "$WORK/03-final.txt"
echo >&2 "(intermediate steps in $WORK)"
