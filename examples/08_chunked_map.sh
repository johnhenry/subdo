#!/usr/bin/env bash
# Pattern 8 — chunked map-reduce over a large file.
#
#   split -> N chunks
#   map   -> agent summarises each chunk in parallel  (pu.sh: pure filter)
#   reduce-> a heavier agent merges the summaries     (pi: better at synthesis)
#
# This is a textbook "hybrid": pu.sh for the embarrassingly-parallel map, pi
# for the reduce step where having a real agent loop pays off.

set -euo pipefail
FILE="${1:?usage: $0 BIG_FILE}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

split -l 1000 "$FILE" "$TMP/chunk_"
ls "$TMP"/chunk_* | xargs -P 4 -I{} bash -c '
  subdo agent_bob pu.sh --pipe "summarize this chunk in <= 5 bullets" < "$1" > "$1.sum"
' _ {}

# Reduce: pi can iteratively read its own scratch files, ask follow-ups, etc.
cat "$TMP"/chunk_*.sum | subdo agent_judge pi "Merge these chunk summaries into one coherent report."
