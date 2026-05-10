#!/usr/bin/env bash
# Pattern 3 — parallel batch processing with xargs.
#
# Process a stream of tasks at controlled concurrency. -P 4 = 4 workers.
# Each task is a positional arg to think (no stdin payload).

set -euo pipefail

{ printf 'approach-A\napproach-B\napproach-C\napproach-D\n'; } \
  | xargs -I{} -P 4 -- subdo agent_alice agent-think "solve the problem using {}"
