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
#   5. verify the agent loads under subdo and emit ✓/✗ status
#
# Platform: Linux only. macOS users see a clear error with the right hint.
# (`useradd`, `getent`, `/etc/sudoers.d`, `visudo -c`, `install -o root`,
#  and chown root:root all behave differently or are absent on macOS.)

set -euo pipefail
PROG="${0##*/}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  cat <<EOF
$PROG — create or refresh an agent user (Linux only)

USAGE
  sudo $PROG <user> [--template DIR] [--operator USER] [--shell SHELL]
       [--no-sudoers] [--no-verify]

OPTIONS
  --template DIR   directory to copy as the agent's home  (default: ./agents/<bare-name>)
  --operator USER  who gets sudoers permission to subdo into this agent
                   (default: \$SUDO_USER, i.e. whoever invoked sudo)
  --shell SHELL    login shell for the agent              (default: /usr/sbin/nologin)
  --no-sudoers     skip writing /etc/sudoers.d/agent-<bare>
  --no-verify      skip the post-install verification (subdo --dry-run)
  -h, --help

EXAMPLES
  sudo $PROG agent_alice
  sudo $PROG agent_bob   --template ./templates/coder
  sudo $PROG agent_carla --operator deploy
EOF
}

# --- early help (works on any platform) -----------------------------------
case "${1:-}" in -h|--help) usage; exit 0 ;; esac

# --- platform check --------------------------------------------------------
case "$(uname -s)" in
  Linux) ;;
  Darwin)
    cat <<EOF >&2
$PROG: macOS detected — bootstrap is Linux-only.

The shims in bin/ work on macOS for evaluation, but the agent-creation
workflow is Linux-shaped:

  • useradd / getent / chown root:root — not portable to macOS
  • /etc/sudoers.d         — exists but SIP-protected on recent macOS
  • visudo -c              — present but the rest of the chain isn't

To evaluate on macOS:
  1. Use SUBDO_AGENT_DIR to point subdo at a directory you control:
       export SUBDO_AGENT_DIR="\$HOME/agents-eval"
       mkdir -p "\$SUBDO_AGENT_DIR"
       cp -r agents/. "\$SUBDO_AGENT_DIR/"
  2. The shims (subdo-finger, subdo-w, subdo-id) honour SUBDO_AGENT_DIR.
  3. Real subdo invocation needs sudoers, which means an actual UNIX user.
     For end-to-end runs, deploy to Linux.

See docs/INSTALL.md § macOS for details.
EOF
    exit 2 ;;
  *)
    echo "$PROG: unsupported platform '$(uname -s)' — Linux required" >&2
    exit 2 ;;
esac

# --- arg parse -------------------------------------------------------------
[[ $# -ge 1 ]] || { usage >&2; exit 2; }

USER="$1"; shift

BARE="${USER#agent_}"                            # alice from agent_alice
TEMPLATE="$REPO_ROOT/agents/$BARE"
OPERATOR="${SUDO_USER:-$USER}"
SHELL_BIN="/usr/sbin/nologin"
WRITE_SUDOERS=1
DO_VERIFY=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --template)    TEMPLATE="$2"; shift 2 ;;
    --operator)    OPERATOR="$2"; shift 2 ;;
    --shell)       SHELL_BIN="$2"; shift 2 ;;
    --no-sudoers)  WRITE_SUDOERS=0; shift ;;
    --no-verify)   DO_VERIFY=0; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "$PROG: unknown option '$1'" >&2; exit 2 ;;
  esac
done

# --- preflight -------------------------------------------------------------
[[ "$EUID" -eq 0 ]] || { echo "$PROG: must run as root (try sudo)" >&2; exit 1; }
[[ -d "$TEMPLATE" ]] || { echo "$PROG: template not found: $TEMPLATE" >&2; exit 1; }
command -v useradd >/dev/null || { echo "$PROG: useradd(8) not found" >&2; exit 1; }
command -v visudo  >/dev/null || { echo "$PROG: visudo not found"  >&2; exit 1; }

# --- 1) user --------------------------------------------------------------
created=0
if id "$USER" >/dev/null 2>&1; then
  echo "  ~ user '$USER' exists, refreshing"
else
  useradd -m -s "$SHELL_BIN" "$USER"
  echo "  + created user '$USER' (shell=$SHELL_BIN)"
  created=1
fi
HOME_DIR="$(getent passwd "$USER" | cut -d: -f6)"
[[ -d "$HOME_DIR" ]] || { echo "$PROG: home dir missing for '$USER'" >&2; exit 1; }

# --- 2) template ----------------------------------------------------------
copied=0
( cd "$TEMPLATE" && find . -mindepth 1 -print0 | while IFS= read -r -d '' f; do
    dest="$HOME_DIR/${f#./}"
    if [[ -d "$f" ]]; then
      install -m 0755 -d "$dest"
    else
      [[ -e "$dest" ]] && continue
      install -m 0644 -D "$f" "$dest"
      [[ -x "$f" ]] && chmod 0755 "$dest" || true
      printf '%s\n' "$dest"
    fi
  done ) > /tmp/.new-agent.copied.$$ || true
copied=$(wc -l < /tmp/.new-agent.copied.$$ 2>/dev/null || echo 0)
rm -f /tmp/.new-agent.copied.$$
echo "  + template applied from $TEMPLATE  (new files: $copied)"

# --- 3) perms -------------------------------------------------------------
chown -R "$USER:$USER" "$HOME_DIR"
chmod 700 "$HOME_DIR"
echo "  + perms: $HOME_DIR mode=700 owner=$USER"

# --- 4) sudoers -----------------------------------------------------------
sudoers_path=""
if [[ "$WRITE_SUDOERS" == 1 ]]; then
  drop="/etc/sudoers.d/agent-$BARE"
  tmp="$(mktemp)"
  printf '%s ALL=(%s) NOPASSWD: ALL\n' "$OPERATOR" "$USER" > "$tmp"
  if visudo -cf "$tmp" >/dev/null; then
    install -m 0440 -o root -g root "$tmp" "$drop"
    rm -f "$tmp"
    sudoers_path="$drop"
    echo "  + sudoers: $drop  ($OPERATOR -> $USER, NOPASSWD)"
  else
    rm -f "$tmp"
    echo "  ✗ sudoers: visudo rejected the generated drop-in" >&2
    SUDOERS_OK=0
  fi
else
  echo "  ~ sudoers: skipped (--no-sudoers)"
fi

# --- 5) verify -------------------------------------------------------------
verify_ok=1
verify_msgs=()

if [[ "$DO_VERIFY" == 0 ]]; then
  verify_msgs+=("verification skipped (--no-verify)")
else
  # Find subdo
  SUBDO_BIN="$(command -v subdo 2>/dev/null || true)"
  if [[ -z "$SUBDO_BIN" ]]; then
    SUBDO_BIN="$REPO_ROOT/bin/subdo"
  fi
  if [[ ! -x "$SUBDO_BIN" ]]; then
    verify_ok=0
    verify_msgs+=("subdo not found in PATH or $REPO_ROOT/bin — run install.sh first")
  else
    # 5a) home dir resolves
    if SUBDO_AGENT_DIR="$(dirname "$HOME_DIR")" "$SUBDO_BIN" --list 2>/dev/null | grep -q "^$USER\b"; then
      verify_msgs+=("subdo --list sees the agent")
    else
      verify_ok=0
      verify_msgs+=("subdo --list does NOT see $USER")
    fi
    # 5b) profile loads under subdo (exit 0)
    if sudo -u "$OPERATOR" "$SUBDO_BIN" --dry-run "$USER" -- env >/dev/null 2>&1; then
      verify_msgs+=("subdo --dry-run resolves the invocation")
    else
      verify_ok=0
      verify_msgs+=("subdo --dry-run failed for operator=$OPERATOR")
    fi
    # 5c) actual exec works (only if sudoers is in place)
    if [[ -n "$sudoers_path" ]]; then
      if env_out="$(sudo -u "$OPERATOR" "$SUBDO_BIN" "$USER" env 2>&1)"; then
        if printf '%s\n' "$env_out" | grep -q "^AGENT_NAME="; then
          verify_msgs+=("login env sets AGENT_NAME (template loaded)")
        else
          verify_ok=0
          verify_msgs+=("login env did NOT set AGENT_NAME — check $HOME_DIR/.profile")
        fi
      else
        verify_ok=0
        verify_msgs+=("subdo $USER env failed: $env_out")
      fi
    else
      verify_msgs+=("skipped real exec test (no sudoers drop-in)")
    fi
  fi
fi

# --- summary ---------------------------------------------------------------
echo
for m in "${verify_msgs[@]}"; do
  echo "  $m"
done
echo

if [[ "$verify_ok" == 1 ]]; then
  cat <<EOF
✓ agent ready: $USER

Try it:
  sudo -u $OPERATOR subdo-finger $USER
  sudo -u $OPERATOR subdo $USER pu.sh "hello"

State:
  home    : $HOME_DIR
  sudoers : ${sudoers_path:-<none>}
  template: $TEMPLATE
EOF
  exit 0
else
  cat <<EOF >&2
✗ agent NOT ready: $USER  — see messages above

Diagnostics:
  $REPO_ROOT/bin/subdo-id $USER
  $REPO_ROOT/bin/subdo --list

Common fixes are in docs/TROUBLESHOOTING.md.
EOF
  exit 1
fi
