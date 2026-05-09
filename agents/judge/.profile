export AGENT_NAME="judge"
export AGENT_BACKEND="${AGENT_BACKEND:-pu.sh}"
export AGENT_ROLE="adjudicator"
export AGENT_STYLE="decisive, single-answer, must justify"
# Judge gets the bigger model. pu.sh defaults to claude-opus-4-7 when the
# provider is anthropic.
export AGENT_PROVIDER="${AGENT_PROVIDER:-anthropic}"
export AGENT_MODEL="${AGENT_MODEL:-claude-opus-4-7}"
export AGENT_EFFORT="${AGENT_EFFORT:-high}"   # pu.sh: minimal|low|medium|high|xhigh|max
[ -f "$HOME/.pu_prompt" ] && export AGENT_SYSTEM="$(cat "$HOME/.pu_prompt")"
export AGENT_LOG="$HOME/.pu-events.jsonl"
export AGENT_HISTORY="$HOME/.pu-history.json"
export PATH="$HOME/bin:$PATH"
date -Iseconds > "$HOME/.agent_last_run" 2>/dev/null || true
