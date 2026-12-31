#!/usr/bin/env bash
# Pattern — mail(1) as an async, persistent inbox.
#
# `mail` was designed for asynchronous user-to-user messaging. For agents,
# this gives you a real durable inbox with zero infrastructure: producers
# enqueue with `mail agent_alice`, this drainer reads it back and dispatches.
#
# Compared to FIFOs (06_fifo_messaging.sh): persists across reboots, doesn't
# require both ends running simultaneously, but slower per-message.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER}"

spool="/var/mail/$AGENT"
[[ -r "$spool" ]] || { echo "no mailbox at $spool" >&2; exit 1; }

if command -v formail >/dev/null; then
  formail -s sh -c '
    body=$(formail -I "")   # without the header
    printf "%s\n" "$body" | subdo "$1" agent-ask "answer this inbox message"
  ' _ "$AGENT" < "$spool"
else
  echo "install procmail/formail to drain $spool, or use a Maildir + mblaze" >&2
fi

# Producers anywhere on the host:
#   echo "summarise yesterday's syslog" | mail -s "task" agent_alice
