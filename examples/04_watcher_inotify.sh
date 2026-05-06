#!/usr/bin/env bash
# Pattern 4 — event-driven (reactive) agent.
#
# An agent that wakes whenever a file changes. inotifywait is Linux; on macOS
# substitute `fswatch -o "$FILE" | while read; do ...; done`.

set -euo pipefail
FILE="${1:?usage: $0 FILE_TO_WATCH}"

if command -v inotifywait >/dev/null; then
  while inotifywait -qq -e modify "$FILE"; do
    subdo agent_alice pu.sh --pipe "scan the latest changes in $FILE for anomalies" < "$FILE"
  done
elif command -v fswatch >/dev/null; then
  fswatch -o "$FILE" | while read -r _; do
    subdo agent_alice pu.sh --pipe "scan the latest changes in $FILE for anomalies" < "$FILE"
  done
else
  echo "need inotifywait (Linux) or fswatch (macOS)" >&2; exit 1
fi
