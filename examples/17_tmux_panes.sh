#!/usr/bin/env bash
# Pattern — one tmux pane per agent (observability + interactive control).
#
# Creates a tmux session "agents" with one pane per agent, each running an
# interactive `agent-ask` session under that agent's identity. Detach with
# C-b d. Re-attach with `tmux attach -t agents`.
#
# (For backends that don't have a TTY-mode `agent-ask`, the pane will exit.
# Use the rlwrap pattern in 11_rlwrap_repl.sh as an alternative.)

set -euo pipefail
SESSION="${SESSION:-agents}"
AGENTS=("${@:-agent_alice agent_bob agent_judge}")
read -r -a AGENTS <<<"${AGENTS[*]}"

if tmux has-session -t "$SESSION" 2>/dev/null; then
  echo "session '$SESSION' already exists; attaching" >&2
  exec tmux attach -t "$SESSION"
fi

# Given as separate words, tmux starts the command itself, without a shell that
# would read the agent's name as code.
# First agent → first pane. We launch the agent's native CLI directly here
# (think is one-shot by design); use the agent's preferred REPL.
tmux new-session -d -s "$SESSION" -n agents \
  subdo "${AGENTS[0]}" bash -lc 'exec "${PI_CLI:-pu.sh}"'

for a in "${AGENTS[@]:1}"; do
  tmux split-window -t "$SESSION:agents" \
    subdo "$a" bash -lc 'exec "${PI_CLI:-pu.sh}"'
  tmux select-layout -t "$SESSION:agents" tiled
done

tmux select-pane -t "$SESSION:agents.0"
exec tmux attach -t "$SESSION"
