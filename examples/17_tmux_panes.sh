#!/usr/bin/env bash
# Pattern — one tmux pane per agent (observability + interactive control).
#
# Creates a tmux session "agents" with one pane per agent, each running an
# interactive pu.sh session under that agent's identity. Detach with C-b d.
# Re-attach later with `tmux attach -t agents`.
#
# Why this is more than just nice: each pane is a real persistent agent
# session you can drop into, watch live, type into, and copy from.

set -euo pipefail
SESSION="${SESSION:-agents}"
shift_arg() { local -n _a=$1; shift 2; _a=("$@"); }

AGENTS=("${@:-agent_alice agent_bob agent_judge}")
read -r -a AGENTS <<<"${AGENTS[*]}"

if tmux has-session -t "$SESSION" 2>/dev/null; then
  echo "session '$SESSION' already exists; attaching" >&2
  exec tmux attach -t "$SESSION"
fi

# First agent → first pane.
tmux new-session -d -s "$SESSION" -n agents \
  "subdo ${AGENTS[0]} pu.sh"

# Remaining agents → split into new panes.
for a in "${AGENTS[@]:1}"; do
  tmux split-window -t "$SESSION:agents" \
    "subdo $a pu.sh"
  tmux select-layout -t "$SESSION:agents" tiled
done

tmux select-pane -t "$SESSION:agents.0"
exec tmux attach -t "$SESSION"
