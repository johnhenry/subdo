#!/usr/bin/env bash
# Pattern 1 — multi-agent pipeline.
#
# Each agent is a stage in a Unix pipeline. Data flows; no shared state.
# This is the *single most powerful* thing the subdo+pu.sh pattern unlocks.
#
# Note: pu.sh requires --pipe (or -p) when consuming stdin so it suppresses
# its pretty-print status output and writes a clean answer to stdout.

set -euo pipefail

cat "${1:-/var/log/syslog}" \
  | subdo agent_alice pu.sh --pipe "extract anomalies (one per line, with timestamp)" \
  | subdo agent_bob   pu.sh --pipe "summarize into 5 bullets, preserve timestamps"   \
  | subdo agent_judge pu.sh --pipe "decide whether this warrants paging an SRE"
