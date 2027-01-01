#!/usr/bin/env bash
# install.sh — install subdo binaries into PREFIX/bin.
#
# What this does:
#   1. copies 7 scripts (~25 KB total) into $PREFIX/bin
#   2. keeps the audit wrapper, if $PREFIX/bin/subdo is one
#      (examples/22_audit_wrap.sh): the new subdo then goes to subdo-real;
#      stops if it is something else that is not ours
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

# From here on PREFIX is absolute and has no slash at its end: it goes into the
# wrapper and into the commands shown below.
PREFIX="$(CDPATH='' cd -- "$PREFIX" && pwd)"; PREFIX="${PREFIX%/}"
DST="$PREFIX/bin/subdo"
WRAP="$(dirname "$SRC")/examples/22_audit_wrap.sh"

# q TEXT: quoted for a shell, where it needs that.
q() {
  case "$1" in
    *[!A-Za-z0-9/._+@%:,=-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    *) printf '%s' "$1" ;;
  esac
}
SUDO=""
if [[ ( "$EUID" -eq 0 && -n "${SUDO_USER:-}" ) || ! -w "$PREFIX/bin" ]]; then SUDO="sudo "; fi

# The wrapper in examples/ starts /usr/local/bin/subdo-real. to_prefix: for sed.
to_prefix="s|/usr/local/bin/subdo-real|$DST-real|"
put_wrapper() {   # the command that puts the wrapper of this version in place
  case "$PREFIX" in *[\'\"\`\$\\\}\|\&]*)
    printf '(no command: the wrapper cannot have a path with one of these: '\'' " ` $ \\ } | &)'; return 1 ;;
  esac
  printf '%sinstall -m 0755 %s %s' "$SUDO" "$(q "$WRAP")" "$(q "$DST")"
  [[ "$PREFIX" == /usr/local ]] ||
    printf ' && %ssed -i.bak %s %s && %srm -f %s' "$SUDO" "$(q "$to_prefix")" "$(q "$DST")" "$SUDO" "$(q "$DST.bak")"
}

# ours FILE: the program subdo of any version has this line at its top.
ours() { [[ -f "$1" ]] && head -n 5 "$1" | LC_ALL=C grep '^# subdo — run a command as another user' >/dev/null; }

# old_wrapper FILE: has the code that writes the log as in GHSA-vc4p-jwjg-7jcp, also
# if other lines were changed: the arguments joined with \0, or the name of the agent
# or of the caller in the JSON line without the line that cleans it.
old_wrapper() {
  local code v from
  code="$(LC_ALL=C tr -d '\000' < "$1" | LC_ALL=C sed '/^[[:space:]]*#/d')" || return 1
  has() { LC_ALL=C grep -E -- "$1" <<<"$code" >/dev/null; }
  has 'printf +.?%s\\0.? +"?\$[@*]' && return 0
  for v in agent caller; do
    from='"?\$\{?[A-Za-z0-9_]+\}?"?([;[:space:]]|$)'; [[ $v == caller ]] && from='.*USER'
    if has "$v\\\\?\": *\\\\?\"%s" && has "(^|[^A-Za-z0-9_])$v=$from" &&
       ! has "(^|[^A-Za-z0-9_])$v=.*\\\$\\{?$v"; then return 0; fi
  done
  return 1
}

# What must not be missed is said last, on stderr, however the installation ends.
state=""   # what is at $DST: old (wrapper), other (wrapper)
refused=0
notes() {
  if [[ "$state" == old ]]; then
    cat <<EOF >&2

!! WARNING: the audit wrapper $DST has old code.
!! It writes text of the caller into the log without escaping it, so a caller can
!! add false lines to the log (GHSA-vc4p-jwjg-7jcp). This installation did not
!! replace it. Replace it now (changes of your own in it get lost):

  $(put_wrapper)

EOF
  elif [[ "$state" == other ]]; then
    cat <<EOF >&2

note: the audit wrapper $DST differs from the one of this version.
  If these are not changes of your own, replace it:
  $(put_wrapper)
EOF
  elif (( ! refused )) && ours "$DST" && ours "$DST-real"; then
    local cmd; if cmd="$(put_wrapper)"; then cmd="${SUDO}mv -f $(q "$DST") $(q "$DST-real") && $cmd"; fi
    cat <<EOF >&2

note: calls are not logged: $DST is the plain program, without the audit wrapper that $DST-real is from. To put the wrapper back:
  $cmd
EOF
  fi
  if (( refused )); then
    [[ "$state" != old ]] || echo "!! Then run install.sh again." >&2
    if [[ -f "$PREFIX/bin/agent-log" && "$(<"$PREFIX/bin/agent-log")" != "$(<"$SRC/agent-log")" ]]; then
      cat <<EOF >&2
!! $PREFIX/bin/agent-log is still the OLD one too. Do not use
!! "agent-log --since" until install.sh has succeeded: in versions before the fix
!! of GHSA-vc4p-jwjg-7jcp it can run commands that a caller wrote into the log.
EOF
    fi
  fi
}
trap notes EXIT

# The audit wrapper can stand where subdo is. Replacing it would end the audit log
# without a word. So it stays as it is, and the program that it starts is updated.
# Anything else that is not ours stays too, and nothing is installed.
subdo_to=subdo
if [[ -e "$DST" || -L "$DST" ]] && ! ours "$DST"; then
  if [[ -f "$DST" ]] && old_wrapper "$DST"; then state=old; fi
  if [[ ! -f "$DST" ]] || ! grep SUBDO_REAL "$DST" >/dev/null; then
    refused=1
    cat <<EOF >&2
install.sh: $DST is neither subdo nor an audit wrapper that is known here.
  Nothing was changed. If you do not need it, move it away and install again:
    ${SUDO}mv -i $(q "$DST") $(q "$DST.before")
  If it is a wrapper of your own, let it start the program through this line; then it
  is kept, and subdo is installed as $DST-real:
    SUBDO_REAL="\${SUBDO_REAL:-$DST-real}"
EOF
    exit 1
  fi
  # Each line that sets it must name our subdo-real: as the default or as it is.
  real="" line=""
  while IFS= read -r line; do
    real="$(sed -E -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\\1/" -e 's/^\$\{SUBDO_REAL:?-(.*)\}$/\1/' \
                   -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\\1/" <<<"$line" 2>/dev/null)"
    [[ "$real" == /*/subdo-real && "${real%/*}" -ef "$PREFIX/bin" ]] || { real="${real:-(nothing)}"; break; }
    line=""
  done < <(LC_ALL=C sed -nE 's/^[[:space:]]*((export|readonly)[[:space:]]+)?SUBDO_REAL=//p' "$DST" | sed -E 's/[[:space:]]+(#.*)?$//')
  if [[ -z "$real" || -n "$line" ]]; then
    refused=1
    cat <<EOF >&2
install.sh: $DST is an audit wrapper (it uses SUBDO_REAL), but does not start
  $DST-real. It starts: $(printf '%s' "${real:-(no line SUBDO_REAL=... found)}" | LC_ALL=C tr -d '\000-\037\177')
  Nothing was changed. Let the wrapper start $DST-real
  and install again (docs/GUIDE.md, "Central audit trail"). This line does it:
    SUBDO_REAL="\${SUBDO_REAL:-$DST-real}"
EOF
    exit 1
  fi
  subdo_to=subdo-real
  if [[ -z "$state" && "$(sed "$to_prefix" "$WRAP" 2>/dev/null)" != "$(<"$DST")" ]]; then state=other; fi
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

if [[ "$subdo_to" == subdo-real ]]; then
  echo "  audit wrapper kept: $DST; subdo updated as $DST-real"
fi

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
