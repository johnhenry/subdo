#!/usr/bin/env bash
# Pattern — federated cognition: drive a remote agent over SSH.
#
# Idea: `subdo` works locally; SSH gives you remote execution. Compose
# them and you get cross-host cognition with no new protocol, no daemon,
# no service mesh. Just SSH.
#
# Trust model:
#   - The REMOTE host's sudoers governs what runs. Operators on the
#     remote host can `subdo agent_*`; nothing on this host changes.
#   - API keys live on the REMOTE in the agent's ~/.pu.env. Keys never
#     transit your network — your call only carries the prompt.
#   - Audit logs land on the REMOTE (in /var/log/agents/audit.jsonl if
#     you've installed examples/22_audit_wrap.sh there). Pull periodically
#     with `rsync` if you need a centralised view.
#
# What this gives you that local subdo doesn't:
#   - Agents on machines closer to the data
#   - Per-host quota / rate-limit isolation
#   - Spreading cost across accounts (each host's API key is its own)
#
# What this does NOT give you:
#   - Capability delegation (the remote operator already has the auth)
#   - Cross-host trust beyond what SSH already provides
#   - A scheduler — that's still cron / Redis / your shell

set -euo pipefail
PROG="${0##*/}"
REMOTE="${REMOTE:-}"
AGENT="${AGENT:-agent_alice}"
TASK="${1:-summarise the last hour of /var/log/syslog}"

if [[ -z "$REMOTE" || "$REMOTE" == "-h" || "$REMOTE" == "--help" ]]; then
  cat <<EOF
$PROG — drive a remote agent over SSH

USAGE
  REMOTE=user@host [AGENT=agent_alice] $PROG ["task"]
  REMOTE=user@host AGENT=agent_judge $PROG "summarise the day"
  cat data | REMOTE=user@host $PROG "extract anomalies"

REQUIREMENTS
  1. \$REMOTE host has subdo + the agent's home dir + sudoers drop-in
     for the connecting user (user@host above).
  2. SSH key from this host is in ~user/.ssh/authorized_keys on \$REMOTE.
  3. Agent's API key lives on \$REMOTE (\$REMOTE/home/agent_*/.pu.env),
     NOT here. The prompt is the only thing crossing the wire.

EXAMPLES
  # Single call:
  REMOTE=ops@gpu-host.internal AGENT=agent_carla \\
    $PROG "investigate the auth-failure spike and propose a patch"

  # Pipeline across two hosts:
  cat /var/log/syslog \\
    | REMOTE=alice-host AGENT=agent_alice $PROG "extract anomalies" \\
    | REMOTE=judge-host AGENT=agent_judge $PROG "decide if we page"
EOF
  exit 0
fi

# ssh joins its arguments with spaces, and the login shell on $REMOTE runs the
# result as a command line. Without quotes, `$(...)` or `;` in the task would
# run there as the SSH user. `printf %q` is not enough: for some text it writes
# $'...', which dash reads differently and can still run. The form below means
# the same to sh, dash, bash, zsh, ksh and fish. It does NOT protect a host where
# the login shell is csh or tcsh.
quote() {
  printf "'"
  printf '%s' "$1" | LC_ALL=C sed "s/['\\\\]/'\\\\&'/g"
  printf "'"
}

# -o BatchMode=yes  → no password prompts; fail fast if key auth doesn't work
# -o StrictHostKeyChecking=accept-new → accept first-time host keys
# subdo's own --debug works through SSH if you want to see the resolved sudo invocation.
exec ssh \
  -o BatchMode=yes \
  -o StrictHostKeyChecking=accept-new \
  -- "$REMOTE" \
  "subdo $(quote "$AGENT") agent-ask -- $(quote "$TASK")"
