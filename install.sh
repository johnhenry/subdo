#!/usr/bin/env bash
# install.sh — install subdo binaries into PREFIX/bin.
#
# What this does:
#   1. copies 7 scripts (~25 KB total) into $PREFIX/bin
#   2. keeps the audit wrapper, if $PREFIX/bin/subdo is one
#      (examples/22_audit_wrap.sh): the new subdo then goes to subdo-real
#   3. nothing else — no daemons, no config writes, no network
#
# Defaults:
#   PREFIX=/usr/local       (override with PREFIX=$HOME/.local for no-root install)

set -euo pipefail

PREFIX="${PREFIX:-/usr/local}"
SRC="$(cd "$(dirname "$0")" && pwd)/bin"
SHIMS=(subdo agnt agent-think agent-chat agent-broadcast agent-a2a-handler agent-finger agent-id agent-list agent-log agent-export agent-import agent-service agent-card agent-doctor agent-new agent-set subdo-pause subdo-resume)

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

# The audit wrapper can stand where subdo is. Replacing it would end the audit log
# without a word. So it stays as it is, and the program that it starts is updated.
subdo_to=subdo
if [[ -f "$PREFIX/bin/subdo" ]] && grep -q 'SUBDO_REAL' "$PREFIX/bin/subdo"; then
  real="$(sed -n 's/^SUBDO_REAL="${SUBDO_REAL:-\([^}]*\)}"$/\1/p' "$PREFIX/bin/subdo" | head -n1)"
  if [[ "$real" != "$PREFIX/bin/subdo-real" ]]; then
    cat <<EOF >&2
install.sh: $PREFIX/bin/subdo is the audit wrapper, but it does not start
  $PREFIX/bin/subdo-real. It starts: ${real:-(no line SUBDO_REAL=... found)}
  Nothing was changed. Either let the wrapper start $PREFIX/bin/subdo-real,
  or remove the wrapper, install again, and put it back (docs/GUIDE.md, section 9).
EOF
    exit 1
  fi
  subdo_to=subdo-real
fi

# Copy.
total=0
for s in "${SHIMS[@]}"; do
  to="$s"; [[ "$s" == subdo ]] && to="$subdo_to"
  install -m 0755 "$SRC/$s" "$PREFIX/bin/$to"
  echo "  installed  $PREFIX/bin/$to"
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
  to="$s"; [[ "$s" == subdo ]] && to="$subdo_to"   # not through the wrapper, which logs each call
  if "$PREFIX/bin/$to" --help >/dev/null 2>&1; then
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
if [[ "$subdo_to" == subdo-real ]]; then
  echo "  audit wrapper kept; subdo updated as $PREFIX/bin/subdo-real"
  if [[ "$(<"$SRC/../examples/22_audit_wrap.sh")" != "$(<"$PREFIX/bin/subdo")" ]]; then
    echo "  the wrapper differs from the one of this version. To replace it:"
    echo "    install -m 0755 '$(dirname "$SRC")/examples/22_audit_wrap.sh' '$PREFIX/bin/subdo'"
  fi
fi
echo

case "$(uname -s)" in
  Darwin)
    cat <<EOF
Next steps (macOS):
  1. Verify              : subdo --version && subdo --help
  2. Run smoke tests     : bash test/test_subdo.sh && bash test/test_helpers.sh
  3. Install sudoers     : sudo install -m 0440 -o root -g wheel \\
                              examples/sudoers.d-agents /etc/sudoers.d/agents
                           sudo visudo -c
  4. Pick a backend:
     • ollama (local)    : brew install --cask ollama && ollama serve &
                           ollama pull qwen3:0.6b
                           scripts/setup-pi-ollama.sh
                           sudo scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b
     • pu.sh (cloud)     : curl -sL pu.dev/pu.sh -o $PREFIX/bin/pu.sh && chmod +x $PREFIX/bin/pu.sh
                           sudo scripts/new-agent-macos.sh agent_alice --backend pu.sh
                           echo 'OPENAI_API_KEY=sk-…' | sudo tee /Users/agent_alice/.pu.env
                           sudo chmod 600 /Users/agent_alice/.pu.env
  5. First call          : subdo agent_alice agent-ask "hello"
                           (uses sudo, same as Linux)
EOF
    ;;
  *)
    cat <<EOF
Next steps (Linux):
  1. Verify              : subdo --version && subdo --help
  2. Run smoke tests     : bash test/test_subdo.sh && bash test/test_helpers.sh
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
