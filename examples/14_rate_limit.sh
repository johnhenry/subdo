#!/usr/bin/env bash
# Pattern — rate limiting with sleep.
#
# Drains tasks from a file, dispatches to subdo+think with a sleep between
# each call. Cheapest possible API budgeting; works on any system.
#
# For burst-then-quiet workloads, prefer GNU parallel's --delay (see
# 20_gnu_parallel.sh). For "N requests per window", prefer a token bucket
# (e.g. `pv -L`).

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER TASKS_FILE [SLEEP_SEC]}"
TASKS="${2:?}"
INTERVAL="${3:-1}"

while IFS= read -r task; do
  [[ -z "$task" ]] && continue
  # Without </dev/null the agent would read the other tasks from $TASKS as data.
  subdo "$AGENT" agent-ask -- "$task" </dev/null
  sleep "$INTERVAL"
done < "$TASKS"
