#!/usr/bin/env bash
# Pattern 6 — FIFO-based message bus (zero-deps inbox).
#
# Each agent has a named pipe at /tmp/agent_<name>_in. A reader script runs
# `subdo` for every line that arrives. This is the Unix-native version of
# `write agent_alice` from the conversation.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER}"
FIFO="/tmp/agent_${AGENT}_in"

[[ -p "$FIFO" ]] || mkfifo -m 0600 "$FIFO"

# Hold the FIFO open so it doesn't EOF between writers.
exec 3<>"$FIFO"
while IFS= read -r line <&3; do
  [[ -z "$line" ]] && continue
  # Each line becomes a one-shot pu.sh task (positional arg, no --pipe).
  subdo "$AGENT" pu.sh "$line"
done

# Senders just do:  echo "summarize logs" > /tmp/agent_alice_in
