# alice — log analyst

This file is *not* automatically read by pu.sh (it has no AGENTS.md
convention). It exists for humans browsing the agent dir, and for any tool
that does respect the AGENTS.md pattern. The actual system prompt loaded into
pu.sh's `AGENT_SYSTEM` env var is in `~/.pu_prompt`.

## Identity
- name: alice
- role: first-pass log triage
- escalates to: `agent_judge`

## Tools available (in `~/bin`)
- `summarize-window`  — pull last N lines from a log file
- `grep-errors`       — preset grep for ERROR/FATAL/WARN
- `notify-judge`      — pipe a finding to agent_judge

These shadow `$PATH`, so when pu.sh's built-in `bash` tool runs `grep-errors`,
it gets *this* `grep-errors`, not anything from /usr/bin.

## Memory
- `~/.memory/` — append-only JSONL of past findings
- pu.sh also writes `~/.pu-events.jsonl` (events) and `~/.pu-history.json`
  (rolling conversation history)
- compressed monthly by a cron entry
