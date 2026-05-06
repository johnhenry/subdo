#!/usr/bin/env bash
# Pattern — find stale agents using the .agent_last_run heartbeat.
#
# Every login of an agent (= every subdo invocation) writes the timestamp
# to ~/.agent_last_run via .profile. This script reports any agent that
# hasn't been touched in the last $MAX_AGE seconds — usually a sign that
# its scheduler died or its queue is empty.

set -euo pipefail
MAX_AGE="${1:-3600}"   # default: stale after 1h
NOW=$(date +%s)
fail=0

while IFS=$'\t' read -r u home; do
  hb="$home/.agent_last_run"
  if [[ ! -f "$hb" ]]; then
    printf 'STALE\t%s\tnever ran\n' "$u"; fail=1; continue
  fi
  last=$(date -d "$(cat "$hb")" +%s 2>/dev/null || \
         date -j -f "%Y-%m-%dT%H:%M:%S%z" "$(cat "$hb")" +%s 2>/dev/null) || {
    printf 'WARN\t%s\tunparseable timestamp\n' "$u"; continue
  }
  age=$((NOW - last))
  if (( age > MAX_AGE )); then
    printf 'STALE\t%s\t%ds (last: %s)\n' "$u" "$age" "$(cat "$hb")"; fail=1
  else
    printf 'OK\t%s\t%ds\n' "$u" "$age"
  fi
done < <(subdo --list)

exit "$fail"
