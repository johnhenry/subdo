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

# The home is closed to others: read it as the agent (needs a rule in sudoers).
while IFS=$'\t' read -r u home; do
  # The agent owns the file, so it can be anything, and never end: only a regular
  # file, only its start, and no longer than 10 seconds.
  ts=""
  IFS= read -r -t 10 -n 100 ts < <(cd / && exec sudo -n -H -u "$u" -- sh -c \
    'if [ -f "$1" ]; then head -c 100 "$1"; fi; echo; echo' sh "$home/.agent_last_run" 2>/dev/null </dev/null) || {
    printf 'UNKNOWN\t%s\tcannot read the home (no rule in sudoers, one that asks for a password, or paused), or no answer\n' "$u"
    fail=1; continue
  }
  if [[ -z "$ts" ]]; then
    printf 'STALE\t%s\tnever ran\n' "$u"; fail=1; continue
  fi
  # Only printable characters: `date` skips a comment in brackets, and the rest
  # is shown. An empty text would be midnight for it.
  ts="$(LC_ALL=C tr -cd ' -~' <<<"$ts")"; [[ -n "$ts" ]] || ts="?"
  # Linux: GNU `date -d` parses ISO-8601 natively, including "-07:00".
  # macOS BSD `date -j -f "%z"` rejects the colon in the tz offset, so
  # strip it before parsing on that path. `.profile`'s `date -Iseconds`
  # writes "2026-05-09T15:28:05-07:00" on both platforms.
  ts_bsd=$(printf '%s' "$ts" | sed -E 's/([+-][0-9]{2}):([0-9]{2})$/\1\2/')
  last=$(date -d "$ts" +%s 2>/dev/null || \
         date -j -f "%Y-%m-%dT%H:%M:%S%z" "$ts_bsd" +%s 2>/dev/null) || {
    printf 'WARN\t%s\tunparseable timestamp\n' "$u"; continue
  }
  age=$((NOW - last))
  if (( age > MAX_AGE )); then
    printf 'STALE\t%s\t%ds (last: %s)\n' "$u" "$age" "$ts"; fail=1
  else
    printf 'OK\t%s\t%ds\n' "$u" "$age"
  fi
done < <(subdo --list)

exit "$fail"
