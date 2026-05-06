#!/usr/bin/env bash
# new-agent.sh — bootstrap a fresh agent user from a template.
#
# Idempotent: re-running won't blow away an existing agent's state, but will
# refresh files that are missing from $HOME and re-fix permissions.
#
# Usage:
#   sudo scripts/new-agent.sh agent_alice
#   sudo scripts/new-agent.sh agent_bob   --template agents/bob
#   sudo scripts/new-agent.sh agent_carla --operator deploy   # who can subdo into it
#
# What it does:
#   1. useradd -m -s /usr/sbin/nologin <user>           (idempotent)
#   2. copy template files (.profile, .pu_prompt, ...)  (only fills in gaps)
#   3. chmod 700 home, chown to agent
#   4. add a sudoers drop-in so $OPERATOR can `subdo <user>` without password
#   5. symlink ~/.plan -> plan if you want real finger(1) to read it
#   6. verify with `subdo --dry-run`

set -euo pipefail
PROG="${0##*/}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  cat <<EOF
$PROG — create or refresh an agent user

USAGE
  $PROG <user> [--template DIR] [--operator USER] [--shell SHELL]

OPTIONS
  --template DIR   directory to copy as the agent's home  (default: ./agents/<bare-name>)
  --operator USER  who gets sudoers permission to subdo into this agent (default: current SUDO_USER)
  --shell SHELL    login shell for the agent              (default: /usr/sbin/nologin)
  --no-sudoers     skip writing /etc/sudoers.d/<user>
  --no-plan-link   skip the .plan -> plan symlink
EOF
}

[[ $# -ge 1 ]] || { usage >&2; exit 2; }
USER="$1"; shift

BARE="${USER#agent_}"                            # alice from agent_alice
TEMPLATE="$REPO_ROOT/agents/$BARE"
OPERATOR="${SUDO_USER:-$USER}"
SHELL_BIN="/usr/sbin/nologin"
WRITE_SUDOERS=1
WRITE_PLAN_LINK=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --template)    TEMPLATE="$2"; shift 2 ;;
    --operator)    OPERATOR="$2"; shift 2 ;;
    --shell)       SHELL_BIN="$2"; shift 2 ;;
    --no-sudoers)  WRITE_SUDOERS=0; shift ;;
    --no-plan-link) WRITE_PLAN_LINK=0; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "$PROG: unknown option '$1'" >&2; exit 2 ;;
  esac
done

[[ "$EUID" -eq 0 ]] || { echo "$PROG: must run as root (try sudo)" >&2; exit 1; }
[[ -d "$TEMPLATE" ]] || { echo "$PROG: template not found: $TEMPLATE" >&2; exit 1; }

# 1) user
if id "$USER" >/dev/null 2>&1; then
  echo "$PROG: user '$USER' exists, refreshing"
else
  useradd -m -s "$SHELL_BIN" "$USER"
  echo "$PROG: created user '$USER'"
fi
HOME_DIR="$(getent passwd "$USER" | cut -d: -f6)"
[[ -d "$HOME_DIR" ]] || { echo "$PROG: home dir missing for '$USER'" >&2; exit 1; }

# 2) template — copy without clobbering existing files (cp -n)
( cd "$TEMPLATE" && find . -mindepth 1 -print0 | while IFS= read -r -d '' f; do
    dest="$HOME_DIR/${f#./}"
    if [[ -d "$f" ]]; then
      install -m 0755 -d "$dest"
    else
      [[ -e "$dest" ]] && continue
      install -m 0644 -D "$f" "$dest"
      [[ -x "$f" ]] && chmod 0755 "$dest" || true
    fi
  done )
echo "$PROG: template applied from $TEMPLATE"

# 3) perms
chown -R "$USER:$USER" "$HOME_DIR"
chmod 700 "$HOME_DIR"

# 4) sudoers
if [[ "$WRITE_SUDOERS" == 1 ]]; then
  drop="/etc/sudoers.d/agent-$BARE"
  tmp="$(mktemp)"
  printf '%s ALL=(%s) NOPASSWD: ALL\n' "$OPERATOR" "$USER" > "$tmp"
  visudo -cf "$tmp" >/dev/null
  install -m 0440 -o root -g root "$tmp" "$drop"
  rm -f "$tmp"
  echo "$PROG: wrote $drop  ($OPERATOR -> $USER, NOPASSWD)"
fi

# 5) make real finger(1) work — see conversation "Trick 1"
if [[ "$WRITE_PLAN_LINK" == 1 && -f "$HOME_DIR/.plan" ]]; then
  : # ~/.plan is already what finger reads; nothing to symlink. Kept for parity.
fi

# 6) verify
echo
echo "verifying:"
sudo -u "$OPERATOR" /usr/local/bin/subdo --dry-run "$USER" -- env 2>&1 | sed 's/^/  /' || true
echo
echo "next:"
echo "  sudo -u $OPERATOR subdo $USER env | grep AGENT_"
echo "  sudo -u $OPERATOR subdo-finger $USER"
