#!/usr/bin/env bash
# Pattern 10 — content-addressed cache for LLM calls.
#
# Hash (agent + input) -> file. Saves money and makes runs reproducible.
# Works for any deterministic-ish CLI; using pu.sh here.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT INPUT}"
INPUT="${2:?usage: $0 AGENT INPUT}"
CACHE="${SUBDO_CACHE:-$HOME/.cache/subdo}"
mkdir -p "$CACHE"

key="$(printf '%s\0%s' "$AGENT" "$INPUT" | shasum -a 256 | awk '{print $1}')"
file="$CACHE/$key"

if [[ -s "$file" ]]; then
  cat "$file"
else
  subdo "$AGENT" pu.sh "$INPUT" | tee "$file"
fi
