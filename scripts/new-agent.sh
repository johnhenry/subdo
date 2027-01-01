#!/usr/bin/env bash
# new-agent.sh — bootstrap a fresh agent user from a template.
#
# Idempotent: re-running won't blow away an existing agent's state, but will
# refresh files that are missing from $HOME and re-fix the home's permissions.
#
# Usage:
#   sudo scripts/new-agent.sh agent_alice
#   sudo scripts/new-agent.sh agent_bob   --template agents/bob
#   sudo scripts/new-agent.sh agent_carla --operator deploy   # who can subdo into it
#
# What it does:
#   1. useradd -m -s /usr/sbin/nologin <user>           (idempotent)
#   2. copy template files (.profile, .pu_prompt, ...)  (only fills in gaps)
#   3. chmod 700 home, chown to agent; what is in it is written as the agent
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
       [--backend pu.sh|ollama|pi] [--model MODEL]
       [--no-sudoers] [--no-verify]

OPTIONS
  --template DIR   directory to copy as the agent's home  (default: ./agents/<bare-name>)
  --operator USER  who gets sudoers permission to subdo into this agent
                   (default: \$SUDO_USER, i.e. whoever invoked sudo)
  --shell SHELL    login shell for the agent              (default: /usr/sbin/nologin)
  --backend NAME   cognition backend (default: pu.sh)
                   pu.sh  — cloud LLM via pu.sh (needs API key)
                   ollama — local model via ollama (needs daemon)
                   pi     — interactive agent loop via pi
                   apfel  — Apple on-device LLM (macOS 26 + Apple Silicon)
                   ds4    — DeepSeek V4 Flash, native Metal, 1M context
                   For a custom backend, drop ~/bin/agent-ask in the agent's
                   home — it shadows the system /usr/local/bin/agent-ask.
  --model MODEL    AGENT_MODEL — backend-specific model name
  --no-sudoers     skip writing /etc/sudoers.d/<user>
  --no-verify      skip the post-install verification (subdo --dry-run)
  -h, --help

EXAMPLES
  sudo $PROG agent_alice
  sudo $PROG agent_bob   --backend ollama --model qwen3:0.6b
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
$PROG: macOS detected — use the macOS bootstrap instead.

  sudo scripts/new-agent-macos.sh "${1:-agent_alice}"

It creates a real macOS user via dscl + writes /etc/sudoers.d/<name>
— same shape as this Linux flow, just dscl in place of useradd.

For multi-user OS-enforced isolation between agents, both platforms work.
See docs/INSTALL.md § macOS for the full workflow.
EOF
    exit 2 ;;
  *)
    echo "$PROG: unsupported platform '$(uname -s)' — Linux required" >&2
    exit 2 ;;
esac

# --- arg parse -------------------------------------------------------------
[[ $# -ge 1 ]] || { usage >&2; exit 2; }

USER="$1"; shift

# BARE is the identity label used for AGENT_NAME and template lookup.
# Historically the convention was `agent_<bare>` (e.g. agent_alice → alice);
# now agents are regular users with no prefix required. BARE = literal user
# for new-style agents; legacy strip kept as a template-dir fallback only.
BARE="$USER"

if [[ -d "$REPO_ROOT/agents/$USER" ]]; then
  TEMPLATE="$REPO_ROOT/agents/$USER"
elif [[ -d "$REPO_ROOT/agents/${USER#agent_}" ]]; then
  TEMPLATE="$REPO_ROOT/agents/${USER#agent_}"
  BARE="${USER#agent_}"   # match the template's bare name
else
  TEMPLATE="$REPO_ROOT/agents/$USER"  # fails preflight with clear error
fi
OPERATOR="${SUDO_USER:-$USER}"
SHELL_BIN="/usr/sbin/nologin"
BACKEND="pu.sh"
MODEL=""
WRITE_SUDOERS=1
DO_VERIFY=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --template)    TEMPLATE="$2"; shift 2 ;;
    --operator)    OPERATOR="$2"; shift 2 ;;
    --shell)       SHELL_BIN="$2"; shift 2 ;;
    --backend)     BACKEND="$2"; shift 2 ;;
    --model)       MODEL="$2"; shift 2 ;;
    --no-sudoers)  WRITE_SUDOERS=0; shift ;;
    --no-verify)   DO_VERIFY=0; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "$PROG: unknown option '$1'" >&2; exit 2 ;;
  esac
done

case "$BACKEND" in
  pu.sh|ollama|pi|apfel|ds4|claude|codex|copilot|cursor-agent) ;;
  *) echo "$PROG: unknown backend '$BACKEND' (pu.sh|ollama|pi|apfel|ds4|claude|codex|copilot|cursor-agent)" >&2; exit 2 ;;
esac
if [[ -z "$MODEL" ]]; then
  case "$BACKEND" in
    pu.sh)  MODEL="gpt-5.5" ;;
    ollama) MODEL="qwen3:0.6b" ;;
    pi)     MODEL="ollama/qwen3:0.6b" ;;
    apfel)  MODEL="apple-on-device" ;;   # purely informational; apfel ignores it
    ds4)    MODEL="deepseek-v4-flash" ;; # purely informational; ds4 only runs this
    claude) MODEL="claude-sonnet-4-6" ;;
    codex)  MODEL="gpt-5.1-codex" ;;
    copilot) MODEL="" ;;                # copilot picks its own default
    cursor-agent) MODEL="" ;;
  esac
fi

# --- preflight -------------------------------------------------------------
[[ "$EUID" -eq 0 ]] || { echo "$PROG: must run as root (try sudo)" >&2; exit 1; }
# This is also in bin/subdo-pause and bin/subdo-resume; keep them alike.
# only_for FILE USER: 0 if every rule in it runs commands as USER, by name or
# number, and as nobody else; 3 if they all name other users; 2 if it has no
# rules; else 1. In doubt it is 1: an alias, a group, an include or a Defaults
# line can be for several.
only_for() {
  awk -v user="$2" -v uid="#$(id -u "$2" 2>/dev/null || echo none)" '
    function check(s,  i, n, a, spec) {
      if (s ~ /^[ \t]*$/) return
      rules++
      if (s ~ /^[ \t]*(Defaults|[A-Z][a-z]+_Alias)/) { doubt = 1; return }
      i = index(s, "="); s = substr(s, i + 1)
      if (!i || s !~ /^[ \t]*\(/) other = 1     # without a name it is for root
      while (match(s, /\([^)]*\)/)) {
        spec = substr(s, RSTART + 1, RLENGTH - 2)
        s = substr(s, 1, RSTART - 1) " " substr(s, RSTART + RLENGTH)
        sub(/:.*/, "", spec); gsub(/[" \t]/, "", spec)
        n = split(spec, a, ","); if (!n) other = 1
        for (i = 1; i <= n; i++) {
          if (a[i] == user || a[i] == uid) mine = 1
          else if (a[i] ~ /^#?[A-Za-z0-9_.-]+$/ && a[i] !~ /^[A-Z][A-Z0-9_]*$/) other = 1
          else doubt = 1
        }
      }
      gsub(/(PASSWD|EXEC|SETENV|LOG_INPUT|LOG_OUTPUT|MAIL|FOLLOW|INTERCEPT):/, "", s)
      if (s ~ /:/) other = 1        # a second host, whose rule can be for root
    }
    /^[ \t]*[#@]include/ { doubt = 1 }
    { sub(/(^|[ \t])#([^0-9].*)?$/, "") }
    /\\$/ { sub(/\\$/, " "); line = line $0; next }
    { check(line $0); line = "" }
    END { check(line); exit (doubt || (mine && other) ? 1 : (other ? 3 : (rules ? 0 : 2))) }' "$1"
}
# Writing a drop-in would lift a pause. paused: one is in force for this user;
# prints the file.
paused() {
  local d rc
  d="/etc/sudoers.d/zz-subdo-paused-$USER"
  if [[ -e "$d" ]]; then echo "$d"; return 0; fi
  for d in "/etc/sudoers.d/$USER" "/etc/sudoers.d/agent-${USER#agent_}"; do
    [[ -f "$d.disabled" && -f "$d.paused.txt" && ! -f "$d" ]] || continue
    rc=0; only_for "$d.disabled" "$USER" 2>/dev/null || rc=$?
    # The old name agent-alice is agent_alice's, unless its rules say otherwise.
    if [[ "$rc" == 0 || ( "$rc" != 3 && ( "$USER" == agent_* || "$d" == */"$USER" ) ) ]]; then
      echo "$d.disabled"; return 0
    fi
  done
  return 1
}
if [[ "$WRITE_SUDOERS" == 1 ]] && paused_by="$(paused)"; then
  echo "$PROG: $USER is paused ($paused_by); nothing changed. Resume first: sudo subdo-resume $USER" >&2
  exit 1
fi

if [[ ! -d "$TEMPLATE" ]]; then
  # Mirror the macOS bootstrap: fall back to agents/alice as the default
  # template when the user-specific one is missing. Agents are regular
  # users; not every new agent will ship with a pre-baked template dir.
  if [[ -d "$REPO_ROOT/agents/alice" ]]; then
    echo "  ~ template '$TEMPLATE' not found; falling back to agents/alice"
    TEMPLATE="$REPO_ROOT/agents/alice"
  else
    echo "$PROG: template not found: $TEMPLATE (and no agents/alice fallback)" >&2
    exit 1
  fi
fi
command -v useradd >/dev/null || { echo "$PROG: useradd(8) not found" >&2; exit 1; }
command -v visudo  >/dev/null || { echo "$PROG: visudo not found"  >&2; exit 1; }

# --- 0) shared 'agents' group + workspace --------------------------------
# Every agent gets the 'agents' group as a *secondary* group (primary stays
# per-agent so default umask=022 files remain agent-private). Shared dir
# /var/lib/agents/shared is mode 2770, owner root:agents — the setgid bit
# means new files there inherit the agents group automatically. This is
# the canonical place for inter-agent coordination (drop-files, shared
# caches, common audit). See docs/DECISIONS.md for the trust model.
SHARED_GROUP="agents"
SHARED_DIR="/var/lib/agents/shared"

if ! getent group "$SHARED_GROUP" >/dev/null; then
  groupadd -f "$SHARED_GROUP"
  echo "  + created group '$SHARED_GROUP'"
else
  echo "  ~ group '$SHARED_GROUP' exists"
fi

# install -d is idempotent and applies mode/owner/group every run.
install -d -m 2770 -o root -g "$SHARED_GROUP" "$SHARED_DIR"
echo "  + shared dir: $SHARED_DIR mode=2770 owner=root:$SHARED_GROUP"

# --- 1) user --------------------------------------------------------------
created=0
if id "$USER" >/dev/null 2>&1; then
  echo "  ~ user '$USER' exists, refreshing"
else
  # Without the .bash_profile that Fedora has in /etc/skel: bash would read it
  # instead of the .profile that this script writes. And without what the
  # template has too (Debian: .profile): a file that is there is not replaced.
  skel="$(mktemp -d)"; trap 'rm -rf "$skel"' EXIT
  if [[ -d /etc/skel ]]; then cp -a /etc/skel/. "$skel"; fi
  rm -f "$skel"/.bash_{profile,login}
  for f in "$TEMPLATE"/* "$TEMPLATE"/.[!.]*; do
    if [[ -f "$f" ]]; then rm -rf "$skel/${f##*/}"; fi   # can be a folder there
  done
  useradd -m -k "$skel" -s "$SHELL_BIN" -G "$SHARED_GROUP" "$USER"
  rm -rf "$skel"; trap - EXIT
  echo "  + created user '$USER' (shell=$SHELL_BIN, secondary group=$SHARED_GROUP)"
  created=1
fi
# Idempotent: also runs on refresh in case group was added after the user.
usermod -a -G "$SHARED_GROUP" "$USER"
HOME_DIR="$(getent passwd "$USER" | cut -d: -f6)"
# Root sets owner and mode of the home; a link would hand over something else.
if [[ -L "$HOME_DIR" && "$(stat -c %u "$HOME_DIR")" != 0 ]]; then
  echo "$PROG: $HOME_DIR is a link that does not belong to root; refusing" >&2
  exit 1
fi
[[ -d "$HOME_DIR" ]] || { echo "$PROG: home dir missing for '$USER'" >&2; exit 1; }

# --- 2) perms -------------------------------------------------------------
# Below the home itself only for a new user: an agent that is there already
# could have put a second name (hard link) of a file of someone else in it.
if [[ "$created" == 1 ]]; then chown -R "$USER:$USER" "$HOME_DIR"; else chown "$USER:$USER" "$HOME_DIR"; fi
chmod 700 "$HOME_DIR"
echo "  + perms: $HOME_DIR mode=700 owner=$USER"
# find fails if the agent deletes a file meanwhile; that is no reason to stop.
foreign="$({ find "$HOME_DIR" -xdev ! -user "$USER" 2>/dev/null || true; } | wc -l)"
if [[ "$foreign" -gt 0 ]]; then
  echo "  ! $foreign file(s) in $HOME_DIR do not belong to $USER; look: find $HOME_DIR -xdev ! -user $USER -ls" >&2
fi

# --- 3) template ----------------------------------------------------------
# The agent owns this home and can put a link to any file in it. Root would
# follow it, so everything in there is read and written as the agent.
as_agent() { (cd / && exec sudo -H -u "$USER" -- "$@"); }
# put FILE MODE < content: replaces the name, also when it is a link.
put() {
  as_agent sh -c 't="$(mktemp "$1.XXXXXX")" && { cat > "$t" && chmod "$2" "$t" && rm -f "$1" && mv "$t" "$1"; } || { rm -f "$t"; exit 1; }' sh "$1" "$2"
}

copied=0
while IFS= read -r -d '' f; do
  src="$TEMPLATE/${f#./}"
  dest="$HOME_DIR/${f#./}"
  if [[ -d "$src" ]]; then
    as_agent mkdir -p -m 755 "$dest" </dev/null || true
  else
    as_agent sh -c '[ -e "$1" ] || [ -L "$1" ]' sh "$dest" </dev/null && continue
    mode=0644; if [[ -x "$src" ]]; then mode=0755; fi
    if put "$dest" "$mode" < "$src"; then copied=$((copied+1)); else echo "  ! could not write $dest" >&2; fi
  fi
done < <(cd "$TEMPLATE" && find . -mindepth 1 -print0)
echo "  + template applied from $TEMPLATE  (new files: $copied)"

# --- 3.4) clean up legacy per-agent think ---------------------------------
# Earlier versions installed examples/agent-think/agent-ask-* into ~agent_*/bin/agent-ask.
# `agent-ask` is now system-wide and reads AGENT_BACKEND from .profile; a stale
# ~/bin/agent-ask shadows the system one. Remove it on bootstrap.
if as_agent test -f "$HOME_DIR/bin/agent-ask" </dev/null; then
  as_agent rm -f "$HOME_DIR/bin/agent-ask" </dev/null
  echo "  - removed legacy ~/bin/agent-ask (system-wide /usr/local/bin/agent-ask now in use)"
fi

# --- 3.5) patch .profile so AGENT_BACKEND/MODEL are set --------------------
# The system-wide /usr/local/bin/agent-ask dispatcher reads these.
PROFILE="$HOME_DIR/.profile"
if ! as_agent test -e "$PROFILE" </dev/null; then
  put "$PROFILE" 0644 <<<"export AGENT_NAME=\"$BARE\""
fi
set_env() {
  as_agent sh -c '
    [ -f "$1" ] || { echo "$1 is not a regular file" >&2; exit 1; }
    if grep -qsE "^export $2=" "$1"; then
      sed -i.bak -E "s|^export $2=.*|export $2=\"$3\"|" "$1" && rm -f "$1.bak"
    else
      printf "export %s=\"%s\"\n" "$2" "$3" >> "$1"
    fi' sh "$PROFILE" "$1" "$2" </dev/null
}
set_env AGENT_NAME       "$BARE"
set_env AGENT_BACKEND    "$BACKEND"
set_env AGENT_MODEL      "$MODEL"
set_env AGENT_SHARED_DIR "$SHARED_DIR"
case "$BACKEND" in
  pu.sh)  set_env AGENT_PROVIDER openai ;;
  ollama|pi) set_env AGENT_PROVIDER ollama ;;
esac
echo "  + .profile: AGENT_BACKEND=$BACKEND AGENT_MODEL=$MODEL"

# --- 4) sudoers -----------------------------------------------------------
SUDOERS_OK=1
others=""   # a file that stays, with rules that can let someone in
sudoers_path=""
if [[ "$WRITE_SUDOERS" == 1 ]]; then
  # Earlier versions wrote agent-<bare>, which can be for agent_alice or for
  # alice. Refresh it only if it is this user's; it may be the other one's.
  drop="/etc/sudoers.d/$USER"
  legacy="/etc/sudoers.d/agent-${USER#agent_}"
  if [[ -f "$legacy" ]]; then
    rules=0; only_for "$legacy" "$USER" || rules=$?
    case "$rules" in
      0) drop="$legacy" ;;
      1) others="$legacy" ;;
      *) echo "  ~ $legacy is not for $USER, leaving it alone" ;;
    esac
  fi
  # A file with rules for others is not replaced: it can be the old one of
  # another user (agent-alice for agent_alice), or an administrator's own.
  rules=2
  if [[ -f "$drop" ]]; then rules=0; only_for "$drop" "$USER" || rules=$?; fi
  tmp="$(mktemp)"
  printf '%s ALL=(%s) NOPASSWD: ALL\n' "$OPERATOR" "$USER" > "$tmp"
  rule="$(cat "$tmp")"
  if [[ "$rules" == 1 ]] && grep -qxF "$rule" "$drop"; then
    rm -f "$tmp"
    sudoers_path="$drop"
    others="$drop"
    echo "  ~ sudoers: $drop has the rule already ($OPERATOR -> $USER)"
  elif [[ "$rules" == 1 || "$rules" == 3 ]]; then
    rm -f "$tmp"; SUDOERS_OK=0
    echo "  ✗ sudoers: $drop is not only for $USER; nothing written" >&2
    echo "    add this line to it: sudo visudo -f $drop" >&2
    echo "      $rule" >&2
    if [[ "$rules" == 1 ]]; then others="$drop"; fi
  elif visudo -cf "$tmp" >/dev/null; then
    if [[ -f "$drop" ]]; then
      gone="$(grep -vxF "$rule" "$drop" 2>/dev/null | grep -vE '^[[:space:]]*(#[^0-9].*|#)?$' || true)"
      if [[ -n "$gone" ]]; then
        echo "  ! sudoers: $drop is written anew; these rules go:"
        sed 's/^/      /' <<<"$gone"
      fi
    fi
    install -m 0440 -o root -g root "$tmp" "$drop"
    rm -f "$tmp"
    sudoers_path="$drop"
    echo "  + sudoers: $drop  ($OPERATOR -> $USER, NOPASSWD)"
  else
    rm -f "$tmp"
    echo "  ✗ sudoers: visudo rejected the generated drop-in" >&2
    SUDOERS_OK=0
  fi
  if [[ -n "$others" ]]; then
    echo "  ! sudoers: $others stays as it is, with rules that are not only for $USER" >&2
    echo "    and can let others in. See who: sudo -l -U <user>; change it: sudo visudo -f $others" >&2
  fi
else
  echo "  ~ sudoers: skipped (--no-sudoers)"
fi

# --- 5) verify -------------------------------------------------------------
verify_ok=1
verify_msgs=()
if [[ "$SUDOERS_OK" == 0 ]]; then
  verify_ok=0
  verify_msgs+=("no sudoers drop-in was written, see above")
fi
if [[ -n "$others" ]]; then
  verify_ok=0
  verify_msgs+=("other rules in $others stay in force, see above")
fi

# The rule of a pause goes by number too, and outlives the user: a new one can
# get the number of a deleted agent.
uid="$(id -u "$USER" 2>/dev/null || echo none)"
for d in /etc/sudoers.d/zz-subdo-paused-*; do
  name="${d##*/zz-subdo-paused-}"
  [[ -f "$d" && "$name" != *.* && "$name" != "$USER" ]] || continue
  if grep -qsE "^ALL, !root ALL=\(([^)]*, )?#$uid[ ,]" "$d"; then
    verify_ok=0
    verify_msgs+=("the pause of $name refuses $USER too: both have the number $uid. See: sudo subdo-pause --list; lift it: sudo subdo-resume $name")
  fi
done

if paused_by="$(paused)"; then
  verify_msgs+=("$USER is paused ($paused_by) and stays paused: sudo subdo-resume $USER")
elif [[ "$DO_VERIFY" == 0 ]]; then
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
    if "$SUBDO_BIN" --list 2>/dev/null | cut -f1 | grep -xF -- "$USER" >/dev/null; then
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
        verify_msgs+=("subdo $USER env failed: $(LC_ALL=C tr -d '\000-\010\013-\037\177' <<<"$env_out")")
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
  sudo -u $OPERATOR agent-finger $USER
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
  $REPO_ROOT/bin/agent-id $USER
  $REPO_ROOT/bin/subdo --list

Common fixes are in docs/TROUBLESHOOTING.md.
EOF
  exit 1
fi
