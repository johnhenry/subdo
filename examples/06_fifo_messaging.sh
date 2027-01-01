#!/usr/bin/env bash
# Pattern 6 — FIFO-based message bus (zero-deps inbox).
#
# Each agent has a named pipe at /tmp/<AGENT>_in. A reader script runs
# `subdo` for every line that arrives. Unix-native version of `write
# agent_alice` from the conversation.
#
# Usage:
#   bash examples/06_fifo_messaging.sh agent_alice  # reader (long-running)
#   echo "summarize logs" > /tmp/agent_alice_in     # sender (any number)

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER}"
# Path is /tmp/<AGENT>_in (the AGENT name already starts with `agent_`,
# so don't prepend it again — earlier versions did and produced
# /tmp/agent_agent_alice_in, which doesn't match the doc-comment path).
FIFO="/tmp/${AGENT}_in"

[[ -p "$FIFO" ]] || mkfifo -m 0600 "$FIFO"

# Hold the FIFO open so it doesn't EOF between writers.
exec 3<>"$FIFO"
while IFS= read -r line <&3; do
  [[ -z "$line" ]] && continue
  subdo "$AGENT" agent-ask -- "$line" </dev/null
done

# Senders just do:  echo "summarize logs" > /tmp/agent_alice_in
