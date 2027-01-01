#!/usr/bin/env bash
# Pattern — container/nspawn isolation for an agent.
#
# The conversation flagged "containerized version (each agent = microVM/user
# hybrid)" as the natural next step after systemd. Three takes, in order of
# weight:
#
#   1. systemd-run (per-call ephemeral cgroup)  — zero infra, no persistent ns
#   2. systemd-nspawn (lightweight container)   — full namespace isolation, no daemon
#   3. docker / podman                          — heaviest, most portable
#
# Each preserves the subdo+pu.sh contract: identity is still the agent user;
# environment is still loaded by `bash -lc`; only the *blast radius* changes.

set -euo pipefail
AGENT="${1:?usage: $0 AGENT_USER -- pu.sh-args...}"
shift
[[ "${1:-}" == "--" ]] && shift || true

MODE="${SUBDO_ISO:-systemd-run}"

case "$MODE" in
  systemd-run)
    # Per-call ephemeral unit with hard caps. Logs land in journald.
    exec systemd-run --quiet --pipe --collect \
      --uid="$AGENT" --setenv=HOME="$(getent passwd "$AGENT" | cut -d: -f6)" \
      -p MemoryMax=512M -p CPUQuota=50% -p PrivateTmp=yes -p ProtectHome=read-only \
      -p ProtectSystem=strict -p NoNewPrivileges=yes \
      -- /bin/bash -lc 'exec "$0" "$@"' agent-ask -- "$@" ;;

  nspawn)
    # Full container; the agent's home dir becomes the rootfs overlay.
    # Requires preparing /var/lib/machines/$AGENT once (debootstrap, etc).
    # The agent's account, its home and the cognition backend must exist inside
    # the container's rootfs. The container starts as root; subdo changes to the
    # agent there.
    exec systemd-nspawn -q -M "$AGENT" \
      --bind-ro=/usr/local/bin/subdo \
      -- /usr/local/bin/subdo "$AGENT" agent-ask -- "$@" ;;

  docker|podman)
    # Image must contain the agent's ~/bin/agent-ask + its backend (pu.sh, pi,
    # claude, llama-cli...) baked in (or volume-mounted).
    exec "$MODE" run --rm -i \
      --user "$(id -u "$AGENT"):$(id -g "$AGENT")" \
      --memory 512m --cpus 0.5 \
      --read-only --tmpfs /tmp \
      -v "/home/$AGENT:/home/$AGENT:ro" \
      "agent-runtime:latest" \
      bash -lc 'exec "$0" "$@"' "/home/$AGENT/bin/agent-ask" -- "$@" ;;

  *) echo "unknown SUBDO_ISO=$MODE" >&2; exit 2 ;;
esac
