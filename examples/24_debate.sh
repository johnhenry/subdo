#!/usr/bin/env bash
# Pattern — multi-round debate (deliberation, not just voting).
#
# 02_fanout_vote.sh is one round: N agents propose in parallel, judge picks.
# Debate is different: each agent sees the others' previous-round proposals
# and revises. After R rounds (or convergence) the judge synthesises.
#
# Cheapest implementation of "compete, collaborate, or ignore" — the
# topology that makes ensembles actually disagree productively instead of
# all-confidently-wrong. Bonus: agents can be backed by different cognition
# tiers. The ABI hides that.

set -euo pipefail
QUESTION="${1:?usage: $0 QUESTION [ROUNDS] [AGENTS...]}"
ROUNDS="${2:-3}"
shift 2 2>/dev/null || shift || true
AGENTS=("${@:-agent_alice agent_bob agent_carla}")
read -r -a AGENTS <<<"${AGENTS[*]}"

WORK="${WORK:-./debate-$(date +%s)}"; mkdir -p "$WORK"

# Round 0: each agent answers cold.
for a in "${AGENTS[@]}"; do
  subdo "$a" agent-ask -- "$QUESTION" > "$WORK/r0.$a.txt"
done

# Rounds 1..R-1: each agent sees a transcript of the prior round and revises.
for ((r = 1; r < ROUNDS; r++)); do   # seq of macOS counts down from 1 to 0
  prev=$((r-1))
  transcript="$WORK/transcript.r$prev.txt"
  {
    printf '## Question\n%s\n\n' "$QUESTION"
    printf '## Round %d proposals\n\n' "$prev"
    for a in "${AGENTS[@]}"; do
      printf '### %s\n' "$a"
      cat "$WORK/r$prev.$a.txt"
      printf '\n'
    done
  } > "$transcript"

  for a in "${AGENTS[@]}"; do
    cat "$transcript" \
      | subdo "$a" agent-ask \
          "Read all proposals from round $prev. Revise YOUR position. State what you changed and why. Be willing to disagree." \
      > "$WORK/r$r.$a.txt"
  done
done

# Final round: judge sees the last round + the full debate history.
{
  printf '## Question\n%s\n\n' "$QUESTION"
  printf '## Final positions (round %d)\n\n' "$((ROUNDS-1))"
  for a in "${AGENTS[@]}"; do
    printf '### %s\n' "$a"
    cat "$WORK/r$((ROUNDS-1)).$a.txt"
    printf '\n'
  done
} | subdo agent_judge agent-ask "Synthesise the debate into a single answer. Note any genuine disagreement that warrants human review."

echo >&2 "(transcripts in $WORK)"
