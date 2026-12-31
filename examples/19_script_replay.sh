#!/usr/bin/env bash
# Pattern — record a session with script(1), replay later for debugging.
#
# `script` captures everything that hits the terminal — input, output,
# timing — into a typescript file. `scriptreplay` plays it back at the
# original speed. Brilliant for diagnosing flaky agent runs after the fact.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT [TASK]}"
TASK="${2:-}"
OUT="${OUT:-./agent-$(date +%Y%m%d-%H%M%S)}"
TYPESCRIPT="$OUT.script"
TIMING="$OUT.timing"

run=(subdo "$AGENT" agent-ask)
[[ -z "$TASK" ]] || run+=(-- "$TASK")
rc=0

if [[ "$(uname)" == Darwin ]]; then
  # The script of macOS takes the command as arguments and keeps the times in
  # the same file with -r.
  script -q -r "$TYPESCRIPT" "${run[@]}" || rc=$?
  echo
  echo "captured to: $TYPESCRIPT"
  echo "replay with: script -p $TYPESCRIPT"
else
  # The script of Linux gives one string to a shell, so quote every word: without
  # that, `$(...)` or `;` in the task would run here. See 26_federated.sh.
  quote() {
    printf "'"
    printf '%s' "$1" | LC_ALL=C sed "s/['\\\\]/'\\\\&'/g"
    printf "'"
  }
  cmd=""
  for word in "${run[@]}"; do cmd+="$(quote "$word") "; done
  # -q quiet; -e exit with the status of the command.
  SHELL=/bin/sh script -q -e --timing="$TIMING" -c "$cmd" "$TYPESCRIPT" || rc=$?
  echo
  echo "captured to: $TYPESCRIPT (+ $TIMING)"
  echo "replay with: scriptreplay $TIMING $TYPESCRIPT"
fi
exit "$rc"
