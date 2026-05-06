#!/usr/bin/env bash
# Pattern 9 — externalised chain-of-thought.
#
# Three light filter steps with pu.sh, each writing its work to disk so the
# whole chain is inspectable and resumable.
#
# Variant: if the problem is "edit a repo" or "debug failing tests", swap the
# middle "Solve each step" call to `pi` — it can actually read files, run
# bash, and edit — which a pure pu.sh filter cannot do alone.

set -euo pipefail
PROBLEM="${1:?usage: $0 PROBLEM}"
WORK="${WORK:-./cot-$(date +%s)}"
mkdir -p "$WORK"

subdo agent_alice pu.sh "Break this problem into ordered steps:\n$PROBLEM" \
  > "$WORK/01-steps.txt"

# This is the step where pi shines if the work needs tool use; otherwise
# pu.sh --pipe is fine and faster.
subdo agent_alice pu.sh --pipe "Solve each step. Show work." < "$WORK/01-steps.txt" \
  > "$WORK/02-solutions.txt"

subdo agent_judge pu.sh --pipe "Synthesise into a final answer with confidence score." \
  < "$WORK/02-solutions.txt" \
  > "$WORK/03-final.txt"

cat "$WORK/03-final.txt"
echo >&2 "(intermediate steps in $WORK)"
