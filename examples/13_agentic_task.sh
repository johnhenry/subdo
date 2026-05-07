#!/usr/bin/env bash
# Pattern 13 — Tier 3 (agentic) cognition for tasks that need an agent loop.
#
# Some tasks genuinely need the loop "try, observe, adjust" — refactors,
# multi-file debugging, test-driven changes. Tier 1 filters can't do this.
#
# Reach for an agent whose `think` is a Tier-3 backend:
#   - examples/think/think-claude  (Claude Code)
#   - examples/think/think-pi      (pi --continue, with sessions)
#
# `subdo` still gives you identity + env loading; the cognition tier is
# encoded in the agent's ~/bin/think. Callers don't change.
#
# Setup:
#   sudo install -m 0755 examples/think/think-claude ~agent_carla/bin/think
#   sudo chown agent_carla:agent_carla ~agent_carla/bin/think
#
# Then:

set -euo pipefail
AGENT="${1:-agent_carla}"
TASK="${2:-Refactor src/ to extract the duplicated retry logic into a single helper, run the test suite after each change, and stop if anything regresses.}"

# No --pipe equivalent — agentic backends don't filter stdin into a
# pipeline shape. They run a session, print the final outcome, exit.
exec subdo "$AGENT" think "$TASK"
