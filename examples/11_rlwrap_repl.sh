#!/usr/bin/env bash
# Pattern 11 — interactive agent shell using rlwrap.
#
# Gives you readline editing + history for an arbitrary agent. Each line you
# type is a one-shot subdo+pu.sh call.
#
# For an actual interactive *session* with persistent state, prefer launching
# pu.sh directly with a TTY (it has a built-in REPL when run with no args)
# or use pi for richer in-session tool use:
#
#   subdo agent_alice pu.sh         # pu.sh's own interactive mode
#   subdo agent_alice pi            # pi's session
#
# This pattern is for cases where you want one-shot semantics per line plus
# readline (e.g. capturing each prompt to history for replay).

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER}"

exec rlwrap -S "${AGENT##agent_}> " -H "$HOME/.subdo_${AGENT}_history" \
  bash -c '
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      subdo "'"$AGENT"'" pu.sh "$line"
    done
  '
