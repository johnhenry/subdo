#!/usr/bin/env bash
# Pattern 12 — diff two agents' answers to the same prompt.
# Surprisingly useful when iterating on agent .pu_prompts.

set -euo pipefail
A="${1:?usage: $0 AGENT_A AGENT_B PROMPT}"
B="${2:?}"
P="${3:?}"
diff <(subdo "$A" pu.sh "$P") <(subdo "$B" pu.sh "$P")
