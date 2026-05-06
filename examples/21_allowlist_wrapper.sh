#!/usr/bin/env bash
# Pattern — command allow-list wrapper (the lightest possible policy engine).
#
# The conversation called this out as the cheap alternative to a full policy
# layer: only let an agent run a small set of named commands; reject anything
# else. Drop a copy of this script into ~agent_*/bin/ and rename it to the
# tool name you want to gate (e.g. ~agent_alice/bin/curl).
#
# Two ways to use:
#   1) As a literal shadow of a system binary (e.g. ~/bin/curl) so that even
#      pu.sh's built-in `bash` tool can't reach the unwrapped version.
#   2) As an explicit tool the model is told to invoke by name.
#
# Adapt the case-arms below to your actual policy.

set -euo pipefail
PROG="${0##*/}"

case "$PROG:$1" in
  curl:https://api.internal.example.com/*)
    exec /usr/bin/curl "$@" ;;
  curl:https://docs.example.com/*)
    exec /usr/bin/curl "$@" ;;
  notify-judge:*)
    # Always-allowed internal tool.
    exec /usr/local/bin/notify-judge "$@" ;;
  *)
    printf 'denied: %s %s\n' "$PROG" "$1" >&2
    exit 13   # EACCES-ish
    ;;
esac
