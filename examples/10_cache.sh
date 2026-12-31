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

sha=(shasum -a 256); command -v shasum >/dev/null || sha=(sha256sum)
key="$(printf '%s\0%s' "$AGENT" "$INPUT" | "${sha[@]}" | awk '{print $1}')"
file="$CACHE/$key"

if [[ -s "$file" ]]; then
  cat "$file"
else
  subdo "$AGENT" agent-ask -- "$INPUT" | tee "$file"
fi
