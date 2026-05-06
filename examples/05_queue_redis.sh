#!/usr/bin/env bash
# Pattern 5 — durable async queue using Redis.
#
# Producers LPUSH tasks; this worker BRPOPs and dispatches to subdo+pu.sh.
# Loss-tolerant: a crash mid-task drops the in-flight item; for at-least-once
# semantics use BRPOPLPUSH onto a "processing" list and ACK on completion.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER}"
QUEUE="agent_${AGENT}_queue"

while true; do
  # BRPOP returns "QUEUE\nVALUE"; tail -1 gets the value.
  task="$(redis-cli BRPOP "$QUEUE" 0 | tail -n1)" || continue
  [[ -z "$task" ]] && continue
  printf '[%s] -> %s\n' "$(date -Iseconds)" "$task" >&2
  # Task is a positional arg, so no --pipe needed (no stdin payload).
  subdo "$AGENT" pu.sh "$task" >> "/var/log/agents/${AGENT}.log" 2>&1 || true
done
