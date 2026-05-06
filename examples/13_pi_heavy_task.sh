#!/usr/bin/env bash
# Pattern 13 — `pi` for tasks that genuinely need agentic capability.
#
# pu.sh is a great filter; pi is a real coding-agent harness. Reach for pi
# when the task involves:
#   - reading multiple files and forming a plan across them
#   - running tests and reacting to output across many turns
#   - editing source over a long session with rollback awareness
#   - bootstrapping context from AGENTS.md / per-repo conventions
#   - RPC / JSON modes that don't fit a single text-in/text-out call
#
# For these, the right tool is the bigger hammer. subdo still gives you
# identity + env loading; pi runs as that user with that user's PATH/config.

set -euo pipefail
AGENT="${1:-agent_alice}"
TASK="${2:-Refactor src/ to extract the duplicated retry logic into a single helper, run the test suite after each change, and stop if anything regresses.}"

# Note: no --pipe here — pi is launched as a session, not a stream filter.
# It will print to the TTY (or its own log file) and run multiple turns.
exec subdo "$AGENT" pi "$TASK"
