#!/usr/bin/env bash
# Pattern — structured I/O with jq.
#
# Agents talk JSON to each other. The shell handles routing; jq does the
# manipulation. This is the cheap path to "structured tool calls" without
# a framework.
#
# Trick: ask the agent to emit ONLY a JSON object as its answer. pu.sh's
# AGENT_SYSTEM (set from ~/.pu_prompt) is the right place to enforce that.

set -euo pipefail
INPUT="${1:-/var/log/syslog}"

# Stage 1: alice extracts findings as JSON array of objects.
findings=$(
  tail -n 500 "$INPUT" \
    | subdo agent_alice pu.sh --pipe \
        'Return ONLY a JSON array of {timestamp, kind, snippet} for any anomaly you find. No prose.'
)

# Stage 2: jq filters to high-severity, agent_judge reasons over them.
echo "$findings" \
  | jq -c '[.[] | select(.kind | test("error|fatal"; "i"))]' \
  | subdo agent_judge pu.sh --pipe \
      'You will receive a JSON array of high-severity findings. Return ONLY {"page": bool, "summary": "..."}.'

# Downstream consumers can parse the result with jq directly:
#   ./18_jq_structured.sh | jq -r 'if .page then "PAGE: \(.summary)" else "OK" end'
