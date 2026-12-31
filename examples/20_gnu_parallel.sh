#!/usr/bin/env bash
# Pattern — GNU parallel: the more capable xargs.
#
# `parallel` adds: --jobs control, --joblog (durable accounting), --resume
# (skip already-done jobs after a crash), --delay (rate limit), --tagstring
# (mark each line of output with which input it came from), and --eta.
#
# When `xargs -P` (03_parallel_xargs.sh) starts feeling thin, swap in this.

set -euo pipefail
TASKS="${1:?usage: $0 TASKS_FILE [AGENT] [JOBS]}"
AGENT="${2:-agent_alice}"
JOBS="${3:-4}"
JOBLOG="${JOBLOG:-./parallel.joblog}"

# --resume-failed: re-run only what didn't finish last time (uses $JOBLOG).
# --tagstring '{}':  prefix every line of output with the task it came from.
# --delay 0.5:       at most ~2 starts/sec, gentle on the LLM API.
# parallel starts a shell for each job. It quotes {} for that shell itself; $AGENT
# comes from the environment, so that it is not read as code either.
export AGENT
parallel \
  --jobs "$JOBS" \
  --joblog "$JOBLOG" \
  --resume-failed \
  --tagstring '{}' \
  --delay 0.5 \
  --eta \
  -- 'subdo "$AGENT" agent-ask -- {}' \
  :::: "$TASKS"

echo >&2 "joblog at $JOBLOG (re-run with --resume-failed to retry only failures)"
