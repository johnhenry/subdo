#!/usr/bin/env bash
# new-agent-macos.sh — bootstrap a real macOS user as a subdo agent.
#
# Mirrors scripts/new-agent.sh (Linux) but uses dscl + macOS sudoers instead
# of useradd. Same end state: a real Unix user with $HOME, .profile,
# ~/bin/agent-ask dispatcher, and a /etc/sudoers.d drop-in that lets one named
# operator `subdo` into the agent. After this runs, `subdo agent_alice ...`
# uses the standard sudo backend — same security model as Linux.
#
# Idempotent. Re-running won't reset state, but will refresh missing files
# and re-validate the sudoers drop-in.
#
# Usage:
#   sudo scripts/new-agent-macos.sh agent_alice
#   sudo scripts/new-agent-macos.sh agent_bob   --backend ollama --model qwen3:0.6b
#   sudo scripts/new-agent-macos.sh agent_carla --operator deploy --template agents/bob
#
# What it does:
#   1. dscl: create user (UID auto-picked 700-999, GID 20=staff, hidden)
#   2. mkdir + chown $HOME, mode 700
#   3. copy template files (.profile, .pu_prompt, AGENTS.md, bin/agent-ask)
#   4. install ~/bin/agent-ask matching --backend (pu.sh|ollama|pi)
#   5. patch .profile so AGENT_MODEL/BACKEND/LOCAL_MODEL match
#   6. write /etc/sudoers.d/<user>; visudo -c
#   7. verify subdo --list, agent-finger, and a real `subdo <user>`

set -euo pipefail
PROG="${0##*/}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  cat <<EOF
$PROG — create or refresh a real macOS agent user (dscl + sudoers).

USAGE
  sudo $PROG <user> [--template DIR] [--operator USER] [--shell SHELL]
       [--backend pu.sh|ollama|pi] [--model MODEL]
       [--no-sudoers] [--no-verify] [--dry-run]

OPTIONS
  --template DIR    template directory to copy   (default: ./agents/<bare-name>)
  --operator USER   who gets sudoers permission to subdo into this agent
                    (default: \$SUDO_USER, i.e. whoever invoked sudo)
  --shell SHELL     login shell for the agent     (default: /bin/bash)
                    subdo starts bash itself, but root uses su, which on
                    macOS runs this shell: keep a real one.
  --backend NAME    cognition backend (default: pu.sh)
                    pu.sh   — cloud LLM via pu.sh (needs API key)
                    ollama  — local model via ollama (needs ollama daemon)
                    pi      — heavier agent loop via pi
                    apfel   — Apple on-device LLM (macOS 26 + Apple Silicon)
                    ds4     — DeepSeek V4 Flash via antirez's Metal engine
                              (1M context, disk-persistent KV cache for sessions)
                    Sets AGENT_BACKEND in the agent's .profile; the
                    system-wide /usr/local/bin/agent-ask reads it at exec
                    time. To use a backend not in this list, drop a
                    custom ~/bin/agent-ask in the agent's home — it shadows
                    the system one.
  --model MODEL     AGENT_MODEL — backend-specific model name
  --no-sudoers      skip /etc/sudoers.d/<user>
  --no-verify       skip post-install verification
  --dry-run         print the planned dscl / file / sudoers operations and
                    exit without changing anything. Needs no root and runs
                    on any platform — useful to preview a provisioning run,
                    and how the test suite exercises this script.
  -h, --help

EXAMPLES
  sudo $PROG agent_alice
  sudo $PROG agent_bob --backend ollama --model qwen3:0.6b
  sudo $PROG agent_carla --operator deploy --template agents/bob
EOF
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac

# --- platform check --------------------------------------------------------
# --dry-run is exempt: it executes nothing, so it stays runnable (and
# testable) on any platform. Detected before the real arg parse below.
DRY_RUN_EARLY=0
for _a in "$@"; do [[ "$_a" == "--dry-run" ]] && DRY_RUN_EARLY=1; done

if [[ "$DRY_RUN_EARLY" == 0 ]]; then
  case "$(uname -s)" in
    Darwin) ;;
    Linux)
      cat <<EOF >&2
$PROG: macOS bootstrap; on Linux use:
  sudo scripts/new-agent.sh "${1:-agent_alice}"
Same shape (real user + sudoers), Linux-native tooling (useradd).
EOF
      exit 2 ;;
    *) echo "$PROG: unsupported platform '$(uname -s)'" >&2; exit 2 ;;
  esac
fi

# --- arg parse -------------------------------------------------------------
[[ $# -ge 1 ]] || { usage >&2; exit 2; }
USER_NAME="$1"; shift
# BARE is the identity label used for AGENT_NAME and template lookup.
# Historically the convention was `agent_<bare>` (e.g. agent_alice → alice);
# now agents are regular users with no prefix required. BARE = literal user
# for new-style agents (donna → donna); the legacy strip is left in only as
# a fallback for the template-dir lookup below.
BARE="$USER_NAME"

# Template lookup: prefer agents/<user> for new-style agents; fall back to
# agents/<stripped> so legacy `agent_alice → agents/alice` keeps resolving.
if [[ -d "$REPO_ROOT/agents/$USER_NAME" ]]; then
  TEMPLATE="$REPO_ROOT/agents/$USER_NAME"
elif [[ -d "$REPO_ROOT/agents/${USER_NAME#agent_}" ]]; then
  TEMPLATE="$REPO_ROOT/agents/${USER_NAME#agent_}"
  BARE="${USER_NAME#agent_}"   # match the template's bare name
else
  TEMPLATE="$REPO_ROOT/agents/$USER_NAME"  # will fail preflight w/ clear error
fi
OPERATOR="${SUDO_USER:-}"
SHELL_BIN="/bin/bash"
BACKEND="pu.sh"
MODEL=""
WRITE_SUDOERS=1
DO_VERIFY=1
DRY_RUN=0

# Directory-service command, indirected so a stub can capture the calls in
# tests (and so an operator can point it at a non-default dscl). Reads go
# through it too, so the provisioning flow can be exercised off-macOS.
DSCL="${DSCL:-dscl}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --template)    TEMPLATE="$2"; shift 2 ;;
    --operator)    OPERATOR="$2"; shift 2 ;;
    --shell)       SHELL_BIN="$2"; shift 2 ;;
    --backend)     BACKEND="$2"; shift 2 ;;
    --model)       MODEL="$2"; shift 2 ;;
    --no-sudoers)  WRITE_SUDOERS=0; shift ;;
    --no-verify)   DO_VERIFY=0; shift ;;
    --dry-run)     DRY_RUN=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "$PROG: unknown option '$1'" >&2; exit 2 ;;
  esac
done

# run — execute a mutating command, or print it under --dry-run.
# Read-only probes (dscl -read/-list, id, ...) are deliberately NOT routed
# through this: they must still run so a dry-run reflects real current state.
run() {
  if [[ "$DRY_RUN" == 1 ]]; then
    printf '  would:'; printf ' %q' "$@"; printf '\n'
    return 0
  fi
  "$@"
}

# --- preflight -------------------------------------------------------------
# --dry-run changes nothing, so it deliberately does not require root — that
# is what makes this path testable at any privilege level (issue #3).
if [[ "$DRY_RUN" == 1 ]]; then
  echo "$PROG: --dry-run — no user, file, or sudoers change will be made"
  OPERATOR="${OPERATOR:-${USER:-operator}}"
  DO_VERIFY=0   # verification shells into a user that was never created
else
  [[ "$EUID" -eq 0 ]] || { echo "$PROG: must run as root (try sudo)" >&2; exit 1; }
fi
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
  d="/etc/sudoers.d/zz-subdo-paused-$USER_NAME"
  if [[ -e "$d" ]]; then echo "$d"; return 0; fi
  for d in "/etc/sudoers.d/$USER_NAME" "/etc/sudoers.d/agent-${USER_NAME#agent_}"; do
    [[ -f "$d.disabled" && -f "$d.paused.txt" && ! -f "$d" ]] || continue
    rc=0; only_for "$d.disabled" "$USER_NAME" 2>/dev/null || rc=$?
    # The old name agent-alice is agent_alice's, unless its rules say otherwise.
    if [[ "$rc" == 0 || ( "$rc" != 3 && ( "$USER_NAME" == agent_* || "$d" == */"$USER_NAME" ) ) ]]; then
      echo "$d.disabled"; return 0
    fi
  done
  return 1
}
if [[ "$WRITE_SUDOERS" == 1 ]] && paused_by="$(paused)"; then
  echo "$PROG: $USER_NAME is paused ($paused_by); nothing changed. Resume first: sudo subdo-resume $USER_NAME" >&2
  exit 1
fi

[[ -d "$TEMPLATE" ]] || {
  if [[ -d "$REPO_ROOT/agents/alice" ]]; then
    echo "  ~ template '$TEMPLATE' not found; falling back to agents/alice"
    TEMPLATE="$REPO_ROOT/agents/alice"
  else
    echo "$PROG: template not found: $TEMPLATE" >&2; exit 1
  fi
}
[[ -n "$OPERATOR" ]] || {
  echo "$PROG: no operator (set --operator USER or run via sudo)" >&2; exit 1
}
id "$OPERATOR" >/dev/null 2>&1 || {
  echo "$PROG: operator '$OPERATOR' is not a real user" >&2; exit 1
}

# Default model per backend.
if [[ -z "$MODEL" ]]; then
  case "$BACKEND" in
    pu.sh)  MODEL="gpt-5.5" ;;
    ollama)
      if command -v ollama >/dev/null 2>&1; then
        MODEL="$(ollama list 2>/dev/null | awk 'NR>1 && $1 != "" {print $0}' \
                 | sort -k3 -h | awk 'NR==1 {print $1}')"
      fi
      MODEL="${MODEL:-qwen3:0.6b}" ;;
    pi)     MODEL="qwen3:0.6b" ;;
    apfel)  MODEL="apple-on-device" ;;
    ds4)    MODEL="deepseek-v4-flash" ;;
    claude) MODEL="claude-sonnet-4-6" ;;
    codex)  MODEL="gpt-5.1-codex" ;;
    copilot) MODEL="" ;;                # copilot picks its own default
    cursor-agent) MODEL="" ;;
    *)      echo "$PROG: unknown backend '$BACKEND'" >&2; exit 2 ;;
  esac
fi

case "$BACKEND" in
  pu.sh|ollama|pi|apfel|ds4|claude|codex|copilot|cursor-agent) ;;
  *) echo "$PROG: unknown backend '$BACKEND' (pu.sh|ollama|pi|apfel|ds4|claude|codex|copilot|cursor-agent)" >&2; exit 2 ;;
esac

HOME_DIR="/Users/$USER_NAME"

# --- 0) shared 'agents' group + workspace --------------------------------
# Counterpart to new-agent.sh § 0. Same shape: a group every agent shares
# as a *secondary* membership, plus a setgid 2770 dir at /var/lib/agents/shared
# for inter-agent coordination. Primary group stays staff (gid=20) so default
# files remain per-agent. See docs/DECISIONS.md for the trust model.
SHARED_GROUP="agents"
SHARED_DIR="/var/lib/agents/shared"

if ! "$DSCL" . -read "/Groups/$SHARED_GROUP" >/dev/null 2>&1; then
  # Pick the first unused GID >= 700 (parallels the user-UID strategy above).
  next_gid=$("$DSCL" . -list /Groups PrimaryGroupID 2>/dev/null \
    | awk '{print $2}' | sort -n \
    | awk '$1>=700 && $1<1000 {seen[$1]=1} END{for (i=700; i<1000; i++) if (!seen[i]) {print i; exit}}')
  : "${next_gid:?$PROG: could not find a free GID in 700-999}"
  run "$DSCL" . -create "/Groups/$SHARED_GROUP"
  run "$DSCL" . -create "/Groups/$SHARED_GROUP" PrimaryGroupID "$next_gid"
  run "$DSCL" . -create "/Groups/$SHARED_GROUP" RealName "Subdo agents (shared workspace)"
  echo "  + created group '$SHARED_GROUP' (gid=$next_gid)"
else
  echo "  ~ group '$SHARED_GROUP' exists"
fi

run install -d -m 2770 -o root -g "$SHARED_GROUP" "$SHARED_DIR"
echo "  + shared dir: $SHARED_DIR mode=2770 owner=root:$SHARED_GROUP"

# --- 1) user --------------------------------------------------------------
created=0
if id "$USER_NAME" >/dev/null 2>&1; then
  echo "  ~ user '$USER_NAME' exists, refreshing"
else
  # Pick the first unused UID >= 700 (above macOS daemon range, below 1000).
  next_uid=$("$DSCL" . -list /Users UniqueID 2>/dev/null \
    | awk '{print $2}' | sort -n \
    | awk '$1>=700 && $1<1000 {seen[$1]=1} END{for (i=700; i<1000; i++) if (!seen[i]) {print i; exit}}')
  : "${next_uid:?$PROG: could not find a free UID in 700-999}"

  run "$DSCL" . -create "/Users/$USER_NAME"
  run "$DSCL" . -create "/Users/$USER_NAME" UserShell    "$SHELL_BIN"
  run "$DSCL" . -create "/Users/$USER_NAME" RealName     "Agent ${BARE}"
  run "$DSCL" . -create "/Users/$USER_NAME" UniqueID     "$next_uid"
  run "$DSCL" . -create "/Users/$USER_NAME" PrimaryGroupID 20         # staff
  run "$DSCL" . -create "/Users/$USER_NAME" NFSHomeDirectory "$HOME_DIR"
  run "$DSCL" . -create "/Users/$USER_NAME" IsHidden     1            # hide from login window
  # No password set — account is unable to authenticate via password.
  # sudoers gates access from the operator. We deliberately don't run
  # `dscl . -passwd ... '*'` because macOS's password-quality check
  # rejects literal '*' and prints a scary DS error; an unset password
  # is functionally equivalent (no auth method = no auth path).

  echo "  + created user '$USER_NAME' (uid=$next_uid shell=$SHELL_BIN)"
  created=1
fi

# Idempotent: ensure secondary 'agents' group membership (creates a no-op
# entry on refresh; dscl rejects re-adding so we check membership first).
if ! "$DSCL" . -read "/Groups/$SHARED_GROUP" GroupMembership 2>/dev/null \
     | tr ' ' '\n' | grep -qx "$USER_NAME"; then
  run "$DSCL" . -append "/Groups/$SHARED_GROUP" GroupMembership "$USER_NAME"
  echo "  + added '$USER_NAME' to group '$SHARED_GROUP' (secondary)"
else
  echo "  ~ '$USER_NAME' already in group '$SHARED_GROUP'"
fi

# --- 2) home dir ----------------------------------------------------------
# Root sets owner and mode of the home; a link would hand over something else.
if [[ -L "$HOME_DIR" && "$(stat -f %u "$HOME_DIR")" != 0 ]]; then
  echo "$PROG: $HOME_DIR is a link that does not belong to root; refusing" >&2
  exit 1
fi
if [[ ! -d "$HOME_DIR" ]]; then
  run mkdir -p "$HOME_DIR"
fi
# Below the home itself only for a new user: an agent that is there already
# could have put a second name (hard link) of a file of someone else in it.
if [[ "$created" == 1 ]]; then
  run chown -R "$USER_NAME:staff" "$HOME_DIR"
else
  run chown "$USER_NAME:staff" "$HOME_DIR"
fi
# Not 750: the group is staff, and every ordinary user of a Mac is in it.
run chmod 700 "$HOME_DIR"
echo "  + home: $HOME_DIR mode=700 owner=$USER_NAME:staff"

# --- 3) template ----------------------------------------------------------
# The agent owns this home and can put a link to any file in it. Root would
# follow it, so everything in there is read and written as the agent.
as_agent() { (cd / && exec sudo -H -u "$USER_NAME" -- "$@"); }
# put FILE MODE < content: replaces the name, also when it is a link.
put() {
  as_agent sh -c 't="$(mktemp "$1.XXXXXX")" && { cat > "$t" && chmod "$2" "$t" && rm -f "$1" && mv "$t" "$1"; } || { rm -f "$t"; exit 1; }' sh "$1" "$2"
}

# What can hold a key is for the agent only, also if the home is opened later.
PRIVATE=(.profile .pu_prompt .pi_prompt .claude_prompt .pu.env .env .pu-history.json .pu-events.jsonl)
mode_for() {
  local p; for p in "${PRIVATE[@]}"; do if [[ "$1" == "$p" ]]; then echo 0600; return; fi; done
  if [[ -x "$2" ]]; then echo 0755; else echo 0644; fi
}

while IFS= read -r -d '' f; do
  src="$TEMPLATE/${f#./}"
  dest="$HOME_DIR/${f#./}"
  if [[ -d "$src" ]]; then
    run as_agent mkdir -p -m 755 "$dest" </dev/null
  elif [[ "$DRY_RUN" == 1 ]]; then
    [[ -e "$dest" ]] || run put "$dest" "$(mode_for "${f#./}" "$src")"
  else
    as_agent sh -c '[ -e "$1" ] || [ -L "$1" ]' sh "$dest" </dev/null && continue
    put "$dest" "$(mode_for "${f#./}" "$src")" < "$src"
  fi
done < <(cd "$TEMPLATE" && find . -mindepth 1 -print0)
echo "  + template applied from $TEMPLATE"

# --- 4) clean up legacy per-agent think -----------------------------------
# Earlier versions of this bootstrap installed examples/agent-think/agent-ask-* into
# ~agent_*/bin/agent-ask. Now `agent-ask` is system-wide (/usr/local/bin/agent-ask) and
# reads AGENT_BACKEND from .profile. A stale ~/bin/agent-ask shadows the
# system one, leaving the agent stuck on the old dispatcher and missing
# fixes (--hidethinking, new backends, ...). Remove it; users who *want*
# a custom override can re-add their own after.
if [[ "$DRY_RUN" == 0 ]] && as_agent test -f "$HOME_DIR/bin/agent-ask" </dev/null; then
  as_agent rm -f "$HOME_DIR/bin/agent-ask" </dev/null
  echo "  - removed legacy ~/bin/agent-ask (system-wide /usr/local/bin/agent-ask now in use)"
fi

# --- 5) patch .profile -----------------------------------------------------
PROFILE="$HOME_DIR/.profile"
if [[ "$DRY_RUN" == 0 ]] && ! as_agent test -e "$PROFILE" </dev/null; then
  put "$PROFILE" 0600 <<<"export AGENT_NAME=\"$BARE\""
fi
set_env() {
  local key="$1" val="$2"
  # These are in-place edits of a file that, under --dry-run, was never
  # created — report the intent instead of writing.
  if [[ "$DRY_RUN" == 1 ]]; then
    printf '  would: set %s="%s" in %s\n' "$key" "$val" "$PROFILE"
    return 0
  fi
  as_agent sh -c '
    [ -f "$1" ] || { echo "$1 is not a regular file" >&2; exit 1; }
    if grep -qsE "^export $2=" "$1"; then
      sed -i.bak -E "s|^export $2=.*|export $2=\"$3\"|" "$1" && rm -f "$1.bak"
    else
      printf "export %s=\"%s\"\n" "$2" "$3" >> "$1"
    fi' sh "$PROFILE" "$key" "$val" </dev/null
}
set_env AGENT_NAME       "$BARE"
set_env AGENT_BACKEND    "$BACKEND"
set_env AGENT_MODEL      "$MODEL"
set_env AGENT_SHARED_DIR "$SHARED_DIR"
case "$BACKEND" in
  pu.sh)  set_env AGENT_PROVIDER openai ;;
  ollama) set_env AGENT_PROVIDER ollama ;;
  pi)     set_env AGENT_PROVIDER ollama ;;
esac
echo "  + .profile: AGENT_BACKEND=$BACKEND AGENT_MODEL=$MODEL"

# Earlier versions left these open to others. Only these names, only regular
# files, and as the agent, so that a link leads to nothing but its own files.
if [[ "$DRY_RUN" == 0 ]]; then
  as_agent sh -c '
    cd "$1" || exit 0; shift
    for f in "$@"; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      [ -n "$(find "$f" -perm -040 -o -perm -004)" ] || continue
      chmod go-rwx "$f" && echo "  + $f: closed to others"
    done' sh "$HOME_DIR" "${PRIVATE[@]}" </dev/null || true
fi

# --- 6) sudoers -----------------------------------------------------------
SUDOERS_OK=1
others=""   # a file that stays, with rules that can let someone in
sudoers_path=""; drop_rm="# (remove the rule for $USER_NAME from the sudoers files)"
if [[ "$WRITE_SUDOERS" == 1 ]]; then
  # Sudoers drop-in: filename is the username itself, matching the
  # "agents are regular users" model. Keep the legacy `agent-<bare>`
  # filename if it already exists so an in-place refresh doesn't leave
  # a stale duplicate.
  # It can be for agent_alice or for alice: only if it is this user's.
  drop="/etc/sudoers.d/$USER_NAME"
  legacy="/etc/sudoers.d/agent-${USER_NAME#agent_}"
  if [[ -f "$legacy" ]]; then
    rules=0; only_for "$legacy" "$USER_NAME" || rules=$?
    case "$rules" in
      0) drop="$legacy" ;;
      1) others="$legacy" ;;
      *) echo "  ~ $legacy is not for $USER_NAME, leaving it alone" ;;
    esac
  fi
  # A file with rules for others is not replaced: it can be the old one of
  # another user (agent-alice for agent_alice), or an administrator's own.
  rules=2
  if [[ -f "$drop" ]]; then rules=0; only_for "$drop" "$USER_NAME" || rules=$?; fi
  tmp="$(mktemp)"
  printf '%s ALL=(%s) NOPASSWD: ALL\n' "$OPERATOR" "$USER_NAME" > "$tmp"
  rule="$(cat "$tmp")"
  if [[ "$rules" == 1 ]] && grep -qxF "$rule" "$drop"; then
    rm -f "$tmp"
    sudoers_path="$drop"
    others="$drop"
    echo "  ~ sudoers: $drop has the rule already ($OPERATOR -> $USER_NAME)"
  elif [[ "$rules" == 1 || "$rules" == 3 ]]; then
    rm -f "$tmp"; SUDOERS_OK=0
    echo "  ✗ sudoers: $drop is not only for $USER_NAME; nothing written" >&2
    echo "    add this line to it: sudo visudo -f $drop" >&2
    echo "      $rule" >&2
    if [[ "$rules" == 1 ]]; then others="$drop"; fi
  elif visudo -cf "$tmp" >/dev/null 2>&1; then
    if [[ -f "$drop" ]]; then
      gone="$(grep -vxF "$rule" "$drop" 2>/dev/null | grep -vE '^[[:space:]]*(#[^0-9].*|#)?$' || true)"
      if [[ -n "$gone" ]]; then
        echo "  ! sudoers: $drop is written anew; these rules go:"
        sed 's/^/      /' <<<"$gone"
      fi
    fi
    run install -m 0440 -o root -g wheel "$tmp" "$drop"
    rm -f "$tmp"
    sudoers_path="$drop"; drop_rm="sudo rm -f $drop"
    echo "  + sudoers: $drop  ($OPERATOR -> $USER_NAME, NOPASSWD)"
  else
    rm -f "$tmp"
    echo "  ✗ sudoers: visudo rejected the generated drop-in" >&2
    SUDOERS_OK=0
  fi
  if [[ -n "$others" ]]; then
    echo "  ! sudoers: $others stays as it is, with rules that are not only for $USER_NAME" >&2
    echo "    and can let others in. See who: sudo -l -U <user>; change it: sudo visudo -f $others" >&2
  fi
else
  echo "  ~ sudoers: skipped (--no-sudoers)"
fi

# --- 7) verify ------------------------------------------------------------
echo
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
uid="$(id -u "$USER_NAME" 2>/dev/null || echo none)"
for d in /etc/sudoers.d/zz-subdo-paused-*; do
  name="${d##*/zz-subdo-paused-}"
  [[ -f "$d" && "$name" != *.* && "$name" != "$USER_NAME" ]] || continue
  if grep -qsE "^ALL, !root ALL=\(([^)]*, )?#$uid[ ,]" "$d"; then
    verify_ok=0
    verify_msgs+=("the pause of $name refuses $USER_NAME too: both have the number $uid. See: sudo subdo-pause --list; lift it: sudo subdo-resume $name")
  fi
done

SUBDO_BIN="$(command -v subdo 2>/dev/null || true)"
[[ -n "$SUBDO_BIN" ]] || SUBDO_BIN="$REPO_ROOT/bin/subdo"
if paused_by="$(paused)"; then
  verify_msgs+=("$USER_NAME is paused ($paused_by) and stays paused: sudo subdo-resume $USER_NAME")
elif [[ "$DO_VERIFY" == 0 ]]; then
  verify_msgs+=("verification skipped (--no-verify)")
else
  # 7a. real user exists in passwd db
  if id "$USER_NAME" >/dev/null 2>&1; then
    verify_msgs+=("dscl: $USER_NAME is a real user (uid=$(id -u "$USER_NAME"))")
  else
    verify_ok=0; verify_msgs+=("dscl: $USER_NAME NOT in passwd")
  fi

  # 7b. subdo --list sees them (uses /Users scan by default)
  list_out="$("$SUBDO_BIN" --list 2>/dev/null || true)"
  if grep -q "^$USER_NAME	" <<<"$list_out"; then
    verify_msgs+=("subdo --list sees $USER_NAME")
  else
    verify_ok=0; verify_msgs+=("subdo --list does NOT see $USER_NAME")
  fi

  # 7c. operator can sudo into the agent (real exec, not dry-run) — only
  # if sudoers is in place and this script was run with sudo (so we have
  # the privilege to run the test as the operator).
  if [[ -n "$sudoers_path" ]]; then
    if sudo -u "$OPERATOR" -n "$SUBDO_BIN" "$USER_NAME" -- bash -lc 'echo AGENT_NAME=$AGENT_NAME' \
         2>/dev/null | grep -q "AGENT_NAME=$BARE"; then
      verify_msgs+=("subdo $USER_NAME loads .profile (AGENT_NAME=$BARE)")
    else
      verify_ok=0; verify_msgs+=("subdo $USER_NAME exec failed — try manually as $OPERATOR")
    fi
  else
    verify_msgs+=("real exec test skipped (no sudoers drop-in)")
  fi

  # 7d. backend tooling check
  case "$BACKEND" in
    ollama)
      command -v ollama >/dev/null 2>&1 \
        && verify_msgs+=("ollama: on PATH") \
        || { verify_ok=0; verify_msgs+=("ollama: NOT on PATH (brew install ollama)"); }
      ;;
    pu.sh)
      command -v pu.sh >/dev/null 2>&1 \
        && verify_msgs+=("pu.sh: on PATH") \
        || { verify_ok=0; verify_msgs+=("pu.sh: NOT on PATH"); }
      ;;
    pi)
      command -v pi >/dev/null 2>&1 \
        && verify_msgs+=("pi: on PATH") \
        || { verify_ok=0; verify_msgs+=("pi: NOT on PATH"); }
      ;;
  esac
fi

for m in "${verify_msgs[@]}"; do echo "  $m"; done
echo

if [[ "$DRY_RUN" == 1 ]]; then
  # Never claim success for work that did not happen.
  cat <<EOF
✓ dry run complete: nothing was created, copied, or granted.

Re-run without --dry-run (as root) to apply:
  sudo $PROG $USER_NAME --operator $OPERATOR${WRITE_SUDOERS:+}

Planned state:
  user    : $USER_NAME (not created)
  home    : $HOME_DIR
  shell   : $SHELL_BIN
  backend : $BACKEND ($MODEL)
  sudoers : ${sudoers_path:-<none>}
  template: $TEMPLATE
EOF
  exit 0
elif [[ "$verify_ok" == 1 ]]; then
  cat <<EOF
✓ agent ready: $USER_NAME

Try it (as the operator '$OPERATOR'):
  subdo $USER_NAME agent-ask "hello world"
  agent-finger $USER_NAME
  agent-list

State:
  user    : $USER_NAME (uid=$(id -u "$USER_NAME"), gid=$(id -g "$USER_NAME"))
  home    : $HOME_DIR
  shell   : $SHELL_BIN
  backend : $BACKEND ($MODEL)
  sudoers : ${sudoers_path:-<none>}
  template: $TEMPLATE

Tear down with:
  sudo dscl . -delete /Users/$USER_NAME
  sudo dscl . -delete /Groups/$SHARED_GROUP GroupMembership $USER_NAME 2>/dev/null || true
  sudo rm -rf $HOME_DIR
  $drop_rm
  # Shared workspace ($SHARED_DIR) and the '$SHARED_GROUP' group itself
  # are NOT removed — other agents may still depend on them.
EOF
  exit 0
else
  cat <<EOF >&2
✗ agent NOT ready: $USER_NAME — see messages above

Diagnostics:
  $SUBDO_BIN --list
  $REPO_ROOT/bin/agent-id $USER_NAME
  sudo -u $OPERATOR $SUBDO_BIN --debug --dry-run $USER_NAME -- env
EOF
  exit 1
fi
