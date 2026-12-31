#!/usr/bin/env bash
# uninstall.sh — remove subdo binaries from PREFIX/bin (default /usr/local).
#
# Does NOT touch:
#   - /etc/sudoers.d/agent_*, agent-* (the per-agent drop-ins from new-agent.sh)
#   - /home/agent_* (agent home dirs and their accumulated state)
#   - /var/log/agents/ (audit + per-agent logs)
#   - any systemd units you enabled
#
# Use --purge to also offer to remove the audit log and the agents sudoers
# drop-in. We never silently delete state.

set -euo pipefail
PREFIX="${PREFIX:-/usr/local}"
PURGE=0
[[ "${1:-}" == "--purge" ]] && PURGE=1

# The audit wrapper (examples/22_audit_wrap.sh) keeps the program as subdo-real.
# Remove that only if it is ours: other programs can have the name.
real="$PREFIX/bin/subdo-real"
if [[ -f "$real" ]] && ! grep -q '^# subdo — run a command as another user' "$real"; then
  echo "kept: $real (not a program of subdo)"; real=""
fi

removed=0
for shim in \
    subdo agnt \
    agent-ask agent-think agent-chat agent-broadcast agent-a2a-handler \
    agent-finger agent-id agent-list agent-log \
    agent-export agent-import agent-service agent-card \
    agent-doctor agent-new agent-set \
    subdo-pause subdo-resume ${real:+subdo-real}; do
  f="$PREFIX/bin/$shim"
  if [[ -e "$f" || -L "$f" ]]; then
    rm -f "$f" && echo "removed: $f" && removed=$((removed+1))
  fi
done

echo "$removed binaries removed from $PREFIX/bin"

if (( PURGE )); then
  cat <<'EOF'

--purge: the following are NOT auto-removed because they hold state.
Review and delete manually if you want a clean slate:

  - /etc/sudoers.d/agent_*    (per-agent sudoers drop-ins, named after the user)
  - /etc/sudoers.d/agent-*    (the same, from earlier versions)
  - /etc/sudoers.d/agents     (the umbrella drop-in, if installed)
  - /var/log/agents/          (audit log + per-agent logs)
  - /var/lib/agents/shared/   (shared workspace — may hold real work)
  - /home/agent_*/            (agent home dirs)
  - /etc/systemd/system/agent@.service  (template unit, if installed)
  - the 'agents' Unix group   (groupdel agents — only after all agents removed)

To remove agent users (destructive):
    for u in $(getent passwd | awk -F: '$1 ~ /^agent_/ {print $1}'); do
        sudo userdel -r "$u"
    done
EOF
fi
