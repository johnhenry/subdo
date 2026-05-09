#!/usr/bin/env bash
# new-agent-macos.sh — bootstrap a fresh agent on macOS without creating a
# real Unix user. Produces an "evaluation agent" living under
# ${SUBDO_AGENT_DIR:-$HOME/agents-eval}/<bare>/ that all the read-only shims
# (subdo-finger, subdo-w, subdo-id, subdo-last, subdo-card, ...) understand.
#
# Idempotent. Safe to re-run; never destroys files.
#
# Why a separate script?
#   macOS isn't designed for non-interactive system-account creation, and
#   we don't need it: subdo's `local` backend runs the agent as the current
#   user with the agent's .profile sourced and HOME pointed at the agent
#   dir. So this script just creates that dir under $SUBDO_AGENT_DIR — no
#   user, no sudoers, no root required. Linux users see scripts/new-agent.sh.
#
# Usage:
#   scripts/new-agent-macos.sh agent_alice
#   scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b
#   scripts/new-agent-macos.sh agent_dev   --template ./agents/bob
#   SUBDO_AGENT_DIR=/tmp/eval scripts/new-agent-macos.sh agent_test
#
# What it does:
#   1. mkdir $SUBDO_AGENT_DIR/<bare>/                        (no chown, no sudo)
#   2. copy template files (.profile, .pu_prompt, AGENTS.md) (only fills gaps)
#   3. install ~/bin/think dispatcher matching --backend
#   4. patch .profile so AGENT_MODEL/BACKEND/LOCAL_MODEL match the backend
#   5. verify the agent shows up in subdo --list and subdo-finger works
#
# Backends:
#   pu.sh   (default) — examples/think/think-pu     (needs pu.sh + API key)
#   ollama            — examples/think/think-local  (needs ollama daemon)
#   pi                — examples/think/think-pi     (needs pi + API key)

set -euo pipefail
PROG="${0##*/}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  cat <<EOF
$PROG — create or refresh a macOS evaluation agent (no useradd / no sudoers).

USAGE
  $PROG <agent_name> [--template DIR] [--backend pu.sh|ollama|pi]
                     [--model MODEL] [--no-verify] [--force]

OPTIONS
  --template DIR    template directory to copy   (default: agents/<bare-name>)
  --backend NAME    cognition backend             (default: pu.sh)
                    pu.sh   — uses examples/think/think-pu
                    ollama  — uses examples/think/think-local (BACKEND=ollama)
                    pi      — uses examples/think/think-pi
  --model MODEL     AGENT_MODEL (or LOCAL_MODEL for ollama)
                    default per backend:
                      pu.sh  -> gpt-5.5
                      ollama -> qwen3:0.6b   (smallest model installed)
                      pi     -> ollama/qwen3:0.6b   (after setup-pi-ollama.sh)
  --no-verify       skip post-install verification
  --force           overwrite existing .profile / ~/bin/think
  -h, --help

ENVIRONMENT
  SUBDO_AGENT_DIR   parent dir for agents (default: \$HOME/agents-eval)

EXAMPLES
  $PROG agent_alice
  $PROG agent_alice --backend ollama --model qwen3:0.6b
  SUBDO_AGENT_DIR=\$HOME/lab $PROG agent_dev --template agents/bob
EOF
}

case "${1:-}" in -h|--help|"") usage; [[ -z "${1:-}" ]] && exit 2 || exit 0 ;; esac

# --- platform check --------------------------------------------------------
case "$(uname -s)" in
  Darwin) ;;
  Linux)
    cat <<EOF >&2
$PROG: this is the macOS bootstrap. On Linux, use:
  sudo scripts/new-agent.sh "$1"
which creates a real Unix user with sudoers gating (kernel-enforced
isolation per agent). The macOS path skips both — subdo's `local`
backend runs the agent as the current user with its profile sourced.
EOF
    exit 2 ;;
  *)
    echo "$PROG: unsupported platform '$(uname -s)'" >&2; exit 2 ;;
esac

# --- arg parse -------------------------------------------------------------
USER_NAME="$1"; shift
BARE="${USER_NAME#agent_}"

TEMPLATE="$REPO_ROOT/agents/$BARE"
BACKEND="pu.sh"
MODEL=""
DO_VERIFY=1
FORCE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --template) TEMPLATE="$2"; shift 2 ;;
    --backend)  BACKEND="$2";  shift 2 ;;
    --model)    MODEL="$2";    shift 2 ;;
    --no-verify) DO_VERIFY=0;  shift ;;
    --force)    FORCE=1;       shift ;;
    -h|--help)  usage; exit 0 ;;
    *)          echo "$PROG: unknown option '$1'" >&2; exit 2 ;;
  esac
done

# --- preflight -------------------------------------------------------------
SUBDO_AGENT_DIR="${SUBDO_AGENT_DIR:-$HOME/agents-eval}"
HOME_DIR="$SUBDO_AGENT_DIR/$USER_NAME"

if [[ ! -d "$TEMPLATE" ]]; then
  # Fall back to the alice template — it's the most generic.
  if [[ -d "$REPO_ROOT/agents/alice" ]]; then
    echo "  ~ template '$TEMPLATE' not found; falling back to agents/alice"
    TEMPLATE="$REPO_ROOT/agents/alice"
  else
    echo "$PROG: template not found: $TEMPLATE" >&2; exit 1
  fi
fi

# Default model per backend.
if [[ -z "$MODEL" ]]; then
  case "$BACKEND" in
    pu.sh)  MODEL="gpt-5.5" ;;
    ollama)
      # Pick the smallest installed ollama model (by SIZE column).
      if command -v ollama >/dev/null 2>&1; then
        MODEL="$(ollama list 2>/dev/null \
                  | awk 'NR>1 && $1 != "" {print $0}' \
                  | sort -k3 -h | awk 'NR==1 {print $1}')"
      fi
      MODEL="${MODEL:-qwen3:0.6b}" ;;
    pi)     MODEL="ollama/qwen3:0.6b" ;;
    *)      echo "$PROG: unknown backend '$BACKEND' (use pu.sh|ollama|pi)" >&2; exit 2 ;;
  esac
fi

case "$BACKEND" in
  pu.sh)  THINK_SRC="$REPO_ROOT/examples/think/think-pu"    ;;
  ollama) THINK_SRC="$REPO_ROOT/examples/think/think-local" ;;
  pi)     THINK_SRC="$REPO_ROOT/examples/think/think-pi"    ;;
esac
[[ -f "$THINK_SRC" ]] || { echo "$PROG: missing $THINK_SRC" >&2; exit 1; }

# --- 1) home dir ----------------------------------------------------------
mkdir -p "$SUBDO_AGENT_DIR"
created=0
if [[ -d "$HOME_DIR" ]]; then
  echo "  ~ agent dir exists: $HOME_DIR  (refreshing)"
else
  mkdir -p "$HOME_DIR"
  echo "  + created $HOME_DIR"
  created=1
fi

# --- 2) template ----------------------------------------------------------
copied=0
( cd "$TEMPLATE" && find . -mindepth 1 -print0 ) | while IFS= read -r -d '' f; do
  rel="${f#./}"
  src="$TEMPLATE/$rel"
  dest="$HOME_DIR/$rel"
  if [[ -d "$src" ]]; then
    mkdir -p "$dest"
  else
    if [[ -e "$dest" && "$FORCE" != 1 ]]; then
      continue
    fi
    install -m 0644 "$src" "$dest"
    [[ -x "$src" ]] && chmod 0755 "$dest"
    echo "    copied $rel"
    copied=$((copied+1))
  fi
done
echo "  + template applied from $TEMPLATE"

# --- 3) install ~/bin/think dispatcher ------------------------------------
mkdir -p "$HOME_DIR/bin"
if [[ -e "$HOME_DIR/bin/think" && "$FORCE" != 1 && "$created" != 1 ]]; then
  # Only install think if the template didn't ship one (which alice does).
  # If we copied template's think, leave it alone unless --force.
  echo "  ~ ~/bin/think already present (use --force to overwrite)"
else
  install -m 0755 "$THINK_SRC" "$HOME_DIR/bin/think"
  echo "  + installed ~/bin/think (backend=$BACKEND from $(basename "$THINK_SRC"))"
fi

# --- 4) patch .profile so the backend env vars are right -------------------
PROFILE="$HOME_DIR/.profile"
if [[ ! -f "$PROFILE" ]]; then
  cat > "$PROFILE" <<EOF
# auto-generated by $PROG
export AGENT_NAME="$BARE"
EOF
fi

set_env() {
  local key="$1" val="$2"
  if grep -qE "^export $key=" "$PROFILE"; then
    # macOS sed -i requires a backup-extension argument.
    sed -i.bak -E "s|^export $key=.*|export $key=\"$val\"|" "$PROFILE" && rm -f "$PROFILE.bak"
  else
    printf 'export %s="%s"\n' "$key" "$val" >> "$PROFILE"
  fi
}

case "$BACKEND" in
  pu.sh)
    set_env AGENT_PROVIDER openai
    set_env AGENT_MODEL "$MODEL"
    ;;
  ollama)
    set_env BACKEND     ollama
    set_env LOCAL_MODEL "$MODEL"
    set_env AGENT_PROVIDER ollama
    set_env AGENT_MODEL "$MODEL"
    ;;
  pi)
    set_env AGENT_PROVIDER ollama
    set_env AGENT_MODEL "$MODEL"
    ;;
esac
echo "  + .profile: AGENT_MODEL=$MODEL  (backend=$BACKEND)"

# --- 5) verify ------------------------------------------------------------
echo
verify_ok=1
verify_msgs=()

if [[ "$DO_VERIFY" == 0 ]]; then
  verify_msgs+=("verification skipped (--no-verify)")
else
  SUBDO_BIN="$(command -v subdo 2>/dev/null || true)"
  [[ -z "$SUBDO_BIN" ]] && SUBDO_BIN="$REPO_ROOT/bin/subdo"
  FINGER_BIN="$(command -v subdo-finger 2>/dev/null || true)"
  [[ -z "$FINGER_BIN" ]] && FINGER_BIN="$REPO_ROOT/bin/subdo-finger"

  if SUBDO_AGENT_DIR="$SUBDO_AGENT_DIR" "$SUBDO_BIN" --list 2>/dev/null \
       | grep -q "^$USER_NAME\b"; then
    verify_msgs+=("subdo --list sees $USER_NAME")
  else
    verify_ok=0
    verify_msgs+=("subdo --list does NOT see $USER_NAME (check \$SUBDO_AGENT_DIR)")
  fi

  if SUBDO_AGENT_DIR="$SUBDO_AGENT_DIR" "$FINGER_BIN" "$USER_NAME" >/dev/null 2>&1; then
    verify_msgs+=("subdo-finger $USER_NAME works")
  else
    verify_ok=0
    verify_msgs+=("subdo-finger $USER_NAME failed")
  fi

  case "$BACKEND" in
    ollama)
      if ! command -v ollama >/dev/null 2>&1; then
        verify_ok=0
        verify_msgs+=("ollama not on PATH (brew install ollama)")
      elif ! curl -sf -m 2 http://127.0.0.1:11434/api/tags >/dev/null 2>&1; then
        verify_msgs+=("ollama daemon not running — start with: ollama serve &")
      else
        verify_msgs+=("ollama daemon reachable on :11434")
      fi
      ;;
    pu.sh)
      command -v pu.sh >/dev/null 2>&1 \
        && verify_msgs+=("pu.sh found on PATH") \
        || { verify_ok=0; verify_msgs+=("pu.sh not on PATH"); }
      ;;
    pi)
      command -v pi >/dev/null 2>&1 \
        && verify_msgs+=("pi found on PATH") \
        || { verify_ok=0; verify_msgs+=("pi not on PATH (npm i -g @mariozechner/pi-coding-agent)"); }
      ;;
  esac
fi

for m in "${verify_msgs[@]}"; do echo "  $m"; done
echo

if [[ "$verify_ok" == 1 ]]; then
  cat <<EOF
✓ macOS eval agent ready: $USER_NAME

Try it (in a shell where SUBDO_AGENT_DIR is exported):
  export SUBDO_AGENT_DIR="$SUBDO_AGENT_DIR"
  subdo-finger $USER_NAME
  subdo-w
  subdo-id $USER_NAME

Run it (subdo auto-selects the 'local' backend on macOS — no sudo, no
sudoers, runs as you with the agent's .profile sourced and HOME pointed
at the agent dir):
  subdo $USER_NAME think "hello world"

State:
  home    : $HOME_DIR
  backend : $BACKEND ($MODEL)
  template: $TEMPLATE

For multi-user isolation (real Unix users, sudoers gating), deploy on Linux.
EOF
  exit 0
else
  echo "✗ agent NOT ready: see messages above" >&2
  exit 1
fi
