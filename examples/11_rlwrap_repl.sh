#!/usr/bin/env bash
# Pattern 11 — interactive agent shell using rlwrap.
#
# Gives you readline editing + history for an arbitrary agent. Each line is
# a one-shot subdo+think call.
#
# For an actual interactive session with persistent state, run the agent's
# native CLI directly:
#   subdo agent_alice $(cat ~agent_alice/.cognition_repl_cmd)
# (See docs/COGNITION-ABI.md for the optional `--repl` extension.)

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER}"

exec rlwrap -S "${AGENT##agent_}> " -H "$HOME/.subdo_${AGENT}_history" \
  bash -c '
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      subdo "$1" agent-ask -- "$line" </dev/null
    done
  ' _ "$AGENT"
