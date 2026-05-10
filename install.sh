#!/usr/bin/env bash
# install.sh — install subdo binaries into PREFIX/bin.
#
# What this does:
#   1. copies 7 scripts (~25 KB total) into $PREFIX/bin
#   2. nothing else — no daemons, no config writes, no network
#
# Defaults:
#   PREFIX=/usr/local       (override with PREFIX=$HOME/.local for no-root install)

set -euo pipefail

PREFIX="${PREFIX:-/usr/local}"
SRC="$(cd "$(dirname "$0")" && pwd)/bin"
SHIMS=(subdo agnt agent-think agent-chat agent-broadcast agent-a2a-handler agent-finger agent-id agent-list agent-log agent-export agent-import agent-service agent-card agent-doctor subdo-pause subdo-resume)

# Aliases: friendlier names that point at one of the SHIMS via symlink.
# `agent-ask` is the user-facing reading of `agent-think` — same binary,
# same ABI, two names. Documented in COGNITION-ABI.md.
ALIASES=("agent-ask:agent-think")

# Sanity: source files exist.
for s in "${SHIMS[@]}"; do
  [[ -f "$SRC/$s" ]] || { echo "install.sh: missing $SRC/$s" >&2; exit 1; }
done

# Sanity: target dir is writable (or fail loudly with the right hint).
if ! install -d "$PREFIX/bin" 2>/dev/null; then
  cat <<EOF >&2
install.sh: cannot create $PREFIX/bin
  Try one of:
    sudo $0                         # standard system install
    PREFIX=\$HOME/.local $0          # per-user install (add ~/.local/bin to PATH)
    PREFIX=/somewhere/writable $0
EOF
  exit 1
fi

# Copy.
total=0
for s in "${SHIMS[@]}"; do
  install -m 0755 "$SRC/$s" "$PREFIX/bin/$s"
  echo "  installed  $PREFIX/bin/$s"
  total=$((total+1))
done

# Aliases — friendly-name symlinks. `ln -sf` is idempotent.
for entry in "${ALIASES[@]}"; do
  alias_name="${entry%:*}"
  target="${entry#*:}"
  ln -sf "$target" "$PREFIX/bin/$alias_name"
  echo "  aliased    $PREFIX/bin/$alias_name -> $target"
done

# Verify: every shim should respond to --help with exit 0 (now that they all
# implement it). A failure here means the install copied a broken script.
echo
ok=0
fail=0
fail_names=()
for s in "${SHIMS[@]}" $(printf '%s\n' "${ALIASES[@]}" | cut -d: -f1); do
  if "$PREFIX/bin/$s" --help >/dev/null 2>&1; then
    ok=$((ok+1))
  else
    fail=$((fail+1))
    fail_names+=("$s")
  fi
done

# Path check.
case ":$PATH:" in
  *":$PREFIX/bin:"*) on_path=1 ;;
  *)                 on_path=0 ;;
esac

echo "Summary"
total_n=$(( ${#SHIMS[@]} + ${#ALIASES[@]} ))
echo "  copied   : $total/${#SHIMS[@]} (+${#ALIASES[@]} alias$([[ ${#ALIASES[@]} -gt 1 ]] && echo es))"
echo "  verified : $ok/$total_n  (each shim responds to --help)"
if [[ "$fail" -gt 0 ]]; then
  echo "  FAILED   : ${fail_names[*]}" >&2
fi
echo "  on PATH  : $([[ $on_path -eq 1 ]] && echo yes || echo "no — add $PREFIX/bin to \$PATH")"
echo

if [[ "$fail" -gt 0 ]]; then
  echo "✗ install incomplete — ${fail_names[*]} did not respond to --help" >&2
  exit 1
fi

echo "✓ install complete"
echo

case "$(uname -s)" in
  Darwin)
    cat <<EOF
Next steps (macOS — no useradd / no sudoers):
  1. Verify              : subdo --version && subdo --help
  2. Run smoke tests     : bash test/test_subdo.sh && bash test/test_shims.sh
  3. Persistent agent dir: echo 'export SUBDO_AGENT_DIR="\$HOME/agents-eval"' >> ~/.zshrc
  4. Pick a backend:
     • ollama (local)    : brew install --cask ollama && ollama serve &
                           ollama pull qwen3:0.6b
                           scripts/setup-pi-ollama.sh
                           scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b
     • pu.sh (cloud)     : curl -sL pu.dev/pu.sh -o $PREFIX/bin/pu.sh && chmod +x $PREFIX/bin/pu.sh
                           scripts/new-agent-macos.sh agent_alice --backend pu.sh
                           echo 'OPENAI_API_KEY=sk-…' > ~/agents-eval/agent_alice/.pu.env
                           chmod 600 ~/agents-eval/agent_alice/.pu.env
  5. First call          : subdo agent_alice agent-ask "hello"
                           (auto-selects backend=local on macOS — no sudo,
                            no sudoers; runs as you with the agent's
                            .profile sourced and HOME pointed at the agent dir)

  For multi-user isolation, deploy on Linux (sudo, real Unix users, sudoers).
EOF
    ;;
  *)
    cat <<EOF
Next steps (Linux):
  1. Verify              : subdo --version && subdo --help
  2. Run smoke tests     : bash test/test_subdo.sh && bash test/test_shims.sh
  3. Install sudoers     : sudo install -m 0440 -o root -g root \\
                              examples/sudoers.d-agents /etc/sudoers.d/agents
                           sudo visudo -c
  4. Install pu.sh       : curl -sL pu.dev/pu.sh -o $PREFIX/bin/pu.sh && chmod +x $PREFIX/bin/pu.sh
  5. Create first agent  : sudo scripts/new-agent.sh agent_alice
  6. First call          : subdo agent_alice pu.sh "hello"
EOF
    ;;
esac

cat <<EOF

Documentation:
  README.md          — overview + 60-second tour
  docs/INSTALL.md    — long-form install (every step explained)
  docs/GUIDE.md      — full agent-orchestration guide
  docs/TROUBLESHOOTING.md — common failures & fixes
EOF
