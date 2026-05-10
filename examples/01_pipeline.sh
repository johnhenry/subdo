#!/usr/bin/env bash
# Pattern 1 — multi-agent pipeline.
#
# Each agent is a stage in a Unix pipeline. Data flows; no shared state.
# This is the *single most powerful* shape unlocked by subdo + the
# cognition ABI.
#
# `agent-think` is the cognition-ABI entry point in each agent's ~/bin/.
# It dispatches to whichever backend that agent uses — pu.sh, pi, Claude
# Code, a local model, a human at the terminal — without callers needing
# to know which. See docs/COGNITION-ABI.md.

set -euo pipefail

cat "${1:-/var/log/syslog}" \
  | subdo agent_alice agent-think "extract anomalies (one per line, with timestamp)" \
  | subdo agent_bob   think "summarize into 5 bullets, preserve timestamps"   \
  | subdo agent_judge agent-think "decide whether this warrants paging an SRE"
