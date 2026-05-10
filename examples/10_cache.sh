#!/usr/bin/env bash
# Pattern 10 — content-addressed cache for cognition calls.
#
# Hash (agent + input) -> file. Saves money and makes runs reproducible.
# Works for any cognition-ABI backend.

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
  subdo "$AGENT" agent-think "$INPUT" | tee "$file"
fi
