# ~/.profile for agent_alice — sourced by `subdo agent_alice <cmd>`.
# This file is the *identity* layer: anything an agent should know about
# itself before any task runs goes here.

# --- identity ---------------------------------------------------------------
export AGENT_NAME="alice"
export AGENT_BACKEND="${AGENT_BACKEND:-pu.sh}"
export AGENT_ROLE="log-analyst"
export AGENT_STYLE="concise, structured, evidence-first"

# --- pu.sh runtime config ---------------------------------------------------
# pu.sh reads its system prompt from $AGENT_SYSTEM (a string env var, not a
# file path). We keep the prompt in ~/.pu_prompt so it's editable, then load
# it into AGENT_SYSTEM at login.
export AGENT_MODEL="${AGENT_MODEL:-gpt-5.5}"
export AGENT_PROVIDER="${AGENT_PROVIDER:-openai}"
[ -f "$HOME/.pu_prompt" ] && export AGENT_SYSTEM="$(cat "$HOME/.pu_prompt")"

# Per-agent JSONL event log + history file (pu.sh defaults to .pu-events.jsonl
# in CWD; pin them under $HOME so they survive across working directories).
export AGENT_LOG="$HOME/.pu-events.jsonl"
export AGENT_HISTORY="$HOME/.pu-history.json"

# Confirm before tool calls? Off for batch use; flip to 1 for interactive.
export AGENT_CONFIRM="${AGENT_CONFIRM:-0}"

# --- tool surface (per-agent PATH sandbox) ----------------------------------
# Anything in ~/bin shadows system tools. This is how you give an agent
# a *capability budget* without writing a policy engine. NB: pu.sh's built-in
# `bash` tool inherits this PATH, so shadowing controls what pu.sh can call.
export PATH="$HOME/bin:$PATH"

# --- memory / state paths ---------------------------------------------------
export AGENT_MEMORY="$HOME/.memory"
mkdir -p "$AGENT_MEMORY"

# --- last-seen marker (for `subdo-finger`) ----------------------------------
date -Iseconds > "$HOME/.agent_last_run" 2>/dev/null || true
