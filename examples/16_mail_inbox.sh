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

# Drain alice's inbox; for each message, run pu.sh on its body.
# Spool layout varies by MTA; this works for typical /var/mail/<user>.
spool="/var/mail/$AGENT"
[[ -r "$spool" ]] || { echo "no mailbox at $spool" >&2; exit 1; }

# Use `mail -N -H` to list, then `mail -p` to read each, or just parse the spool.
# Simpler portable form: process every message via formail (procmail tools).
if command -v formail >/dev/null; then
  formail -s sh -c '
    body=$(formail -I "" | sed "1,/^$/d")   # strip headers
    echo "$body" | subdo "'"$AGENT"'" pu.sh --pipe "answer this inbox message"
  ' < "$spool"
else
  echo "install procmail/formail to drain $spool, or use a Maildir + mblaze" >&2
fi

# Producers anywhere on the host:
#   echo "summarise yesterday's syslog" | mail -s "task" agent_alice
