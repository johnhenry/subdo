#!/usr/bin/env bash
# Pattern 7 — RAG-lite using grep as the retriever.
#
# No vector DB. For many "find the relevant lines, then reason" tasks this
# is enough — and it's debuggable in a way embeddings never are.

set -euo pipefail
QUERY="${1:?usage: $0 QUERY [FILE]}"
FILE="${2:-/var/log/syslog}"

grep -i -E -C 2 -e "$QUERY" -- "$FILE" \
  | head -n 200 \
  | subdo agent_alice agent-ask "Given these matched log lines, explain what's happening and what to do."
