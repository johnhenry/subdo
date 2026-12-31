#!/usr/bin/env bash
# Pattern — central audit trail by wrapping subdo.
#
# Drop-in replacement that logs every invocation to syslog (tag=subdo) and
# to /var/log/agents/audit.jsonl, then exec's the real subdo. Install as
# /usr/local/bin/subdo and rename the original to /usr/local/bin/subdo-real
# (or set $SUBDO_REAL).
#
# Why this layer (vs sudo's own logging): sudo logs the *invocation*; this
# also records the agent identity, the resolved command, the duration, and
# the exit code in one structured stream that's trivial to grep.

set -uo pipefail
SUBDO_REAL="${SUBDO_REAL:-/usr/local/bin/subdo-real}"
AUDIT="${SUBDO_AUDIT:-/var/log/agents/audit.jsonl}"
mkdir -p "$(dirname "$AUDIT")" 2>/dev/null || true

# pull off the agent name (first non-flag positional) without consuming opts
agent="?"
for a in "$@"; do
  case "$a" in -*|--*) ;; *) agent="$a"; break;; esac
done

caller="${SUDO_USER:-${USER:-$(id -un)}}"
start=$(date +%s)
"$SUBDO_REAL" "$@"
rc=$?
end=$(date +%s)

# JSONL line — caller, agent, duration, rc, full argv (truncated).
argv_json=$(printf '%s\0' "$@" \
  | awk 'BEGIN{ORS=""; print "["} {gsub(/\\/,"\\\\");gsub(/"/,"\\\"");gsub(/\n/," ");if(NR>1)print ",";printf "\"%s\"",$0} END{print "]"}' \
  | tr -d '\000')
line=$(printf '{"t":"%s","caller":"%s","agent":"%s","rc":%d,"dur":%d,"argv":%s}\n' \
  "$(date -Iseconds)" "$caller" "$agent" "$rc" "$((end-start))" "$argv_json")

printf '%s' "$line" >> "$AUDIT"
logger -t subdo -p user.info -- "$line"

exit "$rc"
