#!/usr/bin/env bash
# Pattern — structured I/O with jq.
#
# Agents talk JSON to each other. The shell handles routing; jq does the
# manipulation. This is the cheap path to "structured tool calls" without
# a framework.
#
# Trick: ask the agent to emit ONLY a JSON object as its answer. Pin
# "ONLY JSON, no prose" in ~/.pu_prompt and the constraint follows the
# agent across every call. Even with this, most chat models wrap output
# in ```json ... ``` markdown fences — strip_fences() handles that.

set -euo pipefail
INPUT="${1:-/var/log/syslog}"

# Strip ```json / ``` markdown fences that LLMs reflexively add even when
# told "no prose". Keeps the inner JSON only.
strip_fences() {
  sed -E 's/^[[:space:]]*```(json)?[[:space:]]*$//; /^[[:space:]]*$/d'
}

# Stage 1: alice extracts findings as JSON array of objects.
findings=$(
  tail -n 500 "$INPUT" \
    | subdo agent_alice agent-think \
        'Return ONLY a JSON array of {timestamp, kind, snippet} for any anomaly you find. No prose, no markdown fences.' \
    | strip_fences
)

# Stage 2: jq filters to high-severity, agent_judge reasons over them.
echo "$findings" \
  | jq -c '[.[] | select(.kind | test("error|fatal"; "i"))]' \
  | subdo agent_judge agent-think \
      'You will receive a JSON array of high-severity findings. Return ONLY {"page": bool, "summary": "..."}.'

# Downstream consumers can parse the result with jq directly:
#   ./18_jq_structured.sh | jq -r 'if .page then "PAGE: \(.summary)" else "OK" end'
